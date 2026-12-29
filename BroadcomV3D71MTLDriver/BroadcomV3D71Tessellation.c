// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Tessellation.c
//  BroadcomV3D71MTLDriver
//

#include "BroadcomV3D71Tessellation.h"
#include <arm_neon.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

static const uint32_t kOne = 65536; // places in a patch are whole numbers of 1/65536 until they are written
enum { kMostPieces = 64 };

/// How a side is cut: into the same pieces from both ends towards the middle. Between two whole numbers of pieces a new one opens in each half
struct Side {
    uint32_t pieces;                         // 1..64
    uint32_t split;                          // the piece that is opening, counted from an end; none: 255
    uint32_t part;                           // how far it is open, 0..65535
    uint32_t low, high;                      // the length of a piece at the whole number of pieces below and above
};

/// A pattern's numbers: ring 0 is the patch's border, cut by the factors of the edges; within it everything is cut by the inside's
struct Shape {
    struct Side sides[6];                    // a quad's u = 0, v = 0, u = 1, v = 1, inside u, inside v; a triangle's u = 0, v = 0, w = 0, inside, inside, inside
    uint32_t edges;                          // 4 or 3
    uint32_t border;                         // points of ring 0
    uint32_t across, up;                     // pieces inside, along u and along v
    uint32_t points, triangles;
};

static inline uint32_t smaller(uint32_t a, uint32_t b)
{
    return a < b ? a : b;
}

/// Which bit is the highest one set. `x` is not 0
static inline uint32_t highestBit(uint32_t x)
{
    return 31 - (uint32_t)__builtin_clz(x);
}

static inline uint32_t lengthOfPiece(uint32_t pieces)
{
    return (2 * kOne + pieces) / (2 * pieces);
}

static struct Side sideOf(float factor, uint8_t partition)
{
    const uint32_t fixed = (uint32_t)lrintf(factor * (float)kOne);
    if (partition < 2) {
        const uint32_t pieces = fixed / kOne, length = lengthOfPiece(pieces);
        return (struct Side){.pieces = pieces, .split = 255, .low = length, .high = length};
    }
    // in pairs of pieces, one in each half; an odd number has one more in the middle
    const uint32_t odd = partition == 2, half = (fixed + 1) / 2 + (odd ? kOne / 2 : 0), below = half / kOne, above = (half + kOne - 1) / kOne;
    const uint32_t whole = below - odd; // pairs that are there
    return (struct Side){.pieces = 2 * above - odd,
                         .split = above == below ? 255 : whole != 0 ? 2 * (whole - (1u << highestBit(whole))) + 1 : 0,
                         .part = half % kOne,
                         .low = lengthOfPiece(2 * below - odd),
                         .high = lengthOfPiece(2 * above - odd)};
}

/// Where point `i` of a side is, 0 <= i <= pieces
static inline uint32_t placeOn(const struct Side *side, uint32_t i)
{
    const bool beyond = 2 * i > side->pieces;
    const uint32_t from = beyond ? side->pieces - i : i;
    // at most a half, so that 32 bits hold the products
    const uint32_t at = ((from > side->split ? from - 1 : from) * side->low * (kOne - side->part) + from * side->high * side->part + kOne / 2) / kOne;
    const uint32_t place = 2 * from == side->pieces ? kOne / 2 : at;
    return beyond ? kOne - place : place;
}

