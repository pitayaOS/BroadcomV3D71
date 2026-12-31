// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// Why it is done as it is: SOURCES.md.

#import "ProgramsByCircumstances.h"
#import <os/lock.h>

#if !__has_feature(objc_arc)
#error "ProgramsByCircumstances.m needs -fobjc-arc"
#endif

typedef struct {
    const void *bytes;
    size_t length;
    uint64_t hash;
} Circumstances;

static BOOL sameBytes(const Circumstances *a, const void *bytes, size_t length)
{
    return a->length == length && memcmp(a->bytes, bytes, length) == 0;
}

/// Every byte counts: circumstances often differ in a single one.
static uint64_t hashOf(const void *bytes, size_t length)
{
    const uint64_t odd = 0x9e3779b97f4a7c15; // 2^64 divided by the golden ratio: its bits have no pattern
    uint64_t hash = length;
    for (size_t at = 0; at < length; at += sizeof(uint64_t)) {
        uint64_t word = 0;
        memcpy(&word, (const uint8_t *)bytes + at, MIN(sizeof(word), length - at));
        hash = (hash ^ word) * odd;
        hash ^= hash >> 32;
    }
    return hash;
}

static Boolean keysEqual(const void *a, const void *b)
{
    const Circumstances *x = a, *y = b;
    return x->hash == y->hash && sameBytes(x, y->bytes, y->length);
}

static CFHashCode keyHash(const void *key)
{
    return (CFHashCode)((const Circumstances *)key)->hash;
}

/// What is known for one set of circumstances. All but `key` is guarded by the lock.
@interface ProgramEntry : NSObject {
@public
    Circumstances key;
    id program;                // kept by us
    __weak id released;        // not kept any more, but perhaps by somebody else
    BOOL isNil;                // `make` gave nil
    BOOL making;               // while `make` runs, in the thread that has `maker`
    os_unfair_lock maker;      // whoever wants the program meanwhile waits for this one, and so lends its owner his priority
    NSUInteger waiting;        // threads that will read the answer once it is there
    uint64_t lastUse;
}
@end

@implementation ProgramEntry
- (void)dealloc
{
    free((void *)key.bytes);
}
@end

@implementation ProgramsByCircumstances {
    os_unfair_lock _lock;
    NSUInteger _most;
    NSUInteger _kept;               // entries with a program of ours
    uint64_t _uses;
    ProgramEntry *_last;            // the answer to the last call
    CFMutableDictionaryRef _entries; // the entry's own key -> ProgramEntry
}

- (instancetype)initWithMost:(NSUInteger)most
{
    if ((self = [super init])) {
        const CFDictionaryKeyCallBacks keys = { .equal = keysEqual, .hash = keyHash };
        _lock = OS_UNFAIR_LOCK_INIT;
        _most = most;
        _entries = CFDictionaryCreateMutable(NULL, 0, &keys, &kCFTypeDictionaryValueCallBacks);
    }
    return self;
}

- (void)dealloc
{
    CFRelease(_entries);
}

- (id)programFor:(const void *)circumstances length:(size_t)length make:(id (NS_NOESCAPE ^)(void))make
{
    os_unfair_lock_lock(&_lock);
    if (_last != nil && sameBytes(&_last->key, circumstances, length)) {
        const id program = _last->program;
        if (program != nil || _last->isNil) {
            _last->lastUse = ++_uses;
            os_unfair_lock_unlock(&_lock);
            return program;
        }
    }
    os_unfair_lock_unlock(&_lock);

    const Circumstances key = { circumstances, length, hashOf(circumstances, length) };
    os_unfair_lock_lock(&_lock);
    ProgramEntry *entry = (__bridge ProgramEntry *)CFDictionaryGetValue(_entries, &key);
    if (entry == nil) {
        entry = [ProgramEntry new];
        void *copy = malloc(MAX(length, (size_t)1));
        memcpy(copy, circumstances, length);
        entry->key = (Circumstances){ copy, length, key.hash };
        CFDictionarySetValue(_entries, &entry->key, (__bridge const void *)entry);
    } else if (entry->making) {
        entry->waiting++;
        os_unfair_lock_unlock(&_lock);
        // Not a group, a semaphore or a condition: these have no owner whom macOS could give the rank of the one that waits. A thread that draws stood 3 to 4 s for a program of 0.4 s when a thread in
        // the background was making it and all processors were busy (tools/lends.sh)
        os_unfair_lock_lock(&entry->maker);
        os_unfair_lock_unlock(&entry->maker);
        os_unfair_lock_lock(&_lock);
        entry->waiting--;
        const id program = entry->program;
        os_unfair_lock_unlock(&_lock);
        return program;
    } else {
        id program = entry->program;
        if (program == nil && !entry->isNil && (program = entry->released) != nil) {
            // Somebody still had it: it is ours again.
            entry->program = program;
            _kept++;
        }
        if (program != nil || entry->isNil) {
            entry->lastUse = ++_uses;
            _last = entry;
            const id gone = [self letGo];
            os_unfair_lock_unlock(&_lock);
            (void)gone;
            return program;
        }
        // It was let go of, and nobody has it any more.
    }

    // (free, or for a moment with somebody who has just waited for the last one: he asks for no other lock with it)
    os_unfair_lock_lock(&entry->maker);
    entry->making = YES;
    os_unfair_lock_unlock(&_lock);

    const id program = make();

    os_unfair_lock_lock(&_lock);
    entry->making = NO;
    entry->program = program;
    entry->isNil = program == nil;
    entry->lastUse = ++_uses;
    _kept += program != nil;
    _last = entry;
    const id gone = [self letGo];
    os_unfair_lock_unlock(&_lock);
    os_unfair_lock_unlock(&entry->maker);
    (void)gone; // Only here, without the lock: the end of a program may take long, or ask us something.
    return program;
}

/// Lets go of the programs that were not asked for the longest, down to `_most`. With the lock held; what it returns is to be released without.
- (NSArray *)letGo
{
    if (_kept <= _most) {
        return nil;
    }
    const CFIndex count = CFDictionaryGetCount(_entries);
    const void **all = malloc((size_t)count * sizeof(*all));
    CFDictionaryGetKeysAndValues(_entries, NULL, all);
    NSMutableArray *gone = [NSMutableArray array];
    while (_kept > _most) {
        ProgramEntry *oldest = nil;
        for (CFIndex i = 0; i < count; i++) {
            ProgramEntry *entry = (__bridge ProgramEntry *)all[i];
            if (entry->program != nil && entry->waiting == 0 && (oldest == nil || entry->lastUse < oldest->lastUse)) {
                oldest = entry;
            }
        }
        if (oldest == nil) {
            break; // all are waited for: the next call sees to it
        }
        oldest->released = oldest->program;
        [gone addObject:oldest->program];
        oldest->program = nil;
        _kept--;
    }
    // Entries whose program is no more
    for (CFIndex i = 0; i < count; i++) {
        ProgramEntry *entry = (__bridge ProgramEntry *)all[i];
        if (entry->program == nil && !entry->isNil && !entry->making && entry->waiting == 0 && entry->released == nil) {
            if (_last == entry) {
                _last = nil;
            }
            [gone addObject:entry];
            CFDictionaryRemoveValue(_entries, &entry->key);
        }
    }
    free(all);
    return gone;
}

@end
