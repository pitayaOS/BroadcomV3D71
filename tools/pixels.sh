#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# pixels.sh [<words>]: the instructions that decide whether a pass has to load its tiles, as the plug-in reads them (BroadcomV3D71Covered.c), against Mesa's unpacker: tools/pixels.c
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"
flags=(); while IFS= read -r f; do flags+=("$f"); done < build/mesa/flags
(cd build/mesa/out && cc "${flags[@]}" -O2 -Wall -I"$root/BroadcomV3D71MTLDriver" -c "$root/tools/pixels.c" -o "$root/build/pixels.o")
cc -O2 -Wall build/pixels.o "${COVERED:-BroadcomV3D71MTLDriver/BroadcomV3D71Covered.c}" -IBroadcomV3D71MTLDriver -Icompiler build/mesa/out/src/broadcom/qpu/libbroadcom_qpu.a build/mesa/out/src/util/libmesa_util.a \
    build/mesa/out/src/util/libmesa_util_simd.a build/mesa/out/src/c11/impl/libmesa_util_c11.a -lz -o build/pixels
build/pixels "$@"
