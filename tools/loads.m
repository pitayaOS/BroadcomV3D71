// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  loads.m
//
//  loads <folder> [<case>...]: passes that load a picture and draw over all of it, a part, or nearly all, each into <folder>/<case>.raw, with the device that tools/programs/pretend.m gives.
//  In most of them exactly one pixel, or one of its samples or channels, keeps what was there, each by another way for a draw not to cover it: a driver that leaves out the load there
//  shows what the tile before left in the GPU's memory. tools/loads.sh runs it with this Mac's GPU and with ours, and compares; each case says what of it has to be loaded.
//  "cut-...": a pass that goes on in another job behind a barrier, since what is before that writes what is behind it reads, by an address or a number that the program changes after the
//  draws are encoded; "parted-...": the same as two passes, which must be the same picture.
//  "random<n>": rectangles at random places, opaque and blended, whole and between pixels.
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/message.h>

extern id<MTLDevice> pretendDevice(void);

enum { W = 330, H = 200 }; // no multiple of a tile either way
static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLLibrary> gLibrary;
static BOOL gTurned; // the pictures of the case "turned-..." are upside down in memory, and the pass is told so

@interface MTLRenderPassAttachmentDescriptor (Private)
@property (nonatomic) BOOL yInvert;
@end

/// The lines of a picture the other way round, if this case has that
static NSData *turned(NSData *picture)
{
    if (!gTurned) {
        return picture;
    }
    NSMutableData *t = [NSMutableData dataWithLength:picture.length];
    for (NSUInteger y = 0; y < H; y++) {
        memcpy((uint8_t *)t.mutableBytes + y * W * 4, (const uint8_t *)picture.bytes + (H - 1 - y) * W * 4, W * 4);
    }
    return t;
}

static NSString *const kSource = @"#include <metal_stdlib>\n using namespace metal;\n"
    "struct V { float4 at [[position]]; float4 colour; };\n"
    "struct Port { float2 size; float z, w; };\n"
    "struct In { float2 at [[attribute(0)]]; };\n"
    "static V put(float2 p, constant Port &port, constant float4 &c) { V v; v.at = float4(p.x / port.size.x * 2 - 1, 1 - p.y / port.size.y * 2, port.z, 1) * port.w; v.colour = c; return v; }\n"
    "vertex V v_plain(uint id [[vertex_id]], constant float2 *p [[buffer(0)]], constant Port &port [[buffer(1)]], constant float4 &c [[buffer(2)]]) { return put(p[id], port, c); }\n"
    "vertex V v_given(In in [[stage_in]], constant Port &port [[buffer(1)]], constant float4 &c [[buffer(2)]]) { return put(in.at, port, c); }\n"
    "vertex V v_matrix(In in [[stage_in]], constant float4x4 &m [[buffer(1)]], constant float4 &c [[buffer(2)]]) { V v; v.at = m * float4(in.at, 0, 1); v.colour = c; return v; }\n"
    "vertex V v_whole(uint id [[vertex_id]], constant float4 &c [[buffer(2)]]) { V v; v.at = float4(id == 1 ? 3.0 : -1.0, id == 2 ? 3.0 : -1.0, 0, 1); v.colour = c; return v; }\n"
    "vertex V v_instances(uint id [[vertex_id]], uint n [[instance_id]], constant float2 *p [[buffer(0)]], constant Port &port [[buffer(1)]], constant float4 &c [[buffer(2)]])\n"
    "{ return put(p[id] + float2(n * port.size.x / 2, 0), port, c); }\n"
    "fragment float4 f_colour(V v [[stage_in]]) { return v.colour; }\n"
    "fragment float4 f_drops(V v [[stage_in]]) { if (all(uint2(v.at.xy) == uint2(100, 60))) discard_fragment(); return v.colour; }\n"
    "struct Masked { float4 colour [[color(0)]]; uint mask [[sample_mask]]; };\n"
    "fragment Masked f_masks(V v [[stage_in]]) { return {v.colour, all(uint2(v.at.xy) == uint2(100, 60)) ? 0u : ~0u}; }\n"
    "struct Deep { float4 colour [[color(0)]]; float depth [[depth(any)]]; };\n"
    "fragment Deep f_deep(V v [[stage_in]]) { return {v.colour, all(uint2(v.at.xy) == uint2(100, 60)) ? 0.75f : 0.25f}; }\n"
    "fragment float4 f_reads(V v [[stage_in]], float4 was [[color(0)]]) { return was * 0.5 + v.colour * 0.5; }\n"
    "struct Two { float4 a [[color(0)]], b [[color(1)]]; };\n"
    "fragment Two f_two(V v [[stage_in]]) { return {v.colour, v.colour.bgra}; }\n"
    "fragment Two f_copies(V v [[stage_in]], float4 was [[color(1)]]) { return {was, float4(0, 0, 1, 1)}; }\n"
    "fragment float4 f_second(V v [[stage_in]], float4 was [[color(1)]]) { return was; }\n"
    "struct Second { float4 b [[color(1)]]; };\n"
    "fragment Second f_other(V v [[stage_in]]) { return {v.colour}; }\n"
    "fragment float4 f_writes(V v [[stage_in]], device uint *seen [[buffer(0)]]) { seen[0] = 1; return v.colour; }\n"
    "struct Memory { device float4 *at; };\n"
    "struct Painted { texture2d<float, access::write> t [[id(0)]]; };\n"
    "static uint placeOf(V v) { uint2 p = uint2(v.at.xy); return p.y * 330 + p.x; }\n"
    "static float4 toned(V v) { return float4(float2(uint2(v.at.xy) % 200), 50, 255) / 255; }\n"
    "fragment float4 f_keeps(V v [[stage_in]], device float4 *to [[buffer(1)]]) { to[placeOf(v)] = toned(v); return v.colour; }\n"
    "fragment float4 f_keepsfound(V v [[stage_in]], constant Memory &m [[buffer(0)]]) { m.at[placeOf(v)] = toned(v); return v.colour; }\n"
    "fragment float4 f_paintsfound(V v [[stage_in]], constant Painted &m [[buffer(2)]]) { m.t.write(toned(v), uint2(v.at.xy)); return v.colour; }\n"
    "fragment float4 f_shows(V v [[stage_in]], device const float4 *from [[buffer(1)]]) { return from[placeOf(v)]; }\n"
    "fragment float4 f_showsfound(V v [[stage_in]], constant Memory &m [[buffer(0)]]) { return m.at[placeOf(v)]; }\n"
    "fragment float4 f_showspainted(V v [[stage_in]], texture2d<float> t [[texture(0)]]) { return t.read(uint2(v.at.xy)); }\n"
    "fragment float4 f_samples(V v [[stage_in]], texture2d<float> t [[texture(0)]]) { uint2 p = uint2(v.at.xy); return t.read(uint2(p.x - (v.colour.r < 0.5 && p.x >= 100 ? 95 : 0), v.colour.a < 0.75 ? 199 - p.y : p.y)).gbra; }\n"
    "fragment float4 f_places(V v [[stage_in]]) { return float4(float2(uint2(v.at.xy) % 200), 100, 255) / 255; }\n"
    "kernel void k_fills(device float2 *to [[buffer(0)]], constant float2 *from [[buffer(1)]], uint n [[thread_position_in_grid]]) { to[n] = from[n]; }\n";

