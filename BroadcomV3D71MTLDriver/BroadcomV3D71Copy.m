// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Copy.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71Copy.h"
#import "BroadcomV3D71Again.h"
#import "BroadcomV3D71Buffer.h"
#import "BroadcomV3D71Device.h"
#import "BroadcomV3D71Pace.h"
#import "BroadcomV3D71Texture.h"
#import <dlfcn.h>
#import <objc/runtime.h>
#import <ptrauth.h>
#import <stdatomic.h>

#pragma mark When a surface was written

// IOSurfaceLock for writing raises a surface's seed, and IOSurfaceUnlock does not, whatever IOSurfaceRef.h says. Nor does a lock for
// reading wait for a program that writes. So the seed alone tells when a picture was begun and never that it is finished: a copy made
// in between would have the half-drawn window ever after.
//
// The kernel counts the ends too. Each surface has a page that the kernel shares with the programs that have the surface. The seed is
// there, and after it a number that goes up at the end of each lock for writing. No function of IOSurface.framework gives that
// one to a program, but IOSurfaceGetSeed reads the seed from the same page: it is found by way of that function, and nothing is
// changed there.
//
// So the place of the page is worked out when the program runs. An IOSurfaceRef has to be an object with one pointer in it, `_impl`,
// and the function that gets the seed through that has to be as short as expected here. Its first load says where the page's address lies,
// so that the two addresses which are followed here are those that IOSurfaceGetSeed itself follows, whatever this
// macOS keeps there. That is not relied on: a surface of our own then has to show that the
// number after the seed does what it should. If any of this is otherwise, the ends are not seen, the log says so, and copies
// are made more often (-isDoubtful).
static ptrdiff_t clientAt, pageAt; // in a surface, and in what its `_impl` points to

/// The surface's page, as numbers of 32 bits: 3 is the seed, 4 counts the ends
static const uint32_t *pageOf(IOSurfaceRef surface)
{
    const char *client = *(const char *const *)((const char *)surface + clientAt);
    return *(const uint32_t *const *)(client + pageAt);
}

static uint32_t numberOf(IOSurfaceRef surface, unsigned k)
{
    return __atomic_load_n(&pageOf(surface)[k], __ATOMIC_ACQUIRE); // before the pixels, which are read after it
}

/// Where IOSurfaceGetSeed finds the page. NO: it is not as described above.
static BOOL findPage(IOSurfaceRef surface)
{
    Class class = object_getClass((__bridge id)surface);
    const Ivar client = class_getInstanceVariable(class, "_impl");
    const void *function = dlsym(RTLD_DEFAULT, "IOSurfaceClientGetSeed");
    if (client == NULL || function == NULL || class_getInstanceSize(class) != (size_t)ivar_getOffset(client) + sizeof(void *)) {
        return NO;
    }
    const uint32_t *code = ptrauth_strip(function, ptrauth_key_function_pointer);
    if (code[0] == 0xd503245f) { // bti c
        code++;
    }
    const uint32_t through = code[0] & 0x1f; // the register that has the page
    if ((code[0] & 0xffc003e0) != 0xf9400000 || code[1] != (0xb9400c00 | through << 5) || code[2] != 0xd65f03c0) {
        return NO;
    }
    clientAt = ivar_getOffset(client);
    pageAt = (code[0] >> 10 & 0xfff) * 8;
    return YES;
}

/// Whether the numbers of a surface that nobody else has go up when they should, and only then. `asked`: NO if it could not be written, which says nothing of them
static BOOL countsEnds(IOSurfaceRef surface, BOOL *asked)
{
    for (uint32_t round = 0; round < 2; round++) {
        const uint32_t seed = IOSurfaceGetSeed(surface), ends = numberOf(surface, 4);
        if (IOSurfaceLock(surface, 0, NULL) != KERN_SUCCESS) {
            *asked = NO;
            return NO;
        }
        const BOOL begun = IOSurfaceGetSeed(surface) == seed + 1 && numberOf(surface, 3) == seed + 1 && numberOf(surface, 4) == ends;
        IOSurfaceUnlock(surface, 0, NULL);
        const BOOL ended = numberOf(surface, 3) == seed + 1 && numberOf(surface, 4) == ends + 1;
        IOSurfaceLock(surface, kIOSurfaceLockReadOnly, NULL);
        IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, NULL);
        if (!begun || !ended || numberOf(surface, 3) != seed + 1 || numberOf(surface, 4) != ends + 1) {
            return NO;
        }
    }
    return YES;
}

