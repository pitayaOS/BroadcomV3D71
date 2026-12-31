// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  recorded.m
//
//  Pictures that WindowServer drew, drawn again by functions of our own (tools/recorded.py makes the scenes out of the log): the same passes in one command buffer, the same targets, sizes, places in a heap,
//  windows, and places that are read. For BroadcomV3D71Together.h: what is right in cases made for one trap each has to be right, and to pay, in what is really drawn. tools/recorded.sh compares.
//
//  recorded <functions, tools/recorded.metal> <scenes> <rounds>    a line for each picture: a number for the screen's pixels, and one for all others that somebody can read then
//  OBJECTS=same: one texture for each place in a heap; else a new one each time that something else is drawn there, as WindowServer has it. SHIFT=<pixels>: what is on the screen moves by so much a round.
//  FLIGHT=<n>: so many command buffers are on their way at a time. READCOPY=<n>: in each n-th round the screen is sampled as a whole after each picture. TIMES=1: instead of numbers what the processor
//  took to encode and to run each, 2: how many instructions; with V3DSOFTBREAK=5, where the GPU does nothing.
//
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <dlfcn.h>
#import <libproc.h>
#import <mach-o/dyld.h>
#import <simd/simd.h>

enum { kMostQuads = 64 };
static NSUInteger gVertexBytes = 16 << 20; // for the vertices of one picture. VERTEXBYTES=<n>: for a told picture's files, which have buffers of up to 1 MB
struct Corner { simd_float2 at, from[3]; simd_float4 tint; };

static id<MTLDevice> gDevice;
static id<MTLLibrary> gLibrary;
static id<MTLHeap> gHeap;

static int number(const char *name, int otherwise) { return getenv(name) != NULL ? atoi(getenv(name)) : otherwise; }
/// Nanoseconds of the processor, or with TIMES=2 its instructions, which are the same whatever else this Mac does
static uint64_t cpu(void)
{
    struct rusage_info_v4 now = {0};
    return number("TIMES", 0) != 2 ? clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) : proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&now) == 0 ? now.ri_instructions : 0;
}

#pragma mark Textures

@interface Picture : NSObject {
@public
    NSUInteger width, height, levels;
    MTLPixelFormat format;
    long place; // in the heap, or -1
    int screen; // which, or -1
    BOOL memoryless;
    id<MTLTexture> texture;
}
@end
@implementation Picture
@end

static NSUInteger bytesOf(MTLPixelFormat format)
{
    switch (format) {
    case MTLPixelFormatA8Unorm: case MTLPixelFormatR8Unorm: return 1;
    case MTLPixelFormatR16Unorm: case MTLPixelFormatRG8Unorm: return 2;
    case MTLPixelFormatRGBA16Unorm: case MTLPixelFormatRGBA16Float: return 8;
    case MTLPixelFormatRG16Unorm: case MTLPixelFormatBGRA8Unorm: case MTLPixelFormatRGBA8Unorm: case MTLPixelFormatBGRA8Unorm_sRGB: case MTLPixelFormatRGB10A2Unorm: case MTLPixelFormatBGR10A2Unorm: return 4;
    default:
        fprintf(stderr, "recorded: FAILED: format %lu is not written here\n", (unsigned long)format);
        exit(2);
    }
}

static id<MTLTexture> made(Picture *p, NSUInteger width, NSUInteger height)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:p->format width:width height:height mipmapped:NO];
    d.mipmapLevelCount = p->levels;
    d.usage = MTLTextureUsageRenderTarget | (p->memoryless ? 0 : MTLTextureUsageShaderRead);
    d.storageMode = p->memoryless ? MTLStorageModeMemoryless : MTLStorageModeShared;
    id<MTLTexture> texture = nil;
    if (p->screen >= 0) {
        IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @(width), (id)kIOSurfaceHeight: @(height), (id)kIOSurfaceBytesPerElement: @4,
                                                                          (id)kIOSurfaceBytesPerRow: @((width * 4 + 63) / 64 * 64), (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA'), (id)kIOSurfaceName: @"CA Framebuffer"}); // (by which BroadcomV3D71Pace.h knows a picture)
        texture = [gDevice newTextureWithDescriptor:d iosurface:surface plane:0];
        CFRelease(surface);
    } else {
        texture = p->place >= 0 ? [gHeap newTextureWithDescriptor:d offset:(NSUInteger)p->place] : [gDevice newTextureWithDescriptor:d];
    }
    if (texture == nil) {
        fprintf(stderr, "recorded: FAILED: no texture of %lu x %lu\n", (unsigned long)width, (unsigned long)height);
        exit(2);
    }
    return texture;
}

