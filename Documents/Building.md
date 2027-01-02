# Building and testing

Everything is built on a Mac, from the shell, in the folder of the repository. What is built goes into `build/`, which is not in git. No step needs a
Raspberry Pi, except the tests that say so.

## What you need

| What | Version | What for |
|---|---|---|
| A Mac with Apple silicon | macOS 27.2; others may work | The scripts expect Homebrew in `/opt/homebrew` |
| Xcode | 27.3; others may work | Kernel extension and plug-in, for macOS 26.5 |
| Xcode's Metal toolchain | the one of that Xcode: `xcodebuild -downloadComponent MetalToolchain` | Only for the tests: their shaders. Without it `tools/build-plugin.sh` leaves those out and builds the driver all the same |
| Homebrew: `uv`, `meson`, `ninja`, `cmake`, `pkgconf` | current ones | Building Mesa and LLVM |
| Homebrew: `llvm` | 23 | Only for `build/airc`, a tool for developers; `LLVM=none` leaves it out |
| Homebrew: `qemu` | a current one | Only for the tests with QEMU |
| Mesa | 26.3.2, fetched by `tools/shaders.sh` | The compiler behind the shader compiler |
| LLVM's source | 23.1.7, fetched by `tools/llvm.sh` | Reads Metal's compiled shaders |

The two downloads are checked against SHA-256 sums that are written in the scripts. `tools/shaders.sh` also fetches the Python packages that Mesa's build needs
from PyPI, in the versions that it names but without such a check. `build/mesa` and `build/llvm` take about 3 GB together.

These are **not in this repository**, and some steps need them:

- **`../Shared`**, a folder beside this one with tools common to several Raspberry Pi drivers: the check for instructions that the Pi's processor
  lacks, the making of kernel collections, and the script that starts QEMU. It is not public.
