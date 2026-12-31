// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Together.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71Together.h"
#import "BroadcomV3D71Rests.h"
#import "BroadcomV3D71Sooner.h"
#import <os/lock.h>
#import <sys/sysctl.h>
#import "BroadcomV3D71Heap.h"
#import "BroadcomV3D71LookingDraw.h"
#import "BroadcomV3D71Pace.h"

#pragma mark Switches

static BOOL wanted(const char *variable, const char *argument)
{
    return (BroadcomV3D71ListsFolder() == NULL || getenv(variable) != NULL) && BroadcomV3D71IsOn(variable, argument);
}

static struct {
    BOOL copies, joins, waits, always, tells, pays, follows, clears, keeps;
} gOn;

static void askOnce(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gOn.copies = wanted("V3DCOPIED", "v3dcopied=0");
        gOn.joins = wanted("V3DJOINED", "v3djoined=0") && (getenv("V3DJOINED") != NULL || !BroadcomV3D71TellsReads());
        gOn.waits = gOn.joins && wanted("V3DWAITS", "v3dwaits=0");
        const char *said = getenv("V3DWAITS");
        gOn.always = said != NULL && atoi(said) == 3;
        gOn.tells = getenv("V3DTOGETHER") != NULL;
        gOn.pays = wanted("V3DPAYS", "v3dpays=0");
        gOn.follows = getenv("V3DPAYS") != NULL && atoi(getenv("V3DPAYS")) == 2;
        gOn.keeps = wanted("V3DKEEPS", "v3dkeeps=0");
        gOn.clears = wanted("V3DCLEARS", "v3dclears=0") && (getenv("V3DCLEARS") != NULL || gOn.copies || gOn.joins);
    });
}

/// Whether what a pass draws is counted in its own picture, and not taken from the passes before it
static BOOL countsOwn(void)
{
    return gOn.pays && !BroadcomV3D71IsOff(kBroadcomV3D71OffPays);
}

// What things take on a V3D 7.1.7 beside the traffic of a desktop, in microseconds (measured with windows that are dragged). A cell is 64 x 64 pixels
static const double kLoad = 1.4, kStore = 1.4, kStoreCopy = 1.25; // of a cell
static const double kStoreCopyBeside = 2.5; // the copy as well where the tile's rows are stored too: that takes longer than either by itself (the Dock's strip at 3840 x 2160, V3D 7.1.10: 2.9)
static const double kSortTile = 0.1;  // of the frame, drawn or not
static const double kJob = 100;       // a call of the kext, and what a pass takes that does nothing
static const double kDrawCell = 4;    // some layers over a cell
static const double kBringCell = 11;  // a cell from the rows to the copy, by the processor, out of memory that no cache holds
// Passes that become one job, and draws in it, and how many passes as long as it is not known what one of them takes. How many jobs ahead are looked at; draws that look somewhere times pictures that are
// looked for in them; bytes of a copy that is set aside; cells of a picture whose copy is not simply stored each time
enum { kMostParts = 32, kMostDraws = 2048, kMostUnknown = 4, kMostAhead = 64, kMostAsked = 4096, kMostAside = 512 << 10, kLeastCells = 16 };
// Vertices that are followed for one decision, of the passes that wait and of the next: 3 to 6 us of a Pi's processor each. Those that the job looks at too it need not follow again
enum { kMostToDecide = 96 };
// What is drawn early counts for so much of what it takes. Where both ways take the same, passes drawn as one are the better: that job is the last of the picture, and a commit that returns early waits for all jobs
// but the last. And while something slides, as the Dock when it hides, no picture is to be drawn otherwise than the one before for some microseconds
static const double kForOne = 0.8;
// Microseconds of the GPU's for such a job: other programs' jobs wait for all of it, WindowServer's too, and it has the time limit of one pass. For WindowServer, whose picture it is that others wait for, more
static const uint32_t kMostTime = 20000, kMostTimeFirst = 100000;

static struct {
    _Atomic uint64_t joined, early, earlyCells, spared, aside, ends, brought, sets, notWorth, clears, clearedCells, kept;
} gCounted;

void BroadcomV3D71TogetherCounts(uint64_t counts[8])
{
    counts[0] = atomic_load(&gCounted.joined);
    counts[1] = atomic_load(&gCounted.early);
    counts[2] = atomic_load(&gCounted.earlyCells);
    counts[3] = atomic_load(&gCounted.aside);
    counts[4] = atomic_load(&gCounted.ends);
    counts[5] = atomic_load(&gCounted.spared);
    counts[6] = atomic_load(&gCounted.brought);
    counts[7] = atomic_load(&gCounted.sets);
}

void BroadcomV3D71TogetherSpares(uint64_t counts[kBroadcomV3D71Spares])
{
    counts[kBroadcomV3D71NotWorth] = atomic_load(&gCounted.notWorth);
    counts[kBroadcomV3D71Clears] = atomic_load(&gCounted.clears);
    counts[kBroadcomV3D71ClearedCells] = atomic_load(&gCounted.clearedCells);
    counts[kBroadcomV3D71Kept] = atomic_load(&gCounted.kept);
}

NSString *BroadcomV3D71TogetherText(void)
{
    enum { kAll = 8 + kBroadcomV3D71Spares };
    static uint64_t last[kAll]; // (one thread at a time says what v3dperf has to say)
    uint64_t now[kAll], one[kAll], any = 0;
    BroadcomV3D71TogetherCounts(now);
    BroadcomV3D71TogetherSpares(now + 8);
    for (int i = 0; i < kAll; i++) {
        one[i] = now[i] - last[i];
        any |= one[i];
    }
    memcpy(last, now, sizeof(last));
    return any == 0 ? nil
        : [NSString stringWithFormat:@"v3dperf: %llu passes were drawn together with the one before; for that %llu times some tiles were drawn early, %.1f of 64 x 64 each, and %llu copies set aside; %llu could not wait"
                                     @" for the next, %llu of them as it would not have paid; %llu passes did not store their copy for sampling, of which the GPU made %llu tiles later; %llu command buffers with residency"
                                     @" sets were left as they are; %llu passes that only cleared were not run, as the next one began with their colour: %llu of 64 x 64; %llu copies stayed as they were for passes that"
                                     @" waited, while something was drawn over their textures",
                                     one[0], one[1], one[1] != 0 ? (double)one[2] / (double)one[1] : 0, one[3], one[4], one[8 + kBroadcomV3D71NotWorth], one[5], one[6], one[7], one[8 + kBroadcomV3D71Clears],
                                     one[8 + kBroadcomV3D71ClearedCells], one[8 + kBroadcomV3D71Kept]];
}

#pragma mark Memory

/// Bytes by this program's addresses, of a buffer. (Two objects over the same memory may have other addresses of the GPU's)
static struct Span bytesOfBuffer(BroadcomV3D71Buffer *buffer)
{
    const uintptr_t at = (uintptr_t)buffer.bytes + (uintptr_t)buffer.programsAway;
    return buffer.bytes == NULL ? (struct Span){0, UINTPTR_MAX, NO} : (struct Span){at, at + (buffer.length - 1), NO};
}

struct BroadcomV3D71Place BroadcomV3D71PlaceOf(BroadcomV3D71Texture *texture)
{
    BroadcomV3D71Memory *const memory = texture.memory;
    struct BroadcomV3D71Place place = {.texture = texture, .copy = (__bridge const void *)texture.copyForSampling, .memory = (__bridge const void *)memory, .from = texture.memoryOffset, .first = 1,
                                       .inPlace = texture.sampledInPlace, .alone = texture.hasMemoryAlone};
    place.to = place.from + texture.memoryLength;
    if (memory != nil && !memory.putOff && place.to != place.from) {
        place.first = (uintptr_t)memory.contents + place.from;
        place.last = (uintptr_t)memory.contents + (place.to - 1);
    }
    return place;
}

BOOL BroadcomV3D71PlacesMeet(const struct BroadcomV3D71Place *a, const struct BroadcomV3D71Place *b)
{
    return a->texture == b->texture || (a->copy != NULL && a->copy == b->copy) || (a->memory != NULL && a->memory == b->memory && a->from < b->to && b->from < a->to)
        || (a->first <= a->last && b->first <= b->last && a->first <= b->last && b->first <= a->last);
}

struct Places {
    const struct BroadcomV3D71Place *list;
    NSUInteger count;
};

static struct Places placesIn(NSData *places)
{
    return (struct Places){.list = places.bytes, .count = places.length / sizeof(struct BroadcomV3D71Place)};
}

static NSData *placesOf(NSArray<BroadcomV3D71Texture *> *textures)
{
    NSMutableData *places = [NSMutableData dataWithCapacity:textures.count * sizeof(struct BroadcomV3D71Place)];
    for (BroadcomV3D71Texture *texture in textures) {
        const struct BroadcomV3D71Place place = BroadcomV3D71PlaceOf(texture);
        [places appendBytes:&place length:sizeof(place)];
    }
    return places;
}

/// The first of them that has something in common with one, or NULL
static const struct BroadcomV3D71Place *metBy(struct Places places, const struct BroadcomV3D71Place *one)
{
    for (NSUInteger i = 0; i < places.count; i++) {
        if (BroadcomV3D71PlacesMeet(&places.list[i], one)) {
            return &places.list[i];
        }
    }
    return NULL;
}

static BroadcomV3D71Texture *ownOf(id<MTLTexture> texture)
{
    return [(id)texture isKindOfClass:[BroadcomV3D71Texture class]] ? (BroadcomV3D71Texture *)texture : nil;
}

#pragma mark A pass

@implementation BroadcomV3D71Tracked
@end
@implementation BroadcomV3D71Asks
@end

BOOL BroadcomV3D71KeepsBits(const struct Target *target)
{
    switch (target->stored) {
    case V3D_OUTPUT_IMAGE_FORMAT_R8: case V3D_OUTPUT_IMAGE_FORMAT_RG8: case V3D_OUTPUT_IMAGE_FORMAT_RGBA8:
        return target->held == V3D_INTERNAL_TYPE_8;
    case V3D_OUTPUT_IMAGE_FORMAT_R16F: case V3D_OUTPUT_IMAGE_FORMAT_RG16F: case V3D_OUTPUT_IMAGE_FORMAT_RGBA16F:
        return target->held == V3D_INTERNAL_TYPE_16F;
    case V3D_OUTPUT_IMAGE_FORMAT_R32F: case V3D_OUTPUT_IMAGE_FORMAT_RG32F: case V3D_OUTPUT_IMAGE_FORMAT_RGBA32F:
        return target->held == V3D_INTERNAL_TYPE_32F;
    default:
        return NO;
    }
}

BOOL BroadcomV3D71KeepsAll(const struct Target *target)
{
    return BroadcomV3D71KeepsBits(target) && (target->stored == V3D_OUTPUT_IMAGE_FORMAT_RGBA8 || target->stored == V3D_OUTPUT_IMAGE_FORMAT_RGBA16F || target->stored == V3D_OUTPUT_IMAGE_FORMAT_RGBA32F);
}

