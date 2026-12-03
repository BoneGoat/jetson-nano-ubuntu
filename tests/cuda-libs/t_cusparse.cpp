#include <cuda_runtime.h>
#include <cusparse.h>
#include <cstdio>
#include <vector>
#include <cmath>
#define CK(x) do{ int r=(x); if(r!=0){ printf("FAIL %s (%d)\n",#x,r); return 1;} }while(0)
int main(){
  const int n=2000; std::vector<int> rp(n+1),ci; std::vector<float> v,x(n),y(n,0),ref(n,0);
  for(int i=0;i<n;i++){ rp[i]=ci.size(); for(int j=i-2;j<=i+2;j++) if(j>=0&&j<n){ ci.push_back(j); v.push_back(1.0f/(1+abs(i-j))+0.01f*(i%7)); } x[i]=sinf(i); } rp[n]=ci.size();
  for(int i=0;i<n;i++) for(int k=rp[i];k<rp[i+1];k++) ref[i]+=v[k]*x[ci[k]];
  int nnz=ci.size(); int*drp,*dci; float*dv,*dx,*dy; CK(cudaMalloc(&drp,(n+1)*4)); CK(cudaMalloc(&dci,nnz*4)); CK(cudaMalloc(&dv,nnz*4)); CK(cudaMalloc(&dx,n*4)); CK(cudaMalloc(&dy,n*4));
  cudaMemcpy(drp,rp.data(),(n+1)*4,cudaMemcpyHostToDevice); cudaMemcpy(dci,ci.data(),nnz*4,cudaMemcpyHostToDevice); cudaMemcpy(dv,v.data(),nnz*4,cudaMemcpyHostToDevice); cudaMemcpy(dx,x.data(),n*4,cudaMemcpyHostToDevice); cudaMemset(dy,0,n*4);
  cusparseHandle_t h; CK(cusparseCreate(&h)); cusparseSpMatDescr_t A; cusparseDnVecDescr_t X,Y;
  CK(cusparseCreateCsr(&A,n,n,nnz,drp,dci,dv,CUSPARSE_INDEX_32I,CUSPARSE_INDEX_32I,CUSPARSE_INDEX_BASE_ZERO,CUDA_R_32F));
  CK(cusparseCreateDnVec(&X,n,dx,CUDA_R_32F)); CK(cusparseCreateDnVec(&Y,n,dy,CUDA_R_32F));
  float a=1,b=0; size_t sz=0; CK(cusparseSpMV_bufferSize(h,CUSPARSE_OPERATION_NON_TRANSPOSE,&a,A,X,&b,Y,CUDA_R_32F,CUSPARSE_SPMV_ALG_DEFAULT,&sz)); void*buf; CK(cudaMalloc(&buf,sz?sz:1));
  CK(cusparseSpMV(h,CUSPARSE_OPERATION_NON_TRANSPOSE,&a,A,X,&b,Y,CUDA_R_32F,CUSPARSE_SPMV_ALG_DEFAULT,buf)); CK(cudaDeviceSynchronize());
  cudaMemcpy(y.data(),dy,n*4,cudaMemcpyDeviceToHost); double e=0; for(int i=0;i<n;i++) e=fmax(e,fabs(y[i]-ref[i]));
  printf("CSR SpMV n=%d nnz=%d: max abs error %.3e\n",n,nnz,e); bool ok=e<1e-4; printf("%s\n",ok?"CUSPARSE PASS":"CUSPARSE FAIL"); return ok?0:1; }
