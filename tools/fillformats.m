// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// fillformats <file for the sums> [few | film]: what another program wrote into a surface, in the copy that the GPU samples, for every pixel format that a texture of a surface may have: the copy has to
// have the surface's own bytes in the GPU's order of pixels, and the surface has to stay as it was. Random bits, with numbers that are none, zeros with a sign and the like in each third place;
// sizes that are no multiple of a tile's, pictures of a few pixels across or down, lines with an odd room behind them, and the planes of films. It says who made each copy, the V3D or the
// processor, and that has to be who is meant to: a pass that failed is a fault, though the processor then makes the copy and it is right. Then the same for textures of the program's own whose copies note what they lack (-makesRight:of:), whole and in part.
// `few`: one size alone. `film`: the planes of films, by the driver's own limit, without V3DFILL.  tools/fillformats.sh runs it with the GPU in software, with V3DFILL=0 and without, and compares the sums.
#import <CommonCrypto/CommonDigest.h>
#import "BroadcomV3D71Tiling.h"
#import "fillformats.h"

unsigned softJobs(void);

@interface NSObject (WhatThisLooksAt)
- (id)sampled:(void *)sampled;
- (BOOL)updateSampled;
- (BOOL)oldIsLacking;
- (id)sampledMemory;
@end

static id<MTLDevice> gDevice;
static FILE *gSums;
static NSUInteger gLeast; // from so many bytes on the GPU copies a surface; 0: never
static int gFailed, gTried, gByGPU, gRightByGPU;
static unsigned gTilings;

static uint32_t bytesOf(NSUInteger format)
{
    const struct SurfaceFormat *const f = surfaceFormat(format);
    return f != NULL ? f->bytes : 0;
}

static uint32_t convertedTo(NSUInteger format)
{
    const struct SurfaceFormat *const f = surfaceFormat(format);
    return f != NULL ? f->converted : 0;
}

static void failed(NSString *what)
{
    if (gFailed++ < 40) {
        printf("FAILED: %s\n", what.UTF8String);
    }
}

/// How many copies the processor has made since the program began as the GPU's pass for them had failed, by the driver's own count
static uint64_t madeInstead(void)
{
    static Tells tell;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tell = driverTells("BroadcomV3D71RestCounts");
    });
    uint64_t counts[3] = {0};
    if (tell == NULL) {
        failed(@"the driver has no BroadcomV3D71RestCounts");
    } else {
        tell(counts);
    }
    return counts[1];
}

/// Has the copy made. By how many passes of the GPU's; one that failed is told and does not count: the processor makes the copy then, and it is right
static unsigned makes(id<MTLTexture> t, NSString *called)
{
    const unsigned before = softJobs();
    const uint64_t instead = madeInstead();
    [(id)t updateSampled];
    if (madeInstead() != instead) {
        failed([called stringByAppendingString:@": a pass of the GPU's failed, and the processor made the copy"]);
        return 0;
    }
    return softJobs() - before;
}

