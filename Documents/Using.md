# Using the driver

This is for a Raspberry Pi 5 on which macOS 26.5, 26.7.5 or 27.3.1 already starts. The [README](../README.md) says what that takes. [Building.md](Building.md) says how
the driver is made. [Limits.md](Limits.md) says what it cannot do.

## Installing

1. Put the kernel extension into the kernel collection from which the Pi starts, and the GPU's node (`board/v3d.dtsi`) into its device tree.
2. On the Pi, put the plug-in in its place, as root. Take the bundle from `build/pi/`, not the one for the Mac:

   ```sh
   ditto BroadcomV3D71MTLDriver.bundle /Library/GPUBundles/BroadcomV3D71MTLDriver.bundle
   chown -R root:wheel /Library/GPUBundles/BroadcomV3D71MTLDriver.bundle
   chflags -R restricted /Library/GPUBundles/BroadcomV3D71MTLDriver.bundle
   ```

   Without the last line macOS does not load the plug-in where System Integrity Protection guards its files, and then there is no desktop. The flag can be set and taken away only while
   that protection is off, for example in Recovery. Before you replace the bundle, take the flag away with `chflags -R norestricted` and the same path.

3. For Safari on a sealed system nothing more is to be done, if the kernel shows it the plug-in. Without that it needs a second copy on the system's volume: [SystemVolume.md](SystemVolume.md).
4. Compile ahead what the setup of a new macOS cannot wait for, by a small program that macOS runs once at each start, as root. Install it as root, too:

   ```sh
   install -d -o root -g wheel -m 755 "/Library/Application Support/BroadcomV3D71Ahead"
   install -o root -g wheel -m 755 BroadcomV3D71Ahead "/Library/Application Support/BroadcomV3D71Ahead/"
   install -o root -g wheel -m 644 io.xcr.BroadcomV3D71Ahead.plist /Library/LaunchDaemons/
   ```

   Both files are in `build/pi/`. The folder has to be root's, too: whoever may write it could put another program there, which would then run as root. Without this program Setup Assistant
   of macOS 27.3.1 can crash at the end, when a new user is made. It takes the shaders from macOS's own library on the Pi, and makes a difference only until they are compiled.
5. Restart, and look:

   ```sh
   ioreg -l -w0 -rc BroadcomV3D71Accelerator | grep -E 'model|V3DSelfTest|V3DWorks'
   ```

   `V3DSelfTest` has to be `Yes`, and `V3DWorks` in the long line has to be 1.

Both parts are signed ad hoc, without a developer's identity. The system has to accept such code, in the kernel and in macOS's own programs. The plug-in has the rights of every
program that loads it: nobody but root may be able to change its folder.

Kernel extension and plug-in should come from one build; both copies of the plug-in must. Before you replace a bundle, remove the old one. The desktop and most programs that run
meanwhile go on with the one that they began with. A program in a sandbox may draw nothing new until you start it again.

