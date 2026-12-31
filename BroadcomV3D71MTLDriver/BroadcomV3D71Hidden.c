// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Hidden.c
//  BroadcomV3D71MTLDriver
//

#include "BroadcomV3D71Hidden.h"
#include <stddef.h>

typedef struct BroadcomV3D71Box Box;

// Boxes that are known to be covered (a page that is scrolled has more than 8: small ones were forgotten, and what lies under them drawn), and pieces that are left of one after these
enum { kMostUnder = 12, kMostPieces = 8 };

// What things take on a V3D 7.1, in microseconds, by estimate: an area of 64 x 64 pixels of a draw and each instruction for it, and a draw through one window more (its vertices, the binner, and the
// processor's writing into memory that no cache holds)
static const float kArea = 0.5f, kInstruction = 0.08f, kWindow = 2;

static bool isEmpty(const Box *b)
{
    return b->left >= b->right || b->top >= b->bottom;
}

static uint32_t sizeOf(const Box *b)
{
    return isEmpty(b) ? 0 : (uint32_t)(b->right - b->left) * (uint32_t)(b->bottom - b->top);
}

static Box common(const Box *a, const Box *b)
{
    return (Box){.left = a->left > b->left ? a->left : b->left, .top = a->top > b->top ? a->top : b->top, .right = a->right < b->right ? a->right : b->right, .bottom = a->bottom < b->bottom ? a->bottom : b->bottom};
}

static bool hasAll(const Box *b, const Box *of)
{
    return b->left <= of->left && b->top <= of->top && b->right >= of->right && b->bottom >= of->bottom;
}

/// Squares of 2 x 2 pixels are shaded together: those that are wholly in a box, and those that have a pixel in it
static Box squaresIn(const Box *b)
{
    return (Box){.left = (uint16_t)((b->left + 1) & ~1), .top = (uint16_t)((b->top + 1) & ~1), .right = b->right & ~1, .bottom = b->bottom & ~1};
}

static Box squaresOf(const Box *b)
{
    return (Box){.left = b->left & ~1, .top = b->top & ~1, .right = (uint16_t)((b->right + 1) & ~1), .bottom = (uint16_t)((b->bottom + 1) & ~1)};
}

/// What `less` leaves of a box: up to four that have nothing in common
static uint32_t without(const Box *box, const Box *less, Box left[4])
{
    const Box in = common(box, less);
    if (isEmpty(&in)) {
        left[0] = *box;
        return 1;
    }
    const Box all[4] = {{.left = box->left, .top = box->top, .right = box->right, .bottom = in.top}, {.left = box->left, .top = in.bottom, .right = box->right, .bottom = box->bottom},
                        {.left = box->left, .top = in.top, .right = in.left, .bottom = in.bottom}, {.left = in.right, .top = in.top, .right = box->right, .bottom = in.bottom}};
    uint32_t count = 0;
    for (uint32_t k = 0; k < 4; k++) {
        if (!isEmpty(&all[k])) {
            left[count++] = all[k];
        }
    }
    return count;
}

/// What is covered by draws after the one that is looked at, with nobody between who reads it
struct Under {
    Box boxes[kMostUnder];
    uint32_t count;
};

/// What of a box is not covered, in pieces that have nothing in common. `squares`: only whole squares of four pixels count as covered, so that no two pieces share one. More than there is
/// room for: UINT32_MAX
static uint32_t shows(const struct Under *under, const Box *box, bool squares, Box pieces[kMostPieces])
{
    pieces[0] = *box;
    uint32_t count = 1;
    for (uint32_t i = 0; i < under->count; i++) { // (nearly every draw is within one of them, or has nothing of any)
        if (hasAll(&under->boxes[i], box)) {
            return 0;
        }
    }
    for (uint32_t i = 0; i < under->count && count != 0; i++) {
        const Box covered = squares ? squaresIn(&under->boxes[i]) : under->boxes[i], in = common(&covered, box);
        if (isEmpty(&in)) {
            continue;
        }
        Box next[kMostPieces];
        uint32_t all = 0;
        for (uint32_t k = 0; k < count; k++) {
            Box left[4];
            const uint32_t some = without(&pieces[k], &covered, left);
            if (all + some > kMostPieces) {
                return UINT32_MAX;
            }
            for (uint32_t n = 0; n < some; n++) {
                next[all++] = left[n];
            }
        }
        for (uint32_t k = 0; k < all; k++) {
            pieces[k] = next[k];
        }
        count = all;
    }
    return count;
}

