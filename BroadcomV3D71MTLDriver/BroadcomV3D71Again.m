// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Again.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71Again.h"
#import <os/lock.h>
#import <stdatomic.h>

static _Atomic uint64_t failures[kBroadcomV3D71FailingKinds], recoveries[kBroadcomV3D71FailingKinds];
static _Atomic BOOL fails[kBroadcomV3D71FailingKinds]; // the last one did

void BroadcomV3D71Failed(enum BroadcomV3D71Failing kind)
{
    atomic_fetch_add_explicit(&failures[kind], 1, memory_order_relaxed);
    atomic_store_explicit(&fails[kind], YES, memory_order_relaxed);
}

void BroadcomV3D71WentWell(enum BroadcomV3D71Failing kind)
{
    if (__builtin_expect(atomic_load_explicit(&fails[kind], memory_order_relaxed), NO) && atomic_exchange_explicit(&fails[kind], NO, memory_order_relaxed)) {
        atomic_fetch_add_explicit(&recoveries[kind], 1, memory_order_relaxed);
    }
}

void BroadcomV3D71FailureCounts(uint64_t counts[2 * kBroadcomV3D71FailingKinds])
{
    for (int k = 0; k < kBroadcomV3D71FailingKinds; k++) {
        counts[2 * k] = atomic_load_explicit(&failures[k], memory_order_relaxed);
        counts[2 * k + 1] = atomic_load_explicit(&recoveries[k], memory_order_relaxed);
    }
}

NSString *BroadcomV3D71FailureText(void)
{
    static const char *const names[kBroadcomV3D71FailingKinds] = {[kBroadcomV3D71FailedBuffers] = "command buffers", [kBroadcomV3D71FailedPrograms] = "programs for draws",
        [kBroadcomV3D71FailedKernels] = "programs for kernels", [kBroadcomV3D71FailedSeconds] = "programs for known arguments", [kBroadcomV3D71FailedCompiler] = "loading the compiler",
        [kBroadcomV3D71FailedNumber] = "reading its number", [kBroadcomV3D71FailedFolder] = "the folder of kept programs", [kBroadcomV3D71FailedSurface] = "the surface for a test", [kBroadcomV3D71FailedOpening] = "opening the GPU",
        [kBroadcomV3D71FailedConverter] = "loading OpenGL's converter", [kBroadcomV3D71FailedDraws] = "draws that were left out"};
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    static uint64_t last[2 * kBroadcomV3D71FailingKinds];
    uint64_t now[2 * kBroadcomV3D71FailingKinds];
    BroadcomV3D71FailureCounts(now);
    os_unfair_lock_lock(&lock);
    const BOOL same = memcmp(now, last, sizeof(now)) == 0;
    memcpy(last, now, sizeof(last));
    os_unfair_lock_unlock(&lock);
    if (same) {
        return nil;
    }
    NSMutableArray<NSString *> *all = [NSMutableArray array];
    for (int k = 0; k < kBroadcomV3D71FailingKinds; k++) {
        if (now[2 * k] != 0) {
            [all addObject:[NSString stringWithFormat:@"%s %llu times, well again %llu times", names[k], now[2 * k], now[2 * k + 1]]];
        }
    }
    return [@"v3dperf: what failed since the program began: " stringByAppendingString:[all componentsJoinedByString:@"; "]];
}

#pragma mark Tried again

static os_unfair_lock triesLock = OS_UNFAIR_LOCK_INIT;
static uint64_t others; // until then nothing is tried again. With that lock, as the next
static struct {
    const struct BroadcomV3D71Again *who; // only to be compared: it may be gone
    uint64_t next;
} first; // of those that have asked since the last one was tried: who has waited the longest

BOOL BroadcomV3D71IsDue(const struct BroadcomV3D71Again *again)
{
    return again->next == 0 || clock_gettime_nsec_np(CLOCK_UPTIME_RAW) >= again->next;
}

BOOL BroadcomV3D71TriesNow(const struct BroadcomV3D71Again *again)
{
    if (again->next == 0) {
        return YES;
    }
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (now < again->next) {
        return NO;
    }
    os_unfair_lock_lock(&triesLock);
    if (first.who == NULL || again->next < first.next) {
        first.who = again;
        first.next = again->next;
    }
    const BOOL tries = now >= others && (first.who == again || now >= others + NSEC_PER_SEC); // (after a second any: nobody may need that one any more)
    if (tries) {
        first.who = NULL;
    }
    os_unfair_lock_unlock(&triesLock);
    return tries;
}

void BroadcomV3D71TriesLater(struct BroadcomV3D71Again *again, uint64_t began)
{
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (again->next != 0) {
        os_unfair_lock_lock(&triesLock);
        others = now + MIN(9 * (now - began), 10 * NSEC_PER_SEC);
        os_unfair_lock_unlock(&triesLock);
    }
    again->next = now + NSEC_PER_SEC;
}

void BroadcomV3D71FailedForNow(struct BroadcomV3D71Again *again, enum BroadcomV3D71Failing kind, uint64_t began)
{
    BroadcomV3D71TriesLater(again, began);
    BroadcomV3D71Failed(kind);
}

void BroadcomV3D71IsThere(struct BroadcomV3D71Again *again, enum BroadcomV3D71Failing kind)
{
    if (again->next != 0) {
        again->next = 0;
        atomic_fetch_add_explicit(&recoveries[kind], 1, memory_order_relaxed);
    }
}