struct How { // what is not the same in all pipelines
    BOOL blends, coverage, second, listed;
    MTLColorWriteMask unwritten;
    MTLPixelFormat depth, stencil;
    NSUInteger samples;
};

static id<MTLRenderPipelineState> pipeline(NSString *vertex, NSString *fragment, struct How how)
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [gLibrary newFunctionWithName:vertex];
    d.fragmentFunction = [gLibrary newFunctionWithName:fragment];
    if ([vertex isEqualToString:@"v_given"] || [vertex isEqualToString:@"v_matrix"]) {
        d.vertexDescriptor = [MTLVertexDescriptor vertexDescriptor];
        d.vertexDescriptor.attributes[0].format = MTLVertexFormatFloat2;
        d.vertexDescriptor.attributes[0].bufferIndex = 0;
        d.vertexDescriptor.layouts[0].stride = 8;
    }
    for (int i = 0; i < 1 + how.second; i++) {
        d.colorAttachments[i].pixelFormat = MTLPixelFormatRGBA8Unorm;
        d.colorAttachments[i].writeMask = MTLColorWriteMaskAll & ~how.unwritten;
        d.colorAttachments[i].blendingEnabled = how.blends;
        d.colorAttachments[i].sourceRGBBlendFactor = MTLBlendFactorOne;
        d.colorAttachments[i].destinationRGBBlendFactor = d.colorAttachments[i].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    }
    d.depthAttachmentPixelFormat = how.depth;
    d.stencilAttachmentPixelFormat = how.stencil;
    d.rasterSampleCount = MAX(how.samples, 1u);
    d.alphaToCoverageEnabled = how.coverage;
    d.supportIndirectCommandBuffers = how.listed;
    NSError *error = nil;
    id<MTLRenderPipelineState> made = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
    if (made == nil) {
        printf("loads: FAILED: no pipeline of %s and %s: %s\n", vertex.UTF8String, fragment.UTF8String, error.localizedDescription.UTF8String);
        exit(1);
    }
    return made;
}

static id<MTLTexture> texture(MTLPixelFormat format, NSUInteger width, NSUInteger height, NSUInteger layers)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:width height:height mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = format == MTLPixelFormatRGBA8Unorm ? MTLStorageModeShared : MTLStorageModePrivate;
    if (layers > 1) {
        d.textureType = MTLTextureType2DArray;
        d.arrayLength = layers;
    }
    return [gDevice newTextureWithDescriptor:d];
}

/// A picture with something else in each pixel
static id<MTLTexture> noise(NSUInteger layers, uint32_t seed)
{
    id<MTLTexture> t = texture(MTLPixelFormatRGBA8Unorm, W, H, layers);
    NSMutableData *bytes = [NSMutableData dataWithLength:W * H * 4];
    for (NSUInteger layer = 0; layer < layers; layer++) {
        uint32_t *words = bytes.mutableBytes;
        for (NSUInteger i = 0; i < W * H; i++) {
            seed = seed * 1664525 + 1013904223;
            words[i] = seed >> 7 | 0xff000000;
        }
        [t replaceRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0 slice:layer withBytes:turned(bytes).bytes bytesPerRow:W * 4 bytesPerImage:0];
    }
    return t;
}

