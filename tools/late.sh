#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# late.sh <soft.dylib> | <folder of recorded requests> <list of numbers>: whether a program that a draw's numbers are put into late (V3DC_LATE) gives the bits of the one for any numbers, and one that ends where
# no pixel is left those of the one that goes on (V3DC_ENDS_AS_WRITTEN): tools/late.c, for whole functions in the V3D in software. The first: for functions of our own, those of tools/coversrandom.py and
# tools/films.metal, as the plug-in asks for their programs. The second: for what a Pi has written down (V3DASKED=1, v3dasked=1), with sets of numbers as tools/late.c has them in NUMBERS=. Both hold what
# belongs to macOS, and stay out of this repository.
# Then once more with a V3D that rounds otherwise wherever a real one may (ODD=255), for the older chip, with places put to the nearest 1/256 of a pixel, and with other words where the program is said not to look;
# and three planted mistakes have to be found. SETS=<n> (12), SCENES=<n> (5): how much of all that.
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"; [ $# = 1 ] || [ $# = 2 ] || { sed -n '6,13p' "$0"; exit 2; }
work=build/late; mkdir -p "$work"; llvm="${LLVM:-/opt/homebrew/opt/llvm}"; failed=0; unset V3DKNOWNNOW V3DKNOWN SET SHOW TRACE PLANT AGAINST ODD PLACES NUMBERS ONLY CHANNELS
[ -f build/compiler/pipeline.o ] || { echo "late: FAILED: no build/compiler/pipeline.o: tools/compiler.sh" >&2; exit 1; }
libs=(broadcom/compiler/libbroadcom_compiler broadcom/qpu/libbroadcom_qpu broadcom/libbroadcom_v3d compiler/nir/libnir compiler/libcompiler util/libmesa_util util/libmesa_util_simd util/blake3/libblake3 c11/impl/libmesa_util_c11)
flags=(); while IFS= read -r f; do flags+=("$f"); done < build/mesa/flags
objects=(); for o in build/compiler/*.o; do [ "$(basename "$o")" = airc.o ] || objects+=("$o"); done
archives=(); for lib in "${libs[@]}"; do archives+=("build/mesa/out/src/$lib.a"); done
(cd build/mesa/out && cc "${flags[@]}" -O2 -Wall -Wno-unused-function -I"$root/BroadcomV3D71MTLDriver" -I"$root/tools" -I"$root/compiler" -fblocks -x objective-c -c "$root/tools/late.c" -o "$root/$work/late.o")
xcrun clang -O2 -fobjc-arc -c BroadcomV3D71MTLDriver/BroadcomV3D71Tiling.m -o "$work/tiling.o"
read -r -a more <<< "$("$llvm/bin/llvm-config" --libs bitreader core)"
c++ "$work/late.o" "$work/tiling.o" "${objects[@]}" "${archives[@]}" -L"$llvm/lib" "${more[@]}" -Wl,-rpath,"$llvm/lib" -framework Foundation -lz -o "$work/late" 2>&1 | { grep -v "ld: warning" || true; }
numbers=()
if [ $# = 2 ]; then
    asked="$1"; numbers=(NUMBERS="$2")
else
    soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; asked="$work/kept/asked"; rm -rf "$work/kept" "$work/written" "$work/random"; mkdir -p "$work/kept" "$work/written" "$work/random" build/coversrandom
    with=(V3DASKED=1 V3DCACHE="$PWD/$work/kept" V3DKNOWN=0 V3DPATCH=10 V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" DYLD_INSERT_LIBRARIES="$soft")
    python3 tools/coversrandom.py written "$work/written"; WIDER=1 python3 tools/coversrandom.py make "$work/random" 5 150
    xcrun clang -fobjc-arc -O1 -mmacosx-version-min=26.0 -framework Foundation -framework Metal tools/coversrandom.m -o "$work/run"
    for one in written random; do
        xcrun metal -w -mmacosx-version-min=26.0 -o "$work/$one/covers.metallib" "$work/$one"/*.metal
        env "${with[@]}" "$work/run" "$work/$one" asks > "$work/$one.log" 2>&1 || { echo "late: FAILED: $one ended early"; exit 1; }
    done
    sed -n 's/^\([^ ]*\) [^ ]* [^ ]* [^ ]* [^ ]* [^ ]* [^ ]* [^ ]* [^ ]* \([^ ]*\) .*/\1 \2/p' "$work"/{written,random}/cases.txt \
        | sed -E 's/(BGR10_XR|BGRA10_XR|BGRA8|RGBA|RGB10|RG11|RGB9)[A-Za-z0-9_]*/4/g; s/RG[0-9][A-Za-z0-9_]*/2/g; s/R[0-9][A-Za-z0-9_]*/1/g' > "$work/channels.txt"
    export CHANNELS="$PWD/$work/channels.txt"
    xcrun metal -w -mmacosx-version-min=26.0 -o "$work/films.metallib" tools/films.metal
    xcrun clang -fobjc-arc -O1 -mmacosx-version-min=26.0 -framework Foundation -framework Metal tools/films.m -o "$work/films"
    env "${with[@]}" "$work/films" "$work/films.metallib" "$work/pictures" > "$work/films.log" 2>&1 || { echo "late: FAILED: films ended early"; exit 1; }
