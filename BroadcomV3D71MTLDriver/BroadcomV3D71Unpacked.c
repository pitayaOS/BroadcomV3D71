// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Unpacked.c
//  BroadcomV3D71MTLDriver
//

#include "BroadcomV3D71Unpacked.h"
#include <stddef.h>

const struct BroadcomV3D71Video *BroadcomV3D71VideoOf(unsigned long format)
{
    static const struct BroadcomV3D71Video kinds[] = {{1, 2, 2}, {1, 2, 1}, {1, 1, 1}, {2, 2, 2}, {2, 2, 1}, {2, 1, 1}};
    return format >= kBroadcomV3D71FirstVideo && format <= kBroadcomV3D71LastVideo ? &kinds[format - kBroadcomV3D71FirstVideo] : NULL;
}

/// The pairs of a line, a colour's sixteenfold share in `own` and what is left and right of it as neighbours, into both pixels of each pair. `cb` and `cr` have
/// a fourfold number for each pair from their second place on, and room for one more on each side.
static void spread(uint32_t *to, uint16_t *cb, uint16_t *cr, uint32_t pairs, uint32_t width, uint32_t shift)
{
    cb[0] = cb[1];
    cr[0] = cr[1];
    cb[pairs + 1] = cb[pairs];
    cr[pairs + 1] = cr[pairs];
    const uint32_t whole = width / 2;
    for (uint32_t k = 0; k < whole; k++) {
        to[2 * k] |= (uint32_t)((3 * cr[k + 1] + cr[k] + 8) >> 4) | (uint32_t)((3 * cb[k + 1] + cb[k] + 8) >> 4) << (2 * shift);
        to[2 * k + 1] |= (uint32_t)((3 * cr[k + 1] + cr[k + 2] + 8) >> 4) | (uint32_t)((3 * cb[k + 1] + cb[k + 2] + 8) >> 4) << (2 * shift);
    }
    if (width % 2 != 0) {
        to[width - 1] |= (uint32_t)((3 * cr[whole + 1] + cr[whole] + 8) >> 4) | (uint32_t)((3 * cb[whole + 1] + cb[whole] + 8) >> 4) << (2 * shift);
    }
}

void BroadcomV3D71VideoLine(const struct BroadcomV3D71Video *video, uint32_t *to, const void *brightness, const void *colours, const void *beside, uint32_t width,
                            uint16_t *room)
{
    const uint8_t *y8 = brightness, *c8 = colours, *b8 = beside;
    const uint16_t *y16 = brightness, *c16 = colours, *b16 = beside; // ten bits, in the upper ones of 16
    if (video->bytes == 1) {
        for (uint32_t x = 0; x < width; x++) {
            to[x] = 0xff000000u | (uint32_t)y8[x] << 8;
        }
    } else {
        for (uint32_t x = 0; x < width; x++) {
            to[x] = 0xc0000000u | (uint32_t)(y16[x] >> 6) << 10;
        }
    }
    if (video->across == 1) {
        for (uint32_t x = 0; x < width && video->bytes == 1; x++) {
            to[x] |= (uint32_t)c8[2 * x + 1] | (uint32_t)c8[2 * x] << 16;
        }
        for (uint32_t x = 0; x < width && video->bytes == 2; x++) {
            to[x] |= (uint32_t)(c16[2 * x + 1] >> 6) | (uint32_t)(c16[2 * x] >> 6) << 20;
        }
        return;
    }
    const uint32_t pairs = (width + 1) / 2, own = video->down == 2 ? 3 : 4, other = 4 - own;
    uint16_t *cb = room, *cr = room + pairs + 2;
    if (video->bytes == 1) {
        for (uint32_t k = 0; k < pairs; k++) {
            cb[k + 1] = (uint16_t)(own * c8[2 * k] + other * b8[2 * k]);
            cr[k + 1] = (uint16_t)(own * c8[2 * k + 1] + other * b8[2 * k + 1]);
        }
    } else {
        for (uint32_t k = 0; k < pairs; k++) {
            cb[k + 1] = (uint16_t)(own * (c16[2 * k] >> 6) + other * (b16[2 * k] >> 6));
            cr[k + 1] = (uint16_t)(own * (c16[2 * k + 1] >> 6) + other * (b16[2 * k + 1] >> 6));
        }
    }
    spread(to, cb, cr, pairs, width, video->bytes == 1 ? 8 : 10);
}

void BroadcomV3D71PairLine(bool colourFirst, uint32_t *to, const uint8_t *from, uint32_t width, uint16_t *room)
{
    const uint32_t pairs = (width + 1) / 2, y = colourFirst ? 1 : 0, c = colourFirst ? 0 : 1;
    uint16_t *cb = room, *cr = room + pairs + 2;
    for (uint32_t x = 0; x < width; x++) {
        to[x] = 0xff000000u | (uint32_t)from[2 * x + y] << 8;
    }
    for (uint32_t k = 0; k < pairs; k++) {
        cb[k + 1] = (uint16_t)(4 * from[4 * k + c]);
        cr[k + 1] = (uint16_t)(4 * from[4 * k + c + 2]);
    }
    spread(to, cb, cr, pairs, width, 8);
}