- **[The changed XNU kernel](https://github.com/pitayaOS/xnu)** and the rest of the system that starts macOS on the Pi, from which `../Shared` takes its kernel.
  [planckBoot](https://github.com/pitayaOS/planckBoot) is the loader, and the [device trees](https://github.com/pitayaOS/DeviceTrees) are public too.
- **Apple's Kernel Debug Kit for macOS 26.5, build 25F71**, from Apple's developer site. The kernel collection takes Apple's own kernel
  extensions from it.
- **Drivers for storage and the display.** The [README](../README.md#what-you-need) names those for storage.

Without these you can build the kernel extension and the plug-in and run the tests on the Mac, but not make a system that starts.

## The order from a fresh clone

Keep this order. Only the last step stands alone. Mesa and LLVM have to be built only once.

| Step | Makes | Notes |
|---|---|---|
| `tools/shaders.sh` | Mesa in `build/mesa`, and `BroadcomV3D71/V3DPrograms.cpp` and `V3DScenes.cpp` | Both files are in git, and the script writes them again. If you do not want to change the GPU programs in the kernel extension, undo that: `git checkout BroadcomV3D71/V3DPrograms.cpp BroadcomV3D71/V3DScenes.cpp`. With the compiler of the same commit they come out the same |
| `tools/llvm.sh` | LLVM's reader of bitcode as static libraries, in `build/llvm/out/lib` | |
| `tools/mesa-plugin.sh` | Mesa's compiler as static libraries for the plug-in, in `build/mesa/plugin` | |
| `tools/compiler.sh` | The shader compiler: `build/compiler/libBroadcomV3D71Compiler.dylib`, and the developers' tool `build/airc` | `LLVM=none tools/compiler.sh` works without Homebrew's LLVM and leaves `build/airc` out |
| `tools/build-plugin.sh` | The plug-in twice, and the test programs, in `build/` | See below |
| `tools/build-ahead.sh` | `build/pi/BroadcomV3D71Ahead`, a small program that compiles some of macOS's shaders ahead, and its file for `launchd` | [Using.md](Using.md#installing) says what it is for |
| `tools/build-kext.sh` | The kernel extension, `build/BroadcomV3D71.kext` | `tools/build-kext.sh release` makes one in `build/release/`. It has fewer log lines |

`tools/build-plugin.sh` makes two bundles of the same name:

- `build/BroadcomV3D71MTLDriver.bundle` is for tests on the Mac.
- `build/pi/BroadcomV3D71MTLDriver.bundle` is **the one to install on a Pi**. It has no instructions that sign pointers, as the Pi's processor lacks
  them.

If the shader compiler was not built, the script says "no compiler in the bundle". Such a plug-in loads but draws nothing.

The shader compiler is built with a profile, `compiler/profile/*.profdata`: counts of how often its own functions, Mesa's and LLVM's run while they compile this project's test shaders. With it
large shaders compile about a seventh faster, and the programs are the same. `PROFILE=none` before each script builds without it, and so do the scripts by themselves, with a note, if your clang
cannot read the file. `tools/profile.sh` makes a new one.

If `compiler/mesa.patch` has changed since Mesa was built, the scripts stop and say so. Then remove `build/mesa/src` and begin again with
`tools/shaders.sh`.

`tools/build-kext.sh` ends by searching the result for instructions that the Pi's kernel cannot run. That check is in `../Shared`. Without that folder the
script says that it was left out. You can pass over that as long as you have not changed the build settings.

You can also open `BroadcomV3D71.xcodeproj`; choose your own team for signing there. It has a target for the kernel extension and one for the plug-in. The plug-in from Xcode has no shader
compiler in it, so use the script for one that draws.

## The kernel collection

```sh
tools/kc.sh <name> [bundle id...]       # the kernel extension, with Apple's extensions that you name
```

It builds the kernel extension and then `build/kc/<name>.development`. It needs `../Shared` with a snapshot of the changed kernel (`../Shared/snapshot.sh`), and
the Kernel Debug Kit. A collection for all of macOS also needs drivers for storage and the display. However your system makes its collection, add
`build/BroadcomV3D71.kext` there, together with `com.apple.iokit.IOGraphicsFamily` and `com.apple.iokit.IOSurface`, on which it depends.

The GPU's node, `board/v3d.dtsi`, has to be under `arm-io` in the device tree.

A kernel collection contains Apple's code: do not publish one.

## Ready-made programs (optional)

Without them each user's programs compile a shader when it is first used and keep the result. A bundle can also come with programs that are already
compiled. `tools/given.sh` makes them from what a running system has asked for with the start argument `v3dasked=1`; the comments at the top of the
script describe the steps. With a compiler that was built without the profile, run it as `PROFILE=none tools/given.sh make <folder>`. They fit every compiler that makes the same programs, whoever built it and where. They are made from Apple's shaders, so such a
bundle is not for publishing.

Kept programs have in their names which sources of the compiler made them. After a change of the compiler, `tools/made.sh <the bundle that others use>`
compares what both make. If it is the same, `compiler/made.txt` says so, and everybody's kept programs stay in use after the update.

## Tests on the Mac

Run at least the first three.

| Command | Checks | It passed if |
|---|---|---|
| `tools/test.sh` | The hardware code against the model of the GPU, twice, with different sanitizers | It ends with exit code 0. Each of the two runs prints `ok` for every test and then `... tests passed`. A failure stops the run |
| `tools/held.sh` | What the kext gives back, uses again and holds, by programs that do it in random orders on the model; `held.sh planted` puts mistakes into the kext to see that it finds them | It ends with exit code 0 and says `held: ok` |
| `build/mtlprobe build/BroadcomV3D71MTLDriver.bundle` | The plug-in loads, and its device makes one of each object. Nothing is drawn | It says `mtlprobe: the device's objects work`, and nowhere `FAILED` |
| `build/calls build/BroadcomV3D71MTLDriver.bundle` | Metal's calls on the plug-in | The last line ends with `all hold` |
| `bash tools/series.sh` | Most checks of the plug-in and the compiler that need no Pi | The last line is `series: all steps passed` |
| `tools/given.sh test` | Ready-made programs | The last line is `given: all through` |

`tools/test.sh` and `tools/held.sh` need only Xcode, and the second not even that: it runs under Linux with clang. The others need the plug-in with its compiler.

`tools/series.sh` is long and heavy: it runs three steps at a time and allows each up to 24 GB of memory (`ALLGB` changes that). Many steps draw or
calculate the same thing twice, on this Mac's own GPU and on a V3D simulated in software, and compare. It prints a line for each step, and the logs are in
`build/logs/series`. `ONLY="calls textures" bash tools/series.sh` runs these steps alone. The
differences that `tools/soft/known.txt` allows are those of the Apple GPU that the file names: on another Mac the step `soft` may name others. Steps that need SDL 3 or an Electron app (`ELECTRON=<app>`) are skipped if there is none.

Single parts of it that are useful alone:

```sh
tools/soft/build.sh             # the simulated V3D, build/soft/soft.dylib; once before the next one
tools/softscenes.sh passes      # a group of small scenes; "all" for every group
tools/formats.sh                # each pixel format written, read, drawn, blended, copied
tools/taken.sh 7                # textures and passes by chance, against this Mac's GPU
tools/soft.sh ci                # filters of Core Image; without a word it lists its parts
SOFT=1 tools/functions.sh       # the functions of Metal's shading language, one by one
tools/opengl.sh                 # OpenGL: does every drawing go through? It does not compare pictures
tools/opencl.sh                 # OpenCL, with results compared; run tools/qpu-run.sh once before it
```

The simulated V3D says nothing about speed, and it is written from what is known about the chip. A real one can still differ.

## Tests with QEMU

QEMU has no V3D. The scripts put plain memory in its place, so the kernel extension starts, finds a GPU that answers no job, and reports a failed
self-test. That is the right result there.

```sh
tools/qemu-v3d.py build/kc/<name>.development <log> --gpu pi5       # also: absent, small
```

It needs QEMU, `../Shared` and a collection. It ends with a line such as `pi5, 1 CPU: ok`.

## Tests on a Pi

Under macOS with the driver installed, copy these from `build/` and run them while nothing else uses the GPU:

| Command | It passed if |
|---|---|
| `mtlprobe --objects` | It says `mtlprobe: the objects of the system's device work` |
| `v3dmem` | The last line begins with `v3dmem: passed`. Some of its jobs have to fail, so `V3DFailedJobs` in the registry goes up |
| `v3dturns` | The last line is `v3dturns: ok` |

There are also scripts that run the plug-in's jobs on a Raspberry Pi 5 under Linux, without macOS. `PI=<user@address> tools/linux-gpu.sh` draws the scenes of
`tools/scenes.m` there, over ssh; the Pi needs Python 3 and Linux's driver for the GPU. A job that hangs may stop that Pi's graphics until it is restarted.
