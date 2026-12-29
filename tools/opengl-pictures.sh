#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# opengl-pictures.sh <soft.dylib> [<drawing>...]: the drawings of tools/opengl/drawings.c by Apple's OpenGL with our driver on a V3D in software (build/soft/soft.dylib, from tools/soft/build.sh),
# each compared with the picture that this Mac's own GPU left in build/opengl/here. No Pi is needed, and nothing is drawn by this Mac's GPU: tools/opengl.sh has to have done that, and to have
# built the program. (REFERENCE=<folder>: other pictures than build/opengl/here.) What the V3D in software cannot draw is in the list below with the reason, and is not drawn without a name.
# "border" is drawn twice: OpenGL mixes a border's colour into the picture itself as long as our device says that it has none, and leaves it to the device with V3DBORDER=1.
# "coverage" is compared with a picture that is worked out: it asks for a quarter of the samples and turns that round (glSampleCoverage(0.25, GL_TRUE)), so three of four are covered. This Mac's GPU
# leaves out the turning and covers one, always of the same place; what all four gave is in "samples", and so all less its picture, and the ground once more, is what is right.
# It FAILS where more than 40 pixels are apart by more than 3 of 255 (edges are counted by each GPU by its own corners; with four samples a pixel not one,
# as a pixel at an edge then has a share, which is the same to both GPUs), or a job failed. The pictures stay in build/opengl/software.
set -euo pipefail; cd "$(dirname "$0")/.."; soft="$(cd "$(dirname "${1:?soft.dylib}")" && pwd)/$(basename "$1")"; shift
here="${REFERENCE:-build/opengl/here}"; out=build/opengl/software; mkdir -p "$out"
left=""
drawings=("$@"); if [ ${#drawings[@]} = 0 ]; then
    while read -r d; do why="$(tr -s ' \n' '\n\n' <<< "$left" | sed -n "s/^$d://p")"; if [ -n "$why" ]; then echo "$d: not drawn: ${why//_/ }"; else drawings+=("$d"); fi; done < <(LIST=1 build/opengl/drawings)
    drawings+=(border+)
fi
one() { # (perl: a drawing that waits for ever is ended; a system's program would drop the inserted library, so it is named only there)
    local d="${1%+}" to="$out"; [ "$d" = "$1" ] || { to="$out/own"; mkdir -p "$to"; export V3DBORDER=1; }
    : > "$out/$1.rgba" # (nothing is left there of a run before)
    V3DNUMBER=1 V3DLOG=1 V3DCACHE="${V3DCACHE:-}" V3DSTALE="${V3DSTALE:-5a}" V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" PUTIN="$soft" \
        perl -e '$ENV{DYLD_INSERT_LIBRARIES} = $ENV{PUTIN}; alarm 60; exec @ARGV' build/opengl/drawings "$to" "$d" > "$out/$1.txt" 2>&1 || true
    [ "$d" = "$1" ] || mv "$to/$d.rgba" "$out/$1.rgba"
}
n=0; for d in "${drawings[@]}"; do one "$d" & n=$((n + 1)); [ $((n % 4)) != 0 ] || wait; done; wait
python3 -I - "$here" "$out" "${drawings[@]}" <<'END'
import re, sys
here, out, wrong = sys.argv[1], sys.argv[2], 0
for d in sys.argv[3:]:
    said = open(f"{out}/{d}.txt", errors="replace").read()
    why = re.search(r"(soft: job \d+, a \w+: (?!done).*|.*(?:left out|no program|nothing is drawn with).*|.*(?:: WRONG).*)", said)
    if "renderer Broadcom" not in said: why = re.search(r"()", "it was not drawn by our device")
    try: a = open(f"{here}/{d.rstrip('+')}.rgba", "rb").read()
    except OSError: a = b""
    if d == "coverage" and a:
        a = bytes(max(0, min(255, whole - one + ground)) for whole, one, ground in zip(open(f"{here}/samples.rgba", "rb").read(), a, (26, 26, 51, 255) * 4096))
    try: b = open(f"{out}/{d}.rgba", "rb").read()
    except OSError: b = b"\1"
    far = [i // 4 for i in range(0, len(a), 4) if max(abs(x - y) for x, y in zip(a[i:i + 4], b[i:i + 4])) > 3] if len(a) == len(b) else [0] * 4096
    bad = len(far) > (0 if "sample" in d or "coverage" in d else 40) or why is not None
    wrong += bad
    if bad: print(f"{d}: FAILED: {len(far)} of 4096 pixels apart{': ' + (why.group(0)[:200] or why.string) if why else f', the first at {far[0] % 64}, {far[0] // 64}: {tuple(b[4 * far[0]:4 * far[0] + 4])}, not {tuple(a[4 * far[0]:4 * far[0] + 4])}'}")
    elif len(sys.argv) < 8 or far: print(f"{d}: {len(far)} of 4096 pixels apart")
print(f"opengl-pictures: {len(sys.argv) - 3 - wrong} of {len(sys.argv) - 3} alike")
sys.exit(wrong != 0)
END
