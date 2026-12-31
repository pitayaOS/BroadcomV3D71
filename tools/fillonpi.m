// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  fillonpi.m
//
//  fillonpi: on a Pi's macOS, beside the desktop, with the driver that is installed: does a function get every byte that another program wrote into a surface, after the GPU has copied it for sampling (V3DFILL)? For
//  every pixel format whose copies the GPU makes: random bits, with numbers that are none, in sizes that are no multiple of a tile's, with odd room behind the lines, and in the planes of films. Each surface is
//  written twice. A function reads the surface's texture through a view of whole numbers of the same size, which has the texture's own copy, so nothing converts on the way out; the processor compares.
//  Then the same with textures of this program's own, whose rows the GPU copies like a surface's.
//  The formats in wide colours, ten bits a channel, are copied by the processor, which makes 16-bit floats of them: of these a function has to get what the formats say. The program also tells how long that takes for
//  a texture as large as a notification: Notification Center opens as slowly as they are made.
//  And how long the copies of the usual pictures take, by the GPU and by the processor, in milliseconds: planes of a film, windows, a whole screen.
//
//  The driver reads V3DFILL once, so this program runs itself twice: with 2, where the GPU copies whatever it can, and with 0, where the processor makes all copies. The last line is RIGHT or WRONG. RIGHT: all bytes
//  were the surface's, the GPU made just those copies that it was to make, and no job of the V3D's failed meanwhile, whosever. WRONG: with the first picture's format and size, and the place in it.
//
//  Public calls of Metal's alone. Who made a copy only the driver knows: it has two functions for tools that tell it (fillformats.h, driverTells()).
//  `few` as argument: one small size of each format. FILLSECONDS=n: each of the two runs may take so long, and not 120 s. Both are for the V3D in software (tools/fillformats.sh). tools/fillonpi.sh builds it.
//
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <mach-o/getsect.h>
#import <mach-o/ldsyms.h>
#import <signal.h>
#import <spawn.h>
#import <sys/wait.h>
#import "fillformats.h"
#import "widerows.h"

extern char **environ;

enum { kMostLines = 12, kMostBytes = 36 << 20, kShift = 64 << 10 };

static BOOL gByGPU;     // this run has the GPU's copies, or the processor's
static char gNow[320];  // what is looked at, also for the last words of a program that is ended
static unsigned gPictures, gCopied, gMeant, gWrong;
static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLComputePipelineState> gReads[6]; // pixels of 1, 2, 4, 8 and 16 bytes; and halves of wide colours
static id<MTLBuffer> gOut;
static uint8_t *gBits;  // what is written into the surfaces, each time from another place on
static NSUInteger gFrom;

/// The first of these lines is what the program that started this one ends with
static void wrong(NSString *what)
{
    if (gWrong++ < kMostLines) {
        printf("WRONG: %s: %s\n", gNow, what.UTF8String);
        fflush(stdout);
    }
}

static void isEnded(int number)
{
    char line[400] = "WRONG: ", *const end = line + sizeof(line) - 1;
    strlcat(line, gNow, sizeof(line) - 40);
    strlcat(line, number == SIGALRM ? ": it did not end in time" : ": this ended the program, signal ", sizeof(line));
    size_t n = strlen(line);
    if (number != SIGALRM && line + n + 3 < end) {
        line[n++] = (char)('0' + number / 10);
        line[n++] = (char)('0' + number % 10);
    }
    line[n++] = '\n';
    write(STDOUT_FILENO, line, n);
    _exit(3);
}

/// Areas of 64 x 64 pixels that passes without a draw have copied since this program began. (Of the driver's counts the one that no line of v3dperf's sets back)
static uint64_t areas(void)
{
    static Tells tell;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tell = driverTells("BroadcomV3D71TogetherCounts");
    });
    uint64_t counts[8] = {0};
    if (tell != NULL) {
        tell(counts);
    }
    return counts[6];
}

/// How many surfaces the GPU did not copy, by the reasons in fills() (BroadcomV3D71Texture.m), from the second place on
static void reasons(uint64_t counts[10])
{
    static Tells tell;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tell = driverTells("BroadcomV3D71FillCounts");
    });
    memset(counts, 0, 10 * sizeof(counts[0]));
    if (tell != NULL) {
        tell(counts);
    }
}