/// The copy's pixels line after line, and its sum into the file. Nil: there is no copy
static NSData *copied(id<MTLTexture> t, uint32_t pixelBytes, NSString *called)
{
    struct BroadcomV3D71Miptree tree;
    id memory = [(id)t sampledMemory];
    if (memory == nil || !BroadcomV3D71MiptreeMake((uint32_t)t.width, (uint32_t)t.height, 1, 1, 1, NO, (struct BroadcomV3D71Block){pixelBytes, 1, 1}, &tree) || tree.bytes > [memory length]) {
        return nil;
    }
    NSMutableData *lines = [NSMutableData dataWithLength:t.width * t.height * pixelBytes];
    BroadcomV3D71Untile(&tree, 0, 0, 0, (const uint8_t *)[(id<MTLBuffer>)memory contents], lines.mutableBytes, t.width * pixelBytes);
    uint8_t sum[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(lines.bytes, (CC_LONG)lines.length, sum);
    fprintf(gSums, "%s, order %d: ", called.UTF8String, (int)tree.level[0].tiling);
    for (int i = 0; i < 16; i++) {
        fprintf(gSums, "%02x", sum[i]);
    }
    fputc('\n', gSums);
    gTilings |= 1u << tree.level[0].tiling;
    return lines;
}

/// How many bytes of the copy are not the lines'
static NSUInteger others(NSData *copy, const uint8_t *lines, NSUInteger row, NSUInteger line, NSUInteger height)
{
    NSUInteger n = 0;
    for (NSUInteger y = 0; y < height; y++) {
        const uint8_t *a = (const uint8_t *)copy.bytes + y * line, *b = lines + y * row;
        const NSUInteger looked = memcmp(a, b, line) == 0 ? 0 : line;
        for (NSUInteger x = 0; x < looked; x++) {
            n += a[x] != b[x];
        }
    }
    return n;
}

/// A texture of this format of a surface that another program wrote, twice. NO: there is none
static BOOL ofSurface(NSUInteger format, IOSurfaceRef surface, NSUInteger plane, NSUInteger width, NSUInteger height, BOOL *byGPU)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.pixelFormat = (MTLPixelFormat)format;
    d.width = width;
    d.height = height;
    d.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> t = [gDevice newTextureWithDescriptor:d iosurface:surface plane:plane];
    if (t == nil) {
        return NO;
    }
    const uint32_t bytes = bytesOf(format), other = convertedTo(format);
    const NSUInteger row = IOSurfaceGetBytesPerRowOfPlane(surface, plane), all = IOSurfaceGetAllocSize(surface);
    NSString *const called = [NSString stringWithFormat:@"format %lu, %lu x %lu, plane %lu at %lu, lines of %lu bytes", (unsigned long)format, (unsigned long)width, (unsigned long)height, (unsigned long)plane,
                                                        (unsigned long)((uint8_t *)IOSurfaceGetBaseAddressOfPlane(surface, plane) - (uint8_t *)IOSurfaceGetBaseAddress(surface)), (unsigned long)row];
    if (bytes == 0) {
        failed([called stringByAppendingString:@": this test does not know the format"]);
        return YES;
    }
    const BOOL should = gLeast != 0 && width * height * bytes >= gLeast && other == 0 && isForGPU(surface, plane, width, height, bytes);
    for (int round = 0; round < 2; round++) {
        IOSurfaceLock(surface, 0, NULL);
        fill(IOSurfaceGetBaseAddress(surface), all);
        IOSurfaceUnlock(surface, 0, NULL);
        NSData *const was = [NSData dataWithBytes:IOSurfaceGetBaseAddress(surface) length:all];
        uint32_t record[64] = {0};
        gTried++;
        if ([(id)t sampled:record] == nil) {
            failed([called stringByAppendingString:@": nothing to sample"]);
            continue;
        }
        const unsigned jobs = makes(t, called);
        gByGPU += jobs != 0;
        *byGPU |= jobs != 0;
        if (jobs != (should ? 1 : 0)) {
            failed([NSString stringWithFormat:@"%@: %u jobs of the GPU's for the copy", called, jobs]);
        }
        NSData *const copy = copied(t, other ?: bytes, called);
        const NSUInteger n = copy == nil ? 1 : other != 0 ? 0 : others(copy, (const uint8_t *)IOSurfaceGetBaseAddressOfPlane(surface, plane), row, width * bytes, height);
        if (n != 0) {
            failed([NSString stringWithFormat:@"%@: %lu bytes of the copy are not the surface's, by %s", called, (unsigned long)n, jobs != 0 ? "the GPU" : "the processor"]);
        }
        if (memcmp(was.bytes, IOSurfaceGetBaseAddress(surface), all) != 0) {
            failed([called stringByAppendingString:@": the surface itself is another"]);
        }
    }
    return YES;
}

/// A texture of the program's own, whose copy notes what it lacks: written whole, then in part
static void ofItsOwn(NSUInteger format, NSUInteger width, NSUInteger height)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.pixelFormat = (MTLPixelFormat)format;
    d.width = width;
    d.height = height;
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
    const uint32_t bytes = bytesOf(format);
    const NSUInteger row = width * bytes;
    NSString *const called = [NSString stringWithFormat:@"a texture of its own, format %lu, %lu x %lu", (unsigned long)format, (unsigned long)width, (unsigned long)height];
    uint32_t record[64] = {0};
    if (t == nil || [(id)t sampled:record] == nil) {
        failed([called stringByAppendingString:@": there is none"]);
        return;
    }
    [(id)t updateSampled];
    if (![(id)t oldIsLacking]) {
        failed([called stringByAppendingString:@": it does not note what it lacks"]);
        return;
    }
    NSMutableData *const right = [NSMutableData dataWithLength:row * height];
    for (int round = 0; round < 2; round++) {
        const MTLRegion r = round == 0 ? MTLRegionMake2D(0, 0, width, height) : MTLRegionMake2D(37, 41, width - 90, height - 50);
        NSMutableData *const new = [NSMutableData dataWithLength:row * r.size.height];
        fill(new.mutableBytes, new.length);
        [t replaceRegion:r mipmapLevel:0 withBytes:new.bytes bytesPerRow:row];
        for (NSUInteger y = 0; y < r.size.height; y++) {
            memcpy((uint8_t *)right.mutableBytes + (r.origin.y + y) * row + r.origin.x * bytes, (const uint8_t *)new.bytes + y * row, r.size.width * bytes);
        }
        gTried++;
        [(id)t sampled:record];
        const unsigned jobs = makes(t, called);
        gRightByGPU += jobs != 0;
        if (jobs != 1) {
            failed([NSString stringWithFormat:@"%@: %u jobs of the GPU's for the copy", called, jobs]);
        }
        NSData *const copy = copied(t, bytes, called);
        const NSUInteger n = copy == nil ? 1 : others(copy, right.bytes, row, row, height);
        if (n != 0) {
            failed([NSString stringWithFormat:@"%@: %lu bytes of the copy are not the texture's, by %s", called, (unsigned long)n, jobs != 0 ? "the GPU" : "the processor"]);
        }
    }
}

