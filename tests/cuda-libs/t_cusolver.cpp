#include <cuda_runtime.h>
#include <cusolverDn.h>
#include <cstdio>
#include <vector>
#include <cmath>
#define CK(x) do{ int r=(x); if(r!=0){ printf("FAIL %s (%d)\n",#x,r); return 1;} }while(0)
int main(){
  const int n=64; std::vector<float> A(n*n),b(n),x0(n); for(int i=0;i<n;i++){ for(int j=0;j<n;j++) A[i+j*n]=(i==j?n:0)+sinf(i*3+j*5); x0[i]=cosf(i); }
  for(int i=0;i<n;i++){ b[i]=0; for(int j=0;j<n;j++) b[i]+=A[i+j*n]*x0[j]; }
  cusolverDnHandle_t h; CK(cusolverDnCreate(&h)); float*dA,*dB,*w; int*piv,*info; CK(cudaMalloc(&dA,n*n*4)); CK(cudaMalloc(&dB,n*4)); CK(cudaMalloc(&piv,n*4)); CK(cudaMalloc(&info,4));
  cudaMemcpy(dA,A.data(),n*n*4,cudaMemcpyHostToDevice); cudaMemcpy(dB,b.data(),n*4,cudaMemcpyHostToDevice);
  int lw=0; CK(cusolverDnSgetrf_bufferSize(h,n,n,dA,n,&lw)); CK(cudaMalloc(&w,lw*4));
  CK(cusolverDnSgetrf(h,n,n,dA,n,w,piv,info)); CK(cusolverDnSgetrs(h,CUBLAS_OP_N,n,1,dA,n,piv,dB,n,info)); CK(cudaDeviceSynchronize());
  std::vector<float> x(n); cudaMemcpy(x.data(),dB,n*4,cudaMemcpyDeviceToHost); double e=0; for(int i=0;i<n;i++) e=fmax(e,fabs(x[i]-x0[i]));
  printf("LU solve n=%d: max abs error %.3e\n",n,e); bool ok=e<1e-3; printf("%s\n",ok?"CUSOLVER PASS":"CUSOLVER FAIL"); return ok?0:1; }