static const char *reason(const uint64_t before[10], const uint64_t after[10])
{
    static const char *const why[9] = {"it is switched off", "it counts as small", "its format or its shape", "its lines do not lie as the GPU needs them", "only a part of it was old", "a job wrote into the copy",
                                       "too much memory has addresses already", "the kext gave it no address", "the GPU's pass did not go"};
    for (int k = 0; k < 9; k++) {
        if (after[1 + k] > before[1 + k]) {
            return why[k];
        }
    }
    return "the driver does not say why";
}

/// A function reads the texture into gOut, each line from a multiple of so many words of 32 bits on. NO: that failed, and it has been said
static BOOL reads(id<MTLTexture> texture, id<MTLComputePipelineState> function, NSUInteger across, NSUInteger words, int round)
{
    const struct { uint32_t width, height, words; } how = {(uint32_t)texture.width, (uint32_t)texture.height, (uint32_t)words}; // as in fillonpi.metal
    id<MTLCommandBuffer> const buffer = [gQueue commandBuffer];
    id<MTLComputeCommandEncoder> const encoder = [buffer computeCommandEncoder];
    [encoder setComputePipelineState:function];
    [encoder setTexture:texture atIndex:0];
    [encoder setBuffer:gOut offset:0 atIndex:0];
    [encoder setBytes:&how length:sizeof(how) atIndex:1];
    [encoder dispatchThreadgroups:MTLSizeMake((across + 15) / 16, (texture.height + 3) / 4, 1) threadsPerThreadgroup:MTLSizeMake(16, 4, 1)];
    [encoder endEncoding];
    [buffer commit];
    [buffer waitUntilCompleted];
    if (buffer.status != MTLCommandBufferStatusCompleted) {
        wrong([NSString stringWithFormat:@"picture %d in it: the command buffer failed: %@", round, buffer.error.localizedDescription]);
        return NO;
    }
    return YES;
}

/// Whether gOut has what `has` gives for each line: `line` bytes, `pixel` of them for each pixel
static void compares(NSUInteger height, NSUInteger line, NSUInteger pixel, NSUInteger words, int round, const uint8_t *(^has)(NSUInteger y))
{
    NSUInteger others = 0, x = 0, y = 0;
    uint8_t is = 0, wants = 0;
    for (NSUInteger j = 0; j < height; j++) {
        const uint8_t *const a = (const uint8_t *)gOut.contents + j * words * 4, *const b = has(j);
        const NSUInteger looked = memcmp(a, b, line) == 0 ? 0 : line;
        for (NSUInteger i = 0; i < looked; i++) {
            if (a[i] != b[i] && others++ == 0) {
                x = i;
                y = j;
                is = a[i];
                wants = b[i];
            }
        }
    }
    if (others != 0) {
        wrong([NSString stringWithFormat:@"picture %d in it: %lu of %lu bytes are others, the first in pixel %lu, %lu, its byte %lu: a function gets %02x, and has to get %02x", round, (unsigned long)others,
                                         (unsigned long)(line * height), (unsigned long)(x / pixel), (unsigned long)y, (unsigned long)(x % pixel), is, wants]);
    }
}

/// So many bytes that no other picture has had just so
static const uint8_t *newBits(void)
{
    const uint8_t *const bits = gBits + gFrom;
    gFrom = (gFrom + 4 * 1021) % kShift;
    return bits;
}

