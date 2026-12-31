// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Told.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71Told.h"
#import "BroadcomV3D71Compiler.h"
#import "BroadcomV3D71Compute.h"
#import "BroadcomV3D71Device.h"
#import "BroadcomV3D71Pace.h"
#import "BroadcomV3D71RenderPass.h"
#import "BroadcomV3D71Texture.h"
#import "BroadcomV3D71Together.h"
#import <fcntl.h>
#import <IOSurface/IOSurface.h>
#import <stdatomic.h>
#import <sys/stat.h>

@implementation BroadcomV3D71ToldDraw
@end
@implementation BroadcomV3D71ToldJob
@end

enum { kMostPicturesTold = 16, kMostSecondsAsked = 60, kUnaskedPictures = 3, kUnaskedSeconds = 15, kUnaskedTimes = 20 };
static _Atomic int gLeft;               // pictures that are still to be told
static _Atomic uint64_t gUntil;         // and no longer than this: a desktop at rest has no such picture, and noting costs each one a little
static int gPasses = 3;                 // into the largest surface, for a buffer to be a picture
static _Atomic int gMostPasses;         // that a buffer had since the request: whoever asks for more waits in vain, and is to hear why
static _Atomic BOOL gByFile;            // it is one of the file's, and not one that the driver tells by itself
static BOOL gKeepsJobs;
static _Atomic(const char *) gHolds;    // the word behind "holds=", or NULL. (Never freed, as another thread may read it: somebody asks by hand)
static os_unfair_lock gNotLock = OS_UNFAIR_LOCK_INIT;
static NSString *gNot;                  // what the last picture had of it that is not told, since the request. With the lock
static _Thread_local struct BroadcomV3D71ToldCalls *gCalls;

struct BroadcomV3D71ToldCalls *BroadcomV3D71ToldNow(void)
{
    return gCalls;
}

void BroadcomV3D71TellsNow(struct BroadcomV3D71ToldCalls *calls)
{
    gCalls = calls;
}

BOOL BroadcomV3D71TellsPictures(void)
{
    return atomic_load_explicit(&gLeft, memory_order_relaxed) > 0;
}

/// V3DPICTURE=<file>, for tools: another one
static const char *asked(void)
{
    static const char *file;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *named = getenv("V3DPICTURE");
        file = named != NULL ? strdup(named) : "/var/tmp/v3dpicture";
    });
    return file;
}

_Atomic uint32_t BroadcomV3D71Off;

/// "pace <short cut>=0" or "=1". NO: the text is something else
static BOOL turns(const char *text)
{
    static const struct {
        const char *name;
        uint32_t what;
    } all[] = {{"pays", kBroadcomV3D71OffPays}, {"clears", kBroadcomV3D71OffClears}, {"keeps", kBroadcomV3D71OffKeeps}, {"fresh", kBroadcomV3D71OffFresh}};
    if (strcmp(text, "pace halves=0") == 0 || strcmp(text, "pace halves=1") == 0) { // (off by itself: BroadcomV3D71RenderPass.m, inHalves())
        atomic_store(&BroadcomV3D71Halves, text[12] == '1');
        return YES;
    }
    for (size_t i = 0; i < sizeof(all) / sizeof(all[0]); i++) {
        const size_t length = strlen(all[i].name);
        if (strncmp(text, "pace ", 5) != 0 || strncmp(text + 5, all[i].name, length) != 0) {
            continue;
        }
        const char *const how = text + 5 + length;
        if (strcmp(how, "=0") == 0) {
            atomic_fetch_or(&BroadcomV3D71Off, all[i].what);
            return YES;
        }
        if (strcmp(how, "=1") == 0) {
            atomic_fetch_and(&BroadcomV3D71Off, ~all[i].what);
            return YES;
        }
    }
    return NO;
}

