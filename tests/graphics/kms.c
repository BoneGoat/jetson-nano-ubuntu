
// GL render on the GPU (nvgpu) -> display on tegra-drm. mode "dmabuf": export the GL texture as dma-buf and
// scan it out; mode "copy": glReadPixels into a dumb buffer. Needs root (DRM master).
#define _GNU_SOURCE
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>
#include <GLES2/gl2ext.h>
#include <xf86drm.h>
#include <xf86drmMode.h>
#include <drm_fourcc.h>
#include <fcntl.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/mman.h>
static double now(){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec+t.tv_nsec*1e-9;}
#define W 1280
#define H 720
static void draw(int f){ // moving bar + colour bands, GLES2 scissor clears (no shaders needed)
  glDisable(GL_SCISSOR_TEST);glClearColor(0.1f,0.1f,0.3f,1);glClear(GL_COLOR_BUFFER_BIT);glEnable(GL_SCISSOR_TEST);
  float c[4][3]={{1,0,0},{0,1,0},{0,0,1},{1,1,1}};
  for(int i=0;i<4;i++){glScissor(i*W/4,0,W/4,H/3);glClearColor(c[i][0],c[i][1],c[i][2],1);glClear(GL_COLOR_BUFFER_BIT);}
  glScissor((f*8)%(W-100),H/2,100,100);glClearColor(1,0.8f,0,1);glClear(GL_COLOR_BUFFER_BIT);}