/// A texture of this format over a plane of a surface, which is written and looked at twice. In wide colours a function gets halves that are worked out here
static void look(const struct SurfaceFormat *f, IOSurfaceRef surface, NSUInteger plane, NSUInteger width, NSUInteger height)
{
    static const MTLPixelFormat numbers[5] = {MTLPixelFormatR8Uint, MTLPixelFormatR16Uint, MTLPixelFormatR32Uint, MTLPixelFormatRG32Uint, MTLPixelFormatRGBA32Uint};
    const BOOL wide = f->converted != 0;
    const uint32_t bytes = f->bytes, size = (uint32_t)__builtin_ctz(bytes);
    if (surface == NULL) {
        snprintf(gNow, sizeof(gNow), "%s (%u), %lu x %lu", f->name, f->number, (unsigned long)width, (unsigned long)height);
        wrong(@"there is no such surface");
        return;
    }
    const NSUInteger row = IOSurfaceGetBytesPerRowOfPlane(surface, plane), all = IOSurfaceGetAllocSize(surface), pixel = wide ? 8 : bytes, line = width * pixel, words = (line + 3) / 4;
    const NSUInteger at = (NSUInteger)((uint8_t *)IOSurfaceGetBaseAddressOfPlane(surface, plane) - (uint8_t *)IOSurfaceGetBaseAddress(surface));
    const BOOL means = gByGPU && !wide && isForGPU(surface, plane, width, height, bytes);
    snprintf(gNow, sizeof(gNow), "copied by the %s, %s (%u), %lu x %lu, lines of %lu bytes from byte %lu on", means ? "GPU" : "processor", f->name, f->number, (unsigned long)width, (unsigned long)height,
             (unsigned long)row, (unsigned long)at);
    // the alphas of two of the wide formats are in the second plane
    const BOOL apart = wide && IOSurfaceGetPlaneCount(surface) > 1;
    const NSUInteger alphasAt = apart ? (NSUInteger)((uint8_t *)IOSurfaceGetBaseAddressOfPlane(surface, 1) - (uint8_t *)IOSurfaceGetBaseAddress(surface)) : 0, alphasRow = apart ? IOSurfaceGetBytesPerRowOfPlane(surface, 1) : 0;
    MTLTextureDescriptor *const d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:(MTLPixelFormat)f->number width:width height:height mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> const texture = [gDevice newTextureWithDescriptor:d iosurface:surface plane:plane], view = wide ? texture : [texture newTextureViewWithPixelFormat:numbers[size]];
    uint16_t *const halves = wide ? malloc(line) : NULL;
    if (view == nil || all > kMostBytes || words * 4 * height > gOut.length || (wide && halves == NULL)) {
        wrong(view == nil ? @"there is no texture of the surface, or no view of it" : @"this program has no room for it");
        free(halves);
        return;
    }
    for (int round = 1; round <= 2; round++) {
        const uint8_t *const bits = newBits();
        IOSurfaceLock(surface, 0, NULL);
        memcpy(IOSurfaceGetBaseAddress(surface), bits, all);
        IOSurfaceUnlock(surface, 0, NULL);

        uint64_t before[10], after[10];
        reasons(before);
        const uint64_t copiedBefore = areas();
        gPictures++;
        gMeant += means;
        if (!reads(view, wide ? gReads[5] : gReads[size], !wide && bytes <= 2 ? words : width, words, round)) {
            continue;
        }
        const BOOL copied = areas() != copiedBefore;
        reasons(after);
        gCopied += copied;
        if (copied != means) {
            wrong([NSString stringWithFormat:@"picture %d in it: the %s copied it, and was not to%s%s", round, copied ? "GPU" : "processor", copied ? "" : ": ", copied ? "" : reason(before, after)]);
        }
        compares(height, line, pixel, words, round, ^const uint8_t *(NSUInteger y) {
            const uint8_t *const has = bits + at + y * row;
            for (NSUInteger x = 0; wide && x < width; x++) {
                wideHalves(f->number, f->number & 1, has + x * bytes, apart ? bits[alphasAt + y * alphasRow + x] : 0, halves + 4 * x);
            }
            return wide ? (const uint8_t *)halves : has;
        });
        IOSurfaceLock(surface, kIOSurfaceLockReadOnly, NULL);
        const BOOL same = memcmp(IOSurfaceGetBaseAddress(surface), bits, all) == 0;
        IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, NULL);
        if (!same) {
            wrong([NSString stringWithFormat:@"picture %d in it: the surface itself is another afterwards", round]);
        }
    }
    free(halves);
}

