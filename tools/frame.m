// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  frame.m
//
//  frame <folder> [<random series, 20 if not said>]: passes that draw into a part of their pictures, for tools/frame.sh: whether the GPU is told of a frame that ends where the draws end, and of no smaller
//  one. Each case is a series of command buffers whose pictures are read when all is done, into <folder>/<case>.raw. It says "case <name> <frames>": what each pass has to have, "128x64", or
//  "-" where that is not asked. All pictures are 330 x 200 pixels, no multiple of a tile, if the case does not say otherwise. "random-wild<n>" are draws of all kinds, of which only our own pictures are
//  compared.
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

extern id<MTLDevice> pretendDevice(void);

@interface MTLRenderPassAttachmentDescriptor (Private)
@property (nonatomic) BOOL yInvert;
@end
@interface NSObject (Private)
- (void)setLineWidth:(float)width; // of a render encoder
@end

enum { W = 330, H = 200 };
static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLLibrary> gLibrary;
static NSString *gFolder;
static MTLPixelFormat gFormat = MTLPixelFormatRGBA8Unorm; // of the pictures: four bytes a pixel

static NSString *const kSource = @"#include <metal_stdlib>\n using namespace metal;\n"
    "struct V { float4 at [[position]]; float4 colour; float2 uv; float size [[point_size]]; };\n"
    "struct In { float4 box; float4 colour; float depth; };\n" // left, top, right, bottom as parts of the viewport
    "static V corner(uint id, constant In &in) { float2 p = float2(id & 1, id >> 1), q = mix(in.box.xy, in.box.zw, p); return {float4(q.x * 2 - 1, 1 - q.y * 2, in.depth, 1), in.colour, p, 9}; }\n"
    "vertex V v_box(uint id [[vertex_id]], constant In &in [[buffer(0)]]) { return corner(id, in); }\n"
    "struct Gap { float2 from, nobody, to; };\n" // of whose words a program that reads one after the other loads some into nowhere
    "vertex V v_gap(uint id [[vertex_id]], constant Gap &g [[buffer(0)]]) { float2 p = float2(id & 1, id >> 1), q = g.from + (g.to - g.from) * p; return {float4(q.x * 2 - 1, 1 - q.y * 2, 0.5, 1), float4(0.9, 0.3, 0.1, 1), p, 9}; }\n"
    "struct Layered { V v; uint layer [[render_target_array_index]]; };\n"
    "vertex Layered v_layer(uint id [[vertex_id]], uint n [[instance_id]], constant In &in [[buffer(0)]]) { return {corner(id, in), n}; }\n"
    "struct Porter { V v; uint port [[viewport_array_index]]; };\n"
    "vertex Porter v_port(uint id [[vertex_id]], uint n [[instance_id]], constant In &in [[buffer(0)]]) { return {corner(id, in), n}; }\n"
    "vertex V v_writes(uint id [[vertex_id]], constant In &in [[buffer(0)]], device float4 *out [[buffer(3)]]) { V v = corner(id, in); out[id] = v.at; return v; }\n"
    "struct Corner { packed_float4 at; };\n" // of the wild series: places as they are, before the division
    "vertex V v_corners(uint id [[vertex_id]], constant Corner *c [[buffer(1)]], constant In &in [[buffer(0)]]) { return {float4(c[id].at), in.colour, float2(id & 1, id >> 1 & 1), 9}; }\n"
    "struct Given { float4 at [[attribute(0)]]; };\n"
    "vertex V v_given(Given g [[stage_in]], uint n [[instance_id]], constant In &in [[buffer(0)]]) { return {g.at + float4(0.25 * n, 0, 0, 0), in.colour, g.at.xy, 9}; }\n"
    "kernel void k_moves(device float *c [[buffer(0)]], constant float4 &by [[buffer(1)]], uint n [[thread_position_in_grid]]) { c[n] = c[n] * by[0] + by[n % 4]; }\n"
    "fragment float4 f_shade(V v [[stage_in]]) { uint2 p = uint2(v.at.xy); return float4(v.colour.rgb * float3(v.uv, float((p.x * 7 + p.y * 13) & 63) / 63) * v.colour.a, v.colour.a); }\n"
    "fragment float4 f_flat(V v [[stage_in]]) { return v.colour; }\n"
    "struct Two { float4 a [[color(0)]], b [[color(1)]]; };\n"
    "fragment Two f_two(V v [[stage_in]]) { return {v.colour, v.colour.bgra}; }\n"
    "fragment float4 f_reads(V v [[stage_in]], float4 was [[color(0)]]) { return was.gbra * 0.75 + v.colour * 0.25; }\n"
    "fragment float4 f_samples(V v [[stage_in]], texture2d<float> t [[texture(0)]]) { return t.sample(sampler(filter::linear), v.uv); }\n"
    "fragment float4 f_mixes(V v [[stage_in]], texture2d_ms<float> t [[texture(0)]]) { uint2 p = uint2(v.at.xy); return (t.read(p, 0) + t.read(p, 1) + t.read(p, 2) + t.read(p, 3)) / 4; }\n"
    "fragment float4 f_keeps(V v [[stage_in]], device float4 *to [[buffer(1)]]) { uint2 p = uint2(v.at.xy); to[p.y * 330 + p.x] = v.colour.bgra; return v.colour; }\n"
    "fragment float4 f_shows(V v [[stage_in]], device const float4 *from [[buffer(1)]]) { uint2 p = uint2(v.at.xy); return from[p.y * 330 + p.x]; }\n"
    "fragment float4 f_late(V v [[stage_in]], constant uint &way [[buffer(1)]]) { float4 c = v.colour; if (way == 1) { return c.gbra; } for (uint i = 0; i < 3; i++) { c.xy = fract(c.yx * 1.5 + 0.1); } return c; }\n";

struct In { float box[4], colour[4], depth, more[3]; };
struct How { BOOL blends, listed; NSUInteger samples; MTLPixelFormat depth; NSUInteger colours; };

static id<MTLRenderPipelineState> state(NSString *vertex, NSString *fragment, struct How how)
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [gLibrary newFunctionWithName:vertex];
    d.fragmentFunction = [gLibrary newFunctionWithName:fragment];
    d.rasterSampleCount = MAX(how.samples, 1u);
    d.depthAttachmentPixelFormat = how.depth;
    d.supportIndirectCommandBuffers = how.listed;
    d.inputPrimitiveTopology = ![vertex isEqualToString:@"v_layer"] && ![vertex isEqualToString:@"v_port"] ? MTLPrimitiveTopologyClassUnspecified : MTLPrimitiveTopologyClassTriangle;
    for (NSUInteger i = 0; i < MAX(how.colours, 1u); i++) {
        d.colorAttachments[i].pixelFormat = gFormat;
        d.colorAttachments[i].blendingEnabled = how.blends;
        d.colorAttachments[i].destinationRGBBlendFactor = d.colorAttachments[i].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    }
    if ([vertex isEqualToString:@"v_given"]) {
        d.vertexDescriptor.attributes[0].format = MTLVertexFormatFloat4;
        d.vertexDescriptor.attributes[0].bufferIndex = 1;
        d.vertexDescriptor.layouts[1].stride = 16;
    }
    NSError *error = nil;
    id<MTLRenderPipelineState> made = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
    if (made == nil) {
        printf("frame: FAILED: no pipeline of %s and %s: %s\n", vertex.UTF8String, fragment.UTF8String, error.localizedDescription.UTF8String);
        exit(1);
    }
    return made;
}