void BroadcomV3D71AsksForPictures(BroadcomV3D71Device *device)
{
    if (BroadcomV3D71PerfWay() == 0) {
        return;
    }
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    static struct timespec seen;
    static ino_t seenFile;
    struct stat now;
    const BOOL there = stat(asked(), &now) == 0, forbidden = !there && (errno == EPERM || errno == EACCES);
    if (atomic_load(&gLeft) > 0 && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) > atomic_load(&gUntil)) {
        const int left = atomic_exchange(&gLeft, 0);
        const char *const word = atomic_exchange(&gHolds, NULL);
        if (word == NULL && left > 0 && atomic_exchange(&gByFile, NO)) {
            [device note:[NSString stringWithFormat:@"v3dpicture: %d did not come: in %d s no other picture had %d passes or more into the largest surface, the most were %d (the second number of the request is how many it must have)",
                                                    left, kMostSecondsAsked, gPasses, atomic_load(&gMostPasses)]];
        }
        if (word != NULL) {
            os_unfair_lock_lock(&gNotLock);
            NSString *const not = gNot;
            os_unfair_lock_unlock(&gNotLock);
            [device note:[NSString stringWithFormat:@"v3dpicture holds=%s: in %d s no picture read such a texture, or none with so many passes%@", word, kMostSecondsAsked,
                                                    not != nil ? [@". The last one: " stringByAppendingString:not] : @""]];
        }
    }
    os_unfair_lock_lock(&lock);
    // Whom its sandbox forbids to look for the file nobody can ask: with v3dperf=2 it tells some by itself now and then
    static uint64_t next;
    static int times;
    const uint64_t moment = forbidden && BroadcomV3D71PerfWay() == 2 ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) : 0;
    if (moment != 0 && moment >= next && times < kUnaskedTimes) {
        next = moment + kUnaskedSeconds * NSEC_PER_SEC;
        times++;
        gPasses = 1;
        gKeepsJobs = NO;
        atomic_store(&gUntil, next);
        atomic_store(&gByFile, NO);
        atomic_store(&gLeft, kUnaskedPictures);
    }
    const BOOL fresh = there && (now.st_ino != seenFile || now.st_mtimespec.tv_sec != seen.tv_sec || now.st_mtimespec.tv_nsec != seen.tv_nsec);
    // (one that was there when the program began counts too: for tools, and for a WindowServer that is started again)
    if (there) {
        seen = now.st_mtimespec;
        seenFile = now.st_ino;
    }
    if (fresh) {
        char text[64] = "", more[16] = "";
        // an ordinary file and nothing else: a pipe there would hold up the window server
        const int file = open(asked(), O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
        struct stat kind;
        const ssize_t got = file >= 0 && fstat(file, &kind) == 0 && S_ISREG(kind.st_mode) ? read(file, text, sizeof(text) - 1) : 0;
        text[MAX(got, 0)] = 0;
        if (file >= 0) {
            close(file);
        }
        text[strcspn(text, "\r\n")] = 0;
        // "sooner=<n>": for how many per cent the processor's time counts from now on where it is asked who is to copy (BroadcomV3D71Sooner.h). No picture is told for that, and what was asked before goes on
        if (strncmp(text, "sooner=", 7) == 0) {
            BroadcomV3D71SoonerWeighs(atoi(text + 7));
            [device note:[NSString stringWithFormat:@"v3dpicture %s", text]];
            os_unfair_lock_unlock(&lock);
            return;
        }
        // "pace parts=<n>": for how many microseconds a kernel of the program that reads this has the GPU at a time from now on (BroadcomV3D71Compute.h). No picture is told for that either
        if (strncmp(text, "pace parts=", 11) == 0 && text[11] >= '0' && text[11] <= '9') {
            BroadcomV3D71PartsTake(atoi(text + 11));
            [device note:[NSString stringWithFormat:@"v3dpicture %s", text]];
            os_unfair_lock_unlock(&lock);
            return;
        }
        const BOOL pace = strncmp(text, "pace", 4) == 0;
        // "pace hidden=0" and "pace hidden=1": the same with every draw, and with hidden ones left out, from the next passes on
        const BOOL hidden = strcmp(text, "pace hidden=1") == 0, all = strcmp(text, "pace hidden=0") == 0;
        if (hidden || all) {
            BroadcomV3D71PaceStops();
            atomic_store_explicit(&BroadcomV3D71HidesNothing, all, memory_order_relaxed);
        }
        const BOOL turned = turns(text);
        if (turned) {
            BroadcomV3D71PaceStops();
        }
        if (strcmp(text, "pace") != 0 && !hidden && !all && !turned) {
            BroadcomV3D71PaceStops();
        } else if (!BroadcomV3D71PaceStarts(device)) {
            seenFile = 0; // asked again after the next command buffer
        }
        int pictures = got > 0 && !pace ? 1 : 0, passes = 3;
        int behind = 0;
        sscanf(text, "%d %d %n%15s", &pictures, &passes, &behind, more);
        gPasses = MAX(passes, 1);
        gKeepsJobs = strcmp(more, "jobs") == 0;
        const char *const holds = behind != 0 && got > 0 && !pace ? strstr(text + behind, "holds=") : NULL;
        // (what is in a texture nobody but root may have written out; or whoever starts the program himself)
        const BOOL may = holds != NULL && (kind.st_uid == 0 || getenv("V3DPICTURE") != NULL);
        atomic_store(&gHolds, may ? strndup(holds + 6, strcspn(holds + 6, " ")) : NULL);
        os_unfair_lock_lock(&gNotLock);
        gNot = nil;
        os_unfair_lock_unlock(&gNotLock);
        if (holds != NULL && !may) {
            [device note:@"v3dpicture holds=: only for a file that root has made"];
        }
        atomic_store(&gUntil, clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + kMostSecondsAsked * NSEC_PER_SEC);
        atomic_store(&gMostPasses, 0);
        atomic_store(&gByFile, YES);
        atomic_store(&gLeft, MIN(MAX(pictures, 0), kMostPicturesTold));
    }
    os_unfair_lock_unlock(&lock);
}

