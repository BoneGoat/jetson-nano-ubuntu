#include <vulkan/vulkan.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define CK(x) do{VkResult r_=(x);if(r_){printf("FAIL %s = %d line %d\n",#x,r_,__LINE__);exit(1);}}while(0)
static uint32_t memtype(VkPhysicalDevice pd,uint32_t bits,VkMemoryPropertyFlags f){VkPhysicalDeviceMemoryProperties m;vkGetPhysicalDeviceMemoryProperties(pd,&m);for(uint32_t i=0;i<m.memoryTypeCount;i++)if((bits&(1u<<i))&&(m.memoryTypes[i].propertyFlags&f)==f)return i;return 0;}
int main(){
 VkInstanceCreateInfo ci={VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};VkInstance inst;CK(vkCreateInstance(&ci,0,&inst));
 uint32_t n=1;VkPhysicalDevice pd;vkEnumeratePhysicalDevices(inst,&n,&pd);
 float pr=1;VkDeviceQueueCreateInfo qc={VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,0,0,0,1,&pr};VkDeviceCreateInfo dc={VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO};dc.queueCreateInfoCount=1;dc.pQueueCreateInfos=&qc;VkDevice dev;CK(vkCreateDevice(pd,&dc,0,&dev));
 VkQueue q;vkGetDeviceQueue(dev,0,0,&q);
 const uint32_t N=1<<22;VkDeviceSize sz=N*4;
 VkBuffer buf[2];VkDeviceMemory mem[2];float*map[2];
 for(int i=0;i<2;i++){VkBufferCreateInfo bi={VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO};bi.size=sz;bi.usage=VK_BUFFER_USAGE_STORAGE_BUFFER_BIT;CK(vkCreateBuffer(dev,&bi,0,&buf[i]));VkMemoryRequirements mr;vkGetBufferMemoryRequirements(dev,buf[i],&mr);VkMemoryAllocateInfo ai={VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,0,mr.size,memtype(pd,mr.memoryTypeBits,VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT|VK_MEMORY_PROPERTY_HOST_COHERENT_BIT)};CK(vkAllocateMemory(dev,&ai,0,&mem[i]));CK(vkBindBufferMemory(dev,buf[i],mem[i],0));CK(vkMapMemory(dev,mem[i],0,sz,0,(void**)&map[i]));}
 for(uint32_t i=0;i<N;i++){map[0][i]=i;map[1][i]=-1;}
 FILE*f=fopen("add.spv","rb");fseek(f,0,SEEK_END);long l=ftell(f);rewind(f);uint32_t*code=malloc(l);fread(code,1,l,f);fclose(f);
 VkShaderModuleCreateInfo si={VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,0,0,l,code};VkShaderModule sm;CK(vkCreateShaderModule(dev,&si,0,&sm));
 VkDescriptorSetLayoutBinding b[2]={{0,VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,1,VK_SHADER_STAGE_COMPUTE_BIT,0},{1,VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,1,VK_SHADER_STAGE_COMPUTE_BIT,0}};
 VkDescriptorSetLayoutCreateInfo dl={VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,0,0,2,b};VkDescriptorSetLayout dsl;CK(vkCreateDescriptorSetLayout(dev,&dl,0,&dsl));
 VkPipelineLayoutCreateInfo pl={VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,0,0,1,&dsl};VkPipelineLayout lay;CK(vkCreatePipelineLayout(dev,&pl,0,&lay));
 VkComputePipelineCreateInfo cp={VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO};cp.stage.sType=VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO;cp.stage.stage=VK_SHADER_STAGE_COMPUTE_BIT;cp.stage.module=sm;cp.stage.pName="main";cp.layout=lay;VkPipeline pipe;CK(vkCreateComputePipelines(dev,0,1,&cp,0,&pipe));
 VkDescriptorPoolSize ps={VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,2};VkDescriptorPoolCreateInfo dp={VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,0,0,1,1,&ps};VkDescriptorPool pool;CK(vkCreateDescriptorPool(dev,&dp,0,&pool));
 VkDescriptorSetAllocateInfo da={VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,0,pool,1,&dsl};VkDescriptorSet ds;CK(vkAllocateDescriptorSets(dev,&da,&ds));
 VkDescriptorBufferInfo bi2[2]={{buf[0],0,sz},{buf[1],0,sz}};VkWriteDescriptorSet w[2];for(int i=0;i<2;i++){memset(&w[i],0,sizeof w[i]);w[i].sType=VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET;w[i].dstSet=ds;w[i].dstBinding=i;w[i].descriptorCount=1;w[i].descriptorType=VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;w[i].pBufferInfo=&bi2[i];}vkUpdateDescriptorSets(dev,2,w,0,0);
 VkCommandPoolCreateInfo cpi={VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,0,0,0};VkCommandPool cpool;CK(vkCreateCommandPool(dev,&cpi,0,&cpool));
 VkCommandBufferAllocateInfo cb={VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,0,cpool,VK_COMMAND_BUFFER_LEVEL_PRIMARY,1};VkCommandBuffer cmd;CK(vkAllocateCommandBuffers(dev,&cb,&cmd));
 VkCommandBufferBeginInfo bg={VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};vkBeginCommandBuffer(cmd,&bg);vkCmdBindPipeline(cmd,VK_PIPELINE_BIND_POINT_COMPUTE,pipe);vkCmdBindDescriptorSets(cmd,VK_PIPELINE_BIND_POINT_COMPUTE,lay,0,1,&ds,0,0);vkCmdDispatch(cmd,N/64,1,1);vkEndCommandBuffer(cmd);
 VkSubmitInfo su={VK_STRUCTURE_TYPE_SUBMIT_INFO};su.commandBufferCount=1;su.pCommandBuffers=&cmd;
 CK(vkQueueSubmit(q,1,&su,0));CK(vkQueueWaitIdle(q));
 int bad=0;for(uint32_t i=0;i<N;i++)if(map[1][i]!=i*2.0f+1.0f){if(bad++<3)printf("bad %u: %f\n",i,map[1][i]);}
 printf("compute %s (%d bad of %u)\n",bad?"FAILED":"OK",bad,N);return bad!=0;}
