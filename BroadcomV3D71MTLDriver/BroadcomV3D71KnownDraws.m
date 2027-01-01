// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#import "BroadcomV3D71KnownDraws.h"
#import "BroadcomV3D71Again.h"
#import "BroadcomV3D71Covered.h"
#import "BroadcomV3D71Device.h"
#import <os/lock.h>
#import <stdatomic.h>

enum {
    kShort = 40,        // instructions: of a program with fewer there is little to win
    kLong = 100,        // and of one with so many it is counted how many pixels have the short one
    kSets = 32,         // of numbers that one general program is watched with: a pane of glass is drawn in three parts, each with numbers of its own, and a desktop has five kinds of it (recorded)
    kPieceBytes = 1024, // of all buffers together: what v3dc_used has bits for
    kOften = 4,         // so many pictures,
    kMuch = 50000,      // and so many microseconds of the GPU's (reckoned), before a program is made: four times as much for each that did not pay
    kLongest = 3,       // beyond which the wait grows no more,
    kTries = 8,         // and beyond which none is made for that. But a try comes back every
    kBack = 600,        // seconds: tomorrow's film is to have its program
    kPays = 1000000,    // one did pay when so much has been drawn with it: a film's in the first seconds
    kRow = 8,           // and pictures in a row, with an eighth of kMuch, for which numbers get a program whatever became of others: they stay, as after somebody has let go of a slider.
    kMany = 16,         // Twice as many for each so many that did not pay,
    kLongestRow = 5,    // up to 256 pictures
    kApart = 32,        // pictures between two in which the numbers come, and it is a row all the same: films that have command buffers of their own take turns. After more nobody waits for a program for them
    kAtOnce = 6,        // so many programs one after the other, and then one a second. (The parts of a pane that slides are gone before a second is over)
    kNoted = 64,        // sums of numbers that have no place, so that they are known if they come again
    kAll = 256,         // such programs in a process. Then those go that nothing was drawn with for kBack
    kRest = 10,         // seconds before it is looked for such again; and between two lines of what they are good for
    kShare = 100,       // and making them takes no more than this part of a process's time, or five times that for numbers that stay
    kFewPixels = 5000,  // of a draw, for which finding the program costs the processor more than the GPU wins (reckoned: tools/draws.m, "films")
};

static const uint64_t kSecond = 1000000000, kAtFirst = 2000000000; // nanoseconds; that long it may take before kShare is asked

enum { kWatched, kWanted, kCompiling, kMade, kUseless }; // kWanted: is to have a program, and others are before it

static _Atomic int all;
static _Atomic uint64_t spent; // nanoseconds, on making them
static _Atomic uint32_t made, useless, found; // `found`: kept by an earlier process
static _Atomic uint64_t draws[2]; // without such a program, and with one
static os_unfair_lock listLock = OS_UNFAIR_LOCK_INIT;
static NSHashTable<BroadcomV3D71KnownDraws *> *list; // that have such programs, or had, and those of long functions that drew something large

static uint64_t clockNow(void)
{
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

static uint64_t beganAt(void)
{
    static uint64_t began;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ began = clockNow(); });
    return began;
}

/// Whether there is time for another one. (Pipelines that are made again and again begin anew each time, and only this holds for all of them together.) `stay`: for numbers that have come in many pictures in a
/// row, as those have that a person tries in the settings: five times as much
static BOOL thereIsTime(BOOL stay)
{
    return atomic_load(&spent) <= (kAtFirst + (clockNow() - beganAt()) / kShare) * (stay ? 5 : 1);
}

/// Where in some buffers the numbers are that a program goes by: of each a few words from its beginning on, and of these the bits that count
@interface BroadcomV3D71KnownPlaces : NSObject {
@public
    struct {
        uint32_t buffer, words;
    } _each[V3DC_KNOWN];
    uint32_t _count, _buffers, _words;   // `_words`: of all of them, one buffer's after the other's
    uint32_t _masks[kPieceBytes / 4];
}
@end
@implementation BroadcomV3D71KnownPlaces
@end

static uint32_t wordAt(const uint8_t *bytes, uint32_t k)
{
    uint32_t word;
    memcpy(&word, bytes + 4 * (size_t)k, sizeof(word));
    return word;
}

/// How often and when numbers came
struct Came {
    uint64_t picture, work; // of those that the pipeline drew in the last one, from 1 on; and microseconds of the GPU's in all, as reckoned
    uint32_t times, row;    // pictures; those without a longer gap until now
};

/// Whether they came in a picture that they had not come in yet
static BOOL comes(struct Came *came, uint64_t picture, uint64_t work)
{
    const BOOL another = came->picture != picture;
    if (another) {
        came->row = came->picture != 0 && picture - came->picture <= kApart ? came->row + 1 : 1;
        came->times++;
        came->picture = picture;
    }
    came->work += work;
    return another;
}

