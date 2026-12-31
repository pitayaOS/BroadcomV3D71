// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// whocopies <functions> <case>: who copies a picture for sampling, the GPU or the processor, and by what that is decided. The V3D in software stands in for the GPU; tools/whocopies.sh runs it, each case in a program of its
// own, and with mistakes. Each picture is one colour that no picture before it had, and a draw looks at its last pixel. (A draw, as WindowServer's are: a surface that a kernel reads gets its address from there already)
//   beside     beside each program of tools/beside.h, in the time that is reckoned there: at each picture the driver has to decide as the rule alone does (BroadcomV3D71Sooner.h). With V3DSOONER=1 and V3DSOFTCLOCK=0
//   changes    each of them that keeps the GPU busy ends, and a window is dragged: how soon the GPU copies again has to be as the rule has it, too. The same settings
//   whoever    the last of these with a V3DFILL that says from how many bytes on, or with V3DSOONER=0: the GPU copies whatever it takes
//   weighs     the same, and "sooner=<n>" is written into the file that V3DPICTURE names, for how much the processor's time is to count; and pictures are told, with a line for each copy. With V3DPERF=1 as well
//   scroll     a page of 60 pieces goes by, two a picture, and 40 of them may have an address: those that are out of sight give theirs back, and the GPU copies all. With V3DFILLMOST=83886080 and V3DSOFTCLOCK=0
//   room       more surfaces than may have an address for the GPU at a time: the one that nobody has copied for longest gives its own back, but none that has just been copied; one without a texture goes first.
//              With V3DFILLMOST=20000000, which is two of these surfaces, and V3DFILLRESTS=400
//   held       a surface is drawn into, by a pass that is encoded and not yet run: its address stays. With V3DFILLMOST=20000000 and V3DFILLRESTS=0
//   crowd      four threads, each with a surface and a command queue, and one address for all: none is taken away under a pass. With V3DFILLMOST=10000000 and V3DFILLRESTS=0
#import <Foundation/Foundation.h>
#import <stdatomic.h>
#import "beside.h"
#import "fillformats.h"

// Of the V3D in software
void softLater(uint64_t nanoseconds);
void softLongerCopies(unsigned microseconds);
void softTakes(void (*job)(char kind, unsigned *waits, unsigned *works), unsigned (*processor)(IOSurfaceRef surface)); // 'd': it draws, 'c': it copies, 'a': the driver asks what a copy takes

static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static _Thread_local __unsafe_unretained id<MTLCommandQueue> gOwnQueue; // of a thread that is not to wait for the others
static id<MTLRenderPipelineState> gPixel;
static _Atomic int gFailed;

static void failed(NSString *what)
{
    if (atomic_fetch_add(&gFailed, 1) < 20) {
        printf("FAILED: %s\n", what.UTF8String);
    }
}

/// With V3DSOFTCLOCK=0 only softLater() and softTakes() make it later
static double seconds(void)
{
    return (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9;
}

/// What the driver tells by one of its functions for tools
static uint64_t told(const char *function, unsigned place)
{
    const Tells tell = driverTells(function);
    uint64_t counts[10] = {0};
    if (tell == NULL) {
        failed([NSString stringWithFormat:@"the driver has no %s", function]);
    } else {
        tell(counts);
    }
    return counts[place];
}
/// Areas of 64 x 64 pixels that the GPU has copied by passes without a draw
static uint64_t areas(void) { return told("BroadcomV3D71TogetherCounts", 6); }
/// Copies that the driver has left to the processor by what the last ones took; and how often it has asked the GPU for that, and how often that is over
static uint64_t left(void) { return told("BroadcomV3D71SoonerCounts", 0); }
static uint64_t asked(void) { return told("BroadcomV3D71SoonerCounts", 1); }
static uint64_t answered(void) { return told("BroadcomV3D71SoonerCounts", 2); }
/// Surfaces that got an address for a copy, and that gave theirs back for another
static uint64_t got(void) { return told("BroadcomV3D71AddressCounts", 0); }
static uint64_t gaveBack(void) { return told("BroadcomV3D71AddressCounts", 1); }

static id<MTLTexture> over(IOSurfaceRef surface, MTLTextureUsage usage)
{
    MTLTextureDescriptor *const d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:IOSurfaceGetWidth(surface) height:IOSurfaceGetHeight(surface) mipmapped:NO];
    d.usage = usage;
    d.storageMode = MTLStorageModeShared;
    return [gDevice newTextureWithDescriptor:d iosurface:surface plane:0];
}

