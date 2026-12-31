// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// For tools/sooner.c and tools/whocopies.m: a window server that in each picture needs a copy for sampling of another program's surface, and the GPU that both share. The times are a Raspberry Pi 5's: of the films all are
// measured but the processor's at 1920 x 1080 (a browser draws them itself, at 30 pictures a second, over a screen of 3840 x 2160), of the page how long the copies take, and else they are of that order. With the GPU's
// copies the films come to 21, 13 and 6 pictures a second here, and to 20, 14 and 5 on the Pi. Whole microseconds everywhere, so that the driver with the V3D in software and the rule alone come to the same.
#pragma once
#include "BroadcomV3D71Sooner.h"
#include <math.h>
#include <string.h>

struct Beside {
    const char *name;
    double works;           // the other program's job for each of its pictures, ms; 0: it has none
    double pictures;        // of its own, a second
    double own;             // the window server's pass, ms
    double gpu, processor;  // microseconds that 64 x 64 pixels of a copy take them
    uint32_t width, height; // of the surface, four bytes a pixel
    bool isGPUs;            // who is to make the copies
};
static const struct Beside kBeside[] = {
    {"a page is scrolled", 0, 30, 14, 4.5, 8.3, 3840, 1024, true},
    {"a small window changes", 0, 60, 4, 4.5, 8.3, 1024, 512, true},
    {"a light game", 3, 60, 4, 4.5, 8.6, 1920, 1080, true},
    {"a game that has all of the GPU", 45, 60, 8, 4.5, 8.6, 3840, 2160, false},
    {"a game beside which the GPU takes as long for them as the processor", 20, 30, 4, 7, 8, 2560, 1440, false}, // (so what the processor took decides, and not what it is reckoned to take)
    {"a film of 1920 x 1080 that a browser draws", 13.3, 30, 26, 12.8, 8, 1920, 1080, false},
    {"a film of 2560 x 1440 that a browser draws", 29, 30, 28.7, 16.3, 7.6, 2560, 1440, false},
    {"a film of 3840 x 2160 that a browser draws", 75, 30, 40, 25, 8.6, 3840, 2160, false},
};
/// After one of these: nobody else is there any more
static const struct Beside kDrag = {"a window is dragged", 0, 60, 8, 4.5, 8.3, 1920, 1080, true};
enum { kBesideCount = sizeof(kBeside) / sizeof(kBeside[0]), kGame = 3, kFilm = kBesideCount - 1, kCallTakes = 150 };

static inline uint32_t areasOf(const struct Beside *b) { return (b->width + 63) / 64 * ((b->height + 63) / 64); }

/// 0.8 to 1.2, by the number alone
static inline double byNumber(uint64_t n)
{
    n = (n + 1) * 0x9e3779b97f4a7c15ull;
    n = (n ^ n >> 31) * 0xbf58476d1ce4e5b9ull;
    return 0.8 + 0.4 * (double)((n ^ n >> 29) & 0xfffff) / 0xfffff;
}

/// The GPU, which makes one job at a time, and what has become of the other program's jobs and the window server's pictures, whose numbers are the same: when the last ones of each ended, and began. The window server goes
/// before that program, but no job is interrupted. Milliseconds
struct Shared { double free, ended[4], began[4]; uint64_t jobs, pictures; };

/// When the other program's next job begins, if the window server has nothing by then. It has three surfaces: the one that is shown, and two ahead of it
static inline double nextOther(const struct Beside *b, const struct Shared *g)
{
    const uint64_t k = g->jobs;
    if (b->works == 0 || k > g->pictures + 1) {
        return INFINITY;
    }
    const double at = 1000.0 * k / b->pictures, after = k > 0 && g->ended[(k - 1) % 4] > at ? g->ended[(k - 1) % 4] : at, then = k > 1 && g->began[(k - 2) % 4] > after ? g->began[(k - 2) % 4] : after;
    return then > g->free ? then : g->free;
}
static inline void otherRuns(const struct Beside *b, struct Shared *g)
{
    g->free = nextOther(b, g) + floor(1000 * b->works * byNumber(g->jobs)) / 1000;
    g->ended[g->jobs++ % 4] = g->free;
}
/// The window server's next picture begins, with the display's first beat when there is something new, after it was done with the last one at `done`
static inline double nextPicture(const struct Beside *b, struct Shared *g, double done)
{
    const uint64_t n = g->pictures;
    while (b->works != 0 && g->jobs <= n) {
        otherRuns(b, g);
    }
    const double fresh = b->works != 0 ? g->ended[n % 4] : 1000.0 * n / b->pictures, from = fresh > done ? fresh : done;
    g->began[n % 4] = floor(1000000.0 / 60 * ceil(from * 60 / 1000 - 1e-6)) / 1000;
    g->pictures++;
    return g->began[n % 4];
}
/// A job of the window server's comes at `ms`: how long it waits, and then the GPU has it for `works` microseconds. Microseconds
static inline double waitsFor(const struct Beside *b, struct Shared *g, double ms, double works)
{
    while (nextOther(b, g) < ms) {
        otherRuns(b, g);
    }
    const double waits = kCallTakes + (g->free > ms ? ceil((g->free - ms) * 1000 - 1e-6) : 0);
    g->free = ms + (waits + works) / 1000;
    return waits;
}
/// What the GPU works for a copy, and for what it is asked while the processor makes it; and what the processor takes for the one in picture number n
static inline double gpuWorks(const struct Beside *b) { return floor(b->gpu * areasOf(b)); }
static inline double askWorks(const struct Beside *b) { return floor(b->gpu * kSoonerTry); }
static inline double processorTakes(const struct Beside *b, uint64_t n) { return floor(b->processor * areasOf(b) * (0.5 + 0.5 * byNumber(7000000 + n))); }