/// What it takes a pass to store the copy of the picture that it draws beside its rows: for all that it draws, if its vertices say what that is, else for as much as the last passes drew. Whoever asks wants to know
/// whether it is more than `most`. (The last passes alone would say too little of a window that moves after a caret, and too much the other way round)
static double takesToStoreAll(BroadcomV3D71Job *job, BroadcomV3D71Texture *texture, double most)
{
    const uint32_t last = MAX(texture.cellsOfPass, 1u);
    if (!countsOwn()) {
        return last * kStoreCopy;
    }
    struct BroadcomV3D71Cells drawn = {0};
    uint32_t vertices = kMostToDecide;
    const BOOL all = [job addsReached:&drawn among:NULL until:most / kStoreCopyBeside following:&vertices];
    const uint32_t count = BroadcomV3D71CountCells(&drawn);
    return (all ? count : MAX(count, last)) * kStoreCopyBeside;
}

/// The textures for which a pass that makes a copy would fail alike: size, format, and how far the rows are from each other
static uint64_t shapeOfPass(BroadcomV3D71Texture *texture)
{
    const IOSurfaceRef surface = texture.iosurface;
    const uint64_t row = surface != NULL ? IOSurfaceGetBytesPerRowOfPlane(surface, texture.iosurfacePlane) : 0;
    return 1ull << 63 | (uint64_t)(texture.width & 0x3fff) << 48 | (uint64_t)(texture.height & 0x3fff) << 34 | (uint64_t)(texture.pixelFormat & 0x3ff) << 24 | (row & 0xffffff);
}

// What the last copies for sampling took, by the GPU and by the processor, and what this program's jobs waited for their turn (BroadcomV3D71Sooner.h). With the lock
static struct BroadcomV3D71Sooner gSooner;
static os_unfair_lock gSoonerLock = OS_UNFAIR_LOCK_INIT;

/// For how many per cent of itself the processor's time counts beside the GPU's, which holds up nobody but the picture: V3DSOONER=<n>, v3dsooner=<n>, or while a program runs "sooner=<n>" in /var/tmp/v3dpicture
/// (BroadcomV3D71Told.h). 100 by itself, and 1 is 100. 0: a copy is always reckoned to take as long as if nobody else wanted anything. And that is so where V3DFILL=n says from how many bytes on the GPU copies: it is
/// for tools, whose copies the GPU is to make
static _Atomic int gWeight = -1; // nobody has said anything while this program runs
static int weight(void)
{
    static BOOL tools;
    static int first;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *said = getenv("V3DSOONER"), *const fill = getenv("V3DFILL");
        char arguments[1024] = "";
        size_t size = sizeof(arguments) - 1;
        if (said == NULL && sysctlbyname("kern.bootargs", arguments, &size, NULL, 0) == 0) {
            said = strstr(arguments, "v3dsooner=");
            said = said != NULL ? said + strlen("v3dsooner=") : NULL;
        }
        const int percent = said != NULL ? atoi(said) : 100;
        first = percent == 1 ? 100 : MIN(MAX(percent, 0), 10000);
        tools = fill != NULL && atol(fill) > 1;
    });
    const int now = atomic_load_explicit(&gWeight, memory_order_relaxed);
    return tools ? 0 : now >= 0 ? now : first;
}

void BroadcomV3D71SoonerWeighs(int percent)
{
    atomic_store(&gWeight, percent == 1 ? 100 : MIN(MAX(percent, 0), 10000));
}

static BOOL learns(void)
{
    return weight() != 0;
}

static uint64_t soonerClock(void)
{
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

void BroadcomV3D71JobTook(uint64_t nanoseconds, uint32_t worked)
{
    if (learns()) {
        const uint64_t took = nanoseconds / 1000;
        os_unfair_lock_lock(&gSoonerLock);
        BroadcomV3D71SoonerJob(&gSooner, soonerClock(), took > worked ? took - worked : 0);
        os_unfair_lock_unlock(&gSoonerLock);
    }
}

/// The pictures for which the processor is likely to be equally fast
static uint64_t kindOf(BroadcomV3D71Texture *texture)
{
    return shapeOfPass(texture) | (uint64_t)texture.memory.uncached << 62;
}

void BroadcomV3D71CopiedByProcessor(BroadcomV3D71Texture *texture, uint32_t areas, uint64_t nanoseconds)
{
    if (learns()) {
        const uint64_t kind = kindOf(texture);
        os_unfair_lock_lock(&gSoonerLock);
        BroadcomV3D71SoonerByProcessor(&gSooner, soonerClock(), kind, areas, (double)nanoseconds / 1000);
        os_unfair_lock_unlock(&gSoonerLock);
    }
}

/// What it takes the processor to make these cells of a copy
static double byProcessor(BroadcomV3D71Texture *texture, const struct BroadcomV3D71Cells *cells)
{
    const uint32_t count = BroadcomV3D71CountCells(cells);
    if (!learns()) {
        return count * kBringCell;
    }
    const uint64_t kind = kindOf(texture);
    os_unfair_lock_lock(&gSoonerLock);
    const double takes = BroadcomV3D71SoonerProcessorTakes(&gSooner, soonerClock(), kind, count, count * kBringCell);
    os_unfair_lock_unlock(&gSoonerLock);
    return takes;
}

/// The GPU's own work for them, in a pass without a draw
static double worksFor(const struct BroadcomV3D71Cells *cells)
{
    const struct BroadcomV3D71Box around = BroadcomV3D71AroundCells(cells);
    const uint32_t across = around.right / kBroadcomV3D71Cell, down = around.bottom / kBroadcomV3D71Cell;
    return kSortTile * across * down + BroadcomV3D71CellsInGroups(cells, across, down, kBroadcomV3D71Cell, kBroadcomV3D71Cell) * (kLoad + kStoreCopy);
}

/// And what it costs to have it make them: how long it takes until they are there, `line` of it until it begins, and what others wait longer for it
static double byGPU(const struct BroadcomV3D71Cells *cells, double *line)
{
    *line = 0;
    if (BroadcomV3D71NoCells(cells)) {
        return 0;
    }
    const double alone = worksFor(cells);
    if (!learns()) {
        return kJob + alone;
    }
    os_unfair_lock_lock(&gSoonerLock);
    const double takes = BroadcomV3D71SoonerGPUTakes(&gSooner, soonerClock(), BroadcomV3D71CountCells(cells), kJob, alone, line);
    os_unfair_lock_unlock(&gSoonerLock);
    return takes;
}

double BroadcomV3D71TakesToStore(const struct BroadcomV3D71Cells *cells)
{
    return BroadcomV3D71CountCells(cells) * (countsOwn() ? kStoreCopyBeside : kStoreCopy); // (a pass that stores the copy alone is not asked about)
}

double BroadcomV3D71TakesToMake(BroadcomV3D71Texture *texture, const struct BroadcomV3D71Cells *cells)
{
    const double processor = byProcessor(texture, cells);
    double line;
    return BroadcomV3D71CountCells(cells) * kBringCell <= kJob ? processor : MIN(processor, byGPU(cells, &line));
}

static _Thread_local __unsafe_unretained NSMutableArray<NSString *> *gLines; // of the command buffer that this thread runs, if somebody wants to know

// After a pass that brings something and failed (BroadcomV3D71Rests.h). With gRestsLock
static struct BroadcomV3D71Rests gRests;
static os_unfair_lock gRestsLock = OS_UNFAIR_LOCK_INIT;
static _Atomic uint64_t gInstead; // copies that the processor made as such a pass had failed, for whatever reason, or as its shape rested
static _Atomic BOOL gAnyRest; // something has failed since the program began: until then nobody takes the lock

/// The clock of the rests. V3DRESTFASTER=n, for tools: n times as fast
static uint64_t restClock(void)
{
    static uint64_t faster;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *said = getenv("V3DRESTFASTER");
        faster = said != NULL ? (uint64_t)MAX(atoi(said), 1) : 1;
    });
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) * faster;
}

static BOOL restsNow(BroadcomV3D71Texture *texture)
{
    if (!atomic_load_explicit(&gAnyRest, memory_order_acquire)) {
        return NO;
    }
    const uint64_t shape = shapeOfPass(texture), now = restClock();
    os_unfair_lock_lock(&gRestsLock);
    const BOOL rests = BroadcomV3D71RestsNow(&gRests, shape, now);
    os_unfair_lock_unlock(&gRestsLock);
    if (rests) {
        atomic_fetch_add_explicit(&gInstead, 1, memory_order_relaxed);
    }
    return rests;
}

/// Its own fault, by which it would fail again: a wrong address, or no end. (The kext runs one job at a time, so nobody else's is meant.) Not that memory was short or the GPU not back
/// from a reset: then the processor copies this once.
static BOOL isItsFault(NSError *error)
{
    return error.code == MTLCommandBufferErrorPageFault || error.code == MTLCommandBufferErrorTimeout || error.code == MTLCommandBufferErrorInternal;
}

/// The processor makes this copy, and the next one is the GPU's again
static void passFailed(BroadcomV3D71Device *device, BroadcomV3D71Texture *texture, NSError *error)
{
    os_unfair_lock_lock(&gRestsLock);
    const BOOL rests = BroadcomV3D71RestFailed(&gRests, shapeOfPass(texture), restClock()) != 0;
    const uint64_t failures = gRests.failures;
    os_unfair_lock_unlock(&gRestsLock);
    atomic_store_explicit(&gAnyRest, YES, memory_order_release);
    if (failures <= 8 || (failures & (failures - 1)) == 0) { // (one that always comes back would fill the log)
        [device say:[NSString stringWithFormat:@"a pass that copies a texture for sampling failed (%lu x %lu, format %lu%s), number %llu: the CPU makes this copy%@. %@", (unsigned long)texture.width,
                                               (unsigned long)texture.height, (unsigned long)texture.pixelFormat, texture.iosurface != NULL ? ", a surface" : "", failures,
                                               rests ? @", and those of the next second, after three in a row" : @"", error.localizedDescription]];
    }
}

static void passWentWell(BroadcomV3D71Texture *texture)
{
    if (atomic_load_explicit(&gAnyRest, memory_order_acquire)) {
        os_unfair_lock_lock(&gRestsLock);
        BroadcomV3D71RestWentWell(&gRests, shapeOfPass(texture));
        os_unfair_lock_unlock(&gRestsLock);
    }
}

void BroadcomV3D71RestCounts(uint64_t counts[3])
{
    os_unfair_lock_lock(&gRestsLock);
    counts[0] = gRests.failures;
    counts[1] = atomic_load_explicit(&gInstead, memory_order_relaxed);
    counts[2] = gRests.rests;
    os_unfair_lock_unlock(&gRestsLock);
}

