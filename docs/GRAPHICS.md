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

**Not tested:** Vulkan graphics pipelines (also no Vulkan display test), and rendering, performance, shader-heavy applications, X11/Wayland.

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

### Display experiments (2026-12-03, **no monitor connected**, so only return codes and timings, nothing seen on screen)

`tests/graphics/kms.c` renders with OpenGL ES on the GPU and tries three ways to hand the picture to `tegra-drm`
(raw output in [results/graphics-test.txt](results/graphics-test.txt)):

| Way | Result |
|---|---|
| Render, `glReadPixels`, CPU copy into a dumb buffer, `drmModeSetCrtc` | **works** (all calls succeed), 27 fps at 1280x720 with an unoptimised copy loop. Not verified on a screen |
| Export the GL texture as a dma-buf, import it into `tegra-drm`, scan it out (zero copy) | export, PRIME import and `AddFB2` succeed, **`drmModeSetCrtc` fails with EINVAL**: the GPU picked the NVIDIA block-linear modifier `0x3000000008db014`, whose kind (0xdb) is a *compressed* one the display cannot read. The display accepts linear and block-linear kinds 0 and 254 (`modetest -p`) |
| Allocate the buffer in `tegra-drm`, import it into EGL, render into it | `eglCreateImage` succeeds, but binding it as texture or renderbuffer gives `GL_INVALID_OPERATION`: the GPU driver does not render into it |

So **display output is possible through a CPU copy; zero copy is not yet**. The one untried zero-copy route: create
the image in Vulkan with `VK_EXT_image_drm_format_modifier`, restricting the modifier list to what the display
accepts (linear or kind 0/254), export it with `VK_EXT_external_memory_dma_buf`, and scan that out. The GPU may or may not
be able to render in those layouts. The alternative, Mesa's `nouveau` (NVK) driver, would replace nvgpu (no CUDA) and
is untested.

A desktop or compositor on top of this would also need either a custom EGL/Wayland integration or a way to
hand frames to `tegra-drm` per frame; nothing like that exists here yet.

## Try it

    sudo apt install libvulkan-dev libegl-dev libgles-dev glslang-tools gcc
    cd tests/graphics
    gcc egl.c -o egl -lEGL -lGLESv2 && ./egl
    gcc egl_gl.c -o egl_gl -lEGL -lGL && ./egl_gl
    glslangValidator -V add.comp -o add.spv
    gcc vkdev.c -o vkdev -lvulkan && ./vkdev
    gcc vkc.c -o vkc -lvulkan && ./vkc      # run in the directory holding add.spv
    sudo apt install libdrm-dev && gcc kms.c -o kms $(pkg-config --cflags --libs libdrm) -lEGL -lGLESv2
    sudo ./kms copy 300 10                  # copy | dmabuf | import; frames, seconds to hold the picture

`egl.c` uses the first EGL device; if it picks Mesa's, `init fail` is printed and `EGL_PLATFORM_DEVICE` index 0 must be
changed. The `nvdc: failed to open '/dev/tegra_dc_ctrl'` lines on stderr are expected.
