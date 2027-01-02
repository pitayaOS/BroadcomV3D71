# BroadcomV3D71

BroadcomV3D71 lets macOS 26.5, 26.7.5 and 27.3.1 draw with the GPU of the Raspberry Pi 5, Broadcom's V3D 7.1. Programs get a Metal device, and the desktop, OpenGL and OpenCL run on the GPU. Safari draws web pages with the GPU too, also on a sealed system, if the kernel shows it the plug-in: see [SystemVolume.md](Documents/SystemVolume.md#on-a-sealed-system). Firefox needs nothing of the kind.

It has three parts: a kernel extension that runs the GPU, a Metal plug-in that macOS loads into every program that uses Metal, and a compiler that turns Metal's shaders into programs for the GPU, with [Mesa](https://mesa3d.org)'s V3D compiler behind it.

## What you need

- a Raspberry Pi 5 that starts macOS 26.5 (build 25F71), 26.7.5 (build 25G450) or 27.3.1 (build 26C91): with [planckBoot](https://github.com/pitayaOS/planckBoot), [XNU for the Raspberry Pi 5](https://github.com/pitayaOS/xnu), which passes the driver's requests for the GPU's clock on to the firmware, and [device trees](https://github.com/pitayaOS/DeviceTrees), which have the GPU's node
- drivers for storage ([BroadcomBCM2712](https://github.com/pitayaOS/BroadcomBCM2712), [RP1](https://github.com/pitayaOS/RP1)) and for the display
- a kernel collection with the kernel extension in it, see [Building.md](Documents/Building.md)

The driver is young. It was tried on boards with 8 GB, chip steppings C1 and D0, at 1080p and at 4K with 60 Hz.

Nothing of Apple's is in this repository. [Limits.md](Documents/Limits.md) says what the driver cannot do.

## Building

You need a Mac with Apple silicon, Xcode, and `uv`, `meson`, `ninja`, `cmake` and `pkgconf` from Homebrew.

```sh
tools/shaders.sh              # fetches and builds Mesa
tools/llvm.sh                 # fetches and builds LLVM's reader of bitcode
tools/mesa-plugin.sh          # Mesa's compiler for the plug-in
LLVM=none tools/compiler.sh   # the shader compiler
tools/build-plugin.sh         # the plug-in: build/pi/BroadcomV3D71MTLDriver.bundle
tools/build-ahead.sh          # a program that compiles ahead for macOS's setup
tools/build-kext.sh           # the kernel extension: build/BroadcomV3D71.kext
```

The kernel extension goes into the kernel collection, the plug-in into `/Library/GPUBundles` on the Pi. [Building.md](Documents/Building.md) has the steps in full, [Using.md](Documents/Using.md) installing, start arguments and what to do when the GPU fails.

## Security

The kernel extension runs inside the kernel: a mistake in it can stop the machine or damage data. The plug-in runs inside every program that uses Metal and has that program's rights, so its folder must belong to root. Both are signed ad hoc, without a developer's identity, and the system has to accept such code. Two of the extension's classes have names from Apple's own driver, so sandboxed services of macOS that may open Apple's GPU driver can open this one too; see [Using.md](Documents/Using.md#two-names-that-macos-looks-for). For Safari the kernel shows the plug-in at a place on the system volume that WebKit's sandbox trusts because it is sealed. The plug-in itself is not under that seal, and a fault in it could let a web page take over the Pi. What guards it, and how to switch this off: [SystemVolume.md](Documents/SystemVolume.md#on-a-sealed-system).

## Licence

Apache-2.0, see [LICENSE](LICENSE), [NOTICE](NOTICE) and [CREDITS.md](CREDITS.md). Parts are from Mesa, under the MIT licence. This project is not affiliated with or endorsed by Raspberry Pi Ltd, Broadcom or Apple Inc. Raspberry Pi is a trademark of Raspberry Pi Ltd. Broadcom and VideoCore are trademarks of Broadcom. macOS, Metal, Xcode and Safari are trademarks of Apple Inc.
