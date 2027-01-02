#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# build-plugin.sh: build/BroadcomV3D71MTLDriver.bundle, build/mtlprobe, build/caprobe, build/v3dmem and build/v3dturns, each for arm64e (macOS on the Pi) and arm64 (so that
# tools/mtlprobe can try the plug-in on this Mac, which runs nobody else's arm64e programs).
set -euo pipefail; cd "$(dirname "$0")/.."
sdk="$(xcrun --sdk macosx --show-sdk-path)"; out=build/BroadcomV3D71MTLDriver.bundle
flags=(-isysroot "$sdk" -mmacosx-version-min=26.5 -arch arm64 -arch arm64e -O2 -g -fobjc-arc -fmodules -Wall -Wextra -Werror -Wno-unused-parameter -Wimplicit-retain-self)
rm -rf "$out"; mkdir -p "$out/Contents/MacOS" "$out/Contents/Resources"
cp BroadcomV3D71MTLDriver/Info.plist "$out/Contents/Info.plist"
cp LICENSE NOTICE CREDITS.md "$out/Contents/Resources/"      # CREDITS.md has Mesa's notice, whose packers of GPU commands are in the binary
# The commit is for the line that the plug-in says of its version. (Not that of a repository around a copy without one of its own)
commit=(); if [ "$(git rev-parse --show-toplevel 2>/dev/null)" = "$(pwd -P)" ]; then
    commit=("-DBROADCOMV3D71_COMMIT=\"$(git rev-parse --short HEAD)$([ -z "$(git status --porcelain -- BroadcomV3D71 BroadcomV3D71MTLDriver compiler)" ] || echo " with changes")\"")
fi
# -flto: 7% fewer instructions for a draw; without -mno-outline clang moves pieces of the hot functions out into calls (4%). Counted on a Mac.
xcrun clang "${flags[@]}" -flto -mno-outline -bundle -framework Foundation -framework Metal -framework IOKit -framework IOSurface -IBroadcomV3D71 -IBroadcomV3D71MTLDriver/mesa -Icompiler ${commit[@]+"${commit[@]}"} \
    -o "$out/Contents/MacOS/BroadcomV3D71MTLDriver" BroadcomV3D71MTLDriver/*.m BroadcomV3D71MTLDriver/*.c
xcrun clang "${flags[@]}" -Wno-objc-protocol-method-implementation -framework Foundation -framework Metal -framework IOSurface -IBroadcomV3D71 -Icompiler -o build/mtlprobe tools/mtlprobe.m
xcrun clang "${flags[@]}" -framework Foundation -framework Metal -framework QuartzCore -framework CoreGraphics -framework IOKit -IBroadcomV3D71 -o build/caprobe tools/caprobe.m
# for caprobe --fetch. Metal's compiler is a part of Xcode that is fetched apart (xcodebuild -downloadComponent MetalToolchain), and
# xcrun does not always find it where the system has put it
metal="$(ls -d /private/var/run/com.apple.security.cryptexd/mnt/com.apple.MobileAsset.MetalToolchain-*/Metal.xctoolchain/usr/bin/metal 2>/dev/null | tail -1 || true)"
# Nothing that is installed needs it, only these tests do: without it their libraries are left out.
metal() { if [ -n "$metal" ]; then "$metal" "$@"; else xcrun metal "$@"; fi; }
tests=1; metal --version > /dev/null 2>&1 || { tests=0; echo "build-plugin.sh: there is no Metal compiler (xcodebuild -downloadComponent MetalToolchain): the plug-in is built, and the libraries of some tests are left out" >&2; }
rm -f build/{fetch,scenes,writes,writes-old,fillonpi}.metallib build/fillonpi build/pi/fillonpi
[ $tests = 0 ] || metal -mmacosx-version-min=26.0 -o build/fetch.metallib tools/fetch.metal
# tools/scenes.m and its functions, for tools/linux-gpu.sh
xcrun clang "${flags[@]}" -framework Foundation -framework Metal -framework IOSurface -IBroadcomV3D71 -o build/scenes tools/scenes.m
xcrun clang "${flags[@]}" -framework Foundation -IBroadcomV3D71MTLDriver -o build/untile tools/untile.m BroadcomV3D71MTLDriver/BroadcomV3D71Tiling.m
xcrun clang "${flags[@]}" -framework AppKit -framework Metal -framework QuartzCore -framework CoreImage -IBroadcomV3D71 -o build/glass tools/glass.m
xcrun clang "${flags[@]}" -framework Foundation -framework Metal -framework IOSurface -IBroadcomV3D71 -o build/inuse tools/inuse.m
xcrun clang "${flags[@]}" -framework Foundation -framework Metal -framework IOSurface -IBroadcomV3D71 -o build/early tools/early.m
xcrun clang "${flags[@]}" -framework Foundation -framework Metal -framework IOSurface -IBroadcomV3D71 -o build/space tools/space.m
xcrun clang "${flags[@]}" -framework Foundation -framework Metal -IBroadcomV3D71 -o build/unchanged tools/unchanged.m
xcrun clang "${flags[@]}" -framework Foundation -framework Metal -framework IOSurface -framework IOKit -IBroadcomV3D71 -IBroadcomV3D71MTLDriver/mesa -Icompiler -o build/calls tools/calls.m
xcrun clang "${flags[@]}" -framework Foundation -framework Metal -framework IOSurface -framework IOKit -IBroadcomV3D71 -IBroadcomV3D71MTLDriver -IBroadcomV3D71MTLDriver/mesa -Icompiler -o build/textures tools/textures.m BroadcomV3D71MTLDriver/BroadcomV3D71Tiling.m
xcrun clang "${flags[@]}" -framework Foundation -framework Metal -framework IOKit -IBroadcomV3D71 -o build/letgo tools/letgo.m
xcrun clang "${flags[@]}" -framework Foundation -framework Metal -IBroadcomV3D71 -o build/functions tools/functions.m
xcrun clang "${flags[@]}" -framework Foundation -framework Metal -IBroadcomV3D71 -o build/encoders tools/encoders.m
xcrun clang "${flags[@]}" -framework Foundation -framework Metal -IBroadcomV3D71 -o build/parts tools/parts.m
xcrun clang "${flags[@]}" -framework Foundation -framework Metal -IBroadcomV3D71 -o build/fuzz tools/fuzz.m
xcrun clang "${flags[@]}" -framework Foundation -framework Metal -IBroadcomV3D71 -o build/library tools/library.m
xcrun clang "${flags[@]}" -framework Foundation -framework Metal -IBroadcomV3D71 -o build/given tools/given.m
[ $tests = 0 ] || bash tools/fillonpi.sh build # build/pi/fillonpi, a program for a Pi's macOS, beside the desktop: whether a function gets every byte of a surface that the GPU has copied. (And build/fillonpi for a Mac)
# with tools/linked.metal in the same library: its visible function is linked to scene_linked's pipeline
[ $tests = 0 ] || metal -mmacosx-version-min=26.0 -o build/scenes.metallib tools/scenes.metal tools/stages.metal tools/linked.metal
# for tools/calls.m: as Metal's compiler has it today, and as it had it for macOS 10.12
for way in "writes metal3.0 26.0" "writes-old macos-metal1.2 10.12"; do
    read -r name language system <<< "$way"
    [ $tests = 0 ] || metal -std="$language" -mmacosx-version-min="$system" -o "build/$name.metallib" tools/writes.metal