/// The factors as they count. false: the patch is not drawn, as an edge's is 0, negative or not a number
static bool factorsThatCount(const struct BroadcomV3D71Patches *patches, float scale, const uint8_t *halves, float factors[6])
{
    const uint8_t partition = patches->partition;
    const uint32_t edges = patches->quads ? 4 : 3, all = patches->quads ? 6 : 4;
    const uint32_t least = partition == 3 ? 2 : 1, largest = smaller(patches->largest > least ? patches->largest : least, kMostPieces);
    const float low = (float)least, high = (float)(partition == 2 ? (largest - 1) | 1 : largest);
    __fp16 read[6];
    memcpy(read, halves, 8); // two sizes known here are two loads, and not a call
    if (patches->quads) {
        memcpy(read + 4, halves + 8, 4);
    }
    memset(factors, 0, 6 * sizeof(factors[0]));
    bool divided = false;
    for (uint32_t i = 0; i < all; i++) {
        float factor = (float)read[i] * scale;
        if (i < edges && !(factor > 0)) {
            return false;
        }
        factor = factor > low ? factor < high ? factor : high : low; // what is not a number, inside, is the least
        if (partition < 2) {
            factor = ceilf(factor);
        } else { // as sideOf() takes it, before it is asked whether it is 1: a scale's product may be above that by less than a place is long
            factor = rintf(factor * (float)kOne) / (float)kOne;
        }
        if (partition == 0 && factor > 1) {
            factor = (float)(2u << highestBit((uint32_t)factor - 1));
        }
        divided = divided || factor > 1;
        factors[i] = factor;
    }
    // One piece inside leaves no ring there: beside anything that is divided it becomes the next number that does
    for (uint32_t i = edges; divided && i < all; i++) {
        if (factors[i] == 1) {
            factors[i] = partition == 2 ? 1 + 1.0f / (float)kOne : 2;
        }
    }
    return true;
}

static void shapeOf(struct Shape *shape, bool quads, uint8_t partition, const float factors[6])
{
    shape->edges = quads ? 4 : 3;
    shape->border = 0;
    for (uint32_t i = 0; i < shape->edges + (quads ? 2 : 1); i++) {
        // sides are often cut alike
        shape->sides[i] = i != 0 && factors[i] == factors[i - 1] ? shape->sides[i - 1] : sideOf(factors[i], partition);
        shape->border += i < shape->edges ? shape->sides[i].pieces : 0;
    }
    if (!quads) {
        shape->sides[4] = shape->sides[5] = shape->sides[3];
    }
    const uint32_t across = shape->across = shape->sides[4].pieces, up = shape->up = shape->sides[5].pieces;
    if (across == 1) {
        shape->points = shape->border;
        shape->triangles = quads ? 2 : 1;
    } else if (quads) {
        shape->points = shape->border + (across - 1) * (up - 1);
        shape->triangles = shape->border + 2 * (across - 2 + up - 2) + 2 * (across - 2) * (up - 2);
    } else {
        // ring r has 3 (across - 2 r) points, or is the one in the middle, and as many sides, on each of which a triangle stands outside and,
        // if there is a ring further in, one inside
        shape->points = shape->border;
        shape->triangles = shape->border;
        for (uint32_t side = across; side > 1;) {
            side -= 2;
            shape->points += side != 0 ? 3 * side : 1;
            shape->triangles += side == 1 ? 3 + 1 : 6 * side;
        }
    }
}

// MARK: - Writing a pattern

static inline uint16_t *putTriangle(uint16_t *to, bool turned, uint32_t a, uint32_t b, uint32_t c)
{
    to[0] = (uint16_t)a;
    to[1] = (uint16_t)(turned ? c : b);
    to[2] = (uint16_t)(turned ? b : c);
    return to + 3;
}

/// `count` times two triangles, each time with all numbers greater by one: what most of a pattern is made of. Eight triangles at a time, in the order of
/// the memory, which may be the GPU's: single numbers would each be a write of their own there
static uint16_t *repeat(uint16_t *to, const uint16_t two[6], uint32_t count)
{
    uint16_t eight[24];
    for (uint32_t i = 0; i < 24; i++) {
        eight[i] = (uint16_t)(two[i % 6] + i / 6);
    }
    uint16x8_t a = vld1q_u16(eight), b = vld1q_u16(eight + 8), c = vld1q_u16(eight + 16);
    const uint16x8_t four = vdupq_n_u16(4);
    for (; count >= 4; count -= 4, to += 24) {
        vst1q_u16(to, a);
        vst1q_u16(to + 8, b);
        vst1q_u16(to + 16, c);
        a = vaddq_u16(a, four);
        b = vaddq_u16(b, four);
        c = vaddq_u16(c, four);
    }
    vst1q_u16(eight, a);
    vst1q_u16(eight + 8, b);
    vst1q_u16(eight + 16, c);
    for (uint32_t i = 0; i < 6 * count; i++) {
        to[i] = eight[i];
    }
    return to + 6 * count;
}

