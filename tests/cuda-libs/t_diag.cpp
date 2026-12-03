#include <cuda_runtime.h>
#include <curand.h>
#include <cstdio>
#include <vector>
int main(){
  int v=0; cudaError_t e;
  e=cudaDeviceGetAttribute(&v,cudaDevAttrMemoryPoolsSupported,0); printf("MemoryPoolsSupported: %d (%s)\n",v,cudaGetErrorString(e));
  e=cudaDeviceGetAttribute(&v,cudaDevAttrConcurrentManagedAccess,0); printf("ConcurrentManagedAccess: %d\n",v);
  e=cudaDeviceGetAttribute(&v,cudaDevAttrManagedMemory,0); printf("ManagedMemory: %d\n",v);
  void*p=0; cudaStream_t s; cudaStreamCreate(&s);
  e=cudaMallocAsync(&p,1024,s); printf("cudaMallocAsync: %s\n",cudaGetErrorString(e)); if(!e){ e=cudaFreeAsync(p,s); printf("cudaFreeAsync: %s\n",cudaGetErrorString(e)); cudaStreamSynchronize(s);} cudaGetLastError();
  void*m=0; e=cudaMallocManaged(&m,1024); printf("cudaMallocManaged: %s\n",cudaGetErrorString(e)); cudaGetLastError();
  void*h=0; e=cudaHostAlloc(&h,1024,cudaHostAllocMapped); printf("cudaHostAlloc mapped: %s\n",cudaGetErrorString(e)); cudaGetLastError();
  int types[]={CURAND_RNG_PSEUDO_XORWOW,CURAND_RNG_PSEUDO_MRG32K3A,CURAND_RNG_PSEUDO_MTGP32,CURAND_RNG_PSEUDO_PHILOX4_32_10,CURAND_RNG_QUASI_SOBOL32};
  const char*nm[]={"XORWOW","MRG32K3A","MTGP32","PHILOX4_32_10","SOBOL32"}; float*d; cudaMalloc(&d,1<<20);
  for(int i=0;i<5;i++){ curandGenerator_t g; int r=curandCreateGenerator(&g,(curandRngType_t)types[i]); if(r){printf("%s: create %d\n",nm[i],r);continue;}
    if(i<4) curandSetPseudoRandomGeneratorSeed(g,1); r=curandGenerateUniform(g,d,1<<18); e=cudaDeviceSynchronize(); printf("%s: generate %d, cuda: %s / %s\n",nm[i],r,cudaGetErrorString(e),cudaGetErrorString(cudaGetLastError())); curandDestroyGenerator(g); }
  return 0; }
