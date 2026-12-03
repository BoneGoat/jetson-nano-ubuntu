// SPDX-License-Identifier: MIT
// nanoblas-ext: more of the cuBLAS API on top of nanoblas (compiled as one translation unit with it, so the handle
// type and the GEMM launcher are shared): gemv, dot and GEMM in double precision, SgemmEx, DotEx, non-batched TRSM.
// Written for GM20B; everything accumulates in the precision of the function (float for the S functions).
#include "nanoblas.cu"
#include <mutex>
#include <unordered_map>

namespace {

// conversions from double, device and host side, for the dot results
template <typename R> __device__ __forceinline__ R from_f_any(double v);
template <> __device__ __forceinline__ float from_f_any<float>(double v) { return (float)v; }
template <> __device__ __forceinline__ double from_f_any<double>(double v) { return v; }
template <> __device__ __forceinline__ __half from_f_any<__half>(double v) { return __float2half_rn((float)v); }
template <> __device__ __forceinline__ __nv_bfloat16 from_f_any<__nv_bfloat16>(double v) { return __float2bfloat16_rn((float)v); }
template <typename R> R from_f_host(double v);
template <> float from_f_host<float>(double v) { return (float)v; }
template <> double from_f_host<double>(double v) { return v; }
template <> __half from_f_host<__half>(double v) { return __float2half_rn((float)v); }
template <> __nv_bfloat16 from_f_host<__nv_bfloat16>(double v) { return __float2bfloat16_rn((float)v); }

__device__ __forceinline__ long long vidx(long long i, int len, int inc) { return inc > 0 ? i * inc : (long long)(len - 1 - i) * (-inc); }

template <typename T> __device__ __forceinline__ T zero() { return T(0); }

// y = alpha * A x + beta * y for op(A) = A (column-major m x n): one thread per row
template <typename T>
__global__ void gemv_n(int m, int n, T alpha, const T *A, long long lda, const T *x, int incx, T beta, T *y, int incy)
{
	for (long long i = blockIdx.x * (long long)blockDim.x + threadIdx.x; i < m; i += (long long)gridDim.x * blockDim.x) {
		T acc = 0;
		for (int j = 0; j < n; j++)
			acc = fma(A[i + j * lda], x[vidx(j, n, incx)], acc);
		T *yp = y + vidx(i, m, incy);
		*yp = beta == T(0) ? alpha * acc : fma(beta, *yp, alpha * acc);
	}
}

// y = alpha * A^T x + beta * y: one warp per column of A (coalesced along the column)
template <typename T>
__global__ void gemv_t(int m, int n, T alpha, const T *A, long long lda, const T *x, int incx, T beta, T *y, int incy)
{
	const int warps = blockDim.x / 32, lane = threadIdx.x % 32;
	for (long long j = blockIdx.x * (long long)warps + threadIdx.x / 32; j < n; j += (long long)gridDim.x * warps) {
		T acc = 0;
		for (int i = lane; i < m; i += 32)
			acc = fma(A[i + j * lda], x[vidx(i, m, incx)], acc);
		for (int o = 16; o > 0; o >>= 1)
			acc += __shfl_down_sync(0xffffffffu, acc, o);
		if (lane == 0) {
			T *yp = y + vidx(j, n, incy);
			*yp = beta == T(0) ? alpha * acc : fma(beta, *yp, alpha * acc);
		}
	}
}

// pointer-mode aware scalar read for float and double
template <typename T> cublasStatus_t scalar(cublasHandle_t h, const T *p, T *out)
{
	if (!p)
		return CUBLAS_STATUS_INVALID_VALUE;
	if (h->pmode == CUBLAS_POINTER_MODE_DEVICE) {
		if (cudaMemcpyAsync(out, p, sizeof(T), cudaMemcpyDeviceToHost, h->stream) != cudaSuccess ||
		    cudaStreamSynchronize(h->stream) != cudaSuccess)
			return CUBLAS_STATUS_EXECUTION_FAILED;
	} else {
		*out = *p;
	}
	return CUBLAS_STATUS_SUCCESS;
}

template <typename T>
cublasStatus_t gemv(cublasHandle_t h, cublasOperation_t trans, int m, int n, const T *alpha, const T *A, int lda,
		    const T *x, int incx, const T *beta, T *y, int incy)
{
	if (!h)
		return CUBLAS_STATUS_NOT_INITIALIZED;
	if (m < 0 || n < 0 || lda < (m > 1 ? m : 1) || incx == 0 || incy == 0)
		return CUBLAS_STATUS_INVALID_VALUE;
	if (trans == CUBLAS_OP_CONJG)
		return CUBLAS_STATUS_INVALID_VALUE;
	T a, b;
	cublasStatus_t s = scalar(h, alpha, &a);
	if (s == CUBLAS_STATUS_SUCCESS)
		s = scalar(h, beta, &b);
	if (s != CUBLAS_STATUS_SUCCESS)
		return s;
	const bool t = trans != CUBLAS_OP_N;
	const int ylen = t ? n : m;
	if (ylen == 0)
		return CUBLAS_STATUS_SUCCESS;
	if (!t)
		gemv_n<T><<<(m + 255) / 256, 256, 0, h->stream>>>(m, n, a, A, lda, x, incx, b, y, incy);
	else
		gemv_t<T><<<(n + 3) / 4 < 4096 ? (n + 3) / 4 : 4096, 128, 0, h->stream>>>(m, n, a, A, lda, x, incx, b, y, incy);
	return cudaGetLastError() == cudaSuccess ? CUBLAS_STATUS_SUCCESS : CUBLAS_STATUS_EXECUTION_FAILED;
}

// ---- dot: per-block partial sums, then one block adds them up ----
constexpr int DOT_BLOCKS = 128;

template <typename X, typename Acc> __device__ __forceinline__ Acc ld(const X *p) { return (Acc)to_f(*p); }
template <> __device__ __forceinline__ double ld<double, double>(const double *p) { return *p; }

template <typename X, typename Acc>
__global__ void dot_partial(int n, const X *x, int incx, const X *y, int incy, Acc *partial)
{
	Acc acc = 0;
	for (long long i = blockIdx.x * (long long)blockDim.x + threadIdx.x; i < n; i += (long long)gridDim.x * blockDim.x)
		acc += ld<X, Acc>(x + vidx(i, n, incx)) * ld<X, Acc>(y + vidx(i, n, incy));
	__shared__ Acc sh[32];
	for (int o = 16; o > 0; o >>= 1)
		acc += __shfl_down_sync(0xffffffffu, acc, o);
	if (threadIdx.x % 32 == 0)
		sh[threadIdx.x / 32] = acc;
	__syncthreads();
	if (threadIdx.x < 32) {
		acc = threadIdx.x < blockDim.x / 32 ? sh[threadIdx.x] : (Acc)0;
		for (int o = 16; o > 0; o >>= 1)
			acc += __shfl_down_sync(0xffffffffu, acc, o);
		if (threadIdx.x == 0)
			partial[blockIdx.x] = acc;
	}
}

template <typename Acc, typename R> __global__ void dot_final(int blocks, const Acc *partial, R *out)
{
	__shared__ double sh[32];
	double acc = 0;
	for (int i = threadIdx.x; i < blocks; i += blockDim.x)
		acc += (double)partial[i];
	for (int o = 16; o > 0; o >>= 1)
		acc += __shfl_down_sync(0xffffffffu, acc, o);
	if (threadIdx.x % 32 == 0)
		sh[threadIdx.x / 32] = acc;
	__syncthreads();
	if (threadIdx.x == 0) {
		double t = 0;
		for (int w = 0; w < blockDim.x / 32; w++)
			t += sh[w];
		*out = from_f_any<R>(t);
	}
}

// scratch for partial sums and a result, per handle (the handle type is defined by nanoblas)
std::mutex scratch_mu;
std::unordered_map<cublasHandle_t, void *> scratch_map;
void *scratch_of(cublasHandle_t h)
{
	std::lock_guard<std::mutex> g(scratch_mu);
	void *&p = scratch_map[h];
	if (!p && cudaMalloc(&p, DOT_BLOCKS * sizeof(double) + 16) != cudaSuccess)
		p = nullptr;
	return p;
}

template <typename X, typename Acc, typename R>
cublasStatus_t dot_impl(cublasHandle_t h, int n, const X *x, int incx, const X *y, int incy, R *result)
{
	if (!h)
		return CUBLAS_STATUS_NOT_INITIALIZED;
	if (!result || n < 0 || incx == 0 || incy == 0)
		return CUBLAS_STATUS_INVALID_VALUE;
	const bool dev = h->pmode == CUBLAS_POINTER_MODE_DEVICE;
	if (n == 0) {
		R z = from_f_host<R>(0.0);
		if (dev)
			return cudaMemcpyAsync(result, &z, sizeof(R), cudaMemcpyHostToDevice, h->stream) == cudaSuccess
				       ? CUBLAS_STATUS_SUCCESS : CUBLAS_STATUS_EXECUTION_FAILED;
		*result = z;
		return CUBLAS_STATUS_SUCCESS;
	}
	char *sc = (char *)scratch_of(h);
	if (!sc)
		return CUBLAS_STATUS_ALLOC_FAILED;
	Acc *partial = (Acc *)sc;
	R *out = dev ? result : (R *)(sc + DOT_BLOCKS * sizeof(double));
	int blocks = (n + 255) / 256;
	if (blocks > DOT_BLOCKS)
		blocks = DOT_BLOCKS;
	dot_partial<X, Acc><<<blocks, 256, 0, h->stream>>>(n, x, incx, y, incy, partial);
	dot_final<Acc, R><<<1, 128, 0, h->stream>>>(blocks, partial, out);
	if (cudaGetLastError() != cudaSuccess)
		return CUBLAS_STATUS_EXECUTION_FAILED;
	if (!dev) {
		if (cudaMemcpyAsync(result, out, sizeof(R), cudaMemcpyDeviceToHost, h->stream) != cudaSuccess ||
		    cudaStreamSynchronize(h->stream) != cudaSuccess)
			return CUBLAS_STATUS_EXECUTION_FAILED;
	}
	return CUBLAS_STATUS_SUCCESS;
}

// ---- GEMM in double precision: plain 16x16 shared-memory tiles (the GM20B runs FP64 at 1/32 rate, so there is little to gain) ----
template <typename T, int TS>
__global__ void gemm_simple(int m, int n, int k, int ta, int tb, T alpha, const T *A, long long lda, long long sA,
			    const T *B, long long ldb, long long sB, T beta, T *C, long long ldc, long long sC)
{
	__shared__ T As[TS][TS + 1], Bs[TS][TS + 1];
	const int b = blockIdx.z;
	A += b * sA; B += b * sB; C += b * sC;
	const int i = blockIdx.x * TS + threadIdx.x, j = blockIdx.y * TS + threadIdx.y;
	T acc = 0;
	for (int k0 = 0; k0 < k; k0 += TS) {
		const int ka = k0 + threadIdx.y, kb = k0 + threadIdx.x;
		// As[kk][ii]: op(A)(blockrow + ii, k0 + kk); loaded with i running along x
		T av = 0;
		if (i < m && ka < k)
			av = ta ? A[ka + (long long)i * lda] : A[i + (long long)ka * lda];
		As[threadIdx.y][threadIdx.x] = av;
		// Bs[jj][kk]: op(B)(k0 + kk, blockcol + jj)
		T bv = 0;
		const int jb = blockIdx.y * TS + threadIdx.y;
		if (jb < n && kb < k)
			bv = tb ? B[jb + (long long)kb * ldb] : B[kb + (long long)jb * ldb];
		Bs[threadIdx.y][threadIdx.x] = bv;
		__syncthreads();
#pragma unroll
		for (int kk = 0; kk < TS; kk++)
			acc = fma(As[kk][threadIdx.x], Bs[threadIdx.y][kk], acc);
		__syncthreads();
	}
	if (i < m && j < n) {
		T *c = C + i + (long long)j * ldc;
		*c = beta == T(0) ? alpha * acc : fma(beta, *c, alpha * acc);
	}
}

cublasStatus_t dgemm_impl(cublasHandle_t h, cublasOperation_t ta, cublasOperation_t tb, int m, int n, int k,
			  const double *alpha, const double *A, long long lda, long long sA, const double *B,
			  long long ldb, long long sB, const double *beta, double *C, long long ldc, long long sC,
			  int batch)
{
	if (!h)
		return CUBLAS_STATUS_NOT_INITIALIZED;
	if (m < 0 || n < 0 || k < 0 || batch < 0 || ta == CUBLAS_OP_CONJG || tb == CUBLAS_OP_CONJG)
		return CUBLAS_STATUS_INVALID_VALUE;
	double a, b;
	cublasStatus_t s = scalar(h, alpha, &a);
	if (s == CUBLAS_STATUS_SUCCESS)
		s = scalar(h, beta, &b);
	if (s != CUBLAS_STATUS_SUCCESS)
		return s;
	if (m == 0 || n == 0 || batch == 0)
		return CUBLAS_STATUS_SUCCESS;
	dim3 grid((m + 15) / 16, (n + 15) / 16, batch), blk(16, 16);
	gemm_simple<double, 16><<<grid, blk, 0, h->stream>>>(m, n, k, ta != CUBLAS_OP_N, tb != CUBLAS_OP_N, a, A, lda, sA, B,
							       ldb, sB, b, C, ldc, sC);
	return cudaGetLastError() == cudaSuccess ? CUBLAS_STATUS_SUCCESS : CUBLAS_STATUS_EXECUTION_FAILED;
}

// ---- TRSM, non-batched, in place over B: one thread per independent vector, as in the batched kernel ----
template <typename T>
__global__ void trsm_one(int left, int upper, int trans, int unit, int m, int n, T alpha, const T *a, long long lda, T *x,
			 long long ldb)
{
	const int vecs = left ? n : m;
	for (long long v = blockIdx.x * (long long)blockDim.x + threadIdx.x; v < vecs; v += (long long)gridDim.x * blockDim.x) {
		auto opa = [&](int p, int q) { return trans ? a[q + (long long)p * lda] : a[p + (long long)q * lda]; };
		if (left) {
			auto X = [&](int i) -> T & { return x[i + v * ldb]; };
			if (upper) {
				for (int i = m - 1; i >= 0; i--) {
					T s = alpha * X(i);
					for (int j = i + 1; j < m; j++) s -= opa(i, j) * X(j);
					X(i) = unit ? s : s / opa(i, i);
				}
			} else {
				for (int i = 0; i < m; i++) {
					T s = alpha * X(i);
					for (int j = 0; j < i; j++) s -= opa(i, j) * X(j);
					X(i) = unit ? s : s / opa(i, i);
				}
			}
		} else {
			auto X = [&](int j) -> T & { return x[v + (long long)j * ldb]; };
			if (upper) {
				for (int j = 0; j < n; j++) {
					T s = alpha * X(j);
					for (int i = 0; i < j; i++) s -= X(i) * opa(i, j);
					X(j) = unit ? s : s / opa(j, j);
				}
			} else {
				for (int j = n - 1; j >= 0; j--) {
					T s = alpha * X(j);
					for (int i = j + 1; i < n; i++) s -= X(i) * opa(i, j);
					X(j) = unit ? s : s / opa(j, j);
				}
			}
		}
	}
}

template <typename T>
cublasStatus_t trsm_impl(cublasHandle_t h, cublasSideMode_t side, cublasFillMode_t uplo, cublasOperation_t trans,
			 cublasDiagType_t diag, int m, int n, const T *alpha, const T *A, int lda, T *B, int ldb)
{
	if (!h)
		return CUBLAS_STATUS_NOT_INITIALIZED;
	if (m < 0 || n < 0 || uplo == CUBLAS_FILL_MODE_FULL || trans == CUBLAS_OP_CONJG)
		return CUBLAS_STATUS_INVALID_VALUE;
	T a;
	cublasStatus_t s = scalar(h, alpha, &a);
	if (s != CUBLAS_STATUS_SUCCESS)
		return s;
	const int left = side == CUBLAS_SIDE_LEFT, vecs = left ? n : m;
	if (vecs == 0 || m == 0 || n == 0)
		return CUBLAS_STATUS_SUCCESS;
	// the kernel wants to know whether op(A), not the stored triangle, is upper
	const int upper_op = (uplo == CUBLAS_FILL_MODE_UPPER) != (trans != CUBLAS_OP_N);
	trsm_one<T><<<(vecs + 127) / 128, 128, 0, h->stream>>>(left, upper_op, trans != CUBLAS_OP_N,
							      diag == CUBLAS_DIAG_UNIT, m, n, a, A, lda, B, ldb);
	return cudaGetLastError() == cudaSuccess ? CUBLAS_STATUS_SUCCESS : CUBLAS_STATUS_EXECUTION_FAILED;
}

} // namespace