uint32_t BroadcomV3D71Lookups(const uint64_t *code, uint32_t instructions)
{
    uint32_t found = 0;
    for (uint32_t i = 0; i < instructions; i++) {
        if ((code[i] >> 58 & 63) == 0) {
            continue; // a branch
        }
        // each lookup ends with a write into one of the S registers: 33, and 41 to 46 (Mesa's qpu_instr.h: V3D_QPU_WADDR_TMUS, TMUSF ... TMUHSLOD), and 40
        const uint32_t to[2] = {(uint32_t)(code[i] >> 32) & 63, (uint32_t)(code[i] >> 38) & 63}, magic = (uint32_t)(code[i] >> 44) & 3;
        for (int k = 0; k < 2; k++) {
            found += (magic >> k & 1) != 0 && (to[k] == 33 || (to[k] >= 40 && to[k] <= 46));
        }
    }
    return found;
}

@implementation BroadcomV3D71ToldTextures {
    NSMutableDictionary<NSString *, NSString *> *_names;
    NSMutableDictionary<NSString *, id> *_roots;   // the first texture of each name
    NSMutableSet<NSString *> *_others;             // what was said of others of the same name
    NSMutableArray<NSString *> *_lines;
}

- (NSString *)nameOf:(id<MTLTexture>)texture
{
    if (texture == nil) {
        return @"-";
    }
    BroadcomV3D71Texture *own = [(id)texture isKindOfClass:[BroadcomV3D71Texture class]] ? (BroadcomV3D71Texture *)texture : nil;
    BroadcomV3D71Texture *root = own;
    while ([(BroadcomV3D71Texture *)root.parentTexture isKindOfClass:[BroadcomV3D71Texture class]]) {
        root = (BroadcomV3D71Texture *)root.parentTexture;
    }
    const IOSurfaceRef surface = root.iosurface;
    NSString *key = surface != NULL ? [NSString stringWithFormat:@"s%u.%lu", IOSurfaceGetID(surface), (unsigned long)root.iosurfacePlane] : root.memoryless || own == nil
        ? [NSString stringWithFormat:@"p%p", (__bridge void *)(own != nil ? root : (id)texture)] : [NSString stringWithFormat:@"m%p.%lu", (__bridge void *)root.memory, (unsigned long)root.memoryOffset];
    NSString *name = _names[key];
    if (name != nil) {
        // Another texture over the same memory has a copy for sampling of its own, made of the rows; a view has the same copy. For a pass that waits both matter
        id const said = _roots[name];
        NSString *other = said != nil && root != said ? [NSString stringWithFormat:@"%@ ALSO as another texture over the same memory, with a copy of its own", name]
            : own != root ? [NSString stringWithFormat:@"%@ ALSO by a view of format %lu", name, (unsigned long)texture.pixelFormat] : nil;
        if (other != nil && ![_others containsObject:other]) {
            _others = _others ?: [NSMutableSet set];
            [_others addObject:other];
            [_lines addObject:other];
        }
        return name;
    }
    _names = _names ?: [NSMutableDictionary dictionary];
    _lines = _lines ?: [NSMutableArray array];
    name = [NSString stringWithFormat:@"T%lu", (unsigned long)_names.count];
    _names[key] = name;
    _roots = _roots ?: [NSMutableDictionary dictionary];
    _roots[name] = root;
    id title = surface != NULL ? CFBridgingRelease(IOSurfaceCopyValue(surface, CFSTR("IOSurfaceName"))) : nil;
    id<MTLTexture> of = root ?: texture;
    [_lines addObject:[NSString stringWithFormat:@"%@ = %lu x %lu, format %lu, %lu level%s, %lu slices%@%@%@%@", name, (unsigned long)of.width, (unsigned long)of.height, (unsigned long)of.pixelFormat,
                                                 (unsigned long)of.mipmapLevelCount, of.mipmapLevelCount == 1 ? "" : "s", (unsigned long)of.arrayLength,
                                                 surface != NULL ? [NSString stringWithFormat:@", surface %u \"%@\"", IOSurfaceGetID(surface), title ?: @""] : @"",
                                                 root.memoryless ? @", no memory of its own" : @"", root.heap != nil ? [NSString stringWithFormat:@", in a heap at %lu", (unsigned long)root.heapOffset] : @"",
                                                 own != nil && !root.memoryless && root.sampledMemory != nil && !root.sampledInPlace ? @", has a copy for sampling" : @""]];
    return name;
}

