// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#import "BroadcomV3D71KnownDraws.h"
#import "BroadcomV3D71Covered.h"
#import "BroadcomV3D71Device.h"
#import <os/lock.h>
#import <stdatomic.h>

enum {
    kShort = 40,        // instructions: of a program with fewer there is little to win
    kSets = 8,          // of numbers that one general program is watched with
    kRuns = 32,         // of words, that a program may depend on
    kPieceBytes = 1024, // of all buffers together: what v3dc_used has bits for
    kOften = 4,         // so many draws,
    kMuch = 50000,      // and so many microseconds of the GPU's (reckoned), before a program is made: four times as much for each that did not pay
    kPays = 1000000,    // it did when so much has been drawn with it: a film's in the first seconds
    kLongest = 3,       // that did not, beyond which the wait grows no more,
    kTries = 8,         // and beyond which none is made: the numbers are others all the time. But a try comes back every
    kBack = 600,        // seconds: tomorrow's film is to have its program
    kOld = 32,          // draws since a set of numbers came last: it waits for no program any more
    kTooMany = 256,     // sets that went for others without a program: then nobody looks for
    kRest = 10,         // seconds since the first of them
    kAll = 256,         // such programs in a process. Then those go that nothing was drawn with for kBack
    kShare = 100,       // and making them takes no more than this part of a process's time
    kFewPixels = 5000,  // of a draw, for which finding the program costs the processor more than the GPU wins (reckoned: tools/draws.m, "films")
};

static const uint64_t kSecond = 1000000000, kAtFirst = 2000000000; // nanoseconds; that long it may take before kShare is asked

/// Words that lie one after the other in a buffer
struct Run {
    uint32_t buffer, offset, length;
};

enum { kWatched, kCompiling, kMade, kUseless };

static _Atomic int all;
static _Atomic uint64_t spent; // nanoseconds, on making them
static os_unfair_lock listLock = OS_UNFAIR_LOCK_INIT;
static NSHashTable<BroadcomV3D71KnownDraws *> *list; // that have such programs, or had

static uint64_t clockNow(void)
{
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

/// Whether there is time for another one. (Pipelines that are made again and again begin anew each time, and only this holds for all of them together)
static BOOL thereIsTime(void)
{
    static uint64_t began;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ began = clockNow(); });
    return atomic_load(&spent) <= kAtFirst + (clockNow() - began) / kShare;
}

@interface BroadcomV3D71KnownNumbers () {
@public
    struct Run _runs[kRuns];
    uint32_t _count, _buffers;
    NSData *_held; // of all runs, one after the other
    int _state;    // this and what follows: under the lock of the draws' object
    uint32_t _times;
    uint64_t _work, _usedAt, _drawnAt; // `_work`: what was drawn with these numbers, since there is a program with that; `_drawnAt`: when, by the clock, at last
    BOOL _paid;
    id _holder;
    const struct BroadcomV3D71Drawing *_drawing;
}
@end

@implementation BroadcomV3D71KnownNumbers

- (const struct BroadcomV3D71Drawing *)drawing
{
    return _drawing;
}

- (uint32_t)buffers
{
    return _buffers;
}

- (BOOL)hold:(const struct BroadcomV3D71Piece *)pieces
{
    const uint8_t *held = _held.bytes;
    for (uint32_t i = 0; i < _count; i++) {
        const struct Run *run = &_runs[i];
        const struct BroadcomV3D71Piece *piece = &pieces[run->buffer];
        if (piece->length < run->offset + run->length || memcmp(piece->bytes + run->offset, held, run->length) != 0) {
            return NO;
        }
        held += run->length;
    }
    return YES;
}

/// What the buffers hold at these runs. NO: a buffer is shorter
- (BOOL)takes:(const struct Run *)runs count:(uint32_t)count from:(const struct BroadcomV3D71Piece *)pieces __attribute__((objc_direct))
{
    NSMutableData *held = [NSMutableData data];
    for (uint32_t i = 0; i < count; i++) {
        const struct BroadcomV3D71Piece *piece = &pieces[runs[i].buffer];
        if (piece->length < runs[i].offset + runs[i].length) {
            return NO;
        }
        [held appendBytes:piece->bytes + runs[i].offset length:runs[i].length];
        _buffers |= 1u << runs[i].buffer;
    }
    memcpy(_runs, runs, count * sizeof(*runs));
    _count = count;
    _held = held;
    return YES;
}

