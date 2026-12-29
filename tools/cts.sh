#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# cts.sh <list of cases> <folder> [parts]: cases of Vulkan's conformance tests through MoltenVK, on the plug-in's device in the place of this Mac's, without a
# GPU. Nothing is drawn, so that most cases say Fail: what counts is what crashes, what hangs, and what the driver refuses, by reason, at the end. A crash or
# a hang costs the one case (<folder>/<part>.crash). CTS: a folder with deqp-vk, its data and libMoltenVK.dylib, built elsewhere. LIMIT: seconds in all.
# Needs tools/build-plugin.sh and, once, tools/programs.sh, which makes the library that puts the device in place.
W="$(cd "$(dirname "$0")/.." && pwd)"; CTS="${CTS:?a folder with deqp-vk and libMoltenVK.dylib}"; n="${3:-7}"; out="$2"
[ $# -ge 2 ] && [ ! -e "$out" ] || { echo "cts.sh <list of cases> <new folder> [parts]"; exit 2; }
mkdir -p "$out"; out="$(cd "$out" && pwd)"
awk -v n="$n" -v o="$out" '{ print > (o "/list-" NR % n ".txt") }' "$1"
export MVK_CONFIG_RESUME_LOST_DEVICE=1 MVK_CONFIG_API_VERSION_TO_ADVERTISE=12 MVK_CONFIG_LOG_LEVEL=1 V3DBUNDLE="$W/build/BroadcomV3D71MTLDriver.bundle"
end=$((SECONDS + ${LIMIT:-480}))
part() { # <i>
  cd "$CTS" || return; local i="$1" l="$out/list-$1.txt"; : > "$out/$i.txt"
  while [ -s "$l" ] && [ $SECONDS -lt $end ]; do
    nice -n 15 perl -e 'alarm shift; exec @ARGV' $((end - SECONDS + 1)) env DYLD_INSERT_LIBRARIES="$W/build/programs/pretend.dylib" ./deqp-vk --deqp-vk-library-path="$PWD/libMoltenVK.dylib" --deqp-caselist-file="$l" --deqp-log-filename="$out/$i.qpa" --deqp-log-images=disable --deqp-log-shader-sources=disable --deqp-shadercache=disable --deqp-terminate-on-device-lost=disable --deqp-watchdog=enable > "$out/$i.run" 2>&1; local code=$?
    cat "$out/$i.run" >> "$out/$i.txt"; grep -q "^DONE!" "$out/$i.run" && return
    local last; last="$(grep -a "^Test case '" "$out/$i.run" | tail -1 | cut -d"'" -f2)"; [ -n "$last" ] || { echo "nothing ran: $code" >> "$out/$i.crash"; return; }
    echo "$code $last $(tail -1 "$out/$i.run" | cut -c1-200)" >> "$out/$i.crash"
    grep -aF -A100000 -x "$last" "$l" | tail -n +2 > "$l.next"; [ "$(wc -l < "$l.next")" -lt "$(wc -l < "$l")" ] || return; mv "$l.next" "$l"
  done
}
for ((i = 0; i < n; i++)); do part "$i" & done; wait
echo "$(cat "$out"/?.txt | grep -ac "^Test case") cases of $(wc -l < "$1")"; cat "$out"/?.txt | grep -aoE "^  (Pass|Fail|NotSupported|QualityWarning|CompatibilityWarning|ResourceError|InternalError|Crash|Timeout)" | sort | uniq -c; cat "$out"/?.crash 2>/dev/null | wc -l
python3 -I - "$out" <<'END'
import collections, glob, re, sys
why, first = collections.Counter(), {}
usual = re.compile(r'a (compute )?pipeline|threadgroups of|v3dpretend|kept programs|is compiled for|instructions for fragments|took \d+ ms to find|the kernel .* instructions')
for name in glob.glob(sys.argv[1] + "/?.txt"):
    case, seen = None, set()
    for line in open(name, errors="replace"):
        if line.startswith("Test case '"):
            case, seen = line.split("'")[1], set()
        elif ("BroadcomV3D71Device:" in line and not usual.search(line)) or line.startswith("The driver has no program"):
            text = re.sub(r"0x[0-9a-f]+|\d+", "N", line.split("BroadcomV3D71Device: ")[-1].strip())
            text = re.sub(r"^(a command buffer failed: )?(no programs? for|The driver has no program for)( the kernel)?", "no program for", text).split(", at: ")[0].rstrip(". ")[:200]
            if text not in seen:
                seen.add(text)
                why[text] += 1
                first.setdefault(text, case)
for text, count in why.most_common(40):
    print("cts: %d cases: %s; first %s" % (count, text, first[text]))
END
