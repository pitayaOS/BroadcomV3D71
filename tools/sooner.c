// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0
//
// sooner.c: who makes a copy for sampling (BroadcomV3D71Sooner.h), with a clock of its own: single questions, and then a minute of pictures beside each program of tools/beside.h: a page that is scrolled, games, and films
// that a browser draws itself. In each of these the copies must take hardly longer than if the better of the two had made them all, and there must be as many pictures; and after a film or a game the GPU is back at once.
//      cc -O2 -Wall -Wextra -Werror -IBroadcomV3D71MTLDriver -o build/sooner tools/sooner.c && build/sooner
#include "beside.h"
#include <stdio.h>
#include <stdlib.h>

static struct Rule r;
static unsigned wrong;
static const uint64_t kMilli = 1000000;

static void check(bool right, const char *what)
{
    printf("%s: %s\n", right ? "ok" : "WRONG", what);
    wrong += !right;
}
static void begins(void) { memset(&r, 0, sizeof(r)); r.now = kFrom; }
static bool gpus(uint32_t areas) { return isGPUs(&r, 1, areas); }
/// The GPU makes a copy, and works so many microseconds for an area
static void copy(uint32_t areas, double waits, double pace) { copies(&r, areas, waits, pace * areas); }
static void processor(uint64_t kind, uint32_t areas, double takes) { r.now += (uint64_t)(takes * 1000); BroadcomV3D71SoonerByProcessor(&r.sooner, r.now, kind, areas, takes); }

static void questions(void)
{
    begins();
    check(gpus(2040) && gpus(128) && !gpus(12), "nobody knows anything: large ones are the GPU's");
    draws(&r, 20000, 2000);
    check(!gpus(2040) && gpus(4000), "a job has waited 20 ms: a picture of 3840 x 2160 is the processor's, one of twice as much the GPU's");
    r.now += kSoonerSecond;
    check(gpus(2040), "a second later nobody knows whether anybody is in line");
    begins();
    for (int k = 0; k < 30; k++) { copy(2040, 200, 4.5); }
    copy(2040, 45000, 4.5);
    check(gpus(2040), "one of the GPU's copies was 45 ms late, after thirty that were not: that is no reason");
    int late = 0;
    for (; gpus(2040) && late < 50; late++) { copy(2040, 25000, 4.5); }
    check(late <= 3, "but some in a row are");
    begins();
    copy(2040, 27000, 14.8);
    check(!gpus(2040), "the first copy took 57 ms beside a film: the next is the processor's");
    begins();
    processor(1, 506, 700);
    check(!gpus(506) && isGPUs(&r, 8, 506), "the processor was quick with one kind of picture: that says nothing of others");
    for (uint64_t kind = 100; kind < 100 + kSoonerKinds; kind++) { processor(kind, 506, 700); }
    check(gpus(506) && !isGPUs(&r, 100, 506) && !isGPUs(&r, 99 + kSoonerKinds, 506), "the kind that has not come for longest makes room for another");
    r.now += kSoonerProcessor;
    check(isGPUs(&r, 100, 506), "nor does it count for ever");
    begins();
    copy(2040, 200, 4);
    copy(12, 40000, 4);
    processor(1, 12, 1);
    check(gpus(2040), "small ones say nothing of large ones");
    begins();
    for (int k = 0; k < 7; k++) { draws(&r, 200, 16000); }
    check(!BroadcomV3D71SoonerCalm(&r.sooner, r.now), "seven jobs have not waited");
    draws(&r, 200, 16000);
    check(BroadcomV3D71SoonerCalm(&r.sooner, r.now), "eight: nobody is in line");
    draws(&r, 1000, 16000);
    check(!BroadcomV3D71SoonerCalm(&r.sooner, r.now), "one has");
    begins();
    for (int k = 0; k < 64; k++) { draws(&r, 200, 500); }
    check(!BroadcomV3D71SoonerCalm(&r.sooner, r.now), "sixty-four within 45 ms are the same picture's and say little");
    begins();
    copy(2040, 27000, 14.8);
    for (int k = 0; k < 8; k++) { check(!gpus(2040), "after a film the processor makes the first ones"); processor(1, 2040, 17500); draws(&r, 200, 2000); }
    check(gpus(2040), "and when eight jobs have not waited the GPU is back");
    copy(2040, 300, 14.8);
    check(!gpus(2040), "but if it is still that slow, though nobody is in line, the next one is the processor's");
    begins();
    check(BroadcomV3D71SoonerAsks(&r.sooner, r.now) && !BroadcomV3D71SoonerAsks(&r.sooner, r.now + 249 * kMilli) && BroadcomV3D71SoonerAsks(&r.sooner, r.now + 250 * kMilli), "the GPU is asked four times a second");
    begins();
    copy(2040, 40000, 4);
    check(!BroadcomV3D71SoonerAsks(&r.sooner, r.now + 249 * kMilli) && BroadcomV3D71SoonerAsks(&r.sooner, r.now + 250 * kMilli), "a copy is an answer too");
    begins();
    BroadcomV3D71SoonerJob(&r.sooner, r.now, 1ull << 40);
    check(BroadcomV3D71SoonerWaits(&r.sooner, r.now) == UINT32_MAX, "a wait that no number of 32 bits holds");
}

