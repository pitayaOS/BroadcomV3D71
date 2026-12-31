// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  films.m
//
//  films <films.metallib> <folder> [beside]: films as a compositor draws them (tools/films.metal), whose matrices and curves are numbers in buffers, into <folder>/<case>-<picture>.raw, with
//  the device that tools/programs/pretend.m gives. The driver makes programs for numbers that come again (BroadcomV3D71KnownDraws.h): no picture may be another for it, whoever
//  writes these numbers and when. The pass loads a picture that all of it is drawn over, so that a load left out where it must not be shows.
//  "beside": into a large picture of which little is drawn, one after the other, so that the driver itself decides when to make such a program.
//  CASES="late last": these alone.
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

enum { kWide = 208, kHigh = 120, kPictures = 3, kRing = 65536 };
struct Matrix { float red[3], green[3], blue[3], add[3]; };
struct Curve { float until[4], slope[4], start[4], scale[4], shift[4], power[4], add[4]; };
struct Film { struct Matrix yuv; struct Curve toLight; struct Matrix screen; struct Curve toScreen; };
struct Glass { float size[2], depth, width, power, spread, lift; __fp16 gain; uint16_t gap0; __fp16 red[3]; uint16_t gap1; __fp16 green[3]; uint16_t gap2; __fp16 blue[3]; uint16_t gap3; __fp16 tint[4], soft[2]; };
_Static_assert(sizeof(struct Glass) == 68, "as tools/films.metal has it");

static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLLibrary> gLibrary;

static struct Curve curve(float until, float slope, float scale, float shift, float power, float add)
{
    struct Curve c;
    for (int i = 0; i < 4; i++) {
        c.until[i] = until; c.slope[i] = slope; c.start[i] = 0; c.scale[i] = scale; c.shift[i] = shift; c.power[i] = power; c.add[i] = add;
    }
    return c;
}

/// `kind` 0: BT.709 of 16 to 235 for a screen with sRGB's curve and other colours; the others: each number another
static struct Film numbers(int kind)
{
    const float some = 0.02f * (float)kind;
    struct Film f = {.yuv = {{1.1644f, 1.1644f, 1.1644f}, {0, -0.2132f - some, 2.1124f}, {1.7927f - some, -0.5329f, 0}, {-0.9729f + some, 0.3015f, -1.1334f}},
                     .toLight = curve(0.081f + some, 1 / 4.5f, 1 / 1.099f, 0.099f / 1.099f, 1 / 0.45f + some, 0),
                     .screen = {{0.8225f - some, 0.0332f, 0.0171f}, {0.1774f + some, 0.9669f, 0.0724f}, {0, 0, 0.9108f - some}, {some / 4, 0, 0}},
                     .toScreen = curve(0.0031308f, 12.92f, powf(1.055f, 2.4f), 0, 1 / 2.4f, -0.055f + some / 8)};
    return f;
}

/// Each kind another, and in the gaps between them `rubbish`
static struct Glass glass(int kind, uint16_t rubbish)
{
    const float some = 0.05f * (float)kind;
    const struct Glass g = {.size = {kWide, kHigh}, .depth = -20 + 4 * some, .width = 24, .power = 2, .spread = 1.5f + some, .lift = 0.125f, .gain = (__fp16)(1.1f - some), .gap0 = rubbish,
                            .red = {1.4f, -0.1f, -0.1f}, .gap1 = rubbish, .green = {-0.3f, (__fp16)(1.2f + some), -0.3f}, .gap2 = rubbish, .blue = {-0.1f, -0.1f, 1.4f}, .gap3 = rubbish,
                            .tint = {0.1f, 0.1f, 0.12f, (__fp16)(kind == 2 ? 0 : 0.3f)}, .soft = {0.5f, 0.5f}};
    return g;
}

/// The same for the light on its edge, whose colours stay as they are if `kind` is even
static struct Glass light(int kind)
{
    struct Glass g = glass(kind, 0);
    if (kind % 2 == 0) {
        g.red[0] = g.green[1] = g.blue[2] = 1;
        g.red[1] = g.red[2] = g.green[0] = g.green[2] = g.blue[0] = g.blue[1] = g.tint[3] = 0;
    }
    return g;
}

