// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71ASTC.c
//  BroadcomV3D71MTLDriver
//
//  ASTC of high range, pictures of two dimensions: V3D's texture unit reads the blocks of low range alone, so the copy for sampling has these as 16-bit floats.
//  Written from the description of the format in the Khronos Data Format Specification 1.3, chapter 23; what random blocks come to on an Apple M4 is the measure (tools/calls.m,
//  "highrange"). In brackets are that text's names for the parts of a block, and its sections as OpenGL's KHR_texture_compression_astc_hdr numbers them (C.2...).
//
//  A block has a small grid of weights, one or two for each point, and pairs of colours, one for each of up to four parts of the block. Both are whole numbers
//  written as digits of base 2, 3 or 5 (BISE).
//

#include "BroadcomV3D71Unpacked.h"
#include <string.h>

typedef struct { uint64_t low, high; } Bits; // of 128

static uint32_t some(Bits b, unsigned first, unsigned count) // up to 32
{
    const uint64_t v = first >= 64 ? b.high >> (first - 64) : first == 0 ? b.low : b.low >> first | b.high << (64 - first);
    return (uint32_t)(v & ((1ull << count) - 1));
}

static uint64_t turned(uint64_t v)
{
    return __builtin_bitreverse64(v);
}

/// The kinds of numbers: `bits` of base 2 and a digit of base 3 or 5 above them. From 2 values on to 256
static const struct Kind { uint8_t bits, three, five; } kKinds[] = {
    {1, 0, 0}, {0, 1, 0}, {2, 0, 0}, {0, 0, 1}, {1, 1, 0}, {3, 0, 0}, {1, 0, 1}, {2, 1, 0}, {4, 0, 0}, {2, 0, 1}, {3, 1, 0}, {5, 0, 0}, {3, 0, 1}, {4, 1, 0}, {6, 0, 0}, {4, 0, 1}, {5, 1, 0}, {7, 0, 0},
    {5, 0, 1}, {6, 1, 0}, {8, 0, 0},
};
enum { kKindCount = sizeof(kKinds) / sizeof(kKinds[0]), kLeastForColours = 4 }; // six values

static unsigned bitsOf(struct Kind k, unsigned count)
{
    return count * k.bits + (k.three ? (8 * count + 4) / 5 : k.five ? (7 * count + 2) / 3 : 0);
}

/// Five digits of base 3 in eight bits, and three of base 5 in seven [the tables of C.2.12]
static void threesIn(uint32_t t, uint8_t d[5])
{
    uint32_t c;
    if ((t >> 2 & 7) == 7) {
        c = (t >> 5 & 7) << 2 | (t & 3);
        d[4] = d[3] = 2;
    } else {
        c = t & 31;
        if ((t >> 5 & 3) == 3) {
            d[4] = 2;
            d[3] = t >> 7 & 1;
        } else {
            d[4] = t >> 7 & 1;
            d[3] = t >> 5 & 3;
        }
    }
    if ((c & 3) == 3) {
        d[2] = 2;
        d[1] = c >> 4 & 1;
        d[0] = (uint8_t)((c >> 3 & 1) << 1 | ((c >> 2 & 1) & ~(c >> 3 & 1)));
    } else if ((c >> 2 & 3) == 3) {
        d[2] = d[1] = 2;
        d[0] = c & 3;
    } else {
        d[2] = c >> 4 & 1;
        d[1] = c >> 2 & 3;
        d[0] = (uint8_t)((c >> 1 & 1) << 1 | ((c & 1) & ~(c >> 1 & 1)));
    }
}

static void fivesIn(uint32_t q, uint8_t d[3])
{
    uint32_t c;
    if ((q >> 1 & 3) == 3 && (q >> 5 & 3) == 0) {
        const uint32_t lowest = q & 1;
        d[2] = (uint8_t)(lowest << 2 | ((q >> 4 & 1) & ~lowest) << 1 | ((q >> 3 & 1) & ~lowest));
        d[1] = d[0] = 4;
        return;
    }
    if ((q >> 1 & 3) == 3) {
        d[2] = 4;
        c = (q >> 3 & 3) << 3 | (~(q >> 5) & 3) << 1 | (q & 1);
    } else {
        d[2] = q >> 5 & 3;
        c = q & 31;
    }
    if ((c & 7) == 5) {
        d[1] = 4;
        d[0] = c >> 3 & 3;
    } else {
        d[1] = c >> 3 & 3;
        d[0] = c & 7;
    }
}

