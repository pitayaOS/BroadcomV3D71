// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Regions.c
//  BroadcomV3D71MTLDriver
//

#include "BroadcomV3D71Regions.h"

#include <math.h>
#include <string.h>

/// All that a number may be for the pixels of a triangle. `known` false: anything
struct Between {
    double low, high;
    bool known;
};

static const struct Between kAnything = {0, 0, false};

static struct Between between(double low, double high)
{
    // (beyond these no float says a pixel's place any more; and what is no number ends here)
    return low >= -0x1p40 && high <= 0x1p40 && low <= high ? (struct Between){low, high, true} : kAnything;
}

/// The same with what is lost where such numbers are rounded: `share` of the greatest that had a part in them
static struct Between around(double low, double high, double most, double share)
{
    const double by = fmax(most, fmax(fabs(low), fabs(high))) * share;
    return between(low - by, high + by);
}

static double sizeOf(struct Between a)
{
    return fmax(fabs(a.low), fabs(a.high));
}

#pragma mark The program's steps

/// Reads `bytes` of a fragment buffer
static bool word(const struct BroadcomV3D71Looking *looking, const struct v3dc_step *step, uint32_t bytes, BroadcomV3D71Look look, void *who, void *to)
{
    const uint32_t address = step->buffer < V3DC_PLACES ? looking->buffers[step->buffer].address : 0, length = step->buffer < V3DC_PLACES ? looking->buffers[step->buffer].length : 0;
    const uint8_t *from = step->value + (uint64_t)bytes <= length && address + (uint64_t)length <= UINT32_MAX ? look(who, address + step->value, bytes) : NULL;
    if (from == NULL) {
        return false;
    }
    memcpy(to, from, bytes);
    return true;
}

enum { kPixel = 2 }; // across, down
enum { kFloatDigits = 22, kHalfDigits = 10 }; // a step of the GPU's may be wrong in the last of 24 and 11 digits; one more is left out here

/// Goes one step. `pixel`: where the pixels are; `handed`: the numbers from the vertices
static struct Between go(const struct v3dc_step *step, const struct Between *steps, const struct Between *handed, const struct Between pixel[kPixel])
{
    if (step->kind == V3DC_STEP_HANDED) {
        return step->a < kBroadcomV3D71MostHanded ? handed[step->a] : kAnything;
    }
    if (step->kind == V3DC_STEP_PIXEL) {
        return pixel[step->a % kPixel];
    }
    if (step->kind < V3DC_STEP_MORE) {
        return kAnything; // a word that cannot be read
    }
    const struct Between a = steps[step->a], b = steps[step->b];
    const double share = ldexp(1, -kFloatDigits), most = fmax(sizeOf(a), sizeOf(b));
    const bool both = step->kind <= V3DC_STEP_EITHER;
    if (!a.known || (both && !b.known)) {
        return kAnything;
    }
    switch (step->kind) {
    case V3DC_STEP_MORE: return around(a.low + b.low, a.high + b.high, most, share);
    case V3DC_STEP_LESS: return around(a.low - b.high, a.high - b.low, most, share);
    case V3DC_STEP_TIMES: {
        const double p[4] = {a.low * b.low, a.low * b.high, a.high * b.low, a.high * b.high};
        return around(fmin(fmin(p[0], p[1]), fmin(p[2], p[3])), fmax(fmax(p[0], p[1]), fmax(p[2], p[3])), 0, share);
    }
    case V3DC_STEP_OVER: {
        if (b.low <= 0x1p-60 && b.high >= -0x1p-60) {
            return kAnything;
        }
        const double p[4] = {a.low / b.low, a.low / b.high, a.high / b.low, a.high / b.high};
        // (made of a reciprocal, which the GPU has a little less exact)
        return around(fmin(fmin(p[0], p[1]), fmin(p[2], p[3])), fmax(fmax(p[0], p[1]), fmax(p[2], p[3])), 0, 4 * share);
    }
    case V3DC_STEP_LEAST: return between(fmin(a.low, b.low), fmin(a.high, b.high));
    case V3DC_STEP_GREATEST: return between(fmax(a.low, b.low), fmax(a.high, b.high));
    case V3DC_STEP_EITHER: return between(fmin(a.low, b.low), fmax(a.high, b.high));
    case V3DC_STEP_SIZE: return between(a.low <= 0 && a.high >= 0 ? 0 : fmin(fabs(a.low), fabs(a.high)), sizeOf(a));
    case V3DC_STEP_FLOOR: return between(floor(a.low), floor(a.high));
    case V3DC_STEP_CUT: return between(trunc(a.low), trunc(a.high));
    case V3DC_STEP_HALF: return sizeOf(a) < 65000 ? around(a.low - 0x1p-24, a.high + 0x1p-24, 0, ldexp(1, -kHalfDigits)) : kAnything;
    case V3DC_STEP_WHOLE: {
        // (it is a whole number: what the steps before were rounded by is no part of it)
        const double low = ceil(a.low), high = floor(a.high);
        return low >= -0x1p31 && high < 0x1p31 ? between(low, high) : kAnything;
    }
    case V3DC_STEP_UNSIGNED: return a.high < 0x1p31 && ceil(a.low) >= 0 ? between(fmax(a.low, 0), fmax(a.high, 0)) : kAnything;
    default: return kAnything;
    }
}