A shader is compiled when a program first uses it, so an app can be slow the first time. A compute shader that takes long to compile, as those of large neural
networks do, begins with a version that is made quickly and runs slower; a faster one is made behind it and takes over by itself, later while something else
draws, and the fastest one is there when the app is started again. The result is kept in the folder `BroadcomV3D71` in the user's cache folder (`getconf
DARWIN_USER_CACHE_DIR`), which is cleaned up at 128 MB.

What a program of root's compiles is also kept in `/Library/Application Support/BroadcomV3D71`, up to 64 MB, where the programs of all users look for it. WindowServer does not. A shader from
there runs on the GPU for whoever uses it, so the folder and its files are used only if they and the folder around them belong to root and nobody else may write them. You can remove the folder
at any time.

## What programs get

| | |
|---|---|
| Metal families | Common1, Common2, Mac1, Mac2, and Apple1 to Apple3 |
| Experimental | Tessellation, mesh shaders and function pointers. Dynamic libraries, and lists of commands (indirect command buffers) written by the processor or by shaders |
| Texture formats | The GPU reads BC1 to BC3 and ordinary ASTC. BC4 to BC7, ASTC of high range and PVRTC are unpacked by the processor |
| OpenGL, OpenGL ES, OpenCL | Through Apple's own renderers, which use Metal. OpenGL ES, for iPhone and iPad apps, is experimental |

Vulkan works through [MoltenVK](https://github.com/KhronosGroup/MoltenVK), a library that turns Vulkan into Metal, but not all of it.

## Two names that macOS looks for

macOS and its programs look for a GPU's connections by the names of two classes. The kernel extension has classes with these names; the code behind them is this project's own, and they
are empty but for the name.

| Class | What it is for | Without it |
|---|---|---|
| `IOGPUDeviceUserClient` | Activity Monitor finds each program's GPU time by this name | Activity Monitor shows no GPU time for single programs |
| `AGXDeviceUserClient` | The sandbox rules of some of macOS's own services, among them ones that decode pictures for other programs, let them open a GPU by this name alone | By the rules those services would have to use the processor. Whether they really do is not certain: some get the GPU without the class too |

What goes with it: these rules were written for Apple's own driver, and by the names they let this one through as well, for `IOGPUDeviceUserClient` those of a few more services. No rule is
changed and no protection is switched off. Neither name can be in the kernel twice, so the extension does not go together with Apple's `IOGPUFamily`.

## Start arguments

**None is needed.** The driver finds out by itself which revision of the GPU it runs on, and every program gets the GPU. The arguments below are for finding faults and for tests. They go
into the machine's boot arguments; `sysctl kern.bootargs` shows those in force.

| Argument | Default | What it does |
|---|---|---|
| `v3dmetal=0`, `1`, `2` | 2 | Who gets the GPU: 0 only the driver's test tools, 1 every program but the window server, 2 every program |
| `v3dclients=Name,Name` | not set | Only these programs and the test tools, whatever `v3dmetal` says |
| `v3dgl=0` | 1 | OpenGL and OpenCL use the processor, and there is no OpenGL ES |
| `v3dfamilies=0` | on | Programs are told of Common1 only, and of no tessellation |
| `v3dapple4=1` | off | Experimental: offers Apple4 and tile shaders too, see [Limits.md](Limits.md#switched-off) |
| `v3dmeshes=0`, `v3dtables=0`, `v3dlists=0`, `v3dlibraries=0` | on | Take away mesh shaders, function pointers, lists written by shaders, dynamic libraries |
| `v3dscreen=<ms>` | off | After the self-test, [a triangle](../docs/triangle.png) is drawn on the screen for that long: the simplest way to see that the GPU draws |
| `v3dmoves=1` | off | **Leave it off.** The GPU's copy unit copies large pictures. This is experimental: if it fails it may write to memory that is not its own, and a reset may not bring the copy unit back |
| `v3djoined=0` | on | Drawings that go into one picture one after the other are separate jobs of the GPU, and not one |
| `v3dwaits=0` | on | A drawing is not put off to be joined with later ones if something between them reads the picture |
| `v3dcopied=0` | on | The copy of a picture from which the GPU samples is always written, and not only if somebody samples it |
| `v3dframe=0` | on | A job always covers the whole picture, also if its drawings end before the picture does |
| `v3dknown=0` | on | No second shader is made for numbers that stay the same from picture to picture, such as a film's colour curves |
| `v3dquick=0` | on | No compute shader begins with a quickly made version: a program waits until the fastest one is made |
| `v3dlog=1`, `2` | 0 | Copies what the plug-in reports to the kernel's log: 1 what is refused or failed, 2 every line. A kernel extension built with `release` copies nothing |
| `pilog=1` or `log-v3d=1` | all lines | The kernel extension logs only errors and two lines at the start. Only if it was built beside `../Shared` |

The five from `v3djoined=0` to `v3dknown=0` each turn off one way of sparing the GPU work. They make drawing slower, and help to find out which part is to blame if something looks wrong.

More arguments, for finding faults and measuring, are explained in `BroadcomV3D71/BroadcomV3D71Accelerator.h`, at `BroadcomV3D71Allowed()` in
`BroadcomV3D71MTLDriver/BroadcomV3D71Compiler.m`, and where the plug-in reads them (search it for `"v3d`). Two of them write files into the user's cache folder. `v3dasked=1` writes shaders
of macOS and of programs. `v3dfailed=1` writes shaders that do not compile or that are linked to others, and what the first 16 drawing jobs that failed in a program worked with, which can
include parts of pictures from the screen. Use them only on your own machine, and pass nothing of that on.