/// `count` numbers from bit `first` on: the digit of each times 2^bits and the rest. What is behind the last bit of the numbers counts as 0
static void numbersIn(Bits b, unsigned first, struct Kind k, unsigned count, uint8_t *low, uint8_t *digit)
{
    const unsigned end = first + bitsOf(k, count), group = k.three ? 5 : k.five ? 3 : 1;
    static const uint8_t threes[5] = {2, 2, 1, 2, 1}, fives[3] = {3, 2, 2};
    unsigned at = first;
#define TAKE(n) ({ const unsigned _n = (n), _left = at < end ? end - at : 0, _has = _n < _left ? _n : _left; const uint32_t _v = _has ? some(b, at, _has) : 0; at += _n; _v; })
    for (unsigned i = 0; i < count; i += group) {
        uint32_t packed = 0, got = 0;
        uint8_t m[5] = {0}, d[5] = {0};
        for (unsigned n = 0; n < group; n++) {
            m[n] = (uint8_t)TAKE(k.bits);
            if (group > 1) {
                const unsigned bits = k.three ? threes[n] : fives[n];
                packed |= TAKE(bits) << got;
                got += bits;
            }
        }
        k.three ? threesIn(packed, d) : k.five ? fivesIn(packed, d) : (void)0;
        for (unsigned n = 0; n < group && i + n < count; n++) {
            low[i + n] = m[n];
            digit[i + n] = d[n];
        }
    }
#undef TAKE
}

/// The bits of a number, the lowest from the left on, in the places that a pattern names: 'a' is bit 0
static uint32_t placed(const char *pattern, uint32_t bits)
{
    uint32_t v = 0;
    for (; *pattern != 0; pattern++) {
        v = v << 1 | (*pattern == '0' ? 0 : bits >> (*pattern - 'a') & 1);
    }
    return v;
}

/// From 0 to 255 [C.2.13]
static uint32_t colourOf(struct Kind k, uint32_t m, uint32_t d)
{
    if (!k.three && !k.five) {
        uint32_t v = m << (8 - k.bits);
        for (unsigned have = k.bits; have < 8; have *= 2) {
            v |= v >> have;
        }
        return v & 255;
    }
    static const char *const threes[7] = {"", "0", "b000b0bb0", "cb000cbcb", "dcb000dcb", "edcb000ed", "fedcb000f"}, *const fives[6] = {"", "0", "b0000bb00", "cb0000cbc", "dcb0000dc", "edcb0000e"};
    static const uint8_t byThree[7] = {0, 204, 93, 44, 22, 11, 5}, byFive[6] = {0, 113, 54, 26, 13, 6};
    const uint32_t a = m & 1 ? 0x1ff : 0;
    uint32_t t = d * (k.three ? byThree : byFive)[k.bits] + placed((k.three ? threes : fives)[k.bits], m);
    t ^= a;
    return (a & 0x80) | t >> 2;
}

/// From 0 to 64 [C.2.17]
static uint32_t weightOf(struct Kind k, uint32_t m, uint32_t d)
{
    uint32_t v;
    if (k.bits == 0) {
        static const uint8_t threes[3] = {0, 32, 63}, fives[5] = {0, 16, 32, 47, 63};
        v = k.three ? threes[d] : fives[d];
    } else if (!k.three && !k.five) {
        v = m << (6 - k.bits);
        for (unsigned have = k.bits; have < 6; have *= 2) {
            v |= v >> have;
        }
        v &= 63;
    } else {
        static const char *const threes[4] = {"", "0", "b000b0b", "cb000cb"}, *const fives[3] = {"", "0", "b0000b0"};
        static const uint8_t byThree[4] = {0, 50, 23, 11}, byFive[3] = {0, 28, 13};
        const uint32_t a = m & 1 ? 0x7f : 0;
        uint32_t t = d * (k.three ? byThree : byFive)[k.bits] + placed((k.three ? threes : fives)[k.bits], m);
        t ^= a;
        v = (a & 0x20) | t >> 2;
    }
    return v > 32 ? v + 1 : v;
}

/// The two colours that a part of the block goes between. `wide`: red, green and blue are logarithms of 12 bits; `wideAlpha`: so is the alpha
struct Pair { int c[2][4]; bool wide, wideAlpha; };

