// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  knownonpi.m
//
//  knownonpi: on a Pi's macOS, beside the desktop, with the driver that is installed: three questions to the V3D itself, which its copy in software cannot answer.
//  - Is 1/x of every power of two exact? The compiler works it out beforehand for programs that are made for known numbers.
//  - Does a fragment program that ends where none of its 16 pixels is left leave the tile as it was? Films, glass and the light on its edge are drawn (tools/films.metal), into 8, 10 and 16 bits a channel and over
//    noise: with programs that end early, and with such as go on to their end (V3DENDSEARLY=0).
//  - Do programs for known numbers (BroadcomV3D71KnownDraws.h) give the bits of the one for any numbers? The same pictures with them from the first draw on (V3DKNOWNNOW=1), and without any (V3DKNOWN=0).
//
//  And two that decide nothing here: does a filter exactly on a pixel's middle give that pixel's very bits, and what is the nearest pixel cheaper by, for a picture as large as a screen that lies one to one?
//  And does the V3D count the pixels that a draw paints, without those that its function gives up (Metal's visibility results), window by window? Then it can say itself which parts of a rectangle stay empty.
//
//  Each run says itself what it wants, whatever the start arguments are: so a Pi can be started with v3dendsearly=0 v3dlatenumbers=0, for the desktop to draw as it did, and be asked before it is started without.
//  The driver reads these variables once, so this program runs itself three times, and compares every byte. The last line is RIGHT or WRONG. RIGHT: all of that, and there were such programs, and no job of the V3D's
//  failed meanwhile, whosever. Nothing is written but a folder for the pictures in $TMPDIR, which goes again, and no program is kept.
//  `few`: fewer pictures. Both for the V3D in software (tools/knownonpi.sh soft).
//
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <mach-o/getsect.h>
#import <mach-o/ldsyms.h>
#import <mach-o/dyld.h>
#import <Metal/Metal.h>
#import <spawn.h>
#import <sys/wait.h>
#include "pipeline.h"
#import "fillformats.h"

extern char **environ;

enum { kWide = 320, kHigh = 240, kSame = 7 };

struct Matrix { float red[3], green[3], blue[3], add[3]; };
struct Curve { float until[4], slope[4], start[4], scale[4], shift[4], power[4], add[4]; };
struct Film { struct Matrix yuv; struct Curve toLight; struct Matrix screen; struct Curve toScreen; };
struct Glass { float size[2], depth, width, power, spread, lift; __fp16 gain; uint16_t gap0; __fp16 red[3]; uint16_t gap1; __fp16 green[3]; uint16_t gap2; __fp16 blue[3]; uint16_t gap3; __fp16 tint[4], soft[2]; };

static uint32_t gRandom;
static uint32_t any(void)
{
    gRandom += 0x9e3779b9;
    uint32_t x = gRandom;
    x = (x ^ x >> 16) * 0x7feb352d;
    x = (x ^ x >> 15) * 0x846ca68b;
    return x ^ x >> 16;
}

static float from(float least, float most)
{
    return least + (most - least) * (float)(any() >> 8) / 16777216;
}

/// A number near what a person's settings have, or one that makes something idle
static float some(float usual)
{
    const uint32_t kind = any() % 8;
    return kind == 0 ? 0 : kind == 1 ? 1 : kind == 2 ? usual : usual * from(0.7f, 1.3f) + from(-0.02f, 0.02f);
}