- (void)dealloc
{
    if (_drawing != NULL) {
        atomic_fetch_sub(&all, 1);
    }
}

@end

@implementation BroadcomV3D71KnownDraws {
    BroadcomV3D71Device *_device;
    BroadcomV3D71DrawingMaker _maker;
    struct v3dc_pipeline _general; // (its pointers are not followed)
    uint8_t _pixels, _touches;
    uint32_t _buffers;
    os_unfair_lock _lock;          // of what follows
    NSMutableArray<BroadcomV3D71KnownNumbers *> *_sets;
    struct Run _runs[kRuns];       // where the numbers are, as the last program said that was made: until then nobody knows what of a buffer belongs to a draw
    uint32_t _count;
    BOOL _learned, _making;
    uint32_t _times, _went, _lost; // `_lost`: of those made the ones that have not paid (yet), as far as they have not come back
    uint64_t _work, _uses, _lostAt, _wentAt; // `_lostAt`: from when the next one of these comes back; `_wentAt`: when the first of `_went` went
    _Atomic BOOL _nobodyLooks;
}

+ (instancetype)of:(const struct BroadcomV3D71Drawing *)general device:(BroadcomV3D71Device *)device maker:(BroadcomV3D71DrawingMaker)maker
{
    const struct v3dc_pipeline *p = general->programs;
    if (!BroadcomV3D71KnowsArguments() || p->fragment.instructions - p->fragment.table_words < kShort || (p->fragment_buffers & 0x7fffffff) == 0 || p->fragment_written != 0
        || p->fragment_images != 0 || p->fragment_keeps != 0 || p->fragment_takes.count != 0 || p->fragment_takes.all || p->fragment_textures.elsewhere || p->stencil != V3DC_STENCIL_NONE
        || p->tile_bytes != 0 || p->threadgroup_buffers != 0 || p->prints) {
        return nil;
    }
    BroadcomV3D71KnownDraws *draws = [BroadcomV3D71KnownDraws new];
    draws->_device = device;
    draws->_maker = maker;
    draws->_general = *p;
    draws->_pixels = BroadcomV3D71PixelsOf(p->fragment.code, p->fragment.instructions - p->fragment.table_words);
    draws->_touches = BroadcomV3D71Touches(p);
    draws->_buffers = p->fragment_buffers & 0x7fffffff;
    draws->_lock = OS_UNFAIR_LOCK_INIT;
    draws->_sets = [NSMutableArray array];
    return draws;
}

- (uint32_t)buffers
{
    return atomic_load_explicit(&_nobodyLooks, memory_order_relaxed) ? 0 : _buffers;
}

/// Whether a draw may have these programs where it had the general ones, with all that it is told of those, and wins by it
- (BOOL)betters:(const struct BroadcomV3D71Drawing *)drawing __attribute__((objc_direct))
{
    const struct v3dc_pipeline *p = drawing->programs, *g = &_general;
    const uint32_t now = p->fragment.instructions - p->fragment.table_words, then = g->fragment.instructions - g->fragment.table_words;
    if (now * 16 >= then * 15 || p->fragment.spill_bytes > g->fragment.spill_bytes || (g->fragment.four_threads && !p->fragment.four_threads)) {
        return NO;
    }
    for (uint32_t bits = p->fragment_ahead.buffers; bits != 0; bits &= bits - 1) { // it may read no further ahead: that there is memory was asked for the other
        const uint32_t k = (uint32_t)__builtin_ctz(bits);
        if (k >= V3DC_PLACES || (g->fragment_ahead.buffers >> k & 1) == 0 || p->fragment_ahead.ends[k] > g->fragment_ahead.ends[k]) {
            return NO;
        }
    }
    // (the vertices' programs are the same: whoever makes these sees to it)
    return drawing->pixels == _pixels && (drawing->touches & ~_touches) == 0 && memcmp(&p->fragment_textures, &g->fragment_textures, sizeof(p->fragment_textures)) == 0 && (p->fragment_ahead.behind & ~g->fragment_ahead.behind) == 0
        && (p->fragment_halves & ~g->fragment_halves) == 0 && (p->fragment_buffers & ~g->fragment_buffers) == 0 && (p->fragment_far & ~g->fragment_far) == 0
        && p->fragment_written == 0 && p->render_targets == g->render_targets && p->writes_z == g->writes_z && p->disable_early_z == g->disable_early_z
        && p->reads_targets == g->reads_targets && p->sizes_points == g->sizes_points && p->writes_viewport == g->writes_viewport && p->each_sample == g->each_sample;
}