static int held(int v, int most)
{
    return v < 0 ? 0 : v > most ? most : v;
}

static void swap(int *a, int *b)
{
    const int c = *a;
    *a = *b;
    *b = c;
}

/// One bit from the second into the first, whose rest is a number with a sign [bit_transfer_signed]
static void signedPart(int *a, int *b)
{
    *b = *b >> 1 | (*a & 0x80);
    *a = *a >> 1 & 0x3f;
    if (*a & 0x20) {
        *a -= 0x40;
    }
}

static void put(int to[4], int r, int g, int b, int a, int most)
{
    to[0] = held(r, most);
    to[1] = held(g, most);
    to[2] = held(b, most);
    to[3] = held(a, most);
}

static void putNearBlue(int to[4], int r, int g, int b, int a) // [blue_contract]
{
    put(to, (r + b) >> 1, (g + b) >> 1, b, a, 255);
}

static void scaledWide(const int v[4], struct Pair *p) // [mode 7]
{
    const int which = (v[0] & 0xc0) >> 6 | (v[1] & 0x80) >> 5 | (v[2] & 0x80) >> 4;
    int first, mode;
    if ((which & 12) != 12) {
        first = which >> 2;
        mode = which & 3;
    } else {
        first = which != 15 ? which & 3 : 0;
        mode = which != 15 ? 4 : 5;
    }
    int red = v[0] & 0x3f, green = v[1] & 0x1f, blue = v[2] & 0x1f, scale = v[3] & 0x1f;
    const int x[7] = {v[1] >> 6 & 1, v[1] >> 5 & 1, v[2] >> 6 & 1, v[2] >> 5 & 1, v[3] >> 7 & 1, v[3] >> 6 & 1, v[3] >> 5 & 1}, now = 1 << mode;
    static const struct { uint8_t modes, bit, to, at; } moves[] = {
        {0x30, 0, 1, 6}, {0x3a, 1, 1, 5}, {0x30, 2, 2, 6}, {0x3a, 3, 2, 5}, {0x3d, 6, 3, 5}, {0x2d, 5, 3, 6}, {0x04, 4, 3, 7}, {0x3b, 4, 0, 6}, {0x04, 3, 0, 6}, {0x10, 5, 0, 7}, {0x0f, 2, 0, 7},
        {0x05, 1, 0, 8}, {0x0a, 0, 0, 8}, {0x05, 0, 0, 9}, {0x02, 6, 0, 9}, {0x01, 3, 0, 10}, {0x02, 5, 0, 10},
    };
    int *const to[4] = {&red, &green, &blue, &scale};
    for (size_t i = 0; i < sizeof(moves) / sizeof(moves[0]); i++) {
        if (now & moves[i].modes) {
            *to[moves[i].to] |= x[moves[i].bit] << moves[i].at;
        }
    }
    static const uint8_t shifts[6] = {1, 1, 2, 3, 4, 5};
    for (int i = 0; i < 4; i++) {
        *to[i] <<= shifts[mode];
    }
    if (mode != 5) {
        green = red - green;
        blue = red - blue;
    }
    first == 1 ? swap(&red, &green) : first == 2 ? swap(&red, &blue) : (void)0;
    put(p->c[1], red, green, blue, 0x780, 0xfff);
    put(p->c[0], red - scale, green - scale, blue - scale, 0x780, 0xfff);
}

static int withSign(int v, int bits)
{
    v &= (1 << bits) - 1;
    return v & 1 << (bits - 1) ? v - (1 << bits) : v;
}

