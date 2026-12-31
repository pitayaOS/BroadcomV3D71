// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  once.m
//
//  Command buffers with several passes into one picture and others between them that read some of it: whether they are drawn at once (BroadcomV3D71Together.h) or one after the other, every
//  picture has to be the same bit for bit. tools/once.sh compares.
//
//  once <functions, tools/once.metal> <what comes out> random <seed> <how many>    a line for each command buffer: a number for each texture that somebody could read then, and what it was
//  once <functions> <what comes out> cases [<name>...]                             likewise, of buffers made for one trap each
//  Beside it, on the error output: how many passes were drawn together, and what was drawn early for that.
//
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>

enum { kWidth = 500, kHeight = 340, kMostSmall = 7 };
struct Corner { float at[2], from[2]; };
struct Said { float colour[4], by[4]; };

static uint64_t gChance;
static uint32_t oneOf(uint32_t count)
{
    gChance = gChance * 6364136223846793005u + 1442695040888963407u;
    return (uint32_t)(gChance >> 33) % count;
}
static BOOL in(uint32_t many) { return oneOf(many) == 0; }
static float some(void) { return (float)oneOf(1024) / 1023; }

static id<MTLDevice> gDevice;
static id<MTLLibrary> gLibrary;
static NSMutableString *gWhat;
static void says(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void says(NSString *format, ...)
{
    va_list list;
    va_start(list, format);
    [gWhat appendString:[[NSString alloc] initWithFormat:format arguments:list]];
    va_end(list);
}

/// ONCELEAVE=<n>:<draw>,<draw>...: these draws of the large pictures are not made in the n-th command buffer, to find what a difference takes
static int gBuffer, gDraw;
static BOOL left(void)
{
    const char *said = getenv("ONCELEAVE");
    const int own = gDraw++;
    if (said == NULL || atoi(said) != gBuffer || (said = strchr(said, ':')) == NULL) {
        return NO;
    }
    for (; said != NULL; said = strchr(said + 1, ',')) {
        if (atoi(said + 1) == own) {
            return YES;
        }
    }
    return NO;
}

#pragma mark What there is

/// The pictures: several that are drawn into, and small ones for what is read of them
@interface World : NSObject {
@public
    id<MTLCommandQueue> queue, other;
    IOSurfaceRef surface;
    id<MTLHeap> heap;
    id<MTLTexture> screen, twin, view; // over one surface; the view has sRGB's curve
    id<MTLTexture> own, over;          // over one place of a heap
    id<MTLTexture> half, ten, curved, plain;
    id<MTLTexture> small[kMostSmall]; // 1 and 2 over one place of a heap; 4 has two levels
    id<MTLTexture> pattern, levels;
    id<MTLTexture> memoryless[2];
    id<MTLTexture> depth;
    id<MTLBuffer> corners, count, taken, visible, ofSurface;
    NSUInteger cornersUsed;
    NSMutableDictionary<NSString *, id<MTLRenderPipelineState>> *pipelines;
    NSMutableDictionary<NSString *, id<MTLComputePipelineState>> *kernels;
    id<MTLSamplerState> samplers[3]; // linear, nearest, and one that repeats
}
@end
@implementation World

static NSUInteger bytesOf(MTLPixelFormat format) { return format == MTLPixelFormatRGBA16Float ? 8 : 4; }

- (id<MTLTexture>)texture:(MTLPixelFormat)format width:(NSUInteger)width height:(NSUInteger)height levels:(NSUInteger)many at:(NSUInteger)place
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:width height:height mipmapped:NO];
    d.mipmapLevelCount = many;
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView | (format == MTLPixelFormatBGRA8Unorm_sRGB ? 0 : MTLTextureUsageShaderWrite);
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> t = place == NSNotFound ? [gDevice newTextureWithDescriptor:d] : [heap newTextureWithDescriptor:d offset:place];
    if (t == nil) {
        fprintf(stderr, "once: FAILED: no texture of %lu x %lu\n", (unsigned long)width, (unsigned long)height);
        exit(2);
    }
    return t;
}