static _Atomic uint32_t gApart; // how many more beginnings than ends a surface has that nobody writes

// Asked once. Only if there was no surface to ask it of nobody has answered: then it is asked again, once a second at most, and taken for a NO meanwhile
BOOL BroadcomV3D71SeesEnds(void)
{
    enum { kUnknown, kSees, kDoesNot };
    static _Atomic int answer;
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    static struct BroadcomV3D71Again again;
    const int known = atomic_load_explicit(&answer, memory_order_acquire);
    if (__builtin_expect(known != kUnknown, YES)) {
        return known == kSees;
    }
    os_unfair_lock_lock(&lock);
    if (atomic_load(&answer) == kUnknown && BroadcomV3D71IsDue(&again)) {
        const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth : @16, (id)kIOSurfaceHeight : @16,
                                                                          (id)kIOSurfaceBytesPerElement : @4});
        // V3DSEEDONLY: for tools: as where they are not seen
        BOOL asked = surface != NULL;
        const BOOL sees = surface != NULL && getenv("V3DSEEDONLY") == NULL && findPage(surface) && countsEnds(surface, &asked);
        atomic_store(&gApart, sees ? IOSurfaceGetSeed(surface) - numberOf(surface, 4) : 0);
        if (surface != NULL) {
            CFRelease(surface);
        }
        if (asked) {
            BroadcomV3D71IsThere(&again, kBroadcomV3D71FailedSurface);
            atomic_store_explicit(&answer, sees ? kSees : kDoesNot, memory_order_release);
        } else {
            BroadcomV3D71FailedForNow(&again, kBroadcomV3D71FailedSurface, began);
        }
    }
    os_unfair_lock_unlock(&lock);
    return atomic_load(&answer) == kSees;
}

struct BroadcomV3D71Writes BroadcomV3D71WritesOf(IOSurfaceRef surface)
{
    if (surface == NULL) {
        return (struct BroadcomV3D71Writes){0};
    }
    const uint32_t ended = BroadcomV3D71SeesEnds() ? numberOf(surface, 4) : 0;
    return (struct BroadcomV3D71Writes){.begun = IOSurfaceGetSeed(surface), .ended = ended};
}

BOOL BroadcomV3D71IsAtRest(struct BroadcomV3D71Writes writes)
{
    return BroadcomV3D71SeesEnds() && writes.begun - writes.ended == atomic_load(&gApart);
}

#pragma mark Shapes

// In sets of four: with one place for each shape, two that want the same one take it from each other, so that neither is ever known
// when it is asked for. 512 x 128 and 1024 x 64 do, which the glass of one picture has both. What is written at the same time by two threads costs no
// more than the time of a copy.
enum { kShapeSets = 64, kShapeWays = 4 };
static _Atomic uint32_t shapes[kShapeSets][kShapeWays]; // odd: such textures are sampled; even: the last one that had a copy early was not
static _Atomic uint8_t shapeNext[kShapeSets];           // which of the four goes when a fifth comes

uint32_t BroadcomV3D71ShapeOf(NSUInteger width, NSUInteger height, NSUInteger format, NSUInteger levels)
{
    // sizes go up to 16384, 15 bits each, and formats to 10 bits: mixed, as they do not fit. Twice, as sizes are powers of two too often for once
    uint64_t all = ((uint64_t)width | (uint64_t)height << 16 | (uint64_t)format << 32 | (uint64_t)levels << 48) * 0x9e3779b97f4a7c15u;
    all = (all ^ all >> 29) * 0xbf58476d1ce4e5b9u;
    return (uint32_t)(all >> 32) | 1;
}

