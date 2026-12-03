// SPDX-License-Identifier: MIT
// Tests of the nanoblas-ext functions against a double-precision CPU reference: gemv (N/T, strides, beta, pointer modes), dot,
// DotEx, double GEMM (plain and strided batched), SgemmEx, non-batched TRSM, and cublasLtMatmul with the supported epilogues.
// Exit status 0 only if every check passes. Build with nanoblas-ext's include directory (cublas_v2.h, cublasLt.h).
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <vector>
#include <cuda_runtime.h>
#include <cuda_fp16.h>
#include <cuda_bf16.h>
#include <cublas_v2.h>
#include <cublasLt.h>

#define CK(x) do { cudaError_t e_ = (x); if (e_ != cudaSuccess) { printf("CUDA %s at %d\n", cudaGetErrorString(e_), __LINE__); exit(2); } } while (0)
#define CB(x) do { cublasStatus_t s_ = (x); if (s_ != CUBLAS_STATUS_SUCCESS) { printf("cuBLAS status %d at %d\n", (int)s_, __LINE__); failures++; } } while (0)
static int failures;
static double rnd() { return (double)rand() / RAND_MAX - 0.5; }
static void report(const char *name, double err, double tol)
{
	const bool ok = err <= tol;
	printf("%s %-58s err %.3e (tol %.1e)\n", ok ? "ok  " : "FAIL", name, err, tol);
	if (!ok) failures++;
}
template <typename T> static T *to_dev(const std::vector<T> &h)
{
	T *d; CK(cudaMalloc(&d, h.size() * sizeof(T))); CK(cudaMemcpy(d, h.data(), h.size() * sizeof(T), cudaMemcpyHostToDevice)); return d;
}
template <typename T> static std::vector<T> from_dev(const T *d, size_t n)
{
	std::vector<T> h(n); CK(cudaMemcpy(h.data(), d, n * sizeof(T), cudaMemcpyDeviceToHost)); return h;
}

template <typename T> static void test_gemv(cublasHandle_t h, int trans, int m, int n, int incx, int incy, double beta, bool devptr, const char *tag)
{
	const int lda = m + 3, xl = trans ? m : n, yl = trans ? n : m;
	std::vector<T> A((size_t)lda * n), x((size_t)xl * abs(incx)), y((size_t)yl * abs(incy));
	for (auto &v : A) v = rnd(); for (auto &v : x) v = rnd(); for (auto &v : y) v = rnd();
	std::vector<double> ref(y.size());
	for (size_t i = 0; i < y.size(); i++) ref[i] = y[i];
	const double alpha = 0.8;
	auto xi = [&](int i) { return incx > 0 ? (size_t)i * incx : (size_t)(xl - 1 - i) * (-incx); };
	auto yi = [&](int i) { return incy > 0 ? (size_t)i * incy : (size_t)(yl - 1 - i) * (-incy); };
	for (int o = 0; o < yl; o++) {
		double s = 0;
		for (int p = 0; p < xl; p++) s += (double)(trans ? A[p + (size_t)o * lda] : A[o + (size_t)p * lda]) * x[xi(p)];
		ref[yi(o)] = alpha * s + beta * y[yi(o)];
	}
	T *dA = to_dev(A), *dx = to_dev(x), *dy = to_dev(y);
	T al = alpha, be = beta, *dal, *dbe;
	CK(cudaMalloc(&dal, sizeof(T))); CK(cudaMalloc(&dbe, sizeof(T))); CK(cudaMemcpy(dal, &al, sizeof(T), cudaMemcpyHostToDevice)); CK(cudaMemcpy(dbe, &be, sizeof(T), cudaMemcpyHostToDevice));
	cublasSetPointerMode(h, devptr ? CUBLAS_POINTER_MODE_DEVICE : CUBLAS_POINTER_MODE_HOST);
	const T *pa = devptr ? dal : &al, *pb = devptr ? dbe : &be;
	if (sizeof(T) == 4) CB(cublasSgemv(h, trans ? CUBLAS_OP_T : CUBLAS_OP_N, m, n, (const float *)pa, (const float *)dA, lda, (const float *)dx, incx, (const float *)pb, (float *)dy, incy));
	else CB(cublasDgemv(h, trans ? CUBLAS_OP_T : CUBLAS_OP_N, m, n, (const double *)pa, (const double *)dA, lda, (const double *)dx, incx, (const double *)pb, (double *)dy, incy));
	cublasSetPointerMode(h, CUBLAS_POINTER_MODE_HOST);
	CK(cudaDeviceSynchronize());
	auto r = from_dev(dy, y.size()); double err = 0;
	for (size_t i = 0; i < r.size(); i++) err = fmax(err, fabs(r[i] - ref[i]));
	report(tag, err, sizeof(T) == 4 ? 1e-4 : 1e-11);
	cudaFree(dA); cudaFree(dx); cudaFree(dy); cudaFree(dal); cudaFree(dbe);
}

