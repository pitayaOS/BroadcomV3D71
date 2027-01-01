#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# mends.sh [<groups for copies, 12>]: on a Pi in macOS, as an ordinary user: tests on the GPU itself of textures and buffers that share memory, wait or change while they are used. Each knows itself what is right. It draws nothing on the screen.
# The last line: "mends: ok" or how many are wrong. Results in a new folder below /tmp. The programs lie beside this file (tools/mends-make.sh).
# SOFT=<soft.dylib> V3DBUNDLE=<bundle>: with the V3D in software, on a Mac.
set -uo pipefail; cd "$(dirname "$0")" || exit 2
work="$(mktemp -d /tmp/mends.XXXXXX)"; bad=0; groups="${1:-12}"
trap 'rm -rf "$work"' EXIT
apart="V3DCOPIED=0 V3DJOINED=0 V3DWAITS=0" one="V3DCOPIED=2 V3DJOINED=1 V3DWAITS=3" owed="V3DROWS=2 V3DSTRAIGHT=2"
try() { # <name> <what it shows> <settings> <program> <argument>...: ends it after three minutes. (perl is the system's, which loses DYLD_INSERT_LIBRARIES: so it is set in there)
    local name="$1" shows="$2" code set; read -r -a set <<< "$3"; shift 3
    env "${set[@]}" perl -e '$l = shift; $ENV{DYLD_INSERT_LIBRARIES} = $l if $l; alarm 180; exec @ARGV' "${SOFT:-}" ./"$@" > "$work/$name.txt" 2> "$work/$name.log"; code=$?
    if [ $code = 0 ]; then echo "right  $name: $shows"; return; fi
    bad=$((bad + 1)); echo "WRONG  $name: $shows: exit $code: $(grep -m1 -E 'WRONG|FAILED' "$work/$name.txt" | cut -c1-240)"
}
try places "a texture in a heap written through another one at its place" X=1 places
try places-owed "the same, stored late" "$owed" places
try aliased "a kernel's picture in a heap, and what lies over it" X=1 aliased
try aliased-owed "the same, copies given back at once" "V3DROWS=2 V3DGIVEBACKAT=3" aliased
try itself "a pass that samples what it draws into" X=1 itself
try itself-apart "the same, passes apart" "$apart" itself
try itself-one "the same, passes as one" "$one" itself
try named "memory that only a residency set names" X=1 named
try behind "a surface that a waiting command buffer reads is in use" X=1 behind
try nextto "buffers that a function gives to commands of a list" X=1 nextto
try deep "a function's own depth beyond 0 to 1" X=1 deep
try midway "memory that the program changes while a command buffer waits" X=1 midway
try copies "textures of all kinds by chance" X=1 copies random 63 0 "$groups"
try copies-one "the same, passes as one" "$one" copies random 64 0 "$groups"
[ $bad = 0 ] && echo "mends: ok ($work)" || { echo "mends: $bad WRONG ($work)"; exit 1; }
