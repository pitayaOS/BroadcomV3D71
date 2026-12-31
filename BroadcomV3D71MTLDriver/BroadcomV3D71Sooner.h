// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Sooner.h
//  BroadcomV3D71MTLDriver
//
//  Who is sooner done with a copy for sampling, the GPU or the processor? What each of them takes if nobody else wants anything is known (BroadcomV3D71Together.m), and by that the GPU makes all but the small ones. But
//  the jobs of other programs come before it, and whatever keeps the memory busy slows the GPU more than the processor: a picture of 3840 x 2160 pixels, which it copies in some 8 ms by itself, takes it 57 beside a
//  browser that draws a film of that size, 27 of them in line, and the processor 18. So the next copy is reckoned to take as long as the last ones did, by either of them.
//
//  The GPU's last ones count for a second. When the processor has taken over, the GPU goes on being asked: four times a second it copies a small picture of the driver's own, beside the processor and on another thread, so
//  that nobody waits for the answer. And if for a tenth of a second none of this program's jobs has waited, whatever was before counts no more: the film has ended, or the game. So no "no" is for good, or for long.
//
//  And where the GPU's copies stand in line, the other programs' next jobs stand behind them: what it works for a copy counts once more then, as often as that was so. A film that a browser draws has all of the GPU, and
//  each millisecond that it copies is one that the film waits.
//
//  Plain C, without a clock and without a lock of its own, for tools/sooner.c. Times are nanoseconds, prices microseconds, and an area is 64 x 64 pixels.
//

#pragma once

#include <stdbool.h>
#include <stdint.h>

enum {
    kSoonerJobs = 64, kSoonerLasts = 8, kSoonerKinds = 16,
    kSoonerLeast = 32, // areas: what a smaller copy takes says little of a large one
    kSoonerTry = 64,   // areas of the driver's own picture
    kSoonerCalm = 8,   // jobs, one after the other, that did not wait
};
static const uint64_t kSoonerSecond = 1000000000ull, kSoonerAgain = kSoonerSecond / 4, kSoonerCalmFor = kSoonerSecond / 10, kSoonerProcessor = 8 * kSoonerSecond;
static const double kSoonerQuiet = 1000; // microseconds in line that are none

struct BroadcomV3D71Sooner {
    // The program's last jobs, whatever they were: when each ended (0: there is no such job), and how long it waited for its turn. And an answer about them, which holds until another one ends or one of those that
    // counted is a second old
    uint64_t ended[kSoonerJobs], until;
    uint32_t waited[kSoonerJobs], next, counted;
    double expected;
    bool known;
    // Those since the last one that waited: how many, from when on, and what the last ones waited all the same
    uint32_t calm;
    uint64_t calmFrom;
    double calmWaits;
    // The GPU's last copies, and what it made to be asked: when each ended, how long it waited, and what an area took it then
    struct {
        uint64_t ended;
        double waited, pace;
    } last[kSoonerLasts];
    uint32_t nextLast;
    uint64_t asked; // when it was asked last
    // The processor's, by the kind of picture: how fast it is goes by the length of the rows, and by whether its caches hold them
    struct {
        uint64_t kind, copied;
        double pace;
    } processor[kSoonerKinds];
};

/// A job of this program's has ended that waited so long
static inline void BroadcomV3D71SoonerJob(struct BroadcomV3D71Sooner *s, uint64_t now, uint64_t waited)
{
    s->ended[s->next] = now;
    s->waited[s->next] = waited < UINT32_MAX ? (uint32_t)waited : UINT32_MAX;
    s->next = (s->next + 1) % kSoonerJobs;
    s->known = false;
    s->calm = waited >= kSoonerQuiet ? 0 : s->calm < UINT32_MAX ? s->calm + 1 : s->calm;
    s->calmFrom = s->calm <= 1 ? now : s->calmFrom;
    s->calmWaits = s->calm <= 1 ? (double)waited : s->calmWaits + ((double)waited - s->calmWaits) / kSoonerCalm;
}

/// The GPU has made a copy. It worked so long for it, and all else was waiting
static inline void BroadcomV3D71SoonerByGPU(struct BroadcomV3D71Sooner *s, uint64_t now, uint32_t areas, double took, double worked)
{
    if (areas < kSoonerLeast || worked <= 0) { // (0: the kext could not say)
        return;
    }
    s->last[s->nextLast].ended = now;
    s->last[s->nextLast].waited = took > worked ? took - worked : 0;
    s->last[s->nextLast].pace = worked / areas;
    s->nextLast = (s->nextLast + 1) % kSoonerLasts;
}