/// Small patches, so that a pixel beside the right one is seen
static void fill(id<MTLTexture> texture, uint32_t salt)
{
    const NSUInteger bytes = bytesOf(texture.pixelFormat);
    for (NSUInteger level = 0; level < texture.mipmapLevelCount; level++) {
        const NSUInteger width = MAX(texture.width >> level, 1u), height = MAX(texture.height >> level, 1u);
        NSMutableData *data = [NSMutableData dataWithLength:width * height * bytes];
        uint8_t *to = data.mutableBytes;
        for (NSUInteger y = 0; y < height; y++) {
            for (NSUInteger x = 0; x < width; x++, to += bytes) {
                uint32_t v = (uint32_t)(x / 5) * 2654435761u ^ (uint32_t)(y / 3) * 2654470197u ^ salt * 97u;
                v = (v ^ v >> 13) * 0x5bd1e995;
                v ^= v >> 15;
                const __fp16 half[4] = {(v & 255) / 255.0f, (v >> 8 & 255) / 255.0f, (v >> 16 & 255) / 255.0f, 0.5f + (v >> 25) / 255.0f};
                memcpy(to, bytes == 8 ? (const void *)half : (const void *)&v, bytes);
            }
        }
        [texture replaceRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:level withBytes:data.bytes bytesPerRow:width * bytes];
    }
}

static uint64_t numberOf(id<MTLTexture> texture)
{
    uint64_t n = 1469598103934665603u;
    const NSUInteger bytes = bytesOf(texture.pixelFormat);
    for (NSUInteger level = 0; level < texture.mipmapLevelCount; level++) {
        const NSUInteger width = MAX(texture.width >> level, 1u), height = MAX(texture.height >> level, 1u);
        NSMutableData *data = [NSMutableData dataWithLength:(width * height * bytes + 7) / 8 * 8];
        [texture getBytes:data.mutableBytes bytesPerRow:width * bytes fromRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:level];
        for (NSUInteger k = 0; k < data.length / 8; k++) {
            n = (n ^ ((const uint64_t *)data.bytes)[k]) * 1099511628211u;
        }
    }
    return n;
}

#pragma mark Draws

/// `kind` as tools/recorded.py has it: o opaque, b blends, g drops pixels, t reads the tile, c gives the second colour
static id<MTLRenderPipelineState> pipelineOf(char kind, int textures, BOOL wave, BOOL four, MTLPixelFormat format, MTLPixelFormat second, BOOL both)
{
    static NSMutableDictionary<NSString *, id<MTLRenderPipelineState>> *all;
    all = all ?: [NSMutableDictionary dictionary];
    NSString *key = [NSString stringWithFormat:@"%c%d%d%d %lu %lu %d", kind, textures, wave, four, (unsigned long)format, (unsigned long)second, both];
    if (all[key] != nil) {
        return all[key];
    }
    MTLFunctionConstantValues *values = [MTLFunctionConstantValues new];
    [values setConstantValue:&textures type:MTLDataTypeInt atIndex:0];
    [values setConstantValue:&wave type:MTLDataTypeBool atIndex:1];
    [values setConstantValue:&four type:MTLDataTypeBool atIndex:2];
    NSError *error = nil;
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [gLibrary newFunctionWithName:kind == 'c' ? @"lost" : @"corner"];
    d.fragmentFunction = [gLibrary newFunctionWithName:kind == 'c' ? @"clears" : kind == 'o' ? @"opaque" : kind == 'b' ? @"blends" : kind == 'g' ? @"drops" : both ? @"both" : @"reads" constantValues:values error:&error];
    d.colorAttachments[0].pixelFormat = format;
    d.colorAttachments[1].pixelFormat = second;
    if (kind == 'c') {
        d.colorAttachments[0].writeMask = MTLColorWriteMaskNone;
    } else if (second != MTLPixelFormatInvalid && !both) {
        d.colorAttachments[1].writeMask = MTLColorWriteMaskNone;
    }
    if (kind == 'b') {
        d.colorAttachments[0].blendingEnabled = YES;
        d.colorAttachments[0].destinationRGBBlendFactor = d.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    }
    all[key] = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
    if (all[key] == nil) {
        fprintf(stderr, "recorded: FAILED: no pipeline %s: %s\n", key.UTF8String, error.localizedDescription.UTF8String);
        exit(2);
    }
    return all[key];
}