/// What the programs depend on, of the pieces that they were made for. More runs than there is room for: 0, and none
static uint32_t runsOf(const struct v3dc_used *used, const struct v3dc_known *known, uint32_t count, struct Run *runs)
{
    uint32_t found = 0, bit = 0;
    for (uint32_t i = 0; i < count; i++) {
        BOOL goesOn = NO;
        for (uint32_t at = 0; at < known[i].count; at += 4, bit++) {
            if (bit < 32 * V3DC_USED_WORDS && (used->words[bit / 32] >> bit % 32 & 1) == 0) {
                goesOn = NO;
            } else if (goesOn) {
                runs[found - 1].length += 4;
            } else if (found == kRuns) {
                return 0;
            } else {
                runs[found++] = (struct Run){known[i].buffer, at, 4};
                goesOn = YES;
            }
        }
    }
    return found;
}

/// Those go that nothing has been drawn with for long
- (void)forgets __attribute__((objc_direct))
{
    const uint64_t now = clockNow();
    NSMutableArray *gone = [NSMutableArray array]; // (let go of without the lock)
    os_unfair_lock_lock(&_lock);
    for (NSUInteger k = _sets.count; k > 0; k--) {
        BroadcomV3D71KnownNumbers *const one = _sets[k - 1];
        if (one->_state == kMade && now - MIN(one->_drawnAt, now) >= kBack * kSecond) {
            [gone addObject:one];
            [_sets removeObjectAtIndex:k - 1];
        }
    }
    os_unfair_lock_unlock(&_lock);
}

/// Whether there may be one more in this process: where there are too many, those of films that ended long ago make room
static BOOL thereIsRoom(void)
{
    static uint64_t asked; // (by one thread alone)
    if (atomic_load(&all) >= kAll && (asked == 0 || clockNow() - asked >= kRest * kSecond)) {
        asked = clockNow();
        os_unfair_lock_lock(&listLock);
        NSArray<BroadcomV3D71KnownDraws *> *const each = list.allObjects;
        os_unfair_lock_unlock(&listLock);
        for (BroadcomV3D71KnownDraws *draws in each) {
            [draws forgets];
        }
    }
    return atomic_load(&all) < kAll;
}

