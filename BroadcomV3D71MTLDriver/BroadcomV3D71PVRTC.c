// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71PVRTC.c
//  BroadcomV3D71MTLDriver
//
//  PVRTC, for programs that come from the iPhone: V3D's texture unit does not know it, so the copy for sampling has its pixels. Written from the description of
//  the format in the Khronos Data Format Specification 1.3, chapter 25; what random blocks come to on an Apple M4 is the measure (tools/calls.m, "pvrtc").
//
//  A block has two colours, and a weight for each of its pixels. The pictures that the first colours and the second ones of all blocks make are each enlarged to
//  the size of the texture, mixed between the middles of four blocks, and the weight says where between the two a pixel lies. The picture is a tile: beyond an
//  edge is the other edge.
//

#include "BroadcomV3D71Unpacked.h"
#include <stdlib.h>
#include <string.h>

/// A block as it is here: both colours with 5 bits for red, green and blue and 4 for the alpha, and a weight in eighths for each pixel; kThrough: its alpha is 0
struct Block {
    uint8_t colours[2][4];
    uint8_t weights[32]; // 8 x 4, or 4 x 4
};
enum { kThrough = 0x80 };

static uint32_t wordAt(const uint8_t *p)
{
    uint32_t word;
    memcpy(&word, p, sizeof(word));
    return word;
}

/// Sixteen bits of the second word; of the first colour the lowest one is not its own, and its blue has a bit less
static void colourOf(uint32_t bits, int first, uint8_t to[4])
{
    const uint32_t blue = first ? bits & ~1u : bits;
    if (bits & 0x8000) {
        to[0] = bits >> 10 & 31;
        to[1] = bits >> 5 & 31;
        to[2] = first ? (uint8_t)((blue & 31) | (blue >> 4 & 1)) : bits & 31;
        to[3] = 15;
        return;
    }
    const uint32_t r = bits >> 8 & 15, g = bits >> 4 & 15, b = first ? blue >> 1 & 7 : bits & 15;
    to[0] = (uint8_t)(r << 1 | r >> 3);
    to[1] = (uint8_t)(g << 1 | g >> 3);
    to[2] = (uint8_t)(first ? b << 2 | b >> 1 : b << 1 | b >> 3);
    to[3] = (bits >> 12 & 7) << 1;
}

/// The weights that a block of two bits a pixel says itself, in its mode of 16 pixels like a chess board: which way the others are mixed of those beside them is
/// said by two of its bits. 0: it is not of that mode
enum { kNone, kAllFour, kAcross, kDown };
static int boardOf(uint32_t *bits)
{
    int how = kAllFour;
    if (*bits & 1) {
        how = *bits & 1u << 20 ? kDown : kAcross;
        *bits = (*bits & ~(1u << 20)) | (*bits >> 1 & 1u << 20); // these two pixels have one bit left, which counts twice
    }
    *bits = (*bits & ~1u) | (*bits >> 1 & 1);
    return how;
}

static const uint8_t kSteps[4] = {0, 3, 5, 8}, kSharpSteps[4] = {0, 4, 4 | kThrough, 8};

/// How the block at a place in rows is numbered in memory: the bits of the place take turns, that of the row first
static uint32_t turns(uint32_t x, uint32_t y)
{
    uint32_t number = 0;
    for (int bit = 0; bit < 16; bit++) {
        number |= (y >> bit & 1) << 2 * bit | (x >> bit & 1) << (2 * bit + 1);
    }
    return number;
}

/// The same with that of the column first, in a level that has a row for each column or, with two bits a pixel, two rows: the last bit of the row then has no other
static uint32_t turnsColumnFirst(uint32_t x, uint32_t y, uint32_t across)
{
    return y < across ? turns(y, x) : across * across + turns(y - across, x);
}

void BroadcomV3D71PVRTCRows(uint8_t *rows, uint8_t *turned, uint32_t across, uint32_t down, size_t rowBytes, int toRows)
{
    for (uint32_t y = 0; y < down; y++) {
        for (uint32_t x = 0; x < across; x++) {
            uint8_t *one = rows + (rowBytes != 0 ? y * rowBytes + 8 * x : 8 * (size_t)turnsColumnFirst(x, y, across)), *other = turned + 8 * (size_t)turns(x, y);
            memcpy(toRows ? one : other, toRows ? other : one, 8);
        }
    }
}

struct BroadcomV3D71PVRTC {
    uint32_t across, down, width; // blocks, and the pixels of one
    uint8_t *hows;
    struct Block blocks[];
};