static struct Film filmOf(void)
{
    struct Film f = {.yuv = {{some(1.1644f), some(1.1644f), some(1.1644f)}, {some(0), some(-0.2132f), some(2.1124f)}, {some(1.7927f), some(-0.5329f), some(0)}, {some(-0.9729f), some(0.3015f), some(-1.1334f)}},
                     .screen = {{some(0.8225f), some(0.0332f), some(0.0171f)}, {some(0.1774f), some(0.9669f), some(0.0724f)}, {some(0), some(0), some(0.9108f)}, {some(0), some(0), some(0)}}};
    for (int i = 0; i < 4; i++) {
        f.toLight.until[i] = some(0.081f), f.toLight.slope[i] = some(1 / 4.5f), f.toLight.scale[i] = some(1 / 1.099f), f.toLight.shift[i] = some(0.099f / 1.099f), f.toLight.power[i] = from(1, 3);
        f.toScreen.until[i] = some(0.0031f), f.toScreen.slope[i] = some(12.92f), f.toScreen.scale[i] = from(0.5f, 1.3f), f.toScreen.power[i] = from(0.3f, 1), f.toScreen.add[i] = some(-0.055f);
    }
    return f;
}

static struct Glass glassOf(void)
{
    struct Glass g = {.size = {kWide, kHigh}, .depth = from(-40, 10), .width = from(4, 40), .power = (const float[]){1, 2, from(1, 3), 4}[any() % 4], .spread = some(2), .lift = some(0.125f), .gain = (__fp16)from(0.6f, 1.5f),
                      .soft = {(const float[]){0.5f, 1, 0.25f}[any() % 3], (const float[]){0.5f, 0, 0.3f}[any() % 3]}};
    for (int i = 0; i < 3; i++) {
        g.red[i] = (__fp16)some(i == 0 ? 1.4f : -0.1f), g.green[i] = (__fp16)some(i == 1 ? 1.2f : -0.3f), g.blue[i] = (__fp16)some(i == 2 ? 1.4f : -0.1f), g.tint[i] = (__fp16)some(0.1f);
    }
    g.tint[3] = (__fp16)some(0.3f);
    g.gap0 = (uint16_t)any(), g.gap1 = (uint16_t)any(), g.gap2 = (uint16_t)any(), g.gap3 = (uint16_t)any();
    return g;
}

static id<MTLTexture> texture(id<MTLDevice> device, MTLPixelFormat format, NSUInteger wide, NSUInteger high, MTLTextureUsage usage)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:wide height:high mipmapped:NO];
    d.usage = usage;
    d.storageMode = MTLStorageModeShared;
    return [device newTextureWithDescriptor:d];
}

/// How far each pixel is from the edges of some shapes, as a pane of glass has it: large even parts and steps, so that of many groups of 16 pixels none is left and of many some
static NSData *shapeOf(void)
{
    NSMutableData *all = [NSMutableData dataWithLength:kWide * kHigh];
    uint8_t *to = all.mutableBytes;
    const float x0 = from(60, 260), y0 = from(40, 200), wide = from(20, 120), high = from(20, 90), round = from(2, 20);
    for (int y = 0; y < kHigh; y++) {
        for (int x = 0; x < kWide; x++) {
            const float dx = fabsf((float)x - x0) - wide + round, dy = fabsf((float)y - y0) - high + round;
            const float far = round - sqrtf(MAX(dx, 0) * MAX(dx, 0) + MAX(dy, 0) * MAX(dy, 0)) - MIN(MAX(dx, dy), 0);
            to[y * kWide + x] = (uint8_t)MIN(MAX(far * 4 + 32, 0), 255);
        }
    }
    return all;
}

static NSData *noise(NSUInteger bytes, BOOL halves)
{
    NSMutableData *all = [NSMutableData dataWithLength:bytes];
    if (halves) {
        for (NSUInteger i = 0; i < bytes / 2; i++) {
            ((__fp16 *)all.mutableBytes)[i] = (__fp16)from(-0.2f, 1.3f);
        }
    } else {
        for (NSUInteger i = 0; i < bytes / 4; i++) {
            ((uint32_t *)all.mutableBytes)[i] = any();
        }
    }
    return all;
}