static _Thread_local uint32_t gBroughtIn; // microseconds of the GPU's for the last such pass of this thread

uint32_t BroadcomV3D71BroughtIn(void)
{
    return gBroughtIn;
}

/// The pass that makes these cells. What it took is what the next ones are reckoned to take
static BOOL makes(BroadcomV3D71Texture *texture, const struct BroadcomV3D71Cells *cells)
{
    const uint64_t began = soonerClock();
    BroadcomV3D71Device *const device = (BroadcomV3D71Device *)texture.device;
    BroadcomV3D71Job *const job = BroadcomV3D71JobBringing(device, texture, cells);
    if (job == nil) {
        return NO;
    }
    NSError *const error = [job run];
    if (error != nil) {
        atomic_fetch_add_explicit(&gInstead, 1, memory_order_relaxed);
        if (isItsFault(error)) {
            passFailed(device, texture, error);
        }
        return NO;
    }
    gBroughtIn = job->_took;
    if (learns()) {
        const uint64_t now = soonerClock();
        os_unfair_lock_lock(&gSoonerLock);
        BroadcomV3D71SoonerByGPU(&gSooner, now, BroadcomV3D71CountCells(cells), (double)(now - began) / 1000, job->_took);
        os_unfair_lock_unlock(&gSoonerLock);
    }
    passWentWell(texture);
    if (gLines != nil) {
        [gLines addObject:[@"BROUGHT for the next: " stringByAppendingString:[job drawnText]]];
    }
    return YES;
}

static _Atomic uint64_t gLeft, gAsked, gAnswered; // copies that were left to the processor by what the last ones took, and how often the GPU was asked for that and is done with it

/// The GPU copies a small picture that nobody needs, beside whatever this thread does now: to know what it takes. In the line of jobs it has the place that this thread's would have
static void asksGPU(BroadcomV3D71Device *device)
{
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("BroadcomV3D71 asks the GPU", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
    });
    static _Atomic BOOL waits; // for an answer: a GPU that is stuck is asked once
    if (atomic_exchange(&waits, YES)) {
        return;
    }
    os_unfair_lock_lock(&gSoonerLock);
    const BOOL now = BroadcomV3D71SoonerAsks(&gSooner, soonerClock());
    os_unfair_lock_unlock(&gSoonerLock);
    if (!now) {
        atomic_store(&waits, NO);
        return;
    }
    atomic_fetch_add(&gAsked, 1);
    const uint32_t rank = BroadcomV3D71Rank();
    dispatch_async(queue, ^{
        @autoreleasepool {
            const uint32_t side = 8 * kBroadcomV3D71Cell;
            _Static_assert(kSoonerTry == 8 * 8, "that many areas");
            MTLTextureDescriptor *const d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:side height:side mipmapped:NO];
            d.usage = MTLTextureUsageShaderRead;
            d.storageMode = MTLStorageModePrivate;
            BroadcomV3D71Texture *const texture = (BroadcomV3D71Texture *)[device newTextureWithDescriptor:d];
            struct BroadcomV3D71Sampled unused;
            struct BroadcomV3D71Cells all = {0};
            BroadcomV3D71AddCells(&all, 0, 0, side, side);
            if (texture != nil && [texture sampled:&unused] != nil && !restsNow(texture)) {
                BroadcomV3D71WithRank(rank, ^{
                    makes(texture, &all);
                });
            }
        }
        atomic_store(&waits, NO);
        atomic_fetch_add(&gAnswered, 1);
    });
}

const char *BroadcomV3D71WhyLate(BroadcomV3D71Texture *texture, const struct BroadcomV3D71Cells *cells)
{
    const double reckoned = BroadcomV3D71CountCells(cells) * kBringCell;
    if (!learns() || reckoned <= kJob || kJob + worksFor(cells) >= reckoned) {
        return NULL;
    }
    double line;
    const double processor = byProcessor(texture, cells) * weight() / 100, takes = byGPU(cells, &line);
    if (takes < processor) {
        return NULL;
    }
    atomic_fetch_add_explicit(&gLeft, 1, memory_order_relaxed);
    asksGPU((BroadcomV3D71Device *)texture.device);
    return kJob + takes - line < processor ? "line" : "slow";
}

BOOL BroadcomV3D71SoonerLasts(double means[3])
{
    os_unfair_lock_lock(&gSoonerLock);
    const BOOL known = BroadcomV3D71SoonerMeans(&gSooner, soonerClock(), &means[0], &means[1], &means[2]) != 0;
    os_unfair_lock_unlock(&gSoonerLock);
    return known;
}

void BroadcomV3D71SoonerCounts(uint64_t counts[3])
{
    counts[0] = atomic_load(&gLeft);
    counts[1] = atomic_load(&gAsked);
    counts[2] = atomic_load(&gAnswered);
}

BOOL BroadcomV3D71CouldMakeByGPU(BroadcomV3D71Texture *texture)
{
    return BroadcomV3D71CanBring(texture) && !restsNow(texture);
}

BOOL BroadcomV3D71MakesByGPU(BroadcomV3D71Texture *texture, const struct BroadcomV3D71Cells *cells)
{
    const uint32_t count = BroadcomV3D71CountCells(cells);
    const double processor = byProcessor(texture, cells) * (weight() ?: 100) / 100;
    double line;
    if (count * kBringCell <= kJob || byGPU(cells, &line) >= processor || restsNow(texture)) {
        return NO;
    }
    if (!makes(texture, cells)) {
        return NO;
    }
    atomic_fetch_add_explicit(&gCounted.brought, count, memory_order_relaxed);
    return YES;
}

/// "small": so few that the processor is always sooner done
const char *BroadcomV3D71WhyNotByGPU(BroadcomV3D71Texture *texture, const struct BroadcomV3D71Cells *cells)
{
    const double reckoned = BroadcomV3D71CountCells(cells) * kBringCell;
    return !BroadcomV3D71CanBring(texture) ? "shape" : reckoned <= kJob || kJob + worksFor(cells) >= reckoned ? "small" : restsNow(texture) ? "rests" : "failed";
}

void BroadcomV3D71SaysCopy(BroadcomV3D71Texture *texture, BOOL byGPU, const char *why, uint64_t bytes, uint64_t nanoseconds)
{
    if (gLines == nil) {
        return;
    }
    const IOSurfaceRef surface = texture.iosurface;
    [gLines addObject:[NSString stringWithFormat:@"COPIED by the %s (%s): %.1f KB of %lu x %lu, format %lu%@, in %.2f ms%@", byGPU ? "GPU" : "processor", why, (double)bytes / 1024, (unsigned long)texture.width,
                                                 (unsigned long)texture.height, (unsigned long)texture.pixelFormat, surface != NULL ? [NSString stringWithFormat:@", surface %u", IOSurfaceGetID(surface)] : @"",
                                                 (double)nanoseconds / 1e6, byGPU ? [NSString stringWithFormat:@", of which the GPU worked %.2f", gBroughtIn / 1e3] : @""]];
}

@implementation BroadcomV3D71Job (Together)

- (BOOL)isPass
{
    return _block == nil && self.attachments != nil;
}

- (BOOL)onlyDraws
{
    return [self isPass] && !_drawsWhatIsRead && self.drawnAtOnce && self.stored.count == 0 && self.imaged.count == 0 && !self.vertexWrites && self.cleared.count == 0 && self.byHand.length == 0 && self.passMemory == nil;
}

- (NSArray<BroadcomV3D71Texture *> *)targets
{
    NSMutableArray<BroadcomV3D71Texture *> *all = [NSMutableArray array];
    MTLRenderPassColorAttachmentDescriptorArray *const colours = self.attachments.colorAttachments;
    const BOOL quietly = [(id)colours respondsToSelector:@selector(_descriptorAtIndex:)]; // (nil for one that is not there, where the other way makes it)
    for (uint32_t i = 0; i < kMostColours + 2; i++) {
        MTLRenderPassAttachmentDescriptor *const one = i == kMostColours ? self.attachments.depthAttachment : i > kMostColours ? self.attachments.stencilAttachment
            : quietly ? [(id<GivenAttachments>)colours _descriptorAtIndex:i] : colours[i];
        for (int k = 0; k < 2 && one != nil; k++) {
            BroadcomV3D71Texture *const own = ownOf(k == 0 ? one.texture : one.resolveTexture);
            if (own != nil && !own.memoryless) {
                [all addObject:own];
            }
        }
    }
    return all;
}

/// `targets`, in the same order
- (struct Places)into
{
    _intoPlaces = _intoPlaces ?: placesOf(self.targets);
    return placesIn(_intoPlaces);
}

/// `sampled`, in the same order
- (struct Places)samples
{
    _sampledPlaces = _sampledPlaces ?: placesOf(self.sampled);
    return placesIn(_sampledPlaces);
}

/// Adds the memory that its programs may read as a buffer. NO: there is no memory to note it
- (BOOL)addsBuffersTo:(struct Spans *)all
{
    for (id kept in _kept) {
        struct Span bytes;
        if ([kept isKindOfClass:[BroadcomV3D71Buffer class]] && [(BroadcomV3D71Buffer *)kept length] != 0) {
            bytes = bytesOfBuffer(kept);
        } else if ([kept isKindOfClass:[BroadcomV3D71Heap class]] && [(BroadcomV3D71Heap *)kept memory] != nil) { // (useHeap: whatever is in it)
            const uintptr_t at = (uintptr_t)[(BroadcomV3D71Heap *)kept memory].contents;
            bytes = (struct Span){at, at + ([(BroadcomV3D71Heap *)kept size] - 1), NO};
        } else {
            continue;
        }
        if (!spanKnown(all, bytes) && !addSpans(all, &(struct Spans){.list = &bytes, .count = 1})) {
            return NO;
        }
    }
    return YES;
}

- (BroadcomV3D71Texture *)picture
{
    return ownOf(self.attachments.colorAttachments[0].texture);
}

