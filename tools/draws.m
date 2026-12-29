// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  draws.m
//
//  draws <plug-in bundle> [kind]: what the processor does for one draw of each kind, for a pass and for a new texture, without any GPU (V3DPRETEND): instructions
//  and cycles of the thread that encodes. For comparing two builds. PROFILE=<seconds>: one kind over and over, for `sample`.
//  The kind "films": draws whose fragment function has numbers in a buffer that may come again (BroadcomV3D71KnownDraws.h), 40 in each pass. For comparing with V3DKNOWN=0.
//  To build it: xcrun clang -O2 -fobjc-arc -fmodules -framework Foundation -framework Metal -IBroadcomV3D71 -o build/draws tools/draws.m
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <libproc.h>
#import "BroadcomV3D71Interface.h"

@interface NSObject (WhatMetalCalls)
- (id)initWithInfo:(const struct BroadcomV3D71Info *)info;
- (void)_setAcceleratorService:(id)service;
- (void)initLimits;
- (void)initFeatureQueries;
- (void)initWorkarounds;
@end

extern int thread_selfcounts(int type, void *counts, size_t bytes); // of this thread: instructions, cycles (libsystem_kernel)

struct Count { uint64_t instructions, cycles; };
static struct Count now(void)
{
    struct Count c = {0};
    if (thread_selfcounts(1, &c, sizeof(c)) != 0) {
        perror("thread_selfcounts");
        exit(1);
    }
    return c;
}
static uint64_t whole(void)
{
    struct rusage_info_v4 usage = {0};
    proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&usage);
    return usage.ri_instructions;
}

static NSString *const kSource = @"#include <metal_stdlib>\nusing namespace metal;\n"
    "struct V { float4 at [[position]]; float2 uv; float4 colour; };\n"
    "struct U { float4x4 m; float4 colour; uint kind; float a, b, c; };\n"
    "vertex V plain_v(uint i [[vertex_id]], constant float4 *rects [[buffer(0)]], constant float2 &size [[buffer(1)]]) {\n"
    "  const float2 c = float2(i & 1, i >> 1), p = rects[0].xy + c * rects[0].zw; V o; o.at = float4(p.x / size.x * 2 - 1, 1 - p.y / size.y * 2, 0, 1); o.uv = c; o.colour = 1; return o; }\n"
    "struct A { float4 at [[attribute(0)]]; float2 uv [[attribute(1)]]; float4 colour [[attribute(2)]]; };\n"
    "vertex V layer_v(A in [[stage_in]], constant U &u [[buffer(1)]]) { V o; o.at = u.m * in.at; o.uv = in.uv; o.colour = in.colour * u.colour; return o; }\n"
    "vertex float4 given_v(uint i [[vertex_id]], constant float4 &at [[buffer(0)]]) { const float2 c = float2(i & 1, i >> 1); return float4(at.xy + c * at.zw, 0, 1); }\n"
    "fragment float4 given_f(constant float4 &k [[buffer(0)]]) { return k; }\n"
    "fragment float4 picture_f(V in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) { return t.sample(s, in.uv); }\n"
    "fragment float4 layer_f(V in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], constant U &u [[buffer(0)]]) {\n"
    "  float4 c = in.colour; if (u.kind == 1) c *= t.sample(s, in.uv); else if (u.kind == 2) c = saturate(c * u.a + u.b); else if (u.kind == 3) c = c.zyxw; return c; }\n";

/// A function that is long enough for a program of its own for known numbers
static NSString *const kLong = @"#include <metal_stdlib>\nusing namespace metal;\nstruct V { float4 at [[position]]; float2 uv; float4 colour; };\n"
    "fragment float4 film_f(V in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], constant float4 *k [[buffer(0)]]) {\n"
    "  float3 c = t.sample(s, in.uv).xyz; c = saturate(c.x * k[0].xyz + c.y * k[1].xyz + c.z * k[2].xyz + k[3].xyz);\n"
    "  c = select(powr(c * k[4].xyz + k[5].xyz, k[6].xyz), c * k[7].xyz, c < k[8].xyz); c = c.x * k[9].xyz + c.y * k[10].xyz + c.z * k[11].xyz;\n"
    "  return float4(select(powr(c, k[12].xyz) * k[13].xyz + k[14].xyz, c * k[15].xyz, c < k[16].xyz), 1); }\n"
    "vertex V film_v(uint i [[vertex_id]], constant float4 &at [[buffer(0)]]) { const float2 c = float2(i & 1, i >> 1); V o; o.at = float4(at.xy + c * at.zw, 0, 1); o.uv = c; o.colour = 1; return o; }\n";

