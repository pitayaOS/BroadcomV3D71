// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  hiddenplan.c
//
//  What BroadcomV3D71Hidden.c says that need not be drawn, against pictures: draws at random, each pixel a number of all that went into it, once with every draw and once without what is hidden.
//  Whoever reads the tile, or is not known, notes what it finds in the picture as a whole. Some draws go by their squares of 2 x 2 pixels: by which of the four they have, or by what all four
//  hold before, also those that are not theirs.
//
//  hiddenplan <how many> <seed>       a line, and 1 as the exit code if something is wrong. With it what the planning takes
//
#include "../BroadcomV3D71MTLDriver/BroadcomV3D71Hidden.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef struct BroadcomV3D71Box Box;
enum { kSide = 40, kMost = 24 };

static uint64_t gChance;
static uint32_t oneOf(uint32_t count) { return (uint32_t)((gChance = gChance * 6364136223846793005u + 1442695040888963407u) >> 33) % count; }

static Box some(void)
{
    static Box last;
    Box b = {0};
    if (oneOf(3) != 0 && last.right > last.left) { // about where the last one was
        b.left = (uint16_t)(last.left + oneOf(3) - (last.left != 0)), b.top = (uint16_t)(last.top + oneOf(3) - (last.top != 0));
        b.right = (uint16_t)(last.right + oneOf(3) - 1), b.bottom = (uint16_t)(last.bottom + oneOf(3) - 1);
        b.right = b.right > kSide ? kSide : b.right, b.bottom = b.bottom > kSide ? kSide : b.bottom;
    } else {
        b.left = (uint16_t)oneOf(kSide / 2), b.top = (uint16_t)oneOf(kSide / 2);
        b.right = (uint16_t)(b.left + oneOf(kSide - b.left + 1)), b.bottom = (uint16_t)(b.top + oneOf(kSide - b.top + 1));
    }
    return last = b;
}

struct Draw { struct BroadcomV3D71Layer layer; Box boxes[6]; bool blends, squares; };

static bool has(const Box *b, int x, int y) { return x >= b->left && x < b->right && y >= b->top && y < b->bottom; }

static bool reaches(const struct Draw *d, const Box *window, int x, int y)
{
    bool here = d->layer.boxes == NULL && has(&d->layer.window, x, y);
    for (uint32_t k = 0; k < d->layer.count; k++) {
        here |= d->boxes[k].covers == 0 && has(&d->boxes[k], x, y);
    }
    return here && (window == NULL || has(window, x, y));
}

/// A draw that goes by its squares of four
static void drawSquares(const struct Draw *d, uint32_t number, const Box *window, uint64_t pixels[kSide][kSide])
{
    for (int y = 0; y < kSide; y += 2) {
        for (int x = 0; x < kSide; x += 2) {
            uint64_t all = number + 1;
            uint32_t mine = 0;
            for (int k = 0; k < 4; k++) {
                mine |= (uint32_t)reaches(d, window, x + (k & 1), y + (k >> 1)) << k;
                all = d->layer.reads ? (all ^ pixels[y + (k >> 1)][x + (k & 1)]) * 1099511628211u : all;
            }
            for (int k = 0; k < 4; k++) {
                if ((mine >> k & 1) != 0) {
                    pixels[y + (k >> 1)][x + (k & 1)] = (all ^ mine) * 6364136223846793005u + (uint64_t)k;
                }
            }
        }
    }
}

/// One draw's pixels, where a window is. `read`: what somebody noted who read
static void draw(const struct Draw *d, uint32_t number, const Box *window, uint64_t pixels[kSide][kSide], uint64_t *read)
{
    if (d->squares) {
        drawSquares(d, number, window, pixels);
        return;
    }
    for (int y = 0; y < kSide; y++) {
        for (int x = 0; x < kSide; x++) {
            bool here = false, covers = false;
            for (uint32_t k = 0; k < d->layer.count; k++) {
                here |= d->boxes[k].covers == 0 && has(&d->boxes[k], x, y);
                covers |= (d->boxes[k].covers & 1) != 0 && has(&d->boxes[k], x, y);
            }
            here = d->layer.boxes == NULL ? has(&d->layer.window, x, y) : here;
            if (!here || (window != NULL && !has(window, x, y))) {
                continue;
            }
            if (d->layer.reads) {
                *read = (*read ^ pixels[y][x]) * 1099511628211u;
            }
            if (!d->layer.reads || d->blends) { // (what is not surely covered may be drawn or not: here it is mixed with what was there)
                pixels[y][x] = covers ? number + 1 : (pixels[y][x] * 31 + number + 1) * 6364136223846793005u;
            }
        }
    }
}

static double now(void) { return (double)clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) / 1e3; }

