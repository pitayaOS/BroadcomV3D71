# Limits

What the driver cannot do, or does not do well. Most of what it lacks is refused with an error, of the pipeline or of the command buffer.

## Speed

- A large window that is dragged on a screen of 3840 x 2160 does not move smoothly: the GPU needs longer for it than one refresh of the screen.
- On such a screen a film of 3840 x 2160 in 10 bits does not show all of its 30 pictures a second. One of 1920 x 1080 shows nearly all of them in Firefox. In Safari, where the processor draws its pages, it shows about a third.
- A film that is switched to full screen begins slowly: for 5 to 6 seconds it shows some 5 to 15 pictures a second.
- On such a screen a large window whose contents change all the time gets about 20 to 30 pictures a second under the Dock, and 30 to 60 elsewhere.
- Screen Sharing takes a good part of the GPU while somebody watches. The desktop is slower then.
- A program can be slow when it uses a shader for the first time, as it is compiled then. That holds for the desktop, too: ready-made programs for macOS's own shaders are not in this repository, see [Building.md](Building.md#ready-made-programs-optional). So the first minutes after installing are slower.
- One job at a time runs on the GPU. The window server's jobs come first, but a job that has begun is not interrupted.
- The GPU's clock always runs at the highest rate that the firmware allows.

## Metal

- The device is a Metal 2 device, with parts of Metal 3 and 4. A program that asks whether this is a Metal 3 or Metal 4 GPU hears no, and may then draw or calculate in another way.
- The families that the device does name, up to Mac2 and Apple3, promise more than it has, for example drawing into textures of 16384 pixels a side. A program that goes by the family alone can fail. One that asks for the single feature is told no where the driver lacks it.
- Ray tracing, tensors and Metal 4's own objects are missing. The chip has no unit for ray tracing.
- A shader that cannot be translated is refused with an error, in programs as in macOS's own frameworks, and what it draws or calculates is missing. Of the functions in macOS's own libraries these are about 6 of 100.
- The largest textures, in pixels a side: 7680 to draw into, 16384 if they are flat and only shaders use them, 4096 for cubes and for several samples a pixel.
- There is no `Depth24Unorm_Stencil8`.
- A pixel has 1, 2 or 4 samples.
- A shader can use 32 textures and 16 samplers at once. One with more is refused. Argument buffers are tier 1.
- A buffer has at most 1 GiB. The device recommends a third of the machine's memory to a program, 2 GiB at most.
- A compute pipeline allows 256 threads a threadgroup, or up to 1,024 if the function or the program asks for more. SIMD groups have 32 threads in kernels that use them, and 16 in other shaders.
- Metal's shader validation checks nothing inside functions, though Metal says that it is on. The driver prints a line that says so.
- BC4 to BC7, ASTC of high range and PVRTC textures are unpacked by the processor.
- Large apps and games may not work, or not work rightly.

## Experimental

These may draw or calculate wrongly, or fail:

- Tessellation, mesh shaders and function pointers
- Dynamic libraries, and lists of commands (indirect command buffers)
- OpenGL ES, for iPhone and iPad apps

## Switched off

- Tile shaders. The device does not offer them, but a program that uses them without asking gets them all the same. The start argument `v3dapple4=1` offers them, as an experiment. They work for one sample a pixel, and only if each thread keeps to its own pixel.
- Copies by the GPU's copy unit. Leave them off: if one fails it may write to memory that is not its own, and a reset may not bring the copy unit back.

## macOS

- The driver is for macOS 26.5 (build 25F71). It also runs on 26.7.5 (25G450) and 27.3.1 (26C91). With other versions it is not known whether it works.
- Installing macOS 26.7.5 over itself left the plug-in in `/Library/GPUBundles`. If another update takes it away, the processor draws the desktop, slowly, until you install the plug-in again; see [Using.md](Using.md#installing).
- On a system whose volume is sealed, Safari and other programs that show web pages with WebKit draw them with the GPU only if the kernel shows them the plug-in, see [SystemVolume.md](SystemVolume.md#on-a-sealed-system). Else the processor draws them, without 3D. So it is, too, after three crashes of their GPU process within an hour, until the next start. Whether it works on macOS 26.7.5 is not known.
- Restart the Pi after you have replaced the driver: until then a program in a sandbox may draw nothing new unless you start it again.
- When a program ends by itself, pieces of its window can stay on the screen for about a second, until the driver has the whole screen drawn anew. Why macOS leaves them is not known.
- HDR has not been tried.
- The driver does not handle sleep and wake: do not let the Pi sleep.
- The kernel extension cannot be loaded together with Apple's `IOGPUFamily`.
