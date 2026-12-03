#include <cuda_runtime.h>
#include <cudnn.h>
#include <cstdio>
#include <vector>
#include <cmath>
#define CD(x) do{ cudnnStatus_t r=(x); if(r!=CUDNN_STATUS_SUCCESS){ printf("FAIL %s: %s\n",#x,cudnnGetErrorString(r)); return 1;} }while(0)
int main(){
  printf("cudnn version %zu\n",cudnnGetVersion());
  cudnnHandle_t h; CD(cudnnCreate(&h));
  const int N=1,C=3,H=8,W=8,K=4,R=3,S=3;
  cudnnTensorDescriptor_t xd,yd; cudnnFilterDescriptor_t wd; cudnnConvolutionDescriptor_t cd;
  CD(cudnnCreateTensorDescriptor(&xd)); CD(cudnnSetTensor4dDescriptor(xd,CUDNN_TENSOR_NCHW,CUDNN_DATA_FLOAT,N,C,H,W));
  CD(cudnnCreateFilterDescriptor(&wd)); CD(cudnnSetFilter4dDescriptor(wd,CUDNN_DATA_FLOAT,CUDNN_TENSOR_NCHW,K,C,R,S));
  CD(cudnnCreateConvolutionDescriptor(&cd)); CD(cudnnSetConvolution2dDescriptor(cd,1,1,1,1,1,1,CUDNN_CROSS_CORRELATION,CUDNN_DATA_FLOAT));
  int on,oc,oh,ow; CD(cudnnGetConvolution2dForwardOutputDim(cd,xd,wd,&on,&oc,&oh,&ow));
  CD(cudnnCreateTensorDescriptor(&yd)); CD(cudnnSetTensor4dDescriptor(yd,CUDNN_TENSOR_NCHW,CUDNN_DATA_FLOAT,on,oc,oh,ow));
  std::vector<float> x(N*C*H*W),w(K*C*R*S),y(on*oc*oh*ow),ref(y.size(),0);
  for(size_t i=0;i<x.size();i++) x[i]=sinf(i*0.37f); for(size_t i=0;i<w.size();i++) w[i]=cosf(i*0.21f);
  for(int k=0;k<K;k++)for(int i=0;i<oh;i++)for(int j=0;j<ow;j++){ float a=0; for(int c=0;c<C;c++)for(int r=0;r<R;r++)for(int s=0;s<S;s++){ int ii=i+r-1,jj=j+s-1; if(ii>=0&&ii<H&&jj>=0&&jj<W) a+=x[(c*H+ii)*W+jj]*w[((k*C+c)*R+r)*S+s]; } ref[(k*oh+i)*ow+j]=a; }
  float*dx,*dw,*dy; cudaMalloc(&dx,x.size()*4); cudaMalloc(&dw,w.size()*4); cudaMalloc(&dy,y.size()*4);
  cudaMemcpy(dx,x.data(),x.size()*4,cudaMemcpyHostToDevice); cudaMemcpy(dw,w.data(),w.size()*4,cudaMemcpyHostToDevice);
  cudnnConvolutionFwdAlgo_t algos[]={CUDNN_CONVOLUTION_FWD_ALGO_IMPLICIT_GEMM,CUDNN_CONVOLUTION_FWD_ALGO_IMPLICIT_PRECOMP_GEMM,CUDNN_CONVOLUTION_FWD_ALGO_GEMM};
  const char*nm[]={"IMPLICIT_GEMM","IMPLICIT_PRECOMP_GEMM","GEMM"}; int pass=0;
  for(int a=0;a<3;a++){ size_t ws=0; cudnnStatus_t r=cudnnGetConvolutionForwardWorkspaceSize(h,xd,wd,cd,yd,algos[a],&ws); if(r){printf("%s: workspace query: %s\n",nm[a],cudnnGetErrorString(r));continue;}
    void*wsp=0; if(ws) cudaMalloc(&wsp,ws); float al=1,be=0; r=cudnnConvolutionForward(h,&al,xd,dx,wd,dw,cd,algos[a],wsp,ws,&be,yd,dy); cudaError_t e=cudaDeviceSynchronize();
    if(r){printf("%s: forward: %s (cuda %s)\n",nm[a],cudnnGetErrorString(r),cudaGetErrorString(e));continue;}
    cudaMemcpy(y.data(),dy,y.size()*4,cudaMemcpyDeviceToHost); double er=0; for(size_t i=0;i<y.size();i++) er=fmax(er,fabs(y[i]-ref[i])); printf("%s: max abs error %.3e\n",nm[a],er); if(er<1e-3) pass++; }
  printf("%s\n",pass?"CUDNN PASS":"CUDNN FAIL"); return pass?0:1; }
