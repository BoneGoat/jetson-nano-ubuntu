#include <cuda_runtime.h>
#include <cufft.h>
#include <cstdio>
#include <vector>
#include <cmath>
#include <complex>
#define CK(x) do{ int r=(x); if(r!=0){ printf("FAIL %s (%d)\n",#x,r); return 1;} }while(0)
int main(){
  const int N=1000; // non power of two on purpose
  std::vector<cufftComplex> in(N); for(int i=0;i<N;i++){ in[i].x=cosf(2*M_PI*37*i/N)+0.5f*cosf(2*M_PI*120*i/N); in[i].y=0; }
  cufftComplex*d; CK(cudaMalloc(&d,N*sizeof(cufftComplex))); CK(cudaMemcpy(d,in.data(),N*sizeof(cufftComplex),cudaMemcpyHostToDevice));
  cufftHandle p; CK(cufftPlan1d(&p,N,CUFFT_C2C,1)); CK(cufftExecC2C(p,d,d,CUFFT_FORWARD)); CK(cudaDeviceSynchronize());
  std::vector<cufftComplex> out(N); CK(cudaMemcpy(out.data(),d,N*sizeof(cufftComplex),cudaMemcpyDeviceToHost));
  double maxerr=0; for(int k=0;k<N;k++){ std::complex<double> s=0; for(int i=0;i<N;i++) s+=std::complex<double>(in[i].x,0)*std::polar(1.0,-2*M_PI*k*i/N);
    maxerr=fmax(maxerr,std::abs(s-std::complex<double>(out[k].x,out[k].y))); }
  printf("C2C N=%d: max abs error vs direct DFT %.3e, |X[37]|=%.1f (500) |X[120]|=%.1f (250)\n",N,maxerr,hypot(out[37].x,out[37].y),hypot(out[120].x,out[120].y));
  bool ok=maxerr<1e-2; printf("%s\n",ok?"CUFFT PASS":"CUFFT FAIL"); return ok?0:1; }
