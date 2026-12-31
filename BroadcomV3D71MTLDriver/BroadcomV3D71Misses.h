// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Misses.h
//  BroadcomV3D71MTLDriver
//
//  When WindowServer is told that a draw was left out of one of its pictures: by a command buffer that ends with an error.
//
//  It draws only what changes, and copies the rest from the surface before. So what stood in the place of a draw that is left out goes on into all of its surfaces, and stays until something changes there. After an
//  error it has all displays drawn anew (macOS 26.5), and what is missing comes with the next picture. But a draw that is left out
//  each time would have everything drawn anew each time. So the first is told at once, and while the pictures go on lacking something, it is told after 1, 2, 4 ... 64 seconds. What is left out in between is owed: the
//  first command buffer after that time tells it.
//
//  Plain C and without a clock or a lock of its own. The caller has a lock.
//

#pragma once

#include <stdbool.h>
#include <stdint.h>

static const uint64_t kMissesSecond = 1000000000ull, kMissesLongest = 64 * 1000000000ull;

struct BroadcomV3D71Misses { // all 0: nothing is missing
    uint64_t next; // it is not told before
    uint64_t wait; // as long as that is after the last time
    bool owes;
};

/// A command buffer has run. `lacks`: a draw of it was left out. true: it is to end with an error
static inline bool BroadcomV3D71MissesTells(struct BroadcomV3D71Misses *misses, uint64_t now, bool lacks)
{
    misses->owes |= lacks;
    if (!misses->owes || now < misses->next) {
        return false;
    }
    const bool goesOn = misses->wait != 0 && now < misses->next + misses->wait;
    misses->owes = false;
    misses->wait = !goesOn ? kMissesSecond : 2 * misses->wait < kMissesLongest ? 2 * misses->wait : kMissesLongest;
    misses->next = now + misses->wait;
    return true;
}
