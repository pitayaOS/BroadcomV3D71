// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  scenes.m
//
//  What only a V3D can show, as small pieces of work of one or two jobs each, for tools/visit/make.sh: scenes <folder> <name>..., or --list. With tools/soft/soft.m behind the device
//  every job goes into a file with its right answer (V3DSOFTJOBS); with V3DREAL=1 this Mac's GPU does the same work, and <folder>/<name>.raw of both have to be the same.
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <sys/stat.h>

extern id<MTLDevice> pretendDevice(void);
@interface NSObject (Private)
@property (nonatomic) BOOL yInvert; // of an attachment: its first line in memory is the lowest of the picture (Metal's own, for OpenGL)
@end

static id<MTLDevice> device;
static id<MTLCommandQueue> queue;
static id<MTLLibrary> library;

static NSString *const kSource = @"#include <metal_stdlib>\nusing namespace metal;\n"
    // ---- a texture's word from a register: a kernel, a fragment and a vertex function that take from pictures
    "kernel void taken(texture2d<float> a [[texture(0)]], texture2d<uint> b [[texture(1)]], texture2d_array<float> c [[texture(2)]], sampler s [[sampler(0)]], device float4 *o [[buffer(0)]],\n"
    " uint2 at [[thread_position_in_grid]]) { const float2 p = (float2(at) + .5) / 32; o[at.y * 32 + at.x] = a.sample(s, p * 1.3, level(at.x / 9)) + float4(b.read(at)) / 256\n"
    " + c.sample(s, p, at.y & 1).wzyx + a.gather(s, p) / 4; }\n"
    "struct V { float4 at [[position]]; float2 uv; float4 colour; };\n"
    "vertex V vertices(uint i [[vertex_id]], uint n [[instance_id]], texture2d<float> a [[texture(0)]], sampler s [[sampler(0)]]) {\n"
    " const float2 c = float2(i & 1, i >> 1), p = (float2(n % 8, n / 8) + c) / 8; const float4 t = a.sample(s, p, level(0));\n"
    " return {float4(p * 2 - 1 + (t.xy - .5) / 16, .5, 1), p, a.read(uint2(n, i * 5))}; }\n"
    "fragment float4 pixels(V v [[stage_in]], texture2d<float> a [[texture(0)]], texture2d<uint> b [[texture(1)]], sampler s [[sampler(0)]]) {\n"
    " return a.sample(s, v.uv * 1.7) * .5 + float4(b.read(uint2(v.at.xy) % 32)) / 1024 + v.colour * .25; }\n"
    "fragment float4 plain(V v [[stage_in]]) { return v.colour; }\n"
    // ---- pixels of 128 bits: each target has numbers that no other has
    "struct W { float4 at [[position]]; uint n [[flat]]; };\n"
    "vertex W large(uint i [[vertex_id]], uint n [[instance_id]]) { return {float4(float(i & 1) * 2.6 - 1 + n * .13, float(i >> 1) * 2.6 - 1 + n * .21, .5, 1), n}; }\n"
    "#define T(k) uint4 t##k [[color(k)]];\nstruct One { T(0) }; struct Two { T(0) T(1) }; struct Four { T(0) T(1) T(2) T(3) }; struct Eight { T(0) T(1) T(2) T(3) T(4) T(5) T(6) T(7) }; struct Ends { T(0) T(7) };\n"
    "static uint4 own(W w, uint k) { const uint2 p = uint2(w.at.xy); return uint4(p.x + p.y * 4096, k + 1, w.n * 77 + 5, 0x3f800000 ^ (p.x * 65537 * (k + 1))); }\n"
    "#define P(k) o.t##k = own(w, k);\n"
    "fragment One wide1(W w [[stage_in]]) { One o; P(0) return o; }\nfragment Two wide2(W w [[stage_in]]) { Two o; P(0) P(1) return o; }\n"
    "fragment Four wide4(W w [[stage_in]]) { Four o; P(0) P(1) P(2) P(3) return o; }\n"
    "fragment Eight wide8(W w [[stage_in]]) { Eight o; P(0) P(1) P(2) P(3) P(4) P(5) P(6) P(7) return o; }\nfragment Ends wideends(W w [[stage_in]]) { Ends o; P(0) P(7) return o; }\n"
    // ---- shapes for pictures upside down, in the middle of others, and points
    "vertex V shapes(uint i [[vertex_id]], uint n [[instance_id]]) { const float a = n * 2.4 + (i % 3) * 2.1, r = .15 + .1 * (n % 5);\n"
    " return {float4(float2(cos(n * 1.7), sin(n * 1.1)) * .7 + r * float2(cos(a), sin(a)), n / 32., 1), float2(0), float4(n & 1, (n >> 1) & 1, (n >> 2) & 1, 1) * .8 + .1}; }\n"
    "struct Point { float4 at [[position]]; float size [[point_size]]; float4 colour; };\n"
    "vertex Point points(uint n [[vertex_id]], constant float2 &size [[buffer(0)]]) { const float2 where[8] = {{64, 64}, {128, 32}, {32, 64}, {63.5, 128.5}, {192, 130}, {1, 1}, {255, 190}, {129, 100}};\n"
    " const float2 p = where[n % 8] + float2(n / 8) * 3.25; return {float4(p / size * float2(2, -2) + float2(-1, 1), .5, 1), float(1 + n * 3 % 41), float4(n & 1, (n >> 1) & 1, (n >> 2) & 1, 1) * .7 + .3}; }\n"
    "fragment float4 spots(Point p [[stage_in]], float2 c [[point_coord]]) { return float4(c, p.colour.z, 1); }\n"
    // ---- how long: the same numbers with fma, and with a product and a sum
    "kernel void fused(device float4 *o [[buffer(0)]], constant float4 *in [[buffer(1)]], uint i [[thread_position_in_grid]]) { float4 a = in[i & 15], b = in[(i + 1) & 15];\n"
    " for (int k = 0; k < 256; k++) { a = fma(a, float4(.75), b); b = fma(b, float4(-.5), a); } o[i] = a + b; }\n"
    "#pragma clang fp contract(off)\n"
    "kernel void apart(device float4 *o [[buffer(0)]], constant float4 *in [[buffer(1)]], uint i [[thread_position_in_grid]]) { float4 a = in[i & 15], b = in[(i + 1) & 15];\n"
    " for (int k = 0; k < 256; k++) { a = a * .75 + b; b = b * -.5 + a; } o[i] = a + b; }\n"
    // ---- the Pi's video decoder at 10 bits: strips of 128 bytes, 96 samples across, three in 32 bits. n: width, height, lines of a strip, where the two colours' half begins
    "static uint sample10(device const uint *b, uint x, uint y, uint tall) { const uint in = x % 96; return b[(x / 96 * tall + y) * 32 + in / 3] >> (in % 3 * 10) & 1023; }\n"
    "kernel void strips(device const uint *b [[buffer(0)]], constant uint4 &n [[buffer(1)]], texture2d<float, access::write> l [[texture(0)]], texture2d<float, access::write> c [[texture(1)]],\n"
    " uint2 at [[thread_position_in_grid]]) { l.write(float(sample10(b, at.x, at.y, n.z)) / 1023, at); if (all(at < n.xy / 2)) c.write(float4(sample10(b + n.w, at.x * 2, at.y, n.z / 2),\n"
    " sample10(b + n.w, at.x * 2 + 1, at.y, n.z / 2), 0, 1023) / 1023, at); }\n"
    "vertex float4 whole(uint i [[vertex_id]]) { return float4(float(i & 1) * 4 - 1, float(i >> 1) * 4 - 1, 0, 1); }\n"
    "fragment float4 luma(float4 at [[position]], device const uint *b [[buffer(0)]], constant uint4 &n [[buffer(1)]]) { const uint2 p = uint2(at.xy); return float(sample10(b, p.x, p.y, n.z)) / 1023; }\n"
    "fragment float4 chroma(float4 at [[position]], device const uint *b [[buffer(0)]], constant uint4 &n [[buffer(1)]]) { const uint2 p = uint2(at.xy);\n"
    " return float4(sample10(b + n.w, p.x * 2, p.y, n.z / 2), sample10(b + n.w, p.x * 2 + 1, p.y, n.z / 2), 0, 1023) / 1023; }\n";