/// A texture of the program's own: written in two halves, so that it goes by its rows, which the GPU copies like a surface's; and then the lower half anew, which is the processor's
static void lookAtRows(const struct SurfaceFormat *f, NSUInteger width, NSUInteger height)
{
    static const MTLPixelFormat numbers[5] = {MTLPixelFormatR8Uint, MTLPixelFormatR16Uint, MTLPixelFormatR32Uint, MTLPixelFormatRG32Uint, MTLPixelFormatRGBA32Uint};
    const uint32_t bytes = f->bytes, size = (uint32_t)__builtin_ctz(bytes);
    const NSUInteger row = width * bytes, words = (row + 3) / 4, half = height / 2;
    const BOOL large = gByGPU && (width + 63) / 64 * ((height + 63) / 64) >= 14;
    snprintf(gNow, sizeof(gNow), "a texture of this program's, copied by the %s, %s (%u), %lu x %lu", large ? "GPU" : "processor", f->name, f->number, (unsigned long)width, (unsigned long)height);
    MTLTextureDescriptor *const d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:(MTLPixelFormat)f->number width:width height:height mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> const texture = [gDevice newTextureWithDescriptor:d], view = [texture newTextureViewWithPixelFormat:numbers[size]];
    if (view == nil || row * height > kMostBytes || words * 4 * height > gOut.length) {
        wrong(@"there is no such texture, or no view of it, or no room for it");
        return;
    }
    const uint8_t *above = newBits(), *below = newBits();
    for (int round = 1; round <= 2; round++) {
        const BOOL means = large && round == 1;
        if (round == 1) {
            [texture replaceRegion:MTLRegionMake2D(0, 0, width, half) mipmapLevel:0 withBytes:above bytesPerRow:row];
        } else {
            below = newBits();
        }
        [texture replaceRegion:MTLRegionMake2D(0, half, width, height - half) mipmapLevel:0 withBytes:below bytesPerRow:row];
        const uint64_t copiedBefore = areas();
        gPictures++;
        gMeant += means;
        if (!reads(view, gReads[size], bytes <= 2 ? words : width, words, round)) {
            continue;
        }
        const BOOL copied = areas() != copiedBefore;
        gCopied += copied;
        if (copied != means) {
            wrong([NSString stringWithFormat:@"picture %d in it: the %s copied it, and was not to", round, copied ? "GPU" : "processor"]);
        }
        compares(height, row, bytes, words, round, ^const uint8_t *(NSUInteger y) {
            return y < half ? above + y * row : below + (y - half) * row;
        });
    }
}

static void lookOnce(const struct SurfaceFormat *f, IOSurfaceRef surface CF_CONSUMED, NSUInteger width, NSUInteger height)
{
    look(f, surface, 0, width, height);
    if (surface != NULL) {
        CFRelease(surface);
    }
}

/// A texture of the program's own in wide colours, as large as a notification: its rows are in memory that no cache holds, and the processor turns them for the texture unit. How long that takes is what a picture
/// takes that has changed, less what it takes when nothing has: the least of six each. Milliseconds; 0: less than these differ by themselves
static double lookAtOwn(const struct SurfaceFormat *f)
{
    enum { kWidth = 1000, kHeight = 125, kTimes = 6 };
    const NSUInteger row = kWidth * f->bytes, words = kWidth * 2;
    snprintf(gNow, sizeof(gNow), "a texture of this program's, %s (%u), %d x %d", f->name, f->number, kWidth, kHeight);
    MTLTextureDescriptor *const d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:(MTLPixelFormat)f->number width:kWidth height:kHeight mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> const texture = [gDevice newTextureWithDescriptor:d];
    if (texture == nil) {
        wrong(@"there is no such texture");
        return 0;
    }
    uint64_t least[2] = {UINT64_MAX, UINT64_MAX};
    uint16_t *const halves = malloc(kWidth * 8);
    for (int round = 1; round <= kTimes && halves != NULL; round++) {
        const uint8_t *const bits = newBits();
        [texture replaceRegion:MTLRegionMake2D(0, 0, kWidth, kHeight) mipmapLevel:0 withBytes:bits bytesPerRow:row];
        for (int again = 0; again < 2; again++) {
            const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            if (!reads(texture, gReads[5], kWidth, words, round)) {
                break;
            }
            least[again] = MIN(least[again], clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began);
        }
        gPictures++;
        compares(kHeight, kWidth * 8, 8, words, round, ^const uint8_t *(NSUInteger y) {
            for (NSUInteger x = 0; x < kWidth; x++) {
                wideHalves(f->number, f->number & 1, bits + y * row + x * f->bytes, 0, halves + 4 * x); // (what -replaceRegion: writes has no alpha of 550 and 551: that stays 0)
            }
            return (const uint8_t *)halves;
        });
    }
    free(halves);
    return least[1] == UINT64_MAX || least[0] < least[1] ? 0 : (double)(least[0] - least[1]) / 1e6;
}

