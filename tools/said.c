// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0
//
// said.c: which lines of the log are said when something fails again and again (BroadcomV3D71Said.h, BroadcomV3D71Lines.h), with a clock of its own, sixty pictures a second.
//      cc -O2 -Wall -Wextra -Werror -IBroadcomV3D71 -IBroadcomV3D71MTLDriver -o build/said tools/said.c && build/said
#include "BroadcomV3D71Lines.h"
#include <pthread.h>
#include <stdio.h>
#include <string.h>

static struct BroadcomV3D71Lines lines;
static uint64_t picture; // sixty of them are a second
static unsigned wrong;
static const uint64_t kHour = 60 * 60 * 60, kDay = 24 * 60 * 60 * 60;

static void check(bool right, const char *what, uint64_t is)
{
    printf("%s: %s (%llu)\n", right ? "ok" : "WRONG", what, (unsigned long long)is);
    wrong += !right;
}
static void begins(void) { memset(&lines, 0, sizeof(lines)); picture = 1000 * kDay; }
static uint64_t says(const char *text) { bool others; return BroadcomV3D71LineNow(&lines, text, picture / 60, &others); }
/// How many lines so many pictures are that all say this
static unsigned long pictures(uint64_t count, const char *text)
{
    unsigned long said = 0;
    for (uint64_t k = 0; k < count; k++) { picture++; said += says(text) != 0; }
    return said;
}

static struct BroadcomV3D71Said shared;
static uint64_t second;
static void *many(void *said) { for (unsigned k = 0; k < 100000; k++) { *(unsigned *)said += BroadcomV3D71SaidNow(&shared, second) != 0; } return NULL; }
/// Eight threads say the same at the same time: how many lines
static unsigned together(void)
{
    pthread_t threads[8]; unsigned said[8] = {0}, all = 0;
    for (unsigned k = 0; k < 8; k++) { pthread_create(&threads[k], NULL, many, &said[k]); }
    for (unsigned k = 0; k < 8; k++) { pthread_join(threads[k], NULL); all += said[k]; }
    return all;
}

int main(void)
{
    begins();
    const char *const one = "a draw is left out: its pipeline of vtx and tex has no programs";
    unsigned long said = pictures(kHour, one);
    check(said == 18, "something fails at every picture for an hour: lines", said);
    picture += kDay;
    const uint64_t number = says(one);
    check(number == kHour + 1, "the first after a quiet day is said, with its number", number);
    check(says(one) == 0 && says(one) == 0, "and not the next ones", 0);
    begins(); said = pictures(4 * kDay, one);
    check(said >= 4 * 7 && said <= 4 * 8 + 25, "it goes on for four days: lines, eight a day and one for each power of two", said);

    begins(); said = 0; char text[200];
    for (unsigned k = 0; k < 1000; k++) { picture++; snprintf(text, sizeof(text), "an event did not reach %u in 2 s", k); said += says(text) != 0; }
    check(said == 16 + 5, "1000 sentences with another number each time: lines", said);
    begins(); said = 0;
    for (unsigned k = 0; k < kHour; k++) { picture++; snprintf(text, sizeof(text), "a command buffer failed: The GPU read or wrote 0x%x, where it has no memory, while drawing the tiles.", 0x1abc000 + k * 0x1f3000); said += says(text) != 0; }
    check(said == 16 + 13, "an hour of pictures that fail, each at another address: lines", said);
    check(pictures(1, one) == 1, "another sentence meanwhile is said at once", 1);
    picture += kDay; snprintf(text, sizeof(text), "a command buffer failed: The GPU read or wrote 0x%x, where it has no memory, while drawing the tiles.", 0x7000);
    bool others = false; const uint64_t after = BroadcomV3D71LineNow(&lines, text, picture / 60, &others);
    check(after != 0 && others, "one more address after a quiet day is said, as the how manieth of all of them", after);

    begins(); said = 0;
    for (unsigned round = 0; round < 1000; round++) { for (unsigned k = 0; k < 256; k++) { picture++; snprintf(text, sizeof(text), "nothing is drawn with the pipeline of %c%c%c", 'a' + k % 16, 'a' + k / 16, 'a' + k * 7 % 26); said += says(text) != 0; } }
    check(said == 256 * 10 || (said > 256 * 10 && said < 256 * 12), "256 sentences, each 1000 times in turn: lines, ten for each", said);

    second = 1000; unsigned all = together();
    check(all == 20, "eight threads say the same 800,000 times at once: lines", all);
    second += kBroadcomV3D71SaidAgain; all = together();
    check(all == 2, "and three hours later as often: one for the hours and one for the power of two", all);
    printf("said: %s\n", wrong == 0 ? "ok" : "FAILED");
    return wrong != 0;
}
