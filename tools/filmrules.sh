#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# filmrules.sh [<case>...]: how many programs for known numbers are made in days of use, by the file that decides it (tools/filmrules.m; KNOWNDRAWS=<folder> for that of another one).
# Whatever the numbers did, making programs may take no more than a hundredth of the time after the first seconds, and of one pipeline no more than eight that did not pay and six for each hour (some pay);
# and a film that comes afterwards and stays for ten minutes gets its program (one of two hours, where the tries have just been used up).
#
set -euo pipefail; cd "$(dirname "$0")/.."; mkdir -p build/filmrules.d; failed=0
xcrun clang -fobjc-arc -fmodules -O2 -g -Wall -Wno-incomplete-implementation -Wno-objc-protocol-property-synthesis -Wno-protocol -framework Foundation -framework Metal \
    -I"${KNOWNDRAWS:-BroadcomV3D71MTLDriver}" -IBroadcomV3D71 -IBroadcomV3D71MTLDriver -IBroadcomV3D71MTLDriver/mesa -Icompiler tools/filmrules.m -o build/filmrules
[ $# != 0 ] || set -- each seventh hundredth worst turns nine many burst again fade clips paid failed failing refused filled asleep night month
for name in "$@"; do
    build/filmrules "$name" > "build/filmrules.d/$name.txt" || { echo "filmrules: FAILED: $name ended early"; failed=1; continue; }
    python3 - "build/filmrules.d/$name.txt" <<'END' || failed=1
import re, sys
text = open(sys.argv[1]).read()
print(text, end="")
case = text.split(":")[0]
made, hours, share, film, of = map(float, re.search(r"(\d+) programs in ([\d.]+) hours, ([\d.]+) % of the time; then a film of (\d+) pictures, (\d+) with", text).groups())
wrong = []
if case in ("each", "seventh", "hundredth", "nine", "fade", "worst", "night", "month", "failing") and made > 12 + 8 * hours: wrong.append("too many programs")
if (share - 1) / 100 * hours * 3600 > 3: wrong.append("too much time for making programs")
if case == "refused":
    if made or of: wrong.append("a program where there may be none")
elif of < film * 0.9: wrong.append("the film afterwards has no program")
for why in wrong: print(f"filmrules: FAILED: {case}: {why}")
sys.exit(bool(wrong))
END
done
[ $failed = 0 ] && echo "filmrules: ok" || { echo "filmrules: FAILED"; exit 1; }