static inline float *putPoint(float *to, uint32_t u, uint32_t v)
{
    to[0] = (float)u * (1.0f / (float)kOne);
    to[1] = (float)v * (1.0f / (float)kOne);
    return to + 2;
}

/// The points of ring 0, against the clock with v upwards: down along u = 0, along v = 0, and back
static float *writeBorder(const struct Shape *shape, float *to)
{
    for (uint32_t k = 0; k < shape->edges; k++) {
        const struct Side *side = &shape->sides[k];
        for (uint32_t i = 0; i < side->pieces; i++) {
            const uint32_t at = placeOn(side, i), rest = kOne - at;
            to = k == 0 ? putPoint(to, 0, rest) : k == 1 ? putPoint(to, at, 0) : k == 3 ? putPoint(to, rest, kOne) : putPoint(to, shape->edges == 4 ? kOne : rest, at);
        }
    }
    return to;
}

/// The pieces of half a side open one after the other between those that are there, in 32nds at 0, 16, 8, 24, 4, 12, 20, 28, 2 and so on. With `count` of them open:
/// where the i-th begins
static uint32_t opensAt(uint32_t count, uint32_t i)
{
    const uint32_t length = 32u >> highestBit(count), halved = count - (1u << highestBit(count));
    return i < 2 * halved ? i * (length / 2) : (i - halved) * length;
}

/// and how many begin before the place `at`
static uint32_t openBefore(uint32_t count, uint32_t at)
{
    const uint32_t length = 32u >> highestBit(count), halved = count - (1u << highestBit(count));
    return (at + length - 1) / length + smaller(halved, (at + length / 2 - 1) / length);
}

/// How many of a side's `inner` pieces of ring 1 come before piece `i` of its `outer` ones of the border, on the way along both
static uint32_t innerBefore(uint32_t outer, uint32_t inner, uint32_t i)
{
    if (2 * i + 1 == outer) {
        return (inner + 1) / 2;
    }
    const bool beyond = 2 * i + 1 > outer; // the second half is the first in a mirror
    // ring 1 lacks the inside's outermost piece in each half
    const uint32_t before = openBefore((inner + 2) / 2, opensAt(outer / 2, beyond ? outer - 1 - i : i) + 1) - 1;
    return beyond ? inner - before : before;
}

/// The triangles between the border and ring 1, whose points follow those of the border
static uint16_t *writeBand(const struct Shape *shape, bool turned, uint16_t *to)
{
    const uint32_t border = shape->border, wide = shape->across - 1, high = shape->up - 1; // points of a quad's rows, and rows
    uint16_t ring[4 * (kMostPieces - 2) + 1];                                              // ring 1 once around, back to its first point
    uint32_t around = 0;
    if (shape->edges == 4) {
        for (uint32_t y = high; --y > 0;) {
            ring[around++] = (uint16_t)(border + y * wide);
        }
        for (uint32_t x = 0; x + 1 < wide; x++) {
            ring[around++] = (uint16_t)(border + x);
        }
        for (uint32_t y = 0; y + 1 < high; y++) {
            ring[around++] = (uint16_t)(border + y * wide + wide - 1);
        }
        for (uint32_t x = wide; --x > 0;) {
            ring[around++] = (uint16_t)(border + (high - 1) * wide + x);
        }
        ring[around] = (uint16_t)(border + (high - 1) * wide);
    } else {
        for (; around < 3 * (wide - 1); around++) {
            ring[around] = (uint16_t)(border + around);
        }
        ring[around] = (uint16_t)border;
    }
    const uint16_t *within = ring;
    uint32_t first = 0; // the side's first point
    for (uint32_t k = 0; k < shape->edges; k++) {
        const uint32_t outer = shape->sides[k].pieces, inner = (k & 1 ? shape->across : shape->up) - 2;
        uint32_t j = 0;
        for (uint32_t i = 0; i < outer; i++) {
            for (const uint32_t before = innerBefore(outer, inner, i); j < before; j++) {
                to = putTriangle(to, turned, within[j], within[j + 1], first + i);
            }
            to = putTriangle(to, turned, first + i, within[j], first + i + 1 == border ? 0 : first + i + 1);
        }
        first += outer;
        for (; j < inner; j++) {
            to = putTriangle(to, turned, within[j], within[j + 1], first == border ? 0 : first);
        }
        within += inner;
    }
    return to;
}