/// One box more that is covered. Two that are one box together become that: a window's title and what is below it are drawn apart. If there are too many the smallest is forgotten
static void covers(struct Under *under, Box box)
{
    box.covers = 0;
    box.drawn = false;
    for (uint32_t i = 0; i < under->count;) {
        const Box *const b = &under->boxes[i];
        if (hasAll(b, &box)) {
            return;
        }
        const bool across = b->top == box.top && b->bottom == box.bottom && b->left <= box.right && box.left <= b->right;
        const bool down = b->left == box.left && b->right == box.right && b->top <= box.bottom && box.top <= b->bottom;
        if (!across && !down && !hasAll(&box, b)) {
            i++;
            continue;
        }
        box = (Box){.left = b->left < box.left ? b->left : box.left, .top = b->top < box.top ? b->top : box.top, .right = b->right > box.right ? b->right : box.right,
                    .bottom = b->bottom > box.bottom ? b->bottom : box.bottom};
        under->boxes[i] = under->boxes[--under->count];
        i = 0; // it may be one with others now
    }
    if (under->count < kMostUnder) {
        under->boxes[under->count++] = box;
        return;
    }
    uint32_t least = 0;
    for (uint32_t i = 1; i < kMostUnder; i++) {
        least = sizeOf(&under->boxes[i]) < sizeOf(&under->boxes[least]) ? i : least;
    }
    if (sizeOf(&box) > sizeOf(&under->boxes[least])) {
        under->boxes[least] = box;
    }
}

/// Somebody reads these pixels, or what is beside them in their squares of four: of each box what stays has none of them, in parts as long as there is room for them, else the largest. (Under a film
/// in a window the four corners are read. With one part alone a whole strip above and below it would be drawn for nobody.)
static void isRead(struct Under *under, const Box *read)
{
    if (isEmpty(read)) {
        return;
    }
    const Box squares = squaresOf(read), *const box = &squares;
    for (uint32_t i = 0; i < under->count;) {
        Box left[4];
        const uint32_t count = without(&under->boxes[i], box, left);
        if (count == 0) {
            under->boxes[i] = under->boxes[--under->count];
            continue;
        }
        uint32_t most = 0;
        for (uint32_t k = 1; k < count; k++) {
            most = sizeOf(&left[k]) > sizeOf(&left[most]) ? k : most;
        }
        under->boxes[i++] = left[most];
        for (uint32_t k = 0; k < count && under->count < kMostUnder; k++) {
            if (k != most) {
                under->boxes[under->count++] = left[k]; // (it has nothing in common with what is read, and stays as it is when its turn comes here)
            }
        }
    }
}

/// What shows of a draw beside these boxes, as windows; `still` gets how many of its pixels are in them, about. False: they would be too many
static bool goesAround(const struct Under *under, const Box *reach, uint32_t count, const Box *around, struct BroadcomV3D71Hidden *what, uint32_t *still)
{
    Box pieces[kMostPieces];
    const uint32_t left = shows(under, around, true, pieces);
    if (left > kMostPieces) {
        return false;
    }
    *still = 0;
    what->windows = 0;
    for (uint32_t k = 0; k < left; k++) {
        uint32_t here = 0;
        for (uint32_t i = 0; i < count; i++) {
            const Box in = reach[i].covers == 0 ? common(&reach[i], &pieces[k]) : (Box){0};
            here += sizeOf(&in);
        }
        if (here == 0) {
            continue; // it has nothing there
        }
        if (what->windows == kBroadcomV3D71MostWindows) {
            return false;
        }
        what->at[what->windows++] = pieces[k];
        *still += here;
    }
    return true;
}