/// The formats in wide colours, which the processor copies in either run: so they are looked at in one, and their time is told. How many there were
static unsigned lookAtWide(BOOL few)
{
    static const uint16_t sizes[][2] = {{1000, 130}, {333, 777}, {1500, 3}, {3, 1500}}, small[1][2] = {{449, 65}};
    NSMutableString *const times = [NSMutableString string];
    unsigned formats = 0;
    for (size_t i = 0; i < kSurfaceFormatCount; i++) {
        const struct SurfaceFormat *const f = &kSurfaceFormats[i];
        if (f->converted != 8 || !isFormat(f->number)) {
            continue;
        }
        formats++;
        for (size_t k = 0; k < (few ? 1 : sizeof(sizes) / sizeof(sizes[0])); k++) {
            @autoreleasepool {
                const NSUInteger width = few ? small[0][0] : sizes[k][0], height = few ? small[0][1] : sizes[k][1], more = k % 2 * 7;
                lookOnce(f, f->number <= 551 ? planesOf('b3a8', width, height, 4, more, width, height, 1, 3 * more, 64) : surfaceOf(width, height, f->bytes, (width + more) * f->bytes), width, height);
            }
        }
        @autoreleasepool {
            [times appendFormat:@"%s %s %.2f", times.length == 0 ? "" : ",", f->name, lookAtOwn(f)];
        }
    }
    printf("wide colours, ms of the processor for a picture of 1000 x 125 that has changed:%s\n", times.UTF8String);
    fflush(stdout);
    return formats;
}

/// A few pixels of the texture are read, for which all of it has to be in the GPU's own order. Nanoseconds; UINT64_MAX: it failed, and that has been said
static uint64_t readsFew(id<MTLTexture> texture, id<MTLComputePipelineState> function)
{
    const struct { uint32_t width, height, words; } how = {64, 4, 64};
    const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    id<MTLCommandBuffer> const buffer = [gQueue commandBuffer];
    id<MTLComputeCommandEncoder> const encoder = [buffer computeCommandEncoder];
    [encoder setComputePipelineState:function];
    [encoder setTexture:texture atIndex:0];
    [encoder setBuffer:gOut offset:0 atIndex:0];
    [encoder setBytes:&how length:sizeof(how) atIndex:1];
    [encoder dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 4, 1)];
    [encoder endEncoding];
    [buffer commit];
    [buffer waitUntilCompleted];
    if (buffer.status != MTLCommandBufferStatusCompleted) {
        wrong([NSString stringWithFormat:@"the command buffer failed: %@", buffer.error.localizedDescription]);
        return UINT64_MAX;
    }
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began;
}

/// How long the copies take that a desktop needs most, by this run's way: what a picture takes that has changed, less what it takes when nothing has, the least of six each. By these the driver's prices can be judged
/// (BroadcomV3D71Together.m, kBringCell and what stands before it). The processor writes the surfaces, as a browser does that decodes a film
static void tellTimes(void)
{
    static const struct { const char *name; uint16_t format, width, height; BOOL uncached; } kinds[] = {
        {"a film's brightness, 1920 x 1080", 10, 1920, 1080, NO}, {"its colours, 960 x 540", 30, 960, 540, NO}, {"1024 x 512", 80, 1024, 512, NO}, {"1920 x 1080", 80, 1920, 1080, NO},
        {"2560 x 1440", 80, 2560, 1440, NO}, {"3840 x 1024", 80, 3840, 1024, NO}, {"3840 x 2160", 80, 3840, 2160, NO}, {"3840 x 2160 without the caches", 80, 3840, 2160, YES},
    };
    NSMutableString *const times = [NSMutableString string];
    for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); k++) {
        @autoreleasepool {
            const struct SurfaceFormat *const f = surfaceFormat(kinds[k].format);
            const NSUInteger width = kinds[k].width, height = kinds[k].height, row = width * f->bytes;
            snprintf(gNow, sizeof(gNow), "times: %s", kinds[k].name);
            NSMutableDictionary *const how = [@{(id)kIOSurfaceWidth: @(width), (id)kIOSurfaceHeight: @(height), (id)kIOSurfaceBytesPerElement: @(f->bytes), (id)kIOSurfaceBytesPerRow: @(row),
                                                (id)kIOSurfaceAllocSize: @(row * height), (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA')} mutableCopy];
            if (kinds[k].uncached) {
                how[(id)kIOSurfaceCacheMode] = @(kIOMapWriteCombineCache);
            }
            const IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)how);
            MTLTextureDescriptor *const d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:(MTLPixelFormat)f->number width:width height:height mipmapped:NO];
            d.usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
            d.storageMode = MTLStorageModeShared;
            id<MTLTexture> const texture = surface != NULL ? [gDevice newTextureWithDescriptor:d iosurface:surface plane:0] : nil;
            id<MTLTexture> const whole = [texture newTextureViewWithPixelFormat:f->bytes == 1 ? MTLPixelFormatR8Uint : f->bytes == 2 ? MTLPixelFormatR16Uint : MTLPixelFormatR32Uint];
            uint64_t least[2] = {UINT64_MAX, UINT64_MAX};
            for (int round = 0; round < 6 && whole != nil; round++) {
                IOSurfaceLock(surface, 0, NULL);
                memcpy(IOSurfaceGetBaseAddress(surface), newBits(), row * height);
                IOSurfaceUnlock(surface, 0, NULL);
                for (int again = 0; again < 2; again++) {
                    least[again] = MIN(least[again], readsFew(whole, gReads[f->bytes / 2]));
                }
            }
            if (whole == nil) {
                wrong(@"there is no such texture");
            }
            [times appendFormat:@"%s %s: %.2f", times.length == 0 ? "" : ",", kinds[k].name, least[1] >= least[0] ? 0 : (double)(least[0] - least[1]) / 1e6];
            if (surface != NULL) {
                CFRelease(surface);
            }
        }
    }
    printf("ms %s for a picture that has changed:%s\n", gByGPU ? "of the GPU" : "of the processor", times.UTF8String);
    fflush(stdout);
}