/// The processor has. Only that shows what it takes: as long as the GPU makes them all, nobody knows. Of the last ones the newest counts for a quarter
static inline void BroadcomV3D71SoonerByProcessor(struct BroadcomV3D71Sooner *s, uint64_t now, uint64_t kind, uint32_t areas, double took)
{
    if (areas < kSoonerLeast) {
        return;
    }
    uint32_t place = 0; // its own, or that of the kind that has not come for longest
    bool same = false;
    for (uint32_t i = 0; i < kSoonerKinds && !same; i++) {
        same = s->processor[i].kind == kind;
        place = same || s->processor[i].copied < s->processor[place].copied ? i : place;
    }
    const double pace = took / areas, before = s->processor[place].pace;
    s->processor[place].pace = same && now < s->processor[place].copied + kSoonerSecond ? before + (pace - before) / 4 : pace;
    s->processor[place].kind = kind;
    s->processor[place].copied = now;
}

/// What this program's jobs waited within the last second, by the longer half of them: the first job of a picture waits for another program's, those right behind it hardly at all, and a copy is mostly the first.
/// 0, and `counted` is 0 too: there was no job
static inline double BroadcomV3D71SoonerWaits(struct BroadcomV3D71Sooner *s, uint64_t now)
{
    if (s->known && now < s->until) {
        return s->expected;
    }
    uint32_t last[kSoonerJobs], count = 0; // the longest first
    s->until = UINT64_MAX;
    for (uint32_t i = 0; i < kSoonerJobs; i++) {
        if (s->ended[i] == 0 || now >= s->ended[i] + kSoonerSecond) {
            continue;
        }
        uint32_t k = count++;
        for (; k > 0 && last[k - 1] < s->waited[i]; k--) {
            last[k] = last[k - 1];
        }
        last[k] = s->waited[i];
        s->until = s->ended[i] + kSoonerSecond < s->until ? s->ended[i] + kSoonerSecond : s->until;
    }
    const uint32_t half = (count + 1) / 2;
    double sum = 0;
    for (uint32_t k = 0; k < half; k++) {
        sum += last[k];
    }
    s->expected = half != 0 ? sum / half : 0;
    s->counted = count;
    s->known = true;
    return s->expected;
}

/// Whether nobody is in line now, by the last jobs of this program
static inline bool BroadcomV3D71SoonerCalm(const struct BroadcomV3D71Sooner *s, uint64_t now)
{
    return s->calm >= kSoonerCalm && now >= s->calmFrom + kSoonerCalmFor;
}

/// How many of the GPU's last copies count now, and their means: how long they waited, and what an area took. `stood`: the share of them that stood in line, 0 to 1
static inline uint32_t BroadcomV3D71SoonerMeans(const struct BroadcomV3D71Sooner *s, uint64_t now, double *waited, double *pace, double *stood)
{
    const bool calm = BroadcomV3D71SoonerCalm(s, now);
    uint32_t count = 0;
    *waited = *pace = *stood = 0;
    for (uint32_t i = 0; i < kSoonerLasts; i++) {
        if (s->last[i].ended != 0 && now < s->last[i].ended + kSoonerSecond && (!calm || s->last[i].ended >= s->calmFrom)) {
            count++;
            *waited += (s->last[i].waited - *waited) / count;
            *pace += (s->last[i].pace - *pace) / count;
            *stood += ((s->last[i].waited >= kSoonerQuiet) - *stood) / count;
        }
    }
    return count;
}

/// What the processor takes for so many areas of a picture of this kind; `alone`: if nobody else wants anything
static inline double BroadcomV3D71SoonerProcessorTakes(const struct BroadcomV3D71Sooner *s, uint64_t now, uint64_t kind, uint32_t areas, double alone)
{
    for (uint32_t i = 0; i < kSoonerKinds; i++) {
        if (s->processor[i].kind == kind && s->processor[i].copied != 0 && now < s->processor[i].copied + kSoonerProcessor) {
            return s->processor[i].pace * areas;
        }
    }
    return alone;
}

/// What it costs to have the GPU make them: how long it takes until they are there, `line` of it until it begins, and what others wait longer for it. If nobody else wants anything: `call`, and `alone` of its own work
static inline double BroadcomV3D71SoonerGPUTakes(struct BroadcomV3D71Sooner *s, uint64_t now, uint32_t areas, double call, double alone, double *line)
{
    double waited, pace, stood;
    const uint32_t count = BroadcomV3D71SoonerMeans(s, now, &waited, &pace, &stood);
    const double waits = BroadcomV3D71SoonerCalm(s, now) ? s->calmWaits : count != 0 ? waited : BroadcomV3D71SoonerWaits(s, now);
    *line = waits > call ? waits : call;
    return *line + (count != 0 ? pace * areas : alone) * (1 + stood);
}

/// Whether to ask the GPU now, as the processor makes a copy because of what the GPU took last. It is not to be asked while it has not answered yet: that is for the caller to see to
static inline bool BroadcomV3D71SoonerAsks(struct BroadcomV3D71Sooner *s, uint64_t now)
{
    uint64_t newest = s->asked;
    for (uint32_t i = 0; i < kSoonerLasts; i++) {
        newest = s->last[i].ended > newest ? s->last[i].ended : newest;
    }
    if (newest != 0 && now < newest + kSoonerAgain) {
        return false;
    }
    s->asked = now;
    return true;
}