/// And with what the GPU has no unit for: twenty attributes, and the place in the triangle
static NSString *kindsBesides(void)
{
    NSMutableString *source = [NSMutableString stringWithString:@"struct M {"];
    for (int i = 0; i < 20; i++) {
        [source appendFormat:@" float2 a%d [[attribute(%d)]];", i, i];
    }
    [source appendString:@" };\nvertex V many_v(M in [[stage_in]]) { float2 s = 0;"];
    for (int i = 0; i < 20; i++) {
        [source appendFormat:@" s = s.yx + in.a%d;", i];
    }
    [source appendString:@" V o; o.at = float4(s, 0, 1); o.uv = s; o.colour = 1; return o; }\n"
        "fragment float4 corner_f(V in [[stage_in]], float3 w [[barycentric_coord]]) { return in.colour + float4(w, 1); }\n"];
    return source;
}

static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLLibrary> gLibrary;

static id<MTLTexture> texture(NSUInteger width, NSUInteger height)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:width height:height mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    return [gDevice newTextureWithDescriptor:d];
}

static id<MTLRenderPipelineState> pipeline(NSString *vertex, NSString *fragment, BOOL blends)
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [gLibrary newFunctionWithName:vertex];
    d.fragmentFunction = [gLibrary newFunctionWithName:fragment];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    d.colorAttachments[0].blendingEnabled = blends;
    d.colorAttachments[0].destinationRGBBlendFactor = d.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    if ([vertex isEqual:@"layer_v"]) {
        const MTLVertexFormat f[3] = {MTLVertexFormatFloat4, MTLVertexFormatFloat2, MTLVertexFormatUChar4Normalized};
        const NSUInteger at[3] = {0, 16, 24};
        for (int i = 0; i < 3; i++) {
            d.vertexDescriptor.attributes[i].format = f[i];
            d.vertexDescriptor.attributes[i].offset = at[i];
        }
        d.vertexDescriptor.layouts[0].stride = 32;
    }
    if ([vertex isEqual:@"many_v"]) {
        for (NSUInteger i = 0; i < 20; i++) {
            d.vertexDescriptor.attributes[i].format = MTLVertexFormatFloat2;
            d.vertexDescriptor.attributes[i].offset = 8 * i;
        }
        d.vertexDescriptor.layouts[0].stride = 160;
    }
    NSError *error = nil;
    id<MTLRenderPipelineState> made = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
    if (made == nil) {
        printf("draws: FAILED: %s\n", error.localizedDescription.UTF8String);
        exit(1);
    }
    return made;
}

