// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Cells.h
//  BroadcomV3D71MTLDriver
//
//  Which parts of a picture: a bit for each square of 64 x 64 pixels, the GPU's largest tile. For what a copy for sampling lacks (BroadcomV3D71Copy.h), what a pass has drawn, and what another
//  reads of it (BroadcomV3D71Together.h).
//

#pragma once

#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#include "BroadcomV3D71Covered.h"

enum { kBroadcomV3D71Cell = 64, kBroadcomV3D71MostCells = 120 }; // pixels a side; and how many a side of the largest picture that the GPU draws into, of 7680

struct BroadcomV3D71Cells {
    uint64_t rows[kBroadcomV3D71MostCells][2];
};

static inline bool BroadcomV3D71HasCell(const struct BroadcomV3D71Cells *cells, uint32_t x, uint32_t y)
{
    return (cells->rows[y][x / 64] >> (x % 64) & 1) != 0;
}

/// Those from `left` to before `right`, of a row
static inline void BroadcomV3D71CellBits(uint32_t left, uint32_t right, uint64_t bits[2])
{
    for (uint32_t k = 0; k < 2; k++) {
        const uint32_t from = left > 64 * k ? left - 64 * k : 0, to = right > 64 * k ? right - 64 * k : 0;
        const uint64_t before = to >= 64 ? UINT64_MAX : (UINT64_C(1) << to) - 1, skipped = from >= 64 ? UINT64_MAX : (UINT64_C(1) << from) - 1;
        bits[k] = before & ~skipped;
    }
}

/// Pixels: every cell of which some are among them
static inline void BroadcomV3D71AddCells(struct BroadcomV3D71Cells *cells, uint32_t left, uint32_t top, uint32_t right, uint32_t bottom)
{
    if (left >= right || top >= bottom) {
        return;
    }
    uint64_t bits[2];
    BroadcomV3D71CellBits(left / kBroadcomV3D71Cell, (right + kBroadcomV3D71Cell - 1) / kBroadcomV3D71Cell, bits);
    for (uint32_t y = top / kBroadcomV3D71Cell; y < (bottom + kBroadcomV3D71Cell - 1) / kBroadcomV3D71Cell && y < kBroadcomV3D71MostCells; y++) {
        cells->rows[y][0] |= bits[0];
        cells->rows[y][1] |= bits[1];
    }
}

static inline uint32_t BroadcomV3D71CountCells(const struct BroadcomV3D71Cells *cells)
{
    uint32_t count = 0;
    for (uint32_t y = 0; y < kBroadcomV3D71MostCells; y++) {
        count += (uint32_t)(__builtin_popcountll(cells->rows[y][0]) + __builtin_popcountll(cells->rows[y][1]));
    }
    return count;
}

static inline bool BroadcomV3D71NoCells(const struct BroadcomV3D71Cells *cells)
{
    uint64_t any = 0;
    for (uint32_t y = 0; y < kBroadcomV3D71MostCells; y++) {
        any |= cells->rows[y][0] | cells->rows[y][1];
    }
    return any == 0;
}

/// `a` and those of `b`
static inline void BroadcomV3D71JoinCells(struct BroadcomV3D71Cells *a, const struct BroadcomV3D71Cells *b)
{
    for (uint32_t y = 0; y < kBroadcomV3D71MostCells; y++) {
        a->rows[y][0] |= b->rows[y][0];
        a->rows[y][1] |= b->rows[y][1];
    }
}

/// `a` without those of `b`
static inline void BroadcomV3D71TakeCells(struct BroadcomV3D71Cells *a, const struct BroadcomV3D71Cells *b)
{
    for (uint32_t y = 0; y < kBroadcomV3D71MostCells; y++) {
        a->rows[y][0] &= ~b->rows[y][0];
        a->rows[y][1] &= ~b->rows[y][1];
    }
}

/// `a`, but only what is in `b` too
static inline void BroadcomV3D71MeetCells(struct BroadcomV3D71Cells *a, const struct BroadcomV3D71Cells *b)
{
    for (uint32_t y = 0; y < kBroadcomV3D71MostCells; y++) {
        a->rows[y][0] &= b->rows[y][0];
        a->rows[y][1] &= b->rows[y][1];
    }
}

/// Takes one rectangle of cells out of them, as pixels: the first row's first cells and the same of the rows below, as far as these have all of them. false: there is none left
static inline bool BroadcomV3D71NextCells(struct BroadcomV3D71Cells *cells, struct BroadcomV3D71Box *box)
{
    for (uint32_t y = 0; y < kBroadcomV3D71MostCells; y++) {
        if ((cells->rows[y][0] | cells->rows[y][1]) == 0) {
            continue;
        }
        uint32_t left = 0, right, bottom = y;
        while (!BroadcomV3D71HasCell(cells, left, y)) {
            left++;
        }
        for (right = left; right < kBroadcomV3D71MostCells && BroadcomV3D71HasCell(cells, right, y); right++) {
        }
        uint64_t bits[2];
        BroadcomV3D71CellBits(left, right, bits);
        for (; bottom < kBroadcomV3D71MostCells && (cells->rows[bottom][0] & bits[0]) == bits[0] && (cells->rows[bottom][1] & bits[1]) == bits[1]; bottom++) {
            cells->rows[bottom][0] &= ~bits[0];
            cells->rows[bottom][1] &= ~bits[1];
        }
        *box = (struct BroadcomV3D71Box){.left = (uint16_t)(left * kBroadcomV3D71Cell), .top = (uint16_t)(y * kBroadcomV3D71Cell), .right = (uint16_t)(right * kBroadcomV3D71Cell),
                                         .bottom = (uint16_t)(bottom * kBroadcomV3D71Cell)};
        return true;
    }
    return false;
}

/// The rectangle around them, as pixels. Right 0: there are none
static inline struct BroadcomV3D71Box BroadcomV3D71AroundCells(const struct BroadcomV3D71Cells *cells)
{
    struct BroadcomV3D71Cells left = *cells;
    struct BroadcomV3D71Box all = {.left = UINT16_MAX, .top = UINT16_MAX}, one;
    while (BroadcomV3D71NextCells(&left, &one)) {
        all.left = one.left < all.left ? one.left : all.left;
        all.top = one.top < all.top ? one.top : all.top;
        all.right = one.right > all.right ? one.right : all.right;
        all.bottom = one.bottom > all.bottom ? one.bottom : all.bottom;
    }
    return all;
}

/// Whether some of these pixels are in one of the cells
static inline bool BroadcomV3D71InCells(const struct BroadcomV3D71Cells *cells, uint32_t left, uint32_t top, uint32_t right, uint32_t bottom)
{
    if (left >= right || top >= bottom) {
        return false;
    }
    uint64_t bits[2], any = 0;
    BroadcomV3D71CellBits(left / kBroadcomV3D71Cell, (right + kBroadcomV3D71Cell - 1) / kBroadcomV3D71Cell, bits);
    for (uint32_t y = top / kBroadcomV3D71Cell; y < (bottom + kBroadcomV3D71Cell - 1) / kBroadcomV3D71Cell && y < kBroadcomV3D71MostCells; y++) {
        any |= (cells->rows[y][0] & bits[0]) | (cells->rows[y][1] & bits[1]);
    }
    return any != 0;
}
