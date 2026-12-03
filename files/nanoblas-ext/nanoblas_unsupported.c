// SPDX-License-Identifier: MIT
// nanoblas-ext: cuBLAS functions that PyTorch references and that nanoblas does not implement (complex GEMM, gemv, dot and
// TRSM, double-precision batched LU/QR/least squares, ...). They exist only so that a call returns
// CUBLAS_STATUS_NOT_SUPPORTED, which a program can handle, instead of ending the process with a symbol lookup error.
// The functions ignore their arguments, so no prototypes are needed.
#include "cublas_api.h"

#define NANOBLAS_UNSUPPORTED(name) \
	CUBLASAPI cublasStatus_t name() { return CUBLAS_STATUS_NOT_SUPPORTED; }

#ifdef __cplusplus
extern "C" {
#endif
NANOBLAS_UNSUPPORTED(cublasCdotc_v2)
NANOBLAS_UNSUPPORTED(cublasCdotu_v2)
NANOBLAS_UNSUPPORTED(cublasCgelsBatched)
NANOBLAS_UNSUPPORTED(cublasCgemmStridedBatched)
NANOBLAS_UNSUPPORTED(cublasCgemm_v2)
NANOBLAS_UNSUPPORTED(cublasCgemv_v2)
NANOBLAS_UNSUPPORTED(cublasCgeqrfBatched)
NANOBLAS_UNSUPPORTED(cublasCgetrfBatched)
NANOBLAS_UNSUPPORTED(cublasCgetrsBatched)
NANOBLAS_UNSUPPORTED(cublasCtrsmBatched)
NANOBLAS_UNSUPPORTED(cublasCtrsm_v2)
NANOBLAS_UNSUPPORTED(cublasDgelsBatched)
NANOBLAS_UNSUPPORTED(cublasDgeqrfBatched)
NANOBLAS_UNSUPPORTED(cublasDgetrfBatched)
NANOBLAS_UNSUPPORTED(cublasDgetrsBatched)
NANOBLAS_UNSUPPORTED(cublasDtrsmBatched)
NANOBLAS_UNSUPPORTED(cublasSgelsBatched)
NANOBLAS_UNSUPPORTED(cublasSgeqrfBatched)
NANOBLAS_UNSUPPORTED(cublasSgetrfBatched)
NANOBLAS_UNSUPPORTED(cublasSgetrsBatched)
NANOBLAS_UNSUPPORTED(cublasZdotc_v2)
NANOBLAS_UNSUPPORTED(cublasZdotu_v2)
NANOBLAS_UNSUPPORTED(cublasZgelsBatched)
NANOBLAS_UNSUPPORTED(cublasZgemmStridedBatched)
NANOBLAS_UNSUPPORTED(cublasZgemm_v2)
NANOBLAS_UNSUPPORTED(cublasZgemv_v2)
NANOBLAS_UNSUPPORTED(cublasZgeqrfBatched)
NANOBLAS_UNSUPPORTED(cublasZgetrfBatched)
NANOBLAS_UNSUPPORTED(cublasZgetrsBatched)
NANOBLAS_UNSUPPORTED(cublasZtrsmBatched)
NANOBLAS_UNSUPPORTED(cublasZtrsm_v2)
#ifdef __cplusplus
}
#endif