/// 1/x of all powers of two that are ordinary numbers, as is what comes out of them. How many are others
static unsigned powers(id<MTLDevice> device, id<MTLLibrary> library, id<MTLCommandQueue> queue)
{
    enum { kPowers = 2 * 253 };
    id<MTLComputePipelineState> state = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"reciprocals"] error:NULL];
    id<MTLBuffer> x = [device newBufferWithLength:4 * kPowers options:0], out = [device newBufferWithLength:4 * kPowers options:0];
    uint32_t *const in = x.contents, *const got = out.contents;
    for (uint32_t i = 0; i < kPowers; i++) {
        in[i] = (i / 2 + 1) << 23 | (i & 1) << 31;
    }
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    id<MTLComputeCommandEncoder> e = [buffer computeCommandEncoder];
    [e setComputePipelineState:state];
    [e setBuffer:x offset:0 atIndex:0];
    [e setBuffer:out offset:0 atIndex:1];
    [e dispatchThreads:MTLSizeMake(kPowers, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
    [e endEncoding];
    [buffer commit];
    [buffer waitUntilCompleted];
    unsigned wrong = state == nil || buffer.error != nil ? kPowers : 0;
    for (uint32_t i = 0; i < kPowers && wrong < kPowers; i++) {
        const uint32_t want = (254 - (i / 2 + 1)) << 23 | (i & 1) << 31;
        if (got[i] != want && wrong++ < 8) {
            printf("WRONG: 1/x of %08x is %08x on this chip, and not %08x\n", in[i], got[i], want);
        }
    }
    printf("1/x of %d powers of two: %u are not exact\n", kPowers, wrong);
    return wrong;
}

/// Pictures that lie one to one, by a filter and by the nearest pixel: the same bits? And how long each takes, for one as large as a screen. Nothing hangs on it here
static void middles(id<MTLDevice> device, id<MTLLibrary> library, id<MTLCommandQueue> queue, BOOL few)
{
    static const struct {
        MTLPixelFormat format, into;
        uint32_t bytes;
        const char *name;
    } kinds[] = {{MTLPixelFormatBGRA8Unorm, MTLPixelFormatBGRA8Unorm, 4, "8 bits"}, {MTLPixelFormatBGRA8Unorm_sRGB, MTLPixelFormatRGBA16Float, 4, "8 bits of sRGB"}, {MTLPixelFormatRGB10A2Unorm, MTLPixelFormatRGBA16Float, 4, "10 bits"},
                 {MTLPixelFormatRGBA16Float, MTLPixelFormatRGBA16Float, 8, "16-bit floats"}};
    static const float corners[4][4] = {{-1, 1, 0, 0}, {-1, -1, 0, 1}, {1, 1, 1, 0}, {1, -1, 1, 1}};
    id<MTLSamplerState> samplers[2];
    for (int k = 0; k < 2; k++) {
        MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
        s.minFilter = s.magFilter = k == 0 ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest;
        samplers[k] = [device newSamplerStateWithDescriptor:s];
    }
    for (int large = 0; large < (few ? 1 : 2); large++) {
        const NSUInteger wide = large != 0 ? 3840 : 412, high = large != 0 ? 2160 : 300; // (no multiple of a tile's side)
        for (size_t f = 0; f < sizeof(kinds) / sizeof(kinds[0]); f++) @autoreleasepool {
            MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
            d.vertexFunction = [library newFunctionWithName:@"corners"];
            d.fragmentFunction = [library newFunctionWithName:@"as_it_is"];
            d.colorAttachments[0].pixelFormat = kinds[f].into;
            id<MTLRenderPipelineState> state = [device newRenderPipelineStateWithDescriptor:d error:NULL];
            id<MTLTexture> from = texture(device, kinds[f].format, wide, high, MTLTextureUsageShaderRead);
            const NSUInteger row = wide * kinds[f].bytes, out = wide * (kinds[f].into == MTLPixelFormatRGBA16Float ? 8 : 4);
            gRandom = 77 + (uint32_t)f;
            NSMutableData *const bits = [noise(row * high, NO) mutableCopy];
            for (NSUInteger i = 0; kinds[f].bytes == 8 && i < bits.length / 2; i++) { // (all halves but those that are infinite or none, of which a filter makes what it likes)
                ((uint16_t *)bits.mutableBytes)[i] &= (((uint16_t *)bits.mutableBytes)[i] & 0x7c00) == 0x7c00 ? 0xbfff : 0xffff;
            }
            [from replaceRegion:MTLRegionMake2D(0, 0, wide, high) mipmapLevel:0 withBytes:bits.bytes bytesPerRow:row];
            NSMutableData *pictures[2];
            double took[2] = {1e9, 1e9};
            for (int k = 0; k < 2; k++) {
                id<MTLTexture> into = texture(device, kinds[f].into, wide, high, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
                for (int n = 0; n < (large != 0 ? 6 : 1); n++) @autoreleasepool {
                    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
                    p.colorAttachments[0].texture = into;
                    p.colorAttachments[0].loadAction = MTLLoadActionDontCare;
                    p.colorAttachments[0].storeAction = MTLStoreActionStore;
                    id<MTLCommandBuffer> buffer = [queue commandBuffer];
                    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:p];
                    [e setRenderPipelineState:state];
                    [e setFragmentSamplerState:samplers[k] atIndex:0];
                    [e setFragmentTexture:from atIndex:0];
                    [e setVertexBytes:corners length:sizeof(corners) atIndex:0];
                    [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
                    [e endEncoding];
                    [buffer commit];
                    [buffer waitUntilCompleted];
                    took[k] = MIN(took[k], buffer.GPUEndTime - buffer.GPUStartTime);
                }
                pictures[k] = [NSMutableData dataWithLength:out * high];
                [into getBytes:pictures[k].mutableBytes bytesPerRow:out fromRegion:MTLRegionMake2D(0, 0, wide, high) mipmapLevel:0];
            }
            NSUInteger others = 0;
            for (NSUInteger i = 0; i < pictures[0].length / 2; i++) {
                others += ((const uint16_t *)pictures[0].bytes)[i] != ((const uint16_t *)pictures[1].bytes)[i];
            }
            printf("one to one, %s, %lu x %lu: a filter gives other bits than the nearest pixel in %lu pairs of bytes of %lu", kinds[f].name, (unsigned long)wide, (unsigned long)high, (unsigned long)others,
                   (unsigned long)(pictures[0].length / 2));
            if (large != 0) {
                printf("; %.2f ms with the filter, %.2f with the nearest", took[0] * 1e3, took[1] * 1e3);
            }
            printf("\n");
        }
    }
}

/// The light on a pane's edge through windows that the V3D counts one by one, beside what the picture shows of each. Nothing hangs on it here
static void counted(id<MTLDevice> device, id<MTLLibrary> library, id<MTLCommandQueue> queue, id<MTLSamplerState> sampler, BOOL few)
{
    enum { kSide = 40, kAcross = kWide / kSide, kDown = kHigh / kSide, kCells = kAcross * kDown };
    static const float corners[4][4] = {{-1, 1, 0, 0}, {-1, -1, 0, 1}, {1, 1, 1, 0}, {1, -1, 1, 1}};
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [library newFunctionWithName:@"corners"];
    d.fragmentFunction = [library newFunctionWithName:@"rim_marked"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    id<MTLRenderPipelineState> state = [device newRenderPipelineStateWithDescriptor:d error:NULL];
    unsigned windows = 0, empty = 0, same = 0, missed = 0, idle = 0, told = 0;
    for (int n = 0; n < (few ? 4 : 24); n++) @autoreleasepool {
        gRandom = 900 + (uint32_t)n * 13;
        id<MTLTexture> into = texture(device, MTLPixelFormatBGRA8Unorm, kWide, kHigh, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
        id<MTLTexture> shape = texture(device, MTLPixelFormatR8Unorm, kWide, kHigh, MTLTextureUsageShaderRead);
        [shape replaceRegion:MTLRegionMake2D(0, 0, kWide, kHigh) mipmapLevel:0 withBytes:shapeOf().bytes bytesPerRow:kWide];
        struct Glass glass = glassOf();
        for (int i = 0; i < 3; i++) { // (colours with which the line is to be seen: with any other nothing is painted in most pictures)
            glass.red[i] = glass.green[i] = glass.blue[i] = (__fp16)from(0.2f, 0.5f);
            glass.tint[i] = (__fp16)from(0, 0.2f);
        }
        glass.lift = from(0.1f, 0.4f);
        glass.power = from(4, 9); // (as wide as two to four pixels: a thinner one goes between the rows)
        glass.width = from(4, 20);
        id<MTLBuffer> counts = [device newBufferWithLength:kCells * 8 options:0];
        memset(counts.contents, 0xff, counts.length);
        MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
        p.colorAttachments[0].texture = into;
        p.colorAttachments[0].loadAction = MTLLoadActionClear;
        p.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
        p.colorAttachments[0].storeAction = MTLStoreActionStore;
        p.visibilityResultBuffer = counts;
        id<MTLCommandBuffer> buffer = [queue commandBuffer];
        id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:p];
        [e setRenderPipelineState:state];
        [e setFragmentSamplerState:sampler atIndex:0];
        [e setFragmentTexture:shape atIndex:0];
        [e setFragmentBytes:&glass length:sizeof(glass) atIndex:1];
        [e setVertexBytes:corners length:sizeof(corners) atIndex:0];
        for (NSUInteger k = 0; k < kCells; k++) {
            [e setScissorRect:(MTLScissorRect){k % kAcross * kSide, k / kAcross * kSide, kSide, kSide}];
            [e setVisibilityResultMode:MTLVisibilityResultModeCounting offset:k * 8];
            [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
        }
        [e endEncoding];
        [buffer commit];
        [buffer waitUntilCompleted];
        uint32_t *const pixels = malloc(kWide * kHigh * 4);
        [into getBytes:pixels bytesPerRow:kWide * 4 fromRegion:MTLRegionMake2D(0, 0, kWide, kHigh) mipmapLevel:0];
        for (NSUInteger k = 0; k < kCells && buffer.error == nil; k++) {
            uint32_t painted = 0;
            for (NSUInteger i = 0; i < kSide * kSide; i++) {
                painted += pixels[(k / kAcross * kSide + i / kSide) * kWide + k % kAcross * kSide + i % kSide] >> 24 != 0;
            }
            const uint64_t count = ((const uint64_t *)counts.contents)[k];
            windows++;
            empty += painted == 0;
            same += count == painted;
            missed += count == 0 && painted != 0;
            idle += count != 0 && painted == 0;
            if (count != painted && told++ < 4) {
                printf("counts: picture %d, window %lu: the V3D says %llu, painted are %u of %d\n", n, (unsigned long)k, (unsigned long long)count, painted, kSide * kSide);
            }
        }
        free(pixels);
    }
    printf("counts: %u windows, %u with nothing painted; the V3D's count is that of the painted pixels in %u; nought though something is painted: %u; more though nothing is: %u\n", windows, empty, same, missed, idle);
}

/// Whether a pipeline's fragment program has a branch: of these functions, whose loops are written out, only one that ends early has
static BOOL branches(id<MTLRenderPipelineState> state)
{
    if (![(id)state respondsToSelector:NSSelectorFromString(@"drawing")]) {
        return NO;
    }
    const struct v3dc_pipeline *const *const drawing = ((const void *(*)(id, SEL))[(id)state methodForSelector:NSSelectorFromString(@"drawing")])((id)state, NSSelectorFromString(@"drawing")); // (its first field)
    const struct v3dc_program *const p = drawing != NULL && *drawing != NULL ? &(*drawing)->fragment : NULL;
    for (uint32_t i = 0; p != NULL && i < p->instructions - p->table_words; i++) {
        if ((p->code[i] >> 58 & 63) == 0) {
            return YES;
        }
    }
    return NO;
}

/// One of the three runs: all pictures into a file, one after the other
static int draws(NSString *path, BOOL few)
{
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if ([device.name rangeOfString:@"V3D"].location == NSNotFound) {
        printf("WRONG: the device is %s\n", device.name.UTF8String);
        return 1;
    }
    unsigned long length = 0;
    const uint8_t *const own = getsectiondata(&_mh_execute_header, "__TEXT", "__metallib", &length);
    id<MTLLibrary> library = [device newLibraryWithData:dispatch_data_create(own, length, NULL, ^{}) error:NULL];
    id<MTLCommandQueue> queue = [device newCommandQueue];
    unsigned wrong = getenv("V3DKNOWNNOW") != NULL ? powers(device, library, queue) : 0, early = 0, pictures = 0;
    if (getenv("V3DKNOWNNOW") != NULL) {
        middles(device, library, queue, few);
    }
    MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
    s.minFilter = s.magFilter = MTLSamplerMinMagFilterLinear;
    id<MTLSamplerState> sampler = [device newSamplerStateWithDescriptor:s];
    counted(device, library, queue, sampler, few);
    static NSString *const functions[] = {@"film", @"film_glass", @"film_rim", @"film_held"};
    static const struct {
        MTLPixelFormat format;
        uint32_t bytes;
        const char *name;
    } targets[] = {{MTLPixelFormatBGRA8Unorm, 4, "BGRA8"}, {MTLPixelFormatRGB10A2Unorm, 4, "RGB10A2"}, {MTLPixelFormatRGBA16Float, 8, "RGBA16Float"}};
    NSFileHandle *const file = [NSFileManager.defaultManager createFileAtPath:path contents:nil attributes:nil] ? [NSFileHandle fileHandleForWritingAtPath:path] : nil;
    for (int f = 0; f < 4 && file != nil; f++) {
        for (int t = 0; t < 3; t++) @autoreleasepool {
            MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
            d.vertexFunction = [library newFunctionWithName:@"corners"];
            d.fragmentFunction = [library newFunctionWithName:functions[f]];
            d.colorAttachments[0].pixelFormat = targets[t].format;
            d.colorAttachments[0].blendingEnabled = f == 1 || f == 2;
            d.colorAttachments[0].destinationRGBBlendFactor = d.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
            NSError *error = nil;
            id<MTLRenderPipelineState> state = [device newRenderPipelineStateWithDescriptor:d error:&error];
            if (state == nil) {
                printf("WRONG: no pipeline of %s: %s\n", functions[f].UTF8String, error.localizedDescription.UTF8String);
                return 1;
            }
            early += branches(state);
            for (int n = 0; n < (few ? 3 : 24); n++) @autoreleasepool {
                gRandom = (uint32_t)(f * 100000 + t * 10000 + n * 17 + 5);
                const NSUInteger row = kWide * targets[t].bytes;
                id<MTLTexture> into = texture(device, targets[t].format, kWide, kHigh, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
                [into replaceRegion:MTLRegionMake2D(0, 0, kWide, kHigh) mipmapLevel:0 withBytes:noise(row * kHigh, targets[t].bytes == 8).bytes bytesPerRow:row];
                id<MTLTexture> shape = texture(device, MTLPixelFormatR8Unorm, kWide, kHigh, MTLTextureUsageShaderRead), behind = texture(device, MTLPixelFormatRG8Unorm, 64, 64, MTLTextureUsageShaderRead);
                [shape replaceRegion:MTLRegionMake2D(0, 0, kWide, kHigh) mipmapLevel:0 withBytes:(f == 0 ? noise(kWide * kHigh, NO) : shapeOf()).bytes bytesPerRow:kWide];
                [behind replaceRegion:MTLRegionMake2D(0, 0, 64, 64) mipmapLevel:0 withBytes:noise(64 * 64 * 2, NO).bytes bytesPerRow:128];
                const struct Film film = filmOf();
                const struct Glass glass = glassOf();
                MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
                p.colorAttachments[0].texture = into;
                p.colorAttachments[0].loadAction = MTLLoadActionLoad;
                p.colorAttachments[0].storeAction = MTLStoreActionStore;
                id<MTLCommandBuffer> buffer = [queue commandBuffer];
                id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:p];
                [e setRenderPipelineState:state];
                [e setFragmentSamplerState:sampler atIndex:0];
                [e setFragmentTexture:shape atIndex:0];
                [e setFragmentTexture:behind atIndex:1];
                [e setFragmentBytes:f == 0 ? (const void *)&film : &glass length:f == 0 ? sizeof(film) : sizeof(glass) atIndex:1];
                // (a slanted rectangle now and then, so that groups of 16 lie across its edge too)
                const float lean = n % 3 == 2 ? 0.3f : 0;
                const float corners[4][4] = {{-1, 1 - lean, 0, 0}, {-1 + lean, -1, 0, 1}, {1 - lean, 1, 1, 0}, {1, -1 + lean, 1, 1}};
                [e setVertexBytes:corners length:sizeof(corners) atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
                [e endEncoding];
                [buffer commit];
                [buffer waitUntilCompleted];
                if (buffer.error != nil) {
                    printf("WRONG: %s into %s, picture %d: %s\n", functions[f].UTF8String, targets[t].name, n, buffer.error.localizedDescription.UTF8String);
                    wrong++;
                }
                NSMutableData *const pixels = [NSMutableData dataWithLength:row * kHigh];
                [into getBytes:pixels.mutableBytes bytesPerRow:row fromRegion:MTLRegionMake2D(0, 0, kWide, kHigh) mipmapLevel:0];
                char head[64] = "";
                snprintf(head, sizeof(head), "%s into %s, picture %d", functions[f].UTF8String, targets[t].name, n);
                const uint32_t bytes = (uint32_t)pixels.length;
                [file writeData:[NSData dataWithBytes:head length:sizeof(head)]];
                [file writeData:[NSData dataWithBytes:&bytes length:sizeof(bytes)]];
                [file writeData:pixels];
                pictures++;
            }
        }
    }
    [file closeFile];
    const Tells tell = driverTells("BroadcomV3D71KnownDrawsCounts");
    uint64_t counts[5] = {0};
    if (tell != NULL) {
        tell(counts);
    } else {
        printf("WRONG: this driver has no such programs: it is older than this tool\n");
    }
    printf("pictures %u, pipelines that end early %u, programs for known numbers %llu and %llu of no use, draws %llu without and %llu with one\n", pictures, early, counts[0], counts[1], counts[2], counts[3]);
    return wrong != 0 || file == nil || tell == NULL;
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

/// This program once more, with these variables. How it ended; its lines are passed on. (PLANT=<number>, for tools/knownonpi.sh: in that run the V3D in software rounds otherwise)
static int runs(const char *path, const char *name, NSArray<NSString *> *with, NSString *file, BOOL few)
{
    static int number;
    if (getenv("PLANT") != NULL && atoi(getenv("PLANT")) == ++number) {
        setenv("V3DSOFTODD", "255", 1);
    } else {
        unsetenv("V3DSOFTODD");
    }
    static const char *const all[] = {"V3DKNOWN", "V3DKNOWNNOW", "V3DENDSEARLY", "V3DLATENUMBERS"};
    for (size_t i = 0; i < sizeof(all) / sizeof(all[0]); i++) {
        unsetenv(all[i]);
    }
    setenv("V3DCACHE", "", 1); // no program is kept
    for (NSString *one in with) {
        NSArray<NSString *> *const both = [one componentsSeparatedByString:@"="];
        setenv(both[0].UTF8String, both[1].UTF8String, 1);
    }
    printf("%s:\n", name);
    fflush(stdout);
    char *const arguments[] = {(char *)path, "draws", (char *)file.fileSystemRepresentation, few ? "few" : NULL, NULL};
    pid_t child = 0;
    int status = 0;
    if (posix_spawn(&child, path, NULL, NULL, arguments, environ) != 0 || waitpid(child, &status, 0) != child) {
        return -1;
    }
    return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}

/// How many pictures of the two runs are others
static unsigned compares(NSString *one, NSString *other, const char *what)
{
    NSData *const a = [NSData dataWithContentsOfFile:one], *const b = [NSData dataWithContentsOfFile:other];
    unsigned wrong = 0, pictures = 0;
    if (a.length == 0 || a.length != b.length) {
        printf("WRONG: %s: %lu and %lu bytes of pictures\n", what, (unsigned long)a.length, (unsigned long)b.length);
        return 1;
    }
    for (NSUInteger at = 0; at + 68 <= a.length;) {
        const uint8_t *const p = a.bytes, *const q = b.bytes;
        uint32_t bytes;
        memcpy(&bytes, p + at + 64, 4);
        if (memcmp(p + at, q + at, 68) != 0 || at + 68 + bytes > a.length) {
            printf("WRONG: %s: the runs have other pictures\n", what);
            return wrong + 1;
        }
        uint32_t others = 0, first = 0;
        for (uint32_t i = 0; i < bytes; i++) {
            if (p[at + 68 + i] != q[at + 68 + i] && others++ == 0) {
                first = i;
            }
        }
        const uint32_t pixel = bytes / (kWide * kHigh);
        if (others != 0 && wrong++ < kSame) {
            printf("WRONG: %s: %.64s: %u bytes are others, the first in pixel (%u, %u): %02x and not %02x\n", what, (const char *)p + at, others, first / pixel % kWide, first / pixel / kWide, q[at + 68 + first], p[at + 68 + first]);
        }
        pictures++;
        at += 68 + bytes;
    }
    printf("%s: %u pictures, %u are others\n", what, pictures, wrong);
    return wrong;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        if (argc >= 3 && strcmp(argv[1], "draws") == 0) { // (what this program says to itself)
            return draws(@(argv[2]), argc > 3);
        }
        if (argc > 2 || (argc == 2 && strcmp(argv[1], "few") != 0)) {
            fprintf(stderr, "knownonpi [few]\n");
            return 2;
        }
        const BOOL few = argc == 2;
        char path[4096];
        uint32_t room = sizeof(path);
        NSString *const folder = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"knownonpi.%d", getpid()]];
        if (_NSGetExecutablePath(path, &room) != 0 || ![NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL]) {
            fprintf(stderr, "knownonpi: no folder for its pictures\n");
            return 2;
        }
        const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        const int64_t before = failedJobs();
        NSString *(^const file)(int) = ^NSString *(int n) { return [folder stringByAppendingFormat:@"/%d", n]; };
        unsigned wrong = runs(path, "any numbers, and programs go on to their end", @[@"V3DKNOWN=0", @"V3DENDSEARLY=0"], file(0), few) != 0;
        wrong += runs(path, "any numbers, and programs end where no pixel is left", @[@"V3DKNOWN=0", @"V3DENDSEARLY=1"], file(1), few) != 0;
        wrong += runs(path, "programs for known numbers", @[@"V3DKNOWN=1", @"V3DKNOWNNOW=1", @"V3DENDSEARLY=1", @"V3DLATENUMBERS=1"], file(2), few) != 0;
        wrong += compares(file(0), file(1), "programs that end early");
        wrong += compares(file(0), file(2), "programs for known numbers");
        [NSFileManager.defaultManager removeItemAtPath:folder error:NULL];
        usleep(1100000); // the kext brings its numbers up to date once a second at most
        const int64_t after = failedJobs();
        if (before < 0 && after < 0) {
            printf("V3DFailedJobs: there is no such kext here\n");
        } else {
            printf("V3DFailedJobs: %lld before, %lld after\n", before, after);
        }
        const double seconds = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1e9;
        if (wrong == 0 && before == after) {
            printf("RIGHT: powers of two, programs that end early and programs for known numbers; %.0f s\n", seconds);
            return 0;
        }
        printf("WRONG: %s\n", wrong != 0 ? "see the first lines with that word" : "all pictures are right, but a job of this program's or of another's failed");
        return 1;
    }
}