static void store(NSString *folder, NSString *name, NSArray<id<MTLTexture>> *pictures)
{
    NSMutableData *all = [NSMutableData data];
    for (id<MTLTexture> t in pictures) {
        for (NSUInteger layer = 0; layer < t.arrayLength; layer++) {
            NSMutableData *bytes = [NSMutableData dataWithLength:W * H * 4];
            [t getBytes:bytes.mutableBytes bytesPerRow:W * 4 bytesPerImage:W * H * 4 fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0 slice:layer];
            [all appendData:turned(bytes)];
        }
    }
    [all writeToFile:[folder stringByAppendingFormat:@"/%@.raw", name] atomically:YES];
}

typedef struct { float x, y; } Corner;
static NSUInteger rectangle(Corner *p, float left, float top, float right, float bottom, BOOL strip)
{
    if (strip) {
        p[0] = (Corner){left, top}; p[1] = (Corner){left, bottom}; p[2] = (Corner){right, top}; p[3] = (Corner){right, bottom};
        return 4;
    }
    p[0] = (Corner){left, top}; p[1] = (Corner){left, bottom}; p[2] = (Corner){right, bottom};
    p[3] = (Corner){right, bottom}; p[4] = (Corner){right, top}; p[5] = (Corner){left, top};
    return 6;
}

static void given(id<MTLRenderCommandEncoder> e, const Corner *p, NSUInteger count, float red, float green, float blue, float alpha)
{
    const float port[4] = {W, H, 0, 1}, colour[4] = {red, green, blue, alpha};
    [e setVertexBytes:p length:count * sizeof(*p) atIndex:0];
    [e setVertexBytes:port length:sizeof(port) atIndex:1];
    [e setVertexBytes:colour length:sizeof(colour) atIndex:2];
}

// Each case, and what its last pass has to load: "no" group of tiles, "all" of them, or "some"; after a "-", of which attachment
static const char *const kCases[] = {
    // covered whole
    "whole no", "strip no", "indexed no", "attributes no", "matrix no", "triangle no", "halves no", "quarters no", "above-blends no", "below-blends no", "scaled no", "two no", "changed-to-whole no",
    "written-to-whole no", "depth-always no", "scissor-same no", "behind-one no",
    // one pixel, sample or channel is not, or it cannot be known
    "blends all", "masked all", "drops all", "masks all", "deep all", "less all", "stencil all", "coverage all", "reads all", "read-before all", "culled all", "lines all", "restarts all",
    "short-right some", "short-bottom some", "short-left some", "short-corner some", "between some", "seam all", "scissor some", "viewport some", "viewport-moved some", "beyond all", "behind all",
    "instances all", "indirect all", "changed-from-whole some", "written-from-whole some", "smaller some", "one-of-two no-0,all-1", "second-short some-1", "layers all", "biased all", "sloped all", "writes all", "writes-vertices all",
    "read-second all-1", "cut some", "data no", "data-cut some-0,all-7,all-6", "data-layers all-0", "cut-twice some", "gap some", "sliver some", "points all", "nothing all", "short-index all", "tiny some", "far all", "mixed-order all-0,all-1", "read-after no",
    "many all", "level some", "counted no", "listed all",
    "turned-whole no", "turned-strip no", "turned-short-bottom some", "turned-short-right some", "turned-short-corner some", "turned-blends all", "turned-two no", "turned-layers all",
    "turned-level some", "turned-read-second all-1", "turned-cut some", "turned-cut-twice some", "turned-tiny some", "turned-less all",
    "samples no", "samples-between some", "samples-coverage all",
    "cut-moved some", "cut-found some", "cut-painted some", "parted-moved some", "parted-found some", "parted-painted some",
};

/// Whether the last of the passes that ran knows which groups of tiles it drew. Who has a copy of the picture goes by that, and of a pass that does not know it all of the picture counts as changed
static BOOL gKnows;
static void runs(id<MTLCommandBuffer> buffer)
{
    NSArray *const jobs = [(id)buffer respondsToSelector:NSSelectorFromString(@"jobs")] ? [[(id)buffer valueForKey:@"jobs"] copy] : nil;
    [buffer commit];
    [buffer waitUntilCompleted];
    uint32_t groups[32] = {0}, width = 0, height = 0; // (struct BroadcomV3D71DrawnGroups has seven of these numbers)
    const SEL ask = NSSelectorFromString(@"takesDrawnGroups:width:height:");
    gKnows = [jobs.lastObject respondsToSelector:ask] && ((BOOL (*)(id, SEL, void *, uint32_t *, uint32_t *))objc_msgSend)(jobs.lastObject, ask, groups, &width, &height) && groups[0] != 0;
}