/// Why it is not one of several passes that are drawn as one, or nil. Such a pass has one picture, which it loads and stores, and nothing else that anybody sees after it
- (NSString *)whyNoPart
{
    BROADCOMV3D71_PACE(Chooses);
    const struct Colour *c = &_pass.colours[0];
    BroadcomV3D71Texture *texture = [self picture];
    if (_ownBinning || _head == NULL || self.tail == NULL) {
        return @"draws nothing";
    }
    if (![self onlyDraws] || self.baseWords.length != 0) {
        return @"writes buffers or textures, counts, or makes some of its draws as it runs";
    }
    if (self.layers != nil || _pass.layers > 1 || _pass.samples4 || _pass.dataBytes != 0) {
        return @"has several layers or samples, or functions that keep something in the tiles";
    }
    if (_pass.zs.depth.samples != 0 || _pass.zs.stencil.samples != 0) {
        return @"has a depth or a stencil";
    }
    if (c->target == NULL || texture == nil || !texture.lacksByCells || c->flips || c->resolves || c->mixes || c->picture.width != _pass.width || c->picture.height != _pass.height) {
        return @"draws into a picture of a kind that is not taken for this";
    }
    if (!c->loads || !c->stores || self.afresh.count != 0 || self.edges.count != 0) {
        return @"does not keep what was there";
    }
    if (!BroadcomV3D71KeepsAll(c->target)) {
        return @"has a format of which the tiles hold more than the memory";
    }
    for (uint32_t i = 1; i < _pass.targets; i++) {
        const struct Colour *other = &_pass.colours[i];
        if (other->target != NULL && (other->loads || other->stores || other->storesCopy || other->resolves || other->mixes || other->isAlpha || other->isData)) {
            return @"has another colour that it loads or stores";
        }
    }
    const struct BroadcomV3D71Place place = BroadcomV3D71PlaceOf(texture);
    if (metBy([self samples], &place) != NULL) {
        return @"reads what it draws into";
    }
    return nil;
}

/// Whether it draws nothing and gives its picture one colour, as a whole, and does nothing else that anybody sees after it
- (BOOL)clearsOnly
{
    const struct Colour *c = &_pass.colours[0];
    const struct DepthStencil *zs = &_pass.zs;
    BroadcomV3D71Texture *const texture = [self isPass] && _ownBinning ? [self picture] : nil;
    if (texture == nil || self.always || ![self onlyDraws] || self.layers != nil || _pass.layers > 1 || _pass.samples4 || _pass.dataBytes != 0 || c->target == NULL || c->loads || !c->stores || c->flips || c->resolves
        || c->mixes || !BroadcomV3D71KeepsAll(c->target)) {
        return NO;
    }
    BOOL more = zs->storesDepth || zs->storesStencil || zs->resolvesDepth || zs->resolvesStencil || zs->choosesDepth || zs->choosesStencil;
    for (uint32_t i = 1; i < _pass.targets; i++) {
        const struct Colour *other = &_pass.colours[i];
        more |= other->target != NULL && (other->loads || other->stores || other->storesCopy || other->resolves || other->mixes || other->isAlpha || other->isData);
    }
    return !more;
}

/// Its picture begins with the colour that such a pass would have left in it, and is not loaded. All of its tiles are stored then, drawn or not, as those of any pass that clears. NO: it does not go on with that
/// picture as it is, and nothing is changed
- (BOOL)beginsWith:(BroadcomV3D71Job *)clear
{
    struct Colour *const own = &_pass.colours[0];
    const struct Colour *const its = &clear->_pass.colours[0];
    BroadcomV3D71Texture *const texture = [self isPass] ? [self picture] : nil;
    if (texture == nil || _ownBinning || _head == NULL || self.layers != nil || _pass.layers > 1 || _pass.samples4 || own->target != its->target || !own->loads || !own->stores || own->flips || own->resolves || own->mixes
        || _pass.width != clear->_pass.width || _pass.height != clear->_pass.height || memcmp(&own->picture, &its->picture, sizeof(own->picture)) != 0) {
        return NO; // (another texture over the same bytes will do: all of them get the colour or a draw, and the first texture hears of it as of any that is written beside it)
    }
    const struct Colour before = *own;
    NSArray *const afresh = self.afresh;
    own->loads = NO;
    memcpy(own->clear, its->clear, sizeof(own->clear));
    if (own->storesCopy && [texture isOnePicture] && (afresh == nil || [afresh indexOfObjectIdenticalTo:texture] == NSNotFound)) {
        self.afresh = BroadcomV3D71Joined(afresh, nil, texture); // nothing of its copy has to be right before it
    }
    if (![self writeLists]) {
        *own = before;
        self.afresh = afresh;
        [self writeLists];
        return NO;
    }
    return YES;
}

/// Adds what it draws into to a pass. NO: a tile cannot be for both
- (BOOL)joins:(struct Pass *)pass
{
    const struct Colour *own = &_pass.colours[0], *its = &pass->colours[0];
    if (_pass.width != pass->width || _pass.height != pass->height || own->target != its->target || memcmp(&own->picture, &its->picture, sizeof(own->picture)) != 0 || _pass.middle != pass->middle
        || _pass.elsewhere != pass->elsewhere || _pass.samples2 != pass->samples2) {
        return NO;
    }
    struct Pass both = *pass;
    for (uint32_t i = 1; i < _pass.targets; i++) {
        const struct Colour *c = &_pass.colours[i];
        if (c->target == NULL) {
            continue;
        }
        if (both.colours[i].target == NULL) {
            both.colours[i] = *c; // (nothing that was drawn until now touches it, so it begins as this pass has it)
        } else if (both.colours[i].target != c->target || self.attachments.colorAttachments[i].loadAction == MTLLoadActionClear) {
            return NO;
        }
        both.targets = MAX(both.targets, i + 1);
    }
    uint32_t bytes = 0;
    for (uint32_t i = 0; i < both.targets; i++) {
        bytes += both.colours[i].target != NULL ? 4 * both.colours[i].target->words : 0;
        both.dropped &= both.colours[i].target != NULL ? ~(1u << i) : UINT32_MAX;
    }
    BroadcomV3D71TileSize(MAX(bytes, 4u), NO, &both.tileWidth, &both.tileHeight);
    both.halves = NO; // (each job decides that itself)
    both.colours[0].storesCopy = its->storesCopy && own->storesCopy && its->copyAddress == own->copyAddress;
    if (_pass.right != 0) {
        const BOOL first = both.right == 0;
        both.left = first ? _pass.left : MIN(both.left, _pass.left);
        both.top = first ? _pass.top : MIN(both.top, _pass.top);
        both.right = MAX(both.right, _pass.right);
        both.bottom = MAX(both.bottom, _pass.bottom);
    }
    both.written |= _pass.written;
    both.given |= _pass.given;
    both.draws += _pass.draws;
    *pass = both;
    return YES;
}

+ (BOOL)pass:(struct Pass *)pass of:(NSArray<BroadcomV3D71Job *> *)parts
{
    *pass = parts[0]->_pass;
    for (NSUInteger i = 1; i < parts.count; i++) {
        if (![parts[i] joins:pass]) {
            return NO;
        }
    }
    return YES;
}

/// The draws of all of these passes in their order, as one job; with `cells` only the groups of tiles that touch these, and into the copy for sampling alone. Nil: there is no memory for it.
/// The binner's lists of the passes are hung one behind the other until -partsAgain:. What the binner has to know is told anew at the start of each: the encoder of a pass begins with
/// kToldEverything, as that of a part of a parallel pass does, whose list is hung behind the others' in the same way. (What it does not tell are the packets that turn something on
/// for the draws that say so themselves: a depth's offset and bounds, the stencil's test, how a colour is blended; and the first instance and vertex, which count for one draw.)
+ (BroadcomV3D71Job *)jobOf:(NSArray<BroadcomV3D71Job *> *)parts early:(const struct BroadcomV3D71Cells *)cells
{
    BROADCOMV3D71_PACE(Joins);
    BroadcomV3D71Job *const first = parts.firstObject, *const last = parts.lastObject, *const job = [BroadcomV3D71Job new];
    if (![self pass:&job->_pass of:parts]) {
        return nil;
    }
    struct Pass *const pass = &job->_pass;
    job->_device = first->_device;
    job->_together = YES;
    job->_parts = (uint32_t)parts.count;
    job->_foundIn = parts;
    BOOL windows = YES, all = YES;
    NSMutableData *clips = [NSMutableData data], *reaches = [NSMutableData data], *puts = [NSMutableData data];
    NSMutableArray *kept = [NSMutableArray array];
    NSMutableArray *sampled = [NSMutableArray array];
    NSMutableData *firstPuts = [NSMutableData data];
    job->_remade = [NSMutableSet set];
    CFMutableSetRef has = CFSetCreateMutable(NULL, 0, NULL); // (a buffer that is in the list twice has the caches written back twice)
    MTLRenderPassDescriptor *attachments = [first.attachments copy];
    for (BroadcomV3D71Job *part in parts) {
        windows &= part.clips != nil;
        [clips appendData:part.clips ?: [NSData data]];
        [reaches appendData:part.reaches ?: [NSData data]]; // (what a later pass covers nobody sees of an earlier one, whatever that read in the tile)
        const uint32_t firstPut = (uint32_t)(puts.length / sizeof(struct Put));
        [firstPuts appendBytes:&firstPut length:sizeof(firstPut)];
        [puts appendData:part.puts ?: [NSData data]];
        if (part.puts == nil && puts.length != 0) { // of whose draws nothing is known: maybe they read what is there
            ((struct Put *)puts.mutableBytes)[puts.length / sizeof(struct Put) - 1].unknown = YES;
        }
        all &= part.reachesAll;
        for (id one in part->_kept) {
            if (!CFSetContainsValue(has, (__bridge const void *)one)) {
                CFSetAddValue(has, (__bridge const void *)one);
                [kept addObject:one];
            }
        }
        [sampled addObjectsFromArray:part.sampled ?: @[]];
        if (cells != NULL) {
            [part getsAllCopies]; // (all of its draws are drawn)
        }
        [job->_remade unionSet:part->_remade ?: [NSSet set]];
        for (uint32_t i = 1; i < part->_pass.targets; i++) {
            if (part->_pass.colours[i].target != NULL) {
                attachments.colorAttachments[i] = part.attachments.colorAttachments[i];
            }
        }
    }
    CFRelease(has);
    job->_kept = kept;
    job.sampled = sampled;
    job->_isReady = YES; // each of them was when its turn came
    job->_partsUnmade = cells == NULL ? parts : nil; // but for these, until it is known which draws are left out
    job->_firstPuts = firstPuts;
    job.attachments = attachments;
    BroadcomV3D71Texture *const texture = [first picture]; // as in the attachments: others over the same surface have the same copy
    if (!pass->colours[0].storesCopy) { // (nothing had sampled the picture yet when the first of them was encoded; or its copy got other memory since)
        BroadcomV3D71Memory *const copy = BroadcomV3D71CopyNow(texture, &pass->colours[0]);
        if (copy != nil) {
            [kept addObject:copy];
        }
    }
    if (cells != NULL && !pass->colours[0].storesCopy) {
        return nil;
    }
    if (cells != NULL) {
        // The rows stay as they are. And nothing has to be sorted that is not in these cells: with the windows the frame may end where they do
        const struct BroadcomV3D71Box around = BroadcomV3D71AroundCells(cells);
        pass->colours[0].stores = NO;
        pass->left = around.left;
        pass->top = around.top;
        pass->right = windows ? MIN((uint32_t)around.right, pass->width) : MAX(MIN((uint32_t)around.right, pass->width), pass->right);
        pass->bottom = windows ? MIN((uint32_t)around.bottom, pass->height) : MAX(MIN((uint32_t)around.bottom, pass->height), pass->bottom);
        job->_only = [NSData dataWithBytes:cells length:sizeof(*cells)];
        job.written = @[];
    } else {
        job.written = @[texture];
        job.reaches = reaches.length != 0 ? reaches : nil;
        job.puts = puts; // (what is drawn early is there to be read, so of that nothing is left out)
        job.reachesAll = all;
        job.clips = windows ? clips : nil;
    }
    job.copied = pass->colours[0].storesCopy ? @[texture] : nil;
    // The binner's memory of one of them, if it is enough: none of them runs meanwhile
    uint32_t state = 0, lists = 0;
    BroadcomV3D71BinnerBytes((pass->width + pass->tileWidth - 1) / pass->tileWidth * ((pass->height + pass->tileHeight - 1) / pass->tileHeight), &state, &lists);
    for (BroadcomV3D71Job *part in parts) {
        job->_listBytes += part->_listBytes;
    }
    lists = MAX(lists + kTileListsDrawn, BroadcomV3D71LongLists(pass, job->_listBytes));
    job->_stateAt = kListsBytes;
    job->_listsAt = (job->_stateAt + state + 4095) / 4096 * 4096;
    for (BroadcomV3D71Job *part in parts) {
        if (part->_memory.length >= job->_listsAt + lists && part->_memory.length > job->_memory.length) {
            job->_memory = part->_memory;
        }
    }
    job->_memory = job->_memory ?: [BroadcomV3D71Memory memoryForJobWithLength:job->_listsAt + lists device:job->_device];
    if (job->_memory == nil) {
        return nil;
    }
    job->_listsLength = (uint32_t)(job->_memory.length - job->_listsAt) / 4096 * 4096;
    // One list behind the other
    BroadcomV3D71BeginPacking();
    for (NSUInteger i = 0; i + 1 < parts.count; i++) {
        struct List end = {.bytes = parts[i].tail, .limit = V3D71_BRANCH_length};
        put_command(&end, BRANCH, .address = parts[i + 1].draw.binStart + BroadcomV3D71StartBytes());
    }
    job->_head = first->_head;
    job.draw = (struct BroadcomV3D71Draw){.binStart = first.draw.binStart, .binEnd = last.draw.binEnd};
    if (![job writeLists]) {
        [self partsAgain:parts];
        return nil;
    }
    // Of what is drawn early the windows end where that does
    const struct Clip *const its = clips.bytes;
    for (NSUInteger i = 0; windows && cells != NULL && i < clips.length / sizeof(*its); i++) {
        const struct Clip clip = {NULL, MAX(its[i].left, pass->left), MAX(its[i].top, pass->top), MIN(its[i].right, pass->right), MIN(its[i].bottom, pass->bottom)};
        BroadcomV3D71PutClip(its[i].at, clip.right > clip.left && clip.bottom > clip.top ? clip : (struct Clip){0});
    }
    return job;
}

