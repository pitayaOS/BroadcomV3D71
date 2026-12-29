#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# copywords.sh [<folder with Mesa's src and out, build/mesa>]: tools/copywords.c, compiled as Mesa's build compiles v3dx_tfu.c for this GPU, with the kext's V3DCopy.cpp. Then the same with two mistakes,
# which it has to find: rows counted in bytes, a height without what is below the picture.
set -euo pipefail; cd "$(dirname "$0")/.."; m="$(cd "${1:-build/mesa}" && pwd)"; o="$PWD/build/copywords"; mkdir -p "$o"; root="$PWD"
flags="$(python3 - "$m/out/compile_commands.json" <<'P'
import json,shlex,sys
for c in json.load(open(sys.argv[1])):
    if c["file"].endswith("v3dx_tfu.c") and "V3D_VERSION=71" in c["command"]:
        w=shlex.split(c["command"])[1:]
        print(shlex.join(x for i,x in enumerate(w) if (x.startswith(("-I","-D","-std","-isysroot","-f","-m","-arch")) or (i and w[i-1] in ("-isysroot","-arch","-include","-isystem")) or x in ("-include","-isystem")) and not x.startswith("-flto")))
        break
P
)"
[ -n "$flags" ] || { echo "copywords: Mesa's build has no v3dx_tfu.c for V3D 7.1"; exit 1; }
cat > "$o/made.cpp" <<'P'
#include "V3DCopy.h"
#include "BroadcomV3D71Interface.h"
#include <cstring>
extern "C" bool made(uint32_t width, uint32_t height, uint32_t stride, uint32_t padded, uint32_t cpp, uint32_t layout, uint32_t from, uint32_t to, uint32_t words[6]) {
    V3DCopy copy;
    if (copy.make({ .from = from, .to = to, .width = width, .height = height, .rowBytes = stride, .paddedHeight = padded, .pixelBytes = static_cast<uint8_t>(cpp), .layout = static_cast<uint8_t>(layout) })) return false;
    static_assert(sizeof(copy.words) == 24);
    memcpy(words, &copy.words, 24);
    return true;
}
P
mkdir -p "$o/none"; echo '#pragma once /* macOS has no libdrm: these are the names of it that v3dx_tfu.c needs. What Mesa hands to the system comes to tools/copywords.c */
int drmIoctl(int fd, unsigned long request, void *arg);
#define DRM_SYNCOBJ_WAIT_FLAGS_WAIT_ALL 0
static inline int drmSyncobjWait(int fd, unsigned *handles, unsigned count, long long until, unsigned flags, unsigned *first) { (void)fd; (void)handles; (void)count; (void)until; (void)flags; (void)first; return 0; }' > "$o/none/xf86drm.h"
(cd "$m/out" && eval "xcrun clang $flags" -w -DNDEBUG -I"$o/none" -I"$m/src/src/gallium" -I"$m/src/src/gallium/drivers/v3d" -c "$root/tools/copywords.c" -o "$o/mesa.o")
try() { # <name> <V3DCopy.cpp>
    xcrun clang++ -std=gnu++20 -w -DV3D_HOST_TESTS=1 -IBroadcomV3D71 -o "$o/$1" "$o/made.cpp" "$2" "$o/mesa.o" "$o/formats.o" "$o/tiling.o" && "$o/$1"
}
(cd "$m/out" && eval "xcrun clang $flags" -w -DNDEBUG -I"$o/none" -I"$m/src/src/gallium" -I"$m/src/src/gallium/drivers/v3d" -c "$m/src/src/gallium/drivers/v3d/v3dx_format_table.c" -o "$o/formats.o"
    eval "xcrun clang $flags" -w -DNDEBUG -I"$o/none" -c "$m/src/src/broadcom/common/v3d_tiling.c" -o "$o/tiling.o")
try plain BroadcomV3D71/V3DCopy.cpp
sed 's|\.iis = move.rowBytes / cpp|.iis = move.rowBytes|' BroadcomV3D71/V3DCopy.cpp > "$o/bytes.cpp"; sed 's|move.paddedHeight / down << kStrideShift|(move.height + down - 1) / down << kStrideShift|' BroadcomV3D71/V3DCopy.cpp > "$o/padding.cpp"
for f in bytes padding; do ! cmp -s "$o/$f.cpp" BroadcomV3D71/V3DCopy.cpp || { echo "copywords: $f was not planted"; exit 1; }; ! try $f "$o/$f.cpp" > "$o/$f.txt" || { echo "copywords: the mistake \"$f\" was not found"; exit 1; }; echo "planted $f: found"; done