int main(int argc, char **argv)
{
    const uint32_t many = argc > 1 ? (uint32_t)atoi(argv[1]) : 20000, seed = argc > 2 ? (uint32_t)atoi(argv[2]) : 1;
    uint64_t gone = 0, cut = 0, wrong = 0, aside = 0;
    for (uint32_t n = 0; n < many && wrong == 0; n++) {
        gChance = (uint64_t)seed * 1000003 + (uint64_t)n * 7919 + 17;
        oneOf(2), oneOf(2);
        struct Draw draws[kMost];
        struct BroadcomV3D71Layer layers[kMost];
        const uint32_t count = 1 + oneOf(kMost);
        for (uint32_t i = 0; i < count; i++) {
            struct Draw *const d = &draws[i];
            memset(d, 0, sizeof(*d));
            const uint32_t quads = oneOf(4) == 0 ? 1 + oneOf(3) : 1;
            const bool opaque = oneOf(3) == 0;
            d->layer.window = (Box){.right = kSide, .bottom = kSide};
            d->layer.reads = !opaque && oneOf(8) == 0;
            d->blends = oneOf(2) == 0;
            // (such a draw notes what it read: only without it may one be left out)
            d->layer.spares = !d->layer.reads && oneOf(8) != 0;
            // (one that goes by its squares may be left out: whatever it finds there has to be the same)
            d->squares = !opaque && oneOf(5) == 0;
            d->layer.reads = d->squares ? oneOf(2) == 0 : d->layer.reads;
            d->layer.spares |= d->squares;
            d->layer.whole = oneOf(10) == 0;
            d->layer.unknown = oneOf(30) == 0;
            d->layer.instructions = (uint16_t)oneOf(200);
            for (uint32_t k = 0; k < quads; k++) {
                Box b = some();
                b.drawn = oneOf(4) != 0;
                d->boxes[d->layer.count++] = b;
                if (opaque && b.right > b.left && b.bottom > b.top && oneOf(6) != 0) {
                    const uint16_t less = (uint16_t)oneOf(3); // smooth edges
                    b.left += less, b.top += less;
                    b.right = b.right > less ? b.right - less : 0, b.bottom = b.bottom > less ? b.bottom - less : 0;
                    b.covers = oneOf(6) != 0 ? 1 : 2;
                    if (b.left < b.right && b.top < b.bottom) {
                        d->boxes[d->layer.count++] = b;
                    }
                }
            }
            if (oneOf(12) == 0) {
                d->layer.window = some();
                d->layer.count = 0;
            }
            layers[i] = d->layer;
            layers[i].boxes = d->layer.boxes = d->layer.count != 0 ? d->boxes : NULL;
        }
        struct BroadcomV3D71Hidden hidden[kMost];
        const uint32_t found = BroadcomV3D71Hides(layers, count, true, hidden, kMost, 1 + oneOf(kMost));
        static uint64_t pictures[2][kSide][kSide];
        uint64_t read[2] = {0, 0};
        for (int way = 0; way < 2; way++) {
            memset(pictures[way], 0, sizeof(pictures[way]));
            for (uint32_t i = 0; i < count; i++) {
                const struct BroadcomV3D71Hidden *one = NULL;
                for (uint32_t k = 0; k < found; k++) {
                    one = hidden[k].draw == i ? &hidden[k] : one;
                }
                if (way == 0 || one == NULL) {
                    draw(&draws[i], i, NULL, pictures[way], &read[way]);
                }
                for (uint32_t k = 0; way == 1 && one != NULL && k < one->windows; k++) {
                    draw(&draws[i], i, &one->at[k], pictures[way], &read[way]);
                }
                if (way == 1 && one != NULL) {
                    gone += one->windows == 0;
                    cut += one->windows != 0;
                    wrong += !layers[i].spares || (layers[i].whole && one->windows != 0);
                    aside += layers[i].spares && draws[i].squares && one->windows != 0;
                }
                if (layers[i].unknown) { // somebody reads all of it
                    for (int y = 0; y < kSide * kSide; y++) {
                        read[way] = (read[way] ^ pictures[way][0][y]) * 1099511628211u;
                    }
                }
            }
        }
        wrong += memcmp(pictures[0], pictures[1], sizeof(pictures[0])) != 0 || read[0] != read[1];
        if (wrong != 0) {
            printf("hiddenplan: WRONG: the draws %u of seed %u\n", n, seed);
        }
    }
    // What it takes: a window's draws, and as many as a job may have, all of which are covered and none
    double took[3];
    for (int way = 0; way < 3; way++) {
        const uint32_t count = way == 0 ? 170 : 2048;
        static Box boxes[2048][2];
        static struct BroadcomV3D71Layer layers[2048];
        static struct BroadcomV3D71Hidden hidden[2048];
        for (uint32_t i = 0; i < count; i++) {
            const uint16_t x = (uint16_t)(way == 0 && i < 6 ? 0 : i % 60 * 40), y = (uint16_t)(way == 0 && i < 6 ? 0 : i / 60 * 40), size = way == 0 && i < 6 ? 2000 : 30;
            const bool opaque = way == 1 || i % 7 == 1;
            boxes[i][0] = (Box){.left = x, .top = y, .right = (uint16_t)(x + size), .bottom = (uint16_t)(y + size), .drawn = true};
            boxes[i][1] = (Box){.left = (uint16_t)(x + 1), .top = (uint16_t)(y + 1), .right = (uint16_t)(x + size - 1), .bottom = (uint16_t)(y + size - 1), .covers = 1};
            layers[i] = (struct BroadcomV3D71Layer){.boxes = boxes[i], .count = opaque ? 2 : 1, .window = {.right = 3840, .bottom = 2160}, .spares = true, .instructions = 9, .reads = way == 2 && i % 5 == 0};
        }
        took[way] = 1e9;
        for (int k = 0; k < 200; k++) {
            const double from = now();
            BroadcomV3D71Hides(layers, count, false, hidden, count, 32);
            const double one = now() - from;
            took[way] = one < took[way] ? one : took[way];
        }
    }
    printf("hiddenplan: %s: %u times some draws, %llu of them left out and %llu cut, %llu of these going by their squares of four; to plan 170 draws takes %.1f us here, 2048 of which many cover %.1f, with some that read %.1f\n", wrong ? "FAILED" : "ok", many, gone, cut, aside, took[0], took[1],
           took[2]);
    return wrong != 0;
}
