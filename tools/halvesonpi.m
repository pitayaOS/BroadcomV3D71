// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  halvesonpi.m
//
//  halvesonpi: on a Pi's macOS, beside the desktop, with the driver that is installed: what does it bring that the V3D stores one half of its memory for tiles while it draws into the other (V3DHALVES,
//  BroadcomV3D71RenderPass.m)? Without it each tile waits until the one before is stored. It is switched on and off in here alone: the desktop draws as it did.
//
//  First the BITS: pictures of many sizes and kinds with it and without have to be the same. Then the TIME of a pass over 3840 x 2160, with little, some and much to calculate for a pixel, into 8 bits a channel and
//  into halves, without a load and with one; each in both ways, by turns; alone, and beside one and three threads that copy memory, as a film's decoder keeps it busy.
//
//  EXPECTED, written before it ran: alone hardly anything, 0 to 10 % less. Beside three copying threads, without a load, with some or much to calculate: 10 to 35 % less, as drawing and storing go on side by side.
//  With a load nothing, or a little more, as a load waits for the store before it. DROPPED if beside three threads the passes with some and much gain less than 5 %, or if anything without a load loses more than 3 %.
//
//  The line RIGHT or WRONG is about the bits, and that passes were halved where that was wanted, and that no job of the V3D's failed meanwhile. Behind it stands the table. `few`: smaller, for the V3D in software.
//
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <mach-o/getsect.h>
#import <mach-o/ldsyms.h>
#import <pthread.h>
#import <stdatomic.h>
#include "pipeline.h"
#import "fillformats.h"

typedef void (*Turn)(int);
static id<MTLDevice> gDevice;
static id<MTLLibrary> gLibrary;
static id<MTLCommandQueue> gQueue;
static id<MTLSamplerState> gSampler;
static Turn gTurn;
static uint32_t gRandom;
static uint32_t any(uint32_t under)
{
    gRandom += 0x9e3779b9;
    uint32_t x = gRandom;
    x = (x ^ x >> 16) * 0x7feb352d;
    x = (x ^ x >> 15) * 0x846ca68b;
    return (x ^ x >> 16) % under;
}

static const char *const kWork[] = {"little", "some", "much"};
static const struct { MTLPixelFormat format; uint32_t bytes; const char *name; } kInto[] = {{MTLPixelFormatBGRA8Unorm, 4, "8 bits"}, {MTLPixelFormatRGBA16Float, 8, "halves"}};

static id<MTLRenderPipelineState> stateOf(int work, int into, BOOL blends)
{
    static id<MTLRenderPipelineState> all[3][2][2];
    if (all[work][into][blends] == nil) {
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [gLibrary newFunctionWithName:@"corners"];
        d.fragmentFunction = [gLibrary newFunctionWithName:@(kWork[work])];
        d.colorAttachments[0].pixelFormat = kInto[into].format;
        d.colorAttachments[0].blendingEnabled = blends;
        d.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
        d.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        all[work][into][blends] = [gDevice newRenderPipelineStateWithDescriptor:d error:NULL];
    }
    return all[work][into][blends];
}

/// The instructions of a pipeline's fragment program, as this driver has them. 0: not known
static uint32_t instructionsOf(id<MTLRenderPipelineState> state)
{
    if (![(id)state respondsToSelector:NSSelectorFromString(@"drawing")]) {
        return 0;
    }
    const struct v3dc_pipeline *const *const drawing = ((const void *(*)(id, SEL))[(id)state methodForSelector:NSSelectorFromString(@"drawing")])((id)state, NSSelectorFromString(@"drawing")); // (its first field)
    return drawing != NULL && *drawing != NULL ? (*drawing)->fragment.instructions - (*drawing)->fragment.table_words : 0;
}

static id<MTLTexture> texture(MTLPixelFormat format, NSUInteger wide, NSUInteger high)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:wide height:high mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    return [gDevice newTextureWithDescriptor:d];
}

