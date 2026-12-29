// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Told.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71Told.h"
#import "BroadcomV3D71Compiler.h"
#import "BroadcomV3D71Device.h"
#import "BroadcomV3D71RenderPass.h"
#import "BroadcomV3D71Texture.h"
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
static BOOL gKeepsJobs;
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

void BroadcomV3D71AsksForPictures(void)
{
    if (!BroadcomV3D71PerfWanted()) {
        return;
    }
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    static struct timespec seen;
    static ino_t seenFile;
    struct stat now;
    const BOOL there = stat(asked(), &now) == 0, forbidden = !there && (errno == EPERM || errno == EACCES);
    if (atomic_load(&gLeft) > 0 && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) > atomic_load(&gUntil)) {
        atomic_store(&gLeft, 0);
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
        int pictures = got > 0 ? 1 : 0, passes = 3;
        sscanf(text, "%d %d %15s", &pictures, &passes, more);
        gPasses = MAX(passes, 1);
        gKeepsJobs = strcmp(more, "jobs") == 0;
        atomic_store(&gUntil, clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + kMostSecondsAsked * NSEC_PER_SEC);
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

/// The lines go out on a thread of their own, slowly: the log throws away what comes too fast
static void say(BroadcomV3D71Device *device, NSArray<NSString *> *lines, int number)
{
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("BroadcomV3D71 pictures", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    });
    dispatch_async(queue, ^{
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
    if (into < gPasses || atomic_fetch_sub(&gLeft, 1) <= 0) {
        return;
    }
    static _Atomic int pictures;
    const int number = atomic_fetch_add(&pictures, 1) + 1;
    BroadcomV3D71ToldTextures *names = [BroadcomV3D71ToldTextures new];
    NSString *screen = [names nameOf:largest];
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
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
    NSString *first = [NSString stringWithFormat:@"BEGIN: %lu jobs, %d passes into %@, the largest surface; %.2f ms from the buffer's making to its commit, %.2f ms for its jobs: GPU %.2f, calls %.2f, before them"
                                                 @" %.2f, after them %.2f. (This telling took %.2f ms more)", (unsigned long)jobs.count, into, screen, (committed - made) / 1e6, (began - committed) / 1e6,
                                                 gpu / 1e3, calls / 1e6, before / 1e6, after / 1e6, (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1e6];
    NSArray<NSString *> *all = [[@[first] arrayByAddingObjectsFromArray:names.lines] arrayByAddingObjectsFromArray:[lines arrayByAddingObjectsFromArray:together]];
    say(device, all, number);
    if (gKeepsJobs) {
        unsigned n = 0;
        for (BroadcomV3D71Job *job in jobs) {
            BroadcomV3D71KeepToldJob(number, n++, job);
        }
    }
}