/// Where a shape is, or NULL
static _Atomic uint32_t *placeOf(uint32_t shape)
{
    for (int way = 0; way < kShapeWays; way++) {
        _Atomic uint32_t *place = &shapes[shape >> 26][way];
        if ((atomic_load_explicit(place, memory_order_relaxed) | 1) == shape) {
            return place;
        }
    }
    return NULL;
}

BOOL BroadcomV3D71IsSampledLater(uint32_t shape)
{
    static int always;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *said = getenv("V3DEARLY");
        always = said == NULL ? -1 : atoi(said);
    });
    _Atomic uint32_t *place = placeOf(shape);
    return always >= 0 ? always != 0 : place != NULL && atomic_load_explicit(place, memory_order_relaxed) == shape;
}

void BroadcomV3D71LearnShape(uint32_t shape, BOOL sampled)
{
    _Atomic uint32_t *place = placeOf(shape);
    if (sampled) {
        const uint32_t set = shape >> 26;
        place = place ?: &shapes[set][atomic_fetch_add_explicit(&shapeNext[set], 1, memory_order_relaxed) % kShapeWays];
        atomic_store_explicit(place, shape, memory_order_relaxed);
    } else if (place != NULL) {
        atomic_store_explicit(place, shape & ~1u, memory_order_relaxed);
    }
}

BOOL BroadcomV3D71WasUnused(uint32_t shape)
{
    _Atomic uint32_t *place = placeOf(shape);
    return place != NULL && atomic_load_explicit(place, memory_order_relaxed) == (shape & ~1u);
}

#pragma mark -

static _Atomic uint64_t gGivenBack;

uint64_t BroadcomV3D71CopiesGivenBack(void)
{
    return atomic_load(&gGivenBack);
}

int BroadcomV3D71GivesBackFrom;

__attribute__((constructor)) static void looksWhenToGiveBack(void)
{
    const char *said = getenv("V3DGIVEBACKAT");
    BroadcomV3D71GivesBackFrom = said != NULL ? MAX(atoi(said), 0) : 0;
}

void BroadcomV3D71GiveBackNow(BroadcomV3D71Device *device)
{
    BROADCOMV3D71_PACE(GivesBack);
    [device.copies dropUnusedFor:0];
}

static _Atomic BOOL anyOwes;

BOOL BroadcomV3D71AnyOwes(void)
{
    return atomic_load_explicit(&anyOwes, memory_order_acquire);
}

@implementation BroadcomV3D71Copy {
@package
    // of a surface's copy, with the lock of all copies. The surface is held, so that no other gets its number meanwhile; that does not
    // make it count as in use.
    IOSurfaceRef _surface;
    NSUInteger _plane, _width, _height, _pixelBytes;
    NSUInteger _textures;
    uint64_t _left;   // when the last of them went
    uint64_t _counts; // the bytes that it had then
}

- (instancetype)init
{
    self = [super init];
    if (self != nil) {
        _making = OS_UNFAIR_LOCK_INIT;
        _lock = OS_UNFAIR_LOCK_INIT;
        _made = UINT64_MAX;
    }
    return self;
}

- (void)dealloc
{
    if (_early) {
        BroadcomV3D71LearnShape(_shape, NO);
    }
    if (_surface != NULL) {
        CFRelease(_surface);
    }
    free(_running);
    free(_lacking);
}

- (void)beginsWriting:(struct BroadcomV3D71Range)range
{
    if (_runningCount == _runningRoom) {
        _runningRoom = MAX(2 * _runningRoom, 4u);
        _running = reallocf(_running, _runningRoom * sizeof(_running[0]));
        if (_running == NULL) {
            abort(); // no 64 bytes for this program
        }
    }
    _running[_runningCount++] = range;
    _seenNow = NO;
}