#pragma mark A triangle

struct Point {
    double x, y; // in pixels
};

/// What is left of a polygon on one side of a line that goes along an axis: `sign` * (x or y) >= `sign` * `at`
static uint32_t cut(const struct Point *from, uint32_t count, bool down, double at, double sign, struct Point *to)
{
    uint32_t left = 0;
    for (uint32_t i = 0; i < count; i++) {
        const struct Point a = from[i], b = from[(i + 1) % count];
        const double da = sign * ((down ? a.y : a.x) - at), db = sign * ((down ? b.y : b.x) - at);
        if (da >= 0) {
            to[left++] = a;
        }
        if ((da >= 0) != (db >= 0)) {
            const double f = da / (da - db);
            to[left++] = down ? (struct Point){a.x + f * (b.x - a.x), at} : (struct Point){at, a.y + f * (b.y - a.y)};
        }
    }
    return left;
}

enum { kMostPoints = 3 + 4 }; // a side of the window adds one at most

/// Between what each number of the vertices is for the pixels of one triangle, and where these pixels are. 0: it has none; 1: it has; -1: that is not known
static int overTriangle(const struct BroadcomV3D71Reach *draw, const struct BroadcomV3D71Looking *looking, const struct BroadcomV3D71Vertex *const t[3], uint64_t wanted, struct Between *handed, struct Between pixel[kPixel])
{
    // Pixels that run: those in the window whose middle, or one of whose samples, is within the triangle, and the others of their squares of four. So all that a pixel's middle or a sample can be is a
    // little more than a pixel from the triangle's part in the window, or two with four samples
    const double beside = draw->samples4 ? 2 + 1.0 / 16 : 1 + 1.0 / 16;
    const double middle[2] = {(double)draw->port[0] + draw->port[2] / 2, (double)draw->port[1] + draw->port[3] / 2};
    struct Point at[3], part[2][kMostPoints];
    for (int i = 0; i < 3; i++) {
        at[i] = (struct Point){middle[0] + t[i]->across / 64.0, middle[1] + t[i]->down / 64.0};
        part[0][i] = at[i];
    }
    uint32_t count = cut(part[0], 3, false, draw->left - 1.0 / 16, 1, part[1]);
    count = cut(part[1], count, false, draw->right + 1.0 / 16, -1, part[0]);
    count = cut(part[0], count, true, draw->top - 1.0 / 16, 1, part[1]);
    count = cut(part[1], count, true, draw->bottom + 1.0 / 16, -1, part[0]);
    if (count == 0) {
        return 0;
    }
    double least[2] = {INFINITY, INFINITY}, greatest[2] = {-INFINITY, -INFINITY};
    for (uint32_t i = 0; i < count; i++) {
        least[0] = fmin(least[0], part[0][i].x - beside);
        least[1] = fmin(least[1], part[0][i].y - beside);
        greatest[0] = fmax(greatest[0], part[0][i].x + beside);
        greatest[1] = fmax(greatest[1], part[0][i].y + beside);
    }
    // (a square of four begins at an even pixel; a place in a pixel is not on its edge)
    pixel[0] = between(fmax(least[0], (draw->left & ~1) + 1.0 / 16), fmin(greatest[0], ((draw->right + 1) & ~1) - 1.0 / 16));
    pixel[1] = between(fmax(least[1], (draw->top & ~1) + 1.0 / 16), fmin(greatest[1], ((draw->bottom + 1) & ~1) - 1.0 / 16));
    if (!pixel[0].known || !pixel[1].known) {
        return 0;
    }
    // How much each corner counts at a place, as a sum of x, y and 1
    double share[3][3];
    const double area = (at[1].x - at[0].x) * (at[2].y - at[0].y) - (at[1].y - at[0].y) * (at[2].x - at[0].x);
    const bool flat = area == 0; // (it has no pixels; but where the GPU cuts something off it, the rest may have, between its corners' numbers)
    for (int i = 0; i < 3 && !flat; i++) {
        const struct Point p = at[(i + 1) % 3], q = at[(i + 2) % 3];
        share[i][0] = (p.y - q.y) / area;
        share[i][1] = (q.x - p.x) / area;
        share[i][2] = (p.x * q.y - q.x * p.y) / area;
    }
    const double far[2] = {fmax(fabs(least[0]), fabs(greatest[0])), fmax(fabs(least[1]), fabs(greatest[1]))};
    for (uint32_t k = 0; k < kBroadcomV3D71MostHanded; k++) {
        if ((wanted >> k & 1) == 0) {
            continue;
        }
        if ((t[0]->is & t[1]->is & t[2]->is & 1u << k) == 0) {
            handed[k] = kAnything;
            continue;
        }
        const double v[3] = {t[0]->handed[k], t[1]->handed[k], t[2]->handed[k]};
        const double most = fmax(fabs(v[0]), fmax(fabs(v[1]), fabs(v[2])));
        double low = fmin(v[0], fmin(v[1], v[2])), high = fmax(v[0], fmax(v[1], v[2]));
        if (flat || (looking->flat[k / 24] >> k % 24 & 1) != 0 || low == high) {
            handed[k] = around(low, high, most, 0x1p-20);
            continue;
        }
        // Over the pixels, as the GPU has it: the sum of a number over w, divided by the sum of 1 over w. Between places where the second is above 0 that is greatest, and least, at a corner of
        // what they are in: here the triangle's part, with a square around each of its corners
        const bool straight = (looking->noPerspective[k / 24] >> k % 24 & 1) != 0;
        const double w[3] = {straight ? 1 : t[0]->over, straight ? 1 : t[1]->over, straight ? 1 : t[2]->over};
        double top[3] = {0, 0, 0}, under[3] = {0, 0, 0}, parts = most;
        for (int i = 0; i < 3; i++) {
            for (int c = 0; c < 3; c++) {
                top[c] += share[i][c] * w[i] * v[i];
                under[c] += share[i][c] * w[i];
            }
        }
        low = INFINITY;
        high = -INFINITY;
        const double leastW = fmin(w[0], fmin(w[1], w[2]));
        for (uint32_t i = 0; i < count; i++) {
            for (int corner = 0; corner < 4; corner++) {
                const double x = part[0][i].x + ((corner & 1) != 0 ? beside : -beside), y = part[0][i].y + ((corner & 2) != 0 ? beside : -beside);
                const double below = under[0] * x + under[1] * y + under[2];
                if (!(below > leastW / 1024)) {
                    return -1; // beside the triangle, seen from its side, comes what is behind the eye
                }
                const double value = (top[0] * x + top[1] * y + top[2]) / below;
                low = fmin(low, value);
                high = fmax(high, value);
                // what the GPU adds up for it, which rounds each part
                parts = fmax(parts, (fabs(top[0]) * far[0] + fabs(top[1]) * far[1]) / below);
            }
        }
        handed[k] = around(low, high, parts, 0x1p-20);
    }
    return 1;
}