int main(int argc,char**argv){
  int dmabuf=argc>1&&!strcmp(argv[1],"dmabuf");int imp=argc>1&&!strcmp(argv[1],"import");int frames=argc>2?atoi(argv[2]):300;
  PFNEGLQUERYDEVICESEXTPROC qd=(void*)eglGetProcAddress("eglQueryDevicesEXT");
  PFNEGLGETPLATFORMDISPLAYEXTPROC gpd=(void*)eglGetProcAddress("eglGetPlatformDisplayEXT");
  EGLDeviceEXT devs[8];EGLint n;qd(8,devs,&n);
  EGLDisplay d=gpd(EGL_PLATFORM_DEVICE_EXT,devs[0],0);EGLint M,m;if(!eglInitialize(d,&M,&m)){printf("eglInitialize fail\n");return 1;}
  eglBindAPI(EGL_OPENGL_ES_API);
  EGLint xa[]={EGL_CONTEXT_CLIENT_VERSION,2,EGL_NONE};
  EGLContext x=eglCreateContext(d,EGL_NO_CONFIG_KHR,EGL_NO_CONTEXT,xa);
  if(!eglMakeCurrent(d,EGL_NO_SURFACE,EGL_NO_SURFACE,x)){printf("makecurrent fail 0x%x\n",eglGetError());return 1;}
  printf("GL: %s\n",glGetString(GL_RENDERER));
  GLuint tex,fbo;glGenTextures(1,&tex);glBindTexture(GL_TEXTURE_2D,tex);
  int fd=open("/dev/dri/card0",O_RDWR);if(fd<0){perror("open card0");return 1;}
  uint32_t dfb=0;
  if(imp){
    struct drm_mode_create_dumb cd={.width=W,.height=H,.bpp=32};drmIoctl(fd,DRM_IOCTL_MODE_CREATE_DUMB,&cd);
    int pfd=-1;int e=drmPrimeHandleToFD(fd,cd.handle,DRM_CLOEXEC,&pfd);printf("dumb handle=%u pitch=%u prime fd=%d (%d)\n",cd.handle,cd.pitch,pfd,e);
    drmModeAddFB2(fd,W,H,DRM_FORMAT_ABGR8888,(uint32_t[4]){cd.handle},(uint32_t[4]){cd.pitch},(uint32_t[4]){0},&dfb,0);
    EGLint at[]={EGL_WIDTH,W,EGL_HEIGHT,H,EGL_LINUX_DRM_FOURCC_EXT,DRM_FORMAT_ABGR8888,EGL_DMA_BUF_PLANE0_FD_EXT,pfd,EGL_DMA_BUF_PLANE0_OFFSET_EXT,0,EGL_DMA_BUF_PLANE0_PITCH_EXT,(EGLint)cd.pitch,EGL_NONE};
    PFNEGLCREATEIMAGEKHRPROC ci=(void*)eglGetProcAddress("eglCreateImageKHR");
    EGLImageKHR img=ci(d,EGL_NO_CONTEXT,EGL_LINUX_DMA_BUF_EXT,0,at);printf("eglCreateImage(dma_buf import)=%p err=0x%x\n",img,eglGetError());if(!img)return 2;
    PFNGLEGLIMAGETARGETRENDERBUFFERSTORAGEOESPROC tr=(void*)eglGetProcAddress("glEGLImageTargetRenderbufferStorageOES");
    GLuint rb;glGenRenderbuffers(1,&rb);glBindRenderbuffer(GL_RENDERBUFFER,rb);tr(GL_RENDERBUFFER,img);printf("glEGLImageTargetRenderbufferStorageOES glerr=0x%x ptr=%p\n",glGetError(),tr);
    glGenFramebuffers(1,&fbo);glBindFramebuffer(GL_FRAMEBUFFER,fbo);glFramebufferRenderbuffer(GL_FRAMEBUFFER,GL_COLOR_ATTACHMENT0,GL_RENDERBUFFER,rb);
  } else glTexImage2D(GL_TEXTURE_2D,0,GL_RGBA,W,H,0,GL_RGBA,GL_UNSIGNED_BYTE,0);
  if(!imp){glGenFramebuffers(1,&fbo);glBindFramebuffer(GL_FRAMEBUFFER,fbo);glFramebufferTexture2D(GL_FRAMEBUFFER,GL_COLOR_ATTACHMENT0,GL_TEXTURE_2D,tex,0);}
  printf("fbo status 0x%x\n",glCheckFramebufferStatus(GL_FRAMEBUFFER));glViewport(0,0,W,H);
  drmModeRes*r=drmModeGetResources(fd);drmModeConnector*cn=0;
  for(int i=0;i<r->count_connectors;i++){cn=drmModeGetConnector(fd,r->connectors[i]);if(cn->connection==DRM_MODE_CONNECTED)break;cn=0;}
  if(!cn){printf("no connected connector\n");return 1;}
  drmModeModeInfo mode=cn->modes[0];for(int i=0;i<cn->count_modes;i++)if(cn->modes[i].hdisplay==W&&cn->modes[i].vdisplay==H){mode=cn->modes[i];break;}
  uint32_t crtc=r->crtcs[0];drmModeEncoder*en=drmModeGetEncoder(fd,cn->encoders[0]);if(en&&en->crtc_id)crtc=en->crtc_id;
  printf("connector %u crtc %u mode %dx%d\n",cn->connector_id,crtc,mode.hdisplay,mode.vdisplay);
  uint32_t fb=dfb;void*map=0;uint32_t pitch=0;
  if(imp){draw(0);glFinish();printf("fbo status 0x%x glerr=0x%x\n",glCheckFramebufferStatus(GL_FRAMEBUFFER),glGetError());}
  else if(dmabuf){
    PFNEGLCREATEIMAGEKHRPROC ci=(void*)eglGetProcAddress("eglCreateImageKHR");
    PFNEGLEXPORTDMABUFIMAGEQUERYMESAPROC qq=(void*)eglGetProcAddress("eglExportDMABUFImageQueryMESA");
    PFNEGLEXPORTDMABUFIMAGEMESAPROC ex=(void*)eglGetProcAddress("eglExportDMABUFImageMESA");
    draw(0);glFinish();
    EGLImageKHR img=ci(d,x,EGL_GL_TEXTURE_2D_KHR,(EGLClientBuffer)(uintptr_t)tex,0);printf("eglCreateImage=%p err=0x%x\n",img,eglGetError());
    int fourcc,np;EGLuint64KHR mods[4];if(!qq||!qq(d,img,&fourcc,&np,mods)){printf("export query fail 0x%x\n",eglGetError());return 1;}
    printf("export: fourcc=%.4s planes=%d modifier=0x%llx\n",(char*)&fourcc,np,(unsigned long long)mods[0]);
    int fds[4];EGLint st[4],off[4];if(!ex(d,img,fds,st,off)){printf("export fail 0x%x\n",eglGetError());return 1;}
    printf("dmabuf fd=%d stride=%d offset=%d\n",fds[0],st[0],off[0]);
    uint32_t h;int e=drmPrimeFDToHandle(fd,fds[0],&h);printf("drmPrimeFDToHandle=%d handle=%u errno=%d(%s)\n",e,h,errno,strerror(errno));if(e)return 2;
    uint32_t hs[4]={h},ps[4]={st[0]},os[4]={off[0]};uint64_t md[4]={mods[0]};
    e=drmModeAddFB2WithModifiers(fd,W,H,fourcc,hs,ps,os,md,&fb,DRM_MODE_FB_MODIFIERS);
    if(e){printf("AddFB2WithModifiers=%d (%s); retry without modifiers\n",e,strerror(errno));e=drmModeAddFB2(fd,W,H,fourcc,hs,ps,os,&fb,0);}
    printf("AddFB2=%d fb=%u (%s)\n",e,fb,e?strerror(errno):"ok");if(e)return 3;
  } else {
    struct drm_mode_create_dumb cd={.width=W,.height=H,.bpp=32};drmIoctl(fd,DRM_IOCTL_MODE_CREATE_DUMB,&cd);pitch=cd.pitch;
    drmModeAddFB(fd,W,H,24,32,pitch,cd.handle,&fb);struct drm_mode_map_dumb md={.handle=cd.handle};drmIoctl(fd,DRM_IOCTL_MODE_MAP_DUMB,&md);
    map=mmap(0,cd.size,PROT_READ|PROT_WRITE,MAP_SHARED,fd,md.offset);printf("dumb fb=%u pitch=%u map=%p\n",fb,pitch,map);
  }
  int e=drmModeSetCrtc(fd,crtc,fb,0,0,&cn->connector_id,1,&mode);printf("drmModeSetCrtc=%d (%s)\n",e,e?strerror(errno):"ok");if(e)return 4;
  double t0=now();
  for(int f=0;f<frames;f++){draw(f);
    if(!dmabuf&&!imp){static unsigned char*buf;if(!buf)buf=malloc(W*H*4);glReadPixels(0,0,W,H,GL_RGBA,GL_UNSIGNED_BYTE,buf);
      for(int y=0;y<H;y++){unsigned char*s=buf+(size_t)(H-1-y)*W*4,*dd=(unsigned char*)map+(size_t)y*pitch;for(int xx=0;xx<W;xx++){dd[xx*4]=s[xx*4+2];dd[xx*4+1]=s[xx*4+1];dd[xx*4+2]=s[xx*4];dd[xx*4+3]=255;}}}
    else glFinish();
  }
  glFinish();double t=now()-t0;printf("%d frames in %.2f s = %.1f fps (%s)\n",frames,t,frames/t,imp?"import":dmabuf?"dmabuf":"copy");
  sleep(argc>3?atoi(argv[3]):10);return 0;}