/// The inside of a quad: rows of points from v = 0 upwards, and the cells between them
static void writeCells(const struct Shape *shape, bool turned, float *points, uint16_t *indices)
{
    const uint32_t across = shape->across, up = shape->up, wide = across - 1;
    float columns[kMostPieces];
    for (uint32_t x = 0; x < wide; x++) {
        columns[x] = (float)placeOn(&shape->sides[4], x + 1) * (1.0f / (float)kOne);
    }
    for (uint32_t y = 1; y < up; y++) {
        const float row = (float)placeOn(&shape->sides[5], y) * (1.0f / (float)kOne);
        for (uint32_t x = 0; x < wide; x++) {
            points[2 * x] = columns[x];
            points[2 * x + 1] = row;
        }
        points += 2 * wide;
    }
    // A cell's diagonal and first corner depend on the quarter of the patch that it is in. In an odd number of columns or rows the middle one
    // belongs to the left, or to the lower, up to the middle of the other direction, and from there on to the other side
    for (uint32_t y = 0; y + 2 < up; y++) {
        const uint32_t middle = 2 * y + 3, cells = across - 2, left = cells / 2 + (cells % 2 != 0 && middle <= up);
        const uint32_t a = shape->border + y * wide, b = a + 1, c = a + wide, d = c + 1; // of the row's first cell: below left and right, above left and right
        uint16_t two[6];
        if (middle >= up) {
            putTriangle(putTriangle(two, turned, b, c, d), turned, a, c, b);
        } else {
            putTriangle(putTriangle(two, turned, d, a, c), turned, b, a, d);
        }
        indices = repeat(indices, two, left);
        if (middle > up) {
            putTriangle(putTriangle(two, turned, a, d, b), turned, c, d, a);
        } else {
            putTriangle(putTriangle(two, turned, c, b, a), turned, d, b, c);
        }
        for (uint32_t i = 0; i < 6; i++) {
            two[i] = (uint16_t)(two[i] + left);
        }
        indices = repeat(indices, two, cells - left);
    }
}

