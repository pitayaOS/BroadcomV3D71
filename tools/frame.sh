#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# frame.sh <soft.dylib> [<random series, 20 if not said>]: whether the GPU is told of a frame that ends where a pass's draws end, and of no smaller one (tools/frame.m). The passes are drawn by this Mac's
# GPU, by the plug-in on the V3D in software, and there once more with whole frames, every tile loaded and all colours (V3DFRAME=0 V3DLOADS=1 V3DIDLE=0: else what the vertices are thought to reach would be wrong in both): with and without the pictures have to be the same bit for bit. The job files say the frames.
# The V3D in software refuses a renderer whose frame is not the binner's, and a clip window that goes on past it. V3DCOVERED=2: these pictures are small, and else no vertices are looked at.
#   frame.sh planted <soft.dylib> [<words of a name>]    the plug-in with one mistake each, which this has to find (about a minute for each). It says something only where frame.sh is ok without
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"
if [ "${1:-}" = planted ]; then
    soft="${2:?the V3D in software}"; only="${3:-}"; work="$(mktemp -d "${TMPDIR:-/tmp}/planted.XXXXXX")"; trap 'rm -rf "$work"' EXIT; missed=0
    plant() { # <name> <what is there> <what is there instead>
        case "$1" in *"$only"*) ;; *) return;; esac
        rm -rf "$work/source" "$work/v.bundle"; cp -R BroadcomV3D71MTLDriver "$work/source"; cp -R build/BroadcomV3D71MTLDriver.bundle "$work/v.bundle"
        python3 -I - "$work/source" "$2" "$3" <<'EOF' || { echo "$1: FAILED: there is no such place any more"; missed=1; return; }
import sys
folder, old, new = sys.argv[1:]; paths = [f"{folder}/BroadcomV3D71{name}" for name in ("RenderPass.m", "Covered.c")]; found = [path for path in paths if open(path).read().count(old) == 1]
if len(found) != 1: sys.exit(1)
text = open(found[0]).read(); open(found[0], "w").write(text.replace(old, new))
EOF
        xcrun clang -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -w -bundle -framework Foundation -framework Metal -framework IOKit -framework IOSurface \
            -IBroadcomV3D71 -I"$work/source/mesa" -Icompiler -o "$work/v.bundle/Contents/MacOS/BroadcomV3D71MTLDriver" "$work"/source/*.m "$work"/source/*.c
        codesign -f -s - "$work/v.bundle" 2> /dev/null
        if V3DBUNDLE="$work/v.bundle" bash tools/frame.sh "$soft" 8 > "$work/said.txt" 2>&1; then echo "$1: FAILED: nobody saw it"; missed=1; else echo "$1: seen: $(grep -c WRONG "$work/said.txt" || true) cases, the first: $(grep -m 1 WRONG "$work/said.txt" | cut -c1-200)"; fi
    }
    plant "the frame is a tile short on the right" "MAX((pass->right + pass->tileWidth - 1) / pass->tileWidth, 1u)" "MAX((pass->right - 1) / pass->tileWidth, 1u)"
    plant "the frame is a tile short below" "MAX((pass->bottom + pass->tileHeight - 1) / pass->tileHeight, 1u)" "MAX((pass->bottom - 1) / pass->tileHeight, 1u)"
    plant "a pass that clears is cut" "    if (never || all) {" "    if (never) {"
    plant "the binner is not told" "    } else if (head != NULL) {" "    } else if (head == NULL) {"
    plant "an upside-down picture is cut" "told.height = flips ? pass->height : MIN" "told.height = MIN"
    plant "clip windows stay" "        if (right < clip->right || bottom < clip->bottom) {" "        if (NO) {"
    plant "a draw that nobody looked at is left out" "    const BOOL ends = _reachesAll && " "    const BOOL ends = "
    plant "the window of such a draw does not count" "(struct BroadcomV3D71Box){all[i].left, all[i].top, all[i].right, all[i].bottom, 0, false};" "(struct BroadcomV3D71Box){0};"
    plant "a draw reaches less far to the right" "((greatest[0] + middle[0]) >> 6) + 2" "((greatest[0] + middle[0]) >> 6) - 1"
    plant "a draw reaches less far down" "((greatest[1] + middle[1]) >> 6) + 2" "((greatest[1] + middle[1]) >> 6) - 1"
    plant "a rectangle reaches less far to the right" "mayEnd(greatest[0] + middle[0], four)" "mayEnd(greatest[0] + middle[0], four) - 1"
    plant "a rectangle reaches less far down" "mayEnd(greatest[1] + middle[1], four)" "mayEnd(greatest[1] + middle[1], four) - 1"
    plant "a window that was taken back is still noted" "        _clipCount--; // something" "        break; // something"
    plant "lines that are wide reach no further" " && (self->_fill == MTLTriangleFillModeFill || !(self->_lineWidth > 1));" ";"
    plant "a word that is loaded into nowhere is not passed over" "            found.word += 4;" "            found.word += magic && to == 6 ? 0 : 4;"
    plant "what is loaded into nowhere is not known" "            if (to != 9 && to != 6) {" "            if (to != 9) {"
    plant "the frame has the tiles of before" "    tileSize(MAX(bytes, 4u), pass.samples4, &pass.tileWidth, &pass.tileHeight);" ""
    exit $missed
fi
soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"; random="${2:-20}"
work="${KEEP:-$(mktemp -d "${TMPDIR:-/tmp}/frame.XXXXXX")}"; [ -n "${KEEP:-}" ] || trap 'rm -rf "$work"' EXIT; mkdir -p "$work"/{lists,lists-whole}
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations -framework Foundation -framework Metal tools/frame.m "$soft" -o "$work/frame" 2>&1 | { grep -v "built for newer" || true; }
export V3DKEYED=1 V3DCOVERED=2 V3DCACHE="${V3DCACHE:-}" V3DBUNDLE="${V3DBUNDLE:-$root/build/BroadcomV3D71MTLDriver.bundle}"
V3DREAL=1 perl -e 'alarm 100; exec @ARGV' "$work/frame" "$work/mac" "$random" > "$work/mac.txt" 2>&1 || true
V3DLISTS="$work/lists" perl -e 'alarm 400; exec @ARGV' "$work/frame" "$work/ours" "$random" > "$work/ours.txt" 2>&1 || true
V3DFRAME=0 V3DLOADS=1 V3DIDLE=0 V3DLISTS="$work/lists-whole" perl -e 'alarm 400; exec @ARGV' "$work/frame" "$work/whole" "$random" > "$work/whole.txt" 2>&1 || true
exec python3 tools/frame.py "$work"