/// What jobs waited: the same by sorting, without anything remembered; also asked several times between two jobs
static int longer(const void *a, const void *b) { const uint32_t x = *(const uint32_t *)a, y = *(const uint32_t *)b; return x < y ? 1 : x > y ? -1 : 0; }
static void byChance(void)
{
    static uint64_t ended[20000];
    static uint32_t waited[20000];
    unsigned jobs = 0, others = 0;
    begins(); srandom(7);
    while (jobs < 20000) {
        r.now += (uint64_t)random() % (random() % 20 == 0 ? 600 : 30) * kMilli + 1;
        if (random() % 2 == 0) {
            ended[jobs] = r.now;
            waited[jobs] = (uint32_t)(random() % (random() % 4 == 0 ? 30000 : 300));
            BroadcomV3D71SoonerJob(&r.sooner, r.now, waited[jobs]);
            jobs++;
        }
        uint32_t all[kSoonerJobs], n = 0;
        for (unsigned i = jobs > kSoonerJobs ? jobs - kSoonerJobs : 0; i < jobs; i++) { if (r.now - ended[i] < kSoonerSecond) { all[n++] = waited[i]; } }
        qsort(all, n, sizeof(all[0]), longer);
        double sum = 0;
        for (unsigned k = 0; k < (n + 1) / 2; k++) { sum += all[k]; }
        others += BroadcomV3D71SoonerWaits(&r.sooner, r.now) != (n != 0 ? sum / ((n + 1) / 2) : 0) || r.sooner.counted != n;
    }
    check(others == 0, "what 20000 jobs by chance waited, each answer as by sorting them all");
}

static double rate(struct Played p) { return p.pictures / p.seconds; }

/// After ten seconds of one the other: how long it takes until the GPU makes the copies as it does then all the time
static double changes(const struct Beside *from, const struct Beside *to, uint64_t kind)
{
    begins();
    plays(&r, from, 1, kWhoIsSooner, 10);
    double after = 0;
    for (int n = 0; n < 40; n++) { // pieces of 50 ms
        const struct Played it = plays(&r, to, kind, kWhoIsSooner, 0.05);
        after = it.byGPU == it.pictures ? after : (n + 1) * 0.05;
    }
    return after;
}

int main(void)
{
    questions();
    byChance();
    for (size_t k = 0; k < kBesideCount; k++) {
        const struct Beside *const b = &kBeside[k];
        struct Rule rules[3] = {0};
        const struct Played gpu = plays(&rules[0], b, 5, kGPU, 60), byProcessor = plays(&rules[1], b, 5, kProcessor, 60), sooner = plays(&rules[2], b, 5, kWhoIsSooner, 60);
        const double best = gpu.ms < byProcessor.ms ? gpu.ms : byProcessor.ms, most = rate(gpu) > rate(byProcessor) ? rate(gpu) : rate(byProcessor);
        const bool right = sooner.ms <= best * 1.05 + 0.3 && rate(sooner) >= 0.95 * most && (2 * sooner.byGPU > sooner.pictures) == b->isGPUs && sooner.asked <= 240;
        printf("%s: %s: pictures a second and ms for a copy: %.1f and %.1f by the GPU, %.1f and %.1f by the processor, %.1f and %.1f as it is decided (%u of %u by the GPU, which was asked %u times)\n", right ? "ok" : "WRONG", b->name,
               rate(gpu), gpu.ms, rate(byProcessor), byProcessor.ms, rate(sooner), sooner.ms, sooner.byGPU, sooner.pictures, sooner.asked);
        wrong += !right;
    }
    for (size_t k = 0; k < kBesideCount; k++) {
        if (!kBeside[k].isGPUs) {
            const double other = changes(&kBeside[k], &kDrag, 2), same = changes(&kBeside[k], &kDrag, 1);
            printf("%s: %s; it ends, and a window is dragged: the GPU copies again after %.2f s, and after %.2f if the picture is of the same kind\n", other <= 0.3 && same <= 0.3 ? "ok" : "WRONG", kBeside[k].name, other, same);
            wrong += !(other <= 0.3 && same <= 0.3);
        }
    }
    printf(wrong == 0 ? "sooner: ok\n" : "sooner: FAILED, %u\n", wrong);
    return wrong != 0;
}