done
xcrun clang "${flags[@]/-fobjc-arc/}" -framework IOKit -framework CoreFoundation -IBroadcomV3D71 -o build/v3dmem tools/v3dmem.c
xcrun clang++ -std=gnu++20 "${flags[@]/-fobjc-arc/}" -Wno-missing-field-initializers -framework IOKit -framework CoreFoundation -IBroadcomV3D71 -o build/v3dturns \
    tools/v3dturns.cpp BroadcomV3D71/V3DPrograms.cpp
xcrun clang "${flags[@]/-fobjc-arc/}" -o build/mapcheck tools/mapcheck.c
# The compiler, if tools/compiler.sh has built it: without it the plug-in loads and draws nothing
if [ -f build/compiler/libBroadcomV3D71Compiler.dylib ]; then
    mkdir -p "$out/Contents/Frameworks"; cp build/compiler/libBroadcomV3D71Compiler.dylib "$out/Contents/Frameworks/"
    tools/notices.py build/mesa/src build/mesa/plugin-arm64 build/mesa/plugin-arm64e > "$out/Contents/Resources/LICENSE-Mesa.txt"
    # LLVM's licence, and the notices of what others have written in its library Support: its regular expressions and its hash
    llvm=build/llvm/src/llvm; notes="$out/Contents/Resources/LICENSE-LLVM.txt"
    cp "$llvm/LICENSE.TXT" "$notes"
    printf '\n\nLLVM'"'"'s regular expressions (lib/Support/COPYRIGHT.regex):\n\n' >> "$notes"; cat "$llvm/lib/Support/COPYRIGHT.regex" >> "$notes"
    printf '\n\nLLVM'"'"'s hash (lib/Support/xxhash.cpp):\n\n' >> "$notes"; sed '/\*\//q' "$llvm/lib/Support/xxhash.cpp" >> "$notes"
    printf '\n\nLLVM'"'"'s conversion of Unicode text (lib/Support/ConvertUTF.cpp):\n\n' >> "$notes"; awk '/^\/\*/ {n++} n == 2 {print} n == 2 && /\*\// {exit}' "$llvm/lib/Support/ConvertUTF.cpp" >> "$notes"
    grep -q "Unicode, Inc" "$notes" || { echo "build-plugin.sh: no notice at the head of $llvm/lib/Support/ConvertUTF.cpp" >&2; exit 1; }
    grep -q "Yann Collet" "$notes" || { echo "build-plugin.sh: no notice at the head of $llvm/lib/Support/xxhash.cpp" >&2; exit 1; }
    codesign --force --sign - "$out/Contents/Frameworks/libBroadcomV3D71Compiler.dylib" 2>&1 | sed 's/^/  /'
    # With a compiler of other sources the plug-in draws nothing at all, and a test that compares pictures finds them alike, as all are empty
    xcrun clang -O1 -Wall -Wextra -Werror -arch arm64 -mmacosx-version-min=26.5 -Icompiler -o build/fits tools/fits.c
    build/fits "$out/Contents/Frameworks/libBroadcomV3D71Compiler.dylib" || { echo "build-plugin.sh: build/compiler is not of these sources: run tools/compiler.sh" >&2; exit 1; }
