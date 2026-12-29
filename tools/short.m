// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  short.m
//
//  short [<scene>...]: little memory for the GPU, with the V3D in software, which can refuse any piece of it (softNone(), tools/soft/soft.m). Each scene is done once with all the
//  memory it asks for, which gives what is right. Then it is done again and again: the first piece that it asks for is refused, then the second, and so on; once only (the
//  driver asks again, and nobody may notice), three times (that piece is not to be had), and with all pieces after it. Each time either the program is told (nil, or a
//  command buffer's error) or the results are right; and after each time the scene is done once more with all the memory that it wants, and has to be right without an error.
//  SHORTMUTE=1 plants a mistake: errors of command buffers are not looked at, so that what is drawn wrong counts as not told.
//
//  DYLD_INSERT_LIBRARIES=<soft.dylib> V3DBUNDLE=<plug-in bundle>, see tools/short.sh.
//
#import <dlfcn.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>

@interface NSObject (WhatTheDriverHas)
- (id)pool;
- (void)empty;
- (void)dropCopiesUnusedFor:(uint64_t)nanoseconds;
@end

static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLLibrary> gLibrary;
static void (*softNone)(unsigned, unsigned);
static unsigned (*softAsks)(void);
static NSMutableData *gResult;
static BOOL gTold, gMute;
static NSString *gWhy;

static NSString *const kSource = @R"(
#include <metal_stdlib>
#include <metal_logging>
using namespace metal;
struct V { float4 at [[position]]; float2 uv; float4 colour; };
struct In { float2 at; float2 uv; };
vertex V vtx(uint k [[vertex_id]], uint n [[instance_id]], const device In *in [[buffer(0)]], constant float4 *move [[buffer(1)]], constant float4 *colours [[buffer(2)]]) {
    V v; v.at = float4(in[k].at * move[n].xy + move[n].zw, 0.25 + 0.25 * n, 1); v.uv = in[k].uv; v.colour = colours[n]; return v; }
fragment float4 tex(V v [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) { return t.sample(s, v.uv) * v.colour; }
fragment float4 plain(V v [[stage_in]]) { return v.colour; }
fragment uint4 words(V v [[stage_in]], texture2d<uint> t [[texture(0)]]) { return t.read(uint2(v.at.xy)); }
fragment float4 table(V v [[stage_in]], constant float4 *many [[buffer(0)]]) { return many[uint(v.uv.x * 255) + 256 * uint(v.uv.y * 7)]; }
struct Two { texture2d<float> t; sampler s; constant float4 *by; };
fragment float4 args(V v [[stage_in]], constant Two &two [[buffer(0)]]) { return two.t.sample(two.s, v.uv) * two.by[0]; }
fragment float4 puts(V v [[stage_in]], device atomic_uint *count [[buffer(0)]]) { atomic_fetch_add_explicit(count, 1, memory_order_relaxed); return v.colour; }
struct L { float4 at [[position]]; uint layer [[render_target_array_index]]; float4 colour; };
vertex L layers(uint k [[vertex_id]], uint n [[instance_id]], constant float4 *colours [[buffer(2)]]) {
    L v; v.at = float4(k == 1 ? 3 : -1, k == 2 ? 3 : -1, 0, 1); v.layer = n; v.colour = colours[n]; return v; }
fragment float4 layered(L v [[stage_in]]) { return v.colour; }
kernel void doubles(device uint *to [[buffer(0)]], const device uint *from [[buffer(1)]], constant uint *add [[buffer(2)]], uint k [[thread_position_in_grid]]) { to[k] = from[k] * 2 + add[k % 16]; }
kernel void counts(device uint *to [[buffer(0)]], uint k [[thread_position_in_grid]]) { to[k] = k < 3 ? 2 : 1; }
kernel void turns(device uint *to [[buffer(0)]], const device uint *from [[buffer(1)]], threadgroup uint *own [[threadgroup(0)]], uint k [[thread_index_in_threadgroup]], uint g [[threadgroup_position_in_grid]]) {
    own[k] = from[g * 64 + k]; threadgroup_barrier(mem_flags::mem_threadgroup); to[g * 64 + k] += own[63 - k]; }
kernel void writes(texture2d<float, access::write> to [[texture(0)]], texture2d<float> from [[texture(1)]], uint2 at [[thread_position_in_grid]]) { to.write(from.read(at).zyxw, at); }
kernel void rw(texture2d<uint, access::read_write> t [[texture(0)]], uint2 at [[thread_position_in_grid]]) { t.write(t.read(at) * 3 + 1, at); }
kernel void says(device uint *to [[buffer(0)]], uint k [[thread_position_in_grid]]) { to[k] = k * k; if (k == 5) { os_log_default.log("five %u", k); } }
struct Many { uint a[96]; };
kernel void aside(device uint *to [[buffer(0)]], const device uint *from [[buffer(1)]], uint k [[thread_position_in_grid]]) { // more values than there are registers
    uint v[90]; for (uint i = 0; i < 90; i++) { v[i] = from[(k + i * 7) & 255]; }
    for (uint r = 0; r < 2; r++) { for (uint i = 0; i < 90; i++) { v[i] = v[i] * 31 + (v[(i * 13 + 5) % 90] ^ v[(i + 47) % 90]); } }
    uint sum = 0; for (uint i = 0; i < 90; i++) { sum = sum * 17 + v[i]; } to[k] = sum; }
struct Draws { command_buffer all; };
kernel void lists(device Draws &draws [[buffer(0)]], const device float2 *in [[buffer(1)]], constant float4 *move [[buffer(2)]], constant float4 *colours [[buffer(3)]], uint k [[thread_position_in_grid]]) {
    render_command c(draws.all, k); c.set_vertex_buffer(in, 0); c.set_vertex_buffer(move, 1); c.set_vertex_buffer(colours, 2); c.draw_primitives(primitive_type::triangle, 0, 6, 1, k); }
struct P { float2 at [[attribute(0)]]; };
[[patch(triangle, 3)]] vertex float4 patches(patch_control_point<P> p [[stage_in]], float3 b [[position_in_patch]]) { return float4(p[0].at * b.x + p[1].at * b.y + p[2].at * b.z, 0, 1); }
fragment float4 grey() { return float4(0.25, 0.5, 0.75, 1); }
struct MV { float4 at [[position]]; float4 colour; };
using M = mesh<MV, void, 3, 1, topology::triangle>;
[[mesh]] void meshes(M m, uint g [[threadgroup_position_in_grid]]) {
    for (uint k = 0; k < 3; k++) { MV v; v.at = float4((k == 1 ? 0.5 : -0.5) + g * 0.3, k == 2 ? 0.5 : -0.5, 0, 1); v.colour = float4(g * 0.25, 0.5, k * 0.5, 1); m.set_vertex(k, v); m.set_index(k, k); }
    m.set_primitive_count(1); }
fragment float4 meshed(MV v [[stage_in]]) { return v.colour; }
)";