static id<MTLTexture> texture(MTLPixelFormat format, NSUInteger layers, NSUInteger samples, NSUInteger levels)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:W height:H mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = format == gFormat && samples == 1 ? MTLStorageModeShared : MTLStorageModePrivate;
    d.textureType = samples > 1 ? MTLTextureType2DMultisample : layers > 1 ? MTLTextureType2DArray : MTLTextureType2D;
    d.sampleCount = samples;
    d.arrayLength = layers;
    d.mipmapLevelCount = levels;
    return [gDevice newTextureWithDescriptor:d];
}

/// A colour without memory: with one that no draw touches the pass's tiles are of 64 x 64 pixels, else of 64 x 32
static id<MTLTexture> fleeting(NSUInteger samples)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:gFormat width:W height:H mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget;
    d.storageMode = MTLStorageModeMemoryless;
    d.textureType = samples > 1 ? MTLTextureType2DMultisample : MTLTextureType2D;
    d.sampleCount = samples;
    return [gDevice newTextureWithDescriptor:d];
}

/// A picture with something else in each pixel
static id<MTLTexture> noise(NSUInteger layers, NSUInteger levels, uint32_t seed)
{
    id<MTLTexture> t = texture(gFormat, layers, 1, levels);
    NSMutableData *bytes = [NSMutableData dataWithLength:W * H * 4];
    for (NSUInteger layer = 0; layer < layers; layer++) {
        for (NSUInteger level = 0; level < levels; level++) {
            for (NSUInteger i = 0; i < W * H; i++) {
                seed = seed * 1664525 + 1013904223;
                ((uint32_t *)bytes.mutableBytes)[i] = seed >> 7 | 0xff000000;
            }
            [t replaceRegion:MTLRegionMake2D(0, 0, W >> level, H >> level) mipmapLevel:level slice:layer withBytes:bytes.bytes bytesPerRow:(W >> level) * 4 bytesPerImage:0];
        }
    }
    return t;
}

static MTLRenderPassDescriptor *passInto(id<MTLTexture> t, MTLLoadAction loads)
{
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    d.colorAttachments[0].texture = t;
    d.colorAttachments[0].loadAction = loads;
    d.colorAttachments[0].storeAction = MTLStoreActionStore;
    d.colorAttachments[0].clearColor = MTLClearColorMake(0.2, 0.4, 0.6, 1);
    return d;
}

/// A rectangle of the viewport's parts, in this colour
static void put(id<MTLRenderCommandEncoder> e, float left, float top, float right, float bottom, float red, float green, float blue, float alpha)
{
    const struct In in = {{left, top, right, bottom}, {red, green, blue, alpha}, 0.5f, {0}};
    [e setVertexBytes:&in length:sizeof(in) atIndex:0];
}
static void box(id<MTLRenderCommandEncoder> e, float left, float top, float right, float bottom, float red, float green, float blue, float alpha)
{
    put(e, left, top, right, bottom, red, green, blue, alpha);
    [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
}
static void scissor(id<MTLRenderCommandEncoder> e, NSUInteger left, NSUInteger top, NSUInteger right, NSUInteger bottom)
{
    [e setScissorRect:(MTLScissorRect){left, top, right - left, bottom - top}];
}

static void store(NSString *name, NSArray<id<MTLTexture>> *pictures, id<MTLBuffer> numbers)
{
    NSMutableData *all = [NSMutableData data];
    for (id<MTLTexture> t in pictures) {
        for (NSUInteger layer = 0; layer < t.arrayLength; layer++) {
            for (NSUInteger level = 0; level < t.mipmapLevelCount; level++) {
                NSMutableData *bytes = [NSMutableData dataWithLength:(W >> level) * (H >> level) * 4];
                [t getBytes:bytes.mutableBytes bytesPerRow:(W >> level) * 4 bytesPerImage:bytes.length fromRegion:MTLRegionMake2D(0, 0, W >> level, H >> level) mipmapLevel:level slice:layer];
                [all appendData:bytes];
            }
        }
    }
    if (numbers != nil) {
        [all appendBytes:numbers.contents length:numbers.length];
    }
    [all writeToFile:[gFolder stringByAppendingFormat:@"/%@.raw", name] atomically:YES];
}

static unsigned jobs(void) // files in the folder of the jobs, if there is one
{
    unsigned count = 0;
    for (NSString *file in getenv("V3DLISTS") != NULL ? [NSFileManager.defaultManager contentsOfDirectoryAtPath:@(getenv("V3DLISTS")) error:NULL] : @[]) {
        count += [file hasPrefix:@"job-"] && ![file containsString:@"-layer"];
    }
    return count;
}

/// A case: its passes into one picture, which are encoded by `draws`
static void run(NSString *name, NSString *frames, NSArray<id<MTLTexture>> *pictures, id<MTLBuffer> numbers, void (^draws)(id<MTLCommandBuffer> buffer))
{
    const unsigned first = jobs();
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    draws(buffer);
    [buffer commit];
    [buffer waitUntilCompleted];
    if (buffer.error != nil && !([name hasPrefix:@"taken-back"] && [buffer.error.localizedDescription containsString:@"left out"])) {
        printf("%s: FAILED: %s\n", name.UTF8String, buffer.error.localizedDescription.UTF8String);
    }
    printf("case %s %s %u %u\n", name.UTF8String, frames.UTF8String, first, jobs());
    store(name, pictures, numbers);
}

/// One pass that keeps its picture
static void one(NSString *name, NSString *frame, id<MTLRenderPipelineState> with, void (^draws)(id<MTLRenderCommandEncoder> e))
{
    id<MTLTexture> into = noise(1, 1, 3);
    run(name, frame, @[into], nil, ^(id<MTLCommandBuffer> buffer) {
        id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:passInto(into, MTLLoadActionLoad)];
        [e setRenderPipelineState:with];
        draws(e);
        [e endEncoding];
    });
}

static uint32_t gSeed;
static uint32_t any(uint32_t most)
{
    gSeed = gSeed * 1664525 + 1013904223;
    return (gSeed >> 8) % most;
}

/// Passes into two pictures, one of which often samples the other between them: what a pass leaves in the copy for sampling is seen as well
static void series(uint32_t number)
{
    gSeed = 77 * number + 5;
    NSArray<id<MTLTexture>> *const t = @[noise(1, 1, number), noise(1, 1, number + 100)];
    id<MTLRenderPipelineState> const over = state(@"v_box", @"f_shade", (struct How){.blends = YES}), flat = state(@"v_box", @"f_flat", (struct How){0}), samples = state(@"v_box", @"f_samples", (struct How){0});
    run([NSString stringWithFormat:@"random%u", number], @"-", t, nil, ^(id<MTLCommandBuffer> buffer) {
        for (int p = 0; p < 8; p++) {
            const uint32_t into = any(2);
            id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:passInto(t[into], any(8) == 0 ? MTLLoadActionClear : MTLLoadActionLoad)];
            for (uint32_t i = any(3) + 1; i > 0; i--) {
                const uint32_t left = any(W - 1), top = any(H - 1);
                if (any(4) != 0) {
                    scissor(e, left, top, left + 1 + any(W - left), top + 1 + any(H - top));
                } else {
                    scissor(e, 0, 0, W, H);
                }
                const uint32_t kind = any(3);
                [e setRenderPipelineState:kind == 0 ? over : kind == 1 ? flat : samples];
                [e setFragmentTexture:t[1 - into] atIndex:0];
                const float x = any(100) / 100.0f, y = any(100) / 100.0f;
                box(e, x, y, x + any(100) / 100.0f, y + any(100) / 100.0f, any(10) / 9.0f, any(10) / 9.0f, any(10) / 9.0f, kind == 0 ? any(10) / 9.0f : 1);
            }
            [e endEncoding];
        }
    });
}