- (NSArray<NSString *> *)lines
{
    return _lines ?: @[];
}

@end

static const char kTells = 0;

BOOL BroadcomV3D71OnTellsQueue(void)
{
    return dispatch_get_specific(&kTells) != NULL;
}

dispatch_queue_t BroadcomV3D71TellsOn(void)
{
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("BroadcomV3D71 pictures", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
        dispatch_queue_set_specific(queue, &kTells, (void *)&kTells, NULL);
    });
    return queue;
}

/// `more`: lines that take long to be made, which come behind the others
static void say(BroadcomV3D71Device *device, NSArray<NSString *> *first, int number, NSArray<NSString *> * (^more)(void))
{
    dispatch_async(BroadcomV3D71TellsOn(), ^{
        BroadcomV3D71TakeOldToldAway();
        NSArray<NSString *> *const lines = more != nil ? [first arrayByAddingObjectsFromArray:more()] : first;
        NSUInteger n = 0;
        for (NSString *line in lines) {
            // (a line of the log is cut off after 1024 bytes. The numbers say whether one is missing)
            NSString *rest = line;
            do {
                const NSUInteger most = MIN(rest.length, (NSUInteger)880);
                [device note:[NSString stringWithFormat:@"v3dpicture %d.%03lu %@", number, (unsigned long)n++, [rest substringToIndex:most]]];
                rest = most < rest.length ? [@"  ..." stringByAppendingString:[rest substringFromIndex:most]] : nil;
                usleep(2000);
            } while (rest != nil);
        }
        [device note:[NSString stringWithFormat:@"v3dpicture %d.%03lu END", number, (unsigned long)n]];
    });
}

#pragma mark What a texture holds

