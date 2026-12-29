#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# build.sh: build/soft/soft.dylib: the plug-in's device with a V3D in software behind it (soft.m, softgpu.c), to be linked or put into a program
set -euo pipefail; cd "$(dirname "$0")/../.."; root="$PWD"; out="${SOFTOUT:-$root/build/soft}"; mkdir -p "$out"
flags=(); while IFS= read -r f; do flags+=("$f"); done < build/mesa/flags
(cd build/mesa/out && xcrun clang "${flags[@]}" -O2 -Wall -Wno-unused-function -I"$root/BroadcomV3D71MTLDriver" -I"$root/BroadcomV3D71" -fblocks -x objective-c -c "$root/tools/soft/softgpu.c" -o "$out/softgpu.o")
xcrun clang -O2 -Wall -Wextra -Werror -c tools/soft/blocks.c -o "$out/blocks.o"
xcrun clang -O2 -fobjc-arc -c BroadcomV3D71MTLDriver/BroadcomV3D71Tiling.m -o "$out/tiling.o"
xcrun clang++ -std=gnu++20 -O2 -DV3D_HOST_TESTS=1 -IBroadcomV3D71 -c BroadcomV3D71/V3DCopy.cpp -o "$out/copy.o"
xcrun clang++ -std=gnu++20 -O2 -DV3D_HOST_TESTS=1 -IBroadcomV3D71 -c tools/soft/copytakes.cpp -o "$out/copytakes.o"
xcrun clang++ -std=gnu++20 -O2 -DV3D_HOST_TESTS=1 -IBroadcomV3D71 -c BroadcomV3D71/V3DTiles.cpp -o "$out/tiles.o"
xcrun clang++ -std=gnu++20 -O2 -DV3D_HOST_TESTS=1 -IBroadcomV3D71 -c tools/soft/tilestakes.cpp -o "$out/tilestakes.o"
xcrun clang -O2 -g -fobjc-arc -fmodules -Wall -Wextra -Werror -Wno-unused-parameter -Wno-deprecated-declarations -DSOFT -dynamiclib -framework Foundation -framework Metal -framework CoreGraphics -framework IOKit -framework IOSurface -IBroadcomV3D71 \
    -install_name "$out/soft.dylib" -o "$out/soft.dylib" tools/soft/soft.m tools/programs/pretend.m "$out/softgpu.o" "$out/blocks.o" "$out/tiling.o" "$out/copy.o" "$out/copytakes.o" "$out/tiles.o" "$out/tilestakes.o" build/mesa/out/src/broadcom/qpu/libbroadcom_qpu.a \
    build/mesa/out/src/util/libmesa_util.a build/mesa/out/src/util/libmesa_util_simd.a build/mesa/out/src/c11/impl/libmesa_util_c11.a -lz
xcrun clang -O1 -g -fobjc-arc -fmodules -Wall -Wno-deprecated-declarations tools/soft/pictures.m "$out/soft.dylib" -framework MetalFX -o "$out/pictures"
cp tools/soft/kernels.ci.metal "$out/kernels.ci.metal"
xcrun -sdk macosx metal -mmacosx-version-min=26.0 -framework CoreImage "$out/kernels.ci.metal" -o "$out/kernels.ci.metallib"
xcrun clang -O1 -g -fobjc-arc -fmodules -Wall -Wno-deprecated-declarations tools/soft/learned.m "$out/soft.dylib" -framework MetalFX -o "$out/learned"
# whole programs that calculate with MPSGraph and MetalPerformanceShaders. (nets last: tools/soft.sh looks at its time)
for program in graph nets; do
    xcrun clang -O1 -fobjc-arc -Wall -Wno-deprecated-declarations -Itools -framework Foundation -framework Metal -framework MetalPerformanceShaders -framework MetalPerformanceShadersGraph tools/$program.m "$out/soft.dylib" -o "$out/$program"
done
