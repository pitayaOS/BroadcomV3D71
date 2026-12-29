#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# programs.sh [<name>...]: what programs draw with, on the plug-in's device in the place of this Mac's, without a kext and without a GPU: WebGL
# through Safari's ANGLE and through a Chromium's, Safari's WebGPU, SDL 3, Metal Performance Shaders, RealityKit and an Electron with a page of WebGL and
# WebGPU. Each fails if it is ended, if it gets no device or no context, if a draw, a copy or a dispatch of it is left out, and if something is
# asked for that the driver does not have. Names: safari webgpu chromium sdl mps realitykit unlit electron; all, if none is given.
# V3DFAMILIES: 1 if not set (what programs are told that ask for the Mac's families), 0 for Common1 alone.
# ELECTRON=<app>: a program made with Electron, for chromium and electron: a copy without its own contents is started (one that checks its contents, ElectronAsarIntegrity in its Info.plist, ends at once, on any GPU). SDL3: the library. What is not there is skipped.
# V3DBUNDLE: another plug-in. V3DREAL=1: this Mac's own device, for whether the programs themselves are right. The logs stay in build/programs.
set -uo pipefail; cd "$(dirname "$0")/.."
export V3DFAMILIES="${V3DFAMILIES:-1}" V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}"
out="$PWD/build/programs"; mkdir -p "$out"
flags=(-mmacosx-version-min=26.0 -O1 -g -fobjc-arc -fmodules -Wall -Wextra -Werror -Wno-unused-parameter -Wno-deprecated-declarations -DGL_SILENCE_DEPRECATION)
xcrun clang "${flags[@]}" -dynamiclib -framework Foundation -framework Metal -framework CoreGraphics -IBroadcomV3D71 -install_name "$out/pretend.dylib" \
    -o "$out/pretend.dylib" tools/programs/pretend.m || exit 1
xcrun clang "${flags[@]}" -framework Foundation -framework Metal -framework MetalPerformanceShaders "$out/pretend.dylib" -o "$out/programs" tools/programs/programs.m || exit 1

electron="${ELECTRON:-}"
angle="$electron/Contents/Frameworks/Electron Framework.framework/Versions/A/Libraries/libGLESv2.dylib"
safari=/System/Library/Frameworks/WebKit.framework/Versions/A/Frameworks/WebCore.framework/Versions/A/Frameworks/libANGLE-shared.dylib
sdl="${SDL3:-/opt/homebrew/lib/libSDL3.dylib}"
wrong=0 skipped=()

skip() { echo "$1: skipped: $2"; skipped+=("$1"); }

# run <name> <seconds> <program>...: the program with an end, and the judgement on what it and the driver said
run() {
    local name="$1" seconds="$2" status bad; shift 2
    perl -e 'setpriority(0, 0, 15); alarm shift; exec @ARGV' "$seconds" "$@" > "$out/$name.txt" 2>&1 < /dev/null; status=$?
    if grep -q "^skipped: " "$out/$name.txt"; then
        skip "$name" "$(grep -m 1 "^skipped: " "$out/$name.txt" | cut -c10-200)"; return
    fi
    bad="$(grep -aE "^wrong |BroadcomV3D71Device: .*(left out|no render pass|not written|does not have|no programs for)|failed assertion|unrecognized selector|Terminating app" "$out/$name.txt" \
        | sed -E 's/BroadcomV3D71Device: //; s/0x[0-9a-f]{6,}/<address>/g; s/a command buffer failed: //' | sort | uniq -c | sort -rn | cut -c1-260)"
    if [ "$status" = 0 ] && [ -z "$bad" ] && grep -q "^through" "$out/$name.txt"; then
        echo "$name: through"
    else
        echo "$name: FAILED: status $status$([ "$status" -gt 128 ] && echo ", ended by signal $((status - 128))")"; [ -z "$bad" ] || printf '%s\n' "$bad"
        wrong=$((wrong + 1))
    fi
}

one() {
    case "$1" in
    safari) run safari 120 "$out/programs" webgl "$safari";;
    webgpu) run webgpu 60 "$out/programs" webgpu;;
    chromium) if [ -f "$angle" ]; then run chromium 120 "$out/programs" webgl "$angle"; else skip chromium "no program made with Electron (ELECTRON=)"; fi;;
    sdl) if [ -f "$sdl" ]; then run sdl 60 "$out/programs" sdl "$sdl"; else skip sdl "no SDL 3 (SDL3=)"; fi;;
    mps) for format in 80 81 71 90 94 115; do run "mps-$format" 60 "$out/programs" mps "$format"; done;; # sRGB, 10 bits, and two that need no family
    realitykit|unlit)
        [ "$out/realitykit" -nt tools/programs/realitykit.swift ] || xcrun swiftc -O -swift-version 5 -target arm64-apple-macos26.0 -o "$out/realitykit" tools/programs/realitykit.swift "$out/pretend.dylib" \
            2> "$out/realitykit-build.txt" || { skip "$1" "it does not compile here: $(grep -m 1 error "$out/realitykit-build.txt" | cut -c1-160)"; return; }
        if [ "$1" = unlit ]; then run unlit 150 "$out/realitykit" unlit; else run realitykit 150 "$out/realitykit"; fi;;
    electron)
        [ -d "$electron" ] || { skip electron "no program made with Electron (ELECTRON=)"; return; }
        # (its page is not even loaded then, whichever GPU it is)
        [ "$(stat -f %Su /dev/console)" != root ] || { skip electron "nobody is logged in at this Mac's screen, without which Electron waits for ever"; return; }
        local copy="$out/Electron.app" binary
        # signed anew, or macOS does not let a library into it
        if [ "$(cat "$out/electron-of.txt" 2>/dev/null)" != "$electron" ] || [ ! -d "$copy" ]; then
            rm -rf "$copy"; cp -cR "$electron" "$copy" || { skip electron "$electron cannot be copied"; return; }
            rm -rf "$copy/Contents/Resources/app" "$copy/Contents/Resources/app.asar" "$copy/Contents/Resources/app.asar.unpacked"
            cp -R tools/programs/electron "$copy/Contents/Resources/app"
            codesign --force --deep --sign - "$copy" 2> "$out/electron-sign.txt" || { skip electron "its copy cannot be signed: $out/electron-sign.txt"; rm -rf "$copy"; return; }
            echo "$electron" > "$out/electron-of.txt"
        else
            cp tools/programs/electron/* "$copy/Contents/Resources/app/"
        fi
        binary="$copy/Contents/MacOS/$(/usr/libexec/PlistBuddy -c "Print CFBundleExecutable" "$copy/Contents/Info.plist")"
        rm -rf "$out/electron-data"
        run electron 150 env DYLD_INSERT_LIBRARIES="$out/pretend.dylib" PROGRAMS_DATA="$out/electron-data" "$binary";;
    *) echo "programs.sh: no program \"$1\"" >&2; wrong=$((wrong + 1));;
    esac
}

names=("$@"); [ $# != 0 ] || names=(safari chromium webgpu sdl mps unlit realitykit electron)
for name in "${names[@]}"; do one "$name"; done
but=""; [ ${#skipped[@]} = 0 ] || but=", NOT RUN: ${skipped[*]}"
[ "$wrong" = 0 ] && echo "programs: through$but" || echo "programs: $wrong FAILED$but"
[ "$wrong" = 0 ]