template <typename T> static void test_dot(cublasHandle_t h, int n, int incx, int incy, bool devptr, const char *tag)
{
	std::vector<T> x((size_t)n * abs(incx)), y((size_t)n * abs(incy));
	for (auto &v : x) v = rnd(); for (auto &v : y) v = rnd();
	double ref = 0;
	for (int i = 0; i < n; i++) {
		size_t xi = incx > 0 ? (size_t)i * incx : (size_t)(n - 1 - i) * (-incx), yi = incy > 0 ? (size_t)i * incy : (size_t)(n - 1 - i) * (-incy);
		ref += (double)x[xi] * y[yi];
	}
	T *dx = to_dev(x), *dy = to_dev(y), res = 0, *dr; CK(cudaMalloc(&dr, sizeof(T)));
	cublasSetPointerMode(h, devptr ? CUBLAS_POINTER_MODE_DEVICE : CUBLAS_POINTER_MODE_HOST);
	if (sizeof(T) == 4) CB(cublasSdot(h, n, (const float *)dx, incx, (const float *)dy, incy, devptr ? (float *)dr : (float *)&res));
	else CB(cublasDdot(h, n, (const double *)dx, incx, (const double *)dy, incy, devptr ? (double *)dr : (double *)&res));
	CK(cudaDeviceSynchronize());
	if (devptr) CK(cudaMemcpy(&res, dr, sizeof(T), cudaMemcpyDeviceToHost));
	cublasSetPointerMode(h, CUBLAS_POINTER_MODE_HOST);
	report(tag, fabs((double)res - ref), sizeof(T) == 4 ? 2e-3 : 1e-10);
	cudaFree(dx); cudaFree(dy); cudaFree(dr);
}

static void test_dotex_half(cublasHandle_t h, int n)
{
	std::vector<__half> x(n), y(n); double ref = 0;
	for (int i = 0; i < n; i++) { x[i] = __float2half((float)rnd()); y[i] = __float2half((float)rnd()); ref += (double)__half2float(x[i]) * __half2float(y[i]); }
	__half *dx = to_dev(x), *dy = to_dev(y); float res = 0;
	CB(cublasDotEx(h, n, dx, CUDA_R_16F, 1, dy, CUDA_R_16F, 1, &res, CUDA_R_32F, CUDA_R_32F));
	report("DotEx half x half -> float, n=5000", fabs(res - ref), 5e-3);
	cudaFree(dx); cudaFree(dy);
}