/// A pass: a rectangle over all of it, or with `more` also some triangles anywhere; `small`: one small triangle and nothing else. `between`: what is done when it is encoded and not committed yet, or nil. How long the
/// GPU was at it, in ms; below 0: it failed
static double draws(id<MTLTexture> into, id<MTLTexture> from, int work, int kind, MTLLoadAction load, BOOL blends, uint32_t more, BOOL small, void (^between)(void))
{
    static const float corners[4][4] = {{-1, 1, 0, 0}, {-1, -1, 0, 1}, {1, 1, 1, 0}, {1, -1, 1, 1}}, by[4][4] = {{0.7f, 0.6f, 0.8f, 0.3f}, {0.5f, 0.9f, 0.4f, 0.2f}, {0.8f, 0.7f, 0.6f, 0.25f}, {0.6f, 0.5f, 0.9f, 0.35f}};
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = into;
    p.colorAttachments[0].loadAction = load;
    p.colorAttachments[0].clearColor = MTLClearColorMake(0.25, 0.5, 0.125, 1);
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:p];
    [e setRenderPipelineState:stateOf(work, kind, blends)];
    [e setFragmentSamplerState:gSampler atIndex:0];
    [e setFragmentTexture:from atIndex:0];
    [e setFragmentBytes:by length:sizeof(by) atIndex:0];
    if (!small && (more & 1) == 0) {
        [e setVertexBytes:corners length:sizeof(corners) atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    }
    const float where[2] = {(float)any(1600) / 1000 - 0.9f, (float)any(1600) / 1000 - 0.9f};
    for (uint32_t i = 0; i < (small ? 1 : more); i++) {
        float some[3][4];
        for (int k = 0; k < 12; k++) {
            some[k / 4][k % 4] = k % 4 >= 2 ? (float)any(1000) / 1000 : small ? where[k % 4] + (float)any(200) / 1000 : (float)any(2400) / 1000 - 1.2f;
        }
        [e setVertexBytes:some length:sizeof(some) atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    }
    [e endEncoding];
    if (between != nil) {
        between();
    }
    [buffer commit];
    [buffer waitUntilCompleted];
    if (buffer.error != nil) {
        printf("WRONG: a pass failed: %s\n", buffer.error.localizedDescription.UTF8String);
        return -1;
    }
    return (buffer.GPUEndTime - buffer.GPUStartTime) * 1e3;
}

static id<MTLTexture> noiseOf(NSUInteger wide, NSUInteger high, uint32_t seed)
{
    id<MTLTexture> t = texture(MTLPixelFormatBGRA8Unorm, wide, high);
    NSMutableData *const bytes = [NSMutableData dataWithLength:wide * high * 4];
    gRandom = seed;
    for (NSUInteger i = 0; i < wide * high; i++) {
        ((uint32_t *)bytes.mutableBytes)[i] = any(UINT32_MAX);
    }
    [t replaceRegion:MTLRegionMake2D(0, 0, wide, high) mipmapLevel:0 withBytes:bytes.bytes bytesPerRow:wide * 4];
    return t;
}

static NSData *pixelsOf(id<MTLTexture> t, uint32_t bytes)
{
    NSMutableData *const all = [NSMutableData dataWithLength:t.width * t.height * bytes];
    [t getBytes:all.mutableBytes bytesPerRow:t.width * bytes fromRegion:MTLRegionMake2D(0, 0, t.width, t.height) mipmapLevel:0];
    return all;
}

/// Pixels of any colour, written by the processor
static void fills(id<MTLTexture> into, int kind, uint32_t seed)
{
    const NSUInteger row = into.width * kInto[kind].bytes;
    NSMutableData *const all = [NSMutableData dataWithLength:row * into.height];
    gRandom = seed;
    for (NSUInteger i = 0; i < all.length / 4; i++) {
        const uint32_t some = any(UINT32_MAX);
        const __fp16 two[2] = {(__fp16)((float)(some & 0xffff) / 65535), (__fp16)((float)(some >> 16) / 65535)};
        memcpy((uint32_t *)all.mutableBytes + i, kind == 0 ? (const void *)&some : two, 4);
    }
    [into replaceRegion:MTLRegionMake2D(0, 0, into.width, into.height) mipmapLevel:0 withBytes:all.bytes bytesPerRow:row];
}

/// Pictures with it and without. How many are others
static unsigned bits(BOOL few, uint64_t *halved)
{
    static const uint16_t sizes[][2] = {{64, 64}, {65, 33}, {333, 211}, {1280, 720}, {1919, 1079}, {3840, 2160}, {3837, 2157}, {130, 2160}, {3840, 40}, {200, 390}};
    const Tells tell = driverTells("BroadcomV3D71HalvesCounts");
    unsigned wrong = 0, pictures = 0;
    uint64_t before[2] = {0}, after[2] = {0};
    id<MTLTexture> from = noiseOf(640, 480, 3);
    tell(before);
    for (size_t s = 0; s < sizeof(sizes) / sizeof(sizes[0]); s++) {
        // (in the last one many a small triangle more, somewhere in a tall picture: of its copy for sampling only the tiles that were drawn are old then, and which these are goes by their size)
        const int usual = few ? 9 : 18, all = usual + (s + 1 == sizeof(sizes) / sizeof(sizes[0]) ? 24 : 0);
        for (int n = 0; n < all && !(few && (uint32_t)sizes[s][0] * sizes[s][1] > 80000); n++) @autoreleasepool {
            const BOOL more = n >= usual;
            const int work = more ? 0 : n % 3, kind = more ? 0 : n / 3 % 2, load = more || n % 3 == 2 ? 3 : n % 4; // (cleared; whatever is there, covered; loaded and covered; loaded and blended)
            NSData *is[2], *seen[2];
            for (int how = 0; how < 2; how++) {
                id<MTLTexture> into = texture(kInto[kind].format, sizes[s][0], sizes[s][1]), looks = texture(kInto[kind].format, sizes[s][0], sizes[s][1]);
                gTurn(0);
                fills(into, kind, (uint32_t)(s * 1000 + (unsigned)n)); // (what a load finds there. By the processor: a pass that clears gives the picture its copy for sampling at once)
                // Its copy for sampling: it has none; it has one, and the next pass stores into that too; or it gets one when that pass is encoded already, and then the driver notes which tiles of it are old
                const int copy = more ? 2 : n % 3;
                void (^const samples)(void) = ^{
                    gTurn(0);
                    draws(looks, into, 0, kind, MTLLoadActionClear, NO, 0, NO, nil);
                    gTurn(how == 0 ? 0 : 2);
                };
                if (copy == 1) {
                    samples();
                }
                gTurn(how == 0 ? 0 : 2);
                gRandom = (uint32_t)(s * 100 + (unsigned)n);
                wrong += draws(into, from, work, kind, load == 0 ? MTLLoadActionClear : load == 1 ? MTLLoadActionDontCare : MTLLoadActionLoad, load == 3, load == 1 ? 6 : 1 + any(12), copy == 2,
                               copy == 2 ? samples : nil) < 0;
                gTurn(0);
                draws(looks, into, 0, kind, MTLLoadActionClear, NO, 0, NO, nil);
                is[how] = pixelsOf(into, kInto[kind].bytes);
                seen[how] = pixelsOf(looks, kInto[kind].bytes);
            }
            pictures++;
            if ([is[0] isEqualToData:is[1]] && ![seen[0] isEqualToData:seen[1]] && wrong++ < 6) {
                printf("WRONG: %u x %u, %s, %s, way %d: the picture is the same, but whoever samples it then sees another\n", sizes[s][0], sizes[s][1], kWork[work], kInto[kind].name, load);
            }
            if (![is[0] isEqualToData:is[1]] && wrong++ < 6) {
                const uint8_t *const a = is[0].bytes, *const b = is[1].bytes;
                NSUInteger others = 0, first = 0;
                for (NSUInteger i = 0; i < is[0].length; i++) {
                    first = a[i] != b[i] && others++ == 0 ? i : first;
                }
                first /= kInto[kind].bytes;
                printf("WRONG: %u x %u, %s, %s, way %d: %lu bytes are others, the first in pixel (%lu, %lu)\n", sizes[s][0], sizes[s][1], kWork[work], kInto[kind].name, load, (unsigned long)others,
                       (unsigned long)(first % sizes[s][0]), (unsigned long)(first / sizes[s][0]));
            }
        }
    }
    tell(after);
    *halved = after[0] - before[0];
    printf("bits: %u pictures of many sizes with tiles in halves and without: %u are others; %llu passes were halved\n", pictures, wrong, *halved);
    return wrong;
}

static _Atomic int gCopying;
static void *copies(void *unused)
{
    enum { kBytes = 64 << 20 };
    char *const a = malloc(kBytes), *const b = malloc(kBytes);
    memset(a, 1, kBytes);
    while (atomic_load(&gCopying) != 0) {
        memcpy(b, a, kBytes);
        a[0]++;
    }
    free(a);
    free(b);
    return NULL;
}

static int less(const void *a, const void *b) { return *(const double *)a < *(const double *)b ? -1 : *(const double *)a > *(const double *)b; }

static int64_t failedJobs(void)
{
    const io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("BroadcomV3D71Accelerator"));
    CFMutableDictionaryRef properties = NULL;
    const kern_return_t result = service != IO_OBJECT_NULL ? IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) : KERN_FAILURE;
    NSDictionary *const all = result == KERN_SUCCESS ? CFBridgingRelease(properties) : nil;
    if (service != IO_OBJECT_NULL) {
        IOObjectRelease(service);
    }
    NSNumber *const found = all[@"PerformanceStatistics"][@"V3DFailedJobs"];
    return found != nil ? found.longLongValue : -1;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        const BOOL few = argc == 2 && strcmp(argv[1], "few") == 0;
        if (argc > 2 || (argc == 2 && !few)) {
            fprintf(stderr, "halvesonpi [few]\n");
            return 2;
        }
        setenv("V3DCACHE", "", 1); // no program is kept
        setenv("V3DKNOWN", "0", 1); // and none is made for known numbers in the middle of the measuring
        gDevice = MTLCreateSystemDefaultDevice();
        if ([gDevice.name rangeOfString:@"V3D"].location == NSNotFound) {
            printf("WRONG: the device is %s\n", gDevice.name.UTF8String);
            return 1;
        }
        gTurn = (Turn)(void *)driverTells("BroadcomV3D71HalvesTurn");
        if (gTurn == NULL || driverTells("BroadcomV3D71HalvesCounts") == NULL) {
            printf("WRONG: this driver has no such switch: it is older than this tool\n");
            return 1;
        }
        unsigned long length = 0;
        const uint8_t *const own = getsectiondata(&_mh_execute_header, "__TEXT", "__metallib", &length);
        gLibrary = [gDevice newLibraryWithData:dispatch_data_create(own, length, NULL, ^{}) error:NULL];
        gQueue = [gDevice newCommandQueue];
        MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
        s.minFilter = s.magFilter = MTLSamplerMinMagFilterLinear;
        gSampler = [gDevice newSamplerStateWithDescriptor:s];
        const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        const int64_t failed = failedJobs();
        uint64_t halved = 0;
        unsigned wrong = bits(few, &halved);
        if (halved == 0) {
            printf("WRONG: no pass was halved\n");
            wrong++;
        }
        // The time
        enum { kTimes = 9 };
        const NSUInteger wide = few ? 256 : 3840, high = few ? 144 : 2160;
        uint64_t before[2] = {0}, after[2] = {0};
        driverTells("BroadcomV3D71HalvesCounts")(before);
        unsigned wanted = 0;
        const int times = few ? 1 : kTimes;
        id<MTLTexture> from = noiseOf(wide, high, 9);
        double took[3][3][2][2][2] = {{{{{0}}}}}; // threads that copy, work, into, load, halved
        for (int busy = 0; busy < (few ? 1 : 3); busy++) {
            pthread_t threads[3];
            const int copying = busy == 0 ? 0 : busy == 1 ? 1 : 3;
            atomic_store(&gCopying, copying);
            for (int i = 0; i < copying; i++) {
                pthread_create(&threads[i], NULL, copies, NULL);
            }
            usleep(copying != 0 ? 300000 : 0);
            for (int kind = 0; kind < 2; kind++) @autoreleasepool {
                id<MTLTexture> into = texture(kInto[kind].format, wide, high);
                for (int work = 0; work < 3; work++) {
                    for (int load = 0; load < 2; load++) {
                        double all[2][kTimes];
                        for (int n = 0; n < times; n++) {
                            for (int k = 0; k < 2; k++) @autoreleasepool { // (by turns, so that both meet the same)
                                const int how = k ^ (n & 1);
                                gTurn(how == 0 ? 0 : 2);
                                all[how][n] = draws(into, from, work, kind, load ? MTLLoadActionLoad : MTLLoadActionDontCare, load != 0, 0, NO, nil);
                                wrong += all[how][n] < 0;
                                wanted += (unsigned)how;
                            }
                        }
                        gTurn(0);
                        for (int how = 0; how < 2; how++) {
                            qsort(all[how], (size_t)times, sizeof(double), less);
                            took[busy][work][kind][load][how] = all[how][times / 2];
                        }
                    }
                }
            }
            atomic_store(&gCopying, 0);
            for (int i = 0; i < copying; i++) {
                pthread_join(threads[i], NULL);
            }
        }
        driverTells("BroadcomV3D71HalvesCounts")(after);
        printf("time: %u passes were to have their tiles in halves, and %llu had\n", wanted, after[0] - before[0]);
        if (after[0] - before[0] != wanted) {
            printf("WRONG: the times are not what the table says\n");
            wrong++;
        }
        usleep(1100000); // the kext brings its numbers up to date once a second at most
        const int64_t now = failedJobs();
        printf("V3DFailedJobs: %lld before, %lld after\n", failed, now);
        const double seconds = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1e9;
        printf("%s; %.0f s\n", wrong == 0 && failed == now ? "RIGHT: the same bits with tiles in halves" : "WRONG: see the first lines with that word, or a job failed", seconds);
        printf("\n%lu x %lu, ms of the GPU, the middle of %d: whole tiles, tiles in halves\n%-34s", (unsigned long)wide, (unsigned long)high, times, "");
        for (int busy = 0; busy < 3; busy++) {
            printf("%-26s", busy == 0 ? "alone" : busy == 1 ? "beside one that copies" : "beside three that copy");
        }
        printf("\n");
        for (int load = 0; load < 2; load++) {
            for (int kind = 0; kind < 2; kind++) {
                for (int work = 0; work < 3; work++) {
                    printf("%-8s %3u instructions, %-8s", kInto[kind].name, instructionsOf(stateOf(work, kind, load != 0)), load ? "loads" : "");
                    for (int busy = 0; busy < 3; busy++) {
                        const double *const ms = took[busy][work][kind][load];
                        printf("%6.2f %6.2f %+5.0f %%     ", ms[0], ms[1], ms[0] > 0 ? 100 * (ms[1] - ms[0]) / ms[0] : 0);
                    }
                    printf("\n");
                }
            }
        }
        return wrong != 0 || failed != now;
    }
}