- (void)endsWriting:(struct BroadcomV3D71Range)range
{
    for (unsigned k = 0; k < _runningCount; k++) {
        if (memcmp(&_running[k], &range, sizeof(range)) == 0) {
            _running[k] = _running[--_runningCount];
            return;
        }
    }
}

- (BOOL)isWritingLevel:(uint32_t)level slice:(uint32_t)slice
{
    for (unsigned k = 0; k < _runningCount; k++) {
        const struct BroadcomV3D71Range r = _running[k];
        if (level >= r.level && level - r.level < r.levels && slice >= r.slice && slice - r.slice < r.slices) {
            return YES;
        }
    }
    return NO;
}

- (BOOL)owesRows:(struct BroadcomV3D71Range)range of:(BroadcomV3D71Texture *)texture
{
    _readPast = 0;
    if (atomic_exchange(&_overwritten, NO)) {
        _owedCount = 0;
    }
    for (unsigned k = 0; k < _owedCount; k++) {
        const struct BroadcomV3D71Range r = _owed[k];
        if (range.level >= r.level && range.level + range.levels <= r.level + r.levels && range.slice >= r.slice && range.slice + range.slices <= r.slice + r.slices) {
            return YES;
        }
    }
    if (_owedCount == sizeof(_owed) / sizeof(_owed[0])) {
        return NO;
    }
    _owed[_owedCount++] = range;
    _owner = texture;
    atomic_store(&_owes, YES);
    atomic_store(&anyOwes, YES);
    return YES;
}

- (BroadcomV3D71Memory *)held
{
    if (_memory == nil && _dropped != nil) {
        _memory = _dropped;
        _dropped = nil;
        atomic_store(&_bytes, _memory.length);
    }
    return _memory;
}

// Whoever makes the copy holds its memory, which is therefore found again (-held) if it was given up meanwhile: this is never called while
// somebody does.
- (void)cpuBegins
{
    os_unfair_lock_lock(&_lock);
    BroadcomV3D71Memory *memory = [self held];
    const BOOL needs = memory.cached && !_seenNow;
    _seenNow = _runningCount == 0 && _storing == 0; // from before: a job that begins meanwhile says NO again
    os_unfair_lock_unlock(&_lock);
    if (needs) {
        [memory cpuBegins];
    }
}

- (BOOL)beginsToLack
{
    if (_lacking == NULL) {
        _lacking = calloc(1, sizeof(*_lacking));
    }
    return _lacking != NULL;
}

- (void)getsMemory:(BroadcomV3D71Memory *)memory
{
    _seenNow = NO;
    _memory = memory;
    _number++;
    _made = UINT64_MAX;
    atomic_store(&_bytes, memory.length);
}

/// The smallest part that has both in it
static struct BroadcomV3D71Written both(struct BroadcomV3D71Written a, struct BroadcomV3D71Written b)
{
    const uint16_t x = MIN(a.x, b.x), y = MIN(a.y, b.y), z = MIN(a.z, b.z);
    return (struct BroadcomV3D71Written){.level = a.level, .slice = a.slice, .x = x, .y = y, .z = z,
                                         .width = (uint16_t)(MAX(a.x + a.width, b.x + b.width) - x),
                                         .height = (uint16_t)(MAX(a.y + a.height, b.y + b.height) - y),
                                         .depth = (uint16_t)(MAX(a.z + a.depth, b.z + b.depth) - z)};
}

static int64_t pixelsOf(struct BroadcomV3D71Written part)
{
    return (int64_t)part.width * part.height * part.depth;
}