/// The programs for what `known` has of the buffers. `set`: the one that they are for; nil: the first ones, by which it is found out where the numbers are
- (void)makeFor:(BroadcomV3D71KnownNumbers *)set known:(const struct v3dc_known *)known count:(uint32_t)count __attribute__((objc_direct))
{
    const BOOL late = !BroadcomV3D71KnowsAtOnce() && (!thereIsTime() || !thereIsRoom()); // (others were made before this one's turn came)
    os_unfair_lock_lock(&_lock);
    const BOOL old = set != nil && _uses - set->_usedAt > kOld;
    if (old || late) {
        [_sets removeObjectIdenticalTo:set];
        _making = NO;
    }
    os_unfair_lock_unlock(&_lock);
    if (old || late) {
        return;
    }
    const uint64_t began = clockNow();
    const struct BroadcomV3D71Drawing *drawing = NULL;
    const id may = set != nil ? self : _maker(NULL, 0, &drawing);
    id holder = may != nil && may != NSNull.null ? _maker(known, count, &drawing) : may;
    const BOOL never = holder == NSNull.null;
    holder = never ? nil : holder;
    struct Run runs[kRuns];
    const uint32_t found = holder != nil ? runsOf(&drawing->programs->fragment_used, known, count, runs) : 0;
    BroadcomV3D71KnownNumbers *made = [BroadcomV3D71KnownNumbers new];
    struct BroadcomV3D71Piece pieces[31] = {{0}};
    for (uint32_t i = 0; i < count; i++) {
        pieces[known[i].buffer] = (struct BroadcomV3D71Piece){known[i].buffer, known[i].count, known[i].bytes};
    }
    const BOOL better = found != 0 && [self betters:drawing] && [made takes:runs count:found from:pieces];
    const uint64_t took = clockNow() - began;
    atomic_fetch_add(&spent, took);
    if (better) {
        made->_holder = holder;
        made->_drawing = drawing;
        made->_state = kMade;
        atomic_fetch_add(&all, 1);
        const struct v3dc_program *now = &drawing->programs->fragment, *then = &_general.fragment;
        [_device note:[NSString stringWithFormat:@"%s with known numbers: %u instructions for %u, %llu ms", _general.fragment_name, now->instructions - now->table_words,
                                                 then->instructions - then->table_words, took / 1000000]];
        os_unfair_lock_lock(&listLock);
        list = list ?: [NSHashTable weakObjectsHashTable];
        [list addObject:self];
        os_unfair_lock_unlock(&listLock);
    }
    os_unfair_lock_lock(&_lock);
    _learned = YES;
    _making = NO;
    if (_lost++ == 0) { // (one that is of no use has cost as much)
        _lostAt = clockNow();
    }
    if (found != 0) {
        memcpy(_runs, runs, found * sizeof(*runs));
        _count = found;
    }
    if (better) {
        const NSUInteger at = set != nil ? [_sets indexOfObjectIdenticalTo:set] : NSNotFound;
        made->_usedAt = ++_uses;
        made->_drawnAt = clockNow();
        if (at != NSNotFound) {
            _sets[at] = made;
        } else {
            [_sets addObject:made];
        }
    } else if (holder == nil && !never) { // no memory for one, perhaps: a try is lost, and all begins anew
        [_sets removeObjectIdenticalTo:set];
        _learned = set != nil;
        _times = 0;
        _work = 0;
    } else if (set != nil) {
        set->_state = kUseless;
    } else { // nothing that it depends on, no program at all, or one that is no better: other numbers would hardly change that
        atomic_store(&_nobodyLooks, YES);
    }
    os_unfair_lock_unlock(&_lock);
}

/// That, in time: with what the buffers hold now
- (void)makeFor:(BroadcomV3D71KnownNumbers *)set of:(const struct BroadcomV3D71Piece *)pieces __attribute__((objc_direct))
{
    const uint32_t most = kPieceBytes / (uint32_t)MAX(__builtin_popcount(_buffers), 1) & ~3u;
    struct Known {
        struct v3dc_known pieces[V3DC_KNOWN];
        uint32_t count;
    } known = {.count = 0};
    NSMutableData *bytes = [NSMutableData dataWithCapacity:kPieceBytes];
    for (uint32_t bits = _buffers; bits != 0 && known.count < V3DC_KNOWN; bits &= bits - 1) {
        const struct BroadcomV3D71Piece *piece = &pieces[__builtin_ctz(bits)];
        const uint32_t length = MIN(piece->length, most) & ~3u;
        if (length != 0) {
            known.pieces[known.count++] = (struct v3dc_known){.fragment = true, .buffer = (uint8_t)__builtin_ctz(bits), .count = length};
            [bytes appendBytes:piece->bytes length:length];
        }
    }
    void (^make)(void) = ^{
        struct Known own = known;
        const uint8_t *at = bytes.bytes;
        for (uint32_t i = 0; i < own.count; i++) {
            own.pieces[i].bytes = at;
            at += own.pieces[i].count;
        }
        [self makeFor:set known:own.pieces count:own.count];
    };
    if (BroadcomV3D71KnowsAtOnce()) {
        make();
    } else {
        BroadcomV3D71MakesBeside(make);
    }
}

