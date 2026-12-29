// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Addresses.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71Addresses.h"
#import <os/lock.h>

struct BroadcomV3D71Living {
    uint64_t first;     // the GPU's address
    uintptr_t contents; // the program's
    BOOL heap;
    const void *which;  // the object, to compare with alone
    // Asked for with the lock held. An object that has begun to go is waiting to leave, or about to: what it is made of is there still, but nobody can
    // have it any more, and this is nil.
    __weak id object;
};

/// By the first address. Buffers may lie one over the other in a heap, so the last address is no order.
struct Place {
    uint64_t first, last;
    uint64_t most; // the highest `last` of this one and of all before it: how far back it is worth looking
    struct BroadcomV3D71Living *living;
};

/// Free room is on both sides, so that the shorter one moves when a place comes or goes: many buffers go in the order in which they came
struct List {
    struct Place *all;
    NSUInteger begin, end, room;
    uint64_t *highest; // `last` of each kBlock of `all`: where one lies over thousands of others, those before the address are not looked at one by one
};
enum { kBlock = 64 };

/// The end of the places that begin at `address` or before it
static NSUInteger placesUpTo(const struct List *list, uint64_t address)
{
    NSUInteger from = list->begin, to = list->end;
    while (from < to) {
        const NSUInteger middle = from + (to - from) / 2;
        if (list->all[middle].first <= address) {
            from = middle + 1;
        } else {
            to = middle;
        }
    }
    return from;
}

/// What is there from `k` on has changed: only as far as it makes a difference, which is one place where none lies over another
static void highestFrom(struct List *list, NSUInteger k)
{
    uint64_t most = k != list->begin ? list->all[k - 1].most : 0;
    for (; k < list->end; k++) {
        most = MAX(most, list->all[k].last);
        if (list->all[k].most == most) {
            return;
        }
        list->all[k].most = most;
    }
}

/// The places from `from` to before `to` have changed, or have gone
static void highestIn(struct List *list, NSUInteger from, NSUInteger to)
{
    for (NSUInteger block = from / kBlock; block * kBlock < to; block++) {
        uint64_t highest = 0;
        for (NSUInteger k = MAX(block * kBlock, list->begin); k < MIN((block + 1) * kBlock, list->end); k++) {
            highest = MAX(highest, list->all[k].last);
        }
        list->highest[block] = highest;
    }
}

/// Room for one more at either side. NO: there is no memory for it
static BOOL hasRoom(struct List *list)
{
    if (list->end != list->room) {
        return YES;
    }
    const NSUInteger count = list->end - list->begin;
    if (list->begin <= count) { // (else all of it moves to the front, which is as much work as has been saved by then)
        const NSUInteger room = MAX(2 * list->room, (NSUInteger)kBlock);
        struct Place *all = realloc(list->all, room * sizeof(*all));
        list->all = all ?: list->all;
        uint64_t *highest = all != NULL ? realloc(list->highest, room / kBlock * sizeof(*highest)) : NULL;
        if (highest == NULL) {
            return NO;
        }
        list->highest = highest;
        list->room = room;
    }
    memmove(list->all, &list->all[list->begin], count * sizeof(*list->all));
    list->begin = 0;
    list->end = count;
    highestIn(list, 0, list->room);
    return YES;
}

/// The next place that has the address, going down from `*k`; NULL: there is none
static inline const struct Place *nextAt(const struct List *list, uint64_t address, NSUInteger *k)
{
    while (*k > list->begin && list->all[*k - 1].most >= address) {
        if (*k % kBlock == 0 && list->highest[*k / kBlock - 1] < address) {
            *k -= kBlock;
            continue;
        }
        const struct Place *place = &list->all[--*k];
        if (place->last >= address) {
            return place;
        }
    }
    return NULL;
}

@implementation BroadcomV3D71Addresses {
    os_unfair_lock _lock;
    struct List _buffers, _heaps; // a heap is all around its buffers, and would be looked at with each of them
}

- (instancetype)init
{
    self = [super init];
    if (self != nil) {
        _lock = OS_UNFAIR_LOCK_INIT;
    }
    return self;
}

- (void)dealloc
{
    free(_buffers.all); // empty: a buffer and a heap keep their device
    free(_buffers.highest);
    free(_heaps.all);
    free(_heaps.highest);
}