#pragma mark What a scene is made of

/// Somebody was told
static id told(NSString *why)
{
    gTold = YES;
    gWhy = gWhy ?: why;
    return nil;
}

static id<MTLBuffer> buffer(const void *bytes, NSUInteger length)
{
    id<MTLBuffer> b = bytes != NULL ? [gDevice newBufferWithBytes:bytes length:length options:0] : [gDevice newBufferWithLength:length options:0];
    return b ?: told(@"no buffer");
}

static id<MTLTexture> picture(MTLPixelFormat format, NSUInteger width, NSUInteger height, NSUInteger samples, BOOL mipmapped, MTLTextureUsage usage, MTLStorageMode mode)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:width height:height mipmapped:mipmapped];
    d.usage = usage;
    d.storageMode = mode;
    d.sampleCount = samples;
    d.textureType = samples > 1 ? MTLTextureType2DMultisample : MTLTextureType2D;
    return [gDevice newTextureWithDescriptor:d] ?: told(@"no texture");
}

static id<MTLTexture> target(NSUInteger width, NSUInteger height)
{
    return picture(MTLPixelFormatRGBA8Unorm, width, height, 1, NO, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead, MTLStorageModeShared);
}

static uint32_t noise(uint32_t k)
{
    k = (k ^ 61) ^ (k >> 16);
    k *= 9;
    k ^= k >> 4;
    k *= 0x27d4eb2d;
    return k ^ (k >> 15);
}

static void fill(id<MTLTexture> t)
{
    NSMutableData *bytes = [NSMutableData dataWithLength:t.width * t.height * 4];
    for (NSUInteger k = 0; k < t.width * t.height; k++) {
        ((uint32_t *)bytes.mutableBytes)[k] = noise((uint32_t)k);
    }
    [t replaceRegion:MTLRegionMake2D(0, 0, t.width, t.height) mipmapLevel:0 withBytes:bytes.bytes bytesPerRow:t.width * 4];
}

static void done(id<MTLCommandBuffer> c)
{
    [c commit];
    [c waitUntilCompleted];
    if (c.status != MTLCommandBufferStatusCompleted || c.error != nil) {
        if (!gMute) {
            told(c.error.localizedDescription ?: @"failed, without an error");
        }
        if (c.error == nil) {
            printf("short: WRONG: a command buffer that failed has no error\n");
            exit(1);
        }
    }
}

static void take(id<MTLBuffer> b)
{
    [gResult appendBytes:b.contents length:b.length];
}

static void takePicture(id<MTLTexture> t, NSUInteger level, NSUInteger slice)
{
    const NSUInteger width = MAX(t.width >> level, 1ul), height = MAX(t.height >> level, 1ul);
    NSMutableData *bytes = [NSMutableData dataWithLength:width * height * 4];
    memset(bytes.mutableBytes, 0xee, bytes.length);
    [t getBytes:bytes.mutableBytes bytesPerRow:width * 4 bytesPerImage:0 fromRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:level slice:slice];
    [gResult appendData:bytes];
}

/// Pipelines are made once for each scene and kept in it: `gPipelines` is emptied where they are to be made anew
static NSMutableDictionary<NSString *, id> *gPipelines;

static id<MTLComputePipelineState> kernel(NSString *name)
{
    if (gPipelines[name] == nil) {
        NSError *error = nil;
        id state = [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:name] error:&error];
        if (state == nil) {
            printf("short: FAILED: no pipeline %s: %s\n", name.UTF8String, error.description.UTF8String);
            exit(1);
        }
        gPipelines[name] = state;
    }
    return gPipelines[name];
}

static id<MTLRenderPipelineState> drawer(NSString *vertex, NSString *fragment, NSUInteger samples, MTLPixelFormat depth, void (^more)(MTLRenderPipelineDescriptor *d))
{
    NSString *name = [NSString stringWithFormat:@"%@ %@ %lu %lu %d", vertex, fragment, (unsigned long)samples, (unsigned long)depth, more != nil];
    if (gPipelines[name] == nil) {
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [gLibrary newFunctionWithName:vertex];
        d.fragmentFunction = [gLibrary newFunctionWithName:fragment];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        d.depthAttachmentPixelFormat = depth;
        d.rasterSampleCount = samples;
        more != nil ? more(d) : (void)0;
        NSError *error = nil;
        id state = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
        if (state == nil) {
            printf("short: FAILED: no pipeline %s: %s\n", name.UTF8String, error.description.UTF8String);
            exit(1);
        }
        gPipelines[name] = state;
    }
    return gPipelines[name];
}

static MTLRenderPassDescriptor *passInto(id<MTLTexture> t, MTLLoadAction load)
{
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = t;
    p.colorAttachments[0].loadAction = load;
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    p.colorAttachments[0].clearColor = MTLClearColorMake(0.1, 0.2, 0.3, 1);
    return p;
}

