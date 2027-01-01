#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# shaders.sh: BroadcomV3D71/V3DPrograms.cpp and V3DScenes.cpp from shaders/generate.c and triangle.c, with Mesa's V3D compiler. Fetches and configures Mesa in build/mesa the
# first time. Only needed when a shader changes: its output is in git.
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"; version=26.3.2
sum=a517285df253e605b5f5cb3ed600c2b2d44540e32ce46aa118d244bec89b103d    # our own, of the archive that this driver is built with: Mesa's server has none to compare it with
mkdir -p build/mesa; cd build/mesa; venv/bin/python -c 'import mako, markupsafe, yaml, packaging, setuptools' 2> /dev/null || { rm -rf venv; uv venv -q --python '>=3.10' venv; VIRTUAL_ENV="$PWD/venv" uv pip install -q mako==1.4.3 markupsafe==3.0.4 pyyaml==6.0.5 packaging==26.4 setuptools==84.2.1; } # (macOS's own Python is older than mako takes)
export PATH="$PWD/venv/bin:/opt/homebrew/opt/bison/bin:/opt/homebrew/bin:$PATH" PKG_CONFIG_PATH="$PWD/nodrm/pc" CPATH="$PWD/nodrm/include"
if [ ! -d src ]; then
    [ -f "mesa-$version.tar.xz" ] || curl -sSfLO "https://archive.mesa3d.org/mesa-$version.tar.xz"; echo "$sum  mesa-$version.tar.xz" | shasum -a 256 -c
    mkdir src.part; tar xf "mesa-$version.tar.xz" -C src.part --strip-components 1; mv src.part src
fi
# Our changes to Mesa, with their reasons: compiler/mesa.patch. A tree that has another state of them is not built from.
patched="$(shasum -a 256 "$root/compiler/mesa.patch" | cut -c1-64)"
if [ ! -f src/.broadcomv3d71 ]; then
    patch -s -d src -p1 < "$root/compiler/mesa.patch"; echo "$patched" > src/.broadcomv3d71
elif [ "$(cat src/.broadcomv3d71)" != "$patched" ]; then
    echo "shaders.sh: build/mesa/src has another compiler/mesa.patch applied: remove build/mesa/src and run this again" >&2; exit 1
fi
# a copied folder goes on compiling the source that it was made for, and nothing says so
grep -qF "regenerate $(pwd -P)/src " out/build.ninja 2>/dev/null || rm -rf out
if [ ! -d out ]; then
    # Mesa wants libdrm for this GPU; the compiler uses none of it
    mkdir -p nodrm/include nodrm/pc; printf '#pragma once\n#include <stdint.h>\nstatic inline int drmIoctl(int fd, unsigned long request, void *arg) { return -1; }\n' > nodrm/include/xf86drm.h
    printf 'Name: libdrm\nDescription: an empty stand-in\nVersion: 2.4.200\nCflags: -I%s\nLibs:\n' "$PWD/nodrm/include" > nodrm/pc/libdrm.pc
    meson setup out src --buildtype=release -Db_ndebug=false -Dgallium-drivers=v3d -Dvulkan-drivers= -Dplatforms= -Dglx=disabled -Degl=disabled \
        -Dgbm=disabled -Dopengl=true -Dgles1=disabled -Dgles2=disabled -Dllvm=disabled -Dzstd=disabled -Dshader-cache=disabled \
        -Dbuild-tests=false -Dtools= -Dxmlconfig=disabled -Dexpat=disabled > setup.log
fi
libs=(broadcom/compiler/libbroadcom_compiler broadcom/qpu/libbroadcom_qpu broadcom/libbroadcom_v3d compiler/nir/libnir compiler/libcompiler
      util/libmesa_util util/libmesa_util_simd util/blake3/libblake3 c11/impl/libmesa_util_c11)
"$root/tools/slot.sh" ninja -C out $(printf 'src/%s.a ' "${libs[@]}") > build.log 2>&1 || { grep -A8 -E "error|FAILED" build.log | cut -c1-300 | head -40; exit 1; }
# with the very flags of Mesa's own files: the layout of its structures depends on them
python - "$root/shaders/generate.c" > flags <<'P'
import json, shlex, sys
c = next(c for c in json.load(open("out/compile_commands.json")) if c["file"].endswith("compiler/nir_to_vir.c"))
keep = [a for a in shlex.split(c["command"]) if a[:2] in ("-I", "-D", "-f", "-s", "-O")]
print("\n".join(keep))
P
flags=(); while IFS= read -r f; do flags+=("$f"); done < flags
for made in generate:V3DPrograms triangle:V3DScenes; do
    name="${made%:*}"; out="${made#*:}.cpp"
    (cd out && cc "${flags[@]}" -w -DMESA_VERSION_TEXT="\"$version\"" -c "$root/shaders/$name.c" -o "../$name.o")
    c++ "$name.o" $(printf 'out/src/%s.a ' "${libs[@]}") -lz -o "$name"
    "./$name" > "$out"; mv "$out" "$root/BroadcomV3D71/$out"
done