/// How many formats there were
static unsigned lookAtAll(BOOL few)
{
    // the last but one: a few pixels across or down, where a copy has other orders of pixels than in a large picture
    static const uint16_t sizes[][2] = {{1000, 130}, {333, 777}, {257, 321}, {65, 1100}, {1500, 3}, {13, 1500}, {7, 1500}, {3, 1500}, {1283, 721}}, small[1][2] = {{449, 65}};
    const uint16_t(*const of)[2] = few ? small : sizes;
    const size_t count = few ? 1 : sizeof(sizes) / sizeof(sizes[0]);
    unsigned formats = 0;
    for (size_t i = 0; i < kSurfaceFormatCount; i++) {
        const struct SurfaceFormat *const f = &kSurfaceFormats[i];
        if (f->converted != 0 || !isFormat(f->number)) {
            continue; // the processor makes other pixels of these: lookAtWide()
        }
        formats++;
        for (size_t k = 0; k <= count; k++) {
            @autoreleasepool {
                const BOOL odd = k == count; // once more, with lines that begin at no pixel's place: these are the processor's
                const NSUInteger width = of[k % count][0], height = of[k % count][1], line = width * f->bytes;
                const NSUInteger rows[4] = {line, line + f->bytes, line + 7 * f->bytes, (line + 63) / 64 * 64 + 64}; // no room behind the lines, a pixel's, seven pixels', and as Metal has it
                if (!odd || f->bytes > 1) {
                    lookOnce(f, surfaceOf(width, height, f->bytes, odd ? line + 1 : rows[(k + i) % 4]), width, height);
                }
            }
        }
        @autoreleasepool {
            lookAtRows(f, of[0][0], of[0][1]);
        }
    }
    // The planes of films of 8 and of 10 bits, as a decoder has them. The first film a second time, with colours that begin where the GPU does not copy
    static const uint16_t films[][2] = {{898, 130}, {898, 130}, {1920, 1080}, {3840, 2160}};
    for (size_t k = 0; k < (few ? 2 : 4); k++) {
        for (uint32_t bytes = 1; bytes <= 2; bytes++) {
            @autoreleasepool {
                const NSUInteger width = films[k][0], height = films[k][1];
                const IOSurfaceRef film = planesOf(bytes == 1 ? '420v' : 'x420', width, height, bytes, 0, width / 2, height / 2, 2 * bytes, 0, k == 1 ? 2 * bytes : 64);
                look(surfaceFormat(bytes == 1 ? MTLPixelFormatR8Unorm : MTLPixelFormatR16Unorm), film, 0, width, height);
                look(surfaceFormat(bytes == 1 ? MTLPixelFormatRG8Unorm : MTLPixelFormatRG16Unorm), film, film != NULL, width / 2, height / 2);
                if (film != NULL) {
                    CFRelease(film);
                }
            }
        }
    }
    // A whole screen
    static const MTLPixelFormat screens[] = {MTLPixelFormatR8Unorm, MTLPixelFormatRG8Unorm, MTLPixelFormatBGRA8Unorm, MTLPixelFormatBGRA8Unorm_sRGB, MTLPixelFormatBGR10A2Unorm};
    for (size_t k = 0; k < (few ? 0 : sizeof(screens) / sizeof(screens[0])); k++) {
        @autoreleasepool {
            const struct SurfaceFormat *const f = surfaceFormat(screens[k]);
            lookOnce(f, surfaceOf(3840, 2160, f->bytes, 3840 * f->bytes), 3840, 2160);
            lookAtRows(f, 3840, 2160);
        }
    }
    return formats;
}