static const float kSquare[] = {-1, -1, 0, 1, 1, -1, 1, 1, -1, 1, 0, 0, 1, -1, 1, 1, -1, 1, 0, 0, 1, 1, 1, 0};
static const float kMoves[8][4] = {{0.9, 0.9, 0, 0}, {0.4, 0.3, 0.3, 0.2}, {0.2, 0.5, -0.5, -0.3}, {0.1, 0.1, 0.8, 0.8}, {0.3, 0.1, 0, 0.6}, {0.2, 0.2, -0.7, 0.7}, {0.5, 0.1, 0.2, -0.8}, {0.05, 0.9, 0.9, 0}};
static const float kColours[8][4] = {{1, 1, 1, 1}, {1, 0.5, 0.25, 1}, {0.25, 1, 0.5, 1}, {0, 0, 1, 1}, {1, 0, 0, 1}, {0.5, 0.5, 0, 1}, {0, 0.75, 0.75, 1}, {0.75, 0, 0.75, 1}};

static void squares(id<MTLRenderCommandEncoder> e, NSUInteger instances)
{
    [e setVertexBytes:kSquare length:sizeof(kSquare) atIndex:0];
    [e setVertexBytes:kMoves length:sizeof(kMoves) atIndex:1];
    [e setVertexBytes:kColours length:sizeof(kColours) atIndex:2];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:instances];
}

static id<MTLSamplerState> sampler(void)
{
    MTLSamplerDescriptor *d = [MTLSamplerDescriptor new];
    d.minFilter = d.magFilter = MTLSamplerMinMagFilterLinear;
    d.supportArgumentBuffers = YES;
    return [gDevice newSamplerStateWithDescriptor:d];
}

#pragma mark The scenes

