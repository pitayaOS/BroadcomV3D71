// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0
//
// rests.c: what happens after a copy by the GPU that failed (BroadcomV3D71Rests.h), with a clock of its own, sixty pictures a second.
//      cc -O2 -Wall -Wextra -Werror -IBroadcomV3D71MTLDriver -o build/rests tools/rests.c && build/rests
#include "BroadcomV3D71Rests.h"
#include <stdio.h>
#include <string.h>

static struct BroadcomV3D71Rests rests;
static uint64_t now, lost, took;
static unsigned wrong;
static const uint64_t kMilli = 1000000;

static void check(bool right, const char *what, uint64_t is)
{
    printf("%s: %s (%llu)\n", right ? "ok" : "WRONG", what, (unsigned long long)is);
    wrong += !right;
}
static void begins(uint64_t milliseconds) { memset(&rests, 0, sizeof(rests)); now = 1000 * kRestSecond; lost = 0; took = milliseconds * kMilli; }
/// A picture of this shape; whether the GPU made it
static bool picture(uint64_t shape, bool fails)
{
    now += kRestSecond / 60;
    if (BroadcomV3D71RestsNow(&rests, shape, now)) { return false; }
    if (fails) { now += took; lost += took; BroadcomV3D71RestFailed(&rests, shape, now); return false; }
    BroadcomV3D71RestWentWell(&rests, shape);
    return true;
}

int main(void)
{
    begins(10); picture(1, true);
    unsigned cpu = 0; for (unsigned i = 0; i < 1000; i++) { cpu += !picture(1, false); }
    check(cpu == 0, "one failure: of the 1,000 pictures after it the processor's are", cpu);
    begins(10); cpu = 0; for (unsigned i = 0; i < 6000; i++) { cpu += !picture(1, i % 3 != 2); }
    check(cpu == 4000 && rests.rests == 0, "two of three fail: the processor makes those alone, and nothing rests", cpu);
    begins(10); for (unsigned i = 0; i < 3; i++) { picture(1, true); }
    cpu = 0; unsigned other = 0; for (unsigned i = 0; i < 600; i++) { cpu += !picture(1, false); other += !picture(2, false); }
    check(cpu >= 29 && cpu <= 30, "three in a row: pictures by the processor in the second of rest, at 30 a second", cpu);
    check(other == 0, "of another shape", other);
    // always failing, for an hour: how many failures, and how much of the time everybody waits
    const uint64_t each[] = {1, 10, 50, 250};
    for (unsigned k = 0; k < 4; k++) {
        begins(each[k]); const uint64_t began = now;
        while (now - began < 3600 * kRestSecond) { picture(1, true); }
        char what[160]; snprintf(what, sizeof(what), "it always fails after %llu ms: %llu failures in an hour, and everybody waits for so many thousandths of it", (unsigned long long)each[k], (unsigned long long)rests.failures);
        check(lost * 1000 / (now - began) <= 200, what, lost * 1000 / (now - began));
    }
    begins(10); for (unsigned i = 0; i < 100000; i++) { picture(1, true); }
    now += 2 * kRestSecond; check(picture(1, false) && picture(1, false) && rests.shapes[0].inRow == 0, "after 100,000 pictures that failed or rested it is back at once", 0);
    begins(10); for (uint64_t i = 0; i < 1000; i++) { picture(10 + i, true); }
    check(rests.rests == 0 && picture(1, false), "1,000 shapes that failed once each: nothing rests", rests.rests);
    printf("rests: %s\n", wrong == 0 ? "ok" : "FAILED");
    return wrong != 0;
}