/// The bytes of each of a pixel's numbers, if these are floats; or 0
static uint32_t floatBytes(MTLPixelFormat format)
{
    switch (format) {
    case MTLPixelFormatR16Float: case MTLPixelFormatRG16Float: case MTLPixelFormatRGBA16Float: return 2;
    case MTLPixelFormatR32Float: case MTLPixelFormatRG32Float: case MTLPixelFormatRGBA32Float: return 4;
    default: return 0;
    }
}

/// A texture's pixels when its picture was told
@interface BroadcomV3D71Held : NSObject {
@public
    NSString *name, *state;
    NSData *pixels;
    uint32_t width, height, bytes, number; // bytes of a pixel, and of each of its numbers
    MTLPixelFormat format;
    double milliseconds;
}
@end
@implementation BroadcomV3D71Held
@end

/// Whether a job of this picture draws into a texture, or may write it in another way
static BOOL isDrawnBy(NSArray<BroadcomV3D71Job *> *jobs, BroadcomV3D71Texture *texture)
{
    const struct BroadcomV3D71Place place = BroadcomV3D71PlaceOf(texture);
    for (BroadcomV3D71Job *job in jobs) {
        for (id one in job.attachments != nil ? job.targets : job.resources) {
            const struct BroadcomV3D71Place other = [one isKindOfClass:[BroadcomV3D71Texture class]] ? BroadcomV3D71PlaceOf(one) : (struct BroadcomV3D71Place){.first = 1};
            if (other.texture != nil && BroadcomV3D71PlacesMeet(&other, &place)) {
                return YES;
            }
        }
    }
    return NO;
}

/// The textures of floats that a picture's draws read by a function with `word` in its name, or that are as large as it says, each once. `lines` gets what is not told, and why
static NSArray<BroadcomV3D71Held *> *heldBy(NSArray<BroadcomV3D71Job *> *jobs, const char *word, BroadcomV3D71ToldTextures *names, NSMutableArray<NSString *> *lines)
{
    enum { kMostHeld = 4 };
    uint32_t wide = 0, high = 0;
    char rest;
    const BOOL bySize = sscanf(word, "%ux%u%c", &wide, &high, &rest) == 2;
    NSMutableArray<BroadcomV3D71Held *> *const all = [NSMutableArray array];
    NSMutableSet<NSString *> *const seen = [NSMutableSet set];
    for (BroadcomV3D71Job *job in jobs) {
        for (BroadcomV3D71ToldDraw *draw in job.told != nil ? job.told->draws : nil) {
            for (id<MTLTexture> one in draw->textures) {
                BroadcomV3D71Texture *const texture = [(id)one isKindOfClass:[BroadcomV3D71Texture class]] ? (BroadcomV3D71Texture *)one : nil;
                if (texture == nil || floatBytes(texture.pixelFormat) == 0 || (bySize ? texture.width != wide || texture.height != high : ![draw->fragment containsString:@(word)])) {
                    continue;
                }
                NSString *const name = [names nameOf:texture];
                if ([seen containsObject:name]) {
                    continue;
                }
                [seen addObject:name];
                NSString *const not = texture.iosurface != NULL ? @"it is a surface" : isDrawnBy(jobs, texture) ? @"a pass of this picture draws into it" : all.count >= kMostHeld ? @"there are too many" : nil;
                if (not != nil) {
                    [lines addObject:[NSString stringWithFormat:@"%@ holds: not told, as %@", name, not]];
                    continue;
                }
                const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
                BroadcomV3D71Held *const held = [BroadcomV3D71Held new];
                NSString *state = nil;
                held->pixels = [texture sampledPixels:&state];
                held->milliseconds = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1e6;
                held->name = name;
                held->state = state;
                held->width = (uint32_t)texture.width;
                held->height = (uint32_t)texture.height;
                held->format = texture.pixelFormat;
                held->number = floatBytes(texture.pixelFormat);
                held->bytes = (uint32_t)(held->pixels.length / ((NSUInteger)held->width * held->height));
                if (held->pixels == nil) {
                    [lines addObject:[NSString stringWithFormat:@"%@ holds: not told: of its copy for sampling: %@", name, state]];
                    continue;
                }
                [all addObject:held];
            }
        }
    }
    return all;
}