/// The cases "cut-..." and "parted-..." into this picture. The address and the number are of others until the draws are encoded
static void drawnBehind(NSString *name, id<MTLTexture> into)
{
    const BOOL parted = [name hasPrefix:@"parted-"], moved = [name hasSuffix:@"-moved"], painted = [name hasSuffix:@"-painted"];
    NSMutableData *some = [NSMutableData dataWithLength:W * H * 16];
    for (NSUInteger i = 0; i < W * H; i++) { // what is there where the first draw writes nothing
        ((float *)some.mutableBytes)[4 * i + 2] = (float)(i % 251) / 255;
        ((float *)some.mutableBytes)[4 * i + 3] = 1;
    }
    id<MTLBuffer> memory = [gDevice newBufferWithBytes:some.bytes length:some.length options:0], other = [gDevice newBufferWithBytes:some.bytes length:some.length options:0];
    id<MTLBuffer> address = [gDevice newBufferWithLength:16 options:0], number = [gDevice newBufferWithLength:16 options:0];
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:W height:H mipmapped:NO];
    t.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    t.storageMode = MTLStorageModeShared;
    id<MTLTexture> pictures[2] = {[gDevice newTextureWithDescriptor:t], [gDevice newTextureWithDescriptor:t]};
    for (int i = 0; i < 2; i++) {
        [pictures[i] replaceRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0 withBytes:some.bytes bytesPerRow:W * 16];
    }
    *(uint64_t *)address.contents = other.gpuAddress;
    *(uint64_t *)number.contents = pictures[1].gpuResourceID._impl;
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    d.colorAttachments[0].texture = into;
    d.colorAttachments[0].loadAction = MTLLoadActionLoad;
    id<MTLRenderPipelineState> states[2] = {pipeline(@"v_plain", painted ? @"f_paintsfound" : moved ? @"f_keepsfound" : @"f_keeps", (struct How){0}),
                                            pipeline(@"v_plain", painted ? @"f_showspainted" : moved ? @"f_shows" : @"f_showsfound", (struct How){0})};
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> e = nil;
    for (int i = 0; i < 2; i++) {
        if (i == 1 && parted) {
            [e endEncoding];
            e = nil;
        } else if (i == 1 && getenv("V3DREAL") == NULL) { // (this Mac's GPU has no such barrier, and its picture of the case is not looked at)
            [e memoryBarrierWithScope:MTLBarrierScopeBuffers | MTLBarrierScopeTextures afterStages:MTLRenderStageFragment beforeStages:MTLRenderStageFragment];
        }
        if (e == nil) {
            e = [buffer renderCommandEncoderWithDescriptor:d];
            for (id<MTLResource> one in @[memory, other, pictures[0], pictures[1]]) {
                [e useResource:one usage:MTLResourceUsageRead | MTLResourceUsageWrite stages:MTLRenderStageFragment];
            }
            [e setFragmentBuffer:address offset:0 atIndex:0];
            [e setFragmentBuffer:memory offset:0 atIndex:1];
            [e setFragmentBuffer:number offset:0 atIndex:2];
            [e setFragmentTexture:pictures[0] atIndex:0];
        }
        Corner p[6];
        rectangle(p, i == 0 ? 20 : 60, i == 0 ? 20 : 50, i == 0 ? 200 : 300, i == 0 ? 150 : 171, NO);
        [e setRenderPipelineState:states[i]];
        given(e, p, 6, 0.2f, 0.4f, 0.6f, 1);
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    }
    [e endEncoding];
    *(uint64_t *)address.contents = memory.gpuAddress;
    *(uint64_t *)number.contents = pictures[0].gpuResourceID._impl;
    runs(buffer);
    if (buffer.error != nil) {
        printf("%s: %s\n", name.UTF8String, buffer.error.localizedDescription.UTF8String);
    }
}