else
    echo "build-plugin.sh: no compiler in the bundle: run tools/compiler.sh for one" >&2
fi
rm -rf build/v3dmem.dSYM build/v3dturns.dSYM build/mapcheck.dSYM
rm -rf build/mtlprobe.dSYM build/caprobe.dSYM "$out/Contents/MacOS/BroadcomV3D71MTLDriver.dSYM"
codesign --force --sign - "$out" build/mtlprobe build/caprobe build/v3dmem build/v3dturns build/mapcheck build/scenes build/glass 2>&1 | sed 's/^/  /'
lipo -info "$out/Contents/MacOS/BroadcomV3D71MTLDriver"
# The same for the Pi, build/pi/BroadcomV3D71MTLDriver.bundle: without signed pointers, which its processor has not. This Mac cannot run that one.
pi=build/pi/BroadcomV3D71MTLDriver.bundle; rm -rf "$pi"; mkdir -p build/pi; cp -R "$out" "$pi"
# For Safari on a system whose volume is sealed: WebKit's GPU process may load programs only from the system's own folders, and there the kernel shows it this bundle a second time, in an empty folder of a driver for
# virtual machines. Metal asks whether the folder that it is told is protected, which one that is shown is not. So it is told this one, in the bundle itself, with a link to the place where the program is to be loaded from.
# Nobody else hears the name. Where the kernel shows nothing the link leads nowhere, and Safari draws with the processor. (codesign --verify --strict does not like a link that leads out of the bundle)
mkdir -m 755 "$pi/Contents/Resources/Safari.bundle" # (the kernel wants both readable for everybody, and the link to be this one to the byte)
ln -s /System/Library/Extensions/AppleParavirtGPUMetalIOGPUFamily.bundle/Contents/Resources/d/Contents "$pi/Contents/Resources/Safari.bundle/Contents"
chmod -h 755 "$pi/Contents/Resources/Safari.bundle/Contents"
libraries=(); [ ! -d "$pi/Contents/Frameworks" ] || libraries=("$pi"/Contents/Frameworks/*.dylib) # (none without the compiler)
/usr/bin/python3 -I tools/plainreturns.py --pi "$pi/Contents/MacOS/BroadcomV3D71MTLDriver" ${libraries[@]+"${libraries[@]}"}
# The linker names the folder that this was built in, for a debugger on the Mac that built it: not on a Pi, where it says nothing but somebody's name. The code and the UUID stay as they are
xcrun strip -S "$pi/Contents/MacOS/BroadcomV3D71MTLDriver" 2>&1 | { grep -v "changes being made to the file will invalidate the code signature" || true; }
codesign --force --sign - ${libraries[@]+"${libraries[@]}"} "$pi" 2>&1 | sed 's/^/  /'
# For mtlprobe: Core Animation's general pair of functions as it hands them to the device, packed as a library. Apple's code: it
# stays in build/. Without it mtlprobe leaves that test out.
if [ -n "$metal" ]; then
    rm -rf build/general; mkdir -p build/general
    build/caprobe "$out" --dump build/general > /dev/null 2>&1 || true
    # macOS 26.5 has Xgfc, macOS 27 several: A2Xgfc, A3Xgfc
    for general in build/general/Xgfc.bc build/general/A2Xgfc.bc; do
        if [ -f build/general/VfxXg.bc ] && [ -f "$general" ]; then
            "$(dirname "$metal")/metallib" build/general/VfxXg.bc "$general" -o build/general.metallib
            break
        fi
    done
fi