/// Where the driver found the corners of a draw, in 64ths of a pixel (tools/jobcorners.py), in the place of `boxes`. What it samples goes with the place, as in the box that the corner's six have
static void placed(struct Corner *c, const int *corners, int count, const int *boxes, int quads, float width, float height)
{
    for (int k = 0; k < count; k++) {
        const float x = (float)corners[2 * k] / 64, y = (float)corners[2 * k + 1] / 64;
        const int *box = &boxes[4 * MIN(k / 6, quads - 1)];
        c[k].at = (simd_float2){x / width * 2 - 1, 1 - y / height * 2};
        c[k].tint = (simd_float4){(x - (float)box[0]) / (float)MAX(box[2] - box[0], 1), (y - (float)box[1]) / (float)MAX(box[3] - box[1], 1), (float)(k % 6) / 6, 0.7f};
    }
}

/// Six corners of a box in pixels: the first is left and top
static void corners(struct Corner *c, const int box[4], float width, float height, simd_float4 tint)
{
    for (int k = 0; k < 6; k++) {
        c[k].at = (simd_float2){box[k == 1 || k == 2 || k == 4 ? 2 : 0] / width * 2 - 1, 1 - box[k == 2 || k == 4 || k == 5 ? 3 : 1] / height * 2};
        c[k].tint = tint;
        c[k].tint.z = k / 6.0f;
    }
}
static void from(struct Corner *c, int n, const int box[4], id<MTLTexture> texture)
{
    for (int k = 0; k < 6; k++) {
        c[k].from[n] = (simd_float2){(float)box[k == 1 || k == 2 || k == 4 ? 2 : 0] / texture.width, (float)box[k == 2 || k == 4 || k == 5 ? 3 : 1] / texture.height};
    }
}