#pragma mark Rectangles

static uint64_t pixelsOf(struct BroadcomV3D71Box b)
{
    return (uint64_t)(b.right - b.left) * (uint64_t)(b.bottom - b.top);
}

static struct BroadcomV3D71Box withBoth(struct BroadcomV3D71Box a, struct BroadcomV3D71Box b)
{
    return (struct BroadcomV3D71Box){.left = a.left < b.left ? a.left : b.left, .top = a.top < b.top ? a.top : b.top, .right = a.right > b.right ? a.right : b.right,
                                     .bottom = a.bottom > b.bottom ? a.bottom : b.bottom};
}

uint32_t BroadcomV3D71AddRegion(struct BroadcomV3D71Box *boxes, uint32_t count, struct BroadcomV3D71Box box)
{
    if (box.left >= box.right || box.top >= box.bottom) {
        return count;
    }
    for (;;) {
        // The one that it goes best with: nothing or little is in both together that is in neither. Without room for one more, the best there is
        uint32_t best = count;
        uint64_t least = UINT64_MAX;
        for (uint32_t i = 0; i < count; i++) {
            const uint64_t both = pixelsOf(withBoth(boxes[i], box)), own = pixelsOf(boxes[i]) + pixelsOf(box);
            const uint64_t more = both > own ? both - own : 0;
            if (more < least) {
                least = more;
                best = i;
            }
        }
        if (best == count || (count < kBroadcomV3D71MostRegions && least > (pixelsOf(boxes[best]) + pixelsOf(box)) / 8)) {
            boxes[count] = box;
            return count + 1;
        }
        // (and what the two are together may go with another one)
        box = withBoth(boxes[best], box);
        boxes[best] = boxes[--count];
    }
}

