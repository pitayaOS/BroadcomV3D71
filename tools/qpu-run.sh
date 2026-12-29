#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# qpu-run.sh: builds build/qpu-run (tools/qpu-run.c) with the unpacker of Mesa's instructions from build/mesa, and the driver's layout of textures.
# Steps of tools/series.sh build it while others run it: it is made in a folder of its own and put in place at once, so that it is never missing.
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"
new="$(mktemp -d "$root/build/qpu-run.XXXXXX")"; trap 'rm -rf "$new"' EXIT
flags=(); while IFS= read -r f; do flags+=("$f"); done < build/mesa/flags
(cd build/mesa/out && cc "${flags[@]}" -O2 -Wall -I"$root/BroadcomV3D71MTLDriver" -fblocks -x objective-c -c "$root/tools/qpu-run.c" -o "$new/qpu-run.o")
xcrun clang -O2 -fobjc-arc -c BroadcomV3D71MTLDriver/BroadcomV3D71Tiling.m -o "$new/tiling.o"
cc "$new/qpu-run.o" "$new/tiling.o" build/mesa/out/src/broadcom/qpu/libbroadcom_qpu.a build/mesa/out/src/util/libmesa_util.a build/mesa/out/src/util/libmesa_util_simd.a \
    build/mesa/out/src/c11/impl/libmesa_util_c11.a -framework Foundation -lz -o "$new/qpu-run"
mv -f "$new/qpu-run" build/qpu-run