static id<MTLTexture> texture(MTLPixelFormat format, NSUInteger width, NSUInteger height, NSUInteger layers, BOOL levels)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:width height:height mipmapped:levels];
    if (layers > 1) {
        d.textureType = MTLTextureType2DArray;
        d.arrayLength = layers;
    }
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
    d.storageMode = MTLStorageModeShared;
    return [device newTextureWithDescriptor:d];
}

/// Bytes that no rule of a picture's memory makes by itself
static id<MTLTexture> painted(MTLPixelFormat format, NSUInteger side, NSUInteger layers, BOOL levels)
{
    id<MTLTexture> t = texture(format, side, side, layers, levels);
    uint8_t *bytes = malloc(side * side * 4);
    for (NSUInteger layer = 0; layer < layers; layer++) {
        for (NSUInteger level = 0; level < t.mipmapLevelCount; level++) {
            const NSUInteger s = MAX(side >> level, 1u);
            for (NSUInteger i = 0; i < s * s; i++) {
                const NSUInteger x = i % s, y = i / s;
                bytes[4 * i] = (uint8_t)(x * 255 / s);
                bytes[4 * i + 1] = (uint8_t)(y * 255 / s);
                bytes[4 * i + 2] = (uint8_t)((x / 4 + y / 4) % 2 * 200 + 30 * layer);
                bytes[4 * i + 3] = (uint8_t)(255 - 40 * level);
            }
            [t replaceRegion:MTLRegionMake2D(0, 0, s, s) mipmapLevel:level slice:layer withBytes:bytes bytesPerRow:s * 4 bytesPerImage:s * s * 4];
        }
    }
    free(bytes);
    return t;
}