@interface BroadcomV3D71KnownNumbers () {
@public
    BroadcomV3D71KnownPlaces *_places;
    uint32_t *_held;    // the words there, with nought where a bit counts for nothing
    int _state;         // this and what follows: under the lock of the draws' object
    NSData *_bytes;     // of one that is to have a program: all that the buffers held, as -known:of: has it
    struct Came _came;  // of one with a program: since there is that
    uint64_t _drawnAt;  // by the clock: a picture with that; or since when it is of no use
    BOOL _paid, _found; // `_found`: kept by an earlier process, so it has cost nothing in this one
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
    return _places->_buffers;
}

- (BOOL)hold:(const struct BroadcomV3D71Piece *)pieces
{
    __unsafe_unretained BroadcomV3D71KnownPlaces *const places = _places;
    const uint32_t *held = _held, *masks = places->_masks;
    for (uint32_t i = 0; i < places->_count; i++) {
        const struct BroadcomV3D71Piece *piece = &pieces[places->_each[i].buffer];
        const uint32_t words = places->_each[i].words;
        if (piece->length < 4 * words) {
            return NO;
        }
        for (uint32_t from = 0; from < words; from += 16) { // (others mostly differ at once)
            uint32_t other = 0;
            for (uint32_t k = from; k < MIN(from + 16, words); k++) {
                other |= (wordAt(piece->bytes, k) & masks[k]) ^ held[k];
            }
            if (other != 0) {
                return NO;
            }
        }
        held += words;
        masks += words;
    }
    return YES;
}

/// What the buffers hold there. Nil: one is shorter
+ (instancetype)at:(BroadcomV3D71KnownPlaces *)places from:(const struct BroadcomV3D71Piece *)pieces __attribute__((objc_direct))
{
    uint32_t *held = malloc(MAX(places->_words, 1u) * sizeof(*held)), at = 0;
    for (uint32_t i = 0; i < places->_count && held != NULL; i++) {
        const struct BroadcomV3D71Piece *piece = &pieces[places->_each[i].buffer];
        if (piece->length < 4 * places->_each[i].words) {
            free(held);
            return nil;
        }
        for (uint32_t k = 0; k < places->_each[i].words; k++, at++) {
            held[at] = wordAt(piece->bytes, k) & places->_masks[at];
        }
    }
    if (held == NULL) {
        return nil;
    }
    BroadcomV3D71KnownNumbers *numbers = [self new];
    numbers->_places = places;
    numbers->_held = held;
    return numbers;
}

- (void)dealloc
{
    if (_drawing != NULL) {
        atomic_fetch_sub(&all, 1);
    }
    free(_held);
}

@end

/// A sum of what the buffers hold there. 0: one is shorter
static uint64_t sumOf(__unsafe_unretained BroadcomV3D71KnownPlaces *places, const struct BroadcomV3D71Piece *pieces)
{
    uint64_t sum = 0xcbf29ce484222325;
    uint32_t at = 0;
    for (uint32_t i = 0; i < places->_count; i++) {
        const struct BroadcomV3D71Piece *piece = &pieces[places->_each[i].buffer];
        if (piece->length < 4 * places->_each[i].words) {
            return 0;
        }
        for (uint32_t k = 0; k < places->_each[i].words; k++, at++) {
            sum = (sum ^ (wordAt(piece->bytes, k) & places->_masks[at])) * 0x9e3779b97f4a7c15;
            sum ^= sum >> 29;
        }
    }
    return sum | 1;
}

@implementation BroadcomV3D71KnownDraws {
    BroadcomV3D71Device *_device;
    BroadcomV3D71DrawingMaker _maker;
    BroadcomV3D71DrawingTaker _taker;
    struct v3dc_pipeline _general;       // (its pointers are good while something is drawn with it: whoever has the general program has this)
    uint8_t _pixels, _touches;
    uint32_t _buffers;
    os_unfair_lock _lock;                // of what follows
    BroadcomV3D71KnownNumbers *_sets[kSets];
    uint32_t _count, _at;                // `_at`: the one that was found last
    BroadcomV3D71KnownPlaces *_places;   // where the numbers are, as the last program said that was made: until then nobody knows what of a buffer belongs to a draw
    uint64_t _picture, _pictures;        // the last one's number in the process; and how many there were in which these programs drew
    uint32_t _strangers;                 // in this one: draws with numbers that have no place here
    struct {
        uint64_t sum, picture;
    } _noted[kNoted];                    // of these: when they came first, as `_pictures`
    uint32_t _next;
    struct Came _first;                  // of any numbers, until there are `_places`
    BOOL _making, _looked;               // `_looked`: for those that are kept
    uint32_t _lost;                      // of those made the ones that have not paid (yet), as far as they have not come back
    uint64_t _lostAt;                    // by the clock: from when the next one of these comes back
    uint64_t _creditAt, _credit;         // by the clock too: `_credit` nanoseconds were left then, of which a program takes a second
    struct BroadcomV3D71Again _again;    // there was no memory for one
    _Atomic BOOL _listed;
    _Atomic BOOL _nobodyLooks;           // what the compiler makes without numbers is another program. That stays so
    _Atomic uint64_t _asleep;            // nobody looks until then
    _Atomic uint64_t _drawn[2];          // pixels since the last line of BroadcomV3D71KnownDrawsText(): by the general program, by those for known numbers
    _Atomic uint32_t _instructions;      // of the last program for known numbers
}