/// One more part, taken together with another of its level and slice if that makes no more pixels to copy, or if there is no more
/// room. NO: there is neither room nor such another.
- (BOOL)addPart:(struct BroadcomV3D71Written)part
{
    const unsigned room = sizeof(_written.parts) / sizeof(_written.parts[0]);
    unsigned best = UINT_MAX;
    int64_t least = INT64_MAX;
    for (unsigned i = 0; i < _written.count; i++) {
        const struct BroadcomV3D71Written other = _written.parts[i];
        const int64_t more = other.level == part.level && other.slice == part.slice ? pixelsOf(both(other, part)) - pixelsOf(other) : INT64_MAX;
        if (more < least) {
            least = more;
            best = i;
        }
    }
    if (best != UINT_MAX && (least <= pixelsOf(part) || _written.count == room)) {
        _written.parts[best] = both(_written.parts[best], part);
        return YES;
    }
    if (_written.count == room) {
        return NO;
    }
    _written.parts[_written.count++] = part;
    return YES;
}

- (void)wrote:(struct BroadcomV3D71Written)part after:(uint64_t)changes writes:(struct BroadcomV3D71Writes)writes to:(struct BroadcomV3D71Writes)now
        alone:(BOOL)alone
{
    const BOOL current = _made == changes && BroadcomV3D71SameWrites(_writes, writes);
    if (_written.count == 0 || current || _written.to != changes || !BroadcomV3D71SameWrites(_written.toWrites, writes)) {
        _written.count = 0;
        _written.from = changes;
        _written.fromWrites = writes;
    }
    // no use in keeping parts for a copy that lacks more than these, nor if another program changed the surface just now
    if (_made == _written.from && BroadcomV3D71SameWrites(_writes, _written.fromWrites) && alone && [self addPart:part]) {
        _written.to = changes + 1;
        _written.toWrites = now;
    } else {
        _written.count = 0;
    }
}

- (BOOL)lacksPartsOf:(uint64_t)changes writes:(struct BroadcomV3D71Writes)writes
{
    return _written.count != 0 && _made == _written.from && BroadcomV3D71SameWrites(_writes, _written.fromWrites) && changes == _written.to
        && BroadcomV3D71SameWrites(writes, _written.toWrites);
}

- (void)hasPartsUpTo:(uint32_t)width height:(uint32_t)height level:(uint32_t)level of:(uint64_t)changes
{
    struct BroadcomV3D71Written parts[sizeof(_written.parts) / sizeof(_written.parts[0])];
    const unsigned count = _written.count;
    memcpy(parts, _written.parts, count * sizeof(parts[0]));
    _written.count = 0;
    for (unsigned i = 0; i < count; i++) {
        // what of it is to the right of these pixels, in all its rows, and what of the rest is below them
        const struct BroadcomV3D71Written part = parts[i];
        const uint32_t right = (uint32_t)part.x + part.width, bottom = (uint32_t)part.y + part.height;
        struct BroadcomV3D71Written beside = part, below = part;
        if (part.level != level) {
            if (![self addPart:part]) { // no room, as others before it became two each: all is copied then
                _written.count = 0;
                return;
            }
            continue;
        }
        if (right > width) {
            beside.x = (uint16_t)MAX((uint32_t)part.x, width);
            beside.width = (uint16_t)(right - beside.x);
            if (![self addPart:beside]) { // (never: parts of one level are taken together where there is no room)
                _written.count = 0;
                return;
            }
        }
        if (bottom > height && part.x < width) {
            below.width = (uint16_t)(MIN(right, width) - part.x);
            below.y = (uint16_t)MAX((uint32_t)part.y, height);
            below.height = (uint16_t)(bottom - below.y);
            if (![self addPart:below]) {
                _written.count = 0;
                return;
            }
        }
    }
    if (_written.count == 0) {
        _made = changes;
    }
}

// Where the ends of locks are not seen, a picture that was copied when it was new is copied again after 40 ms, and then each time that
// it is twice as old, until half a second after it came: what a program needs longer for is not seen. A video's pictures follow each
// other in less than 40 ms and are still copied once each. A window that stands still is copied up to five times more.
enum : uint64_t { kFirstDoubt = 40000000, kLastDoubt = 500000000 };

- (BOOL)isDoubtful
{
    return _surface != NULL && !BroadcomV3D71SeesEnds() && _age < kLastDoubt
        && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - _seen >= MAX(2 * _age, (uint64_t)kFirstDoubt);
}