static void test_dgemm(cublasHandle_t h, int ta, int tb, int m, int n, int k, int batch, const char *tag)
{
	const int ar = ta ? k : m, ac = ta ? m : k, br = tb ? n : k, bc = tb ? k : n, lda = ar + 2, ldb = br + 1, ldc = m + 3;
	const long long sA = (long long)lda * ac, sB = (long long)ldb * bc, sC = (long long)ldc * n;
	std::vector<double> A(sA * batch), B(sB * batch), C(sC * batch), R;
	for (auto &v : A) v = rnd(); for (auto &v : B) v = rnd(); for (auto &v : C) v = rnd();
	R = C; const double alpha = 0.7, beta = 0.3;
	for (int b = 0; b < batch; b++) for (int j = 0; j < n; j++) for (int i = 0; i < m; i++) {
		double s = 0;
		for (int p = 0; p < k; p++) s += A[b * sA + (ta ? p + (long long)i * lda : i + (long long)p * lda)] * B[b * sB + (tb ? j + (long long)p * ldb : p + (long long)j * ldb)];
		R[b * sC + i + (long long)j * ldc] = alpha * s + beta * C[b * sC + i + (long long)j * ldc];
	}
	double *dA = to_dev(A), *dB = to_dev(B), *dC = to_dev(C);
	if (batch == 1) CB(cublasDgemm(h, ta ? CUBLAS_OP_T : CUBLAS_OP_N, tb ? CUBLAS_OP_T : CUBLAS_OP_N, m, n, k, &alpha, dA, lda, dB, ldb, &beta, dC, ldc));
	else CB(cublasDgemmStridedBatched(h, ta ? CUBLAS_OP_T : CUBLAS_OP_N, tb ? CUBLAS_OP_T : CUBLAS_OP_N, m, n, k, &alpha, dA, lda, sA, dB, ldb, sB, &beta, dC, ldc, sC, batch));
	CK(cudaDeviceSynchronize());
	auto r = from_dev(dC, C.size()); double err = 0;
	for (size_t i = 0; i < r.size(); i++) err = fmax(err, fabs(r[i] - R[i]));
	report(tag, err, 1e-11);
	cudaFree(dA); cudaFree(dB); cudaFree(dC);
}

static void test_sgemmex(cublasHandle_t h, int m, int n, int k)
{
	std::vector<__half> A((size_t)m * k), B((size_t)k * n); std::vector<float> C((size_t)m * n), R((size_t)m * n);
	for (auto &v : A) v = __float2half((float)rnd()); for (auto &v : B) v = __float2half((float)rnd());
	const float alpha = 1.f, beta = 0.f;
	for (int j = 0; j < n; j++) for (int i = 0; i < m; i++) { double s = 0; for (int p = 0; p < k; p++) s += (double)__half2float(A[i + (size_t)p * m]) * __half2float(B[p + (size_t)j * k]); R[i + (size_t)j * m] = (float)s; }
	__half *dA = to_dev(A), *dB = to_dev(B); float *dC = to_dev(C);
	CB(cublasSgemmEx(h, CUBLAS_OP_N, CUBLAS_OP_N, m, n, k, &alpha, dA, CUDA_R_16F, m, dB, CUDA_R_16F, k, &beta, dC, CUDA_R_32F, m));
	CK(cudaDeviceSynchronize());
	auto r = from_dev(dC, C.size()); double err = 0;
	for (size_t i = 0; i < r.size(); i++) err = fmax(err, fabs(r[i] - R[i]));
	report("SgemmEx half x half -> float 37x29x41", err, 1e-3);
	cudaFree(dA); cudaFree(dB); cudaFree(dC);
}