static id<MTLTexture> plane(MTLPixelFormat format, NSUInteger bytes, NSUInteger wide, NSUInteger high, int number)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:wide height:high mipmapped:NO];
    id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
    NSMutableData *pixels = [NSMutableData dataWithLength:wide * high * bytes];
    uint8_t *p = pixels.mutableBytes;
    uint32_t seed = 77 + (uint32_t)number;
    for (NSUInteger i = 0; i < pixels.length; i++) {
        seed = seed * 1664525 + 1013904223;
        const NSUInteger wave = (i / bytes % wide * 3 + (i / bytes / wide) * 2 + (seed >> 30) + (NSUInteger)number * 40 + i % bytes * 90) % 510;
        p[i] = (uint8_t)(wave < 256 ? wave : 510 - wave);
    }
    [t replaceRegion:MTLRegionMake2D(0, 0, wide, high) mipmapLevel:0 withBytes:p bytesPerRow:wide * bytes];
    return t;
}

static id<MTLRenderPipelineState> pipeline(NSString *vertex, NSString *fragment, BOOL spare, BOOL blends)
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [gLibrary newFunctionWithName:vertex];
    d.fragmentFunction = [gLibrary newFunctionWithName:fragment];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    d.colorAttachments[1].pixelFormat = spare ? MTLPixelFormatRGBA16Float : MTLPixelFormatInvalid;
    d.colorAttachments[0].blendingEnabled = blends;
    d.colorAttachments[0].destinationRGBBlendFactor = d.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    NSError *error = nil;
    id<MTLRenderPipelineState> made = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
    if (made == nil) {
        printf("films: FAILED: no pipeline of %s: %s\n", fragment.UTF8String, error.localizedDescription.UTF8String);
        exit(1);
    }
    return made;
}