- (void)makesParts:(BOOL)parts of:(uint64_t)changes writes:(struct BroadcomV3D71Writes)writes
{
    if (!parts) {
        const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (_made == UINT64_MAX || !BroadcomV3D71SameWrites(_writes, writes)) {
            _seen = now;
        }
        _age = now - _seen;
        if (_lacking != NULL) {
            memset(&_lacking->lacks, 0, sizeof(_lacking->lacks));
        }
    }
    _made = changes;
    _writes = writes;
    _written.count = 0;
    _madeMeanwhile = _madeMeanwhile || _storing != 0;
}

- (void)dropUnusedSince:(uint64_t)then
{
    // not waited for: the thread that asks may have another copy's lock, and that one's thread ask for this one's
    if (!os_unfair_lock_trylock(&_lock)) {
        return;
    }
    BroadcomV3D71Memory *memory = nil;
    if (_used <= then && !atomic_load(&_owes)) { // (else it has what the texture's rows have not)
        memory = _memory;
        atomic_fetch_add_explicit(&gGivenBack, memory != nil, memory_order_relaxed);
        _dropped = memory ?: _dropped;
        _memory = nil;
        atomic_store(&_bytes, 0);
        if (_early) {
            _early = NO;
            BroadcomV3D71LearnShape(_shape, NO);
        }
    }
    os_unfair_lock_unlock(&_lock);
    memory = nil; // here at the latest it goes back, without the lock
}

- (uint64_t)numberFor:(const struct BroadcomV3D71Contents *)now
{
    static _Atomic uint64_t numbers;
    if (_given == 0 || now->changes != _givenFor.changes || now->stored != _givenFor.stored || now->heap != _givenFor.heap || !BroadcomV3D71SameWrites(now->writes, _givenFor.writes)) {
        _given = atomic_fetch_add(&numbers, 1) + 1;
        _givenFor = *now;
    }
    return _given;
}

- (void)drop
{
    atomic_fetch_add(&_stored, 1); // what comes now is something else
    if (!os_unfair_lock_trylock(&_lock)) { // (a heap that drops all of its copies has its own lock here, for which who has this one may wait)
        return;
    }
    // what the texture held is lost, says the program
    _owedCount = 0;
    atomic_store(&_owes, NO);
    os_unfair_lock_unlock(&_lock);
    [self dropUnusedSince:UINT64_MAX];
}

@end

MTLPurgeableState BroadcomV3D71Purgeable(_Atomic MTLPurgeableState *state, MTLPurgeableState asked)
{
    const BOOL sets = asked == MTLPurgeableStateNonVolatile || asked == MTLPurgeableStateVolatile || asked == MTLPurgeableStateEmpty;
    MTLPurgeableState before = atomic_load(state);
    // what is empty is not volatile again before somebody takes it back
    while (sets && !(before == MTLPurgeableStateEmpty && asked == MTLPurgeableStateVolatile) && !atomic_compare_exchange_weak(state, &before, asked)) {
    }
    return before ?: MTLPurgeableStateNonVolatile;
}

// The most by the memory that the copies take, not by their pixels: the smallest has a page of 16 KiB, so no more than 4096 wait. Each also
// has its surface and one of the kext's 16384 handles, and a program can have no more surfaces than that either.
enum : uint64_t { kSecond = 1000000000, kWaitsFor = 2 * kSecond, kMostWaiting = 64ull << 20 };

@implementation BroadcomV3D71Copies {
    os_unfair_lock _lock;
    NSMutableDictionary<NSNumber *, NSMutableArray<BroadcomV3D71Copy *> *> *_surfaces; // by the surface's number
    NSMutableArray<BroadcomV3D71Copy *> *_waiting; // those of them without a texture, the longest first
    uint64_t _waitingBytes;                        // what they count together
    NSHashTable<BroadcomV3D71Copy *> *_withMemory; // weakly
    uint64_t _looked; // when these were looked through last
    BOOL _looks;      // a look for what waits for too long is to come
}

