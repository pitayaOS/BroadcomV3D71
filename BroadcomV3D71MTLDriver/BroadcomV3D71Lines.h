// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Lines.h
//  BroadcomV3D71MTLDriver
//
//  Which of the sentences that a program wants to have in the log are said now (-[BroadcomV3D71Device say:]): each by the rule of BroadcomV3D71Said.h. Some have a number that is another each time, an event's value, a
//  size, an address. The first 16 of those that differ in their numbers alone are each a sentence of its own; all others of them together are one, of which the 32nd, 64th ... is said.
//
//  Plain C and without a clock or a lock of its own, for tools/said.c. The caller has a lock.
//

#pragma once

#include "BroadcomV3D71Said.h"
#include <stddef.h>

enum { kLineSets = 128, kLineWays = 8, kLinesDiffer = 16 };

struct BroadcomV3D71Line {
    uint64_t name, came; // of the sentence; and when it came last, by `clock` below. 0: there is none here
    struct BroadcomV3D71Said said;
};

/// All 0 at first
struct BroadcomV3D71Lines {
    uint64_t clock;
    struct BroadcomV3D71Line lines[kLineSets][kLineWays];
};

/// A sentence by its bytes (FNV-1a, and mixed once more, as the last letters do not reach its first bits). `numbered`, unless NULL: by what it is without its numbers, and whether it has any
static inline uint64_t BroadcomV3D71LineName(const char *text, bool *numbered)
{
    uint64_t name = 0xcbf29ce484222325ull;
    bool any = false;
    while (*text != 0) {
        char c = *text++;
        if (numbered != NULL && c >= '0' && c <= '9') {
            const bool hexadecimal = c == '0' && *text == 'x';
            for (text += hexadecimal; (*text >= '0' && *text <= '9') || (hexadecimal && *text >= 'a' && *text <= 'f'); text++) {
            }
            any = true;
            c = 0; // stands for whatever number
        }
        name = (name ^ (uint8_t)c) * 0x100000001b3ull;
    }
    if (numbered != NULL) {
        *numbered = any;
    }
    return (name ^ name >> 29) * 0xbf58476d1ce4e5b9ull;
}

/// Where that one is, or NULL. `makes`: it gets a place, a free one or that of the one among eight that came the longest ago
static inline struct BroadcomV3D71Line *BroadcomV3D71LineOf(struct BroadcomV3D71Lines *all, uint64_t name, bool makes)
{
    struct BroadcomV3D71Line *const set = all->lines[name >> 57], *oldest = set;
    _Static_assert(kLineSets == 1 << (64 - 57), "a set for each number");
    for (unsigned k = 0; k < kLineWays; k++) {
        if (set[k].came != 0 && set[k].name == name) {
            set[k].came = ++all->clock;
            return &set[k];
        }
        oldest = set[k].came < oldest->came ? &set[k] : oldest;
    }
    if (!makes) {
        return NULL;
    }
    *oldest = (struct BroadcomV3D71Line){.name = name, .came = ++all->clock};
    return oldest;
}

/// The sentence comes once more: its number if it is to be said now, else 0. `others`: that is not how often this one came, but how many came that differ from it in their numbers
static inline uint64_t BroadcomV3D71LineNow(struct BroadcomV3D71Lines *all, const char *text, uint64_t second, bool *others)
{
    *others = false;
    const uint64_t name = BroadcomV3D71LineName(text, NULL);
    struct BroadcomV3D71Line *line = BroadcomV3D71LineOf(all, name, false);
    if (line == NULL) {
        bool numbered = false;
        const uint64_t alike = BroadcomV3D71LineName(text, &numbered);
        struct BroadcomV3D71Line *const these = numbered ? BroadcomV3D71LineOf(all, alike, true) : NULL;
        if (these != NULL && these->said.times >= kLinesDiffer) {
            *others = true;
            return BroadcomV3D71SaidNow(&these->said, second);
        }
        if (these != NULL) {
            these->said.times++;
            these->said.second = second;
        }
        line = BroadcomV3D71LineOf(all, name, true);
    }
    return BroadcomV3D71SaidNow(&line->said, second);
}