static void buffers(void) // copies, fills, a kernel with bytes of its own, small and large
{
    uint32_t some[4096], add[16], large[2048];
    for (uint32_t k = 0; k < 4096; k++) {
        some[k] = noise(k);
        large[k % 2048] = noise(k + 7);
        add[k % 16] = k;
    }
    id<MTLBuffer> from = buffer(some, sizeof(some)), to = buffer(NULL, sizeof(some)), third = buffer(NULL, 3 << 20), fourth = buffer(NULL, sizeof(some));
    if (from == nil || to == nil || third == nil || fourth == nil) {
        return;
    }
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:kernel(@"doubles")];
    [e setBuffer:to offset:0 atIndex:0];
    [e setBuffer:from offset:0 atIndex:1];
    [e setBytes:add length:sizeof(add) atIndex:2];
    [e dispatchThreads:MTLSizeMake(4096, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
    [e setBuffer:fourth offset:0 atIndex:0];
    [e setBytes:large length:sizeof(large) atIndex:2];
    [e dispatchThreads:MTLSizeMake(4096, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
    [e endEncoding];
    id<MTLBlitCommandEncoder> b = [c blitCommandEncoder];
    [b copyFromBuffer:to sourceOffset:0 toBuffer:third destinationOffset:1 << 20 size:sizeof(some)];
    [b fillBuffer:third range:NSMakeRange(100, 5000) value:0x5b];
    [b endEncoding];
    done(c);
    take(to);
    take(third);
    take(fourth);
}

static void kernels(void) // threadgroup memory, counts out of a buffer, values that are put aside
{
    uint32_t some[1024];
    for (uint32_t k = 0; k < 1024; k++) {
        some[k] = noise(k + 1);
    }
    id<MTLBuffer> from = buffer(some, sizeof(some)), to = buffer(NULL, sizeof(some)), counts = buffer(NULL, 64), aside = buffer(NULL, 1024);
    if (from == nil || to == nil || counts == nil || aside == nil) {
        return;
    }
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:kernel(@"counts")];
    [e setBuffer:counts offset:0 atIndex:0];
    [e dispatchThreads:MTLSizeMake(16, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
    [e setComputePipelineState:kernel(@"turns")];
    [e setBuffer:to offset:0 atIndex:0];
    [e setBuffer:from offset:0 atIndex:1];
    [e setThreadgroupMemoryLength:256 atIndex:0];
    [e dispatchThreadgroups:MTLSizeMake(16, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
    [e dispatchThreadgroupsWithIndirectBuffer:counts indirectBufferOffset:0 threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
    [e setComputePipelineState:kernel(@"aside")];
    [e setBuffer:aside offset:0 atIndex:0];
    [e dispatchThreads:MTLSizeMake(256, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
    [e endEncoding];
    done(c);
    take(to);
    take(counts);
    take(aside);
}

static void draws(void) // a picture that the program wrote, mixed, with depths
{
    id<MTLTexture> from = target(64, 64), to = target(200, 120), depth = picture(MTLPixelFormatDepth32Float, 200, 120, 1, NO, MTLTextureUsageRenderTarget, MTLStorageModePrivate);
    if (from == nil || to == nil || depth == nil) {
        return;
    }
    fill(from);
    MTLRenderPassDescriptor *p = passInto(to, MTLLoadActionClear);
    p.depthAttachment.texture = depth;
    p.depthAttachment.loadAction = MTLLoadActionClear;
    p.depthAttachment.storeAction = MTLStoreActionDontCare;
    MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new];
    d.depthCompareFunction = MTLCompareFunctionLess;
    d.depthWriteEnabled = YES;
    float many[2048][4];
    for (uint32_t k = 0; k < 8192; k++) {
        many[k / 4][k % 4] = (noise(k) & 255) / 255.0f;
    }
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:p];
    [e setRenderPipelineState:drawer(@"vtx", @"tex", 1, MTLPixelFormatDepth32Float, nil)];
    [e setDepthStencilState:[gDevice newDepthStencilStateWithDescriptor:d]];
    [e setFragmentTexture:from atIndex:0];
    [e setFragmentSamplerState:sampler() atIndex:0];
    squares(e, 4);
    [e setRenderPipelineState:drawer(@"vtx", @"table", 1, MTLPixelFormatDepth32Float, nil)];
    [e setFragmentBytes:many length:sizeof(many) atIndex:0];
    [e setViewport:(MTLViewport){0, 0, 64, 32, 0, 0.5}];
    squares(e, 1);
    [e setViewport:(MTLViewport){0, 0, 200, 120, 0, 1}];
    [e setRenderPipelineState:drawer(@"vtx", @"plain", 1, MTLPixelFormatDepth32Float, nil)];
    for (int k = 0; k < 300; k++) { // more than one piece of lists
        [e setScissorRect:(MTLScissorRect){(NSUInteger)k % 190, (NSUInteger)k % 110, 4, 3}];
        squares(e, 8);
    }
    [e endEncoding];
    done(c);
    takePicture(to, 0, 0);
}

static void passes(void) // passes into one picture, others that sample it between them, and it samples those
{
    id<MTLTexture> all = target(256, 160), small = target(48, 48), from = target(32, 32);
    if (all == nil || small == nil || from == nil) {
        return;
    }
    fill(from);
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    for (int k = 0; k < 6; k++) {
        id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:passInto(k % 2 == 0 ? all : small, k < 2 ? MTLLoadActionClear : MTLLoadActionLoad)];
        [e setRenderPipelineState:drawer(@"vtx", @"tex", 1, MTLPixelFormatInvalid, nil)];
        [e setFragmentTexture:k < 2 ? from : k % 2 == 0 ? small : all atIndex:0];
        [e setFragmentSamplerState:sampler() atIndex:0];
        [e setVertexBytes:kSquare length:sizeof(kSquare) atIndex:0];
        [e setVertexBytes:kMoves[k + 1] length:16 atIndex:1];
        [e setVertexBytes:kColours[0] length:16 atIndex:2];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        [e endEncoding];
    }
    done(c);
    takePicture(all, 0, 0);
    takePicture(small, 0, 0);
}

static void samples(void) // four samples in no memory of their own, resolved; and kept ones, resolved later
{
    id<MTLTexture> to = target(130, 70), second = target(130, 70);
    id<MTLTexture> four = picture(MTLPixelFormatRGBA8Unorm, 130, 70, 4, NO, MTLTextureUsageRenderTarget, MTLStorageModeMemoryless);
    id<MTLTexture> kept = picture(MTLPixelFormatRGBA8Unorm, 130, 70, 4, NO, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead, MTLStorageModePrivate);
    id<MTLTexture> depth = picture(MTLPixelFormatDepth32Float, 130, 70, 4, NO, MTLTextureUsageRenderTarget, MTLStorageModeMemoryless);
    if (to == nil || second == nil || four == nil || kept == nil || depth == nil) {
        return;
    }
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    for (int k = 0; k < 3; k++) {
        MTLRenderPassDescriptor *p = passInto(k == 0 ? four : kept, k == 2 ? MTLLoadActionLoad : MTLLoadActionClear);
        p.colorAttachments[0].storeAction = k == 0 ? MTLStoreActionMultisampleResolve : k == 1 ? MTLStoreActionStore : MTLStoreActionStoreAndMultisampleResolve;
        p.colorAttachments[0].resolveTexture = k == 0 ? to : k == 1 ? nil : second;
        p.depthAttachment.texture = depth;
        p.depthAttachment.loadAction = MTLLoadActionClear;
        p.depthAttachment.storeAction = MTLStoreActionDontCare;
        id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:p];
        [e setRenderPipelineState:drawer(@"vtx", @"plain", 4, MTLPixelFormatDepth32Float, nil)];
        [e setVertexBytes:kSquare length:sizeof(kSquare) atIndex:0];
        [e setVertexBytes:kMoves[k + 1] length:16 atIndex:1];
        [e setVertexBytes:kColours[k + 1] length:16 atIndex:2];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        [e endEncoding];
    }
    done(c);
    takePicture(to, 0, 0);
    takePicture(second, 0, 0);
}

static void blits(void) // pictures and buffers, levels, a picture of the GPU's alone
{
    id<MTLTexture> from = picture(MTLPixelFormatRGBA8Unorm, 96, 80, 1, YES, MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget, MTLStorageModeShared);
    id<MTLTexture> own = picture(MTLPixelFormatRGBA8Unorm, 96, 80, 1, NO, MTLTextureUsageShaderRead, MTLStorageModePrivate), to = target(96, 80);
    id<MTLBuffer> between = buffer(NULL, 96 * 80 * 4);
    if (from == nil || own == nil || to == nil || between == nil) {
        return;
    }
    fill(from);
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLBlitCommandEncoder> b = [c blitCommandEncoder];
    [b generateMipmapsForTexture:from];
    [b copyFromTexture:from sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(96, 80, 1) toBuffer:between destinationOffset:0 destinationBytesPerRow:384 destinationBytesPerImage:384 * 80];
    [b copyFromBuffer:between sourceOffset:0 sourceBytesPerRow:384 sourceBytesPerImage:384 * 80 sourceSize:MTLSizeMake(96, 80, 1) toTexture:own destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
    [b copyFromTexture:own sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(8, 8, 0) sourceSize:MTLSizeMake(80, 64, 1) toTexture:to destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(4, 4, 0)];
    [b endEncoding];
    done(c);
    take(between);
    takePicture(from, 1, 0);
    takePicture(from, 3, 0);
    takePicture(to, 0, 0);
}

static void images(void) // kernels that write pictures, which a pass then samples
{
    id<MTLTexture> from = target(64, 64), own = picture(MTLPixelFormatRGBA8Unorm, 64, 64, 1, NO, MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite, MTLStorageModePrivate), to = target(80, 80);
    id<MTLTexture> numbers = picture(MTLPixelFormatR32Uint, 40, 40, 1, NO, MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite, MTLStorageModeShared);
    if (from == nil || own == nil || to == nil || numbers == nil) {
        return;
    }
    fill(from);
    fill(numbers);
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:kernel(@"writes")];
    [e setTexture:own atIndex:0];
    [e setTexture:from atIndex:1];
    [e dispatchThreads:MTLSizeMake(64, 64, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [e setComputePipelineState:kernel(@"rw")];
    [e setTexture:numbers atIndex:0];
    [e dispatchThreads:MTLSizeMake(40, 40, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [e endEncoding];
    id<MTLRenderCommandEncoder> r = [c renderCommandEncoderWithDescriptor:passInto(to, MTLLoadActionClear)];
    [r setRenderPipelineState:drawer(@"vtx", @"tex", 1, MTLPixelFormatInvalid, nil)];
    [r setFragmentTexture:own atIndex:0];
    [r setFragmentSamplerState:sampler() atIndex:0];
    squares(r, 1);
    [r endEncoding];
    done(c);
    takePicture(to, 0, 0);
    takePicture(numbers, 0, 0);
}

static void counted(void) // samples that are seen, and a buffer that a fragment function counts in
{
    id<MTLTexture> to = target(90, 90);
    id<MTLBuffer> seen = buffer(NULL, 1024), count = buffer(NULL, 256);
    if (to == nil || seen == nil || count == nil) {
        return;
    }
    MTLRenderPassDescriptor *p = passInto(to, MTLLoadActionClear);
    p.visibilityResultBuffer = seen;
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:p];
    [e setRenderPipelineState:drawer(@"vtx", @"puts", 1, MTLPixelFormatInvalid, nil)];
    [e setFragmentBuffer:count offset:0 atIndex:0];
    for (NSUInteger k = 0; k < 100; k++) {
        [e setVisibilityResultMode:k % 3 == 0 ? MTLVisibilityResultModeCounting : MTLVisibilityResultModeDisabled offset:k * 8];
        [e setScissorRect:(MTLScissorRect){k % 60, k % 70, 1 + k % 20, 1 + k % 13}];
        squares(e, 1);
    }
    [e endEncoding];
    done(c);
    takePicture(to, 0, 0);
    take(seen);
    take(count);
}

static void layered(void)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:70 height:70 mipmapped:NO];
    d.textureType = MTLTextureType2DArray;
    d.arrayLength = 3;
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> to = [gDevice newTextureWithDescriptor:d] ?: told(@"no texture");
    if (to == nil) {
        return;
    }
    MTLRenderPassDescriptor *p = passInto(to, MTLLoadActionClear);
    p.renderTargetArrayLength = 3;
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:p];
    [e setRenderPipelineState:drawer(@"layers", @"layered", 1, MTLPixelFormatInvalid, ^(MTLRenderPipelineDescriptor *q) { q.inputPrimitiveTopology = MTLPrimitiveTopologyClassTriangle; })];
    [e setVertexBytes:kColours length:sizeof(kColours) atIndex:2];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:3];
    [e endEncoding];
    done(c);
    for (NSUInteger k = 0; k < 3; k++) {
        takePicture(to, 0, k);
    }
}

static void arguments(void) // a texture, a sampler and an address in a buffer, out of a heap
{
    MTLHeapDescriptor *h = [MTLHeapDescriptor new];
    h.size = 1 << 21;
    h.storageMode = MTLStorageModeShared;
    id<MTLHeap> heap = [gDevice newHeapWithDescriptor:h] ?: told(@"no heap");
    if (heap == nil) {
        return;
    }
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:64 height:64 mipmapped:NO];
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> from = [heap newTextureWithDescriptor:d] ?: told(@"no texture in a heap"), to = target(100, 100);
    id<MTLBuffer> by = [heap newBufferWithLength:16 options:0] ?: told(@"no buffer in a heap");
    id<MTLFunction> f = [gLibrary newFunctionWithName:@"args"];
    id<MTLArgumentEncoder> a = [f newArgumentEncoderWithBufferIndex:0];
    id<MTLBuffer> two = buffer(NULL, a.encodedLength);
    id<MTLSamplerState> s = sampler();
    if (from == nil || by == nil || two == nil || to == nil) {
        return;
    }
    fill(from);
    memcpy(by.contents, kColours[2], 16);
    [a setArgumentBuffer:two offset:0];
    [a setTexture:from atIndex:0];
    [a setSamplerState:s atIndex:1];
    [a setBuffer:by offset:0 atIndex:2];
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:passInto(to, MTLLoadActionClear)];
    [e setRenderPipelineState:drawer(@"vtx", @"args", 1, MTLPixelFormatInvalid, nil)];
    [e useHeap:heap stages:MTLRenderStageFragment];
    [e setFragmentBuffer:two offset:0 atIndex:0];
    squares(e, 1);
    [e endEncoding];
    done(c);
    takePicture(to, 0, 0);
}

static void listed(void) // draws that the processor writes into a list, and draws that a kernel does
{
    id<MTLTexture> to = target(100, 100), second = target(100, 100);
    id<MTLBuffer> square = buffer(kSquare, sizeof(kSquare)), moves = buffer(kMoves, sizeof(kMoves)), colours = buffer(kColours, sizeof(kColours));
    MTLIndirectCommandBufferDescriptor *d = [MTLIndirectCommandBufferDescriptor new];
    d.commandTypes = MTLIndirectCommandTypeDraw;
    d.inheritPipelineState = YES;
    d.maxVertexBufferBindCount = 3;
    id<MTLIndirectCommandBuffer> list = [gDevice newIndirectCommandBufferWithDescriptor:d maxCommandCount:8 options:0] ?: told(@"no list");
    id<MTLIndirectCommandBuffer> written = [gDevice newIndirectCommandBufferWithDescriptor:d maxCommandCount:8 options:0] ?: told(@"no list");
    id<MTLArgumentEncoder> a = [[gLibrary newFunctionWithName:@"lists"] newArgumentEncoderWithBufferIndex:0];
    id<MTLBuffer> holder = buffer(NULL, a.encodedLength);
    if (to == nil || second == nil || square == nil || moves == nil || colours == nil || list == nil || written == nil || holder == nil) {
        return;
    }
    [a setArgumentBuffer:holder offset:0];
    [a setIndirectCommandBuffer:written atIndex:0];
    for (NSUInteger k = 0; k < 8; k++) {
        id<MTLIndirectRenderCommand> one = [list indirectRenderCommandAtIndex:k];
        [one setVertexBuffer:square offset:0 atIndex:0];
        [one setVertexBuffer:moves offset:0 atIndex:1];
        [one setVertexBuffer:colours offset:0 atIndex:2];
        [one drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:1 baseInstance:k];
    }
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:kernel(@"lists")];
    [e setBuffer:holder offset:0 atIndex:0];
    [e setBuffer:square offset:0 atIndex:1];
    [e setBuffer:moves offset:0 atIndex:2];
    [e setBuffer:colours offset:0 atIndex:3];
    [e useResource:written usage:MTLResourceUsageWrite];
    [e dispatchThreads:MTLSizeMake(8, 1, 1) threadsPerThreadgroup:MTLSizeMake(8, 1, 1)];
    [e endEncoding];
    for (int k = 0; k < 2; k++) {
        id<MTLRenderCommandEncoder> r = [c renderCommandEncoderWithDescriptor:passInto(k == 0 ? to : second, MTLLoadActionClear)];
        [r setRenderPipelineState:drawer(@"vtx", @"plain", 1, MTLPixelFormatInvalid, ^(MTLRenderPipelineDescriptor *q) { q.supportIndirectCommandBuffers = YES; })];
        [r useResource:square usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
        [r useResource:moves usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
        [r useResource:colours usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
        [r executeCommandsInBuffer:k == 0 ? list : written withRange:NSMakeRange(0, 8)];
        [r endEncoding];
    }
    done(c);
    takePicture(to, 0, 0);
    takePicture(second, 0, 0);
}

static void patched(void) // the driver divides the patches when the job runs
{
    static const float corners[] = {-0.9, -0.9, 0.9, -0.9, 0, 0.9, -0.2, -0.9, 0.9, 0, -0.9, 0.9};
    const uint16_t half = 0x4600; // 6
    const uint16_t factors[8] = {half, half, half, half, half, half, 0x4000, half};
    id<MTLTexture> to = target(100, 100);
    id<MTLBuffer> points = buffer(corners, sizeof(corners)), divides = buffer(factors, sizeof(factors));
    if (to == nil || points == nil || divides == nil) {
        return;
    }
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:passInto(to, MTLLoadActionClear)];
    [e setRenderPipelineState:drawer(@"patches", @"grey", 1, MTLPixelFormatInvalid, ^(MTLRenderPipelineDescriptor *q) {
        MTLVertexDescriptor *v = [MTLVertexDescriptor vertexDescriptor];
        v.attributes[0].format = MTLVertexFormatFloat2;
        v.layouts[0].stride = 8;
        v.layouts[0].stepFunction = MTLVertexStepFunctionPerPatchControlPoint;
        q.vertexDescriptor = v;
        q.maxTessellationFactor = 16;
    })];
    [e setTriangleFillMode:MTLTriangleFillModeLines];
    [e setVertexBuffer:points offset:0 atIndex:0];
    [e setTessellationFactorBuffer:divides offset:0 instanceStride:0];
    [e drawPatches:3 patchStart:0 patchCount:2 patchIndexBuffer:nil patchIndexBufferOffset:0 instanceCount:1 baseInstance:0];
    [e endEncoding];
    done(c);
    takePicture(to, 0, 0);
}

static void meshed(void)
{
    if (gPipelines[@"mesh"] == nil) {
        MTLMeshRenderPipelineDescriptor *d = [MTLMeshRenderPipelineDescriptor new];
        d.meshFunction = [gLibrary newFunctionWithName:@"meshes"];
        d.fragmentFunction = [gLibrary newFunctionWithName:@"meshed"];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        NSError *error = nil;
        gPipelines[@"mesh"] = [gDevice newRenderPipelineStateWithMeshDescriptor:d options:0 reflection:nil error:&error];
        if (gPipelines[@"mesh"] == nil) {
            printf("short: FAILED: no pipeline for meshes: %s\n", error.description.UTF8String);
            exit(1);
        }
    }
    id<MTLTexture> to = target(100, 100);
    if (to == nil) {
        return;
    }
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:passInto(to, MTLLoadActionClear)];
    [e setRenderPipelineState:gPipelines[@"mesh"]];
    [e drawMeshThreadgroups:MTLSizeMake(3, 1, 1) threadsPerObjectThreadgroup:MTLSizeMake(1, 1, 1) threadsPerMeshThreadgroup:MTLSizeMake(1, 1, 1)];
    [e endEncoding];
    done(c);
    takePicture(to, 0, 0);
}

static void wrapped(void) // memory of the program's own, and a surface, drawn into and read by both
{
    const NSUInteger length = 4 * 16384;
    void *own = NULL;
    posix_memalign(&own, 16384, length);
    for (uint32_t k = 0; k < length / 4; k++) {
        ((uint32_t *)own)[k] = noise(k);
    }
    __block int gone = 0;
    id<MTLBuffer> from = [gDevice newBufferWithBytesNoCopy:own length:length options:0 deallocator:^(void *at, NSUInteger bytes) { gone++; }];
    if (from == nil) {
        told(@"no buffer of the program's");
        if (gone != 0) {
            printf("short: WRONG: the deallocator of a buffer that there is not was called\n");
            exit(1);
        }
        free(own);
        return;
    }
    IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth : @120, (id)kIOSurfaceHeight : @80, (id)kIOSurfaceBytesPerElement : @4, (id)kIOSurfacePixelFormat : @((uint32_t)'BGRA')});
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:120 height:80 mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    id<MTLTexture> window = [gDevice newTextureWithDescriptor:d iosurface:surface plane:0] ?: told(@"no texture of a surface"), to = target(120, 80);
    MTLTextureDescriptor *r = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:120 height:80 mipmapped:NO];
    r.storageMode = MTLStorageModeShared;
    id<MTLTexture> rows = [from newTextureWithDescriptor:r offset:0 bytesPerRow:512] ?: told(@"no texture of a buffer");
    if (window != nil && to != nil && rows != nil) {
        id<MTLCommandBuffer> c = [gQueue commandBuffer];
        id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:passInto(window, MTLLoadActionClear)];
        [e setRenderPipelineState:drawer(@"vtx", @"tex", 1, MTLPixelFormatInvalid, ^(MTLRenderPipelineDescriptor *q) { q.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm; })];
        [e setFragmentTexture:rows atIndex:0];
        [e setFragmentSamplerState:sampler() atIndex:0];
        squares(e, 1);
        [e endEncoding];
        e = [c renderCommandEncoderWithDescriptor:passInto(to, MTLLoadActionClear)];
        [e setRenderPipelineState:drawer(@"vtx", @"tex", 1, MTLPixelFormatInvalid, nil)];
        [e setFragmentTexture:window atIndex:0];
        [e setFragmentSamplerState:sampler() atIndex:0];
        squares(e, 2);
        [e endEncoding];
        done(c);
        IOSurfaceLock(surface, kIOSurfaceLockReadOnly, NULL);
        for (size_t y = 0; y < 80; y++) {
            [gResult appendBytes:(const uint8_t *)IOSurfaceGetBaseAddress(surface) + y * IOSurfaceGetBytesPerRow(surface) length:480];
        }
        IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, NULL);
        takePicture(to, 0, 0);
    }
    CFRelease(surface);
    rows = nil;
    from = nil;
    // (`own` stays: somebody may still hold the buffer. Some KB for each time)
}

