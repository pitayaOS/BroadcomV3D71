#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# webkit-rules.sh <com.apple.WebKit.GPUProcess.sb of the macOS to look at>: whether the plug-in keeps its programs, finds them again and cleans up under the rules of
# WebKit's GPU process (WebGL, WebGPU), which refuse system calls one by one. The rules are Apple's and stay out of git. Without WebKit's filter for messages to the
# kernel, which only its own processes may have. No GPU and no kext are used. About half a minute.
set -euo pipefail; cd "$(dirname "$0")/.."; root="$(pwd -P)"; rules="${1:?the rules}"; bundle="$root/build/BroadcomV3D71MTLDriver.bundle"
t="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/webkit-rules.XXXXXX")" && pwd -P)"; trap 'rm -rf "${t:?}"' EXIT; bad=0
xcrun clang -Wall -O1 -arch arm64 -arch arm64e -dynamiclib -framework CoreFoundation -o "$t/boxed.dylib" tools/boxed.c
# the tool and the bundle are read from where they are, instead of from the system's volume
{ cat "$rules"; echo "(allow file-read* file-map-executable (subpath \"$root/build\"))"; } > "$t/rules.sb"; mkdir "$t/cache" "$t/temp" "$t/cache/kept" "$t/cache/free"
calls() { V3DLOG=1 perl -e 'alarm 60; $ENV{DYLD_INSERT_LIBRARIES} = $ENV{LIB} if $ENV{LIB}; exec @ARGV' "$root/build/calls" "$bundle" passes > "$t/said" 2>&1; }
boxed() { BOX="$t/rules.sb" BOXC="$t/cache" BOXT="$t/temp" LIB="$t/boxed.dylib" calls; }
count() { find "$1" -name '*.v3dc*' ! -name '*.new' | wc -l | tr -d ' '; }
check() { if [ "$1" = 0 ]; then echo "webkit-rules: $2"; else echo "webkit-rules: FAILED: $2"; grep -a "^box\|kept\|^calls: [0-9]" "$t/said" | cut -c1-240 | head -4; bad=$((bad + 1)); fi; }
V3DCACHE="$t/cache/free" calls; want="$(count "$t/cache/free")"
V3DCACHE="$t/cache/kept" boxed && r=0 || r=1; grep -q "^box: in" "$t/said" || r=1; check $r "the checks hold under the rules"
check "$([ "$want" -gt 0 ] && [ "$(count "$t/cache/kept")" = "$want" ] && echo 0 || echo 1)" "$(count "$t/cache/kept") of $want programs are kept under the rules"
V3DCACHE="$t/cache/kept" boxed || true; check "$(grep -q "from the folder of kept ones" "$t/said" && ! grep -q "are not kept yet" "$t/said" && echo 0 || echo 1)" "the next process finds them"
one="$(find "$t/cache/kept" -name '*.v3dc' | head -1)"; [ -n "$one" ] || { echo "webkit-rules: FAILED: nothing is kept, so there is nothing to clean"; exit 1; }
touch -t 202001010000 "$one.1-1.new"; touch "$one.2-2.new"; rm "$one"
V3DCACHEMOST=1 V3DCACHE="$t/cache/kept" boxed || true; for i in 1 2 3 4 5; do [ -e "$one.1-1.new" ] && sleep 1; done
check "$([ ! -e "$one.1-1.new" ] && [ -e "$one.2-2.new" ] && echo 0 || echo 1)" "what a process left behind while it wrote goes, and a new one stays"
check "$([ "$(count "$t/cache/kept")" -lt "$want" ] && echo 0 || echo 1)" "a folder that is too large is cleaned: $(count "$t/cache/kept") of $want left"
[ "$bad" = 0 ] && echo "webkit-rules: all hold" || { echo "webkit-rules: $bad FAILED"; exit 1; }