/// A command buffer that samples all of the screen, whose copy may lack what the last one drew
static uint64_t sampled(id<MTLCommandQueue> queue, id<MTLTexture> screen, id<MTLSamplerState> sampler)
{
    Picture *p = [Picture new];
    p->format = screen.pixelFormat;
    p->levels = 1;
    p->place = p->screen = -1;
    id<MTLTexture> got = made(p, screen.width, screen.height);
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    d.colorAttachments[0].texture = got;
    d.colorAttachments[0].loadAction = MTLLoadActionClear;
    d.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    id<MTLRenderCommandEncoder> encoder = [buffer renderCommandEncoderWithDescriptor:d];
    struct Corner six[6] = {0};
    const int all[4] = {0, 0, (int)screen.width, (int)screen.height};
    const simd_float4 none = {0};
    corners(six, all, screen.width, screen.height, none);
    from(six, 0, all, screen);
    [encoder setRenderPipelineState:pipelineOf('o', 1, NO, NO, got.pixelFormat, MTLPixelFormatInvalid, NO)];
    [encoder setVertexBytes:six length:sizeof(six) atIndex:0];
    [encoder setFragmentBytes:&none length:sizeof(none) atIndex:0];
    [encoder setFragmentTexture:screen atIndex:0];
    [encoder setFragmentSamplerState:sampler atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    [encoder endEncoding];
    [buffer commit];
    [buffer waitUntilCompleted];
    return numberOf(got);
}

/// WAITS=<n>, with the lines going into a file: until so many told pictures have come to their end there, a minute at most. A picture's lines are said one after the other, long after it was drawn
static void waits(int many)
{
    char path[PATH_MAX];
    for (int k = 0; many > 0 && k < 600 && fcntl(STDERR_FILENO, F_GETPATH, path) == 0; k++) {
        usleep(100000);
        NSData *const said = [NSData dataWithContentsOfFile:@(path)];
        NSString *const text = [[NSString alloc] initWithData:said ?: [NSData data] encoding:NSISOLatin1StringEncoding];
        if ([text componentsSeparatedByString:@" END\n"].count > (NSUInteger)many) {
            return;
        }
    }
}

#pragma mark Scenes

int main(int argc, char **argv)
{
    @autoreleasepool {
        gDevice = MTLCreateSystemDefaultDevice();
        if (argc < 4 || ![gDevice.name containsString:@"V3D"]) { // (never a Mac's own GPU)
            fprintf(stderr, "recorded <functions> <scenes> <rounds>, by the V3D in software; this is %s\n", gDevice.name.UTF8String);
            return 2;
        }
        NSError *error = nil;
        gLibrary = [gDevice newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error];
        NSArray<NSString *> *lines = [[NSString stringWithContentsOfFile:@(argv[2]) encoding:NSUTF8StringEncoding error:&error] componentsSeparatedByString:@"\n"];
        if (gLibrary == nil || lines == nil) {
            fprintf(stderr, "recorded: FAILED: %s\n", error.localizedDescription.UTF8String);
            return 2;
        }
        id<MTLCommandQueue> queue = [gDevice newCommandQueue];
        MTLHeapDescriptor *h = [MTLHeapDescriptor new];
        h.type = MTLHeapTypePlacement;
        h.storageMode = MTLStorageModeShared;
        h.size = 64 << 20;
        gHeap = [gDevice newHeapWithDescriptor:h];
        MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
        s.minFilter = s.magFilter = MTLSamplerMinMagFilterLinear;
        id<MTLSamplerState> linear = [gDevice newSamplerStateWithDescriptor:s];
        s.mipFilter = MTLSamplerMipFilterLinear;
        id<MTLSamplerState> levels = [gDevice newSamplerStateWithDescriptor:s];
        gVertexBytes = (NSUInteger)number("VERTEXBYTES", (int)gVertexBytes);
        const BOOL same = getenv("OBJECTS") != NULL && strcmp(getenv("OBJECTS"), "same") == 0, times = number("TIMES", 0) != 0;
        const int shift = number("SHIFT", 0), flight = MAX(number("FLIGHT", 1), 1), copies = number("READCOPY", 0);
        NSMutableArray<id<MTLBuffer>> *vertices = [NSMutableArray array];
        for (int i = 0; i < flight; i++) {
            [vertices addObject:[gDevice newBufferWithLength:gVertexBytes options:MTLResourceStorageModeShared]];
        }
        NSMutableDictionary<NSNumber *, id<MTLTexture>> *screens = [NSMutableDictionary dictionary];
        NSMutableDictionary<NSString *, id<MTLTexture>> *kept = [NSMutableDictionary dictionary]; // with TIMES: what a picture samples has been there for long

        NSMutableDictionary<NSNumber *, Picture *> *all = nil;
        NSString *name = nil;
        id<MTLCommandBuffer> buffer = nil;
        id<MTLRenderCommandEncoder> encoder = nil;
        id<MTLBuffer> own = nil;
        Picture *into = nil;
        MTLPixelFormat second = MTLPixelFormatInvalid;
        BOOL laid = NO; // the second colour is there
        int level = 0, width = 0, height = 0, draws = 0, pictures = 0, failed = 0;
        NSUInteger used = 0;
        NSData *real = nil; // the corners of the next draw, if they are known
        BOOL strip = NO;
        uint64_t began = 0;
        const int rounds = atoi(argv[3]);
        for (int round = 0; round < rounds; round++) {
            for (NSString *line in lines) {
                @autoreleasepool {
                    NSArray<NSString *> *words = [line componentsSeparatedByString:@" "];
                    NSMutableData *const numbers = [NSMutableData dataWithLength:(words.count + 1) * sizeof(int)];
                    int *const n = numbers.mutableBytes;
                    for (NSUInteger i = 1; i < words.count; i++) {
                        n[i - 1] = words[i].intValue;
                    }
                    if ([words[0] isEqual:@"PICTURE"]) {
                        name = words[1];
                        all = [NSMutableDictionary dictionary];
                        own = vertices[(NSUInteger)(pictures++ % flight)];
                        used = 0;
                        buffer = [queue commandBuffer];
                        began = cpu();
                    } else if ([words[0] isEqual:@"TEXTURE"]) {
                        Picture *p = all[@(n[0])] = [Picture new];
                        p->width = (NSUInteger)n[1], p->height = (NSUInteger)n[2], p->format = (MTLPixelFormat)n[3], p->levels = (NSUInteger)n[4], p->place = n[5], p->screen = n[6], p->memoryless = n[7] != 0;
                        NSString *key = [NSString stringWithFormat:@"%@.%d", name, n[0]];
                        p->texture = p->screen >= 0 ? screens[@(p->screen)] : times ? kept[key] : nil;
                        if (p->texture == nil && p->place < 0) {
                            p->texture = made(p, p->width, p->height);
                            if (!p->memoryless) {
                                fill(p->texture, (uint32_t)(p->screen >= 0 ? 1000 + p->screen : n[0]));
                            }
                            if (p->screen >= 0) {
                                screens[@(p->screen)] = p->texture;
                            } else if (times) {
                                kept[key] = p->texture;
                            }
                        }
                    } else if ([words[0] isEqual:@"PASS"]) {
                        [encoder endEncoding];
                        const char begins = (char)[words[5] characterAtIndex:0];
                        into = all[@(n[0])], level = n[1], width = n[2], height = n[3];
                        if (into->place >= 0 && level == 0 && (into->texture == nil || (begins != 'L' && !same))) {
                            const BOOL whole = into->levels > 1;
                            into->texture = made(into, whole ? into->width : (NSUInteger)width, whole ? into->height : (NSUInteger)height);
                        }
                        MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
                        d.colorAttachments[0].texture = into->texture;
                        d.colorAttachments[0].level = (NSUInteger)level;
                        d.colorAttachments[0].loadAction = begins == 'L' ? MTLLoadActionLoad : begins == 'C' ? MTLLoadActionClear : MTLLoadActionDontCare;
                        d.colorAttachments[0].storeAction = MTLStoreActionStore;
                        Picture *beside = n[6] >= 0 ? all[@(n[6])] : nil;
                        if (beside == nil && n[5] > 0) { // one that the driver leaves out, as no draw uses it
                            beside = [Picture new];
                            beside->format = MTLPixelFormatRGBA16Float, beside->levels = 1, beside->place = beside->screen = -1, beside->memoryless = YES;
                            beside->texture = made(beside, MAX(into->texture.width >> level, 1u), MAX(into->texture.height >> level, 1u));
                        }
                        second = beside != nil ? beside->format : MTLPixelFormatInvalid;
                        if (beside != nil) {
                            d.colorAttachments[1].texture = beside->texture;
                            d.colorAttachments[1].loadAction = MTLLoadActionDontCare;
                            d.colorAttachments[1].storeAction = MTLStoreActionDontCare;
                        }
                        d.renderTargetWidth = (NSUInteger)width;
                        d.renderTargetHeight = (NSUInteger)height;
                        encoder = [buffer renderCommandEncoderWithDescriptor:d];
                        laid = NO;
                        draws = 0;
                        const simd_float4 by = {1.5f / 3840, 0.5f / 2160, -0.5f / 3840, 1.5f / 2160};
                        [encoder setVertexBuffer:own offset:0 atIndex:0];
                        [encoder setFragmentBytes:&by length:sizeof(by) atIndex:0];
                    } else if ([words[0] isEqual:@"CORNERS"]) {
                        strip = n[0] != 0;
                        real = [NSData dataWithBytes:&n[2] length:(NSUInteger)n[1] * 2 * sizeof(int)];
                    } else if ([words[0] isEqual:@"DRAW"]) {
                        char kind = (char)[words[1] characterAtIndex:0];
                        const int *window = &n[3], quads = MIN(n[7], kMostQuads), *boxes = &n[8], *rest = boxes + 4 * n[7], textures = *rest++;
                        kind = kind == 'c' && second == MTLPixelFormatInvalid ? 'b' : kind;
                        const int moves = into->screen >= 0 ? shift * round : 0;
                        const int left = MIN(window[0] > 0 || window[2] < width ? window[0] + moves : 0, width - 1), top = MIN(window[1], height - 1);
                        const int right = MIN(window[2] + moves, width), bottom = MIN(window[3], height);
                        const int many = MAX(quads * 6, (int)(real.length / 2 / sizeof(int)));
                        if (window[2] <= window[0] || window[3] <= window[1] || used + (NSUInteger)many * sizeof(struct Corner) + 256 > gVertexBytes) {
                            real = nil;
                            continue;
                        }
                        struct Corner *c = (struct Corner *)((uint8_t *)own.contents + used);
                        draws++;
                        for (int q = 0; q < quads; q++) {
                            const int *box = &boxes[4 * q], by = box[0] <= 0 && box[2] >= width ? 0 : moves;
                            corners(&c[q * 6], (const int[4]){box[0] + by, box[1], box[2] + by, box[3]}, width, height,
                                    (simd_float4){(draws * 37 % 101) / 101.0f, (draws * 53 % 103) / 103.0f, 0, 0.4f + (draws % 5) / 10.0f});
                        }
                        BOOL several = NO;
                        for (int t = 0; t < textures; t++, rest += 1 + 4 * n[7]) {
                            Picture *p = all[@(rest[0])];
                            p->texture = p->texture ?: made(p, p->width, p->height);
                            id<MTLTexture> texture = p->texture;
                            if (p == into) { // the level before the one that is drawn
                                texture = [texture newTextureViewWithPixelFormat:p->format textureType:MTLTextureType2D levels:NSMakeRange((NSUInteger)MAX(level - 1, 0), 1) slices:NSMakeRange(0, 1)];
                            }
                            several |= texture.mipmapLevelCount > 1;
                            const int by = p->screen >= 0 ? shift * round : 0;
                            for (int q = 0; q < quads; q++) {
                                const int *box = &rest[1 + 4 * q];
                                from(&c[q * 6], t, (const int[4]){box[0] + by, box[1], box[2] + by, box[3]}, texture);
                            }
                            [encoder setFragmentTexture:texture atIndex:(NSUInteger)t];
                        }
                        [encoder setScissorRect:(MTLScissorRect){(NSUInteger)left, (NSUInteger)top, (NSUInteger)MAX(right - left, 1), (NSUInteger)MAX(bottom - top, 1)}];
                        [encoder setFragmentSamplerState:several ? levels : linear atIndex:0];
                        [encoder setRenderPipelineState:pipelineOf(kind, kind == 'c' ? 0 : textures, n[1] != 0, n[2] != 0, into->format, second, laid && kind == 't')];
                        laid |= kind == 'c';
                        if (real != nil) {
                            struct Corner box[6 * kMostQuads];
                            memcpy(box, c, (NSUInteger)quads * 6 * sizeof(*c));
                            const int there = (int)(real.length / 2 / sizeof(int));
                            placed(c, real.bytes, there, boxes, quads, width, height);
                            for (int k = 0; k < there; k++) {
                                const struct Corner *const own6 = &box[6 * MIN(k / 6, quads - 1)];
                                const simd_float2 at = simd_clamp(c[k].tint.xy, simd_make_float2(0, 0), simd_make_float2(1, 1));
                                for (int t = 0; t < 3; t++) {
                                    c[k].from[t] = own6[0].from[t] + at * (own6[4].from[t] - own6[0].from[t]);
                                }
                                c[k].tint = (simd_float4){own6[0].tint.x, own6[0].tint.y, c[k].tint.z, own6[0].tint.w};
                            }
                        }
                        [encoder setVertexBufferOffset:used atIndex:0];
                        [encoder drawPrimitives:real != nil && strip ? MTLPrimitiveTypeTriangleStrip : MTLPrimitiveTypeTriangle vertexStart:0
                                    vertexCount:real != nil ? real.length / 2 / sizeof(int) : (NSUInteger)quads * 6];
                        used += ((NSUInteger)many * sizeof(struct Corner) + 255) / 256 * 256;
                        real = nil;
                    } else if ([words[0] isEqual:@"END"]) {
                        [encoder endEncoding];
                        encoder = nil;
                        fprintf(stderr, "PICTURE %s.%d\n", name.UTF8String, round);
                        const uint64_t encoded = cpu();
                        [buffer commit];
                        if (pictures % flight != 0) {
                            continue;
                        }
                        [buffer waitUntilCompleted];
                        if (buffer.status != MTLCommandBufferStatusCompleted) {
                            failed++;
                            printf("%s.%d FAILED: %s\n", name.UTF8String, round, buffer.error.localizedDescription.UTF8String);
                        } else if (times) {
                            printf(number("TIMES", 0) == 2 ? "%s.%d encoding %.3f, running %.3f million instructions\n" : "%s.%d encoding %.3f ms, running %.3f ms of the processor\n", name.UTF8String, round, (encoded - began) / 1e6, (cpu() - encoded) / 1e6);
                        } else {
                            uint64_t others = 0;
                            for (NSNumber *key in [all.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
                                Picture *p = all[key];
                                others = p->screen < 0 && !p->memoryless && p->texture != nil ? others * 31 + numberOf(p->texture) : others;
                            }
                            printf("%s.%d screen %016llx others %016llx", name.UTF8String, round, numberOf(all[@0]->texture), others);
                            if (copies > 0 && (round + 1) % copies == 0) {
                                printf(" sampled %016llx", sampled(queue, all[@0]->texture, linear));
                            }
                            printf("\n");
                        }
                        fflush(stdout);
                    }
                }
            }
        }
        waits(number("WAITS", 0));
        void (*tell)(uint64_t *) = NULL, (*tellHidden)(uint64_t *) = NULL;
        for (uint32_t i = 0; i < _dyld_image_count() && tell == NULL; i++) {
            void *image = strstr(_dyld_get_image_name(i), "BroadcomV3D71MTLDriver") != NULL ? dlopen(_dyld_get_image_name(i), RTLD_NOLOAD) : NULL;
            tell = image != NULL ? (void (*)(uint64_t *))dlsym(image, "BroadcomV3D71TogetherCounts") : NULL;
            tellHidden = image != NULL ? (void (*)(uint64_t *))dlsym(image, "BroadcomV3D71HiddenCounts") : NULL;
        }
        uint64_t c[8] = {0}, gone[3] = {0};
        if (tell != NULL) {
            tell(c);
        }
        if (tellHidden != NULL) {
            tellHidden(gone);
        }
        fprintf(stderr, "recorded: %llu passes drawn with the one before, %llu times some of them early, %llu cells of that; %llu copies set aside, %llu passes could not wait, %llu copies not stored, %llu cells made later; "
                        "%llu draws left out, %llu drawn around what covers them, %llu cells less to colour\n",
                c[0], c[1], c[2], c[3], c[4], c[5], c[6], gone[0], gone[1], gone[2] / 4096);
        return failed != 0;
    }
}