extern "C" {

cublasStatus_t cublasSgemv_v2(cublasHandle_t h, cublasOperation_t t, int m, int n, const float *al, const float *A, int lda,
			      const float *x, int incx, const float *be, float *y, int incy)
{
	return gemv<float>(h, t, m, n, al, A, lda, x, incx, be, y, incy);
}
cublasStatus_t cublasDgemv_v2(cublasHandle_t h, cublasOperation_t t, int m, int n, const double *al, const double *A, int lda,
			      const double *x, int incx, const double *be, double *y, int incy)
{
	return gemv<double>(h, t, m, n, al, A, lda, x, incx, be, y, incy);
}
cublasStatus_t cublasSdot_v2(cublasHandle_t h, int n, const float *x, int incx, const float *y, int incy, float *r)
{
	return dot_impl<float, float, float>(h, n, x, incx, y, incy, r);
}
cublasStatus_t cublasDdot_v2(cublasHandle_t h, int n, const double *x, int incx, const double *y, int incy, double *r)
{
	return dot_impl<double, double, double>(h, n, x, incx, y, incy, r);
}
cublasStatus_t cublasDotEx(cublasHandle_t h, int n, const void *x, cudaDataType xt, int incx, const void *y, cudaDataType yt,
			   int incy, void *r, cudaDataType rt, cudaDataType et)
{
	if (xt != yt)
		return CUBLAS_STATUS_NOT_SUPPORTED;
	if (xt == CUDA_R_32F && rt == CUDA_R_32F && et == CUDA_R_32F)
		return dot_impl<float, float, float>(h, n, (const float *)x, incx, (const float *)y, incy, (float *)r);
	if (xt == CUDA_R_64F && rt == CUDA_R_64F && et == CUDA_R_64F)
		return dot_impl<double, double, double>(h, n, (const double *)x, incx, (const double *)y, incy, (double *)r);
	if (xt == CUDA_R_16F && et == CUDA_R_32F) {
		if (rt == CUDA_R_16F)
			return dot_impl<__half, float, __half>(h, n, (const __half *)x, incx, (const __half *)y, incy, (__half *)r);
		if (rt == CUDA_R_32F)
			return dot_impl<__half, float, float>(h, n, (const __half *)x, incx, (const __half *)y, incy, (float *)r);
	}
	if (xt == CUDA_R_16BF && et == CUDA_R_32F) {
		if (rt == CUDA_R_16BF)
			return dot_impl<__nv_bfloat16, float, __nv_bfloat16>(h, n, (const __nv_bfloat16 *)x, incx,
									   (const __nv_bfloat16 *)y, incy, (__nv_bfloat16 *)r);
		if (rt == CUDA_R_32F)
			return dot_impl<__nv_bfloat16, float, float>(h, n, (const __nv_bfloat16 *)x, incx,
								      (const __nv_bfloat16 *)y, incy, (float *)r);
	}
	return CUBLAS_STATUS_NOT_SUPPORTED;
}
cublasStatus_t cublasDgemm_v2(cublasHandle_t h, cublasOperation_t ta, cublasOperation_t tb, int m, int n, int k,
			      const double *al, const double *A, int lda, const double *B, int ldb, const double *be, double *C,
			      int ldc)
{
	return dgemm_impl(h, ta, tb, m, n, k, al, A, lda, 0, B, ldb, 0, be, C, ldc, 0, 1);
}
cublasStatus_t cublasDgemmStridedBatched(cublasHandle_t h, cublasOperation_t ta, cublasOperation_t tb, int m, int n, int k,
					 const double *al, const double *A, int lda, long long sA, const double *B, int ldb,
					 long long sB, const double *be, double *C, int ldc, long long sC, int batch)
{
	return dgemm_impl(h, ta, tb, m, n, k, al, A, lda, sA, B, ldb, sB, be, C, ldc, sC, batch);
}
cublasStatus_t cublasSgemmEx(cublasHandle_t h, cublasOperation_t ta, cublasOperation_t tb, int m, int n, int k, const float *al,
			     const void *A, cudaDataType at, int lda, const void *B, cudaDataType bt, int ldb, const float *be,
			     void *C, cudaDataType ct, int ldc)
{
	return cublasGemmEx(h, ta, tb, m, n, k, al, A, at, lda, B, bt, ldb, be, C, ct, ldc, CUBLAS_COMPUTE_32F, CUBLAS_GEMM_DEFAULT);
}
cublasStatus_t cublasStrsm_v2(cublasHandle_t h, cublasSideMode_t s, cublasFillMode_t u, cublasOperation_t t, cublasDiagType_t d,
			      int m, int n, const float *al, const float *A, int lda, float *B, int ldb)
{
	return trsm_impl<float>(h, s, u, t, d, m, n, al, A, lda, B, ldb);
}
cublasStatus_t cublasDtrsm_v2(cublasHandle_t h, cublasSideMode_t s, cublasFillMode_t u, cublasOperation_t t, cublasDiagType_t d,
			      int m, int n, const double *al, const double *A, int lda, double *B, int ldb)
{
	return trsm_impl<double>(h, s, u, t, d, m, n, al, A, lda, B, ldb);
}
cublasStatus_t cublasSetSmCountTarget(cublasHandle_t h, int sm)
{
	(void)sm;
	return h ? CUBLAS_STATUS_SUCCESS : CUBLAS_STATUS_NOT_INITIALIZED;
}

} // extern "C"