static id<MTLTexture> gInto; // nil: into a texture of its own each time

/// A draw looks at one pixel of the texture, which has to be `right`
static void looks(id<MTLTexture> texture, uint32_t x, uint32_t y, uint32_t right)
{
    const uint32_t at[2] = {x, y};
    MTLTextureDescriptor *const d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:16 height:16 mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> const out = gInto ?: [gDevice newTextureWithDescriptor:d];
    MTLRenderPassDescriptor *const pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = out;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> const buffer = [gOwnQueue ?: gQueue commandBuffer];
    id<MTLRenderCommandEncoder> const encoder = [buffer renderCommandEncoderWithDescriptor:pass];
    [encoder setRenderPipelineState:gPixel];
    [encoder setFragmentTexture:texture atIndex:0];
    [encoder setFragmentBytes:at length:sizeof(at) atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [encoder endEncoding];
    [buffer commit];
    [buffer waitUntilCompleted];
    uint32_t is = 0;
    [out getBytes:&is bytesPerRow:64 fromRegion:MTLRegionMake2D(7, 7, 1, 1) mipmapLevel:0];
    if (buffer.status != MTLCommandBufferStatusCompleted || is != right) {
        failed([NSString stringWithFormat:@"pixel %u, %u is %08x and has to be %08x%s%@", x, y, is, right, buffer.error != nil ? ": " : "", buffer.error.localizedDescription ?: @""]);
    }
}

/// Another program writes the surface, all of one colour that is new, and a draw looks at the last pixel. Whether the GPU made the copy (which is known only if this thread is alone)
static BOOL picture(IOSurfaceRef surface, id<MTLTexture> texture)
{
    static _Atomic uint32_t number = 1;
    const uint32_t colour = atomic_fetch_add(&number, 1) * 0x9e3779b1u;
    const uint64_t before = areas();
    IOSurfaceLock(surface, 0, NULL);
    memset_pattern4(IOSurfaceGetBaseAddress(surface), &colour, IOSurfaceGetAllocSize(surface) / 4 * 4);
    IOSurfaceUnlock(surface, 0, NULL);
    looks(texture, (uint32_t)texture.width - 1, (uint32_t)texture.height - 1, colour);
    return areas() != before;
}

#pragma mark Who is sooner done

static const struct Beside *gBeside;
static IOSurfaceRef gSurface;
static struct Shared gShared;
static uint64_t gBegan; // nanoseconds
static unsigned gPicture;
static double gCopied; // when the copy of this picture was there, ms

static double msNow(void)
{
    return (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - gBegan) / 1e6;
}

static void jobTakes(char kind, unsigned *waits, unsigned *works)
{
    const double at = msNow();
    *works = (unsigned)(kind == 'a' ? askWorks(gBeside) : kind == 'c' ? gpuWorks(gBeside) : 1000 * gBeside->own);
    *waits = (unsigned)waitsFor(gBeside, &gShared, at, *works);
    gCopied = kind == 'c' ? at + (*waits + *works) / 1000.0 : gCopied;
}

static unsigned processorNeeds(IOSurfaceRef surface)
{
    if (surface != gSurface) { // (the driver looks once at a small one of its own)
        return 0;
    }
    while (asked() != answered()) { // that began before this copy, and the clock stands still until this returns
        usleep(50);
    }
    const double takes = processorTakes(gBeside, gPicture);
    gCopied = msNow() + takes / 1000;
    return (unsigned)takes;
}

/// So many seconds of the pictures of tools/beside.h, by the driver. `anew`: what the pictures before these took is forgotten
static struct Played drives(const struct Beside *b, double howLong, BOOL anew)
{
    const IOSurfaceRef surface = surfaceOf(b->width, b->height, 4, b->width * 4);
    id<MTLTexture> const texture = over(surface, MTLTextureUsageShaderRead);
    struct Played all = {0};
    softLater(anew ? 20 * kSoonerSecond : 0);
    gBeside = b;
    gSurface = surface;
    gShared = (struct Shared){0};
    gBegan = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    softTakes(jobTakes, processorNeeds);
    for (double began = nextPicture(b, &gShared, 0); began < 1000 * howLong; all.pictures++) {
        gPicture = all.pictures;
        softLater((uint64_t)llround((began - msNow()) * 1000) * 1000);
        all.byGPU += picture(surface, texture);
        all.ms += gCopied - began;
        began = nextPicture(b, &gShared, msNow());
    }
    softTakes(NULL, NULL);
    all.ms /= all.pictures;
    CFRelease(surface);
    return all;
}

/// Whether the driver has decided as the rule alone does with the same pictures
static void asTheRule(const struct Beside *b, struct Played it, uint64_t asks, uint64_t toProcessor, struct Played rule)
{
    printf("%s: %u of %u by the GPU, which was asked %llu times, and a copy takes %.2f ms; by the rule alone %u of %u, asked %u times, %.2f ms\n", b->name, it.byGPU, it.pictures, asks, it.ms, rule.byGPU, rule.pictures,
           rule.asked, rule.ms);
    if (it.byGPU != rule.byGPU || it.pictures != rule.pictures || asks != rule.asked || fabs(it.ms - rule.ms) > 0.002 || toProcessor != it.pictures - it.byGPU) {
        failed([NSString stringWithFormat:@"%s: the driver does not decide as the rule does", b->name]);
    }
}

static void beside(void)
{
    for (size_t k = 0; k < kBesideCount; k++) {
        const struct Beside *const b = &kBeside[k];
        const double howLong = b->isGPUs ? 3 : 25;
        const uint64_t before = left(), asks = asked();
        struct Rule r = {0};
        const struct Played it = drives(b, howLong, YES), rule = plays(&r, b, 5, kWhoIsSooner, howLong);
        asTheRule(b, it, asked() - asks, left() - before, rule);
    }
}

static void changes(void)
{
    for (size_t k = 0; k < kBesideCount; k++) {
        if (kBeside[k].isGPUs) {
            continue;
        }
        struct Rule r = {0};
        drives(&kBeside[k], 5, YES);
        plays(&r, &kBeside[k], 1, kWhoIsSooner, 5);
        const uint64_t before = left(), asks = asked();
        const struct Played it = drives(&kDrag, 1, NO), rule = plays(&r, &kDrag, 2, kWhoIsSooner, 1);
        printf("after %s: ", kBeside[k].name);
        asTheRule(&kDrag, it, asked() - asks, left() - before, rule);
    }
}

/// So long beside one of them: all of the copies have to be the GPU's, or hardly one
static void has(size_t number, NSString *when, BOOL isGPUs, double howLong)
{
    const struct Beside *const b = &kBeside[number];
    const struct Played it = drives(b, howLong, YES);
    printf("%s: %s: %u of %u by the GPU, a copy takes %.2f ms\n", b->name, when.UTF8String, it.byGPU, it.pictures, it.ms);
    if (isGPUs ? it.byGPU != it.pictures : it.byGPU > 2) {
        failed([NSString stringWithFormat:@"%@: the %s was to copy", when, isGPUs ? "GPU" : "processor"]);
    }
}
static void whoever(void)
{
    has(kFilm, @"what the last copies took is not to count here", YES, 5);
    if (left() != 0 || asked() != 0) {
        failed(@"what the last copies took is not to count here, and it did");
    }
}

/// The driver looks for the file after each command buffer
static void writesFile(NSString *text)
{
    static int number; // (one that is as old as the last is not looked into)
    NSString *const path = @(getenv("V3DPICTURE")), *const other = [path stringByAppendingFormat:@".%d", number++];
    if (![text writeToFile:other atomically:NO encoding:NSUTF8StringEncoding error:NULL] || rename(other.fileSystemRepresentation, path.fileSystemRepresentation) != 0) {
        failed(@"no file to ask with");
    }
    id<MTLCommandBuffer> const buffer = [gQueue commandBuffer];
    [buffer commit];
    [buffer waitUntilCompleted];
}

static void weighs(void)
{
    const IOSurfaceRef into = surfaceOf(16, 16, 4, 64), small = surfaceOf(256, 256, 4, 1024);
    gInto = over(into, MTLTextureUsageRenderTarget); // (only pictures that are surfaces are told)
    id<MTLTexture> const ofSmall = over(small, MTLTextureUsageShaderRead);
    has(kFilm, @"by itself", NO, 5);
    writesFile(@"sooner=0");
    has(kFilm, @"sooner=0", YES, 3);
    writesFile(@"sooner=100");
    has(kFilm, @"sooner=100", NO, 5);
    writesFile(@"2 1");
    has(kFilm, @"told", NO, 0.5); // the first by the GPU, which is slow, and the second by the processor
    writesFile(@"4 1");
    has(kGame, @"told", NO, 0.5); // the first by the GPU, which had to wait for its turn
    writesFile(@"1 1");
    if (picture(small, ofSmall)) {
        failed(@"a small picture is the processor's");
    }
    writesFile(@"sooner=1000");
    has(kFilm, @"sooner=1000", YES, 3);
    sleep(3); // the told lines go out one by one
    gInto = nil;
    CFRelease(into);
    CFRelease(small);
}

#pragma mark Addresses

enum { kRests = 400 }; // ms, as V3DFILLRESTS has it

static void expects(NSString *what, BOOL isGPU, BOOL shouldGPU, uint64_t addresses, uint64_t back)
{
    printf("%s: by the %s; %llu got an address, %llu gave theirs back\n", what.UTF8String, isGPU ? "GPU" : "processor", got(), gaveBack());
    if (isGPU != shouldGPU || got() != addresses || gaveBack() != back) {
        failed([NSString stringWithFormat:@"%@: by the %s, and it should be the %s; %llu addresses, and it should be %llu; %llu given back, and it should be %llu", what, isGPU ? "GPU" : "processor",
                                          shouldGPU ? "GPU" : "processor", got(), addresses, gaveBack(), back]);
    }
}

static IOSurfaceRef gSurfaces[4];
static id<MTLTexture> gTextures[4];

static BOOL of(int k)
{
    @autoreleasepool { // (which has the command buffer, and that the texture)
        return picture(gSurfaces[k], gTextures[k]);
    }
}

static void pieceTakes(char kind, unsigned *waits, unsigned *works) { *waits = kCallTakes; *works = kind == 'c' ? 580 : 28000; } // (so 35 pieces a second: those of the last second have theirs still)
static unsigned nothing(IOSurfaceRef surface) { return 0; }

static void scroll(void)
{
    enum { kPieces = 60, kPictures = 240 };
    IOSurfaceRef pieces[kPieces];
    id<MTLTexture> of[kPieces];
    for (int k = 0; k < kPieces; k++) {
        pieces[k] = surfaceOf(1024, 512, 4, 4096); // 2 MB
        of[k] = over(pieces[k], MTLTextureUsageShaderRead);
    }
    softTakes(pieceTakes, nothing);
    const double began = seconds();
    int byGPU = 0;
    for (int n = 0; n < kPictures; n++) {
        for (int k = 2 * n; k < 2 * n + 2; k++) {
            byGPU += picture(pieces[k % kPieces], of[k % kPieces]);
        }
    }
    softTakes(NULL, NULL);
    printf("%d pictures of a page in %.1f s, each with two of %d pieces: %d of %d copied by the GPU; %llu got an address, %llu gave theirs back\n", kPictures, seconds() - began, kPieces, byGPU, 2 * kPictures, got(), gaveBack());
    if (byGPU != 2 * kPictures || got() - gaveBack() != 40) {
        failed(@"not all of a scrolled page is copied by the GPU, with no more than 40 addresses at a time");
    }
    for (int k = 0; k < kPieces; k++) {
        CFRelease(pieces[k]);
    }
}

static void room(void)
{
    @autoreleasepool {
        for (int k = 0; k < 4; k++) {
            gSurfaces[k] = surfaceOf(2048, 1024, 4, 8192);
            gTextures[k] = over(gSurfaces[k], MTLTextureUsageShaderRead);
        }
        double began = seconds();
        of(0);
        expects(@"the second of two", of(1), YES, 2, 0);
        BOOL isGPU = of(2);
        if (seconds() - began < kRests / 1e3) { // (this Mac may have had others to serve meanwhile)
            expects(@"a third, just after them", isGPU, NO, 2, 0);
        }
        // it is copied again later, when the first has rested and the second has not
        usleep((kRests + 50) * 1000);
        began = seconds();
        expects(@"the second again", of(1), YES, 2, 0);
        isGPU = of(2);
        if (seconds() - began < kRests / 1e3) {
            expects(@"the third, when the first has rested", isGPU, YES, 3, 1);
            expects(@"the second, which has kept its own", of(1), YES, 3, 1);
            isGPU = of(0);
            if (seconds() - began < kRests / 1e3) {
                expects(@"the first, at once", isGPU, NO, 3, 1);
            }
        }
        // both have rested, the third for longer
        const uint64_t before = got(), back = gaveBack();
        usleep((kRests + 50) * 1000);
        expects(@"the first, when all have rested", of(0), YES, before + 1, back + 1);
        expects(@"the second, which was copied after the third", of(1), YES, before + 1, back + 1);
        // One whose texture has gone keeps its address for two seconds, as it may come back; but not if there is no room
        began = seconds();
        of(0);
        @autoreleasepool {
            gTextures[1] = nil;
        }
        isGPU = of(3);
        if (seconds() - began < kRests / 1e3) {
            expects(@"a fourth, when the second has no texture any more", isGPU, YES, before + 2, back + 1);
        }
        for (int k = 0; k < 4; k++) {
            gTextures[k] = nil;
            CFRelease(gSurfaces[k]);
        }
    }
}

static void held(void)
{
    IOSurfaceRef drawn = surfaceOf(2048, 1024, 4, 8192), others[3];
    id<MTLTexture> const target = over(drawn, MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget);
    id<MTLTexture> of[3];
    for (int k = 0; k < 3; k++) {
        others[k] = surfaceOf(2048, 1024, 4, 8192);
        of[k] = over(others[k], MTLTextureUsageShaderRead);
    }
    if (!picture(drawn, target)) {
        failed(@"the first copy is not the GPU's");
    }
    // a pass that makes all of it one colour, encoded now and with the address that it has now
    MTLRenderPassDescriptor *const pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = target;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(51 / 255.0, 102 / 255.0, 153 / 255.0, 1);
    id<MTLCommandBuffer> const buffer = [gQueue commandBuffer];
    [[buffer renderCommandEncoderWithDescriptor:pass] endEncoding];
    int byGPU = 0;
    for (int k = 0; k < 9; k++) {
        byGPU += picture(others[k % 3], of[k % 3]);
    }
    [buffer commit];
    [buffer waitUntilCompleted];
    if (buffer.status != MTLCommandBufferStatusCompleted) {
        failed([NSString stringWithFormat:@"the pass failed: %@", buffer.error.localizedDescription]);
    }
    IOSurfaceLock(drawn, kIOSurfaceLockReadOnly, NULL);
    const uint32_t *const rows = IOSurfaceGetBaseAddress(drawn);
    for (uint32_t i = 0; i < 2048 * 1024; i++) {
        if (rows[i] != 0xff996633) {
            failed([NSString stringWithFormat:@"what was drawn is not there: pixel %u, %u is %08x", i % 2048, i / 2048, rows[i]]);
            break;
        }
    }
    IOSurfaceUnlock(drawn, kIOSurfaceLockReadOnly, NULL);
    looks(target, 2047, 1023, 0xff996633);
    printf("nine pictures of three others meanwhile, %d by the GPU: %llu got an address, %llu gave theirs back\n", byGPU, got(), gaveBack());
    if (byGPU != 9 || got() != 10 || gaveBack() != 8) { // the others take turns with the place beside it
        failed([NSString stringWithFormat:@"%d of 9 by the GPU, %llu addresses and %llu given back, and it should be 9, 10 and 8", byGPU, got(), gaveBack()]);
    }
    CFRelease(drawn);
    for (int k = 0; k < 3; k++) {
        CFRelease(others[k]);
    }
}

static void crowd(void)
{
    enum { kThreads = 4, kEach = 40 };
    softLongerCopies(5000); // so long is an address on its way to the GPU
    const uint64_t before = areas();
    dispatch_apply(kThreads, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t k) {
        const IOSurfaceRef surface = surfaceOf(2048, 1024, 4, 8192);
        id<MTLTexture> const texture = over(surface, MTLTextureUsageShaderRead);
        id<MTLCommandQueue> const queue = [gDevice newCommandQueue]; // (one queue runs its command buffers one after the other)
        gOwnQueue = queue;
        for (int n = 0; n < kEach; n++) {
            @autoreleasepool {
                picture(surface, texture);
            }
        }
        gOwnQueue = nil;
        CFRelease(surface);
    });
    softLongerCopies(0);
    const uint64_t byGPU = (areas() - before) / 512;
    printf("%d pictures by %d threads: %llu by the GPU, %llu got an address, %llu gave theirs back, %llu passes failed\n", kThreads * kEach, kThreads, byGPU, got(), gaveBack(), told("BroadcomV3D71RestCounts", 0));
    if (told("BroadcomV3D71RestCounts", 0) != 0) {
        failed(@"passes that copy have failed");
    }
    if (byGPU < 2 * kThreads || byGPU == kThreads * kEach || gaveBack() == 0) { // (some come while the address is in use, and those are the processor's)
        failed(@"no address went from one to another, or no two copies came at the same time");
    }
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        gDevice = MTLCreateSystemDefaultDevice();
        printf("on %s\n", gDevice.name.UTF8String);
        NSError *error = nil;
        id<MTLLibrary> const library = argc == 3 && [gDevice.name containsString:@"V3D"] ? [gDevice newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error] : nil;
        MTLRenderPipelineDescriptor *const d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [library newFunctionWithName:@"corner"];
        d.fragmentFunction = [library newFunctionWithName:@"onePixel"];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        gPixel = d.fragmentFunction != nil ? [gDevice newRenderPipelineStateWithDescriptor:d error:&error] : nil;
        gQueue = [gDevice newCommandQueue];
        if (gPixel == nil) {
            printf("whocopies: FAILED: no V3D, or no functions: %s\n", error.localizedDescription.UTF8String ?: "whocopies <functions> <case>");
            return 2;
        }
        NSDictionary<NSString *, void (^)(void)> *const cases = @{
            @"beside": ^{ beside(); }, @"changes": ^{ changes(); }, @"whoever": ^{ whoever(); }, @"weighs": ^{ weighs(); }, @"scroll": ^{ scroll(); }, @"room": ^{ room(); }, @"held": ^{ held(); }, @"crowd": ^{ crowd(); },
        };
        void (^const runs)(void) = cases[@(argv[2])];
        if (runs != nil) {
            runs();
        } else {
            failed([NSString stringWithFormat:@"no case %s", argv[2]]);
        }
        printf(gFailed == 0 ? "%s: ok\n" : "%s: FAILED\n", argv[2]);
        return gFailed != 0;
    }
}
