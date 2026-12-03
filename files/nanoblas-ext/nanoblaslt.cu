// SPDX-License-Identifier: MIT
// nanoblas-ext: cuBLASLt matmul for the Jetson Nano's GM20B. cuBLASLt exists for tensor cores, FP8 and fused epilogues; this
// GPU has none, but frameworks (PyTorch's Linear layer with a bias, for one) call cublasLtMatmul and fail when it is
// missing. Here a matmul is nanoblas's GEMM (through the public cuBLAS API, so this library needs libcublas.so.12) followed,
// if the epilogue asks for it, by one kernel that adds the bias and applies ReLU or GELU (tanh approximation).
// Supported: FP32/FP16/BF16 A and B of the same type, FP32/FP16/BF16 C and D of the same type, compute 32F or 16F, column-major
// layouts, strided batches, transposes, bias (broadcast along the columns, as in cuBLASLt) and the epilogues DEFAULT, RELU, BIAS,
// RELU_BIAS, GELU, GELU_BIAS. Everything else returns CUBLAS_STATUS_NOT_SUPPORTED. Bias and activation are applied after the GEMM
// result was rounded to the type of D (cuBLASLt applies them before rounding), so FP16/BF16 results can differ in the last bit.
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cuda_runtime.h>
#include <cuda_fp16.h>
#include <cuda_bf16.h>
#include "cublasLt.h"

struct cublasLtContext {
	cublasHandle_t cb;
};