/// The rule alone, with a clock of its own
struct Rule { struct BroadcomV3D71Sooner sooner; uint64_t now; };
enum : uint64_t { kFrom = 1000000000000ull };

/// Whether the GPU is to make a copy of so many areas: the driver reckons with 100 for a call, and with 2.75 for an area by the GPU and 11 by the processor
static inline bool isGPUs(struct Rule *r, uint64_t kind, uint32_t areas)
{
    double line;
    return BroadcomV3D71SoonerGPUTakes(&r->sooner, r->now, areas, 100, 2.75 * areas, &line) < BroadcomV3D71SoonerProcessorTakes(&r->sooner, r->now, kind, areas, 11.0 * areas);
}
/// A pass ends that waited and worked so long; and one that makes a copy
static inline void draws(struct Rule *r, double waits, double works)
{
    r->now += (uint64_t)((waits + works) * 1000);
    BroadcomV3D71SoonerJob(&r->sooner, r->now, (uint64_t)waits);
}
static inline void copies(struct Rule *r, uint32_t areas, double waits, double works)
{
    draws(r, waits, works);
    BroadcomV3D71SoonerByGPU(&r->sooner, r->now, areas, waits + works, works);
}

enum Who { kGPU, kProcessor, kWhoIsSooner };
struct Played {
    unsigned pictures, byGPU, asked;
    double ms, seconds; // a copy, in the mean; all of it
};

/// So many seconds of pictures. What was before is remembered: `r`, which has the clock, and has to be zeros at first
static inline struct Played plays(struct Rule *r, const struct Beside *b, uint64_t kind, enum Who who, double seconds)
{
    r->now = r->now == 0 ? kFrom : r->now;
    const uint64_t from = r->now;
    struct Shared g = {0};
    struct Played all = {0};
    const uint32_t areas = areasOf(b);
    double done = 0;
    for (;; all.pictures++) {
        const double began = nextPicture(b, &g, done);
        if (began >= 1000 * seconds) {
            break;
        }
        r->now = from + (uint64_t)llround(began * 1000) * 1000;
        if (who == kGPU || (who == kWhoIsSooner && isGPUs(r, kind, areas))) {
            copies(r, areas, waitsFor(b, &g, began, gpuWorks(b)), gpuWorks(b));
            all.byGPU++;
        } else {
            if (who == kWhoIsSooner && BroadcomV3D71SoonerAsks(&r->sooner, r->now)) {
                const double works = askWorks(b), waits = waitsFor(b, &g, began, works);
                const uint64_t then = r->now + (uint64_t)(waits + works) * 1000;
                BroadcomV3D71SoonerJob(&r->sooner, then, (uint64_t)waits);
                BroadcomV3D71SoonerByGPU(&r->sooner, then, kSoonerTry, waits + works, works);
                all.asked++;
            }
            const double takes = processorTakes(b, all.pictures);
            r->now += (uint64_t)(takes * 1000);
            BroadcomV3D71SoonerByProcessor(&r->sooner, r->now, kind, areas, takes);
        }
        const double copied = (double)(r->now - from) / 1e6;
        all.ms += copied - began;
        draws(r, waitsFor(b, &g, copied, 1000 * b->own), 1000 * b->own);
        done = (double)(r->now - from) / 1e6;
    }
    all.ms /= all.pictures;
    all.seconds = done / 1000;
    return all;
}