- (instancetype)init
{
    self = [super init];
    queue = [gDevice newCommandQueue];
    other = [gDevice newCommandQueue];
    surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @(kWidth), (id)kIOSurfaceHeight: @(kHeight), (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfaceBytesPerRow: @((kWidth * 4 + 63) / 64 * 64),
                                                          (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA')});
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:kWidth height:kHeight mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
    screen = [gDevice newTextureWithDescriptor:d iosurface:surface plane:0];
    twin = [gDevice newTextureWithDescriptor:d iosurface:surface plane:0];
    view = [screen newTextureViewWithPixelFormat:MTLPixelFormatBGRA8Unorm_sRGB];
    ofSurface = [gDevice newBufferWithBytesNoCopy:IOSurfaceGetBaseAddress(surface) length:IOSurfaceGetAllocSize(surface) / 16384 * 16384 options:MTLResourceStorageModeShared deallocator:nil];
    MTLHeapDescriptor *h = [MTLHeapDescriptor new];
    h.type = MTLHeapTypePlacement;
    h.storageMode = MTLStorageModeShared;
    h.size = 4 << 20;
    heap = [gDevice newHeapWithDescriptor:h];
    own = [self texture:MTLPixelFormatBGRA8Unorm width:kWidth height:kHeight levels:1 at:0];
    over = [self texture:MTLPixelFormatBGRA8Unorm width:kWidth height:kHeight levels:1 at:0];
    half = [self texture:MTLPixelFormatRGBA16Float width:kWidth height:kHeight levels:1 at:NSNotFound];
    ten = [self texture:MTLPixelFormatRGB10A2Unorm width:kWidth height:kHeight levels:1 at:NSNotFound];
    curved = [self texture:MTLPixelFormatBGRA8Unorm_sRGB width:kWidth height:kHeight levels:1 at:NSNotFound];
    plain = [self texture:MTLPixelFormatRGBA8Unorm width:kWidth height:kHeight levels:1 at:NSNotFound];
    small[0] = [self texture:MTLPixelFormatBGRA8Unorm width:84 height:84 levels:1 at:NSNotFound];
    small[1] = [self texture:MTLPixelFormatBGRA8Unorm width:84 height:84 levels:1 at:2 << 20];
    small[2] = [self texture:MTLPixelFormatBGRA8Unorm width:84 height:84 levels:1 at:2 << 20];
    small[3] = [self texture:MTLPixelFormatBGRA8Unorm width:54 height:54 levels:1 at:NSNotFound];
    small[4] = [self texture:MTLPixelFormatBGRA8Unorm width:64 height:64 levels:2 at:NSNotFound];
    small[5] = [self texture:MTLPixelFormatRGBA16Float width:120 height:90 levels:1 at:NSNotFound];
    small[6] = [self texture:MTLPixelFormatBGRA8Unorm width:400 height:360 levels:1 at:NSNotFound]; // no longer small: more than is set aside
    pattern = [self texture:MTLPixelFormatBGRA8Unorm width:64 height:64 levels:1 at:NSNotFound];
    levels = [self texture:MTLPixelFormatBGRA8Unorm width:64 height:64 levels:3 at:NSNotFound];
    d.usage = MTLTextureUsageRenderTarget;
    d.storageMode = MTLStorageModeMemoryless;
    memoryless[0] = [gDevice newTextureWithDescriptor:d];
    d.pixelFormat = MTLPixelFormatRGBA16Float;
    memoryless[1] = [gDevice newTextureWithDescriptor:d];
    d.pixelFormat = MTLPixelFormatDepth32Float;
    depth = [gDevice newTextureWithDescriptor:d];
    corners = [gDevice newBufferWithLength:4 << 20 options:MTLResourceStorageModeShared];
    count = [gDevice newBufferWithLength:256 options:MTLResourceStorageModeShared];
    visible = [gDevice newBufferWithLength:256 options:MTLResourceStorageModeShared];
    taken = [gDevice newBufferWithLength:kWidth * kHeight * 8 options:MTLResourceStorageModeShared];
    pipelines = [NSMutableDictionary dictionary];
    kernels = [NSMutableDictionary dictionary];
    for (int k = 0; k < 3; k++) {
        MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
        s.minFilter = s.magFilter = k == 1 ? MTLSamplerMinMagFilterNearest : MTLSamplerMinMagFilterLinear;
        s.mipFilter = MTLSamplerMipFilterNearest;
        s.sAddressMode = s.tAddressMode = k == 2 ? MTLSamplerAddressModeRepeat : MTLSamplerAddressModeClampToEdge;
        samplers[k] = [gDevice newSamplerStateWithDescriptor:s];
    }
    [self fill];
    return self;
}

/// The processor writes something into a texture
- (void)write:(id<MTLTexture>)t region:(MTLRegion)r
{
    const NSUInteger bytes = bytesOf(t.pixelFormat);
    NSMutableData *data = [NSMutableData dataWithLength:r.size.width * r.size.height * bytes];
    uint8_t *to = data.mutableBytes;
    const uint32_t a = oneOf(200), b = 1 + oneOf(7);
    for (NSUInteger y = 0; y < r.size.height; y++) {
        for (NSUInteger x = 0; x < r.size.width; x++) {
            uint8_t *p = to + (y * r.size.width + x) * bytes;
            for (NSUInteger k = 0; k < bytes; k++) {
                p[k] = (uint8_t)(bytes == 8 ? (k % 2 == 0 ? x * b + y : 0x30 + (x / 16 + y / 16 + k) % 11) : a + x * b * (k + 1) + y * (k + 2));
            }
        }
    }
    [t replaceRegion:r mipmapLevel:0 withBytes:data.bytes bytesPerRow:r.size.width * bytes];
}

- (NSArray<id<MTLTexture>> *)all
{
    return @[screen, own, half, ten, curved, plain, small[0], small[1], small[3], small[4], small[5], small[6]];
}

- (void)fill
{
    for (id<MTLTexture> t in [[self all] arrayByAddingObjectsFromArray:@[pattern, levels]]) {
        // (In two halves: a whole picture may stay where the GPU samples it until somebody asks for it by the same texture, and here another one is over the same memory. For the same reason no kernel
        // writes such a one)
        [self write:t region:MTLRegionMake2D(0, 0, t.width, t.height / 2)];
        [self write:t region:MTLRegionMake2D(0, t.height / 2, t.width, t.height - t.height / 2)];
        for (NSUInteger level = 1; level < t.mipmapLevelCount; level++) {
            const NSUInteger w = t.width >> level;
            NSMutableData *data = [NSMutableData dataWithLength:w * w * 4];
            memset(data.mutableBytes, (int)(60 * level), data.length);
            [t replaceRegion:MTLRegionMake2D(0, 0, w, w) mipmapLevel:level withBytes:data.bytes bytesPerRow:w * 4];
        }
    }
}

/// One number of all that the processor can read
- (uint64_t)numberOf:(id<MTLTexture>)t
{
    uint64_t sum = 1469598103934665603u;
    NSMutableData *data = [NSMutableData dataWithLength:t.width * t.height * 8];
    for (NSUInteger level = 0; level < t.mipmapLevelCount; level++) {
        const NSUInteger w = t.width >> level, h = t.height >> level, bytes = bytesOf(t.pixelFormat);
        [t getBytes:data.mutableBytes bytesPerRow:w * bytes fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:level];
        const uint64_t *words = data.bytes;
        for (NSUInteger i = 0; i < w * h * bytes / 8; i++) {
            sum = (sum ^ words[i]) * 1099511628211u;
            sum ^= sum >> 29;
        }
    }
    return sum;
}

- (id<MTLRenderPipelineState>)pipeline:(NSString *)vertex with:(NSString *)fragment into:(MTLPixelFormat)first second:(MTLPixelFormat)second depth:(BOOL)hasDepth how:(uint32_t)how
{
    NSString *key = [NSString stringWithFormat:@"%@ %@ %lu %lu %d %u", vertex, fragment, (unsigned long)first, (unsigned long)second, hasDepth, how];
    if (pipelines[key] == nil) {
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [gLibrary newFunctionWithName:vertex];
        d.fragmentFunction = [gLibrary newFunctionWithName:fragment];
        MTLRenderPipelineColorAttachmentDescriptor *c = d.colorAttachments[0];
        c.pixelFormat = first;
        d.colorAttachments[1].pixelFormat = second;
        d.depthAttachmentPixelFormat = hasDepth ? MTLPixelFormatDepth32Float : MTLPixelFormatInvalid;
        // 0: as it is; 1: over what is there; 2: with the encoder's colour; 3: some of the channels alone
        c.blendingEnabled = how == 1 || how == 2;
        c.sourceRGBBlendFactor = how == 2 ? MTLBlendFactorBlendColor : MTLBlendFactorOne;
        c.destinationRGBBlendFactor = c.destinationAlphaBlendFactor = how == 2 ? MTLBlendFactorOneMinusBlendAlpha : MTLBlendFactorOneMinusSourceAlpha;
        c.writeMask = how == 3 ? MTLColorWriteMaskGreen | MTLColorWriteMaskAlpha : MTLColorWriteMaskAll;
        NSError *error = nil;
        pipelines[key] = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
        if (pipelines[key] == nil) {
            fprintf(stderr, "once: FAILED: %s: %s\n", key.UTF8String, error.description.UTF8String);
            exit(2);
        }
    }
    return pipelines[key];
}

- (id<MTLComputePipelineState>)kernel:(NSString *)name
{
    if (kernels[name] == nil) {
        kernels[name] = [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:name] error:NULL];
    }
    return kernels[name];
}

#pragma mark Draws

struct Part { float x, y, w, h; }; // of the picture, from 0 to 1

static void two(struct Corner *q, struct Part at, struct Part from)
{
    const float l = at.x * 2 - 1, r = (at.x + at.w) * 2 - 1, t = 1 - at.y * 2, b = 1 - (at.y + at.h) * 2;
    const struct Corner a = {{l, t}, {from.x, from.y}}, c = {{r, t}, {from.x + from.w, from.y}}, d = {{l, b}, {from.x, from.y + from.h}}, e = {{r, b}, {from.x + from.w, from.y + from.h}};
    q[0] = a, q[1] = c, q[2] = d, q[3] = c, q[4] = e, q[5] = d;
}

/// Their corners, by a call or in a buffer
- (void)on:(id<MTLRenderCommandEncoder>)e corners:(const struct Corner *)c count:(NSUInteger)n byCall:(BOOL)byCall
{
    if (byCall) {
        [e setVertexBytes:c length:n * sizeof(*c) atIndex:0];
        return;
    }
    if (cornersUsed + 4096 > corners.length) {
        cornersUsed = 0;
    }
    memcpy((uint8_t *)corners.contents + cornersUsed, c, n * sizeof(*c));
    [e setVertexBuffer:corners offset:cornersUsed atIndex:0];
    cornersUsed += 1024;
}

static struct Part anywhere(void)
{
    const float w = 0.05f + 0.9f * some() * some(), h = 0.05f + 0.9f * some() * some();
    return (struct Part){(1.1f - w) * some() - 0.05f, (1.1f - h) * some() - 0.05f, w, h};
}

/// Draws of all kinds into a pass. `reads`: textures that they may sample, whole
- (void)draw:(id<MTLRenderCommandEncoder>)e into:(id<MTLTexture>)t second:(id<MTLTexture>)second cleared:(BOOL)cleared depth:(BOOL)hasDepth reads:(NSArray<id<MTLTexture>> *)reads
{
    const struct Part whole = {0, 0, 1, 1};
    const uint32_t draws = 1 + oneOf(5);
    const MTLPixelFormat first = t.pixelFormat, format = second.pixelFormat;
    for (uint32_t n = 0; n < draws; n++) {
        const struct Part at = anywhere();
        struct Corner q[6];
        struct Said said = {{some(), some(), some(), 0.3f + 0.7f * some()}, {0.02f * some(), 0.01f * some(), 0.01f * some(), 0.03f * some()}};
        two(q, at, whole);
        [self on:e corners:q count:6 byCall:oneOf(2)];
        [e setVertexBytes:&said length:sizeof(said) atIndex:1];
        [e setFragmentBytes:&said length:sizeof(said) atIndex:0];
        [e setFragmentSamplerState:samplers[oneOf(2)] atIndex:0];
        if (in(4)) {
            const NSUInteger x = oneOf((uint32_t)t.width / 2), y = oneOf((uint32_t)t.height / 2);
            [e setScissorRect:(MTLScissorRect){x, y, 1 + oneOf((uint32_t)(t.width - x)), 1 + oneOf((uint32_t)(t.height - y))}];
        }
        if (in(6)) {
            [e setViewport:(MTLViewport){oneOf(20), oneOf(20), t.width - 40.0, t.height - 30.0, 0, 1}];
        }
        if (in(4)) {
            [e setBlendColorRed:some() green:some() blue:some() alpha:some()];
        }
        if (in(9)) {
            [e setCullMode:oneOf(2) ? MTLCullModeNone : MTLCullModeFront];
        }
        const uint32_t which = oneOf(second != nil ? 9 : 6), how = oneOf(4);
        NSString *vertex = @"corners", *fragment = nil;
        if (second != nil && which >= 6) { // what is laid in the second colour, and then what goes by it, at the same place
            if (which != 8 || !cleared) {
                [e setRenderPipelineState:[self pipeline:vertex with:which == 7 ? @"both" : @"lay" into:first second:format depth:hasDepth how:0]];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            }
            fragment = @"use";
        } else if (which == 5 && first != MTLPixelFormatRGB10A2Unorm && first != MTLPixelFormatBGRA8Unorm_sRGB) {
            fragment = @"over";
        } else if (which >= 4) {
            fragment = @"plain";
        } else if (which == 3) {
            fragment = @"second";
            vertex = @"others";
        } else {
            fragment = which == 0 ? @"paint" : which == 1 ? @"darker" : @"beside";
        }
        // (a second time beside it, but not of what goes by the second colour: nothing was laid there, and what it is then is nobody's)
        const BOOL again = in(6) && ![vertex isEqualToString:@"others"] && ![fragment isEqualToString:@"use"];
        id<MTLTexture> from = reads.count != 0 && !in(3) ? reads[oneOf((uint32_t)reads.count)] : pattern;
        [e setFragmentTexture:from atIndex:0];
        [e setRenderPipelineState:[self pipeline:vertex with:fragment into:first second:format depth:hasDepth how:how]];
        const BOOL strip = in(9) && ![fragment isEqualToString:@"use"]; // (of which other triangles are seen from behind)
        if (!left()) {
            [e drawPrimitives:strip ? MTLPrimitiveTypeTriangleStrip : MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:again ? 2 : 1];
        }
        says(@" %@%u", fragment, how);
    }
}

- (MTLRenderPassDescriptor *)passInto:(id<MTLTexture>)t load:(MTLLoadAction)load
{
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = t;
    p.colorAttachments[0].loadAction = load;
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    p.colorAttachments[0].clearColor = MTLClearColorMake(0.1, 0.4, 0.3, 1);
    return p;
}

/// A small picture of some of a large one: as Core Animation takes what is below a window's corners, or below glass. `kind` says how it looks there
enum { kExact, kFourCorners, kBeside, kOtherOrder, kRepeats, kWave, kVertices, kNearest, kNearEdge, kKinds };
static const char *const kNames[] = {"exact", "corners", "beside", "order", "repeats", "wave", "vertices", "nearest", "edge"};
- (void)take:(id<MTLTexture>)from into:(id<MTLTexture>)to level:(NSUInteger)level kind:(int)kind at:(struct Part)r on:(id<MTLCommandBuffer>)buffer
{
    MTLRenderPassDescriptor *p = [self passInto:to load:MTLLoadActionDontCare];
    p.colorAttachments[0].level = level;
    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:p];
    struct Corner q[24];
    NSUInteger n = 6;
    const struct Part all = {0, 0, 1, 1};
    struct Said said = {{1, 1, 1, 1}, {0.03f, 0, 0, 0.04f}};
    r = kind == kRepeats ? (struct Part){r.x + 1, r.y + 1, r.w, r.h} : kind == kNearEdge ? (struct Part){0.93f, 0.9f, 0.12f, 0.13f} : r;
    two(q, all, r);
    if (kind == kFourCorners) {
        for (int k = 0; k < 4; k++) {
            const float x = (float)(k % 2), y = (float)(k / 2);
            two(q + 6 * k, (struct Part){x / 2, y / 2, 0.5f, 0.5f}, (struct Part){r.x + x * (r.w - 0.05f), r.y + y * (r.h - 0.06f), 0.05f, 0.06f});
        }
        n = 24;
    }
    [self on:e corners:q count:n byCall:oneOf(2)];
    [e setVertexBytes:&said length:sizeof(said) atIndex:1];
    [e setFragmentBytes:&said length:sizeof(said) atIndex:0];
    [e setFragmentSamplerState:samplers[kind == kRepeats ? 2 : kind == kNearest] atIndex:0];
    [e setVertexTexture:kind == kVertices ? from : nil atIndex:0];
    [e setFragmentTexture:kind == kVertices ? nil : from atIndex:0];
    [e setRenderPipelineState:[self pipeline:kind == kVertices ? @"looking" : kind == kOtherOrder ? @"others" : @"corners"
                                        with:kind == kVertices ? @"vertexs" : kind == kOtherOrder ? @"second" : kind == kBeside ? @"beside" : kind == kWave ? @"wave" : @"take"
                                        into:to.pixelFormat second:MTLPixelFormatInvalid depth:NO how:0]];
    if (kind == kVertices) { // (what it does not reach is not anybody's)
        [e endEncoding];
        p.colorAttachments[0].loadAction = MTLLoadActionClear;
        id<MTLRenderCommandEncoder> again = [buffer renderCommandEncoderWithDescriptor:p];
        [self on:again corners:q count:n byCall:YES];
        [again setVertexBytes:&said length:sizeof(said) atIndex:1];
        [again setVertexTexture:from atIndex:0];
        [again setRenderPipelineState:[self pipeline:@"looking" with:@"vertexs" into:to.pixelFormat second:MTLPixelFormatInvalid depth:NO how:0]];
        [again drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:n];
        [again endEncoding];
        return;
    }
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:n];
    [e endEncoding];
}