/// The inside of a triangle: ring after ring of points, and the bands between them
static void writeRings(const struct Shape *shape, bool turned, float *points, uint16_t *indices)
{
    const uint32_t pieces = shape->across;
    uint32_t along[kMostPieces + 1], first = shape->border;
    for (uint32_t i = 0; i <= pieces; i++) {
        along[i] = placeOn(&shape->sides[3], i);
    }
    for (uint32_t r = 1; 2 * r < pieces; r++) {
        // a ring's side stands two thirds as far from the border as a piece is long. Side 0 is told by its v, the others by their u, and
        // the third number of each follows from the two: so the roundings fall as on an Apple M4 Max
        const uint32_t side = pieces - 2 * r, off = (along[r] * 43690 + kOne / 2) / kOne, less = (off + 1) / 2, next = first + 3 * side;
        for (uint32_t i = r; i < r + side; i++) {
            points = putPoint(points, off, kOne - along[i] - less);
        }
        for (uint32_t i = r; i < r + side; i++) {
            points = putPoint(points, along[i] - less, off);
        }
        for (uint32_t i = r; i < r + side; i++) {
            const uint32_t u = kOne - along[i] - less;
            points = putPoint(points, u, kOne - off - u);
        }
        if (side == 1) {
            // the last triangle, in the middle
            putTriangle(indices, turned, r > 1 ? first + 2 : first + 1, r > 1 ? first + 1 : first, r > 1 ? first : first + 2);
            return;
        }
        const uint32_t inner = side - 2, half = side / 2, toMiddle = half + side % 2;
        for (uint32_t k = 0; k < 3; k++) {
            // pieces of the two rings take turns, beginning with the outer one's; from the middle on in a mirror
            uint32_t p = first + k * side, q = next + k * inner;
            uint16_t two[6];
            putTriangle(putTriangle(two, turned, p + 1, p, q), turned, q + 1, p + 1, q);
            indices = repeat(indices, two, toMiddle - 1);
            p += toMiddle - 1;
            q += toMiddle - 1;
            if (k == 2 && side == 3) { // the inner ring's only piece of this side has already come back to its first point
                indices[-3] = (uint16_t)next;
                q = next;
            }
            indices = putTriangle(indices, turned, p + 1, p, q);
            p++;
            putTriangle(putTriangle(two, turned, q, p + 1, p), turned, q + 1, p + 1, q);
            indices = repeat(indices, two, half - 1);
            p += half - 1;
            q += half - 1;
            if (k == 2) { // back at the first points of both rings
                if (half > 1) {
                    indices[-3] = (uint16_t)next;
                }
                indices = putTriangle(indices, turned, next, first, p);
            } else {
                indices = putTriangle(indices, turned, q, p + 1, p);
            }
        }
        first = next;
    }
    putPoint(points, 21845, 21845); // an even number of pieces: a point in the middle
}

void BroadcomV3D71WritePatterns(const struct BroadcomV3D71Divided *divided, void *points, void *indices)
{
    const bool turned = divided->counterclockwise;
    for (uint32_t i = 0; i < divided->patternCount; i++) {
        const struct BroadcomV3D71Pattern *pattern = &divided->patterns[i];
        struct Shape shape;
        shapeOf(&shape, divided->quads, divided->partition, pattern->factors);
        float *inside = writeBorder(&shape, (float *)points + 2 * (size_t)pattern->firstPoint);
        uint16_t *to = (uint16_t *)indices + pattern->firstIndex;
        if (shape.across == 1) {
            to = putTriangle(to, turned, 1, 0, 2);
            if (divided->quads) {
                putTriangle(to, turned, 0, 3, 2);
            }
            continue;
        }
        to = writeBand(&shape, turned, to);
        if (divided->quads) {
            writeCells(&shape, turned, inside, to);
        } else {
            writeRings(&shape, turned, inside, to);
        }
    }
}

// MARK: - From factors to runs

/// What is needed only while a draw is divided
struct Work {
    const struct BroadcomV3D71Patches *patches;
    struct BroadcomV3D71Divided *divided;
    float scale;
    uint64_t bytes, mostBytes;
    uint32_t patternRoom, recordRoom, runRoom;
    uint32_t *table, tableSize;              // patterns by their factors: their numbers plus one, 0 for none; the size is a power of two
    uint32_t last;                           // the pattern found last
    enum BroadcomV3D71Division failed;
};

/// Room for `needed` elements of `size` bytes in an array that has it for `*room`. false: no memory, and the array is as it was
static bool makeRoom(void **array, uint32_t *room, uint32_t needed, size_t size)
{
    if (needed <= *room) {
        return true;
    }
    // no array has more than kBroadcomV3D71MostRecords elements, so twice as many are still a number of 32 bits
    const uint32_t more = needed > 2 * *room ? needed > 16 ? needed : 16 : 2 * *room;
    void *moved = realloc(*array, more * size);
    if (moved == NULL) {
        return false;
    }
    *array = moved;
    *room = more;
    return true;
}

