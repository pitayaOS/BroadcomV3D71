// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  unseen.m
//
//  Whether anybody can tell that draws were left out, or drawn around what covers them (BroadcomV3D71Hidden.h). Written by somebody else than tools/hidden.m, and in another way: there a pass is a list of fills. Here an
//  encoder is a machine whose state is changed at random (pipeline, corners, windows, viewports, tests, blending, masks, barriers) and that draws now and then in one of a dozen ways, into pictures of many formats that are
//  also a level, a slice, a view, a twin over the same surface or a buffer's memory. tools/unseen.sh compares all that can be read with V3DHIDDEN=0.
//
//  unseen <functions> <what comes out> random <seed> <how many> [quads]   quads: also functions that go by what the other pixels of their square of four have
//  unseen <functions> <what comes out> cases [<name>...]                  one trap each
//  UNSEENONE=<n>: that command buffer alone. UNSEENDUMP=<folder>: the pictures as well
//
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <simd/simd.h>

enum { W = 300, H = 220 };
struct Said { simd_float4 tint, scale; float depth, w; uint32_t layer; simd_float4x4 turn; };
typedef simd_float4 Corner;

static uint64_t gState;
static uint32_t any(uint32_t count) { gState ^= gState << 13, gState ^= gState >> 7, gState ^= gState << 17; return (uint32_t)(gState >> 20) % count; }
static BOOL one(uint32_t in) { return any(in) == 0; }

static id<MTLDevice> gDevice;
static id<MTLLibrary> gLibrary;
static id<MTLCommandQueue> gQueue;
static NSMutableString *gWhat;
static BOOL gQuads, gPointed; // `gPointed`: an address stands among the corners of this pass
#define SAY(...) [gWhat appendFormat:__VA_ARGS__]

static void counted(uint64_t to[3])
{
    static void (*tell)(uint64_t *);
    for (uint32_t i = 0; tell == NULL && i < _dyld_image_count(); i++) {
        tell = strstr(_dyld_get_image_name(i), "BroadcomV3D71MTLDriver") != NULL ? (void (*)(uint64_t *))dlsym(dlopen(_dyld_get_image_name(i), RTLD_NOLOAD | RTLD_LAZY), "BroadcomV3D71HiddenCounts") : NULL;
    }
    memset(to, 0, 3 * sizeof(*to));
    if (tell != NULL) {
        tell(to);
    }
}

/// A picture to draw into: maybe a level or a slice of another
@interface Target : NSObject {
@public
    id<MTLTexture> texture, seen; // `seen`: what a function reads of it
    NSUInteger level, slice, bytes;
    BOOL blends, masks;
    const char *name;
}
@end
@implementation Target
@end

static NSArray<Target *> *gTargets;
static id<MTLTexture> gSmall, gNoted, gPattern, gSecond, gKept, gDepth, gLayers;
static id<MTLBuffer> gCorners, gVisible, gCount, gTaken, gIndices, gIndirect, gFactors, gLinear;
static NSUInteger gUsed;
static id<MTLSamplerState> gSampler;
static NSArray<id<MTLDepthStencilState>> *gTests;
static NSMutableDictionary<NSString *, id> *gPipelines;
static id<MTLComputePipelineState> gShrinks, gMoves;
static id<MTLIndirectCommandBuffer> gList;

static id<MTLTexture> made(MTLTextureDescriptor *d)
{
    id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
    if (t == nil) {
        fprintf(stderr, "unseen: FAILED: no texture\n");
        exit(2);
    }
    return t;
}

static MTLTextureDescriptor *flat(MTLPixelFormat format, NSUInteger w, NSUInteger h)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:w height:h mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
    d.storageMode = MTLStorageModeShared;
    return d;
}

static Target *target(const char *name, id<MTLTexture> t, id<MTLTexture> seen, NSUInteger level, NSUInteger slice, NSUInteger bytes)
{
    Target *a = [Target new];
    a->name = name, a->texture = t, a->seen = seen ?: t, a->level = level, a->slice = slice, a->bytes = bytes;
    a->blends = bytes != 16 && t.pixelFormat != MTLPixelFormatR32Float;
    a->masks = t.pixelFormat != MTLPixelFormatRGB9E5Float;
    return a;
}

static void makes(void)
{
    gQueue = [gDevice newCommandQueue];
    gPipelines = [NSMutableDictionary dictionary];
    IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @(W), (id)kIOSurfaceHeight: @(H), (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfaceBytesPerRow: @((W * 4 + 63) / 64 * 64),
                                                                       (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA')});
    id<MTLTexture> screen = [gDevice newTextureWithDescriptor:flat(MTLPixelFormatBGRA8Unorm, W, H) iosurface:surface plane:0], twin = [gDevice newTextureWithDescriptor:flat(MTLPixelFormatBGRA8Unorm, W, H) iosurface:surface plane:0];
    id<MTLTexture> plain = made(flat(MTLPixelFormatRGBA8Unorm, W, H));
    MTLTextureDescriptor *d = flat(MTLPixelFormatBGRA8Unorm, 2 * W, 2 * H);
    d.mipmapLevelCount = 3;
    id<MTLTexture> levels = made(d);
    d = flat(MTLPixelFormatRGBA8Unorm, W, H);
    d.textureType = MTLTextureType2DArray, d.arrayLength = 3;
    id<MTLTexture> slices = made(d);
    const NSUInteger row = (W * 4 + 255) / 256 * 256;
    gLinear = [gDevice newBufferWithLength:row * H options:MTLResourceStorageModeShared];
    id<MTLTexture> linear = [gLinear newTextureWithDescriptor:flat(MTLPixelFormatRGBA8Unorm, W, H) offset:0 bytesPerRow:row];
    MTLHeapDescriptor *h = [MTLHeapDescriptor new];
    h.storageMode = MTLStorageModeShared, h.type = MTLHeapTypePlacement, h.size = 4 << 20, h.hazardTrackingMode = MTLHazardTrackingModeTracked;
    id<MTLTexture> onHeap = [[gDevice newHeapWithDescriptor:h] newTextureWithDescriptor:flat(MTLPixelFormatRGBA16Float, W, H) offset:0];
    NSMutableArray<Target *> *all = [NSMutableArray array];
    void (^add)(const char *, id<MTLTexture>, id<MTLTexture>, NSUInteger, NSUInteger, NSUInteger) = ^(const char *name, id<MTLTexture> t, id<MTLTexture> seen, NSUInteger level, NSUInteger slice, NSUInteger bytes) {
        if (t == nil) {
            fprintf(stderr, "unseen: no picture %s\n", name);
            return;
        }
        [all addObject:target(name, t, seen, level, slice, bytes)];
    };
    // (the first four are drawn into most: these are the kinds whose passes are joined, or that have the same memory)
    add("screen", screen, nil, 0, 0, 4);
    add("twin", twin, nil, 0, 0, 4);
    add("plain", plain, nil, 0, 0, 4);
    add("half", made(flat(MTLPixelFormatRGBA16Float, W, H)), nil, 0, 0, 8);
    add("curved view", [plain newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm_sRGB], nil, 0, 0, 4);
    add("level", levels, [levels newTextureViewWithPixelFormat:MTLPixelFormatBGRA8Unorm textureType:MTLTextureType2D levels:NSMakeRange(1, 1) slices:NSMakeRange(0, 1)], 1, 0, 4);
    add("slice", slices, [slices newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm textureType:MTLTextureType2D levels:NSMakeRange(0, 1) slices:NSMakeRange(1, 1)], 0, 1, 4);
    add("linear", linear, nil, 0, 0, 4);
    add("on heap", onHeap, nil, 0, 0, 8);
    add("ten", made(flat(MTLPixelFormatRGB10A2Unorm, W, H)), nil, 0, 0, 4);
    add("bgr10", made(flat(MTLPixelFormatBGR10A2Unorm, W, H)), nil, 0, 0, 4);
    add("eleven", made(flat(MTLPixelFormatRG11B10Float, W, H)), nil, 0, 0, 4);
    add("nine", made(flat(MTLPixelFormatRGB9E5Float, W, H)), nil, 0, 0, 4);
    add("curved", made(flat(MTLPixelFormatBGRA8Unorm_sRGB, W, H)), nil, 0, 0, 4);
    add("r8", made(flat(MTLPixelFormatR8Unorm, W, H)), nil, 0, 0, 1);
    add("rg8", made(flat(MTLPixelFormatRG8Unorm, W, H)), nil, 0, 0, 2);
    add("a8", made(flat(MTLPixelFormatA8Unorm, W, H)), nil, 0, 0, 1);
    add("r16f", made(flat(MTLPixelFormatR16Float, W, H)), nil, 0, 0, 2);
    add("r32f", made(flat(MTLPixelFormatR32Float, W, H)), nil, 0, 0, 4);
    add("floats", made(flat(MTLPixelFormatRGBA32Float, W, H)), nil, 0, 0, 16);
    add("sixteen", made(flat(MTLPixelFormatRGBA16Unorm, W, H)), nil, 0, 0, 8);
    add("signed", made(flat(MTLPixelFormatRGBA8Snorm, W, H)), nil, 0, 0, 4);
    add("xr", made(flat((MTLPixelFormat)554, W, H)), nil, 0, 0, 4); // BGR10_XR
    gTargets = all;
    d = flat(MTLPixelFormatBGRA8Unorm, 64, 64);
    d.usage |= MTLTextureUsageShaderWrite;
    gSmall = made(d);
    d = flat(MTLPixelFormatRGBA8Unorm, 64, 64);
    d.usage |= MTLTextureUsageShaderWrite;
    gNoted = made(d);
    gPattern = made(flat(MTLPixelFormatRGBA8Unorm, 64, 64));
    gKept = made(flat(MTLPixelFormatBGRA8Unorm, W, H));
    d = flat(MTLPixelFormatBGRA8Unorm, W, H);
    d.storageMode = MTLStorageModeMemoryless, d.usage = MTLTextureUsageRenderTarget;
    gSecond = made(d);
    d = flat(MTLPixelFormatDepth32Float_Stencil8, W, H);
    d.storageMode = MTLStorageModePrivate, d.usage = MTLTextureUsageRenderTarget;
    gDepth = made(d);
    d = flat(MTLPixelFormatRGBA8Unorm, W, H);
    d.textureType = MTLTextureType2DArray, d.arrayLength = 2;
    gLayers = made(d);
    const MTLResourceOptions shared = MTLResourceStorageModeShared;
    gCorners = [gDevice newBufferWithLength:4 << 20 options:shared];
    gVisible = [gDevice newBufferWithLength:1024 options:shared];
    gCount = [gDevice newBufferWithLength:256 options:shared];
    gTaken = [gDevice newBufferWithLength:W * H * 16 options:shared];
    gFactors = [gDevice newBufferWithLength:64 options:shared];
    const uint16_t halves[] = {0, 1, 2, 1, 3, 2, 0, 0};
    const uint32_t words[] = {0, 1, 2, 1, 3, 2};
    gIndices = [gDevice newBufferWithLength:64 options:shared];
    memcpy(gIndices.contents, halves, sizeof(halves));
    memcpy((uint8_t *)gIndices.contents + 16, words, sizeof(words));
    gIndirect = [gDevice newBufferWithLength:64 options:shared];
    const MTLDrawPrimitivesIndirectArguments direct = {4, 1, 0, 0};
    const MTLDrawIndexedPrimitivesIndirectArguments indexed = {6, 1, 0, 0, 0};
    memcpy(gIndirect.contents, &direct, sizeof(direct));
    memcpy((uint8_t *)gIndirect.contents + 32, &indexed, sizeof(indexed));
    for (int i = 0; i < 6; i++) {
        ((__fp16 *)gFactors.contents)[i] = 2;
    }
    MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
    s.minFilter = s.magFilter = MTLSamplerMinMagFilterLinear;
    s.sAddressMode = s.tAddressMode = MTLSamplerAddressModeRepeat;
    gSampler = [gDevice newSamplerStateWithDescriptor:s];
    NSMutableArray *tests = [NSMutableArray array];
    for (int i = 0; i < 6; i++) { // nothing; always and written; less and written; less; a stencil that is written; one that is asked
        MTLDepthStencilDescriptor *z = [MTLDepthStencilDescriptor new];
        z.depthCompareFunction = i == 2 || i == 3 ? MTLCompareFunctionLess : MTLCompareFunctionAlways;
        z.depthWriteEnabled = i == 1 || i == 2;
        z.frontFaceStencil.depthStencilPassOperation = i == 4 ? MTLStencilOperationIncrementClamp : MTLStencilOperationKeep;
        z.frontFaceStencil.stencilCompareFunction = i == 5 ? MTLCompareFunctionLess : MTLCompareFunctionAlways;
        z.backFaceStencil = z.frontFaceStencil;
        [tests addObject:[gDevice newDepthStencilStateWithDescriptor:z]];
    }
    gTests = tests;
    gShrinks = [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:@"shrinks"] error:NULL];
    gMoves = [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:@"moves"] error:NULL];
    MTLIndirectCommandBufferDescriptor *l = [MTLIndirectCommandBufferDescriptor new];
    l.commandTypes = MTLIndirectCommandTypeDraw, l.inheritBuffers = YES, l.inheritPipelineState = YES;
    gList = [gDevice newIndirectCommandBufferWithDescriptor:l maxCommandCount:1 options:shared];
    [[gList indirectRenderCommandAtIndex:0] drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:1 baseInstance:0];
}

