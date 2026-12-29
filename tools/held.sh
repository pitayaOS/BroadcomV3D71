#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# held.sh [plain|address|thread] [first order] [orders]: tests/Held.cpp and what else is in the kernel's tests about what the kext gives back, uses again and holds,
#   in orders of its own: programs that make, free, draw, share and end while the GPU faults, hangs and does not come back. tools/test.sh runs the first few orders.
# held.sh planted [name]: the same with one mistake after the other in the kext, which each test has to find (tools/held-planted.py). Some three minutes.
# Ends with 0 or 1. Nothing here needs macOS: it runs under Linux with clang too.
set -euo pipefail; cd "$(dirname "$0")/.."; mkdir -p build/held
if [ "$(uname)" = Linux ]; then compiler=(clang++) here=(-Itests/linux -include string.h -D__builtin_arm_yield=__builtin_ia32_pause -Wno-c++11-narrowing -Wno-format -pthread); else compiler=(xcrun clang++) here=(-Wshorten-64-to-32); fi
tests=(whatIsHeldIsWhatWasWritten programsOnThreadsKeepWhatIsTheirs aWindowsPicturesAreNobodyElses aConnectionThatClosesKeepsNoWindow aHoldThatFailsHalfWayLeavesNothing aBadAddressIsToldWhenThereIsNothingToDraw aFaultThatIsToldWhileTheTablesAreFollowedIsNotTheNextJobs memoryThatComesDuringAFlushNeedsAnother aGPUThatHasNotStartedIsAskedNothing)
compile() { # <folder of the kext's sources> <where to> <flags>...
    local from="$1" to="$2"; shift 2; mkdir -p "$to"
    local flags=(-std=gnu++20 -g -O1 "$@" -fno-sanitize-recover=all -Wall -Wextra "${here[@]}" -Wno-missing-field-initializers -DV3D_HOST_TESTS=1 "-I$from" -Itests)
    printf '%s\0' "$from"/V3D{AddressSpace,Copy,Flush,GPU,Identity,Jobs,LineNotes,Measure,Memory,MemoryUnit,Tables,Power,Programs,Scene,Scenes,SelfTest,Start,Statistics,Tiles}.cpp tests/*.cpp |
        xargs -0 -n 1 -P "${JOBS:-4}" bash -c 'set -e; to="$1" at="${@: -1}"; shift; "$@" -o "$to/$(basename "$at" .cpp).o"' _ "$to" "${compiler[@]}" -c "${flags[@]}"
    "${compiler[@]}" -pthread "$@" -o "$to/tests" "$to"/*.o
}
case "${1:-plain}" in
plain) compile BroadcomV3D71 build/held/plain;;
address) compile BroadcomV3D71 build/held/address -fsanitize=address,undefined;;
thread) compile BroadcomV3D71 build/held/thread -fsanitize=thread;;
planted) exec python3 tools/held-planted.py "${2:-}";;
*) sed -n '5,8p' "$0"; exit 2;;
esac
[ -z "${HELDONLY:-}" ] || exit 0 # built, and no more
if HELDSEED="${2:-1}" HELDROUNDS="${3:-6}" "build/held/${1:-plain}/tests" "${tests[@]}"; then echo "held: ok"; else echo "held: WRONG"; exit 1; fi