static const char *const kCases[] = {"same", "bytes", "ring", "changes", "last", "late", "blit", "private", "two", "two-bytes", "hands", "kinds", "drops", "drops-late", "early", "early-late", "odd", "spare", "glass", "glass-gaps", "glass-changes", "glass-late",
                                     "rim", "rim-changes", "rim-late", "held", "held-changes", "held-late"};

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        if (argc < 3) {
            return 2;
        }
        gDevice = MTLCreateSystemDefaultDevice();
        gQueue = [gDevice newCommandQueue];
        gLibrary = [gDevice newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:NULL];
        const BOOL beside = argc > 3;
        const NSUInteger wide = beside ? 2048 : kWide, high = beside ? 2048 : kHigh;
        [NSFileManager.defaultManager createDirectoryAtPath:@(argv[2]) withIntermediateDirectories:YES attributes:nil error:NULL];
        MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
        s.minFilter = s.magFilter = MTLSamplerMinMagFilterLinear;
        id<MTLSamplerState> sampler = [gDevice newSamplerStateWithDescriptor:s];
        id<MTLTexture> brightness[kPictures], colour[kPictures];
        for (int n = 0; n < kPictures; n++) {
            brightness[n] = plane(MTLPixelFormatR8Unorm, 1, 104, 60, n);
            colour[n] = plane(MTLPixelFormatRG8Unorm, 2, 52, 30, n);
        }
        for (size_t c = 0; c < (beside ? 4 : sizeof(kCases) / sizeof(kCases[0])); c++) @autoreleasepool {
            NSString *name = @(kCases[c]);
            const char *const cases = getenv("CASES");
            if (cases != NULL && ![[@(cases) componentsSeparatedByString:@" "] containsObject:name]) {
                continue;
            }
            BOOL (^is)(NSString *) = ^BOOL(NSString *one) { return [name isEqualToString:one]; };
            const BOOL panes = [name hasPrefix:@"glass"], held = [name hasPrefix:@"held"], rims = held || [name hasPrefix:@"rim"], early = [name hasPrefix:@"early"], drops = early || [name hasPrefix:@"drops"], spare = is(@"spare"), kinds = is(@"kinds");
            id<MTLRenderPipelineState> state = pipeline(is(@"hands") ? @"corners_hands" : @"corners", early ? @"film_early" : drops ? @"film_drops" : is(@"odd") ? @"film_odd" : kinds ? @"film_kinds"
                                                            : panes ? @"film_glass" : held ? @"film_held" : rims ? @"film_rim" : @"film", spare, panes);
            id<MTLBuffer> ring = [gDevice newBufferWithLength:kRing options:0], other = [gDevice newBufferWithLength:4096 options:0];
            id<MTLBuffer> hidden = [gDevice newBufferWithLength:4096 options:MTLResourceStorageModePrivate];
            MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:wide height:high mipmapped:NO];
            t.usage = MTLTextureUsageRenderTarget;
            t.storageMode = MTLStorageModeShared;
            id<MTLTexture> into = [gDevice newTextureWithDescriptor:t];
            for (int n = 0; n < (beside ? 12 : kPictures + 1); n++) @autoreleasepool {
                NSMutableData *before = [NSMutableData dataWithLength:wide * high * 4];
                for (NSUInteger i = 0; i < wide * high; i++) {
                    ((uint32_t *)before.mutableBytes)[i] = 0xff000000 | (uint32_t)(i * 2654435761u >> 8);
                }
                [into replaceRegion:MTLRegionMake2D(0, 0, wide, high) mipmapLevel:0 withBytes:before.bytes bytesPerRow:wide * 4];
                const BOOL moves = is(@"ring") || is(@"changes");
                const NSUInteger at = moves ? (NSUInteger)(n * 1280) : 0;
                if (is(@"ring")) { // what other draws have beside this one's numbers is another each time
                    memset(ring.contents, 17 * n + 1, kRing);
                }
                struct Film film = numbers(is(@"changes") ? n : is(@"late") || is(@"blit") || is(@"private") ? n / 2 : 0), then = numbers(is(@"late") ? 7 + n % 2 : 0);
                if (kinds) { // one way's numbers are others from picture to picture; what the other would read is nonsense, the same for the second way and not for the first
                    const struct Curve none = curve(n % 2 != 0 ? 5 : (float)n, NAN, -3, 5, 3, 2);
                    struct Curve *const used = n % 2 == 0 ? &film.toLight : &film.toScreen;
                    used->add[0] += 0.1f * (float)(n / 2);
                    *(n % 2 != 0 ? &film.toLight : &film.toScreen) = none;
                }
                if (is(@"last")) { // one number alone is another, and the last one that is read
                    film.toScreen.add[2] += 0.1f * (float)(n % 2);
                }
                const int kind = n % 2;
                const int whole = !(is(@"drops") || is(@"early")) || n % 2 == 0;
                *(struct Film *)((uint8_t *)ring.contents + at) = film;
                if (panes || rims) {
                    *(struct Glass *)((uint8_t *)ring.contents + at) = rims ? light([name hasSuffix:@"changes"] ? n : 0) : glass([name hasSuffix:@"changes"] ? n : 0, (uint16_t)(is(@"glass-gaps") ? 0x3c00 + 77 * n : 0));
                }
                *(struct Film *)other.contents = is(@"hands") ? numbers(3 + n / 2) : film;
                *(int *)((uint8_t *)other.contents + 1024) = whole;
                id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
                if (is(@"blit") || is(@"private")) { // the GPU writes them, after the draw is encoded; until then others are there
                    id<MTLBlitCommandEncoder> b = [buffer blitCommandEncoder];
                    [b copyFromBuffer:other sourceOffset:0 toBuffer:is(@"private") ? hidden : ring destinationOffset:0 size:sizeof(film)];
                    [b endEncoding];
                    *(struct Film *)ring.contents = numbers(n % 2 == 0 ? 5 : n / 2);
                }
                MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
                d.colorAttachments[0].texture = into;
                d.colorAttachments[0].loadAction = MTLLoadActionLoad;
                d.colorAttachments[0].storeAction = MTLStoreActionStore;
                if (spare) { // an attachment that nothing is written into and that has no memory, as compositors give their passes: the driver leaves it out
                    MTLTextureDescriptor *m = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:wide height:high mipmapped:NO];
                    m.usage = MTLTextureUsageRenderTarget;
                    m.storageMode = MTLStorageModeMemoryless;
                    d.colorAttachments[1].texture = [gDevice newTextureWithDescriptor:m];
                    d.colorAttachments[1].loadAction = MTLLoadActionDontCare;
                    d.colorAttachments[1].storeAction = MTLStoreActionDontCare;
                }
                id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:d];
                [e setRenderPipelineState:state];
                [e setFragmentSamplerState:sampler atIndex:0];
                [e setFragmentTexture:brightness[n % kPictures] atIndex:0];
                [e setFragmentTexture:colour[n % kPictures] atIndex:1];
                if ([name hasSuffix:@"bytes"]) {
                    [e setFragmentBytes:&film length:sizeof(film) atIndex:1];
                } else {
                    [e setFragmentBuffer:is(@"private") ? hidden : ring offset:at atIndex:1];
                }
                if (kinds) {
                    [e setFragmentBytes:&kind length:sizeof(kind) atIndex:2];
                } else if (drops) {
                    [e setFragmentBuffer:other offset:1024 atIndex:2];
                }
                if (is(@"hands")) {
                    [e setVertexBuffer:ring offset:0 atIndex:1];
                    [e setVertexBuffer:other offset:0 atIndex:2];
                }
                const float right = beside ? 0.1f : 1;
                const float corners[2][4][4] = {{{-1, 1, 0, 0}, {-1, 1 - 2 * right, 0, 1}, {right * 2 - 1, 1, 1, 0}, {right * 2 - 1, 1 - 2 * right, 1, 1}}, {{0, 1, 0, 0}, {0, -1, 0, 1}, {1, 1, 1, 0}, {1, -1, 1, 1}}};
                [e setVertexBytes:corners[0] length:sizeof(corners[0]) atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
                if (is(@"two")) {
                    *(struct Film *)((uint8_t *)ring.contents + 2048) = numbers(4);
                    [e setFragmentBufferOffset:2048 atIndex:1];
                    [e setVertexBytes:corners[1] length:sizeof(corners[1]) atIndex:0];
                    [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
                }
                if (is(@"two-bytes")) { // nothing else is set between the two, and then again nothing
                    film = numbers(6);
                    [e setFragmentBytes:&film length:sizeof(film) atIndex:1];
                    [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:3];
                    [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:3];
                }
                [e endEncoding];
                if (is(@"late") && n != 0) {
                    *(struct Film *)ring.contents = then;
                }
                if ((panes || rims) && [name hasSuffix:@"late"] && n != 0) {
                    *(struct Glass *)ring.contents = rims ? light(n) : glass(n, 0);
                }
                if ((is(@"drops-late") || is(@"early-late")) && n % 2 != 0) {
                    *(int *)((uint8_t *)other.contents + 1024) = 0;
                }
                [buffer commit];
                [buffer waitUntilCompleted];
                if (buffer.error != nil) {
                    printf("films: FAILED: %s, picture %d: %s\n", name.UTF8String, n, buffer.error.localizedDescription.UTF8String);
                }
                const NSUInteger across = MIN(wide, 256u), down = MIN(high, 256u);
                NSMutableData *pixels = [NSMutableData dataWithLength:across * down * 4];
                [into getBytes:pixels.mutableBytes bytesPerRow:across * 4 fromRegion:MTLRegionMake2D(0, 0, across, down) mipmapLevel:0];
                [pixels writeToFile:[@(argv[2]) stringByAppendingFormat:@"/%@-%d.raw", name, n] atomically:YES];
                if (beside) {
                    [NSThread sleepForTimeInterval:0.15];
                }
            }
            fprintf(stderr, "case %s\n", name.UTF8String);
        }
    }
    return 0;
}