/// Draws a case, and gives back what it drew into
static NSArray *drawn(NSString *name)
{
    if ([name hasPrefix:@"turned-"]) {
        name = [name substringFromIndex:7]; // must be the picture of this one
    }
    if ([name hasPrefix:@"parted-"] || ([name hasPrefix:@"cut-"] && ![name isEqualToString:@"cut-twice"])) {
        id<MTLTexture> picture = noise(1, 1);
        drawnBehind(name, picture);
        return @[picture];
    }
    __block struct How how = {0};
    __block NSString *vertex = @"v_plain", *fragment = @"f_colour";
    NSArray *(^is)(NSString *) = ^NSArray *(NSString *one) { return [name isEqualToString:one] ? @[] : nil; };
    const BOOL layered = is(@"layers") || is(@"data-layers"), two = is(@"two") || is(@"one-of-two") || is(@"second-short") || is(@"read-second") || is(@"mixed-order"), four = [name hasPrefix:@"samples"];
    id<MTLTexture> into = noise(layered ? 2 : 1, 1), other = two ? noise(1, 77) : nil;
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    d.colorAttachments[0].texture = into;
    d.colorAttachments[0].loadAction = MTLLoadActionLoad;
    if (is(@"level")) { // the second of a picture twice as large
        MTLTextureDescriptor *m = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:2 * W height:2 * H mipmapped:YES];
        m.usage = MTLTextureUsageRenderTarget | MTLTextureUsagePixelFormatView;
        m.storageMode = MTLStorageModeShared;
        id<MTLTexture> levels = [gDevice newTextureWithDescriptor:m];
        NSMutableData *bytes = [NSMutableData dataWithLength:W * H * 4];
        [into getBytes:bytes.mutableBytes bytesPerRow:W * 4 fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0];
        [levels replaceRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:1 withBytes:bytes.bytes bytesPerRow:W * 4];
        into = [levels newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm textureType:MTLTextureType2D levels:NSMakeRange(1, 1) slices:NSMakeRange(0, 1)];
        d.colorAttachments[0].texture = levels;
        d.colorAttachments[0].level = 1;
    }
    if (is(@"counted")) {
        d.visibilityResultBuffer = [gDevice newBufferWithLength:256 options:0];
    }
    if (four) { // (the software GPU draws no samples: for the job files alone)
        MTLTextureDescriptor *m = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:W height:H mipmapped:NO];
        m.textureType = MTLTextureType2DMultisample;
        m.sampleCount = 4;
        m.usage = MTLTextureUsageRenderTarget;
        m.storageMode = MTLStorageModePrivate;
        d.colorAttachments[0].texture = [gDevice newTextureWithDescriptor:m];
        d.colorAttachments[0].storeAction = MTLStoreActionStore;
        how.samples = 4;
        how.coverage = is(@"samples-coverage") != nil;
    }
    if (two) {
        d.colorAttachments[1].texture = other;
        d.colorAttachments[1].loadAction = MTLLoadActionLoad;
        how.second = YES;
        fragment = @"f_two";
    }
    if (layered) {
        d.renderTargetArrayLength = 2;
    }
    if ([name hasPrefix:@"data"]) { // room for what functions keep in the tile: two of the GPU's render targets that are no attachments, in memory only between two jobs of a pass
        d.imageblockSampleLength = 20;
    }
    if (gTurned) {
        d.colorAttachments[0].yInvert = YES;
        if (two) {
            d.colorAttachments[1].yInvert = YES;
        }
    }
    const BOOL deep = is(@"deep") || is(@"less") || is(@"depth-always"), stencils = is(@"stencil") != nil;
    if (deep) {
        d.depthAttachment.texture = texture(MTLPixelFormatDepth32Float, W, H, 1);
        d.depthAttachment.loadAction = MTLLoadActionClear;
        d.depthAttachment.clearDepth = is(@"less") ? 0.0 : 0.5;
        how.depth = MTLPixelFormatDepth32Float;
    }
    if (stencils) {
        d.stencilAttachment.texture = texture(MTLPixelFormatStencil8, W, H, 1);
        d.stencilAttachment.loadAction = MTLLoadActionClear;
        d.stencilAttachment.clearStencil = 0;
        how.stencil = MTLPixelFormatStencil8;
    }
    if (is(@"smaller")) {
        d.renderTargetWidth = W - 40;
        d.renderTargetHeight = H - 30;
    }
    how.blends = is(@"blends") != nil;
    how.listed = is(@"listed") != nil;
    how.unwritten = is(@"masked") ? MTLColorWriteMaskGreen : MTLColorWriteMaskNone;
    how.coverage |= is(@"coverage") != nil;
    fragment = is(@"drops") ? @"f_drops" : is(@"masks") ? @"f_masks" : is(@"deep") ? @"f_deep" : is(@"reads") ? @"f_reads" : is(@"writes") ? @"f_writes" : is(@"one-of-two") || is(@"read-second") ? @"f_colour" : is(@"mixed-order") ? @"f_other" : fragment;
    vertex = is(@"attributes") ? @"v_given" : is(@"matrix") ? @"v_matrix" : is(@"triangle") || is(@"beyond-triangle") ? @"v_whole" : is(@"instances") ? @"v_instances" : vertex;

    // What the vertices are: the whole picture, or what the case makes of it
    Corner p[256];
    BOOL strip = is(@"strip") || is(@"indexed") || is(@"restarts") || is(@"short-index");
    NSUInteger count = rectangle(p, 0, 0, W, H, strip);
    if (is(@"short-right") || is(@"level")) { rectangle(p, 0, 0, W - 1, H, NO); }
    if (is(@"short-bottom")) { rectangle(p, 0, 0, W, H - 1, NO); }
    if (is(@"short-left")) { rectangle(p, 1, 0, W, H, NO); }
    if (is(@"between")) { rectangle(p, 0, 0, W - 0.5f, H, NO); }
    if (is(@"tiny")) { rectangle(p, 64, 64, 129, 129, NO); }
    if (is(@"far")) { rectangle(p, 0, 0, W, H, NO); p[2].x = p[3].x = p[4].x = 40000; }
    if (is(@"beyond")) { rectangle(p, -40.3f, -20.7f, W + 33.1f, H + 11.9f, NO); }
    if (is(@"seam")) { p[5] = (Corner){3, 0}; } // the second triangle is without its corner: a sliver along the diagonal
    if (is(@"instances")) { rectangle(p, 0, 0, W / 2, H, NO); }
    if (is(@"halves") || is(@"gap") || is(@"sliver")) {
        const float middle = 150, gap = is(@"gap") ? 1 : is(@"sliver") ? 0.75f : 0;
        rectangle(p, 0, 0, middle, H, NO);
        count += rectangle(p + 6, middle + gap, 0, W, H, NO);
    }
    if (is(@"quarters")) {
        rectangle(p, 0, 0, 100, 90, NO); rectangle(p + 6, 100, 0, W, 70, NO); rectangle(p + 12, 100, 70, W, H, NO); rectangle(p + 18, 0, 90, 100, H, NO);
        count = 24;
    }
    if (is(@"short-corner")) { // all but the last pixel
        rectangle(p, 0, 0, W, H - 1, NO); rectangle(p + 6, 0, H - 1, W - 1, H, NO);
        count = 12;
    }
    if (is(@"samples-between")) { rectangle(p, 0, 0, W - 0.25f, H, NO); }

    id<MTLRenderPipelineState> state = pipeline(vertex, fragment, how);
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    id<MTLBuffer> vertices = [gDevice newBufferWithBytes:p length:sizeof(p) options:0];
    Corner full[6], small[6];
    rectangle(full, 0, 0, W, H, NO);
    rectangle(small, 0, 0, W - 1, H, NO);
    if ([name hasPrefix:@"written-"]) { // another job makes the vertices, just before
        id<MTLComputeCommandEncoder> c = [buffer computeCommandEncoder];
        [c setComputePipelineState:[gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:@"k_fills"] error:NULL]];
        [c setBuffer:vertices offset:0 atIndex:0];
        [c setBytes:is(@"written-to-whole") ? full : small length:sizeof(full) atIndex:1];
        [c dispatchThreads:MTLSizeMake(6, 1, 1) threadsPerThreadgroup:MTLSizeMake(6, 1, 1)];
        [c endEncoding];
        memcpy(vertices.contents, is(@"written-to-whole") ? small : full, sizeof(full));
    } else if ([name hasPrefix:@"changed-"]) {
        memcpy(vertices.contents, is(@"changed-to-whole") ? small : full, sizeof(full));
    }
    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:d];
    const struct How blended = {.blends = YES, .second = how.second, .samples = how.samples};
    if (is(@"above-blends") || is(@"behind-one") || is(@"read-before") || is(@"mixed-order")) { // something is drawn first
        Corner first[6];
        rectangle(first, 20, 20, 200, 150, NO);
        [e setRenderPipelineState:pipeline(@"v_plain", is(@"read-before") ? @"f_reads" : is(@"mixed-order") ? @"f_copies" : @"f_colour", is(@"above-blends") ? blended : (struct How){.second = how.second})];
        given(e, first, 6, 0.2f, 0.1f, 0.4f, 0.5f);
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    }
    [e setRenderPipelineState:state];
    given(e, p, count, 1, 0.5f, 0.25f, how.coverage || how.blends ? 0.4f : 1);
    if ([name hasPrefix:@"written-"] || [name hasPrefix:@"changed-"]) {
        [e setVertexBuffer:vertices offset:0 atIndex:0];
    }
    if (is(@"scaled")) {
        const float port[4] = {W, H, 0.25f, 7};
        [e setVertexBytes:port length:sizeof(port) atIndex:1];
    }
    if (is(@"behind")) { // one of its corners is behind the eye, and the depth of all beyond what is seen
        const float port[4] = {W, H, 1.5f, 1};
        [e setVertexBytes:port length:sizeof(port) atIndex:1];
    }
    if (is(@"matrix")) { // as Core Animation has it: a matrix that turns pixels into places
        const float m[16] = {2.0f / W, 0, 0, 0, 0, -2.0f / H, 0, 0, 0, 0, 1, 0, -1, 1, 0, 1};
        [e setVertexBytes:m length:sizeof(m) atIndex:1];
    }
    if (is(@"scissor")) { [e setScissorRect:(MTLScissorRect){0, 0, W - 1, H}]; }
    if (is(@"scissor-same")) { [e setScissorRect:(MTLScissorRect){0, 0, W, H}]; }
    if (is(@"viewport")) { [e setViewport:(MTLViewport){0, 0, W, H - 1, 0, 1}]; }
    if (is(@"viewport-moved")) { [e setViewport:(MTLViewport){0.75, 0, W, H, 0, 1}]; }
    if (is(@"culled")) { [e setCullMode:MTLCullModeFront]; [e setFrontFacingWinding:MTLWindingCounterClockwise]; }
    if (is(@"lines")) { [e setTriangleFillMode:MTLTriangleFillModeLines]; }
    if (is(@"biased")) { [e setDepthBias:1 slopeScale:0 clamp:0]; }
    if (is(@"sloped")) { [e setDepthBias:0 slopeScale:1 clamp:0]; }
    if (deep || stencils) {
        MTLDepthStencilDescriptor *t = [MTLDepthStencilDescriptor new];
        t.depthCompareFunction = is(@"depth-always") || stencils ? MTLCompareFunctionAlways : MTLCompareFunctionLess;
        t.depthWriteEnabled = deep;
        if (stencils) {
            MTLStencilDescriptor *s = [MTLStencilDescriptor new];
            s.stencilCompareFunction = MTLCompareFunctionNotEqual;
            t.frontFaceStencil = t.backFaceStencil = s;
        }
        [e setDepthStencilState:[gDevice newDepthStencilStateWithDescriptor:t]];
    }
    if (is(@"counted")) {
        [e setVisibilityResultMode:MTLVisibilityResultModeCounting offset:8];
    }
    if (is(@"writes")) {
        [e setFragmentBuffer:[gDevice newBufferWithLength:256 options:0] offset:0 atIndex:0];
    }
    if (is(@"writes-vertices")) { // the buffer that its own vertices are in
        [e setRenderPipelineState:pipeline(@"v_plain", @"f_writes", how)];
        [e setVertexBuffer:vertices offset:0 atIndex:0];
        [e setFragmentBuffer:vertices offset:1024 atIndex:0];
    }
    const uint16_t four16[] = {0, 1, 2, 3}, again[] = {0, 1, 2, 0xffff, 1, 2, 3};
    if (is(@"indexed")) {
        [e drawIndexedPrimitives:MTLPrimitiveTypeTriangleStrip indexCount:4 indexType:MTLIndexTypeUInt16 indexBuffer:[gDevice newBufferWithBytes:four16 length:8 options:0] indexBufferOffset:0];
    } else if (is(@"restarts")) { // (which covers, and is not looked at)
        [e drawIndexedPrimitives:MTLPrimitiveTypeTriangleStrip indexCount:7 indexType:MTLIndexTypeUInt16 indexBuffer:[gDevice newBufferWithBytes:again length:14 options:0] indexBufferOffset:0];
    } else if (is(@"short-index")) { // one triangle of the two
        [e drawIndexedPrimitives:MTLPrimitiveTypeTriangleStrip indexCount:3 indexType:MTLIndexTypeUInt16 indexBuffer:[gDevice newBufferWithBytes:four16 length:8 options:0] indexBufferOffset:0];
    } else if (is(@"many")) { // more than anybody notes, of which each has a picture's place of its own
        rectangle(p, 0, 0, 200, 140, NO);
        given(e, p, 6, 1, 0.5f, 0.25f, 1);
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        for (int i = 0; i < 80; i++) {
            const float x = (float)(i % 10 * 33), y = (float)(i / 10 * 25);
            rectangle(p, x + 3, y + 3, x + 9, y + 9, NO);
            given(e, p, 6, 0, (float)i / 80, 1, 1);
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        }
    } else if (is(@"listed")) { // a list of commands, which others may still change
        MTLIndirectCommandBufferDescriptor *l = [MTLIndirectCommandBufferDescriptor new];
        l.commandTypes = MTLIndirectCommandTypeDraw;
        l.inheritBuffers = l.inheritPipelineState = YES;
        id<MTLIndirectCommandBuffer> list = [gDevice newIndirectCommandBufferWithDescriptor:l maxCommandCount:1 options:0];
        [[list indirectRenderCommandAtIndex:0] drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:1 baseInstance:0];
        [e setVertexBuffer:vertices offset:0 atIndex:0];
        const float port[4] = {W, H, 0, 1}, colour[4] = {1, 0.5f, 0.25f, 1};
        [e setVertexBuffer:[gDevice newBufferWithBytes:port length:16 options:0] offset:0 atIndex:1];
        [e setVertexBuffer:[gDevice newBufferWithBytes:colour length:16 options:0] offset:0 atIndex:2];
        [e executeCommandsInBuffer:list withRange:NSMakeRange(0, 1)];
    } else if (is(@"instances")) {
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:2];
    } else if (is(@"indirect")) {
        const MTLDrawPrimitivesIndirectArguments a = {6, 1, 0, 0};
        [e drawPrimitives:MTLPrimitiveTypeTriangle indirectBuffer:[gDevice newBufferWithBytes:&a length:sizeof(a) options:0] indirectBufferOffset:0];
    } else if (is(@"points")) {
        [e drawPrimitives:MTLPrimitiveTypeLine vertexStart:0 vertexCount:6];
    } else if (is(@"triangle")) {
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    } else if (is(@"second-short")) { // both, and the first alone for the last column
        rectangle(p, 0, 0, W - 1, H, NO);
        given(e, p, 6, 1, 0.5f, 0.25f, 1);
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        rectangle(p, W - 1, 0, W, H, NO);
        given(e, p, 6, 1, 0.5f, 0.25f, 1);
        [e setRenderPipelineState:pipeline(@"v_plain", @"f_colour", how)];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    } else if (is(@"read-second")) { // the first is covered, by what the second held
        [e setRenderPipelineState:pipeline(@"v_plain", @"f_second", how)];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    } else if (!is(@"nothing") && !is(@"cut-twice")) {
        [e drawPrimitives:strip ? MTLPrimitiveTypeTriangleStrip : MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:count];
    }
    if (is(@"below-blends") || is(@"read-after") || is(@"tiny")) { // and something over it
        Corner over[6];
        rectangle(over, 30, 40, 250, 171, NO);
        [e setRenderPipelineState:is(@"below-blends") ? pipeline(@"v_plain", @"f_colour", blended) : pipeline(@"v_plain", @"f_reads", (struct How){0})];
        given(e, over, 6, 0.2f, 0.1f, 0.4f, 0.5f);
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    }
    if (is(@"read-after")) { // a rectangle that covers, after one that read what was there
        Corner over[6];
        rectangle(over, 0, 0, W, 130, NO);
        [e setRenderPipelineState:state];
        given(e, over, 6, 0, 1, 0, 1);
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    }
    if (is(@"cut") || is(@"data-cut")) { // the pass goes on in another job, which samples what this one drew
        [e textureBarrier];
        Corner over[6];
        rectangle(over, 30, 40, 250, 171, NO);
        [e setRenderPipelineState:pipeline(@"v_plain", @"f_samples", (struct How){0})];
        [e setFragmentTexture:into atIndex:0];
        given(e, over, 6, 1, 0.1f, 0.4f, gTurned ? 0.5f : 1);
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    }
    if (is(@"cut-twice")) { // drawn, sampled, drawn in another place, sampled there
        id<MTLRenderPipelineState> samples = pipeline(@"v_plain", @"f_samples", (struct How){0});
        for (int i = 0; i < 4; i++) {
            const float at[4][4] = {{10, 5, 60, 25}, {10, 90, 60, 110}, {0, 128, 70, 197}, {100, 0, W, H}};
            rectangle(p, at[i][0], at[i][1], at[i][2], at[i][3], NO);
            if (i % 2 != 0) {
                [e textureBarrier];
            }
            [e setRenderPipelineState:i % 2 == 0 ? state : samples];
            [e setFragmentTexture:into atIndex:0];
            given(e, p, 6, i == 0, 0.5f, 0.25f, gTurned && i % 2 != 0 ? 0.5f : 1);
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        }
    }
    [e endEncoding];
    if ([name hasPrefix:@"changed-"]) { // by this program, after the draw is encoded
        memcpy(vertices.contents, is(@"changed-to-whole") ? full : small, sizeof(full));
    }
    runs(buffer);
    if (buffer.error != nil && getenv("V3DLISTS") == NULL) {
        printf("%s: %s\n", name.UTF8String, buffer.error.localizedDescription.UTF8String);
    }
    return other != nil ? @[into, other] : @[into];
}