template <typename T> static void test_trsm(cublasHandle_t h, int left, int upper, int trans, int unit, const char *tag)
{
	const int m = 23, n = 17, na = left ? m : n, lda = na + 2, ldb = m + 1;
	std::vector<T> A((size_t)lda * na), B((size_t)ldb * n);
	for (int j = 0; j < na; j++) for (int i = 0; i < na; i++) A[i + (size_t)j * lda] = (i == j) ? 4 + rnd() : 0.3 * rnd();
	for (auto &v : B) v = rnd();
	const T alpha = 1.3;
	auto opa = [&](int p, int q) { return (double)(trans ? A[q + (size_t)p * lda] : A[p + (size_t)q * lda]); };
	const bool up_op = (upper != 0) != (trans != 0);              // op(A) is upper triangular iff the stored triangle is upper and not transposed, or the reverse
	auto inT = [&](int p, int q) { return up_op ? q >= p : q <= p; };   // element (p,q) of op(A) lies in its stored triangle
	T *dA = to_dev(A), *dB = to_dev(B);
	if (sizeof(T) == 4) CB(cublasStrsm(h, left ? CUBLAS_SIDE_LEFT : CUBLAS_SIDE_RIGHT, upper ? CUBLAS_FILL_MODE_UPPER : CUBLAS_FILL_MODE_LOWER, trans ? CUBLAS_OP_T : CUBLAS_OP_N, unit ? CUBLAS_DIAG_UNIT : CUBLAS_DIAG_NON_UNIT, m, n, (const float *)&alpha, (const float *)dA, lda, (float *)dB, ldb));
	else CB(cublasDtrsm(h, left ? CUBLAS_SIDE_LEFT : CUBLAS_SIDE_RIGHT, upper ? CUBLAS_FILL_MODE_UPPER : CUBLAS_FILL_MODE_LOWER, trans ? CUBLAS_OP_T : CUBLAS_OP_N, unit ? CUBLAS_DIAG_UNIT : CUBLAS_DIAG_NON_UNIT, m, n, (const double *)&alpha, (const double *)dA, lda, (double *)dB, ldb));
	CK(cudaDeviceSynchronize());
	auto X = from_dev(dB, B.size()); double err = 0;
	// residual: op(A) X (left) or X op(A) (right) must give alpha * B
	for (int j = 0; j < n; j++) for (int i = 0; i < m; i++) {
		double s = 0;
		if (left) { for (int p = 0; p < m; p++) { double a = p == i && unit ? 1.0 : (inT(i, p) ? opa(i, p) : 0.0); s += a * X[p + (size_t)j * ldb]; } }
		else { for (int p = 0; p < n; p++) { double a = p == j && unit ? 1.0 : (inT(p, j) ? opa(p, j) : 0.0); s += X[i + (size_t)p * ldb] * a; } }
		err = fmax(err, fabs(s - (double)alpha * B[i + (size_t)j * ldb]));
	}
	report(tag, err, sizeof(T) == 4 ? 1e-4 : 1e-11);
	cudaFree(dA); cudaFree(dB);
}

// cublasLtMatmul: D = epilogue(alpha * op(A) op(B) + beta * C), FP32 and FP16
template <typename T> static T hv(double x);
template <> float hv<float>(double x) { return (float)x; }
template <> __half hv<__half>(double x) { return __float2half((float)x); }
static double dv(float x) { return x; }
static double dv(__half x) { return __half2float(x); }
static cudaDataType dtype_of(float) { return CUDA_R_32F; }
static cudaDataType dtype_of(__half) { return CUDA_R_16F; }