fi
export SETS="${SETS:-12}" SCENES="${SCENES:-5}"; list=(); while IFS= read -r f; do list+=("$f"); done < <(find "$asked" -name '*.v3dca' | sort); [ ${#list[@]} != 0 ] || { echo "late: FAILED: nothing was asked for"; exit 1; }
one() { # <name> <what the environment has>...
    local name="$1"; shift; env ${numbers[@]+"${numbers[@]}"} "$@" "$work/late" "${list[@]}" > "$work/$name.txt" 2>&1 || echo "exit $?" >> "$work/$name.txt"
}
one plain SAYS=1 & one odd ODD=255 SEED=2 & one older V3DPATCH=7 SEED=3 & one places PLACES=0xffffffff SEED=4 & wait
one used PLANT=used SEED=5 & one ends AGAINST=0x40000000 SEED=6 & one ends-odd AGAINST=0x40000000 ODD=255 SEED=7 & one before PLANT=before SEED=8 & wait
one start PLANT=start SEED=9 & one way PLANT=way SEED=10 & wait
python3 - "$work" <<'END' || failed=1
import re, sys
work, wrong = sys.argv[1], 0
for name, planted, what in (("plain", 0, "numbers put in late"), ("odd", 0, "a V3D that rounds otherwise"), ("older", 0, "the older chip"), ("places", 0, "places put to 1/256 of a pixel"), ("used", 0, "other words where it does not look"),
                            ("ends", 0, "programs that end early"), ("ends-odd", 0, "the same, rounding otherwise"), ("before", .2, "planted: the program of the numbers before"), ("start", 0.002, "planted: numbers put in at the start"),
                            ("way", .002, "planted: the other of two ways")):
    text = open(f"{work}/{name}.txt", errors="replace").read()
    line = re.search(r"(\d+) functions, (\d+) that may have such programs; without numbers (\d+) are the very program, (\d+) refused; (\d+) do not run here; (\d+) sets run: (\d+) with OTHER BITS", text)
    if line is None:
        print(f"late: FAILED: {what}: {text.strip().splitlines()[-1][:200] if text.strip() else 'nothing'}"); wrong = 1; continue
    functions, may, very, refused, not_run, sets, other = map(int, line.groups())
    print(f"{what}: {may} functions of {functions}, {refused} refused; {sets} sets of numbers run, {other} with other bits")
    if planted == 0 and (other != 0 or very + refused < may or sets == 0 or "exit" in text.splitlines()[-1]): print(f"late: FAILED: {what}"); wrong = 1
    if planted != 0 and other < planted * sets: print(f"late: FAILED: {what}: it is not found"); wrong = 1
sys.exit(wrong)
END
[ $failed = 0 ] && echo "late: ok" || { echo "late: FAILED"; exit 1; }
