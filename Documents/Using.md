# Using the driver

This is for a Raspberry Pi 5 on which macOS 26.5 already starts. The [README](../README.md) says what that takes. [Building.md](Building.md) says how
the driver is made. The README says on which Pi this state has run.

## Installing

1. Put the kernel extension into the kernel collection from which the Pi starts, and the GPU's node (`board/v3d.dtsi`) into its device tree.
2. On the Pi, put the plug-in in its place, as root. Take the bundle from `build/pi/`, not the one for the Mac:

   ```sh
   ditto BroadcomV3D71MTLDriver.bundle /Library/GPUBundles/BroadcomV3D71MTLDriver.bundle
   chown -R root:wheel /Library/GPUBundles/BroadcomV3D71MTLDriver.bundle
   ```

3. For 3D in Safari, put a second copy on the system's volume: [SystemVolume.md](SystemVolume.md).
4. Restart, and look:

   ```sh
   ioreg -l -w0 -rc BroadcomV3D71Accelerator | grep -E 'model|V3DSelfTest|V3DWorks'
   ```

   `V3DSelfTest` has to be `Yes`, and `V3DWorks` in the long line has to be 1.

Kernel extension and plug-in should come from one build; both copies of the plug-in must. Before you replace a bundle, remove the old one.

A shader is compiled when a program first uses it, so an app can be slow the first time. The result is kept in the folder `BroadcomV3D71` in the user's cache
folder (`getconf DARWIN_USER_CACHE_DIR`), which is cleaned up at 128 MB.

## What programs get

| | |
|---|---|
| Metal families | Common1, Common2, Mac1, Mac2, and Apple1 to Apple3 |
| Also | Mesh shaders and function pointers, seen on a V3D 7.1.10 under Linux. Dynamic libraries, and lists of commands (indirect command buffers) written by the processor or by shaders, in small tests on a V3D 7.1.7 |
| Texture formats | The GPU reads BC1 to BC3 and ordinary ASTC. BC4 to BC7, ASTC of high range and PVRTC are unpacked by the processor |
| OpenGL, OpenGL ES, OpenCL | Through Apple's own renderers, which use Metal. OpenGL ES, for iPhone and iPad apps, in software only |

An earlier build passed 16,340 of 17,025 chosen cases of Vulkan's conformance tests through MoltenVK, on a V3D 7.1.10. A Mac with an M1 passed 16,490.

## Limits

- **Textures**: 7680 pixels a side to draw into, 16384 for flat ones that only shaders use, 4096 with several samples a pixel, and 4096 for cubes. There is no
  `Depth24Unorm_Stencil8`.
- **Samples a pixel**: 1, 2 or 4.
- **Memory**: a buffer has at most 1 GiB. The device recommends a third of the machine's memory to a program, 2 GiB at most.
- **Compute**: a pipeline says 256 threads a threadgroup, unless the function or the program names more, up to 1,024. SIMD groups have 32 threads in kernels that
  use them, and 16 in other shaders.
- **Textures in a shader**: 32 at once, and 16 samplers. A shader with more is refused. Argument buffers are tier 1.
- **Metal 2, with parts of Metal 3 and 4**: a program that asks whether this is a Metal 3 or Metal 4 GPU hears no, and may then draw or calculate in another way. System Information shows "Metal 2".
- **Missing**: ray tracing, tensors, Metal 4's own objects, and Metal's shader validation, which has no effect.
- **Tile shaders** work for one sample a pixel as long as each thread keeps to its own pixel. They have not been seen on a real V3D, so the device does not
  offer them.
- **One job at a time** runs on the GPU. The window server's jobs come first, but a job that has begun is not interrupted.

What the driver lacks is meant to be refused with an error, of the pipeline or of the command buffer.

## Two names that macOS looks for

macOS and its programs look for a GPU's connections by the names of two classes. The kernel extension has classes with these names; the code behind them is this project's own, and they
are empty but for the name.

| Class | What it is for | Without it |
|---|---|---|
| `IOGPUDeviceUserClient` | Activity Monitor finds each program's GPU time by this name | Activity Monitor shows no GPU time for single programs |
| `AGXDeviceUserClient` | The sandbox rules of some of macOS's own services, among them ones that decode pictures for other programs, let them open a GPU by this name alone | By the rules those services would use the processor. It was not seen: in a start in QEMU without the class the sign-on window and the service that decodes films still got the GPU, and the desktop, apps and Safari drew before it was there |

What goes with it: these rules were written for Apple's own driver, and by the names they let this one through as well, for `IOGPUDeviceUserClient` those of a few more services. No rule is
changed and no protection is switched off. Neither name can be in the kernel twice, so the extension does not go together with Apple's `IOGPUFamily`.

## Start arguments

They go into the machine's boot arguments; `sysctl kern.bootargs` shows those in force. A normal system needs none of them.