/// What a lookup reads of `size` pixels in a line, if its places are between these two, in pixels: from the first to one past the last. False: nothing
static bool line(struct Between place, struct Between by, bool counts, uint32_t wrap, uint32_t size, uint16_t *first, uint16_t *end)
{
    // A pixel's own number; or a filter's, which mixes the two pixels whose middles are to both sides of the place. An eighth of a pixel more for what the texture unit rounds
    const double beside = counts ? 0 : 0.5 + 0.125;
    double low = floor(place.low - beside) + by.low, high = floor(place.high + beside) + by.high;
    if (!counts && fmax(fabs(place.low), fabs(place.high)) > 0x1p20) { // so far away a float tells no eighths of a pixel any more
        low = 0;
        high = size;
    }
    if (low < 0 || high >= size) {
        const bool stays = !counts && (wrap == 1 || wrap == 3); // what is beyond the edge is the edge's pixel, or a border's colour (V3D's numbers for a sampler's modes)
        if (!stays) {
            const double away = floor(low / size) * size;
            if (!counts && wrap == 0 && high - away < size) { // it begins again: all in one of the times
                low -= away;
                high -= away;
            } else {
                low = 0;
                high = size;
            }
        }
        low = fmin(fmax(low, 0), size - 1);
        high = fmin(fmax(high, 0), size - 1);
    }
    *first = (uint16_t)low;
    *end = (uint16_t)(high + 1);
    return size != 0;
}

