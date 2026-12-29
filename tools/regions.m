// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  regions.m
//
//  regions <regions.metallib> cases: what a compositor does with its screen: a pass into it, one that reads a part of it, one into it again; that part is read with a sampler that begins again and from
//  one picture on, with an offset out of a buffer, by the second of two numbers from the vertices, through a view, and through another texture over the same surface, which may be drawn into, too.
//  regions <regions.metallib> <seed> <passes>: passes of 64 draws each, whose functions, vertices, uniforms, textures and samplers are chosen by chance, for tools/regions.sh. With V3DREADS=<file>
//  the plug-in says which pixels of its textures each may read, and the V3D in software which it did read.
//  Among what chance gives: triangles between the pixels, thin ones, some that go far beyond the window, that are seen from the side or go behind the eye; strips, indices and instances;
//  views of another format, of a level or a slice; two textures over one surface; a texture whose memory the function reads as a buffer; every way of a sampler to go beyond the edge; four samples.
//  With functions of tools/regions-functions.py there are uniforms among them where numbers end, too.
//
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <simd/simd.h>

extern id<MTLDevice> pretendDevice(void);

struct Args {
    simd_float4x4 place;
    simd_float2x2 turn;
    simd_float2 scale, offset, low, high, taps[4];
    simd_int2 pixels;
    int count, which;
    simd_float4 spare;
};
struct Vertex {
    float at[4], uv[2], other[2];
};
enum { W = 150, H = 107, kDraws = 64, kMostVertices = 18 };

static uint64_t gSeed;
static uint32_t chance(uint32_t of)
{
    gSeed = gSeed * 6364136223846793005ull + 1442695040888963407ull;
    return (uint32_t)(gSeed >> 33) % of;
}
static float any(float low, float high)
{
    return low + (high - low) * (float)chance(1 << 20) / (float)(1 << 20);
}

static id<MTLDevice> gDevice;

static void fill(id<MTLTexture> texture)
{
    for (NSUInteger level = 0; level < texture.mipmapLevelCount; level++) {
        const NSUInteger w = MAX(texture.width >> level, 1), h = MAX(texture.height >> level, 1);
        NSMutableData *pixels = [NSMutableData dataWithLength:4 * w * h];
        for (NSUInteger k = 0; k < 4 * w * h; k++) {
            ((uint8_t *)pixels.mutableBytes)[k] = (uint8_t)chance(256);
        }
        for (NSUInteger slice = 0; slice < texture.arrayLength; slice++) {
            [texture replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:level slice:slice withBytes:pixels.bytes bytesPerRow:4 * w bytesPerImage:0];
        }
    }
}