static void large(void) // a picture that nobody asks the rows of, sampled small: memory of more than what is kept for the next
{
    id<MTLTexture> from = picture(MTLPixelFormatRGBA8Unorm, 1024, 1024, 1, NO, MTLTextureUsageShaderRead, MTLStorageModeShared), to = target(64, 64);
    id<MTLTexture> own = picture(MTLPixelFormatRGBA8Unorm, 1024, 1024, 1, NO, MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite, MTLStorageModePrivate);
    if (from == nil || to == nil || own == nil) {
        return;
    }
    fill(from);
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLComputeCommandEncoder> k = [c computeCommandEncoder];
    [k setComputePipelineState:kernel(@"writes")];
    [k setTexture:own atIndex:0];
    [k setTexture:from atIndex:1];
    [k dispatchThreads:MTLSizeMake(1024, 256, 1) threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
    [k endEncoding];
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:passInto(to, MTLLoadActionClear)];
    [e setRenderPipelineState:drawer(@"vtx", @"tex", 1, MTLPixelFormatInvalid, nil)];
    [e setFragmentTexture:own atIndex:0];
    [e setFragmentSamplerState:sampler() atIndex:0];
    [e setVertexBytes:kSquare length:sizeof(kSquare) atIndex:0];
    const float move[4] = {1, 4, 0, -3}; // its upper quarter, which the kernel wrote
    [e setVertexBytes:move length:16 atIndex:1];
    [e setVertexBytes:kColours length:16 atIndex:2];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    [e endEncoding];
    done(c);
    takePicture(to, 0, 0);
}

