#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# layouts.sh [<soft.dylib, not used>]: where the levels, layers and slices of a texture lie, against Mesa's own v3d_setup_slices() (tools/layouts.c), for 200,000 made-up textures. Then with four mistakes in ours, each of
# which it has to find. Some seconds. Needs Mesa's source and build in build/mesa.
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"; m="$PWD/build/mesa"; o="$PWD/build/layouts"; mkdir -p "$o/none"
flags="$(python3 - "$m/out/compile_commands.json" <<'P'
import json,shlex,sys
for c in json.load(open(sys.argv[1])):
    if c["file"].endswith("v3dx_tfu.c") and "V3D_VERSION=71" in c["command"]:
        w=shlex.split(c["command"])[1:]
        print(shlex.join(x for i,x in enumerate(w) if (x.startswith(("-I","-D","-std","-isysroot","-f","-m","-arch")) or (i and w[i-1] in ("-isysroot","-arch","-include","-isystem")) or x in ("-include","-isystem")) and not x.startswith(("-flto", "-DV3D_VERSION"))))  # (v3d_resource.c is for every V3D)
        break
P
)"
[ -n "$flags" ] || { echo "layouts: Mesa's build has no file of the V3D driver"; exit 1; }
echo '#pragma once /* macOS has no libdrm: what v3d_resource.c names of it, none of which is called */
int drmIoctl(int fd, unsigned long request, void *arg);
#define DRM_SYNCOBJ_WAIT_FLAGS_WAIT_ALL 0
static inline int drmSyncobjWait(int fd, unsigned *handles, unsigned count, long long until, unsigned flags, unsigned *first) { (void)fd; (void)handles; (void)count; (void)until; (void)flags; (void)first; return 0; }' > "$o/none/xf86drm.h"
(cd "$m/out" && eval "xcrun clang $flags" -w -DNDEBUG -I"$o/none" -I"$m/src/include" -I"$m/src/src/gallium" -I"$m/src/src/gallium/include" -I"$m/src/src/gallium/auxiliary" -I"$m/src/src/gallium/drivers/v3d" -c "$root/tools/layouts.c" -o "$o/mesa.o"
    eval "xcrun clang $flags" -w -DNDEBUG -I"$o/none" -c "$m/src/src/broadcom/common/v3d_tiling.c" -o "$o/tiling.o")
try() { # <name> <Tiling.m> [<how many>]
    xcrun clang -fobjc-arc -fmodules -w -O1 -IBroadcomV3D71MTLDriver -IBroadcomV3D71 -c "$2" -o "$o/$1-tiling.o"; xcrun clang -fobjc-arc -fmodules -w -O1 -IBroadcomV3D71MTLDriver -IBroadcomV3D71 -c tools/layouts-ours.m -o "$o/ours.o"
    xcrun clang -framework Foundation -Wl,-dead_strip -o "$o/$1" "$o/mesa.o" "$o/tiling.o" "$o/ours.o" "$o/$1-tiling.o" "$m/out/src/util/libmesa_util.a" "$m/out/src/util/libmesa_util_simd.a" "$m/out/src/c11/impl/libmesa_util_c11.a" -lz 2> "$o/$1-link.txt" || { cat "$o/$1-link.txt"; return 1; }
    "$o/$1" ${3:+"$3"}
}
try plain BroadcomV3D71MTLDriver/BroadcomV3D71Tiling.m; missed=0
planted() { # <name> <what is there> <the mistake>
    python3 -I - BroadcomV3D71MTLDriver/BroadcomV3D71Tiling.m "$o/$1.m" "$2" "$3" <<'P'
import sys
s = open(sys.argv[1]).read()
assert s.count(sys.argv[3]) == 1, "layouts: a planted mistake has lost its place: " + sys.argv[3]
open(sys.argv[2], "w").write(s.replace(sys.argv[3], sys.argv[4]))
P
    if try "$1" "$o/$1.m" 20000 > "$o/$1.txt"; then echo "layouts: $1: NOT FOUND"; missed=1; else echo "layouts: $1: found, $(tail -1 "$o/$1.txt" | grep -o '[0-9]* are not.*')"; fi
}
planted no-page-before-level-1 'total = (total + kPage - 1) / kPage * kPage;' ''
planted no-padding 'return rows < kCacheRows ? 0 : kPageRowsAndAHalf - inCache;' 'return 0;'
planted sizes-of-level-0 'uint32_t w = i < 2 ? l->width' 'uint32_t w = i < 3 ? l->width'
planted layers-at-pages 'alignTo(tree->level[0].offset + tree->level[0].size, 64)' 'alignTo(tree->level[0].offset + tree->level[0].size, 4096)'
[ $missed = 0 ] && echo "layouts: ok, and all four mistakes found" || { echo "layouts: FAILED"; exit 1; }