static inline BOOL alike(const uint8_t *a, const uint8_t *b, uint32_t bytes)
{
    uint64_t x[2] = {0, 0}, y[2] = {0, 0};
    switch (bytes) {
    case 2: memcpy(x, a, 2), memcpy(y, b, 2); break;
    case 4: memcpy(x, a, 4), memcpy(y, b, 4); break;
    case 8: memcpy(x, a, 8), memcpy(y, b, 8); break;
    default: memcpy(x, a, 16), memcpy(y, b, 16); break;
    }
    return x[0] == y[0] && x[1] == y[1];
}

/// How many of `count` columns or rows are as the one before them, and the runs of these, from the first to the last: "3397 of 3775: 190-1887, 1888-3587"
static NSString *runsText(const uint8_t *same, uint32_t count)
{
    enum { kLeast = 8, kMost = 12 };
    uint32_t all = 0, runs = 0;
    NSMutableString *const text = [NSMutableString string];
    for (uint32_t first = 0, end; first < count; first = end) {
        for (end = first + 1; end < count && same[end]; end++) {
        }
        all += end - first - 1;
        if (end - first >= kLeast && ++runs <= kMost) {
            [text appendFormat:@"%s%u-%u", runs == 1 ? ": " : ", ", first, end - 1];
        }
    }
    return [NSString stringWithFormat:@"%u of %u%@%@", all, count - 1, text, runs > kMost ? [NSString stringWithFormat:@", and %u more", runs - kMost] : @""];
}

/// The longest stretch of like pixels between two columns, in the first of these where several are as long
static void longest(const uint8_t *row, uint32_t bytes, uint32_t from, uint32_t end, uint32_t stretch[2])
{
    stretch[0] = stretch[1] = from;
    for (uint32_t first = from, next; first < end; first = next) {
        for (next = first + 1; next < end && alike(row + (size_t)next * bytes, row + (size_t)(next - 1) * bytes, bytes); next++) {
        }
        if (next - 1 - first > stretch[1] - stretch[0]) {
            stretch[0] = first, stretch[1] = next - 1;
        }
    }
}