/// Each of them has a list of its own again, which ends, and its own windows
+ (void)partsAgain:(NSArray<BroadcomV3D71Job *> *)parts
{
    BROADCOMV3D71_PACE(Joins);
    for (BroadcomV3D71Job *part in parts) {
        part.tail[0] = V3D71_FLUSH_opcode;
        const struct Clip *const clips = part.clips.bytes;
        for (NSUInteger i = 0; i < part.clips.length / sizeof(*clips); i++) {
            BroadcomV3D71PutClip(clips[i].at, clips[i]);
        }
    }
}

/// Whether a record of its draws has the memory that the copy of a texture has now. Unknown: there is no record of the texture at all, though the job samples it
enum HasRecord { kHasNone, kHasRecord, kHasUnknown };
- (enum HasRecord)hasRecordOf:(BroadcomV3D71Copy *)copy in:(BroadcomV3D71Memory *)memory
{
    const struct TextureRecord *all = self.records.bytes;
    enum HasRecord has = kHasUnknown;
    for (NSUInteger i = 0; i < self.records.length / sizeof(*all); i++) {
        if (all[i].texture.copyForSampling == copy) {
            if (all[i].sampled.address - memory.gpuAddress < memory.length) {
                return kHasRecord;
            }
            has = kHasNone;
        }
    }
    return has;
}

/// The copy of a texture that it samples is about to get other pixels. It gets a copy of the copy, and its records the new address. (The other way round, new memory for who writes the
/// copy, would not do: the records of the passes after it have the old address already, those of command buffers too that are only encoded yet.) NO: there is no memory
- (BOOL)setsAside:(BroadcomV3D71Texture *)texture
{
    BROADCOMV3D71_PACE(Aside);
    BroadcomV3D71Memory *const from = texture.sampledMemory;
    BroadcomV3D71Memory *const to = [BroadcomV3D71Memory memoryForJobWithLength:from.length device:_device];
    if (from == nil || to == nil) {
        return NO;
    }
    to.hasPicture = YES;
    [from cpuBegins];
    memcpy(to.contents, from.contents, from.length);
    [to cpuWrote:NSMakeRange(0, from.length)];
    struct TextureRecord *all = self.records.mutableBytes;
    BroadcomV3D71Copy *const copy = texture.copyForSampling;
    for (NSUInteger i = 0; i < self.records.length / sizeof(*all); i++) {
        if (all[i].texture.copyForSampling == copy && all[i].sampled.address - from.gpuAddress < from.length) {
            uint8_t record[kBroadcomV3D71TextureRecordBytes];
            all[i].sampled.address = (uint32_t)(all[i].sampled.address - from.gpuAddress + to.gpuAddress);
            BroadcomV3D71TextureRecord(&all[i].sampled, all[i].compared, record);
            memcpy(all[i].at, record, sizeof(record));
        }
    }
    _kept = BroadcomV3D71Joined(_kept, nil, to);
    BroadcomV3D71PaceCounts(kPaceSetAside, from.length);
    return YES;
}

/// In which cells of the picture one of its draws may read
- (BroadcomV3D71Asks *)asksOf:(const struct BroadcomV3D71Place *)picture
{
    BROADCOMV3D71_PACE(Looks);
    static BroadcomV3D71Asks *nothing;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        nothing = [BroadcomV3D71Asks new];
    });
    const struct Places samples = [self samples];
    const struct BroadcomV3D71Place *const met = metBy(samples, picture);
    if (met == NULL) {
        return nothing;
    }
    for (BroadcomV3D71Asks *asks in self.asks) {
        if ((__bridge const void *)asks->copy == picture->copy) {
            return asks;
        }
    }
    BroadcomV3D71Asks *asks = [BroadcomV3D71Asks new];
    BroadcomV3D71Texture *const texture = picture->texture;
    asks->copy = texture.copyForSampling;
    self.asks = BroadcomV3D71Joined(self.asks, nil, asks);
    BOOL other = NO, before = NO;
    for (NSUInteger i = (NSUInteger)(met - samples.list); i < samples.count; i++) {
        const BOOL one = BroadcomV3D71PlacesMeet(&samples.list[i], picture);
        other |= one && samples.list[i].copy != picture->copy;
        before |= one && i < self.sampledBefore;
    }
    asks->how = 1;
    if (other) {
        asks->why = @"samples it by another texture over the same memory, with a copy of its own";
    } else if (!self.looksWhereDrawn || self.renewed) {
        asks->why = @"samples it with draws of which nobody noted where they look";
    } else if (before) {
        asks->why = @"samples it with a draw from before anybody knew who draws into it";
    }
    for (BroadcomV3D71LookingDraw *draw in asks->why == nil ? self.looking : nil) {
        struct BroadcomV3D71Box boxes[kBroadcomV3D71MostRegions];
        NSString *why = nil;
        const uint32_t count = [self tilesOf:texture level:0 slice:0 width:1 height:1 readBy:draw into:boxes why:&why];
        if (count == kBroadcomV3D71Unknown) {
            asks->why = [@"samples it where nobody knows: " stringByAppendingString:why ?: @""];
            break;
        }
        for (uint32_t i = 0; i < count; i++) {
            BroadcomV3D71AddCells(&asks->cells, boxes[i].left, boxes[i].top, boxes[i].right, boxes[i].bottom);
        }
    }
    asks->how = asks->why != nil ? -1 : 1;
    return asks;
}

@end

#pragma mark The passes of a command buffer

@implementation BroadcomV3D71Together {
    NSArray<BroadcomV3D71Job *> *_jobs;
    NSError * (^_run)(BroadcomV3D71Job *);
    void (^_fault)(NSArray<BroadcomV3D71Job *> *);
    NSMutableArray<NSString *> *_lines; // nil: nobody wants to know
    NSMutableArray<BroadcomV3D71Texture *> *_drawn; // whose copies are tracked
    struct Pass _pass;    // the passes that wait, as one
    // What each job of the buffer draws into, for who looks through many of them; `pass`: it is one. Memory of the jobs' own
    struct Row {
        struct Places into;
        BOOL pass;
    } *_rows;
    uint64_t _took, _ran; // for the lines: nanoseconds in -runsFrom:error:, and of these in the jobs
    BroadcomV3D71Texture *_waits;                    // into which passes wait now, or nil
    NSMutableArray<BroadcomV3D71Texture *> *_wanted; // whose copies stay as they are for them (-keepsCopy:)
    NSMutableArray<NSArray<BroadcomV3D71Job *> *> *_left; // passes that only clear and were not run, each with the one that begins with its colour, until that has run
}

+ (BOOL)isOn
{
    askOnce();
    return gOn.copies || gOn.joins || gOn.clears;
}

+ (void)leavesAlone:(NSArray<BroadcomV3D71Job *> *)jobs
{
    atomic_fetch_add_explicit(&gCounted.sets, [self isOn] && jobs.count > 1, memory_order_relaxed);
}

- (instancetype)initWithJobs:(NSArray<BroadcomV3D71Job *> *)jobs tells:(BOOL)tells run:(NSError * (^)(BroadcomV3D71Job *))run fault:(void (^)(NSArray<BroadcomV3D71Job *> *))fault
{
    NSUInteger passes = 0;
    for (BroadcomV3D71Job *job in [BroadcomV3D71Together isOn] ? jobs : nil) {
        if (job.jump != nil) {
            return nil; // which jobs come after one another is not known
        }
        passes += [job isPass];
    }
    if (passes == 0 || (self = [super init]) == nil) {
        return nil;
    }
    _jobs = jobs;
    _run = run;
    if (tells || gOn.tells) {
        __weak BroadcomV3D71Together *const weak = self;
        _run = ^NSError *(BroadcomV3D71Job *job) {
            const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            NSError *error = run(job);
            BroadcomV3D71Together *const own = weak;
            if (own != nil) {
                own->_ran += clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began;
            }
            return error;
        };
    }
    _fault = fault;
    _lines = tells || gOn.tells ? [NSMutableArray array] : nil;
    _drawn = [NSMutableArray array];
    _rows = calloc(jobs.count, sizeof(*_rows));
    if (_rows == NULL) {
        return nil;
    }
    for (NSUInteger i = 0; i < jobs.count; i++) {
        _rows[i].pass = [jobs[i] isPass];
        _rows[i].into = _rows[i].pass && passes > 1 ? [jobs[i] into] : (struct Places){0}; // (nobody asks for that of a pass that is the only one)
    }
    if (passes > 1) {
        [self marksWhatIsRead];
    }
    return self;
}