static uint32_t placeInTable(const float factors[6], uint32_t tableSize)
{
    uint64_t words[3], hash = 0;
    memcpy(words, factors, sizeof(words));
    for (int i = 0; i < 3; i++) {
        hash = (hash ^ words[i]) * 0x9e3779b97f4a7c15ull;
        hash ^= hash >> 32;
    }
    return (uint32_t)hash & (tableSize - 1);
}

static bool makeTable(struct Work *work, uint32_t size)
{
    uint32_t *table = calloc(size, sizeof(*table));
    if (table == NULL) {
        return false;
    }
    for (uint32_t i = 0; i < work->divided->patternCount; i++) {
        uint32_t at = placeInTable(work->divided->patterns[i].factors, size);
        while (table[at] != 0) {
            at = (at + 1) & (size - 1);
        }
        table[at] = i + 1;
    }
    free(work->table);
    work->table = table;
    work->tableSize = size;
    return true;
}

/// The number of the pattern with these factors, which is made if there is none. false: `failed` says why not
static bool findPattern(struct Work *work, const float factors[6], uint32_t *number)
{
    struct BroadcomV3D71Divided *divided = work->divided;
    const size_t bytes = sizeof(divided->patterns[0].factors);
    if (divided->patternCount != 0 && memcmp(divided->patterns[work->last].factors, factors, bytes) == 0) {
        *number = work->last;
        return true;
    }
    if (4 * (uint64_t)(divided->patternCount + 1) > 3 * (uint64_t)work->tableSize && !makeTable(work, work->tableSize != 0 ? 2 * work->tableSize : 64)) {
        work->failed = kBroadcomV3D71NoMemoryToDivide;
        return false;
    }
    uint32_t at = placeInTable(factors, work->tableSize);
    for (; work->table[at] != 0; at = (at + 1) & (work->tableSize - 1)) {
        if (memcmp(divided->patterns[work->table[at] - 1].factors, factors, bytes) == 0) {
            *number = work->last = work->table[at] - 1;
            return true;
        }
    }
    struct Shape shape;
    shapeOf(&shape, divided->quads, divided->partition, factors);
    const uint64_t points = (uint64_t)divided->pointCount + shape.points, indices = (uint64_t)divided->indexCount + 3 * shape.triangles;
    work->bytes += (uint64_t)shape.points * kBroadcomV3D71PointBytes + 3 * (uint64_t)shape.triangles * kBroadcomV3D71IndexBytes;
    if (points > kBroadcomV3D71MostRecords) { // (the bytes are looked at in addRecords(), which follows for every pattern)
        work->failed = kBroadcomV3D71TooManyBytes;
        return false;
    }
    if (!makeRoom((void **)&divided->patterns, &work->patternRoom, divided->patternCount + 1, sizeof(divided->patterns[0]))) {
        work->failed = kBroadcomV3D71NoMemoryToDivide;
        return false;
    }
    struct BroadcomV3D71Pattern *pattern = &divided->patterns[divided->patternCount];
    *pattern = (struct BroadcomV3D71Pattern){.firstPoint = divided->pointCount, .firstIndex = divided->indexCount,
                                             .points = (uint16_t)shape.points, .triangles = (uint16_t)shape.triangles};
    memcpy(pattern->factors, factors, bytes);
    divided->pointCount = (uint32_t)points;
    divided->indexCount = (uint32_t)indices;
    *number = work->last = divided->patternCount++;
    work->table[at] = divided->patternCount;
    return true;
}