/// The lines of one texture; and its file
static NSArray<NSString *> *holdsText(const BroadcomV3D71Held *held, int picture)
{
    const uint32_t width = held->width, height = held->height, bytes = held->bytes, number = held->number, numbers = bytes / number;
    const size_t line = (size_t)width * bytes;
    const uint8_t *const bits = held->pixels.bytes;
    NSMutableData *const without = [held->pixels mutableCopy]; // with no nought that has a sign
    uint8_t *const values = without.mutableBytes;
    for (size_t i = 0; number == 2 && i < without.length / 2; i++) {
        uint16_t *const v = (uint16_t *)(void *)values + i;
        *v = *v == 0x8000 ? 0 : *v;
    }
    for (size_t i = 0; number == 4 && i < without.length / 4; i++) {
        uint32_t *const v = (uint32_t *)(void *)values + i;
        *v = *v == 0x80000000 ? 0 : *v;
    }
    NSMutableArray<NSString *> *const lines = [NSMutableArray array];
    NSString *why = nil, *const file = BroadcomV3D71KeepToldBytes([NSString stringWithFormat:@"holds-%d-%d-%@-%ux%u-%lu.raw", getpid(), picture, held->name, width, height, (unsigned long)held->format], held->pixels, &why);
    [lines addObject:[NSString stringWithFormat:@"%@ holds: %u x %u, format %lu, %u bytes a pixel, as lookups find it, out of its copy for sampling, %@; taken in %.1f ms; %@", held->name, width, height,
                                                (unsigned long)held->format, bytes, held->state, held->milliseconds, file != nil ? [@"ALL ITS PIXELS, row after row: " stringByAppendingString:file] : [@"NO FILE of it: " stringByAppendingString:why]]];
    for (int across = 1; across >= 0; across--) {
        const uint32_t count = across ? width : height;
        NSMutableData *const same = [NSMutableData dataWithLength:2 * (size_t)count];
        uint8_t *const as[2] = {same.mutableBytes, (uint8_t *)same.mutableBytes + count};
        memset(same.mutableBytes, 1, same.length);
        for (int k = 0; k < 2; k++) {
            const uint8_t *const from = k == 0 ? bits : values;
            for (uint32_t y = 0; across && y < height; y++) {
                for (uint32_t x = 1; x < width; x++) {
                    as[k][x] &= alike(from + y * line + (size_t)x * bytes, from + y * line + (size_t)(x - 1) * bytes, bytes);
                }
            }
            for (uint32_t y = 1; !across && y < height; y++) {
                as[k][y] = memcmp(from + y * line, from + (y - 1) * line, line) == 0;
            }
        }
        [lines addObject:[NSString stringWithFormat:@"%@ holds: %s that are as the one before them in every %s: bit for bit %@; but for the sign of a nought %@", held->name, across ? "columns" : "rows", across ? "row" : "column",
                                                    runsText(as[0], count), runsText(as[1], count)]];
    }
    // Rows that say the same are told once
    NSMutableString *text = [NSMutableString string];
    NSString *last = nil;
    uint32_t first = 0, told = 0;
    enum { kMostTold = 1500 }; // of these texts, some 60 KB
    for (uint32_t y = 0; y <= height; y++) {
        NSMutableString *now = nil;
        if (y < height) {
            uint32_t stretch[2], exact[2];
            longest(values + y * line, bytes, 0, width, stretch);
            longest(bits + y * line, bytes, stretch[0], stretch[1] + 1, exact);
            now = [NSMutableString stringWithFormat:@"%u-%u", stretch[0], stretch[1]];
            for (uint32_t k = 0; k < numbers; k++) {
                uint32_t value = 0;
                memcpy(&value, bits + y * line + (size_t)stretch[0] * bytes + k * number, number);
                BOOL turns = NO;
                for (uint32_t x = stretch[0] + 1; x <= stretch[1] && !turns; x++) {
                    turns = memcmp(&value, bits + y * line + (size_t)x * bytes + k * number, number) != 0;
                }
                [now appendFormat:@"%s%0*x%s", k == 0 ? " " : ",", (int)number * 2, value, turns ? "s" : ""];
            }
            if (exact[0] != stretch[0] || exact[1] != stretch[1]) {
                [now appendFormat:@" (bits %u-%u)", exact[0], exact[1]];
            }
        }
        if (last != nil && ![last isEqualToString:now ?: @""]) {
            if (told++ < kMostTold) {
                [text appendFormat:@"%s%u%@: %@", text.length == 0 ? "" : "; ", first, first == y - 1 ? @"" : [NSString stringWithFormat:@"-%u", y - 1], last];
            }
            first = y;
        }
        last = now;
        if (text.length > 700 || (y == height && text.length != 0)) {
            [lines addObject:[NSString stringWithFormat:@"%@ holds, in each row the longest stretch of like pixels (s: the sign of a nought turns in it; bits: the longest in which it does not): %@", held->name, text]];
            text = [NSMutableString string];
        }
    }
    if (told > kMostTold) {
        [lines addObject:[NSString stringWithFormat:@"%@ holds: %u texts more of rows are not told", held->name, told - kMostTold]];
    }
    return lines;
}

#pragma mark -

