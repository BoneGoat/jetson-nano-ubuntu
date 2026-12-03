/* SPDX-License-Identifier: MIT */
/*
 * nanoblas-ext: cuBLAS functions added on top of nanoblas (single and double precision gemv, dot, double GEMM,
 * non-batched TRSM, SgemmEx, DotEx). Names, types and values are those of cuBLAS 12. Included by cublas_v2.h.
 */
#ifndef NANOBLAS_CUBLAS_EXT_H
#define NANOBLAS_CUBLAS_EXT_H
#include "cublas_api.h"
#ifdef __cplusplus
extern "C" {
#endif

CUBLASAPI cublasStatus_t CUBLASWINAPI cublasSgemv_v2(cublasHandle_t h, cublasOperation_t trans, int m, int n,
						     const float *alpha, const float *A, int lda, const float *x,
						     int incx, const float *beta, float *y, int incy);
CUBLASAPI cublasStatus_t CUBLASWINAPI cublasDgemv_v2(cublasHandle_t h, cublasOperation_t trans, int m, int n,
						     const double *alpha, const double *A, int lda, const double *x,
						     int incx, const double *beta, double *y, int incy);
CUBLASAPI cublasStatus_t CUBLASWINAPI cublasSdot_v2(cublasHandle_t h, int n, const float *x, int incx,
						    const float *y, int incy, float *result);
CUBLASAPI cublasStatus_t CUBLASWINAPI cublasDdot_v2(cublasHandle_t h, int n, const double *x, int incx,
						    const double *y, int incy, double *result);
CUBLASAPI cublasStatus_t CUBLASWINAPI cublasDotEx(cublasHandle_t h, int n, const void *x, cudaDataType xType,
						  int incx, const void *y, cudaDataType yType, int incy,
						  void *result, cudaDataType resultType, cudaDataType executionType);
CUBLASAPI cublasStatus_t CUBLASWINAPI cublasDgemm_v2(cublasHandle_t h, cublasOperation_t transa,
						     cublasOperation_t transb, int m, int n, int k,
						     const double *alpha, const double *A, int lda, const double *B,
						     int ldb, const double *beta, double *C, int ldc);
CUBLASAPI cublasStatus_t CUBLASWINAPI cublasDgemmStridedBatched(
	cublasHandle_t h, cublasOperation_t transa, cublasOperation_t transb, int m, int n, int k,
	const double *alpha, const double *A, int lda, long long int strideA, const double *B, int ldb,
	long long int strideB, const double *beta, double *C, int ldc, long long int strideC, int batchCount);
CUBLASAPI cublasStatus_t CUBLASWINAPI cublasSgemmEx(cublasHandle_t h, cublasOperation_t transa,
						    cublasOperation_t transb, int m, int n, int k,
						    const float *alpha, const void *A, cudaDataType Atype, int lda,
						    const void *B, cudaDataType Btype, int ldb, const float *beta,
						    void *C, cudaDataType Ctype, int ldc);
CUBLASAPI cublasStatus_t CUBLASWINAPI cublasStrsm_v2(cublasHandle_t h, cublasSideMode_t side, cublasFillMode_t uplo,
						     cublasOperation_t trans, cublasDiagType_t diag, int m, int n,
						     const float *alpha, const float *A, int lda, float *B, int ldb);
CUBLASAPI cublasStatus_t CUBLASWINAPI cublasDtrsm_v2(cublasHandle_t h, cublasSideMode_t side, cublasFillMode_t uplo,
						     cublasOperation_t trans, cublasDiagType_t diag, int m, int n,
						     const double *alpha, const double *A, int lda, double *B, int ldb);
CUBLASAPI cublasStatus_t CUBLASWINAPI cublasSetSmCountTarget(cublasHandle_t h, int smCountTarget);

#ifdef __cplusplus
}
#endif
#endif