/// `count` more records behind the others, which are to be written there, all of one pattern: in the last run if it has the same. NULL: `failed` says why not
static struct BroadcomV3D71PatchRecord *addRecords(struct Work *work, uint32_t pattern, uint32_t count)
{
    struct BroadcomV3D71Divided *divided = work->divided;
    const bool joins = divided->runCount != 0 && divided->runs[divided->runCount - 1].pattern == pattern;
    const uint64_t records = (uint64_t)divided->recordCount + count;
    work->bytes += (uint64_t)count * sizeof(struct BroadcomV3D71PatchRecord) + (joins ? 0 : kBroadcomV3D71RunBytes);
    if (records > kBroadcomV3D71MostRecords || work->bytes > work->mostBytes) {
        work->failed = records > kBroadcomV3D71MostRecords ? kBroadcomV3D71TooManyPatches : kBroadcomV3D71TooManyBytes;
        return NULL;
    }
    if (!makeRoom((void **)&divided->records, &work->recordRoom, (uint32_t)records, sizeof(divided->records[0]))
        || !makeRoom((void **)&divided->runs, &work->runRoom, divided->runCount + 1, sizeof(divided->runs[0]))) {
        work->failed = kBroadcomV3D71NoMemoryToDivide;
        return NULL;
    }
    if (!joins) {
        divided->runs[divided->runCount++] = (struct BroadcomV3D71PatchRun){.pattern = pattern, .firstRecord = divided->recordCount};
    }
    divided->runs[divided->runCount - 1].count += count;
    struct BroadcomV3D71PatchRecord *added = divided->records + divided->recordCount;
    divided->recordCount = (uint32_t)records;
    return added;
}

/// Records for `count` patches of an instance from patch `first` on, all with these factors
static bool addPatches(struct Work *work, const uint8_t *factors, uint32_t first, uint32_t count, uint32_t step)
{
    const struct BroadcomV3D71Patches *patches = work->patches;
    float counting[6];
    uint32_t pattern;
    if (!factorsThatCount(patches, work->scale, factors, counting)) {
        return true;
    }
    if (!findPattern(work, counting, &pattern)) {
        return false;
    }
    struct BroadcomV3D71PatchRecord *to = addRecords(work, pattern, count);
    if (to == NULL) {
        return false;
    }
    const uint32_t instance = patches->baseInstance + step;
    if (patches->patchIndices == NULL) {
        for (uint32_t i = 0; i < count; i++) {
            to[i] = (struct BroadcomV3D71PatchRecord){first + i, first + i, instance, step};
        }
        return true;
    }
    uint32_t numbers[256]; // in blocks, as the factors
    for (uint32_t done = 0, some; done < count; done += some) {
        some = smaller(count - done, sizeof(numbers) / sizeof(numbers[0]));
        memcpy(numbers, (const uint8_t *)patches->patchIndices + sizeof(numbers[0]) * ((size_t)first + done), some * sizeof(numbers[0]));
        for (uint32_t i = 0; i < some; i++) {
            to[done + i] = (struct BroadcomV3D71PatchRecord){numbers[i], first + done + i, instance, step};
        }
    }
    return true;
}

static inline bool alike(const uint8_t *a, const uint8_t *b, bool quads)
{
    return memcmp(a, b, 8) == 0 && (!quads || memcmp(a + 8, b + 8, 4) == 0);
}

/// The patches of the instance `step`, whose factors begin at `from`
static bool divideInstance(struct Work *work, const uint8_t *from, uint32_t step)
{
    const struct BroadcomV3D71Patches *patches = work->patches;
    const uint32_t each = patches->quads ? 12 : 8;
    // The GPU's memory is slow to read, more so in small pieces, and the program may write it meanwhile: a block is copied, and what
    // is compared and what is written down are both the copy
    uint8_t block[256 * 12];
    if ((patches->step & 1) == 0) {
        memcpy(block, from, each);
        return addPatches(work, block, patches->firstPatch, patches->patchCount, step);
    }
    from += (size_t)patches->firstPatch * each;
    for (uint32_t done = 0, some; done < patches->patchCount; done += some) {
        some = smaller(patches->patchCount - done, sizeof(block) / 12);
        memcpy(block, from + (size_t)done * each, some * each);
        for (uint32_t i = 0, next; i < some; i = next) {
            for (next = i + 1; next < some && alike(block + i * each, block + next * each, patches->quads); next++) {
            }
            if (!addPatches(work, block + i * each, patches->firstPatch + done + i, next - i, step)) {
                return false;
            }
        }
    }
    return true;
}