static NSData *bytesOf(id<MTLTexture> t, NSUInteger pixel)
{
    NSMutableData *all = [NSMutableData dataWithLength:t.width * t.height * pixel];
    [t getBytes:all.mutableBytes bytesPerRow:t.width * pixel fromRegion:MTLRegionMake2D(0, 0, t.width, t.height) mipmapLevel:0];
    return all;
}

static id<MTLComputePipelineState> kernel(NSString *name)
{
    NSError *error = nil;
    id<MTLComputePipelineState> state = [device newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:&error];
    if (state == nil) {
        printf("%s\n", error.localizedDescription.UTF8String);
    }
    return state;
}

static id<MTLRenderPipelineState> pipeline(NSString *vertex, NSString *fragment, MTLPixelFormat format, NSUInteger targets, BOOL depth)
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [library newFunctionWithName:vertex];
    d.fragmentFunction = [library newFunctionWithName:fragment];
    for (NSUInteger k = 0; k < 8; k++) {
        d.colorAttachments[k].pixelFormat = targets >> k & 1 ? format : MTLPixelFormatInvalid;
    }
    d.depthAttachmentPixelFormat = depth ? MTLPixelFormatDepth32Float : MTLPixelFormatInvalid;
    if ([vertex isEqual:@"points"]) {
        d.inputPrimitiveTopology = MTLPrimitiveTopologyClassPoint;
    }
    NSError *error = nil;
    id<MTLRenderPipelineState> state = [device newRenderPipelineStateWithDescriptor:d error:&error];
    if (state == nil) {
        printf("%s\n", error.localizedDescription.UTF8String);
    }
    return state;
}

static BOOL ran(id<MTLCommandBuffer> buffer)
{
    [buffer commit];
    [buffer waitUntilCompleted];
    if (buffer.error != nil) {
        printf("%s\n", buffer.error.localizedDescription.UTF8String);
    }
    return buffer.status == MTLCommandBufferStatusCompleted;
}

/// (the nearest pixel, and none mixed of several: a V3D may round those otherwise than the one in software, and then nothing could be said of the word)
static id<MTLSamplerState> sampler(void)
{
    MTLSamplerDescriptor *d = [MTLSamplerDescriptor new];
    d.minFilter = d.magFilter = MTLSamplerMinMagFilterNearest;
    d.mipFilter = MTLSamplerMipFilterNearest;
    d.sAddressMode = d.tAddressMode = MTLSamplerAddressModeRepeat;
    return [device newSamplerStateWithDescriptor:d];
}