uint32_t BroadcomV3D71Regions(const struct BroadcomV3D71Reach *draw, const struct BroadcomV3D71Looking *looking, uint32_t which, BroadcomV3D71Look look, void *who, struct BroadcomV3D71Box *boxes)
{
    const struct v3dc_regions *r = looking->regions;
    if (!r->told || r->step_count > V3DC_STEPS || r->lookup_count > V3DC_LOOKUPS) {
        return kBroadcomV3D71Unknown;
    }
    which &= (uint32_t)((UINT64_C(1) << r->lookup_count) - 1);
    if (which == 0 || draw->left >= draw->right || draw->top >= draw->bottom) {
        return 0;
    }
    // The steps that these lookups need, and the numbers from the vertices among them
    bool needed[V3DC_STEPS] = {false};
    uint64_t wanted = 0;
    for (uint32_t i = 0; i < r->lookup_count; i++) {
        const struct v3dc_lookup *l = &r->lookups[i];
        if ((which >> i & 1) == 0) {
            continue;
        }
        const uint8_t steps[4] = {l->place[0], l->place[1], l->by[0], l->by[1]};
        for (int k = 0; k < 4; k++) {
            if (!looking->asked[i].understood || (steps[k] >= r->step_count && (k < 2 || steps[k] != 0xff))) {
                return kBroadcomV3D71Unknown;
            }
            if (steps[k] != 0xff) {
                needed[steps[k]] = true;
            }
        }
    }
    struct Between fixed[V3DC_STEPS]; // what is the same for all triangles: constants and words of buffers
    for (uint32_t i = r->step_count; i-- > 0;) {
        const struct v3dc_step *s = &r->steps[i];
        fixed[i] = kAnything;
        if (!needed[i]) {
            continue;
        }
        float number = NAN;
        int32_t whole;
        __fp16 half;
        switch (s->kind) {
        case V3DC_STEP_NUMBER:
            memcpy(&number, &s->value, sizeof(number));
            break;
        case V3DC_STEP_WORD:
            number = word(looking, s, 4, look, who, &number) ? number : NAN;
            break;
        case V3DC_STEP_HALF_WORD:
            number = word(looking, s, 2, look, who, &half) ? (float)half : NAN;
            break;
        case V3DC_STEP_WHOLE_WORD:
            if (word(looking, s, 4, look, who, &whole)) {
                fixed[i] = between(whole, whole);
            }
            continue;
        case V3DC_STEP_HANDED:
            wanted |= UINT64_C(1) << (s->a & 63);
            continue;
        case V3DC_STEP_PIXEL:
            continue;
        default:
            if (s->a >= i || s->b >= i) {
                return kBroadcomV3D71Unknown; // no program of the compiler's
            }
            needed[s->a] = true;
            needed[s->b] |= s->kind <= V3DC_STEP_EITHER;
            continue;
        }
        fixed[i] = between(number, number);
        if (!fixed[i].known) {
            return kBroadcomV3D71Unknown;
        }
    }
    struct BroadcomV3D71Vertex vertices[kBroadcomV3D71MostFollowed];
    const uint32_t all = BroadcomV3D71Vertices(draw, look, who, vertices, kBroadcomV3D71MostFollowed);
    if (all == 0) {
        return kBroadcomV3D71Unknown;
    }
    uint32_t count = 0;
    const uint32_t triangles = draw->strip ? draw->count - 2 : draw->count / 3;
    for (uint32_t i = 0; i < triangles * draw->instances; i++) {
        const uint32_t n = i % triangles, first = i / triangles * draw->count + (draw->strip ? n : 3 * n);
        const struct BroadcomV3D71Vertex *const t[3] = {&vertices[first], &vertices[first + 1], &vertices[first + 2]};
        struct Between handed[kBroadcomV3D71MostHanded], pixel[kPixel], steps[V3DC_STEPS];
        const int has = overTriangle(draw, looking, t, wanted, handed, pixel);
        if (has < 0) {
            return kBroadcomV3D71Unknown;
        }
        if (has == 0) {
            continue;
        }
        for (uint32_t k = 0; k < r->step_count; k++) {
            steps[k] = fixed[k].known || !needed[k] ? fixed[k] : go(&r->steps[k], steps, handed, pixel);
        }
        for (uint32_t k = 0; k < r->lookup_count; k++) {
            const struct v3dc_lookup *l = &r->lookups[k];
            const struct BroadcomV3D71Asked *asked = &looking->asked[k];
            if ((which >> k & 1) == 0) {
                continue;
            }
            struct BroadcomV3D71Box box = {0};
            uint16_t *const ends[2][2] = {{&box.left, &box.right}, {&box.top, &box.bottom}};
            bool any = true;
            for (int d = 0; d < 2; d++) {
                const uint32_t size = d == 0 ? asked->width : asked->height;
                struct Between place = steps[l->place[d]];
                const struct Between by = l->by[d] != 0xff ? steps[l->by[d]] : between(0, 0);
                if (!place.known || !by.known || size > UINT16_MAX) {
                    return kBroadcomV3D71Unknown;
                }
                if (l->counts == 0 && !asked->pixels) {
                    place.low *= size;
                    place.high *= size;
                }
                any &= line(place, by, l->counts != 0, asked->wrap[d], size, ends[d][0], ends[d][1]);
            }
            if (any) {
                count = BroadcomV3D71AddRegion(boxes, count, box);
            }
        }
    }
    return count;
}
