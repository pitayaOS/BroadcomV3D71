#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# lends.sh <soft.dylib>: does whoever draws lend his rank to the thread of ours that he waits for (tools/lends.m)? By our plug-in on the V3D in software (tools/soft/build.sh makes it).
#   Else a window stands still for seconds when all processors are busy, for something that takes a tenth of that. And the sources have no place that waits without an owner, or that gives work
#   to QOS_CLASS_BACKGROUND.
# lends.sh <soft.dylib> planted    the driver with a mistake in it: each place waits as it once did. Each has to be seen. Needs what tools/build-plugin.sh leaves
# lends.sh <soft.dylib> busy       how long who draws stands, with all processors busy: numbers for whoever changes such a place. (On a Mac that somebody uses: he may notice it, for ten seconds)
# CASES="kernel ends": these alone. V3DBUNDLE=<another plug-in>. BESIDE=<4>: so many are compiled at once
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"; ulimit -f 4000000
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; what="${2:-}"; cases="${CASES:-kernel ends}"; bundle="${V3DBUNDLE:-$root/build/BroadcomV3D71MTLDriver.bundle}"
work="$(mktemp -d "${TMPDIR:-/tmp}/lends.XXXXXX")"; trap 'rm -rf "$work"' EXIT
xcrun metal -w -mmacosx-version-min=26.0 -o "$work/lends.metallib" tools/lends.metal
xcrun clang -O1 -g -fobjc-arc -fmodules -Wall -Wextra -Werror -mmacosx-version-min=26.5 -framework Foundation -framework Metal -o "$work/lends" tools/lends.m
run() { # <plug-in> <words>...  (V3DSOFTMICROS: each job says that it took 20 ms, or a kernel's second program would never be worth its time)
    local micros=20000; [ "$2" != ends ] || micros=20000000 # (its kernel puts values aside: a program for known arguments is made only after many seconds of the GPU's)
    env V3DLOG=1 V3DPERF=1 V3DCACHE= V3DPATCH="${V3DPATCH:-10}" V3DSOFTMICROS="$micros" V3DBUNDLE="$1" DYLD_INSERT_LIBRARIES="$soft" "$work/lends" "$work/lends.metallib" "${@:2}" 2> "$work/log"
}
tries() { # <plug-in> <case>: a line, and 0 if it lends. (That of a program that ends is its last word: it has no other exit code)
    local said code=0; said="$(run "$1" "$2")" || code=$?
    if [ "$2" = ends ]; then echo "$said"; [ $code = 0 ] && grep -q '^ends: who draws waits' <<< "$said" && ! grep -q WRONG <<< "$said"
    else [ $code = 0 ] || grep -m 1 '^WRONG' <<< "$said" || true; tail -1 <<< "$said"; [ $code = 0 ]; fi
}
if [ "$what" = busy ]; then
    for c in $cases; do [ "$c" = ends ] || run "$bundle" busy "$c"; done; exit 0