static uint32_t gSeed;
static uint32_t any(uint32_t below)
{
    gSeed = gSeed * 1103515245 + 12345;
    return (gSeed >> 16 & 0x7fff) % below;
}

static id<MTLTexture> drawnAtRandom(uint32_t seed)
{
    gSeed = seed * 7919 + 1;
    id<MTLTexture> into = noise(1, seed);
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    d.colorAttachments[0].texture = into;
    d.colorAttachments[0].loadAction = MTLLoadActionLoad;
    static id<MTLRenderPipelineState> opaque[2], blended;
    opaque[0] = opaque[0] ?: pipeline(@"v_plain", @"f_places", (struct How){0});
    opaque[1] = opaque[1] ?: pipeline(@"v_given", @"f_colour", (struct How){0});
    blended = blended ?: pipeline(@"v_plain", @"f_colour", (struct How){.blends = YES});
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:d];
    const uint32_t draws = 1 + any(6), fine = any(3); // on whole pixels, on 64ths, on anything
    for (uint32_t k = 0; k < draws; k++) {
        float at[4];
        for (int i = 0; i < 4; i++) {
            at[i] = (float)any(i % 2 == 0 ? W + 40 : H + 40) - 20 + (fine == 1 ? (float)any(64) / 64 : fine == 2 ? (float)any(1000) / 1000 : 0);
        }
        if (any(3) != 0) { // most of them within the picture, and large
            at[0] = MIN(MAX(at[0] / 4, 0), W); at[1] = MIN(MAX(at[1] / 4, 0), H);
            at[2] = MIN(MAX(W - at[2] / 5, 0), W); at[3] = MIN(MAX(H - at[3] / 5, 0), H);
        }
        Corner p[6];
        const BOOL strip = any(2);
        const NSUInteger count = rectangle(p, MIN(at[0], at[2]), MIN(at[1], at[3]), MAX(at[0], at[2]), MAX(at[1], at[3]), strip);
        const uint32_t kind = any(4);
        [e setRenderPipelineState:kind < 3 ? opaque[kind % 2] : blended];
        [e setScissorRect:any(4) == 0 ? (MTLScissorRect){any(60), any(60), W - 60 - any(60), H - 60 - any(60)} : (MTLScissorRect){0, 0, W, H}];
        given(e, p, count, (float)any(256) / 255, (float)any(256) / 255, 0.5f, kind < 3 ? 1 : 0.5f);
        [e drawPrimitives:strip ? MTLPrimitiveTypeTriangleStrip : MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:count];
    }
    [e endEncoding];
    runs(buffer);
    return into;
}