+ (instancetype)of:(const struct BroadcomV3D71Drawing *)general device:(BroadcomV3D71Device *)device maker:(BroadcomV3D71DrawingMaker)maker taker:(BroadcomV3D71DrawingTaker)taker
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
    draws->_taker = taker;
    draws->_general = *p;
    draws->_pixels = BroadcomV3D71PixelsOf(p->fragment.code, p->fragment.instructions - p->fragment.table_words);
    draws->_touches = BroadcomV3D71Touches(p);
    draws->_buffers = p->fragment_buffers & 0x7fffffff;
    draws->_lock = OS_UNFAIR_LOCK_INIT;
    return draws;
}

- (uint32_t)buffers
{
    if (atomic_load_explicit(&_nobodyLooks, memory_order_relaxed)) {
        return 0;
    }
    const uint64_t until = atomic_load_explicit(&_asleep, memory_order_relaxed);
    return until != 0 && clockNow() < until ? 0 : _buffers;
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
    // (the vertices' programs are the same: whoever makes these sees to it. What it does with its pixels is said of it as of the general one, which draws in the end if the numbers change)
    return drawing->pixels == _pixels && (drawing->touches & ~_touches) == 0 && memcmp(&p->fragment_textures, &g->fragment_textures, sizeof(p->fragment_textures)) == 0 && (p->fragment_ahead.behind & ~g->fragment_ahead.behind) == 0
        && (p->fragment_halves & ~g->fragment_halves) == 0 && (p->fragment_buffers & ~g->fragment_buffers) == 0 && (p->fragment_far & ~g->fragment_far) == 0
        && p->fragment_written == 0 && p->render_targets == g->render_targets && p->writes_z == g->writes_z && p->disable_early_z == g->disable_early_z
        && p->reads_targets == g->reads_targets && p->sizes_points == g->sizes_points && p->writes_viewport == g->writes_viewport && p->each_sample == g->each_sample && p->uses_primitive_id == g->uses_primitive_id;
}

/// What the programs depend on, of the pieces that they were made for. Nil: nothing
static BroadcomV3D71KnownPlaces *placesOf(const struct v3dc_pipeline *programs, const struct v3dc_known *known, uint32_t count)
{
    BroadcomV3D71KnownPlaces *places = [BroadcomV3D71KnownPlaces new];
    for (uint32_t i = 0, bit = 0; i < count; i++) {
        uint32_t *const masks = &places->_masks[places->_words], words = 0; // (all pieces together are kPieceBytes at most)
        for (uint32_t k = 0; k < known[i].count / 4; k++, bit++) {
            const uint32_t word = bit / 32, shift = bit % 32;
            masks[k] = bit >= 32 * V3DC_USED_WORDS ? ~0u : (programs->fragment_used.words[word] >> shift & 1) == 0 ? 0
                : ((programs->fragment_lower[word] >> shift & 1) != 0 ? 0xffffu : 0) | ((programs->fragment_upper[word] >> shift & 1) != 0 ? 0xffff0000u : 0);
            words = masks[k] != 0 ? k + 1 : words;
        }
        if (words != 0) {
            places->_each[places->_count].buffer = known[i].buffer;
            places->_each[places->_count++].words = words;
            places->_buffers |= 1u << known[i].buffer;
            places->_words += words;
        }
    }
    return places->_count != 0 ? places : nil;
}

/// Its programs may have to go for others, and it is told how much was drawn with them
- (void)lists __attribute__((objc_direct))
{
    if (atomic_load_explicit(&_listed, memory_order_relaxed) || atomic_exchange(&_listed, YES)) {
        return;
    }
    os_unfair_lock_lock(&listLock);
    list = list ?: [NSHashTable weakObjectsHashTable];
    [list addObject:self];
    os_unfair_lock_unlock(&listLock);
}

/// (with the lock held)
- (void)drops:(uint32_t)k into:(NSMutableArray *)gone __attribute__((objc_direct))
{
    [gone addObject:_sets[k]]; // (let go of without the lock)
    _sets[k] = _sets[--_count];
    _sets[_count] = nil;
}