- (void)dealloc
{
    free(_rows);
}

/// The passes that draw into memory which one of the passes reads as a buffer: a texture over a buffer, or beside one in a heap. They are not joined with others, and nothing is asked before they
/// have run
- (void)marksWhatIsRead
{
    BOOL may = NO;
    for (NSUInteger k = 0; k < _jobs.count; k++) {
        for (NSUInteger i = 0; i < _rows[k].into.count; i++) {
            may |= !_rows[k].into.list[i].alone;
        }
    }
    if (!may) {
        return;
    }
    struct Spans read = {0};
    BOOL all = NO;
    for (NSUInteger k = 0; k < _jobs.count; k++) {
        all |= _rows[k].pass && ![_jobs[k] addsBuffersTo:&read];
    }
    for (NSUInteger k = 0; k < _jobs.count; k++) {
        for (NSUInteger i = 0; i < _rows[k].into.count; i++) {
            const struct BroadcomV3D71Place *const into = &_rows[k].into.list[i];
            struct Span bytes = {into->first, into->last, NO};
            _jobs[k]->_drawsWhatIsRead |= all || (!into->alone && bytes.first <= bytes.last && spansMeet(&read, &(struct Spans){.list = &bytes, .count = 1}));
        }
    }
    free(read.list);
}

- (NSArray<NSString *> *)lines
{
    return [_lines ?: @[] arrayByAddingObject:[NSString stringWithFormat:@"TOGETHER took %.3f ms of the processor beside the jobs", (double)(_took - _ran) / 1e6]];
}

- (void)says:(NSString *)line
{
    [_lines addObject:line];
}

/// For V3DPICTURE: its times
- (void)tells:(BroadcomV3D71Job *)job
{
    if (_lines != nil && job.told == nil) {
        job.told = [BroadcomV3D71ToldJob new];
    }
}

- (NSString *)namesOf:(NSArray<BroadcomV3D71Job *> *)jobs
{
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (BroadcomV3D71Job *job in jobs) {
        [names addObject:[NSString stringWithFormat:@"P%02lu", (unsigned long)[_jobs indexOfObjectIdenticalTo:job]]];
    }
    return [names componentsJoinedByString:@" "];
}

/// Whether the copy of a picture is to be stored by `drawing`, the job that comes before `next` and draws into it. `plain`: that one only draws. `asked`: as a later job of this buffer reads it, and to make
/// right for that one what the copy lacks would take longer
- (BOOL)storesCopyOf:(BroadcomV3D71Texture *)texture by:(BroadcomV3D71Job *)drawing from:(NSUInteger)next plain:(BOOL)plain asked:(BOOL *)asked
{
    BROADCOMV3D71_PACE(Tracks);
    *asked = NO;
    if (!gOn.copies) {
        return YES;
    }
    struct BroadcomV3D71Cells all = {0};
    NSUInteger plainly = plain ? next : 0; // up to here all jobs draw only: so what a later pass reads out of buffers is there now
    const struct BroadcomV3D71Place place = BroadcomV3D71PlaceOf(texture);
    for (NSUInteger k = next; k < _jobs.count; k++) {
        BroadcomV3D71Job *const job = _jobs[k];
        BOOL reads = k - next >= kMostAhead;
        if (!_rows[k].pass) {
            reads |= job.resources == nil;
            for (id resource in job.resources) {
                BroadcomV3D71Texture *own = ownOf(resource);
                const struct BroadcomV3D71Place its = own != nil ? BroadcomV3D71PlaceOf(own) : place;
                reads |= own != nil && BroadcomV3D71PlacesMeet(&its, &place);
            }
        } else if (!reads && metBy([job samples], &place) != NULL) {
            for (; plainly >= next && plainly <= k; plainly = [_jobs[plainly] onlyDraws] ? plainly + 1 : 0) {
            }
            if (plainly == 0 || [job makesWhatIsLate] != nil) {
                reads = YES;
            } else {
                BroadcomV3D71Asks *asks = [job asksOf:&place];
                reads = asks->how < 0;
                BroadcomV3D71JoinCells(&all, &asks->cells);
            }
        }
        if (reads) {
            *asked = YES;
            return YES;
        }
    }
    const double make = BroadcomV3D71TakesToMake(texture, &all);
    if (make != 0 && make > takesToStoreAll(drawing, texture, make)) {
        *asked = YES;
        return YES;
    }
    return !texture.sparesCopy;
}

/// The pictures that a job loads and stores, and stores for sampling as well: from here on what their copies lack is noted
- (void)tracks:(BroadcomV3D71Job *)job from:(NSUInteger)next plain:(BOOL)plain
{
    BROADCOMV3D71_PACE(Tracks);
    const struct Pass pass = job.pass;
    if (job.layers != nil || pass.layers > 1 || pass.samples4 || job.edges.count != 0 || job.attachments == nil) {
        return;
    }
    for (uint32_t i = 0; i < pass.targets; i++) {
        const struct Colour *c = &pass.colours[i];
        BroadcomV3D71Texture *texture = c->target != NULL && !c->isAlpha && !c->isData ? ownOf(job.attachments.colorAttachments[i].texture) : nil;
        if (texture == nil || !c->loads || !c->stores || c->flips || !texture.lacksByCells || c->picture.width != pass.width || c->picture.height != pass.height) {
            continue;
        }
        // One without a copy for this pass has nothing noted of it, unless it is one of several that are drawn as one, some of which had none yet
        if (!c->storesCopy && (!job->_together || texture.sampledMemory == nil)) {
            continue;
        }
        if (!job->_together && (!gOn.copies || (pass.width + 63) / 64 * ((pass.height + 63) / 64) < kLeastCells) && !texture.notesWhatItLacks) {
            continue;
        }
        if (![texture oldIsLacking]) {
            continue;
        }
        BroadcomV3D71Tracked *tracked = [BroadcomV3D71Tracked new];
        tracked->texture = texture;
        const BOOL stores = [self storesCopyOf:texture by:job from:next plain:plain asked:&tracked->asked] && c->storesCopy;
        job.tracked = BroadcomV3D71Joined(job.tracked, nil, tracked);
        if (!stores && c->storesCopy) {
            [job leavesOutCopy:i of:texture];
            atomic_fetch_add_explicit(&gCounted.spared, 1, memory_order_relaxed);
        }
        BOOL noted = NO;
        for (BroadcomV3D71Texture *drawn in _drawn) {
            noted |= drawn.copyForSampling == texture.copyForSampling;
        }
        if (!noted) {
            [_drawn addObject:texture];
        }
    }
}

/// Of a pass that samples such a picture: where it reads. Only there the copy is made right, when the job gets ready
- (void)asks:(BroadcomV3D71Job *)job
{
    BROADCOMV3D71_PACE(Looks);
    if (job.sampled.count == 0 || [job makesWhatIsLate] != nil || ![job onlyDraws]) {
        return;
    }
    const struct Places samples = [job samples];
    NSUInteger asked = 0;
    for (NSUInteger i = 0; i < samples.count && asked * job.looking.count < kMostAsked; i++) {
        BroadcomV3D71Texture *const texture = samples.list[i].texture;
        if (texture.lacksByCells && texture.notesWhatItLacks) {
            [job asksOf:&samples.list[i]];
            asked++;
        }
    }
}

/// A pass that only clears is not run if the next that touches that memory goes on with the picture: that one begins with the colour. (Core Animation clears the glass's picture, finds that it needs the background first,
/// ends the pass, and comes back when it has that: one job, a store of all tiles into both orders, and their load, for one colour.) Asked when its turn has come, as only then is it known what the passes after it read;
/// and as far as only passes come that do nothing but draw. If the other one does not come to it, as something before it failed, it runs at the end
- (BOOL)leavesOutClear:(NSUInteger)k
{
    BROADCOMV3D71_PACE(Chooses);
    BroadcomV3D71Job *const clear = _jobs[k];
    if (!gOn.clears || BroadcomV3D71IsOff(kBroadcomV3D71OffClears) || ![clear clearsOnly]) { // (nor one whose picture a pass reads as a buffer: -onlyDraws)
        return NO;
    }
    const struct BroadcomV3D71Place place = BroadcomV3D71PlaceOf([clear picture]);
    for (NSUInteger i = k + 1; i < MIN(_jobs.count, k + 1 + kMostAhead); i++) {
        BroadcomV3D71Job *const job = _jobs[i];
        if (!_rows[i].pass || [job makesWhatIsLate] != nil || metBy([job samples], &place) != NULL) {
            return NO;
        }
        if (metBy(_rows[i].into, &place) != NULL) {
            if (![job beginsWith:clear]) {
                return NO;
            }
            const uint32_t cells = (clear.pass.width + 63) / 64 * ((clear.pass.height + 63) / 64);
            _left = _left ?: [NSMutableArray array];
            [_left addObject:@[clear, job]];
            clear->_drawnWith = YES;
            atomic_fetch_add_explicit(&gCounted.clears, 1, memory_order_relaxed);
            atomic_fetch_add_explicit(&gCounted.clearedCells, cells, memory_order_relaxed);
            if (_lines != nil) {
                [self says:[NSString stringWithFormat:@"P%02lu is not run: P%02lu begins with its colour, %u areas of 64 x 64", (unsigned long)k, (unsigned long)i, cells]];
            }
            return YES;
        }
        if (![job onlyDraws]) {
            return NO; // it may write by other ways, and what it writes others may read
        }
    }
    return NO;
}

/// A job has run: a clear that was left out for it is done with, unless the GPU drew nothing of it
- (void)hasRun:(BroadcomV3D71Job *)job
{
    for (NSUInteger i = _left.count; i-- > 0;) {
        if (_left[i][1] == job && !job->_undrawn) {
            [_left removeObjectAtIndex:i];
        }
    }
}

/// Runs a job that is one of the buffer's, by itself
- (NSError *)runs:(NSUInteger)k
{
    if ([self leavesOutClear:k]) {
        return nil;
    }
    BroadcomV3D71Job *const job = _jobs[k];
    [self asks:job];
    [self tracks:job from:k + 1 plain:[job onlyDraws]];
    NSError *error = _run(job);
    [self hasRun:job];
    if (error != nil) {
        _fault(@[job]);
    }
    return error;
}