/// What draws of films cost, encoding alone and all of the process with the jobs, whose thread compares the numbers again
static void films(id<MTLTexture> screen, id<MTLTexture> picture, id<MTLSamplerState> sampler)
{
    static const char *const names[] = {"the same numbers in a buffer", "the same numbers as bytes", "other numbers in each draw", "other numbers in each draw, after thousands of these", "other numbers in each fourth"};
    id<MTLLibrary> library = [gDevice newLibraryWithSource:kLong options:nil error:NULL];
    MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
    p.vertexFunction = [library newFunctionWithName:@"film_v"];
    p.fragmentFunction = [library newFunctionWithName:@"film_f"];
    p.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    id<MTLBuffer> numbers = [gDevice newBufferWithLength:1 << 20 options:0];
    for (int kind = 0; kind < 5; kind++) {
        id<MTLRenderPipelineState> state = [gDevice newRenderPipelineStateWithDescriptor:p error:NULL];
        for (uint32_t i = 0; i < (1 << 20) / 512; i++) {
            float *const k = (float *)(void *)((uint8_t *)numbers.contents + 512 * i);
            for (int n = 0; n < 68; n++) {
                k[n] = 0.3f + 0.01f * (float)n;
            }
        }
        enum { kPasses = 10, kIn = 40, kRounds = 40 };
        struct Count least = {UINT64_MAX, UINT64_MAX};
        uint64_t all = UINT64_MAX;
        uint32_t other = 1;
        for (int round = 0; round < (kind == 3 ? 4 : 1) * kRounds; round++) {
            @autoreleasepool {
                const uint64_t began = whole();
                uint64_t instructions = 0, cycles = 0;
                id<MTLCommandBuffer> last = nil;
                for (int n = 0; n < kPasses; n++) {
                    id<MTLCommandBuffer> b = last = [gQueue commandBuffer];
                    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
                    d.colorAttachments[0].texture = screen;
                    d.colorAttachments[0].loadAction = MTLLoadActionLoad;
                    d.colorAttachments[0].storeAction = MTLStoreActionStore;
                    id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:d];
                    [e setRenderPipelineState:state];
                    [e setFragmentTexture:picture atIndex:0];
                    [e setFragmentSamplerState:sampler atIndex:0];
                    [e setFragmentBuffer:numbers offset:0 atIndex:0];
                    for (NSUInteger k = 0; k < kIn; k++) {
                        const float at[4] = {(float)k * 0.01f, 0, 0.5f, 0.5f};
                        const NSUInteger place = 512 * (k + kIn * (NSUInteger)n);
                        uint8_t *const bytes = (uint8_t *)numbers.contents + place;
                        if (kind == 2 || kind == 3 || (kind == 4 && k % 4 == 0)) {
                            *(uint32_t *)(void *)bytes = 0x3f000000 + other++;
                        }
                        const struct Count before = now();
                        [e setVertexBytes:at length:16 atIndex:0];
                        if (kind == 1) {
                            [e setFragmentBytes:bytes length:512 atIndex:0];
                        } else {
                            [e setFragmentBufferOffset:place atIndex:0];
                        }
                        [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
                        const struct Count after = now();
                        instructions += after.instructions - before.instructions;
                        cycles += after.cycles - before.cycles;
                    }
                    [e endEncoding];
                    [b commit];
                }
                [last waitUntilCompleted];
                if (round < 3) { // (its program is made meanwhile)
                    usleep(300000);
                }
                all = MIN(all, whole() - began);
                least.instructions = MIN(least.instructions, instructions);
                least.cycles = MIN(least.cycles, cycles);
            }
        }
        printf("films, %-52s %6llu instructions %6llu cycles a draw; all of the process %6llu\n", names[kind], least.instructions / (kPasses * kIn), least.cycles / (kPasses * kIn), all / (kPasses * kIn));
    }
}

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        if (argc < 2) {
            return 2;
        }
        setenv("V3DPRETEND", "1", 1);
        const struct BroadcomV3D71Info info = {.interfaceVersion = kBroadcomV3D71InterfaceVersion, .patch = 7, .cores = 1, .slices = 4, .qpus = 16,
                                               .virtualAddressBits = 36, .physicalAddressBits = 36, .vertexBytes = 65536};
        [[NSBundle bundleWithPath:@(argv[1])] load];
        gDevice = [[NSClassFromString(@"BroadcomV3D71Device") alloc] initWithInfo:&info];
        [(id)gDevice _setAcceleratorService:nil];
        [(id)gDevice initLimits];
        [(id)gDevice initFeatureQueries];
        [(id)gDevice initWorkarounds];
        NSError *error = nil;
        gLibrary = [gDevice newLibraryWithSource:[kSource stringByAppendingString:kindsBesides()] options:nil error:&error];
        gQueue = [gDevice newCommandQueue];
        MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
        id<MTLSamplerState> nearest = [gDevice newSamplerStateWithDescriptor:sd];
        sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterLinear;
        id<MTLSamplerState> linear = [gDevice newSamplerStateWithDescriptor:sd];
        id<MTLTexture> screen = texture(1920, 1080), pictures[16];
        for (int i = 0; i < 16; i++) {
            pictures[i] = texture(64, 64);
        }
        if (argc > 2 && strcmp(argv[2], "films") == 0) {
            films(screen, pictures[0], linear);
            return 0;
        }
        id<MTLRenderPipelineState> plain[2] = {pipeline(@"plain_v", @"picture_f", YES), pipeline(@"plain_v", @"picture_f", NO)};
        id<MTLRenderPipelineState> corner = pipeline(@"plain_v", @"corner_f", YES), many = pipeline(@"many_v", @"picture_f", YES), given = pipeline(@"given_v", @"given_f", NO);
        setenv("V3DKEYED", "1", 1); // (asked for once, by the first pipeline made: so the environment of the whole run says it)
        id<MTLRenderPipelineState> layers[2] = {pipeline(@"layer_v", @"layer_f", YES), pipeline(@"layer_v", @"layer_f", NO)};
        id<MTLBuffer> rects = [gDevice newBufferWithLength:1 << 20 options:0], uniforms = [gDevice newBufferWithLength:1 << 20 options:0], indices = [gDevice newBufferWithLength:4096 options:0];
        for (uint32_t i = 0; i < (1 << 20) / 256; i++) {
            *(uint32_t *)((uint8_t *)uniforms.contents + 256 * i + 80) = 1; // kind
        }
        static const char *const names[] = {
            "same", "offset of a vertex buffer", "vertex bytes (8)", "fragment texture", "scissor", "the scissor again", "pipeline", "blend colour", "viewport",
            "sampler", "indexed, offset of a buffer", "a layer: attributes, two offsets, texture", "a layer, all set anew (Core Animation)", "a layer with bytes", "by the place in the triangle", "of twenty attributes, offset of their buffer", "all its uniforms new, by bytes (OpenGL)", };
        enum { kKinds = sizeof(names) / sizeof(names[0]), kDraws = 1000 };
        const double profile = getenv("PROFILE") != NULL ? atof(getenv("PROFILE")) : 0;
        const NSArray *wanted = argc > 2 ? [@(argv[2]) componentsSeparatedByString:@","] : nil;
        for (int kind = 0; kind < kKinds; kind++) {
            if (wanted != nil && ![wanted containsObject:[@(kind) stringValue]]) {
                continue;
            }
            struct Count least = {UINT64_MAX, UINT64_MAX}, ending = least;
            const uint64_t until = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + (uint64_t)(profile * 1e9);
            for (int round = 0; round < 12 || (profile != 0 && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < until); round++) {
                @autoreleasepool {
                    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
                    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
                    d.colorAttachments[0].texture = screen;
                    d.colorAttachments[0].loadAction = MTLLoadActionLoad;
                    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:d];
                    const float size[2] = {1920, 1080};
                    const BOOL layer = kind >= 11 && kind <= 13;
                    [e setRenderPipelineState:layer ? layers[0] : kind == 14 ? corner : kind == 15 ? many : kind == 16 ? given : plain[0]];
                    [e setVertexBuffer:rects offset:0 atIndex:0];
                    if (layer) {
                        [e setVertexBuffer:uniforms offset:0 atIndex:1];
                        [e setFragmentBuffer:uniforms offset:0 atIndex:0];
                    } else {
                        [e setVertexBytes:size length:8 atIndex:1];
                    }
                    [e setFragmentTexture:pictures[0] atIndex:0];
                    [e setFragmentSamplerState:nearest atIndex:0];
                    struct Count before = {0};
                    for (NSUInteger k = 0; k < kDraws + 16; k++) {
                        if (k == 16) {
                            before = now();
                        }
                        switch (kind) {
                        case 1: [e setVertexBufferOffset:16 * k atIndex:0]; break;
                        case 2: [e setVertexBytes:size length:8 atIndex:1]; break;
                        case 3: [e setFragmentTexture:pictures[k % 16] atIndex:0]; break;
                        case 4: [e setScissorRect:(MTLScissorRect){k % 100, 0, 100, 100}]; break;
                        case 5: [e setScissorRect:(MTLScissorRect){0, 0, 100, 100}]; break;
                        case 6: [e setRenderPipelineState:plain[k % 2]]; break;
                        case 7: [e setBlendColorRed:(float)k green:0 blue:0 alpha:0]; break;
                        case 8: [e setViewport:(MTLViewport){(double)(k % 10), 0, 1900, 1080, 0, 1}]; break;
                        case 9: [e setFragmentSamplerState:k % 2 ? linear : nearest atIndex:0]; break;
                        case 10: case 14: case 15: [e setVertexBufferOffset:16 * k atIndex:0]; break;
                        case 11:
                            [e setVertexBufferOffset:256 * k atIndex:1];
                            [e setFragmentBufferOffset:256 * k atIndex:0];
                            [e setFragmentTexture:pictures[k % 16] atIndex:0];
                            break;
                        case 12:
                            [e setRenderPipelineState:layers[k % 2]];
                            [e setVertexBuffer:rects offset:128 * k atIndex:0];
                            [e setVertexBuffer:uniforms offset:256 * k atIndex:1];
                            [e setFragmentBuffer:uniforms offset:256 * k atIndex:0];
                            [e setFragmentTexture:pictures[k % 16] atIndex:0];
                            [e setFragmentSamplerState:k % 2 ? linear : nearest atIndex:0];
                            [e setScissorRect:(MTLScissorRect){k % 100, 0, 100, 100}];
                            break;
                        case 13:
                            [e setVertexBuffer:rects offset:128 * k atIndex:0];
                            [e setVertexBytes:(uint8_t *)uniforms.contents + 256 * k length:96 atIndex:1];
                            [e setFragmentBytes:(uint8_t *)uniforms.contents + 256 * k length:96 atIndex:0];
                            [e setFragmentTexture:pictures[k % 16] atIndex:0];
                            break;
                        case 16: {
                            const float at[4] = {(float)k, (float)round, 0.03f, 0.05f}, colour[4] = {1, 0, (float)k, (float)round};
                            [e setVertexBytes:at length:16 atIndex:0];
                            [e setFragmentBytes:colour length:16 atIndex:0];
                            break;
                        }
                        default: break;
                        }
                        if (kind == 10) {
                            [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:6 indexType:MTLIndexTypeUInt16 indexBuffer:indices indexBufferOffset:0];
                        } else {
                            [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
                        }
                    }
                    const struct Count after = now();
                    least.instructions = MIN(least.instructions, after.instructions - before.instructions);
                    least.cycles = MIN(least.cycles, after.cycles - before.cycles);
                    const struct Count began = now();
                    [e endEncoding];
                    [buffer commit];
                    e = nil;
                    buffer = nil;
                    const struct Count ended = now();
                    ending.instructions = MIN(ending.instructions, ended.instructions - began.instructions);
                    ending.cycles = MIN(ending.cycles, ended.cycles - began.cycles);
                }
            }
            printf("draw, %-42s %6llu instructions %6llu cycles; end and commit, for each draw: %5llu\n", names[kind], least.instructions / kDraws, least.cycles / kDraws,
                   ending.instructions / kDraws);
        }
        if (wanted != nil && ![wanted containsObject:@"passes"]) {
            return 0;
        }
        // passes: each part of it by itself, the least of many rounds
        for (int way = 0; way < 4; way++) {
            static const char *const ways[] = {"passes of one draw, 20 in a command buffer", "each with a new texture that the next samples", "each in a command buffer of its own", "clears alone, 20 in a command buffer"};
            struct Count least[6];
            memset(least, 0xff, sizeof(least));
            uint64_t all = UINT64_MAX;
            const uint64_t until = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + (uint64_t)(profile * 1e9);
            for (int round = 0; round < 60 || (profile != 0 && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < until); round++) {
                @autoreleasepool {
                    struct Count sum[6] = {{0}}, a, b;
#define PART(n, ...) a = now(); __VA_ARGS__; b = now(); sum[n].instructions += b.instructions - a.instructions; sum[n].cycles += b.cycles - a.cycles
                    const uint64_t began = whole();
                    id<MTLCommandBuffer> buffer = nil, last = nil;
                    PART(0, buffer = [gQueue commandBuffer]);
                    id<MTLTexture> before = pictures[0], into = pictures[1];
                    for (int n = 0; n < 20; n++) {
                        if (way == 1) {
                            PART(1, into = texture(300, 200));
                        }
                        MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
                        d.colorAttachments[0].texture = into;
                        d.colorAttachments[0].loadAction = MTLLoadActionClear;
                        d.colorAttachments[0].storeAction = MTLStoreActionStore;
                        id<MTLRenderCommandEncoder> e = nil;
                        PART(2, e = [buffer renderCommandEncoderWithDescriptor:d]);
                        const float size[2] = {300, 200};
                        if (way != 3) {
                            PART(3, [e setRenderPipelineState:plain[0]];
                            [e setVertexBuffer:rects offset:0 atIndex:0];
                            [e setVertexBytes:size length:8 atIndex:1];
                            [e setFragmentTexture:before atIndex:0];
                            [e setFragmentSamplerState:nearest atIndex:0];
                            [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4]);
                        }
                        PART(4, [e endEncoding]; e = nil);
                        if (way == 2) {
                            last = buffer;
                            PART(5, [buffer commit]);
                            PART(0, buffer = [gQueue commandBuffer]);
                        }
                        if (way == 1) {
                            before = into;
                        }
                    }
                    if (way != 2) {
                        last = buffer;
                        PART(5, [buffer commit]);
                    }
                    [last waitUntilCompleted];
                    all = MIN(all, whole() - began);
                    for (int k = 0; k < 6; k++) {
                        least[k].instructions = MIN(least[k].instructions, sum[k].instructions);
                    }
                }
            }
            printf("%s, for each pass: command buffer %llu, texture %llu, encoder %llu, draw %llu, end %llu, commit %llu; the whole process %llu\n", ways[way],
                   least[0].instructions / 20, least[1].instructions / 20, least[2].instructions / 20, least[3].instructions / 20, least[4].instructions / 20,
                   least[5].instructions / 20, all / 20);
        }
    }
    return 0;
}