/// The same without such notes, as most of them are: what the program writes into its rows (tools/fillformats.sh sets V3DSTRAIGHT=0, or a whole picture would go past them) is copied by the GPU like another program's, if
/// it is large enough: at first, though it was written in two halves, and when all of it is written again. But if only a part is new the processor copies that
static void ofItsRows(NSUInteger format, NSUInteger width, NSUInteger height)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.pixelFormat = (MTLPixelFormat)format;
    d.width = width;
    d.height = height;
    d.usage = MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
    const uint32_t bytes = bytesOf(format);
    const NSUInteger row = width * bytes;
    NSString *const called = [NSString stringWithFormat:@"a texture by its rows, format %lu, %lu x %lu", (unsigned long)format, (unsigned long)width, (unsigned long)height];
    const BOOL large = gLeast != 0 && row * height >= gLeast && (width + 63) / 64 * ((height + 63) / 64) >= 14;
    NSMutableData *const right = [NSMutableData dataWithLength:row * height];
    uint8_t *const all = right.mutableBytes;
    for (int round = 0; round < 3; round++) {
        const NSUInteger from = round == 2 ? height / 3 : 0, lines = round == 2 ? MAX(height / 3, 1u) : height;
        fill(all + from * row, lines * row);
        for (NSUInteger y = from, more = round == 0 ? (height + 1) / 2 : lines; y < from + lines; y += more) {
            [t replaceRegion:MTLRegionMake2D(0, y, width, MIN(more, from + lines - y)) mipmapLevel:0 withBytes:all + y * row bytesPerRow:row];
        }
        uint32_t record[64] = {0};
        if (t == nil || [(id)t sampled:record] == nil) {
            failed([called stringByAppendingString:@": there is none"]);
            return;
        }
        gTried++;
        const unsigned jobs = makes(t, called);
        gRightByGPU += jobs != 0;
        if (jobs != (large && round < 2)) {
            failed([NSString stringWithFormat:@"%@, %s: %u jobs of the GPU's, and the %s was to make the copy", called, round == 0 ? "in two halves" : round == 1 ? "all at once" : "a part", jobs,
                                              large && round < 2 ? "GPU" : "processor"]);
        }
        NSData *const copy = copied(t, bytes, called);
        const NSUInteger n = copy == nil ? 1 : others(copy, all, row, row, height);
        if (n != 0) {
            failed([NSString stringWithFormat:@"%@: %lu bytes of the copy are not the texture's, by %s", called, (unsigned long)n, jobs != 0 ? "the GPU" : "the processor"]);
        }
    }
}

