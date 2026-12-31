// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Rests.h
//  BroadcomV3D71MTLDriver
//
//  A pass that copies a texture and failed: the processor makes that one copy, and the next one is the GPU's again. Only a shape that failed three times in a row rests, as each failure may
//  cost a reset of the GPU with all others waiting: for a second. Then it is tried again, and once it goes well all of this is forgotten. No other shape ever rests for it.
//
//  Plain C and without a clock or a lock of its own, for tools/rests.c. The caller has a lock.
//

#pragma once

#include <stdbool.h>
#include <stdint.h>

enum { kRestShapes = 32, kRestAfter = 3 };
static const uint64_t kRestSecond = 1000000000ull;

struct BroadcomV3D71Rest {
    uint64_t shape;
    uint64_t failed; // when it failed last
    uint64_t until;  // it rests until then
    uint32_t inRow;  // failures without one that went well between them. 0: there is nothing here
};

struct BroadcomV3D71Rests {
    struct BroadcomV3D71Rest shapes[kRestShapes];
    uint64_t failures, rests; // since the program began
};

static inline struct BroadcomV3D71Rest *BroadcomV3D71RestOf(struct BroadcomV3D71Rests *rests, uint64_t shape)
{
    for (unsigned i = 0; i < kRestShapes; i++) {
        if (rests->shapes[i].inRow != 0 && rests->shapes[i].shape == shape) {
            return &rests->shapes[i];
        }
    }
    return 0;
}

static inline bool BroadcomV3D71RestsNow(struct BroadcomV3D71Rests *rests, uint64_t shape, uint64_t now)
{
    const struct BroadcomV3D71Rest *const one = BroadcomV3D71RestOf(rests, shape);
    return one != 0 && now < one->until;
}

/// A pass for this shape failed by its own fault. How long the shape rests now; 0: the next one is tried
static inline uint64_t BroadcomV3D71RestFailed(struct BroadcomV3D71Rests *rests, uint64_t shape, uint64_t now)
{
    struct BroadcomV3D71Rest *place = BroadcomV3D71RestOf(rests, shape);
    if (place == 0) { // a free one, or the one that failed the longest ago
        place = &rests->shapes[0];
        for (unsigned i = 1; i < kRestShapes && place->inRow != 0; i++) {
            place = rests->shapes[i].inRow == 0 || rests->shapes[i].failed < place->failed ? &rests->shapes[i] : place;
        }
        *place = (struct BroadcomV3D71Rest){.shape = shape};
    }
    rests->failures++;
    place->failed = now;
    place->inRow++;
    if (place->inRow < kRestAfter) {
        return 0;
    }
    place->until = now + kRestSecond;
    rests->rests++;
    return kRestSecond;
}

/// A pass for this shape went well: nothing is held against it any more. true: it had failed
static inline bool BroadcomV3D71RestWentWell(struct BroadcomV3D71Rests *rests, uint64_t shape)
{
    struct BroadcomV3D71Rest *const one = BroadcomV3D71RestOf(rests, shape);
    if (one != 0) {
        one->inRow = 0;
    }
    return one != 0;
}