template <typename T>
static void test_lt(cublasLtHandle_t lt, int ta, int tb, int m, int n, int k, unsigned epi, double beta, bool sepD, int batch, const char *tag)
{
	const int ar = ta ? k : m, ac = ta ? m : k, br = tb ? n : k, bc = tb ? k : n;
	const long long sA = (long long)ar * ac, sB = (long long)br * bc, sD = (long long)m * n;
	std::vector<T> A(sA * batch), B(sB * batch), C(sD * batch), bias(m);
	for (auto &v : A) v = hv<T>(rnd()); for (auto &v : B) v = hv<T>(rnd()); for (auto &v : C) v = hv<T>(rnd()); for (auto &v : bias) v = hv<T>(rnd() * 2);
	const double alpha = 0.9;
	std::vector<double> ref(sD * batch);
	for (int b = 0; b < batch; b++) for (int j = 0; j < n; j++) for (int i = 0; i < m; i++) {
		double s = 0;
		for (int p = 0; p < k; p++) s += dv(A[b * sA + (ta ? p + (long long)i * ar : i + (long long)p * ar)]) * dv(B[b * sB + (tb ? j + (long long)p * br : p + (long long)j * br)]);
		double v = alpha * s + beta * dv(C[b * sD + i + (long long)j * m]);
		if (epi & CUBLASLT_EPILOGUE_BIAS) v += dv(bias[i]);
		if (epi & 2) v = v > 0 ? v : 0;
		if (epi & 32) v = 0.5 * v * (1 + tanh(0.7978845608028654 * (v + 0.044715 * v * v * v)));
		ref[b * sD + i + (long long)j * m] = v;
	}
	T *dA = to_dev(A), *dB = to_dev(B), *dC = to_dev(C), *dbias = to_dev(bias), *dD = sepD ? nullptr : dC;
	if (sepD) { CK(cudaMalloc(&dD, C.size() * sizeof(T))); CK(cudaMemset(dD, 0xff, C.size() * sizeof(T))); }
	cublasLtMatmulDesc_t desc; cublasLtMatrixLayout_t Ad, Bd, Cd, Dd;
	const bool half = dtype_of(T()) == CUDA_R_16F;
	if (cublasLtMatmulDescCreate(&desc, half ? CUBLAS_COMPUTE_32F : CUBLAS_COMPUTE_32F, CUDA_R_32F)) { failures++; return; }
	cublasOperation_t opa = ta ? CUBLAS_OP_T : CUBLAS_OP_N, opb = tb ? CUBLAS_OP_T : CUBLAS_OP_N;
	cublasLtMatmulDescSetAttribute(desc, CUBLASLT_MATMUL_DESC_TRANSA, &opa, sizeof(opa));
	cublasLtMatmulDescSetAttribute(desc, CUBLASLT_MATMUL_DESC_TRANSB, &opb, sizeof(opb));
	cublasLtMatmulDescSetAttribute(desc, CUBLASLT_MATMUL_DESC_EPILOGUE, &epi, sizeof(epi));
	if (epi & CUBLASLT_EPILOGUE_BIAS) cublasLtMatmulDescSetAttribute(desc, CUBLASLT_MATMUL_DESC_BIAS_POINTER, &dbias, sizeof(dbias));
	cublasLtMatrixLayoutCreate(&Ad, dtype_of(T()), ar, ac, ar); cublasLtMatrixLayoutCreate(&Bd, dtype_of(T()), br, bc, br);
	cublasLtMatrixLayoutCreate(&Cd, dtype_of(T()), m, n, m); cublasLtMatrixLayoutCreate(&Dd, dtype_of(T()), m, n, m);
	if (batch > 1) {
		long long s64;
		cublasLtMatrixLayoutSetAttribute(Ad, CUBLASLT_MATRIX_LAYOUT_BATCH_COUNT, &batch, sizeof(int)); s64 = sA; cublasLtMatrixLayoutSetAttribute(Ad, CUBLASLT_MATRIX_LAYOUT_STRIDED_BATCH_OFFSET, &s64, sizeof(s64));
		cublasLtMatrixLayoutSetAttribute(Bd, CUBLASLT_MATRIX_LAYOUT_BATCH_COUNT, &batch, sizeof(int)); s64 = sB; cublasLtMatrixLayoutSetAttribute(Bd, CUBLASLT_MATRIX_LAYOUT_STRIDED_BATCH_OFFSET, &s64, sizeof(s64));
		cublasLtMatrixLayoutSetAttribute(Cd, CUBLASLT_MATRIX_LAYOUT_BATCH_COUNT, &batch, sizeof(int)); s64 = sD; cublasLtMatrixLayoutSetAttribute(Cd, CUBLASLT_MATRIX_LAYOUT_STRIDED_BATCH_OFFSET, &s64, sizeof(s64));
		cublasLtMatrixLayoutSetAttribute(Dd, CUBLASLT_MATRIX_LAYOUT_BATCH_COUNT, &batch, sizeof(int)); s64 = sD; cublasLtMatrixLayoutSetAttribute(Dd, CUBLASLT_MATRIX_LAYOUT_STRIDED_BATCH_OFFSET, &s64, sizeof(s64));
	}
	cublasLtMatmulPreference_t pref; cublasLtMatmulPreferenceCreate(&pref);
	cublasLtMatmulHeuristicResult_t res[1]; int cnt = 0;
	cublasStatus_t hs = cublasLtMatmulAlgoGetHeuristic(lt, desc, Ad, Bd, Cd, Dd, pref, 1, res, &cnt);
	const float alphaf = (float)alpha, betaf = (float)beta;
	cublasStatus_t ms = hs == CUBLAS_STATUS_SUCCESS && cnt == 1 ? cublasLtMatmul(lt, desc, &alphaf, dA, Ad, dB, Bd, &betaf, dC, Cd, dD, Dd, &res[0].algo, nullptr, 0, 0) : hs;
	CK(cudaDeviceSynchronize());
	if (ms != CUBLAS_STATUS_SUCCESS) { printf("FAIL %-58s heuristic %d count %d matmul %d\n", tag, (int)hs, cnt, (int)ms); failures++; }
	else {
		auto r = from_dev(dD, C.size()); double err = 0;
		for (size_t i = 0; i < r.size(); i++) err = fmax(err, fabs(dv(r[i]) - ref[i]));
		report(tag, err, half ? 8e-3 : 2e-4);
	}
	cublasLtMatmulDescDestroy(desc); cublasLtMatrixLayoutDestroy(Ad); cublasLtMatrixLayoutDestroy(Bd); cublasLtMatrixLayoutDestroy(Cd); cublasLtMatrixLayoutDestroy(Dd); cublasLtMatmulPreferenceDestroy(pref);
	cudaFree(dA); cudaFree(dB); cudaFree(dbias); if (sepD) cudaFree(dD); cudaFree(dC);
}