static void directWide(const int v[6], struct Pair *p) // [mode 11]
{
    const int first = (v[4] & 0x80) >> 7 | (v[5] & 0x80) >> 6;
    if (first == 3) {
        put(p->c[0], v[0] << 4, v[2] << 4, (v[4] & 0x7f) << 5, 0x780, 0xfff);
        put(p->c[1], v[1] << 4, v[3] << 4, (v[5] & 0x7f) << 5, 0x780, 0xfff);
        return;
    }
    const int mode = (v[1] & 0x80) >> 7 | (v[2] & 0x80) >> 6 | (v[3] & 0x80) >> 5, now = 1 << mode;
    static const uint8_t bits[8] = {7, 6, 7, 6, 5, 6, 5, 6};
    int a = v[0] | (v[1] & 0x40) << 2, b0 = v[2] & 0x3f, b1 = v[3] & 0x3f, c = v[1] & 0x3f;
    int d0 = withSign(v[4] & 0x7f, bits[mode]), d1 = withSign(v[5] & 0x7f, bits[mode]);
    const int x[6] = {v[2] >> 6 & 1, v[3] >> 6 & 1, v[4] >> 6 & 1, v[5] >> 6 & 1, v[4] >> 5 & 1, v[5] >> 5 & 1};
    static const struct { uint8_t modes, bit, to, at; } moves[] = {
        {0xa4, 0, 0, 9}, {0x08, 2, 0, 9}, {0x50, 4, 0, 9}, {0x50, 5, 0, 10}, {0xa0, 1, 0, 10}, {0xc0, 2, 0, 11}, {0x04, 1, 3, 6}, {0xe8, 3, 3, 6}, {0x20, 2, 3, 7}, {0x5b, 0, 1, 6}, {0x5b, 1, 2, 6},
        {0x12, 2, 1, 7}, {0x12, 3, 2, 7},
    };
    int *const to[4] = {&a, &b0, &b1, &c};
    for (size_t i = 0; i < sizeof(moves) / sizeof(moves[0]); i++) {
        if (now & moves[i].modes) {
            *to[moves[i].to] |= x[moves[i].bit] << moves[i].at;
        }
    }
    const int by = 1 << ((mode >> 1) ^ 3);
    a *= by, b0 *= by, b1 *= by, c *= by, d0 *= by, d1 *= by;
    put(p->c[1], a, a - b0, a - b1, 0x780, 0xfff);
    put(p->c[0], a - c, a - b0 - c - d0, a - b1 - c - d1, 0x780, 0xfff);
    for (int e = 0; e < 2 && first != 0; e++) {
        swap(&p->c[e][0], &p->c[e][first]);
    }
}

static void pairOf(unsigned mode, const uint8_t *numbers, struct Pair *p) // [C.2.14]
{
    int v[8];
    for (unsigned i = 0; i < 2 * ((mode >> 2) + 1); i++) {
        v[i] = numbers[i];
    }
    int (*c)[4] = p->c;
    p->wide = p->wideAlpha = false;
    switch (mode) {
    case 0:
        put(c[0], v[0], v[0], v[0], 255, 255);
        put(c[1], v[1], v[1], v[1], 255, 255);
        break;
    case 1: {
        const int l = v[0] >> 2 | (v[1] & 0xc0), m = l + (v[1] & 0x3f);
        put(c[0], l, l, l, 255, 255);
        put(c[1], m, m, m, 255, 255);
        break;
    }
    case 2: {
        const bool up = v[1] >= v[0];
        const int l = up ? v[0] << 4 : (v[1] << 4) + 8, m = up ? v[1] << 4 : (v[0] << 4) - 8;
        put(c[0], l, l, l, 0x780, 0xfff);
        put(c[1], m, m, m, 0x780, 0xfff);
        p->wide = p->wideAlpha = true;
        break;
    }
    case 3: {
        const bool fine = (v[0] & 0x80) == 0;
        const int l = fine ? (v[1] & 0xf0) << 4 | (v[0] & 0x7f) << 1 : (v[1] & 0xe0) << 4 | (v[0] & 0x7f) << 2, m = l + (fine ? (v[1] & 0x0f) << 1 : (v[1] & 0x1f) << 2);
        put(c[0], l, l, l, 0x780, 0xfff);
        put(c[1], m, m, m, 0x780, 0xfff);
        p->wide = p->wideAlpha = true;
        break;
    }
    case 4:
        put(c[0], v[0], v[0], v[0], v[2], 255);
        put(c[1], v[1], v[1], v[1], v[3], 255);
        break;
    case 5:
        signedPart(&v[1], &v[0]);
        signedPart(&v[3], &v[2]);
        put(c[0], v[0], v[0], v[0], v[2], 255);
        put(c[1], v[0] + v[1], v[0] + v[1], v[0] + v[1], v[2] + v[3], 255);
        break;
    case 6: case 10:
        put(c[0], v[0] * v[3] >> 8, v[1] * v[3] >> 8, v[2] * v[3] >> 8, mode == 10 ? v[4] : 255, 255);
        put(c[1], v[0], v[1], v[2], mode == 10 ? v[5] : 255, 255);
        break;
    case 7:
        scaledWide(v, p);
        p->wide = p->wideAlpha = true;
        break;
    case 8: case 12: {
        const int a0 = mode == 12 ? v[6] : 255, a1 = mode == 12 ? v[7] : 255;
        if (v[1] + v[3] + v[5] >= v[0] + v[2] + v[4]) {
            put(c[0], v[0], v[2], v[4], a0, 255);
            put(c[1], v[1], v[3], v[5], a1, 255);
        } else {
            putNearBlue(c[0], v[1], v[3], v[5], a1);
            putNearBlue(c[1], v[0], v[2], v[4], a0);
        }
        break;
    }
    case 9: case 13: {
        for (int i = 0; i < (mode == 13 ? 8 : 6); i += 2) {
            signedPart(&v[i + 1], &v[i]);
        }
        const int a0 = mode == 13 ? v[6] : 255, a1 = mode == 13 ? v[6] + v[7] : 255;
        if (v[1] + v[3] + v[5] >= 0) {
            put(c[0], v[0], v[2], v[4], a0, 255);
            put(c[1], v[0] + v[1], v[2] + v[3], v[4] + v[5], a1, 255);
        } else {
            putNearBlue(c[0], v[0] + v[1], v[2] + v[3], v[4] + v[5], a1);
            putNearBlue(c[1], v[0], v[2], v[4], a0);
        }
        break;
    }
    default: // 11, 14, 15
        directWide(v, p);
        p->wide = p->wideAlpha = true;
        if (mode == 14) {
            c[0][3] = v[6];
            c[1][3] = v[7];
            p->wideAlpha = false;
        } else if (mode == 15) {
            const int how = (v[6] >> 7 & 1) | (v[7] >> 6 & 2);
            int a = v[6] & 0x7f, b = v[7] & 0x7f;
            if (how == 3) {
                a <<= 5;
                b <<= 5;
            } else {
                a |= b << (how + 1) & 0x780;
                b = ((b & 0x3f >> how) ^ 0x20 >> how) - (0x20 >> how);
                a <<= 4 - how;
                b = b * (1 << (4 - how)) + a;
            }
            c[0][3] = held(a, 0xfff);
            c[1][3] = held(b, 0xfff);
        }
        break;
    }
}