- (struct BroadcomV3D71Living *)enter:(id)object heap:(BOOL)heap address:(uint64_t)address length:(NSUInteger)length contents:(const void *)contents
{
    struct BroadcomV3D71Living *living = object != nil && length != 0 && address != 0 ? calloc(1, sizeof(*living)) : NULL;
    if (living == NULL) {
        return NULL;
    }
    living->first = address;
    living->contents = (uintptr_t)contents;
    living->heap = heap;
    living->which = (__bridge const void *)object;
    living->object = object;
    os_unfair_lock_lock(&_lock);
    struct List *list = heap ? &_heaps : &_buffers;
    if (!hasRoom(list)) {
        os_unfair_lock_unlock(&_lock);
        living->object = nil;
        free(living);
        return NULL;
    }
    NSUInteger k = placesUpTo(list, address);
    if (list->begin != 0 && k - list->begin < list->end - k) {
        list->begin--;
        k--;
        memmove(&list->all[list->begin], &list->all[list->begin + 1], (k - list->begin) * sizeof(*list->all));
        list->all[k] = (struct Place){.first = address, .last = address + (length - 1), .living = living};
        highestIn(list, list->begin, k + 1);
    } else {
        memmove(&list->all[k + 1], &list->all[k], (list->end - k) * sizeof(*list->all));
        list->end++;
        list->all[k] = (struct Place){.first = address, .last = address + (length - 1), .living = living};
        highestIn(list, k, list->end);
    }
    highestFrom(list, k);
    os_unfair_lock_unlock(&_lock);
    return living;
}

- (void)leave:(struct BroadcomV3D71Living *)living
{
    if (living == NULL) {
        return;
    }
    os_unfair_lock_lock(&_lock);
    struct List *list = living->heap ? &_heaps : &_buffers;
    NSUInteger k = placesUpTo(list, living->first);
    while (k != list->begin && list->all[k - 1].living != living) {
        k--;
    }
    if (k-- != list->begin) {
        const NSUInteger before = k - list->begin, behind = list->end - k - 1;
        if (before < behind) {
            memmove(&list->all[list->begin + 1], &list->all[list->begin], before * sizeof(*list->all));
            list->begin++;
            highestIn(list, list->begin - 1, k + 1);
            highestFrom(list, k + 1);
        } else {
            memmove(&list->all[k], &list->all[k + 1], behind * sizeof(*list->all));
            list->end--;
            highestIn(list, k, list->end + 1);
            highestFrom(list, k);
        }
    }
    os_unfair_lock_unlock(&_lock);
    living->object = nil;
    free(living);
}

- (BOOL)find:(uint64_t)address first:(uintptr_t *)first last:(uintptr_t *)last
{
    return [self find:address preferring:nil first:first last:last];
}

- (BOOL)find:(uint64_t)address preferring:(BOOL (NS_NOESCAPE ^)(const void *object))prefers first:(uintptr_t *)first last:(uintptr_t *)last
{
    BOOL found = NO, preferred = NO;
    os_unfair_lock_lock(&_lock);
    for (const struct List *list = &_buffers; list != NULL && !found; list = list == &_buffers ? &_heaps : NULL) {
        NSUInteger k = placesUpTo(list, address);
        for (const struct Place *place; (place = nextAt(list, address, &k)) != NULL; found = YES) {
            const uintptr_t begin = place->living->contents, end = begin + (uintptr_t)(place->last - place->first);
            const BOOL one = prefers != nil && prefers(place->living->which);
            if (preferred && !one) {
                continue;
            }
            const BOOL more = found && one == preferred; // else what was found until now does not count
            *first = more ? MIN(*first, begin) : begin;
            *last = more ? MAX(*last, end) : end;
            preferred = one;
        }
    }
    os_unfair_lock_unlock(&_lock);
    return found;
}

- (NSArray *)buffersAt:(uint64_t)address
{
    NSMutableArray *all = nil;
    os_unfair_lock_lock(&_lock);
    NSUInteger k = placesUpTo(&_buffers, address);
    for (const struct Place *place; (place = nextAt(&_buffers, address, &k)) != NULL;) {
        id object = place->living->object;
        if (object != nil) {
            all = all ?: [NSMutableArray array];
            [all addObject:object]; // so that this is not the last to let go of it with the lock held, which its -dealloc waits for
        }
    }
    os_unfair_lock_unlock(&_lock);
    return all;
}

@end
