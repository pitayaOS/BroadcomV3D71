#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# filmrules.sh [<case>...]: how many programs for known numbers are made in days of use, by the file that decides it (tools/filmrules.m; KNOWNDRAWS=<folder> for that of another one).
# Whatever the numbers did, making programs may take no more than a hundredth of the time after the first seconds, or a twentieth where numbers stay for a while; and a film that comes afterwards and stays for ten minutes
# gets its program. Numbers that are others in each picture get none at all. And who lets go of a slider has the fast glass within a second and a half, however long it moved, if that is not for the hundredth time.
#
set -euo pipefail; cd "$(dirname "$0")/.."; mkdir -p build/filmrules.d; failed=0
xcrun clang -fobjc-arc -fmodules -O2 -g -Wall -Wno-incomplete-implementation -Wno-objc-protocol-property-synthesis -Wno-protocol -framework Foundation -framework Metal \
    -I"${KNOWNDRAWS:-BroadcomV3D71MTLDriver}" -IBroadcomV3D71 -IBroadcomV3D71MTLDriver -IBroadcomV3D71MTLDriver/mesa -Icompiler tools/filmrules.m -o build/filmrules
[ $# != 0 ] || set -- each seventh hundredth worst turns nine many burst again fade clips paid failed failing refused filled asleep night month slider sliders settings ten useless apart crowd slide login better
for name in "$@"; do
    build/filmrules "$name" > "build/filmrules.d/$name.txt" || { echo "filmrules: FAILED: $name ended early"; failed=1; continue; }
    python3 - "build/filmrules.d/$name.txt" <<'END' || failed=1
import re, sys
text = open(sys.argv[1]).read()
print(text, end="")
case = text.split(":")[0]
made, hours, share, film, of = map(float, re.search(r"(\d+) programs in ([\d.]+) hours, ([\d.]+) % of the time; then a film of (\d+) pictures, (\d+) with", text).groups())
wrong = []
if case in ("each", "fade") and made > 3 or case == "seventh" and made > 12 + 8 * hours: wrong.append("programs for numbers that go by")
staying = case in ("again", "many", "sliders", "slider", "worst", "night", "month", "hundredth", "failing", "crowd", "burst", "clips", "nine")
if (share - (5 if staying else 1)) / 100 * hours * 3600 > (10 if staying else 2): wrong.append("too much time for making programs")
waits = [(what, int(pictures), float(seconds), int(n)) for what, pictures, seconds, n in re.findall(r": ([^:\n]*): (\d+) pictures without, ([\d.]+) s, (\d+) made", text)]
for what, pictures, seconds, n in waits:
    if case in ("slider", "settings") and seconds > 1.5 or what == "back" and n or case == "sliders" and seconds > 6: wrong.append(f"{what}: {seconds} s without a program, {n} made")
if case == "sliders" and sorted(w[2] for w in waits)[len(waits) // 4] > 1.5: wrong.append("a quarter of the sliders did not have their program within 1.5 s")
if re.search(r"while it moved: [1-9]", text): wrong.append("programs for numbers that go by")
if case == "useless" and (waits[0][3] != 1 or waits[1][1] > 60): wrong.append("a program that is no better counts for other numbers, or is made again")
if case == "better":
    before, after, all_, tries = map(int, re.search(r"better: (\d+) of .* after that (\d+) of (\d+); (\d+) made", text).groups())
    if before or after < all_ * 0.75 or tries != 2: wrong.append("what was no better once is not looked at again after ten minutes, or more often")
for what, least in (("ten", 75), ("apart", 90)):
    if case == what and float(re.search(r"([\d.]+) % of the draws", text).group(1)) < least: wrong.append("too few draws have a program")
if case == "crowd" and (made > 33 or float(re.search(r"([\d.]+) draws of 300", text).group(1)) < 10): wrong.append("those that have a place do not keep it")
if case == "login" and ("login: 2 kept" not in text or [w[1] > 1 or w[3] for w in waits[:2]] != [False, False] or waits[2][3] != 1): wrong.append("the next process does not find the programs that were used, or others too")
if case == "slide":
    each = [int(n) for n in re.search(r"slide by slide: ([\d ]+)", text).group(1).split()]
    if min(each[4:]) < 100 or made > 7: wrong.append("the third time that the Dock hides and shows not all of its glass has its program, or there were too many")
if case == "refused":
    if made or of: wrong.append("a program where there may be none")
elif of < film * 0.9: wrong.append("the film afterwards has no program")
for why in wrong: print(f"filmrules: FAILED: {case}: {why}")
sys.exit(bool(wrong))
END
done
[ $failed = 0 ] && echo "filmrules: ok" || { echo "filmrules: FAILED"; exit 1; }
