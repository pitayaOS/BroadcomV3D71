// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Said.h
//  BroadcomV3D71
//
//  When a line of the log that comes again and again is said, for the kext and the plug-in. What fails may fail at every picture; each line goes to the disk, and one of 162 characters holds a serial console
//  for 14 ms. So it is said the 1st, 2nd, 4th, 8th ... time, with its number. And once more when it comes after three hours in which nothing was said of it: WindowServer runs for weeks, and when something has
//  failed at every picture for an hour the next power of two is far away, so that nobody would hear of a trouble that begins days later.
//
//  Plain C, for both sides, and without a clock of its own. From any thread.
//

#pragma once

#include <stdbool.h>
#include <stdint.h>

enum { kBroadcomV3D71SaidAgain = 3 * 60 * 60 }; // seconds

/// Of one line. All 0: it has not come yet
struct BroadcomV3D71Said {
    uint64_t times;  // how often it came
    uint64_t second; // when it was said last
};

/// The line comes once more, in this second of a clock that only goes on. Its number if it is to be said now, else 0
static inline uint64_t
BroadcomV3D71SaidNow(struct BroadcomV3D71Said *said, uint64_t second)
{
    const uint64_t times = __atomic_add_fetch(&said->times, 1, __ATOMIC_RELAXED);
    if ((times & (times - 1)) == 0) {
        __atomic_store_n(&said->second, second, __ATOMIC_RELAXED);
        return times;
    }
    uint64_t last = __atomic_load_n(&said->second, __ATOMIC_RELAXED);
    // (of several threads that come after the three hours one says it)
    return second > last && second - last >= kBroadcomV3D71SaidAgain && __atomic_compare_exchange_n(&said->second, &last, second, false, __ATOMIC_RELAXED, __ATOMIC_RELAXED) ? times : 0;
}