void BroadcomV3D71TellPicture(BroadcomV3D71Device *device, NSArray<BroadcomV3D71Job *> *jobs, NSArray<NSString *> *together, uint64_t made, uint64_t committed)
{
    // The largest surface that the buffer draws into, and how many passes go there
    id<MTLTexture> largest = nil;
    for (BroadcomV3D71Job *job in jobs) {
        id<MTLTexture> into = job.told != nil && job.told->draws != nil ? job.attachments.colorAttachments[0].texture : nil;
        if (into.iosurface != NULL && into.width * into.height > largest.width * largest.height) {
            largest = into;
        }
    }
    int into = 0;
    for (BroadcomV3D71Job *job in jobs) {
        into += largest != nil && job.told != nil && job.told->draws != nil && job.attachments.colorAttachments[0].texture.iosurface == largest.iosurface;
    }
    int most = atomic_load(&gMostPasses);
    while (into > most && !atomic_compare_exchange_weak(&gMostPasses, &most, into)) {
    }
    if (into < gPasses) {
        return;
    }
    BroadcomV3D71ToldTextures *names = [BroadcomV3D71ToldTextures new];
    NSString *screen = [names nameOf:largest];
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    // Who asks what a texture holds waits for a picture that reads it
    const char *const word = atomic_load(&gHolds);
    NSMutableArray<NSString *> *const holds = [NSMutableArray array];
    NSArray<BroadcomV3D71Held *> *const held = word != NULL && atomic_load(&gLeft) > 0 ? heldBy(jobs, word, names, holds) : nil;
    if (word != NULL && held.count == 0) {
        if (holds.count != 0) {
            os_unfair_lock_lock(&gNotLock);
            gNot = [holds componentsJoinedByString:@"; "];
            os_unfair_lock_unlock(&gNotLock);
        }
        return;
    }
    if (atomic_fetch_sub(&gLeft, 1) <= 0) {
        return;
    }
    if (word != NULL) {
        atomic_store(&gHolds, NULL);
    }
    static _Atomic int pictures;
    const int number = atomic_fetch_add(&pictures, 1) + 1;
    unsigned k = 0;
    uint64_t gpu = 0, calls = 0, before = 0, after = 0;
    for (BroadcomV3D71Job *job in jobs) {
        [job tellsInto:lines names:names number:k++ since:committed encodedSince:made];
        const BroadcomV3D71ToldJob *told = job.told;
        if (told != nil) {
            gpu += (uint64_t)told->calls.sorting + told->calls.drawing;
            calls += told->calls.nanoseconds;
            before += told->calls.calls != 0 ? told->calls.firstBegan - told->began : told->ended - told->began;
            after += told->calls.calls != 0 ? told->ended - told->calls.lastEnded : 0;
        }
    }
    if (gKeepsJobs) {
        NSString *folder = nil, *why = nil;
        unsigned n = 0, files = 0;
        uint64_t bytes = 0;
        for (BroadcomV3D71Job *job in jobs) {
            const NSUInteger wrote = BroadcomV3D71KeepToldJob(number, n, job, &folder, &why);
            files += wrote != 0;
            bytes += wrote;
            if (why != nil) {
                break; // it would say the same of the others
            }
            n++;
        }
        [lines addObject:why != nil ? [NSString stringWithFormat:@"JOBS: %u files written, and NONE from P%02u on: %@", files, n, why]
                                    : [NSString stringWithFormat:@"JOBS: %u files with %.1f MB in %@: the lists, programs and numbers of each, and the program's buffers of up to 1 MB; no pixels of a picture", files,
                                                                 bytes / 1e6, folder ?: @"no folder"]];
    }
    NSString *first = [NSString stringWithFormat:@"BEGIN: %lu jobs, %d passes into %@, the largest surface; %.2f ms from the buffer's making to its commit, %.2f ms for its jobs: GPU %.2f, calls %.2f, before them"
                                                 @" %.2f, after them %.2f. (This telling took %.2f ms more)", (unsigned long)jobs.count, into, screen, (committed - made) / 1e6, (began - committed) / 1e6,
                                                 gpu / 1e3, calls / 1e6, before / 1e6, after / 1e6, (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1e6];
    NSArray<NSString *> *all = [[@[first] arrayByAddingObjectsFromArray:names.lines] arrayByAddingObjectsFromArray:[lines arrayByAddingObjectsFromArray:together]];
    say(device, all, number, word == NULL ? nil : ^{
        NSMutableArray<NSString *> *const more = [holds mutableCopy];
        for (BroadcomV3D71Held *one in held) {
            [more addObjectsFromArray:holdsText(one, number)];
        }
        return more;
    });
}