fi
if [ "$what" = planted ]; then
    [ -d "$bundle" ] || { echo "lends: FAILED: tools/build-plugin.sh first"; exit 1; }
    sdk="$(xcrun --sdk macosx --show-sdk-path)"; mkdir "$work/objects"; missed=0
    compiles() { xcrun clang -isysroot "$sdk" -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -w -IBroadcomV3D71 -IBroadcomV3D71MTLDriver -IBroadcomV3D71MTLDriver/mesa -Icompiler -c -o "$2" "$1"; }
    export sdk work; export -f compiles
    ls BroadcomV3D71MTLDriver/*.m BroadcomV3D71MTLDriver/*.c | xargs -P "${BESIDE:-4}" -I{} bash -c 'compiles "$1" "$work/objects/$(basename "$1").o"' _ {}
    plant() { # <case> <name> <file> [<what is there> <what is there instead>]...
        local c="$1" name="$2" file="$3" own="$work/own" said; shift 3; [[ " $cases " == *" $c "* ]] || return 0
        rm -rf "$own"; mkdir "$own"; cp -R "$bundle" "$own/v.bundle"; cp "BroadcomV3D71MTLDriver/$file" "$own/$file"
        while [ $# -gt 0 ]; do
            python3 -I - "$own/$file" "$1" "$2" <<'P' || { echo "$name: FAILED: there is no such place any more"; missed=1; return 0; }
import sys
path, old, new = sys.argv[1:]; text = open(path).read()
if text.count(old) != 1: sys.exit(1)
open(path, "w").write(text.replace(old, new))
P
            shift 2
        done
        compiles "$own/$file" "$own/$file.o" || { echo "$name: FAILED: it does not compile"; missed=1; return 0; }
        ls "$work"/objects/*.o | grep -v "/$file.o$" | xargs xcrun clang -isysroot "$sdk" -mmacosx-version-min=26.5 -arch arm64 -bundle -framework Foundation -framework Metal -framework IOKit -framework IOSurface \
            -o "$own/v.bundle/Contents/MacOS/BroadcomV3D71MTLDriver" "$own/$file.o"
        codesign -f -s - "$own/v.bundle" 2> /dev/null
        if said="$(tries "$own/v.bundle" "$c")"; then echo "$name: FAILED: nobody saw it: $(tail -1 <<< "$said")"; missed=1
        elif grep -q WRONG <<< "$said"; then echo "$name: seen: $(grep -m 1 WRONG <<< "$said")"
        else echo "$name: FAILED: it was not tried: $(tail -1 <<< "$said")"; missed=1; fi
    }
    plant kernel "a program that another thread makes is waited for in a group" ProgramsByCircumstances.m "    os_unfair_lock maker; " "    os_unfair_lock maker; dispatch_group_t group; " \
        "        os_unfair_lock_lock(&entry->maker);
        os_unfair_lock_unlock(&entry->maker);" "        dispatch_group_wait(entry->group, DISPATCH_TIME_FOREVER);" "    entry->making = YES;" "    entry->making = YES; entry->group = dispatch_group_create(); dispatch_group_enter(entry->group);" \
        "    entry->making = NO;" "    entry->making = NO; dispatch_group_leave(entry->group);"
    plant ends "a program that ends asks again and again whether the maker is done" BroadcomV3D71Known.m "                if (atomic_load(&both[k]->making) > 0) {" "                for (int j = 0; j < 5000 && atomic_load(&both[k]->making) > 0; j++) { usleep(1000); }
                if (NO) {"
    [ $missed = 0 ] && echo "lends: ok: each mistake was seen" || { echo "lends: FAILED: a mistake was not seen"; exit 1; }
    exit 0
fi
bad=0
# comments are taken out first; what stands here with a reason may wait that way
# The queue "BroadcomV3D71 long kernels" gets no processor when all are busy, and is to get none: a right program is there already. Who does wait for it, at a process's end or for an archive, waits for a block in it
found="$(for file in BroadcomV3D71MTLDriver/*.[mch]; do sed 's://.*$::' "$file" | grep -nE 'QOS_CLASS_BACKGROUND|DISPATCH_QUEUE_PRIORITY_BACKGROUND|dispatch_(group|semaphore)_wait|pthread_(cond_(timed)?wait|rwlock_)|NSCondition|\bsem_wait' | grep -v '"BroadcomV3D71 long kernels"' | sed "s|^|$file:|"; done || true)"
[ -z "$found" ] && echo "no place of the driver waits without an owner, or gives work to the background" || { echo "lends: FAILED: whom these wait for has no owner that macOS could lend a rank, or gets no processor when all are busy:"; echo "$found"; bad=1; }
for c in $cases; do
    said="$(tries "$bundle" "$c")" || { bad=1; echo "lends: FAILED: $c: $(tail -1 "$work/log")"; }; echo "$said"
    # and v3dperf tells how long it was: each wait is of 20 ms and more
    if [ "$c" = kernel ]; then
        told="$(sed -n 's/.*v3dperf: waited \([0-9]*\)\.[0-9]* ms for the program of kernel_long.*/\1/p' "$work/log" | awk '$1 >= 20' | wc -l | tr -d ' ')"
        [ "$told" -ge 2 ] && echo "v3dperf tells $told of these waits" || { bad=1; echo "lends: FAILED: v3dperf tells $told waits of 20 ms and more"; }
    fi
done
[ $bad = 0 ] && echo "lends: ok" || { echo "lends: FAILED"; exit 1; }