namespace {

struct LtDesc {
	cublasComputeType_t compute;
	cudaDataType scale;
	int transa, transb, pmode;
	unsigned epilogue;
	const void *bias;
	int biasType; // 0 = same type as D
	long long biasStride;
};

struct LtLayout {
	cudaDataType type;
	int order, batch;
	uint64_t rows, cols;
	int64_t ld, batchStride;
};

struct LtPref {
	size_t maxWorkspace;
};

struct Plan {
	int m, n, k, ta, tb, batch;
	long long lda, ldb, ldc, ldd, sA, sB, sC, sD;
	cudaDataType at, bt, dt;
	unsigned epilogue;
	cudaDataType biasType;
};

__device__ __forceinline__ float cvt(float x) { return x; }
__device__ __forceinline__ float cvt(__half x) { return __half2float(x); }
__device__ __forceinline__ float cvt(__nv_bfloat16 x) { return __bfloat162float(x); }
template <typename T> __device__ __forceinline__ T back(float x);
template <> __device__ __forceinline__ float back<float>(float x) { return x; }
template <> __device__ __forceinline__ __half back<__half>(float x) { return __float2half_rn(x); }
template <> __device__ __forceinline__ __nv_bfloat16 back<__nv_bfloat16>(float x) { return __float2bfloat16_rn(x); }

// D = act(D + bias[row]); bias optional (null), act: 0 none, 1 ReLU, 2 GELU (tanh approximation)
template <typename TD, typename TB>
__global__ void epilogue_kernel(TD *D, long long ld, long long sD, int m, int n, int batch, const TB *bias, long long sBias, int act)
{
	const long long total = (long long)m * n * batch;
	for (long long t = blockIdx.x * (long long)blockDim.x + threadIdx.x; t < total; t += (long long)gridDim.x * blockDim.x) {
		const int i = t % m;
		const long long r = t / m;
		const int j = r % n, b = r / n;
		TD *p = D + b * sD + i + (long long)j * ld;
		float v = cvt(*p);
		if (bias)
			v += cvt(bias[b * sBias + i]);
		if (act == 1)
			v = v > 0.f ? v : 0.f;
		else if (act == 2)
			v = 0.5f * v * (1.f + tanhf(0.7978845608028654f * (v + 0.044715f * v * v * v)));
		*p = back<TD>(v);
	}
}

template <typename TD> cublasStatus_t run_epilogue(cudaStream_t s, const Plan &p, void *D, const void *bias)
{
	const int act = (p.epilogue & 2) ? 1 : (p.epilogue & 32) ? 2 : 0;
	const long long total = (long long)p.m * p.n * p.batch;
	const int blocks = (int)((total + 255) / 256 < 65535 ? (total + 255) / 256 : 65535);
	const long long sBias = 0; // a bias batch stride is applied by the caller through the pointer table below
	(void)sBias;
	switch (p.biasType) {
	case CUDA_R_32F:
		epilogue_kernel<TD, float><<<blocks, 256, 0, s>>>((TD *)D, p.ldd, p.sD, p.m, p.n, p.batch, (const float *)bias, 0, act);
		break;
	case CUDA_R_16F:
		epilogue_kernel<TD, __half><<<blocks, 256, 0, s>>>((TD *)D, p.ldd, p.sD, p.m, p.n, p.batch, (const __half *)bias, 0, act);
		break;
	case CUDA_R_16BF:
		epilogue_kernel<TD, __nv_bfloat16><<<blocks, 256, 0, s>>>((TD *)D, p.ldd, p.sD, p.m, p.n, p.batch, (const __nv_bfloat16 *)bias, 0, act);
		break;
	default:
		return CUBLAS_STATUS_NOT_SUPPORTED;
	}
	return cudaGetLastError() == cudaSuccess ? CUBLAS_STATUS_SUCCESS : CUBLAS_STATUS_EXECUTION_FAILED;
}

bool real_type(cudaDataType t) { return t == CUDA_R_32F || t == CUDA_R_16F || t == CUDA_R_16BF; }

size_t type_size(cudaDataType t) { return t == CUDA_R_32F ? 4 : 2; }

// check that nanoblas can do what the descriptors ask, and work out the GEMM problem
cublasStatus_t make_plan(const LtDesc *d, const LtLayout *A, const LtLayout *B, const LtLayout *C, const LtLayout *D, Plan *p)
{
	if (!d || !A || !B || !D)
		return CUBLAS_STATUS_INVALID_VALUE;
	if (A->order != CUBLASLT_ORDER_COL || B->order != CUBLASLT_ORDER_COL || D->order != CUBLASLT_ORDER_COL ||
	    (C && C->order != CUBLASLT_ORDER_COL))
		return CUBLAS_STATUS_NOT_SUPPORTED;
	if (A->type != B->type || !real_type(A->type) || !real_type(D->type) || (C && C->type != D->type))
		return CUBLAS_STATUS_NOT_SUPPORTED;
	const bool c32 = d->compute == CUBLAS_COMPUTE_32F || d->compute == CUBLAS_COMPUTE_32F_PEDANTIC ||
			 d->compute == CUBLAS_COMPUTE_32F_FAST_16F || d->compute == CUBLAS_COMPUTE_32F_FAST_16BF ||
			 d->compute == CUBLAS_COMPUTE_32F_FAST_TF32;
	const bool c16 = d->compute == CUBLAS_COMPUTE_16F || d->compute == CUBLAS_COMPUTE_16F_PEDANTIC;
	if (!c32 && !c16)
		return CUBLAS_STATUS_NOT_SUPPORTED;
	if (d->pmode != CUBLASLT_POINTER_MODE_HOST && d->pmode != CUBLASLT_POINTER_MODE_DEVICE)
		return CUBLAS_STATUS_NOT_SUPPORTED;
	const unsigned ep = d->epilogue ? d->epilogue : CUBLASLT_EPILOGUE_DEFAULT;
	switch (ep) {
	case CUBLASLT_EPILOGUE_DEFAULT: case CUBLASLT_EPILOGUE_RELU: case CUBLASLT_EPILOGUE_BIAS:
	case CUBLASLT_EPILOGUE_RELU_BIAS: case CUBLASLT_EPILOGUE_GELU: case CUBLASLT_EPILOGUE_GELU_BIAS:
		break;
	default:
		return CUBLAS_STATUS_NOT_SUPPORTED;
	}
	const cudaDataType bt = d->biasType ? (cudaDataType)d->biasType : D->type;
	if ((ep & CUBLASLT_EPILOGUE_BIAS) && !real_type(bt))
		return CUBLAS_STATUS_NOT_SUPPORTED;
	p->ta = d->transa != CUBLAS_OP_N;
	p->tb = d->transb != CUBLAS_OP_N;
	p->m = (int)D->rows;
	p->n = (int)D->cols;
	const uint64_t ka = p->ta ? A->rows : A->cols, ma = p->ta ? A->cols : A->rows;
	const uint64_t kb = p->tb ? B->cols : B->rows, nb = p->tb ? B->rows : B->cols;
	if (ma != D->rows || nb != D->cols || ka != kb)
		return CUBLAS_STATUS_INVALID_VALUE;
	if (C && (C->rows != D->rows || C->cols != D->cols))
		return CUBLAS_STATUS_INVALID_VALUE;
	p->k = (int)ka;
	p->batch = D->batch;
	if (A->batch != D->batch || B->batch != D->batch || (C && C->batch != D->batch))
		return CUBLAS_STATUS_NOT_SUPPORTED;
	p->lda = A->ld;
	p->ldb = B->ld;
	p->ldd = D->ld;
	p->ldc = C ? C->ld : D->ld;
	p->sA = A->batchStride;
	p->sB = B->batchStride;
	p->sD = D->batchStride;
	p->sC = C ? C->batchStride : D->batchStride;
	p->at = A->type;
	p->bt = B->type;
	p->dt = D->type;
	p->epilogue = ep;
	p->biasType = bt;
	return CUBLAS_STATUS_SUCCESS;
}

} // namespace