/// (with the lock held) Whether a program is to be made now for numbers that came so often, with so much to draw
- (BOOL)makesAfter:(uint32_t)times work:(uint64_t)work __attribute__((objc_direct))
{
    if (_making) {
        return NO;
    }
    if (BroadcomV3D71KnowsAtOnce()) {
        return atomic_load(&all) < kAll;
    }
    if (times < kOften || work < kMuch) {
        return NO;
    }
    for (const uint64_t now = _lost != 0 ? clockNow() : 0; _lost != 0 && now - _lostAt >= kBack * kSecond; _lost--) {
        _lostAt += kBack * kSecond;
    }
    return _lost < kTries && work >= (uint64_t)kMuch << 2 * MIN(_lost, (uint32_t)kLongest) && thereIsTime();
}

/// (with the lock held) Whether numbers that nobody has seen yet are looked at: not all of those that are others in each picture
- (BOOL)looks __attribute__((objc_direct))
{
    if (_went != 0 && _went < kTooMany) {
        return YES;
    }
    const uint64_t now = clockNow();
    if (_went != 0 && now - _wentAt < kRest * kSecond) {
        return NO;
    }
    _went = 0;
    _wentAt = now;
    return YES;
}

/// (with the lock held) A place for one more: those that waited for a program and have not come for long go, or the oldest
- (void)makesRoom __attribute__((objc_direct))
{
    BroadcomV3D71KnownNumbers *oldest = nil;
    for (NSUInteger k = _sets.count; k > 0; k--) {
        BroadcomV3D71KnownNumbers *const one = _sets[k - 1];
        if (one->_state == kWatched && _uses - one->_usedAt > kOld) {
            [_sets removeObjectAtIndex:k - 1];
            continue;
        }
        const BOOL before = oldest == nil || ((one->_state == kMade) != (oldest->_state == kMade) ? oldest->_state == kMade : one->_usedAt < oldest->_usedAt);
        oldest = one->_state != kCompiling && before ? one : oldest;
    }
    if (_sets.count >= kSets) {
        [_sets removeObjectIdenticalTo:oldest];
    }
}

- (BroadcomV3D71KnownNumbers *)numbersOf:(const struct BroadcomV3D71Piece *)pieces pixels:(uint64_t)pixels
{
    if (atomic_load_explicit(&_nobodyLooks, memory_order_relaxed)) {
        return nil;
    }
    const BOOL now = BroadcomV3D71KnowsAtOnce();
    if (pixels < kFewPixels && !now) {
        return nil;
    }
    // 16 pixels take a processor of the GPU four clocks for each instruction, and there are 12 of about 1,100 MHz
    const uint64_t work = pixels * _general.fragment.instructions / 52800;
    BroadcomV3D71KnownNumbers *set = nil;
    for (int k = 0; k < 2; k++) {
        BOOL makes = NO;
        set = nil;
        os_unfair_lock_lock(&_lock);
        _uses++;
        if (!_learned) {
            _times++;
            _work += work;
            makes = [self makesAfter:_times work:_work];
        } else {
            for (BroadcomV3D71KnownNumbers *one in _sets) {
                if ([one hold:pieces]) {
                    set = one;
                    break;
                }
            }
            if (set == nil && (now || [self looks])) { // (else those that are there stay)
                set = [BroadcomV3D71KnownNumbers new];
                if ([set takes:_runs count:_count from:pieces]) {
                    [self makesRoom];
                    [_sets addObject:set];
                    _went++;
                } else {
                    set = nil;
                }
            }
            if (set != nil) {
                set->_times++;
                set->_work += work;
                set->_usedAt = _uses;
                set->_drawnAt = set->_state == kMade ? clockNow() : 0;
                if (set->_state == kMade && !set->_paid && set->_work >= kPays) {
                    set->_paid = YES;
                    _lost -= _lost != 0; // (it may have come back already)
                    _went = 0;
                }
                makes = set->_state == kWatched && [self makesAfter:set->_times work:set->_work];
                set->_state = makes ? kCompiling : set->_state;
            }
        }
        _making |= makes;
        const BOOL made = set != nil && set->_state == kMade;
        os_unfair_lock_unlock(&_lock);
        if (made) {
            return set;
        }
        if (!makes) {
            return nil;
        }
        [self makeFor:set of:pieces];
        if (!now || atomic_load(&_nobodyLooks)) { // (else a program would be made, and said to be there, that no draw gets)
            return nil;
        }
    }
    return nil;
}

@end
