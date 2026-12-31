#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# aside.sh <soft.dylib>: functions that hold more numbers than there are registers (tools/aside.metal, by the program of tools/aside.m), by our plug-in on the V3D in software, for both chips: the same results
# as this Mac's GPU where they are of whole numbers, and in the rounds of their loops no other lookups than their own: what is put aside is what no loop needs (item 72 of compiler/mesa.patch).
#   aside.sh planted <soft.dylib> [<words of a name>]    the compiler with one mistake each, which this has to find (a minute for each, most of it for the linker). Needs what tools/compiler.sh needs
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"
if [ "${1:-}" = planted ]; then
    soft="${2:?the V3D in software}"; only="${3:-}"; work="$(mktemp -d "${TMPDIR:-/tmp}/planted.XXXXXX")"; trap 'rm -rf "$work"' EXIT; missed=0; arch=(-arch arm64 -mmacosx-version-min=26.5)
    flags=(); while IFS= read -r f; do [ "$f" = -flto=thin ] || flags+=("$f"); done < build/mesa/plugin/flags
    objects=(); for o in build/compiler/plugin/*.o; do [ "${o##*/}" = airc.o ] || objects+=("$o"); done
    for lib in BitReader Core BitstreamReader Remarks BinaryFormat TargetParser Support Demangle; do objects+=("build/llvm/out/lib/libLLVM$lib.a"); done
    plant() { # <name> <file of Mesa's compiler> <what is there> <what is there instead>
        case "$1" in *"$only"*) ;; *) return;; esac
        python3 -I - "build/mesa/src/src/broadcom/compiler/$2" "$work/$2" "$3" "$4" <<'EOF' || { echo "$1: FAILED: there is no such place any more"; missed=1; return; }
import sys
text = open(sys.argv[1]).read()
if text.count(sys.argv[3]) != 1: sys.exit(1)
open(sys.argv[2], "w").write(text.replace(sys.argv[3], sys.argv[4]))
EOF
        rm -rf "$work/v.bundle"; cp -R build/BroadcomV3D71MTLDriver.bundle "$work/v.bundle"
        (cd build/mesa/plugin-arm64 && xcrun clang "${arch[@]}" -O3 "${flags[@]}" -w -c "$work/$2" -o "$work/planted.o")
        # (it comes before Mesa's libraries, which have the same file as it should be)
        xcrun clang++ "${arch[@]}" -flto=thin -dynamiclib -Wl,-dead_strip -Wl,-exported_symbols_list,build/compiler/plugin/exports -install_name @loader_path/../Frameworks/libBroadcomV3D71Compiler.dylib \
            "$work/planted.o" "${objects[@]}" build/mesa/plugin/*.a -o "$work/v.bundle/Contents/Frameworks/libBroadcomV3D71Compiler.dylib"
        codesign -f -s - "$work/v.bundle/Contents/Frameworks/libBroadcomV3D71Compiler.dylib" "$work/v.bundle" 2> /dev/null
        if V3DBUNDLE="$work/v.bundle" bash tools/aside.sh "$soft" > "$work/said.txt" 2>&1; then echo "$1: FAILED: nobody saw it"; missed=1; else echo "$1: seen: $(grep -m 1 "FAILED" "$work/said.txt" | cut -c1-200)"; fi
    }
    plant "a fetch in a loop costs as much as any" vir_register_allocate.c "powf(block->weight, 0.75f)" "1.0f"
    exit $missed
fi
soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"; work="${KEEP:-$(mktemp -d "${TMPDIR:-/tmp}/aside.XXXXXX")}"; [ -n "${KEEP:-}" ] || trap 'rm -rf "$work"' EXIT; mkdir -p "$work"; failed=0
export V3DBUNDLE="${V3DBUNDLE:-$root/build/BroadcomV3D71MTLDriver.bundle}" V3DCACHE=
xcrun metal -w -mmacosx-version-min=26.0 -o "$work/aside.metallib" tools/aside.metal
for with in "" "$soft"; do
    xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -Wall -Wextra -framework Foundation -framework Metal tools/aside.m ${with:+"$with"} -o "$work/aside${with:+-soft}" 2>&1 | { grep -v "built for newer" || true; }
done
# counts <function> <n> <patch>: the lookups, the thread switches and the instructions of all 64 groups of 16 lanes together, into $lookups, $switches and $steps
counts() {
    local name="$1-$2-$3"; rm -rf "$work/$name"; mkdir "$work/$name"
    V3DPATCH="$3" V3DBASE=0x1000 V3DSOFTTRACE="$work/$name/trace" "$work/aside-soft" "$work/aside.metallib" "$1" "$2" > "$work/$name/said.txt" 2> "$work/$name/log.txt" || { echo "aside: FAILED: $1 with $2, patch $3"; failed=1; }
    # what is no whole number goes its own way in the last digit
    "$work/aside" "$work/aside.metallib" "$1" "$2" > "$work/$name/mac.txt"
    [[ " distances listed " == *" $1 "* ]] || cmp -s "$work/$name/mac.txt" "$work/$name/said.txt" || { echo "aside: FAILED: other results than this Mac's GPU: $1 with $2, patch $3"; failed=1; }
    if [ -f "$work/$name/trace" ]; then
        read -r lookups switches steps < <(python3 -I - "$work/$name/trace" <<'EOF'
import sys
words = memoryview(open(sys.argv[1], "rb").read()).cast("I"); i = lookups = switches = steps = 0 # (tools/qpu-run.c says what they are)
while i < len(words):
    kind = words[i] >> 28; lookups += kind == 2; steps += kind == 0; switches += kind == 0 and words[i] >> 20 & 1; i += {1: 18, 2: 17, 3: 34, 6: 3}.get(kind, 1)
print(lookups, switches, steps)
EOF
)
    else # a kernel: from its job
        V3DPATCH="$3" V3DBASE=0x1000 V3DLISTS="$work/$name" "$work/aside-soft" "$work/aside.metallib" "$1" "$2" > /dev/null 2>&1 || true
        read -r lookups switches steps < <(QPURUN_STEPS=1 build/qpu-run sim. "$work/$name/compute-000.txt" 2>&1 | sed -n 's/.*for each 16 threads of [0-9]* \([0-9.]*\) instructions and \([0-9.]*\) lookups.* lines, \([0-9.]*\) switches.*/\2 \3 \1/p' | awk '{ print $1 * 64, $2 * 64, $3 * 64 }')
    fi
}
# rounds <function> <n> <greater n> <lookups of its own that a group has more> [<and switches at most>]
rounds() {
    local patch; for patch in 10 7; do
        lookups=0 switches=0 steps=0; counts "$1" "$2" $patch; local l=$lookups s=$switches i=$steps; counts "$1" "$3" $patch
        l=$(((lookups - l) / 64)) s=$(((switches - s) / 64)) i=$(((steps - i) / 64)); echo "$1, patch $patch: $l lookups more for $3 than for $2, of its own $4; $s switches, $i instructions"
        [ "$l" = "$4" ] || { echo "aside: FAILED: $1 fetches in its loops what was put aside: $l lookups, $4 are its own, patch $patch"; failed=1; }
        [ -z "${5:-}" ] || [ "$s" -le "$5" ] || { echo "aside: FAILED: lookups of $1 do not share their waits: $s switches for $l, $5 would do, patch $patch"; failed=1; }
    done
}
rounds held 9 64 55
rounds kept 9 64 55
rounds nested 3 9 72
rounds listed 2 6 960
rounds large 2 6 960
rounds distances 2 6 960
[ $failed = 0 ] && echo "aside: ok" || { echo "aside: FAILED"; exit 1; }
