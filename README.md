# BroadcomV3D71

A driver that lets macOS 26.5 draw with the GPU of the Raspberry Pi 5, Broadcom's V3D 7.1. It has three parts:

- a **kernel extension** (C++, IOKit) that powers the GPU up, gives it memory and runs its jobs;
- a **Metal plug-in** (Objective-C) that macOS loads into every program that uses Metal;
- a **shader compiler** (C) that turns Metal's compiled shaders into programs for the V3D, with [Mesa](https://mesa3d.org)'s V3D compiler behind it.

This is an experiment, not a product. macOS does not run on a Raspberry Pi by itself, and what makes it start there is not in this repository:
read "What it needs" first.

![The driver's test triangle on the HDMI output of a Raspberry Pi 5, with the start argument v3dscreen](docs/triangle.png)

## What works

**Seen on the real chip** (V3D 7.1.7 and 7.1.10, the two revisions tried):

- The login window and the desktop of macOS 26.5 are drawn by the GPU, and every program gets a Metal device.
- OpenGL, also in windows, and OpenCL run on the GPU through Apple's own renderers, which use Metal.
- Small test pages with WebGL, WebGL 2 and WebGPU are drawn correctly in Safari, with a
  [second copy of the plug-in](Documents/SystemVolume.md).
- Tessellation, mesh shaders and function pointers gave correct results in test scenes, on a V3D 7.1.10 under Linux. No app has been seen using
  mesh shaders in macOS.
- Dynamic libraries and lists of commands (indirect command buffers), also those that a shader writes, gave the same numbers as an Apple GPU in small tests,
  on a V3D 7.1.7 under macOS.

This is version 63 (the kernel extension writes the number into the log). It ran on a V3D 7.1.10 on 28 December 2026: the desktop, windows, films and the tests for its repairs, with no failed
job and no failed reset. Two small changes made after that ran there on 29 December, in the tests alone. **It has not run on a V3D 7.1.7 yet**; the version published on 27 December did. [Changes.md](Documents/Changes.md) has what is new and what is not tested.

On a screen of 3840 x 2160 a film of 1920 x 1080 with 30 pictures a second plays with all of its pictures. A film of 3840 x 2160 in 10 bits reached 22 to 23 of its 30.

**Checked in software only**, with no state of the driver on a V3D:

- OpenGL ES (for iPhone and iPad apps);
- tile functions, which the device does not announce;
- copies by the GPU's copy unit, which are switched off.

Of the 19,825 shader functions in the libraries of macOS 26.5 about 92 of 100 were translated in a count of 24 December 2026.

## What does not work

- The device calls itself Metal 2, with parts of Metal 3 and 4: it never says that it is a Metal 3 or Metal 4 GPU, as the chip cannot keep all that these names promise. A program that asks for
  a single feature gets a truthful answer. Metal 4's own objects, tensors and ray tracing are missing; ray tracing will stay so, as the chip has no unit for it.
- A shader that cannot be translated is refused with an error, also in Apple's own frameworks.
- Textures can be drawn into up to 7680 pixels a side, not 16384 as programs may expect of a Mac.
- Metal's shader validation checks nothing with this driver.
- At 3840 x 2160 the GPU needs longer than one refresh of the screen for a large window that is dragged, so that does not look smooth yet.
- The GPU's clock always runs at the highest rate that the firmware allows.
- No update of macOS has been tried with the driver installed.

[Using.md](Documents/Using.md) has more.

## What it needs

To **run** it, you need things that are **not in this repository**, and there is no ready-made image to download:

- a Raspberry Pi 5 on which macOS 26.5 (build 25F71) already starts. That takes [an XNU kernel for this board](https://github.com/pitayaOS/xnu), a loader,
  which is not public yet, [a device tree](https://github.com/pitayaOS/DeviceTrees), and drivers for storage and the display. NVMe
  works with [BroadcomBCM2712](https://github.com/pitayaOS/BroadcomBCM2712), USB storage with
  [RP1](https://github.com/pitayaOS/RP1); the display's driver is not public yet;
- the GPU's node in that device tree (it is in the public one, and here in [board/v3d.dtsi](board/v3d.dtsi)), and a kernel that passes the
  driver's three requests for the GPU's clock on to the Pi's firmware, as [pitayaOS/xnu](https://github.com/pitayaOS/xnu) does;
- a kernel collection that contains the kernel extension. The scripts for it need a folder `../Shared`, with tools common to several Raspberry
  Pi drivers, which is not public yet;
- for 3D in web pages, and only for that, one folder on macOS's system volume: a second copy of the plug-in, as WebKit's process may load code from
  nowhere else. [SystemVolume.md](Documents/SystemVolume.md) has the reason and the steps.

To **build** the parts and test them without a Pi, you need a Mac with Apple silicon, Xcode with its Metal toolchain, and some packages of Homebrew.
Without `../Shared` the last script below makes the kernel extension and says that it left out a check for instructions that the Pi's processor does not have.
You can pass over that line as long as you have not changed the build settings: version 63 was checked.

## Building and installing, in short

```sh
tools/shaders.sh        # fetches and builds Mesa
tools/llvm.sh           # fetches and builds LLVM's reader of bitcode
tools/mesa-plugin.sh    # Mesa's compiler for the plug-in
LLVM=none tools/compiler.sh   # the shader compiler
tools/build-plugin.sh   # the Metal plug-in: build/pi/BroadcomV3D71MTLDriver.bundle
tools/build-kext.sh     # the kernel extension: build/BroadcomV3D71.kext
```

The kernel extension then goes into the kernel collection from which the Pi starts, and the plug-in into `/Library/GPUBundles` on the Pi.

- [Changes.md](Documents/Changes.md): what is new, and what is not tested.
- [Building.md](Documents/Building.md): versions, scripts and tests.
- [Using.md](Documents/Using.md): installing, start arguments, limits, and failures of the GPU.
- [Using.md](Documents/Using.md#two-names-that-macos-looks-for): why two classes of the kernel extension have names of Apple's.
- [SOURCES.md](Documents/SOURCES.md): where the numbers in the kernel extension come from, and what was measured.

## Layout

| Folder | What is in it |
|---|---|
| `BroadcomV3D71/` | The kernel extension. Most files named `V3D...` also compile on a Mac, for the tests |
| `BroadcomV3D71MTLDriver/` | The Metal plug-in; `mesa/` has the files of Mesa that pack the GPU's commands |
| `compiler/` | The shader compiler; `mesa.patch` is what is changed in Mesa |
| `shaders/` | The source of the kernel extension's self-test programs for the GPU |
| `board/` | The GPU's node for the device tree |
| `tests/` | The model of the GPU and the tests of the hardware code |
| `tools/` | Build scripts and tests, explained at the top of each |
| `Documents/` | For users and builders |
| `docs/` | The picture above |
| `build/` | Everything that is built; not in git |

A kernel collection contains Apple's code, and ready-made programs in a plug-in are made from Apple's. Do not publish either.

## Licence

The driver is under the [Apache License 2.0](LICENSE). Parts of it are from Mesa or follow Mesa's V3D driver, under the MIT licence, and the built plug-in also contains parts of LLVM: [CREDITS.md](CREDITS.md) says which, with their notices.

Raspberry Pi is a trademark of Raspberry Pi Ltd. Broadcom and VideoCore are trademarks of Broadcom. macOS, Metal, Xcode and Safari are trademarks of Apple Inc.
This project is not connected with any of them, and none of them has approved it.