static void several(void) // command buffers that wait for each other, encoded before the first has run
{
    id<MTLTexture> from = target(64, 64), one = target(64, 64), two = target(64, 64);
    id<MTLBuffer> to = buffer(NULL, 64 * 64 * 4);
    if (from == nil || one == nil || two == nil || to == nil) {
        return;
    }
    fill(from);
    id<MTLCommandBuffer> all[4];
    for (int k = 0; k < 4; k++) {
        all[k] = [gQueue commandBuffer];
        if (k < 3) {
            id<MTLRenderCommandEncoder> e = [all[k] renderCommandEncoderWithDescriptor:passInto(k % 2 == 0 ? one : two, MTLLoadActionClear)];
            [e setRenderPipelineState:drawer(@"vtx", @"tex", 1, MTLPixelFormatInvalid, nil)];
            [e setFragmentTexture:k == 0 ? from : k == 1 ? one : two atIndex:0];
            [e setFragmentSamplerState:sampler() atIndex:0];
            squares(e, 2);
            [e endEncoding];
        } else {
            id<MTLBlitCommandEncoder> b = [all[k] blitCommandEncoder];
            [b copyFromTexture:one sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(64, 64, 1) toBuffer:to destinationOffset:0 destinationBytesPerRow:256 destinationBytesPerImage:0];
            [b endEncoding];
        }
    }
    for (int k = 0; k < 4; k++) {
        [all[k] commit];
    }
    for (int k = 0; k < 4; k++) {
        [all[k] waitUntilCompleted];
        if (all[k].error != nil && !gMute) {
            told(all[k].error.localizedDescription);
        }
    }
    take(to);
}