- (instancetype)init
{
    self = [super init];
    if (self != nil) {
        _lock = OS_UNFAIR_LOCK_INIT;
        _surfaces = [NSMutableDictionary new];
        _waiting = [NSMutableArray new];
        _withMemory = [NSHashTable weakObjectsHashTable];
    }
    return self;
}

- (BroadcomV3D71Copy *)copyOfSurface:(IOSurfaceRef)surface plane:(NSUInteger)plane width:(NSUInteger)width height:(NSUInteger)height
                          pixelBytes:(NSUInteger)pixelBytes
{
    NSNumber *number = @(IOSurfaceGetID(surface));
    os_unfair_lock_lock(&_lock);
    BroadcomV3D71Copy *found = nil;
    for (BroadcomV3D71Copy *copy in _surfaces[number]) {
        if (copy->_plane == plane && copy->_width == width && copy->_height == height && copy->_pixelBytes == pixelBytes) {
            found = copy;
            break;
        }
    }
    if (found == nil) {
        found = [BroadcomV3D71Copy new];
        found->_surface = (IOSurfaceRef)CFRetain(surface);
        found->_plane = plane;
        found->_width = width;
        found->_height = height;
        found->_pixelBytes = pixelBytes;
        _surfaces[number] = _surfaces[number] ?: [NSMutableArray array];
        [_surfaces[number] addObject:found];
    } else if (found->_textures == 0) {
        [_waiting removeObjectIdenticalTo:found];
        _waitingBytes -= found->_counts;
    }
    found->_textures++;
    os_unfair_lock_unlock(&_lock);
    return found;
}

/// With the lock: the first of those that wait goes. The caller lets it go without the lock.
- (BroadcomV3D71Copy *)forgetFirst
{
    BroadcomV3D71Copy *first = _waiting.firstObject;
    [_waiting removeObjectAtIndex:0];
    _waitingBytes -= first->_counts;
    [self forget:first];
    return first;
}

/// With the lock: no longer the surface's. The caller lets it go without the lock.
- (void)forget:(BroadcomV3D71Copy *)copy
{
    NSNumber *number = @(IOSurfaceGetID(copy->_surface));
    [_surfaces[number] removeObjectIdenticalTo:copy];
    if (_surfaces[number].count == 0) {
        _surfaces[number] = nil;
    }
}

- (void)leave:(BroadcomV3D71Copy *)copy
{
    NSMutableArray *gone = [NSMutableArray array];
    // Without the copy's lock: who has that one may ask for this one
    os_unfair_lock_lock(&_lock);
    BOOL look = NO;
    if (--copy->_textures == 0) {
        copy->_counts = atomic_load(&copy->_bytes);
        if (copy->_counts != 0) {
            copy->_left = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            [_waiting addObject:copy];
            _waitingBytes += copy->_counts;
            while (_waitingBytes > kMostWaiting) {
                [gone addObject:[self forgetFirst]];
            }
        } else { // one that was never sampled, of a surface that is only drawn into, is not worth keeping
            [gone addObject:copy];
            [self forget:copy];
        }
        look = _waiting.count != 0 && !_looks;
        _looks = _looks || look;
    }
    os_unfair_lock_unlock(&_lock);
    if (look) {
        [self lookLater];
    }
}

- (void)lookLater
{
    __weak BroadcomV3D71Copies *weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)kWaitsFor), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [weak look];
    });
}

- (void)look
{
    NSMutableArray *gone = [NSMutableArray array];
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    os_unfair_lock_lock(&_lock);
    while (_waiting.count != 0 && now - _waiting.firstObject->_left >= kWaitsFor / 2) {
        [gone addObject:[self forgetFirst]];
    }
    _looks = _waiting.count != 0;
    const BOOL again = _looks;
    os_unfair_lock_unlock(&_lock);
    if (again) {
        [self lookLater];
    }
}