/// What the plug-in calls itself in the log, as "plug-in 64 (f1e0801)"
static NSString *version(void)
{
    const int image = driversImage();
    unsigned long bytes = 0;
    const uint8_t *const texts = image < 0 ? NULL : getsectiondata((const struct mach_header_64 *)_dyld_get_image_header((uint32_t)image), "__TEXT", "__cstring", &bytes);
    NSString *const all = texts != NULL ? [[NSString alloc] initWithBytes:texts length:bytes encoding:NSISOLatin1StringEncoding] : @"";
    const NSRange at = [all rangeOfString:@"plug-in [0-9]+( \\([0-9a-f]+( with changes)?\\))?" options:NSRegularExpressionSearch];
    return at.location != NSNotFound ? [all substringWithRange:at] : @"a plug-in that does not say which";
}

/// The program that looks, with V3DFILL as it is. 0: all is right
static int looks(BOOL few)
{
    static const int signals[] = {SIGALRM, SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE};
    for (size_t k = 0; k < sizeof(signals) / sizeof(signals[0]); k++) {
        signal(signals[k], isEnded);
    }
    const char *const way = getenv("V3DFILL") ?: "";
    gByGPU = atoi(way) != 0;
    strlcpy(gNow, "before the first picture", sizeof(gNow));
    const char *const seconds = getenv("FILLSECONDS");
    alarm(seconds != NULL && atoi(seconds) > 0 ? (unsigned)atoi(seconds) : 120); // (for a GPU that hangs: it is meant to take a few seconds)
    const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    gDevice = MTLCreateSystemDefaultDevice();
    if (![gDevice.name containsString:@"V3D"]) { // nothing is asked of another GPU
        wrong([NSString stringWithFormat:@"Metal's default device is %@, and no V3D", gDevice.name]);
        return 2;
    }
    if (gByGPU) {
        printf("%s, %s\n", gDevice.name.UTF8String, version().UTF8String);
    }
    if (driverTells("BroadcomV3D71TogetherCounts") == NULL) {
        wrong(@"this driver does not tell who made a copy");
        return 2;
    }
    unsigned long bytes = 0;
    const uint8_t *const functions = getsectiondata(&_mh_execute_header, "__TEXT", "__metallib", &bytes);
    NSError *error = nil;
    id<MTLLibrary> const library = functions != NULL ? [gDevice newLibraryWithData:dispatch_data_create(functions, bytes, NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT) error:&error] : nil;
    for (int k = 0; k < 6; k++) {
        NSString *const name = k == 5 ? @"halves" : [NSString stringWithFormat:@"bytes%d", 1 << k];
        id<MTLFunction> const function = [library newFunctionWithName:name];
        gReads[k] = function != nil ? [gDevice newComputePipelineStateWithFunction:function error:&error] : nil;
        if (gReads[k] == nil) {
            wrong([NSString stringWithFormat:@"no function %@: %@", name, error.localizedDescription ?: @"it is not in this program"]);
            return 2;
        }
    }
    gQueue = [gDevice newCommandQueue];
    gOut = [gDevice newBufferWithLength:kMostBytes options:MTLResourceStorageModeShared];
    gBits = malloc(kMostBytes + kShift);
    if (gQueue == nil || gOut == nil || gBits == NULL) {
        wrong(@"there is no memory for this program");
        return 2;
    }
    fill(gBits, kMostBytes + kShift);
    unsigned formats = lookAtAll(few);
    formats += gByGPU ? 0 : lookAtWide(few);
    if (!few) {
        tellTimes();
    }
    printf("V3DFILL=%s: %u pictures of %u formats, %u copied by the GPU, which was to copy %u; %u wrong; %.1f s\n", way, gPictures, formats, gCopied, gMeant, gWrong,
           (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1e9);
    fflush(stdout);
    if (gWrong == 0 && (formats == 0 || (gByGPU && gCopied == 0))) {
        strlcpy(gNow, "all of it", sizeof(gNow));
        wrong(@"nothing was tried");
    }
    return gWrong != 0;
}

/// The kext's count of jobs that failed, of all programs. -1: there is no such kext. (All properties are asked for: for one alone macOS does not have the kext bring its numbers up to date)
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

struct Run {
    const char *way;       // V3DFILL
    char first[800];       // what was wrong first; empty: nothing
    unsigned pictures, copied;
};

/// This program once more, with its lines passed on. NO: it did not end well
static BOOL runs(const char *path, struct Run *run, BOOL few)
{
    int ends[2];
    posix_spawn_file_actions_t actions;
    if (pipe(ends) != 0 || posix_spawn_file_actions_init(&actions) != 0) {
        strlcpy(run->first, "no second program", sizeof(run->first));
        return NO;
    }
    posix_spawn_file_actions_adddup2(&actions, ends[1], STDOUT_FILENO);
    posix_spawn_file_actions_addclose(&actions, ends[0]);
    posix_spawn_file_actions_addclose(&actions, ends[1]);
    setenv("V3DFILL", run->way, 1);
    char *const arguments[] = {(char *)path, "looks", few ? "few" : NULL, NULL};
    pid_t child = 0;
    const int spawned = posix_spawn(&child, path, &actions, NULL, arguments, environ);
    posix_spawn_file_actions_destroy(&actions);
    close(ends[1]);
    FILE *const from = fdopen(ends[0], "r");
    char *line = NULL;
    size_t room = 0;
    while (spawned == 0 && from != NULL && getline(&line, &room, from) > 0) {
        fputs(line, stdout);
        fflush(stdout);
        if (run->first[0] == 0 && strncmp(line, "WRONG: ", 7) == 0) {
            strlcpy(run->first, line + 7, sizeof(run->first));
            run->first[strcspn(run->first, "\n")] = 0;
        }
        sscanf(line, "V3DFILL=%*[^:]: %u pictures of %*u formats, %u copied", &run->pictures, &run->copied);
    }
    free(line);
    if (from != NULL) {
        fclose(from);
    }
    int status = 0;
    if (spawned != 0 || waitpid(child, &status, 0) != child || !WIFEXITED(status) || (WEXITSTATUS(status) != 0) != (run->first[0] != 0)) {
        if (run->first[0] == 0) {
            snprintf(run->first, sizeof(run->first), "the run with V3DFILL=%s %s %d", run->way, spawned != 0 ? "did not start:" : WIFSIGNALED(status) ? "was ended by signal" : "ended with",
                     spawned != 0 ? spawned : WIFSIGNALED(status) ? WTERMSIG(status) : WEXITSTATUS(status));
        }
    }
    return run->first[0] == 0;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        BOOL few = NO, child = NO;
        for (int i = 1; i < argc; i++) {
            few |= strcmp(argv[i], "few") == 0;
            child |= strcmp(argv[i], "looks") == 0; // (what this program says to itself)
        }
        if (argc != 1 + few + child) {
            fprintf(stderr, "fillonpi [few]\n");
            return 2;
        }
        if (child) {
            return looks(few);
        }
        char path[4096];
        uint32_t room = sizeof(path);
        if (_NSGetExecutablePath(path, &room) != 0) {
            fprintf(stderr, "fillonpi: its own path is too long\n");
            return 2;
        }
        printf("fillonpi: what another program wrote into a surface, and what a function gets of it\n");
        fflush(stdout);
        const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        const int64_t before = failedJobs();
        struct Run all[2] = {{.way = "2"}, {.way = "0"}};
        BOOL right = runs(path, &all[0], few);
        right &= runs(path, &all[1], few);
        usleep(1100000); // the kext brings its numbers up to date once a second at most
        const int64_t after = failedJobs();
        if (before < 0 && after < 0) {
            printf("V3DFailedJobs: there is no such kext here\n");
        } else {
            printf("V3DFailedJobs: %lld before, %lld after\n", before, after);
        }
        const double seconds = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1e9;
        if (right && before == after) {
            printf("RIGHT: every byte of %u pictures, %u of them copied by the GPU and %u by the processor; %.0f s\n", all[0].pictures + all[1].pictures, all[0].copied + all[1].copied,
                   all[0].pictures + all[1].pictures - all[0].copied - all[1].copied, seconds);
            return 0;
        }
        if (right) {
            snprintf(all[0].first, sizeof(all[0].first), "all bytes are right, but V3DFailedJobs went from %lld to %lld: a job of this program's or of another's failed", before, after);
        }
        printf("WRONG: %s\n", all[0].first[0] != 0 ? all[0].first : all[1].first);
        return 1;
    }
}