/// Why `job` cannot run, or be made ready, before what `parts` draw. nil: it can, and with `now` what they sample and it writes has been set aside: a copy of the copy. Another thread may sample it
/// too, and would make it anew where it is, as soon as somebody has drawn into its memory by whatever texture. `aside`: the bytes of that
- (NSString *)whyNot:(BroadcomV3D71Job *)job before:(NSArray<BroadcomV3D71Job *> *)parts now:(BOOL)now aside:(NSUInteger *)aside
{
    BROADCOMV3D71_PACE(Chooses);
    const struct Places into = [job into], samples = [job samples];
    for (NSUInteger i = 0; i < into.count + samples.count; i++) {
        const BOOL writes = i < into.count;
        const struct BroadcomV3D71Place *const its = writes ? &into.list[i] : &samples.list[i - into.count];
        BOOL current = writes ? NO : its->inPlace; // (what it samples is made anew if it is old: asked only if somebody else samples it)
        for (BroadcomV3D71Job *part in parts) {
            const struct Places sampled = [part samples];
            for (NSUInteger k = 0; k < sampled.count && !current; k++) {
                const struct BroadcomV3D71Place *const one = &sampled.list[k];
                if (writes ? !BroadcomV3D71PlacesMeet(one, its) : one->copy != its->copy) {
                    continue;
                }
                if (one->inPlace) {
                    return @"writes what an earlier one samples, which has no copy";
                }
                if ([part lacksCopyOf:one->texture]) {
                    if (!writes) {
                        continue; // (nobody has written it since that one's turn came: both want the same copy)
                    }
                    if (now) {
                        [part getsCopyOf:one->texture]; // as it is before that, and then it is set aside as any other
                    }
                }
                current = !writes && its->texture.copyIsCurrent;
                BroadcomV3D71Memory *const memory = one->texture.sampledMemory;
                const enum HasRecord has = current || memory == nil ? kHasNone : [part hasRecordOf:one->texture.copyForSampling in:memory];
                if (has == kHasNone) {
                    continue;
                }
                if (has == kHasRecord && writes && one->copy != its->copy && gOn.keeps && !BroadcomV3D71IsOff(kBroadcomV3D71OffKeeps)) {
                    // Another texture is drawn over the bytes of the one that the earlier pass samples, and has a copy of its own: the copy that is looked up needs only to stay what it is, and the next one who samples
                    // that texture has to come after it. (WindowServer draws a round corner of 116 x 116 pixels over the first bytes of a toolbar's strip of 1480 x 168, all of which it has just used)
                    if (now) {
                        [self wants:one->texture];
                    }
                    continue;
                }
                if (has == kHasUnknown || memory.length > kMostAside || (now && ![part setsAside:one->texture])) {
                    return @"writes a large picture that an earlier one samples";
                }
                *aside += memory.length;
                atomic_fetch_add_explicit(&gCounted.aside, now, memory_order_relaxed);
            }
        }
        if (now && !current) { // (it samples or draws the texture itself, and every earlier one has its own by now)
            [self letsGoOf:its->copy];
        }
    }
    return nil;
}

- (void)wants:(BroadcomV3D71Texture *)texture
{
    for (BroadcomV3D71Texture *one in _wanted) {
        if (one.copyForSampling == texture.copyForSampling) {
            return;
        }
    }
    _wanted = _wanted ?: [NSMutableArray array];
    [_wanted addObject:texture];
    [texture keepsCopy:YES];
    atomic_fetch_add_explicit(&gCounted.kept, 1, memory_order_relaxed);
}

/// NULL: of all
- (void)letsGoOf:(const void *)copy
{
    for (NSUInteger i = _wanted.count; i-- > 0;) {
        if (copy == NULL || (__bridge const void *)_wanted[i].copyForSampling == copy) {
            [_wanted[i] keepsCopy:NO];
            [_wanted removeObjectAtIndex:i];
        }
    }
}

/// Whichever way: the passes are drawn, or have failed
- (void)waitEnds
{
    [_waits waits:NO];
    _waits = nil;
    [self letsGoOf:NULL];
}

/// The job that ends the wait of these passes anyway before the pass after `last` could join them, as it writes over what one of them samples, or NSNotFound. Then a job begins behind `last` whether that is drawn with
/// them or not, and it may as well begin with it: nothing has to be drawn early for that. (What ends any wait, whoever waits, is no reason: a kernel, say. Nor is it if no such pass comes.)
- (NSUInteger)endOf:(NSArray<BroadcomV3D71Job *> *)parts behind:(NSUInteger)last into:(BroadcomV3D71Texture *)texture
{
    const struct BroadcomV3D71Place place = BroadcomV3D71PlaceOf(texture);
    const NSUInteger end = MIN(_jobs.count, last + 1 + kMostAhead);
    NSUInteger after = last + 1, aside = 0;
    while (after < end && _rows[after].pass && metBy(_rows[after].into, &place) == NULL) {
        after++;
    }
    for (NSUInteger k = last + 1; after < end && _rows[after].pass && k <= after; k++) {
        if (![_jobs[k] onlyDraws] || [_jobs[k] makesWhatIsLate] != nil) {
            return NSNotFound;
        }
        if ([self whyNot:_jobs[k] before:parts now:NO aside:&aside] != nil) {
            return k;
        }
    }
    return NSNotFound;
}

/// Whether it is worth while to draw these cells early, and to set so many bytes aside, so that `parts`, which wait, and the next can be one: `pass`. `says`: the reckoning, if there are `_lines`
- (BOOL)pays:(const struct BroadcomV3D71Cells *)cells aside:(NSUInteger)aside of:(NSArray<BroadcomV3D71Job *> *)parts and:(NSUInteger)last for:(const struct Pass *)pass into:(BroadcomV3D71Texture *)texture
        says:(NSString *__autoreleasing *)says
{
    const BOOL reads = !BroadcomV3D71NoCells(cells);
    if (gOn.follows) { // so that the jobs take the boxes that were found here (-boxesOf:is:looks:into:most:), whatever is decided
        struct BroadcomV3D71Cells all = {0};
        uint32_t most = UINT32_MAX;
        for (BroadcomV3D71Job *part in [parts arrayByAddingObject:_jobs[last]]) {
            [part addsReached:&all among:NULL until:UINT32_MAX following:&most];
        }
    }
    if (gOn.always || (!reads && aside == 0)) {
        return YES;
    }
    const uint32_t frame = (pass->width + pass->tileWidth - 1) / pass->tileWidth * ((pass->height + pass->tileHeight - 1) / pass->tileHeight);
    double early = (double)aside / (kBroadcomV3D71Cell * kBroadcomV3D71Cell * 4) * kBringCell;
    if (reads) {
        const struct BroadcomV3D71Box around = BroadcomV3D71AroundCells(cells);
        const uint32_t across = (MIN((uint32_t)around.right, pass->width) + pass->tileWidth - 1) / pass->tileWidth;
        const uint32_t down = (MIN((uint32_t)around.bottom, pass->height) + pass->tileHeight - 1) / pass->tileHeight;
        early += kJob + kSortTile * across * down + BroadcomV3D71CellsInGroups(cells, across, down, pass->tileWidth, pass->tileHeight) * (kLoad + kStoreCopy + kDrawCell);
    }
    // Else there is a job more, and what the passes that wait draw is loaded and stored by the next again, where that draws too. And what is read has to get into the copy
    const uint32_t known = texture.cellsOfPass;
    uint32_t drawn = known != 0 ? known : frame / 8;
    const double job = kJob + kSortTile * frame, twice = kLoad + kStore;
    if (!countsOwn()) {
        // Half of what the last passes drew; and if the copy is not stored anyway, what is read of it
        const double read = !gOn.copies || !texture.sparesCopy ? drawn / 2 * kStoreCopy : reads ? MIN(BroadcomV3D71TakesToMake(texture, cells), drawn * kStoreCopy) : 0;
        return early < job + drawn / 2 * twice + read;
    }
    // All of it goes by this picture. What the last passes drew said no to a window that moves after a caret, and what comes of a no, two passes in the place of one, said it again and again
    BroadcomV3D71Job *const next = _jobs[last];
    const NSUInteger ends = [self endOf:parts behind:last into:texture];
    if (ends != NSNotFound) {
        if (_lines != nil) {
            *says = [NSString stringWithFormat:@"P%02lu ends the wait behind it anyway, so no job would be spared", (unsigned long)ends];
        }
        return NO;
    }
    early *= kForOne;
    if (early < job) {
        return YES;
    }
    struct BroadcomV3D71Cells waiting = {0}, both = {0};
    uint32_t vertices = kMostToDecide;
    BOOL all = YES;
    for (BroadcomV3D71Job *part in parts) {
        all &= [part addsReached:&waiting among:NULL until:UINT32_MAX following:&vertices];
    }
    const uint32_t own = BroadcomV3D71CountCells(&waiting);
    const double make = reads ? BroadcomV3D71TakesToMake(texture, cells) : 0;
    double spares = job + MIN(own * kStoreCopyBeside, make);
    vertices = kMostToDecide;
    all &= early < spares || [next addsReached:&both among:&waiting until:(early - spares) / twice + 1 following:&vertices];
    BroadcomV3D71MeetCells(&both, &waiting);
    const uint32_t twiceDrawn = BroadcomV3D71CountCells(&both);
    spares += twiceDrawn * twice;
    if (early >= spares && !all) {
        // Of some draws it is not known what they reach: half of what the last passes drew, or of what is known of these
        drawn = MAX(drawn, own);
        spares = MAX(spares, job + drawn / 2 * twice + MIN(drawn * kStoreCopyBeside, make));
    }
    if (_lines != nil) {
        *says = [NSString stringWithFormat:@"%.2f ms early, of which %.0f %% count, for %.2f; %u areas wait, %u of them drawn by both%s", early / kForOne / 1e3, 100 * kForOne, spares / 1e3, own, twiceDrawn,
                                           all ? "" : ", as far as is known"];
    }
    return early < spares;
}

/// Whether one pass more would make a job of them that takes the GPU too long
- (BOOL)takesTooLong:(NSUInteger)parts into:(BroadcomV3D71Texture *)texture
{
    const uint32_t each = texture.timeOfPass;
    return each == 0 ? parts > kMostUnknown && !gOn.always : parts * each > (BroadcomV3D71Rank() == kBroadcomV3D71RankHigh ? kMostTimeFirst : kMostTime);
}

