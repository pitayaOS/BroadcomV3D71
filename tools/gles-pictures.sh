#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# gles-pictures.sh <soft.dylib> [<drawing>...]: the drawings of tools/gles/drawings.m twice on this Mac, with its own GPU and with our driver on a V3D in software
# (build/soft/soft.dylib, from tools/soft/build.sh), and the two pictures of 64 x 64 compared. No Pi is needed. tools/gles.sh has to have built the program. Not among those that are drawn
# without a name: wide (textures larger than a V3D draws into). What captures prints of its buffers has to be the same too.
# It FAILS where more than 40 pixels are apart by more than 3 of 255 (edges are counted by each GPU by its own corners), or a job failed.
set -euo pipefail; cd "$(dirname "$0")/.."; soft="${1:?soft.dylib}"; shift; out=build/gles/pictures; mkdir -p "$out/here" "$out/ours"
drawings=("$@"); [ ${#drawings[@]} != 0 ] || drawings=(samples samples-deep samples-stencil loop feedback captures triangle layer textured blended etc2 pvrtc deep fetched points instances numbers old old-alpha old-alphas old-texture old-points old-spots old-holes old-planes old-far fans planes rgb wholes)
for d in "${drawings[@]}"; do
    V3DREAL=1 perl -e 'alarm 30; exec @ARGV' build/gles/drawings "$out/here" "$d" > "$out/here/$d.txt" 2>&1 || echo "$d: this Mac's own GPU: exit $?"
    V3DLOG=1 V3DCACHE="${V3DCACHE:-}" V3DBUNDLE="$PWD/build/BroadcomV3D71MTLDriver.bundle" PUTIN="$soft" perl -e '$ENV{DYLD_INSERT_LIBRARIES} = $ENV{PUTIN}; alarm 60; exec @ARGV' build/gles/drawings "$out/ours" "$d" > "$out/ours/$d.txt" 2>&1 || true
done
python3 -I - "$out" "${drawings[@]}" <<'END'
import re, sys
out, wrong = sys.argv[1], 0
for d in sys.argv[2:]:
    said = open(f"{out}/ours/{d}.txt", errors="replace").read()
    why = re.search(r"(soft: job \d+, a \w+: (?!done).*|.*(?:left out|nothing is drawn with).*)", said)
    try: a, b = (open(f"{out}/{side}/{d}.rgba", "rb").read() for side in ("here", "ours"))
    except OSError: a, b = b"", b"\1"
    far = [i // 4 for i in range(0, len(a), 4) if max(abs(x - y) for x, y in zip(a[i:i + 4], b[i:i + 4])) > 3] if len(a) == len(b) else [0] * 4096
    bad = len(far) > 40 or why is not None
    if d == "captures":
        kept = [[l for l in open(f"{out}/{side}/{d}.txt", errors="replace") if l.startswith("captured")] for side in ("here", "ours")]
        bad |= len(kept[0]) != 24 or kept[0] != kept[1]
    wrong += bad
    print(f"{d}: {'FAILED: ' if bad else ''}{len(far)} of 4096 pixels apart{': ' + why.group(0)[:200] if why else ''}")
print(f"gles-pictures: {len(sys.argv) - 2 - wrong} of {len(sys.argv) - 2} alike")
sys.exit(wrong != 0)
END