| Argument | Default | What it does |
|---|---|---|
| `v3dmetal=0`, `1`, `2` | 2 | Who gets the GPU: 0 only the driver's test tools, 1 every program but the window server, 2 every program |
| `v3dclients=Name,Name` | not set | Only these programs and the test tools, whatever `v3dmetal` says |
| `v3dgl=0` | 1 | OpenGL and OpenCL use the processor, and there is no OpenGL ES |
| `v3dfamilies=0` | on | Programs are told of Common1 only, and of no tessellation |
| `v3dapple4=1` | off | Offers Apple4 and tile shaders too |
| `v3dmeshes=0`, `v3dtables=0`, `v3dlists=0`, `v3dlibraries=0` | on | Take away mesh shaders, function pointers, lists written by shaders, dynamic libraries |
| `v3dscreen=<ms>` | off | After the self-test, a triangle is drawn on the screen for that long: the simplest way to see that the GPU draws |
| `v3dmoves=1` | off | **Leave it off.** The GPU's copy unit copies large pictures. Never tried on a Pi: if it fails it may write to memory that is not its own |
| `v3dlog=1`, `2` | 0 | Copies what the plug-in reports to the kernel's log: 1 what is refused or failed, 2 every line. A kernel extension built with `release` copies nothing |
| `pilog=1` or `log-v3d=1` | all lines | The kernel extension logs only errors and two lines at the start. Only if it was built beside `../Shared` |
| `wsmetal=1` | 0 | An argument of the changed kernel that the driver reads too: the window server stays as Apple made it, and cannot do without a GPU |

More arguments, for finding faults and measuring, are explained in `BroadcomV3D71/BroadcomV3D71Accelerator.h`, at `BroadcomV3D71Allowed()` in
`BroadcomV3D71MTLDriver/BroadcomV3D71Compiler.m`, and where the plug-in reads them (search it for `"v3d`). Two of them, `v3dasked=1` and `v3dfailed=1`, write
shaders of macOS and of programs into the user's cache folder: use them only on your own machine, and pass nothing of that on.

`v3dperf=1`, or `V3DPERF=1` for a single program, writes into the system's log what the time goes to. While it is on, whoever makes the file `/var/tmp/v3dpicture` also gets lines about how
the next pictures were drawn, with the names that programs gave their textures and shader functions, but not what the pictures show. Read such a log before you pass it on. With `v3dperf=2` the lines go to the kernel's log
too, and there they hold up the drawing if the kernel writes its log to a serial line.

## Measuring

A command buffer's `GPUStartTime` and `GPUEndTime` go from the start of its first job on the GPU to the end of its last. What the processor does before that,
such as waiting for an event, compiling a shader or copying a picture, is not in them. So a benchmark that goes by these times shows a better number than one
that goes by the clock. With `v3dtimes=0`, or `V3DTIMES=0` for a single program, they cover the whole run of the command buffer. Whoever publishes a number
should say which of the two was set.

## For a single program

These go into the environment of a program that you start from a shell:

| Variable | What it does |
|---|---|
| `V3DLOG=1` | The program prints everything that the plug-in reports |
| `V3DFAMILIES=0`, `V3DTESSELLATION=0` | It is told of Common1 only; of no tessellation |
| `V3DAPPLE4=1` | As `v3dapple4=1` |
| `V3DCACHE=<folder>` | Compiled shaders are kept there. Empty: nowhere, and ready-made ones are not used either |

## Log lines

- The kernel extension: lines that begin with `BroadcomV3D71:`, in `sudo dmesg` and on the serial console. After a good start one says
  `self-test passed`.
- The plug-in: lines that begin with `BroadcomV3D71Device:`, in the system's log. A line that repeats is written the 1st, 2nd, 4th, 8th time and so on.

```sh
log show --last 10m --predicate 'eventMessage CONTAINS "BroadcomV3D71"'
```

## When the GPU fails

The GPU first sorts a drawing's triangles into tiles, then colours the tiles. A drawing is ended if one of these halves stands still for two seconds or
takes more than six. A compute job may take two seconds. Then the GPU is reset. A program that exceeds this again and again gets less time, down to an
eighth of it, until it has behaved for a while.
`ioreg -l -w0 -rc BroadcomV3D71Accelerator` shows the numbers, most of them under `PerformanceStatistics`.

| What happens | What you see | What shows it |
|---|---|---|
| A job fails and the GPU comes back | One picture of one program is wrong or missing | `V3DFailedJobs` and `recoveryCount` go up; log: `a drawing of <program> failed while ...` |
| A program hangs the GPU again and again | That program is slow or stops drawing, others stutter | The same |
| The self-test at the start fails twice | Without `wsmetal=1` the processor draws, slowly. With it the screen is black with a pointer, and the machine still runs. Both were seen in QEMU | `V3DSelfTest` No; log: `self-test failed at ...` |
| The GPU does not start in five tries | With `wsmetal=1` the same is expected. Without it there is no GPU, and the processor draws | log: `the GPU does not start` |
| The GPU does not come back from a reset | Pictures stop changing, and programs are told that the device is gone. The driver tries again after 1 s, 2 s, 4 s, up to 64 s | `V3DWorks` 0, `V3DFailedResets` and `V3DRefusedJobs` go up; log: `the GPU does not come back from a reset`, later perhaps `the GPU is back` |
| An interrupt stays on without a reason | Nothing, or a little less speed: the driver asks the GPU itself | `V3DInterruptLineUp` 1; log: `the interrupt line stays up` |

If there is no usable desktop, start once with `v3dmetal=0` and without `wsmetal=1`: then only the test tools use the GPU.
