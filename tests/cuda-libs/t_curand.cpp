#include <cuda_runtime.h>
#include <curand.h>
#include <cstdio>
#include <vector>
#include <cmath>
#define CK(x) do{ if((x)!=0){ printf("FAIL %s (%d)\n",#x,(int)(x)); return 1;} }while(0)
int main(){
  const size_t n=1<<20; float*d; CK(cudaMalloc(&d,n*4));
  curandGenerator_t g; CK(curandCreateGenerator(&g,CURAND_RNG_PSEUDO_DEFAULT)); CK(curandSetPseudoRandomGeneratorSeed(g,1234));
  CK(curandGenerateUniform(g,d,n)); std::vector<float> h(n); CK(cudaMemcpy(h.data(),d,n*4,cudaMemcpyDeviceToHost));
  double m=0,s=0,mn=1e9,mx=-1e9; for(float v:h){m+=v;mn=fmin(mn,v);mx=fmax(mx,v);} m/=n; for(float v:h)s+=(v-m)*(v-m); s=sqrt(s/n);
  printf("uniform: mean %.4f (0.5) std %.4f (0.2887) min %.6f max %.6f\n",m,s,mn,mx);
  CK(curandGenerateNormal(g,d,n,0.f,1.f)); CK(cudaMemcpy(h.data(),d,n*4,cudaMemcpyDeviceToHost));
  m=0; for(float v:h)m+=v; m/=n; s=0; for(float v:h)s+=(v-m)*(v-m); s=sqrt(s/n); printf("normal: mean %.4f (0) std %.4f (1)\n",m,s);
  bool ok = fabs(m)<0.01&&fabs(s-1)<0.01; printf("%s\n", ok?"CURAND PASS":"CURAND FAIL"); return ok?0:1; }
