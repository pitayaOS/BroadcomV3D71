#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# extremes.sh: shaders as large, as deep and as odd as they can be (tools/extremes.py), through the compiler that tools/compiler.sh leaves, on a stack of 512 KB as macOS gives it to most threads: a program or an error comes
#   back each time, in no more than 3 GB; and what takes too long is given up (V3DC_MOST_MS). Two at a time, some two minutes.
# extremes.sh planted    the compiler with one mistake each, which this has to find
set -euo pipefail; cd "$(dirname "$0")/.."; work="$(mktemp -d "${TMPDIR:-/tmp}/extremes.XXXXXX")"; trap 'rm -rf "$work"' EXIT; airc="$PWD/build/compiler/plugin/airc"; [ -x "$airc" ] || { echo "extremes: FAILED: no $airc: tools/compiler.sh"; exit 1; }
late() { # <airc>: what takes a quarter of a minute is given up after two seconds of the processor's; and what comes behind it on the same thread is not
    python3 -I - "$1" "$work" <<'P'
import os, subprocess, sys, time
airc, work = sys.argv[1:]; g = {}; sys.argv = ["x"]; exec(compile(open("tools/extremes.py").read().replace("sys.exit(main())", ""), "extremes.py", "exec"), g); files = []
for name, n in ("many arrays", 256), ("one long sum", 16):
    f = f"{work}/l{n}"; open(f + ".metal", "w").write(g["K"][name](n)); subprocess.run(["xcrun", "metal", "-w", "-mmacosx-version-min=26.0", "-o", f + ".metallib", f + ".metal"], check=True)
    b = open(f + ".metallib", "rb").read(); at = b.index(b"\xde\xc0\x17\x0b"); open(f + ".bc", "wb").write(b[at:at + 20 + int.from_bytes(b[at + 12:at + 16], "little")]); files.append(f + ".bc")
began = time.time()
try: said = subprocess.run([airc, "--kernel", files[1], "64", "1", "1"], env=dict(os.environ, ALLOW="0xffff", V3DC_MOST_MS="2000", AIRC_BEFORE=files[0]), capture_output=True, text=True, timeout=120).stdout.strip().split("\n")
except subprocess.TimeoutExpired: said = ["more than 120 s", ""]
good = "minutes to compile" in said[0] and "compiles:" in " ".join(said[1:]); print(f"late: {'ok' if good else 'FAILED'}: {time.time() - began:.0f} s: {' | '.join(s[:120] for s in said[:2])}"); sys.exit(not good)
P
}
if [ "${1:-}" = planted ]; then
    missed=0; flags=(); while IFS= read -r f; do flags+=("$f"); done < build/mesa/plugin/flags; root="$PWD"
    plant() { # <name> <source> <what is there> <what is there instead> <how it is to be found>...
        local name="$1" file="$2" from="$3" to="$4"; shift 4
        python3 -I - "compiler/$file" "$work/$file" "$from" "$to" <<'P' || { echo "$name: FAILED: there is no such place any more"; missed=1; return 0; }
import sys
path, out, old, new = sys.argv[1:]; text = open(path).read()
if text.count(old) != 1: sys.exit(1)
open(out, "w").write(text.replace(old, new))
P
        (cd build/mesa/plugin-arm64e && xcrun clang -arch arm64 -mmacosx-version-min=26.5 -O2 "${flags[@]}" -I"$root/build/llvm/src/llvm/include" -I"$root/build/llvm/out/include" -I"$root/compiler" -w -c "$work/$file" -o "$work/own.o")
        local objects=() one; for one in build/compiler/plugin/*.o; do case "$one" in */"${file%.c}.o"|*/made.o) ;; *) objects+=("$one");; esac; done
        xcrun clang++ -arch arm64 -mmacosx-version-min=26.5 -flto=thin -w -Wl,-dead_strip "${objects[@]}" "$work/own.o" build/mesa/plugin/*.a build/llvm/out/lib/libLLVM{BitReader,Core,BitstreamReader,Remarks,BinaryFormat,TargetParser,Support,Demangle}.a -o "$work/airc" 2> "$work/link.txt" \
            || { echo "$name: FAILED: it does not link: $(grep -m1 rror "$work/link.txt")"; missed=1; return 0; }
        if "$@" > "$work/said.txt" 2>&1; then echo "$name: NOT FOUND"; missed=1; else echo "$name: found: $(grep -m1 -E 'DIED|MEMORY|NO PROGRAM|FAILED' "$work/said.txt" | grep -oE '[0-9]+: (DIED|MORE|NO PROG).*|FAILED.*' | cut -c1-100)"; fi
    }
    plant "the compiler stays on the stack of whoever asks" room.c "	return roomy;" "	return true;" env SIZES="4096" python3 -I tools/extremes.py "$work/airc" "one long sum"
    plant "every call is written out, however many" air.c "enum { MOST_VALUES = 1000000," "enum { MOST_VALUES = 2000000000," env SIZES="64" MOST=40 python3 -I tools/extremes.py "$work/airc" "calls that double"
    plant "a function of some thousand values is refused" air.c "enum { MOST_VALUES = 1000000," "enum { MOST_VALUES = 10000," env SIZES="256" python3 -I tools/extremes.py "$work/airc" "matrices"
    plant "nobody looks at the time" pipeline.c "!v3d_gives_up && spent() > ends_at" "!v3d_gives_up && spent() > ends_at * 1000" late "$work/airc"
    plant "behind one that was given up the next one is, too" pipeline.c "_create(bitcode, bytes, options); });
		return made;
	}
	v3d_gives_up = false;" "_create(bitcode, bytes, options); });
		return made;
	}" late "$work/airc"
    exit $missed
fi
kinds() { python3 -I - "$1" <<'P'
import sys
g = {}; which = int(sys.argv[1]); sys.argv = ["x"]; exec(compile(open("tools/extremes.py").read().replace("sys.exit(main())", ""), "extremes.py", "exec"), g); print("\n".join(k for i, k in enumerate(g["K"]) if i % 2 == which))
P
}
lane() { local a=() k; while IFS= read -r k; do a+=("$k"); done < <(kinds "$1"); MOST="${MOST:-25}" SIZES="${SIZES:-1 16 64 256 1024}" python3 -I tools/extremes.py "$airc" "${a[@]}" > "$work/$1.txt" 2>&1; }
code=0; lane 0 & a=$!; lane 1 & b=$!; wait $a || code=1; wait $b || code=1; grep -hv '^extremes:' "$work"/[01].txt; late "$airc" || code=1
[ $code = 0 ] && echo "extremes: ok: $(grep -hvc '^extremes:' "$work"/[01].txt | paste -sd+ - | bc) kinds, each a program or an error" || { echo "extremes: FAILED"; exit 1; }