/// How many job files there are by now (V3DLISTS), which have numbers
static NSUInteger jobs(void)
{
    const char *folder = getenv("V3DLISTS");
    return folder == NULL ? 0 : [[NSFileManager.defaultManager contentsOfDirectoryAtPath:@(folder) error:NULL] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"self MATCHES 'job-[0-9]+[.]txt'"]].count;
}

int main(int argc, const char *argv[])
{
    setlinebuf(stdout); // it goes into one file with what the plug-in says: a line of a case that is torn there would be a case that nobody asks about
    @autoreleasepool {
        if (argc > 1 && strcmp(argv[1], "--list") == 0) {
            for (size_t i = 0; i < sizeof(kCases) / sizeof(kCases[0]); i++) {
                printf("%s\n", kCases[i]);
            }
            return 0;
        }
        if (argc < 2) {
            fprintf(stderr, "loads --list | <folder> [<case>|random<n>...]\n");
            return 2;
        }
        gDevice = pretendDevice();
        gQueue = [gDevice newCommandQueue];
        NSError *error = nil;
        gLibrary = [gDevice newLibraryWithSource:kSource options:nil error:&error];
        if (gLibrary == nil) {
            printf("loads: FAILED: %s\n", error.localizedDescription.UTF8String);
            return 1;
        }
        NSString *folder = @(argv[1]);
        [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
        NSMutableArray<NSString *> *cases = [NSMutableArray array];
        for (int i = 2; i < argc; i++) {
            [cases addObject:@(argv[i])];
        }
        for (size_t i = 0; argc == 2 && i < sizeof(kCases) / sizeof(kCases[0]); i++) {
            [cases addObject:[@(kCases[i]) componentsSeparatedByString:@" "][0]];
        }
        for (NSString *name in cases) @autoreleasepool {
            const NSUInteger first = jobs();
            gTurned = [name hasPrefix:@"turned-"] && getenv("V3DREAL") == NULL; // (a private setting: this Mac's GPU draws the case that is not turned)
            store(folder, name, [name hasPrefix:@"random"] ? @[drawnAtRandom((uint32_t)[name substringFromIndex:6].intValue)] : drawn(name));
            printf("case %s %lu %lu %s\n", name.UTF8String, first, jobs(), gKnows ? "knows" : "-");
        }
    }
    return 0;
}
