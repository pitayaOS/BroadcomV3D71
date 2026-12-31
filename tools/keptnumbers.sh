#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# keptnumbers.sh: programs for known numbers in the folder of kept ones (tools/keptnumbers.m), with the checks for addresses and for what C does not define. Needs no GPU and no compiler
# keptnumbers.sh planted: the plug-in with a mistake in it, each of which has to be noticed
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"; ulimit -f 4000000
work="$(mktemp -d "${TMPDIR:-/tmp}/keptnumbers.XXXXXX")"; trap 'rm -rf "$work"' EXIT; bad=0
source=BroadcomV3D71MTLDriver/BroadcomV3D71Compiler.m; mkdir "$work/objects"
flags=(-mmacosx-version-min=26.5 -arch arm64 -g -O1 -fsanitize=address,undefined -fno-sanitize-recover=all -fobjc-arc -fmodules -w -I"$root/BroadcomV3D71" -I"$root/BroadcomV3D71MTLDriver/mesa" -I"$root/compiler")
for f in BroadcomV3D71MTLDriver/*.[mc]; do [ "$f" = "$source" ] || printf '%s\0' "$f"; done | xargs -0 -P 6 -I{} sh -c 'f="$1"; shift; exec xcrun clang "$@" -I"$2" -c "$f" -o "$0/$(basename "$f").o"' "$work/objects" {} "${flags[@]}" -IBroadcomV3D71MTLDriver
try() { # <folder with the plug-in's file in it>
    xcrun clang "${flags[@]}" -I"$1" -I"$root/BroadcomV3D71MTLDriver" -framework Foundation -framework Metal -framework IOKit -framework IOSurface -o "$work/keptnumbers" tools/keptnumbers.m "$work"/objects/*.o || return 2
    rm -rf "$work/kept"; mkdir "$work/kept"; "$work/keptnumbers" "$work/kept" > "$work/said" 2>&1
}
mkdir "$work/source"; cp "$source" "$work/source/"
if [ "${1:-}" != planted ]; then try "$work/source" && tail -1 "$work/said" || { grep "FAILED\|ERROR\|runtime error" "$work/said" | head -5; exit 1; }; exit 0; fi
mistakes=("the general program is in no name|s/^    sumWhole(\\&sum, general);\$//" "the compiler's sources are in no name|s/beginName(\\&sum, \"numbers\", made->sources);/beginName(\\&sum, \"numbers\", NULL);/"
          "what does not count is written|s/const uint32_t word = one->held\\[i\\] \\& one->masks\\[i\\];/const uint32_t word = one->held[i];/" "more than there is room for|s/if (!same \\&\\& count < kMostOfNumbers)/if (!same \\&\\& count < 4000)/"
          "the oldest stays and the newest goes|s/if (same \\&\\& k < kMostOfNumbers \\/ 2)/if (same)/" "how long an entry is, is not looked at|s/|| head->bytes < sizeof(\\*head) + 8 \\* (size_t)head->words + sizeof(struct v3dc_pipeline))/)/; s/ \\&\\& ((length + 7) \\& ~(size_t)7) == head->bytes) {/) {/"
          "how many words the pieces have is not looked at|s/return words == head->words;/return YES;/; s/head->words == 0 || head->words > kMostNumberWords/NO/" "the vertices' programs may be others|s/|| !sameProgram(\\&one->programs->vertex, \\&general->vertex) || !sameProgram(\\&one->programs->bin, \\&general->bin)//"
          "the caller's program is used after the call|s/NSData \\*const whole = keep(general); \\/\\/ (a copy: the caller's may be gone when the queue has its turn)/__block NSData *whole = nil;/; s/^            NSString \\*const name = nameOfNumbers(whole);\$/            whole = keep(general); NSString *const name = nameOfNumbers(whole);/")
for m in "${mistakes[@]}"; do
    what="${m%%|*}"; sed "${m#*|}" "$source" > "$work/source/${source##*/}"
    ! cmp -s "$source" "$work/source/${source##*/}" || { echo "keptnumbers: FAILED: the mistake is not in it: $what"; bad=1; continue; }
    code=0; try "$work/source" 2> "$work/notes" || code=$?
    case $code in 0) echo "keptnumbers: FAILED: not noticed: $what"; bad=1;; 2) echo "keptnumbers: FAILED: does not compile: $what: $(grep -m 1 error "$work/notes")"; bad=1;;
    *) echo "noticed: $what: $(grep -m 1 "FAILED: \|ERROR: \|runtime error" "$work/said" | sed 's/^keptnumbers: FAILED: //' | cut -c1-150)";; esac
done
[ $bad = 0 ] && echo "keptnumbers: all ${#mistakes[@]} mistakes are noticed"; exit $bad