/// A texture's word: by a kernel, a fragment function, a vertex function
static NSData *taken(NSString *by)
{
    id<MTLTexture> a = painted(MTLPixelFormatRGBA8Unorm, 32, 1, YES), b = painted(MTLPixelFormatRGBA8Uint, 32, 1, NO);
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    if ([by isEqual:@"kernel"]) {
        id<MTLComputePipelineState> state = kernel(@"taken");
        id<MTLBuffer> into = [device newBufferWithLength:32 * 32 * 16 options:0];
        if (state == nil) {
            return nil;
        }
        id<MTLComputeCommandEncoder> e = [buffer computeCommandEncoder];
        [e setComputePipelineState:state];
        [e setTexture:a atIndex:0];
        [e setTexture:b atIndex:1];
        [e setTexture:painted(MTLPixelFormatRGBA8Unorm, 32, 2, NO) atIndex:2];
        [e setSamplerState:sampler() atIndex:0];
        [e setBuffer:into offset:0 atIndex:0];
        [e dispatchThreads:MTLSizeMake(32, 32, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [e endEncoding];
        return ran(buffer) ? [NSData dataWithBytes:into.contents length:into.length] : nil;
    }
    const BOOL vertex = [by isEqual:@"vertex"];
    id<MTLRenderPipelineState> state = pipeline(@"vertices", vertex ? @"plain" : @"pixels", MTLPixelFormatRGBA8Unorm, 1, NO);
    if (state == nil) {
        return nil;
    }
    id<MTLTexture> into = texture(MTLPixelFormatRGBA8Unorm, 128, 96, 1, NO);
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = into;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:pass];
    [e setRenderPipelineState:state];
    [e setVertexTexture:a atIndex:0];
    [e setVertexSamplerState:sampler() atIndex:0];
    if (!vertex) {
        [e setFragmentTexture:a atIndex:0];
        [e setFragmentTexture:b atIndex:1];
        [e setFragmentSamplerState:sampler() atIndex:0];
    }
    [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:32];
    [e endEncoding];
    return ran(buffer) ? bytesOf(into, 4) : nil;
}

/// Two passes into `targets` attachments of 128 bits a pixel: the second one loads what the first one stored
static NSData *wideTargets(NSUInteger targets, NSString *fragment)
{
    id<MTLRenderPipelineState> state = pipeline(@"large", fragment, MTLPixelFormatRGBA32Uint, targets, NO);
    if (state == nil) {
        return nil;
    }
    NSMutableArray<id<MTLTexture>> *into = [NSMutableArray array];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    for (NSUInteger k = 0; k < 8; k++) {
        if (targets >> k & 1) {
            [into addObject:texture(MTLPixelFormatRGBA32Uint, 100, 60, 1, NO)];
            pass.colorAttachments[k].texture = into.lastObject;
            pass.colorAttachments[k].clearColor = MTLClearColorMake(7, 1000 + k, 3e9, 1);
            pass.colorAttachments[k].storeAction = MTLStoreActionStore;
        }
    }
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    for (int turn = 0; turn < 2; turn++) {
        for (NSUInteger k = 0; k < 8; k++) {
            pass.colorAttachments[k].loadAction = turn == 0 ? MTLLoadActionClear : MTLLoadActionLoad;
        }
        id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:pass];
        [e setRenderPipelineState:state];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:turn == 0 ? 4 : 1 baseInstance:turn == 0 ? 0 : 6];
        [e endEncoding];
    }
    if (!ran(buffer)) {
        return nil;
    }
    NSMutableData *all = [NSMutableData data];
    for (id<MTLTexture> t in into) {
        [all appendData:bytesOf(t, 16)];
    }
    return all;
}

/// Pictures whose first line in memory is the lowest one: stored, then loaded again and drawn over. yInvert is a private setting, which this Mac's GPU is never given: it draws the picture
/// the usual way up, and the lines are turned here
static NSData *upsideDown(NSUInteger lines)
{
    id<MTLRenderPipelineState> state = pipeline(@"shapes", @"plain", MTLPixelFormatRGBA8Unorm, 1, NO);
    id<MTLTexture> into = texture(MTLPixelFormatRGBA8Unorm, 100, lines, 1, NO);
    if (state == nil) {
        return nil;
    }
    const BOOL real = getenv("V3DREAL") != NULL;
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    for (NSUInteger turn = 0; turn < 2; turn++) {
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = into;
        pass.colorAttachments[0].loadAction = turn == 0 ? MTLLoadActionClear : MTLLoadActionLoad;
        pass.colorAttachments[0].clearColor = MTLClearColorMake(.2, .4, .6, 1);
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        if (!real) {
            ((NSObject *)pass.colorAttachments[0]).yInvert = YES;
        }
        id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:pass];
        [e setRenderPipelineState:state];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:turn == 0 ? 20 : 3 baseInstance:turn == 0 ? 0 : 22];
        [e endEncoding];
    }
    NSData *const all = ran(buffer) ? bytesOf(into, 4) : nil;
    if (!real || all == nil) {
        return all;
    }
    NSMutableData *const turned = [NSMutableData data];
    for (NSUInteger y = lines; y-- > 0;) {
        [turned appendData:[all subdataWithRange:NSMakeRange(y * 400, 400)]];
    }
    return turned;
}

