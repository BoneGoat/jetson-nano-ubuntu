# OpenGL, OpenGL ES and Vulkan

**Status (tested on one A02 board, 2026-12-03):** the GPU runs **OpenGL 4.6, OpenGL ES 3.2 and Vulkan 1.3
off-screen**, using NVIDIA's userspace from L4T R36.4.7 on the nvgpu driver. **Nothing can be shown on the HDMI
output with it yet.** Raw output: [results/graphics-test.txt](results/graphics-test.txt); programs: `tests/graphics/`.

| Test | Result |
|---|---|
| EGL + OpenGL ES 2 context on a pbuffer, clear and read back | `GL_VERSION OpenGL ES 3.2 NVIDIA 540.4.0`, renderer `NVIDIA Tegra X1 (nvgpu)`, pixel correct |
| Same with `EGL_OPENGL_API` | `4.6.0 NVIDIA 540.4.0`, pixel correct |
| Vulkan instance, device, queues | `NVIDIA Tegra X1 (nvgpu)`, Vulkan 1.3.251, graphics+compute queue, 3.8 GB heap |
| Vulkan compute (SPIR-V shader, 4M floats) | all results correct |

**Not tested:** Vulkan graphics pipelines and rendering, performance, shader-heavy applications, X11/Wayland.

## How it is enabled in the image

* Libraries: `/usr/lib/nvidia-l4t` (from `nvidia-l4t-3d-core`), as before.
* `/usr/share/glvnd/egl_vendor.d/10_nvidia.json` makes GLVND pick `libEGL_nvidia.so.0` (before Mesa's `50_mesa.json`).
* `/usr/share/vulkan/icd.d/nvidia_icd.json` names **`libEGL_nvidia.so.0`**. NVIDIA's own file names
  `libGLX_nvidia.so.0`, which exports `vk_icdGetInstanceProcAddr` but returns no `vkCreateInstance` here; the
  EGL library exports a working one. The Vulkan loader then lists the GPU and Mesa's llvmpipe (CPU).
* The image installs `libegl1 libgles2 libgl1 libvulkan1` (GLVND and the Vulkan loader). For development add
  `libvulkan-dev libegl-dev libgles-dev`; `vulkan-tools` and `glslang-tools` are handy.

The JSON files were tested by hand on the running board; **an image built with them has not been booted yet.**

## Display: why nothing is shown

NVIDIA's display code opens `/dev/tegra_dc_ctrl`, the display driver of NVIDIA's old kernel, which mainline does not
have. The HDMI output here is the mainline `tegra-drm` driver. So Vulkan `VK_KHR_display`, EGL window/stream surfaces,
NVIDIA's X driver and `vulkaninfo` (which enumerates display planes) fail with `failed to open '/dev/tegra_dc_ctrl'`.
Rendering to pbuffers, EGL surfaceless contexts and Vulkan offscreen work.

Possible ways to put pixels on the screen, **none tried**: render off-screen, read back, and copy into a `tegra-drm`
dumb buffer (CPU copy, costs speed); or find out whether a buffer can be shared between nvmap and `tegra-drm`.
The alternative, Mesa's `nouveau` (NVK) driver, would replace nvgpu (no CUDA) and is untested.

## Try it

    sudo apt install libvulkan-dev libegl-dev libgles-dev glslang-tools gcc
    cd tests/graphics
    gcc egl.c -o egl -lEGL -lGLESv2 && ./egl
    gcc egl_gl.c -o egl_gl -lEGL -lGL && ./egl_gl
    glslangValidator -V add.comp -o add.spv
    gcc vkdev.c -o vkdev -lvulkan && ./vkdev
    gcc vkc.c -o vkc -lvulkan && ./vkc      # run in the directory holding add.spv

`egl.c` uses the first EGL device; if it picks Mesa's, `init fail` is printed and `EGL_PLATFORM_DEVICE` index 0 must be
changed. The `nvdc: failed to open '/dev/tegra_dc_ctrl'` lines on stderr are expected.