static NSUInteger widthOf(id<MTLTexture> t, NSUInteger level) { return MAX(t.width >> level, 1u); }
static NSUInteger heightOf(id<MTLTexture> t, NSUInteger level) { return MAX(t.height >> level, 1u); }

/// Every picture as if noise had been drawn into it: ordinary numbers in all formats
static void fills(void)
{
    void (^fill)(id<MTLTexture>, NSUInteger, NSUInteger, NSUInteger) = ^(id<MTLTexture> t, NSUInteger level, NSUInteger slice, NSUInteger bytes) {
        const NSUInteger w = widthOf(t, level), h = heightOf(t, level), row = w * bytes;
        NSMutableData *data = [NSMutableData dataWithLength:row * h];
        uint8_t *to = data.mutableBytes;
        for (NSUInteger i = 0; i < w * h; i++) {
            for (NSUInteger k = 0; k < bytes; k++) {
                const uint8_t noise = (uint8_t)((i * 7 + i / w * 13 + k * 41) ^ (i / w >> 2));
                const BOOL halves = t.pixelFormat == MTLPixelFormatRGBA16Float || t.pixelFormat == MTLPixelFormatR16Float, floats = bytes == 16 || t.pixelFormat == MTLPixelFormatR32Float;
                to[i * bytes + k] = halves && k % 2 == 1 ? 0x38 | (noise & 3) : floats && k % 4 == 3 ? 0x3e : floats && k % 4 == 2 ? noise | 0x80 : noise;
            }
        }
        [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:level slice:slice withBytes:data.bytes bytesPerRow:row bytesPerImage:row * h];
    };
    for (Target *t in gTargets) {
        if (t->bytes * W * H != 0) {
            fill(t->texture, t->level, t->slice, t->bytes);
        }
    }
    fill(gSmall, 0, 0, 4), fill(gNoted, 0, 0, 4), fill(gPattern, 0, 0, 4), fill(gKept, 0, 0, 4), fill(gLayers, 0, 0, 4), fill(gLayers, 0, 1, 4);
    memset(gVisible.contents, 0, gVisible.length);
    memset(gCount.contents, 0, gCount.length);
    memset(gTaken.contents, 0, gTaken.length);
}

static uint64_t sumOf(const void *bytes, NSUInteger length)
{
    uint64_t sum = 1469598103934665603u;
    for (NSUInteger i = 0; i < length / 4; i++) {
        sum = (sum ^ ((const uint32_t *)bytes)[i]) * 1099511628211u;
        sum ^= sum >> 31;
    }
    return sum;
}