static void words(void) // pictures of 32 bits a channel, which want a program of their own: also where the first question for the copy that is sampled finds no memory, and the second one does
{
    id<MTLTexture> from = picture(MTLPixelFormatR32Uint, 64, 64, 1, NO, MTLTextureUsageShaderRead, MTLStorageModeShared);
    id<MTLTexture> to = picture(MTLPixelFormatR32Uint, 64, 64, 1, NO, MTLTextureUsageRenderTarget, MTLStorageModeShared);
    if (from == nil || to == nil) {
        return;
    }
    uint32_t numbers[64 * 64];
    for (uint32_t k = 0; k < 64 * 64; k++) {
        numbers[k] = (k + 1) * 0x9e3779b9;
    }
    [from replaceRegion:MTLRegionMake2D(0, 0, 64, 64) mipmapLevel:0 withBytes:numbers bytesPerRow:256];
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:passInto(to, MTLLoadActionClear)];
    [e setRenderPipelineState:drawer(@"vtx", @"words", 1, MTLPixelFormatInvalid, ^(MTLRenderPipelineDescriptor *q) { q.colorAttachments[0].pixelFormat = MTLPixelFormatR32Uint; })];
    [e setFragmentTexture:from atIndex:0];
    squares(e, 1);
    [e endEncoding];
    done(c);
    takePicture(to, 0, 0);
}

