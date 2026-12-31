#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# widerows.sh: tools/widerows.m with BroadcomV3D71Pixels.m as it is: lines in wide colours as the texture unit gets them, their bytes, their ends, and the time out of memory that no cache holds. A few seconds.
#   widerows.sh planted    with one mistake each, which it has to find
set -euo pipefail; cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/widerows.XXXXXX")"; trap 'rm -rf "$work"' EXIT
build() { # <BroadcomV3D71Pixels.m> <program>
    xcrun clang -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -mmacosx-version-min=26.5 -arch arm64 -O2 -fobjc-arc -fmodules -Wall -Wextra -Werror -Wno-unused-parameter -IBroadcomV3D71 -IBroadcomV3D71MTLDriver \
        -IBroadcomV3D71MTLDriver/mesa -Icompiler -framework Foundation -framework Metal -framework IOKit -framework IOSurface -o "$2" tools/widerows.m "$1"
}
own=BroadcomV3D71MTLDriver/BroadcomV3D71Pixels.m
if [ "${1:-}" != planted ]; then build $own "$work/widerows"; "$work/widerows"; exit; fi
missed=0
plant() { # <name> <what the program has to say, or "signal"> <what is there> <what is there instead>
    local code=0 said
    python3 -I - $own "$work/Pixels.m" "$3" "$4" <<'P' || { echo "$1: FAILED: there is no such place any more"; missed=1; return 0; }
import sys
path, to, old, new = sys.argv[1:]; text = open(path).read()
if text.count(old) != 1: sys.exit(1)
open(to, "w").write(text.replace(old, new))
P
    build "$work/Pixels.m" "$work/planted"; "$work/planted" > "$work/said.txt" 2>&1 || code=$?; said="$(grep -m 1 "FAILED: .*$2" "$work/said.txt" | cut -c1-230 || true)"
    if [ "$2" = signal ] && [ $code -gt 128 ]; then echo "$1: seen: signal $((code - 128))"
    elif [ $code != 0 ] && [ -n "$said" ]; then echo "$1: seen: $said"
    else echo "$1: FAILED: exit $code: $(tail -1 "$work/said.txt")"; missed=1; fi
}
plant "a word at a time" "not fetched as a whole" "memcpy(&piece, (const uint8_t *)pixels + first * bytes, here * bytes);" \
    "for (NSUInteger k = 0; k < here * bytes / 4; k++) { ((uint32_t *)(void *)&piece)[k] = ((const volatile uint32_t *)pixels)[first * bytes / 4 + k]; }"
plant "the alphas of the first piece for all" "pixel 256 is" "memcpy(own, alphas + first, here);" "memcpy(own, alphas, here);"
plant "the colours of the first piece for all" "pixel 256 is" "memcpy(&piece, (const uint8_t *)pixels + first * bytes, here * bytes);" "memcpy(&piece, pixels, here * bytes);"
plant "a piece is always fetched whole" signal "memcpy(&piece, (const uint8_t *)pixels + first * bytes, here * bytes);" "memcpy(&piece, (const uint8_t *)pixels + first * bytes, sizeof(piece));"
[ $missed = 0 ] && echo "widerows: ok: every planted mistake is seen" || { echo "widerows: FAILED"; exit 1; }