/// A pass into a picture of rows that lies in the middle of a larger one: nothing beside it may change
static NSData *inTheMiddle(BOOL turned)
{
    const NSUInteger row = 256 * 4;
    id<MTLRenderPipelineState> state = pipeline(@"shapes", @"plain", MTLPixelFormatRGBA8Unorm, 1, NO);
    id<MTLBuffer> all = [device newBufferWithLength:row * 200 options:0];
    memset(all.contents, 0x33, all.length);
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:100 height:90 mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> into = [all newTextureWithDescriptor:d offset:row * 40 + 64 * 4 bytesPerRow:row];
    if (state == nil || into == nil) {
        return nil;
    }
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = into;
    pass.colorAttachments[0].loadAction = MTLLoadActionLoad;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    if (turned) {
        ((NSObject *)pass.colorAttachments[0]).yInvert = YES;
    }
    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:pass];
    [e setRenderPipelineState:state];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:24];
    [e endEncoding];
    return ran(buffer) ? [NSData dataWithBytes:all.contents length:all.length] : nil;
}

/// Points of 1 to 41 pixels over the seams of tiles and the picture's edges. The first 8 have their middles in the picture, one of 40 has not
static NSData *pointsAtSeams(NSUInteger from, NSUInteger count)
{
    const float size[2] = {260, 196};
    id<MTLRenderPipelineState> state = pipeline(@"points", @"spots", MTLPixelFormatRGBA8Unorm, 1, NO);
    id<MTLTexture> into = texture(MTLPixelFormatRGBA8Unorm, 260, 196, 1, NO);
    if (state == nil) {
        return nil;
    }
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = into;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:pass];
    [e setRenderPipelineState:state];
    [e setVertexBytes:size length:sizeof(size) atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypePoint vertexStart:from vertexCount:count];
    [e endEncoding];
    return ran(buffer) ? bytesOf(into, 4) : nil;
}