struct BroadcomV3D71PVRTC *BroadcomV3D71PVRTCBegin(const uint8_t *from, uint32_t across, uint32_t down, int two)
{
    const size_t count = (size_t)across * down;
    struct BroadcomV3D71PVRTC *all = malloc(sizeof(*all) + count * sizeof(struct Block) + count);
    if (all == NULL) {
        return NULL;
    }
    all->across = across;
    all->down = down;
    all->width = two ? 8 : 4;
    all->hows = (uint8_t *)(all->blocks + count);
    for (uint32_t y = 0; y < down; y++) {
        for (uint32_t x = 0; x < across; x++) {
            const uint8_t *block = from + 8 * (size_t)turns(x, y);
            struct Block *to = &all->blocks[(size_t)y * across + x];
            uint32_t bits = wordAt(block);
            const uint32_t colours = wordAt(block + 4);
            colourOf(colours & 0xffff, 1, to->colours[0]);
            colourOf(colours >> 16, 0, to->colours[1]);
            int how = kNone;
            if (!two) {
                for (int i = 0; i < 16; i++) {
                    to->weights[i] = (colours & 1 ? kSharpSteps : kSteps)[bits >> 2 * i & 3];
                }
            } else if ((colours & 1) == 0) {
                for (int i = 0; i < 32; i++) {
                    to->weights[i] = bits >> i & 1 ? 8 : 0;
                }
            } else {
                how = boardOf(&bits);
                for (int i = 0; i < 16; i++) {
                    const int line = i / 4;
                    to->weights[8 * line + 2 * (i % 4) + (line & 1)] = kSteps[bits >> 2 * i & 3];
                }
            }
            all->hows[(size_t)y * across + x] = (uint8_t)how;
        }
    }
    return all;
}

/// The weight that a pixel has for itself. Around the picture's edges it goes on at the other side
static int weightAt(const struct BroadcomV3D71PVRTC *all, uint32_t x, uint32_t y)
{
    const uint32_t bx = x / all->width % all->across, by = y / 4 % all->down;
    return all->blocks[(size_t)by * all->across + bx].weights[y % 4 * all->width + x % all->width];
}

void BroadcomV3D71PVRTCLine(const struct BroadcomV3D71PVRTC *all, uint8_t *to, uint32_t y, uint32_t width)
{
    const uint32_t w = all->width, pixelsAcross = all->across * w, pixelsDown = all->down * 4, two = w == 8;
    // two lines of blocks around this one, whose middles are half a block from their edges
    const uint32_t from = y + pixelsDown - 2, down = from % 4;
    const struct Block *upper = &all->blocks[(size_t)(from / 4 % all->down) * all->across], *lower = &all->blocks[(size_t)((from / 4 + 1) % all->down) * all->across];
    const struct Block *own = &all->blocks[(size_t)(y / 4 % all->down) * all->across];
    const uint8_t *hows = all->hows + (size_t)(y / 4 % all->down) * all->across;
    for (uint32_t x = 0; x < width; x++, to += 4) {
        const uint32_t place = x + pixelsAcross - w / 2, right = place % w, left = place / w % all->across, next = (place / w + 1) % all->across;
        const uint32_t block = x / w % all->across;
        int weight;
        if (hows[block] == kNone || ((x ^ y) & 1) == 0) {
            weight = own[block].weights[y % 4 * w + x % w];
        } else {
            const uint32_t before = x + pixelsAcross - 1, above = y + pixelsDown - 1;
            const int beside = hows[block] == kDown ? 0 : weightAt(all, before, y) + weightAt(all, x + 1, y), over = hows[block] == kAcross ? 0 : weightAt(all, x, above) + weightAt(all, x, y + 1);
            weight = hows[block] == kAllFour ? (beside + over + 2) >> 2 : (beside + over + 1) >> 1;
        }
        const uint32_t shares[4] = {(w - right) * (4 - down), right * (4 - down), (w - right) * down, right * down};
        for (int c = 0; c < 4; c++) {
            int ends[2];
            for (int e = 0; e < 2; e++) {
                const uint32_t v = shares[0] * upper[left].colours[e][c] + shares[1] * upper[next].colours[e][c] + shares[2] * lower[left].colours[e][c] + shares[3] * lower[next].colours[e][c];
                ends[e] = (int)(c < 3 ? (v >> (6 + two)) + (v >> (1 + two)) : (v >> (4 + two)) + (v >> two));
            }
            to[c] = (uint8_t)((ends[0] * (8 - (weight & 15)) + ends[1] * (weight & 15)) / 8);
        }
        to[3] = weight & kThrough ? 0 : to[3];
    }
}