static void tells(FILE *out, NSString *name, NSError *error)
{
    __block NSUInteger place = 0;
    fprintf(out, "%s:", name.UTF8String);
    void (^tell)(const char *, id<MTLTexture>, NSUInteger, NSUInteger, NSUInteger) = ^(const char *what, id<MTLTexture> t, NSUInteger level, NSUInteger slice, NSUInteger bytes) {
        const NSUInteger w = widthOf(t, level), h = heightOf(t, level), row = w * bytes;
        NSMutableData *data = [NSMutableData dataWithLength:(row * h + 3) / 4 * 4];
        [t getBytes:data.mutableBytes bytesPerRow:row bytesPerImage:row * h fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:level slice:slice];
        fprintf(out, " %s=%016llx", what, sumOf(data.bytes, data.length));
        if (getenv("UNSEENDUMP") != NULL) {
            [data writeToFile:[NSString stringWithFormat:@"%s/%@-%02lu-%s-%lux%lux%lu.raw", getenv("UNSEENDUMP"), name, (unsigned long)place, what, (unsigned long)w, (unsigned long)h, (unsigned long)bytes] atomically:YES];
        }
        place++;
    };
    for (Target *t in gTargets) {
        tell([@(t->name) stringByReplacingOccurrencesOfString:@" " withString:@"_"].UTF8String, t->texture, t->level, t->slice, t->bytes);
    }
    tell("small", gSmall, 0, 0, 4), tell("noted", gNoted, 0, 0, 4), tell("kept", gKept, 0, 0, 4), tell("layer0", gLayers, 0, 0, 4), tell("layer1", gLayers, 0, 1, 4);
    fprintf(out, " count=%016llx visible=%016llx taken=%016llx%s;%s\n", sumOf(gCount.contents, gCount.length), sumOf(gVisible.contents, gVisible.length), sumOf(gTaken.contents, gTaken.length), error != nil ? " ERROR" : "",
            gWhat.UTF8String);
    if (error != nil) {
        fprintf(stderr, "unseen: %s: an error: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
    }
    fflush(out);
}

#pragma mark Pipelines

enum { kNone, kOver, kOneZero, kAlpha, kTimes, kUnder, kMost, kLess, kConstant, kByThere, kDual, kBlends };
static const struct { MTLBlendFactor from, to, fromAlpha, toAlpha; MTLBlendOperation how; } kBlending[kBlends] = {
    [kNone] = {0}, [kOver] = {MTLBlendFactorOne, MTLBlendFactorOneMinusSourceAlpha, MTLBlendFactorOne, MTLBlendFactorOneMinusSourceAlpha, MTLBlendOperationAdd},
    [kOneZero] = {MTLBlendFactorOne, MTLBlendFactorZero, MTLBlendFactorOne, MTLBlendFactorZero, MTLBlendOperationAdd},
    [kAlpha] = {MTLBlendFactorSourceAlpha, MTLBlendFactorOneMinusSourceAlpha, MTLBlendFactorOne, MTLBlendFactorOneMinusSourceAlpha, MTLBlendOperationAdd},
    [kTimes] = {MTLBlendFactorDestinationColor, MTLBlendFactorZero, MTLBlendFactorOne, MTLBlendFactorZero, MTLBlendOperationAdd},
    [kUnder] = {MTLBlendFactorOneMinusDestinationAlpha, MTLBlendFactorOne, MTLBlendFactorOneMinusDestinationAlpha, MTLBlendFactorOne, MTLBlendOperationAdd},
    [kMost] = {MTLBlendFactorOne, MTLBlendFactorOne, MTLBlendFactorOne, MTLBlendFactorOne, MTLBlendOperationMax},
    [kLess] = {MTLBlendFactorOne, MTLBlendFactorOne, MTLBlendFactorOne, MTLBlendFactorOne, MTLBlendOperationReverseSubtract},
    [kConstant] = {MTLBlendFactorBlendColor, MTLBlendFactorOneMinusBlendColor, MTLBlendFactorBlendAlpha, MTLBlendFactorOneMinusBlendAlpha, MTLBlendOperationAdd},
    [kByThere] = {MTLBlendFactorDestinationAlpha, MTLBlendFactorZero, MTLBlendFactorDestinationAlpha, MTLBlendFactorZero, MTLBlendOperationAdd},
    [kDual] = {MTLBlendFactorSource1Color, MTLBlendFactorOneMinusSource1Color, MTLBlendFactorOne, MTLBlendFactorOneMinusSource1Alpha, MTLBlendOperationAdd}};
enum { kAllChannels = MTLColorWriteMaskAll };

struct Kind { const char *vertex, *fragment; int blend; MTLColorWriteMask mask; };

/// What a pass has beside its first picture
enum { kPlain = 0, kSecond = 1, kStored = 2, kDepth = 4, kClears = 8, kCounting = 16, kLayered = 32 };

@interface Machine : NSObject {
@public
    id<MTLCommandBuffer> buffer;
    id<MTLRenderCommandEncoder> e;
    Target *t;
    int has;
    struct Said said;
    BOOL sides;
    float angle; // of what is drawn next: with an angle it is another function that says where, which nobody can follow beforehand

}
@end
@implementation Machine
@end

static id<MTLRenderPipelineState> pipelineOf(Machine *m, struct Kind k)
{
    NSString *key = [NSString stringWithFormat:@"%s %s %d %lu %lu %d", k.vertex, k.fragment, k.blend, (unsigned long)k.mask, (unsigned long)m->t->texture.pixelFormat, m->has & (kSecond | kDepth | kLayered)];
    id state = gPipelines[key];
    if (state != nil) {
        return state == [NSNull null] ? nil : state;
    }
    const BOOL mesh = strcmp(k.vertex, "meshed") == 0, patch = strcmp(k.vertex, "patched") == 0;
    MTLRenderPipelineDescriptor *p = mesh ? (id)[MTLMeshRenderPipelineDescriptor new] : [MTLRenderPipelineDescriptor new];
    if (mesh) {
        ((MTLMeshRenderPipelineDescriptor *)p).meshFunction = [gLibrary newFunctionWithName:@"meshed"];
    } else {
        p.vertexFunction = [gLibrary newFunctionWithName:@(k.vertex)];
        if (strcmp(k.vertex, "layers") == 0) {
            p.inputPrimitiveTopology = MTLPrimitiveTopologyClassTriangle;
        }
        if (strcmp(k.vertex, "ports") == 0) {
            p.inputPrimitiveTopology = MTLPrimitiveTopologyClassTriangle;
        }
        if (patch || strcmp(k.vertex, "fetched") == 0) {
            MTLVertexDescriptor *v = [MTLVertexDescriptor vertexDescriptor];
            for (int i = 0; i < 2; i++) {
                v.attributes[i].format = MTLVertexFormatFloat2;
                v.attributes[i].offset = 8 * i;
            }
            v.layouts[0].stride = 16;
            v.layouts[0].stepFunction = patch ? MTLVertexStepFunctionPerPatchControlPoint : MTLVertexStepFunctionPerVertex;
            p.vertexDescriptor = v;
            if (patch) {
                p.tessellationPartitionMode = MTLTessellationPartitionModePow2;
                p.maxTessellationFactor = 16;
            }
        }
    }
    p.fragmentFunction = [gLibrary newFunctionWithName:@(k.fragment)];
    p.depthAttachmentPixelFormat = p.stencilAttachmentPixelFormat = (m->has & kDepth) != 0 ? MTLPixelFormatDepth32Float_Stencil8 : MTLPixelFormatInvalid;
    MTLRenderPipelineColorAttachmentDescriptor *c = p.colorAttachments[0];
    c.pixelFormat = m->t->texture.pixelFormat;
    c.writeMask = k.mask;
    if (k.blend != kNone) {
        c.blendingEnabled = YES;
        c.sourceRGBBlendFactor = kBlending[k.blend].from, c.destinationRGBBlendFactor = kBlending[k.blend].to;
        c.sourceAlphaBlendFactor = kBlending[k.blend].fromAlpha, c.destinationAlphaBlendFactor = kBlending[k.blend].toAlpha;
        c.rgbBlendOperation = c.alphaBlendOperation = kBlending[k.blend].how;
    }
    if ((m->has & kSecond) != 0) {
        p.colorAttachments[1].pixelFormat = MTLPixelFormatBGRA8Unorm;
    }
    NSError *error = nil;
    state = mesh ? [gDevice newRenderPipelineStateWithMeshDescriptor:(MTLMeshRenderPipelineDescriptor *)p options:0 reflection:NULL error:&error] : [gDevice newRenderPipelineStateWithDescriptor:p error:&error];
    if (state == nil) {
        fprintf(stderr, "unseen: no pipeline %s: %s\n", key.UTF8String, error.localizedDescription.UTF8String);
    }
    gPipelines[key] = state ?: [NSNull null];
    return state;
}

static id<MTLRenderPipelineState> tilesOf(Machine *m, const char *name)
{
    NSString *key = [NSString stringWithFormat:@"tiles %s %lu", name, (unsigned long)m->t->texture.pixelFormat];
    id state = gPipelines[key];
    if (state == nil) {
        MTLTileRenderPipelineDescriptor *p = [MTLTileRenderPipelineDescriptor new];
        p.tileFunction = [gLibrary newFunctionWithName:@(name)];
        p.colorAttachments[0].pixelFormat = m->t->texture.pixelFormat;
        if ((m->has & kSecond) != 0) {
            p.colorAttachments[1].pixelFormat = MTLPixelFormatBGRA8Unorm;
        }
        p.threadgroupSizeMatchesTileSize = YES;
        NSError *error = nil;
        state = [gDevice newRenderPipelineStateWithTileDescriptor:p options:0 reflection:NULL error:&error];
        if (state == nil) {
            fprintf(stderr, "unseen: no pipeline %s: %s\n", key.UTF8String, error.localizedDescription.UTF8String);
        }
        gPipelines[key] = state ?: [NSNull null];
    }
    return state == [NSNull null] ? nil : state;
}

#pragma mark The machine

static MTLRenderPassDescriptor *passOf(Machine *m, Target *t, int has)
{
    m->t = t, m->has = has;
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = (has & kLayered) != 0 ? gLayers : t->texture;
    p.colorAttachments[0].level = (has & kLayered) != 0 ? 0 : t->level;
    p.colorAttachments[0].slice = (has & kLayered) != 0 ? 0 : t->slice;
    p.colorAttachments[0].loadAction = (has & kClears) != 0 ? MTLLoadActionClear : MTLLoadActionLoad;
    p.colorAttachments[0].clearColor = MTLClearColorMake(0.7, 0.2, 0.4, 0.6);
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    p.renderTargetArrayLength = (has & kLayered) != 0 ? 2 : 0;
    if ((has & kSecond) != 0) {
        p.colorAttachments[1].texture = (has & kStored) != 0 ? gKept : gSecond;
        p.colorAttachments[1].loadAction = (has & kStored) != 0 ? MTLLoadActionLoad : MTLLoadActionClear;
        p.colorAttachments[1].clearColor = MTLClearColorMake(0.1, 0.9, 0.3, 0.5);
        p.colorAttachments[1].storeAction = (has & kStored) != 0 ? MTLStoreActionStore : MTLStoreActionDontCare;
    }
    if ((has & kDepth) != 0) {
        p.depthAttachment.texture = p.stencilAttachment.texture = gDepth;
        p.depthAttachment.loadAction = p.stencilAttachment.loadAction = MTLLoadActionClear;
        p.depthAttachment.clearDepth = 0.8;
        p.depthAttachment.storeAction = p.stencilAttachment.storeAction = MTLStoreActionDontCare;
    }
    p.visibilityResultBuffer = (has & kCounting) != 0 ? gVisible : nil;
    return p;
}

/// From pixels to the picture: turned a little, larger or smaller, and with any w
static simd_float4x4 turned(float angle, float x, float y, float depth, float w)
{
    const float c = cosf(angle), s = sinf(angle), sx = 2.0f / W * w, sy = -2.0f / H * w;
    return (simd_float4x4){{{c * sx, s * sy, 0, 0}, {-s * sx, c * sy, 0, 0}, {0, 0, 1, 0}, {(x - c * x + s * y) * sx - w, (y - s * x - c * y) * sy + w, depth * w, w}}};
}

static void begins(Machine *m, id<MTLRenderCommandEncoder> e)
{
    m->e = e;
    m->said = (struct Said){.tint = {0.3f, 0.6f, 0.9f, 1}, .scale = {2.0f / W, -2.0f / H, -1, 1}, .depth = 0.5f, .w = 1};
    m->angle = 0;
    [e setFragmentTexture:gPattern atIndex:0];
    [e setFragmentTexture:gNoted atIndex:1];
    [e setFragmentSamplerState:gSampler atIndex:0];
    [e setFragmentBuffer:gCount offset:0 atIndex:2];
}

static NSUInteger room(NSUInteger bytes)
{
    gUsed = gUsed + bytes > gCorners.length ? 0 : gUsed;
    const NSUInteger at = gUsed;
    gUsed += (bytes + 255) / 256 * 256;
    return at;
}

struct Box { float x, y, right, bottom; };
enum How { kStrip, kTriangles, kIndexed, kIndexedLarge, kBased, kCopies, kIndirect, kIndirectIndexed, kListed, kBytes, kFetchedHow, kPointed, kByNumber, kWithCut, kPorts, kDots, kLines, kMeshHow, kPatchHow, kOneTriangle, kNine, kSoup, kHows };
static const char *const kHowNames[] = {"strip", "triangles", "indexed", "indexed32", "based", "copies", "indirect", "indirect-indexed", "listed", "bytes", "fetched", "pointed", "by-number", "cut", "ports", "dots", "lines", "mesh", "patch", "one", "nine", "soup"};

/// One rectangle, or what comes of it. `k.vertex` is chosen here
static void draws(Machine *m, struct Kind k, struct Box b, enum How how)
{
    const Corner c[4] = {{b.x, b.y, 0, 0}, {b.right, b.y, 1, 0}, {b.x, b.bottom, 0, 1}, {b.right, b.bottom, 1, 1}};
    const Corner s[6] = {c[0], c[1], c[2], c[1], c[3], c[2]};
    k.vertex = (m->has & kLayered) != 0 ? "layers" : how == kFetchedHow ? "fetched" : how == kPointed ? "pointed" : how == kByNumber ? "counts" : how == kWithCut ? "cuts" : how == kPorts ? "ports" : how == kDots ? "dots"
        : how == kMeshHow ? "meshed" : how == kPatchHow ? "patched" : how == kCopies ? "copies" : m->angle != 0 ? "turned" : m->said.w != 1 ? "weighed" : "lists";
    m->said.turn = turned(m->angle, (b.x + b.right) / 2, (b.y + b.bottom) / 2, m->said.depth, m->said.w);
    if (how == kMeshHow) {
        k.fragment = strcmp(k.fragment, "keeps") == 0 ? "meshKeeps" : "meshColour";
    }
    id<MTLRenderPipelineState> state = pipelineOf(m, k);
    if (state == nil) {
        return;
    }
    id<MTLRenderCommandEncoder> e = m->e;
    SAY(@" %s/%s b%d m%lx (%g %g %g %g)", k.fragment, kHowNames[how], k.blend, (unsigned long)k.mask, b.x, b.y, b.right, b.bottom);
    [e setRenderPipelineState:state];
    [e setVertexBytes:&m->said length:sizeof(m->said) atIndex:1];
    const NSUInteger at = room(1024);
    uint8_t *const to = (uint8_t *)gCorners.contents + at;
    memcpy(to, how == kTriangles || how == kLines ? s : c, how == kTriangles || how == kLines ? sizeof(s) : sizeof(c));
    if (how == kBytes) {
        [e setVertexBytes:c length:sizeof(c) atIndex:0];
    } else if (how == kByNumber) {
        [e setVertexBytes:&b length:sizeof(b) atIndex:0];
    } else {
        [e setVertexBuffer:gCorners offset:at atIndex:0];
    }
    switch (how) {
    case kTriangles: [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6]; break;
    case kOneTriangle: {
        const Corner big[3] = {{b.x, b.y, 0, 0}, {2 * b.right - b.x, b.y, 2, 0}, {b.x, 2 * b.bottom - b.y, 0, 2}};
        memcpy(to, big, sizeof(big));
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        break;
    }
    case kNine: { // nine parts, as a picture with corners of its own is drawn; now and then one of them is not there
        Corner many[54];
        const float xs[4] = {b.x, b.x + (b.right - b.x) / 4, b.right - (b.right - b.x) / 4, b.right}, ys[4] = {b.y, b.y + (b.bottom - b.y) / 4, b.bottom - (b.bottom - b.y) / 4, b.bottom};
        const uint32_t gone = any(18);
        int n = 0;
        for (uint32_t i = 0; i < 9; i++) {
            const float l = xs[i % 3], r = xs[i % 3 + 1], u = ys[i / 3], d = ys[i / 3 + 1];
            const Corner one_[6] = {{l, u, 0, 0}, {r, u, 1, 0}, {l, d, 0, 1}, {r, u, 1, 0}, {r, d, 1, 1}, {l, d, 0, 1}};
            if (i != gone) {
                memcpy(many + n, one_, sizeof(one_));
                n += 6;
            }
        }
        memcpy(to, many, (size_t)n * sizeof(Corner));
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:(NSUInteger)n];
        break;
    }
    case kSoup: { // triangles that are nothing together
        const uint32_t n = 3 * (1 + any(8));
        for (uint32_t i = 0; i < n; i++) {
            ((Corner *)to)[i] = (Corner){b.x + (b.right - b.x) * (float)any(5) / 4, b.y + (b.bottom - b.y) * (float)any(5) / 4, (float)any(3) / 2, (float)any(3) / 2};
        }
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:n];
        break;
    }
    case kIndexed: [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:6 indexType:MTLIndexTypeUInt16 indexBuffer:gIndices indexBufferOffset:0]; break;
    case kIndexedLarge: [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:6 indexType:MTLIndexTypeUInt32 indexBuffer:gIndices indexBufferOffset:16]; break;
    case kBased:
        memcpy(to + 5 * sizeof(Corner), c, sizeof(c));
        [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:6 indexType:MTLIndexTypeUInt16 indexBuffer:gIndices indexBufferOffset:0 instanceCount:1 baseVertex:5 baseInstance:0];
        break;
    case kCopies: {
        const simd_float2 by = {(float)any(60), (float)any(40)};
        [e setVertexBytes:&by length:sizeof(by) atIndex:3];
        [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:3];
        break;
    }
    case kIndirect: [e drawPrimitives:MTLPrimitiveTypeTriangleStrip indirectBuffer:gIndirect indirectBufferOffset:0]; break;
    case kIndirectIndexed: [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexType:MTLIndexTypeUInt16 indexBuffer:gIndices indexBufferOffset:0 indirectBuffer:gIndirect indirectBufferOffset:32]; break;
    case kListed: [e executeCommandsInBuffer:gList withRange:NSMakeRange(0, 1)]; break;
    case kPointed: {
        const uint64_t address = gCorners.gpuAddress + at;
        gPointed = YES;
        const NSUInteger place = room(256);
        memcpy((uint8_t *)gCorners.contents + place, &address, sizeof(address));
        [e useResource:gCorners usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
        [e setVertexBuffer:gCorners offset:place atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
        break;
    }
    case kPorts: {
        const MTLViewport ports[2] = {{0, 0, W, H, 0, 1}, {any(40), any(40), W - 60, H - 60, 0, 1}};
        [e setViewports:ports count:2];
        [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:2];
        [e setViewport:ports[0]];
        break;
    }
    case kDots: [e drawPrimitives:MTLPrimitiveTypePoint vertexStart:0 vertexCount:4]; break;
    case kLines: [e setDepthBias:0 slopeScale:0 clamp:0]; [e drawPrimitives:MTLPrimitiveTypeLineStrip vertexStart:0 vertexCount:6]; break;
    case kMeshHow:
        [e setMeshBytes:&b length:sizeof(b) atIndex:0];
        [e setMeshBytes:&m->said length:sizeof(m->said) atIndex:1];
        [e drawMeshThreadgroups:MTLSizeMake(1, 1, 1) threadsPerObjectThreadgroup:MTLSizeMake(1, 1, 1) threadsPerMeshThreadgroup:MTLSizeMake(8, 1, 1)];
        break;
    case kPatchHow:
        [e setTessellationFactorBuffer:gFactors offset:0 instanceStride:0];
        [e drawPatches:4 patchStart:0 patchCount:1 patchIndexBuffer:nil patchIndexBufferOffset:0 instanceCount:1 baseInstance:0];
        break;
    default: [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4]; break;
    }
}

static struct Kind kindOf(const char *fragment, int blend) { return (struct Kind){"lists", fragment, blend, kAllChannels}; }

/// Somebody looks at a picture: a function draws it into the small one
static void looksAt(id<MTLCommandBuffer> buffer, Target *from)
{
    Machine *m = [Machine new];
    Target *small = target("small", gSmall, nil, 0, 0, 4);
    m->buffer = buffer;
    begins(m, [buffer renderCommandEncoderWithDescriptor:passOf(m, small, kPlain)]);
    [m->e setFragmentTexture:from->seen atIndex:0];
    const float x = (float)any(700) / 1000, y = (float)any(700) / 1000;
    SAY(@" | looks at %s from (%g %g)", from->name, x, y);
    // (the small one has 64 x 64 pixels, and `turned` makes W x H of them; its numbers are a third of what it is to see, as the function takes them three times)
    draws(m, kindOf("looks", kNone), (struct Box){0, 0, W, H}, kStrip);
    const Corner c[4] = {{0, 0, x / 3, y / 3}, {W, 0, (x + 0.3f) / 3, y / 3}, {0, H, x / 3, (y + 0.3f) / 3}, {W, H, (x + 0.3f) / 3, (y + 0.3f) / 3}};
    [m->e setVertexBytes:c length:sizeof(c) atIndex:0];
    [m->e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [m->e endEncoding];
}

static void showsSmall(Machine *m)
{
    [m->e setFragmentTexture:gSmall atIndex:0];
    const float x = (float)any(230), y = (float)any(150);
    draws(m, kindOf("looks", m->t->blends ? kOver : kNone), (struct Box){x, y, x + 64, y + 64}, kStrip);
    [m->e setFragmentTexture:gPattern atIndex:0];
}

#pragma mark One trap each

/// A pass into `t` whose draws `does` makes
static void passes(id<MTLCommandBuffer> b, Target *t, int has, void (^does)(Machine *m))
{
    Machine *m = [Machine new];
    m->buffer = b;
    SAY(@" | %s %d:", t->name, has);
    begins(m, [b renderCommandEncoderWithDescriptor:passOf(m, t, has)]);
    does(m);
    [m->e endEncoding];
}

static void fillsWith(Machine *m, const char *fragment, int blend, simd_float4 tint, struct Box b)
{
    m->said.tint = tint;
    draws(m, kindOf(fragment, blend), b, kStrip);
}

#define TINT(...) (simd_float4){__VA_ARGS__}
#define BOX(...) (struct Box){__VA_ARGS__}
#define AROUND BOX(18.5f, 14.5f, 280.5f, 200.5f)
/// Nearly all of the picture: something has to cover a tile, or the driver does not look; and if all is covered it does not look at the draws that cover nothing
#define NEARLY BOX(0, 0, W, H - 2)
/// What covers: its edges are at odd pixels
#define COVERS BOX(41, 31, 241, 171)

static int runsCases(FILE *out, int asked, char **names)
{
    void (^run)(NSString *, void (^)(id<MTLCommandBuffer>, NSMutableArray<void (^)(void)> *)) = ^(NSString *name, void (^does)(id<MTLCommandBuffer>, NSMutableArray<void (^)(void)> *)) {
        BOOL wanted = asked == 0;
        for (int i = 0; i < asked; i++) {
            wanted |= [name hasPrefix:@(names[i])];
        }
        if (!wanted) {
            return;
        }
        fills();
        for (int picture = 0; picture < 2; picture++) { // the first one before anybody has sampled the pictures, and the second after
            @autoreleasepool {
                uint64_t before[3], after[3];
                counted(before);
                gWhat = [NSMutableString string];
                NSMutableArray<void (^)(void)> *late = [NSMutableArray array];
                id<MTLCommandBuffer> b = [gQueue commandBuffer];
                does(b, late);
                for (void (^one)(void) in late) {
                    one();
                }
                [b commit];
                [b waitUntilCompleted];
                counted(after);
                tells(out, [name stringByAppendingFormat:@".%d", picture], b.error);
                fprintf(stderr, "unseen: %s.%d: %llu left out, %llu cut\n", name.UTF8String, picture, after[0] - before[0], after[1] - before[1]);
            }
        }
    };
    Target *const screen = gTargets[0], *const twin = gTargets[1], *const plain = gTargets[2];
    // A function that goes by its square of four: one of the two pixels is cut off by a window whose edge is odd. What it finds there is what the draw itself has put there through the window before, or nothing at all
    for (int i = 0; i < 4; i++) {
        const char *const what = (const char *[]){"steps", "mean", "across", "helped"}[i];
        run([NSString stringWithFormat:@"square-%s", what], ^(id<MTLCommandBuffer> b, NSMutableArray *late) {
            passes(b, screen, kPlain, ^(Machine *m) {
                fillsWith(m, "looks", kNone, TINT(1, 1, 1, 1), NEARLY);
                fillsWith(m, what, kNone, TINT(0.2f, 0.4f, 0.6f, 1), AROUND);
            });
            passes(b, screen, kPlain, ^(Machine *m) { fillsWith(m, "plain", kNone, TINT(0.9f, 0.4f, 0.1f, 1), COVERS); });
        });
        // The same with a window of its own that ends in the middle of a square: beside it is what a draw below has left, which is covered there
        run([NSString stringWithFormat:@"window-%s", what], ^(id<MTLCommandBuffer> b, NSMutableArray *late) {
            passes(b, screen, kPlain, ^(Machine *m) {
                fillsWith(m, "ramp", kNone, TINT(1, 0.7f, 0.2f, 1), AROUND);
                [m->e setScissorRect:(MTLScissorRect){241, 0, W - 241, H}];
                fillsWith(m, what, kNone, TINT(0.2f, 0.4f, 0.6f, 1), BOX(100, 20, 290, 210));
            });
            passes(b, screen, kPlain, ^(Machine *m) { fillsWith(m, "plain", kNone, TINT(0.9f, 0.4f, 0.1f, 1), COVERS); });
        });
        // And in one pass: only one that does not read the tile, as nothing covers after one that does
        run([NSString stringWithFormat:@"alone-%s", what], ^(id<MTLCommandBuffer> b, NSMutableArray *late) {
            passes(b, screen, kPlain, ^(Machine *m) {
                fillsWith(m, what, kOver, TINT(0.2f, 0.4f, 0.6f, 0.5f), AROUND);
                fillsWith(m, "plain", kNone, TINT(0.9f, 0.4f, 0.1f, 1), COVERS);
            });
        });
    }
    // Edges in all places of a pixel, of what covers and of what lies below; turned by next to nothing; and with a large w. (Each covers a tile, or nobody looks.)
    for (int i = 0; i < 3 * 64; i += 4) {
        const int how = i / 64;
        run([NSString stringWithFormat:@"%@-%d", @[@"edges", @"edges-turned", @"edges-large"][how], i % 64], ^(id<MTLCommandBuffer> b, NSMutableArray *late) {
            passes(b, screen, kPlain, ^(Machine *m) {
                for (int k = 0; k < 4; k++) {
                    const float at = (float)(i % 64 + k) / 64, x = 2 + 74 * (float)k, y = 4;
                    fillsWith(m, "ramp", kOver, TINT(0.5f, 0.3f, 0.2f, 0.6f), BOX(x + 1 - at, y + 1 - at, x + 69 + at, y + 200 + at));
                    m->angle = how == 1 ? 0.0002f * (float)(i % 64 - 32) : 0, m->said.w = how == 2 ? 1000 : 1;
                    fillsWith(m, "plain", kNone, TINT(0.1f, 0.6f, (float)k / 4, 1), BOX(x + at, y + at, x + 68 + at, y + 199 - at));
                    m->angle = 0, m->said.w = 1;
                }
            });
        });
    }
    // All kinds of pictures and of masks: what covers leaves a channel, or one that the format has not; and what comes after asks for the alpha that is there
    for (NSUInteger i = 0; i < 4 * gTargets.count; i++) {
        Target *const t = gTargets[i / 4];
        const BOOL passed = i & 1;
        run([[NSString stringWithFormat:@"masks-%s-%lu", t->name, (unsigned long)i % 4] stringByReplacingOccurrencesOfString:@" " withString:@"_"], ^(id<MTLCommandBuffer> b, NSMutableArray *late) {
            void (^does)(Machine *, BOOL, BOOL) = ^(Machine *m, BOOL under, BOOL over) {
                for (int n = 0; n < 8 && under; n++) {
                    const float x = 74 * (float)(n % 4) + 2, y = 108 * (float)(n / 4) + 2;
                    fillsWith(m, "plain", kNone, TINT(0.75f, 0.25f, 0.5f, 0.3f), BOX(x, y, x + 70, y + 104));
                }
                for (int n = 0; n < 8 && over; n++) {
                    const float x = 74 * (float)(n % 4) + 2, y = 108 * (float)(n / 4) + 2;
                    m->said.tint = TINT(0.125f, 0.875f, 0.375f, 0.8f);
                    struct Kind k = kindOf("plain", kNone);
                    k.mask = t->masks ? (MTLColorWriteMask)(15 - n - (i & 2) * 4) : kAllChannels;
                    draws(m, k, BOX(x + 1, y + 1, x + 69, y + 103), kStrip);
                }
                for (int n = 0; n < 8 && over; n++) {
                    const float x = 74 * (float)(n % 4) + 2, y = 108 * (float)(n / 4) + 2;
                    if (t->blends) {
                        fillsWith(m, "plain", kByThere, TINT(1, 0.9f, 0.8f, 0.7f), BOX(x + 10, y + 10, x + 30, y + 80));
                    }
                    fillsWith(m, "alphas", kNone, TINT(1, 1, 1, 1), BOX(x + 40, y + 10, x + 60, y + 80));
                }
            };
            if (passed) {
                passes(b, t, kPlain, ^(Machine *m) { does(m, YES, NO); });
            }
            passes(b, t, kPlain, ^(Machine *m) { does(m, !passed, YES); });
        });
    }
    // Opaque only by its numbers
    for (int blend = 0; blend < kDual; blend++) {
        run([NSString stringWithFormat:@"numbers-%d", blend], ^(id<MTLCommandBuffer> b, NSMutableArray *late) {
            for (int i = 0; i < 2; i++) {
                passes(b, i ? gTargets[3] : screen, kPlain, ^(Machine *m) {
                    fillsWith(m, "plain", kNone, TINT(0.4f, 0.3f, 0.9f, 0.6f), NEARLY);
                    for (int k = 0; k < 4; k++) {
                        const float x = 74 * (float)k + 2, alpha = (float[]){1, 0.9999f, 254.4f / 255, 0.998f}[k];
                        fillsWith(m, "plain", kNone, k == 3 ? TINT(INFINITY, -INFINITY, 5, 1) : TINT(0.9f, 0.1f, 0.6f, 0.3f), BOX(x, 4, x + 70, 200));
                        fillsWith(m, "plain", blend, TINT(0.3f, 0.2f, 0.7f, alpha), BOX(x + 1, 5, x + 69, 199));
                    }
                });
            }
        });
    }
    // Corners that are others when the job runs than when it was encoded: the program changes them; a blit in the same command buffer; the program again, while the command buffer waits for it
    for (int how = 0; how < 4; how++) {
        run(@[@"later-program", @"later-blit", @"later-waits", @"later-below"][how], ^(id<MTLCommandBuffer> b, NSMutableArray *late) {
            const NSUInteger at = room(1024), new = room(1024);
            const Corner first[4] = {{41, 31, 0, 0}, {241, 31, 1, 0}, {41, 171, 0, 1}, {241, 171, 1, 1}}, then[4] = {{61, 51, 0, 0}, {141, 51, 1, 0}, {61, 121, 0, 1}, {141, 121, 1, 1}};
            memcpy((uint8_t *)gCorners.contents + at, first, sizeof(first));
            memcpy((uint8_t *)gCorners.contents + new, then, sizeof(then));
            void (^quad)(Machine *, const char *, int) = ^(Machine *m, const char *fragment, int blend) {
                m->said.tint = blend != kNone ? TINT(0.3f, 0.1f, 0.4f, 0.5f) : TINT(0.2f, 0.9f, 0.5f, 1);
                [m->e setRenderPipelineState:pipelineOf(m, kindOf(fragment, blend))];
                [m->e setVertexBuffer:gCorners offset:at atIndex:0];
                [m->e setVertexBytes:&m->said length:sizeof(m->said) atIndex:1];
                [m->e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
            };
            void (^under)(void) = ^{
                passes(b, screen, kPlain, ^(Machine *m) {
                    if (how == 3) {
                        quad(m, "ramp", kOver);
                    } else {
                        fillsWith(m, "ramp", kOver, TINT(0.5f, 0.3f, 0.2f, 0.6f), BOX(50, 40, 230, 160));
                    }
                });
            };
            if (how == 1) {
                id<MTLBlitCommandEncoder> c = [b blitCommandEncoder];
                [c copyFromBuffer:gCorners sourceOffset:new toBuffer:gCorners destinationOffset:at size:sizeof(then)];
                [c endEncoding];
            } else if (how != 2) {
                [late addObject:^{ memcpy((uint8_t *)gCorners.contents + at, (uint8_t *)gCorners.contents + new, 4 * sizeof(Corner)); }];
            }
            under();
            if (how == 2) {
                static MTLSharedEventListener *listener;
                listener = listener ?: [[MTLSharedEventListener alloc] initWithDispatchQueue:dispatch_queue_create("corners", NULL)];
                id<MTLSharedEvent> event = [gDevice newSharedEvent];
                [event notifyListener:listener atValue:1 block:^(id<MTLSharedEvent> e, uint64_t value) {
                    [screen->texture getBytes:gTaken.contents bytesPerRow:W * 4 fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0]; // what is there between the two
                    memcpy((uint8_t *)gCorners.contents + at, (uint8_t *)gCorners.contents + new, 4 * sizeof(Corner));
                    e.signaledValue = 2;
                }];
                [b encodeSignalEvent:event value:1];
                [b encodeWaitForEvent:event value:2];
            }
            passes(b, screen, kPlain, ^(Machine *m) {
                if (how == 3) {
                    fillsWith(m, "plain", kNone, TINT(0.5f, 0.3f, 0.2f, 1), BOX(45, 35, 230, 160));
                } else {
                    quad(m, "plain", kNone);
                }
            });
        });
    }
    // Somebody else than an ordinary draw takes the first colour, before it is covered, into the second one, which stays: a mesh, a patch, a list, a function of tiles, a part of a parallel pass
    for (int how = 0; how < 6; how++) {
        run([NSString stringWithFormat:@"keeper-%d", how], ^(id<MTLCommandBuffer> b, NSMutableArray *late) {
            MTLRenderPassDescriptor *p;
            Machine *m = [Machine new];
            m->buffer = b;
            p = passOf(m, screen, kSecond | kStored);
            id<MTLParallelRenderCommandEncoder> parts = how == 5 ? [b parallelRenderCommandEncoderWithDescriptor:p] : nil;
            begins(m, parts != nil ? [parts renderCommandEncoder] : [b renderCommandEncoderWithDescriptor:p]);
            fillsWith(m, "ramp", kNone, TINT(0.5f, 0.3f, 0.2f, 1), AROUND);
            if (how == 5) {
                [m->e endEncoding];
                begins(m, [parts renderCommandEncoder]);
            }
            if (how == 4) {
                id<MTLRenderPipelineState> tiles = tilesOf(m, "tileKeeps");
                [m->e setRenderPipelineState:tiles];
                [m->e dispatchThreadsPerTile:MTLSizeMake(m->e.tileWidth, m->e.tileHeight, 1)];
            } else {
                draws(m, kindOf("keeps", kNone), BOX(30, 20, 260, 190), (enum How[]){kMeshHow, kPatchHow, kListed, kDots, kStrip, kStrip}[how]);
            }
            if (how == 5) {
                [m->e endEncoding];
                begins(m, [parts renderCommandEncoder]);
            }
            fillsWith(m, "plain", kNone, TINT(0.9f, 0.4f, 0.1f, 1), COVERS);
            [m->e endEncoding];
            [parts endEncoding];
        });
    }
    // Between the two passes somebody reads the picture, and not as a texture that is set: as the buffer below it, by an address, by a number in an argument buffer; with a fence, as a program does that tracks by itself
    for (int how = 0; how < 3; how++) {
        run(@[@"below-buffer", @"below-address", @"below-number"][how], ^(id<MTLCommandBuffer> b, NSMutableArray *late) {
            Target *const t = how == 2 ? plain : gTargets[7];
            const uint32_t row = (W * 4 + 255) / 256 * 64;
            passes(b, t, kPlain, ^(Machine *m) {
                fillsWith(m, "plain", kNone, TINT(0.4f, 0.3f, 0.9f, 0.6f), NEARLY);
                fillsWith(m, "ramp", kOver, TINT(0.9f, 0.8f, 0.7f, 0.5f), AROUND);
            });
            Machine *m = [Machine new];
            Target *small = target("small", gSmall, nil, 0, 0, 4);
            begins(m, [b renderCommandEncoderWithDescriptor:passOf(m, small, kPlain)]);
            const NSUInteger at = room(256);
            if (how == 0) {
                [m->e setFragmentBuffer:gLinear offset:0 atIndex:4];
            } else {
                const uint64_t address = gLinear.gpuAddress;
                const MTLResourceID number = plain->texture.gpuResourceID;
                memcpy((uint8_t *)gCorners.contents + at, how == 1 ? (const void *)&address : (const void *)&number, 8);
                [m->e setFragmentBuffer:gCorners offset:at atIndex:4];
                [m->e useResource:how == 1 ? (id<MTLResource>)gLinear : plain->texture usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
            }
            [m->e setFragmentBytes:&row length:sizeof(row) atIndex:5];
            fillsWith(m, how == 0 ? "asBuffer" : how == 1 ? "byAddress" : "byNumber", kNone, TINT(1, 1, 1, 1), BOX(0, 0, W, H));
            [m->e endEncoding];
            passes(b, t, kPlain, ^(Machine *n) { fillsWith(n, "plain", kNone, TINT(0.9f, 0.4f, 0.1f, 1), COVERS); });
        });
    }
    // Passes that draw into less than the picture, an odd number of pixels, and what covers reaches past them
    run(@"smaller", ^(id<MTLCommandBuffer> b, NSMutableArray *late) {
        for (int i = 0; i < 4; i++) {
            Machine *m = [Machine new];
            MTLRenderPassDescriptor *p = passOf(m, i < 2 ? screen : gTargets[3], kPlain);
            p.renderTargetWidth = i == 3 ? 0 : 261, p.renderTargetHeight = i == 3 ? 0 : 197;
            begins(m, [b renderCommandEncoderWithDescriptor:p]);
            [m->e setViewport:(MTLViewport){0, 0, W, H, 0, 1}];
            if (i % 2 == 0) {
                fillsWith(m, "plain", kNone, TINT(0.4f, 0.3f, 0.9f, 0.6f), BOX(0, 0, W, 190));
                fillsWith(m, "ramp", kOver, TINT(0.9f, 0.8f, 0.7f, 0.5f), AROUND);
            }
            if (i != 0) {
                fillsWith(m, "plain", kNone, TINT(0.9f, 0.4f, 0.1f, 1), BOX(41, 31, W, H));
            }
            [m->e endEncoding];
        }
    });
    // More draws that are cut than a job has room for, and a covered one with instances of its own
    run(@"many", ^(id<MTLCommandBuffer> b, NSMutableArray *late) {
        passes(b, screen, kPlain, ^(Machine *m) {
            for (int i = 0; i < 60; i++) {
                fillsWith(m, i % 3 ? "ramp" : "plain", i % 4 ? kOver : kNone, TINT((float)i / 60, 0.5f, 1 - (float)i / 60, i % 4 ? 0.3f : 1), BOX(2 + (float)(i % 7), 3 + (float)(i % 5), 290 - (float)(i % 6), 210 - (float)(i % 9)));
            }
            fillsWith(m, "plain", kNone, TINT(0.9f, 0.4f, 0.1f, 1), COVERS);
        });
    });
    // Two textures over one surface, which are drawn into in turn, and one that is seen through a view with sRGB's curve
    run(@"twins", ^(id<MTLCommandBuffer> b, NSMutableArray *late) {
        for (int i = 0; i < 4; i++) {
            Target *const into = i % 2 ? twin : screen, *const other = i % 2 ? gTargets[4] : plain;
            for (int k = 0; k < 2; k++) {
                passes(b, k ? other : into, kPlain, ^(Machine *m) {
                    fillsWith(m, "ramp", kOver, TINT(0.3f, 0.2f * (float)i, 0.5f, 0.7f), AROUND);
                    fillsWith(m, "plain", kNone, TINT(0.3f, 0.2f * (float)i, 0.1f, 1), BOX(40 + 20 * (float)i, 30, 241, 171));
                });
            }
            looksAt(b, i % 2 ? screen : plain);
        }
    });
    // The sides of triangles alone, below what covers them, and through windows
    run(@"sides", ^(id<MTLCommandBuffer> b, NSMutableArray *late) {
        passes(b, screen, kPlain, ^(Machine *m) {
            for (int i = 0; i < 9; i++) {
                [m->e setTriangleFillMode:MTLTriangleFillModeLines];
                m->angle = 0.1f * (float)i;
                fillsWith(m, "ramp", kOver, TINT(0.9f, 0.8f, 0.7f, 0.5f), BOX(20 + 9 * (float)i, 20, 270 - 9 * (float)i, 200));
                [m->e setTriangleFillMode:MTLTriangleFillModeFill];
                m->angle = 0;
                fillsWith(m, "plain", kNone, TINT(0.1f, 0.1f * (float)i, 0.3f, 1), BOX(60 + 5 * (float)i, 40, 200 + 3 * (float)i, 160));
            }
        });
    });
    // What covers is cut by a distance of its own function
    run(@"distance", ^(id<MTLCommandBuffer> b, NSMutableArray *late) {
        passes(b, screen, kPlain, ^(Machine *m) {
            fillsWith(m, "ramp", kOver, TINT(0.9f, 0.8f, 0.7f, 0.5f), AROUND);
            m->said.tint = TINT(0.1f, 0.7f, 0.3f, 1);
            draws(m, kindOf("plain", kNone), COVERS, kWithCut);
        });
    });
    return 0;
}

#pragma mark At random

static float place(uint32_t most)
{
    const float whole = (float)any(most);
    switch (any(6)) {
    case 0: return whole + 0.5f;
    case 1: return whole + (float)any(64) / 64;
    case 2: return whole + 0.5f + ((float)any(9) - 4) / 64;
    case 3: return whole + (float)any(1000) / 1000;
    default: return whole;
    }
}

static struct Box boxAtRandom(void)
{
    static struct Box last = {20, 20, 280, 200};
    struct Box b;
    if (one(3)) { // the same as before, a little more or less on each side
        const float by = (float)any(5) / 2 - 1;
        b = (struct Box){last.x - by, last.y - by, last.right + by, last.bottom + by};
        if (one(3)) {
            b.x += (float)any(7) - 3, b.bottom += (float)any(7) - 3;
        }
    } else if (one(3)) {
        b = (struct Box){place(30), place(30), W - place(30), H - place(30)};
    } else if (one(8)) {
        b = (struct Box){0, 0, W, H};
    } else {
        const float x = place(W), y = place(H), right = place(W), bottom = place(H);
        b = (struct Box){MIN(x, right), MIN(y, bottom), MAX(x, right) + 5, MAX(y, bottom) + 5};
    }
    last = b;
    return b;
}

static void changes(Machine *m)
{
    id<MTLRenderCommandEncoder> e = m->e;
    switch (any(13)) {
    case 0: {
        const NSUInteger x = any(W / 2), y = any(H / 2);
        const MTLScissorRect r = one(2) ? (MTLScissorRect){0, 0, W, H} : (MTLScissorRect){x, y, 1 + any((uint32_t)(W - x)), 1 + any((uint32_t)(H - y))};
        [e setScissorRect:r];
        SAY(@" scissor(%lu %lu %lu %lu)", (unsigned long)r.x, (unsigned long)r.y, (unsigned long)r.width, (unsigned long)r.height);
        break;
    }
    case 1: {
        const MTLViewport v = one(2) ? (MTLViewport){0, 0, W, H, 0, 1} : one(3) ? (MTLViewport){0, H, W, -(double)H, 0, 1} : one(2) ? (MTLViewport){any(20), any(20), W - any(30), H - any(30), 0, one(3) ? 0.5 : 1}
            : (MTLViewport){(double)any(80) / 8 - 5, (double)any(80) / 8 - 5, W + (double)any(80) / 8, H - (double)any(80) / 8, 0, 1};
        [e setViewport:v];
        SAY(@" viewport(%g %g %g %g %g)", v.originX, v.originY, v.width, v.height, v.zfar);
        break;
    }
    case 2: [e setCullMode:one(2) ? MTLCullModeNone : (MTLCullMode)(1 + any(2))]; SAY(@" cull"); break;
    case 3: [e setFrontFacingWinding:(MTLWinding)any(2)]; break;
    case 4: { // (the V3D in software draws no lines whose depths are moved)
        const BOOL sides = one(5);
        [e setTriangleFillMode:sides ? MTLTriangleFillModeLines : MTLTriangleFillModeFill];
        [e setDepthBias:0 slopeScale:0 clamp:0];
        m->sides = sides;
        SAY(@" fillmode%d", sides);
        break;
    }
    case 5: [e setBlendColorRed:(float)any(5) / 4 green:(float)any(5) / 4 blue:(float)any(5) / 4 alpha:(float)any(5) / 4]; break;
    case 6: [e setDepthStencilState:gTests[one(3) ? any(6) : 0]]; [e setStencilReferenceValue:any(3)]; SAY(@" tests"); break;
    case 7: [e setDepthClipMode:(MTLDepthClipMode)any(2)]; break;
    case 8: if (one(3) && !m->sides) { [e setDepthBias:(float)any(2) slopeScale:0 clamp:0]; } break;
    case 9: {
        m->angle = one(3) ? ((float)any(200) - 100) / 300 : 0, m->said.w = one(3) ? 0.3f + (float)any(30) / 10 : 1, m->said.depth = one(8) ? 1.2f : (float)any(11) / 10;
        SAY(@" turn %g depth%g w%g", m->angle, m->said.depth, m->said.w);
        break;
    }
    case 10: if ((m->has & kCounting) != 0) { const uint32_t at = any(16); [e setVisibilityResultMode:(MTLVisibilityResultMode)any(3) offset:8 * at + 128 * any(4)]; SAY(@" counting"); } break;
    default: break;
    }
    const float alpha = (float[]){1, 1, 1, 0.9999f, 254.7f / 255, 0.5f, 0, 0.25f}[any(8)];
    m->said.tint = (simd_float4){(float)any(64) / 63, (float)any(64) / 63, (float)any(64) / 63, alpha};
}

static void drawsAtRandom(Machine *m)
{
    static const char *const firsts[] = {"plain", "ramp", "slopes", "placed", "looks", "drops", "masks", "turns", "alphas", "twice", "deep"}, *const seconds[] = {"plain", "pair", "behind", "keeps", "brings", "swaps", "turns"},
        *const quads[] = {"steps", "mean", "across", "helped"};
    struct Kind k = kindOf("plain", kNone);
    if (one(2)) {
        k.fragment = (m->has & kSecond) != 0 && one(2) ? seconds[any(7)] : one(60) ? (one(2) ? "tells" : "notes") : gQuads && one(4) ? quads[any(4)] : firsts[any((m->has & kDepth) != 0 ? 11 : 10)];
    }
    const BOOL second = strcmp(k.fragment, "behind") == 0 || strcmp(k.fragment, "keeps") == 0;
    if (strcmp(k.fragment, "twice") == 0) {
        k.blend = m->t->blends ? kDual : kNone;
        k.fragment = m->t->blends ? k.fragment : "plain";
    } else if (m->t->blends && !second && one(2)) {
        k.blend = one(2) ? kOver : (int)any(kDual);
    }
    if (one(8) && m->t->masks && !second) {
        k.mask = any(16);
    }
    enum How how = one(3) ? (enum How)any(kHows) : (enum How[]){kStrip, kTriangles, kIndexed, kBased, kBytes, kByNumber, kOneTriangle, kNine, kSoup}[any(9)];
    if ((m->has & kLayered) != 0) {
        how = one(3) ? kCopies : one(2) ? kStrip : kTriangles;
        k.fragment = "plain";
        m->said.layer = any(2);
    }
    if (how == kDots || how == kWithCut || how == kPatchHow) {
        k.fragment = strcmp(k.fragment, "placed") == 0 ? "plain" : k.fragment;
    }
    if (how == kMeshHow || how == kPatchHow || how == kListed) {
        how = one(3) ? how : kStrip;
        k.blend = k.blend == kDual ? kNone : k.blend;
        k.fragment = strcmp(k.fragment, "twice") == 0 ? "plain" : k.fragment;
    }
    const struct Box b = boxAtRandom();
    draws(m, k, b, how);
    if (one(6) && how == kStrip) { // the same again with nothing told, but beside it
        struct Box c = {b.x + 7, b.y + 3, b.right + 9, b.bottom - 8};
        const Corner more[4] = {{c.x, c.y, 0, 0}, {c.right, c.y, 1, 0}, {c.x, c.bottom, 0, 1}, {c.right, c.bottom, 1, 1}};
        const NSUInteger at = room(1024);
        memcpy((uint8_t *)gCorners.contents + at, more, sizeof(more));
        [m->e setVertexBufferOffset:at atIndex:0];
        [m->e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
        SAY(@" and again");
    }
}

/// Behind a barrier the left half of the picture gets what is in the right one; and behind another one all goes on
static void readsItself(Machine *m)
{
    [m->e memoryBarrierWithScope:MTLBarrierScopeRenderTargets afterStages:MTLRenderStageFragment beforeStages:MTLRenderStageFragment];
    [m->e setFragmentTexture:m->t->seen atIndex:2];
    [m->e setViewport:(MTLViewport){0, 0, W, H, 0, 1}];
    [m->e setScissorRect:(MTLScissorRect){0, 0, W / 2, H}];
    SAY(@" barrier");
    draws(m, kindOf("beside", kNone), boxAtRandom(), kStrip);
    [m->e memoryBarrierWithScope:MTLBarrierScopeRenderTargets afterStages:MTLRenderStageFragment beforeStages:MTLRenderStageFragment];
    [m->e setFragmentTexture:nil atIndex:2];
    [m->e setScissorRect:(MTLScissorRect){0, 0, W, H}];
}

static void encodes(Machine *m, uint32_t many)
{
    for (uint32_t i = 0; i < many; i++) {
        for (uint32_t k = any(3); k > 0; k--) {
            changes(m);
        }
        if (one(40) && (m->has & (kSecond | kLayered | kCounting | kDepth)) == 0) {
            readsItself(m);
        } else if (one(40) && (m->has & (kDepth | kLayered)) == 0 && m->t->bytes == 4) {
            id<MTLRenderPipelineState> tiles = tilesOf(m, (m->has & kSecond) != 0 ? "tileKeeps" : "tileTurns");
            if (tiles != nil) {
                SAY(@" tiles");
                [m->e setRenderPipelineState:tiles];
                [m->e dispatchThreadsPerTile:MTLSizeMake(m->e.tileWidth, m->e.tileHeight, 1)];
            }
        } else if (one(30)) {
            SAY(@" barrier of buffers");
            [m->e memoryBarrierWithScope:MTLBarrierScopeBuffers afterStages:MTLRenderStageFragment beforeStages:MTLRenderStageVertex];
        } else {
            drawsAtRandom(m);
        }
    }
}

static void frame(id<MTLCommandBuffer> b, NSMutableArray<void (^)(void)> *late)
{
    Target *const t = one(3) ? gTargets[any((uint32_t)gTargets.count)] : gTargets[any(4)], *const twin = t == gTargets[0] ? gTargets[1] : t == gTargets[2] ? gTargets[4] : t;
    SAY(@" into %s", t->name);
    const uint32_t passes = 1 + any(6);
    const BOOL second = one(4);
    id<MTLSharedEvent> event = nil;
    for (uint32_t i = 0; i < passes; i++) {
        const int has = (second && !one(3) ? kSecond | (one(3) ? kStored : 0) : 0) | (one(10) ? kDepth : 0) | (one(12) ? kClears : 0) | (one(12) ? kCounting : 0);
        Machine *m = [Machine new];
        m->buffer = b;
        const NSUInteger from = gUsed;
        gPointed = NO;
        id<MTLComputeCommandEncoder> before = nil;
        simd_float4 by = {(float)any(9) - 4, (float)any(9) - 4, 0, 0};
        if (one(10)) { // a kernel moves the corners that the pass goes by, which are only written below
            before = [b computeCommandEncoder];
            [before setComputePipelineState:gMoves];
            [before setBuffer:gCorners offset:0 atIndex:0];
            [before setBytes:&by length:sizeof(by) atIndex:1];
        }
        const uint32_t many = one(12) ? 50 + any(40) : 1 + any(9);
        if (before != nil) {
            // (what it moves has to be said before the pass is encoded: a rectangle of its own, that everybody below may lie under)
            const NSUInteger at = room(1024);
            const struct Box c = boxAtRandom();
            const Corner four[4] = {{c.x, c.y, 0, 0}, {c.right, c.y, 1, 0}, {c.x, c.bottom, 0, 1}, {c.right, c.bottom, 1, 1}};
            memcpy((uint8_t *)gCorners.contents + at, four, sizeof(four));
            [before setBufferOffset:at atIndex:0];
            [before dispatchThreads:MTLSizeMake(4, 1, 1) threadsPerThreadgroup:MTLSizeMake(4, 1, 1)];
            [before endEncoding];
            Target *const into = one(3) ? twin : t;
            begins(m, [b renderCommandEncoderWithDescriptor:passOf(m, into, has)]);
            SAY(@" | %s %d, moved by (%g %g):", into->name, has, by.x, by.y);
            encodes(m, any(4));
            struct Kind k = kindOf("plain", kNone);
            k.vertex = "lists";
            [m->e setRenderPipelineState:pipelineOf(m, k)];
            [m->e setVertexBuffer:gCorners offset:at atIndex:0];
            [m->e setVertexBytes:&m->said length:sizeof(m->said) atIndex:1];
            [m->e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
            SAY(@" moved(%g %g %g %g)", c.x, c.y, c.right, c.bottom);
            encodes(m, any(4));
            [m->e endEncoding];
        } else if (one(12)) {
            id<MTLParallelRenderCommandEncoder> p = [b parallelRenderCommandEncoderWithDescriptor:passOf(m, t, has)];
            id<MTLRenderCommandEncoder> parts[2] = {[p renderCommandEncoder], [p renderCommandEncoder]};
            for (int k = 1; k >= 0; k--) {
                begins(m, parts[k]);
                SAY(@" | part %d of %s %d:", k, t->name, has);
                for (uint32_t n = 1 + any(4); n > 0; n--) {
                    changes(m);
                    drawsAtRandom(m);
                }
                [parts[k] endEncoding];
            }
            [p endEncoding];
        } else if (one(30)) {
            Target *layers = target("layers", gLayers, nil, 0, 0, 4);
            begins(m, [b renderCommandEncoderWithDescriptor:passOf(m, layers, kLayered)]);
            SAY(@" | layers:");
            encodes(m, many % 10);
            [m->e endEncoding];
        } else {
            Target *const into = one(4) ? twin : t;
            begins(m, [b renderCommandEncoderWithDescriptor:passOf(m, into, has)]);
            SAY(@" | %s %d:", into->name, has);
            if (one(4)) {
                showsSmall(m);
            }
            encodes(m, many);
            [m->e endEncoding];
        }
        if (one(8)) { // the program changes corners after they were encoded, and before the command buffer is committed
            const NSUInteger to = gUsed, more = 1 + any(4);
            const float x = (float)any(40) - 20;
            SAY(@" (later by %g)", x);
            if (to > from && !gPointed) {
                [late addObject:^{
                    for (NSUInteger at = from; at < to; at += 1024 * more) {
                        for (int k = 0; k < 4; k++) {
                            ((Corner *)((uint8_t *)gCorners.contents + at))[k].x += x;
                        }
                    }
                }];
            }
        }
        switch (any(9)) {
        case 0: case 1: case 2: looksAt(b, one(3) ? twin : t); break;
        case 3: {
            id<MTLBlitCommandEncoder> c = [b blitCommandEncoder];
            [c copyFromTexture:t->texture sourceSlice:t->slice sourceLevel:t->level sourceOrigin:MTLOriginMake(10, 10, 0) sourceSize:MTLSizeMake(250, 190, 1) toBuffer:gTaken destinationOffset:0 destinationBytesPerRow:256 * t->bytes
                destinationBytesPerImage:256 * t->bytes * 190];
            [c endEncoding];
            SAY(@" | copied");
            break;
        }
        case 4: {
            id<MTLComputeCommandEncoder> c = [b computeCommandEncoder];
            [c setComputePipelineState:gShrinks];
            [c setTexture:t->seen atIndex:0];
            [c setTexture:gSmall atIndex:1];
            [c dispatchThreads:MTLSizeMake(64, 64, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
            [c endEncoding];
            SAY(@" | shrunk");
            break;
        }
        case 5:
            if (one(3)) {
                event = event ?: [gDevice newSharedEvent];
                [b encodeSignalEvent:event value:i + 1];
                [b encodeWaitForEvent:event value:i + 1];
                SAY(@" | event");
            }
            break;
        default: break;
        }
    }
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        NSError *error = nil;
        gDevice = MTLCreateSystemDefaultDevice();
        gLibrary = argc > 3 ? [gDevice newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error] : nil;
        FILE *out = gLibrary != nil ? fopen(argv[2], "w") : NULL;
        const BOOL random = argc > 5 && strcmp(argv[3], "random") == 0;
        if (out == NULL || (!random && strcmp(argv[3], "cases") != 0)) {
            fprintf(stderr, "unseen: %s\n", error.localizedDescription.UTF8String ?: "unseen <functions> <what comes out> random <seed> <how many> [quads], or cases [<name>...]");
            return 2;
        }
        makes();
        uint64_t told[3];
        if (!random) {
            const int code = runsCases(out, argc - 4, argv + 4);
            fclose(out);
            return code;
        }
        gQuads = argc > 6;
        const char *alone = getenv("UNSEENONE");
        const int many = atoi(argv[5]);
        for (int n = alone != NULL ? atoi(alone) / 4 * 4 : 0; n < many && (alone == NULL || n <= atoi(alone)); n++) {
            @autoreleasepool {
                gState = (strtoull(argv[4], NULL, 0) + 1) * 0x9e3779b97f4a7c15u ^ (uint64_t)(n + 1) * 0xd1342543de82ef95u;
                any(2), any(2), any(2);
                gWhat = [NSMutableString string];
                if (n % 4 == 0) {
                    fills();
                }
                NSMutableArray<void (^)(void)> *late = [NSMutableArray array];
                id<MTLCommandBuffer> b = [gQueue commandBuffer];
                frame(b, late);
                for (void (^does)(void) in late) {
                    does();
                }
                [b commit];
                [b waitUntilCompleted];
                tells(out, [NSString stringWithFormat:@"%d", n], b.error);
            }
        }
        counted(told);
        fprintf(stderr, "unseen: %d command buffers: %llu draws left out, %llu drawn around what covers them, %llu pixels less\n", many, told[0], told[1], told[2]);
        fclose(out);
        return 0;
    }
}