static NSData *counted(NSString *name, NSUInteger threads)
{
    id<MTLComputePipelineState> state = kernel(name);
    id<MTLBuffer> into = [device newBufferWithLength:threads * 16 options:0], from = [device newBufferWithLength:256 options:0];
    if (state == nil) {
        return nil;
    }
    for (int i = 0; i < 64; i++) {
        ((float *)from.contents)[i] = (float)(i * 37 % 64) / 64 - .5f;
    }
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    id<MTLComputeCommandEncoder> e = [buffer computeCommandEncoder];
    [e setComputePipelineState:state];
    [e setBuffer:into offset:0 atIndex:0];
    [e setBuffer:from offset:0 atIndex:1];
    [e dispatchThreads:MTLSizeMake(threads, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
    [e endEncoding];
    return ran(buffer) ? [NSData dataWithBytes:into.contents length:into.length] : nil;
}

/// A picture of the Pi's video decoder at 10 bits, by a kernel or by two passes
static NSData *strips(uint32_t width, uint32_t height, BOOL draws)
{
    const uint32_t tall = (height + 15) & ~15u, across = (width + 95) / 96, half = across * tall * 32, n[4] = {width, height, tall, half};
    id<MTLBuffer> from = [device newBufferWithLength:(NSUInteger)half * 6 options:0];
    uint32_t *words = from.contents;
    for (uint32_t i = 0; i < half * 3 / 2; i++) { // (a short pattern: a job's file is packed)
        words[i] = ((i % 61) * 16 + 3) | ((i % 53) * 19 + 1) << 10 | ((i % 7) * 140 + i % 11) << 20;
    }
    id<MTLTexture> luma = texture(MTLPixelFormatR16Unorm, width, height, 1, NO), chroma = texture(MTLPixelFormatRG16Unorm, width / 2, height / 2, 1, NO);
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    if (!draws) {
        id<MTLComputePipelineState> state = kernel(@"strips");
        if (state == nil) {
            return nil;
        }
        id<MTLComputeCommandEncoder> e = [buffer computeCommandEncoder];
        [e setComputePipelineState:state];
        [e setBuffer:from offset:0 atIndex:0];
        [e setBytes:n length:sizeof(n) atIndex:1];
        [e setTexture:luma atIndex:0];
        [e setTexture:chroma atIndex:1];
        [e dispatchThreads:MTLSizeMake(width, height, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [e endEncoding];
    }
    for (int plane = 0; draws && plane < 2; plane++) {
        id<MTLRenderPipelineState> state = pipeline(@"whole", plane == 0 ? @"luma" : @"chroma", plane == 0 ? MTLPixelFormatR16Unorm : MTLPixelFormatRG16Unorm, 1, NO);
        if (state == nil) {
            return nil;
        }
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = plane == 0 ? luma : chroma;
        pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:pass];
        [e setRenderPipelineState:state];
        [e setFragmentBuffer:from offset:0 atIndex:0];
        [e setFragmentBytes:n length:sizeof(n) atIndex:1];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e endEncoding];
    }
    if (!ran(buffer)) {
        return nil;
    }
    NSMutableData *all = [bytesOf(luma, 2) mutableCopy];
    [all appendData:bytesOf(chroma, 4)];
    return all;
}

/// Threads that call functions out of a table: `many`: neighbours call different ones, else a threadgroup calls the same
static NSData *tables(BOOL many)
{
    NSError *error = nil;
    id<MTLLibrary> own = [device newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\n"
        "typedef uint F(uint, uint2, texture2d<uint>, device atomic_uint *);\n"
        "[[visible]] uint adds(uint v, uint2 at, texture2d<uint> t, device atomic_uint *n) { return v + at.x * 257 + 1; }\n"
        "[[visible]] uint takes(uint v, uint2 at, texture2d<uint> t, device atomic_uint *n) { return v * 3 ^ t.read(at % 32).x; }\n"
        "[[visible]] uint counts(uint v, uint2 at, texture2d<uint> t, device atomic_uint *n) { atomic_fetch_add_explicit(n + (v & 3), at.y + 1, memory_order_relaxed); return v ^ 0x5a5a; }\n"
        "[[visible]] uint loops(uint v, uint2 at, texture2d<uint> t, device atomic_uint *n) { for (uint k = 0; k <= (at.x & 7); k++) v = v * 5 + adds(k, at, t, n); return v; }\n"
        "kernel void calls(visible_function_table<F> f [[buffer(0)]], device uint *o [[buffer(1)]], device atomic_uint *n [[buffer(2)]], constant uint &many [[buffer(3)]],\n"
        " texture2d<uint> t [[texture(0)]], uint2 at [[thread_position_in_grid]], uint2 group [[threadgroup_position_in_grid]]) {\n"
        " uint v = at.y * 64 + at.x; for (uint k = 0; k < 6; k++) v = f[(many ? at.x * 7 + at.y * 3 + k + (v & 1) : group.x + group.y + k) & 3](v, at, t, n); o[at.y * 64 + at.x] = v; }\n"
                                               options:nil error:&error];
    NSMutableArray<id<MTLFunction>> *functions = [NSMutableArray array];
    for (NSString *name in @[@"adds", @"takes", @"counts", @"loops"]) {
        id<MTLFunction> function = [own newFunctionWithName:name];
        if (function != nil) {
            [functions addObject:function];
        }
    }
    MTLComputePipelineDescriptor *d = [MTLComputePipelineDescriptor new];
    d.computeFunction = [own newFunctionWithName:@"calls"];
    d.linkedFunctions = [MTLLinkedFunctions linkedFunctions];
    d.linkedFunctions.functions = functions;
    id<MTLComputePipelineState> state = functions.count != 4 ? nil : [device newComputePipelineStateWithDescriptor:d options:0 reflection:nil error:&error];
    if (state == nil) {
        printf("tables: %s\n", error.localizedDescription.UTF8String);
        return nil;
    }
    MTLVisibleFunctionTableDescriptor *t = [MTLVisibleFunctionTableDescriptor visibleFunctionTableDescriptor];
    t.functionCount = 4;
    id<MTLVisibleFunctionTable> table = [state newVisibleFunctionTableWithDescriptor:t];
    for (NSUInteger k = 0; k < 4; k++) {
        [table setFunction:[state functionHandleWithFunction:functions[k]] atIndex:k];
    }
    MTLTextureDescriptor *p = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Uint width:32 height:32 mipmapped:NO];
    id<MTLTexture> picture = [device newTextureWithDescriptor:p];
    uint32_t pixels[32 * 32];
    for (uint32_t k = 0; k < 32 * 32; k++) {
        pixels[k] = k * 2654435761u;
    }
    [picture replaceRegion:MTLRegionMake2D(0, 0, 32, 32) mipmapLevel:0 withBytes:pixels bytesPerRow:128];
    id<MTLBuffer> out = [device newBufferWithLength:64 * 32 * 4 options:0], counts = [device newBufferWithLength:16 options:0];
    memset(out.contents, 0, out.length);
    memset(counts.contents, 0, counts.length);
    const uint32_t each = many;
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [buffer computeCommandEncoder];
    [encoder setComputePipelineState:state];
    [encoder setVisibleFunctionTable:table atBufferIndex:0];
    [encoder setBuffer:out offset:0 atIndex:1];
    [encoder setBuffer:counts offset:0 atIndex:2];
    [encoder setBytes:&each length:4 atIndex:3];
    [encoder setTexture:picture atIndex:0];
    [encoder dispatchThreadgroups:MTLSizeMake(8, 4, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [encoder endEncoding];
    if (!ran(buffer)) {
        return nil;
    }
    NSMutableData *all = [NSMutableData dataWithBytes:out.contents length:out.length];
    [all appendBytes:counts.contents length:counts.length];
    return all;
}

int main(int argc, char **argv)
{
    static const struct { const char *name; NSData *(^does)(void); } scenes[] = {
        {"word-kernel", ^{ return taken(@"kernel"); }}, {"word-fragment", ^{ return taken(@"fragment"); }}, {"word-vertex", ^{ return taken(@"vertex"); }},
        {"plain-kernel", ^{ return taken(@"kernel"); }}, {"plain-fragment", ^{ return taken(@"fragment"); }}, {"plain-vertex", ^{ return taken(@"vertex"); }},
        {"wide-1", ^{ return wideTargets(1, @"wide1"); }}, {"wide-2", ^{ return wideTargets(3, @"wide2"); }}, {"wide-4", ^{ return wideTargets(15, @"wide4"); }}, {"wide-8", ^{ return wideTargets(255, @"wide8"); }},
        {"wide-ends", ^{ return wideTargets(0x81, @"wideends"); }}, {"flip-64", ^{ return upsideDown(64); }}, {"flip-100", ^{ return upsideDown(100); }}, {"flip-1080", ^{ return upsideDown(1080); }},
        {"middle", ^{ return inTheMiddle(NO); }}, {"middle-flip", ^{ return inTheMiddle(YES); }}, {"points", ^{ return pointsAtSeams(0, 21); }}, {"points-outside", ^{ return pointsAtSeams(22, 1); }}, {"time-fma", ^{ return counted(@"fused", 16384); }}, {"time-apart", ^{ return counted(@"apart", 16384); }},
        {"strips-kernel", ^{ return strips(400, 100, NO); }}, {"strips-pass", ^{ return strips(400, 100, YES); }}, {"time-strips-kernel", ^{ return strips(960, 540, NO); }},
        {"time-strips-pass", ^{ return strips(960, 540, YES); }},
        {"tables-one", ^{ return tables(NO); }}, {"tables-many", ^{ return tables(YES); }},
    };
    enum { kScenes = sizeof(scenes) / sizeof(scenes[0]) };
    @autoreleasepool {
        if (argc == 2 && strcmp(argv[1], "--list") == 0) {
            for (int k = 0; k < kScenes; k++) {
                puts(scenes[k].name);
            }
            return 0;
        }
        if (argc < 3) {
            fprintf(stderr, "scenes <folder> <name>..., or --list\n");
            return 2;
        }
        setvbuf(stdout, NULL, _IOLBF, 0);
        device = pretendDevice();
        queue = [device newCommandQueue];
        NSError *error = nil;
        library = [device newLibraryWithSource:kSource options:nil error:&error];
        if (library == nil) {
            printf("scenes: FAILED: %s\n", error.localizedDescription.UTF8String);
            return 1;
        }
        int bad = 0;
        for (int i = 2; i < argc; i++) {
            NSData *made = nil;
            for (int k = 0; k < kScenes; k++) {
                if (strcmp(scenes[k].name, argv[i]) == 0) {
                    made = scenes[k].does();
                }
            }
            NSString *path = [NSString stringWithFormat:@"%s/%s.raw", argv[1], argv[i]];
            printf("%s: %s\n", argv[i], made != nil && [made writeToFile:path atomically:YES] ? "made" : "NOT made");
            bad += made == nil;
        }
        return bad != 0;
    }
}