/// Which part of the block a pixel is in [C.2.21, select_partition]
struct Seeds { uint8_t by[8]; uint8_t plus[4]; };
static struct Seeds seedsOf(uint32_t seed, unsigned parts)
{
    seed += (parts - 1) * 1024;
    uint32_t n = seed;
    n ^= n >> 15; n -= n << 17; n += n << 7; n += n << 4; n ^= n >> 5; n += n << 16; n ^= n >> 7; n ^= n >> 3; n ^= n << 6; n ^= n >> 17;
    const int one = seed & 1 ? (seed & 2 ? 4 : 5) : parts == 3 ? 6 : 5, two = seed & 1 ? (parts == 3 ? 6 : 5) : seed & 2 ? 4 : 5;
    struct Seeds s;
    for (int i = 0; i < 8; i++) {
        const uint8_t part = n >> 4 * i & 15;
        s.by[i] = (uint8_t)(part * part >> (i % 2 == 0 ? one : two));
    }
    static const uint8_t shifts[4] = {14, 10, 6, 2};
    for (int i = 0; i < 4; i++) {
        s.plus[i] = n >> shifts[i] & 63;
    }
    return s;
}

static unsigned partAt(const struct Seeds *s, unsigned x, unsigned y, unsigned parts, bool small)
{
    x <<= small;
    y <<= small;
    unsigned sums[4];
    for (int i = 0; i < 4; i++) {
        sums[i] = i < (int)parts || i < 2 ? (s->by[2 * i] * x + s->by[2 * i + 1] * y + s->plus[i]) & 63 : 0;
    }
    return sums[0] >= sums[1] && sums[0] >= sums[2] && sums[0] >= sums[3] ? 0 : sums[1] >= sums[2] && sums[1] >= sums[3] ? 1 : sums[2] >= sums[3] ? 2 : 3;
}