extern "C" {

cublasStatus_t cublasLtCreate(cublasLtHandle_t *h)
{
	if (!h)
		return CUBLAS_STATUS_INVALID_VALUE;
	*h = (cublasLtHandle_t)calloc(1, sizeof(**h));
	return *h ? CUBLAS_STATUS_SUCCESS : CUBLAS_STATUS_ALLOC_FAILED;
}

cublasStatus_t cublasLtDestroy(cublasLtHandle_t h)
{
	if (!h)
		return CUBLAS_STATUS_NOT_INITIALIZED;
	if (h->cb)
		cublasDestroy_v2(h->cb);
	free(h);
	return CUBLAS_STATUS_SUCCESS;
}

size_t cublasLtGetVersion(void) { return CUBLAS_VERSION; }

cublasStatus_t cublasLtMatmulDescCreate(cublasLtMatmulDesc_t *d, cublasComputeType_t c, cudaDataType_t s)
{
	if (!d)
		return CUBLAS_STATUS_INVALID_VALUE;
	LtDesc *x = (LtDesc *)calloc(1, sizeof(LtDesc));
	if (!x)
		return CUBLAS_STATUS_ALLOC_FAILED;
	x->compute = c;
	x->scale = s;
	x->transa = x->transb = CUBLAS_OP_N;
	x->pmode = CUBLASLT_POINTER_MODE_HOST;
	x->epilogue = CUBLASLT_EPILOGUE_DEFAULT;
	*d = (cublasLtMatmulDesc_t)x;
	return CUBLAS_STATUS_SUCCESS;
}

cublasStatus_t cublasLtMatmulDescDestroy(cublasLtMatmulDesc_t d)
{
	free(d);
	return CUBLAS_STATUS_SUCCESS;
}

cublasStatus_t cublasLtMatmulDescSetAttribute(cublasLtMatmulDesc_t desc, cublasLtMatmulDescAttributes_t a, const void *buf,
					      size_t size)
{
	LtDesc *d = (LtDesc *)desc;
	if (!d || !buf)
		return CUBLAS_STATUS_INVALID_VALUE;
	switch (a) {
	case CUBLASLT_MATMUL_DESC_TRANSA:
	case CUBLASLT_MATMUL_DESC_TRANSB:
	case CUBLASLT_MATMUL_DESC_POINTER_MODE:
	case CUBLASLT_MATMUL_DESC_BIAS_DATA_TYPE: {
		if (size != sizeof(int))
			return CUBLAS_STATUS_INVALID_VALUE;
		int v;
		memcpy(&v, buf, sizeof(v));
		if (a == CUBLASLT_MATMUL_DESC_TRANSA) d->transa = v;
		else if (a == CUBLASLT_MATMUL_DESC_TRANSB) d->transb = v;
		else if (a == CUBLASLT_MATMUL_DESC_POINTER_MODE) d->pmode = v;
		else d->biasType = v;
		return CUBLAS_STATUS_SUCCESS;
	}
	case CUBLASLT_MATMUL_DESC_EPILOGUE:
		if (size != sizeof(unsigned))
			return CUBLAS_STATUS_INVALID_VALUE;
		memcpy(&d->epilogue, buf, sizeof(unsigned));
		return CUBLAS_STATUS_SUCCESS;
	case CUBLASLT_MATMUL_DESC_BIAS_POINTER:
		if (size != sizeof(void *))
			return CUBLAS_STATUS_INVALID_VALUE;
		memcpy(&d->bias, buf, sizeof(void *));
		return CUBLAS_STATUS_SUCCESS;
	case CUBLASLT_MATMUL_DESC_BIAS_BATCH_STRIDE:
		if (size != sizeof(long long))
			return CUBLAS_STATUS_INVALID_VALUE;
		memcpy(&d->biasStride, buf, sizeof(long long));
		return d->biasStride == 0 ? CUBLAS_STATUS_SUCCESS : CUBLAS_STATUS_NOT_SUPPORTED; // a bias per batch item is not implemented
	case CUBLASLT_MATMUL_DESC_EPILOGUE_AUX_POINTER:
	case CUBLASLT_MATMUL_DESC_EPILOGUE_AUX_LD:
	case CUBLASLT_MATMUL_DESC_EPILOGUE_AUX_BATCH_STRIDE:
	case CUBLASLT_MATMUL_DESC_EPILOGUE_AUX_DATA_TYPE:
	case CUBLASLT_MATMUL_DESC_ALPHA_VECTOR_BATCH_STRIDE:
		return CUBLAS_STATUS_NOT_SUPPORTED;
	default: // scale type, FP8 scale pointers, fast accumulation, SM count: accepted and ignored
		return CUBLAS_STATUS_SUCCESS;
	}
}

cublasStatus_t cublasLtMatrixLayoutCreate(cublasLtMatrixLayout_t *l, cudaDataType t, uint64_t rows, uint64_t cols, int64_t ld)
{
	if (!l)
		return CUBLAS_STATUS_INVALID_VALUE;
	LtLayout *x = (LtLayout *)calloc(1, sizeof(LtLayout));
	if (!x)
		return CUBLAS_STATUS_ALLOC_FAILED;
	x->type = t;
	x->rows = rows;
	x->cols = cols;
	x->ld = ld;
	x->batch = 1;
	x->order = CUBLASLT_ORDER_COL;
	*l = (cublasLtMatrixLayout_t)x;
	return CUBLAS_STATUS_SUCCESS;
}

cublasStatus_t cublasLtMatrixLayoutDestroy(cublasLtMatrixLayout_t l)
{
	free(l);
	return CUBLAS_STATUS_SUCCESS;
}

cublasStatus_t cublasLtMatrixLayoutSetAttribute(cublasLtMatrixLayout_t layout, cublasLtMatrixLayoutAttribute_t a, const void *buf,
						size_t size)
{
	LtLayout *l = (LtLayout *)layout;
	if (!l || !buf)
		return CUBLAS_STATUS_INVALID_VALUE;
	switch (a) {
	case CUBLASLT_MATRIX_LAYOUT_BATCH_COUNT:
		if (size != sizeof(int)) return CUBLAS_STATUS_INVALID_VALUE;
		memcpy(&l->batch, buf, sizeof(int));
		return CUBLAS_STATUS_SUCCESS;
	case CUBLASLT_MATRIX_LAYOUT_STRIDED_BATCH_OFFSET:
		if (size != sizeof(int64_t)) return CUBLAS_STATUS_INVALID_VALUE;
		memcpy(&l->batchStride, buf, sizeof(int64_t));
		return CUBLAS_STATUS_SUCCESS;
	case CUBLASLT_MATRIX_LAYOUT_ORDER:
		if (size != sizeof(int)) return CUBLAS_STATUS_INVALID_VALUE;
		memcpy(&l->order, buf, sizeof(int));
		return CUBLAS_STATUS_SUCCESS;
	case CUBLASLT_MATRIX_LAYOUT_TYPE:
		if (size != sizeof(int)) return CUBLAS_STATUS_INVALID_VALUE;
		memcpy(&l->type, buf, sizeof(int));
		return CUBLAS_STATUS_SUCCESS;
	case CUBLASLT_MATRIX_LAYOUT_ROWS:
		if (size != sizeof(uint64_t)) return CUBLAS_STATUS_INVALID_VALUE;
		memcpy(&l->rows, buf, sizeof(uint64_t));
		return CUBLAS_STATUS_SUCCESS;
	case CUBLASLT_MATRIX_LAYOUT_COLS:
		if (size != sizeof(uint64_t)) return CUBLAS_STATUS_INVALID_VALUE;
		memcpy(&l->cols, buf, sizeof(uint64_t));
		return CUBLAS_STATUS_SUCCESS;
	case CUBLASLT_MATRIX_LAYOUT_LD:
		if (size != sizeof(int64_t)) return CUBLAS_STATUS_INVALID_VALUE;
		memcpy(&l->ld, buf, sizeof(int64_t));
		return CUBLAS_STATUS_SUCCESS;
	default:
		return CUBLAS_STATUS_NOT_SUPPORTED;
	}
}

cublasStatus_t cublasLtMatmulPreferenceCreate(cublasLtMatmulPreference_t *p)
{
	if (!p)
		return CUBLAS_STATUS_INVALID_VALUE;
	*p = (cublasLtMatmulPreference_t)calloc(1, sizeof(LtPref));
	return *p ? CUBLAS_STATUS_SUCCESS : CUBLAS_STATUS_ALLOC_FAILED;
}

cublasStatus_t cublasLtMatmulPreferenceDestroy(cublasLtMatmulPreference_t p)
{
	free(p);
	return CUBLAS_STATUS_SUCCESS;
}

cublasStatus_t cublasLtMatmulPreferenceSetAttribute(cublasLtMatmulPreference_t p, cublasLtMatmulPreferenceAttributes_t a,
						    const void *buf, size_t size)
{
	if (!p || !buf)
		return CUBLAS_STATUS_INVALID_VALUE;
	if (a == CUBLASLT_MATMUL_PREF_MAX_WORKSPACE_BYTES && size == sizeof(uint64_t)) {
		uint64_t v;
		memcpy(&v, buf, sizeof(v));
		((LtPref *)p)->maxWorkspace = v;
	}
	return CUBLAS_STATUS_SUCCESS; // other preferences do not matter: there is one algorithm
}

cublasStatus_t cublasLtMatmulAlgoGetHeuristic(cublasLtHandle_t h, cublasLtMatmulDesc_t op, cublasLtMatrixLayout_t A,
					      cublasLtMatrixLayout_t B, cublasLtMatrixLayout_t C, cublasLtMatrixLayout_t D,
					      cublasLtMatmulPreference_t pref, int requested,
					      cublasLtMatmulHeuristicResult_t results[], int *count)
{
	(void)h;
	(void)pref;
	if (count)
		*count = 0;
	if (requested < 1 || !results || !count)
		return CUBLAS_STATUS_INVALID_VALUE;
	Plan plan;
	cublasStatus_t s = make_plan((const LtDesc *)op, (const LtLayout *)A, (const LtLayout *)B, (const LtLayout *)C,
				     (const LtLayout *)D, &plan);
	if (s != CUBLAS_STATUS_SUCCESS)
		return s;
	memset(&results[0], 0, sizeof(results[0]));
	results[0].algo.data[0] = 1;
	results[0].state = CUBLAS_STATUS_SUCCESS;
	results[0].wavesCount = 1.0f;
	*count = 1;
	return CUBLAS_STATUS_SUCCESS;
}

cublasStatus_t cublasLtMatmul(cublasLtHandle_t h, cublasLtMatmulDesc_t desc, const void *alpha, const void *A,
			      cublasLtMatrixLayout_t Ad, const void *B, cublasLtMatrixLayout_t Bd, const void *beta, const void *C,
			      cublasLtMatrixLayout_t Cd, void *D, cublasLtMatrixLayout_t Dd, const cublasLtMatmulAlgo_t *algo,
			      void *ws, size_t wss, cudaStream_t stream)
{
	(void)algo;
	(void)ws;
	(void)wss;
	if (!h)
		return CUBLAS_STATUS_NOT_INITIALIZED;
	const LtDesc *d = (const LtDesc *)desc;
	Plan p;
	cublasStatus_t s = make_plan(d, (const LtLayout *)Ad, (const LtLayout *)Bd, C ? (const LtLayout *)Cd : nullptr,
				     (const LtLayout *)Dd, &p);
	if (s != CUBLAS_STATUS_SUCCESS)
		return s;
	if (!A || !B || !D || !alpha || !beta)
		return CUBLAS_STATUS_INVALID_VALUE;
	if ((p.epilogue & CUBLASLT_EPILOGUE_BIAS) && !d->bias)
		return CUBLAS_STATUS_INVALID_VALUE;
	if (!h->cb && (s = cublasCreate_v2(&h->cb)) != CUBLAS_STATUS_SUCCESS)
		return s;
	cublasSetStream_v2(h->cb, stream);
	cublasSetPointerMode_v2(h->cb, d->pmode == CUBLASLT_POINTER_MODE_DEVICE ? CUBLAS_POINTER_MODE_DEVICE : CUBLAS_POINTER_MODE_HOST);
	// GEMM overwrites C with alpha*AB + beta*C: when D is a different buffer, C goes there first (beta == 0 does not read it)
	if (C && C != D) {
		const size_t es = type_size(p.dt);
		for (int b = 0; b < p.batch; b++)
			if (cudaMemcpy2DAsync((char *)D + (size_t)(b * p.sD) * es, (size_t)p.ldd * es, (const char *)C + (size_t)(b * p.sC) * es,
					      (size_t)p.ldc * es, (size_t)p.m * es, (size_t)p.n, cudaMemcpyDeviceToDevice, stream) != cudaSuccess)
				return CUBLAS_STATUS_EXECUTION_FAILED;
	}
	s = cublasGemmStridedBatchedEx(h->cb, (cublasOperation_t)(p.ta ? CUBLAS_OP_T : CUBLAS_OP_N),
				       (cublasOperation_t)(p.tb ? CUBLAS_OP_T : CUBLAS_OP_N), p.m, p.n, p.k, alpha, A, p.at, (int)p.lda, p.sA, B,
				       p.bt, (int)p.ldb, p.sB, beta, D, p.dt, (int)p.ldd, p.sD, p.batch, d->compute, CUBLAS_GEMM_DEFAULT);
	if (s != CUBLAS_STATUS_SUCCESS)
		return s;
	if (p.epilogue != CUBLASLT_EPILOGUE_DEFAULT) {
		const void *bias = (p.epilogue & CUBLASLT_EPILOGUE_BIAS) ? d->bias : nullptr;
		switch (p.dt) {
		case CUDA_R_32F: return run_epilogue<float>(stream, p, D, bias);
		case CUDA_R_16F: return run_epilogue<__half>(stream, p, D, bias);
		case CUDA_R_16BF: return run_epilogue<__nv_bfloat16>(stream, p, D, bias);
		default: return CUBLAS_STATUS_NOT_SUPPORTED;
		}
	}
	return CUBLAS_STATUS_SUCCESS;
}

/* explicit algorithm selection: not offered */
cublasStatus_t cublasLtMatmulAlgoInit(cublasLtHandle_t, cublasComputeType_t, cudaDataType_t, cudaDataType_t, cudaDataType_t,
				      cudaDataType_t, cudaDataType_t, int, cublasLtMatmulAlgo_t *)
{
	return CUBLAS_STATUS_NOT_SUPPORTED;
}
cublasStatus_t cublasLtMatmulAlgoCheck(cublasLtHandle_t, cublasLtMatmulDesc_t, cublasLtMatrixLayout_t, cublasLtMatrixLayout_t,
				       cublasLtMatrixLayout_t, cublasLtMatrixLayout_t, const cublasLtMatmulAlgo_t *,
				       cublasLtMatmulHeuristicResult_t *)
{
	return CUBLAS_STATUS_NOT_SUPPORTED;
}
cublasStatus_t cublasLtMatmulAlgoConfigSetAttribute(cublasLtMatmulAlgo_t *, cublasLtMatmulAlgoConfigAttributes_t, const void *, size_t)
{
	return CUBLAS_STATUS_NOT_SUPPORTED;
}
cublasStatus_t cublasLtMatmulAlgoConfigGetAttribute(const cublasLtMatmulAlgo_t *, cublasLtMatmulAlgoConfigAttributes_t, void *, size_t,
						    size_t *)
{
	return CUBLAS_STATUS_NOT_SUPPORTED;
}

} // extern "C"