/// Those go that nothing has been drawn with for long
- (void)forgets __attribute__((objc_direct))
{
    const uint64_t now = clockNow();
    NSMutableArray *gone = [NSMutableArray array];
    os_unfair_lock_lock(&_lock);
    for (uint32_t k = _count; k > 0; k--) {
        if (_sets[k - 1]->_state == kMade && now - MIN(_sets[k - 1]->_drawnAt, now) >= kBack * kSecond) {
            [self drops:k - 1 into:gone];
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

/// (with the lock held) These numbers have what they were watched for
- (void)replaces:(BroadcomV3D71KnownNumbers *)set by:(BroadcomV3D71KnownNumbers *)other into:(NSMutableArray *)gone __attribute__((objc_direct))
{
    uint32_t k = 0;
    while (k < _count && _sets[k] != set) {
        k++;
    }
    if (k < _count) {
        [gone addObject:set];
        _sets[k] = other;
    } else if (_count < kSets || [self makesRoom:gone]) {
        _sets[_count++] = other;
    }
}

/// (with the lock held) What is left of the time for programs one after the other
- (uint64_t)creditNow __attribute__((objc_direct))
{
    const uint64_t now = clockNow();
    _credit = MIN(_credit + (_creditAt != 0 ? now - MIN(_creditAt, now) : kAtOnce * kSecond), kAtOnce * kSecond);
    _creditAt = now;
    return _credit;
}

#pragma mark For the next process

/// What is kept of one with its program
- (void)keeps:(BroadcomV3D71KnownNumbers *)set __attribute__((objc_direct))
{
    BroadcomV3D71KnownPlaces *const places = set->_places;
    struct BroadcomV3D71KeptNumbers one = {.count = places->_count, .masks = places->_masks, .held = set->_held, .programs = set->_drawing->programs};
    for (uint32_t i = 0; i < places->_count; i++) {
        one.pieces[i].buffer = places->_each[i].buffer;
        one.pieces[i].words = places->_each[i].words;
    }
    BroadcomV3D71KeepNumbers(_device, &_general, &one);
}

/// One that was kept: among the others, if it is as good as when it was made
- (void)takes:(const struct BroadcomV3D71KeptNumbers *)one __attribute__((objc_direct))
{
    BroadcomV3D71KnownPlaces *places = [BroadcomV3D71KnownPlaces new];
    BOOL right = one->count != 0 && one->count <= V3DC_KNOWN;
    for (uint32_t i = 0; i < one->count && right; i++) {
        const uint32_t buffer = one->pieces[i].buffer, words = one->pieces[i].words;
        right = buffer < 31 && (_buffers >> buffer & 1) != 0 && (places->_buffers >> buffer & 1) == 0 && words != 0 && words <= kPieceBytes / 4 - places->_words;
        if (right) {
            places->_each[i].buffer = buffer;
            places->_each[i].words = words;
            places->_buffers |= 1u << buffer;
            places->_words += words;
            places->_count++;
        }
    }
    uint32_t *held = right ? malloc(places->_words * sizeof(*held)) : NULL;
    const struct BroadcomV3D71Drawing *drawing = NULL;
    id holder = nil;
    if (held != NULL && atomic_load(&all) < kAll) {
        holder = _taker(one->programs, &drawing); // (which frees them, whatever comes of it)
    } else {
        BroadcomV3D71FreePrograms(one->programs);
    }
    if (holder == nil || holder == NSNull.null || ![self betters:drawing]) {
        free(held);
        return;
    }
    memcpy(places->_masks, one->masks, places->_words * sizeof(uint32_t));
    for (uint32_t k = 0; k < places->_words; k++) {
        held[k] = one->held[k] & one->masks[k];
    }
    BroadcomV3D71KnownNumbers *const set = [BroadcomV3D71KnownNumbers new];
    set->_places = places;
    set->_held = held;
    set->_holder = holder;
    set->_drawing = drawing;
    set->_state = kMade;
    set->_found = YES;
    set->_drawnAt = clockNow();
    atomic_fetch_add(&all, 1);
    atomic_fetch_add(&found, 1);
    const struct v3dc_program *now = &drawing->programs->fragment;
    atomic_store(&_instructions, now->instructions - now->table_words);
    [self lists];
    os_unfair_lock_lock(&_lock);
    BOOL room = _count < kSets;
    for (uint32_t k = 0; k < _count && room; k++) { // (one that has been made meanwhile, for the same)
        room = _sets[k]->_state != kMade || _sets[k]->_places->_words != places->_words || memcmp(_sets[k]->_places->_masks, places->_masks, places->_words * sizeof(uint32_t)) != 0
            || memcmp(_sets[k]->_held, held, places->_words * sizeof(uint32_t)) != 0;
    }
    if (room) {
        set->_came = (struct Came){.picture = _pictures, .row = 1, .times = 1};
        _places = _places ?: places;
        _sets[_count++] = set;
    }
    os_unfair_lock_unlock(&_lock);
}

/// When its numbers are looked at for the first time. Until those that are kept are here the general program draws
- (void)looksForKept __attribute__((objc_direct))
{
    __weak BroadcomV3D71KnownDraws *weak = self;
    BroadcomV3D71KeptFor(_device, &_general, ^(const struct BroadcomV3D71KeptNumbers *one) {
        BroadcomV3D71KnownDraws *const own = one != NULL ? weak : nil;
        if (own != nil) {
            [own takes:one];
        } else if (one != NULL) {
            BroadcomV3D71FreePrograms(one->programs);
        }
    });
}

#pragma mark Making them

/// The programs for what `known` has of the buffers. `set`: the one that they are for; nil: the first ones, by which it is found out where the numbers are
- (void)makeFor:(BroadcomV3D71KnownNumbers *)set known:(const struct v3dc_known *)known count:(uint32_t)count __attribute__((objc_direct))
{
    NSMutableArray *gone = [NSMutableArray array];
    if (!BroadcomV3D71KnowsAtOnce() && (!thereIsTime(YES) || !thereIsRoom())) { // (others were made before this one's turn came)
        os_unfair_lock_lock(&_lock);
        for (uint32_t k = 0; k < _count; k++) {
            _sets[k]->_state = _sets[k]->_state == kWanted || _sets[k] == set ? kWatched : _sets[k]->_state;
        }
        _making = NO;
        os_unfair_lock_unlock(&_lock);
        return;
    }
    const uint64_t began = clockNow();
    const struct BroadcomV3D71Drawing *drawing = NULL;
    const id may = set != nil ? self : _maker(NULL, 0, &drawing);
    const BOOL never = may == NSNull.null; // not for any numbers
    id holder = may != nil && !never ? _maker(known, count, &drawing) : nil;
    const BOOL refused = holder == NSNull.null; // for these
    holder = refused ? nil : holder;
    const BOOL failed = holder == nil && !refused && !never; // for want of memory, perhaps
    BroadcomV3D71KnownPlaces *const places = holder != nil ? placesOf(drawing->programs, known, count) : nil;
    struct BroadcomV3D71Piece pieces[31] = {{0}};
    for (uint32_t i = 0; i < count; i++) {
        pieces[known[i].buffer] = (struct BroadcomV3D71Piece){known[i].buffer, known[i].count, known[i].bytes};
    }
    BroadcomV3D71KnownNumbers *const numbers = places != nil ? [BroadcomV3D71KnownNumbers at:places from:pieces] : nil;
    const BOOL better = numbers != nil && [self betters:drawing];
    const uint64_t took = clockNow() - began;
    atomic_fetch_add(&spent, took);
    if (better) {
        numbers->_holder = holder;
        numbers->_drawing = drawing;
        numbers->_drawnAt = clockNow();
        atomic_fetch_add(&all, 1);
        atomic_fetch_add(&made, 1);
        [self lists];
        const struct v3dc_program *now = &drawing->programs->fragment, *then = &_general.fragment;
        atomic_store(&_instructions, now->instructions - now->table_words);
        [_device note:[NSString stringWithFormat:@"%s with known numbers: %u instructions for %u, %llu ms", _general.fragment_name, now->instructions - now->table_words,
                                                 then->instructions - then->table_words, took / 1000000]];
    } else {
        atomic_fetch_add(&useless, 1);
    }
    os_unfair_lock_lock(&_lock);
    _making = NO;
    if (_lost++ == 0) { // (one that is of no use, or that could not be made, has cost as much)
        _lostAt = clockNow();
    }
    const uint64_t credit = [self creditNow];
    _credit = credit - MIN(credit, kSecond);
    if (failed) { // the next time, then
        BroadcomV3D71FailedForNow(&_again, kBroadcomV3D71FailedSeconds, began);
        _first = (struct Came){0};
        if (set != nil) {
            set->_state = kWatched;
            set->_came = (struct Came){.picture = _pictures};
        }
    } else if (never) {
        atomic_store(&_nobodyLooks, YES);
    } else if (numbers != nil) {
        numbers->_state = better ? kMade : kUseless;
        numbers->_drawnAt = clockNow();
        numbers->_came = (struct Came){.picture = _pictures, .row = 1, .times = 1};
        if (_places == nil || memcmp(_places->_each, places->_each, sizeof(places->_each)) != 0 || memcmp(_places->_masks, places->_masks, sizeof(places->_masks)) != 0) {
            _places = places;
            memset(_noted, 0, sizeof(_noted)); // sums of other words
        } else {
            numbers->_places = _places; // (one for all)
        }
        [self replaces:set by:numbers into:gone];
        BroadcomV3D71IsThere(&_again, kBroadcomV3D71FailedSeconds);
    } else if (set != nil) {
        set->_state = kUseless;
        set->_drawnAt = clockNow();
    } else { // nothing that it depends on, or no program for these numbers: later there may be others
        _first = (struct Came){0};
        atomic_store(&_asleep, clockNow() + kBack * kSecond);
    }
    os_unfair_lock_unlock(&_lock);
}

/// Contents of the buffers, one after the other
struct Known {
    struct v3dc_known pieces[V3DC_KNOWN]; // (their `bytes` are found when they are needed)
    uint32_t count;
};

/// What the buffers hold now: this and its bytes. Nil: nothing is known, as the GPU writes them all
- (NSData *)known:(const struct BroadcomV3D71Piece *)pieces __attribute__((objc_direct))
{
    const uint32_t most = kPieceBytes / (uint32_t)MAX(__builtin_popcount(_buffers), 1) & ~3u;
    struct Known known;
    memset(&known, 0, sizeof(known));
    NSMutableData *all = [NSMutableData dataWithLength:sizeof(known)];
    for (uint32_t bits = _buffers; bits != 0 && known.count < V3DC_KNOWN; bits &= bits - 1) {
        const struct BroadcomV3D71Piece *piece = &pieces[__builtin_ctz(bits)];
        const uint32_t length = MIN(piece->length, most) & ~3u;
        if (length != 0) {
            known.pieces[known.count++] = (struct v3dc_known){.fragment = true, .buffer = (uint8_t)__builtin_ctz(bits), .count = length};
            [all appendBytes:piece->bytes length:length];
        }
    }
    memcpy(all.mutableBytes, &known, sizeof(known));
    return known.count != 0 ? all : nil;
}

/// That, in time, with these; and then for the next set that is to have a program
- (void)makeFor:(BroadcomV3D71KnownNumbers *)set of:(NSData *)known __attribute__((objc_direct))
{
    void (^make)(void) = ^{
        struct Known own;
        memcpy(&own, known.bytes, sizeof(own));
        const uint8_t *at = (const uint8_t *)known.bytes + sizeof(own);
        for (uint32_t i = 0; i < own.count; i++) {
            own.pieces[i].bytes = at;
            at += own.pieces[i].count;
        }
        [self makeFor:set known:own.pieces count:own.count];
        [self makesNext];
    };
    if (BroadcomV3D71KnowsAtOnce()) {
        make();
    } else {
        BroadcomV3D71MakesBeside(make);
    }
}

/// Of the sets that are to have a program the one with the most to draw, if there is time
- (void)makesNext __attribute__((objc_direct))
{
    BroadcomV3D71KnownNumbers *next = nil;
    os_unfair_lock_lock(&_lock);
    for (uint32_t k = 0; k < _count && !_making; k++) {
        if (_sets[k]->_state == kWanted && (next == nil || _sets[k]->_came.work > next->_came.work)) {
            next = _sets[k];
        }
    }
    if (next != nil && _pictures - next->_came.picture <= kApart && [self creditNow] >= kSecond && BroadcomV3D71TriesNow(&_again)) {
        next->_state = kCompiling;
        _making = YES;
    } else {
        next = nil;
    }
    os_unfair_lock_unlock(&_lock);
    if (next != nil) {
        [self makeFor:next of:next->_bytes];
    }
}

/// (with the lock held) Whether numbers that came like this are to have a program
- (BOOL)wants:(const struct Came *)came __attribute__((objc_direct))
{
    if (BroadcomV3D71KnowsAtOnce()) {
        return atomic_load(&all) < kAll;
    }
    const BOOL stays = came->row >= (uint32_t)kRow << MIN(_lost / kMany, (uint32_t)kLongestRow) && came->work >= kMuch / 8;
    if (!stays && (came->times < kOften || came->work < kMuch)) {
        return NO;
    }
    const uint64_t now = clockNow();
    for (; _lost != 0 && now - _lostAt >= kBack * kSecond; _lost--) {
        _lostAt += kBack * kSecond;
    }
    const BOOL much = _lost < kTries && came->times >= kOften && came->work >= (uint64_t)kMuch << 2 * MIN(_lost, (uint32_t)kLongest);
    return ((much && thereIsTime(NO)) || (stays && [self creditNow] >= kSecond && thereIsTime(YES))) && BroadcomV3D71TriesNow(&_again);
}

/// (with the lock held) A place for one more. NO: all of them come in these pictures. Else one goes that has not come for some: one that has no program, or the one that has not for the longest
- (BOOL)makesRoom:(NSMutableArray *)gone __attribute__((objc_direct))
{
    if (_count < kSets) {
        return YES;
    }
    uint32_t oldest = kSets;
    for (uint32_t k = 0; k < _count; k++) {
        if (_sets[k]->_state == kCompiling || _pictures - _sets[k]->_came.picture <= kApart) {
            continue;
        }
        const BOOL has = _sets[k]->_state == kMade, had = oldest != kSets && _sets[oldest]->_state == kMade;
        if (oldest == kSets || (has != had ? had : _sets[k]->_came.picture < _sets[oldest]->_came.picture)) {
            oldest = k;
        }
    }
    if (oldest == kSets) {
        return NO;
    }
    [self drops:oldest into:gone];
    return YES;
}

/// (with the lock held) The set whose numbers these are. If there is none and they were there in a picture before this one too, or `now`, a new one. Those that come for the first time are only noted, and not all of
/// them where a picture has very many
- (BroadcomV3D71KnownNumbers *)setOf:(const struct BroadcomV3D71Piece *)pieces now:(BOOL)now into:(NSMutableArray *__strong *)gone __attribute__((objc_direct))
{
    BroadcomV3D71KnownNumbers *found = nil;
    for (uint32_t i = 0; i < _count; i++) {
        const uint32_t k = (_at + i) % _count;
        __unsafe_unretained BroadcomV3D71KnownNumbers *const one = _sets[k];
        if ((found == nil || one->_state == kMade) && [one hold:pieces]) {
            found = one;
            _at = k;
            if (one->_state == kMade) {
                return found;
            }
        }
    }
    if (found != nil) {
        return found;
    }
    if (!now) {
        if (_strangers >= kNoted / 2) {
            return nil;
        }
        _strangers++;
        const uint64_t sum = sumOf(_places, pieces);
        uint32_t k = 0;
        while (k < kNoted && _noted[k].sum != sum) {
            k++;
        }
        if (sum == 0 || k == kNoted || _noted[k].picture == _pictures) {
            if (sum != 0 && k == kNoted) {
                _noted[_next].sum = sum;
                _noted[_next].picture = _pictures;
                _next = (_next + 1) % kNoted;
            }
            return nil;
        }
    }
    *gone = _count < kSets ? nil : [NSMutableArray array];
    if (![self makesRoom:*gone]) {
        return nil;
    }
    found = [BroadcomV3D71KnownNumbers at:_places from:pieces];
    if (found != nil) {
        _at = _count;
        _sets[_count++] = found;
    }
    return found;
}

- (BroadcomV3D71KnownNumbers *)numbersOf:(const struct BroadcomV3D71Piece *)pieces pixels:(uint64_t)pixels picture:(uint64_t)picture
{
    const BOOL now = BroadcomV3D71KnowsAtOnce();
    if (atomic_load_explicit(&_nobodyLooks, memory_order_relaxed) || (pixels < kFewPixels && !now)) {
        return nil;
    }
    // 16 pixels take a processor of the GPU four clocks for each instruction, and there are 12 of about 1,100 MHz
    const uint64_t work = pixels * _general.fragment.instructions / 52800;
    for (int k = 0; k < 2; k++) {
        BOOL makes = NO;
        BroadcomV3D71KnownNumbers *set = nil;
        NSMutableArray *gone = nil;
        NSData *known = nil;
        os_unfair_lock_lock(&_lock);
        const BOOL looks = !_looked && _taker != nil && !now;
        BOOL keeps = NO;
        _looked = YES;
        if (picture > _picture) {
            _picture = picture;
            _pictures++;
            _strangers = 0;
        }
        if (_places == nil) {
            comes(&_first, _pictures, work);
            makes = !_making && [self wants:&_first];
            known = makes ? [self known:pieces] : nil;
            if (makes && known == nil) {
                makes = NO;
                _first = (struct Came){0};
            }
        } else if ((set = [self setOf:pieces now:now into:&gone]) != nil) {
            if (set->_state == kUseless && clockNow() - set->_drawnAt >= kBack * kSecond) { // (the same numbers should come to the same program, but nothing is said for good)
                set->_state = kWatched;
                set->_came = (struct Came){.picture = _pictures};
            }
            const BOOL another = comes(&set->_came, _pictures, work);
            if (set->_state == kMade) {
                set->_drawnAt = another ? clockNow() : set->_drawnAt;
                if (!set->_paid && set->_came.work >= kPays) {
                    set->_paid = YES;
                    keeps = _taker != nil && !now;
                    _lost -= !set->_found && _lost != 0; // (it may have come back already)
                }
            } else if ((set->_state == kWatched && [self wants:&set->_came]) || (set->_state == kWanted && !_making && [self creditNow] >= kSecond)) {
                set->_bytes = set->_bytes ?: [self known:pieces];
                makes = !_making && set->_bytes != nil;
                set->_state = makes ? kCompiling : set->_bytes != nil ? kWanted : kWatched;
                known = set->_bytes;
            }
        }
        _making |= makes;
        const BOOL there = set != nil && set->_state == kMade;
        os_unfair_lock_unlock(&_lock);
        if (looks) {
            [self looksForKept];
        }
        if (keeps) {
            [self keeps:set];
        }
        if (there) {
            return set;
        }
        if (!makes) {
            return nil;
        }
        [self makeFor:set of:known];
        if (!now || atomic_load(&_nobodyLooks)) { // (else a program would be made, and said to be there, that no draw gets)
            return nil;
        }
    }
    return nil;
}

#pragma mark What it is good for

- (void)drew:(uint64_t)pixels known:(BOOL)known
{
    atomic_fetch_add_explicit(&draws[known], 1, memory_order_relaxed);
    if (pixels < kFewPixels || _general.fragment.instructions - _general.fragment.table_words < kLong) {
        return;
    }
    atomic_fetch_add_explicit(&_drawn[known], pixels, memory_order_relaxed);
    [self lists];
}

/// The function's name with what was drawn since the last time, by the general program and by the others
- (void)tells:(NSMutableDictionary<NSString *, NSMutableArray<NSNumber *> *> *)into __attribute__((objc_direct))
{
    const uint64_t without = atomic_exchange(&_drawn[0], 0), with = atomic_exchange(&_drawn[1], 0);
    if (without + with == 0) {
        return;
    }
    NSString *const name = @(_general.fragment_name);
    NSMutableArray<NSNumber *> *const before = into[name];
    const uint32_t then = _general.fragment.instructions - _general.fragment.table_words, now = atomic_load(&_instructions);
    into[name] = [NSMutableArray arrayWithObjects:@(before[0].unsignedLongLongValue + without), @(before[1].unsignedLongLongValue + with), @(MAX(before[2].unsignedIntValue, then)),
                                                  @(MAX(before[3].unsignedIntValue, now)), nil];
}

@end

void BroadcomV3D71KnownDrawsCounts(uint64_t counts[5])
{
    counts[0] = atomic_load(&made);
    counts[1] = atomic_load(&useless);
    counts[2] = atomic_load(&draws[0]);
    counts[3] = atomic_load(&draws[1]);
    counts[4] = atomic_load(&found);
}

NSString *BroadcomV3D71KnownDrawsText(void)
{
    static uint64_t last; // (one thread at a time says what v3dperf has to say)
    const uint64_t now = clockNow(), from = last != 0 ? last : beganAt();
    if (now - from < kRest * kSecond) {
        return nil;
    }
    last = now;
    os_unfair_lock_lock(&listLock);
    NSArray<BroadcomV3D71KnownDraws *> *const each = list.allObjects;
    os_unfair_lock_unlock(&listLock);
    NSMutableDictionary<NSString *, NSMutableArray<NSNumber *> *> *const drawn = [NSMutableDictionary dictionary];
    for (BroadcomV3D71KnownDraws *draws in each) {
        [draws tells:drawn];
    }
    if (drawn.count == 0) {
        return nil;
    }
    NSArray<NSString *> *const order = [drawn keysSortedByValueUsingComparator:^NSComparisonResult(NSArray<NSNumber *> *a, NSArray<NSNumber *> *b) {
        const double x = (a[0].doubleValue + a[1].doubleValue) * a[2].doubleValue, y = (b[0].doubleValue + b[1].doubleValue) * b[2].doubleValue;
        return x > y ? NSOrderedAscending : x < y ? NSOrderedDescending : NSOrderedSame;
    }];
    enum { kTold = 5 };
    NSMutableString *const text = [NSMutableString stringWithFormat:@"v3dperf: pixels that draws of long functions may fill, covered ones too, in %.1f s, and how many had a program for the draw's numbers:", (double)(now - from) / 1e9];
    for (NSUInteger k = 0; k < order.count && k < kTold; k++) {
        NSArray<NSNumber *> *const of = drawn[order[k]];
        const double pixels = of[0].doubleValue + of[1].doubleValue;
        [text appendFormat:@" %@ %.2f million, %.1f%%", order[k], pixels / 1e6, 100 * of[1].doubleValue / pixels];
        [text appendString:of[1].unsignedLongLongValue != 0 ? [NSString stringWithFormat:@" (%@ instructions for %@);", of[3], of[2]] : [NSString stringWithFormat:@" (of %@ instructions);", of[2]]];
    }
    [text appendFormat:@"%@ kept from before: %u; made so far: %u, and %u of no use, in %.2f s; there now: %d", order.count > kTold ? [NSString stringWithFormat:@" and %lu more;", (unsigned long)(order.count - kTold)] : @"",
                       atomic_load(&found), atomic_load(&made), atomic_load(&useless), (double)atomic_load(&spent) / 1e9, atomic_load(&all)];
    return text;
}