int main()
{
	cublasHandle_t h; CB(cublasCreate(&h));
	test_gemv<float>(h, 0, 257, 130, 1, 1, 0.0, false, "Sgemv N 257x130");
	test_gemv<float>(h, 1, 257, 130, 1, 1, 0.5, false, "Sgemv T 257x130 beta .5");
	test_gemv<float>(h, 0, 31, 700, 2, -1, 1.0, false, "Sgemv N strided x, reversed y");
	test_gemv<float>(h, 1, 700, 31, -3, 2, 0.0, true, "Sgemv T reversed x, device pointers");
	test_gemv<double>(h, 0, 100, 77, 1, 1, 0.25, false, "Dgemv N 100x77");
	test_gemv<double>(h, 1, 100, 77, 1, 1, 0.0, false, "Dgemv T 100x77");
	test_dot<float>(h, 100000, 1, 1, false, "Sdot n=100000");
	test_dot<float>(h, 777, 3, -2, true, "Sdot strided, device result");
	test_dot<double>(h, 54321, 1, 1, false, "Ddot n=54321");
	test_dotex_half(h, 5000);
	test_dgemm(h, 0, 0, 37, 29, 41, 1, "Dgemm NN 37x29x41");
	test_dgemm(h, 1, 0, 37, 29, 41, 1, "Dgemm TN 37x29x41");
	test_dgemm(h, 0, 1, 20, 35, 18, 1, "Dgemm NT 20x35x18");
	test_dgemm(h, 1, 1, 17, 17, 33, 1, "Dgemm TT 17x17x33");
	test_dgemm(h, 0, 0, 24, 19, 31, 5, "DgemmStridedBatched NN x5");
	test_sgemmex(h, 37, 29, 41);
	for (int left = 0; left < 2; left++) for (int upper = 0; upper < 2; upper++) for (int trans = 0; trans < 2; trans++) {
		char t[96]; snprintf(t, sizeof t, "Strsm side=%s uplo=%s trans=%d unit=%d", left ? "L" : "R", upper ? "U" : "L", trans, (left + upper + trans) & 1);
		test_trsm<float>(h, left, upper, trans, (left + upper + trans) & 1, t);
	}
	test_trsm<double>(h, 1, 0, 0, 0, "Dtrsm L lower N");
	test_trsm<double>(h, 0, 1, 1, 1, "Dtrsm R upper T unit");
	cublasLtHandle_t lt; if (cublasLtCreate(&lt)) { printf("cublasLtCreate failed\n"); return 1; }
	test_lt<float>(lt, 0, 0, 64, 48, 32, CUBLASLT_EPILOGUE_DEFAULT, 0.0, false, 1, "Lt FP32 plain NN");
	test_lt<float>(lt, 1, 0, 50, 41, 37, CUBLASLT_EPILOGUE_BIAS, 0.0, false, 1, "Lt FP32 TN + bias (nn.Linear shape)");
	test_lt<float>(lt, 1, 0, 50, 41, 37, CUBLASLT_EPILOGUE_RELU_BIAS, 0.0, false, 1, "Lt FP32 TN + bias + ReLU");
	test_lt<float>(lt, 1, 0, 50, 41, 37, CUBLASLT_EPILOGUE_GELU_BIAS, 0.0, false, 1, "Lt FP32 TN + bias + GELU");
	test_lt<float>(lt, 0, 0, 33, 29, 21, CUBLASLT_EPILOGUE_DEFAULT, 0.5, true, 1, "Lt FP32 beta .5, separate D");
	test_lt<float>(lt, 0, 1, 30, 25, 20, CUBLASLT_EPILOGUE_BIAS, 1.0, false, 4, "Lt FP32 NT strided batch x4 + bias, beta 1");
	test_lt<__half>(lt, 1, 0, 64, 40, 48, CUBLASLT_EPILOGUE_BIAS, 0.0, false, 1, "Lt FP16 TN + bias");
	test_lt<__half>(lt, 0, 0, 40, 33, 27, CUBLASLT_EPILOGUE_GELU, 0.0, false, 1, "Lt FP16 NN + GELU");
	// unsupported requests must report NOT_SUPPORTED (a status, not a crash)
	{
		cublasLtMatmulDesc_t desc; cublasLtMatrixLayout_t L; cublasLtMatmulPreference_t pref; cublasLtMatmulHeuristicResult_t res[1]; int cnt;
		cublasLtMatmulDescCreate(&desc, CUBLAS_COMPUTE_32F, CUDA_R_32F); cublasLtMatrixLayoutCreate(&L, CUDA_R_32F, 8, 8, 8); cublasLtMatmulPreferenceCreate(&pref);
		unsigned bad = CUBLASLT_EPILOGUE_DRELU_BGRAD; cublasLtMatmulDescSetAttribute(desc, CUBLASLT_MATMUL_DESC_EPILOGUE, &bad, sizeof(bad));
		cublasStatus_t s = cublasLtMatmulAlgoGetHeuristic(lt, desc, L, L, L, L, pref, 1, res, &cnt);
		report("Lt unsupported epilogue -> NOT_SUPPORTED", s == CUBLAS_STATUS_NOT_SUPPORTED ? 0 : 1, 0);
		cublasLtMatmulAlgo_t algo; s = cublasLtMatmulAlgoInit(lt, CUBLAS_COMPUTE_32F, CUDA_R_32F, CUDA_R_32F, CUDA_R_32F, CUDA_R_32F, CUDA_R_32F, 0, &algo);
		report("Lt AlgoInit -> NOT_SUPPORTED", s == CUBLAS_STATUS_NOT_SUPPORTED ? 0 : 1, 0);
	}
	printf("%s: %d failure(s)\n", failures ? "TESTS FAIL" : "TESTS PASS", failures);
	return failures ? 1 : 0;
}
