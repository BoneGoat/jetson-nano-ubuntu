#include <vulkan/vulkan.h>
#include <stdio.h>
int main(){VkInstanceCreateInfo ci={VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};VkInstance i;VkResult r=vkCreateInstance(&ci,0,&i);printf("instance %d\n",r);if(r)return 1;
uint32_t n=0;r=vkEnumeratePhysicalDevices(i,&n,0);printf("enum %d n=%u\n",r,n);VkPhysicalDevice d[8];if(n>8)n=8;vkEnumeratePhysicalDevices(i,&n,d);
for(uint32_t k=0;k<n;k++){VkPhysicalDeviceProperties p;vkGetPhysicalDeviceProperties(d[k],&p);printf("dev %u: %s type=%d api=%u.%u.%u drv=0x%x vendor=0x%x\n",k,p.deviceName,p.deviceType,VK_VERSION_MAJOR(p.apiVersion),VK_VERSION_MINOR(p.apiVersion),VK_VERSION_PATCH(p.apiVersion),p.driverVersion,p.vendorID);
VkPhysicalDeviceMemoryProperties m;vkGetPhysicalDeviceMemoryProperties(d[k],&m);for(uint32_t h=0;h<m.memoryHeapCount;h++)printf(" heap %u: %llu MiB flags=%x\n",h,(unsigned long long)m.memoryHeaps[h].size>>20,m.memoryHeaps[h].flags);
uint32_t q=0;vkGetPhysicalDeviceQueueFamilyProperties(d[k],&q,0);VkQueueFamilyProperties qp[8];if(q>8)q=8;vkGetPhysicalDeviceQueueFamilyProperties(d[k],&q,qp);for(uint32_t j=0;j<q;j++)printf(" queue %u flags=%x count=%u\n",j,qp[j].queueFlags,qp[j].queueCount);
float pr=1;VkDeviceQueueCreateInfo qc={VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO};qc.queueCount=1;qc.pQueuePriorities=&pr;VkDeviceCreateInfo dc={VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO};dc.queueCreateInfoCount=1;dc.pQueueCreateInfos=&qc;VkDevice dev;r=vkCreateDevice(d[k],&dc,0,&dev);printf(" vkCreateDevice %d\n",r);}
return 0;}