static void least(void) // a sampler that takes the least of the pixels, for which the program mixes them itself: likewise
{
    id<MTLTexture> from = target(20, 20), to = target(64, 64); // so that pixels are mixed
    MTLSamplerDescriptor *d = [MTLSamplerDescriptor new];
    d.minFilter = d.magFilter = MTLSamplerMinMagFilterLinear;
    d.mipFilter = MTLSamplerMipFilterLinear; // or it is not looked at
    d.reductionMode = MTLSamplerReductionModeMinimum;
    id<MTLSamplerState> s = [gDevice newSamplerStateWithDescriptor:d];
    if (from == nil || to == nil || s == nil) {
        s == nil ? told(@"no sampler") : nil;
        return;
    }
    fill(from);
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:passInto(to, MTLLoadActionClear)];
    [e setRenderPipelineState:drawer(@"vtx", @"tex", 1, MTLPixelFormatInvalid, nil)];
    [e setFragmentTexture:from atIndex:0];
    [e setFragmentSamplerState:s atIndex:0];
    squares(e, 1);
    [e endEncoding];
    done(c);
    takePicture(to, 0, 0);
}

static const struct { const char *name; void (*scene)(void); } kScenes[] = {
    {"buffers", buffers}, {"kernels", kernels}, {"draws", draws}, {"passes", passes}, {"samples", samples}, {"blits", blits}, {"images", images}, {"counted", counted}, {"layered", layered},
    {"arguments", arguments}, {"listed", listed}, {"patched", patched}, {"meshed", meshed}, {"wrapped", wrapped}, {"large", large}, {"several", several}, {"words", words}, {"least", least}};

/// What the scene gave, and whether anybody was told; with nothing in the pool, no copies, and, if `anew`, no pipelines from before
static NSData *run(void (*scene)(void), BOOL anew, unsigned after, unsigned many)
{
    @autoreleasepool {
        if (anew) {
            gPipelines = [NSMutableDictionary dictionary];
        }
        gResult = [NSMutableData data];
        gTold = NO;
        gWhy = nil;
        [(id)gDevice dropCopiesUnusedFor:0];
        [[(id)gDevice pool] empty];
        softNone(after, many);
        scene();
        softNone(UINT32_MAX, 0);
        return gResult;
    }
}

int main(int count, char **names)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        id<MTLDevice> (*const soft)(void) = (id<MTLDevice> (*)(void))dlsym(RTLD_DEFAULT, "pretendDevice");
        softNone = (void (*)(unsigned, unsigned))dlsym(RTLD_DEFAULT, "softNone");
        softAsks = (unsigned (*)(void))dlsym(RTLD_DEFAULT, "softAsks");
        if (soft == NULL || softNone == NULL || softAsks == NULL) {
            printf("short: FAILED: without the V3D in software\n");
            return 1;
        }
        gDevice = soft();
        gMute = getenv("SHORTMUTE") != NULL;
        NSError *error = nil;
        MTLCompileOptions *options = [MTLCompileOptions new];
        options.languageVersion = MTLLanguageVersion3_2;
        gLibrary = [gDevice newLibraryWithSource:kSource options:options error:&error];
        gQueue = [gDevice newCommandQueue];
        if (gLibrary == nil || gQueue == nil) {
            printf("short: FAILED: %s\n", error.description.UTF8String);
            return 1;
        }
        unsigned wrong = 0, tries = 0;
        for (size_t s = 0; s < sizeof(kScenes) / sizeof(kScenes[0]); s++) {
            BOOL wanted = count == 1;
            for (int k = 1; k < count; k++) {
                wanted |= strcmp(names[k], kScenes[s].name) == 0;
            }
            if (!wanted) {
                continue;
            }
            const char *const name = kScenes[s].name;
            NSData *const right = run(kScenes[s].scene, YES, UINT32_MAX, 0);
            if (gTold || ![run(kScenes[s].scene, NO, UINT32_MAX, 0) isEqual:right]) {
                printf("short: FAILED: %s is not the same twice with all memory, or fails: %s\n", name, gWhy.UTF8String);
                return 1;
            }
            unsigned tolds = 0, rights = 0, pieces = 0;
            NSCountedSet *reasons = [NSCountedSet set];
            for (int way = 0; way < 3; way++) { // once, one piece, all from there on
                for (unsigned after = 0;; after++) {
                    const unsigned before = softAsks();
                    NSData *const now = run(kScenes[s].scene, YES, after, way == 0 ? 1 : way == 1 ? 3 : 1u << 30);
                    const BOOL reached = softAsks() - before > after, said = gTold;
                    NSString *const why = gWhy;
                    tries++;
                    if (!reached) {
                        break;
                    }
                    pieces = MAX(pieces, after + 1);
                    said ? tolds++ : rights++;
                    said ? [reasons addObject:why] : (void)0;
                    if (way == 0 && said) {
                        wrong++;
                        printf("short: WRONG: %s: piece %u was refused once, and the program is told: %s\n", name, after, why.UTF8String);
                    } else if (!said && ![now isEqual:right]) {
                        NSUInteger k = 0;
                        while (k < MIN(now.length, right.length) && ((const char *)now.bytes)[k] == ((const char *)right.bytes)[k]) {
                            k++;
                        }
                        wrong++;
                        printf("short: WRONG: %s: %s from the %uth on, other results and nobody is told (byte %lu of %lu)\n", name, way == 0 ? "a piece is refused once" : way == 1 ? "a piece is refused" : "no memory", after,
                               (unsigned long)k, (unsigned long)right.length);
                    }
                    NSData *const again = run(kScenes[s].scene, NO, UINT32_MAX, 0);
                    if (gTold || ![again isEqual:right]) {
                        wrong++;
                        printf("short: WRONG: %s: after %s from the %uth on, with all memory again: %s\n", name, way == 0 ? "a piece is refused once" : way == 1 ? "a piece is refused" : "no memory", after,
                               gTold ? gWhy.UTF8String : "other results");
                    }
                }
            }
            printf("%s: %u pieces: told %u times, right %u times\n", name, pieces, tolds, rights);
            if (getenv("SHORTWHY") != NULL) {
                for (NSString *why in reasons) {
                    printf("    %lu times: %s\n", (unsigned long)[reasons countForObject:why], why.UTF8String);
                }
            }
        }
        printf("short: %s, %u tries\n", wrong == 0 ? "ok" : "WRONG", tries);
        return wrong != 0;
    }
}