/// All instances after the first, with the same factors as that one
static bool repeatInstance(struct Work *work)
{
    struct BroadcomV3D71Divided *divided = work->divided;
    const uint32_t records = divided->recordCount, runs = divided->runCount;
    for (uint32_t step = 1; records != 0 && step < work->patches->instances; step++) {
        for (uint32_t i = 0; i < runs; i++) {
            const struct BroadcomV3D71PatchRun run = divided->runs[i];
            // not by the run's own count: the last one may have been joined by the next instance's first
            const uint32_t count = (i + 1 < runs ? divided->runs[i + 1].firstRecord : records) - run.firstRecord;
            struct BroadcomV3D71PatchRecord *to = addRecords(work, run.pattern, count);
            if (to == NULL) {
                return false;
            }
            const struct BroadcomV3D71PatchRecord *from = divided->records + run.firstRecord;
            for (uint32_t k = 0; k < count; k++) {
                to[k] = (struct BroadcomV3D71PatchRecord){from[k].patch, from[k].primitive, work->patches->baseInstance + step, step};
            }
        }
    }
    return true;
}

enum BroadcomV3D71Division BroadcomV3D71DividePatches(const struct BroadcomV3D71Patches *patches, struct BroadcomV3D71Divided *divided)
{
    *divided = (struct BroadcomV3D71Divided){.quads = patches->quads, .counterclockwise = patches->counterclockwise, .partition = patches->partition};
    if (patches->patchCount == 0 || patches->instances == 0) {
        return kBroadcomV3D71Divided;
    }
    const bool byPatch = (patches->step & 1) != 0, byInstance = patches->step >= 2 && patches->instanceStride != 0;
    // Where the last factors end, before anything is read. A size that 64 bits do not hold is beyond every buffer too
    const uint64_t patchesEnd = (uint64_t)patches->firstPatch + patches->patchCount;
    uint64_t end = 0;
    if (patches->factors == NULL
        || (byInstance && __builtin_mul_overflow((uint64_t)patches->baseInstance + patches->instances - 1, patches->instanceStride, &end))
        || __builtin_add_overflow(end, (byPatch ? patchesEnd : 1) * (patches->quads ? 12 : 8), &end) || end > patches->factorBytes) {
        return kBroadcomV3D71LacksFactors;
    }
    if (patches->patchIndices != NULL && patchesEnd * sizeof(uint32_t) > patches->patchIndexBytes) {
        return kBroadcomV3D71LacksPatchIndices;
    }
    // Patches that are not drawn leave no record, and so the limit for records would not end this
    if ((byPatch ? patches->patchCount : 1) * (byInstance ? (uint64_t)patches->instances : 1) > kBroadcomV3D71MostRecords) {
        return kBroadcomV3D71TooManyPatches;
    }
    struct Work work = {.patches = patches, .divided = divided, .mostBytes = patches->mostBytes,
                        .scale = (float)(__fp16)patches->scale}; // Apple's GPU takes it as a half, too
    const uint8_t *factors = patches->factors;
    bool done = true;
    if (byInstance) {
        for (uint32_t step = 0; done && step < patches->instances; step++) {
            done = divideInstance(&work, factors + ((size_t)patches->baseInstance + step) * patches->instanceStride, step);
        }
    } else {
        done = divideInstance(&work, factors, 0) && repeatInstance(&work);
    }
    free(work.table);
    if (!done) {
        BroadcomV3D71FreeDivided(divided);
        return work.failed;
    }
    return kBroadcomV3D71Divided;
}

void BroadcomV3D71FreeDivided(struct BroadcomV3D71Divided *divided)
{
    free(divided->patterns);
    free(divided->records);
    free(divided->runs);
    *divided = (struct BroadcomV3D71Divided){0};
}