/// Without V3DFILL, as it comes: both planes of a film of 1920 x 1080 are the GPU's, of 8 bits and of 10. (The colours of 8 bits are 960 x 540 pixels of two bytes, the smallest of them.) Of a film of 1280 x 720 all
/// but the colours of 8 bits are; and a picture of the driver's limit is, and one a column smaller is not
static int ofFilms(void)
{
    static const uint16_t sizes[][2] = {{1920, 1080}, {1280, 720}};
    for (int k = 0; k < 4; k++) {
        @autoreleasepool {
            const uint32_t bytes = 1 + k % 2;
            const NSUInteger width = sizes[k / 2][0], height = sizes[k / 2][1];
            const IOSurfaceRef surface = planesOf(bytes == 1 ? '420v' : 'x420', width, height, bytes, 0, width / 2, height / 2, 2 * bytes, 0, 64);
            BOOL bright = NO, colours = NO;
            if (surface == NULL || !ofSurface(bytes == 1 ? MTLPixelFormatR8Unorm : MTLPixelFormatR16Unorm, surface, 0, width, height, &bright)
                || !ofSurface(bytes == 1 ? MTLPixelFormatRG8Unorm : MTLPixelFormatRG16Unorm, surface, 1, width / 2, height / 2, &colours)) {
                failed(@"no textures of a film's planes");
            }
            printf("a film of %lu x %lu, %u bits: the %s copies the brightness, the %s the colours\n", (unsigned long)width, (unsigned long)height, 6 + 2 * bytes, bright ? "GPU" : "processor",
                   colours ? "GPU" : "processor");
            if (width == 1920 && !(bright && colours)) {
                failed([NSString stringWithFormat:@"a film of 1920 x 1080 and %u bits: a plane is the processor's", 6 + 2 * bytes]);
            }
            if (surface != NULL) {
                CFRelease(surface);
            }
        }
    }
    for (NSUInteger width = 512; width >= 511; width--) {
        BOOL byGPU = NO;
        const IOSurfaceRef surface = surfaceOf(width, 256, 4, 2048);
        if (surface == NULL || !ofSurface(MTLPixelFormatBGRA8Unorm, surface, 0, width, 256, &byGPU) || byGPU != (width == 512)) {
            failed([NSString stringWithFormat:@"a picture of %lu x 256 is on the wrong side of the limit", (unsigned long)width]);
        }
        if (surface != NULL) {
            CFRelease(surface);
        }
    }
    fclose(gSums);
    printf(gFailed == 0 ? "fillformats: ok\n" : "fillformats: FAILED: %d\n", gFailed);
    return gFailed != 0;
}