/// Textures of several kinds, and those that are views of others or lie over the same memory
static NSArray<id<MTLTexture>> *textures(NSMutableDictionary<NSValue *, id<MTLBuffer>> *under)
{
    NSMutableArray<id<MTLTexture>> *all = [NSMutableArray array];
    static const uint32_t sizes[][2] = {{64, 64}, {300, 200}, {33, 77}, {16, 8}, {1, 9}, {256, 31}, {4096, 24}};
    for (int k = 0; k < 7; k++) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:sizes[k][0] height:sizes[k][1] mipmapped:NO];
        d.usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
        d.storageMode = MTLStorageModeShared;
        id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
        fill(t);
        [all addObject:t];
        [all addObject:[t newTextureViewWithPixelFormat:MTLPixelFormatBGRA8Unorm_sRGB]];
    }
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:200 height:120 mipmapped:YES];
    d.textureType = MTLTextureType2DArray;
    d.arrayLength = 3;
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> deep = [gDevice newTextureWithDescriptor:d];
    fill(deep);
    for (NSUInteger level = 0; level < 3; level++) {
        [all addObject:[deep newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm textureType:MTLTextureType2D levels:NSMakeRange(level, 1) slices:NSMakeRange(level, 1)]];
    }
    [all addObject:[deep newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm textureType:MTLTextureType2D levels:NSMakeRange(0, 4) slices:NSMakeRange(1, 1)]];
    // a surface that two textures have, and one more that takes its lines two by two for one
    const size_t w = 128, h = 96;
    IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @(w), (id)kIOSurfaceHeight: @(h), (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfaceBytesPerRow: @(4 * w),
                                                                       (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA')});
    d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead;
    [all addObject:[gDevice newTextureWithDescriptor:d iosurface:surface plane:0]];
    fill(all.lastObject);
    [all addObject:[gDevice newTextureWithDescriptor:d iosurface:surface plane:0]];
    // and a buffer's memory
    id<MTLBuffer> buffer = [gDevice newBufferWithLength:4 * 64 * 64 options:MTLResourceStorageModeShared];
    d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:64 height:64 mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    [all addObject:[buffer newTextureWithDescriptor:d offset:0 bytesPerRow:4 * 64]];
    fill(all.lastObject);
    under[[NSValue valueWithNonretainedObject:all.lastObject]] = buffer;
    d.height = 32;
    [all addObject:[buffer newTextureWithDescriptor:d offset:4 * 64 * 16 bytesPerRow:4 * 64]];
    under[[NSValue valueWithNonretainedObject:all.lastObject]] = buffer;
    return all;
}

static uint32_t vertices(struct Vertex *v, bool strip)
{
    const uint32_t shapes = 1 + chance(3), kind = chance(8);
    uint32_t n = 0;
    const bool deep = chance(4) == 0; // seen from its side
    for (uint32_t i = 0; i < shapes; i++) {
        const float spread = kind == 7 ? 40 : kind == 6 ? 3 : 1;
        float x[2] = {any(-spread, spread), any(-spread, spread)}, y[2] = {any(-spread, spread), any(-spread, spread)}, u[2] = {any(-0.3f, 1.3f), any(-0.3f, 1.3f)}, w[2] = {any(-0.3f, 1.3f), any(-0.3f, 1.3f)};
        if (kind == 0) { // whole pixels and as large in the texture as here
            for (int k = 0; k < 2; k++) {
                x[k] = (float)chance(W + 1) / W * 2 - 1;
                y[k] = (float)chance(H + 1) / H * 2 - 1;
                u[k] = x[k] / 2 + 0.5f;
                w[k] = y[k] / 2 + 0.5f;
            }
        } else if (kind == 1) { // hardly a pixel across
            x[1] = x[0] + any(0, 0.02f);
        } else if (chance(12) == 0) {
            u[0] += 1e4f; // far beyond the texture
        }
        const bool triangle = kind == 5;
        const uint32_t count = strip || triangle ? (triangle && !strip ? 3 : 4) : 6;
        static const uint8_t corners[6] = {0, 1, 2, 2, 1, 3};
        float depths[4];
        for (int k = 0; k < 4; k++) {
            depths[k] = deep ? any(0.2f, 3) : 1;
        }
        if (deep && chance(6) == 0) {
            depths[chance(4)] = any(-1, 0); // behind the eye
        }
        for (uint32_t k = 0; k < count; k++, n++) {
            const uint32_t c = strip ? k : corners[k];
            float px = x[c & 1], py = y[c >> 1];
            if (triangle || kind == 4) {
                px += any(-0.7f, 0.7f);
                py += any(-0.7f, 0.7f);
            }
            const float q = depths[c];
            v[n] = (struct Vertex){{px * q, py * q, 0.5f * q, q}, {u[c & 1], w[c >> 1]}, {u[c >> 1] * 0.7f, w[c & 1]}};
        }
        if (strip) {
            break;
        }
    }
    return n;
}

static void quad(struct Vertex *v, float left, float top, float right, float bottom, const float uv[4], const float other[4])
{
    static const uint8_t corners[6] = {0, 1, 2, 2, 1, 3};
    for (int k = 0; k < 6; k++) {
        const int x = corners[k] & 1, y = corners[k] >> 1;
        v[k] = (struct Vertex){{x != 0 ? right : left, y != 0 ? bottom : top, 0, 1}, {uv[2 * x], uv[2 * y + 1]}, {other[2 * x], other[2 * y + 1]}};
    }
}

static unsigned cases(id<MTLRenderPipelineState> (^pipeline)(NSString *, NSString *, NSUInteger), id<MTLCommandQueue> queue)
{
    unsigned failed = 0;
    const size_t w = 640, h = 384;
    for (NSString *how in @[@"plain", @"repeat", @"beside", @"second", @"view", @"twin", @"twinwrites"]) @autoreleasepool {
#define IS(name) [how isEqualToString:@name]
        IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @(w), (id)kIOSurfaceHeight: @(h), (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfaceBytesPerRow: @(4 * w),
                                                                           (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA')});
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
        d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
        id<MTLTexture> screen = [gDevice newTextureWithDescriptor:d iosurface:surface plane:0], twin = [gDevice newTextureWithDescriptor:d iosurface:surface plane:0];
        d.width = d.height = 64;
        id<MTLTexture> little = [gDevice newTextureWithDescriptor:d], own = [gDevice newTextureWithDescriptor:d];
        fill(own);
        MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
        s.minFilter = s.magFilter = MTLSamplerMinMagFilterLinear;
        s.sAddressMode = s.tAddressMode = IS("repeat") ? MTLSamplerAddressModeRepeat : MTLSamplerAddressModeClampToEdge;
        id<MTLSamplerState> sampler = [gDevice newSamplerStateWithDescriptor:s];
        const float whole[4] = {0, 0, 1, 1}, begins = IS("repeat") ? 1 : 0;
        const float part[4] = {begins + 128.0f / w, begins + 96.0f / h, begins + 192.0f / w, begins + 160.0f / h};
        for (int picture = 0; picture < 3; picture++) { // (twice, so that there are copies for sampling)
            id<MTLCommandBuffer> buffer = [queue commandBuffer];
            void (^pass)(id<MTLTexture>, id<MTLTexture>, NSString *, float, float, float, float, const float *, const float *, simd_float2) =
                ^(id<MTLTexture> into, id<MTLTexture> from, NSString *f, float left, float top, float right, float bottom, const float *uv, const float *other, simd_float2 offset) {
                MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
                p.colorAttachments[0].texture = into;
                p.colorAttachments[0].loadAction = MTLLoadActionLoad;
                p.colorAttachments[0].storeAction = MTLStoreActionStore;
                id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:p];
                struct Vertex v[6];
                quad(v, left, top, right, bottom, uv, other);
                const struct Args c = {.scale = {1, 1}, .offset = offset};
                [e setRenderPipelineState:pipeline(@"v_plain", f, 1)];
                [e setVertexBytes:v length:sizeof(v) atIndex:0];
                [e setFragmentBytes:&c length:sizeof(c) atIndex:0];
                [e setFragmentTexture:from atIndex:0];
                [e setFragmentSamplerState:sampler atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
                [e endEncoding];
            };
            const float *const read = part, *const none = whole;
            const simd_float2 nowhere = {0, 0}, away = {200.0f / w, 0};
            pass(screen, own, @"known_plain", -0.8f, 0.8f, 0.6f, -0.7f, whole, whole, nowhere);
            pass(little, IS("view") ? [screen newTextureViewWithPixelFormat:MTLPixelFormatBGRA8Unorm_sRGB] : IS("twin") ? twin : screen,
                 IS("beside") ? @"known_scaled" : IS("second") ? @"known_second" : @"known_plain", -1, 1, 1, -1, IS("second") ? none : read, read, IS("beside") ? away : nowhere);
            if (IS("twinwrites")) {
                pass(twin, own, @"known_plain", -0.5f, 0.5f, 0, 0, whole, whole, nowhere);
            }
            pass(screen, little, @"known_plain", 0.1f, -0.1f, 0.9f, -0.9f, whole, whole, nowhere);
            [buffer commit];
            [buffer waitUntilCompleted];
            failed += buffer.status != MTLCommandBufferStatusCompleted;
        }
        CFRelease(surface);
#undef IS
    }
    return failed;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc != 4 && (argc != 3 || strcmp(argv[2], "cases") != 0)) {
            fprintf(stderr, "regions <regions.metallib> cases | <seed> <passes>\n");
            return 2;
        }
        gDevice = pretendDevice();
        if (gDevice == nil || [gDevice.name rangeOfString:@"V3D"].location == NSNotFound) {
            fprintf(stderr, "regions: no V3D\n");
            return 2;
        }
        gSeed = strtoull(argv[2], NULL, 0);
        NSError *error = nil;
        id<MTLLibrary> library = [gDevice newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error];
        NSMutableArray<NSString *> *looks = [NSMutableArray array], *others = [NSMutableArray array];
        for (NSString *name in [library.functionNames sortedArrayUsingSelector:@selector(compare:)]) {
            if (![name hasPrefix:@"v_"]) {
                [looks addObject:name];
            } else if ([name hasPrefix:@"v_any"]) {
                [others addObject:name];
            }
        }
        NSMutableDictionary<NSString *, id<MTLRenderPipelineState>> *pipelines = [NSMutableDictionary dictionary];
        id<MTLRenderPipelineState> (^pipeline)(NSString *, NSString *, NSUInteger) = ^id<MTLRenderPipelineState>(NSString *v, NSString *f, NSUInteger samples) {
            NSString *key = [NSString stringWithFormat:@"%@ %@ %lu", v, f, (unsigned long)samples];
            if (pipelines[key] == nil) {
                MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
                d.vertexFunction = [library newFunctionWithName:v];
                d.fragmentFunction = [library newFunctionWithName:f];
                d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
                d.rasterSampleCount = samples;
                if ([v isEqualToString:@"v_given"]) {
                    static const MTLVertexFormat formats[3] = {MTLVertexFormatFloat4, MTLVertexFormatFloat2, MTLVertexFormatFloat2};
                    static const NSUInteger offsets[3] = {offsetof(struct Vertex, at), offsetof(struct Vertex, uv), offsetof(struct Vertex, other)};
                    for (NSUInteger k = 0; k < 3; k++) {
                        d.vertexDescriptor.attributes[k].format = formats[k];
                        d.vertexDescriptor.attributes[k].offset = offsets[k];
                    }
                    d.vertexDescriptor.layouts[0].stride = sizeof(struct Vertex);
                }
                NSError *why = nil;
                pipelines[key] = [gDevice newRenderPipelineStateWithDescriptor:d error:&why];
                if (pipelines[key] == nil) {
                    fprintf(stderr, "regions: %s: %s\n", key.UTF8String, why.localizedDescription.UTF8String);
                    exit(1);
                }
            }
            return pipelines[key];
        };
        id<MTLCommandQueue> queue = [gDevice newCommandQueue];
        if (argc == 3) {
            const unsigned failed = cases(pipeline, queue);
            printf("regions: the cases, %u failed\n", failed);
            return failed != 0;
        }
        NSMutableDictionary<NSValue *, id<MTLBuffer>> *under = [NSMutableDictionary dictionary];
        NSArray<id<MTLTexture>> *all = textures(under);
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:90 height:50 mipmapped:NO];
        d.textureType = MTLTextureType2DArray;
        d.arrayLength = 2;
        id<MTLTexture> slices = [gDevice newTextureWithDescriptor:d];
        fill(slices);
        unsigned failed = 0, draws = 0;
        for (int pass = 0; pass < atoi(argv[3]); pass++) @autoreleasepool {
            const NSUInteger samples = chance(5) == 0 ? 4 : 1;
            d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:W height:H mipmapped:NO];
            d.usage = MTLTextureUsageRenderTarget;
            d.sampleCount = samples;
            d.textureType = samples == 4 ? MTLTextureType2DMultisample : MTLTextureType2D;
            d.storageMode = MTLStorageModePrivate;
            MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
            p.colorAttachments[0].texture = [gDevice newTextureWithDescriptor:d];
            p.colorAttachments[0].loadAction = MTLLoadActionClear;
            p.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLCommandBuffer> buffer = [queue commandBuffer];
            id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:p];
            for (int k = 0; k < kDraws; k++, draws++) {
                NSString *f = looks[chance((uint32_t)looks.count)];
                const BOOL straight = [@[@"known_straight", @"known_centroid", @"known_flat"] containsObject:f];
                NSString *v = straight ? @"v_straight" : others.count != 0 ? others[chance((uint32_t)others.count)] : @[@"v_plain", @"v_given", @"v_matrix", @"v_instances"][chance(4)];
                [e setRenderPipelineState:pipeline(v, f, samples)];
                struct Vertex corners[kMostVertices + 2];
                const bool strip = chance(4) == 0;
                const uint32_t count = vertices(corners + 2, strip), instances = [v isEqualToString:@"v_instances"] || (others.count != 0 && chance(3) == 0) ? 1 + chance(3) : 1;
                corners[0] = corners[2]; // (two that no draw has: whoever forgets the base vertex takes them for others)
                corners[1] = corners[2 + count / 2];
                struct Args c = {.scale = {any(-1.5f, 1.5f), any(0.1f, 1.5f)}, .offset = {any(-0.3f, 0.3f), any(-0.3f, 0.3f)}, .low = {any(0, 0.4f), any(0, 0.4f)}, .high = {any(0.5f, 1), any(0.5f, 1)},
                                 .pixels = {(int)chance(20) - 10, (int)chance(20) - 10}, .count = (int)chance(5), .which = (int)chance(4)};
                if (others.count != 0 && chance(3) == 0) { // where numbers end, for functions that were made by chance
                    static const int wholes[] = {INT32_MIN, INT32_MIN + 1, INT32_MAX, -1, 0, 16384, 32768, -32768, 65535, 65536, 1 << 24};
                    static const float floats[] = {0, -0.0f, 1, -1, 0.5f, 65504, 1e6f, -1e6f, 16777216, 1e20f, 1e-9f, 1e-30f, NAN, INFINITY};
                    simd_float2 *const some[4] = {&c.scale, &c.offset, &c.low, &c.high};
                    c.pixels[chance(2)] = wholes[chance(11)];
                    for (int n = 0; n < 2; n++) {
                        (*some[chance(4)])[chance(2)] = floats[chance(14)];
                    }
                }
                const float a = any(0, 6.3f);
                c.turn = (simd_float2x2){{{cosf(a), sinf(a)}, {-sinf(a), cosf(a)}}};
                c.place = matrix_identity_float4x4;
                c.place.columns[3] = (simd_float4){any(-0.3f, 0.3f), any(-0.3f, 0.3f), 0, 1};
                for (int n = 0; n < 4; n++) {
                    c.taps[n] = (simd_float2){any(-0.2f, 0.2f), any(-0.2f, 0.2f)};
                }
                id<MTLTexture> t = all[chance((uint32_t)all.count)], u = all[chance((uint32_t)all.count)];
                [e setFragmentTexture:[f isEqualToString:@"known_slice"] ? slices : t atIndex:0];
                [e setFragmentTexture:u atIndex:1];
                [e setFragmentBytes:&c length:sizeof(c) atIndex:0];
                [e setVertexBytes:&c length:sizeof(c) atIndex:1];
                // (now and then a function's uniforms are the very memory of a texture)
                id<MTLBuffer> own = chance(3) == 0 ? under[[NSValue valueWithNonretainedObject:t]] : nil;
                if (own != nil) {
                    memcpy(own.contents, &c, sizeof(c));
                    [e setFragmentBuffer:own offset:0 atIndex:0];
                }
                MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
                static const MTLSamplerAddressMode modes[] = {MTLSamplerAddressModeClampToEdge, MTLSamplerAddressModeRepeat, MTLSamplerAddressModeMirrorRepeat, MTLSamplerAddressModeClampToZero,
                                                              MTLSamplerAddressModeMirrorClampToEdge, MTLSamplerAddressModeClampToBorderColor, MTLSamplerAddressModeClampToEdge};
                s.sAddressMode = modes[chance(7)];
                s.tAddressMode = modes[chance(7)];
                s.minFilter = s.magFilter = chance(4) == 0 ? MTLSamplerMinMagFilterNearest : MTLSamplerMinMagFilterLinear;
                s.maxAnisotropy = chance(20) == 0 ? 4 : 1;
                if (chance(10) == 0) {
                    s.normalizedCoordinates = NO;
                    s.maxAnisotropy = 1;
                    s.sAddressMode = s.tAddressMode = MTLSamplerAddressModeClampToEdge;
                }
                [e setFragmentSamplerState:[gDevice newSamplerStateWithDescriptor:s] atIndex:0];
                const NSUInteger left = chance(3) == 0 ? chance(W / 2) : 0, top = chance(3) == 0 ? chance(H / 2) : 0;
                [e setScissorRect:(MTLScissorRect){left, top, chance(3) == 0 ? 1 + chance((uint32_t)(W - left)) : W - left, chance(3) == 0 ? 1 + chance((uint32_t)(H - top)) : H - top}];
                [e setViewport:chance(4) == 0 ? (MTLViewport){any(-60, 60), any(-60, 60), any(10, 300), any(10, 300), 0, 1} : (MTLViewport){0, 0, W, H, 0, 1}];
                const MTLPrimitiveType type = strip ? MTLPrimitiveTypeTriangleStrip : MTLPrimitiveTypeTriangle;
                const uint32_t way = chance(3);
                if (way == 0) { // by indices, the other way round and two vertices on
                    const bool small = chance(2) == 0;
                    id<MTLBuffer> indices = [gDevice newBufferWithLength:4 * kMostVertices options:MTLResourceStorageModeShared];
                    for (uint32_t n = 0; n < count; n++) {
                        if (small) {
                            ((uint16_t *)indices.contents)[n] = (uint16_t)(count - 1 - n);
                        } else {
                            ((uint32_t *)indices.contents)[n] = count - 1 - n;
                        }
                    }
                    [e setVertexBytes:corners length:sizeof(corners) atIndex:0];
                    [e drawIndexedPrimitives:type indexCount:count indexType:small ? MTLIndexTypeUInt16 : MTLIndexTypeUInt32 indexBuffer:indices indexBufferOffset:0 instanceCount:instances baseVertex:2
                                baseInstance:0];
                } else if (way == 1) {
                    [e setVertexBytes:corners length:sizeof(corners) atIndex:0];
                    [e drawPrimitives:type vertexStart:2 vertexCount:count instanceCount:instances];
                } else {
                    [e setVertexBuffer:[gDevice newBufferWithBytes:corners + 2 length:sizeof(corners[0]) * count options:MTLResourceStorageModeShared] offset:0 atIndex:0];
                    [e drawPrimitives:type vertexStart:0 vertexCount:count instanceCount:instances];
                }
            }
            [e endEncoding];
            [buffer commit];
            [buffer waitUntilCompleted];
            if (buffer.status != MTLCommandBufferStatusCompleted) {
                fprintf(stderr, "regions: pass %d: %s\n", pass, buffer.error.localizedDescription.UTF8String);
                failed++;
            }
        }
        printf("regions: %u draws, %u passes failed\n", draws, failed);
        return failed != 0;
    }
}