`v3dperf=1`, or `V3DPERF=1` for a single program, writes into the system's log what the time goes to. While it is on, whoever makes the file `/var/tmp/v3dpicture` also gets lines about how
the next pictures were drawn, with the names that programs gave their textures and shader functions, but not what the pictures show. With `<pictures> <passes> jobs` as its text, for example `1 3 jobs`, what the GPU was given for these
pictures is written too, into the folder `told` beside the kept shaders: command lists, shaders, vertices and other buffers of up to 1 MB. Textures are left out, but the buffers can still
include parts of pictures, so pass these files on to nobody. Only if root makes that file, with `holds=<word>` behind the two numbers, does WindowServer also write out a texture
that such a function reads: its numbers into the log, and all its pixels into a file in the same folder. Read such a log before you pass it on, and such files. The folder cleans itself: it never has more than
1 GB, or a twentieth of what is free on the disk if that is less, nothing is written when less than 5 GB or a twentieth of the disk are free, and what is older than a week goes when the next picture is told. With
`v3dperf=2` the lines go to the kernel's log too. If the kernel writes its log to a serial line, drawing then stops for 0.1 to 0.2 s every five seconds.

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

- The kernel extension: lines that begin with `BroadcomV3D71:`, in the system's log and on the serial console. After a good start one says
  `self-test passed`.
- The plug-in: lines that begin with `BroadcomV3D71Device:`, in the system's log. A line that repeats is written the 1st, 2nd, 4th, 8th time and so on,
  and once more when it comes after three hours without it. With `v3dperf=1` one line counts what failed, such as command buffers or compiling a shader, and how often it was well again.

```sh
/usr/bin/log show --last boot --style compact --predicate 'eventMessage CONTAINS "BroadcomV3D71"'
```

This shows both since the last start; `--last 10m` shows the last ten minutes. The whole path is needed in zsh, which has a `log` of its own. `sudo dmesg` keeps too little to
have the driver's start in it for long.

## When the GPU fails

The GPU first sorts a drawing's triangles into tiles, then colours the tiles. A drawing is ended if one of these halves stands still for two seconds or
takes more than six. A drawing that was joined with others can hold the GPU up for twice that time. A compute job may take two seconds. Then the GPU is reset. A program that exceeds this again and again gets less time, down to an
eighth of it, until it has behaved for a while.
`ioreg -l -w0 -rc BroadcomV3D71Accelerator` shows the numbers, most of them under `PerformanceStatistics`.

| What happens | What you see | What shows it |
|---|---|---|
| A job fails and the GPU comes back | One picture of one program is wrong or missing | `V3DFailedJobs` and `recoveryCount` go up; log: `a drawing of <program> failed while ...` |
| A program hangs the GPU again and again | That program is slow or stops drawing, others stutter | The same |
| The self-test at the start fails twice | The processor should draw, slowly | `V3DSelfTest` No; log: `self-test failed at ...` |
| The GPU does not start in five tries | There is no GPU, and the processor should draw | log: `the GPU does not start` |
| The GPU does not come back from a reset | Pictures stop changing: what programs draw meanwhile is lost. The driver tries again after 1 s, 2 s, 4 s, up to 64 s, and then they go on | `V3DWorks` 0, `V3DFailedResets` and `V3DRefusedJobs` go up; log: `the GPU does not come back from a reset`, later perhaps `the GPU is back` |
| An interrupt stays on without a reason | Nothing, or a little less speed: the driver asks the GPU itself | `V3DInterruptLineUp` 1; log: `the interrupt line stays up` |

If there is no usable desktop, start once with `v3dmetal=0`: then only the test tools use the GPU, and the processor draws.