int main(int argc, char **argv)
{
    const BOOL few = argc > 2 && strcmp(argv[2], "few") == 0, film = argc > 2 && strcmp(argv[2], "film") == 0;
    gSums = argc > 1 ? fopen(argv[1], "w") : NULL;
    if (gSums == NULL) {
        fprintf(stderr, "fillformats <file for the sums> [few | film]\n");
        return 2;
    }
    setvbuf(stdout, NULL, _IOLBF, 0);
    const char *const said = getenv("V3DFILL");
    gLeast = said == NULL || atol(said) == 1 ? 1 << 19 : (NSUInteger)atol(said); // (the driver's own limit: fillsLeast() in BroadcomV3D71Texture.m)
    gDevice = MTLCreateSystemDefaultDevice();
    printf("on %s\n", gDevice.name.UTF8String);
    if (film) {
        return ofFilms();
    }
    // the last ones: a few pixels across or down, where the copy has other orders than UIF
    static const NSUInteger sizes[][2] = {{1000, 130}, {333, 777}, {257, 321}, {65, 1100}, {1500, 3}, {13, 1500}, {7, 1500}, {3, 1500}};
    NSMutableArray<NSNumber *> *const formats = [NSMutableArray array], *const moved = [NSMutableArray array], *const stay = [NSMutableArray array], *const none = [NSMutableArray array];
    int noPlace = 0, has = 0;
    for (NSUInteger format = 1; format < 1024; format++) {
        if (!isFormat(format)) {
            if (bytesOf(format) != 0) {
                [none addObject:@(format)];
                if (isInHeader(format)) {
                    failed([NSString stringWithFormat:@"format %lu: Metal is said not to have it", (unsigned long)format]);
                }
            }
            continue;
        }
        has++;
        BOOL any = NO, byGPU = NO;
        for (NSUInteger k = 0; k < (few ? 1 : sizeof(sizes) / sizeof(sizes[0])); k++) {
            @autoreleasepool {
                const NSUInteger width = sizes[k][0], height = sizes[k][1];
                const uint32_t bytes = bytesOf(format) ?: 16;
                // no room behind the lines; a pixel's; seven pixels'; one byte's, which is no pixel's place; as Metal's own are
                const NSUInteger rows[] = {width * bytes, (width + 1) * bytes, (width + 7) * bytes, width * bytes + 1, (width * bytes + 63) / 64 * 64 + 64};
                for (NSUInteger i = 0; i < 5; i++) {
                    if ((k > 1 && i != k % 5) || (bytesOf(format) == 0 && k + i != 0)) {
                        continue; // all kinds of lines at two sizes, one at each of the others; and a format that is not known to have a texture of a surface is tried once
                    }
                    const IOSurfaceRef surface = surfaceOf(width, height, bytes, rows[i]);
                    if (surface == NULL || (i == 3 && bytes == 1)) {
                        if (surface != NULL) CFRelease(surface);
                        continue;
                    }
                    const BOOL is = ofSurface(format, surface, 0, width, height, &byGPU);
                    any |= is;
                    noPlace += is && IOSurfaceGetBytesPerRow(surface) % bytes != 0;
                    CFRelease(surface);
                }
            }
        }
        // whole films, and ten bits with the alpha apart
        if (bytesOf(format) != 0 && !any) {
            @autoreleasepool {
                const uint32_t bytes = bytesOf(format);
                const IOSurfaceRef surface = format >= 550 ? planesOf('b3a8', 1000, 130, 4, 5, 1000, 130, 1, 3, 64) : planesOf(bytes == 1 ? '420v' : 'x420', 1000, 130, bytes, 5, 1000, 130, 2 * bytes, 3, 64);
                any = surface != NULL && ofSurface(format, surface, 0, 1000, 130, &byGPU);
                if (surface != NULL) CFRelease(surface);
            }
        }
        if (any) {
            [byGPU ? moved : stay addObject:@(format)];
            if (convertedTo(format) == 0) {
                [formats addObject:@(format)];
            }
        } else if (bytesOf(format) != 0) {
            failed([NSString stringWithFormat:@"format %lu: no texture of a surface", (unsigned long)format]);
        }
    }
    // The planes of films, as a decoder has them
    for (int way = 0; way < 4; way++) { // the colours at a multiple of 64 bytes, where the GPU takes them, and at one of their own size alone
        @autoreleasepool {
            BOOL byGPU = NO;
            const BOOL ten = way % 2 != 0;
            const uint32_t bytes = ten ? 2 : 1;
            const IOSurfaceRef film = planesOf(ten ? 'x420' : '420v', 1910, 1070, bytes, 5, 955, 535, 2 * bytes, 3, way < 2 ? 64 : 2 * bytes);
            const BOOL one = film != NULL && ofSurface(ten ? MTLPixelFormatR16Unorm : MTLPixelFormatR8Unorm, film, 0, 1910, 1070, &byGPU);
            const BOOL two = film != NULL && ofSurface(ten ? MTLPixelFormatRG16Unorm : MTLPixelFormatRG8Unorm, film, 1, 955, 535, &byGPU);
            if (!one || !two) {
                failed(@"no textures of a film's planes");
            }
            if (film != NULL) CFRelease(film);
        }
    }
    // A screen, of each size of pixels
    static const MTLPixelFormat large[] = {MTLPixelFormatR8Unorm, MTLPixelFormatR16Unorm, MTLPixelFormatBGRA8Unorm_sRGB, MTLPixelFormatBGR10A2Unorm, MTLPixelFormatRGBA16Unorm, MTLPixelFormatRGBA32Float};
    for (NSUInteger k = 0; k < (few ? 0 : sizeof(large) / sizeof(large[0])); k++) {
        @autoreleasepool {
            BOOL byGPU = NO;
            const uint32_t bytes = bytesOf(large[k]);
            const IOSurfaceRef screen = surfaceOf(3840, 2160, bytes, 3840 * bytes);
            if (screen == NULL || !ofSurface(large[k], screen, 0, 3840, 2160, &byGPU)) {
                failed(@"no texture of a screen");
            }
            if (screen != NULL) CFRelease(screen);
        }
    }
    const int surfaces = gTried;
    for (NSNumber *format in formats) {
        for (NSUInteger k = 0; k < (few ? 1 : 3); k++) {
            @autoreleasepool {
                ofItsOwn(format.unsignedIntegerValue, sizes[k][0], sizes[k][1]);
                ofItsRows(format.unsignedIntegerValue, sizes[k][0], sizes[k][1]);
            }
        }
    }
    fclose(gSums);
    printf("Metal has %d formats here%s%s\n", has, none.count != 0 ? ", and not " : "", [none componentsJoinedByString:@" "].UTF8String);
    printf("by the GPU, %lu formats: %s\n", (unsigned long)moved.count, [moved componentsJoinedByString:@" "].UTF8String);
    printf("by the processor, %lu formats: %s\n", (unsigned long)stay.count, [stay componentsJoinedByString:@" "].UTF8String);
    printf("surfaces: %d copies, %d by the GPU, %d textures with lines that begin at no pixel's place; textures of their own: %d copies, %d by the GPU; orders of pixels seen: %x\n", surfaces, gByGPU, noPlace,
           gTried - surfaces, gRightByGPU, gTilings);
    if (formats.count == 0) {
        failed(@"nothing was tried");
    }
    printf(gFailed == 0 ? "fillformats: ok\n" : "fillformats: FAILED: %d\n", gFailed);
    return gFailed != 0;
}