/// Passes of all kinds with draws of all kinds, wherever they fall: into pictures of other sizes, with depth, four samples or a second colour, corners that are cut off or are no numbers, viewports that are
/// turned over, lie between pixels or outside, vertices that a kernel or the processor moves after the draw was encoded, several encoders for a pass. Only our own pictures are compared.
static float place(void) { return (float)any(2400) / 1000 - 1.2f; }
static void wild(uint32_t number)
{
    gSeed = 131 * number + 11;
    enum { kCorners = 24 };
    gFormat = (const MTLPixelFormat[]){MTLPixelFormatRGBA8Unorm, MTLPixelFormatBGRA8Unorm, MTLPixelFormatRGB10A2Unorm, MTLPixelFormatRGBA8Unorm_sRGB}[any(4)];
    const BOOL idle = number % 3 == 0; // a second colour without memory, which no draw touches
    const NSUInteger samples = any(4) == 0 ? 4 : 1, colours = any(4) == 0 || idle ? 2 : 1;
    const MTLPixelFormat depths = any(3) == 0 ? MTLPixelFormatDepth32Float : MTLPixelFormatInvalid;
    NSArray<id<MTLTexture>> *const t = @[noise(1, 1, number), noise(1, 1, number + 100)];
    id<MTLTexture> const four = samples == 4 ? texture(gFormat, 1, 4, 1) : nil, fourToo = samples == 4 ? texture(gFormat, 1, 4, 1) : nil;
    id<MTLTexture> deep = nil;
    if (depths != MTLPixelFormatInvalid) {
        deep = texture(depths, 1, samples, 1);
    }
    NSMutableArray<id<MTLDepthStencilState>> *const tests = [NSMutableArray array];
    for (int i = 0; i < 2; i++) {
        MTLDepthStencilDescriptor *s = [MTLDepthStencilDescriptor new];
        s.depthCompareFunction = i == 0 ? MTLCompareFunctionLessEqual : MTLCompareFunctionAlways;
        s.depthWriteEnabled = YES;
        [tests addObject:[gDevice newDepthStencilStateWithDescriptor:s]];
    }
    NSMutableArray<id<MTLRenderPipelineState>> *const kinds = [NSMutableArray array];
    static NSString *const vertices[8] = {@"v_box", @"v_box", @"v_corners", @"v_corners", @"v_given", @"v_given", @"v_box", @"v_corners"};
    static NSString *const pixels[8] = {@"f_flat", @"f_shade", @"f_flat", @"f_shade", @"f_flat", @"f_shade", @"f_samples", @"f_reads"};
    for (int i = 0; i < 8; i++) {
        [kinds addObject:state(vertices[i], pixels[i], (struct How){.blends = i % 2 == 1 && i != 7, .samples = samples, .depth = depths, .colours = colours})];
    }
    id<MTLRenderPipelineState> const late = state(@"v_box", @"f_late", (struct How){.samples = samples, .depth = depths, .colours = colours}), listed = state(@"v_box", @"f_flat", (struct How){.samples = samples, .depth = depths, .colours = colours, .listed = YES});
    MTLIndirectCommandBufferDescriptor *l = [MTLIndirectCommandBufferDescriptor new];
    l.commandTypes = MTLIndirectCommandTypeDraw;
    l.inheritPipelineState = NO;
    l.inheritBuffers = YES;
    id<MTLIndirectCommandBuffer> const list = [gDevice newIndirectCommandBufferWithDescriptor:l maxCommandCount:1 options:0];
    [[list indirectRenderCommandAtIndex:0] setRenderPipelineState:listed];
    [[list indirectRenderCommandAtIndex:0] drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:1 baseInstance:0];
    id<MTLBuffer> const way = [gDevice newBufferWithLength:16 options:0];
    id<MTLComputePipelineState> const moves = [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:@"k_moves"] error:NULL];
    id<MTLBuffer> const corners = [gDevice newBufferWithLength:10 * kCorners * 16 options:0], indices = [gDevice newBufferWithLength:256 options:0], counts = [gDevice newBufferWithLength:256 options:0];
    id<MTLBuffer> const seen = [gDevice newBufferWithLength:256 options:0];
    float *const c = corners.contents;
    for (int i = 0; i < 8 * kCorners; i++) { // most of them near each other, so that a draw of some is small
        static float middle[2];
        if (i % kCorners == 0) { middle[0] = place(); middle[1] = place(); }
        const uint32_t kind = any(24);
        const float w = kind == 0 ? -0.5f : kind == 1 ? 0 : kind < 6 ? 0.2f + (float)any(30) / 10 : 1, wide = any(6) == 0 ? 1 : 0.2f;
        c[4 * i] = (middle[0] + wide * place()) * w;
        c[4 * i + 1] = (middle[1] + wide * place()) * w;
        c[4 * i + 2] = kind == 7 ? -0.3f : kind == 8 ? 1.4f * w : 0.5f * w;
        c[4 * i + 3] = w;
        if (kind == 9 && any(4) == 0) { c[4 * i + any(4)] = any(2) ? NAN : INFINITY; }
        if (kind == 10 && any(4) == 0) { c[4 * i] = 900; }
    }
    for (int i = 0; i < 128; i++) {
        ((uint16_t *)indices.contents)[i] = i >= 64 && any(12) == 0 ? 0xffff : (uint16_t)any(kCorners); // (where a strip begins again)
    }
    *(MTLDrawPrimitivesIndirectArguments *)counts.contents = (MTLDrawPrimitivesIndirectArguments){.vertexCount = 6, .instanceCount = 1, .vertexStart = 3, .baseInstance = 0};
    __block uint32_t counted = 0;
    void (^draw)(id<MTLRenderCommandEncoder>, uint32_t) = ^(id<MTLRenderCommandEncoder> e, uint32_t into) {
        if (any(3) == 0) {
            const float left = place() * W / 2, top = place() * H / 2, wide = (float)any(W) + (any(3) == 0 ? 0.37f : 0), high = (float)any(H) + (any(3) == 0 ? 0.61f : 0);
            const uint32_t how = any(12) + (number % 5 != 0);
            [e setViewport:(MTLViewport){how == 0 && deep == nil ? NAN : any(3) == 0 ? left : floorf(left), top, how == 2 ? -wide : wide, how == 3 ? -high : high, how == 4 ? 0.3 : 0, how == 5 ? 0.3 : 1}];
        } else if (any(3) == 0) {
            [e setViewport:(MTLViewport){0, 0, W, H, 0, 1}];
        }
        if (any(3) == 0) {
            const uint32_t left = any(120), top = any(70);
            scissor(e, left, top, left + any(120 - left) , top + any(70 - top));
        } else if (any(3) == 0) {
            scissor(e, 0, 0, 120, 70);
        }
        if (any(6) == 0) { [e setCullMode:(MTLCullMode)any(3)]; }
        if (any(8) == 0) { [e setDepthClipMode:(MTLDepthClipMode)any(2)]; }
        if (deep != nil) { [e setDepthStencilState:tests[any(2)]]; }
        const uint32_t kind = any(8);
        [e setRenderPipelineState:kinds[kind]];
        [e setFragmentTexture:t[1 - into] atIndex:0];
        [e setVertexBuffer:corners offset:any(8) * kCorners * 16 atIndex:1];
        const float x = place(), y = place();
        put(e, x, y, x + 0.3f + (float)any(100) / 100, y + 0.3f + (float)any(100) / 100, (float)any(10) / 9, (float)any(10) / 9, (float)any(10) / 9, kind % 2 == 1 ? (float)any(10) / 9 : 1);
        const uint32_t other = any(16);
        if (other == 0) {
            [e executeCommandsInBuffer:list withRange:NSMakeRange(0, 1)];
            return;
        }
        if (other == 1) { // which program it is, is found when the job runs
            [e setRenderPipelineState:late];
            [e setFragmentBuffer:way offset:0 atIndex:1];
            [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
            return;
        }
        static const MTLPrimitiveType types[6] = {MTLPrimitiveTypeTriangleStrip, MTLPrimitiveTypeTriangle, MTLPrimitiveTypeTriangle, MTLPrimitiveTypeTriangleStrip, MTLPrimitiveTypeLine, MTLPrimitiveTypePoint};
        const MTLPrimitiveType type = [vertices[kind] isEqualToString:@"v_box"] ? MTLPrimitiveTypeTriangleStrip : types[any(6)];
        const BOOL lines = type == MTLPrimitiveTypeLine || any(8) == 0; // (which the V3D in software does not draw with a depth offset)
        [e setTriangleFillMode:lines ? MTLTriangleFillModeLines : MTLTriangleFillModeFill];
        if (lines) { [(id)e setLineWidth:any(3) == 0 ? 1 + (float)any(30) : 1]; }
        [e setDepthBias:lines || any(4) != 0 ? 0 : (float)any(3) slopeScale:lines ? 0 : (float)any(2) clamp:0];
        const NSUInteger count = [vertices[kind] isEqualToString:@"v_box"] ? 4 : 3 + any(8), instances = any(6) == 0 ? 2 : 1;
        const NSUInteger from = 4 * any(12) + (type == MTLPrimitiveTypeTriangleStrip && any(2) == 0 ? 128 : 0);
        for (uint32_t again = any(3) + 1; again > 0; again--) {
            switch ([vertices[kind] isEqualToString:@"v_box"] ? 0 : any(5)) {
            case 0: [e drawPrimitives:type vertexStart:0 vertexCount:count instanceCount:instances]; break;
            case 1: [e drawPrimitives:type vertexStart:any(8) vertexCount:count]; break;
            case 2: [e drawIndexedPrimitives:type indexCount:count indexType:MTLIndexTypeUInt16 indexBuffer:indices indexBufferOffset:from]; break;
            case 3: [e drawIndexedPrimitives:type indexCount:count indexType:MTLIndexTypeUInt16 indexBuffer:indices indexBufferOffset:from instanceCount:instances baseVertex:any(5) baseInstance:any(2)]; break;
            default: [e drawPrimitives:type indirectBuffer:counts indirectBufferOffset:0]; break;
            }
        }
    };
    const unsigned first = jobs();
    NSMutableArray<id<MTLCommandBuffer>> *const buffers = [NSMutableArray array]; // one for each pass: the first draw that is left out ends the buffer
    for (int p = 0; p < 10; p++) {
        id<MTLCommandBuffer> const buffer = [gQueue commandBuffer];
        [buffers addObject:buffer];
        const uint32_t into = any(2);
        MTLRenderPassDescriptor *d = passInto(four ?: t[into], p < 1 || any(10) == 0 ? MTLLoadActionClear : MTLLoadActionLoad);
        if (four != nil && (p == 9 || any(5) == 0)) {
            d.colorAttachments[0].storeAction = MTLStoreActionStoreAndMultisampleResolve;
            d.colorAttachments[0].resolveTexture = t[into];
        }
        if (colours == 2) {
            d.colorAttachments[1] = passInto(fourToo ?: t[1 - into], p < 1 || any(10) == 0 ? MTLLoadActionClear : MTLLoadActionLoad).colorAttachments[0];
            if (fourToo == nil) { // (then nothing may sample it)
                d.colorAttachments[1].texture = d.colorAttachments[0].texture == t[0] ? noise(1, 1, 7) : noise(1, 1, 8);
            }
            if (idle) {
                d.colorAttachments[1].texture = fleeting(samples);
                d.colorAttachments[1].loadAction = MTLLoadActionClear;
                d.colorAttachments[1].storeAction = MTLStoreActionDontCare;
            }
        }
        if (deep != nil) {
            d.depthAttachment.texture = deep;
            d.depthAttachment.loadAction = p < 1 || any(6) == 0 ? MTLLoadActionClear : MTLLoadActionLoad;
            d.depthAttachment.storeAction = MTLStoreActionStore;
            d.depthAttachment.clearDepth = 0.7;
        }
        d.renderTargetWidth = any(3) == 0 ? 120 + any(W - 120) : W;
        d.renderTargetHeight = any(3) == 0 ? 70 + any(H - 70) : H;
        const BOOL counts_ = any(4) == 0;
        d.visibilityResultBuffer = counts_ ? seen : nil;
        if (any(4) == 0) {
            id<MTLParallelRenderCommandEncoder> all = [buffer parallelRenderCommandEncoderWithDescriptor:d];
            id<MTLRenderCommandEncoder> parts[2] = {[all renderCommandEncoder], [all renderCommandEncoder]};
            for (int i = 0; i < 2; i++) {
                draw(parts[i], into);
                [parts[i] endEncoding];
            }
            [all endEncoding];
        } else {
            id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:d];
            if (counts_ && counted < 20) { [e setVisibilityResultMode:MTLVisibilityResultModeCounting offset:8 * counted++]; }
            for (uint32_t i = any(4); i > 0; i--) {
                draw(e, into);
                if (samples == 1 && any(8) == 0) { // the pass goes on in another job, which reads what this one drew
                    [e textureBarrier];
                    [e setRenderPipelineState:kinds[6]];
                    [e setFragmentTexture:t[into] atIndex:0];
                    const float x = place(), y = place();
                    box(e, x, y, x + 0.5f, y + 0.5f, 1, 1, 1, 1);
                }
                if (counts_ && any(3) == 0) { [e setVisibilityResultMode:MTLVisibilityResultModeDisabled offset:0]; }
            }
            [e endEncoding];
        }
        if (any(5) == 0) {
            id<MTLComputeCommandEncoder> e = [buffer computeCommandEncoder];
            const float by[4] = {1, 0.1f * place(), 0, 0};
            [e setComputePipelineState:moves];
            [e setBuffer:corners offset:0 atIndex:0];
            [e setBytes:by length:sizeof(by) atIndex:1];
            [e dispatchThreads:MTLSizeMake(4 * 8 * kCorners, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
            [e endEncoding];
        }
    }
    *(uint32_t *)way.contents = 1;
    for (int i = 0; i < 8; i++) {
        c[4 * any(8 * kCorners)] += 0.2f; // after the draws are encoded, before they run
    }
    for (id<MTLCommandBuffer> buffer in buffers) {
        [buffer commit];
        [buffer waitUntilCompleted];
        if (buffer.error != nil) {
            printf("random-wild%u: %s\n", number, buffer.error.localizedDescription.UTF8String); // (a draw left out: both ways say it)
        }
    }
    NSString *const name = [NSString stringWithFormat:@"random-wild%u", number];
    printf("case %s - %u %u\n", name.UTF8String, first, jobs());
    store(name, t, seen);
    gFormat = MTLPixelFormatRGBA8Unorm;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        setbuf(stdout, NULL);
        if (argc < 2) {
            fprintf(stderr, "frame <folder> [<random series>]\n");
            return 2;
        }
        gFolder = @(argv[1]);
        [NSFileManager.defaultManager createDirectoryAtPath:gFolder withIntermediateDirectories:YES attributes:nil error:NULL];
        gDevice = getenv("V3DREAL") != NULL ? MTLCreateSystemDefaultDevice() : pretendDevice();
        gQueue = [gDevice newCommandQueue];
        NSError *error = nil;
        gLibrary = [gDevice newLibraryWithSource:kSource options:nil error:&error];
        if (gLibrary == nil) {
            printf("frame: FAILED: %s\n", error.localizedDescription.UTF8String);
            return 1;
        }
        id<MTLRenderPipelineState> const over = state(@"v_box", @"f_shade", (struct How){.blends = YES}), flat = state(@"v_box", @"f_flat", (struct How){0}), samples = state(@"v_box", @"f_samples", (struct How){0});

        // Where the windows end
        static const struct { const char *name; uint16_t box[4]; const char *frame; } windows[] = {
            {"corner", {10, 10, 90, 50}, "128x64"}, {"to-a-tile", {0, 0, 128, 64}, "128x64"}, {"past-a-tile", {0, 0, 129, 65}, "192x128"}, {"to-the-right", {300, 5, 330, 40}, "330x64"},
            {"to-the-bottom", {5, 190, 64, 200}, "64x200"}, {"last-pixel", {329, 199, 330, 200}, "330x200"}, {"last-but-one", {0, 0, 320, 192}, "320x192"}, {"middle", {130, 70, 190, 120}, "192x128"}, {"first-pixel", {0, 0, 1, 1}, "64x64"},
        };
        for (size_t i = 0; i < sizeof(windows) / sizeof(windows[0]); i++) {
            const uint16_t *w = windows[i].box;
            one(@(windows[i].name), @(windows[i].frame), over, ^(id<MTLRenderCommandEncoder> e) {
                scissor(e, w[0], w[1], w[2], w[3]);
                box(e, 0, 0, 1, 1, 1, 0.5f, 0.25f, 0.6f);
            });
        }
        one(@"two-windows", @"192x192", over, ^(id<MTLRenderCommandEncoder> e) {
            scissor(e, 100, 10, 180, 20);
            box(e, 0, 0, 1, 1, 1, 0.5f, 0.25f, 0.6f);
            scissor(e, 5, 100, 50, 130);
            box(e, 0, 0, 1, 1, 0, 0.5f, 1, 0.6f);
        });
        one(@"viewport", @"192x128", over, ^(id<MTLRenderCommandEncoder> e) {
            [e setViewport:(MTLViewport){20, 30, 120, 60, 0, 1}];
            box(e, 0, 0, 1, 1, 1, 0.5f, 0.25f, 0.6f);
        });
        one(@"viewport-between", @"192x128", over, ^(id<MTLRenderCommandEncoder> e) { // it ends within the tile's first pixel
            [e setViewport:(MTLViewport){20, 30, 108.25, 34.5, 0, 1}];
            box(e, 0, 0, 1, 1, 1, 0.5f, 0.25f, 0.6f);
        });
        one(@"reads", @"128x128", state(@"v_box", @"f_reads", (struct How){0}), ^(id<MTLRenderCommandEncoder> e) {
            scissor(e, 30, 30, 100, 100);
            box(e, 0, 0, 1, 1, 1, 0.5f, 0.25f, 0.6f);
        });
        one(@"points", @"192x64", flat, ^(id<MTLRenderCommandEncoder> e) {
            scissor(e, 0, 0, 170, 50);
            put(e, 0, 0, 0.5f, 0.2f, 1, 1, 0, 1);
            [e drawPrimitives:MTLPrimitiveTypePoint vertexStart:0 vertexCount:4];
        });

        // What the vertices say, with the whole picture for a window: only a pass that something covers is looked at so
        one(@"by-vertices", @"192x64", flat, ^(id<MTLRenderCommandEncoder> e) {
            box(e, 0, 0, 0.5f, 0.3f, 0.3f, 0.9f, 0.1f, 1); // up to 165, 60
        });
        one(@"by-vertices-to-a-tile", @"128x64", flat, ^(id<MTLRenderCommandEncoder> e) {
            box(e, 0, 0, 126.5f / W, 62.5f / H, 0.3f, 0.9f, 0.1f, 1); // (a pixel around a triangle counts as reached)
        });
        one(@"by-vertices-past-a-tile", @"192x128", flat, ^(id<MTLRenderCommandEncoder> e) { // the middle of the next pixel is in it
            box(e, 0, 0, 128.75f / W, 64.75f / H, 0.3f, 0.9f, 0.1f, 1);
        });
        one(@"by-vertices-both", @"256x128", flat, ^(id<MTLRenderCommandEncoder> e) {
            box(e, 0, 0, 0.5f, 0.4f, 0.3f, 0.9f, 0.1f, 1); // it covers a tile, or the other is not looked at
            [e setRenderPipelineState:over];
            box(e, 0.2f, 0.1f, 0.7f, 0.6f, 0.3f, 0.1f, 0.9f, 0.5f);
        });
        one(@"by-vertices-gap", @"128x64", state(@"v_gap", @"f_flat", (struct How){0}), ^(id<MTLRenderCommandEncoder> e) { // (Core Animation clears a strip in its second colour with such a function)
            const float gap[6] = {0, 0, 0.1f, 0.1f, 100.0f / W, 60.0f / H}; // (who does not pass over the gap finds a smaller strip)
            [e setVertexBytes:gap length:sizeof(gap) atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
        });
        one(@"by-vertices-unknown", @"330x200", flat, ^(id<MTLRenderCommandEncoder> e) { // nobody follows a draw of two instances
            box(e, 0, 0, 0.5f, 0.3f, 0.3f, 0.9f, 0.1f, 1);
            put(e, 0.8f, 0.8f, 1, 1, 0.9f, 0.1f, 0.4f, 1);
            [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:2];
        });
        one(@"by-vertices-in-part", @"256x192", flat, ^(id<MTLRenderCommandEncoder> e) { // but its window counts
            box(e, 0, 0, 0.5f, 0.3f, 0.3f, 0.9f, 0.1f, 1);
            scissor(e, 100, 100, 250, 150);
            put(e, 0, 0, 1, 1, 0.9f, 0.1f, 0.4f, 1);
            [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:2];
        });

        one(@"by-vertices-many", @"330x200", flat, ^(id<MTLRenderCommandEncoder> e) { // more draws than are noted: the last is far away
            box(e, 0, 0, 0.3f, 0.5f, 0.3f, 0.9f, 0.1f, 1);
            [e setRenderPipelineState:over];
            for (int i = 0; i < 70; i++) {
                box(e, 0.01f * (float)(i % 10), 0.1f, 0.2f, 0.2f, 0.3f, 0.1f, 0.01f * (float)i, 0.1f);
            }
            box(e, 0.8f, 0.8f, 0.9f, 0.9f, 1, 1, 0.5f, 0.5f);
        });

        // What a draw reaches that covers nothing: what does, before it, ends elsewhere
        one(@"reach-to-a-tile", @"128x200", flat, ^(id<MTLRenderCommandEncoder> e) {
            box(e, 0, 0, 100.0f / W, 1, 0.3f, 0.9f, 0.1f, 1);
            [e setRenderPipelineState:over];
            box(e, 0.1f, 0.1f, 126.5f / W, 0.2f, 0.3f, 0.1f, 0.9f, 0.5f);
        });
        one(@"reach-past-a-tile", @"192x200", flat, ^(id<MTLRenderCommandEncoder> e) {
            box(e, 0, 0, 100.0f / W, 1, 0.3f, 0.9f, 0.1f, 1);
            [e setRenderPipelineState:over];
            box(e, 0.1f, 0.1f, 128.75f / W, 0.2f, 0.3f, 0.1f, 0.9f, 0.5f);
        });
        one(@"reach-below-a-tile", @"330x128", flat, ^(id<MTLRenderCommandEncoder> e) {
            box(e, 0, 0, 1, 64.0f / H, 0.3f, 0.9f, 0.1f, 1);
            [e setRenderPipelineState:over];
            box(e, 0.1f, 0.1f, 0.2f, 64.75f / H, 0.3f, 0.1f, 0.9f, 0.5f);
        });
        for (int wide = 0; wide < 2; wide++) { // the sides of triangles as lines, which OpenGL may ask to be wide. The box covers more than a tile, but none of the GPU's: every tile is loaded
            one(wide ? @"reach-of-wide-lines" : @"reach-of-lines", wide ? @"-" : @"128x128", flat, ^(id<MTLRenderCommandEncoder> e) {
                box(e, 30.0f / W, 10.0f / H, 100.0f / W, 100.0f / H, 0.3f, 0.9f, 0.1f, 1);
                [e setTriangleFillMode:MTLTriangleFillModeLines];
                if (wide && getenv("V3DREAL") == NULL) { [(id)e setLineWidth:24]; }
                box(e, 40.0f / W, 40.0f / H, 120.0f / W, 80.0f / H, 0.3f, 0.1f, 0.9f, 1);
            });
        }

        // A draw that is left out after its window was told, as its viewport is no number: what is told of it is taken back, and the next one's window lies where its was
        const MTLViewport nowhere = {NAN, 0, W, H, 0, 1}, whole = {0, 0, W, H, 0, 1};
        one(@"taken-back", @"64x64", flat, ^(id<MTLRenderCommandEncoder> e) {
            [e setViewport:nowhere];
            box(e, 0, 0, 1, 1, 1, 0, 0, 1);
            [e setViewport:whole];
            scissor(e, 10, 12, 50, 40);
            box(e, 0, 0, 1, 1, 0.3f, 0.9f, 0.1f, 1);
        });
        one(@"taken-back-last", @"64x64", flat, ^(id<MTLRenderCommandEncoder> e) { // and nothing comes after it but the end of the list
            scissor(e, 10, 12, 50, 40);
            box(e, 0, 0, 1, 1, 0.3f, 0.9f, 0.1f, 1);
            scissor(e, 0, 0, W, H);
            [e setViewport:nowhere];
            box(e, 0, 0, 1, 1, 1, 0, 0, 1);
        });

        // Passes that give all tiles something
        void (^small)(id<MTLRenderCommandEncoder>) = ^(id<MTLRenderCommandEncoder> e) {
            scissor(e, 20, 20, 100, 60);
            box(e, 0, 0, 1, 1, 1, 0.5f, 0.25f, 1);
        };
        {
            id<MTLTexture> into = noise(1, 1, 4);
            run(@"clears", @"330x200", @[into], nil, ^(id<MTLCommandBuffer> buffer) {
                id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:passInto(into, MTLLoadActionClear)];
                [e setRenderPipelineState:flat];
                small(e);
                [e endEncoding];
            });
            id<MTLTexture> kept = noise(1, 1, 5), cleared = noise(1, 1, 6);
            run(@"second-clears", @"330x200", @[kept, cleared], nil, ^(id<MTLCommandBuffer> buffer) {
                MTLRenderPassDescriptor *d = passInto(kept, MTLLoadActionLoad);
                d.colorAttachments[1] = passInto(cleared, MTLLoadActionClear).colorAttachments[0];
                id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:d];
                [e setRenderPipelineState:state(@"v_box", @"f_flat", (struct How){.colours = 2})];
                small(e);
                [e endEncoding];
            });
            id<MTLTexture> a = noise(1, 1, 7), b = noise(1, 1, 8);
            run(@"both-keep", @"128x64", @[a, b], nil, ^(id<MTLCommandBuffer> buffer) {
                MTLRenderPassDescriptor *d = passInto(a, MTLLoadActionLoad);
                d.colorAttachments[1] = passInto(b, MTLLoadActionLoad).colorAttachments[0];
                id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:d];
                [e setRenderPipelineState:state(@"v_box", @"f_flat", (struct How){.colours = 2})];
                small(e);
                [e endEncoding];
            });
        }

        // The size of the tiles changes when the pass ends, and its frame when the job is made or runs: both write the start of the binner's list anew
        {
            static const struct { const char *name, *frame, *pixels; BOOL byVertices; } kinds[] = {
                {"idle-colour", "128x64", "f_flat", NO}, {"idle-colour-blends", "128x64", "f_shade", NO}, {"idle-colour-reads", "128x64", "f_reads", NO}, {"idle-colour-by-vertices", "128x64", "f_flat", YES},
                {"idle-colour-late", "128x64", "f_late", NO}, {"no-idle-colour", "128x32", "f_two", NO}, {"no-idle-colour-by-vertices", "128x32", "f_two", YES},
            };
            id<MTLBuffer> const way = [gDevice newBufferWithLength:16 options:0];
            for (size_t i = 0; i < sizeof(kinds) / sizeof(kinds[0]); i++) {
                id<MTLTexture> into = noise(1, 1, 30);
                run(@(kinds[i].name), @(kinds[i].frame), @[into], nil, ^(id<MTLCommandBuffer> buffer) {
                    MTLRenderPassDescriptor *d = passInto(into, MTLLoadActionLoad);
                    d.colorAttachments[1].texture = fleeting(1);
                    d.colorAttachments[1].loadAction = MTLLoadActionClear;
                    d.colorAttachments[1].storeAction = MTLStoreActionDontCare;
                    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:d];
                    [e setRenderPipelineState:state(@"v_box", @(kinds[i].pixels), (struct How){.colours = 2, .blends = strcmp(kinds[i].pixels, "f_shade") == 0})];
                    [e setFragmentBuffer:way offset:0 atIndex:1];
                    if (kinds[i].byVertices) {
                        box(e, 0, 0, 126.5f / W, 30.5f / H, 0.3f, 0.9f, 0.1f, 1);
                    } else {
                        scissor(e, 10, 5, 100, 30);
                        box(e, 0, 0, 1, 1, 0.3f, 0.9f, 0.1f, 0.5f);
                    }
                    [e endEncoding];
                });
            }
        }

        // Four samples: kept in one pass, drawn over in part in a second, read in a third; then resolved
        {
            id<MTLTexture> four = texture(MTLPixelFormatRGBA8Unorm, 1, 4, 1), into = noise(1, 1, 9), resolved = noise(1, 1, 10);
            run(@"samples", @"330x200,128x64,330x200,330x200", @[into, resolved], nil, ^(id<MTLCommandBuffer> buffer) {
                for (int i = 0; i < 2; i++) {
                    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:passInto(four, i == 0 ? MTLLoadActionClear : MTLLoadActionLoad)];
                    [e setRenderPipelineState:state(@"v_box", @"f_shade", (struct How){.samples = 4, .blends = YES})];
                    if (i == 1) { scissor(e, 10, 7, 120, 50); }
                    box(e, 0.1f, 0.13f, 0.77f, 0.71f, i, 1 - i, 0.5f, 0.6f);
                    [e endEncoding];
                }
                id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:passInto(into, MTLLoadActionClear)];
                [e setRenderPipelineState:state(@"v_box", @"f_mixes", (struct How){0})];
                [e setFragmentTexture:four atIndex:0];
                box(e, 0, 0, 1, 1, 1, 1, 1, 1);
                [e endEncoding];
                MTLRenderPassDescriptor *d = passInto(four, MTLLoadActionLoad);
                d.colorAttachments[0].storeAction = MTLStoreActionStoreAndMultisampleResolve;
                d.colorAttachments[0].resolveTexture = resolved;
                e = [buffer renderCommandEncoderWithDescriptor:d];
                [e setRenderPipelineState:state(@"v_box", @"f_flat", (struct How){.samples = 4})];
                small(e);
                [e endEncoding];
            });
        }

        // Depth, in blocks and of an odd size: made whole, changed in part, and tested against
        for (int odd = 0; odd < 2; odd++) {
            MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float width:W - (NSUInteger)odd height:H - (NSUInteger)odd mipmapped:NO];
            t.usage = MTLTextureUsageRenderTarget;
            t.storageMode = MTLStorageModePrivate;
            id<MTLTexture> depth = [gDevice newTextureWithDescriptor:t], into = noise(1, 1, 11);
            MTLDepthStencilDescriptor *s = [MTLDepthStencilDescriptor new];
            s.depthCompareFunction = MTLCompareFunctionLess;
            s.depthWriteEnabled = YES;
            id<MTLDepthStencilState> nearer = [gDevice newDepthStencilStateWithDescriptor:s];
            run(odd ? @"depth-odd" : @"depth", odd ? @"329x199,192x128,256x128" : @"330x200,192x128,256x128", @[into], nil, ^(id<MTLCommandBuffer> buffer) {
                for (int i = 0; i < 3; i++) {
                    MTLRenderPassDescriptor *d = passInto(into, MTLLoadActionLoad);
                    d.depthAttachment.texture = depth;
                    d.depthAttachment.loadAction = i == 0 ? MTLLoadActionClear : MTLLoadActionLoad;
                    d.depthAttachment.storeAction = MTLStoreActionStore;
                    d.depthAttachment.clearDepth = 0.7;
                    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:d];
                    [e setRenderPipelineState:state(@"v_box", @"f_shade", (struct How){.depth = MTLPixelFormatDepth32Float})];
                    [e setDepthStencilState:nearer];
                    if (i != 0) { scissor(e, 10, 20, i == 1 ? 150 : 200, 100); }
                    const struct In in = {{0.1f, 0.1f, i == 2 ? 1 : 0.4f + 0.2f * (float)i, 0.8f}, {i == 0, i == 1, i == 2, 1}, i == 0 ? 0.5f : i == 1 ? 0.3f : 0.4f, {0}};
                    [e setVertexBytes:&in length:sizeof(in) atIndex:0];
                    [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
                    [e endEncoding];
                }
            });
            id<MTLTexture> other = noise(1, 1, 12);
            run(odd ? @"depth-odd-not-kept" : @"depth-not-kept", @"192x128", @[other], nil, ^(id<MTLCommandBuffer> buffer) {
                MTLRenderPassDescriptor *d = passInto(other, MTLLoadActionLoad);
                d.depthAttachment.texture = depth;
                d.depthAttachment.loadAction = MTLLoadActionClear;
                d.depthAttachment.storeAction = MTLStoreActionDontCare;
                id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:d];
                [e setRenderPipelineState:state(@"v_box", @"f_shade", (struct How){.depth = MTLPixelFormatDepth32Float})];
                [e setDepthStencilState:nearer];
                scissor(e, 10, 20, 150, 100);
                box(e, 0, 0, 1, 1, 1, 0, 1, 1);
                [e endEncoding];
            });
        }

        // Another size, another place
        {
            id<MTLTexture> into = noise(1, 1, 13);
            run(@"smaller", @"128x64,200x130,200x64", @[into], nil, ^(id<MTLCommandBuffer> buffer) {
                for (int i = 0; i < 3; i++) {
                    MTLRenderPassDescriptor *d = passInto(into, MTLLoadActionLoad);
                    d.renderTargetWidth = 200;
                    d.renderTargetHeight = 130;
                    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:d];
                    [e setRenderPipelineState:over];
                    if (i != 1) { scissor(e, 10, 10, i == 0 ? 100 : 199, 60); }
                    box(e, 0.2f, 0, 1, 1, 1, 0.5f, 0.25f * (float)i, 0.6f);
                    [e endEncoding];
                }
            });
            id<MTLTexture> levels = noise(1, 3, 14);
            run(@"level", @"128x64,82x50", @[levels], nil, ^(id<MTLCommandBuffer> buffer) {
                for (NSUInteger i = 1; i < 3; i++) {
                    MTLRenderPassDescriptor *d = passInto(levels, MTLLoadActionLoad);
                    d.colorAttachments[0].level = i;
                    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:d];
                    [e setRenderPipelineState:over];
                    scissor(e, 5, 5, 70, 40);
                    box(e, 0, 0, 1, 1, 1, 0.5f, 0.25f, 0.6f);
                    [e endEncoding];
                }
            });
            id<MTLTexture> layers = noise(3, 1, 15);
            run(@"layers", @"128x128,128x128,128x128", @[layers], nil, ^(id<MTLCommandBuffer> buffer) {
                MTLRenderPassDescriptor *d = passInto(layers, MTLLoadActionLoad);
                d.renderTargetArrayLength = 3;
                id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:d];
                [e setRenderPipelineState:state(@"v_layer", @"f_shade", (struct How){.blends = YES})];
                scissor(e, 5, 5, 100, 100);
                put(e, 0, 0, 1, 1, 1, 0.5f, 0.25f, 0.6f);
                [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:3];
                [e endEncoding];
            });
            one(@"two-ports", @"192x192", state(@"v_port", @"f_flat", (struct How){0}), ^(id<MTLRenderCommandEncoder> e) {
                const MTLViewport ports[2] = {{10, 10, 60, 50, 0, 1}, {100, 100, 60, 50, 0, 1}};
                const MTLScissorRect rects[2] = {{0, 0, W, H}, {0, 0, W, H}};
                [e setViewports:ports count:2];
                [e setScissorRects:rects count:2];
                put(e, 0, 0, 1, 1, 1, 0.5f, 0.25f, 0.6f);
                [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:2];
            });
            if (getenv("V3DREAL") == NULL) { // (what this Mac's GPU does with such a pass is not looked at)
                id<MTLTexture> turned = noise(1, 1, 16);
                run(@"turned", @"128x200", @[turned], nil, ^(id<MTLCommandBuffer> buffer) {
                    MTLRenderPassDescriptor *d = passInto(turned, MTLLoadActionLoad);
                    d.colorAttachments[0].yInvert = YES;
                    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:d];
                    [e setRenderPipelineState:over];
                    small(e);
                    [e endEncoding];
                });
            }
        }

        // Several encoders, lists of commands, programs that are chosen when the job runs, a pass that goes on in another job
        {
            id<MTLTexture> into = noise(1, 1, 17);
            run(@"parallel", @"256x128", @[into], nil, ^(id<MTLCommandBuffer> buffer) {
                id<MTLParallelRenderCommandEncoder> all = [buffer parallelRenderCommandEncoderWithDescriptor:passInto(into, MTLLoadActionLoad)];
                id<MTLRenderCommandEncoder> parts[3] = {[all renderCommandEncoder], [all renderCommandEncoder], [all renderCommandEncoder]};
                for (NSUInteger i = 0; i < 3; i++) {
                    [parts[i] setRenderPipelineState:over];
                    scissor(parts[i], 10 + 70 * i, 5 + 30 * i, 90 + 70 * i, 40 + 30 * i);
                    box(parts[i], 0, 0, 1, 1, 1, 0.5f, 0.4f * (float)i, 0.6f);
                    [parts[i] endEncoding];
                }
                [all endEncoding];
            });
            MTLIndirectCommandBufferDescriptor *l = [MTLIndirectCommandBufferDescriptor new];
            l.commandTypes = MTLIndirectCommandTypeDraw;
            l.inheritPipelineState = NO;
            l.inheritBuffers = YES;
            id<MTLIndirectCommandBuffer> list = [gDevice newIndirectCommandBufferWithDescriptor:l maxCommandCount:2 options:0];
            for (NSUInteger i = 0; i < 2; i++) {
                [[list indirectRenderCommandAtIndex:i] setRenderPipelineState:state(@"v_box", @"f_flat", (struct How){.listed = YES})];
                [[list indirectRenderCommandAtIndex:i] drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:1 baseInstance:0];
            }
            one(@"listed", @"192x128", flat, ^(id<MTLRenderCommandEncoder> e) {
                scissor(e, 10, 10, 60, 40);
                box(e, 0, 0, 1, 1, 0, 1, 0.5f, 1);
                scissor(e, 100, 60, 180, 120);
                put(e, 0, 0, 1, 1, 1, 0.5f, 0.25f, 1);
                [e executeCommandsInBuffer:list withRange:NSMakeRange(0, 2)];
            });
            id<MTLBuffer> way = [gDevice newBufferWithLength:16 options:0];
            id<MTLTexture> late = noise(1, 1, 18);
            const unsigned first = jobs();
            id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
            id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:passInto(late, MTLLoadActionLoad)];
            [e setRenderPipelineState:state(@"v_box", @"f_late", (struct How){0})];
            [e setFragmentBuffer:way offset:0 atIndex:1];
            scissor(e, 5, 5, 150, 100);
            box(e, 0, 0, 1, 1, 1, 0.5f, 0.25f, 1);
            [e endEncoding];
            *(uint32_t *)way.contents = 1;
            [buffer commit];
            [buffer waitUntilCompleted];
            printf("case chosen-late 192x128 %u %u\n", first, jobs());
            store(@"chosen-late", @[late], nil);

            id<MTLBuffer> memory = [gDevice newBufferWithLength:W * H * 16 options:0];
            id<MTLTexture> goes = noise(1, 1, 19);
            run(@"goes-on", @"330x200,192x128", @[goes], nil, ^(id<MTLCommandBuffer> buffer) {
                id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:passInto(goes, MTLLoadActionClear)];
                [e setFragmentBuffer:memory offset:0 atIndex:1];
                [e setRenderPipelineState:state(@"v_box", @"f_keeps", (struct How){0})];
                scissor(e, 5, 5, 150, 100);
                box(e, 0, 0, 1, 1, 1, 0.5f, 0.25f, 1);
                if (getenv("V3DREAL") == NULL) {
                    [e memoryBarrierWithScope:MTLBarrierScopeBuffers afterStages:MTLRenderStageFragment beforeStages:MTLRenderStageFragment];
                }
                [e setRenderPipelineState:state(@"v_box", @"f_shows", (struct How){0})];
                scissor(e, 15, 15, 140, 90);
                box(e, 0, 0, 1, 1, 0, 0, 0, 1);
                [e endEncoding];
            });
        }

        // What a pass counts and writes beside its picture
        {
            id<MTLBuffer> numbers = [gDevice newBufferWithLength:256 options:0];
            id<MTLTexture> into = noise(1, 1, 20);
            run(@"counts", @"192x128", @[into], numbers, ^(id<MTLCommandBuffer> buffer) {
                MTLRenderPassDescriptor *d = passInto(into, MTLLoadActionLoad);
                d.visibilityResultBuffer = numbers;
                id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:d];
                [e setRenderPipelineState:over];
                [e setVisibilityResultMode:MTLVisibilityResultModeCounting offset:8];
                scissor(e, 5, 5, 150, 100);
                box(e, 0, 0, 1, 1, 1, 0.5f, 0.25f, 0.5f);
                [e endEncoding];
            });
            id<MTLBuffer> corners = [gDevice newBufferWithLength:64 options:0];
            id<MTLTexture> other = noise(1, 1, 21);
            run(@"writes-vertices", @"128x64", @[other], corners, ^(id<MTLCommandBuffer> buffer) {
                id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:passInto(other, MTLLoadActionLoad)];
                [e setRenderPipelineState:state(@"v_writes", @"f_flat", (struct How){0})];
                [e setVertexBuffer:corners offset:0 atIndex:3];
                small(e);
                [e endEncoding];
            });
        }

        // The copy for sampling: made whole, stored into in part by the next pass, and sampled whole after it
        {
            id<MTLTexture> t = noise(1, 1, 22);
            NSArray<id<MTLTexture>> *const seen = @[noise(1, 1, 23), noise(1, 1, 24)];
            run(@"sampled-after", @"330x200,192x128,330x200", @[t, seen[0], seen[1]], nil, ^(id<MTLCommandBuffer> buffer) {
                for (int i = 0; i < 3; i++) {
                    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:passInto(i == 1 ? t : seen[(NSUInteger)i / 2], MTLLoadActionLoad)];
                    if (i == 1) {
                        [e setRenderPipelineState:over];
                        scissor(e, 40, 30, 150, 100);
                        box(e, 0, 0, 1, 1, 1, 0.5f, 0.25f, 0.6f);
                    } else {
                        [e setRenderPipelineState:samples];
                        [e setFragmentTexture:t atIndex:0];
                        box(e, 0, 0, 1, 1, 1, 1, 1, 1);
                    }
                    [e endEncoding];
                }
            });
        }
        for (uint32_t i = 1; i <= (uint32_t)(argc > 2 ? atoi(argv[2]) : 20); i++) {
            @autoreleasepool {
                series(i);
                if (getenv("V3DREAL") == NULL) { wild(i); }
            }
        }
    }
    return 0;
}
