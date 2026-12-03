#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>
#include <stdio.h>
#include <stdlib.h>
int main(){
 PFNEGLQUERYDEVICESEXTPROC qd=(void*)eglGetProcAddress("eglQueryDevicesEXT");
 PFNEGLGETPLATFORMDISPLAYEXTPROC gpd=(void*)eglGetProcAddress("eglGetPlatformDisplayEXT");
 printf("qd=%p gpd=%p\n",qd,gpd);
 EGLDeviceEXT devs[8];EGLint n=0;if(qd)qd(8,devs,&n);printf("devices=%d\n",n);
 EGLDisplay d= n? gpd(EGL_PLATFORM_DEVICE_EXT,devs[0],0): eglGetDisplay(EGL_DEFAULT_DISPLAY);
 EGLint M,m;if(!eglInitialize(d,&M,&m)){printf("init fail 0x%x\n",eglGetError());return 1;}
 printf("EGL %d.%d vendor=%s\n",M,m,eglQueryString(d,EGL_VENDOR));
 eglBindAPI(EGL_OPENGL_ES_API);
 EGLint ca[]={EGL_SURFACE_TYPE,EGL_PBUFFER_BIT,EGL_RENDERABLE_TYPE,EGL_OPENGL_ES2_BIT,EGL_RED_SIZE,8,EGL_GREEN_SIZE,8,EGL_BLUE_SIZE,8,EGL_ALPHA_SIZE,8,EGL_NONE};
 EGLConfig cfg;EGLint nc;eglChooseConfig(d,ca,&cfg,1,&nc);printf("configs=%d\n",nc);
 EGLint pa[]={EGL_WIDTH,64,EGL_HEIGHT,64,EGL_NONE};EGLSurface s=eglCreatePbufferSurface(d,cfg,pa);
 EGLint xa[]={EGL_CONTEXT_CLIENT_VERSION,2,EGL_NONE};EGLContext x=eglCreateContext(d,cfg,0,xa);
 printf("ctx=%p surf=%p err=0x%x\n",x,s,eglGetError());
 if(!eglMakeCurrent(d,s,s,x)){printf("makecurrent fail 0x%x\n",eglGetError());return 1;}
 printf("GL_VENDOR=%s\nGL_RENDERER=%s\nGL_VERSION=%s\n",glGetString(GL_VENDOR),glGetString(GL_RENDERER),glGetString(GL_VERSION));
 glClearColor(1,0.5,0.25,1);glClear(GL_COLOR_BUFFER_BIT);unsigned char px[4];glReadPixels(5,5,1,1,GL_RGBA,GL_UNSIGNED_BYTE,px);printf("pixel=%d,%d,%d,%d\n",px[0],px[1],px[2],px[3]);
 return 0;}