/// The next pass from `next` on that can be drawn with `parts`, and in `cells` what the jobs before it read of their picture; `both`: with it, as one. NSNotFound: there is none. `why`, if there are `_lines`:
/// why there is none, or why it pays
- (NSUInteger)nextPart:(NSUInteger)next for:(NSArray<BroadcomV3D71Job *> *)parts reads:(struct BroadcomV3D71Cells *)cells as:(struct Pass *)both why:(NSString *__autoreleasing *)why
{
    BROADCOMV3D71_PACE(Chooses);
    BroadcomV3D71Texture *const texture = [parts.lastObject picture];
    const struct BroadcomV3D71Place place = BroadcomV3D71PlaceOf(texture);
    memset(cells, 0, sizeof(*cells));
#define NOPART(number, because) do { *why = _lines != nil ? [NSString stringWithFormat:@"P%02lu %@", (unsigned long)(number), (because)] : nil; return NSNotFound; } while (0)
    // Whether there is one at all, before anything is asked of the others: most pictures have one pass
    NSUInteger last = next;
    const NSUInteger end = MIN(_jobs.count, next + kMostAhead);
    while (last < end && _rows[last].pass && metBy(_rows[last].into, &place) == NULL) {
        last++;
    }
    if (last == _jobs.count) {
        *why = @"it is the last";
        return NSNotFound;
    }
    if (last == end) {
        NOPART(last, @"is not looked at any more");
    }
    if (!_rows[last].pass) {
        NOPART(last, @"is no pass");
    }
    if (parts.count >= kMostParts) {
        NOPART(last, @"is one too many");
    }
    if ([self takesTooLong:parts.count + 1 into:texture]) {
        NOPART(last, @"would make it too long for the GPU");
    }
    NSUInteger aside = 0;
    for (NSUInteger k = next; k <= last; k++) {
        BroadcomV3D71Job *const job = _jobs[k];
        if (![job onlyDraws]) {
            NOPART(k, @"writes buffers or textures, or what one reads as a buffer, counts, or makes some of its draws as it runs");
        }
        if ([job makesWhatIsLate] != nil) {
            NOPART(k, @"cannot be made");
        }
        NSString *const not = [self whyNot:job before:parts now:NO aside:&aside];
        if (not != nil) {
            NOPART(k, not);
        }
        if (k == last) {
            break;
        }
        BroadcomV3D71Asks *const asks = [job asksOf:&place];
        if (asks->how < 0) {
            NOPART(k, asks->why);
        }
        BroadcomV3D71JoinCells(cells, &asks->cells);
        if (!gOn.waits && !BroadcomV3D71NoCells(cells)) {
            NOPART(k, @"reads the picture");
        }
    }
    BroadcomV3D71Job *const job = _jobs[last];
    NSString *const not = [job picture].copyForSampling != texture.copyForSampling ? @"draws into another texture over the same memory, which has a copy of its own" : [job whyNoPart];
    if (not != nil) {
        NOPART(last, not);
    }
    *both = _pass;
    if (![job joins:both]) {
        NOPART(last, @"draws into the picture in another way, or clears a colour that the tiles have still");
    }
    if (both->draws > kMostDraws) {
        NOPART(last, @"has too many draws for one job");
    }
    NSString *reckoned = nil;
    if (![self pays:cells aside:aside of:parts and:last for:both into:texture says:&reckoned]) {
        atomic_fetch_add_explicit(&gCounted.notWorth, 1, memory_order_relaxed);
        NOPART(last, ([NSString stringWithFormat:@"would spare less than what is read before it costs%@%@", reckoned != nil ? @": " : @"", reckoned ?: @""]));
    }
#undef NOPART
    *why = reckoned;
    return last;
}

/// Draws all of the parts, as one job if they are several
- (NSError *)finishes:(NSArray<BroadcomV3D71Job *> *)parts early:(BOOL)early before:(NSUInteger)next
{
    BroadcomV3D71Job *const one = parts.count == 1 && !early ? parts[0] : [BroadcomV3D71Job jobOf:parts early:NULL];
    if (one != nil) {
        [self tells:one];
        [self tracks:one from:next plain:YES];
        NSError *error = _run(one);
        if (one != parts[0]) {
            [BroadcomV3D71Job partsAgain:parts];
        }
        // (With too little memory for the tiles' lists nothing has been drawn yet: one after the other they need less at a time)
        if (error == nil || !one->_undrawn || parts.count == 1) {
            for (BroadcomV3D71Job *part in one->_undrawn ? nil : parts) { // (none begins with the colour of a clear today: -whyNoPart)
                [self hasRun:part];
            }
            if (error != nil) {
                _fault(parts);
            } else {
                atomic_fetch_add_explicit(&gCounted.joined, parts.count - 1, memory_order_relaxed);
                [[one picture] passes:(uint32_t)parts.count took:one->_took];
                for (BroadcomV3D71Job *part in parts) {
                    part->_drawnWith = one != part;
                }
                if (_lines != nil) {
                    [self says:[NSString stringWithFormat:@"%@ %@: %@", parts.count > 1 ? @"TOGETHER" : @"ALONE", [self namesOf:parts], [one drawnText]]];
                }
            }
            return error;
        }
    }
    for (BroadcomV3D71Job *part in parts) {
        part->_drawnWith = NO;
        BroadcomV3D71Job *const alone = [BroadcomV3D71Job jobOf:@[part] early:NULL];
        [self tracks:alone from:[_jobs indexOfObjectIdenticalTo:part] + 1 plain:YES];
        NSError *error = alone != nil ? _run(alone) : [NSError errorWithDomain:MTLCommandBufferErrorDomain code:MTLCommandBufferErrorOutOfMemory
                                                                      userInfo:@{NSLocalizedDescriptionKey : @"There was no memory for a render pass's lists."}];
        [BroadcomV3D71Job partsAgain:@[part]];
        if (alone != nil && !alone->_undrawn) {
            [self hasRun:part];
        }
        if (error != nil) {
            [[part picture] writtenWithCopy:NO]; // (some may have been drawn early)
            _fault(@[part]);
            return error;
        }
    }
    return nil;
}

- (NSUInteger)runsFrom:(NSUInteger)next error:(NSError **)error
{
    if (_lines == nil) {
        return [self drawsFrom:next error:error];
    }
    const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    NSMutableArray<NSString *> *const before = gLines; // (a program can commit in a block that is called here)
    gLines = _lines;
    next = [self drawsFrom:next error:error];
    gLines = before;
    _took += clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began;
    return next;
}

static void waitEnds(__unsafe_unretained BroadcomV3D71Together *const *together)
{
    [*together waitEnds];
}

- (NSUInteger)drawsFrom:(NSUInteger)next error:(NSError **)error
{
    BroadcomV3D71Job *const first = _jobs[next];
    if (!gOn.joins || [first makesWhatIsLate] != nil || [first whyNoPart] != nil) {
        *error = [self runs:next];
        return next + 1;
    }
    NSMutableArray<BroadcomV3D71Job *> *const parts = [NSMutableArray arrayWithObject:first];
    BroadcomV3D71Texture *const texture = [first picture];
    const struct BroadcomV3D71Place place = BroadcomV3D71PlaceOf(texture);
    _pass = first.pass;
    [self asks:first];
    *error = [first getsReady];
    next++;
    __attribute__((cleanup(waitEnds), unused)) __unsafe_unretained BroadcomV3D71Together *const together = self;
    _waits = texture;
    [texture waits:YES];
    BOOL early = NO, goes = *error == nil;
    NSError *failed = nil; // of a job between them, which comes after the parts that are not drawn yet
    while (goes) {
        struct BroadcomV3D71Cells cells;
        NSString *why = nil;
        struct Pass both;
        NSUInteger aside = 0;
        const NSUInteger part = [self nextPart:next for:parts reads:&cells as:&both why:&why];
        if (part == NSNotFound) {
            if (_lines != nil) {
                [self says:[NSString stringWithFormat:@"%@ cannot wait: %@", [self namesOf:parts], why]];
            }
            atomic_fetch_add_explicit(&gCounted.ends, next < _jobs.count, memory_order_relaxed);
            break;
        }
        const BOOL reads = !BroadcomV3D71NoCells(&cells);
        if (reads) {
            // What is read is drawn now, into the copy alone
            BroadcomV3D71Job *const some = [texture oldIsLacking] && [texture isAheadIn:&cells] ? [BroadcomV3D71Job jobOf:parts early:&cells] : nil;
            early = YES;
            [self tells:some];
            NSError *not = some != nil ? _run(some) : nil;
            [BroadcomV3D71Job partsAgain:parts];
            if (some == nil || not != nil) {
                [texture isAheadIn:NULL];
                if (_lines != nil) {
                    [self says:[NSString stringWithFormat:@"%@ cannot wait: some of its tiles could not be drawn early", [self namesOf:parts]]];
                }
                if (some != nil && !some->_undrawn) {
                    // The same draws would fail once more, and if they hang take the time limit twice, for which the program gets a shorter one. What the copy has now nobody knows: whole groups
                    // of tiles were drawn there
                    [texture writtenWithCopy:NO];
                    _fault(parts);
                    *error = not;
                    return next;
                }
                break; // for want of memory: all of it is drawn first, as without this
            }
            atomic_fetch_add_explicit(&gCounted.early, 1, memory_order_relaxed);
            atomic_fetch_add_explicit(&gCounted.earlyCells, BroadcomV3D71CountCells(&cells), memory_order_relaxed);
            if (_lines != nil) {
                [self says:[NSString stringWithFormat:@"EARLY %@: %@%@%@", [self namesOf:parts], [some drawnText], why != nil ? @"; it pays: " : @"", why ?: @""]];
            }
        }
        for (; next < part && goes; next++) {
            BroadcomV3D71Job *const job = _jobs[next];
            if ([self leavesOutClear:next]) {
                continue;
            }
            if ([self whyNot:job before:parts now:YES aside:&aside] != nil) {
                goes = NO;
                break; // it runs when the parts are drawn
            }
            [self asks:job];
            job->_isAhead = reads && [job asksOf:&place]->how > 0 ? texture.copyForSampling : nil;
            [self tracks:job from:next + 1 plain:YES];
            failed = _run(job);
            [self hasRun:job];
            job->_isAhead = nil;
            if (failed != nil) {
                _fault(@[job]);
                goes = NO;
            }
        }
        if (reads) {
            [texture isAheadIn:NULL];
        }
        if (!goes) {
            break;
        }
        BroadcomV3D71Job *const job = _jobs[part];
        if ([self whyNot:job before:parts now:YES aside:&aside] != nil) {
            break; // it begins anew
        }
        [self asks:job];
        if ([job getsReady] != nil) {
            break; // which it is told when its turn comes
        }
        [parts addObject:job];
        _pass = both;
        next = part + 1;
    }
    if (*error != nil) {
        _fault(parts);
        return next;
    }
    NSError *own = [self finishes:parts early:early before:next];
    *error = own ?: failed; // in the order of the passes, not in that in which they were drawn
    return next;
}

- (void)ends
{
    for (NSArray<BroadcomV3D71Job *> *pair in _left) { // (after a failure, of which the program is told already)
        pair[0]->_drawnWith = NO;
        (void)_run(pair[0]);
    }
    for (BroadcomV3D71Texture *texture in _drawn) {
        [texture bufferEnds];
    }
    for (NSString *line in gOn.tells ? self.lines : nil) {
        fprintf(stderr, "together: %s\n", line.UTF8String);
    }
}

@end
