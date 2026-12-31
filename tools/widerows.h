// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// For tools/widerows.m and tools/fillonpi.m: what a function gets of a pixel in wide colours (Metal's formats 550 to 555, ten bits a channel), by the formats' own description
#import <Foundation/Foundation.h>
#import <math.h>

/// Bytes of a pixel. Of 550 and 551 the alpha is not among them: it has a plane of its own, a byte each
static inline uint32_t wideBytes(unsigned format)
{
    return format == 552 || format == 553 ? 8 : 4;
}

static inline uint16_t wideHalf(double v)
{
    const _Float16 h = (_Float16)v;
    uint16_t bits;
    memcpy(&bits, &h, sizeof(bits));
    return bits;
}

/// What a step stands for: 510 of them from 0 to 1, of which 0 is the 384th; and sRGB's curve, which is below 0 as above
static inline double wideValue(unsigned step, BOOL curved)
{
    const double v = (step - 384.0) / 510, size = fabs(v), light = size <= 0.04045 ? size / 12.92 : pow((size + 0.055) / 1.055, 2.4);
    return !curved ? v : v < 0 ? -light : light;
}

/// Red, green, blue and alpha of a pixel, as 16-bit floats
static inline void wideHalves(unsigned format, BOOL curved, const uint8_t *pixel, uint8_t alpha, uint16_t halves[4])
{
    static uint16_t numbers[2][1024];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (unsigned step = 0; step < 1024; step++) {
            numbers[0][step] = wideHalf(wideValue(step, NO));
            numbers[1][step] = wideHalf(wideValue(step, YES));
        }
    });
    if (wideBytes(format) == 8) { // blue, green, red and alpha in the upper ten bits of 16 each; of the alpha no more than 0 to 1
        uint16_t words[4];
        memcpy(words, pixel, sizeof(words));
        for (int k = 0; k < 3; k++) {
            halves[k] = numbers[curved ? 1 : 0][words[2 - k] >> 6];
        }
        halves[3] = wideHalf(fmin(fmax(wideValue(words[3] >> 6, NO), 0), 1));
        return;
    }
    uint32_t word;
    memcpy(&word, pixel, sizeof(word));
    for (int k = 0; k < 3; k++) {
        halves[k] = numbers[curved ? 1 : 0][word >> (20 - 10 * k) & 1023];
    }
    halves[3] = wideHalf(format <= 551 ? alpha / 255.0 : 1);
}