- (void)surface:(IOSurfaceRef)surface changedBeside:(BroadcomV3D71Copy *)current
{
    os_unfair_lock_lock(&_lock);
    for (BroadcomV3D71Copy *copy in _surfaces[@(IOSurfaceGetID(surface))]) {
        if (copy != current) {
            atomic_fetch_add(&copy->_changes, 1);
        }
    }
    os_unfair_lock_unlock(&_lock);
}

// The public way to have a surface's memory as a buffer is newBufferWithBytesNoCopy: with its base address, and nothing says then that it
// is a surface's. One that never had a texture on this device is not found: IOSurface does not tell whose an address is.
- (NSArray *)surfacesWithBytes:(const void *)bytes length:(NSUInteger)length
{
    const uintptr_t from = (uintptr_t)bytes;
    NSMutableArray *found = nil;
    os_unfair_lock_lock(&_lock);
    for (NSNumber *number in _surfaces) {
        IOSurfaceRef surface = _surfaces[number].firstObject->_surface;
        const uintptr_t at = (uintptr_t)IOSurfaceGetBaseAddress(surface);
        if (at < from + length && from < at + IOSurfaceGetAllocSize(surface)) {
            found = found ?: [NSMutableArray array];
            [found addObject:(__bridge id)surface];
        }
    }
    os_unfair_lock_unlock(&_lock);
    return found;
}

- (BOOL)hasSurfaceWithBytes:(const void *)bytes length:(NSUInteger)length
{
    return [self surfacesWithBytes:bytes length:length] != nil;
}

- (void)bytes:(const void *)bytes length:(NSUInteger)length
{
    for (id surface in [self surfacesWithBytes:bytes length:length]) {
        BroadcomV3D71SurfaceChanged((__bridge IOSurfaceRef)surface); // all copies go by this, here and in other programs
    }
}

- (void)hasMemory:(BroadcomV3D71Copy *)copy ofDevice:(BroadcomV3D71Device *)device
{
    enum : uint64_t { kMuch = 256ull << 20 };
    if (copy->_surface != NULL && !BroadcomV3D71SeesEnds()) {
        [device say:@"IOSurface does not show when a program has finished drawing into a surface: what is sampled of a new picture is copied "
                    @"again for half a second"];
    }
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    os_unfair_lock_lock(&_lock);
    @autoreleasepool { // the table takes a hold of others that it compares with, which would last as long as the caller's pool: with all their memory
        [_withMemory addObject:copy];
    }
    const BOOL look = device.currentAllocatedSize > kMuch && now - _looked > kSecond;
    if (look) {
        _looked = now;
    }
    os_unfair_lock_unlock(&_lock);
    if (look) {
        [self dropUnusedFor:5 * kSecond];
    }
}

- (void)dropUnusedFor:(uint64_t)nanoseconds
{
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    @autoreleasepool { // for the list and what is in it, like in -hasMemory:ofDevice:
        os_unfair_lock_lock(&_lock);
        NSArray<BroadcomV3D71Copy *> *copies = _withMemory.allObjects;
        os_unfair_lock_unlock(&_lock);
        for (BroadcomV3D71Copy *copy in copies) {
            const uint64_t then = now > nanoseconds ? now - nanoseconds : 0;
            // Who asks for memory may have the locks of a copy, and another thread that asks those of another one: no lock is waited for here
            if (atomic_load(&copy->_owes) && os_unfair_lock_trylock(&copy->_lock)) {
                BroadcomV3D71Texture *owner = copy->_used <= then ? copy->_owner : nil;
                os_unfair_lock_unlock(&copy->_lock);
                // Of a heap's nobody knows whether the bytes are still the texture's. And where the rows are not made yet, they would take what the copy gives back
                if (owner.heap == nil && !owner.memory.putOff) {
                    [owner bringRowsIfFree];
                }
            }
            [copy dropUnusedSince:then];
        }
    }
}

- (NSUInteger)waiting
{
    os_unfair_lock_lock(&_lock);
    const NSUInteger count = _waiting.count;
    os_unfair_lock_unlock(&_lock);
    return count;
}

@end
