#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# llvm.sh: LLVM's reader of bitcode as static libraries for arm64e and arm64, in build/llvm/out/lib: what the plug-in links to read
# Metal's shader functions in macOS on the Pi, where Homebrew's LLVM (arm64 only, a dynamic library) cannot go. Fetches LLVM's
# sources the first time. Only the libraries behind llvm-c/BitReader.h and Core.h: no targets, no tools.
# tools/profile-flags.sh: with the profile that comes with the project, or none (PROFILE=none).
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"; version=23.1.7; . tools/profile-flags.sh
mkdir -p build/llvm; cd build/llvm
sum=dad1251bcc0b96000c6dc68097b571b7de9794cb77c30c0adbd35d297de6923c    # as Homebrew's formula for this version has it
if [ ! -d src ]; then
    archive="llvm-project-$version.src.tar.xz"
    [ -f "$archive" ] || curl -sSfLO "https://github.com/llvm/llvm-project/releases/download/llvmorg-$version/$archive"
    echo "$sum  $archive" | shasum -a 256 -c > /dev/null
    # of the whole project only LLVM itself and what its build files read
    mkdir src.part; tar xf "$archive" -C src.part --strip-components 1 "llvm-project-$version.src/llvm" "llvm-project-$version.src/cmake" "llvm-project-$version.src/third-party" \
        "llvm-project-$version.src/libc"
    mv src.part src
fi
# Built anew with other flags, and where this folder is a copy of another one: its build would go on in the other
out="out$counted"
if [ -d "$out" ] && { [ "$(cat "$out/profile" 2>/dev/null)" != "${profile[*]-}" ] || ! grep -qxF "CMAKE_HOME_DIRECTORY:INTERNAL=$PWD/src/llvm" "$out/CMakeCache.txt"; }; then rm -rf "$out"; fi
if [ ! -f "$out/build.ninja" ]; then
    cmake -G Ninja -S src/llvm -B "$out" -DCMAKE_BUILD_TYPE=Release -DLLVM_TARGETS_TO_BUILD= -DCMAKE_OSX_ARCHITECTURES="arm64;arm64e" \
        -DCMAKE_C_FLAGS="${profile[*]-}" -DCMAKE_CXX_FLAGS="${profile[*]-}" \
        -DCMAKE_OSX_DEPLOYMENT_TARGET=26.5 -DLLVM_ENABLE_ZLIB=OFF -DLLVM_ENABLE_ZSTD=OFF -DLLVM_ENABLE_LIBXML2=OFF -DLLVM_ENABLE_LIBEDIT=OFF \
        -DLLVM_ENABLE_TERMINFO=OFF -DLLVM_ENABLE_LIBPFM=OFF -DLLVM_INCLUDE_TESTS=OFF -DLLVM_INCLUDE_BENCHMARKS=OFF -DLLVM_INCLUDE_EXAMPLES=OFF \
        -DLLVM_INCLUDE_DOCS=OFF -DLLVM_ENABLE_ASSERTIONS=OFF -DLLVM_ENABLE_BINDINGS=OFF -DLLVM_ENABLE_PLUGINS=OFF > setup.log 2>&1 \
        || { tail -30 setup.log; exit 1; }
    echo "${profile[*]-}" > "$out/profile"
fi
[ -z "$counted" ] || export LLVM_PROFILE_FILE=/dev/null # LLVM's own tools run while it is built: they are not what is counted
"$root/tools/slot.sh" ninja -C "$out" LLVMBitReader LLVMCore LLVMSupport > build.log 2>&1 || { grep -B2 -A12 -E "error:|FAILED" build.log | cut -c1-300 | head -60; exit 1; }
ls "$out"/lib/*.a | while read -r lib; do printf '%s: %s\n' "$lib" "$(lipo -archs "$lib")"; done