#pragma mark Command buffers made at random

- (NSString *)nameOf:(id<MTLTexture>)t
{
    NSArray *all = @[screen, twin, view, own, over, half, ten, curved, plain, small[0], small[1], small[2], small[3], small[4], small[5], small[6]];
    NSArray *names = @[@"screen", @"twin", @"view", @"own", @"over", @"half", @"ten", @"curved", @"plain", @"s0", @"s1", @"s2", @"s3", @"s4", @"s5", @"s6"];
    const NSUInteger k = [all indexOfObjectIdenticalTo:t];
    return k == NSNotFound ? @"?" : names[k];
}

/// Other objects over the same memory as this one
- (id<MTLTexture>)otherFor:(id<MTLTexture>)t
{
    return t == screen ? (oneOf(2) ? twin : view) : t == twin ? screen : t == own ? over : t == over ? own : t;
}

- (id<MTLCommandBuffer>)random
{
    id<MTLCommandBuffer> buffer = [(in(5) ? other : queue) commandBuffer];
    NSArray<id<MTLTexture>> *const targets = @[screen, screen, screen, twin, own, own, over, half, plain, ten, curved];
    id<MTLTexture> into = targets[oneOf((uint32_t)targets.count)];
    const uint32_t steps = 3 + oneOf(12);
    NSMutableArray<id<MTLTexture>> *made = [NSMutableArray array]; // what the small ones are now, for draws into the large ones
    for (int k = 0; k < kMostSmall; k++) {
        if (k != 2) {
            [made addObject:small[k]];
        }
    }
    for (uint32_t n = 0; n < steps; n++) {
        const uint32_t what = oneOf(20);
        says(@" |");
        if (what < 9) { // into the picture
            id<MTLTexture> t = in(12) ? [self otherFor:into] : in(15) ? targets[oneOf((uint32_t)targets.count)] : into;
            t = t == view ? screen : t;
            const MTLLoadAction load = in(14) ? MTLLoadActionClear : MTLLoadActionLoad;
            MTLRenderPassDescriptor *p = [self passInto:t load:load];
            id<MTLTexture> second = in(2) ? memoryless[in(4)] : nil;
            const BOOL cleared = in(3), hasDepth = in(14), counts = in(16), parallel = in(12);
            says(@" %@%s%s%s%s%s%s:", [self nameOf:t], load == MTLLoadActionClear ? " cleared" : "", second != nil ? second == memoryless[1] ? " +16f" : " +1" : "", second != nil && cleared ? " cleared" : "", hasDepth ? " depth" : "",
                 counts ? " counts" : "", parallel ? " parallel" : "");
            if (second != nil) {
                p.colorAttachments[1].texture = second;
                p.colorAttachments[1].loadAction = cleared ? MTLLoadActionClear : MTLLoadActionDontCare;
                p.colorAttachments[1].clearColor = MTLClearColorMake(0.6, 0.2 * n, 0.3, 1);
                p.colorAttachments[1].storeAction = MTLStoreActionDontCare;
            }
            if (hasDepth) {
                p.depthAttachment.texture = depth;
                p.depthAttachment.loadAction = MTLLoadActionClear;
                p.depthAttachment.storeAction = MTLStoreActionDontCare;
            }
            p.visibilityResultBuffer = counts ? visible : nil;
            // (not what is over the same memory as the picture)
            NSMutableArray *reads = [made mutableCopy];
            [reads addObject:levels];
            if (in(8)) { // cleared by a pass of its own before, as Core Animation has it with the glass's picture: another may come between the two
                [[buffer renderCommandEncoderWithDescriptor:[self passInto:t load:MTLLoadActionClear]] endEncoding];
                says(@" (emptied before)");
                if (in(2)) {
                    [self take:in(4) ? t : pattern into:small[3] level:0 kind:kExact at:(struct Part){0.2f, 0.3f, 0.4f, 0.4f} on:buffer];
                }
            }
            if (parallel) {
                id<MTLParallelRenderCommandEncoder> both = [buffer parallelRenderCommandEncoderWithDescriptor:p];
                id<MTLRenderCommandEncoder> a = [both renderCommandEncoder], b = [both renderCommandEncoder];
                [self draw:a into:t second:second cleared:cleared depth:hasDepth reads:reads];
                [self draw:b into:t second:second cleared:cleared depth:hasDepth reads:reads];
                [b endEncoding];
                [a endEncoding];
                [both endEncoding];
                continue;
            }
            id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:p];
            if (counts) {
                [e setVisibilityResultMode:MTLVisibilityResultModeCounting offset:8 * oneOf(8)];
            }
            if (!in(20)) {
                [self draw:e into:t second:second cleared:cleared depth:hasDepth reads:reads];
            }
            if (in(20)) { // it goes on behind a barrier with what it has drawn
                [e memoryBarrierWithScope:MTLBarrierScopeRenderTargets afterStages:MTLRenderStageFragment beforeStages:MTLRenderStageFragment];
                // (from below the middle to above it: what it draws itself behind the barrier is not anybody's to read)
                struct Corner q[6];
                const struct Said said = {{1, 1, 1, 1}, {0}};
                two(q, (struct Part){0.8f * some(), 0.3f * some(), 0.2f, 0.17f}, (struct Part){0.7f * some(), 0.55f + 0.2f * some(), 0.3f, 0.2f});
                [self on:e corners:q count:6 byCall:YES];
                [e setVertexBytes:&said length:sizeof(said) atIndex:1];
                [e setScissorRect:(MTLScissorRect){0, 0, t.width, t.height * 49 / 100}];
                [e setViewport:(MTLViewport){0, 0, t.width, t.height, 0, 1}];
                [e setFragmentSamplerState:samplers[0] atIndex:0];
                [e setFragmentTexture:t atIndex:0];
                [e setRenderPipelineState:[self pipeline:@"corners" with:@"darker" into:t.pixelFormat second:second.pixelFormat depth:hasDepth how:0]];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
                says(@" barrier");
            }
            if (in(25)) {
                struct Corner q[6];
                const struct Said said = {{0.5f, 0.6f, 0.7f, 1}, {0}};
                two(q, anywhere(), (struct Part){0, 0, 1, 1});
                [e setVertexBytes:q length:sizeof(q) atIndex:0];
                [e setVertexBytes:&said length:sizeof(said) atIndex:1];
                [e setFragmentBuffer:count offset:4 * oneOf(16) atIndex:1];
                [e setRenderPipelineState:[self pipeline:@"corners" with:@"counted" into:t.pixelFormat second:second.pixelFormat depth:hasDepth how:1]];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
                says(@" counted");
            }
            [e endEncoding];
        } else if (what < 16) { // some of it into a small one
            id<MTLTexture> from = in(8) ? [self otherFor:into] : in(9) ? targets[oneOf((uint32_t)targets.count)] : into;
            const int kind = in(3) ? (int)oneOf(kKinds) : oneOf(3) == 0 ? kFourCorners : kExact;
            const uint32_t to = in(12) ? 6 : oneOf(kMostSmall - 1);
            const struct Part r = {0.9f * some(), 0.85f * some(), 0.05f + 0.1f * some(), 0.05f + 0.15f * some()};
            [self take:from into:small[to] level:to == 4 ? oneOf(2) : 0 kind:kind at:in(12) ? (struct Part){0, 0, 1, 1} : r on:buffer];
            says(@" %@ takes %@ %s (%.2f, %.2f)", [self nameOf:small[to]], [self nameOf:from], kNames[kind], r.x, r.y);
        } else if (what == 16) { // one small one from another
            const uint32_t from = oneOf(kMostSmall - 1), to = (from + 1 + oneOf(3)) % (kMostSmall - 1);
            if (small[from].heapOffset == small[to].heapOffset && small[from].heap != nil && small[to].heap != nil) {
                continue;
            }
            [self take:small[from] into:small[to] level:0 kind:kExact at:(struct Part){0, 0, 1, 1} on:buffer];
            says(@" %@ takes %@", [self nameOf:small[to]], [self nameOf:small[from]]);
        } else if (what == 17 && in(2)) { // a kernel, which reads the picture or writes it
            id<MTLComputeCommandEncoder> e = [buffer computeCommandEncoder];
            const BOOL writes = in(2) && into != curved && into != own && into != over;
            id<MTLTexture> from = writes ? pattern : into, to = writes ? into : small[oneOf(2) * 3];
            [e setComputePipelineState:[self kernel:@"tint"]];
            [e setTexture:from atIndex:0];
            [e setTexture:to atIndex:1];
            [e dispatchThreads:MTLSizeMake(writes ? 90 : to.width, writes ? 70 : to.height, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
            [e endEncoding];
            says(@" kernel from %@ into %@", [self nameOf:from], [self nameOf:to]);
        } else if (what == 18 && in(2)) { // a copy
            id<MTLBlitCommandEncoder> e = [buffer blitCommandEncoder];
            [e copyFromTexture:into sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(oneOf(200), oneOf(200), 0) sourceSize:MTLSizeMake(120, 90, 1) toBuffer:taken destinationOffset:0
                destinationBytesPerRow:120 * 8 destinationBytesPerImage:120 * 8 * 90];
            [e endEncoding];
            says(@" copied");
        } else if (what == 19 && in(2)) { // corners that a kernel writes, for a pass after it
            const NSUInteger place = corners.length - 4096;
            const struct Said said = {{some(), some(), some(), some()}, {some(), some(), some(), some()}};
            id<MTLComputeCommandEncoder> e = [buffer computeCommandEncoder];
            [e setComputePipelineState:[self kernel:@"place"]];
            [e setBuffer:corners offset:place atIndex:0];
            [e setBytes:&said length:sizeof(said) atIndex:1];
            [e dispatchThreads:MTLSizeMake(6, 1, 1) threadsPerThreadgroup:MTLSizeMake(6, 1, 1)];
            [e endEncoding];
            MTLRenderPassDescriptor *p = [self passInto:small[0] load:MTLLoadActionClear];
            id<MTLRenderCommandEncoder> after = [buffer renderCommandEncoderWithDescriptor:p];
            [after setVertexBuffer:corners offset:place atIndex:0];
            [after setVertexBytes:&said length:sizeof(said) atIndex:1];
            [after setFragmentSamplerState:samplers[0] atIndex:0];
            [after setFragmentTexture:into atIndex:0];
            [after setRenderPipelineState:[self pipeline:@"corners" with:@"take" into:small[0].pixelFormat second:MTLPixelFormatInvalid depth:NO how:0]];
            [after drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            [after endEncoding];
            says(@" s0 takes %@ where a kernel says", [self nameOf:into]);
        }
    }
    return buffer;
}

- (void)putInto:(FILE *)out name:(NSString *)name all:(BOOL)all error:(NSError *)error
{
    // ONCEDUMP=<folder>: the pictures as well
    for (id<MTLTexture> t in getenv("ONCEDUMP") != NULL && all ? [self all] : nil) {
        const NSUInteger bytes = bytesOf(t.pixelFormat);
        NSMutableData *data = [NSMutableData dataWithLength:t.width * t.height * bytes];
        [t getBytes:data.mutableBytes bytesPerRow:t.width * bytes fromRegion:MTLRegionMake2D(0, 0, t.width, t.height) mipmapLevel:0];
        [data writeToFile:[NSString stringWithFormat:@"%s/%@-%@-%lux%lux%lu.raw", getenv("ONCEDUMP"), name, [self nameOf:t], (unsigned long)t.width, (unsigned long)t.height, (unsigned long)bytes] atomically:YES];
    }
    fprintf(out, "%s:", name.UTF8String);
    if (all) {
        for (id<MTLTexture> t in [self all]) {
            fprintf(out, " %016llx", [self numberOf:t]);
        }
        uint64_t sum = 0;
        for (NSUInteger i = 0; i < 32; i++) {
            sum = sum * 31 + ((const uint64_t *)count.contents)[i] * 7 + ((const uint64_t *)visible.contents)[i];
        }
        for (NSUInteger i = 0; i < 120 * 90; i++) {
            sum = (sum ^ ((const uint64_t *)taken.contents)[i]) * 1099511628211u;
        }
        fprintf(out, " %016llx", sum);
    }
    fprintf(out, "%s;%s\n", error != nil ? " FAILED" : "", gWhat.UTF8String);
    if (error != nil) {
        fprintf(stderr, "once: %s: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
    }
    fflush(out);
}
@end

static void counts(uint64_t to[8])
{
    static void (*tell)(uint64_t *);
    for (uint32_t i = 0; tell == NULL && i < _dyld_image_count(); i++) {
        if (strstr(_dyld_get_image_name(i), "BroadcomV3D71MTLDriver") != NULL) {
            void *image = dlopen(_dyld_get_image_name(i), RTLD_NOLOAD | RTLD_LAZY);
            tell = (void (*)(uint64_t *))dlsym(image, "BroadcomV3D71TogetherCounts");
        }
    }
    memset(to, 0, 8 * sizeof(*to));
    if (tell != NULL) {
        tell(to);
    }
}

/// What was spared (BroadcomV3D71TogetherSpares): 1: passes that only clear and were not run, as the next began with their colour; 3: copies that stayed as they were for passes that wait, while something was drawn over
/// their textures
static uint64_t spares(int which)
{
    static void (*tell)(uint64_t *);
    for (uint32_t i = 0; tell == NULL && i < _dyld_image_count(); i++) {
        if (strstr(_dyld_get_image_name(i), "BroadcomV3D71MTLDriver") != NULL) {
            void *image = dlopen(_dyld_get_image_name(i), RTLD_NOLOAD | RTLD_LAZY);
            tell = (void (*)(uint64_t *))dlsym(image, "BroadcomV3D71TogetherSpares");
        }
    }
    uint64_t all[32] = {0};
    if (tell != NULL) {
        tell(all);
    }
    return all[which];
}
static uint64_t clearsLeft(void) { return spares(1); }

#include "once-cases.h"

int main(int argc, char **argv)
{
    @autoreleasepool {
        NSError *error = nil;
        gDevice = MTLCreateSystemDefaultDevice();
        gLibrary = argc > 3 ? [gDevice newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error] : nil;
        FILE *out = gLibrary != nil ? fopen(argv[2], "w") : NULL;
        if (out == NULL || (strcmp(argv[3], "random") == 0 && argc != 6)) {
            fprintf(stderr, "once: %s\n", error.localizedDescription.UTF8String ?: "once <functions> <what comes out> random <seed> <how many>, or cases");
            return 2;
        }
        World *world = [World new];
        if (strcmp(argv[3], "cases") == 0) {
            return runCases(world, out, argc - 4, argv + 4);
        }
        // Three or four buffers that follow each other, then all is new
        const uint64_t seed = strtoull(argv[4], NULL, 0);
        const int many = atoi(argv[5]);
        id<MTLCommandBuffer> before = nil;
        // ONCEGROUP=<n>: that group of four alone
        const char *const group = getenv("ONCEGROUP");
        for (int n = group != NULL ? 4 * atoi(group) : 0; n < (group != NULL ? 4 * atoi(group) + 4 : many); n++) {
            @autoreleasepool {
                gChance = seed * 1000003 + (uint64_t)n * 7919 + 17;
                oneOf(2), oneOf(2), oneOf(2);
                gWhat = [NSMutableString string];
                gBuffer = n, gDraw = 0;
                if (n % 4 == 0) {
                    [before waitUntilCompleted];
                    [world fill];
                }
                id<MTLCommandBuffer> buffer = [world random];
                [buffer commit];
                // Not after each somebody looks: what a copy lacks then has to be noted from one buffer to the next
                const BOOL looks = n % 4 == 3 || in(3) || getenv("ONCELOOKS") != NULL;
                [buffer waitUntilCompleted];
                [world putInto:out name:[NSString stringWithFormat:@"%d", n] all:looks error:buffer.error];
                if (in(6)) {
                    id<MTLTexture> t = [world all][oneOf(6)];
                    [world write:t region:MTLRegionMake2D(oneOf(200), oneOf(150), 20 + oneOf(150), 10 + oneOf(120))];
                }
                before = buffer;
            }
        }
        uint64_t told[8];
        counts(told);
        fprintf(stderr, "once: %d command buffers; %llu passes drawn with the one before, %llu times some tiles early, %llu copies set aside, %llu could not wait, %llu copies not stored, %llu tiles made by the GPU later, %llu passes that only clear not run\n", many, told[0], told[1], told[3], told[4], told[5], told[6], clearsLeft());
        fclose(out);
        return 0;
    }
}