/// The same with fewer of these boxes, where all of them would need too many windows: the one first that hides the most, around which there are never more than four, and of the others, the largest first,
/// those with which it is not more either. False: none hides any
static bool goesAroundSome(const struct Under *under, const Box *reach, uint32_t count, const Box *around, struct BroadcomV3D71Hidden *what, uint32_t *still)
{
    uint32_t hides[kMostUnder];
    for (uint32_t k = 0; k < under->count; k++) {
        const Box covered = squaresIn(&under->boxes[k]);
        hides[k] = 0;
        for (uint32_t i = 0; i < count; i++) {
            const Box in = reach[i].covers == 0 ? common(&reach[i], &covered) : (Box){0};
            hides[k] += sizeOf(&in);
        }
    }
    struct Under some = {.count = 0};
    bool found = false;
    for (uint32_t n = 0; n < under->count; n++) {
        uint32_t most = 0;
        for (uint32_t k = 1; k < under->count; k++) {
            most = hides[k] > hides[most] ? k : most;
        }
        if (hides[most] == 0) {
            break;
        }
        hides[most] = 0;
        some.boxes[some.count++] = under->boxes[most];
        struct BroadcomV3D71Hidden next = *what;
        uint32_t rest;
        if (goesAround(&some, reach, count, around, &next, &rest)) {
            *what = next;
            *still = rest;
            found = true;
        } else {
            some.count--;
        }
    }
    return found;
}

/// Whether some of a draw is hidden, and what then. `known`: its boxes say where it draws, and not only where it may
static bool isHidden(const struct Under *under, const struct BroadcomV3D71Layer *layer, const Box *reach, uint32_t count, bool known, bool cuts, bool anyway, struct BroadcomV3D71Hidden *what)
{
    Box pieces[kMostPieces], around = {.left = UINT16_MAX, .top = UINT16_MAX};
    bool all = true;
    uint32_t pixels = 0;
    for (uint32_t i = 0; i < count; i++) {
        const Box *const b = &reach[i];
        if (b->covers != 0 || isEmpty(b)) {
            continue; // (one that it covers is within the one before)
        }
        all = all && shows(under, b, false, pieces) == 0;
        pixels += sizeOf(b);
        around.left = b->left < around.left ? b->left : around.left;
        around.top = b->top < around.top ? b->top : around.top;
        around.right = b->right > around.right ? b->right : around.right;
        around.bottom = b->bottom > around.bottom ? b->bottom : around.bottom;
    }
    if (isEmpty(&around)) {
        return false; // (nothing of it is drawn anyway)
    }
    what->windows = 0;
    what->pixels = known ? pixels : 0;
    if (all) {
        return true;
    }
    if (!known || !cuts || layer->whole) {
        return false;
    }
    const float each = (kArea + kInstruction * (float)layer->instructions) / 4096;
    uint32_t still = 0;
    if (!goesAround(under, reach, count, &around, what, &still)) {
        // A thin edge that shows in more places than there are windows, and a whole layer would be painted for it. (Of a small draw it is not asked: nothing would come of it)
        if ((!anyway && (float)pixels * each <= kWindow) || !goesAroundSome(under, reach, count, &around, what, &still)) {
            return false;
        }
    }
    what->pixels = pixels > still ? pixels - still : 0;
    const float spares = (float)what->pixels * each;
    return what->pixels != 0 && (anyway || spares > kWindow * (float)what->windows);
}

uint32_t BroadcomV3D71Hides(const struct BroadcomV3D71Layer *layers, uint32_t count, bool anyway, struct BroadcomV3D71Hidden *hidden, uint32_t most, uint32_t mostCut)
{
    struct Under under = {.count = 0};
    uint32_t found = 0, cut = 0;
    for (uint32_t i = count; i-- > 0;) {
        const struct BroadcomV3D71Layer *const layer = &layers[i];
        if (layer->unknown) {
            under.count = 0;
        }
        const Box *const reach = layer->boxes != NULL ? layer->boxes : &layer->window;
        const uint32_t boxes = layer->boxes != NULL ? layer->count : 1;
        // (one box that is the window: nothing was found out of its vertices)
        const bool known = layer->boxes != NULL && !(boxes == 1 && !reach[0].drawn && hasAll(&reach[0], &layer->window));
        if (under.count != 0 && layer->spares && found < most && isHidden(&under, layer, reach, boxes, known, cut < mostCut, anyway, &hidden[found])) {
            hidden[found].draw = i;
            if (hidden[found++].windows == 0) {
                continue; // it is not there
            }
            cut++;
        }
        for (uint32_t k = 0; k < boxes && layer->reads; k++) {
            isRead(&under, &reach[k]);
        }
        for (uint32_t k = 0; k < boxes && !layer->reads; k++) {
            if ((reach[k].covers & 1) != 0 && !isEmpty(&reach[k])) {
                covers(&under, reach[k]);
            }
        }
    }
    return found;
}