/// A logarithm of 16 bits as a half
static uint16_t halfOfWide(uint32_t v)
{
    const uint32_t m = v & 0x7ff, t = m < 512 ? 3 * m : m < 1536 ? 4 * m - 512 : 5 * m - 2048, half = (v >> 11) << 10 | t >> 3;
    return (uint16_t)(half >= 0x7c00 ? 0x7bff : half);
}

/// 65536ths as a half, cut off; and all ones are 1
static uint16_t halfOfUnit(uint32_t v)
{
    if (v == 0xffff) {
        return 0x3c00;
    }
    if (v < 4) {
        return 0; // below the least half with 11 bits, for which the M4 has 0
    }
    const int top = 31 - __builtin_clz(v); // 2^(top - 16)
    return (uint16_t)((top - 1) << 10 | ((top >= 10 ? v >> (top - 10) : v << (10 - top)) & 0x3ff));
}

static void one(const uint8_t *from, unsigned across, unsigned down, uint16_t to[][4])
{
    Bits b;
    memcpy(&b, from, sizeof(b));
    const unsigned pixels = across * down, mode = some(b, 0, 11);
    if ((mode & 0x1ff) == 0x1fc) { // one colour for all [void extent]
        const bool wide = mode >> 9 & 1;
        const uint32_t a[4] = {some(b, 12, 13), some(b, 25, 13), some(b, 38, 13), some(b, 51, 13)};
        const bool all = (a[0] & a[1] & a[2] & a[3]) == 0x1fff;
        if (some(b, 10, 2) == 3 && (all || (a[0] < a[1] && a[2] < a[3]))) {
            uint16_t colour[4];
            for (int c = 0; c < 4; c++) {
                const uint16_t v = (uint16_t)(b.high >> 16 * c);
                colour[c] = wide ? v : halfOfUnit(v);
            }
            for (unsigned i = 0; i < pixels; i++) {
                memcpy(to[i], colour, 8);
            }
            return;
        }
        goto wrong;
    }
    // the grid of weights: its size, what numbers they are, one or two for each point [C.2.10]
    unsigned range, wide, high, two = mode >> 10 & 1, better = mode >> 9 & 1;
    const unsigned a = mode >> 5 & 3, h = mode >> 7 & 3;
    if ((mode & 3) != 0) {
        range = (mode & 3) << 1 | (mode >> 4 & 1);
        switch (mode >> 2 & 3) {
        case 0: wide = h + 4; high = a + 2; break;
        case 1: wide = h + 8; high = a + 2; break;
        case 2: wide = a + 2; high = h + 8; break;
        default: wide = h & 2 ? (h & 1) + 2 : a + 2; high = h & 2 ? a + 2 : (h & 1) + 6; break;
        }
    } else {
        range = (mode >> 2 & 3) << 1 | (mode >> 4 & 1);
        switch (h) {
        case 0: wide = 12; high = a + 2; break;
        case 1: wide = a + 2; high = 12; break;
        case 2: wide = a + 6; high = (mode >> 9 & 3) + 6; two = better = 0; break;
        default:
            if (a > 1) {
                goto wrong;
            }
            wide = a == 0 ? 6 : 10;
            high = a == 0 ? 10 : 6;
            break;
        }
    }
    if (range < 2) {
        goto wrong;
    }
    const struct Kind weights = kKinds[range - 2 + 6 * better];
    const unsigned count = wide * high * (two + 1), weightBits = bitsOf(weights, count), parts = some(b, 11, 2) + 1;
    if (count > 64 || weightBits < 24 || weightBits > 96 || wide > across || high > down || (two && parts == 4)) {
        goto wrong;
    }
    // how the colours of each part are written, and how many numbers that takes [C.2.11]
    unsigned modes[4], numbers = 0, first = 17, last = 128 - weightBits;
    if (parts == 1) {
        modes[0] = some(b, 13, 4);
    } else {
        first = 29;
        const uint32_t said = some(b, 23, 6);
        if ((said & 3) == 0) {
            for (unsigned p = 0; p < parts; p++) {
                modes[p] = said >> 2;
            }
        } else {
            const unsigned more = 3 * parts - 4;
            last -= more;
            const uint32_t bits = said >> 2 | some(b, last, more) << 4;
            for (unsigned p = 0; p < parts; p++) {
                modes[p] = ((said & 3) - 1 + (bits >> p & 1)) << 2 | (bits >> (parts + 2 * p) & 3);
            }
        }
    }
    unsigned second = 4;
    if (two) {
        last -= 2;
        second = some(b, last, 2);
    }
    for (unsigned p = 0; p < parts; p++) {
        numbers += 2 * ((modes[p] >> 2) + 1);
    }
    if (numbers > 18 || last < first || last - first < (13 * numbers + 4) / 5) {
        goto wrong;
    }
    int kind = kKindCount - 1;
    while (kind > kLeastForColours && bitsOf(kKinds[kind], numbers) > last - first) {
        kind--;
    }
    uint8_t low[64], digit[64], colours[18];
    numbersIn(b, first, kKinds[kind], numbers, low, digit);
    for (unsigned i = 0; i < numbers; i++) {
        colours[i] = (uint8_t)colourOf(kKinds[kind], low[i], digit[i]);
    }
    struct Pair pairs[4];
    for (unsigned p = 0, at = 0; p < parts; at += 2 * ((modes[p] >> 2) + 1), p++) {
        pairOf(modes[p], colours + at, &pairs[p]);
    }
    // the weights are written from the end on, the other way round
    const Bits back = {turned(b.high), turned(b.low)};
    numbersIn(back, 0, weights, count, low, digit);
    uint8_t grid[2][12 * 12 + 13] = {{0}};
    for (unsigned i = 0; i < count; i++) {
        grid[two ? i & 1 : 0][two ? i >> 1 : i] = (uint8_t)weightOf(weights, low[i], digit[i]);
    }
    const struct Seeds seeds = seedsOf(some(b, 13, 10), parts);
    const unsigned stepX = (1024 + across / 2) / (across - 1), stepY = (1024 + down / 2) / (down - 1);
    for (unsigned y = 0; y < down; y++) {
        const unsigned gy = (stepY * y * (high - 1) + 32) >> 6;
        for (unsigned x = 0; x < across; x++) {
            const unsigned gx = (stepX * x * (wide - 1) + 32) >> 6, fx = gx & 15, fy = gy & 15, at = (gx >> 4) + (gy >> 4) * wide;
            const unsigned w11 = (fx * fy + 8) >> 4, w10 = fy - w11, w01 = fx - w11, w00 = 16 - fx - fy + w11;
            unsigned share[2] = {0, 0};
            for (unsigned k = 0; k <= two; k++) {
                const uint8_t *g = grid[k] + at;
                share[k] = (g[0] * w00 + (w01 != 0 || w11 != 0 ? g[1] * w01 + (w11 != 0 ? g[wide + 1] * w11 : 0) : 0) + (w10 != 0 ? g[wide] * w10 : 0) + 8) >> 4;
            }
            const struct Pair *p = &pairs[parts == 1 ? 0 : partAt(&seeds, x, y, parts, pixels < 31)];
            uint16_t *pixel = to[y * across + x];
            for (unsigned c = 0; c < 4; c++) {
                const bool wideOne = c == 3 ? p->wideAlpha : p->wide;
                const uint32_t w = share[c == second ? 1 : 0], from0 = (uint32_t)p->c[0][c], from1 = (uint32_t)p->c[1][c];
                const uint32_t e0 = wideOne ? from0 << 4 : from0 * 257, e1 = wideOne ? from1 << 4 : from1 * 257, v = (e0 * (64 - w) + e1 * w + 32) >> 6;
                pixel[c] = wideOne ? halfOfWide(v) : halfOfUnit(v);
            }
        }
    }
    return;
wrong: // what is no block has no number in all of its pixels, as an Apple M4 has it (in low range it would be magenta)
    memset(to, 0xff, pixels * sizeof(to[0]));
}

void BroadcomV3D71ASTCRows(const uint8_t *from, size_t fromRow, uint8_t *to, size_t toRow, unsigned across, unsigned down, uint32_t width, uint32_t height)
{
    uint16_t pixels[12 * 12][4];
    for (uint32_t y = 0; y < height; y += down) {
        for (uint32_t x = 0; x < width; x += across) {
            one(from + y / down * fromRow + x / across * 16, across, down, pixels);
            const uint32_t wide = x + across > width ? width - x : across, high = y + down > height ? height - y : down;
            for (uint32_t line = 0; line < high; line++) {
                memcpy(to + (y + line) * toRow + 8 * (size_t)x, pixels[line * across], 8 * (size_t)wide);
            }
        }
    }
}
