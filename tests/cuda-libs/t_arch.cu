#include <cstdio>
__global__ void k(float*x,int n){ int i=blockIdx.x*blockDim.x+threadIdx.x; if(i<n) x[i]=i*2.0f+1.0f; }
int main(){ int n=1024; float*d; cudaMalloc(&d,n*4); cudaMemset(d,0,n*4); k<<<n/128,128>>>(d,n); cudaError_t e1=cudaGetLastError(); cudaError_t e2=cudaDeviceSynchronize();
  float h[1024]; cudaMemcpy(h,d,n*4,cudaMemcpyDeviceToHost); printf("launch: %s, sync: %s, h[10]=%.0f (21 expected)\n",cudaGetErrorString(e1),cudaGetErrorString(e2),h[10]); return h[10]==21.0f?0:1; }
