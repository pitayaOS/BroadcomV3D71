// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  scenes.m
//
//  scenes --system <folder>: small scenes with the features of a render pass, drawn by this Mac's GPU; every picture they store
//  into <folder>/<scene>.<picture>.raw, line after line, and the list of scenes into <folder>/scenes.txt. They are what the Pi's
//  GPU has to draw.
//
//  scenes <plug-in bundle> <folder>: the same scenes with the plug-in, without a kext. Nothing is drawn; each scene's job is
//  written into <folder>/job-<n>.txt in the scenes' order (V3DLISTS), for tools/gpu-linux.py to run on a Pi under Linux. With
//  V3DBASE the job's memory is counted from where Linux has the buffer.
//
//  tools/linux-gpu.sh does both, runs the jobs on a Pi and compares.
//

#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <IOSurface/IOSurface.h>
#import <mach/mach.h>
#import <mach/mach_vm.h>
#import "BroadcomV3D71Interface.h"
#include "../BroadcomV3D71MTLDriver/BroadcomV3D71Tessellation.c" // for the stand-in of tessellationScenes()

@interface MTLRenderPipelineDescriptor (WhatOpenGLSets)
@property (nonatomic, getter=isLogicOperationEnabled) BOOL logicOperationEnabled;
@property (nonatomic) NSUInteger logicOperation;
@property (nonatomic) NSInteger colorAttachmentMappingState;
@property (nonatomic) uint64_t sampleMask;
@property (nonatomic) float sampleCoverage;
@end

@interface NSObject (WhatOpenGLSets)
- (void)setProvokingVertexMode:(NSUInteger)mode;
- (void)setOpenGLModeEnabled:(BOOL)enabled;
- (void)setPointCoordYFlipEnabled:(BOOL)enabled;
@end

@interface NSObject (WhatMetalCalls)
- (id)initWithInfo:(const struct BroadcomV3D71Info *)info;
- (void)_setAcceleratorService:(id)service;
- (void)initLimits;
- (void)initFeatureQueries;
- (void)initWorkarounds;
@end

enum { kSize = 64 };

struct Vertex {
    float position[3];
    float colour[4];
};

static id<MTLDevice> gDevice;
static id<MTLLibrary> gLibrary;
static id<MTLCommandQueue> gQueue;
static const char *gFolder;
static FILE *gList;
static BOOL gSystem;
static int gFailures;
static char gName[32];
static NSUInteger gSide = kSize; // of the pictures that the scenes draw
static NSUInteger gHigh;         // not 0: they are gSide wide and so high
static NSUInteger gParts;        // not 0: scene() draws with a parallel encoder of so many parts, and gPart says for which it asks
static NSUInteger gPart;
static void (^gBefore)(id<MTLCommandBuffer>); // what the next scene's command buffer has before its pass

static id<MTLTexture> texture(MTLPixelFormat format, NSUInteger samples, MTLTextureUsage usage)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:gSide height:gHigh ?: gSide mipmapped:NO];
    d.usage = usage | MTLTextureUsageRenderTarget;
    d.storageMode = samples > 1 || format == MTLPixelFormatDepth32Float_Stencil8 || format == MTLPixelFormatStencil8
            || format == MTLPixelFormatDepth32Float || format == MTLPixelFormatDepth16Unorm
        ? MTLStorageModePrivate : MTLStorageModeShared;
    if (samples > 1) {
        d.textureType = MTLTextureType2DMultisample;
        d.sampleCount = samples;
    }
    id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
    if (t == nil) {
        printf("scenes: FAILED: no texture of format %lu with %lu samples\n", (unsigned long)format, (unsigned long)samples);
        gFailures++;
    }
    return t;
}

static id<MTLRenderPipelineState> pipeline(NSString *fragment, const MTLPixelFormat *colours, NSUInteger count, MTLPixelFormat depth,
                                           MTLPixelFormat stencil, NSUInteger samples, void (^adjust)(MTLRenderPipelineDescriptor *))
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [gLibrary newFunctionWithName:@"scene_vertex"];
    d.fragmentFunction = fragment != nil ? [gLibrary newFunctionWithName:fragment] : nil;
    for (NSUInteger i = 0; i < count; i++) {
        d.colorAttachments[i].pixelFormat = colours[i];
    }
    d.depthAttachmentPixelFormat = depth;
    d.stencilAttachmentPixelFormat = stencil;
    d.rasterSampleCount = samples;
    MTLVertexDescriptor *v = [MTLVertexDescriptor vertexDescriptor];
    v.attributes[0].format = MTLVertexFormatFloat3;
    v.attributes[1].format = MTLVertexFormatFloat4;
    v.attributes[1].offset = 12;
    v.layouts[0].stride = sizeof(struct Vertex);
    d.vertexDescriptor = v;
    if (adjust != nil) {
        adjust(d);
    }
    NSError *error = nil;
    id<MTLRenderPipelineState> state = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
    if (state == nil) {
        printf("scenes: FAILED: no pipeline with %s: %s\n", fragment.UTF8String, error.localizedDescription.UTF8String);
        gFailures++;
    }
    return state;
}

static id<MTLBuffer> vertices(const struct Vertex *v, NSUInteger count)
{
    return [gDevice newBufferWithBytes:v length:count * sizeof(*v) options:MTLResourceStorageModeShared];
}

/// How the pixels of an attachment that is no 8-bit one are to be compared: the kind of its numbers, one for each channel in the
/// letters of Python's struct, or the bits of each from the lowest in a word of 16 or 32, or "small" for floats of 11, 11 and 10
/// bits, or "shared" for three with one exponent, in steps of the pixel; and how far apart they may be: the two GPUs' mixing of the
/// corners' colours differs by up to 1/4096
static const struct Kind {
    MTLPixelFormat format;
    NSUInteger bytes;
    const char *numbers;
} kKinds[] = {
    {MTLPixelFormatA8Unorm, 1, "B 1"}, {MTLPixelFormatR8Unorm, 1, "B 1"}, {MTLPixelFormatR8Snorm, 1, "b 1"}, {MTLPixelFormatRG8Unorm, 2, "B 1"},
    {MTLPixelFormatRG8Snorm, 2, "b 1"}, {MTLPixelFormatRGBA8Snorm, 4, "b 1"},
    {MTLPixelFormatB5G6R5Unorm, 2, "5:6:5 1"}, {MTLPixelFormatABGR4Unorm, 2, "4:4:4:4 1"}, {MTLPixelFormatA1BGR5Unorm, 2, "1:5:5:5 1"},
    {MTLPixelFormatBGR5A1Unorm, 2, "5:5:5:1 1"}, {MTLPixelFormatRGB10A2Unorm, 4, "10:10:10:2 1"}, {MTLPixelFormatBGR10A2Unorm, 4, "10:10:10:2 1"},
    {MTLPixelFormatRG11B10Float, 4, "small 0.032"}, {MTLPixelFormatR16Float, 2, "e 0.002"}, {MTLPixelFormatRG16Float, 4, "e 0.002"},
    {MTLPixelFormatR32Float, 4, "f 0.0003"}, {MTLPixelFormatRG32Float, 8, "f 0.0003"}, {MTLPixelFormatRGBA32Float, 16, "f 0.0003"},
    {MTLPixelFormatR16Unorm, 2, "H 16"}, {MTLPixelFormatRG16Unorm, 4, "H 16"}, {MTLPixelFormatRGBA16Unorm, 8, "H 16"},
    {MTLPixelFormatR16Snorm, 2, "h 16"}, {MTLPixelFormatRG16Snorm, 4, "h 16"}, {MTLPixelFormatRGBA16Snorm, 8, "h 16"},
    {MTLPixelFormatR8Uint, 1, "B 0"}, {MTLPixelFormatR8Sint, 1, "b 0"}, {MTLPixelFormatRG8Uint, 2, "B 0"}, {MTLPixelFormatRG8Sint, 2, "b 0"},
    {MTLPixelFormatRGBA8Uint, 4, "B 0"}, {MTLPixelFormatRGBA8Sint, 4, "b 0"},
    {MTLPixelFormatR16Uint, 2, "H 0"}, {MTLPixelFormatR16Sint, 2, "h 0"}, {MTLPixelFormatRG16Uint, 4, "H 0"}, {MTLPixelFormatRG16Sint, 4, "h 0"},
    {MTLPixelFormatRGBA16Uint, 8, "H 0"}, {MTLPixelFormatRGBA16Sint, 8, "h 0"},
    {MTLPixelFormatR32Uint, 4, "I 0"}, {MTLPixelFormatR32Sint, 4, "i 0"}, {MTLPixelFormatRG32Uint, 8, "I 0"}, {MTLPixelFormatRG32Sint, 8, "i 0"},
    {MTLPixelFormatDepth32Float, 4, "f 0.0003"}, {MTLPixelFormatRGBA32Uint, 16, "I 0"}, {MTLPixelFormatRGBA32Sint, 16, "i 0"}, {MTLPixelFormatRGB10A2Uint, 4, "10:10:10:2 0"},
    {MTLPixelFormatRGB9E5Float, 4, "shared 2"}, {(MTLPixelFormat)550, 4, "10:10:10:2 2"},
    {(MTLPixelFormat)551, 4, "10:10:10:2 10"}, {MTLPixelFormatBGR10_XR, 4, "10:10:10:2 2"}, {MTLPixelFormatBGR10_XR_sRGB, 4, "10:10:10:2 10"}, {MTLPixelFormatBGRA10_XR, 8, "H 128"},
    {MTLPixelFormatBGRA10_XR_sRGB, 8, "H 640"}, // (tools/planes.py says why)
};

static const struct Kind *kindOf(MTLPixelFormat format)
{
    for (size_t i = 0; i < sizeof(kKinds) / sizeof(kKinds[0]); i++) {
        if (kKinds[i].format == format) {
            return &kKinds[i];
        }
    }
    return NULL;
}

/// A scene: its pass's attachments are made by `setUp`, then `draw` draws into it; every attachment that is stored, and every
/// texture resolved into, is read back by name with the system's device; and the buffers that the functions write, "buffer<n>" of the
/// fragment functions' and "vbuffer<n>" of the vertex functions'
static void scene(const char *name, MTLRenderPassDescriptor *pass, NSDictionary<NSString *, id<MTLResource>> *readBack,
                  void (^draw)(id<MTLRenderCommandEncoder>))
{
    fprintf(gList, "%s\n", name);
    fflush(gList);
    id<MTLCommandBuffer> commands = [gQueue commandBuffer];
    if (gBefore != nil) {
        gBefore(commands);
    }
    id<MTLParallelRenderCommandEncoder> parallel = gParts != 0 ? [commands parallelRenderCommandEncoderWithDescriptor:pass] : nil;
    for (gPart = 0; gPart < MAX(gParts, (NSUInteger)1); gPart++) {
        id<MTLRenderCommandEncoder> encoder = parallel != nil ? [parallel renderCommandEncoder] : [commands renderCommandEncoderWithDescriptor:pass];
        if (encoder == nil) {
            printf("scenes: %s: FAILED: no render pass\n", name);
            gFailures++;
            return;
        }
        draw(encoder);
        [encoder endEncoding];
    }
    [parallel endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
    if (!gSystem) {
        printf("scenes: %s: a job\n", name);
        return;
    }
    if (commands.error != nil) {
        printf("scenes: %s: FAILED: %s\n", name, commands.error.localizedDescription.UTF8String);
        gFailures++;
        return;
    }
    for (NSString *named in readBack) {
        // "colour0@2:3": of a pass of several layers its layer 2, which is the texture's slice (or plane) 3; without a slice the same
        NSString *const picture = [named componentsSeparatedByString:@":"][0];
        const NSUInteger slice = (NSUInteger)[[named componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"@:"]].lastObject
            integerValue] * ([named containsString:@"@"] ? 1 : 0);
        id<MTLTexture> t = (id<MTLTexture>)readBack[named];
        if ([(id)t conformsToProtocol:@protocol(MTLBuffer)]) {
            id<MTLBuffer> b = (id<MTLBuffer>)t;
            [[NSData dataWithBytes:b.contents length:b.length] writeToFile:[NSString stringWithFormat:@"%s/%s.%@.raw", gFolder, name, picture] atomically:YES];
            [@"I 0" writeToFile:[NSString stringWithFormat:@"%s/%s.%@.raw.numbers", gFolder, name, picture] atomically:YES
                       encoding:NSUTF8StringEncoding error:NULL];
            continue;
        }
        if ([picture isEqual:@"image100"]) { // what a draw's vertex function wrote, of a size of its own: RGBA32Uint alone
            NSMutableData *all = [NSMutableData dataWithLength:t.width * t.height * 16];
            [t getBytes:all.mutableBytes bytesPerRow:t.width * 16 fromRegion:MTLRegionMake2D(0, 0, t.width, t.height) mipmapLevel:0];
            [all writeToFile:[NSString stringWithFormat:@"%s/%s.%@.raw", gFolder, name, picture] atomically:YES];
            continue;
        }
        const struct Kind *kind = kindOf(t.pixelFormat);
        const NSUInteger bytes = kind != NULL ? kind->bytes : t.pixelFormat == MTLPixelFormatR8Unorm ? 1 : t.pixelFormat == MTLPixelFormatRGBA16Float ? 8 : 4;
        const NSUInteger high = gHigh ?: gSide;
        NSMutableData *data = [NSMutableData dataWithLength:gSide * high * bytes];
        const BOOL deep = t.textureType == MTLTextureType3D;
        [t getBytes:data.mutableBytes bytesPerRow:gSide * bytes bytesPerImage:gSide * high * bytes
            fromRegion:MTLRegionMake3D(0, 0, deep ? slice : 0, gSide, high, 1) mipmapLevel:0 slice:deep ? 0 : slice];
        [data writeToFile:[NSString stringWithFormat:@"%s/%s.%@.raw", gFolder, name, picture] atomically:YES];
        if (kind != NULL) {
            NSString *const numbers = gSide == kSize ? @(kind->numbers) : [NSString stringWithFormat:@"%s %lu", kind->numbers, (unsigned long)gSide]; // and how wide
            [numbers writeToFile:[NSString stringWithFormat:@"%s/%s.%@.raw.numbers", gFolder, name, picture] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        }
    }
    printf("scenes: %s: %lu pictures\n", name, (unsigned long)readBack.count);
}

static MTLRenderPassDescriptor *colourPass(NSArray<id<MTLTexture>> *colours, MTLClearColor clear)
{
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    for (NSUInteger i = 0; i < colours.count; i++) {
        pass.colorAttachments[i].texture = colours[i];
        pass.colorAttachments[i].loadAction = MTLLoadActionClear;
        pass.colorAttachments[i].storeAction = MTLStoreActionStore;
        pass.colorAttachments[i].clearColor = clear;
    }
    return pass;
}

static void scenes(void)
{
    const MTLTextureUsage read = MTLTextureUsageShaderRead;
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm;
    // a triangle in the middle with a colour at each corner, at depth 0.5
    const struct Vertex triangle[3] = {{{-0.8f, -0.8f, 0.5f}, {1, 0, 0, 1}}, {{0.8f, -0.8f, 0.5f}, {0, 1, 0, 0.5f}}, {{0, 0.8f, 0.5f}, {0, 0, 1, 0.25f}}};
    id<MTLBuffer> tri = vertices(triangle, 3);

    {   // a clear colour alone, which has to round as Apple's GPUs round it
        id<MTLTexture> t = texture(bgra, 1, read);
        scene("clear", colourPass(@[t], MTLClearColorMake(0.3, 0.6, 0.1, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {});
    }
    {   // one triangle, its colours mixed between the corners
        id<MTLTexture> t = texture(bgra, 1, read);
        id<MTLRenderPipelineState> p = pipeline(@"scene_colour", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        scene("triangle", colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
    {   // two colour attachments of different formats
        const MTLPixelFormat formats[2] = {bgra, MTLPixelFormatRGBA8Unorm};
        id<MTLTexture> a = texture(formats[0], 1, read), b = texture(formats[1], 1, read);
        id<MTLRenderPipelineState> p = pipeline(@"scene_two", formats, 2, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        scene("two", colourPass(@[a, b], MTLClearColorMake(0.25, 0.25, 0.25, 1)), @{@"colour0": a, @"colour1": b}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
    {   // four colour attachments
        const MTLPixelFormat formats[4] = {bgra, bgra, bgra, bgra};
        id<MTLTexture> t[4] = {texture(bgra, 1, read), texture(bgra, 1, read), texture(bgra, 1, read), texture(bgra, 1, read)};
        id<MTLRenderPipelineState> p = pipeline(@"scene_four", formats, 4, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        scene("four", colourPass(@[t[0], t[1], t[2], t[3]], MTLClearColorMake(0, 0, 0, 1)),
              @{@"colour0": t[0], @"colour1": t[1], @"colour2": t[2], @"colour3": t[3]}, ^(id<MTLRenderCommandEncoder> e) {
                  [e setRenderPipelineState:p];
                  [e setVertexBuffer:tri offset:0 atIndex:0];
                  [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
              });
    }
    // two squares: a near red one drawn first, then a far green one over all; with a depth test the red one stays in front
    const struct Vertex squares[12] = {
        {{-0.5f, -0.5f, 0.2f}, {1, 0, 0, 1}}, {{0.5f, -0.5f, 0.2f}, {1, 0, 0, 1}}, {{-0.5f, 0.5f, 0.2f}, {1, 0, 0, 1}},
        {{0.5f, -0.5f, 0.2f}, {1, 0, 0, 1}}, {{0.5f, 0.5f, 0.2f}, {1, 0, 0, 1}}, {{-0.5f, 0.5f, 0.2f}, {1, 0, 0, 1}},
        {{-0.9f, -0.9f, 0.8f}, {0, 1, 0, 1}}, {{0.9f, -0.9f, 0.8f}, {0, 1, 0, 1}}, {{-0.9f, 0.9f, 0.8f}, {0, 1, 0, 1}},
        {{0.9f, -0.9f, 0.8f}, {0, 1, 0, 1}}, {{0.9f, 0.9f, 0.8f}, {0, 1, 0, 1}}, {{-0.9f, 0.9f, 0.8f}, {0, 1, 0, 1}},
    };
    id<MTLBuffer> sq = vertices(squares, 12);
    MTLDepthStencilDescriptor *less = [MTLDepthStencilDescriptor new];
    less.depthCompareFunction = MTLCompareFunctionLess;
    less.depthWriteEnabled = YES;
    id<MTLDepthStencilState> lessState = [gDevice newDepthStencilStateWithDescriptor:less];
    const MTLPixelFormat depthFormats[3] = {MTLPixelFormatDepth32Float, MTLPixelFormatDepth16Unorm, MTLPixelFormatDepth32Float_Stencil8};
    const char *depthNames[3] = {"depth32", "depth16", "depth32s8"};
    for (int i = 0; i < 3; i++) {
        id<MTLTexture> t = texture(bgra, 1, read), z = texture(depthFormats[i], 1, 0);
        const BOOL withStencil = depthFormats[i] == MTLPixelFormatDepth32Float_Stencil8;
        id<MTLRenderPipelineState> p = pipeline(@"scene_colour", &bgra, 1, depthFormats[i], withStencil ? depthFormats[i] : MTLPixelFormatInvalid, 1, nil);
        MTLRenderPassDescriptor *pass = colourPass(@[t], MTLClearColorMake(0, 0, 0, 1));
        pass.depthAttachment.texture = z;
        pass.depthAttachment.loadAction = MTLLoadActionClear;
        pass.depthAttachment.storeAction = MTLStoreActionStore;
        pass.depthAttachment.clearDepth = 1.0;
        scene(depthNames[i], pass, @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setDepthStencilState:lessState];
            [e setVertexBuffer:sq offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:12];
        });
    }
    {   // the depth from the fragment function: the triangle's alpha, 1 to 0.25 across it, against a square at 0.6
        id<MTLTexture> t = texture(bgra, 1, read), z = texture(MTLPixelFormatDepth32Float, 1, 0);
        id<MTLRenderPipelineState> out = pipeline(@"scene_depth_out", &bgra, 1, MTLPixelFormatDepth32Float, MTLPixelFormatInvalid, 1, nil);
        id<MTLRenderPipelineState> plain = pipeline(@"scene_colour", &bgra, 1, MTLPixelFormatDepth32Float, MTLPixelFormatInvalid, 1, nil);
        const struct Vertex grey[6] = {
            {{-1, -1, 0.6f}, {0.5f, 0.5f, 0.5f, 1}}, {{1, -1, 0.6f}, {0.5f, 0.5f, 0.5f, 1}}, {{-1, 1, 0.6f}, {0.5f, 0.5f, 0.5f, 1}},
            {{1, -1, 0.6f}, {0.5f, 0.5f, 0.5f, 1}}, {{1, 1, 0.6f}, {0.5f, 0.5f, 0.5f, 1}}, {{-1, 1, 0.6f}, {0.5f, 0.5f, 0.5f, 1}},
        };
        id<MTLBuffer> g = vertices(grey, 6);
        MTLRenderPassDescriptor *pass = colourPass(@[t], MTLClearColorMake(0, 0, 0, 1));
        pass.depthAttachment.texture = z;
        pass.depthAttachment.loadAction = MTLLoadActionClear;
        pass.depthAttachment.storeAction = MTLStoreActionDontCare;
        scene("depthout", pass, @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setDepthStencilState:lessState];
            [e setRenderPipelineState:plain];
            [e setVertexBuffer:g offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            [e setRenderPipelineState:out];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
    // the stencil: the triangle marks it, then a square is drawn where it is marked
    const struct Vertex blue[6] = {
        {{-1, -1, 0.5f}, {0, 0, 1, 1}}, {{1, -1, 0.5f}, {0, 0, 1, 1}}, {{-1, 1, 0.5f}, {0, 0, 1, 1}},
        {{1, -1, 0.5f}, {0, 0, 1, 1}}, {{1, 1, 0.5f}, {0, 0, 1, 1}}, {{-1, 1, 0.5f}, {0, 0, 1, 1}},
    };
    id<MTLBuffer> bl = vertices(blue, 6);
    MTLDepthStencilDescriptor *mark = [MTLDepthStencilDescriptor new];
    mark.frontFaceStencil.stencilCompareFunction = MTLCompareFunctionAlways;
    mark.frontFaceStencil.depthStencilPassOperation = MTLStencilOperationReplace;
    mark.backFaceStencil = mark.frontFaceStencil;
    MTLDepthStencilDescriptor *where = [MTLDepthStencilDescriptor new];
    where.frontFaceStencil.stencilCompareFunction = MTLCompareFunctionEqual;
    where.backFaceStencil = where.frontFaceStencil;
    id<MTLDepthStencilState> markState = [gDevice newDepthStencilStateWithDescriptor:mark], whereState = [gDevice newDepthStencilStateWithDescriptor:where];
    const MTLPixelFormat stencilFormats[2] = {MTLPixelFormatDepth32Float_Stencil8, MTLPixelFormatStencil8};
    const char *stencilNames[2] = {"stencil32s8", "stencil8"};
    for (int i = 0; i < 2; i++) {
        id<MTLTexture> t = texture(bgra, 1, read), s = texture(stencilFormats[i], 1, 0);
        const BOOL withDepth = stencilFormats[i] == MTLPixelFormatDepth32Float_Stencil8;
        void (^unwritten)(MTLRenderPipelineDescriptor *) = ^(MTLRenderPipelineDescriptor *d) {
            d.colorAttachments[0].writeMask = MTLColorWriteMaskNone;
        };
        id<MTLRenderPipelineState> marking = pipeline(@"scene_colour", &bgra, 1, withDepth ? stencilFormats[i] : MTLPixelFormatInvalid, stencilFormats[i], 1, unwritten);
        id<MTLRenderPipelineState> drawing = pipeline(@"scene_colour", &bgra, 1, withDepth ? stencilFormats[i] : MTLPixelFormatInvalid, stencilFormats[i], 1, nil);
        MTLRenderPassDescriptor *pass = colourPass(@[t], MTLClearColorMake(0, 0, 0, 1));
        if (withDepth) {
            pass.depthAttachment.texture = s;
            pass.depthAttachment.loadAction = MTLLoadActionClear;
            pass.depthAttachment.storeAction = MTLStoreActionDontCare;
        }
        pass.stencilAttachment.texture = s;
        pass.stencilAttachment.loadAction = MTLLoadActionClear;
        pass.stencilAttachment.storeAction = MTLStoreActionStore;
        pass.stencilAttachment.clearStencil = 0;
        scene(stencilNames[i], pass, @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:marking];
            [e setDepthStencilState:markState];
            [e setStencilReferenceValue:1];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [e setRenderPipelineState:drawing];
            [e setDepthStencilState:whereState];
            [e setVertexBuffer:bl offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
    }
    {   // four samples a pixel, resolved into a picture of one
        id<MTLTexture> m = texture(bgra, 4, 0), r = texture(bgra, 1, read);
        id<MTLRenderPipelineState> p = pipeline(@"scene_colour", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 4, nil);
        MTLRenderPassDescriptor *pass = colourPass(@[m], MTLClearColorMake(0, 0, 0, 1));
        pass.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
        pass.colorAttachments[0].resolveTexture = r;
        scene("samples4", pass, @{@"resolved0": r}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
    {   // which way round is the front: a triangle each way, the back culled, the front counter-clockwise; and both drawn
        const struct Vertex two[6] = {
            {{-0.9f, -0.9f, 0.5f}, {1, 1, 1, 1}}, {{-0.1f, -0.9f, 0.5f}, {1, 1, 1, 1}}, {{-0.5f, 0.5f, 0.5f}, {1, 1, 1, 1}},   // counter-clockwise
            {{0.1f, -0.9f, 0.5f}, {1, 1, 1, 1}}, {{0.5f, 0.5f, 0.5f}, {1, 1, 1, 1}}, {{0.9f, -0.9f, 0.5f}, {1, 1, 1, 1}},     // clockwise
        };
        id<MTLBuffer> tw = vertices(two, 6);
        const char *names[2] = {"cullback", "facing"};
        for (int i = 0; i < 2; i++) {
            id<MTLTexture> t = texture(bgra, 1, read);
            id<MTLRenderPipelineState> p = pipeline(@"scene_facing", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
            const BOOL culls = i == 0;
            scene(names[i], colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
                [e setRenderPipelineState:p];
                [e setFrontFacingWinding:MTLWindingCounterClockwise];
                [e setCullMode:culls ? MTLCullModeBack : MTLCullModeNone];
                [e setVertexBuffer:tw offset:0 atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            });
        }
    }
    {   // a fragment function that calls a function linked to its pipeline
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLRenderPipelineState> p = pipeline(@"scene_linked", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, ^(MTLRenderPipelineDescriptor *d) {
            MTLLinkedFunctions *linked = [MTLLinkedFunctions linkedFunctions];
            linked.functions = @[[gLibrary newFunctionWithName:@"scene_tint"]];
            d.fragmentLinkedFunctions = linked;
        });
        scene("linked", colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
    {   // a structure of settings with halves and bytes at every place they can be (scenes.metal's Fields)
        uint8_t fields[80] = {0};
        const float floats[][2] = {{32, 0.1f}, {36, 0.2f}, {40, 0.3f}, {44, 0.4f}, {20, 0.5f}, {28, 0.6f}, {60, 0.7f}, {72, 0.8f}, {76, 0.9f}};
        for (size_t k = 0; k < sizeof(floats) / sizeof(floats[0]); k++) {
            memcpy(fields + (int)floats[k][0], &floats[k][1], 4);
        }
        const int halfPlaces[] = {8, 10, 12, 14, 64, 66, 68, 70, 4, 24, 58, 16, 18, 26, 56, 48, 50, 52, 6};
        for (size_t k = 0; k < sizeof(halfPlaces) / sizeof(halfPlaces[0]); k++) {
            const _Float16 h = (_Float16)(0.05f + 0.045f * (float)k);
            memcpy(fields + halfPlaces[k], &h, 2);
        }
        fields[0] = 40;
        fields[1] = 150;
        fields[2] = 220;
        fields[3] = 99;
        const MTLPixelFormat rgba = MTLPixelFormatRGBA8Unorm;
        id<MTLTexture> t = texture(rgba, 1, MTLTextureUsageShaderRead);
        id<MTLRenderPipelineState> state = pipeline(@"scene_fields", &rgba, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        const struct Vertex quad[6] = {
            {{-1, -1, 0.5f}, {1, 1, 1, 1}}, {{1, -1, 0.5f}, {1, 1, 1, 1}}, {{-1, 1, 0.5f}, {1, 1, 1, 1}},
            {{1, -1, 0.5f}, {1, 1, 1, 1}}, {{1, 1, 0.5f}, {1, 1, 1, 1}}, {{-1, 1, 0.5f}, {1, 1, 1, 1}},
        };
        id<MTLBuffer> q = vertices(quad, 6);
        NSData *settings = [NSData dataWithBytes:fields length:sizeof(fields)];
        scene("fields", colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:state];
            [e setVertexBuffer:q offset:0 atIndex:0];
            [e setFragmentBytes:settings.bytes length:settings.length atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
    }
    {   // lines and points as a path's antialiased edge is made of them: runs from one pixel's centre to another's, on
        // rows and columns and slanted, and points of one pixel at pixels' centres and between them
        const float px = 2.0f / kSize;
        NSMutableData *lines = [NSMutableData data], *points = [NSMutableData data];
        void (^add)(NSMutableData *, float, float, float) = ^(NSMutableData *to, float x, float y, float shade) {
            const struct Vertex v = {{-1 + x * px, 1 - y * px, 0.5f}, {shade, 1 - shade, 0.5f, 1}};
            [to appendBytes:&v length:sizeof(v)];
        };
        for (int k = 0; k < 12; k++) {
            add(lines, 2.5f + k, 2.5f + 2 * k, k / 12.0f);            // along a row, 0 to 11 pixels long
            add(lines, 2.5f + 2 * k + k, 2.5f + 2 * k, k / 12.0f);
            add(lines, 40.5f + k, 2.5f + k, k / 12.0f);               // along a column
            add(lines, 40.5f + k, 2.5f + k + k, k / 12.0f);
            add(lines, 2.5f + k, 30.5f + k, k / 12.0f);               // slanted
            add(lines, 6.5f + 2 * k, 33.5f + k, k / 12.0f);
            add(lines, 20.0f + k, 50.0f + k, k / 12.0f);              // from pixels' corners, a row each
            add(lines, 25.0f + k, 50.25f + k, k / 12.0f);
            add(points, 50.5f + (k % 4) * 3, 40.5f + (k / 4) * 3, k / 12.0f);
            add(points, 50.0f + (k % 4) * 3, 52.0f + (k / 4) * 3, k / 12.0f);
        }
        id<MTLBuffer> lineVertices = [gDevice newBufferWithBytes:lines.bytes length:lines.length options:MTLResourceStorageModeShared];
        id<MTLBuffer> pointVertices = [gDevice newBufferWithBytes:points.bytes length:points.length options:MTLResourceStorageModeShared];
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLRenderPipelineState> lineState = pipeline(@"scene_colour", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        id<MTLRenderPipelineState> pointState = pipeline(@"scene_point_colour", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1,
                                                         ^(MTLRenderPipelineDescriptor *d) {
                                                             d.vertexFunction = [gLibrary newFunctionWithName:@"scene_vertex_points"];
                                                         });
        scene("linespoints", colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:lineState];
            [e setVertexBuffer:lineVertices offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeLine vertexStart:0 vertexCount:lines.length / sizeof(struct Vertex)];
            [e setRenderPipelineState:pointState];
            [e setVertexBuffer:pointVertices offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypePoint vertexStart:0 vertexCount:points.length / sizeof(struct Vertex)];
        });
    }
    {   // textures written by a fragment function that draws no colour
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:kSize height:kSize mipmapped:NO];
        d.usage = MTLTextureUsageShaderWrite | MTLTextureUsageShaderRead;
        d.storageMode = MTLStorageModeShared;
        id<MTLTexture> colours = [gDevice newTextureWithDescriptor:d];
        d.pixelFormat = MTLPixelFormatRGBA8Uint;
        id<MTLTexture> packed = [gDevice newTextureWithDescriptor:d];
        id<MTLTexture> target = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLRenderPipelineState> state = pipeline(@"scene_writes", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        const struct Vertex quad[6] = {
            {{-1, -1, 0.5f}, {1, 1, 1, 1}}, {{1, -1, 0.5f}, {1, 1, 1, 1}}, {{-1, 1, 0.5f}, {1, 1, 1, 1}},
            {{1, -1, 0.5f}, {1, 1, 1, 1}}, {{1, 1, 0.5f}, {1, 1, 1, 1}}, {{-1, 1, 0.5f}, {1, 1, 1, 1}},
        };
        id<MTLBuffer> q = vertices(quad, 6);
        scene("writes", colourPass(@[target], MTLClearColorMake(0, 0, 0, 1)), @{@"image0": colours, @"image1": packed},
              ^(id<MTLRenderCommandEncoder> e) {
                  [e setRenderPipelineState:state];
                  [e setVertexBuffer:q offset:0 atIndex:0];
                  [e setFragmentTexture:colours atIndex:0];
                  [e setFragmentTexture:packed atIndex:1];
                  [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
              });
        // sRGB textures, whose curve the program has to put on itself
        d.pixelFormat = MTLPixelFormatRGBA8Unorm_sRGB;
        id<MTLTexture> curved = [gDevice newTextureWithDescriptor:d];
        id<MTLRenderPipelineState> curve = pipeline(@"scene_unorm_srgb_write", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        const struct Vertex colourful[3] = {{{-1, -1, 0.5f}, {1, 0, 0.2f, 1}}, {{3, -1, 0.5f}, {0, 1, 0.1f, 1}}, {{-1, 3, 0.5f}, {0, 0.1f, 1, 1}}};
        id<MTLBuffer> c = vertices(colourful, 3);
        id<MTLTexture> under = texture(bgra, 1, MTLTextureUsageShaderRead);
        scene("writesrgb", colourPass(@[under], MTLClearColorMake(0, 0, 0, 1)), @{@"image0": curved, @"colour0": under}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:curve];
            [e setVertexBuffer:c offset:0 atIndex:0];
            [e setFragmentTexture:curved atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
        id<MTLRenderPipelineState> optional = pipeline(@"scene_optional", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        scene("unsettextures", colourPass(@[under], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": under}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:optional];
            [e setVertexBuffer:c offset:0 atIndex:0];
            [e setFragmentTexture:colours atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
    // the picture's own pixels read by the fragment function, in formats of 8 bits, of 16-bit floats and sRGB
    const struct { MTLPixelFormat format; NSString *function; const char *name; } fetches[] = {
        {MTLPixelFormatBGRA8Unorm, @"scene_fetch", "fetchbgra"}, {MTLPixelFormatRGBA8Unorm, @"scene_fetch", "fetchrgba"},
        {MTLPixelFormatBGRA8Unorm, @"scene_fetch_half", "fetchhalf"}, {MTLPixelFormatRGBA16Float, @"scene_fetch", "fetch16f"},
        {MTLPixelFormatBGRA8Unorm_sRGB, @"scene_fetch", "fetchsrgb"},
    };
    for (size_t k = 0; k < sizeof(fetches) / sizeof(fetches[0]); k++) {
        const MTLPixelFormat format = fetches[k].format;
        id<MTLTexture> t = texture(format, 1, MTLTextureUsageShaderRead);
        id<MTLRenderPipelineState> first = pipeline(@"scene_colour", &format, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        id<MTLRenderPipelineState> then = pipeline(fetches[k].function, &format, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        const struct Vertex quad[6] = {
            {{-1, -1, 0.5f}, {1, 1, 1, 1}}, {{1, -1, 0.5f}, {1, 1, 1, 1}}, {{-1, 1, 0.5f}, {1, 1, 1, 1}},
            {{1, -1, 0.5f}, {1, 1, 1, 1}}, {{1, 1, 0.5f}, {1, 1, 1, 1}}, {{-1, 1, 0.5f}, {1, 1, 1, 1}},
        };
        id<MTLBuffer> q = vertices(quad, 6);
        scene(fetches[k].name, colourPass(@[t], MTLClearColorMake(0.1, 0.6, 0.3, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:first];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [e setRenderPipelineState:then];
            [e setVertexBuffer:q offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
    }
    {   // blending in the first of two attachments only: the triangle added to the clear colour there, plain in the second
        const MTLPixelFormat formats[2] = {bgra, bgra};
        id<MTLTexture> a = texture(bgra, 1, read), b = texture(bgra, 1, read);
        id<MTLRenderPipelineState> p = pipeline(@"scene_two", formats, 2, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.colorAttachments[0].blendingEnabled = YES;
            d.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorOne;
            d.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOne;
            d.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOne;
            d.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorZero;
        });
        scene("blendone", colourPass(@[a, b], MTLClearColorMake(0.25, 0.125, 0.5, 1)), @{@"colour0": a, @"colour1": b}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
}

/// A texture of `levels` levels, every level filled with what `fill` makes of its bytes
static id<MTLTexture> filled(MTLTextureDescriptor *d, void (^fill)(uint8_t *bytes, NSUInteger count, NSUInteger level))
{
    d.usage = MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
    if (t == nil) {
        printf("scenes: FAILED: no texture of format %lu\n", (unsigned long)d.pixelFormat);
        gFailures++;
        return nil;
    }
    const NSUInteger pixel = d.pixelFormat == MTLPixelFormatR8Unorm || d.pixelFormat == MTLPixelFormatA8Unorm ? 1
        : d.pixelFormat == MTLPixelFormatRG8Unorm || d.pixelFormat == MTLPixelFormatB5G6R5Unorm || d.pixelFormat == MTLPixelFormatR16Float
            || d.pixelFormat == MTLPixelFormatABGR4Unorm || d.pixelFormat == MTLPixelFormatR16Unorm ? 2
        : d.pixelFormat == MTLPixelFormatRGBA16Float ? 8 : 4;
    for (NSUInteger level = 0; level < d.mipmapLevelCount; level++) {
        const NSUInteger w = MAX(d.width >> level, 1u), h = MAX(d.height >> level, 1u), depth = d.textureType == MTLTextureType3D ? MAX(d.depth >> level, 1u) : 1;
        NSMutableData *bytes = [NSMutableData dataWithLength:w * h * depth * pixel];
        fill(bytes.mutableBytes, bytes.length, level);
        [t replaceRegion:MTLRegionMake3D(0, 0, 0, w, h, depth) mipmapLevel:level slice:0 withBytes:bytes.bytes bytesPerRow:w * pixel
           bytesPerImage:w * h * pixel];
    }
    return t;
}

/// The same bytes on any computer: a number from a place and a level
static uint8_t noise(NSUInteger i, NSUInteger level)
{
    uint32_t x = (uint32_t)(i * 2654435761u + level * 40503u + 12345u);
    x ^= x >> 13;
    x *= 0x5bd1e995u;
    return (uint8_t)(x >> 24);
}

static void textureScenes(void)
{
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm;
    const struct Vertex quad[6] = {
        {{-1, -1, 0.5f}, {1, 1, 1, 1}}, {{1, -1, 0.5f}, {1, 1, 1, 1}}, {{-1, 1, 0.5f}, {1, 1, 1, 1}},
        {{1, -1, 0.5f}, {1, 1, 1, 1}}, {{1, 1, 0.5f}, {1, 1, 1, 1}}, {{-1, 1, 0.5f}, {1, 1, 1, 1}},
    };
    id<MTLBuffer> q = vertices(quad, 6);
    MTLSamplerDescriptor *nearest = [MTLSamplerDescriptor new];
    nearest.mipFilter = MTLSamplerMipFilterNearest;
    id<MTLSamplerState> nearestState = [gDevice newSamplerStateWithDescriptor:nearest];
    id<MTLRenderPipelineState> sample = pipeline(@"scene_sample", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
    void (^draw)(id<MTLTexture>, id<MTLSamplerState>, float, id<MTLRenderPipelineState>) =
        ^(id<MTLTexture> t, id<MTLSamplerState> sampler, float level, id<MTLRenderPipelineState> p) {
            id<MTLTexture> target = texture(bgra, 1, MTLTextureUsageShaderRead);
            // a name of the scene: set before by the caller
            scene(gName, colourPass(@[target], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": target}, ^(id<MTLRenderCommandEncoder> e) {
                [e setRenderPipelineState:p];
                [e setVertexBuffer:q offset:0 atIndex:0];
                [e setFragmentTexture:t atIndex:0];
                [e setFragmentSamplerState:sampler atIndex:0];
                [e setFragmentBytes:&level length:sizeof(level) atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            });
        };
    {   // a texture of seven levels, each of its own bytes: levels 0 to 3 drawn each over the whole picture
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:64 height:64 mipmapped:YES];
        id<MTLTexture> t = filled(d, ^(uint8_t *b, NSUInteger n, NSUInteger level) {
            for (NSUInteger i = 0; i < n; i++) {
                b[i] = (i & 3) == 3 ? 255 : noise(i, level);
            }
        });
        for (int level = 0; level < 4; level++) {
            snprintf(gName, sizeof(gName), "level%d", level);
            draw(t, nearestState, (float)level, sample);
        }
    }
    {   // levels between levels: a mix of two (mip filter linear), at fractional levels, with linear filtering inside a level too;
        // and levels clamped by the sampler
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:64 height:64 mipmapped:YES];
        id<MTLTexture> t = filled(d, ^(uint8_t *b, NSUInteger n, NSUInteger level) {
            for (NSUInteger i = 0; i < n; i++) {
                b[i] = (i & 3) == 3 ? 255 : noise(i, 50 + level);
            }
        });
        MTLSamplerDescriptor *mix = [MTLSamplerDescriptor new];
        mix.minFilter = mix.magFilter = MTLSamplerMinMagFilterLinear;
        mix.mipFilter = MTLSamplerMipFilterLinear;
        id<MTLSamplerState> mixState = [gDevice newSamplerStateWithDescriptor:mix];
        {   // levels moved by the sampler's bias
            MTLSamplerDescriptor *moved = [mix copy];
            moved.lodBias = 2.5f;
            id<MTLSamplerState> movedState = [gDevice newSamplerStateWithDescriptor:moved];
            const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm;
            const struct Vertex all[3] = {{{-1, -1, 0.5f}, {1, 1, 1, 1}}, {{3, -1, 0.5f}, {1, 1, 1, 1}}, {{-1, 3, 0.5f}, {1, 1, 1, 1}}};
            id<MTLBuffer> whole = vertices(all, 3);
            id<MTLTexture> out = texture(bgra, 1, MTLTextureUsageShaderRead);
            id<MTLRenderPipelineState> p = pipeline(@"scene_moved", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
            scene("moved", colourPass(@[out], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": out}, ^(id<MTLRenderCommandEncoder> e) {
                [e setRenderPipelineState:p];
                [e setVertexBuffer:whole offset:0 atIndex:0];
                [e setFragmentTexture:t atIndex:0];
                [e setFragmentSamplerState:movedState atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            });
        }
        const float levels[] = {0.5f, 1.3f, 2.7f, 4.25f};
        for (int k = 0; k < 4; k++) {
            snprintf(gName, sizeof(gName), "mix%d", k);
            draw(t, mixState, levels[k], sample);
        }
        MTLSamplerDescriptor *clamped = [mix copy];
        clamped.lodMinClamp = 1.5f;
        clamped.lodMaxClamp = 2.25f;
        snprintf(gName, sizeof(gName), "lodclamp");
        draw(t, [gDevice newSamplerStateWithDescriptor:clamped], 0.0f, sample);
        snprintf(gName, sizeof(gName), "lodclamphigh");
        draw(t, [gDevice newSamplerStateWithDescriptor:clamped], 4.0f, sample);
        {   // a pass that samples level 0 of a texture and draws into its level 1, as blurs do that go down the levels; then a pass that
            // samples level 1, which has to be what the first drew, not what it was before
            MTLTextureDescriptor *cd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:64 height:64
                                                                                     mipmapped:YES];
            cd.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
            cd.storageMode = MTLStorageModeShared;
            id<MTLTexture> chain = [gDevice newTextureWithDescriptor:cd];
            for (NSUInteger level = 0; level < chain.mipmapLevelCount; level++) {
                const NSUInteger side = 64 >> level;
                NSMutableData *bytes = [NSMutableData dataWithLength:side * side * 4];
                uint8_t *b = bytes.mutableBytes;
                for (NSUInteger i = 0; i < side * side * 4; i++) {
                    b[i] = (i & 3) == 3 ? 255 : level == 0 ? noise(i, 70) : 0x80; // the levels above: grey, until drawn
                }
                [chain replaceRegion:MTLRegionMake2D(0, 0, side, side) mipmapLevel:level withBytes:b bytesPerRow:side * 4];
            }
            const MTLPixelFormat rgba = MTLPixelFormatRGBA8Unorm;
            id<MTLRenderPipelineState> into = pipeline(@"scene_sample", &rgba, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
            MTLRenderPassDescriptor *pass = colourPass(@[chain], MTLClearColorMake(0, 0, 0, 1));
            pass.colorAttachments[0].level = 1;
            const float zero = 0.0f;
            scene("chaindraw", pass, @{}, ^(id<MTLRenderCommandEncoder> e) {
                [e setRenderPipelineState:into];
                [e setVertexBuffer:q offset:0 atIndex:0];
                [e setFragmentTexture:chain atIndex:0];
                [e setFragmentSamplerState:nearestState atIndex:0];
                [e setFragmentBytes:&zero length:sizeof(zero) atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            });
            snprintf(gName, sizeof(gName), "chainread");
            draw(chain, nearestState, 1.0f, sample);
        }
        {   // which level a sample asks for, of textures of each kind, with a sampler that has a part of the levels and with one that has all
            NSMutableArray<id<MTLTexture>> *of = [NSMutableArray arrayWithObject:t];
            for (int k = 1; k < 4; k++) {
                MTLTextureDescriptor *kd = k == 3 ? [MTLTextureDescriptor textureCubeDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm size:64 mipmapped:YES] : [d copy];
                kd.pixelFormat = k == 1 ? MTLPixelFormatR32Float : MTLPixelFormatRGBA8Unorm;
                kd.textureType = k == 2 ? MTLTextureType2DArray : kd.textureType;
                kd.arrayLength = k == 2 ? 3 : 1;
                [of addObject:filled(kd, ^(uint8_t *b, NSUInteger n, NSUInteger level) {
                    memset(b, 0, n);
                })];
            }
            id<MTLSamplerState> part = [gDevice newSamplerStateWithDescriptor:clamped];
            id<MTLRenderPipelineState> p = pipeline(@"scene_levels", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
            NSMutableArray<id<MTLTexture>> *whole = [NSMutableArray array];
            for (NSUInteger k = 0; k < 2; k++) {
                MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Uint width:k ? 256 : 32 height:k ? 128 : 32 mipmapped:YES];
                [whole addObject:filled(d, ^(uint8_t *b, NSUInteger n, NSUInteger level) { memset(b, (int)level, n); })];
            }
            clamped.mipFilter = MTLSamplerMipFilterNearest;
            id<MTLSamplerState> partNearest = [gDevice newSamplerStateWithDescriptor:clamped];
            MTLSamplerDescriptor *first = [mix copy];
            first.mipFilter = MTLSamplerMipFilterNotMipmapped;
            id<MTLSamplerState> firstState = [gDevice newSamplerStateWithDescriptor:first];
            first.mipFilter = MTLSamplerMipFilterNearest;
            id<MTLSamplerState> nearestLevel = [gDevice newSamplerStateWithDescriptor:first];
            // the last four: 0 and 4 with samplers that take the nearest level or none but the first
            const uint32_t kinds[] = {0, 1, 2, 3, 4, 0, 4, 0, 4};
            for (uint32_t n = 0; n < sizeof(kinds) / sizeof(kinds[0]); n++) {
                const uint32_t kind = kinds[n];
                id<MTLSamplerState> one = n < 5 ? part : n < 7 ? partNearest : firstState, other = n < 5 ? mixState : nearestLevel;
                id<MTLTexture> out = texture(bgra, 1, MTLTextureUsageShaderRead);
                snprintf(gName, sizeof(gName), "asked%u", n);
                scene(gName, colourPass(@[out], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": out}, ^(id<MTLRenderCommandEncoder> e) {
                    [e setRenderPipelineState:p];
                    [e setVertexBuffer:q offset:0 atIndex:0];
                    for (NSUInteger k = 0; k < 4; k++) {
                        [e setFragmentTexture:of[k] atIndex:k];
                    }
                    [e setFragmentTexture:whole[0] atIndex:4];
                    [e setFragmentTexture:whole[1] atIndex:5];
                    [e setFragmentSamplerState:one atIndex:0];
                    [e setFragmentSamplerState:other atIndex:1];
                    [e setFragmentBytes:&kind length:sizeof(kind) atIndex:0];
                    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
                });
            }
        }
        id<MTLRenderPipelineState> biased = pipeline(@"scene_biased", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        const float biases[] = {0.0f, 0.6f, -0.8f};
        for (int k = 0; k < 3; k++) {
            snprintf(gName, sizeof(gName), "bias%d", k);
            draw(t, mixState, biases[k], biased);
        }
    }
    // formats, each of its own bytes at level 0
    const struct { MTLPixelFormat format; const char *name; } formats[] = {
        {MTLPixelFormatR8Unorm, "r8"}, {MTLPixelFormatA8Unorm, "a8"}, {MTLPixelFormatRG8Unorm, "rg8"}, {MTLPixelFormatBGRA8Unorm, "bgra8"},
        {MTLPixelFormatRGBA8Unorm_sRGB, "rgba8srgb"}, {MTLPixelFormatRGB10A2Unorm, "rgb10a2"}, {MTLPixelFormatB5G6R5Unorm, "b5g6r5"},
        {MTLPixelFormatABGR4Unorm, "abgr4"}, {MTLPixelFormatR16Float, "r16f"}, {MTLPixelFormatRGBA16Float, "rgba16f"},
    };
    for (size_t f = 0; f < sizeof(formats) / sizeof(formats[0]); f++) {
        const MTLPixelFormat format = formats[f].format;
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:64 height:64 mipmapped:NO];
        id<MTLTexture> t = filled(d, ^(uint8_t *b, NSUInteger n, NSUInteger level) {
            for (NSUInteger i = 0; i < n; i++) {
                b[i] = noise(i, f);
            }
            if (format == MTLPixelFormatR16Float || format == MTLPixelFormatRGBA16Float) {
                for (NSUInteger i = 0; i + 1 < n; i += 2) { // halves from 0 to 1
                    const _Float16 h = (_Float16)(noise(i, f) / 255.0f);
                    memcpy(b + i, &h, 2);
                }
            }
        });
        snprintf(gName, sizeof(gName), "%s", formats[f].name);
        draw(t, nearestState, 0, sample);
    }
    {   // linear filtering, from a texture of 16 x 16 over the picture of 64 x 64
        MTLSamplerDescriptor *linear = [MTLSamplerDescriptor new];
        linear.minFilter = linear.magFilter = MTLSamplerMinMagFilterLinear;
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:16 height:16 mipmapped:NO];
        id<MTLTexture> t = filled(d, ^(uint8_t *b, NSUInteger n, NSUInteger level) {
            for (NSUInteger i = 0; i < n; i++) {
                b[i] = (i & 3) == 3 ? 255 : noise(i, 77);
            }
        });
        snprintf(gName, sizeof(gName), "linear");
        draw(t, [gDevice newSamplerStateWithDescriptor:linear], 0, sample);
    }
    // textures of several slices, and of other kinds, each filled slice by slice
    id<MTLTexture> (^sliced)(MTLTextureDescriptor *, NSUInteger, NSUInteger, NSUInteger) = ^(MTLTextureDescriptor *d, NSUInteger slices, NSUInteger pixel, NSUInteger seed) {
        d.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
        NSMutableData *bytes = [NSMutableData dataWithLength:d.width * d.height * pixel];
        for (NSUInteger slice = 0; t != nil && slice < slices; slice++) {
            uint8_t *b = bytes.mutableBytes;
            for (NSUInteger i = 0; i < bytes.length; i++) {
                b[i] = (pixel == 4 && (i & 3) == 3) ? 255 : noise(i, seed + slice);
            }
            [t replaceRegion:MTLRegionMake2D(0, 0, d.width, d.height) mipmapLevel:0 slice:slice withBytes:b bytesPerRow:d.width * pixel bytesPerImage:0];
        }
        return t;
    };
    void (^drawWith)(const char *, NSString *, id<MTLTexture>, id<MTLSamplerState>) = ^(const char *name, NSString *function, id<MTLTexture> t, id<MTLSamplerState> sampler) {
        id<MTLRenderPipelineState> p = pipeline(function, &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        id<MTLTexture> target = texture(bgra, 1, MTLTextureUsageShaderRead);
        snprintf(gName, sizeof(gName), "%s", name);
        scene(gName, colourPass(@[target], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": target}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:q offset:0 atIndex:0];
            [e setFragmentTexture:t atIndex:0];
            [e setFragmentSamplerState:sampler atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
    };
    {   // the second slice of three of a 2D array
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:64 height:64 mipmapped:NO];
        d.textureType = MTLTextureType2DArray;
        d.arrayLength = 3;
        drawWith("array", @"scene_array", sliced(d, 3, 4, 200), nearestState);
    }
    {   // a cube's faces
        MTLTextureDescriptor *d = [MTLTextureDescriptor textureCubeDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm size:32 mipmapped:NO];
        drawWith("cube", @"scene_cube", sliced(d, 6, 4, 300), nearestState);
    }
    {   // 32-bit floats from 0 to 2, halved
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:64 height:64 mipmapped:NO];
        d.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
        NSMutableData *floats = [NSMutableData dataWithLength:64 * 64 * 16];
        float *f = floats.mutableBytes;
        for (NSUInteger i = 0; i < 64 * 64 * 4; i++) {
            f[i] = noise(i, 400) / 127.5f;
        }
        [t replaceRegion:MTLRegionMake2D(0, 0, 64, 64) mipmapLevel:0 withBytes:f bytesPerRow:64 * 16];
        drawWith("float32", @"scene_float32", t, nearestState);
    }
    {   // unsigned integers of 8 bits, read
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Uint width:64 height:64 mipmapped:NO];
        drawWith("uint8", @"scene_uint", sliced(d, 1, 4, 500), nearestState);
    }
    {   // the sizes of a texture of 64 x 32 with all its levels
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:64 height:32 mipmapped:YES];
        drawWith("sizes", @"scene_sizes", sliced(d, 1, 4, 600), nearestState);
    }
    {   // four texels' green at once
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:64 height:64 mipmapped:NO];
        drawWith("gather", @"scene_gather", sliced(d, 1, 4, 700), nearestState);
    }
    {   // a depth of 32-bit floats compared with a reference, by a sampler that compares less or equal
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float width:64 height:64 mipmapped:NO];
        d.usage = MTLTextureUsageShaderRead;
        d.storageMode = MTLStorageModePrivate;
        id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
        NSMutableData *depths = [NSMutableData dataWithLength:64 * 64 * 4];
        float *f = depths.mutableBytes;
        for (NSUInteger i = 0; i < 64 * 64; i++) {
            f[i] = noise(i, 800) / 255.0f;
        }
        id<MTLBuffer> from = [gDevice newBufferWithBytes:f length:depths.length options:MTLResourceStorageModeShared];
        id<MTLCommandBuffer> c = [gQueue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [c blitCommandEncoder];
        [blit copyFromBuffer:from sourceOffset:0 sourceBytesPerRow:64 * 4 sourceBytesPerImage:64 * 64 * 4 sourceSize:MTLSizeMake(64, 64, 1)
                   toTexture:t destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
        [blit endEncoding];
        [c commit];
        [c waitUntilCompleted];
        MTLSamplerDescriptor *compare = [MTLSamplerDescriptor new];
        compare.compareFunction = MTLCompareFunctionLessEqual;
        drawWith("compare", @"scene_compare", t, [gDevice newSamplerStateWithDescriptor:compare]);
    }
    // depths and stencils of two levels of two slices, in one texture and in two
    for (int apart = 0; apart < 2; apart++) {
        enum { kWide = 130, kHigh = 70 };
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float_Stencil8 width:kWide height:kHigh mipmapped:NO];
        d.textureType = MTLTextureType2DArray;
        d.arrayLength = d.mipmapLevelCount = 2;
        d.usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
        d.storageMode = MTLStorageModePrivate;
        d.pixelFormat = apart ? MTLPixelFormatDepth32Float : MTLPixelFormatDepth32Float_Stencil8;
        id<MTLTexture> depth = [gDevice newTextureWithDescriptor:d], stencil = depth;
        if (apart) {
            d.pixelFormat = MTLPixelFormatStencil8;
            stencil = [gDevice newTextureWithDescriptor:d];
        }
        id<MTLCommandBuffer> c = [gQueue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [c blitCommandEncoder];
        for (NSUInteger k = 0; k < 4; k++) {
            const NSUInteger level = k / 2, slice = k % 2, w = kWide >> level, h = kHigh >> level;
            id<MTLBuffer> depths = [gDevice newBufferWithLength:w * h * 4 options:0], stencils = [gDevice newBufferWithLength:w * h options:0];
            for (NSUInteger i = 0; i < w * h; i++) {
                ((float *)depths.contents)[i] = noise(i, 2000 + k) / 255.0f;
                ((uint8_t *)stencils.contents)[i] = noise(i, 2100 + k);
            }
            [blit copyFromBuffer:depths sourceOffset:0 sourceBytesPerRow:w * 4 sourceBytesPerImage:w * h * 4 sourceSize:MTLSizeMake(w, h, 1)
                       toTexture:depth destinationSlice:slice destinationLevel:level destinationOrigin:MTLOriginMake(0, 0, 0)
                         options:apart ? MTLBlitOptionNone : MTLBlitOptionDepthFromDepthStencil];
            [blit copyFromBuffer:stencils sourceOffset:0 sourceBytesPerRow:w sourceBytesPerImage:w * h sourceSize:MTLSizeMake(w, h, 1)
                       toTexture:stencil destinationSlice:slice destinationLevel:level destinationOrigin:MTLOriginMake(0, 0, 0)
                         options:apart ? MTLBlitOptionNone : MTLBlitOptionStencilFromDepthStencil];
        }
        [blit endEncoding];
        [c commit];
        [c waitUntilCompleted];
        MTLSamplerDescriptor *compare = [MTLSamplerDescriptor new];
        compare.compareFunction = MTLCompareFunctionLess;
        compare.mipFilter = MTLSamplerMipFilterNearest; // without one all is from level 0, there between its pixels
        id<MTLSamplerState> less = [gDevice newSamplerStateWithDescriptor:compare];
        id<MTLTexture> view = apart ? stencil : [stencil newTextureViewWithPixelFormat:MTLPixelFormatX32_Stencil8];
        id<MTLRenderPipelineState> p = pipeline(@"scene_stencils", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        id<MTLTexture> target = texture(bgra, 1, 0);
        scene(apart ? "stencilapart" : "stencilview", colourPass(@[target], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": target}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:q offset:0 atIndex:0];
            [e setFragmentTexture:view atIndex:0];
            [e setFragmentTexture:depth atIndex:1];
            [e setFragmentTexture:depth atIndex:2];
            [e setFragmentSamplerState:less atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
    }
    // textures of sizes whose copies for the GPU have each of its layouts: a row or a column of utiles (one or two pixels thin, as
    // the stretched edges of a window's shadow are), one or two columns of UIF blocks, UIF with padding and with XOR; each drawn
    // over the whole picture, nearest pixels
    const struct { int width, height; const char *name; } sizes[] = {
        {40, 1, "size40x1"}, {1, 40, "size1x40"}, {3, 64, "size3x64"}, {64, 2, "size64x2"}, {12, 300, "size12x300"}, {300, 12, "size300x12"},
        {17, 3, "size17x3"}, {5, 5, "size5x5"}, {130, 70, "size130x70"}, {48, 300, "size48x300"}, {64, 512, "size64x512"}, {200, 1100, "size200x1100"},
    };
    for (size_t k = 0; k < sizeof(sizes) / sizeof(sizes[0]); k++) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:sizes[k].width
                                                                                     height:sizes[k].height mipmapped:NO];
        id<MTLTexture> t = filled(d, ^(uint8_t *b, NSUInteger n, NSUInteger level) {
            for (NSUInteger i = 0; i < n; i++) {
                b[i] = (i & 3) == 3 ? 255 : noise(i, 1000 + k);
            }
        });
        snprintf(gName, sizeof(gName), "%s", sizes[k].name);
        draw(t, nearestState, 0, sample);
    }
    {   // the address modes, outside a texture of 16 x 16
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:16 height:16 mipmapped:NO];
        id<MTLTexture> t = filled(d, ^(uint8_t *b, NSUInteger n, NSUInteger level) {
            for (NSUInteger i = 0; i < n; i++) {
                b[i] = (i & 3) == 3 ? 255 : noise(i, 1500);
            }
        });
        id<MTLRenderPipelineState> outside = pipeline(@"scene_outside", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        const struct { MTLSamplerAddressMode mode; MTLSamplerBorderColor border; const char *name; } modes[] = {
            {MTLSamplerAddressModeClampToEdge, MTLSamplerBorderColorTransparentBlack, "clampedge"},
            {MTLSamplerAddressModeRepeat, MTLSamplerBorderColorTransparentBlack, "repeat"},
            {MTLSamplerAddressModeMirrorRepeat, MTLSamplerBorderColorTransparentBlack, "mirror"},
            {MTLSamplerAddressModeClampToZero, MTLSamplerBorderColorTransparentBlack, "clampzero"},
            {MTLSamplerAddressModeClampToBorderColor, MTLSamplerBorderColorOpaqueWhite, "borderwhite"},
            {MTLSamplerAddressModeMirrorClampToEdge, MTLSamplerBorderColorTransparentBlack, "mirrorclamp"},
        };
        for (size_t k = 0; k < sizeof(modes) / sizeof(modes[0]); k++) {
            MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
            sd.sAddressMode = sd.tAddressMode = modes[k].mode;
            sd.borderColor = modes[k].border;
            for (int linear = 0; linear < 2; linear++) {
                sd.minFilter = sd.magFilter = linear ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest;
                snprintf(gName, sizeof(gName), "%s%s", modes[k].name, linear ? "linear" : "");
                draw(t, [gDevice newSamplerStateWithDescriptor:sd], 0, outside);
            }
        }
    }
    {   // a shape that goes far past the picture's left edge and top, as a window's shadow at the screen's edge does: a texture
        // stretched over it by the vertices' coordinates
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:40 height:1 mipmapped:NO];
        id<MTLTexture> t = filled(d, ^(uint8_t *b, NSUInteger n, NSUInteger level) {
            for (NSUInteger i = 0; i < n; i++) {
                b[i] = (i & 3) == 3 ? 255 : noise(i, 1600);
            }
        });
        const struct Vertex past[6] = {
            {{-3.0f, -0.6f, 0.5f}, {0, 0, 0, 1}}, {{0.4f, -0.6f, 0.5f}, {1, 0, 0, 1}}, {{-3.0f, 3.0f, 0.5f}, {0, 1, 0, 1}},
            {{0.4f, -0.6f, 0.5f}, {1, 0, 0, 1}}, {{0.4f, 3.0f, 0.5f}, {1, 1, 0, 1}}, {{-3.0f, 3.0f, 0.5f}, {0, 1, 0, 1}},
        };
        id<MTLBuffer> pb = vertices(past, 6);
        MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
        sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterLinear;
        id<MTLSamplerState> linearState = [gDevice newSamplerStateWithDescriptor:sd];
        id<MTLRenderPipelineState> carried = pipeline(@"scene_carried", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        id<MTLTexture> target = texture(bgra, 1, MTLTextureUsageShaderRead);
        scene("pastedge", colourPass(@[target], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": target}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:carried];
            [e setVertexBuffer:pb offset:0 atIndex:0];
            [e setFragmentTexture:t atIndex:0];
            [e setFragmentSamplerState:linearState atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
    }
    // drawn into, then sampled by the next pass: through the same texture, and through another texture over the same IOSurface,
    // as WindowServer draws a window's shadow and composites it. Each pass is a job of its own.
    for (int other = 0; other < 3; other++) {
        id<MTLTexture> drawn = nil, read = nil;
        if (other == 0) {
            drawn = read = texture(bgra, 1, MTLTextureUsageShaderRead);
        } else {
            IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @64, (id)kIOSurfaceHeight: @64,
                                                                              (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfacePixelFormat: @(0x42475241)});
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:bgra width:64 height:64 mipmapped:NO];
            d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
            d.storageMode = MTLStorageModeShared;
            drawn = [gDevice newTextureWithDescriptor:d iosurface:surface plane:0];
            read = other == 1 ? drawn : [gDevice newTextureWithDescriptor:d iosurface:surface plane:0];
            CFRelease(surface);
        }
        id<MTLRenderPipelineState> colour = pipeline(@"scene_colour", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        const struct Vertex triangle[3] = {{{-0.8f, -0.8f, 0.5f}, {1, 0, 0, 1}}, {{0.8f, -0.8f, 0.5f}, {0, 1, 0, 1}}, {{0, 0.8f, 0.5f}, {0, 0, 1, 1}}};
        id<MTLBuffer> tri = vertices(triangle, 3);
        // the first pass: its picture is read back too, so that the two jobs are compared each
        snprintf(gName, sizeof(gName), "%s1", other == 0 ? "drawnread" : other == 1 ? "surfaceread" : "surfaceother");
        scene(gName, colourPass(@[drawn], MTLClearColorMake(0.2, 0.3, 0.4, 1)), @{@"colour0": drawn}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:colour];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
        snprintf(gName, sizeof(gName), "%s2", other == 0 ? "drawnread" : other == 1 ? "surfaceread" : "surfaceother");
        draw(read, nearestState, 0, sample);
        // a second frame: drawn again with another clear colour, sampled again; a copy for sampling that is not made anew shows
        // the first frame
        snprintf(gName, sizeof(gName), "%s3", other == 0 ? "drawnread" : other == 1 ? "surfaceread" : "surfaceother");
        scene(gName, colourPass(@[drawn], MTLClearColorMake(0.6, 0.1, 0.5, 1)), @{@"colour0": drawn}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:colour];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:2 * 0 + 3];
        });
        snprintf(gName, sizeof(gName), "%s4", other == 0 ? "drawnread" : other == 1 ? "surfaceread" : "surfaceother");
        draw(read, nearestState, 0, sample);
    }
    // a picture over the program's own bytes, line after line; then the same with the bytes given back before the draw, once with nothing
    // at their address and once with others there: the texture keeps its own
    for (int how = 0; how < 3; how++) {
        const NSUInteger bytes = 64 * 256;
        mach_vm_address_t at = 0;
        mach_vm_allocate(mach_task_self(), &at, bytes, VM_FLAGS_ANYWHERE);
        for (NSUInteger i = 0; i < bytes; i++) {
            ((uint8_t *)at)[i] = (i & 3) == 3 ? 255 : noise(i, 1100 + (NSUInteger)how);
        }
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:bgra width:64 height:64 mipmapped:NO];
        d.storageMode = MTLStorageModeShared;
        id<MTLTexture> t = [[gDevice newBufferWithBytesNoCopy:(void *)at length:bytes options:MTLResourceStorageModeShared deallocator:nil]
            newTextureWithDescriptor:d offset:0 bytesPerRow:256];
        if (how > 0) {
            mach_vm_deallocate(mach_task_self(), at, bytes);
        }
        if (how == 2 && mach_vm_allocate(mach_task_self(), &at, bytes, VM_FLAGS_FIXED) == KERN_SUCCESS) {
            memset((void *)at, 0x55, bytes);
        }
        const char *names[] = {"ownbytes", "ownbytesgone", "ownbytesothers"};
        snprintf(gName, sizeof(gName), "%s", names[how]);
        draw(t, nearestState, 0, sample);
        if (how != 1) {
            mach_vm_deallocate(mach_task_self(), at, bytes);
        }
    }
    {   // a texture of three dimensions, its third step of four
        MTLTextureDescriptor *d = [MTLTextureDescriptor new];
        d.textureType = MTLTextureType3D;
        d.pixelFormat = MTLPixelFormatRGBA8Unorm;
        d.width = d.height = 32;
        d.depth = 4;
        id<MTLTexture> t = filled(d, ^(uint8_t *b, NSUInteger n, NSUInteger level) {
            for (NSUInteger i = 0; i < n; i++) {
                b[i] = (i & 3) == 3 ? 255 : noise(i, 99);
            }
        });
        id<MTLRenderPipelineState> deep = pipeline(@"scene_sample3d", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        snprintf(gName, sizeof(gName), "deep");
        draw(t, nearestState, 2.5f / 4, deep);
    }
}

/// A kernel's scene: buffers made by `setUp`, one dispatch by `dispatch`; the buffers that the kernel reads or writes as device
/// memory are read back as buffer0, buffer1, ... in the order of their indices. Its line in scenes.txt begins "compute ".
static void computeSceneOf(const char *name, id<MTLFunction> function, NSArray<id<MTLBuffer>> *buffers,
                           void (^dispatch)(id<MTLComputeCommandEncoder>));

static void computeScene(const char *name, NSString *kernel, NSArray<id<MTLBuffer>> *buffers, void (^dispatch)(id<MTLComputeCommandEncoder>))
{
    computeSceneOf(name, [gLibrary newFunctionWithName:kernel], buffers, dispatch);
}

/// How the kernels of the scenes that follow take attributes ([[stage_in]]), or nil
static MTLStageInputOutputDescriptor *gAttributes;

/// A kernel of any library, its buffers at their places in `buffers`, each read back and compared
static void computeSceneOf(const char *name, id<MTLFunction> function, NSArray<id<MTLBuffer>> *buffers,
                           void (^dispatch)(id<MTLComputeCommandEncoder>))
{
    fprintf(gList, "compute %s\n", name);
    fflush(gList);
    NSError *error = nil;
    id<MTLComputePipelineState> state = nil;
    if (function != nil && gAttributes != nil) {
        MTLComputePipelineDescriptor *d = [MTLComputePipelineDescriptor new];
        d.computeFunction = function;
        d.stageInputDescriptor = gAttributes;
        state = [gDevice newComputePipelineStateWithDescriptor:d options:MTLPipelineOptionNone reflection:nil error:&error];
    } else if (function != nil) {
        state = [gDevice newComputePipelineStateWithFunction:function error:&error];
    }
    if (state == nil) {
        printf("scenes: %s: FAILED: no compute pipeline: %s\n", name, error.localizedDescription.UTF8String);
        gFailures++;
        return;
    }
    id<MTLCommandBuffer> commands = [gQueue commandBuffer];
    if (gBefore != nil) {
        gBefore(commands);
    }
    id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
    [encoder setComputePipelineState:state];
    for (NSUInteger i = 0; i < buffers.count; i++) {
        [encoder setBuffer:buffers[i] offset:0 atIndex:i];
    }
    dispatch(encoder);
    [encoder endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
    if (!gSystem) {
        printf("scenes: %s: a job\n", name);
        return;
    }
    if (commands.error != nil) {
        printf("scenes: %s: FAILED: %s\n", name, commands.error.localizedDescription.UTF8String);
        gFailures++;
        return;
    }
    for (NSUInteger i = 0; i < buffers.count; i++) {
        [[NSData dataWithBytes:buffers[i].contents length:buffers[i].length] writeToFile:[NSString stringWithFormat:@"%s/%s.buffer%lu.raw", gFolder,
                                                                                                                name, (unsigned long)i]
                                                                               atomically:YES];
    }
    printf("scenes: %s: %lu buffers\n", name, (unsigned long)buffers.count);
}

static id<MTLBuffer> zeros(NSUInteger length)
{
    id<MTLBuffer> b = [gDevice newBufferWithLength:length options:MTLResourceStorageModeShared];
    memset(b.contents, 0, length);
    return b;
}

/// Draws whose counts are in a buffer, samples counted, depth bounds, and mipmaps made by a blit
static void moreScenes(void)
{
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm;
    const struct Vertex triangle[3] = {{{-0.8f, -0.8f, 0.5f}, {1, 0, 0, 1}}, {{0.8f, -0.8f, 0.5f}, {0, 1, 0, 0.5f}}, {{0, 0.8f, 0.5f}, {0, 0, 1, 0.25f}}};
    id<MTLBuffer> tri = vertices(triangle, 3);
    id<MTLRenderPipelineState> colour = pipeline(@"scene_colour", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
    {   // vertices: three from 0, one instance, as an indirect draw's arguments say
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        const MTLDrawPrimitivesIndirectArguments arguments = {.vertexCount = 3, .instanceCount = 1};
        id<MTLBuffer> indirect = [gDevice newBufferWithBytes:&arguments length:sizeof(arguments) options:MTLResourceStorageModeShared];
        scene("indirect", colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:colour];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle indirectBuffer:indirect indirectBufferOffset:0];
        });
    }
    {   // indices from an indirect draw's arguments
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        const uint16_t indices[4] = {7, 2, 0, 1};
        id<MTLBuffer> index = [gDevice newBufferWithBytes:indices length:sizeof(indices) options:MTLResourceStorageModeShared];
        const MTLDrawIndexedPrimitivesIndirectArguments arguments = {.indexCount = 3, .instanceCount = 1, .indexStart = 1};
        id<MTLBuffer> indirect = [gDevice newBufferWithBytes:&arguments length:sizeof(arguments) options:MTLResourceStorageModeShared];
        scene("indirectindexed", colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:colour];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexType:MTLIndexTypeUInt16 indexBuffer:index indexBufferOffset:0
                      indirectBuffer:indirect indirectBufferOffset:0];
        });
    }
    {   // the samples of the triangle, counted
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLBuffer> counts = [gDevice newBufferWithLength:64 options:MTLResourceStorageModeShared];
        memset(counts.contents, 0x55, 64);
        MTLRenderPassDescriptor *pass = colourPass(@[t], MTLClearColorMake(0, 0, 0, 1));
        pass.visibilityResultBuffer = counts;
        fprintf(gList, "%s\n", "visibility");
        fflush(gList);
        id<MTLCommandBuffer> commands = [gQueue commandBuffer];
        id<MTLRenderCommandEncoder> e = [commands renderCommandEncoderWithDescriptor:pass];
        [e setRenderPipelineState:colour];
        [e setVertexBuffer:tri offset:0 atIndex:0];
        [e setVisibilityResultMode:MTLVisibilityResultModeCounting offset:8];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e endEncoding];
        [commands commit];
        [commands waitUntilCompleted];
        if (gSystem) {
            [[NSData dataWithBytes:(uint8_t *)counts.contents + 8 length:8] writeToFile:[NSString stringWithFormat:@"%s/visibility.visibility8.raw", gFolder]
                                                                              atomically:YES];
            printf("scenes: visibility: %llu samples\n", *(unsigned long long *)((uint8_t *)counts.contents + 8));
        }
    }
    {   // and of parts of it, in many places of the buffer: a query library goes on by 8 bytes from draw to draw
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        enum { kPlaces = 24 };
        static const NSUInteger places[kPlaces] = {0, 8, 16, 24, 32, 40, 48, 56, 64, 72, 120, 128, 504, 512, 1000, 1016, 1024, 1032, 1088, 2040, 2048, 4000, 4088, 8184};
        id<MTLBuffer> counts = [gDevice newBufferWithLength:8192 options:MTLResourceStorageModeShared];
        MTLRenderPassDescriptor *pass = colourPass(@[t], MTLClearColorMake(0, 0, 0, 1));
        pass.visibilityResultBuffer = counts;
        fprintf(gList, "%s\n", "visibilities");
        fflush(gList);
        id<MTLCommandBuffer> commands = [gQueue commandBuffer];
        id<MTLRenderCommandEncoder> e = [commands renderCommandEncoderWithDescriptor:pass];
        [e setRenderPipelineState:colour];
        [e setVertexBuffer:tri offset:0 atIndex:0];
        for (NSUInteger k = 0; k < kPlaces; k++) {
            [e setScissorRect:(MTLScissorRect){20, 8 + k, 24, 1 + k}];
            [e setVisibilityResultMode:MTLVisibilityResultModeCounting offset:places[k]];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        }
        [e endEncoding];
        [commands commit];
        [commands waitUntilCompleted];
        for (NSUInteger k = 0; gSystem && k < kPlaces; k++) {
            [[NSData dataWithBytes:(uint8_t *)counts.contents + places[k] length:8]
                writeToFile:[NSString stringWithFormat:@"%s/visibilities.visibility%lu.raw", gFolder, (unsigned long)places[k]] atomically:YES];
        }
    }
    {   // Two draws clipped to a corner and a strip, over four pictures of 8 bytes a pixel that are loaded and stored: small tiles, of
        // which only those between the two are drawn. The others stay as they were.
        const MTLPixelFormat half[4] = {MTLPixelFormatRGBA16Float, MTLPixelFormatRGBA16Float, MTLPixelFormatRGBA16Float, MTLPixelFormatRGBA16Float};
        id<MTLRenderPipelineState> four = pipeline(@"scene_four", half, 4, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        NSMutableArray<id<MTLTexture>> *pictures = [NSMutableArray array];
        NSMutableData *bytes = [NSMutableData dataWithLength:kSize * kSize * 8];
        for (int k = 0; k < 4; k++) {
            id<MTLTexture> t = texture(half[k], 1, MTLTextureUsageShaderRead);
            uint16_t *w = bytes.mutableBytes;
            for (NSUInteger i = 0; i < kSize * kSize * 4; i++) {
                w[i] = (uint16_t)(0x3800 | (noise(i, 31 + k) << 2)); // 0.5 to 1
            }
            [t replaceRegion:MTLRegionMake2D(0, 0, kSize, kSize) mipmapLevel:0 withBytes:w bytesPerRow:kSize * 8];
            [pictures addObject:t];
        }
        MTLRenderPassDescriptor *pass = colourPass(pictures, MTLClearColorMake(0, 0, 0, 1));
        for (int k = 0; k < 4; k++) {
            pass.colorAttachments[k].loadAction = MTLLoadActionLoad;
        }
        scene("clipped", pass, @{@"colour0": pictures[0], @"colour1": pictures[1], @"colour2": pictures[2], @"colour3": pictures[3]},
              ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:four];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e setScissorRect:(MTLScissorRect){33, 20, 9, 13}];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [e setScissorRect:(MTLScissorRect){21, 30, 30, 5}];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
    {   // an attachment without memory: one draw writes it, the next reads it into the first
        const MTLPixelFormat both[2] = {bgra, MTLPixelFormatRGBA8Unorm};
        id<MTLRenderPipelineState> write = pipeline(@"scene_two", both, 2, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        id<MTLRenderPipelineState> read = pipeline(@"scene_from_second", both, 2, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:both[1] width:kSize height:kSize mipmapped:NO];
        d.usage = MTLTextureUsageRenderTarget;
        d.storageMode = MTLStorageModeMemoryless;
        id<MTLTexture> kept = [gDevice newTextureWithDescriptor:d];
        MTLRenderPassDescriptor *pass = colourPass(@[t, kept], MTLClearColorMake(0.25, 0.5, 0.75, 1));
        pass.colorAttachments[1].storeAction = MTLStoreActionDontCare;
        const struct Vertex all[6] = {
            {{-1, -1, 0.5f}, {1, 1, 1, 1}}, {{1, -1, 0.5f}, {1, 1, 1, 1}}, {{-1, 1, 0.5f}, {1, 1, 1, 1}},
            {{1, -1, 0.5f}, {1, 1, 1, 1}}, {{1, 1, 0.5f}, {1, 1, 1, 1}}, {{-1, 1, 0.5f}, {1, 1, 1, 1}},
        };
        id<MTLBuffer> q = vertices(all, 6);
        scene("memoryless", pass, @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e setRenderPipelineState:write];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [e setRenderPipelineState:read];
            [e setScissorRect:(MTLScissorRect){0, 0, 40, 40}];
            [e setVertexBuffer:q offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
    }
    {   // points of several sizes, coloured by the place in them
        const struct Vertex points[4] = {{{-0.4f, 0.4f, 0.5f}, {1, 1, 0.25f, 1}}, {{0.5f, 0.5f, 0.5f}, {1, 1, 0.5f, 1}},
                                         {{0.5f, -0.4f, 0.5f}, {1, 1, 0.75f, 1}}, {{-0.5f, -0.6f, 0.5f}, {1, 1, 1, 1}}};
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLRenderPipelineState> state = pipeline(@"scene_point_place", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1,
                                                    ^(MTLRenderPipelineDescriptor *d) {
                                                        d.vertexFunction = [gLibrary newFunctionWithName:@"scene_vertex_big_points"];
                                                    });
        id<MTLBuffer> p = vertices(points, 4);
        scene("pointplace", colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:state];
            [e setVertexBuffer:p offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypePoint vertexStart:0 vertexCount:4];
        });
    }
    // Programs made for what the buffers hold: 64 places drawn with different contents for each function. "keyedmany" has draws
    // before them with more contents than a pipeline keeps programs for, "keyedprivate" the vertex function's in a buffer that
    // cannot be read here, so that one program has to do for all. In "keyedlate" the buffers hold other places' contents while the
    // draws are encoded, and theirs only before the commit.
    for (int way = 0; way < 4; way++) {
        struct Keyed {
            uint32_t kind, turns;
            float at[2], tint[4];
        };
        setenv("V3DKEYED", "1", 1);
        id<MTLRenderPipelineState> state = pipeline(@"scene_keyed", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1,
                                                    ^(MTLRenderPipelineDescriptor *d) {
                                                        d.vertexFunction = [gLibrary newFunctionWithName:@"scene_vertex_keyed"];
                                                        d.vertexDescriptor = nil;
                                                    });
        unsetenv("V3DKEYED");
        const NSUInteger before = way == 1 ? 1100 : 0, count = before + 64;
        id<MTLBuffer> forVertices = [gDevice newBufferWithLength:count * 256 options:MTLResourceStorageModeShared];
        id<MTLBuffer> forFragments = [gDevice newBufferWithLength:count * 256 options:MTLResourceStorageModeShared];
        for (NSUInteger i = 0; i < count; i++) {
            // the first 64 and the last 64 are the same: programs made again, or found among the older ones
            // (and the 64 before those are the same as 900 to 963, which are among the older ones by then)
            const uint32_t place = (uint32_t)(i >= before ? i - before : i >= 1036 ? i - 136 : i);
            struct Keyed *v = (struct Keyed *)((uint8_t *)forVertices.contents + i * 256), *f = (struct Keyed *)((uint8_t *)forFragments.contents + i * 256);
            *v = (struct Keyed){.kind = place, .turns = place / 4 % 4, .at = {(place % 8) * 0.25f - 1, (place / 8 % 8) * 0.25f - 1},
                                .tint = {noise(place, 5) / 255.0f, noise(place, 6) / 255.0f, noise(place, 7) / 255.0f, 1}};
            *f = (struct Keyed){.kind = place / 16 + place * 4, .turns = place / 5 % 3,
                                .tint = {noise(place, 8) / 255.0f, noise(place, 9) / 255.0f, noise(place, 10) / 255.0f, 1}};
        }
        if (way == 2) {
            id<MTLBuffer> hidden = [gDevice newBufferWithLength:forVertices.length options:MTLResourceStorageModePrivate];
            id<MTLCommandBuffer> c = [gQueue commandBuffer];
            id<MTLBlitCommandEncoder> blit = [c blitCommandEncoder];
            [blit copyFromBuffer:forVertices sourceOffset:0 toBuffer:hidden destinationOffset:0 size:hidden.length];
            [blit endEncoding];
            [c commit];
            [c waitUntilCompleted];
            forVertices = hidden;
        }
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        const char *names[] = {"keyed", "keyedmany", "keyedprivate", "keyedlate"};
        NSData *lateVertices = nil, *lateFragments = nil;
        if (way == 3) {
            lateVertices = [NSData dataWithBytes:forVertices.contents length:forVertices.length];
            lateFragments = [NSData dataWithBytes:forFragments.contents length:forFragments.length];
            // one place in three has its own already
            for (NSUInteger i = 0; i < count; i++) {
                const NSUInteger from = i % 3 == 0 ? i : (i * 7 + 5) % count;
                memcpy((uint8_t *)forVertices.contents + i * 256, (const uint8_t *)lateVertices.bytes + from * 256, 256);
                memcpy((uint8_t *)forFragments.contents + i * 256, (const uint8_t *)lateFragments.bytes + from * 256, 256);
            }
        }
        scene(names[way], colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:state];
            for (NSUInteger i = 0; i < count; i++) {
                [e setVertexBuffer:forVertices offset:i * 256 atIndex:1];
                [e setFragmentBuffer:forFragments offset:i * 256 atIndex:1];
                [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
            }
            if (way == 3) {
                memcpy(forVertices.contents, lateVertices.bytes, lateVertices.length);
                memcpy(forFragments.contents, lateFragments.bytes, lateFragments.length);
            }
        });
    }
    {   // instances 9 to 40 of small squares: the instance's number begins at the base
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLRenderPipelineState> state = pipeline(@"scene_colour", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1,
                                                    ^(MTLRenderPipelineDescriptor *d) {
                                                        d.vertexFunction = [gLibrary newFunctionWithName:@"scene_vertex_instances"];
                                                        d.vertexDescriptor = nil;
                                                    });
        scene("instances", colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:state];
            [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:32 baseInstance:9];
            [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:3]; // and none for the next
        });
    }
    // textures with a swizzle of their own, as programs make them for grey, opaque and alpha-only pictures
    const struct { const char *name; MTLPixelFormat format; MTLTextureSwizzleChannels swizzle; } swizzles[] = {
        {"swizzlergb1", MTLPixelFormatBGRA8Unorm, {MTLTextureSwizzleRed, MTLTextureSwizzleGreen, MTLTextureSwizzleBlue, MTLTextureSwizzleOne}},
        {"swizzlerrr1", MTLPixelFormatR8Unorm, {MTLTextureSwizzleRed, MTLTextureSwizzleRed, MTLTextureSwizzleRed, MTLTextureSwizzleOne}},
        {"swizzlerrrr", MTLPixelFormatR8Unorm, {MTLTextureSwizzleRed, MTLTextureSwizzleRed, MTLTextureSwizzleRed, MTLTextureSwizzleRed}},
        {"swizzlerrrg", MTLPixelFormatRG8Unorm, {MTLTextureSwizzleRed, MTLTextureSwizzleRed, MTLTextureSwizzleRed, MTLTextureSwizzleGreen}},
        {"swizzleag0b", MTLPixelFormatBGRA8Unorm, {MTLTextureSwizzleAlpha, MTLTextureSwizzleGreen, MTLTextureSwizzleZero, MTLTextureSwizzleBlue}},
    };
    for (size_t k = 0; k < sizeof(swizzles) / sizeof(swizzles[0]); k++) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:swizzles[k].format width:kSize height:kSize mipmapped:NO];
        d.usage = MTLTextureUsageShaderRead;
        d.storageMode = MTLStorageModeShared;
        d.swizzle = swizzles[k].swizzle;
        id<MTLTexture> from = [gDevice newTextureWithDescriptor:d], t = texture(bgra, 1, MTLTextureUsageShaderRead);
        const NSUInteger pixel = swizzles[k].format == MTLPixelFormatR8Unorm ? 1 : swizzles[k].format == MTLPixelFormatRG8Unorm ? 2 : 4;
        NSMutableData *bytes = [NSMutableData dataWithLength:kSize * kSize * pixel];
        for (NSUInteger i = 0; i < bytes.length; i++) {
            ((uint8_t *)bytes.mutableBytes)[i] = noise(i, 77);
        }
        [from replaceRegion:MTLRegionMake2D(0, 0, kSize, kSize) mipmapLevel:0 withBytes:bytes.bytes bytesPerRow:kSize * pixel];
        id<MTLRenderPipelineState> sample = pipeline(@"scene_sample", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        id<MTLSamplerState> sampler = [gDevice newSamplerStateWithDescriptor:[MTLSamplerDescriptor new]];
        const struct Vertex all[6] = {
            {{-1, -1, 0.5f}, {1, 1, 1, 1}}, {{1, -1, 0.5f}, {1, 1, 1, 1}}, {{-1, 1, 0.5f}, {1, 1, 1, 1}},
            {{1, -1, 0.5f}, {1, 1, 1, 1}}, {{1, 1, 0.5f}, {1, 1, 1, 1}}, {{-1, 1, 0.5f}, {1, 1, 1, 1}},
        };
        id<MTLBuffer> q = vertices(all, 6);
        scene(swizzles[k].name, colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            const float level = 0;
            [e setRenderPipelineState:sample];
            [e setVertexBuffer:q offset:0 atIndex:0];
            [e setFragmentTexture:from atIndex:0];
            [e setFragmentSamplerState:sampler atIndex:0];
            [e setFragmentBytes:&level length:sizeof(level) atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
    }
    {   // mipmaps made by a blit, level 2 drawn over the picture
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:64 height:64 mipmapped:YES];
        d.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> m = [gDevice newTextureWithDescriptor:d];
        NSMutableData *bytes = [NSMutableData dataWithLength:64 * 64 * 4];
        uint8_t *b = bytes.mutableBytes;
        for (NSUInteger i = 0; i < bytes.length; i++) {
            b[i] = (i & 3) == 3 ? 255 : noise(i, 900);
        }
        [m replaceRegion:MTLRegionMake2D(0, 0, 64, 64) mipmapLevel:0 withBytes:b bytesPerRow:64 * 4];
        id<MTLCommandBuffer> c = [gQueue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [c blitCommandEncoder];
        [blit generateMipmapsForTexture:m];
        [blit endEncoding];
        [c commit];
        [c waitUntilCompleted];
        MTLSamplerDescriptor *nearest = [MTLSamplerDescriptor new];
        nearest.mipFilter = MTLSamplerMipFilterNearest;
        id<MTLSamplerState> sampler = [gDevice newSamplerStateWithDescriptor:nearest];
        id<MTLRenderPipelineState> sample = pipeline(@"scene_sample", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        const struct Vertex quad[6] = {
            {{-1, -1, 0.5f}, {1, 1, 1, 1}}, {{1, -1, 0.5f}, {1, 1, 1, 1}}, {{-1, 1, 0.5f}, {1, 1, 1, 1}},
            {{1, -1, 0.5f}, {1, 1, 1, 1}}, {{1, 1, 0.5f}, {1, 1, 1, 1}}, {{-1, 1, 0.5f}, {1, 1, 1, 1}},
        };
        id<MTLBuffer> q = vertices(quad, 6);
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        scene("mipmaps", colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            const float level = 2;
            [e setRenderPipelineState:sample];
            [e setVertexBuffer:q offset:0 atIndex:0];
            [e setFragmentTexture:m atIndex:0];
            [e setFragmentSamplerState:sampler atIndex:0];
            [e setFragmentBytes:&level length:sizeof(level) atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
    }
    // Passes that load what they store and draw little: only tiles with something in them are drawn, and the others stay as they are.
    // In pictures of 512 x 512 with something in every pixel: triangles over the edges of tiles, one in the last corner, a thin one across
    gSide = 512;
    {
        enum { kSmall = 5 };
        const float places[kSmall][3][2] = {{{124, 122}, {137, 126}, {127, 140}}, {{505, 511.5f}, {512, 504}, {512, 512}}, {{0, 300}, {6, 303}, {0, 309}},
                                            {{200, 60}, {330, 66}, {328, 71}}, {{256, 256}, {264, 256}, {256, 264}}};
        struct Vertex small[3 * kSmall];
        for (int k = 0; k < 3 * kSmall; k++) {
            const float *at = places[k / 3][k % 3];
            small[k] = (struct Vertex){{at[0] / 256 - 1, 1 - at[1] / 256, 0.5f}, {k % 3 == 0, k % 3 == 1, k % 3 == 2, 1}};
        }
        id<MTLBuffer> few = vertices(small, 3 * kSmall);
        NSMutableData *old = [NSMutableData dataWithLength:512 * 512 * 4];
        for (uint32_t k = 0; k < 512 * 512; k++) {
            ((uint32_t *)old.mutableBytes)[k] = (k * 2654435761u >> 8) | 0xff000000;
        }
        id<MTLTexture> (^filled)(void) = ^{
            id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
            [t replaceRegion:MTLRegionMake2D(0, 0, 512, 512) mipmapLevel:0 withBytes:old.bytes bytesPerRow:512 * 4];
            return t;
        };
        MTLRenderPassDescriptor *(^loads)(NSArray *) = ^(NSArray *colours) {
            MTLRenderPassDescriptor *pass = colourPass(colours, MTLClearColorMake(0, 0, 0, 0));
            for (NSUInteger k = 0; k < colours.count; k++) {
                pass.colorAttachments[k].loadAction = MTLLoadActionLoad;
            }
            return pass;
        };
        const MTLPixelFormat both[2] = {bgra, bgra};
        id<MTLRenderPipelineState> one = pipeline(@"scene_colour", both, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        id<MTLRenderPipelineState> two = pipeline(@"scene_two", both, 2, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        id<MTLTexture> a = filled(), b = filled(), c = filled();
        {   // colours are loaded and depths cleared: a tile must not find the depths of the one before, where something nearer was
            const MTLPixelFormat z = MTLPixelFormatDepth32Float;
            id<MTLTexture> kept = filled();
            id<MTLRenderPipelineState> tested = pipeline(@"scene_colour", &bgra, 1, z, MTLPixelFormatInvalid, 1, nil);
            MTLDepthStencilDescriptor *nearer = [MTLDepthStencilDescriptor new];
            nearer.depthCompareFunction = MTLCompareFunctionLess;
            nearer.depthWriteEnabled = YES;
            id<MTLDepthStencilState> less = [gDevice newDepthStencilStateWithDescriptor:nearer];
            struct Vertex v[7 * 3];
            for (int k = 0; k < 7; k++) { // six near triangles here and there, then a large one behind them that leaves out a corner
                // Corners in whole 64ths of a pixel, chosen so that no edge comes nearer to a pixel's centre than half of one: where an
                // edge goes through the centre, each GPU may decide for itself, and with other corners the V3D and this Mac's did.
                const int x = (26 + 69 * k) * 64 + 9, y = (k % 2 == 0 ? 460 : 230) * 64 + 3;
                const int near[3][2] = {{x, y}, {x + 77 * 64 + 13, y - 25 * 64 - 5}, {x + 26 * 64 + 5, y - 153 * 64 - 13}};
                const float large[3][2] = {{-1, -1}, {2.5f, -1}, {-1, 2.5f - 1.0f / 512}};
                float at[3][2];
                for (int c = 0; c < 3; c++) {
                    at[c][0] = (float)near[c][0] / (256 * 64) - 1;
                    at[c][1] = 1 - (float)near[c][1] / (256 * 64);
                }
                for (int c = 0; c < 3; c++) {
                    const float *p = k < 6 ? at[c] : large[c];
                    v[3 * k + c] = (struct Vertex){{p[0], p[1], k < 6 ? 0.125f : 0.5f}, {k < 6 ? 1 : 0, (float)k / 8, 0.5f, 1}};
                }
            }
            id<MTLBuffer> all = vertices(v, 7 * 3);
            MTLRenderPassDescriptor *pass = loads(@[kept]);
            pass.depthAttachment.texture = texture(z, 1, 0);
            pass.depthAttachment.loadAction = MTLLoadActionClear;
            pass.depthAttachment.storeAction = MTLStoreActionDontCare;
            pass.depthAttachment.clearDepth = 1;
            scene("loadsnotdepth", pass, @{@"colour0": kept}, ^(id<MTLRenderCommandEncoder> e) {
                [e setRenderPipelineState:tested];
                [e setDepthStencilState:less];
                [e setVertexBuffer:all offset:0 atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:21];
            });
        }
        scene("tiles", loads(@[a]), @{@"colour0": a}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:one];
            [e setVertexBuffer:few offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 * kSmall];
        });
        scene("tilestwo", loads(@[b, c]), @{@"colour0": b, @"colour1": c}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:two];
            [e setVertexBuffer:few offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 * kSmall];
        });
        // draws of which nothing is left: one outside the picture, one of no size, one cut off by the scissor
        scene("tilesnone", loads(@[a]), @{@"colour0": a}, ^(id<MTLRenderCommandEncoder> e) {
            const struct Vertex off[6] = {{{2, 2, 0.5f}, {1, 1, 1, 1}}, {{3, 2, 0.5f}, {1, 1, 1, 1}}, {{2, 3, 0.5f}, {1, 1, 1, 1}},
                                          {{0, 0, 0.5f}, {1, 1, 1, 1}}, {{0, 0, 0.5f}, {1, 1, 1, 1}}, {{0, 0, 0.5f}, {1, 1, 1, 1}}};
            [e setRenderPipelineState:one];
            [e setVertexBytes:off length:sizeof(off) atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            [e setScissorRect:(MTLScissorRect){400, 10, 20, 20}];
            [e setVertexBuffer:few offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
        // Depth and stencil too, loaded and stored: made everywhere by the first pass, changed in some tiles by the second, and looked at
        // everywhere by the third, which draws where the depth or the stencil lets it
        id<MTLTexture> t = filled(), z = texture(MTLPixelFormatDepth32Float_Stencil8, 1, 0);
        id<MTLRenderPipelineState> deep = pipeline(@"scene_colour", &bgra, 1, MTLPixelFormatDepth32Float_Stencil8, MTLPixelFormatDepth32Float_Stencil8, 1, nil);
        id<MTLDepthStencilState> (^tests)(MTLCompareFunction, MTLCompareFunction, MTLStencilOperation) =
            ^(MTLCompareFunction depth, MTLCompareFunction stencil, MTLStencilOperation passes) {
                MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new];
                d.depthCompareFunction = depth;
                d.depthWriteEnabled = YES;
                MTLStencilDescriptor *face = [MTLStencilDescriptor new];
                face.stencilCompareFunction = stencil;
                face.depthStencilPassOperation = passes;
                d.frontFaceStencil = d.backFaceStencil = face;
                return [gDevice newDepthStencilStateWithDescriptor:d];
            };
        id<MTLDepthStencilState> always = tests(MTLCompareFunctionAlways, MTLCompareFunctionAlways, MTLStencilOperationReplace);
        id<MTLDepthStencilState> where = tests(MTLCompareFunctionLess, MTLCompareFunctionEqual, MTLStencilOperationKeep);
        struct Vertex slope[6], level[6];
        for (int k = 0; k < 6; k++) {
            const float x = k == 1 || k == 3 || k == 4 ? 1 : -1, y = k == 2 || k == 4 || k == 5 ? 1 : -1;
            slope[k] = (struct Vertex){{x, y, 0.5f + 0.3f * x}, {0.2f, 0.4f, 0.6f, 1}};
            level[k] = (struct Vertex){{x, y, 0.45f}, {1, 1, 0, 1}};
        }
        id<MTLBuffer> slopes = vertices(slope, 6), levels = vertices(level, 6);
        for (int which = 0; which < 3; which++) {
            const char *names[] = {"tilesdeep1", "tilesdeep2", "tilesdeep3"};
            MTLRenderPassDescriptor *pass = loads(@[t]);
            pass.depthAttachment.texture = pass.stencilAttachment.texture = z;
            pass.depthAttachment.loadAction = pass.stencilAttachment.loadAction = which == 0 ? MTLLoadActionClear : MTLLoadActionLoad;
            pass.depthAttachment.storeAction = pass.stencilAttachment.storeAction = MTLStoreActionStore;
            scene(names[which], pass, @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
                [e setRenderPipelineState:deep];
                [e setDepthStencilState:which == 2 ? where : always];
                [e setStencilReferenceValue:which == 1 ? 7 : 3];
                [e setVertexBuffer:which == 0 ? slopes : which == 1 ? few : levels offset:0 atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:which == 1 ? 3 * kSmall : 6];
            });
        }
    }
    gSide = kSize;
}

static uint32_t gRandom;
static uint32_t any(uint32_t most)
{
    gRandom = gRandom * 1664525 + 1013904223;
    return (gRandom >> 8) % most;
}

/// Depth tests that the GPU may make before the fragments' programs. Triangles anywhere, each of one colour and one of 63 depths, under
/// any comparison, with and without writing it, from programs that give pixels up or say the depth themselves, with a stencil that
/// counts what the depth test refuses; into depths that are cleared or loaded. What is drawn must not depend on when the test is made.
static void earlyScenes(void)
{
    enum { kEach = 160 };
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm, both = MTLPixelFormatDepth32Float_Stencil8;
    const struct { const char *name; int functions; BOOL far, loads, stencils; MTLPixelFormat depth; } passes[] = {
        {"earlynear", 0, NO, NO, NO, MTLPixelFormatDepth32Float}, {"earlynear2", 1, NO, YES, NO, MTLPixelFormatDepth32Float},
        {"earlyfar", 2, YES, NO, NO, MTLPixelFormatDepth32Float}, {"earlyfar2", 3, YES, YES, NO, MTLPixelFormatDepth32Float},
        {"earlyany", 8, NO, NO, NO, MTLPixelFormatDepth32Float}, {"earlyany2", 8, NO, YES, NO, MTLPixelFormatDepth32Float},
        {"early16", 8, YES, NO, NO, MTLPixelFormatDepth16Unorm}, {"early16b", 8, YES, YES, NO, MTLPixelFormatDepth16Unorm},
        {"earlystencil", 8, NO, NO, YES, both}, {"earlystencil2", 8, YES, YES, YES, both},
    };
    const MTLCompareFunction ways[4][2] = {{MTLCompareFunctionLess, MTLCompareFunctionLessEqual}, {MTLCompareFunctionLess, MTLCompareFunctionEqual},
                                           {MTLCompareFunctionGreater, MTLCompareFunctionGreaterEqual}, {MTLCompareFunctionGreater, MTLCompareFunctionNever}};
    gSide = 256;
    id<MTLTexture> depth = nil;
    for (size_t n = 0; n < sizeof(passes) / sizeof(passes[0]); n++) {
        const MTLPixelFormat format = passes[n].depth, stencil = format == both ? both : MTLPixelFormatInvalid;
        const BOOL stencils = passes[n].stencils;
        gRandom = (uint32_t)n + 1;
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        depth = passes[n].loads ? depth : texture(format, 1, 0);
        id<MTLRenderPipelineState> programs[3] = {pipeline(@"scene_colour", &bgra, 1, format, stencil, 1, nil),
                                                  pipeline(@"scene_gives_up", &bgra, 1, format, stencil, 1, nil),
                                                  pipeline(@"scene_depth_out", &bgra, 1, format, stencil, 1, nil)};
        struct Vertex v[3 * kEach + 6];
        id<MTLDepthStencilState> states[kEach + 4];
        const MTLStencilOperation operations[] = {MTLStencilOperationKeep, MTLStencilOperationIncrementWrap, MTLStencilOperationInvert, MTLStencilOperationZero};
        for (int k = 0; k < kEach; k++) {
            const float z = (float)(1 + any(63)) / 64, at[2] = {(float)any(256), (float)any(256)};
            const float colour[4] = {(float)any(256) / 255, (float)any(256) / 255, (float)any(256) / 255, (float)(1 + any(63)) / 64};
            for (int c = 0; c < 3; c++) {
                // (hardly an edge through the middle of a pixel, whose side is not the same on the two GPUs; and places that both
                // have exactly, in 64ths of a pixel)
                const float x = at[0] + (float)any(160) - 80 + 5.0f / 64, y = at[1] + (float)any(160) - 80 + 11.0f / 64;
                v[3 * k + c] = (struct Vertex){{x / 128 - 1, 1 - y / 128, z}, {colour[0], colour[1], colour[2], colour[3]}};
            }
            MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new];
            d.depthCompareFunction = passes[n].functions == 8 ? (MTLCompareFunction)any(8) : ways[passes[n].functions][any(4) == 0];
            d.depthWriteEnabled = any(4) != 0;
            if (stencils && any(2) == 0) {
                MTLStencilDescriptor *face = [MTLStencilDescriptor new];
                face.stencilCompareFunction = any(2) == 0 ? MTLCompareFunctionAlways : MTLCompareFunctionNotEqual;
                face.stencilFailureOperation = operations[any(4)];
                face.depthFailureOperation = operations[any(4)];
                face.depthStencilPassOperation = operations[any(4)];
                d.frontFaceStencil = d.backFaceStencil = face;
            }
            states[k] = [gDevice newDepthStencilStateWithDescriptor:d];
        }
        // at the end what the depths and the stencil are by then: a square in front of some of them, and one for each of three stencils
        for (int k = 0; k < 6; k++) {
            const float x = k == 1 || k == 3 || k == 4 ? 1 : -1, y = k == 2 || k == 4 || k == 5 ? 1 : -1;
            v[3 * kEach + k] = (struct Vertex){{x, y, 0.5078125f}, {0.5f, 0.25f, 1, 1}};
        }
        for (int k = 0; k < 4; k++) {
            MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new];
            d.depthCompareFunction = k == 0 ? MTLCompareFunctionLess : MTLCompareFunctionGreater;
            if (stencils) {
                MTLStencilDescriptor *face = [MTLStencilDescriptor new];
                face.stencilCompareFunction = k == 0 ? MTLCompareFunctionAlways : MTLCompareFunctionEqual;
                d.frontFaceStencil = d.backFaceStencil = face;
            }
            states[kEach + k] = [gDevice newDepthStencilStateWithDescriptor:d];
        }
        id<MTLBuffer> all = vertices(v, 3 * kEach + 6);
        uint8_t which[kEach];
        for (int k = 0; k < kEach; k++) {
            which[k] = (uint8_t)(any(4) != 0 ? 0 : 1 + any(2));
        }
        MTLRenderPassDescriptor *pass = colourPass(@[t], MTLClearColorMake(0, 0, 0, 1));
        pass.depthAttachment.texture = depth;
        pass.depthAttachment.loadAction = passes[n].loads ? MTLLoadActionLoad : MTLLoadActionClear;
        pass.depthAttachment.storeAction = MTLStoreActionStore;
        pass.depthAttachment.clearDepth = passes[n].far ? 0 : 1;
        if (stencils) {
            pass.stencilAttachment.texture = depth;
            pass.stencilAttachment.loadAction = pass.depthAttachment.loadAction;
            pass.stencilAttachment.storeAction = MTLStoreActionStore;
        }
        const uint8_t *programOf = which;
        id<MTLDepthStencilState> __strong *stateOf = states;
        id<MTLRenderPipelineState> __strong *made = programs;
        scene(passes[n].name, pass, @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setVertexBuffer:all offset:0 atIndex:0];
            for (int k = 0; k < kEach; k++) {
                [e setRenderPipelineState:made[programOf[k]]];
                [e setDepthStencilState:stateOf[k]];
                [e setStencilReferenceValue:(uint32_t)k % 3];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:(NSUInteger)(3 * k) vertexCount:3];
            }
            [e setRenderPipelineState:made[0]];
            for (int k = 0; k < (stencils ? 4 : 1); k++) {
                [e setScissorRect:(MTLScissorRect){(NSUInteger)k * 64, 0, 64, 256}];
                [e setDepthStencilState:stateOf[kEach + k]];
                [e setStencilReferenceValue:(uint32_t)k];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:3 * kEach vertexCount:6];
            }
        });
    }
    gSide = kSize;
    // A function that writes a texture, behind a square that hides some of its pixels: it writes for those too, but not when it says that
    // the tests come first
    for (int way = 0; way < 2; way++) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:kSize height:kSize mipmapped:NO];
        d.usage = MTLTextureUsageShaderWrite | MTLTextureUsageShaderRead;
        d.storageMode = MTLStorageModeShared;
        id<MTLTexture> marks = [gDevice newTextureWithDescriptor:d], t = texture(bgra, 1, MTLTextureUsageShaderRead);
        // (another colour for each: tools/gpu-linux.py takes memory that looks the same for what the job before left in it)
        NSMutableData *under = [NSMutableData dataWithLength:4 * kSize * kSize];
        memset(under.mutableBytes, way == 0 ? 0x20 : 0x60, under.length);
        [marks replaceRegion:MTLRegionMake2D(0, 0, kSize, kSize) mipmapLevel:0 withBytes:under.bytes bytesPerRow:4 * kSize];
        id<MTLRenderPipelineState> plain = pipeline(@"scene_colour", &bgra, 1, MTLPixelFormatDepth32Float, MTLPixelFormatInvalid, 1, nil);
        id<MTLRenderPipelineState> marking = pipeline(way == 0 ? @"scene_marks" : @"scene_marks_early", &bgra, 1, MTLPixelFormatDepth32Float, MTLPixelFormatInvalid, 1, nil);
        const struct Vertex squares[2][3] = {{{{-0.7f, -0.6f, 0.2f}, {1, 0, 0, 1}}, {{0.8f, -0.3f, 0.2f}, {1, 0, 0, 1}}, {{-0.1f, 0.7f, 0.2f}, {1, 0, 0, 1}}},
                                             {{{-1, -1, 0.6f}, {0, 1, 0.4f, 1}}, {{3, -1, 0.6f}, {0, 1, 0.4f, 1}}, {{-1, 3, 0.6f}, {0, 1, 0.4f, 1}}}};
        id<MTLBuffer> q = vertices(squares[0], 6);
        MTLDepthStencilDescriptor *less = [MTLDepthStencilDescriptor new];
        less.depthCompareFunction = MTLCompareFunctionLess;
        less.depthWriteEnabled = YES;
        id<MTLDepthStencilState> nearer = [gDevice newDepthStencilStateWithDescriptor:less];
        MTLRenderPassDescriptor *pass = colourPass(@[t], MTLClearColorMake(0, 0, 0, 1));
        pass.depthAttachment.texture = texture(MTLPixelFormatDepth32Float, 1, 0);
        pass.depthAttachment.loadAction = MTLLoadActionClear;
        pass.depthAttachment.storeAction = MTLStoreActionDontCare;
        pass.depthAttachment.clearDepth = 1;
        scene(way == 0 ? "markslate" : "marksearly", pass, @{@"colour0": t, @"image0": marks}, ^(id<MTLRenderCommandEncoder> e) {
            [e setDepthStencilState:nearer];
            [e setVertexBuffer:q offset:0 atIndex:0];
            [e setRenderPipelineState:plain];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [e setRenderPipelineState:marking];
            [e setFragmentTexture:marks atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:3 vertexCount:3];
        });
    }
}

/// A place from -1 to 1 in so many pixels, moved to a 64th of a pixel, which both GPUs have exactly, and off the pixels' middles
static float exactly(float place, float pixels)
{
    const float at = floorf((place + 1) / 2 * pixels) + 5.0f / 64;
    return at / pixels * 2 - 1;
}

/// Vertex and fragment functions that write buffers
/// Vertex and fragment programs that both put numbers aside, side by side: 1,024 squares of 2 x 2 pixels, four times over
static void asideScenes(void)
{
    const MTLPixelFormat whole = MTLPixelFormatRGBA32Uint;
    id<MTLTexture> t = texture(whole, 1, MTLTextureUsageShaderRead);
    id<MTLRenderPipelineState> state = pipeline(@"scene_aside", &whole, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, ^(MTLRenderPipelineDescriptor *d) {
        d.vertexFunction = [gLibrary newFunctionWithName:@"scene_vertex_aside"];
        d.vertexDescriptor = nil;
    });
    scene("aside", colourPass(@[t], MTLClearColorMake(0, 0, 0, 0)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:state];
        for (int i = 0; i < 4; i++) {
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:1024];
        }
    });

    // Half of the picture, by an edge from corner to corner
    const MTLPixelFormat floats = MTLPixelFormatRGBA32Float;
    const float corners[3][4] = {{-1, 1, 0.5f, 1}, {1, 1, 0.5f, 1}, {1, -1, 0.5f, 1}};
    id<MTLBuffer> b = [gDevice newBufferWithBytes:corners length:sizeof(corners) options:MTLResourceStorageModeShared];
    static const char *const functions[][2] = {{"edgeaside", "scene_edge_aside"}, {"edgeregisters", "scene_edge_registers"}, {"edgestart40", "scene_edge_start_40"},
                                               {"edgestart43", "scene_edge_start_43"}, {"edgestart51", "scene_edge_start_51"}, {"edgestart56", "scene_edge_start_56"},
                                               {"edgestart65", "scene_edge_start_65"}, {"edgestart74", "scene_edge_start_74"}};
    for (int k = 0; k < 8; k++) {
        id<MTLTexture> half = texture(floats, 1, MTLTextureUsageShaderRead);
        id<MTLRenderPipelineState> edge = pipeline(@(functions[k][1]), &floats, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:k < 2 ? @"scene_vertex_corners" : @"scene_vertex_start"];
            d.vertexDescriptor = nil;
        });
        scene(functions[k][0], colourPass(@[half], MTLClearColorMake(0, 0, 0, 0)), @{@"colour0": half}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:edge];
            [e setVertexBuffer:b offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
}

static void storeScenes(void)
{
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm;
    enum { kMarks = 32 + 4 * kSize * kSize };
    // (another number everywhere in each: tools/gpu-linux.py takes memory that looks the same for what the job before left in it)
    id<MTLBuffer> (^filled)(NSUInteger, uint32_t) = ^(NSUInteger length, uint32_t with) {
        id<MTLBuffer> b = [gDevice newBufferWithLength:length options:MTLResourceStorageModeShared];
        for (NSUInteger i = 0; i < length / 4; i++) {
            ((uint32_t *)b.contents)[i] = with;
        }
        return b;
    };
    // pixels of triangles whose edges leave some of each four out, the second partly behind the first
    struct Vertex squares[6] = {{{-0.7f, -0.6f, 0.2f}, {1, 0, 0, 1}}, {{0.8f, -0.3f, 0.2f}, {1, 0, 0, 1}}, {{-0.1f, 0.7f, 0.2f}, {1, 0, 0, 1}},
                                      {{-0.95f, -0.9f, 0.6f}, {0, 1, 0.4f, 1}}, {{0.9f, 0.1f, 0.6f}, {0, 1, 0.4f, 1}}, {{-0.4f, 0.93f, 0.6f}, {0, 1, 0.4f, 1}}};
    for (int k = 0; k < 12; k++) {
        squares[k / 2].position[k % 2] = exactly(squares[k / 2].position[k % 2], kSize);
    }
    id<MTLBuffer> q = vertices(squares, 6);
    MTLDepthStencilDescriptor *less = [MTLDepthStencilDescriptor new];
    less.depthCompareFunction = MTLCompareFunctionLess;
    less.depthWriteEnabled = YES;
    id<MTLDepthStencilState> nearer = [gDevice newDepthStencilStateWithDescriptor:less];
    id<MTLRenderPipelineState> plain = pipeline(@"scene_colour", &bgra, 1, MTLPixelFormatDepth32Float, MTLPixelFormatInvalid, 1, nil);
    const struct { const char *name; NSString *function; BOOL all; } kinds[] = {
        {"storelate", @"scene_counts", NO}, {"storeearly", @"scene_counts_early", NO}, {"storeall", @"scene_counts_all", YES}};
    for (int k = 0; k < 3; k++) {
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLBuffer> marks = filled(kMarks, 0x100 * (uint32_t)(k + 1)), bytes = filled(kSize * kSize, 0x01010101), shorts = filled(8 * kSize * kSize, 0x00020001);
        ((float *)marks.contents)[4] = 8;
        ((uint32_t *)marks.contents)[2] = 100000;
        id<MTLRenderPipelineState> counting = pipeline(kinds[k].function, &bgra, 1, MTLPixelFormatDepth32Float, MTLPixelFormatInvalid, 1, nil);
        MTLRenderPassDescriptor *pass = colourPass(@[t], MTLClearColorMake(0, 0, 0, 1));
        pass.depthAttachment.texture = texture(MTLPixelFormatDepth32Float, 1, 0);
        pass.depthAttachment.loadAction = MTLLoadActionClear;
        pass.depthAttachment.storeAction = MTLStoreActionDontCare;
        pass.depthAttachment.clearDepth = 1;
        scene(kinds[k].name, pass, kinds[k].all ? @{@"colour0": t, @"buffer1": marks, @"buffer3": bytes, @"buffer4": shorts} : @{@"colour0": t, @"buffer1": marks},
              ^(id<MTLRenderCommandEncoder> e) {
            [e setDepthStencilState:nearer];
            [e setVertexBuffer:q offset:0 atIndex:0];
            [e setRenderPipelineState:plain];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [e setRenderPipelineState:counting];
            [e setFragmentBuffer:marks offset:0 atIndex:1];
            [e setFragmentBuffer:bytes offset:0 atIndex:3];
            [e setFragmentBuffer:shorts offset:0 atIndex:4];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:3 vertexCount:3];
        });
    }
    for (int k = 0; k < 2; k++) { // cut off at a plane, with functions that write before and after they give pixels up
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLBuffer> marks = filled(kMarks, 0x700 + 0x100 * (uint32_t)k), bytes = filled(kSize * kSize, 0x02020202), shorts = filled(8 * kSize * kSize, 0x00030002);
        ((float *)marks.contents)[4] = 8;
        ((uint32_t *)marks.contents)[2] = 100000;
        id<MTLRenderPipelineState> cut = pipeline(k == 0 ? @"scene_counts" : @"scene_counts_all", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1,
                                                  ^(MTLRenderPipelineDescriptor *d) { d.vertexFunction = [gLibrary newFunctionWithName:@"scene_cut_off"]; });
        scene(k == 0 ? "storecut" : "storecutall", colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)),
              k == 0 ? @{@"colour0": t, @"buffer1": marks} : @{@"colour0": t, @"buffer1": marks, @"buffer3": bytes, @"buffer4": shorts},
              ^(id<MTLRenderCommandEncoder> e) {
            [e setVertexBuffer:q offset:0 atIndex:0];
            [e setRenderPipelineState:cut];
            [e setFragmentBuffer:marks offset:0 atIndex:1];
            [e setFragmentBuffer:bytes offset:0 atIndex:3];
            [e setFragmentBuffer:shorts offset:0 atIndex:4];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
    }
    {   // Four samples for a pixel, and a pass that has nothing else to give. (Apple's GPU runs a function that writes for each sample,
        // though it asks for none: four times for a pixel. V3D runs it once.)
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.renderTargetWidth = pass.renderTargetHeight = kSize;
        pass.defaultRasterSampleCount = 4;
        id<MTLBuffer> marks = filled(kMarks, 0x1000);
        id<MTLRenderPipelineState> counting = pipeline(@"scene_marks_pixels", NULL, 0, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 4, nil);
        // (edges along the pixels' own: the two GPUs' samples are not at the same places)
        const struct Vertex wide[3] = {{{-1, -1, 0.5f}, {1, 1, 1, 1}}, {{3, -1, 0.5f}, {1, 1, 1, 1}}, {{-1, 3, 0.5f}, {1, 1, 1, 1}}};
        id<MTLBuffer> w = vertices(wide, 3);
        scene("storesamples", pass, @{@"buffer1": marks}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:counting];
            [e setVertexBuffer:w offset:0 atIndex:0];
            [e setFragmentBuffer:marks offset:0 atIndex:1];
            [e setScissorRect:(MTLScissorRect){5, 7, 40, 33}];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
    void (^writes)(MTLRenderPipelineDescriptor *) = ^(MTLRenderPipelineDescriptor *d) {
        d.vertexFunction = [gLibrary newFunctionWithName:@"scene_vertex_writes"];
    };
    {   // Vertices written once each, though the triangles are in many tiles, and one of them in none; then read by the pixels
        const struct Vertex corners[3] = {{{exactly(-0.4f, kSize), exactly(-0.45f, kSize), 0.5f}, {1, 0.5f, 0, 1}},
                                          {{exactly(0.5f, kSize), exactly(-0.3f, kSize), 0.5f}, {0, 1, 0.5f, 1}},
                                          {{exactly(0, kSize), exactly(0.6f, kSize), 0.5f}, {0.5f, 0, 1, 1}}};
        const float moved[] = {0, 0, 0.375f, 0.25f, -0.5f, 0.125f, 5, 5}, all[] = {1, 0.5f, 1, 1};
        id<MTLBuffer> c = vertices(corners, 3), m = [gDevice newBufferWithBytes:moved length:sizeof(moved) options:MTLResourceStorageModeShared];
        id<MTLBuffer> some = [gDevice newBufferWithBytes:all length:sizeof(all) options:MTLResourceStorageModeShared];
        id<MTLBuffer> out = filled(2 * 16 * 12, 0x42), counted = filled(16, 0);
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLRenderPipelineState> state = pipeline(@"scene_reads_written", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, writes);
        scene("storevertex", colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": t, @"vbuffer1": out, @"vbuffer2": counted}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:state];
            [e setVertexBuffer:c offset:0 atIndex:0];
            [e setVertexBuffer:out offset:0 atIndex:1];
            [e setVertexBuffer:counted offset:0 atIndex:2];
            [e setVertexBuffer:m offset:0 atIndex:3];
            [e setFragmentBuffer:out offset:0 atIndex:0];
            [e setFragmentBuffer:some offset:0 atIndex:2];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:4];
        });
    }
    {   // Vertices that are only for what their function writes: no pixel is drawn
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLBuffer> out = filled(4 * 100, 0x77);
        id<MTLRenderPipelineState> only = pipeline(nil, &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:@"scene_vertex_only_writes"];
            d.vertexDescriptor = nil;
            d.rasterizationEnabled = NO;
        });
        id<MTLRenderPipelineState> colour = pipeline(@"scene_colour", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        scene("storeonly", colourPass(@[t], MTLClearColorMake(0, 0.5, 0, 1)), @{@"colour0": t, @"vbuffer1": out}, ^(id<MTLRenderCommandEncoder> e) {
            const uint32_t add[2] = {1000, 2000};
            [e setRenderPipelineState:only];
            [e setVertexBuffer:out offset:0 atIndex:1];
            [e setVertexBytes:&add[0] length:4 atIndex:2];
            [e drawPrimitives:MTLPrimitiveTypePoint vertexStart:0 vertexCount:70];
            [e setVertexBuffer:out offset:4 * 80 atIndex:1];
            [e setVertexBytes:&add[1] length:4 atIndex:2];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:3 vertexCount:9];
            [e setRenderPipelineState:colour];
            [e setVertexBuffer:q offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
    void (^with)(NSString *, BOOL, MTLRenderPipelineDescriptor *) = ^(NSString *name, BOOL attributes, MTLRenderPipelineDescriptor *d) {
        d.vertexFunction = [gLibrary newFunctionWithName:name];
        d.vertexDescriptor = attributes ? d.vertexDescriptor : nil;
    };
    id<MTLRenderPipelineState> only = pipeline(nil, &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, ^(MTLRenderPipelineDescriptor *d) {
        with(@"scene_counts_vertices", NO, d);
        d.rasterizationEnabled = NO;
    });
    // pixels whose edges leave some of each four out: another number for each picture's memory, as above
    struct Vertex shapes[6] = {{{-0.7f, -0.6f, 0.2f}, {1, 0, 0, 1}}, {{0.4f, -0.3f, 0.2f}, {1, 0, 0, 1}}, {{-0.1f, 0.5f, 0.2f}, {1, 0, 0, 1}},
                               {{-0.95f, -0.9f, 0.6f}, {0, 1, 0.4f, 1}}, {{0.9f, 0.1f, 0.6f}, {0, 1, 0.4f, 1}}, {{-0.4f, 0.93f, 0.6f}, {0, 1, 0.4f, 1}}};
    for (int k = 0; k < 12; k++) {
        shapes[k / 2].position[k % 2] = exactly(shapes[k / 2].position[k % 2], kSize);
    }
    id<MTLBuffer> s = vertices(shapes, 6);
    {   // indices, with a base vertex; each vertex once
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLBuffer> out = filled(4 * 100 * 45, 0x79000), count = filled(64, 0);
        uint16_t indices[60];
        for (int k = 0; k < 60; k++) {
            indices[k] = (uint16_t)((k * 7) % 61);
        }
        id<MTLBuffer> i = [gDevice newBufferWithBytes:indices length:sizeof(indices) options:MTLResourceStorageModeShared];
        scene("storeindexed", colourPass(@[t], MTLClearColorMake(0, 0.5, 0, 1)), @{@"colour0": t, @"vbuffer1": out, @"vbuffer2": count}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:only];
            [e setVertexBuffer:out offset:0 atIndex:1];
            [e setVertexBuffer:count offset:0 atIndex:2];
            [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:58 indexType:MTLIndexTypeUInt16 indexBuffer:i indexBufferOffset:2 instanceCount:2 baseVertex:3 baseInstance:1];
        });
    }
    {   // nothing of it can be seen: outside, turned away, an empty scissor
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLBuffer> out = filled(4 * 64, 0x7a000);
        const struct Vertex far[3] = {{{5, 5, 0.5f}, {1, 1, 1, 1}}, {{6, 5, 0.5f}, {1, 1, 1, 1}}, {{5, 6, 0.5f}, {1, 1, 1, 1}}};
        id<MTLBuffer> f = vertices(far, 3);
        id<MTLRenderPipelineState> p = pipeline(@"scene_colour", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, ^(MTLRenderPipelineDescriptor *d) { with(@"scene_writes_numbers", YES, d); });
        scene("storeunseen", colourPass(@[t], MTLClearColorMake(0, 0.5, 0, 1)), @{@"colour0": t, @"vbuffer1": out}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:f offset:0 atIndex:0];
            [e setVertexBuffer:out offset:0 atIndex:1];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [e setVertexBuffer:s offset:0 atIndex:0];
            [e setVertexBuffer:out offset:16 atIndex:1];
            [e setCullMode:MTLCullModeBack];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [e setVertexBuffer:out offset:32 atIndex:1];
            [e setCullMode:MTLCullModeFront];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [e setCullMode:MTLCullModeNone];
            [e setVertexBuffer:out offset:48 atIndex:1];
            [e setScissorRect:(MTLScissorRect){10, 10, 0, 0}];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [e setScissorRect:(MTLScissorRect){0, 0, kSize, kSize}];
            [e setVertexBuffer:out offset:64 atIndex:1];
            [e setViewport:(MTLViewport){200, 200, 64, 64, 0, 1}];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            // and a strip that is seen: its vertices are run more than once, and write the same
            [e setViewport:(MTLViewport){0, 0, kSize, kSize, 0, 1}];
            [e setVertexBuffer:out offset:80 atIndex:1];
            [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:6];
        });
    }
    {   // a number for each pixel, from the buffer; the same pipeline twice
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLBuffer> count = filled(64, 0), once = filled(4 * 8192, 0x7b000);
        id<MTLRenderPipelineState> p = pipeline(@"scene_tickets", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        scene("storetickets", colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": t, @"buffer0": count, @"buffer1": once}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:s offset:0 atIndex:0];
            [e setFragmentBuffer:count offset:0 atIndex:0];
            [e setFragmentBuffer:once offset:0 atIndex:1];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [e setFragmentBuffer:count offset:32 atIndex:0];
            [e setFragmentBuffer:once offset:4 * 4096 atIndex:1];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:3 vertexCount:3];
        });
    }
    {   // slopes of what is read from a buffer, along the edges too
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLBuffer> heights = filled(4 * 4096, 0), seen = filled(4 * 4096, 0x7c000);
        for (int k = 0; k < 4096; k++) {
            ((float *)heights.contents)[k] = (float)((k % 64) * 3 + (k / 64) * 5);
        }
        id<MTLRenderPipelineState> p = pipeline(@"scene_slopes", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        scene("storeslopes", colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": t, @"buffer1": seen}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:s offset:0 atIndex:0];
            [e setFragmentBuffer:heights offset:0 atIndex:0];
            [e setFragmentBuffer:seen offset:0 atIndex:1];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
    }
    {   // pixels given up after early tests, with a depth that they have written by then
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLBuffer> count = filled(64, 0), seen = filled(4 * 4096, 0x7d000);
        MTLDepthStencilDescriptor *less = [MTLDepthStencilDescriptor new];
        less.depthCompareFunction = MTLCompareFunctionLess;
        less.depthWriteEnabled = YES;
        id<MTLDepthStencilState> nearer = [gDevice newDepthStencilStateWithDescriptor:less];
        id<MTLRenderPipelineState> p = pipeline(@"scene_gives_up_late", &bgra, 1, MTLPixelFormatDepth32Float, MTLPixelFormatInvalid, 1, nil);
        id<MTLRenderPipelineState> plain = pipeline(@"scene_colour", &bgra, 1, MTLPixelFormatDepth32Float, MTLPixelFormatInvalid, 1, nil);
        MTLRenderPassDescriptor *pass = colourPass(@[t], MTLClearColorMake(0, 0, 0, 1));
        pass.depthAttachment.texture = texture(MTLPixelFormatDepth32Float, 1, 0);
        pass.depthAttachment.loadAction = MTLLoadActionClear;
        pass.depthAttachment.storeAction = MTLStoreActionDontCare;
        pass.depthAttachment.clearDepth = 1;
        scene("storegiveup", pass, @{@"colour0": t, @"buffer0": count, @"buffer1": seen}, ^(id<MTLRenderCommandEncoder> e) {
            [e setDepthStencilState:nearer];
            [e setRenderPipelineState:p];
            [e setVertexBuffer:s offset:0 atIndex:0];
            [e setFragmentBuffer:count offset:0 atIndex:0];
            [e setFragmentBuffer:seen offset:0 atIndex:1];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [e setRenderPipelineState:plain];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:3 vertexCount:3];
        });
    }
    {   // an attachment that nothing may be written into
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLBuffer> count = filled(64, 0), seen = filled(4 * 4096, 0x80000);
        id<MTLRenderPipelineState> p = pipeline(@"scene_tickets", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.colorAttachments[0].writeMask = MTLColorWriteMaskNone;
        });
        scene("storemask", colourPass(@[t], MTLClearColorMake(0, 0.25, 0, 1)), @{@"colour0": t, @"buffer0": count, @"buffer1": seen}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:s offset:0 atIndex:0];
            [e setFragmentBuffer:count offset:0 atIndex:0];
            [e setFragmentBuffer:seen offset:0 atIndex:1];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
    {   // An attachment read with one channel and written with four
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLRenderPipelineState> colour = pipeline(@"scene_colour", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        id<MTLRenderPipelineState> one = pipeline(nil, &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, ^(MTLRenderPipelineDescriptor *d) {
            MTLFunctionConstantValues *into = [MTLFunctionConstantValues new];
            const int first = 0;
            [into setConstantValue:&first type:MTLDataTypeInt atIndex:0];
            d.fragmentFunction = [gLibrary newFunctionWithName:@"scene_reads_one" constantValues:into error:NULL];
        });
        scene("readsone", colourPass(@[t], MTLClearColorMake(0.25, 0.5, 0.75, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setVertexBuffer:q offset:0 atIndex:0];
            [e setRenderPipelineState:colour];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [e setRenderPipelineState:one];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:3 vertexCount:3];
        });
    }
    {   // An attribute that is only stored, before one that is only drawn with
        const struct Vertex three[3] = {{{0.25f, 1, 2}, {0.125f, 0.125f, 1, 0}}, {{3, 4, 5}, {0.875f, 0.25f, 0, 1}}, {{6, 7, 8.5f}, {0.375f, 0.875f, 0.5f, 0.5f}}};
        id<MTLBuffer> c = vertices(three, 3), out = filled(16 * 3, 0x55);
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLRenderPipelineState> state = pipeline(@"scene_colour", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:@"scene_vertex_stores_attribute"];
        });
        scene("storeattribute", colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": t, @"vbuffer1": out}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:state];
            [e setVertexBuffer:c offset:0 atIndex:0];
            [e setVertexBuffer:out offset:0 atIndex:1];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
    {   // Buffers that are not set, read far from their start. (This Mac's GPU gets zeros to read there.)
        const struct Vertex seen[3] = {{{exactly(-0.4f, kSize), exactly(-0.45f, kSize), 0.5f}, {1, 0.5f, 0, 1}},
                                       {{exactly(0.5f, kSize), exactly(-0.3f, kSize), 0.5f}, {0, 1, 0.5f, 1}},
                                       {{exactly(0, kSize), exactly(0.6f, kSize), 0.5f}, {0.5f, 0, 1, 1}}};
        id<MTLBuffer> c = vertices(seen, 3), out = filled(16 * 3, 0x55), nothing = gSystem ? filled(16 << 20, 0) : nil;
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLRenderPipelineState> state = pipeline(@"scene_reads_unset", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:@"scene_stores_unset"];
        });
        scene("storeunset", colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": t, @"vbuffer1": out}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:state];
            [e setVertexBuffer:c offset:0 atIndex:0];
            [e setVertexBuffer:out offset:0 atIndex:1];
            for (NSUInteger i = 0; i < 3 && nothing != nil; i++) {
                id<MTLBuffer> to = i == 2 ? filled(16 << 20, 0) : nothing;
                [e setVertexBuffer:to offset:0 atIndex:2 + i];
                [e setFragmentBuffer:to offset:0 atIndex:i];
            }
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
    {   // As "storeonly", into a texture
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Uint width:8 height:8 mipmapped:NO];
        d.usage = MTLTextureUsageShaderWrite | MTLTextureUsageShaderRead;
        d.storageMode = MTLStorageModeShared;
        id<MTLTexture> marks = [gDevice newTextureWithDescriptor:d], t = texture(bgra, 1, MTLTextureUsageShaderRead);
        uint32_t under[8 * 8 * 4];
        memset(under, 0x33, sizeof(under));
        [marks replaceRegion:MTLRegionMake2D(0, 0, 8, 8) mipmapLevel:0 withBytes:under bytesPerRow:8 * 16];
        id<MTLRenderPipelineState> only = pipeline(nil, &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, ^(MTLRenderPipelineDescriptor *p) {
            p.vertexFunction = [gLibrary newFunctionWithName:@"scene_vertex_only_writes_texture"];
            p.vertexDescriptor = nil;
            p.rasterizationEnabled = NO;
        });
        scene("storeonlytexture", colourPass(@[t], MTLClearColorMake(0, 0.25, 0.5, 1)), @{@"colour0": t, @"image100": marks}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:only];
            [e setVertexTexture:marks atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypePoint vertexStart:0 vertexCount:50];
        });
    }
    for (int k = 0; k < 4; k++) {
        // vertex functions that do so: a strip, of which each vertex is stored, and a list, of which each is counted; the pixels are of what they read. The last two: the same
        // with buffers of a heap, which a residency set names and the pass does not
        const BOOL counts = k % 2 == 1, bySet = k >= 2;
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        MTLHeapDescriptor *room = [MTLHeapDescriptor new];
        room.size = 1 << 16;
        room.storageMode = MTLStorageModeShared;
        id<MTLHeap> heap = [gDevice newHeapWithDescriptor:room];
        id<MTLBuffer> (^zeroed)(NSUInteger) = ^(NSUInteger bytes) {
            id<MTLBuffer> made = bySet ? [heap newBufferWithLength:bytes options:MTLResourceStorageModeShared] : filled(bytes, 0);
            memset(made.contents, 0, bytes);
            return made;
        };
        id<MTLBuffer> to = zeroed(16 * 32), count = zeroed(64), from = zeroed(32 * 32), scale = zeroed(64), found = filled(64, 0);
        for (int i = 0; i < 12; i++) {
            float *f = (float *)from.contents + 8 * i;
            const float place[8] = {exactly(i % 3 == 0 ? -0.8f : i % 3 == 1 ? 0.7f : -0.3f, kSize), exactly(-0.9f + 0.15f * (float)i, kSize), 0.5f, 1,
                                    (float)(i % 4) / 4, (float)(i % 3) / 2, 0.75f, 1};
            memcpy(f, place, sizeof(place));
        }
        for (int i = 0; i < 4; i++) {
            ((float *)scale.contents)[i] = i == 3 ? 1 : 0.5f;
        }
        const uint64_t places[4] = {count.gpuAddress, to.gpuAddress, from.gpuAddress, scale.gpuAddress};
        memcpy(found.contents, places, sizeof(places));
        id<MTLRenderPipelineState> state = pipeline(nil, &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:!counts ? @"scene_stores_found" : @"scene_counts_by_found"];
            d.vertexDescriptor = nil;
            d.fragmentFunction = [gLibrary newFunctionWithName:@"scene_colour"];
        });
        // (the numbers are of the buffers that the program names, or else of the addresses that the function writes by)
        NSDictionary *stored = !counts ? @{@"colour0": t, bySet ? @"found0" : @"found1": to} : @{@"colour0": t, @"found0": count, @"found1": to};
        if (bySet) {
            NSError *error = nil;
            id<MTLResidencySet> set = [gDevice newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:&error];
            [set addAllocation:heap];
            [set commit];
            gBefore = ^(id<MTLCommandBuffer> commands) {
                [commands useResidencySet:set];
            };
        }
        const char *const names[] = {"storevertexfound", "countvertexfound", "storevertexset", "countvertexset"};
        scene(names[k], colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), stored, ^(id<MTLRenderCommandEncoder> e) {
            const id<MTLResource> named[4] = {count, to, from, scale};
            if (!bySet) {
                [e useResources:named count:4 usage:MTLResourceUsageRead | MTLResourceUsageWrite stages:MTLRenderStageVertex | MTLRenderStageFragment];
            }
            [e setRenderPipelineState:state];
            [e setVertexBuffer:found offset:0 atIndex:1];
            [e drawPrimitives:!counts ? MTLPrimitiveTypeTriangleStrip : MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:12];
        });
        gBefore = nil;
    }
    for (int k = 0; k < 3; k++) { // the last: as the first, and a residency set names the buffer, not the pass
        // stores by an address out of a buffer: behind a triangle that hides some of the pixels, which write all the same or, with early
        // tests, do not; and beside the edges, where the GPU runs the function for pixels that are not drawn
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLBuffer> marks = filled(kMarks, 0x90000 + 0x1000 * (uint32_t)k), found = filled(16, 0);
        ((uint32_t *)found.contents)[0] = 3;
        ((uint64_t *)found.contents)[1] = marks.gpuAddress;
        id<MTLRenderPipelineState> counting = pipeline(k != 1 ? @"scene_counts_found" : @"scene_counts_found_early", &bgra, 1, MTLPixelFormatDepth32Float, MTLPixelFormatInvalid, 1, nil);
        MTLRenderPassDescriptor *pass = colourPass(@[t], MTLClearColorMake(0, 0, 0, 1));
        pass.depthAttachment.texture = texture(MTLPixelFormatDepth32Float, 1, 0);
        pass.depthAttachment.loadAction = MTLLoadActionClear;
        pass.depthAttachment.storeAction = MTLStoreActionDontCare;
        pass.depthAttachment.clearDepth = 1;
        if (k == 2) {
            NSError *error = nil;
            id<MTLResidencySet> set = [gDevice newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:&error];
            [set addAllocation:marks];
            [set commit];
            gBefore = ^(id<MTLCommandBuffer> commands) {
                [commands useResidencySet:set];
            };
        }
        scene(k == 0 ? "storefound" : k == 1 ? "storefoundearly" : "storefoundset", pass, @{@"colour0": t, @"found0": marks}, ^(id<MTLRenderCommandEncoder> e) {
            if (k != 2) {
                [e useResource:marks usage:MTLResourceUsageRead | MTLResourceUsageWrite stages:MTLRenderStageFragment];
            }
            [e setDepthStencilState:nearer];
            [e setVertexBuffer:q offset:0 atIndex:0];
            [e setRenderPipelineState:plain];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [e setRenderPipelineState:counting];
            [e setFragmentBuffer:found offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:3 vertexCount:3];
        });
        gBefore = nil;
    }
}

/// Passes and viewports of other shapes than usual
static void shapeScenes(void)
{
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm, both = MTLPixelFormatDepth32Float_Stencil8;
    const struct Vertex corner[3] = {{{-0.9f, -0.8f, 0.5f}, {1, 0, 0, 1}}, {{0.7f, -0.6f, 0.5f}, {0, 1, 0, 1}}, {{-0.5f, 0.9f, 0.5f}, {0, 0, 1, 1}}};
    id<MTLBuffer> triangle = vertices(corner, 3);
    id<MTLRenderPipelineState> plain = pipeline(@"scene_colour", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
    // Viewports of a negative height, of a negative width, and of both turn the picture over, and with it what is front and back
    for (int culled = 0; culled < 3; culled++) {
        const char *names[] = {"turned", "turnedback", "turnedfront"};
        const MTLCullMode modes[] = {MTLCullModeNone, MTLCullModeBack, MTLCullModeFront};
        const MTLCullMode mode = modes[culled];
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        scene(names[culled], colourPass(@[t], MTLClearColorMake(0.2, 0.2, 0.2, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            const MTLViewport viewports[4] = {{0, 0, 32, 32, 0, 1}, {32, 32, 32, -32, 0, 1}, {32, 32, -32, 32, 0, 1}, {64, 64, -32, -32, 0, 1}};
            [e setRenderPipelineState:plain];
            [e setVertexBuffer:triangle offset:0 atIndex:0];
            [e setCullMode:mode];
            for (int k = 0; k < 4; k++) {
                [e setViewport:viewports[k]];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            }
        });
    }
    // Pipelines without a fragment function. A way to fill paths: triangles from one corner count in the stencil how often the path
    // goes round a pixel, up where they show their front and down where their back, and a square is then drawn where that is not nought.
    float star[10][2];
    for (int k = 0; k < 10; k++) {
        const float r = k % 2 == 0 ? 0.92f : 0.31f;
        star[k][0] = rintf(r * sinf((float)k * 0.6283185f) * 2048) / 2048; // on the 64ths of a pixel that V3D has
        star[k][1] = rintf(r * cosf((float)k * 0.6283185f) * 2048) / 2048;
    }
    struct Vertex fan[24];
    for (int k = 0; k < 8; k++) {
        const int corners[3] = {0, k + 1, k + 2 < 10 ? k + 2 : 0};
        for (int c = 0; c < 3; c++) {
            fan[3 * k + c] = (struct Vertex){{star[corners[c]][0], star[corners[c]][1], 0.25f + 0.05f * k}, {1, 1, 1, 1}};
        }
    }
    struct Vertex sheet[6];
    for (int k = 0; k < 6; k++) {
        static const float places[6][2] = {{-1, -1}, {1, -1}, {-1, 1}, {1, -1}, {1, 1}, {-1, 1}};
        sheet[k] = (struct Vertex){{places[k][0], places[k][1], 0.5f}, {places[k][0] * 0.5f + 0.5f, 0.75f, places[k][1] * 0.5f + 0.5f, 1}};
    }
    id<MTLBuffer> path = vertices(fan, 24), everywhere = vertices(sheet, 6);
    MTLDepthStencilDescriptor *counting = [MTLDepthStencilDescriptor new], *filling = [MTLDepthStencilDescriptor new];
    counting.frontFaceStencil.depthStencilPassOperation = MTLStencilOperationIncrementWrap;
    counting.backFaceStencil.depthStencilPassOperation = MTLStencilOperationDecrementWrap;
    counting.depthCompareFunction = MTLCompareFunctionLess;
    counting.frontFaceStencil.depthFailureOperation = MTLStencilOperationIncrementWrap;
    counting.backFaceStencil.depthFailureOperation = MTLStencilOperationDecrementWrap;
    counting.depthWriteEnabled = YES;
    filling.frontFaceStencil.stencilCompareFunction = filling.backFaceStencil.stencilCompareFunction = MTLCompareFunctionNotEqual;
    filling.frontFaceStencil.depthStencilPassOperation = filling.backFaceStencil.depthStencilPassOperation = MTLStencilOperationZero;
    id<MTLDepthStencilState> count = [gDevice newDepthStencilStateWithDescriptor:counting], fill = [gDevice newDepthStencilStateWithDescriptor:filling];
    for (int four = 0; four < 2; four++) {
        const NSUInteger samples = four ? 4 : 1;
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead), z = texture(both, samples, 0), many = four ? texture(bgra, 4, 0) : nil;
        MTLRenderPassDescriptor *pass = colourPass(@[four ? many : t], MTLClearColorMake(0.1, 0.2, 0.3, 1));
        if (four) {
            pass.colorAttachments[0].resolveTexture = t;
            pass.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
        }
        pass.depthAttachment.texture = pass.stencilAttachment.texture = z;
        pass.depthAttachment.loadAction = pass.stencilAttachment.loadAction = MTLLoadActionClear;
        pass.depthAttachment.storeAction = pass.stencilAttachment.storeAction = MTLStoreActionDontCare;
        pass.depthAttachment.clearDepth = 1;
        id<MTLRenderPipelineState> marks = pipeline(nil, &bgra, 1, both, both, samples, nil), draws = pipeline(@"scene_colour", &bgra, 1, both, both, samples, nil);
        scene(four ? "unpainted4" : "unpainted", pass, @{four ? @"resolved0" : @"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:marks];
            [e setDepthStencilState:count];
            [e setVertexBuffer:path offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:24];
            [e setRenderPipelineState:draws];
            [e setDepthStencilState:fill];
            [e setStencilReferenceValue:0];
            [e setVertexBuffer:everywhere offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
    }
    {   // and a pass that has a depth and no colour, as a shadow is drawn; then what it left, looked at by drawing against it
        id<MTLTexture> z = texture(MTLPixelFormatDepth32Float, 1, MTLTextureUsageShaderRead), t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLRenderPipelineState> marks = pipeline(nil, NULL, 0, MTLPixelFormatDepth32Float, MTLPixelFormatInvalid, 1, nil);
        id<MTLRenderPipelineState> draws = pipeline(@"scene_colour", &bgra, 1, MTLPixelFormatDepth32Float, MTLPixelFormatInvalid, 1, nil);
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.depthAttachment.texture = z;
        pass.depthAttachment.loadAction = MTLLoadActionClear;
        pass.depthAttachment.storeAction = MTLStoreActionStore;
        pass.depthAttachment.clearDepth = 1;
        counting.frontFaceStencil = counting.backFaceStencil = nil;
        id<MTLDepthStencilState> less = [gDevice newDepthStencilStateWithDescriptor:counting];
        scene("depthonly", pass, @{}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:marks];
            [e setDepthStencilState:less];
            [e setVertexBuffer:path offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:24];
        });
        MTLRenderPassDescriptor *second = colourPass(@[t], MTLClearColorMake(0, 0, 0, 1));
        second.depthAttachment.texture = z;
        second.depthAttachment.loadAction = MTLLoadActionLoad;
        scene("depthonly2", second, @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:draws];
            [e setDepthStencilState:less];
            [e setVertexBuffer:everywhere offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
    }
    {   // functions of a picture that choose the buffer they read from
        float numbers[4][16];
        for (int k = 0; k < 64; k++) {
            numbers[k / 16][k % 16] = (float)(k * 37 % 64) / 64;
        }
        const float corners[2][6][4] = {{{9, 9, 9, 9}, {0.9f, -0.8f, 0, 1}, {9, 9, 9, 9}, {0.8f, 0.7f, 1, 0}},
                                        {{-0.9f, -0.7f, 1, 1}, {9, 9, 9, 9}, {-0.8f, 0.9f, 0.5f, 0.5f}, {9, 9, 9, 9}}};
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLRenderPipelineState> p = pipeline(@"scene_chooses", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:@"scene_chooses_vertex"];
            d.vertexDescriptor = nil;
        });
        id<MTLBuffer> from[6];
        for (int k = 0; k < 6; k++) {
            from[k] = k < 4 ? [gDevice newBufferWithBytes:numbers[k] length:64 options:0] : [gDevice newBufferWithBytes:corners[k - 4] length:96 options:0];
        }
        id<MTLBuffer> __strong *const all = from;
        scene("chooses", colourPass(@[t], MTLClearColorMake(0, 0.5, 0, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:all[4] offset:0 atIndex:1];
            [e setVertexBuffer:all[5] offset:0 atIndex:2];
            for (NSUInteger k = 0; k < 4; k++) {
                [e setFragmentBuffer:all[k] offset:0 atIndex:k];
            }
            [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
        });
    }
    {   // one sampler for textures of several widths: each comes back as wide as it is
        const MTLPixelFormat wide = MTLPixelFormatRGBA32Float;
        const struct { MTLPixelFormat format; NSUInteger bytes; } kinds[4] = {{MTLPixelFormatRGBA8Unorm, 4}, {MTLPixelFormatRG32Float, 8},
                                                                              {MTLPixelFormatDepth32Float, 4}, {MTLPixelFormatR32Uint, 4}};
        NSMutableArray<id<MTLTexture>> *read = [NSMutableArray array];
        for (int k = 0; k < 4; k++) {
            uint32_t pixels[16 * 16 * 2];
            for (int i = 0; i < 16 * 16 * 2; i++) {
                const float f = k == 1 ? 1000.0f + (float)i * 0.0371f : (float)i / 517;
                pixels[i] = k == 0 ? (uint32_t)i * 2654435761u : k == 3 ? 70000 + (uint32_t)i * 1001 : 0;
                if (k == 1 || k == 2) {
                    memcpy(&pixels[i], &f, 4);
                }
            }
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:kinds[k].format width:16 height:16 mipmapped:NO];
            d.usage = MTLTextureUsageShaderRead;
            [read addObject:[gDevice newTextureWithDescriptor:d]];
            [read[(NSUInteger)k] replaceRegion:MTLRegionMake2D(0, 0, 16, 16) mipmapLevel:0 withBytes:pixels bytesPerRow:16 * kinds[k].bytes];
        }
        id<MTLTexture> t = texture(wide, 1, MTLTextureUsageShaderRead);
        id<MTLRenderPipelineState> p = pipeline(@"scene_one_sampler", &wide, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        scene("onesampler", colourPass(@[t], MTLClearColorMake(0, 0, 0, 0)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:everywhere offset:0 atIndex:0];
            for (NSUInteger k = 0; k < 4; k++) {
                [e setFragmentTexture:read[k] atIndex:k];
            }
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
    }
    gSide = 256;
    NSMutableData *old = [NSMutableData dataWithLength:256 * 256 * 4];
    for (uint32_t k = 0; k < 256 * 256; k++) {
        ((uint32_t *)old.mutableBytes)[k] = (k * 2654435761u >> 8) | 0xff000000;
    }
    // A pass that is smaller than its picture: what is outside stays, and the drawing is as large as the pass. (With a clear Apple's
    // GPUs clear to the edge of a tile of theirs: there the pass ends at one, and at one of V3D's.)
    for (int clears = 0; clears < 2; clears++) {
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        [t replaceRegion:MTLRegionMake2D(0, 0, 256, 256) mipmapLevel:0 withBytes:old.bytes bytesPerRow:256 * 4];
        MTLRenderPassDescriptor *pass = colourPass(@[t], MTLClearColorMake(0, 0, 1, 1));
        pass.colorAttachments[0].loadAction = clears ? MTLLoadActionClear : MTLLoadActionLoad;
        pass.renderTargetWidth = clears ? 128 : 102;
        pass.renderTargetHeight = clears ? 64 : 70;
        struct Vertex exact[3];
        for (int k = 0; k < 3; k++) {
            exact[k] = corner[k];
            exact[k].position[0] = exactly(corner[k].position[0], (float)pass.renderTargetWidth);
            exact[k].position[1] = exactly(corner[k].position[1], (float)pass.renderTargetHeight);
        }
        id<MTLBuffer> moved = vertices(exact, 3);
        scene(clears ? "smallerclear" : "smaller", pass, @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:plain];
            [e setVertexBuffer:moved offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
    // As Core Animation has them: a texture that is larger than what is drawn into it, sampled after each pass. The plug-in keeps the GPU's copy
    // of it and makes only the strips at the pass's edges anew; tools/gpu-linux.py says where the copy that the GPU stored is not right.
    const struct { NSUInteger width, height, passWidth, passHeight; } kLarger[] = {{192, 192, 97, 98}, {320, 256, 320, 200}, {256, 64, 131, 64}, {60, 60, 33, 21}};
    for (unsigned k = 0; k < sizeof(kLarger) / sizeof(kLarger[0]); k++) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:bgra width:kLarger[k].width height:kLarger[k].height mipmapped:NO];
        d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
        d.storageMode = MTLStorageModeShared;
        id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
        NSMutableData *before = [NSMutableData dataWithLength:d.width * d.height * 4];
        for (uint32_t i = 0; i < d.width * d.height; i++) {
            ((uint32_t *)before.mutableBytes)[i] = (i * 2654435761u >> 8) | 0xff000000;
        }
        [t replaceRegion:MTLRegionMake2D(0, 0, d.width, d.height) mipmapLevel:0 withBytes:before.bytes bytesPerRow:d.width * 4];
        id<MTLRenderPipelineState> sample = pipeline(@"scene_sample_all", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        id<MTLSamplerState> nearest = [gDevice newSamplerStateWithDescriptor:[MTLSamplerDescriptor new]];
        for (int step = 0; step < 5; step++) { // sampled, drawn into, sampled, drawn into, sampled
            snprintf(gName, sizeof(gName), "larger%u-%d", k, step);
            if (step % 2 == 0) {
                id<MTLTexture> seen = texture(bgra, 1, 0);
                scene(gName, colourPass(@[seen], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": seen}, ^(id<MTLRenderCommandEncoder> e) {
                    [e setRenderPipelineState:sample];
                    [e setVertexBuffer:everywhere offset:0 atIndex:0];
                    [e setFragmentTexture:t atIndex:0];
                    [e setFragmentSamplerState:nearest atIndex:0];
                    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
                });
                continue;
            }
            MTLRenderPassDescriptor *pass = colourPass(@[t], MTLClearColorMake(0, 0, 0, 1));
            pass.colorAttachments[0].loadAction = MTLLoadActionLoad;
            pass.renderTargetWidth = kLarger[k].passWidth;
            pass.renderTargetHeight = kLarger[k].passHeight;
            struct Vertex exact[3];
            for (int i = 0; i < 3; i++) {
                exact[i] = corner[step == 1 ? i : 2 - i];
                exact[i].position[0] = exactly(corner[i].position[0] * (step == 1 ? 1 : -1), (float)pass.renderTargetWidth);
                exact[i].position[1] = exactly(corner[i].position[1], (float)pass.renderTargetHeight);
            }
            id<MTLBuffer> moved = vertices(exact, 3);
            scene(gName, pass, @{}, ^(id<MTLRenderCommandEncoder> e) { // the next step shows what is in it
                [e setRenderPipelineState:plain];
                [e setVertexBuffer:moved offset:0 atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            });
        }
    }
    // The first of four samples of a depth and of a stencil, resolved by one pass and tried by the next
    const float steps[7] = {0.11f, 0.23f, 0.35f, 0.47f, 0.59f, 0.71f, 0.83f};
    struct Vertex slanted[21], whole[6];
    for (int k = 0; k < 21; k++) {
        const float turn = (float)(k / 3) * 0.7f + (float)(k % 3) * 2.1f, far = 0.45f + 0.07f * (float)(k / 3);
        slanted[k] = (struct Vertex){{exactly(far * cosf(turn), 256), exactly(far * sinf(turn), 256), steps[k / 3]}, {steps[k / 3], 1 - steps[k / 3], 0.5f, 1}};
    }
    for (int k = 0; k < 6; k++) {
        whole[k] = (struct Vertex){{k == 1 || k == 3 || k == 4 ? 1 : -1, k == 2 || k == 4 || k == 5 ? 1 : -1, 0.5f}, {1, 0.6f, 0.2f, 1}};
    }
    id<MTLBuffer> blades = vertices(slanted, 21), all = vertices(whole, 6);
    id<MTLRenderPipelineState> four = pipeline(@"scene_colour", &bgra, 1, both, both, 4, nil), one = pipeline(@"scene_colour", &bgra, 1, both, both, 1, nil);
    MTLDepthStencilDescriptor *state = [MTLDepthStencilDescriptor new];
    MTLStencilDescriptor *face = [MTLStencilDescriptor new];
    state.depthCompareFunction = MTLCompareFunctionLess;
    state.depthWriteEnabled = YES;
    face.depthStencilPassOperation = MTLStencilOperationReplace;
    state.frontFaceStencil = state.backFaceStencil = face;
    id<MTLDepthStencilState> writes = [gDevice newDepthStencilStateWithDescriptor:state];
    state.depthCompareFunction = MTLCompareFunctionGreater;
    face.stencilCompareFunction = MTLCompareFunctionLess; // the reference is less than what is there
    face.depthStencilPassOperation = MTLStencilOperationKeep;
    id<MTLDepthStencilState> tries = [gDevice newDepthStencilStateWithDescriptor:state];
    for (int late = 0; late < 2; late++) {
        id<MTLTexture> colours = texture(bgra, 4, 0), mixed = texture(bgra, 1, MTLTextureUsageShaderRead), t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLTexture> deep = texture(both, 4, 0), resolved = texture(both, 1, 0);
        MTLRenderPassDescriptor *pass = colourPass(@[colours], MTLClearColorMake(0, 0, 0, 1));
        pass.colorAttachments[0].resolveTexture = mixed;
        pass.colorAttachments[0].storeAction = late ? MTLStoreActionUnknown : MTLStoreActionMultisampleResolve;
        pass.depthAttachment.texture = pass.stencilAttachment.texture = deep;
        pass.depthAttachment.resolveTexture = pass.stencilAttachment.resolveTexture = resolved;
        pass.depthAttachment.loadAction = pass.stencilAttachment.loadAction = MTLLoadActionClear;
        pass.depthAttachment.storeAction = pass.stencilAttachment.storeAction = late ? MTLStoreActionUnknown : MTLStoreActionMultisampleResolve;
        pass.depthAttachment.clearDepth = 0.9;
        scene(late ? "resolvelate" : "resolvedeep", pass, @{@"resolved0": mixed}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:four];
            [e setDepthStencilState:writes];
            [e setVertexBuffer:blades offset:0 atIndex:0];
            for (uint32_t k = 0; k < 7; k++) {
                [e setStencilReferenceValue:k];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:3 * k vertexCount:3];
            }
            if (late) {
                [e setColorStoreAction:MTLStoreActionMultisampleResolve atIndex:0];
                [e setDepthStoreAction:MTLStoreActionMultisampleResolve];
                [e setStencilStoreAction:MTLStoreActionMultisampleResolve];
            }
        });
        MTLRenderPassDescriptor *next = colourPass(@[t], MTLClearColorMake(0, 0, 0, 1));
        next.depthAttachment.texture = next.stencilAttachment.texture = resolved;
        next.depthAttachment.loadAction = next.stencilAttachment.loadAction = MTLLoadActionLoad;
        next.depthAttachment.storeAction = next.stencilAttachment.storeAction = MTLStoreActionDontCare;
        scene(late ? "resolvelate2" : "resolvedeep2", next, @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:one];
            [e setDepthStencilState:tries];
            [e setStencilReferenceValue:1];
            [e setVertexBuffer:all offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
    }
    gSide = kSize;
    // quad groups and SIMD groups in fragment functions: all pixels of the squares at the triangles' edges count, helpers too
    NSString *const kinds[] = {@"scene_squares", @"scene_squares_left", @"scene_squares_turns", @"scene_slopes_turns", @"scene_places_left", @"scene_first"};
    const char *const kindNames[] = {"squares", "squaresleft", "squaresturns", "slopesturns", "placesleft", "firstpixel"};
    for (int k = 0; k < 6; k++) {
        const MTLPixelFormat whole = MTLPixelFormatRGBA32Uint;
        id<MTLRenderPipelineState> squares = pipeline(kinds[k], &whole, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        id<MTLTexture> t = texture(whole, 1, MTLTextureUsageShaderRead);
        uint32_t values[64];
        for (uint32_t i = 0; i < 64; i++) {
            values[i] = i * 7 + 1;
        }
        id<MTLBuffer> places = [gDevice newBufferWithBytes:values length:sizeof values options:MTLResourceStorageModeShared];
        MTLTextureDescriptor *small = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Uint width:8 height:8 mipmapped:NO];
        id<MTLTexture> table = [gDevice newTextureWithDescriptor:small];
        [table replaceRegion:MTLRegionMake2D(0, 0, 8, 8) mipmapLevel:0 withBytes:values bytesPerRow:32];
        scene(kindNames[k], colourPass(@[t], MTLClearColorMake(9, 9, 9, 9)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:squares];
            [e setFragmentTexture:table atIndex:0];
            [e setFragmentBuffer:places offset:0 atIndex:0];
            [e setFragmentBuffer:places offset:0 atIndex:1];
            [e setVertexBuffer:triangle offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
}

/// Windows as a compositor draws them, whose programs hand on the numbers of a texture as they come: the compiler gives a picture of 8 bits a
/// channel 16-bit floats then. Each is drawn that way, then by a program that calculates and gives 32-bit floats ("-whole"), and a third scene
/// says where the two are not the same to the bit ("-same": green, or red). Whatever this Mac's GPU makes of it, its two are the same too.
static void windowScenes(void)
{
    const MTLTextureUsage read = MTLTextureUsageShaderRead;
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm, none = MTLPixelFormatInvalid;
    gSide = 256;
    const struct Vertex quad[6] = {
        {{-1, -1, 0.5f}, {1, 1, 1, 1}}, {{1, -1, 0.5f}, {1, 1, 1, 1}}, {{-1, 1, 0.5f}, {1, 1, 1, 1}},
        {{1, -1, 0.5f}, {1, 1, 1, 1}}, {{1, 1, 0.5f}, {1, 1, 1, 1}}, {{-1, 1, 0.5f}, {1, 1, 1, 1}},
    };
    id<MTLBuffer> q = vertices(quad, 6);
    // every number of a channel with every alpha, one pixel each
    id<MTLTexture> every = filled([MTLTextureDescriptor texture2DDescriptorWithPixelFormat:bgra width:256 height:256 mipmapped:NO],
                                  ^(uint8_t *b, NSUInteger n, NSUInteger level) {
        for (NSUInteger i = 0; i < n / 4; i++) {
            const NSUInteger x = i % 256, y = i / 256;
            b[4 * i] = (uint8_t)x;
            b[4 * i + 1] = (uint8_t)(x + 7 * y);
            b[4 * i + 2] = noise(i, 311);
            b[4 * i + 3] = (uint8_t)y;
        }
    });
    void (^noisy)(uint8_t *, NSUInteger, NSUInteger) = ^(uint8_t *b, NSUInteger n, NSUInteger level) {
        for (NSUInteger i = 0; i < n; i++) {
            b[i] = noise(i, 312);
        }
    };
    id<MTLTexture> small = filled([MTLTextureDescriptor texture2DDescriptorWithPixelFormat:bgra width:32 height:32 mipmapped:NO], noisy);
    id<MTLTexture> under = filled([MTLTextureDescriptor texture2DDescriptorWithPixelFormat:bgra width:256 height:256 mipmapped:NO], noisy);
    MTLSamplerDescriptor *linear = [MTLSamplerDescriptor new];
    linear.minFilter = linear.magFilter = MTLSamplerMinMagFilterLinear;
    id<MTLSamplerState> mixes = [gDevice newSamplerStateWithDescriptor:linear], nearest = [gDevice newSamplerStateWithDescriptor:[MTLSamplerDescriptor new]];
    const struct { const char *name; NSString *function; __unsafe_unretained id<MTLTexture> texture; BOOL mixes, blends; NSUInteger samples; float aside; } windows[] = {
        {"window", @"scene_window_plain", every, NO, NO, 1, 0}, {"windowopaque", @"scene_window_opaque", every, NO, NO, 1, 0},
        {"windowover", @"scene_window_plain", every, NO, YES, 1, 0}, {"windowclamped", @"scene_window_clamped", every, NO, YES, 1, 0},
        // half a pixel aside: the middle of two pixels' numbers, which is often the middle of two of the picture's
        {"windowbetween", @"scene_window_plain", under, YES, NO, 1, 0.5f / 256}, {"windowlarge", @"scene_window_plain", small, YES, YES, 1, 0},
        {"window4", @"scene_window_plain", every, NO, YES, 4, 0},
    };
    for (size_t k = 0; k < sizeof(windows) / sizeof(windows[0]); k++) {
        id<MTLTexture> made[2];
        for (int whole = 0; whole < 2; whole++) {
            const NSUInteger samples = windows[k].samples;
            id<MTLTexture> t = made[whole] = texture(bgra, 1, read), m = samples > 1 ? texture(bgra, samples, 0) : nil;
            const BOOL blends = windows[k].blends, mixing = windows[k].mixes;
            const float aside = windows[k].aside;
            id<MTLTexture> window = windows[k].texture;
            id<MTLRenderPipelineState> below = pipeline(@"scene_window_opaque", &bgra, 1, none, none, samples, nil);
            id<MTLRenderPipelineState> p = pipeline([windows[k].function stringByAppendingString:whole ? @"_whole" : @""], &bgra, 1, none, none, samples,
                                                    !blends ? nil : ^(MTLRenderPipelineDescriptor *d) {
                d.colorAttachments[0].blendingEnabled = YES;
                d.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
                d.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
            });
            MTLRenderPassDescriptor *pass = colourPass(@[m ?: t], MTLClearColorMake(0.2, 0.4, 0.6, 1));
            if (m != nil) {
                pass.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
                pass.colorAttachments[0].resolveTexture = t;
            }
            snprintf(gName, sizeof(gName), "%s%s", windows[k].name, whole ? "-whole" : "");
            scene(gName, pass, @{m != nil ? @"resolved0" : @"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
                const float one = 1, straight[4] = {1.0f / 256, 1.0f / 256, 0, 0}, place[4] = {1.0f / 256, 1.0f / 256, aside, 0};
                [e setVertexBuffer:q offset:0 atIndex:0];
                [e setFragmentBytes:&one length:sizeof(one) atIndex:1];
                [e setFragmentSamplerState:nearest atIndex:0];
                if (blends) {
                    [e setRenderPipelineState:below];
                    [e setFragmentTexture:under atIndex:0];
                    [e setFragmentBytes:straight length:16 atIndex:0];
                    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
                }
                [e setRenderPipelineState:p];
                [e setFragmentTexture:window atIndex:0];
                [e setFragmentSamplerState:mixing ? mixes : nearest atIndex:0];
                [e setFragmentBytes:place length:16 atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            });
        }
        id<MTLTexture> same = texture(bgra, 1, read), first = made[0], second = made[1];
        id<MTLRenderPipelineState> compares = pipeline(@"scene_window_same", &bgra, 1, none, none, 1, nil);
        snprintf(gName, sizeof(gName), "%s-same", windows[k].name);
        scene(gName, colourPass(@[same], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": same}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:compares];
            [e setVertexBuffer:q offset:0 atIndex:0];
            [e setFragmentTexture:first atIndex:0];
            [e setFragmentTexture:second atIndex:1];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
    }
    gSide = kSize;
}

/// Passes that only clear a picture of 10 bits a channel, whose pixels the driver has as one word in the tile if they are 0 and 1
/// (RenderPass.m clearsWords), and such that look like it. Of another size than a tile's, and read by a pass after it.
static void tenClears(void)
{
    const MTLTextureUsage read = MTLTextureUsageShaderRead;
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm, none = MTLPixelFormatInvalid;
    const struct { const char *name; MTLPixelFormat format; MTLClearColor clear; } clears[] = {
        {"tenred", MTLPixelFormatBGR10A2Unorm, {1, 0, 0, 1}}, {"tenblue", MTLPixelFormatBGR10A2Unorm, {0, 0, 1, 0}},
        {"tenredrgb", MTLPixelFormatRGB10A2Unorm, {1, 0, 0, 1}}, {"tenyellow", MTLPixelFormatRGB10A2Unorm, {2, 1, -1, 1}},
        {"tengrey", MTLPixelFormatBGR10A2Unorm, {0.3, 0.6, 0.1, 1}},
    };
    const struct Vertex corners[3] = {{{-1, -1, 0.5f}, {0, 1, 1, 1}}, {{3, -1, 0.5f}, {2, 1, 1, 1}}, {{-1, 3, 0.5f}, {0, -1, 1, 1}}};
    id<MTLBuffer> q = vertices(corners, 3);
    id<MTLRenderPipelineState> reads = pipeline(@"scene_sample", &bgra, 1, none, none, 1, nil);
    id<MTLSamplerState> nearest = [gDevice newSamplerStateWithDescriptor:[MTLSamplerDescriptor new]];
    for (size_t k = 0; k < sizeof(clears) / sizeof(clears[0]); k++) {
        gSide = 200, gHigh = 72;
        id<MTLTexture> t = texture(clears[k].format, 1, read), u = texture(bgra, 1, read);
        for (int again = 0; again < 2; again++) { // the second time it has been sampled, and the pass stores into the copy for that as well
            snprintf(gName, sizeof(gName), "%s%s", clears[k].name, again ? "-again" : "");
            scene(gName, colourPass(@[t], again ? MTLClearColorMake(1, 1, 0, 1) : clears[k].clear), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {});
            snprintf(gName, sizeof(gName), "%s-read%s", clears[k].name, again ? "-again" : "");
            scene(gName, colourPass(@[u], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": u}, ^(id<MTLRenderCommandEncoder> e) {
                const float level = 0;
                [e setRenderPipelineState:reads];
                [e setVertexBuffer:q offset:0 atIndex:0];
                [e setFragmentTexture:t atIndex:0];
                [e setFragmentSamplerState:nearest atIndex:0];
                [e setFragmentBytes:&level length:sizeof(level) atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            });
        }
    }
    gSide = kSize, gHigh = 0;
    // beside another attachment
    id<MTLTexture> a = texture(bgra, 1, read), b = texture(MTLPixelFormatBGR10A2Unorm, 1, read);
    MTLRenderPassDescriptor *pass = colourPass(@[a, b], MTLClearColorMake(0.3, 0.6, 0.1, 1));
    pass.colorAttachments[1].clearColor = MTLClearColorMake(1, 0, 1, 0);
    scene("tenbeside", pass, @{@"colour0": a, @"colour1": b}, ^(id<MTLRenderCommandEncoder> e) {});
}

/// Every format of a colour attachment: cleared and drawn into, and drawn into over what is there, blended where the format can be
static void targetScenes(void)
{
    const MTLTextureUsage read = MTLTextureUsageShaderRead;
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm, none = MTLPixelFormatInvalid;
    const struct Vertex triangle[3] = {{{-0.8f, -0.8f, 0.5f}, {1, 0, 0, 1}}, {{0.8f, -0.8f, 0.5f}, {0, 1, 0, 0.5f}}, {{0, 0.8f, 0.5f}, {0, 0, 1, 0.25f}}};
    id<MTLBuffer> tri = vertices(triangle, 3);
    const struct Vertex quad[6] = {
        {{-1, -1, 0.5f}, {0.8f, 0.5f, 0.3f, 1}}, {{1, -1, 0.5f}, {0.8f, 0.5f, 0.3f, 1}}, {{-1, 1, 0.5f}, {0.4f, 0.5f, 0.9f, 0.5f}},
        {{1, -1, 0.5f}, {0.8f, 0.5f, 0.3f, 1}}, {{1, 1, 0.5f}, {0.4f, 0.5f, 0.9f, 0.5f}}, {{-1, 1, 0.5f}, {0.4f, 0.5f, 0.9f, 0.5f}},
    };
    id<MTLBuffer> q = vertices(quad, 6);
    const struct { MTLPixelFormat format; NSString *function; const char *name; char kind; } targets[] = {
        {MTLPixelFormatA8Unorm, @"scene_colour", "a8", 'u'}, {MTLPixelFormatR8Unorm, @"scene_colour", "r8", 'u'},
        {MTLPixelFormatRG8Unorm, @"scene_colour", "rg8", 'u'}, {MTLPixelFormatB5G6R5Unorm, @"scene_colour", "565", 'u'},
        {MTLPixelFormatABGR4Unorm, @"scene_colour", "4444", 'u'}, {MTLPixelFormatA1BGR5Unorm, @"scene_colour", "a1bgr5", 'u'},
        {MTLPixelFormatBGR5A1Unorm, @"scene_colour", "bgr5a1", 'u'}, {MTLPixelFormatRGB10A2Unorm, @"scene_colour", "rgb10a2", 'u'},
        {MTLPixelFormatBGR10A2Unorm, @"scene_colour", "bgr10a2", 'u'}, {MTLPixelFormatRG11B10Float, @"scene_colour", "rg11b10f", 'f'},
        {MTLPixelFormatR16Float, @"scene_colour", "r16f", 'f'}, {MTLPixelFormatRG16Float, @"scene_colour", "rg16f", 'f'},
        {MTLPixelFormatR32Float, @"scene_colour", "r32f", 'f'}, {MTLPixelFormatRG32Float, @"scene_colour", "rg32f", 'f'},
        {MTLPixelFormatRGBA32Float, @"scene_colour", "rgba32f", 'f'},
        {MTLPixelFormatR16Unorm, @"scene_colour", "r16", 'u'}, {MTLPixelFormatRG16Unorm, @"scene_colour", "rg16", 'u'},
        {MTLPixelFormatRGBA16Unorm, @"scene_colour", "rgba16", 'u'},
        {MTLPixelFormatR16Snorm, @"scene_signed", "r16s", 's'}, {MTLPixelFormatRG16Snorm, @"scene_signed", "rg16s", 's'},
        {MTLPixelFormatRGBA16Snorm, @"scene_signed", "rgba16s", 's'}, {MTLPixelFormatR8Snorm, @"scene_signed", "r8s", 's'},
        {MTLPixelFormatRG8Snorm, @"scene_signed", "rg8s", 's'}, {MTLPixelFormatRGBA8Snorm, @"scene_signed", "rgba8s", 's'},
        {MTLPixelFormatR8Uint, @"scene_uint4", "r8ui", 'i'}, {MTLPixelFormatR8Sint, @"scene_int4", "r8i", 'n'},
        {MTLPixelFormatRG8Uint, @"scene_uint4", "rg8ui", 'i'}, {MTLPixelFormatRG8Sint, @"scene_int4", "rg8i", 'n'},
        {MTLPixelFormatRGBA8Uint, @"scene_ushort4", "rgba8ui", 'i'}, {MTLPixelFormatRGBA8Sint, @"scene_short4", "rgba8i", 'n'},
        {MTLPixelFormatR16Uint, @"scene_uint4", "r16ui", 'i'}, {MTLPixelFormatR16Sint, @"scene_int4", "r16i", 'n'},
        {MTLPixelFormatRG16Uint, @"scene_ushort2", "rg16ui", 'i'}, {MTLPixelFormatRG16Sint, @"scene_short2", "rg16i", 'n'},
        {MTLPixelFormatRGBA16Uint, @"scene_uint4", "rgba16ui", 'i'}, {MTLPixelFormatRGBA16Sint, @"scene_int4", "rgba16i", 'n'},
        {MTLPixelFormatR32Uint, @"scene_uint4", "r32ui", 'i'}, {MTLPixelFormatR32Sint, @"scene_int4", "r32i", 'n'},
        {MTLPixelFormatRG32Uint, @"scene_uint4", "rg32ui", 'i'}, {MTLPixelFormatRG32Sint, @"scene_int4", "rg32i", 'n'},
        {MTLPixelFormatRGBA32Uint, @"scene_uint4", "rgba32ui", 'i'}, {MTLPixelFormatRGBA32Sint, @"scene_int4", "rgba32i", 'n'},
        {MTLPixelFormatRGB10A2Uint, @"scene_uint_small", "rgb10a2ui", 'i'},
    };
    for (size_t k = 0; k < sizeof(targets) / sizeof(targets[0]); k++) {
        const MTLPixelFormat format = targets[k].format;
        const char kind = targets[k].kind;
        const BOOL blends = kind == 'u' || kind == 'f' || kind == 's';
        char name[32];
        id<MTLRenderPipelineState> plain = pipeline(targets[k].function, &format, 1, none, none, 1, nil);
        id<MTLTexture> t = texture(format, 1, read);
        snprintf(name, sizeof(name), "%s-clear", targets[k].name);
        const MTLClearColor clear = kind == 'i' ? MTLClearColorMake(101, 3, 250, 2) : kind == 'n' ? MTLClearColorMake(-101, 3, -7, 120)
            : kind == 's' ? MTLClearColorMake(-0.6, 0.3, -1, 0.9) : MTLClearColorMake(0.7, 0.3, 0.1, 0.6);
        scene(name, colourPass(@[t], clear), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:plain];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });

        // over what is there: the destination's alpha is among the factors, which is 1 where the format has none
        id<MTLTexture> u = texture(format, 1, read);
        const NSUInteger row = kSize * kindOf(format)->bytes;
        NSMutableData *there = [NSMutableData dataWithLength:kSize * row];
        const char number = kindOf(format)->numbers[0];
        for (NSUInteger i = 0; i < there.length; i++) {
            ((uint8_t *)there.mutableBytes)[i] = noise(i, 4321);
        }
        for (NSUInteger i = 0; kind == 'f' && number == 'f' && i < there.length / 4; i++) {
            ((float *)there.mutableBytes)[i] = noise(i, 99) / 255.0f;
        }
        for (NSUInteger i = 0; kind == 'f' && number == 'e' && i < there.length / 2; i++) {
            ((__fp16 *)there.mutableBytes)[i] = (__fp16)(noise(i, 99) / 255.0f);
        }
        for (NSUInteger i = 0; format == MTLPixelFormatRG11B10Float && i < there.length / 4; i++) {
            ((uint32_t *)there.mutableBytes)[i] = 0x3a0u >> (noise(i, 99) & 1) | (0x380u - (noise(i, 98) & 63)) << 11 | (0x1c0u - (noise(i, 97) & 31)) << 22;
        }
        [u replaceRegion:MTLRegionMake2D(0, 0, kSize, kSize) mipmapLevel:0 withBytes:there.bytes bytesPerRow:row];
        id<MTLRenderPipelineState> over = pipeline(targets[k].function, &format, 1, none, none, 1, !blends ? nil : ^(MTLRenderPipelineDescriptor *d) {
            d.colorAttachments[0].blendingEnabled = YES;
            d.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorDestinationAlpha;
            d.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
            d.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOneMinusDestinationAlpha;
            d.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorBlendAlpha;
        });
        snprintf(name, sizeof(name), "%s-over", targets[k].name);
        MTLRenderPassDescriptor *pass = colourPass(@[u], clear);
        pass.colorAttachments[0].loadAction = MTLLoadActionLoad;
        scene(name, pass, @{@"colour0": u}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:over];
            [e setBlendColorRed:0.1f green:0.2f blue:0.3f alpha:0.8f];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            // and once more, over what the first draw made; not in 10 bits, whose 2 bits of alpha the GPU has as 16 until the pass ends
            if (format == MTLPixelFormatRGB10A2Unorm || format == MTLPixelFormatBGR10A2Unorm) {
                return;
            }
            [e setVertexBuffer:q offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });

        if (format == MTLPixelFormatRG16Uint) {   // and what was drawn into it, read by a later pass
            id<MTLTexture> v = texture(bgra, 1, read);
            id<MTLRenderPipelineState> places = pipeline(@"scene_places", &bgra, 1, none, none, 1, nil);
            scene("rg16ui-read", colourPass(@[v], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": v}, ^(id<MTLRenderCommandEncoder> e) {
                [e setRenderPipelineState:places];
                [e setFragmentTexture:t atIndex:0];
                [e setVertexBuffer:q offset:0 atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            });
        }
    }

    // a second colour for blending, for one sample a pixel and for four, and in sRGB
    const struct { MTLPixelFormat format; NSUInteger samples; const char *name; } duals[] = {
        {MTLPixelFormatBGRA8Unorm, 1, "dual"}, {MTLPixelFormatBGRA8Unorm, 4, "dual4"}, {MTLPixelFormatBGRA8Unorm_sRGB, 1, "dualsrgb"},
        {MTLPixelFormatRGBA16Float, 1, "dual16f"},
    };
    for (size_t k = 0; k < sizeof(duals) / sizeof(duals[0]); k++) {
        const MTLPixelFormat format = duals[k].format;
        id<MTLTexture> t = texture(format, 1, read), m = duals[k].samples > 1 ? texture(format, duals[k].samples, 0) : nil;
        id<MTLRenderPipelineState> p = pipeline(@"scene_dual", &format, 1, none, none, duals[k].samples, ^(MTLRenderPipelineDescriptor *d) {
            d.colorAttachments[0].blendingEnabled = YES;
            d.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorOne;
            d.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSource1Color;
            d.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorSource1Alpha;
            d.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSource1Alpha;
        });
        MTLRenderPassDescriptor *pass = colourPass(@[m ?: t], MTLClearColorMake(0.9, 0.5, 0.2, 1));
        if (m != nil) {
            pass.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
            pass.colorAttachments[0].resolveTexture = t;
        }
        scene(duals[k].name, pass, @{m != nil ? @"resolved0" : @"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [e setVertexBuffer:q offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
    }

    // more than 1, added twice, and then a half of it: a half where the format's most is 1
    const struct { MTLPixelFormat format; const char *name; } mosts[] = {
        {MTLPixelFormatBGRA8Unorm, "most8"}, {MTLPixelFormatBGR10A2Unorm, "most10"}, {MTLPixelFormatBGRA8Unorm_sRGB, "mostsrgb"},
        {MTLPixelFormatRGBA16Float, "most16f"}, {MTLPixelFormatRGBA16Unorm, "most16"},
    };
    for (size_t k = 0; k < sizeof(mosts) / sizeof(mosts[0]); k++) {
        const MTLPixelFormat format = mosts[k].format;
        id<MTLTexture> t = texture(format, 1, read);
        id<MTLRenderPipelineState> add = pipeline(@"scene_double", &format, 1, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.colorAttachments[0].blendingEnabled = YES;
            d.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOne;
            d.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOne;
        });
        id<MTLRenderPipelineState> part = pipeline(@"scene_colour", &format, 1, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.colorAttachments[0].blendingEnabled = YES;
            d.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorZero;
            d.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorZero;
            d.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorSourceColor;
            d.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorSourceAlpha;
        });
        scene(mosts[k].name, colourPass(@[t], MTLClearColorMake(0.1, 0.1, 0.1, 0.1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:add];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [e setRenderPipelineState:part];
            [e setVertexBuffer:q offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
    }
    windowScenes();
    tenClears();
}

/// A place in a picture of 64 pixels as one of the vertex function's results, for corners in steps of 1/64 of a pixel: both GPUs then have
/// the same edges, whichever of a pixel's four samples they pass by (steps of 1/16 where a viewport is a quarter of the picture)
#define AT(pixels) ((pixels) / 32.0f - 1)

/// A triangle and a quad for the scenes of stages
static const struct Vertex kStageTriangle[3] = {
    {{AT(5.4375f), AT(6.6875f), 0.5f}, {1, 0.25f, 0, 1}}, {{AT(59.8125f), AT(18.875f), 0.25f}, {0, 1, 0.25f, 0.5f}},
    {{AT(25.25f), AT(61.125f), 0.75f}, {0.25f, 0, 1, 0.75f}},
};
static const struct Vertex kStageQuad[6] = {
    {{-1, -1, 0.5f}, {0.8f, 0.5f, 0.3f, 1}}, {{1, -1, 0.5f}, {0.8f, 0.5f, 0.3f, 1}}, {{-1, 1, 0.5f}, {0.4f, 0.5f, 0.9f, 0.5f}},
    {{1, -1, 0.5f}, {0.8f, 0.5f, 0.3f, 1}}, {{1, 1, 0.5f}, {0.4f, 0.5f, 0.9f, 0.5f}}, {{-1, 1, 0.5f}, {0.4f, 0.5f, 0.9f, 0.5f}},
};

/// What functions of render stages give the GPU and take from it beside colours and depths
static void stageScenes(void)
{
    const MTLTextureUsage read = MTLTextureUsageShaderRead;
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm, none = MTLPixelFormatInvalid, deep = MTLPixelFormatDepth32Float;
    id<MTLBuffer> tri = vertices(kStageTriangle, 3), quad = vertices(kStageQuad, 6);

    // one draw of a triangle, for one sample a pixel and for four: the samples of a pixel, the primitive's number, planes
    const struct { const char *name; NSString *vertex, *fragment; NSUInteger samples; BOOL depth, quad; } ones[] = {
        {"mask1", nil, @"stage_mask", 1, NO, YES}, {"mask4", nil, @"stage_mask", 4, NO, YES}, {"maskz4", nil, @"stage_mask", 4, YES, YES},
        {"maskin1", nil, @"stage_mask_in", 1, NO, NO}, {"maskin4", nil, @"stage_mask_in", 4, NO, NO},
        {"maskboth1", nil, @"stage_mask_both", 1, NO, NO}, {"maskboth4", nil, @"stage_mask_both", 4, NO, NO},
        {"sampleid1", nil, @"stage_sample_id", 1, NO, NO}, {"sampleid4", nil, @"stage_sample_id", 4, NO, NO},
        {"sampleplace1", nil, @"stage_sample_place", 1, NO, NO}, {"sampleplace4", nil, @"stage_sample_place", 4, NO, NO},
        {"sampleown4", nil, @"stage_sample_own", 4, NO, NO},
        {"truths1", @"stage_truths_vertex", @"stage_truths", 1, NO, YES}, {"quadindex1", nil, @"stage_quad_index", 1, NO, NO}, {"quadindex4", nil, @"stage_quad_index", 4, NO, NO},
        {"middle4", @"stage_taken_vertex", @"stage_middle", 4, NO, NO}, {"centroid1", @"stage_taken_vertex", @"stage_centroid", 1, NO, NO},
        {"centroid4", @"stage_taken_vertex", @"stage_centroid", 4, NO, NO}, {"each1", @"stage_each_vertex", @"stage_each", 1, NO, NO},
        {"each4", @"stage_each_vertex", @"stage_each", 4, NO, NO}, {"eachmiddle4", @"stage_each_vertex", @"stage_each_middle", 4, NO, NO},
        {"pulledmid1", @"stage_taken_vertex", @"stage_pulled_middle", 1, NO, NO}, {"pulledmid4", @"stage_taken_vertex", @"stage_pulled_middle", 4, NO, NO},
        {"pulledcent1", @"stage_taken_vertex", @"stage_pulled_centroid", 1, NO, NO}, {"pulledcent4", @"stage_taken_vertex", @"stage_pulled_centroid", 4, NO, NO},
        {"pulledoff1", @"stage_taken_vertex", @"stage_pulled_offset", 1, NO, NO}, {"pulledoff4", @"stage_taken_vertex", @"stage_pulled_offset", 4, NO, NO},
        {"pulledsamp1", @"stage_taken_vertex", @"stage_pulled_sample", 1, NO, NO}, {"pulledsamp4", @"stage_taken_vertex", @"stage_pulled_sample", 4, NO, NO},
        {"pulledeach1", @"stage_taken_vertex", @"stage_pulled_each", 1, NO, NO}, {"pulledeach4", @"stage_taken_vertex", @"stage_pulled_each", 4, NO, NO},
        {"pulledown2", @"stage_taken_vertex", @"stage_pulled_own", 2, NO, NO}, {"pulledown4", @"stage_taken_vertex", @"stage_pulled_own", 4, NO, NO},
        {"clip1", @"stage_clipped", @"scene_colour", 1, NO, NO}, {"clip4", @"stage_clipped", @"scene_colour", 4, NO, NO},
        {"cliponce1", @"stage_clipped_once", @"scene_colour", 1, NO, NO}, {"cliponce4", @"stage_clipped_once", @"scene_colour", 4, NO, NO},
        {"clipz1", @"stage_clipped", @"scene_colour", 1, YES, NO}, {"clipz4", @"stage_clipped", @"scene_colour", 4, YES, NO},
        {"clipdepth1", @"stage_clipped", nil, 1, YES, NO}, {"clipdepth4", @"stage_clipped", nil, 4, YES, NO},
        {"clipearly1", @"stage_clipped", @"stage_early", 1, YES, NO}, {"clipearly4", @"stage_clipped", @"stage_early", 4, YES, NO},
        {"manynames1", @"stage_many_vertex", @"stage_many", 1, NO, NO}, {"manynames4", @"stage_many_vertex", @"stage_many", 4, NO, NO},
        {"fullnames1", @"stage_full_vertex", @"stage_full", 1, NO, NO}, {"fullnames4", @"stage_full_vertex", @"stage_full", 4, NO, NO},
    };
    for (size_t k = 0; k < sizeof(ones) / sizeof(ones[0]); k++) {
        const NSUInteger samples = ones[k].samples;
        const MTLPixelFormat depth = ones[k].depth ? deep : none;
        NSString *function = ones[k].vertex;
        id<MTLBuffer> shape = ones[k].quad ? quad : tri;
        const NSUInteger corners = ones[k].quad ? 6 : 3;
        id<MTLTexture> t = texture(bgra, 1, read), many = samples > 1 ? texture(bgra, samples, 0) : nil;
        id<MTLRenderPipelineState> p = pipeline(ones[k].fragment, &bgra, 1, depth, none, samples, ^(MTLRenderPipelineDescriptor *d) {
            if (function != nil) {
                d.vertexFunction = [gLibrary newFunctionWithName:function];
            }
        });
        id<MTLRenderPipelineState> after = pipeline(@"scene_colour", &bgra, 1, depth, none, samples, nil);
        MTLRenderPassDescriptor *pass = colourPass(@[many ?: t], MTLClearColorMake(0.1, 0.1, 0.1, 1));
        if (many != nil) {
            pass.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
            pass.colorAttachments[0].resolveTexture = t;
        }
        id<MTLDepthStencilState> writes = nil, behind = nil;
        if (ones[k].depth) {
            pass.depthAttachment.texture = texture(deep, samples, 0);
            pass.depthAttachment.loadAction = MTLLoadActionClear;
            pass.depthAttachment.clearDepth = 1;
            MTLDepthStencilDescriptor *z = [MTLDepthStencilDescriptor new];
            z.depthCompareFunction = MTLCompareFunctionLess;
            z.depthWriteEnabled = YES;
            writes = [gDevice newDepthStencilStateWithDescriptor:z];
            behind = writes;
        }
        scene(ones[k].name, pass, @{many != nil ? @"resolved0" : @"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            if (writes != nil) {
                [e setDepthStencilState:writes];
            }
            [e setVertexBuffer:shape offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:corners];
            if (behind != nil) {
                // where the first left the depth as it was, one behind it shows
                [e setRenderPipelineState:after];
                [e setDepthStencilState:behind];
                [e setVertexBuffer:quad offset:0 atIndex:0];
                [e setDepthBias:1000 slopeScale:0 clamp:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            }
        });
    }

    {   // the same place worked out by two functions that do other things with it: with preserveInvariance they give the same to the last bit, so that a second pass over
        // the depths of the first finds each pixel again
        MTLCompileOptions *options = [MTLCompileOptions new];
        options.preserveInvariance = YES;
        id<MTLLibrary> library = [gDevice newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\n"
            "struct In { float3 position [[attribute(0)]]; float4 colour [[attribute(1)]]; };\nstruct Bare { float4 at [[position, invariant]]; };\n"
            "struct Full { float4 at [[position, invariant]]; float4 colour; float3 more; };\n"
            "static float4 placed(float3 p, constant float4x4 &m) { return m * float4(p * 1.1f + p.yzx * 0.3f, 1); }\n"
            "vertex Bare first(In in [[stage_in]], constant float4x4 &m [[buffer(1)]]) { return {placed(in.position, m)}; }\n"
            "vertex Full second(In in [[stage_in]], constant float4x4 &m [[buffer(1)]]) {\n"
            "    const float3 p = in.position * 1.1f; const float4 at = placed(in.position, m);\n"
            "    return {at, in.colour + at * 0.1f, p + m[0].xyz * p.x + in.position.yzx * 0.3f}; }\n"
            "fragment float4 shown(Full in [[stage_in]]) { return in.colour + 0.1f * in.more.xyzx; }" options:options error:NULL];
        id<MTLTexture> t = texture(bgra, 1, read);
        id<MTLRenderPipelineState> bare = pipeline(nil, &bgra, 1, deep, none, 1, ^(MTLRenderPipelineDescriptor *d) { d.vertexFunction = [library newFunctionWithName:@"first"]; });
        id<MTLRenderPipelineState> full = pipeline(nil, &bgra, 1, deep, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [library newFunctionWithName:@"second"];
            d.fragmentFunction = [library newFunctionWithName:@"shown"];
        });
        const struct { float of[16]; } turn = {{0.71f, 0.13f, 0.21f, 0.11f, -0.17f, 0.69f, 0.19f, 0.07f, 0.05f, -0.03f, 0.37f, 0.23f, 0.03f, 0.07f, 0.31f, 1.07f}};
        MTLRenderPassDescriptor *pass = colourPass(@[t], MTLClearColorMake(0.1, 0.1, 0.1, 1));
        pass.depthAttachment.texture = texture(deep, 1, 0);
        pass.depthAttachment.loadAction = MTLLoadActionClear;
        pass.depthAttachment.clearDepth = 1;
        MTLDepthStencilDescriptor *z = [MTLDepthStencilDescriptor new];
        z.depthCompareFunction = MTLCompareFunctionLess;
        z.depthWriteEnabled = YES;
        id<MTLDepthStencilState> lays = [gDevice newDepthStencilStateWithDescriptor:z];
        z.depthCompareFunction = MTLCompareFunctionEqual;
        z.depthWriteEnabled = NO;
        id<MTLDepthStencilState> finds = [gDevice newDepthStencilStateWithDescriptor:z];
        scene("invariant1", pass, @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setVertexBuffer:quad offset:0 atIndex:0];
            [e setVertexBytes:&turn length:sizeof(turn) atIndex:1];
            [e setRenderPipelineState:bare];
            [e setDepthStencilState:lays];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            [e setRenderPipelineState:full];
            [e setDepthStencilState:finds];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
    }

    {   // attributes of truths, a triangle for each number: 0 and 2 are false, 1 and -127 true
        id<MTLTexture> t = texture(bgra, 1, read);
        id<MTLRenderPipelineState> p = pipeline(@"stage_flat", &bgra, 1, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:@"stage_truth_vertex"];
            d.vertexDescriptor.attributes[2].format = MTLVertexFormatChar;
            d.vertexDescriptor.attributes[2].bufferIndex = 1;
            d.vertexDescriptor.attributes[3].format = MTLVertexFormatShort2;
            d.vertexDescriptor.attributes[3].bufferIndex = 1;
            d.vertexDescriptor.attributes[3].offset = 4;
            d.vertexDescriptor.layouts[1].stride = 8;
        });
        struct Vertex corners[12];
        struct { int8_t one, rest[3]; int16_t two[2]; } truths[12];
        for (int i = 0; i < 12; i++) {
            const int row = i / 3;
            corners[i] = kStageTriangle[i % 3];
            corners[i].position[1] = corners[i].position[1] / 4 + (float)row / 2 - 0.75f;
            truths[i].one = (const int8_t[]){0, 1, 2, -127}[row];
            truths[i].two[0] = (const int16_t[]){256, 257, 0, -1}[row];
            truths[i].two[1] = (const int16_t[]){-2, 3, 1, 512}[row];
        }
        id<MTLBuffer> places = vertices(corners, 12), numbers = [gDevice newBufferWithBytes:truths length:sizeof(truths) options:0];
        scene("truthattribute", colourPass(@[t], MTLClearColorMake(0.1, 0.1, 0.1, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:places offset:0 atIndex:0];
            [e setVertexBuffer:numbers offset:0 atIndex:1];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:12];
        });
    }

    {   // what is in the attachment already, for each of four samples
        id<MTLTexture> t = texture(bgra, 1, read), many = texture(bgra, 4, 0);
        id<MTLRenderPipelineState> first = pipeline(@"scene_colour", &bgra, 1, none, none, 4, nil), then = pipeline(@"stage_fetch", &bgra, 1, none, none, 4, nil);
        MTLRenderPassDescriptor *pass = colourPass(@[many], MTLClearColorMake(0.1, 0.1, 0.1, 1));
        pass.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
        pass.colorAttachments[0].resolveTexture = t;
        scene("fetch4", pass, @{@"resolved0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:first];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [e setRenderPipelineState:then];
            [e setVertexBuffer:quad offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
    }

    // the primitive's number: of a list, a strip, with indices, of two instances, and in a second draw
    for (NSUInteger samples = 1; samples <= 4; samples += 3) {
        struct Vertex zigzag[34];
        for (int i = 0; i < 34; i++) {
            zigzag[i] = (struct Vertex){{AT(1.015625f + 1.859375f * (float)i), i & 1 ? 0.25f : -0.3125f, 0.5f}, {(float)(i & 3) / 3, 0.5f, 0.25f, 1}};
        }
        uint16_t indices[30];
        for (int i = 0; i < 30; i++) {
            indices[i] = (uint16_t)(i / 3 * 2 + i % 3);
        }
        id<MTLBuffer> strip = vertices(zigzag, 34), index = [gDevice newBufferWithBytes:indices length:sizeof(indices) options:MTLResourceStorageModeShared];
        id<MTLTexture> t = texture(bgra, 1, read), many = samples > 1 ? texture(bgra, samples, 0) : nil;
        id<MTLRenderPipelineState> p = pipeline(@"stage_primitive", &bgra, 1, none, none, samples, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:@"stage_rows"];
        });
        MTLRenderPassDescriptor *pass = colourPass(@[many ?: t], MTLClearColorMake(0.1, 0.1, 0.1, 1));
        if (many != nil) {
            pass.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
            pass.colorAttachments[0].resolveTexture = t;
        }
        // Where two triangles meet in a pixel of four samples, an Apple M-series GPU gives a function some of the samples with the other
        // triangle's number, not with the one whose colour it hands over there: what it draws with flat colours of the same numbers is
        // what the numbers are compared with, for the strip
        id<MTLRenderPipelineState> flat = pipeline(@"stage_flat", &bgra, 1, none, none, samples, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:@"stage_rows_flat"];
        });
        scene(samples == 1 ? "flat1" : "flat4", pass, @{many != nil ? @"resolved0" : @"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:flat];
            [e setVertexBuffer:strip offset:0 atIndex:0];
            const float row = 0;
            [e setVertexBytes:&row length:4 atIndex:1];
            [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:34 instanceCount:2];
        });
        scene(samples == 1 ? "primitive1" : "primitive4", pass, @{many != nil ? @"resolved0" : @"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:gSystem && samples > 1 ? flat : p];
            [e setVertexBuffer:strip offset:0 atIndex:0];
            float row = 0;
            [e setVertexBytes:&row length:4 atIndex:1];
            [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:34 instanceCount:2];
            if (samples > 1) {
                return;
            }
            row = 2;
            [e setVertexBytes:&row length:4 atIndex:1];
            [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:30 indexType:MTLIndexTypeUInt16 indexBuffer:index indexBufferOffset:0 instanceCount:2];
            row = 4;
            [e setVertexBytes:&row length:4 atIndex:1];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:3 vertexCount:30];
        });
    }
}

/// Resolves that the CPU makes of the samples that the pass stores: tools/linux-gpu.sh mixes those that come back from the Pi in the same
/// way, and tools/calls.m looks at what the driver makes of samples that it knows
static void resolveScenes(void)
{
    const MTLPixelFormat none = MTLPixelFormatInvalid, deep = MTLPixelFormatDepth32Float;
    id<MTLBuffer> tri = vertices(kStageTriangle, 3);
    const struct { const char *name; MTLPixelFormat format; } ones[] = {{"mixed32f", MTLPixelFormatRGBA32Float}, {"mixed32r", MTLPixelFormatR32Float},
        {"mixed16", MTLPixelFormatRGBA16Unorm}, {"mixed16s", MTLPixelFormatRG16Snorm}, {"mixed8s", MTLPixelFormatRGBA8Snorm}};
    for (size_t k = 0; k < sizeof(ones) / sizeof(ones[0]); k++) {
        id<MTLTexture> t = texture(ones[k].format, 1, 0), m = texture(ones[k].format, 4, 0);
        id<MTLRenderPipelineState> p = pipeline(@"scene_colour", &ones[k].format, 1, none, none, 4, nil);
        MTLRenderPassDescriptor *pass = colourPass(@[m], MTLClearColorMake(0.75, 0.5, 0.25, 0.25));
        pass.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
        pass.colorAttachments[0].resolveTexture = t;
        scene(ones[k].name, pass, @{@"mixed0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
    {   // which the GPU makes itself: ten bits from -0.75 to 1.25 without an alpha
        const MTLPixelFormat narrow = MTLPixelFormatBGR10_XR;
        id<MTLTexture> t = texture(narrow, 1, 0), m = texture(narrow, 4, 0);
        id<MTLRenderPipelineState> p = pipeline(@"scene_colour", &narrow, 1, none, none, 4, nil);
        MTLRenderPassDescriptor *pass = colourPass(@[m], MTLClearColorMake(-0.5, 1.1, 0.25, 1));
        pass.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
        pass.colorAttachments[0].resolveTexture = t;
        scene("narrowmean", pass, @{@"resolved0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm;
    for (int farthest = 0; farthest < 2; farthest++) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:deep width:kSize height:kSize mipmapped:NO];
        d.usage = MTLTextureUsageRenderTarget;
        d.storageMode = MTLStorageModeShared;
        id<MTLTexture> t = [gDevice newTextureWithDescriptor:d], c = texture(bgra, 4, 0);
        d.textureType = MTLTextureType2DMultisample;
        d.sampleCount = 4;
        d.storageMode = MTLStorageModePrivate;
        MTLDepthStencilDescriptor *z = [MTLDepthStencilDescriptor new];
        z.depthCompareFunction = MTLCompareFunctionLess;
        z.depthWriteEnabled = YES;
        id<MTLDepthStencilState> nearer = [gDevice newDepthStencilStateWithDescriptor:z];
        id<MTLRenderPipelineState> p = pipeline(@"scene_colour", &bgra, 1, deep, none, 4, nil);
        MTLRenderPassDescriptor *pass = colourPass(@[c], MTLClearColorMake(0, 0, 0, 1));
        pass.colorAttachments[0].storeAction = MTLStoreActionDontCare;
        pass.depthAttachment.texture = [gDevice newTextureWithDescriptor:d];
        pass.depthAttachment.resolveTexture = t;
        pass.depthAttachment.clearDepth = 1;
        pass.depthAttachment.loadAction = MTLLoadActionClear;
        pass.depthAttachment.storeAction = MTLStoreActionMultisampleResolve;
        pass.depthAttachment.depthResolveFilter = farthest ? MTLMultisampleDepthResolveFilterMax : MTLMultisampleDepthResolveFilterMin;
        scene(farthest ? "farthest" : "nearest", pass, @{farthest ? @"farthest" : @"nearest": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setDepthStencilState:nearer];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
}

/// The highest `bits` of a number of 8, repeated to fill all 8
static uint8_t repeated(uint8_t number, unsigned bits)
{
    uint8_t all = 0;
    for (int at = 8 - (int)bits; at > -(int)bits; at -= (int)bits) {
        const uint8_t high = number >> (8 - bits);
        all |= at >= 0 ? (uint8_t)(high << at) : (uint8_t)(high >> -at);
    }
    return all;
}

/// What else a pipeline can say: alpha to one, vertex formats that the program unpacks, no pixels at all
static void pipelineScenes(void)
{
    const MTLPixelFormat none = MTLPixelFormatInvalid;
    id<MTLBuffer> tri = vertices(kStageTriangle, 3), quad = vertices(kStageQuad, 6);
    // five bands whose alphas are none to four of four samples, and far from where one count becomes the next: there each GPU spreads
    // the pixels in its own way
    struct Vertex sides[30];
    const float alphas[5] = {0, 0.25f, 0.48f, 0.73f, 1};
    for (int k = 0; k < 30; k++) {
        sides[k] = kStageQuad[k % 6];
        sides[k].position[0] = AT(12 * (k / 6) + (sides[k].position[0] < 0 ? 0 : 12));
        sides[k].colour[3] = alphas[k / 6];
    }
    id<MTLBuffer> bands = vertices(sides, 30);
    const struct { const char *name; MTLPixelFormat format; NSUInteger samples; BOOL covers, second, keeps; } ones[] = {
        {"cover4", MTLPixelFormatBGRA8Unorm, 4, YES, NO, YES}, {"one", MTLPixelFormatBGRA8Unorm, 1, NO, NO, NO}, {"one4", MTLPixelFormatBGRA8Unorm, 4, NO, NO, NO}, {"onecover4", MTLPixelFormatBGRA8Unorm, 4, YES, NO, NO},
        {"onehalf", MTLPixelFormatRGBA16Float, 1, NO, NO, NO}, {"onedual", MTLPixelFormatBGRA8Unorm, 1, NO, YES, NO}, {"oneunorm16", MTLPixelFormatRGBA16Unorm, 1, NO, NO, NO},
        {"onealpha", MTLPixelFormatA8Unorm, 1, NO, NO, NO},
    };
    for (size_t k = 0; k < sizeof(ones) / sizeof(ones[0]); k++) {
        const __typeof__(ones[0]) *one = &ones[k];
        id<MTLTexture> t = texture(one->format, 1, MTLTextureUsageShaderRead), m = one->samples > 1 ? texture(one->format, one->samples, 0) : nil;
        id<MTLRenderPipelineState> p = pipeline(one->second ? @"scene_dual" : @"scene_colour", &one->format, 1, none, none, one->samples, ^(MTLRenderPipelineDescriptor *d) {
            d.alphaToOneEnabled = !one->keeps;
            d.alphaToCoverageEnabled = one->covers;
            d.colorAttachments[0].blendingEnabled = YES;
            d.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
            d.colorAttachments[0].destinationRGBBlendFactor = one->second ? MTLBlendFactorOneMinusSource1Alpha : MTLBlendFactorOneMinusSourceAlpha;
            d.colorAttachments[0].sourceAlphaBlendFactor = one->second ? MTLBlendFactorSource1Alpha : MTLBlendFactorSourceAlpha;
            d.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorZero;
        });
        MTLRenderPassDescriptor *pass = colourPass(@[m ?: t], MTLClearColorMake(0.9, 0.5, 0.2, 0.25));
        if (m != nil) {
            pass.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
            pass.colorAttachments[0].resolveTexture = t;
        }
        scene(one->name, pass, @{m != nil ? @"resolved0" : @"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:one->covers ? bands : tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:one->covers ? 30 : 3];
        });
    }
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm;
    {   // The 16 logic operations, a square for each, in formats of all kinds. Blending is asked for too: only floats blend. For formats with
        // fewer than 8 bits the numbers are ones whose 8 bits repeat those few: the V3D works with the format's own bits, as OpenGL has it,
        // and an Apple M4 with 8, which it rounds after the operation. Alpha is far from where one count of samples becomes the next.
        const struct { const char *name; MTLPixelFormat format; NSString *function; NSUInteger samples; BOOL covers; } logics[] = {
            {"logic8", bgra, @"scene_colour", 1, NO}, {"logicsrgb", MTLPixelFormatBGRA8Unorm_sRGB, @"scene_colour", 1, NO},
            {"logic10", MTLPixelFormatRGB10A2Unorm, @"scene_colour", 1, NO}, {"logic565", MTLPixelFormatB5G6R5Unorm, @"scene_colour", 1, NO},
            {"logic4444", MTLPixelFormatABGR4Unorm, @"scene_colour", 1, NO}, {"logic5551", MTLPixelFormatBGR5A1Unorm, @"scene_colour", 1, NO},
            {"logica8", MTLPixelFormatA8Unorm, @"scene_colour", 1, NO}, {"logic16", MTLPixelFormatRGBA16Unorm, @"scene_colour", 1, NO},
            {"logic8s", MTLPixelFormatRGBA8Snorm, @"scene_colour", 1, NO}, {"logic8ui", MTLPixelFormatRGBA8Uint, @"scene_bits", 1, NO},
            {"logic8i", MTLPixelFormatRGBA8Sint, @"scene_signed_bits", 1, NO}, {"logic32i", MTLPixelFormatR32Sint, @"scene_signed_bits", 1, NO},
            {"logic16f", MTLPixelFormatRGBA16Float, @"scene_colour", 1, NO}, {"logicfour", bgra, @"scene_colour", 4, NO},
            {"logiccovers", bgra, @"scene_colour", 4, YES},
        };
        for (size_t k = 0; k < sizeof(logics) / sizeof(logics[0]); k++) {
            const __typeof__(logics[0]) *one = &logics[k];
            const BOOL integer = ![one->function isEqual:@"scene_colour"];
            const unsigned all8[4] = {8, 8, 8, 8}, all4[4] = {4, 4, 4, 4}, green6[4] = {5, 6, 5, 8}, alpha1[4] = {5, 5, 5, 1};
            const unsigned *bits = one->format == MTLPixelFormatB5G6R5Unorm ? green6 : one->format == MTLPixelFormatABGR4Unorm ? all4
                : one->format == MTLPixelFormatBGR5A1Unorm ? alpha1 : all8;
            const uint8_t from[4] = {204, 15, 90, one->covers ? 122 : 240}, onto[4] = {170, 51, 204, 102};
            float drawn[4], there[4];
            for (int c = 0; c < 4; c++) {
                drawn[c] = repeated(from[c], bits[c]) / 255.0f;
                there[c] = repeated(onto[c], bits[c]) / 255.0f;
            }
            struct Vertex squares[16 * 6];
            for (int i = 0; i < 16 * 6; i++) {
                squares[i] = (struct Vertex){{AT(16 * (i / 6 % 4) + (kStageQuad[i % 6].position[0] < 0 ? 0 : 16)),
                                              AT(16 * (i / 24) + (kStageQuad[i % 6].position[1] < 0 ? 0 : 16)), 0.5f},
                                             {drawn[0], drawn[1], drawn[2], drawn[3]}};
            }
            id<MTLBuffer> v = vertices(squares, 16 * 6);
            id<MTLTexture> t = texture(one->format, 1, MTLTextureUsageShaderRead), m = one->samples > 1 ? texture(one->format, one->samples, 0) : nil;
            NSMutableArray<id<MTLRenderPipelineState>> *states = [NSMutableArray array];
            for (NSUInteger operation = 0; operation < 16; operation++) {
                [states addObject:pipeline(one->function, &one->format, 1, none, none, one->samples, ^(MTLRenderPipelineDescriptor *d) {
                    d.logicOperationEnabled = YES;
                    d.logicOperation = operation;
                    d.alphaToCoverageEnabled = one->covers;
                    d.colorAttachments[0].blendingEnabled = !integer;
                    d.colorAttachments[0].destinationRGBBlendFactor = d.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOne;
                })];
            }
            MTLRenderPassDescriptor *pass = colourPass(@[m ?: t], integer ? MTLClearColorMake(102, 51, 7, 85)
                                                                          : MTLClearColorMake(there[0], there[1], there[2], there[3]));
            if (m != nil) {
                pass.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
                pass.colorAttachments[0].resolveTexture = t;
            }
            scene(one->name, pass, @{m != nil ? @"resolved0" : @"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
                [e setVertexBuffer:v offset:0 atIndex:0];
                for (NSUInteger operation = 0; operation < 16; operation++) {
                    [e setRenderPipelineState:states[operation]];
                    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:6 * operation vertexCount:6];
                }
            });
        }
    }
    {   // a mask of a pipeline's samples, a part of them, and the vertex that a flat number is of: the first, then the last
        const struct { const char *name; uint64_t mask; float part; } masks[] = {{"onlysamples", 0xa, 1}, {"partsamples", UINT64_MAX, 0.75f}};
        for (int k = 0; k < 2; k++) {
            const __typeof__(masks[0]) *one = &masks[k];
            id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead), m = texture(bgra, 4, 0);
            id<MTLRenderPipelineState> p = pipeline(@"scene_colour", &bgra, 1, none, none, 4, ^(MTLRenderPipelineDescriptor *d) {
                d.sampleMask = one->mask;
                d.sampleCoverage = one->part;
            });
            MTLRenderPassDescriptor *pass = colourPass(@[m], MTLClearColorMake(0, 0, 0, 0));
            pass.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
            pass.colorAttachments[0].resolveTexture = t;
            scene(one->name, pass, @{@"resolved0": t}, ^(id<MTLRenderCommandEncoder> e) {
                [e setRenderPipelineState:p];
                [e setVertexBuffer:quad offset:0 atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            });
        }
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLRenderPipelineState> flat = pipeline(@"scene_flat", &bgra, 1, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:@"scene_flat_vertex"];
        });
        scene("provoking", colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:flat];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            for (NSUInteger k = 0; k < 2; k++) {
                [(id)e setProvokingVertexMode:k];
                [e setViewport:(MTLViewport){32.0 * (double)k, 0, 32, 32, 0, 1}];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                [e setViewport:(MTLViewport){32.0 * (double)k, 32, 32, 32, 0, 1}];
                [e drawPrimitives:MTLPrimitiveTypeLineStrip vertexStart:0 vertexCount:3];
            }
        });
    }
    {   // a function's two colours into the attachments that the encoder's map names: the other way round, then to a third one
        const MTLPixelFormat two[2] = {bgra, MTLPixelFormatRGBA32Float};
        id<MTLTexture> t[3] = {texture(two[1], 1, MTLTextureUsageShaderRead), texture(two[0], 1, MTLTextureUsageShaderRead),
                               texture(two[0], 1, MTLTextureUsageShaderRead)};
        id<MTLRenderPipelineState> p = pipeline(@"scene_pair", two, 2, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.colorAttachmentMappingState = 1;
            d.colorAttachments[0].writeMask = MTLColorWriteMaskRed | MTLColorWriteMaskBlue | MTLColorWriteMaskAlpha;
            d.colorAttachments[0].blendingEnabled = YES;
            d.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        });
        MTLRenderPassDescriptor *pass = colourPass(@[t[0], t[1], t[2]], MTLClearColorMake(0.1, 0.2, 0.3, 0.4));
        pass.supportColorAttachmentMapping = YES;
        id<MTLTexture> first = t[0], second = t[1], third = t[2];
        scene("mapped", pass, @{@"colour0": first, @"colour1": second, @"colour2": third}, ^(id<MTLRenderCommandEncoder> e) {
            MTLLogicalToPhysicalColorAttachmentMap *map = [MTLLogicalToPhysicalColorAttachmentMap new];
            [e setRenderPipelineState:p];
            [map setPhysicalIndex:0 forLogicalIndex:1];
            for (NSUInteger k = 1; k <= 2; k++) {
                [map setPhysicalIndex:k forLogicalIndex:0];
                [e setColorAttachmentMap:map];
                [e setVertexBuffer:k == 1 ? quad : tri offset:0 atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:k == 1 ? 6 : 3];
            }
        });
    }
    {   // the bytes of a BGRA pixel, floats of 11, 11 and 10 bits, and three that share an exponent
        const struct { float position[3]; uint8_t bgra[4]; uint32_t small, shared; } corners[3] = {
            {{AT(5.4375f), AT(6.6875f), 0.5f}, {255, 40, 10, 128}, 0x3c0 | 0x340u << 11 | 0x1c0u << 22, 0x100u | 0x80u << 9 | 0x1ffu << 18 | 15u << 27},
            {{AT(59.8125f), AT(18.875f), 0.5f}, {5, 250, 90, 255}, 0x200 | 0x3c0u << 11 | 0x1a0u << 22, 0x1ffu | 0x10u << 9 | 0x40u << 18 | 15u << 27},
            {{AT(25.25f), AT(61.125f), 0.5f}, {60, 5, 200, 0}, 0x380 | 0x3a0u << 11 | 0x1e0u << 22, 0x180u | 0x1ffu << 9 | 0x100u << 18 | 14u << 27}};
        id<MTLBuffer> v = [gDevice newBufferWithBytes:corners length:sizeof(corners) options:MTLResourceStorageModeShared];
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLRenderPipelineState> p = pipeline(@"stage_plain", &bgra, 1, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:@"stage_packed"];
            const MTLVertexFormat formats[3] = {MTLVertexFormatUChar4Normalized_BGRA, MTLVertexFormatFloatRG11B10, MTLVertexFormatFloatRGB9E5};
            for (NSUInteger k = 0; k < 3; k++) {
                d.vertexDescriptor.attributes[1 + k].format = formats[k];
                d.vertexDescriptor.attributes[1 + k].offset = 12 + 4 * k;
            }
            d.vertexDescriptor.layouts[0].stride = 24;
        });
        scene("packed", colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:v offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
    {   // what draws add to their numbers: from a vertex on, and with indices
        struct Vertex many[12];
        for (int k = 0; k < 12; k++) {
            many[k] = kStageTriangle[k % 3];
            many[k].position[0] = many[k].position[0] * 0.4f + (k / 3 % 2) - 0.5f;
            many[k].position[1] = many[k].position[1] * 0.4f + (k / 6) - 0.5f;
        }
        id<MTLBuffer> v = vertices(many, 12);
        const uint16_t numbers[3] = {0, 1, 2};
        id<MTLBuffer> indices = [gDevice newBufferWithBytes:numbers length:sizeof(numbers) options:MTLResourceStorageModeShared];
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLRenderPipelineState> p = pipeline(@"stage_plain", &bgra, 1, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:@"stage_bases"];
        });
        scene("bases", colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:v offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:3 vertexCount:3 instanceCount:1 baseInstance:5];
            [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:3 indexType:MTLIndexTypeUInt16 indexBuffer:indices indexBufferOffset:0 instanceCount:1
                          baseVertex:6 baseInstance:2];
            [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:3 indexType:MTLIndexTypeUInt16 indexBuffer:indices indexBufferOffset:0 instanceCount:1
                          baseVertex:9 baseInstance:0];
        });
        // and the same draws with their numbers in a buffer, where the last two are written by a job before the pass
        const MTLDrawPrimitivesIndirectArguments plain[2] = {{3, 1, 0, 0}, {3, 1, 3, 5}};
        const MTLDrawIndexedPrimitivesIndirectArguments indexed[2] = {{3, 1, 0, 6, 2}, {3, 1, 0, 9, 0}};
        id<MTLBuffer> said = [gDevice newBufferWithLength:256 options:MTLResourceStorageModeShared];
        memcpy(said.contents, plain, sizeof(plain));
        id<MTLBuffer> later = [gDevice newBufferWithBytes:indexed length:sizeof(indexed) options:MTLResourceStorageModeShared];
        id<MTLCommandBuffer> copies = [gQueue commandBuffer];
        id<MTLBlitCommandEncoder> copy = [copies blitCommandEncoder];
        [copy copyFromBuffer:later sourceOffset:0 toBuffer:said destinationOffset:64 size:sizeof(indexed)];
        [copy endEncoding];
        [copies commit];
        scene("basesindirect", colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:v offset:0 atIndex:0];
            for (NSUInteger k = 0; k < 2; k++) {
                [e drawPrimitives:MTLPrimitiveTypeTriangle indirectBuffer:said indirectBufferOffset:k * sizeof(plain[0])];
            }
            for (NSUInteger k = 0; k < 2; k++) {
                [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexType:MTLIndexTypeUInt16 indexBuffer:indices indexBufferOffset:0 indirectBuffer:said
                    indirectBufferOffset:64 + k * sizeof(indexed[0])];
            }
        });
    }
    {   // draws without pixels, whose function gives nothing back, as Metal wants it, around one with
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLRenderPipelineState> p = pipeline(@"scene_colour", &bgra, 1, none, none, 1, nil);
        id<MTLRenderPipelineState> without = pipeline(nil, &bgra, 1, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.rasterizationEnabled = NO;
            d.vertexFunction = [gLibrary newFunctionWithName:@"stage_nothing"];
        });
        scene("nopixels", colourPass(@[t], MTLClearColorMake(0.1, 0.1, 0.1, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setVertexBuffer:quad offset:0 atIndex:0];
            [e setRenderPipelineState:without];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            [e setRenderPipelineState:p];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [e setRenderPipelineState:without];
            [e setVertexBuffer:quad offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
    }
}

/// A texture of several pictures of 64 pixels, with something in each if the CPU can write it
static id<MTLTexture> layered(MTLTextureType type, MTLPixelFormat format, NSUInteger count, NSUInteger samples)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.textureType = type;
    d.pixelFormat = format;
    d.width = d.height = kSize;
    d.depth = type == MTLTextureType3D ? count : 1;
    d.arrayLength = type == MTLTextureType2DArray || type == MTLTextureType2DMultisampleArray ? count : 1;
    d.sampleCount = samples;
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    const BOOL ours = samples == 1 && format == MTLPixelFormatBGRA8Unorm;
    d.storageMode = ours ? MTLStorageModeShared : MTLStorageModePrivate;
    id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
    if (t == nil) {
        printf("scenes: FAILED: no texture of type %lu with %lu layers\n", (unsigned long)type, (unsigned long)count);
        gFailures++;
    }
    for (NSUInteger k = 0; ours && k < count; k++) {
        NSMutableData *bytes = [NSMutableData dataWithLength:kSize * kSize * 4];
        uint8_t *b = bytes.mutableBytes;
        for (NSUInteger i = 0; i < bytes.length; i++) {
            b[i] = (uint8_t)(i % 4 == 3 ? 255 : i / 4 % kSize * 2 + k * 40 + i % 4 * 20);
        }
        const BOOL deep = type == MTLTextureType3D;
        [t replaceRegion:MTLRegionMake3D(0, 0, deep ? k : 0, kSize, kSize, 1) mipmapLevel:0 slice:deep ? 0 : k withBytes:b bytesPerRow:kSize * 4
            bytesPerImage:kSize * kSize * 4];
    }
    return t;
}

/// Passes that draw into several layers, and draws that choose among several viewports
static void layerScenes(void)
{
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm, none = MTLPixelFormatInvalid, deep = MTLPixelFormatDepth32Float;
    id<MTLBuffer> tri = vertices(kStageTriangle, 3), quad = vertices(kStageQuad, 6);
    // how an instance's layer and viewport follow from its number, as the functions have it
    struct Choice {
        uint32_t layerStep, layerFirst, viewportStep, viewportFirst;
    };
    void (^choose)(id<MTLRenderCommandEncoder>, struct Choice) = ^(id<MTLRenderCommandEncoder> e, struct Choice c) {
        [e setVertexBytes:&c length:sizeof(c) atIndex:1];
    };
    const struct One {
        const char *name;
        MTLTextureType type;
        NSUInteger first, layers;       // the attachment's slice or plane, and how many are drawn into
        BOOL loads, depth, plain;       // plain: a vertex function that chooses no layer
        struct Choice choice;
        NSUInteger instances, samples;
    } ones[] = {
        {"layers", MTLTextureType2DArray, 0, 4, NO, NO, NO, {1, 0, 0, 0}, 4, 1},
        {"layersslice", MTLTextureType2DArray, 1, 3, NO, NO, NO, {1, 0, 0, 0}, 5, 1}, // two of the five instances to layers that are not there
        {"layersload", MTLTextureType2DArray, 0, 4, YES, NO, NO, {2, 1, 0, 0}, 2, 1},
        {"layersdepth", MTLTextureType2DArray, 0, 3, NO, YES, NO, {1, 0, 0, 0}, 9, 1},
        {"layerscube", MTLTextureTypeCube, 0, 6, NO, NO, NO, {5, 1, 0, 0}, 2, 1},
        {"layers3d", MTLTextureType3D, 2, 3, YES, NO, NO, {1, 0, 0, 0}, 3, 1},
        {"layersplain", MTLTextureType2DArray, 0, 3, NO, NO, YES, {1, 0, 0, 0}, 2, 1},
        {"layersnone", MTLTextureType2DArray, 1, 0, NO, NO, NO, {1, 0, 1, 1}, 3, 1}, // no pass of several layers: the choice is only read
        {"layerssamples", MTLTextureType2DArray, 0, 3, NO, YES, NO, {1, 0, 0, 0}, 3, 4},
    };
    for (size_t k = 0; k < sizeof(ones) / sizeof(ones[0]); k++) {
        const struct One *one = &ones[k];
        const NSUInteger count = one->type == MTLTextureTypeCube ? 6 : 5, layers = MAX(one->layers, (NSUInteger)1);
        id<MTLTexture> t = layered(one->type, bgra, count, 1);
        id<MTLTexture> many = one->samples > 1 ? layered(MTLTextureType2DMultisampleArray, bgra, count, one->samples) : nil;
        const BOOL solid = one->type == MTLTextureType3D;
        MTLRenderPassDescriptor *pass = colourPass(@[many ?: t], MTLClearColorMake(0.1, 0.1, 0.1, 1));
        pass.renderTargetArrayLength = one->layers;
        pass.colorAttachments[0].slice = solid ? 0 : one->first;
        pass.colorAttachments[0].depthPlane = solid ? one->first : 0;
        pass.colorAttachments[0].loadAction = one->loads ? MTLLoadActionLoad : MTLLoadActionClear;
        if (many != nil) {
            pass.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
            pass.colorAttachments[0].resolveTexture = t;
        }
        id<MTLDepthStencilState> nearer = nil;
        if (one->depth) {
            pass.depthAttachment.texture = layered(many != nil ? MTLTextureType2DMultisampleArray : MTLTextureType2DArray, deep, count, one->samples);
            pass.depthAttachment.loadAction = MTLLoadActionClear;
            pass.depthAttachment.clearDepth = 1;
            MTLDepthStencilDescriptor *z = [MTLDepthStencilDescriptor new];
            z.depthCompareFunction = MTLCompareFunctionLess;
            z.depthWriteEnabled = YES;
            nearer = [gDevice newDepthStencilStateWithDescriptor:z];
        }
        id<MTLRenderPipelineState> p = pipeline(one->plain ? @"scene_colour" : @"stage_layers_colour", &bgra, 1, one->depth ? deep : none, none, one->samples, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:one->plain ? @"scene_vertex" : @"stage_layers"];
            d.inputPrimitiveTopology = MTLPrimitiveTopologyClassTriangle;
        });
        NSMutableDictionary<NSString *, id<MTLTexture>> *pictures = [NSMutableDictionary dictionary];
        for (NSUInteger layer = 0; layer < layers; layer++) {
            pictures[[NSString stringWithFormat:@"%s0@%lu:%lu", many != nil ? "resolved" : "colour", (unsigned long)layer, (unsigned long)(layer + one->first)]] = t;
        }
        scene(one->name, pass, pictures, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            if (nearer != nil) {
                [e setDepthStencilState:nearer];
            }
            [e setVertexBuffer:tri offset:0 atIndex:0];
            choose(e, one->choice);
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:one->instances];
        });
    }

    {   // several viewports, each with a scissor or with the first; draws that choose none, or one that is not there; lines and points
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLRenderPipelineState> triangles = pipeline(@"stage_layers_colour", &bgra, 1, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:@"stage_layers"];
            d.inputPrimitiveTopology = MTLPrimitiveTopologyClassTriangle;
        });
        id<MTLRenderPipelineState> points = pipeline(@"stage_layers_colour", &bgra, 1, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:@"stage_layers_points"];
            d.inputPrimitiveTopology = MTLPrimitiveTopologyClassPoint;
        });
        id<MTLRenderPipelineState> plain = pipeline(@"scene_colour", &bgra, 1, none, none, 1, nil);
        scene("viewports", colourPass(@[t], MTLClearColorMake(0.1, 0.1, 0.1, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            const MTLViewport four[4] = {{0, 0, 32, 32, 0, 1}, {32, 0, 32, 32, 0, 1}, {0, 32, 32, 16, 0, 1}, {40, 40, 16, 24, 0, 0.5}};
            const MTLScissorRect rects[4] = {{0, 0, 64, 64}, {36, 4, 20, 20}, {0, 0, 20, 64}, {0, 0, 64, 60}};
            [e setViewports:four count:4];
            [e setScissorRects:rects count:4];
            [e setRenderPipelineState:triangles];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            choose(e, (struct Choice){0, 0, 1, 0});
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:3];
            choose(e, (struct Choice){0, 0, 0, 3});
            [e drawPrimitives:MTLPrimitiveTypeLineStrip vertexStart:0 vertexCount:3];
            [e setRenderPipelineState:plain];
            [e setScissorRect:(MTLScissorRect){2, 2, 6, 6}];
            [e setVertexBuffer:quad offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            [e setScissorRect:(MTLScissorRect){0, 0, 64, 64}];
            [e setRenderPipelineState:points];
            choose(e, (struct Choice){0, 0, 1, 0});
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypePoint vertexStart:0 vertexCount:3 instanceCount:6];
        });
    }
    {   // both: the viewports of each layer
        id<MTLTexture> t = layered(MTLTextureType2DArray, bgra, 3, 1);
        MTLRenderPassDescriptor *pass = colourPass(@[t], MTLClearColorMake(0.1, 0.1, 0.1, 1));
        pass.renderTargetArrayLength = 3;
        id<MTLRenderPipelineState> p = pipeline(@"stage_layers_colour", &bgra, 1, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:@"stage_layers"];
            d.inputPrimitiveTopology = MTLPrimitiveTopologyClassTriangle;
        });
        scene("layersports", pass, @{@"colour0@0": t, @"colour0@1": t, @"colour0@2": t}, ^(id<MTLRenderCommandEncoder> e) {
            const MTLViewport two[2] = {{0, 0, 32, 64, 0, 1}, {32, 0, 32, 64, 0, 1}};
            [e setViewports:two count:2];
            [e setRenderPipelineState:p];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            choose(e, (struct Choice){1, 0, 1, 0});
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:2];
            choose(e, (struct Choice){1, 0, 1, 1});
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:3];
        });
        {   // two views of two instances: one to other viewports, then one to other layers, then both to one place
            id<MTLRenderPipelineState> views = pipeline(@"stage_views_colour", &bgra, 1, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
                d.vertexFunction = [gLibrary newFunctionWithName:@"stage_views"];
                d.inputPrimitiveTopology = MTLPrimitiveTopologyClassTriangle;
                d.maxVertexAmplificationCount = 2;
            });
            scene("views", pass, @{@"colour0@0": t, @"colour0@1": t, @"colour0@2": t}, ^(id<MTLRenderCommandEncoder> e) {
                const MTLViewport two[2] = {{0, 0, 32, 64, 0, 1}, {32, 0, 32, 64, 0, 1}};
                const MTLVertexAmplificationViewMapping mappings[3][2] = {{{0, 0}, {1, 0}}, {{1, 0}, {0, 1}}, {{1, 1}, {1, 1}}};
                [e setViewports:two count:2];
                [e setRenderPipelineState:views];
                [e setVertexBuffer:tri offset:0 atIndex:0];
                for (int k = 0; k < 3; k++) {
                    [e setVertexAmplificationCount:2 viewMappings:mappings[k]];
                    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:k == 2 ? 1 : 2];
                }
            });
        }
        // and encoded in three parts, each with a triangle for another layer
        gParts = 3;
        scene("layersparts", pass, @{@"colour0@0": t, @"colour0@1": t, @"colour0@2": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            choose(e, (struct Choice){0, 2 - (uint32_t)gPart, 0, 0});
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
        gParts = 0;
    }
}

/// What stages give and take, several things at once and each at its corners: samples with discards, depths and planes, primitives' numbers
/// of every kind of primitive, layers without colours, viewports of which one is not to be seen
static void cornerScenes(void)
{
    const MTLTextureUsage read = MTLTextureUsageShaderRead;
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm, none = MTLPixelFormatInvalid, deep = MTLPixelFormatDepth32Float;
    id<MTLBuffer> tri = vertices(kStageTriangle, 3), quad = vertices(kStageQuad, 6);
    MTLDepthStencilDescriptor *z = [MTLDepthStencilDescriptor new];
    z.depthCompareFunction = MTLCompareFunctionLess;
    z.depthWriteEnabled = YES;
    id<MTLDepthStencilState> nearer = [gDevice newDepthStencilStateWithDescriptor:z];
    z.depthCompareFunction = MTLCompareFunctionAlways;
    id<MTLDepthStencilState> always = [gDevice newDepthStencilStateWithDescriptor:z];

    // one draw, and with a depth a second one behind it, which shows where the first left the depth as it was
    const struct { const char *name; NSString *vertex, *fragment; NSUInteger samples; BOOL depth, quad, covers, unwritten; NSUInteger instances; BOOL always; } ones[] = {
        {"samplemask1", nil, @"corner_sample_mask", 1, NO, NO, NO, NO, 1, NO},
        {"discard1", nil, @"corner_discard", 1, YES, NO, NO, NO, 1, NO}, {"discard4", nil, @"corner_discard", 4, YES, NO, NO, NO, 1, NO},
        {"sampledepth4", nil, @"corner_sample_depth", 4, YES, YES, NO, NO, 1, NO}, {"sampledepth1", nil, @"corner_sample_depth", 1, YES, YES, NO, NO, 1, NO},
        {"early1", nil, @"corner_early_one", 1, YES, YES, NO, NO, 1, NO}, {"early4", nil, @"corner_early", 4, YES, YES, NO, NO, 1, NO},
        {"earlygone1", nil, @"corner_early_discard", 1, YES, YES, NO, NO, 1, NO}, {"earlygone4", nil, @"corner_early_discard", 4, YES, YES, NO, NO, 1, NO},
        {"earlyalways1", nil, @"corner_early_one", 1, YES, YES, NO, NO, 1, YES}, {"earlyalways4", nil, @"corner_early", 4, YES, YES, NO, NO, 1, YES},
        {"earlygonealways1", nil, @"corner_early_discard", 1, YES, YES, NO, NO, 1, YES}, {"maskalways1", nil, @"stage_mask", 1, YES, YES, NO, NO, 1, YES},
        {"onlymask1", nil, @"corner_only_mask", 1, YES, YES, NO, YES, 1, NO}, {"onlymask4", nil, @"corner_only_mask", 4, YES, YES, NO, YES, 1, NO},
        {"fetchmask4", nil, @"corner_fetch", 4, NO, NO, NO, NO, 2, NO}, {"fetchmask1", nil, @"corner_fetch", 1, NO, NO, NO, NO, 2, NO},
        {"clipmask4", @"corner_clipped", @"stage_mask_both", 4, YES, NO, NO, NO, 1, NO}, {"clipmask1", @"corner_clipped", @"stage_mask_both", 1, YES, NO, NO, NO, 1, NO},
        {"clipfetch4", @"stage_clipped", @"corner_fetch", 4, NO, NO, NO, NO, 2, NO},
        {"clipdiscard4", @"corner_clipped", @"corner_discard", 4, YES, NO, NO, NO, 1, NO},
        {"many1", @"corner_many_vertex", @"corner_many", 1, YES, NO, NO, NO, 2, NO}, {"many4", @"corner_many_vertex", @"corner_many", 4, YES, NO, NO, NO, 2, NO},
        {"clipin1", @"stage_clipped_once", @"corner_clip_in", 1, NO, NO, NO, NO, 1, NO}, {"clipin4", @"stage_clipped_once", @"corner_clip_in", 4, NO, NO, NO, NO, 1, NO},
        {"maskcover4", nil, @"stage_mask", 4, YES, YES, YES, NO, 1, NO},
    };
    for (size_t k = 0; k < sizeof(ones) / sizeof(ones[0]); k++) {
        const __typeof__(ones[0]) *one = &ones[k];
        const NSUInteger samples = one->samples;
        id<MTLTexture> t = texture(bgra, 1, read), many = samples > 1 ? texture(bgra, samples, 0) : nil;
        id<MTLRenderPipelineState> p = pipeline(one->fragment, &bgra, 1, one->depth ? deep : none, none, samples, ^(MTLRenderPipelineDescriptor *d) {
            if (one->vertex != nil) {
                d.vertexFunction = [gLibrary newFunctionWithName:one->vertex];
            }
            d.alphaToCoverageEnabled = one->covers;
            d.colorAttachments[0].writeMask = one->unwritten ? MTLColorWriteMaskNone : MTLColorWriteMaskAll;
        });
        id<MTLRenderPipelineState> after = pipeline(@"scene_colour", &bgra, 1, one->depth ? deep : none, none, samples, nil);
        MTLRenderPassDescriptor *pass = colourPass(@[many ?: t], MTLClearColorMake(0.1, 0.1, 0.1, 1));
        if (many != nil) {
            pass.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
            pass.colorAttachments[0].resolveTexture = t;
        }
        if (one->depth) {
            pass.depthAttachment.texture = texture(deep, samples, 0);
            pass.depthAttachment.loadAction = MTLLoadActionClear;
            pass.depthAttachment.clearDepth = 1;
        }
        // whole samples or none by the alpha, so that it does not matter which ones a GPU takes for half of it
        struct Vertex halves[12];
        for (int i = 0; i < 12; i++) {
            halves[i] = kStageQuad[i % 6];
            halves[i].position[0] = AT(32 * (i / 6) + (halves[i].position[0] < 0 ? 0 : 32));
            halves[i].colour[3] = i / 6;
        }
        id<MTLBuffer> shape = one->covers ? vertices(halves, 12) : one->quad ? quad : tri;
        const NSUInteger corners = one->covers ? 12 : one->quad ? 6 : 3;
        scene(one->name, pass, @{many != nil ? @"resolved0" : @"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            if (one->depth) {
                [e setDepthStencilState:one->always ? always : nearer];
            }
            [e setVertexBuffer:shape offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:corners instanceCount:one->instances];
            if (one->depth) {
                [e setDepthStencilState:nearer];
                [e setRenderPipelineState:after];
                [e setVertexBuffer:quad offset:0 atIndex:0];
                [e setDepthBias:1000 slopeScale:0 clamp:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            }
        });
    }

    {   // the numbers of points, of lines, and of a strip that starts anew; points and lines with a plane
        struct Vertex row[16];
        for (int i = 0; i < 16; i++) {
            row[i] = (struct Vertex){{AT(4.25f + 3.5f * (float)i), AT(8.5f), 0.5f}, {(float)(i & 3) / 3, 0.5f, 0.25f, 1}};
        }
        struct Vertex zigzag[16];
        for (int i = 0; i < 16; i++) {
            zigzag[i] = (struct Vertex){{AT(3.015625f + 3.859375f * (float)i), AT(i & 1 ? 60.25f : 44.6875f), 0.5f}, {(float)(i & 3) / 3, 0.5f, 0.25f, 1}};
        }
        const uint16_t anew[18] = {0, 1, 2, 3, 4, 0xffff, 5, 6, 7, 8, 0xffff, 0xffff, 9, 10, 11, 12, 13, 14};
        id<MTLBuffer> line = vertices(row, 16), strip = vertices(zigzag, 16), index = [gDevice newBufferWithBytes:anew length:sizeof(anew) options:MTLResourceStorageModeShared];
        id<MTLTexture> t = texture(bgra, 1, read);
        id<MTLRenderPipelineState> number = pipeline(@"stage_primitive", &bgra, 1, none, none, 1, nil);
        id<MTLRenderPipelineState> points = pipeline(@"stage_primitive", &bgra, 1, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:@"corner_points"];
        });
        scene("numbers", colourPass(@[t], MTLClearColorMake(0.1, 0.1, 0.1, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:number];
            [e setVertexBuffer:line offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeLineStrip vertexStart:0 vertexCount:16];
            [e setViewport:(MTLViewport){0, 8, 64, 64, 0, 1}];
            [e drawPrimitives:MTLPrimitiveTypeLine vertexStart:0 vertexCount:16];
            [e setViewport:(MTLViewport){0, 0, 64, 64, 0, 1}];
            [e setVertexBuffer:strip offset:0 atIndex:0];
            [e drawIndexedPrimitives:MTLPrimitiveTypeTriangleStrip indexCount:18 indexType:MTLIndexTypeUInt16 indexBuffer:index indexBufferOffset:0];
            [e setRenderPipelineState:points];
            [e setVertexBuffer:line offset:0 atIndex:0];
            [e setViewport:(MTLViewport){0, 16, 64, 64, 0, 1}];
            [e drawPrimitives:MTLPrimitiveTypePoint vertexStart:0 vertexCount:16];
        });
    }

    {   // packed formats as fewer channels, stepping by instance too
        const struct { float position[3]; uint8_t bgra[4]; uint32_t small, shared; } corners[3] = {
            {{AT(5.4375f), AT(6.6875f), 0.5f}, {255, 40, 10, 128}, 0x3c0 | 0x340u << 11 | 0x1c0u << 22, 0x100u | 0x80u << 9 | 0x1ffu << 18 | 15u << 27},
            {{AT(59.8125f), AT(18.875f), 0.5f}, {5, 250, 90, 255}, 0x200 | 0x3c0u << 11 | 0x1a0u << 22, 0x1ffu | 0x10u << 9 | 0x40u << 18 | 15u << 27},
            {{AT(25.25f), AT(61.125f), 0.5f}, {60, 5, 200, 0}, 0x380 | 0x3a0u << 11 | 0x1e0u << 22, 0x180u | 0x1ffu << 9 | 0x100u << 18 | 14u << 27}};
        id<MTLBuffer> v = [gDevice newBufferWithBytes:corners length:sizeof(corners) options:MTLResourceStorageModeShared];
        id<MTLTexture> t = texture(bgra, 1, read);
        id<MTLRenderPipelineState> p = pipeline(@"stage_plain", &bgra, 1, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:@"corner_packed"];
            const MTLVertexFormat formats[3] = {MTLVertexFormatUChar4Normalized_BGRA, MTLVertexFormatFloatRG11B10, MTLVertexFormatFloatRGB9E5};
            for (NSUInteger k = 0; k < 3; k++) {
                d.vertexDescriptor.attributes[1 + k].format = formats[k];
                d.vertexDescriptor.attributes[1 + k].offset = 12 + 4 * k;
            }
            d.vertexDescriptor.attributes[3].offset = 20;
            d.vertexDescriptor.attributes[3].bufferIndex = 1;
            d.vertexDescriptor.layouts[0].stride = 24;
            d.vertexDescriptor.layouts[1].stride = 24;
            d.vertexDescriptor.layouts[1].stepFunction = MTLVertexStepFunctionPerInstance;
        });
        scene("packedless", colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:v offset:0 atIndex:0];
            [e setVertexBuffer:v offset:0 atIndex:1];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:3];
        });
    }

    {   // the base vertex below zero, of several instances
        struct Vertex many[12];
        for (int k = 0; k < 12; k++) {
            many[k] = kStageTriangle[k % 3];
            many[k].position[0] = many[k].position[0] * 0.4f + (k / 3 % 2) - 0.5f;
            many[k].position[1] = many[k].position[1] * 0.4f + (k / 6) - 0.5f;
        }
        id<MTLBuffer> v = vertices(many, 12);
        const uint32_t numbers[5] = {0, 0, 14, 15, 16};
        id<MTLBuffer> indices = [gDevice newBufferWithBytes:numbers length:sizeof(numbers) options:MTLResourceStorageModeShared];
        id<MTLTexture> t = texture(bgra, 1, read);
        id<MTLRenderPipelineState> p = pipeline(@"stage_plain", &bgra, 1, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:@"stage_bases"];
        });
        scene("basebelow", colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:v offset:0 atIndex:0];
            [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:3 indexType:MTLIndexTypeUInt32 indexBuffer:indices indexBufferOffset:8 instanceCount:2
                          baseVertex:-14 baseInstance:3];
            [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:3 indexType:MTLIndexTypeUInt32 indexBuffer:indices indexBufferOffset:8 instanceCount:1
                          baseVertex:-8 baseInstance:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:3 vertexCount:3 instanceCount:2 baseInstance:1];
        });
    }

    // how an instance's layer and viewport follow from its number, as the functions have it
    struct Choice {
        uint32_t layerStep, layerFirst, viewportStep, viewportFirst;
    };
    void (^choose)(id<MTLRenderCommandEncoder>, struct Choice) = ^(id<MTLRenderCommandEncoder> e, struct Choice c) {
        [e setVertexBytes:&c length:sizeof(c) atIndex:1];
    };
    for (NSUInteger samples = 1; samples <= 4; samples += 3) {
        // depths alone, as a shadow in several parts is drawn, some layers of a texture of five
        id<MTLTexture> t = layered(samples > 1 ? MTLTextureType2DMultisampleArray : MTLTextureType2DArray, deep, 5, samples), r = nil;
        MTLTextureDescriptor *d = [MTLTextureDescriptor new];
        d.textureType = MTLTextureType2DArray;
        d.pixelFormat = deep;
        d.width = d.height = kSize;
        d.arrayLength = 5;
        d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        d.storageMode = MTLStorageModeShared;
        r = [gDevice newTextureWithDescriptor:d];
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.renderTargetArrayLength = 3;
        pass.depthAttachment.texture = samples > 1 ? t : r;
        pass.depthAttachment.slice = 1;
        pass.depthAttachment.loadAction = MTLLoadActionClear;
        pass.depthAttachment.clearDepth = 1;
        pass.depthAttachment.storeAction = samples > 1 ? MTLStoreActionMultisampleResolve : MTLStoreActionStore;
        if (samples > 1) {
            pass.depthAttachment.resolveTexture = r;
            pass.depthAttachment.resolveSlice = 1;
        }
        id<MTLRenderPipelineState> p = pipeline(nil, NULL, 0, deep, none, samples, ^(MTLRenderPipelineDescriptor *p) {
            p.vertexFunction = [gLibrary newFunctionWithName:@"stage_layers"];
            p.inputPrimitiveTopology = MTLPrimitiveTopologyClassTriangle;
        });
        NSString *const kind = samples > 1 ? @"depth-resolved" : @"depth";
        scene(samples > 1 ? "layershadow4" : "layershadow", pass, @{[kind stringByAppendingString:@"@0:1"]: r, [kind stringByAppendingString:@"@1:2"]: r, [kind stringByAppendingString:@"@2:3"]: r},
              ^(id<MTLRenderCommandEncoder> e) {
                  [e setRenderPipelineState:p];
                  [e setDepthStencilState:nearer];
                  [e setVertexBuffer:tri offset:0 atIndex:0];
                  choose(e, (struct Choice){1, 0, 0, 0});
                  [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:4];
              });
    }
    {   // two attachments of other formats, blended over what is there, in layers and viewports at once; one viewport is not in the picture
        const MTLPixelFormat formats[2] = {bgra, bgra};
        id<MTLTexture> a = layered(MTLTextureType2DArray, bgra, 5, 1), b = layered(MTLTextureTypeCube, bgra, 6, 1);
        MTLRenderPassDescriptor *pass = colourPass(@[a, b], MTLClearColorMake(0.1, 0.1, 0.1, 1));
        pass.colorAttachments[0].loadAction = MTLLoadActionLoad;
        pass.colorAttachments[0].slice = 2;
        pass.renderTargetArrayLength = 3;
        id<MTLRenderPipelineState> p = pipeline(@"corner_narrow", formats, 2, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:@"stage_layers"];
            d.inputPrimitiveTopology = MTLPrimitiveTopologyClassTriangle;
            d.colorAttachments[0].blendingEnabled = YES;
            d.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        });
        id<MTLRenderPipelineState> plain = pipeline(@"scene_two", formats, 2, none, none, 1, nil);
        const MTLDrawPrimitivesIndirectArguments told = {3, 9, 0, 0};
        id<MTLBuffer> counts = [gDevice newBufferWithBytes:&told length:sizeof(told) options:MTLResourceStorageModeShared];
        scene("layerstwo", pass, @{@"colour0@0:2": a, @"colour0@1:3": a, @"colour0@2:4": a, @"colour1@0": b, @"colour1@1": b, @"colour1@2": b},
              ^(id<MTLRenderCommandEncoder> e) {
                  const MTLViewport three[3] = {{-100, 0, 32, 64, 0, 1}, {0, 0, 32, 64, 0, 1}, {32, 0, 32, 64, 0, 1}};
                  const MTLScissorRect two[2] = {{0, 0, 64, 40}, {0, 0, 64, 64}};
                  [e setViewports:three count:3];
                  [e setScissorRects:two count:2];
                  [e setRenderPipelineState:p];
                  [e setVertexBuffer:tri offset:0 atIndex:0];
                  choose(e, (struct Choice){1, 0, 1, 0});
                  [e drawPrimitives:MTLPrimitiveTypeTriangle indirectBuffer:counts indirectBufferOffset:0];
                  choose(e, (struct Choice){1, 1, 0, 1});
                  [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:3 instanceCount:2];
                  // and one that chooses none: the first layer, the first viewport
                  [e setRenderPipelineState:plain];
                  const MTLViewport others[2] = {{8, 40, 16, 16, 0, 1}, {0, 0, 64, 64, 0, 1}};
                  [e setViewports:others count:2];
                  [e setScissorRect:(MTLScissorRect){0, 0, 64, 64}];
                  [e setVertexBuffer:quad offset:0 atIndex:0];
                  [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
              });
    }
    {   // alpha to one in two attachments of which the second has other bits
        const MTLPixelFormat formats[2] = {bgra, MTLPixelFormatRGB10A2Unorm};
        id<MTLTexture> a = texture(bgra, 1, read), b = texture(formats[1], 1, read);
        id<MTLRenderPipelineState> p = pipeline(@"scene_two", formats, 2, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.alphaToOneEnabled = YES;
            d.colorAttachments[1].writeMask = MTLColorWriteMaskAlpha | MTLColorWriteMaskGreen;
        });
        scene("onetwo", colourPass(@[a, b], MTLClearColorMake(0.25, 0.5, 0.75, 0)), @{@"colour0": a, @"colour1": b}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
    {   // a layer and a viewport that no vertex function gives are the first
        const MTLPixelFormat formats[2] = {bgra, bgra};
        id<MTLTexture> a = layered(MTLTextureType2DArray, bgra, 2, 1), b = layered(MTLTextureType2DArray, bgra, 2, 1);
        id<MTLRenderPipelineState> p = pipeline(@"corner_narrow", formats, 2, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.inputPrimitiveTopology = MTLPrimitiveTopologyClassTriangle;
        });
        MTLRenderPassDescriptor *pass = colourPass(@[a, b], MTLClearColorMake(0.1, 0.1, 0.1, 1));
        pass.renderTargetArrayLength = 2;
        scene("layersungiven", pass, @{@"colour0@0": a, @"colour0@1": a, @"colour1@0": b, @"colour1@1": b}, ^(id<MTLRenderCommandEncoder> e) {
            const MTLViewport two[2] = {{0, 0, 48, 64, 0, 1}, {32, 0, 32, 64, 0, 1}};
            [e setViewports:two count:2];
            [e setRenderPipelineState:p];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
    {   // inputs taken in two ways by two draws of one pass, and then the first again
        id<MTLTexture> t = texture(bgra, 1, read), many = texture(bgra, 4, 0);
        MTLRenderPassDescriptor *pass = colourPass(@[many], MTLClearColorMake(0.1, 0.1, 0.1, 1));
        pass.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
        pass.colorAttachments[0].resolveTexture = t;
        NSMutableArray<id<MTLRenderPipelineState>> *p = [NSMutableArray array];
        for (NSArray<NSString *> *names in @[@[@"stage_taken_vertex", @"stage_centroid"], @[@"stage_each_vertex", @"stage_each"], @[@"corner_many_vertex", @"corner_many"]]) {
            [p addObject:pipeline(names[1], &bgra, 1, none, none, 4, ^(MTLRenderPipelineDescriptor *d) {
                d.vertexFunction = [gLibrary newFunctionWithName:names[0]];
            })];
        }
        NSArray<id<MTLRenderPipelineState>> *const order = @[p[0], p[1], p[0], p[2], p[1]];
        scene("centroidturns4", pass, @{@"resolved0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setVertexBuffer:tri offset:0 atIndex:0];
            for (int k = 0; k < 5; k++) {
                [e setRenderPipelineState:order[k]];
                [e setScissorRect:(MTLScissorRect){0, 12 * (NSUInteger)k, 64, 12}];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            }
        });
    }
}

/// A kernel that writes a picture of 32 x 32 pixels of four bytes, from a buffer
static void imageScene(const char *name, NSString *kernel, MTLPixelFormat format, id<MTLBuffer> in)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:32 height:32 mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> out = [gDevice newTextureWithDescriptor:d];
    computeScene(name, kernel, @[in], ^(id<MTLComputeCommandEncoder> e) {
        [e setTexture:out atIndex:0];
        [e dispatchThreadgroups:MTLSizeMake(4, 4, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    });
    if (gSystem) {
        NSMutableData *got = [NSMutableData dataWithLength:32 * 32 * 4];
        [out getBytes:got.mutableBytes bytesPerRow:32 * 4 fromRegion:MTLRegionMake2D(0, 0, 32, 32) mipmapLevel:0];
        [got writeToFile:[NSString stringWithFormat:@"%s/%s.image0.raw", gFolder, name] atomically:YES];
    }
}

/// Kernels that take attributes
static void fetchScenes(void)
{
    // each format that there is, eight a scene, by what the function takes it as: floats, words, words with a sign
    const uint8_t formats[3][29] = {
        {7, 8, 9, 10, 11, 12, 19, 20, 21, 22, 23, 24, 40, 41, 42, 47, 48, 51, 52, /* numbers that are floats: */ 25, 26, 27, 53, 28, 29, 30, 31, 54, 55},
        {1, 2, 3, 13, 14, 15, 36, 37, 38, 39, 45, 49}, {4, 5, 6, 16, 17, 18, 32, 33, 34, 35, 46, 50}};
    const NSUInteger counts[3] = {29, 12, 12}, floats = 19, threads = 100;
    NSString *const kernels[3] = {@"stage_fetch_floats", @"stage_fetch_words", @"stage_fetch_ints"};
    id<MTLBuffer> any = zeros(128 * threads + 16), numbers = zeros(128 * threads + 16);
    for (NSUInteger i = 0; i < any.length; i++) {
        ((uint8_t *)any.contents)[i] = noise(i, 77);
        ((uint8_t *)numbers.contents)[i] = (noise(i, 78) & 0x9b) | 0x20; // no NaN, nothing too small to be a number, in any of the formats
    }
    for (int kind = 0; kind < 3; kind++) {
        for (NSUInteger from = 0; from < counts[kind]; from += 8) {
            MTLStageInputOutputDescriptor *a = [MTLStageInputOutputDescriptor stageInputOutputDescriptor];
            for (NSUInteger k = 0; k < 8; k++) {
                const NSUInteger at = MIN(from + k, counts[kind] - 1);
                a.attributes[k].format = formats[kind][at];
                a.attributes[k].offset = 16 * k;
                const NSUInteger b = kind == 0 && at >= floats ? 2 : 1;
                a.attributes[k].bufferIndex = b;
                a.layouts[b].stride = 128;
                a.layouts[b].stepFunction = MTLStepFunctionThreadPositionInGridX;
                a.layouts[b].stepRate = 1;
            }
            gAttributes = a;
            char name[32];
            snprintf(name, sizeof(name), "fetch%s%lu", kind == 0 ? "floats" : kind == 1 ? "words" : "ints", (unsigned long)from / 8);
            computeScene(name, kernels[kind], @[zeros(threads * 8 * 16), any, numbers], ^(id<MTLComputeCommandEncoder> e) {
                [e dispatchThreads:MTLSizeMake(threads, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
            });
        }
    }
    // the ways to choose an element, with a region and without, the region also from a buffer; strides that come with the buffers
    for (int k = 0; k < 7; k++) {
        const BOOL wide = k == 2 || k == 3, indirect = k == 4, late = k == 5;
        MTLStageInputOutputDescriptor *a = [MTLStageInputOutputDescriptor stageInputOutputDescriptor];
        const struct { NSUInteger place, format, offset, buffer; } attributes[] = {
            {0, MTLAttributeFormatUShort2, 4, 1}, {1, MTLAttributeFormatUChar, 3, 2}, {2, MTLAttributeFormatShort3, 8, 3}, {3, MTLAttributeFormatHalf2, 12, 4},
            {5, MTLAttributeFormatUInt, 0, 5}, {7, MTLAttributeFormatFloat2, 8, 6}};
        const struct { MTLStepFunction step; NSUInteger rate, stride; } layouts[7] = {{0}, {MTLStepFunctionThreadPositionInGridX, 1, 12},
            {MTLStepFunctionThreadPositionInGridY, 1, 4}, {MTLStepFunctionConstant, 0, 16}, {MTLStepFunctionThreadPositionInGridX, 3, 20},
            {MTLStepFunctionThreadPositionInGridXIndexed, 1, 8}, {MTLStepFunctionThreadPositionInGridYIndexed, 1, late ? MTLBufferLayoutStrideDynamic : 16}};
        for (size_t i = 0; i < sizeof(attributes) / sizeof(attributes[0]); i++) {
            a.attributes[attributes[i].place].format = attributes[i].format;
            a.attributes[attributes[i].place].offset = attributes[i].offset;
            a.attributes[attributes[i].place].bufferIndex = attributes[i].buffer;
        }
        for (NSUInteger b = 1; b < 7; b++) {
            a.layouts[b].stepFunction = layouts[b].step;
            a.layouts[b].stepRate = layouts[b].rate;
            a.layouts[b].stride = layouts[b].stride;
        }
        a.indexType = wide ? MTLIndexTypeUInt32 : MTLIndexTypeUInt16;
        a.indexBufferIndex = 7;
        gAttributes = a;
        id<MTLBuffer> indices = zeros(4 * 256);
        for (NSUInteger i = 0; i < 256; i++) {
            const uint32_t index = (uint32_t)(i * 37 % 101);
            if (wide) {
                ((uint32_t *)indices.contents)[i] = index;
            } else {
                ((uint16_t *)indices.contents)[i] = (uint16_t)index;
            }
        }
        char name[32];
        snprintf(name, sizeof(name), "steps%d", k);
        const MTLStageInRegionIndirectArguments told = {{5, 2, 0}, {30, 3, 1}};
        id<MTLBuffer> region = [gDevice newBufferWithBytes:&told length:sizeof(told) options:MTLResourceStorageModeShared];
        computeScene(name, @"stage_fetch_steps", @[zeros(70 * 6 * 3 * 16), numbers, any, any, numbers, any, numbers, indices], ^(id<MTLComputeCommandEncoder> e) {
            if (k == 1 || k == 3) {
                [e setStageInRegion:MTLRegionMake2D(3, 1, 41, 4)];
            } else if (k == 6) {
                [e setStageInRegion:MTLRegionMake2D(2, 1, 11, 2)]; // which the attribute that steps by three threads leaves as well
            } else if (indirect) {
                [e setStageInRegionWithIndirectBuffer:region indirectBufferOffset:0];
            } else if (late) {
                [e setBuffer:numbers offset:64 attributeStride:24 atIndex:6];
            }
            [e dispatchThreads:MTLSizeMake(70, 6, 1) threadsPerThreadgroup:MTLSizeMake(16, 4, 1)];
        });
    }
    MTLStageInputOutputDescriptor *a = [MTLStageInputOutputDescriptor stageInputOutputDescriptor];
    a.attributes[0].format = MTLAttributeFormatFloat3;
    a.layouts[0].stride = 12;
    a.layouts[0].stepFunction = MTLStepFunctionThreadPositionInGridX;
    a.layouts[0].stepRate = 1;
    gAttributes = a;
    id<MTLBuffer> points = zeros(12 * 128);
    for (NSUInteger i = 0; i < 3 * 128; i++) {
        ((float *)points.contents)[i] = i * 0.25f - 11;
    }
    computeScene("fetchplace", @"stage_fetch_place", @[points], ^(id<MTLComputeCommandEncoder> e) {
        [e dispatchThreadgroups:MTLSizeMake(2, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
    });
    gAttributes = nil;
}

/// Textures written through views that give the channels in another order. What is in them is read by a second kernel: compared by its buffer
static void orderScenes(void)
{
    enum { kZero = MTLTextureSwizzleZero, kOne = MTLTextureSwizzleOne, kR = MTLTextureSwizzleRed, kG = MTLTextureSwizzleGreen, kB = MTLTextureSwizzleBlue,
           kA = MTLTextureSwizzleAlpha };
    const struct { MTLPixelFormat format; MTLTextureSwizzleChannels order; } views[9] = {
        {MTLPixelFormatRGBA8Unorm, {kB, kG, kR, kA}}, {MTLPixelFormatBGRA8Unorm, {kG, kB, kA, kR}}, {MTLPixelFormatRGBA32Float, {kR, kR, kOne, kZero}},
        {MTLPixelFormatRGBA32Float, {kB, kG, kR, kOne}}, {MTLPixelFormatRGBA8Unorm, {kA, kA, kR, kG}}, {MTLPixelFormatRGBA8Unorm, {kR, kG, kB, kA}},
        {MTLPixelFormatRGBA32Float, {kA, kOne, kR, kG}}, {MTLPixelFormatBGRA8Unorm, {kR, kG, kB, kA}}, {MTLPixelFormatBGRA8Unorm, {kG, kB, kA, kR}}};
    NSMutableArray *textures = [NSMutableArray array], *ordered = [NSMutableArray array];
    for (int k = 0; k < 9; k++) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:views[k].format width:8 height:8 mipmapped:NO];
        d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsagePixelFormatView;
        id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
        float start[8 * 8 * 4];
        for (int i = 0; i < 8 * 8 * 4; i++) {
            start[i] = (float)i / 8;
        }
        [t replaceRegion:MTLRegionMake2D(0, 0, 8, 8) mipmapLevel:0 withBytes:start bytesPerRow:views[k].format == MTLPixelFormatRGBA32Float ? 128 : 32];
        [textures addObject:t];
        [ordered addObject:[t newTextureViewWithPixelFormat:views[k].format textureType:MTLTextureType2D levels:NSMakeRange(0, 1) slices:NSMakeRange(0, 1)
                                                    swizzle:views[k].order]];
    }
    id<MTLBuffer> out = zeros(9 * 64 * 16);
    computeScene("orderswritten", @"scene_orders_write", @[], ^(id<MTLComputeCommandEncoder> e) {
        for (NSUInteger k = 0; k < 9; k++) {
            [e setTexture:ordered[k] atIndex:k];
        }
        [e dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    });
    computeScene("ordersread", @"scene_orders_read", @[out], ^(id<MTLComputeCommandEncoder> e) {
        for (NSUInteger k = 0; k < 9; k++) {
            [e setTexture:textures[k] atIndex:k];
        }
        [e dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    });
    id<MTLFunction> paired = [gLibrary newFunctionWithName:@"scene_paired"];
    id<MTLArgumentEncoder> encoder = [paired newArgumentEncoderWithBufferIndex:0];
    id<MTLBuffer> arguments = zeros(encoder.encodedLength), found = zeros(256 * 4 * 16), which = zeros(256 * 4);
    [encoder setArgumentBuffer:arguments offset:0];
    NSMutableArray *four = [NSMutableArray array], *samplers = [NSMutableArray array];
    for (NSUInteger k = 0; k < 4; k++) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:4 height:4 mipmapped:NO];
        d.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
        float pixels[4 * 4 * 4];
        for (NSUInteger n = 0; n < 64; n++) {
            pixels[n] = (float)(100 * k + n);
        }
        [t replaceRegion:MTLRegionMake2D(0, 0, 4, 4) mipmapLevel:0 withBytes:pixels bytesPerRow:64];
        MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
        s.supportArgumentBuffers = YES;
        s.sAddressMode = (MTLSamplerAddressMode[]){MTLSamplerAddressModeClampToEdge, MTLSamplerAddressModeRepeat, MTLSamplerAddressModeMirrorRepeat,
                                                   MTLSamplerAddressModeClampToZero}[k];
        s.tAddressMode = k == 3 ? MTLSamplerAddressModeRepeat : MTLSamplerAddressModeClampToEdge;
        [encoder setTexture:t atIndex:k];
        id<MTLSamplerState> sampler = [gDevice newSamplerStateWithDescriptor:s];
        [encoder setSamplerState:sampler atIndex:5 + k];
        [four addObject:t];
        [samplers addObject:sampler]; // an argument buffer keeps nothing alive
    }
    for (uint32_t k = 0; k < 256; k++) {
        ((uint32_t *)which.contents)[k] = (k * 7 + k / 16) % 16;
    }
    computeScene("paired", @"scene_paired", @[arguments, found, which], ^(id<MTLComputeCommandEncoder> e) {
        for (id<MTLTexture> t in four) {
            [e useResource:t usage:MTLResourceUsageRead];
        }
        [e dispatchThreadgroups:MTLSizeMake(4, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
    });
    samplers = nil;
}

static void computeScenes(void)
{
    fetchScenes();
    {   // arithmetic: out = a * k + index, 256 threads in threadgroups of 64
        id<MTLBuffer> out = zeros(256 * 4), a = zeros(256 * 4);
        float *f = a.contents;
        for (int i = 0; i < 256; i++) {
            f[i] = (float)i * 0.25f - 7;
        }
        computeScene("add", @"scene_add", @[out, a], ^(id<MTLComputeCommandEncoder> e) {
            const float k = 3;
            [e setBytes:&k length:sizeof(k) atIndex:2];
            [e dispatchThreadgroups:MTLSizeMake(4, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
        });
    }
    {   // threadgroup memory and a barrier: 64 x 4 threads in threadgroups of 64 x 1
        id<MTLBuffer> out = zeros(64 * 4 * 4);
        computeScene("shared", @"scene_shared", @[out], ^(id<MTLComputeCommandEncoder> e) {
            [e dispatchThreadgroups:MTLSizeMake(1, 4, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
        });
    }
    {   // atomics from 1000 threads
        id<MTLBuffer> counter = zeros(4), most = zeros(4);
        computeScene("atomic", @"scene_atomic", @[counter, most], ^(id<MTLComputeCommandEncoder> e) {
            [e dispatchThreads:MTLSizeMake(1000, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
        });
    }
    {   // a kernel that reads a texture and writes another; the written one then drawn over the picture, to read it back
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:64 height:64 mipmapped:NO];
        d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        id<MTLTexture> in = [gDevice newTextureWithDescriptor:d], out = [gDevice newTextureWithDescriptor:d];
        NSMutableData *bytes = [NSMutableData dataWithLength:64 * 64 * 4];
        uint8_t *b = bytes.mutableBytes;
        for (NSUInteger i = 0; i < bytes.length; i++) {
            b[i] = noise(i, 1234);
        }
        [in replaceRegion:MTLRegionMake2D(0, 0, 64, 64) mipmapLevel:0 withBytes:b bytesPerRow:64 * 4];
        NSError *error = nil;
        id<MTLComputePipelineState> state = [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:@"scene_image"] error:&error];
        id<MTLCommandBuffer> commands = [gQueue commandBuffer];
        id<MTLComputeCommandEncoder> e = [commands computeCommandEncoder];
        [e setComputePipelineState:state];
        [e setTexture:in atIndex:0];
        [e setTexture:out atIndex:1];
        [e dispatchThreadgroups:MTLSizeMake(8, 8, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [e endEncoding];
        [commands commit];
        [commands waitUntilCompleted];
        fprintf(gList, "compute image\n");
        fflush(gList);
        if (gSystem) {
            NSMutableData *got = [NSMutableData dataWithLength:64 * 64 * 4];
            [out getBytes:got.mutableBytes bytesPerRow:64 * 4 fromRegion:MTLRegionMake2D(0, 0, 64, 64) mipmapLevel:0];
            [got writeToFile:[NSString stringWithFormat:@"%s/image.image0.raw", gFolder] atomically:YES];
            printf("scenes: image: 1 texture\n");
        } else {
            printf("scenes: image: a job\n");
        }
    }
    {   // a kernel of the system's own, out of the library that macOS has it in: the average brightness of a picture, with
        // threadgroup memory and three buffers
        NSError *error = nil;
        id<MTLLibrary> ca = [gDevice newLibraryWithURL:[NSURL fileURLWithPath:@"/System/Library/Frameworks/QuartzCore.framework/Resources/default.metallib"]
                                                 error:&error];
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:64 height:64 mipmapped:NO];
        d.usage = MTLTextureUsageShaderRead;
        d.storageMode = MTLStorageModeShared;
        id<MTLTexture> picture = [gDevice newTextureWithDescriptor:d];
        NSMutableData *bytes = [NSMutableData dataWithLength:64 * 64 * 4];
        uint8_t *b = bytes.mutableBytes;
        for (NSUInteger i = 0; i < bytes.length; i++) {
            b[i] = (i & 3) == 3 ? 255 : noise(i, 77);
        }
        [picture replaceRegion:MTLRegionMake2D(0, 0, 64, 64) mipmapLevel:0 withBytes:b bytesPerRow:64 * 4];
        // which part of the picture, and how it is gone through by 2 x 2 threadgroups
        struct { uint16_t from[2], size[2]; uint32_t times, groups; uint8_t step, smaller, rest[2]; } settings = {
            {0, 0}, {64, 64}, 1, 4, 2, 0, {0, 0}};
        id<MTLBuffer> uniforms = [gDevice newBufferWithBytes:&settings length:sizeof(settings) options:MTLResourceStorageModeShared];
        id<MTLBuffer> sums = zeros(16 * 16);
        computeSceneOf("luma", [ca newFunctionWithName:@"compute_average_luma"], @[uniforms, zeros(16), sums], ^(id<MTLComputeCommandEncoder> e) {
            [e setTexture:picture atIndex:0];
            [e setThreadgroupMemoryLength:4096 atIndex:0];
            [e dispatchThreadgroups:MTLSizeMake(2, 2, 1) threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
        });
    }
    {   // arithmetic whose results have to be this Mac's to the bit
        id<MTLBuffer> out = zeros(32 * 32 * 4), in = zeros(32 * 4), whole = zeros(32 * 4);
        for (uint32_t i = 0; i < 32; i++) {
            ((float *)in.contents)[i] = i < 16 ? (float)i - 8 : ((float)i - 24) * 37.75f;
            ((uint32_t *)whole.contents)[i] = (uint32_t)noise(i * 4, 21) | (uint32_t)noise(i * 4 + 1, 21) << 8 | (uint32_t)noise(i * 4 + 2, 21) << 16
                | (uint32_t)noise(i * 4 + 3, 21) << 24;
        }
        computeScene("numbers", @"scene_numbers", @[out, in, whole], ^(id<MTLComputeCommandEncoder> e) {
            [e dispatchThreadgroups:MTLSizeMake(2, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
        });
    }
    {   // sums over threadgroups behind barriers, in grids that leave whole lanes of 16 threads of a group outside: 40 x 9 in 32 x 2,
        // 21 x 11 in 8 x 8. The threads beyond the grid have to come to the barriers, and to read and write nothing.
        const struct { const char *name; MTLSize grid, group; } edges[] = {
            {"edges", {40, 9, 1}, {32, 2, 1}}, {"edges8", {21, 11, 1}, {8, 8, 1}}, {"edges1", {16, 1, 1}, {32, 1, 1}},
        };
        for (size_t k = 0; k < sizeof(edges) / sizeof(edges[0]); k++) {
            const MTLSize grid = edges[k].grid, group = edges[k].group;
            const NSUInteger count = grid.width * grid.height;
            id<MTLBuffer> out = zeros(count * 16 + 64), in = zeros(count * 4), all = zeros(4);
            for (NSUInteger i = 0; i < count; i++) {
                ((uint32_t *)in.contents)[i] = noise(i, 31);
            }
            computeScene(edges[k].name, @"scene_edges", @[out, in, all], ^(id<MTLComputeCommandEncoder> e) {
                [e setThreadgroupMemoryLength:16 atIndex:0];
                [e dispatchThreads:grid threadsPerThreadgroup:group];
            });
            id<MTLBuffer> odd = zeros(count * 13 + 64), words = zeros((count + 16) * 12), many = zeros((count + 4) * 1040), from = zeros(2048);
            for (NSUInteger i = 0; i < 2048; i++) {
                ((uint8_t *)from.contents)[i] = noise(i, 32);
            }
            computeScene([[NSString stringWithFormat:@"%sc", edges[k].name] UTF8String], @"scene_edges_copies", @[odd, from, words, many],
                         ^(id<MTLComputeCommandEncoder> e) {
                [e dispatchThreads:grid threadsPerThreadgroup:group];
            });
        }
    }
    {   // compare and exchange, by 100 threads
        id<MTLBuffer> most = zeros(4), count = zeros(4);
        computeScene("exchange", @"scene_exchange", @[most, count], ^(id<MTLComputeCommandEncoder> e) {
            [e dispatchThreads:MTLSizeMake(100, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
        });
    }
    {   // the sizes of an array's level, the number of its layers, the size of a texture that is written
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:64 height:32 mipmapped:YES];
        d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        id<MTLTexture> written = [gDevice newTextureWithDescriptor:d];
        d.textureType = MTLTextureType2DArray;
        d.arrayLength = 5;
        d.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> array = [gDevice newTextureWithDescriptor:d];
        computeScene("layers", @"scene_layers", @[zeros(32)], ^(id<MTLComputeCommandEncoder> e) {
            [e setTexture:array atIndex:0];
            [e setTexture:written atIndex:1];
            [e dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
        });
    }
    {   // comparisons by samplers that the kernel describes itself, some of the depths the reference itself
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float width:8 height:8 mipmapped:NO];
        d.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> depths = [gDevice newTextureWithDescriptor:d];
        float some[64];
        for (int i = 0; i < 64; i++) {
            some[i] = (float)(i * 5 % 9) / 8;
        }
        [depths replaceRegion:MTLRegionMake2D(0, 0, 8, 8) mipmapLevel:0 withBytes:some bytesPerRow:8 * 4];
        computeScene("compares", @"scene_compares", @[zeros(64 * 8 * 16)], ^(id<MTLComputeCommandEncoder> e) {
            [e setTexture:depths atIndex:0];
            [e dispatchThreads:MTLSizeMake(64, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
        });
    }
    {   // gathers from cubes
        MTLTextureDescriptor *d = [MTLTextureDescriptor textureCubeDescriptorWithPixelFormat:MTLPixelFormatRG32Float size:8 mipmapped:NO];
        d.usage = MTLTextureUsageShaderRead;
        d.storageMode = MTLStorageModeShared;
        id<MTLTexture> colours = [gDevice newTextureWithDescriptor:d];
        d.pixelFormat = MTLPixelFormatDepth32Float;
        id<MTLTexture> depths = [gDevice newTextureWithDescriptor:d];
        d.textureType = MTLTextureTypeCubeArray;
        d.arrayLength = 2;
        id<MTLTexture> several = [gDevice newTextureWithDescriptor:d];
        for (NSUInteger face = 0; face < 12; face++) {
            float two[8 * 8 * 2], one[8 * 8];
            for (NSUInteger i = 0; i < 64; i++) {
                one[i] = (float)(face * 64 + i) / 768;
                two[2 * i] = (float)(face * 64 + i);
                two[2 * i + 1] = -two[2 * i];
            }
            [several replaceRegion:MTLRegionMake2D(0, 0, 8, 8) mipmapLevel:0 slice:face withBytes:one bytesPerRow:8 * 4 bytesPerImage:0];
            if (face < 6) {
                [colours replaceRegion:MTLRegionMake2D(0, 0, 8, 8) mipmapLevel:0 slice:face withBytes:two bytesPerRow:8 * 8 bytesPerImage:0];
                for (NSUInteger i = 0; i < 64; i++) {
                    one[i] = 1 - one[i] * 2;
                }
                [depths replaceRegion:MTLRegionMake2D(0, 0, 8, 8) mipmapLevel:0 slice:face withBytes:one bytesPerRow:8 * 4 bytesPerImage:0];
            }
        }
        computeScene("gathers", @"scene_gathers", @[zeros(24 * 5 * 16)], ^(id<MTLComputeCommandEncoder> e) {
            [e setTexture:colours atIndex:0];
            [e setTexture:depths atIndex:1];
            [e setTexture:several atIndex:2];
            [e dispatchThreadgroups:MTLSizeMake(3, 1, 1) threadsPerThreadgroup:MTLSizeMake(8, 1, 1)];
        });
    }
    {   // textures that a kernel keeps in structures
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float width:8 height:8 mipmapped:NO];
        d.usage = MTLTextureUsageShaderRead;
        d.storageMode = MTLStorageModeShared;
        id<MTLTexture> a = [gDevice newTextureWithDescriptor:d], b = [gDevice newTextureWithDescriptor:d];
        float in[2][64];
        for (int i = 0; i < 64; i++) {
            in[0][i] = i;
            in[1][i] = 100 + 3 * i;
        }
        [a replaceRegion:MTLRegionMake2D(0, 0, 8, 8) mipmapLevel:0 withBytes:in[0] bytesPerRow:32];
        [b replaceRegion:MTLRegionMake2D(0, 0, 8, 8) mipmapLevel:0 withBytes:in[1] bytesPerRow:32];
        computeScene("held", @"scene_held", @[zeros(32 * 4)], ^(id<MTLComputeCommandEncoder> e) {
            [e setTexture:a atIndex:0];
            [e setTexture:b atIndex:1];
            [e dispatchThreadgroups:MTLSizeMake(2, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
        });
    }
    {   // whole numbers written into textures that cannot hold them
        static const int32_t ends[] = {0, 1, -1, 127, 128, 255, 256, -128, -129, 32767, 32768, 65535, 65536, -32768, -32769, INT32_MIN, INT32_MAX, 77, -77, 1000};
        id<MTLBuffer> in = zeros((32 * 32 + 4) * 4);
        for (NSUInteger i = 0; i < 32 * 32 + 4; i++) {
            ((int32_t *)in.contents)[i] = ends[noise(i, 41) % 20];
        }
        imageScene("saturate8", @"scene_saturate", MTLPixelFormatRGBA8Uint, in);
        imageScene("saturate8s", @"scene_saturate_signed", MTLPixelFormatRGBA8Sint, in);
        imageScene("saturate16", @"scene_saturate", MTLPixelFormatRG16Uint, in);
        imageScene("saturate32", @"scene_saturate_short", MTLPixelFormatR32Sint, in);
    }
    {   // a grid of 100 x 7 that is no multiple of the threadgroup of 16 x 4: the threads beyond it write nothing
        id<MTLBuffer> out = zeros(100 * 8 * 4);
        computeScene("grid", @"scene_grid", @[out], ^(id<MTLComputeCommandEncoder> e) {
            [e dispatchThreads:MTLSizeMake(100, 7, 1) threadsPerThreadgroup:MTLSizeMake(16, 4, 1)];
        });
    }
    {   // SIMD groups: threadgroups so small that the GPU would run several in one, of no multiple of 16, of three directions, and cut by
        // the grid's edge; without a barrier, and with some
        const struct { const char *name; MTLSize grid, group; } lanes[] = {
            {"lanes64", {128, 1, 1}, {64, 1, 1}}, {"lanes8x8", {24, 16, 1}, {8, 8, 1}}, {"lanes4x4", {12, 8, 1}, {4, 4, 1}}, {"lanes20", {100, 1, 1}, {20, 1, 1}},
            {"lanes3", {21, 1, 1}, {3, 1, 1}}, {"lanes1", {9, 1, 1}, {1, 1, 1}}, {"lanes2x2", {6, 4, 1}, {2, 2, 1}}, {"lanes5x4x3", {10, 8, 3}, {5, 4, 3}},
            {"lanescut64", {200, 1, 1}, {64, 1, 1}}, {"lanescut5", {23, 1, 1}, {5, 1, 1}}, {"lanescut16x4", {100, 7, 1}, {16, 4, 1}}, {"lanescut7x5", {30, 12, 1}, {7, 5, 1}},
            {"lanescut3d", {13, 9, 7}, {5, 4, 3}}, {"lanescut1", {5, 1, 1}, {64, 1, 1}},
        };
        for (size_t k = 0; k < sizeof(lanes) / sizeof(lanes[0]) * 2; k++) {
            const BOOL met = k % 2 != 0;
            const MTLSize grid = lanes[k / 2].grid, group = lanes[k / 2].group;
            const NSUInteger count = grid.width * grid.height * grid.depth;
            id<MTLBuffer> in = zeros(count * 4);
            for (NSUInteger i = 0; i < count; i++) {
                ((uint32_t *)in.contents)[i] = noise(i, 51) + 1;
            }
            char name[32];
            snprintf(name, sizeof(name), "%s%s", lanes[k / 2].name, met ? "met" : "");
            computeScene(name, met ? @"scene_lanes_met" : @"scene_lanes", @[zeros(count * 4), in], ^(id<MTLComputeCommandEncoder> e) {
                if (met) {
                    [e setThreadgroupMemoryLength:1024 atIndex:0];
                }
                [e dispatchThreads:grid threadsPerThreadgroup:group];
            });
        }
        computeScene("endslanes", @"scene_lanes_end", @[zeros(70 * 4)], ^(id<MTLComputeCommandEncoder> e) {
            [e setThreadgroupMemoryLength:1024 atIndex:0];
            [e dispatchThreads:MTLSizeMake(70, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
        });
    }
}

/// The bytes of a pixel of a format that a program can write
static NSUInteger bytesOf(MTLPixelFormat format)
{
    return kindOf(format) != NULL ? kindOf(format)->bytes : format == MTLPixelFormatR8Unorm_sRGB ? 1 : format == MTLPixelFormatRG8Unorm_sRGB ? 2
        : format == MTLPixelFormatRGBA16Float ? 8 : 4;
}

/// What a kernel or a fragment function wrote into a texture: all its levels of all its slices, for tools/linux-gpu.sh
static void keepWritten(id<MTLTexture> t, const char *name, NSUInteger number)
{
    if (!gSystem) {
        return;
    }
    const BOOL deep = t.textureType == MTLTextureType3D;
    const NSUInteger bytes = bytesOf(t.pixelFormat);
    const NSUInteger slices = t.arrayLength * (t.textureType == MTLTextureTypeCube || t.textureType == MTLTextureTypeCubeArray ? 6 : 1);
    NSMutableData *all = [NSMutableData data];
    for (NSUInteger slice = 0; slice < slices; slice++) {
        for (NSUInteger level = 0; level < t.mipmapLevelCount; level++) {
            const NSUInteger w = MAX(t.width >> level, 1u), h = MAX(t.height >> level, 1u), d = MAX(t.depth >> level, 1u);
            NSMutableData *pixels = [NSMutableData dataWithLength:w * h * d * bytes];
            [t getBytes:pixels.mutableBytes bytesPerRow:w * bytes bytesPerImage:w * h * bytes fromRegion:MTLRegionMake3D(0, 0, 0, w, h, d) mipmapLevel:level slice:slice];
            [all appendData:pixels];
        }
    }
    NSString *path = [NSString stringWithFormat:@"%s/%s.image%lu.raw", gFolder, name, (unsigned long)number];
    [all writeToFile:path atomically:YES];
    [[NSString stringWithFormat:@"%lu %lu %lu %lu %lu %d %lu", (unsigned long)t.width, (unsigned long)t.height, (unsigned long)t.depth,
                                (unsigned long)t.mipmapLevelCount, (unsigned long)slices, deep, (unsigned long)bytes]
        writeToFile:[path stringByAppendingString:@".tree"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

/// A texture for writing, zeros
static id<MTLTexture> blank(MTLTextureType type, MTLPixelFormat format, NSUInteger width, NSUInteger height, NSUInteger depth, NSUInteger slices, NSUInteger levels)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.textureType = type;
    d.pixelFormat = format;
    d.width = width;
    d.height = height;
    d.depth = depth;
    d.arrayLength = slices;
    d.mipmapLevelCount = levels;
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | (format == MTLPixelFormatR32Uint ? MTLTextureUsageShaderAtomic : 0);
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
    const NSUInteger all = slices * (type == MTLTextureTypeCube || type == MTLTextureTypeCubeArray ? 6 : 1);
    for (NSUInteger slice = 0; slice < all; slice++) {
        for (NSUInteger level = 0; level < levels; level++) {
            const NSUInteger w = MAX(width >> level, 1u), h = MAX(height >> level, 1u), deep = MAX(depth >> level, 1u);
            const NSUInteger bytes = bytesOf(format);
            NSMutableData *none = [NSMutableData dataWithLength:w * h * deep * bytes];
            [t replaceRegion:MTLRegionMake3D(0, 0, 0, w, h, deep) mipmapLevel:level slice:slice withBytes:none.bytes bytesPerRow:w * bytes bytesPerImage:w * h * bytes];
        }
    }
    return t;
}

/// Textures and samplers out of arrays and out of argument buffers, and what is written into all kinds of textures
static void argumentScenes(void)
{
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm, none = MTLPixelFormatInvalid;
    const struct Vertex all[3] = {{{-1, -1, 0.5f}, {1, 1, 1, 1}}, {{3, -1, 0.5f}, {1, 1, 1, 1}}, {{-1, 3, 0.5f}, {1, 1, 1, 1}}};
    id<MTLBuffer> whole = vertices(all, 3);
    // Four textures with levels, of sizes of their own, each level of one colour, and that a little different along the picture. One is of
    // another format, for which a program has to be made of its own.
    NSArray<id<MTLTexture>> *(^some)(void) = ^NSArray<id<MTLTexture>> *(void) {
        NSMutableArray<id<MTLTexture>> *made = [NSMutableArray array];
        for (NSUInteger k = 0; k < 4; k++) {
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:k == 1 ? MTLPixelFormatR16Unorm : MTLPixelFormatRGBA8Unorm
                                                                                         width:64 << (k & 1) height:64 << (k >> 1) mipmapped:YES];
            [made addObject:filled(d, ^(uint8_t *b, NSUInteger n, NSUInteger level) {
                for (NSUInteger i = 0; i < n; i++) {
                    b[i] = (i & 3) == 3 ? 255 : (uint8_t)(noise(i & 3, 10 * k + level) & 0xf8) + (noise(i, k) & 7);
                }
            })];
        }
        return made;
    };
    NSArray<id<MTLTexture>> *pictures = some();
    MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
    sd.mipFilter = MTLSamplerMipFilterNearest;
    sd.sAddressMode = sd.tAddressMode = MTLSamplerAddressModeRepeat;
    sd.supportArgumentBuffers = YES;
    id<MTLSamplerState> near = [gDevice newSamplerStateWithDescriptor:sd];
    sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterLinear;
    sd.sAddressMode = sd.tAddressMode = MTLSamplerAddressModeMirrorRepeat;
    id<MTLSamplerState> mixed = [gDevice newSamplerStateWithDescriptor:sd];

    for (int way = 0; way < 2; way++) {
        id<MTLRenderPipelineState> p = pipeline(way == 0 ? @"scene_arrayed" : @"scene_array_parts", &bgra, 1, none, none, 1, nil);
        id<MTLTexture> out = texture(bgra, 1, MTLTextureUsageShaderRead);
        scene(way == 0 ? "arrayed" : "arrayparts", colourPass(@[out], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": out}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:whole offset:0 atIndex:0];
            const id<MTLTexture> four[4] = {pictures[0], pictures[1], pictures[2], pictures[3]};
            [e setFragmentTextures:four withRange:NSMakeRange(3, 4)];
            const id<MTLSamplerState> both[2] = {mixed, near};
            [e setFragmentSamplerStates:both withRange:NSMakeRange(0, 2)];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }

    // Four draws with argument buffers for both functions, one after the other in one buffer each. "argslate": they have other textures and
    // numbers while the draws are encoded, and theirs before the commit. "argsblit": a blit of the same command buffer brings them, from
    // other buffers into private ones, and the textures are new. "argskeyed": and the programs are made for the contents of the buffers.
    // "argsbytes": they are bytes handed over with a call, no buffers.
    const char *const names[] = {"args", "argslate", "argsblit", "argskeyed", "argsbytes"};
    for (int way = 0; way < 5; way++) {
        if (way == 3) {
            setenv("V3DKEYED", "1", 1);
        }
        NSArray<id<MTLTexture>> *pictures = some(); // that no job has seen
        id<MTLRenderPipelineState> p = pipeline(@"scene_arguments", &bgra, 1, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:@"scene_arguments_vertex"];
            d.vertexDescriptor = nil;
        });
        if (way == 3) {
            unsetenv("V3DKEYED");
        }
        id<MTLArgumentEncoder> places = [[gLibrary newFunctionWithName:@"scene_arguments_vertex"] newArgumentEncoderWithBufferIndex:2];
        id<MTLArgumentEncoder> looks = [[gLibrary newFunctionWithName:@"scene_arguments"] newArgumentEncoderWithBufferIndex:1];
        const float corners[12] = {0, 0, 1, 0, 0, 1, 1, 0, 1, 1, 0, 1};
        id<MTLBuffer> corner = [gDevice newBufferWithBytes:corners length:sizeof(corners) options:MTLResourceStorageModeShared];
        float more[8][4];
        for (int i = 0; i < 32; i++) {
            more[i / 4][i % 4] = noise((NSUInteger)i, 99) / 255.0f;
        }
        id<MTLBuffer> moreNumbers = [gDevice newBufferWithBytes:more length:sizeof(more) options:MTLResourceStorageModeShared];
        NSMutableArray<id<MTLTexture>> *bends = [NSMutableArray array];
        for (int k = 0; k < 2; k++) {
            [bends addObject:filled([MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:4 height:4 mipmapped:NO],
                                    ^(uint8_t *b, NSUInteger n, NSUInteger level) {
                                        memset(b, k == 0 ? 0 : 255, n);
                                    })];
        }
        id<MTLBuffer> fromVertices = zeros(4 * 256), fromFragments = zeros(4 * 256);
        const MTLResourceOptions where = way == 2 ? MTLResourceStorageModePrivate : MTLResourceStorageModeShared;
        id<MTLBuffer> forVertices = [gDevice newBufferWithLength:4 * 256 options:where], forFragments = [gDevice newBufferWithLength:4 * 256 options:where];
        void (^write)(id<MTLBuffer>, id<MTLBuffer>, NSUInteger) = ^(id<MTLBuffer> v, id<MTLBuffer> f, NSUInteger turned) {
            for (NSUInteger i = 0; i < 4; i++) {
                const NSUInteger k = (i + turned) % 4;
                [places setArgumentBuffer:v offset:256 * i];
                const float at[2] = {(i & 1) != 0 ? 0 : -1, (i & 2) != 0 ? 0 : -1}, size[2] = {0.75f, 0.875f};
                memcpy([places constantDataAtIndex:0], at, sizeof(at));
                memcpy([places constantDataAtIndex:1], size, sizeof(size));
                [places setTexture:bends[k & 1] atIndex:2];
                [places setBuffer:corner offset:0 atIndex:3];
                [looks setArgumentBuffer:f offset:256 * i];
                const float tint[4] = {0.25f * (k + 1), 0.5f, 0.75f - 0.125f * k, 1};
                memcpy([looks constantDataAtIndex:0], tint, sizeof(tint));
                [looks setTexture:pictures[k] atIndex:1];
                [looks setSamplerState:(k & 1) != 0 ? near : mixed atIndex:2];
                [looks setBuffer:moreNumbers offset:16 * k atIndex:3];
                for (NSUInteger j = 0; j < 3; j++) {
                    [looks setTexture:k == 2 && j == 1 ? nil : pictures[(k + j) % 4] atIndex:4 + j];
                }
                *(uint32_t *)[looks constantDataAtIndex:7] = (uint32_t)k;
            }
        };
        if (way == 0 || way >= 3) {
            write(forVertices, forFragments, 0);
        } else if (way == 1) {
            write(forVertices, forFragments, 1);
        } else {
            write(fromVertices, fromFragments, 0);
            gBefore = ^(id<MTLCommandBuffer> commands) {
                id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
                [blit copyFromBuffer:fromVertices sourceOffset:0 toBuffer:forVertices destinationOffset:0 size:4 * 256];
                [blit copyFromBuffer:fromFragments sourceOffset:0 toBuffer:forFragments destinationOffset:0 size:4 * 256];
                [blit endEncoding];
            };
        }
        id<MTLTexture> out = texture(bgra, 1, MTLTextureUsageShaderRead);
        scene(names[way], colourPass(@[out], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": out}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            for (id<MTLTexture> t in pictures) {
                [e useResource:t usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
            }
            [e useResource:bends[0] usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
            [e useResource:bends[1] usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
            [e useResource:corner usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
            [e useResource:moreNumbers usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
            [e setVertexBuffer:forVertices offset:0 atIndex:2];
            [e setFragmentBuffer:forFragments offset:0 atIndex:1];
            for (NSUInteger i = 0; i < 4; i++) {
                if (way == 4) {
                    [e setVertexBytes:(uint8_t *)forVertices.contents + 256 * i length:256 atIndex:2];
                    [e setFragmentBytes:(uint8_t *)forFragments.contents + 256 * i length:256 atIndex:1];
                } else {
                    [e setVertexBufferOffset:256 * i atIndex:2];
                    [e setFragmentBufferOffset:256 * i atIndex:1];
                }
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            }
            if (way == 1) {
                write(forVertices, forFragments, 0);
            }
        });
        gBefore = nil;
    }

    {   // a fragment function that writes into textures of an argument buffer, one of them at levels that it chooses
        id<MTLRenderPipelineState> p = pipeline(@"scene_writes_arguments", &bgra, 1, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:@"scene_arguments_vertex"];
            d.vertexDescriptor = nil;
        });
        id<MTLArgumentEncoder> places = [[gLibrary newFunctionWithName:@"scene_arguments_vertex"] newArgumentEncoderWithBufferIndex:2];
        id<MTLArgumentEncoder> into = [[gLibrary newFunctionWithName:@"scene_writes_arguments"] newArgumentEncoderWithBufferIndex:0];
        const float corners[12] = {0, 0, 2, 0, 0, 2, 2, 0, 2, 2, 0, 2}, at[2] = {-1, -1}, size[2] = {1, 1};
        id<MTLBuffer> corner = [gDevice newBufferWithBytes:corners length:sizeof(corners) options:MTLResourceStorageModeShared];
        id<MTLBuffer> v = zeros(places.encodedLength), f = zeros(into.encodedLength);
        id<MTLTexture> still = blank(MTLTextureType2D, MTLPixelFormatRGBA8Unorm, 4, 4, 1, 1, 1);
        id<MTLTexture> one = blank(MTLTextureType2D, MTLPixelFormatRGBA8Unorm, 64, 64, 1, 1, 1), levels = blank(MTLTextureType2D, MTLPixelFormatRGBA8Unorm, 32, 32, 1, 1, 4);
        [places setArgumentBuffer:v offset:0];
        memcpy([places constantDataAtIndex:0], at, sizeof(at));
        memcpy([places constantDataAtIndex:1], size, sizeof(size));
        [places setTexture:still atIndex:2];
        [places setBuffer:corner offset:0 atIndex:3];
        [into setArgumentBuffer:f offset:0];
        [into setTexture:one atIndex:0];
        [into setTexture:levels atIndex:1];
        id<MTLTexture> out = texture(bgra, 1, MTLTextureUsageShaderRead);
        scene("argswritten", colourPass(@[out], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": out}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e useResource:still usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
            [e useResource:corner usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
            [e useResource:one usage:MTLResourceUsageWrite stages:MTLRenderStageFragment];
            [e useResource:levels usage:MTLResourceUsageWrite stages:MTLRenderStageFragment];
            [e setVertexBuffer:v offset:0 atIndex:2];
            [e setFragmentBuffer:f offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
        // a job names them by the numbers that the compiler gave them: from 31 down, as they are met
        keepWritten(one, "argswritten", 31);
        keepWritten(levels, "argswritten", 30);
    }

    // Kernels that write all levels and slices of a texture, and ask for their sizes
    const MTLPixelFormat rgba = MTLPixelFormatRGBA8Unorm;
    const struct { const char *name; MTLTextureType type; NSUInteger width, height, depth, slices, levels; } kinds[] = {
        {"levels", MTLTextureType2D, 64, 48, 1, 1, 7}, {"levels", MTLTextureType2D, 61, 23, 1, 1, 5}, {"array", MTLTextureType2DArray, 32, 32, 1, 5, 4},
        {"cube", MTLTextureTypeCube, 32, 32, 1, 1, 5}, {"cubes", MTLTextureTypeCubeArray, 16, 16, 1, 3, 3}, {"volume", MTLTextureType3D, 32, 16, 8, 1, 4},
    };
    for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); k++) {
        id<MTLTexture> t = blank(kinds[k].type, rgba, kinds[k].width, kinds[k].height, kinds[k].depth, kinds[k].slices, kinds[k].levels);
        char name[32];
        snprintf(name, sizeof(name), "written%s%zu", kinds[k].name, k);
        computeScene(name, [NSString stringWithFormat:@"scene_writes_%s", kinds[k].name], @[zeros(16 * 16)], ^(id<MTLComputeCommandEncoder> e) {
            [e setTexture:t atIndex:0];
            [e dispatchThreadgroups:MTLSizeMake(8, 6, 5) threadsPerThreadgroup:MTLSizeMake(8, 8, 4)];
        });
        keepWritten(t, name, 0);
    }
    {
        id<MTLTexture> line = blank(MTLTextureType1D, rgba, 40, 1, 1, 1, 1), lines = blank(MTLTextureType1DArray, rgba, 40, 1, 1, 6, 1);
        computeScene("writtenlines", @"scene_writes_line", @[zeros(16 * 16)], ^(id<MTLComputeCommandEncoder> e) {
            [e setTexture:line atIndex:0];
            [e setTexture:lines atIndex:1];
            [e dispatchThreadgroups:MTLSizeMake(8, 1, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        });
        keepWritten(line, "writtenlines", 0);
        keepWritten(lines, "writtenlines", 1);
    }
    // "writtenlate": what is in the argument buffer comes from a blit just before; "writtenbytes": it is no buffer; "writtenoffset": further on in one
    for (int late = 0; late < 4; late++) {
        id<MTLArgumentEncoder> encoder = [[gLibrary newFunctionWithName:@"scene_writes_many"] newArgumentEncoderWithBufferIndex:1];
        id<MTLBuffer> arguments = zeros(encoder.encodedLength);
        [encoder setArgumentBuffer:arguments offset:0];
        NSArray<id<MTLTexture>> *t = @[blank(MTLTextureType2D, rgba, 32, 32, 1, 1, 2), blank(MTLTextureType2D, bgra, 32, 32, 1, 1, 3),
                                       blank(MTLTextureType2D, rgba, 32, 32, 1, 1, 4), blank(MTLTextureType2D, MTLPixelFormatR32Uint, 32, 32, 1, 1, 1)];
        for (NSUInteger k = 0; k < 4; k++) {
            [encoder setTexture:t[k] atIndex:k];
        }
        id<MTLBuffer> there = late == 0 ? arguments : zeros(arguments.length + 512);
        if (late == 3) {
            memcpy((uint8_t *)there.contents + 512, arguments.contents, arguments.length);
        }
        if (late == 1) {
            gBefore = ^(id<MTLCommandBuffer> commands) {
                id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
                [blit copyFromBuffer:arguments sourceOffset:0 toBuffer:there destinationOffset:0 size:arguments.length];
                [blit endEncoding];
            };
        }
        const char *name = late == 0 ? "writtenmany" : late == 1 ? "writtenlate" : late == 2 ? "writtenbytes" : "writtenoffset";
        computeScene(name, @"scene_writes_many", @[zeros(16 * 16), there], ^(id<MTLComputeCommandEncoder> e) {
            for (NSUInteger k = 0; k < 4; k++) {
                [e useResource:t[k] usage:MTLResourceUsageRead | MTLResourceUsageWrite];
            }
            if (late == 2) {
                [e setBytes:arguments.contents length:arguments.length atIndex:1];
            } else if (late == 3) {
                [e setBufferOffset:512 atIndex:1];
            }
            [e dispatchThreadgroups:MTLSizeMake(4, 4, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        });
        gBefore = nil;
        for (NSUInteger k = 0; k < 4; k++) {
            keepWritten(t[k], name, k < 3 ? 1 + k : 0); // as the compiler's numbers for them follow each other
        }
    }
    {   // a fragment function that writes into textures of the other shapes, and finds two that are not set
        id<MTLRenderPipelineState> p = pipeline(@"scene_writes_shapes", &bgra, 1, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:@"scene_lines_vertex"];
            d.vertexDescriptor = nil;
        });
        const float corners[6][4] = {{-1, -1}, {1, -1}, {-1, 1}, {1, -1}, {1, 1}, {-1, 1}};
        id<MTLBuffer> places = [gDevice newBufferWithBytes:corners length:sizeof(corners) options:MTLResourceStorageModeShared];
        MTLTextureDescriptor *d = [MTLTextureDescriptor textureBufferDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:6 resourceOptions:MTLResourceStorageModeShared
                                                                                         usage:MTLTextureUsageShaderRead];
        id<MTLTexture> placesTexture = [places newTextureWithDescriptor:d offset:0 bytesPerRow:sizeof(corners)];
        NSArray<id<MTLTexture>> *t = @[blank(MTLTextureType3D, rgba, 16, 16, 16, 1, 1), blank(MTLTextureType2DArray, rgba, 16, 16, 1, 4, 1),
                                       blank(MTLTextureTypeCube, rgba, 16, 16, 1, 1, 1), blank(MTLTextureType1D, rgba, 64, 1, 1, 1, 1),
                                       blank(MTLTextureType3D, rgba, 16, 16, 4, 1, 1)];
        id<MTLTexture> out = texture(bgra, 1, MTLTextureUsageShaderRead);
        scene("writtenshapes", colourPass(@[out], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": out}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexTexture:placesTexture atIndex:5];
            for (NSUInteger k = 0; k < 5; k++) {
                [e setFragmentTexture:t[k] atIndex:k];
            }
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
        for (NSUInteger k = 0; k < 5; k++) {
            keepWritten(t[k], "writtenshapes", k);
        }
    }
    {   // and by a vertex function: of floats, of whole numbers, over a buffer, and in layers; of triangles that are seen, and of some that are not
        id<MTLTexture> out = texture(bgra, 1, MTLTextureUsageShaderRead);
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:16 height:16 mipmapped:NO];
        d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        d.storageMode = MTLStorageModeShared;
        id<MTLTexture> floats = [gDevice newTextureWithDescriptor:d];
        d.pixelFormat = MTLPixelFormatRGBA32Uint;
        id<MTLTexture> numbers = [gDevice newTextureWithDescriptor:d];
        MTLTextureDescriptor *line = [MTLTextureDescriptor textureBufferDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:64 resourceOptions:MTLResourceStorageModeShared
                                                                                            usage:MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite];
        id<MTLBuffer> under = [gDevice newBufferWithLength:4096 options:MTLResourceStorageModeShared];
        id<MTLTexture> along = [under newTextureWithDescriptor:line offset:0 bytesPerRow:256];
        d.pixelFormat = MTLPixelFormatRGBA16Float;
        d.textureType = MTLTextureType2DArray;
        d.arrayLength = 3;
        id<MTLTexture> layers = [gDevice newTextureWithDescriptor:d];
        struct Vertex v[15];
        for (int k = 0; k < 15; k++) {
            const float x = k % 3 == 1 ? 0.8f : -0.7f, y = k % 3 == 2 ? 0.75f : -0.85f + 0.1f * (float)(k / 3);
            v[k] = (struct Vertex){{exactly(k > 11 ? x + 4 : x, kSize), exactly(y, kSize), 0.5f}, {(float)(k % 4) / 4, (float)(k % 5) / 4, (float)k / 16, 1}};
        }
        id<MTLBuffer> corners = vertices(v, 15);
        id<MTLRenderPipelineState> p = pipeline(@"scene_colour", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, ^(MTLRenderPipelineDescriptor *r) {
            r.vertexFunction = [gLibrary newFunctionWithName:@"scene_writes_pixels"];
        });
        scene("writtenvertices", colourPass(@[out], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": out}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:corners offset:0 atIndex:0];
            [e setVertexTexture:floats atIndex:0];
            [e setVertexTexture:numbers atIndex:1];
            [e setVertexTexture:along atIndex:2];
            [e setVertexTexture:layers atIndex:5];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:15];
        });
        // (as a job names those of a vertex function: from 100 on)
        keepWritten(floats, "writtenvertices", 100);
        keepWritten(numbers, "writtenvertices", 101);
        keepWritten(layers, "writtenvertices", 105);
    }
    {   // textures of a heap, for which the program uses the heap and not each of them
        MTLHeapDescriptor *hd = [MTLHeapDescriptor new];
        hd.size = 1 << 20;
        hd.storageMode = MTLStorageModeShared;
        hd.hazardTrackingMode = MTLHazardTrackingModeUntracked;
        id<MTLHeap> heap = [gDevice newHeapWithDescriptor:hd];
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:rgba width:32 height:32 mipmapped:NO];
        d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        d.storageMode = MTLStorageModeShared;
        id<MTLTexture> from = [heap newTextureWithDescriptor:d], to = [heap newTextureWithDescriptor:d];
        uint8_t pixels[32 * 32 * 4], nothing[32 * 32 * 4] = {0};
        for (NSUInteger i = 0; i < sizeof(pixels); i++) {
            pixels[i] = noise(i, 41);
        }
        [from replaceRegion:MTLRegionMake2D(0, 0, 32, 32) mipmapLevel:0 withBytes:pixels bytesPerRow:128];
        [to replaceRegion:MTLRegionMake2D(0, 0, 32, 32) mipmapLevel:0 withBytes:nothing bytesPerRow:128];
        id<MTLArgumentEncoder> encoder = [[gLibrary newFunctionWithName:@"scene_heap"] newArgumentEncoderWithBufferIndex:1];
        id<MTLBuffer> arguments = zeros(encoder.encodedLength);
        [encoder setArgumentBuffer:arguments offset:0];
        [encoder setTexture:from atIndex:0];
        [encoder setTexture:to atIndex:1];
        [encoder setTexture:from atIndex:2];
        computeScene("argsheap", @"scene_heap", @[zeros(16 * 16), arguments], ^(id<MTLComputeCommandEncoder> e) {
            [e useHeap:heap];
            [e dispatchThreadgroups:MTLSizeMake(4, 4, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        });
        keepWritten(to, "argsheap", 0);
    }
    {
        const MTLPixelFormat formats[31] = {
            MTLPixelFormatR8Unorm, MTLPixelFormatRG8Unorm, MTLPixelFormatR16Unorm, MTLPixelFormatRG16Unorm, MTLPixelFormatRGBA16Unorm, MTLPixelFormatBGR10A2Unorm,
            MTLPixelFormatR8Snorm, MTLPixelFormatRG8Snorm, MTLPixelFormatRGBA8Snorm, MTLPixelFormatRGBA16Snorm, MTLPixelFormatRG11B10Float, MTLPixelFormatRGB9E5Float,
            MTLPixelFormatR8Uint, MTLPixelFormatRG8Uint, MTLPixelFormatRGBA8Uint, MTLPixelFormatR16Uint, MTLPixelFormatRG16Uint, MTLPixelFormatRGBA16Uint,
            MTLPixelFormatR32Uint, MTLPixelFormatRG32Uint, MTLPixelFormatRGBA32Uint, MTLPixelFormatRGB10A2Uint,
            MTLPixelFormatR8Sint, MTLPixelFormatRG8Sint, MTLPixelFormatRGBA8Sint, MTLPixelFormatR16Sint, MTLPixelFormatRG16Sint, MTLPixelFormatRGBA16Sint,
            MTLPixelFormatR32Sint, MTLPixelFormatRG32Sint, MTLPixelFormatRGBA32Sint,
        };
        NSMutableArray<id<MTLTexture>> *t = [NSMutableArray array];
        for (NSUInteger k = 0; k < 31; k++) {
            [t addObject:blank(MTLTextureType2D, formats[k], 32, 32, 1, 1, 1)];
        }
        computeScene("writtenforms", @"scene_writes_formats", @[], ^(id<MTLComputeCommandEncoder> e) {
            for (NSUInteger k = 0; k < 31; k++) {
                [e setTexture:t[k] atIndex:k];
            }
            [e dispatchThreadgroups:MTLSizeMake(4, 4, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        });
        for (NSUInteger k = 0; k < 31; k++) {
            keepWritten(t[k], "writtenforms", k);
        }
    }
    {   // three triangles pairs over each other, their places and colours out of buffers that are textures
        id<MTLRenderPipelineState> p = pipeline(@"scene_lines", &bgra, 1, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:@"scene_lines_vertex"];
            d.vertexDescriptor = nil;
        });
        const float corners[6][2] = {{0, 0}, {1, 0}, {0, 1}, {1, 0}, {1, 1}, {0, 1}};
        id<MTLBuffer> places = zeros(64 + 18 * 16), colours = zeros(256 * 4), into = zeros(3 * 4096 * 4);
        for (int i = 0; i < 18; i++) {
            const float k = i / 6, x = corners[i % 6][0], y = corners[i % 6][1];
            const float place[4] = {-1 + 0.5f * k + x, -1 + 0.25f * k + 1.5f * y, x, y};
            memcpy((uint8_t *)places.contents + 64 + 16 * i, place, 16);
        }
        for (NSUInteger i = 0; i < colours.length; i++) {
            ((uint8_t *)colours.contents)[i] = noise(i, 7);
        }
        id<MTLTexture> (^over)(id<MTLBuffer>, MTLPixelFormat, NSUInteger, NSUInteger, NSUInteger) =
            ^(id<MTLBuffer> buffer, MTLPixelFormat format, NSUInteger offset, NSUInteger count, NSUInteger bytes) {
                MTLTextureDescriptor *d = [MTLTextureDescriptor textureBufferDescriptorWithPixelFormat:format width:count resourceOptions:MTLResourceStorageModeShared
                                                                                                 usage:MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite];
                return [buffer newTextureWithDescriptor:d offset:offset bytesPerRow:count * bytes];
            };
        id<MTLTexture> placesTexture = over(places, MTLPixelFormatRGBA32Float, 64, 18, 16), coloursTexture = over(colours, rgba, 0, 256, 4),
                       intoTexture = over(into, rgba, 0, 3 * 4096, 4), counts = blank(MTLTextureType2D, MTLPixelFormatR32Uint, 64, 64, 1, 1, 1);
        id<MTLTexture> out = texture(bgra, 1, MTLTextureUsageShaderRead);
        scene("lines", colourPass(@[out], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": out}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexTexture:placesTexture atIndex:5];
            [e setFragmentTexture:coloursTexture atIndex:0];
            [e setFragmentTexture:intoTexture atIndex:1];
            [e setFragmentTexture:counts atIndex:2];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:3];
        });
        keepWritten(counts, "lines", 2);
        if (gSystem) {
            NSString *path = [NSString stringWithFormat:@"%s/lines.image1.raw", gFolder];
            [[NSData dataWithBytes:into.contents length:into.length] writeToFile:path atomically:YES];
            [@"line" writeToFile:[path stringByAppendingString:@".tree"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        }
    }
}

/// Pictures wider or higher than 4096, up to V3D 7.1's 7680: rectangles of whole pixels in colours of whole 255ths, the last of them at the far
/// corner, so that both GPUs make the same bytes; and such pictures sampled around their edges and beyond 4096
static void wideScenes(void)
{
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm, none = MTLPixelFormatInvalid;
    id<MTLRenderPipelineState> flat = pipeline(@"scene_colour", &bgra, 1, none, none, 1, nil), all = pipeline(@"scene_sample_all", &bgra, 1, none, none, 1, nil);
    id<MTLRenderPipelineState> deepFlat = pipeline(@"scene_colour", &bgra, 1, MTLPixelFormatDepth32Float, none, 1, nil);
    enum { kRects = 600 };
    id<MTLBuffer> (^rects)(NSUInteger, NSUInteger) = ^(NSUInteger w, NSUInteger h) {
        struct Vertex *v = calloc(kRects * 6, sizeof(*v));
        uint32_t seed = 12345;
        for (int k = 0; k < kRects; k++) {
            uint32_t n[7];
            for (int i = 0; i < 7; i++) {
                n[i] = (seed = seed * 1664525u + 1013904223u) >> 8;
            }
            NSUInteger wide = 1 + n[2] % 200, high = 1 + n[3] % 200, x = n[0] % w, y = n[1] % h;
            if (k >= kRects - 4) { // one pixel, at each corner
                x = k & 1 ? w - 1 : 0, y = k & 2 ? h - 1 : 0, wide = high = 1;
            }
            const float x0 = 2.0f * x / w - 1, x1 = 2.0f * MIN(x + wide, w) / w - 1, y0 = 1 - 2.0f * y / h, y1 = 1 - 2.0f * MIN(y + high, h) / h;
            const float z = (float)(n[4] % 100) / 100, places[6][2] = {{x0, y0}, {x1, y0}, {x0, y1}, {x1, y0}, {x1, y1}, {x0, y1}};
            for (int c = 0; c < 6; c++) {
                v[6 * k + c] = (struct Vertex){{places[c][0], places[c][1], z}, {(n[4] & 255) / 255.0f, (n[5] & 255) / 255.0f, (n[6] & 255) / 255.0f, 1}};
            }
        }
        id<MTLBuffer> b = vertices(v, kRects * 6);
        free(v);
        return b;
    };
    const struct { const char *name; NSUInteger width, height; BOOL deep; } kinds[] = {
        {"wide7680", 7680, 64, NO}, {"high7680", 64, 7680, NO}, {"wide7680deep", 7680, 64, YES}, {"wide5120", 5120, 2880, NO},
    };
    for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); k++) {
        gSide = kinds[k].width, gHigh = kinds[k].height;
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLBuffer> b = rects(gSide, gHigh);
        MTLRenderPassDescriptor *pass = colourPass(@[t], MTLClearColorMake(0, 0, 1, 1));
        id<MTLDepthStencilState> nearer = nil;
        const BOOL deep = kinds[k].deep;
        if (deep) {
            pass.depthAttachment.texture = texture(MTLPixelFormatDepth32Float, 1, 0);
            pass.depthAttachment.loadAction = MTLLoadActionClear;
            pass.depthAttachment.storeAction = MTLStoreActionDontCare;
            pass.depthAttachment.clearDepth = 1;
            MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new];
            d.depthCompareFunction = MTLCompareFunctionLess;
            d.depthWriteEnabled = YES;
            nearer = [gDevice newDepthStencilStateWithDescriptor:d];
        }
        scene(kinds[k].name, pass, @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:deep ? deepFlat : flat];
            if (nearer != nil) {
                [e setDepthStencilState:nearer];
            }
            [e setVertexBuffer:b offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:kRects * 6];
        });
    }
    gSide = kSize, gHigh = 0;
    // 64 x 64 pixels of a larger picture, one for one: around 4096, and its far corner
    const struct { const char *name; NSUInteger width, height, x, y; } looks[] = {
        {"from7680", 7680, 64, 7616, 0}, {"from7680at4096", 7680, 64, 4064, 0}, {"fromhigh7680", 64, 7680, 0, 7616}, {"from5120", 5120, 2880, 5056, 2816},
        // and of those that no pass draws into. The record has 14 bits for each side, in which 16384 is 0: whether the GPU takes that for 16384 only
        // these scenes tell, and 16383 has to be right in any case.
        {"from8192", 8192, 64, 8128, 0}, {"from16383", 16383, 64, 16319, 0}, {"fromhigh16383", 64, 16383, 0, 16319},
        {"from16384", 16384, 64, 16320, 0}, {"from16384at8192", 16384, 64, 8160, 0}, {"fromhigh16384", 64, 16384, 0, 16320},
    };
    id<MTLSamplerState> nearest = [gDevice newSamplerStateWithDescriptor:[MTLSamplerDescriptor new]];
    for (size_t k = 0; k < sizeof(looks) / sizeof(looks[0]); k++) {
        const NSUInteger w = looks[k].width, h = looks[k].height;
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:bgra width:w height:h mipmapped:NO];
        id<MTLTexture> from = filled(d, ^(uint8_t *b, NSUInteger n, NSUInteger level) {
            for (NSUInteger i = 0; i + 3 < n; i += 4) {
                const uint32_t word = (uint32_t)(i / 4) * 2654435761u;
                b[i] = (uint8_t)(word >> 24), b[i + 1] = (uint8_t)(word >> 16), b[i + 2] = (uint8_t)(word >> 8), b[i + 3] = 255;
            }
        });
        const float u0 = (float)looks[k].x / w, u1 = (float)(looks[k].x + 64) / w, v0 = (float)looks[k].y / h, v1 = (float)(looks[k].y + 64) / h;
        const struct Vertex corners[6] = {{{-1, 1, 0}, {u0, 0, v0, 1}}, {{1, 1, 0}, {u1, 0, v0, 1}}, {{-1, -1, 0}, {u0, 0, v1, 1}},
                                          {{1, 1, 0}, {u1, 0, v0, 1}}, {{1, -1, 0}, {u1, 0, v1, 1}}, {{-1, -1, 0}, {u0, 0, v1, 1}}};
        id<MTLTexture> out = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLBuffer> q = vertices(corners, 6);
        scene(looks[k].name, colourPass(@[out], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": out}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:all];
            [e setVertexBuffer:q offset:0 atIndex:0];
            [e setFragmentTexture:from atIndex:0];
            [e setFragmentSamplerState:nearest atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
    }
    // kernels that read one such picture and write another, all of it
    const struct { const char *name; NSUInteger width, height; } writes[] = {{"written8192", 8192, 16}, {"written16384", 16384, 16}, {"writtenhigh16384", 16, 16384}};
    for (size_t k = 0; k < sizeof(writes) / sizeof(writes[0]); k++) {
        const NSUInteger w = writes[k].width, h = writes[k].height;
        id<MTLTexture> from = filled([MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:w height:h mipmapped:NO],
                                     ^(uint8_t *b, NSUInteger n, NSUInteger level) {
                                         for (NSUInteger i = 0; i < n; i++) {
                                             b[i] = noise(i, 1640) & ((i & 3) == 0 ? 0xfe : 0xff); // the kernel halves red, and half a step is rounded either way
                                         }
                                     });
        id<MTLTexture> to = blank(MTLTextureType2D, MTLPixelFormatRGBA8Unorm, w, h, 1, 1, 1);
        computeScene(writes[k].name, @"scene_image", @[], ^(id<MTLComputeCommandEncoder> e) {
            [e setTexture:from atIndex:0];
            [e setTexture:to atIndex:1];
            [e dispatchThreads:MTLSizeMake(w, h, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        });
        keepWritten(to, writes[k].name, 0);
    }
}

/// Surfaces with two pixels in four bytes, as cameras and video have them: sampled as pixels of two bytes and as half as many of four, and
/// drawn into and sampled again as both
static void pairScenes(void)
{
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm, none = MTLPixelFormatInvalid;
    const struct Vertex corners[6] = {
        {{-1, -1, 0.5f}, {1, 1, 1, 1}}, {{1, -1, 0.5f}, {1, 1, 1, 1}}, {{-1, 1, 0.5f}, {1, 1, 1, 1}},
        {{1, -1, 0.5f}, {1, 1, 1, 1}}, {{1, 1, 0.5f}, {1, 1, 1, 1}}, {{-1, 1, 0.5f}, {1, 1, 1, 1}},
    };
    const struct Vertex triangle[3] = {{{-0.8f, -0.8f, 0.5f}, {1, 0, 0.5f, 1}}, {{0.8f, -0.8f, 0.5f}, {0, 1, 0, 0.5f}}, {{0, 0.8f, 0.5f}, {0, 0, 1, 1}}};
    id<MTLBuffer> quad = vertices(corners, 6), tri = vertices(triangle, 3);
    const struct { const char *name; uint32_t kind; } kinds[] = {{"2vuy", '2vuy'}, {"yuvs", 'yuvs'}};
    char name[32];
    for (int k = 0; k < 2; k++) {
        IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @64, (id)kIOSurfaceHeight: @64, (id)kIOSurfaceBytesPerElement: @4,
            (id)kIOSurfaceElementWidth: @2, (id)kIOSurfaceElementHeight: @1, (id)kIOSurfaceBytesPerRow: @128, (id)kIOSurfacePixelFormat: @(kinds[k].kind)});
        IOSurfaceLock(surface, 0, NULL);
        for (NSUInteger i = 0; i < 64 * 128; i++) {
            ((uint8_t *)IOSurfaceGetBaseAddress(surface))[i] = noise(i, 1300 + (NSUInteger)k);
        }
        IOSurfaceUnlock(surface, 0, NULL);
        NSMutableArray<id<MTLTexture>> *takes = [NSMutableArray array]; // two bytes a pixel; four, and half as many
        for (int t = 0; t < 2; t++) {
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:t == 0 ? MTLPixelFormatRG8Unorm : MTLPixelFormatRGBA8Unorm width:t == 0 ? 64 : 32
                                                                                        height:64 mipmapped:NO];
            d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
            d.storageMode = MTLStorageModeShared;
            id<MTLTexture> made = [gDevice newTextureWithDescriptor:d iosurface:surface plane:0];
            if (made == nil) {
                printf("scenes: FAILED: no texture of a surface of kind %s\n", kinds[k].name);
                CFRelease(surface);
                return;
            }
            [takes addObject:made];
        }
        CFRelease(surface);
        const char *const kind = kinds[k].name;
        void (^sampled)(const char *, NSUInteger) = ^(const char *how, NSUInteger t) {
            id<MTLSamplerState> sampler = [gDevice newSamplerStateWithDescriptor:[MTLSamplerDescriptor new]]; // the nearest pixel
            id<MTLTexture> out = texture(bgra, 1, MTLTextureUsageShaderRead);
            id<MTLRenderPipelineState> p = pipeline(@"scene_sample", &bgra, 1, none, none, 1, nil);
            const float level = 0;
            char of[32];
            snprintf(of, sizeof(of), "%s%s%lu", kind, how, (unsigned long)t);
            scene(of, colourPass(@[out], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": out}, ^(id<MTLRenderCommandEncoder> e) {
                [e setRenderPipelineState:p];
                [e setVertexBuffer:quad offset:0 atIndex:0];
                [e setFragmentTexture:takes[t] atIndex:0];
                [e setFragmentSamplerState:sampler atIndex:0];
                [e setFragmentBytes:&level length:sizeof(level) atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            });
        };
        sampled("bytes", 0);
        sampled("bytes", 1);
        for (NSUInteger t = 0; t < 2; t++) {
            const MTLPixelFormat format = takes[t].pixelFormat;
            id<MTLRenderPipelineState> p = pipeline(@"scene_colour", &format, 1, none, none, 1, nil);
            snprintf(name, sizeof(name), "%sinto%lu", kind, (unsigned long)t);
            gSide = takes[t].width, gHigh = 64;
            scene(name, colourPass(@[takes[t]], MTLClearColorMake(0.2, 0.3, 0.4, 0.9)), @{@"colour0": takes[t]}, ^(id<MTLRenderCommandEncoder> e) {
                [e setRenderPipelineState:p];
                [e setVertexBuffer:tri offset:0 atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            });
            gSide = kSize, gHigh = 0;
            sampled("drawn", t);
        }
    }
}

/// What a draw of patches is to become (BroadcomV3D71Tessellation.h): runs of instances, all out of one buffer of points, one of 16-bit indices and one of records,
/// which an attribute takes by instance from the base instance on. The records and points that no run names are there to be seen: red patterns in the row at
/// the top, which stays black if every run finds its own, and points all at one place, of which nothing is seen.
///   runs         a run of 5 squares, one of 4 triangles, a single square, and a square of the very first record, which follows others with a base instance
///   runsfar      the same behind 70,000 more records and points: neither a 16-bit index with the base vertex nor the base instance may be cut to 16 bits.
///                (its records have 8 bytes and not 16: a buffer of more than 1 MiB does not come into a job file)
///   runsmemory   the same as runs, the record read from memory by the instance's number: the other way, if the first is wrong on a V3D
static void patchScenes(void)
{
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm, none = MTLPixelFormatInvalid;
    enum { kPoints = 4 + 9 + 3, kRecords = 14, kIndices = 3 + 24 + 3, kFar = 70000 };
    uint16_t indices[kIndices] = {0, 1, 2}; // the first three belong to no run
    for (int k = 0; k < 4; k++) { // a square of 2 x 2 cells
        const int a = k % 2 + 3 * (k / 2);
        const uint16_t cell[6] = {a, a + 1, a + 3, a + 3, a + 1, a + 4};
        memcpy(indices + 3 + 6 * k, cell, sizeof(cell));
    }
    memcpy(indices + 27, (const uint16_t[]){0, 1, 2}, 6);
    id<MTLBuffer> numbers = [gDevice newBufferWithBytes:indices length:sizeof(indices) options:MTLResourceStorageModeShared];
    // the cell, and the colour: 16 is that of a record that nobody should take
    static const uint32_t records[kRecords][2] = {{10, 10}, {12, 16}, {13, 16}, {0, 1}, {1, 2}, {2, 3}, {3, 4}, {4, 5}, {5, 6}, {6, 7}, {7, 8}, {8, 9}, {9, 10}, {15, 16}};
    const struct { const char *name; NSString *vertex; NSUInteger before; } ways[] = {
        {"runs", @"runs_attribute", 0}, {"runsfar", @"runs_attribute", kFar}, {"runsmemory", @"runs_memory", 0},
    };
    for (size_t way = 0; way < sizeof(ways) / sizeof(ways[0]); way++) {
        const NSUInteger before = ways[way].before, words = before != 0 ? 2 : 4; // of a record; the first two say something
        NSString *const vertex = ways[way].vertex;
        const BOOL inMemory = way == 2;
        id<MTLBuffer> points = [gDevice newBufferWithLength:(before + kPoints) * 8 options:MTLResourceStorageModeShared];
        id<MTLBuffer> own = [gDevice newBufferWithLength:(before + kRecords) * words * 4 options:MTLResourceStorageModeShared];
        float (*at)[2] = points.contents;
        uint32_t *record = own.contents;
        for (NSUInteger i = 0; i < before + 4; i++) {
            at[i][0] = at[i][1] = 0.5f;
        }
        for (NSUInteger i = 0; i < 9; i++) {
            at[before + 4 + i][0] = (i % 3) * 0.5f;
            at[before + 4 + i][1] = (i / 3) * 0.5f;
        }
        memcpy(at[before + 13], (const float[]){0, 0, 1, 0, 0, 1}, 24);
        for (NSUInteger i = 0; i < before; i++) {
            record[words * i] = 12 + i % 4;
            record[words * i + 1] = 16;
        }
        for (NSUInteger i = 0; i < kRecords; i++) {
            memcpy(&record[words * (before + i)], records[i], sizeof(records[i]));
        }
        id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
        id<MTLRenderPipelineState> p = pipeline(@"stage_plain", &bgra, 1, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:vertex];
            MTLVertexDescriptor *v = [MTLVertexDescriptor vertexDescriptor];
            v.attributes[0].format = MTLVertexFormatFloat2;
            v.layouts[0].stride = 8;
            if (!inMemory) {
                v.attributes[1].format = words == 4 ? MTLVertexFormatUInt4 : MTLVertexFormatUInt2;
                v.attributes[1].bufferIndex = 1;
                v.layouts[1].stride = words * 4;
                v.layouts[1].stepFunction = MTLVertexStepFunctionPerInstance;
            }
            d.vertexDescriptor = v;
        });
        const struct { NSUInteger indices, from, instances, firstPoint, firstRecord; } runs[] = {
            {24, 3, 5, 4, 3}, {3, 27, 4, 13, 8}, {24, 3, 1, 4, 12}, {24, 3, 1, 4, 0},
        };
        const size_t count = sizeof(runs) / sizeof(runs[0]);
        const __typeof__(runs[0]) *const all = runs; // a block does not take an array
        scene(ways[way].name, colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:points offset:0 atIndex:0];
            [e setVertexBuffer:own offset:0 atIndex:1];
            for (size_t i = 0; i < count; i++) {
                [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:all[i].indices indexType:MTLIndexTypeUInt16 indexBuffer:numbers
                       indexBufferOffset:2 * all[i].from instanceCount:all[i].instances baseVertex:(NSInteger)(before + all[i].firstPoint)
                            baseInstance:before + all[i].firstRecord];
            }
        });
    }
}

// ---- draws of patches

/// A draw of 16 patches, and more pipeline state than fits a name. What is 0 is as Metal has it from the start, or as said
struct PatchDraw {
    const char *function;            // what follows "patch_quad" or "patch_tri" in its name; NULL: nothing
    uint8_t partition, step;         // MTLTessellationPartitionMode, MTLTessellationFactorStepFunction
    uint8_t indexBytes;              // of the control points' indices: 0, 2 or 4
    uint32_t largest;                // 0: 64
    uint32_t first, count;           // patches; count 0: 16
    uint32_t base, instances;        // instances 0: one
    uint32_t rate;                   // of the data by instance; 0: 1
    uint32_t points;                 // control points that the draw says a patch has; 0: as many as the function says
    float scale;                     // not 0: the pipeline takes one, and the draw sets it, if it is not below 0
    BOOL everything;                 // factors of every kind, among them such that no patch is drawn
    BOOL simple;                     // factors that cut a patch at whole pixels alone
    BOOL listed;                     // by a list of patches
    BOOL indirect;
    BOOL lines, culls, turned;       // turned: the triangles run counterclockwise
    BOOL sameTint;                   // the patches' data step by nothing
    BOOL farther;                    // the buffers with more space between their elements, and the strides given with the buffers, at the numbers 7, 8 and 9
    BOOL numbered;                   // the colours are the patches' numbers
    uint8_t beside;                  // the first three buffers start so many bytes behind a multiple of 4
    BOOL odd;                        // with `farther`: strides that are no multiples of 4
    BOOL wholes;                     // the colours are whole numbers to the pipeline, and floats to the function
    BOOL nearly;                     // factors inside whose product with the scale, 0.939453125, is less above 1 than a factor counts
    float offset;                    // of all patches to the right, in pixels: lines run through the pixels' centres, or a quarter beside them
};

enum { kPatches = 16, kPatchSide = 128, kPatchShifts = 8, kFactorSets = 160, kPatchBefore = 32 }; // Before: bytes that the draw's offset leaves out

static BOOL gDivided;                // DIVIDED=1: the stand-in draws the patches: our own dividing, and draws of instances as the driver makes them, but by Metal's calls
static const char *gFault;           // PATCHFAULT=<name>: with a mistake as a driver could have it, for tools/patchscenes.sh

static BOOL fault(const char *name)
{
    return gFault != NULL && strcmp(gFault, name) == 0;
}

/// The buffers of a draw. What stands before an element that counts is not to be taken: other numbers than any that do
struct PatchBuffers {
    __strong id<MTLBuffer> points, tints, shifts, list, indices, factors, counts;
    uint32_t strides[3];             // of the first three
    uint32_t perPatch;               // control points
    size_t set, factorOffset, factorStride;
};

/// Whole numbers that look like nothing, always the same
static uint32_t scattered(uint32_t x)
{
    x = (x ^ x >> 15) * 0x9e3779b1u;
    x = (x ^ x >> 13) * 0x85ebca77u;
    return x ^ x >> 16;
}

/// Where control point `k` of a patch of 24 pixels is, in those pixels. All borders are a quarter of a pixel beside the pixels' centres (the long side of a triangle
/// a third; patchBuffers() begins at a quarter to the right and three quarters down), so that no GPU's rounding decides what is drawn. In those of 10 and 16 the points within are moved
static void placeOfPoint(uint32_t patch, uint32_t k, uint32_t perPatch, BOOL quad, float at[2])
{
    if (perPatch < 10) {
        at[0] = (k == 1 || k == 2) ? 24 : 0;
        at[1] = quad ? (k == 2 || k == 3 ? 24 : 0) : k == 2 ? 24 : 0;
    } else if (quad) {
        at[0] = 8 * (k % 4);
        at[1] = 8 * (k / 4);
        if (k == 5 || k == 6 || k == 9 || k == 10) {
            at[0] += 6 * (patch % 3) - 6.0f;
            at[1] += 5 * (patch % 4) - 7.0f;
        }
    } else { // from the right angle, 24 along x and 24 along y
        const uint32_t row = k < 4 ? 0 : k < 7 ? 1 : k < 9 ? 2 : 3, a = k - (row == 0 ? 0 : row == 1 ? 4 : row == 2 ? 7 : 9);
        at[0] = 8 * a + 8 * row;
        at[1] = 8 * row;
        if (k == 5) {
            at[0] += 3;
            at[1] -= 2 + patch % 3;
        }
    }
    if (patch % 5 == 2) { // these are seen from behind
        const float x = at[0];
        at[0] = 24 - at[1];
        at[1] = 24 - x;
    }
}

static uint32_t smallFloat(float value, uint32_t bits) // of 5 bits of exponent, and so many more
{
    int exponent;
    const float part = frexpf(value, &exponent);
    return value == 0 ? 0 : (uint32_t)(exponent + 14) << bits | (uint32_t)((part * 2 - 1) * (1 << bits));
}

/// What tools/scenes.metal's PatchFormatsPoint reads: a place, and one colour in every format
struct FormatsPoint {
    float at[3];
    uint8_t bgra[4];
    int16_t lean[2];
    __fp16 halves[4];
    uint32_t tens;
    uint8_t bytes[4];
    int16_t shorts[3];
    uint8_t one[2];
    uint32_t words, small, shared;
};

static void factorsOfSet(uint32_t set, BOOL quad, const struct PatchDraw *draw, __fp16 factors[6])
{
    // one, the largest, and beyond; an edge of nothing, below nothing, and no number: these patches vanish; the same inside, where it does not matter
    static const float all[kPatches][6] = {
        {1, 1, 1, 1, 1, 1}, {64, 64, 64, 64, 64, 64}, {2, 3, 5, 7, 4, 6}, {1.5f, 2.5f, 3.3f, 4.7f, 2.2f, 5.9f}, {0, 3, 3, 3, 3, 3}, {3, -2, 3, 3, 3, 3}, {3, 3, NAN, 3, 3, 3},
        {4, 5, 6, 7, NAN, 0}, {5, 5, 6, 5, 1, 1}, {1, 1, 1, 1, 6, 5}, {INFINITY, 3, 4, 100, 9, 9}, {16.5f, 3, 8.2f, 1, 7.7f, 3}, {1.01f, 1, 1, 1, 1, 1}, {63.5f, 20, 33, 1, 11, 30},
        {0.3f, 0.6f, 4, 4, 3, 0.2f}, {8, 8, 8, 8, 8, 8},
    };
    for (uint32_t i = 0; i < (quad ? 6 : 4); i++) {
        const uint32_t from = !quad && i == 3 ? 4 : i;
        factors[i] = draw->everything ? (__fp16)all[set % kPatches][from] : draw->simple ? (quad ? 4 : i < 3 ? 3 : 2) : (__fp16)(1 + scattered(set * 8 + from + 77) % 13 * 0.5f);
    }
    if (!draw->everything && set % 3 == 1) { // as the one before, so that some patches follow each other with one pattern
        factorsOfSet(set - 1, quad, draw, factors);
    }
    if (draw->nearly) {
        for (uint32_t i = quad ? 4 + (set & 1) : 3; i < (quad ? 6 : 4); i++) {
            factors[i] = 1.064453125f;
        }
    }
}

static struct PatchBuffers patchBuffers(const struct PatchDraw *draw, BOOL quad)
{
    const BOOL curved = draw->function != NULL && strcmp(draw->function, "_curved") == 0, formats = draw->function != NULL && strcmp(draw->function, "_formats") == 0;
    const uint32_t own = curved ? (quad ? 16 : 10) : quad ? 4 : 3, said = draw->points != 0 ? draw->points : own;
    const uint32_t perPatch = draw->function != NULL && strcmp(draw->function, "_any") == 0 ? said : own, count = kPatches * perPatch + 8;
    struct PatchBuffers b = {.strides = {formats && !gDivided ? sizeof(struct FormatsPoint) : 20, 16, 16}, .perPatch = perPatch, .set = quad ? 12 : 8};
    if (draw->farther) {
        b.strides[0] += 8, b.strides[1] += 16, b.strides[2] += 32;
    }
    if (draw->odd) {
        b.strides[0] += 1, b.strides[1] += 2, b.strides[2] += 3;
    }
    const uint32_t before = kPatchBefore + draw->beside;
    b.points = [gDevice newBufferWithLength:before + count * b.strides[0] options:MTLResourceStorageModeShared];
    b.tints = [gDevice newBufferWithLength:before + kPatches * b.strides[1] options:MTLResourceStorageModeShared];
    b.shifts = [gDevice newBufferWithLength:before + kPatchShifts * b.strides[2] options:MTLResourceStorageModeShared];
    for (uint32_t i = 0; i < count; i++) {
        const uint32_t patch = i / perPatch % kPatches, some = scattered(i + 1);
        uint8_t *const to = (uint8_t *)b.points.contents + before + i * b.strides[0];
        struct FormatsPoint f = {.lean = {(int16_t)(some >> 3), (int16_t)(some >> 11)}, .one = {255, 7}};
        float at[2];
        placeOfPoint(patch, i % perPatch, perPatch, quad, at);
        f.at[0] = (at[0] + 32 * (patch % 4) + 2.25f) / (kPatchSide / 2) - 1;
        f.at[1] = 1 - (at[1] + 32 * (patch / 4) + 1.75f) / (kPatchSide / 2);
        f.at[2] = 0.4f + 0.01f * (some >> 5 & 3);
        if (formats) {
            float quarters[3];
            for (uint32_t c = 0; c < 3; c++) {
                const uint32_t n = 1 + (some >> (9 + 5 * c)) % 4;
                quarters[c] = n * 0.25f;
                f.bytes[c] = (uint8_t)n;
                f.shorts[c] = (int16_t)-n;
                f.words |= n << 8 * c;
                f.halves[c] = quarters[c];
                f.bgra[2 - c] = (uint8_t)lrintf(quarters[c] * 255);
                f.tens |= (uint32_t)lrintf(quarters[c] * 1023) << 10 * c;
                f.shared |= (uint32_t)(quarters[c] * 256) << 9 * c;
            }
            f.bgra[3] = 255;
            f.shared |= 16u << 27;
            f.small = smallFloat(quarters[0], 6) | smallFloat(quarters[1], 6) << 11 | smallFloat(quarters[2], 5) << 22;
            if (!gDivided) {
                memcpy(to, &f, sizeof(f));
                continue;
            }
            const uint8_t swapped[3] = {f.bgra[2], f.bgra[1], f.bgra[0]};
            if (!fault("order of a colour")) {
                memcpy(f.bgra, swapped, 3);
            }
        } else {
            const uint32_t colour = 0xff000000 | (some & 0x7f7f7f) + 0x606060;
            memcpy(f.bgra, &colour, 4);
        }
        memcpy(to, &f, 20); // the place, the colour, the lean
    }
    for (uint32_t i = 0; i < kPatches; i++) {
        const uint32_t some = scattered(i + 1000);
        const float tint[4] = {0.4f + 0.2f * (some >> 4 & 3), 0.4f + 0.2f * (some >> 9 & 3), 0.4f + 0.2f * (some >> 14 & 3), 1};
        memcpy((uint8_t *)b.tints.contents + before + i * b.strides[1], tint, 16);
    }
    for (uint32_t i = 0; i < kPatchShifts; i++) { // two pixels to the right and down for each, and a depth of its own
        const float shift[4] = {(i % 4) / (float)(kPatchSide / 4), -(float)(i % 4) / (kPatchSide / 4), 0.12f * ((i * 5 + 2) % kPatchShifts) - 0.35f, 0};
        memcpy((uint8_t *)b.shifts.contents + before + i * b.strides[2], shift, 16);
    }
    // the list: the first word is not of it. It is as long as the draw needs it and not longer
    const uint32_t patches = draw->first + (draw->count ?: kPatches);
    uint32_t list[1 + kPatches + 1] = {kPatches - 1};
    for (uint32_t i = 0; i < patches; i++) {
        list[1 + i] = (i * 5 + 2) % kPatches;
    }
    b.list = [gDevice newBufferWithBytes:list length:4 * (1 + patches) options:MTLResourceStorageModeShared];
    // the control points from the last to the first, but in the first four patches; the first index is not one
    b.indices = [gDevice newBufferWithLength:4 * (count + 1) options:MTLResourceStorageModeShared];
    for (uint32_t i = 0; i < count; i++) {
        const uint32_t whole = kPatches * perPatch, to = i < 4 * perPatch || i >= whole ? i : whole + 4 * perPatch - 1 - i;
        if (draw->indexBytes == 2) {
            ((uint16_t *)b.indices.contents)[1 + i] = (uint16_t)to;
        } else {
            ((uint32_t *)b.indices.contents)[1 + i] = to;
        }
    }
    b.factorOffset = b.set;
    b.factorStride = draw->step == MTLTessellationFactorStepFunctionPerInstance ? 2 * b.set : draw->step == MTLTessellationFactorStepFunctionPerPatchAndPerInstance ? 18 * b.set : 0;
    b.factors = [gDevice newBufferWithLength:b.factorOffset + kFactorSets * b.set options:MTLResourceStorageModeShared];
    for (uint32_t i = 0; i < kFactorSets; i++) {
        __fp16 factors[6];
        factorsOfSet(i, quad, draw, factors);
        memcpy((uint8_t *)b.factors.contents + b.factorOffset + i * b.set, factors, b.set);
    }
    memset(b.factors.contents, 0x40, b.factorOffset); // 2.125 each: none of the others
    const MTLDrawPatchIndirectArguments counts[2] = {{1, 1, 0, 0}, {.patchCount = draw->count ?: kPatches, .instanceCount = draw->instances ?: 1, .patchStart = draw->first, .baseInstance = draw->base}};
    b.counts = [gDevice newBufferWithBytes:counts length:sizeof(counts) options:MTLResourceStorageModeShared];
    return b;
}

/// A landscape from its control points: 8 x 7 patches, or twice as many triangles, whose factors go by how far away their edges are. Two patches cut an edge that they share alike
static struct PatchBuffers terrainBuffers(const struct PatchDraw *draw, BOOL quad, uint32_t *patches)
{
    enum { kAcross = 8, kDeep = 7 };
    const uint32_t perPatch = quad ? 4 : 3;
    struct PatchBuffers b = {.strides = {16}, .perPatch = perPatch, .set = quad ? 12 : 8};
    *patches = kAcross * kDeep * (quad ? 1 : 2);
    b.points = [gDevice newBufferWithLength:kPatchBefore + *patches * perPatch * 16 options:MTLResourceStorageModeShared];
    b.factors = [gDevice newBufferWithLength:*patches * b.set options:MTLResourceStorageModeShared];
    float (*at)[4] = (void *)((uint8_t *)b.points.contents + kPatchBefore);
    for (uint32_t i = 0; i < *patches; i++) {
        const uint32_t cell = quad ? i : i / 2, x = cell % kAcross, z = cell / kAcross;
        static const uint8_t corners[3][4][2] = {{{0, 0}, {1, 0}, {1, 1}, {0, 1}}, {{0, 0}, {1, 0}, {1, 1}}, {{1, 1}, {0, 1}, {0, 0}}};
        const uint8_t (*const corner)[2] = corners[quad ? 0 : 1 + i % 2];
        for (uint32_t k = 0; k < perPatch; k++) {
            float *p = at[i * perPatch + k];
            p[0] = 2.5f * (x + corner[k][0]) - 10, p[1] = 0, p[2] = 3.5f - 2.5f * (z + corner[k][1]), p[3] = 1;
        }
        // a quad's edges are u = 0, v = 0, u = 1 and v = 1, between the points 0 3, 0 1, 1 2 and 3 2; a triangle's lie across from the points 0, 1 and 2
        static const uint8_t ends[2][4][2] = {{{1, 2}, {2, 0}, {0, 1}}, {{0, 3}, {0, 1}, {1, 2}, {3, 2}}};
        __fp16 factors[6];
        float least = 64;
        for (uint32_t e = 0; e < perPatch; e++) {
            const float *p = at[i * perPatch + ends[quad][e][0]], *q = at[i * perPatch + ends[quad][e][1]];
            const float mx = (p[0] + q[0]) / 2, mz = (p[2] + q[2]) / 2 - 3, factor = 6 * draw->largest / sqrtf(mx * mx + mz * mz + 4);
            factors[e] = (__fp16)factor;
            least = MIN(least, factor);
        }
        factors[perPatch] = factors[perPatch + (quad ? 1 : 0)] = (__fp16)least;
        memcpy((uint8_t *)b.factors.contents + i * b.set, factors, b.set);
    }
    return b;
}

static id<MTLRenderPipelineState> patchPipeline(const struct PatchDraw *draw, const struct PatchBuffers *b, BOOL quad)
{
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm;
    NSString *const which = @(draw->function ?: "");
    const BOOL layers = [which isEqual:@"_layers"], terrain = [which isEqual:@"_terrain"], formats = [which isEqual:@"_formats"], memory = [which isEqual:@"_memory"];
    return pipeline(draw->numbered ? (gDivided ? @"divided_numbers" : @"patch_numbers") : @"patch_colour", &bgra, 1, MTLPixelFormatDepth32Float, MTLPixelFormatInvalid, 1,
                    ^(MTLRenderPipelineDescriptor *d) {
        MTLVertexDescriptor *v = [MTLVertexDescriptor vertexDescriptor];
        d.inputPrimitiveTopology = layers ? MTLPrimitiveTopologyClassTriangle : MTLPrimitiveTopologyClassUnspecified;
        if (gDivided) {
            d.vertexFunction = [gLibrary newFunctionWithName:[NSString stringWithFormat:@"divided_%s%@", quad ? "quad" : "tri", layers || terrain ? which : @""]];
            v.attributes[0].format = MTLVertexFormatFloat2;
            v.attributes[0].bufferIndex = 10;
            v.attributes[1].format = MTLVertexFormatUInt4;
            v.attributes[1].bufferIndex = 11;
            v.layouts[10].stride = kBroadcomV3D71PointBytes;
            v.layouts[11].stride = sizeof(struct BroadcomV3D71PatchRecord);
            v.layouts[11].stepFunction = MTLVertexStepFunctionPerInstance;
            d.vertexDescriptor = v;
            return;
        }
        d.vertexFunction = [gLibrary newFunctionWithName:[NSString stringWithFormat:@"patch_%s%@", quad ? "quad" : "tri", which]];
        d.tessellationPartitionMode = draw->partition;
        d.tessellationFactorStepFunction = draw->step;
        d.maxTessellationFactor = draw->largest ?: 64;
        d.tessellationFactorScaleEnabled = draw->scale != 0;
        d.tessellationOutputWindingOrder = draw->turned ? MTLWindingCounterClockwise : MTLWindingClockwise;
        d.tessellationControlPointIndexType = draw->indexBytes == 0 ? MTLTessellationControlPointIndexTypeNone
            : draw->indexBytes == 2 ? MTLTessellationControlPointIndexTypeUInt16 : MTLTessellationControlPointIndexTypeUInt32;
        const struct { uint8_t location, format, offset; } plain[] = {{0, MTLVertexFormatFloat3, 0}, {1, MTLVertexFormatUChar4Normalized, 12}, {2, MTLVertexFormatShort2Normalized, 16}},
            many[] = {{0, MTLVertexFormatFloat3, offsetof(struct FormatsPoint, at)}, {1, MTLVertexFormatUChar4Normalized_BGRA, offsetof(struct FormatsPoint, bgra)},
                {2, MTLVertexFormatShort2Normalized, offsetof(struct FormatsPoint, lean)}, {3, MTLVertexFormatHalf3, offsetof(struct FormatsPoint, halves)},
                {4, MTLVertexFormatUInt1010102Normalized, offsetof(struct FormatsPoint, tens)}, {7, MTLVertexFormatUChar4, offsetof(struct FormatsPoint, bytes)},
                {8, MTLVertexFormatShort3, offsetof(struct FormatsPoint, shorts)}, {9, MTLVertexFormatUInt, offsetof(struct FormatsPoint, words)},
                {10, MTLVertexFormatFloatRG11B10, offsetof(struct FormatsPoint, small)}, {11, MTLVertexFormatFloatRGB9E5, offsetof(struct FormatsPoint, shared)},
                {12, MTLVertexFormatUCharNormalized, offsetof(struct FormatsPoint, one)}},
            flat[] = {{0, MTLVertexFormatFloat4, 0}};
        const __typeof__(plain[0]) *const all = terrain ? flat : formats ? many : plain;
        const size_t count = terrain ? 1 : formats ? sizeof(many) / sizeof(many[0]) : sizeof(plain) / sizeof(plain[0]);
        const NSUInteger at[3] = {draw->farther ? 7 : 0, draw->farther ? 8 : 2, draw->farther ? 9 : 3};
        for (size_t i = 0; i < count; i++) {
            v.attributes[all[i].location].format = all[i].format;
            v.attributes[all[i].location].offset = all[i].offset;
            v.attributes[all[i].location].bufferIndex = at[0];
        }
        if (draw->wholes) {
            v.attributes[1].format = MTLVertexFormatUChar4;
            v.attributes[2].format = MTLVertexFormatShort2;
        }
        const MTLVertexStepFunction steps[3] = {MTLVertexStepFunctionPerPatchControlPoint, draw->sameTint ? MTLVertexStepFunctionConstant : MTLVertexStepFunctionPerPatch,
                                                MTLVertexStepFunctionPerInstance};
        for (NSUInteger i = 0; i < (terrain ? 1 : 3); i++) {
            if (i != 0) {
                v.attributes[4 + i].format = MTLVertexFormatFloat4;
                v.attributes[4 + i].bufferIndex = at[i];
            }
            v.layouts[at[i]].stride = draw->farther ? MTLBufferLayoutStrideDynamic : b->strides[i];
            v.layouts[at[i]].stepFunction = steps[i];
            v.layouts[at[i]].stepRate = i == 2 ? draw->rate ?: 1 : steps[i] == MTLVertexStepFunctionConstant ? 0 : 1;
        }
        d.vertexDescriptor = memory ? nil : v;
    });
}

/// The draw as the driver is to make it (BroadcomV3D71Tessellation.h): the patterns, and a draw of instances for each run
static void drawDivided(id<MTLRenderCommandEncoder> e, const struct PatchDraw *draw, const struct PatchBuffers *b, BOOL quad, uint32_t patches, uint32_t said)
{
    const BOOL lacksScale = draw->scale < 0;
    const uint32_t listFrom = fault("list offset") ? 0 : 4;
    const size_t from = fault("factors' offset") ? 0 : b->factorOffset;
    struct BroadcomV3D71Patches all = {
        .quads = quad, .counterclockwise = draw->turned && !fault("winding"), .partition = fault("partition") ? (draw->partition + 1) % 4 : draw->partition,
        .step = fault("factors by patch") ? 1 : fault("factors by instance") ? 2 : fault("one set of factors") ? 0 : draw->step, .largest = fault("largest") ? 64 : draw->largest ?: 64,
        .scale = draw->scale == 0 || fault("scale") ? 1 : lacksScale ? (fault("scale not set") ? 1 : 0) : draw->scale,
        .factors = (const uint8_t *)b->factors.contents + from, .factorBytes = b->factors.length - from, .instanceStride = fault("stride of factors") ? 0 : b->factorStride,
        .patchIndices = draw->listed && !fault("list") ? (const uint8_t *)b->list.contents + listFrom : NULL, .patchIndexBytes = b->list.length - listFrom,
        .firstPatch = fault("first patch") ? 0 : draw->first, .patchCount = patches, .baseInstance = fault("base instance") ? 0 : draw->base,
        .instances = fault("one instance") ? 1 : draw->instances ?: 1, .mostBytes = 1 << 26,
    };
    if (draw->indirect && fault("indirect")) {
        all.firstPatch = draw->base, all.baseInstance = draw->first;
    }
    struct BroadcomV3D71Divided divided;
    const enum BroadcomV3D71Division answer = BroadcomV3D71DividePatches(&all, &divided);
    if (answer != kBroadcomV3D71Divided) {
        if (gFault == NULL) { // with a mistake put in, a draw that is refused is one way to notice it
            printf("scenes: FAILED: the patches are not divided: %d\n", (int)answer);
            gFailures++;
        }
        return;
    }
    id<MTLBuffer> points = [gDevice newBufferWithLength:divided.pointCount * kBroadcomV3D71PointBytes + 16 options:MTLResourceStorageModeShared];
    id<MTLBuffer> indices = [gDevice newBufferWithLength:divided.indexCount * kBroadcomV3D71IndexBytes + 16 options:MTLResourceStorageModeShared];
    id<MTLBuffer> records = [gDevice newBufferWithLength:(divided.recordCount + 1) * sizeof(divided.records[0]) options:MTLResourceStorageModeShared];
    if (points.length + indices.length + records.length > 1 << 20) { // the driver may have them in one buffer
        printf("scenes: FAILED: more than 1 MiB of points, indices and records: they do not come into a job file\n");
        gFailures++;
    }
    BroadcomV3D71WritePatterns(&divided, points.contents, indices.contents);
    struct BroadcomV3D71PatchRecord *record = records.contents;
    for (uint32_t i = 0; i < divided.recordCount; i++) {
        record[i] = divided.records[i];
        if (fault("primitive_id")) {
            record[i].primitive = record[i].patch;
        }
        if (fault("instance_id")) {
            record[i].instance = record[i].step;
        }
        if (fault("base_instance")) {
            record[i].step = record[i].instance;
        }
    }
    const uint32_t own = quad ? 4 : 3;
    const BOOL hears = draw->function != NULL && (strcmp(draw->function, "_any") == 0 || strcmp(draw->function, "_said") == 0);
    const struct { uint32_t points, eachPatch, said, indexBytes, pointStride, tintStride, shiftStride, tintStep, shiftRate; } how = {
        .points = hears ? (fault("points of the function") ? own : MIN(said, (uint32_t)5)) : fault("points beyond the fourth") ? MIN(b->perPatch, (uint32_t)4) : b->perPatch, .eachPatch = fault("points of the draw") ? said : b->perPatch, .said = own,
        .indexBytes = fault("indices") ? 0 : fault("indices' size") && draw->indexBytes != 0 ? 6u - draw->indexBytes : draw->indexBytes,
        .pointStride = fault("stride of points") ? 20 : b->strides[0], .tintStride = fault("stride of patches' data") ? 16 : b->strides[1],
        .shiftStride = fault("stride of instances' data") ? 16 : b->strides[2], .tintStep = !draw->sameTint || fault("step of patches' data"), .shiftRate = fault("rate") ? 1 : draw->rate ?: 1,
    };
    [e setVertexBytes:&how length:sizeof(how) atIndex:4];
    // from the first index on in a buffer of their own: a function may take 16-bit numbers from any even place, but whether a V3D looks up words from there is not
    // known, and this picture is not to ask it
    const NSUInteger before = fault("indices' offset") ? 0 : draw->indexBytes;
    id<MTLBuffer> controls = [gDevice newBufferWithBytes:(const uint8_t *)b->indices.contents + before length:b->indices.length - before options:MTLResourceStorageModeShared];
    [e setVertexBuffer:controls offset:0 atIndex:5];
    [e setVertexBuffer:points offset:0 atIndex:10];
    [e setVertexBuffer:records offset:0 atIndex:11];
    for (uint32_t i = 0; i < divided.runCount; i++) {
        const struct BroadcomV3D71PatchRun run = divided.runs[i];
        const struct BroadcomV3D71Pattern pattern = divided.patterns[fault("pattern") ? 0 : run.pattern];
        [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:3 * (NSUInteger)pattern.triangles indexType:MTLIndexTypeUInt16 indexBuffer:indices
               indexBufferOffset:kBroadcomV3D71IndexBytes * pattern.firstIndex instanceCount:run.count baseVertex:pattern.firstPoint
                    baseInstance:fault("base record") ? 0 : run.firstRecord];
    }
    BroadcomV3D71FreeDivided(&divided);
}

/// Everything that the draw needs is made as it is encoded
static void drawPatches(id<MTLRenderCommandEncoder> e, const struct PatchDraw *draw, BOOL quad, BOOL layers, BOOL viewports)
{
    const BOOL terrain = draw->function != NULL && strcmp(draw->function, "_terrain") == 0;
    uint32_t patches = draw->count ?: kPatches;
    const struct PatchBuffers b = terrain ? terrainBuffers(draw, quad, &patches) : patchBuffers(draw, quad);
    id<MTLRenderPipelineState> state = patchPipeline(draw, &b, quad);
    if (state == nil) {
        return;
    }
    [e setRenderPipelineState:state];
    [e setTriangleFillMode:draw->lines && !fault("lines") ? MTLTriangleFillModeLines : MTLTriangleFillModeFill];
    [e setCullMode:draw->culls && !fault("culling") ? MTLCullModeBack : MTLCullModeNone];
    // seen from 3 above and 3 behind, 45 degrees downwards, 60 degrees wide
    const float wide = 1.7320508f, half = 0.70710678f, close = 0.5f, far = 40, z = far / (close - far);
    const struct { float look[4][4], offset[2], hills; uint32_t layers, viewports, unused[3]; } view = {
        .look = {{wide, 0, 0, 0}, {0, wide * half, z * half, -half}, {0, -wide * half, z * half, -half}, {0, 0, z * (close - 6 * half), 6 * half}},
        .offset = {draw->offset / (kPatchSide / 2), 0}, .hills = 0.35f, .layers = layers && !fault("layer"), .viewports = viewports && !fault("viewport"),
    };
    [e setVertexBytes:&view length:sizeof(view) atIndex:1];
    const BOOL farther = draw->farther && !gDivided;
    const NSUInteger at[3] = {farther ? 7 : 0, farther ? 8 : 2, farther ? 9 : 3};
    const id<MTLBuffer> buffers[3] = {b.points, b.tints, b.shifts};
    for (NSUInteger i = 0; i < (terrain ? 1 : 3); i++) {
        if (farther) {
            [e setVertexBuffer:buffers[i] offset:kPatchBefore + draw->beside attributeStride:b.strides[i] atIndex:at[i]];
        } else {
            [e setVertexBuffer:buffers[i] offset:kPatchBefore + draw->beside atIndex:at[i]];
        }
    }
    const uint32_t said = draw->points != 0 ? draw->points : b.perPatch;
    if (gDivided) {
        drawDivided(e, draw, &b, quad, patches, said);
        return;
    }
    [e setTessellationFactorBuffer:b.factors offset:b.factorOffset instanceStride:b.factorStride];
    if (draw->scale > 0) {
        [e setTessellationFactorScale:draw->scale];
    }
    id<MTLBuffer> list = draw->listed ? b.list : nil;
    const NSUInteger instances = draw->instances ?: 1, listOffset = draw->listed ? 4 : 0;
    if (draw->indexBytes != 0 && draw->indirect) {
        [e drawIndexedPatches:said patchIndexBuffer:list patchIndexBufferOffset:listOffset controlPointIndexBuffer:b.indices controlPointIndexBufferOffset:draw->indexBytes
               indirectBuffer:b.counts indirectBufferOffset:sizeof(MTLDrawPatchIndirectArguments)];
    } else if (draw->indexBytes != 0) {
        [e drawIndexedPatches:said patchStart:draw->first patchCount:patches patchIndexBuffer:list patchIndexBufferOffset:listOffset controlPointIndexBuffer:b.indices
            controlPointIndexBufferOffset:draw->indexBytes instanceCount:instances baseInstance:draw->base];
    } else if (draw->indirect) {
        [e drawPatches:said patchIndexBuffer:list patchIndexBufferOffset:listOffset indirectBuffer:b.counts indirectBufferOffset:sizeof(MTLDrawPatchIndirectArguments)];
    } else {
        [e drawPatches:said patchStart:draw->first patchCount:patches patchIndexBuffer:list patchIndexBufferOffset:listOffset instanceCount:instances baseInstance:draw->base];
    }
}

/// A pass with colour and depth into `layers` pictures, both stored and compared
static void patchPass(const char *name, NSUInteger layers, void (^draw)(id<MTLRenderCommandEncoder>))
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.textureType = layers > 1 ? MTLTextureType2DArray : MTLTextureType2D;
    d.width = d.height = kPatchSide;
    d.arrayLength = layers;
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    d.pixelFormat = MTLPixelFormatBGRA8Unorm;
    id<MTLTexture> colour = [gDevice newTextureWithDescriptor:d];
    d.pixelFormat = MTLPixelFormatDepth32Float;
    id<MTLTexture> depth = [gDevice newTextureWithDescriptor:d];
    if (colour == nil || depth == nil) {
        printf("scenes: FAILED: no textures for %s\n", name);
        gFailures++;
        return;
    }
    MTLRenderPassDescriptor *pass = colourPass(@[colour], MTLClearColorMake(0.1, 0.1, 0.2, 1));
    pass.depthAttachment.texture = depth;
    pass.depthAttachment.loadAction = MTLLoadActionClear;
    pass.depthAttachment.storeAction = MTLStoreActionStore;
    pass.depthAttachment.clearDepth = 1;
    pass.renderTargetArrayLength = layers > 1 ? layers : 0;
    MTLDepthStencilDescriptor *z = [MTLDepthStencilDescriptor new];
    z.depthCompareFunction = MTLCompareFunctionLess;
    z.depthWriteEnabled = YES;
    id<MTLDepthStencilState> nearer = [gDevice newDepthStencilStateWithDescriptor:z];
    NSMutableDictionary<NSString *, id<MTLResource>> *pictures = [NSMutableDictionary dictionary];
    for (NSUInteger k = 0; k < layers; k++) {
        pictures[layers > 1 ? [NSString stringWithFormat:@"colour0@%lu", (unsigned long)k] : @"colour0"] = colour;
        pictures[layers > 1 ? [NSString stringWithFormat:@"depth@%lu", (unsigned long)k] : @"depth"] = depth;
    }
    gSide = kPatchSide;
    scene(name, pass, pictures, ^(id<MTLRenderCommandEncoder> e) {
        [e setDepthStencilState:nearer];
        draw(e);
    });
    gSide = kSize;
}

/// Draws of patches, each once of quads and once of triangles. The factors, lists and counts are the CPU's: a job for tools/gpu-linux.py is written without a GPU, and no
/// kernel has run by then. With DIVIDED=1 the stand-in draws them, on any of the GPUs: tools/patchscenes.sh compares it with this Mac's own tessellation, and
/// `DIVIDED=1 tools/linux-gpu.sh scenes tessellation` asks a V3D whether it draws such patterns as this Mac does, whatever the driver makes of the calls.
static void tessellationScenes(void)
{
    enum { kPow2, kWhole, kOdd, kEven }; // MTLTessellationPartitionMode
    enum { kConstant, kByPatch, kByInstance, kByBoth };
    static const struct { const char *name; struct PatchDraw draw; } ones[] = {
        {"pow2", {.partition = kPow2, .step = kByPatch, .everything = YES}},
        {"whole", {.partition = kWhole, .step = kByPatch, .everything = YES, .largest = 63}},
        {"odd", {.partition = kOdd, .step = kByPatch, .everything = YES}},
        {"even", {.partition = kEven, .step = kByPatch, .everything = YES}},
        {"limit", {.partition = kWhole, .step = kByPatch, .largest = 3}},
        {"limitodd", {.partition = kOdd, .step = kByPatch, .largest = 4}},
        {"constant", {.partition = kEven, .step = kConstant, .instances = 2, .base = 1}},
        {"byinstance", {.partition = kOdd, .step = kByInstance, .instances = 3, .base = 2}},
        {"byboth", {.partition = kWhole, .step = kByBoth, .instances = 3, .base = 2, .first = 1, .count = 14}},
        {"instances", {.partition = kPow2, .step = kByPatch, .instances = 3, .base = 1}},
        {"rate", {.partition = kEven, .step = kByPatch, .instances = 4, .base = 1, .rate = 2}},
        {"scale", {.partition = kEven, .step = kByPatch, .scale = 2.75f}},
        {"part", {.partition = kOdd, .step = kByPatch, .first = 3, .count = 9}},
        {"list", {.partition = kWhole, .step = kByPatch, .listed = YES, .first = 2, .count = 9}},
        {"index16", {.partition = kEven, .step = kByPatch, .indexBytes = 2}},
        {"index32", {.partition = kEven, .step = kByPatch, .indexBytes = 4, .first = 1, .count = 11}},
        {"listindex", {.partition = kOdd, .step = kByBoth, .indexBytes = 2, .listed = YES, .first = 1, .count = 13, .instances = 2, .base = 1}},
        {"indirect", {.partition = kEven, .step = kByPatch, .indirect = YES, .first = 3, .count = 10, .instances = 2, .base = 1}},
        {"indirectboth", {.partition = kWhole, .step = kByBoth, .indirect = YES, .indexBytes = 4, .listed = YES, .first = 1, .count = 12, .instances = 2, .base = 2}},
        {"lines", {.partition = kWhole, .step = kConstant, .lines = YES, .simple = YES, .offset = 0.25f}},
        {"culled", {.partition = kWhole, .step = kByPatch, .culls = YES}},
        {"turned", {.partition = kWhole, .step = kByPatch, .culls = YES, .turned = YES}},
        {"sametint", {.partition = kOdd, .step = kByPatch, .sameTint = YES}},
        {"strides", {.partition = kEven, .step = kByPatch, .farther = YES, .instances = 2, .base = 1}},
        {"numbers", {.function = "_numbers", .numbered = YES, .partition = kWhole, .step = kByPatch, .listed = YES, .first = 1, .count = 12, .instances = 2, .base = 3}},
        {"morepoints", {.function = "_numbers", .numbered = YES, .partition = kOdd, .step = kByPatch, .points = 5}},
        {"saidpoints", {.function = "_said", .partition = kOdd, .step = kByPatch, .points = 5}},
        {"anypoints", {.function = "_any", .partition = kOdd, .step = kByPatch, .points = 5}},
        {"memory", {.function = "_memory", .partition = kEven, .step = kByPatch, .instances = 2, .base = 1}},
        {"curved", {.function = "_curved", .partition = kEven, .step = kByPatch, .scale = 3}},
        {"formats", {.function = "_formats", .partition = kPow2, .step = kByPatch}},
        {"terrain16", {.function = "_terrain", .partition = kPow2, .step = kByPatch, .largest = 16}},
        {"terrain32", {.function = "_terrain", .partition = kPow2, .step = kByPatch, .largest = 32}},
    };
    gDivided = getenv("DIVIDED") != NULL && atoi(getenv("DIVIDED")) != 0;
    gFault = getenv("PATCHFAULT");
    for (int quad = 0; quad < 2; quad++) {
        const char *const kind = quad ? "quad" : "tri";
        char name[32];
        for (size_t i = 0; i < sizeof(ones) / sizeof(ones[0]); i++) {
            const struct PatchDraw *draw = &ones[i].draw;
            snprintf(name, sizeof(name), "%s%s", kind, ones[i].name);
            patchPass(name, 1, ^(id<MTLRenderCommandEncoder> e) {
                drawPatches(e, draw, quad, NO, NO);
            });
        }
        // a pipeline that takes a scale: before one is set nothing is drawn; then with it; and it holds for the next pipeline too, and not for one that takes none
        static const struct PatchDraw scales[4] = {
            {.partition = kWhole, .step = kByPatch, .scale = -1, .count = 4}, {.partition = kWhole, .step = kByPatch, .scale = 1.5f, .first = 4, .count = 4},
            {.partition = kEven, .step = kByPatch, .first = 8, .count = 4}, {.partition = kOdd, .step = kByPatch, .first = 12, .count = 4},
        };
        snprintf(name, sizeof(name), "%sscales", kind);
        patchPass(name, 1, ^(id<MTLRenderCommandEncoder> e) {
            for (int k = 0; k < 4; k++) {
                drawPatches(e, &scales[k], quad, NO, NO);
            }
        });
        // draws with an ordinary one between them, all over each other, and something to be seen of each: the depths decide, from the nearest the second's other
        // instance, the first, the third, the second's one instance and the ordinary one
        static const struct PatchDraw three[3] = {
            {.partition = kEven, .step = kByPatch, .base = 3}, {.partition = kOdd, .step = kByInstance, .base = 5, .instances = 2, .listed = YES, .count = 13},
            {.function = "_numbers", .numbered = YES, .partition = kPow2, .step = kByPatch, .indexBytes = 2},
        };
        id<MTLBuffer> corners = vertices(kStageQuad, 6);
        const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm;
        id<MTLRenderPipelineState> plain = pipeline(@"scene_colour", &bgra, 1, MTLPixelFormatDepth32Float, MTLPixelFormatInvalid, 1, nil);
        void (^between)(id<MTLRenderCommandEncoder>) = ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:plain];
            [e setTriangleFillMode:MTLTriangleFillModeFill];
            [e setCullMode:MTLCullModeNone];
            [e setVertexBuffer:corners offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        };
        snprintf(name, sizeof(name), "%sbetween", kind);
        patchPass(name, 1, ^(id<MTLRenderCommandEncoder> e) {
            drawPatches(e, &three[0], quad, NO, NO);
            between(e);
            for (int k = 1; k < (fault("the last draw") ? 2 : 3); k++) {
                drawPatches(e, &three[k], quad, NO, NO);
            }
        });
        // every second instance into the second picture, or into the second viewport
        static const struct PatchDraw both = {.function = "_layers", .partition = kEven, .step = kByBoth, .instances = 3, .base = 1};
        snprintf(name, sizeof(name), "%slayers", kind);
        patchPass(name, 2, ^(id<MTLRenderCommandEncoder> e) {
            drawPatches(e, &both, quad, YES, NO);
        });
        snprintf(name, sizeof(name), "%sviewports", kind);
        patchPass(name, 1, ^(id<MTLRenderCommandEncoder> e) {
            const MTLViewport two[2] = {{0, 0, kPatchSide, kPatchSide / 2, 0, 1}, {0, kPatchSide / 2, kPatchSide, kPatchSide / 2, 0, 1}};
            [e setViewports:two count:2];
            drawPatches(e, &both, quad, NO, YES);
        });
        // encoded in two parts, the first with patches alone, the second with an ordinary draw before them
        snprintf(name, sizeof(name), "%sparts", kind);
        gParts = 2;
        patchPass(name, 1, ^(id<MTLRenderCommandEncoder> e) {
            if (gPart == 1) {
                between(e);
            }
            if (gPart == 0 || !fault("the second part")) {
                drawPatches(e, &three[gPart], quad, NO, NO);
            }
        });
        gParts = 0;
    }
}

/// What tessellationScenes() leaves out: numbers together with layers, viewports, views and planes, function constants, buffers that start or step between words, whole
/// numbers in floats, factors that are nearly 1. The stand-in has none of them; tools/drawjobs.sh compares the driver's own with this Mac's
static void morePatchScenes(void)
{
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm;
    gDivided = NO;
    static const struct { const char *name, *function, *fragment; int layers; BOOL ports, views; } ones[] = {
        {"placesnumbers", "places", "placed_numbers", 2, YES, NO}, {"placesonly", "places", "placed_only", 2, YES, NO}, {"placesplaces", "places", "placed_places", 2, YES, NO},
        {"placescolour", "places", "placed_colour", 2, YES, NO}, {"clipsnumbers", "clips", "placed_numbers", 2, YES, NO}, {"clipsonly", "clips", "placed_only", 2, NO, NO}, {"clipsone", "clips", "placed_numbers", 1, NO, NO},
        {"viewsnumbers", "views", "placed_numbers", 2, YES, YES}, {"viewsonly", "views", "placed_only", 2, NO, YES}, {"viewscolour", "views", "placed_colour", 2, YES, YES},
        {"spill", "spill", "patch_colour", 1, NO, NO},
        {"constants0", "constants", "patch_numbers", 1, NO, NO}, {"constants1", "constants", "patch_colour", 1, NO, NO}, {"constants2", "constants", "patch_colour", 1, NO, NO}, {"constants3", "constants", "patch_colour", 1, NO, NO},
    };
    for (int quad = 0; quad < 2; quad++) {
        for (size_t i = 0; i < sizeof(ones) / sizeof(ones[0]); i++) {
            char name[64];
            snprintf(name, sizeof(name), "%s%s", quad ? "quad" : "tri", ones[i].name);
            const BOOL constants = strcmp(ones[i].function, "constants") == 0;
            const uint32_t which = constants ? (uint32_t)(ones[i].name[9] - '0') : 0;
            const struct PatchDraw draw = {.partition = 3, .step = 1, .instances = 3, .base = 1, .listed = i & 1, .indexBytes = i % 3 * 2, .first = 1, .count = 14};
            patchPass(name, (NSUInteger)ones[i].layers, ^(id<MTLRenderCommandEncoder> e) {
                const struct PatchBuffers b = patchBuffers(&draw, quad);
                id<MTLRenderPipelineState> state = pipeline(@(ones[i].fragment), &bgra, 1, MTLPixelFormatDepth32Float, MTLPixelFormatInvalid, 1, ^(MTLRenderPipelineDescriptor *d) {
                    NSString *f = [NSString stringWithFormat:@"patch_%s_%s", quad ? "quad" : "tri", ones[i].function];
                    d.inputPrimitiveTopology = constants || strcmp(ones[i].function, "spill") == 0 ? MTLPrimitiveTopologyClassUnspecified : MTLPrimitiveTopologyClassTriangle;
                    if (constants) {
                        MTLFunctionConstantValues *v = [MTLFunctionConstantValues new];
                        const bool tint = which & 1, lean = which & 2;
                        const uint32_t shift = which;
                        [v setConstantValue:&tint type:MTLDataTypeBool atIndex:50];
                        [v setConstantValue:&lean type:MTLDataTypeBool atIndex:51];
                        [v setConstantValue:&shift type:MTLDataTypeUInt atIndex:52];
                        d.vertexFunction = [gLibrary newFunctionWithName:f constantValues:v error:NULL];
                    } else {
                        d.vertexFunction = [gLibrary newFunctionWithName:f];
                    }
                    d.maxVertexAmplificationCount = ones[i].views ? 2 : 1;
                    d.tessellationPartitionMode = draw.partition;
                    d.tessellationFactorStepFunction = draw.step;
                    d.maxTessellationFactor = 64;
                    d.tessellationControlPointIndexType = draw.indexBytes / 2;
                    MTLVertexDescriptor *v = [MTLVertexDescriptor vertexDescriptor];
                    v.attributes[0].format = MTLVertexFormatFloat3;
                    v.attributes[1].format = MTLVertexFormatUChar4Normalized;
                    v.attributes[1].offset = 12;
                    v.attributes[2].format = MTLVertexFormatShort2Normalized;
                    v.attributes[2].offset = 16;
                    v.attributes[9].format = MTLVertexFormatUShort2Normalized;
                    v.attributes[9].offset = 16;
                    v.attributes[5].format = v.attributes[6].format = MTLVertexFormatFloat4;
                    v.attributes[5].bufferIndex = 2;
                    v.attributes[6].bufferIndex = 3;
                    v.layouts[0].stride = b.strides[0];
                    v.layouts[0].stepFunction = MTLVertexStepFunctionPerPatchControlPoint;
                    v.layouts[2].stride = v.layouts[3].stride = 16;
                    v.layouts[2].stepFunction = MTLVertexStepFunctionPerPatch;
                    v.layouts[3].stepFunction = MTLVertexStepFunctionPerInstance;
                    d.vertexDescriptor = v;
                });
                if (state == nil) {
                    return;
                }
                const struct { float look[4][4], offset[2], hills; uint32_t layers, viewports, unused[3]; } view = {.hills = 0};
                const MTLViewport two[2] = {{0, 0, kPatchSide, kPatchSide / 2, 0, 1}, {0, kPatchSide / 2, kPatchSide, kPatchSide / 2, 0, 1}};
                if (ones[i].ports) {
                    [e setViewports:two count:2];
                }
                [e setRenderPipelineState:state];
                if (ones[i].views) {
                    const MTLVertexAmplificationViewMapping mapping[2] = {{ones[i].ports ? 1 : 0, 0}, {0, 1}};
                    [e setVertexAmplificationCount:2 viewMappings:mapping];
                }
                [e setVertexBytes:&view length:sizeof(view) atIndex:1];
                [e setVertexBuffer:b.points offset:kPatchBefore atIndex:0];
                [e setVertexBuffer:b.tints offset:kPatchBefore atIndex:2];
                [e setVertexBuffer:b.shifts offset:kPatchBefore atIndex:3];
                [e setTessellationFactorBuffer:b.factors offset:b.factorOffset instanceStride:b.factorStride];
                id<MTLBuffer> list = draw.listed ? b.list : nil;
                const NSUInteger from = draw.listed ? 4 : 0;
                if (draw.indexBytes != 0) {
                    [e drawIndexedPatches:b.perPatch patchStart:draw.first patchCount:draw.count patchIndexBuffer:list patchIndexBufferOffset:from controlPointIndexBuffer:b.indices
                        controlPointIndexBufferOffset:draw.indexBytes instanceCount:draw.instances baseInstance:draw.base];
                } else {
                    [e drawPatches:b.perPatch patchStart:draw.first patchCount:draw.count patchIndexBuffer:list patchIndexBufferOffset:from instanceCount:draw.instances baseInstance:draw.base];
                }
            });
        }
        enum { kWhole = 1, kOdd, kEven, kByPatch = 1 };
        static const struct { const char *name; struct PatchDraw draw; } others[] = {
            // (Metal takes such a buffer at its word where the stride comes with it; if the pipeline has the stride, this Mac rounds the places of words down)
            {"beside1", {.partition = kEven, .step = kByPatch, .beside = 1, .farther = YES, .listed = YES}},
            {"beside2", {.partition = kOdd, .step = kByPatch, .beside = 2, .farther = YES, .indexBytes = 2}},
            {"beside3", {.partition = kEven, .step = kByPatch, .beside = 3, .farther = YES, .instances = 2, .base = 1}},
            {"oddstrides", {.partition = kEven, .step = kByPatch, .farther = YES, .odd = YES, .instances = 2, .base = 1}},
            {"besideodd", {.partition = kEven, .step = kByPatch, .beside = 2, .farther = YES, .odd = YES, .instances = 2, .base = 1}},
            {"wholes", {.function = "_wholes", .partition = kWhole, .step = kByPatch, .wholes = YES}},
            {"nearly", {.partition = kOdd, .step = kByPatch, .nearly = YES, .scale = 0.939453125f}},
        };
        for (size_t i = 0; i < sizeof(others) / sizeof(others[0]); i++) {
            char name[32];
            snprintf(name, sizeof(name), "%s%s", quad ? "quad" : "tri", others[i].name);
            const struct PatchDraw *draw = &others[i].draw;
            patchPass(name, 1, ^(id<MTLRenderCommandEncoder> e) {
                drawPatches(e, draw, quad, NO, NO);
            });
        }
        // one that starts beside the words between two that do not: each has programs of its own
        static const struct PatchDraw three[3] = {{.partition = kEven, .step = kByPatch, .farther = YES, .count = 5}, {.partition = kEven, .step = kByPatch, .farther = YES, .beside = 1, .first = 5, .count = 6},
                                                  {.partition = kEven, .step = kByPatch, .farther = YES, .first = 11, .count = 5}};
        patchPass(quad ? "quadturns" : "triturns", 1, ^(id<MTLRenderCommandEncoder> e) {
            const struct PatchBuffers plain = patchBuffers(&three[0], quad), moved = patchBuffers(&three[1], quad);
            const struct { float look[4][4], offset[2], hills; uint32_t layers, viewports, unused[3]; } view = {.hills = 0};
            [e setRenderPipelineState:patchPipeline(&three[0], &plain, quad)]; // once for all three
            [e setVertexBytes:&view length:sizeof(view) atIndex:1];
            for (int k = 0; k < 3; k++) {
                const struct PatchBuffers *b = k == 1 ? &moved : &plain;
                const NSUInteger from = kPatchBefore + three[k].beside;
                [e setVertexBuffer:b->points offset:from attributeStride:b->strides[0] atIndex:7];
                [e setVertexBuffer:b->tints offset:from attributeStride:b->strides[1] atIndex:8];
                [e setVertexBuffer:b->shifts offset:from attributeStride:b->strides[2] atIndex:9];
                [e setTessellationFactorBuffer:b->factors offset:b->factorOffset instanceStride:0];
                [e drawPatches:b->perPatch patchStart:three[k].first patchCount:three[k].count patchIndexBuffer:nil patchIndexBufferOffset:0 instanceCount:1 baseInstance:0];
            }
        });
    }
    // without patches: attributes of whole numbers that the GPU makes floats of, beside one that stays as it is
    patchPass("wholevertices", 1, ^(id<MTLRenderCommandEncoder> e) {
        struct Vertex { uint8_t at[2]; int8_t signed3[3]; uint8_t bytes[4], pad; int16_t shorts[2]; uint16_t one, whole[2]; } corners[48];
        for (uint32_t i = 0; i < 48; i++) {
            const uint32_t some = scattered(i + 5), cell = i / 3, corner = i % 3;
            const int16_t least = (int16_t)(some >> 7 & 0x1ff);
            corners[i] = (struct Vertex){.at = {(uint8_t)(32 * (cell % 4) + 2 + 27 * (corner == 1)), (uint8_t)(32 * (cell / 4) + 3 + 26 * (corner == 2))},
                .signed3 = {(int8_t)-(some & 63), (int8_t)(some >> 6 & 63), (int8_t)-(some >> 12 & 63)}, .bytes = {(uint8_t)(60 + (some >> 5 & 127)), (uint8_t)(70 + (some >> 13 & 63)),
                (uint8_t)(80 + (some >> 19 & 63)), 200}, .shorts = {least, (int16_t)-least}, .one = (uint16_t)(some >> 18), .whole = {600, 88}};
        }
        id<MTLRenderPipelineState> state = pipeline(@"placed_colour", &(MTLPixelFormat){MTLPixelFormatBGRA8Unorm}, 1, MTLPixelFormatDepth32Float, MTLPixelFormatInvalid, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:@"wholes_vertex"];
            MTLVertexDescriptor *v = [MTLVertexDescriptor vertexDescriptor];
            const struct { uint8_t format, offset; } all[6] = {{MTLVertexFormatUChar2, offsetof(struct Vertex, at)}, {MTLVertexFormatUChar4, offsetof(struct Vertex, bytes)},
                {MTLVertexFormatChar3, offsetof(struct Vertex, signed3)}, {MTLVertexFormatShort2, offsetof(struct Vertex, shorts)}, {MTLVertexFormatUShort, offsetof(struct Vertex, one)},
                {MTLVertexFormatUShort2, offsetof(struct Vertex, whole)}};
            for (int i = 0; i < 6; i++) {
                v.attributes[i].format = all[i].format;
                v.attributes[i].offset = all[i].offset;
            }
            v.layouts[0].stride = sizeof(struct Vertex);
            d.vertexDescriptor = v;
        });
        if (state != nil) {
            [e setRenderPipelineState:state];
            [e setVertexBytes:corners length:sizeof(corners) atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:48];
        }
    });
}

/// The buffers of the group "attributes", and how its 31 attributes lie in them. Two for vertices that the GPU fetches from and one that it does not, one that steps
/// by two instances and one that does not step.
enum { kMany = 31, kManyBuffers = 5, kManyBefore = 64, kManyVertices = 3 * kMany };
static const struct { uint8_t format, size, buffer, offset; } kManyPlaces[kMany] = {
    {MTLVertexFormatFloat2, 8, 0, 0}, {MTLVertexFormatFloat3, 12, 0, 8}, {MTLVertexFormatFloat4, 16, 0, 20}, {MTLVertexFormatUChar4Normalized, 4, 0, 36},
    {MTLVertexFormatChar4Normalized, 4, 0, 40}, {MTLVertexFormatHalf4, 8, 0, 44}, {MTLVertexFormatHalf2, 4, 0, 52}, {MTLVertexFormatFloat, 4, 0, 56},
    {MTLVertexFormatUChar4, 4, 0, 60}, {MTLVertexFormatShort2Normalized, 4, 0, 64},
    {MTLVertexFormatUShort4Normalized, 8, 1, 0}, {MTLVertexFormatUInt1010102Normalized, 4, 1, 8}, {MTLVertexFormatUChar4Normalized_BGRA, 4, 1, 12},
    {MTLVertexFormatFloatRG11B10, 4, 1, 16}, {MTLVertexFormatFloatRGB9E5, 4, 1, 20}, {MTLVertexFormatUInt2, 8, 1, 24}, {MTLVertexFormatFloat4, 16, 1, 32},
    {MTLVertexFormatUChar4Normalized, 4, 1, 48}, {MTLVertexFormatUChar4Normalized_BGRA, 4, 1, 52}, {MTLVertexFormatFloatRG11B10, 4, 1, 56},
    {MTLVertexFormatFloat4, 16, 2, 0}, {MTLVertexFormatUChar4Normalized, 4, 2, 16}, {MTLVertexFormatShort2, 4, 2, 20}, {MTLVertexFormatHalf4, 8, 2, 24},
    {MTLVertexFormatFloat4, 16, 3, 0}, {MTLVertexFormatUChar4Normalized, 4, 3, 16},
    {MTLVertexFormatUInt1010102Normalized, 4, 4, 0}, {MTLVertexFormatFloatRGB9E5, 4, 4, 4}, {MTLVertexFormatChar3, 3, 4, 8}, {MTLVertexFormatHalf3, 6, 4, 12}, {MTLVertexFormatUShort, 2, 4, 18},
};
static const uint8_t kManyStrides[kManyBuffers] = {68, 60, 32, 20, 20};

/// Something for a number of a format, a colour that can be seen
static void manyNumber(uint8_t *to, MTLVertexFormat format, NSUInteger size, uint32_t seed)
{
    for (NSUInteger k = 0; k < size; k += 4) {
        const uint32_t some = scattered(seed + (uint32_t)k);
        const float f = (some & 0xffff) / 65535.0f;
        const __fp16 h[2] = {f, (some >> 16) / 65535.0f};
        uint32_t word = some;
        switch (format) {
        case MTLVertexFormatFloat: case MTLVertexFormatFloat2: case MTLVertexFormatFloat3: case MTLVertexFormatFloat4: memcpy(&word, &f, 4); break;
        case MTLVertexFormatHalf2: case MTLVertexFormatHalf3: case MTLVertexFormatHalf4: memcpy(&word, h, 4); break;
        case MTLVertexFormatFloatRG11B10: word = (some & 0x003f) | 14 << 6 | (some >> 3 & 0x3f << 11) | 14 << 17 | (some & 0x1f << 22) | 14u << 27; break; // each from 0.5 to 1
        case MTLVertexFormatFloatRGB9E5: word = (some & 0x7ffffff) | 15u << 27; break; // and from 0 to 1
        case MTLVertexFormatUInt2: word = some & 0xff; break;
        case MTLVertexFormatShort2: word = some & 0x00ff00ff; break;
        case MTLVertexFormatUShort: word = some & 0xff; break;
        default: break;
        }
        memcpy(to + k, &word, MIN(size - k, (NSUInteger)4));
    }
}

struct ManyDraw {
    BOOL some;              // attributes_some, which uses 16
    BOOL alone;             // and the descriptor has no others
    BOOL later;             // the strides come with the buffers
    uint8_t beside;         // so many bytes from a multiple of 4 the buffers start
    uint8_t indexBytes;
    NSInteger base;         // the base vertex
    NSUInteger first, count, instances, baseInstance;
    BOOL ends;              // the last buffer ends before the last vertices: a program finds zeros there. (For this Mac's GPU, which may find anything, it has zeros.)
    BOOL indirect;
    BOOL corners;           // the fragment function asks where in the triangle it is
};

/// A draw whose triangles show one of 31 attributes each
static void drawMany(id<MTLRenderCommandEncoder> e, const struct ManyDraw *draw)
{
    static const NSUInteger elements[kManyBuffers] = {kManyVertices, kManyVertices, 8, 1, kManyVertices};
    static const uint32_t kSome = 1u << 0 | 1u << 3 | 1u << 12 | 1u << 15 | 0x3fu << 16 | 1u << 22 | 1u << 24 | 15u << 27; // of attributes_some
    id<MTLBuffer> buffers[kManyBuffers];
    const NSUInteger ends = 3 * 24;
    for (int b = 0; b < kManyBuffers; b++) {
        const BOOL cut = draw->ends && b == 4;
        const NSUInteger from = kManyBefore + (b != 3 ? draw->beside : 0);
        const NSUInteger whole = from + elements[b] * kManyStrides[b], length = cut && !gSystem ? from + ends * kManyStrides[b] : whole;
        NSMutableData *all = [NSMutableData dataWithLength:whole];
        uint8_t *bytes = all.mutableBytes;
        for (NSUInteger v = 0; v < (cut ? ends : elements[b]); v++) {
            uint8_t *element = bytes + from + v * kManyStrides[b];
            for (uint32_t k = 0; k < kMany; k++) {
                if (kManyPlaces[k].buffer == b) {
                    manyNumber(element + kManyPlaces[k].offset, kManyPlaces[k].format, kManyPlaces[k].size, (uint32_t)(1000 * k + 7 * v));
                }
            }
            if (b == 0) { // where: a cell for each attribute, 8 in a row
                const uint32_t cell = (uint32_t)v / 3, corner = v % 3;
                const float at[2] = {16.0f * (cell % 8) + 1 + 12 * (corner == 1), 10.0f * (cell / 8) + 1 + 8 * (corner == 2)};
                memcpy(element, at, sizeof(at));
            } else if (b == 1) { // and which
                const uint32_t which = (uint32_t)v / 3;
                memcpy(element + kManyPlaces[15].offset, &which, sizeof(which));
            }
        }
        buffers[b] = [gDevice newBufferWithBytes:bytes length:length options:MTLResourceStorageModeShared];
    }
    const uint32_t described = draw->alone ? kSome : 0x7fffffff;
    id<MTLRenderPipelineState> state = pipeline(draw->corners ? @"corner_both" : @"scene_colour", &(MTLPixelFormat){MTLPixelFormatBGRA8Unorm}, 1, MTLPixelFormatDepth32Float, MTLPixelFormatInvalid, 1, ^(MTLRenderPipelineDescriptor *d) {
        d.vertexFunction = [gLibrary newFunctionWithName:draw->some ? @"attributes_some" : @"attributes_all"];
        MTLVertexDescriptor *v = [MTLVertexDescriptor vertexDescriptor];
        for (uint32_t k = 0; k < kMany; k++) {
            if ((described >> k & 1) != 0) {
                v.attributes[k].format = kManyPlaces[k].format;
                v.attributes[k].bufferIndex = 3 + kManyPlaces[k].buffer;
                v.attributes[k].offset = kManyPlaces[k].offset;
            }
        }
        for (int b = 0; b < kManyBuffers; b++) {
            v.layouts[3 + b].stride = draw->later && b != 3 ? MTLBufferLayoutStrideDynamic : kManyStrides[b];
        }
        v.layouts[5].stepFunction = MTLVertexStepFunctionPerInstance;
        v.layouts[5].stepRate = 2;
        v.layouts[6].stepFunction = MTLVertexStepFunctionConstant;
        v.layouts[6].stepRate = 0;
        d.vertexDescriptor = v;
    });
    if (state == nil) {
        return;
    }
    [e setRenderPipelineState:state];
    for (int b = 0; b < kManyBuffers; b++) {
        if (draw->later && b != 3) {
            [e setVertexBuffer:buffers[b] offset:kManyBefore + draw->beside attributeStride:kManyStrides[b] atIndex:(NSUInteger)(3 + b)];
        } else {
            [e setVertexBuffer:buffers[b] offset:kManyBefore + (b != 3 ? draw->beside : 0) atIndex:(NSUInteger)(3 + b)];
        }
    }
    const NSUInteger count = draw->count ?: kManyVertices - draw->first, instances = draw->instances ?: 1;
    if (draw->indexBytes == 0 && draw->indirect) {
        const MTLDrawPrimitivesIndirectArguments counts = {(uint32_t)count, (uint32_t)instances, (uint32_t)draw->first, (uint32_t)draw->baseInstance};
        [e drawPrimitives:MTLPrimitiveTypeTriangle indirectBuffer:[gDevice newBufferWithBytes:&counts length:sizeof(counts) options:MTLResourceStorageModeShared] indirectBufferOffset:0];
    } else if (draw->indexBytes == 0) {
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:draw->first vertexCount:count instanceCount:instances baseInstance:draw->baseInstance];
    } else {
        uint8_t indices[4 * kManyVertices];
        for (uint32_t k = 0; k < count; k++) { // the triangles from the last to the first
            const uint32_t index = (uint32_t)((NSInteger)(kManyVertices - 3 - k / 3 * 3 + k % 3) - draw->base);
            memcpy(indices + k * draw->indexBytes, &index, draw->indexBytes);
        }
        [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:count indexType:draw->indexBytes == 2 ? MTLIndexTypeUInt16 : MTLIndexTypeUInt32
                     indexBuffer:[gDevice newBufferWithBytes:indices length:count * draw->indexBytes options:MTLResourceStorageModeShared] indexBufferOffset:0 instanceCount:instances
                      baseVertex:draw->base baseInstance:draw->baseInstance];
    }
}

/// Vertex functions that name their attributes by numbers from 16 on, and one that uses all 31. tools/drawjobs.sh compares the driver's pictures with this Mac's
static void attributeScenes(void)
{
    static const struct { const char *name; struct ManyDraw draw; } ones[] = {
        {"somealone", {.some = YES, .alone = YES, .instances = 3}}, {"some", {.some = YES, .instances = 3, .baseInstance = 1}},
        {"somelater", {.some = YES, .later = YES, .instances = 2, .indexBytes = 2, .base = 6, .count = 87}}, {"somebeside", {.some = YES, .later = YES, .beside = 1, .instances = 3}},
        {"all", {.instances = 3}}, {"allbase", {.instances = 3, .baseInstance = 3, .first = 6, .count = 81}}, {"allindexed", {.indexBytes = 2, .instances = 2}},
        {"allindexedbase", {.indexBytes = 4, .base = -7, .instances = 3, .baseInstance = 1}}, {"alllater", {.later = YES, .instances = 3}},
        {"allbeside1", {.later = YES, .beside = 1, .instances = 3, .baseInstance = 1}}, {"allbeside2", {.later = YES, .beside = 2, .indexBytes = 2, .base = 3, .count = 90, .instances = 2}},
        {"allbeside3", {.later = YES, .beside = 3, .instances = 1}}, {"allends", {.ends = YES, .instances = 2}}, {"alllaterends", {.ends = YES, .later = YES, .instances = 2}},
    };
    for (size_t i = 0; i < sizeof(ones) / sizeof(ones[0]); i++) {
        char name[32];
        snprintf(name, sizeof(name), "attributes%s", ones[i].name);
        const struct ManyDraw *draw = &ones[i].draw;
        patchPass(name, 1, ^(id<MTLRenderCommandEncoder> e) {
            drawMany(e, draw);
        });
    }
    // a draw whose buffers start beside the words between two whose do not, with one pipeline each: the pass goes on with the one that was set
    static const struct ManyDraw three[3] = {{.later = YES, .count = 30}, {.later = YES, .beside = 1, .first = 30, .count = 30}, {.later = YES, .first = 60}};
    patchPass("attributesturns", 1, ^(id<MTLRenderCommandEncoder> e) {
        for (int k = 0; k < 3; k++) {
            drawMany(e, &three[k]);
        }
    });
}

enum { kCornerVertices = 48, kCornerInstances = 4 };
struct CornerDraw {
    const char *fragment;   // NULL: corner_both
    MTLPrimitiveType type;
    uint8_t indexBytes;     // 0: without indices
    uint8_t skipped;        // so many indices are before the first
    BOOL restarts, indirect;
    BOOL changes;           // the indices, and the counts of an indirect draw, get into their buffers after the draw was encoded
    BOOL later;             // the strides come with the buffers, which then start `beside` a multiple of 4
    uint8_t beside;
    MTLCullMode cull;
    NSInteger base;
    NSUInteger first, count, instances, baseInstance;
    BOOL chosen;            // a buffer says how the vertex function goes, and the driver looks into it: what it says changes after the draw was encoded
    BOOL ports;             // the triangles go to two viewports one over the other, each to one of them
};

/// The indices of a draw: triangles or lines, each of which shares vertices with the one before it, or three strips, of which one is of a single vertex
static NSUInteger cornerIndices(const struct CornerDraw *draw, uint8_t *to)
{
    NSUInteger count = 0;
    const NSUInteger each = draw->type == MTLPrimitiveTypeTriangle ? 3 : 2;
    const BOOL strip = draw->type == MTLPrimitiveTypeTriangleStrip || draw->type == MTLPrimitiveTypeLineStrip;
    for (NSInteger k = 0; k < (draw->type == MTLPrimitiveTypePoint || strip ? 1 : 15 - (NSInteger)each); k++) {
        for (NSInteger band = 0; band < 3; band++) {
            const NSInteger most = !strip ? (NSInteger)each : band == 0 ? 15 : band == 1 ? 12 : 13;
            for (NSInteger i = 0; i < most; i++) {
                // (every second triangle the other way round, for all of them to face the same way)
                const NSInteger corner = !strip && each == 3 && k % 2 != 0 && i != 0 ? 3 - i : i;
                uint32_t index = (uint32_t)(16 * band + k + corner - draw->base);
                memcpy(to + draw->indexBytes * count++, &index, draw->indexBytes);
            }
            if (strip && !draw->restarts) {
                return count;
            }
            for (int again = 0; again <= band && strip; again++) { // once, twice, thrice: the last at the end
                memset(to + draw->indexBytes * count++, 0xff, draw->indexBytes);
            }
            if (strip && band == 1) { // a strip that is none
                uint32_t index = (uint32_t)(3 - draw->base);
                memcpy(to + draw->indexBytes * count++, &index, draw->indexBytes);
                memset(to + draw->indexBytes * count++, 0xff, draw->indexBytes);
            }
        }
    }
    return count;
}

static void drawCorners(id<MTLRenderCommandEncoder> e, const struct CornerDraw *draw)
{
    // three bands of 16 vertices, up and down in turn: each three that follow each other are a triangle
    struct __attribute__((packed)) Vertex {
        float at[2], w;
        uint8_t colour[4];
    };
    enum { kBefore = 32 };
    NSMutableData *vertices = [NSMutableData dataWithLength:kBefore + draw->beside + kCornerVertices * sizeof(struct Vertex)];
    NSMutableData *moves = [NSMutableData dataWithLength:kBefore + draw->beside + kCornerInstances * 8];
    for (uint32_t k = 0; k < kCornerVertices; k++) {
        const uint32_t some = scattered(k + 77);
        const struct Vertex v = {{4.25f + 15 * (k % 16 / 2) + 4 * (k % 2), 4.25f + 12 * (k / 16) + 9 * (k % 2)}, 1 + (k * 7 % 5) * 0.5f,
                                 {(uint8_t)some, (uint8_t)(some >> 8), (uint8_t)(some >> 16), (uint8_t)(some >> 24)}};
        memcpy((uint8_t *)vertices.mutableBytes + kBefore + draw->beside + k * sizeof(v), &v, sizeof(v));
    }
    for (uint32_t n = 0; n < kCornerInstances; n++) {
        const float moved[2] = {0, 40.0f * (n - (float)draw->baseInstance)};
        memcpy((uint8_t *)moves.mutableBytes + kBefore + draw->beside + n * 8, moved, 8);
    }
    if (draw->chosen) {
        setenv("V3DKEYED", "1", 1);
    }
    id<MTLRenderPipelineState> state = pipeline(draw->fragment != NULL ? @(draw->fragment) : @"corner_both", &(MTLPixelFormat){MTLPixelFormatBGRA8Unorm}, 1, MTLPixelFormatDepth32Float,
                                                MTLPixelFormatInvalid, 1, ^(MTLRenderPipelineDescriptor *d) {
        d.vertexFunction = [gLibrary newFunctionWithName:draw->ports ? @"corner_ports" : draw->chosen ? @"corner_chosen" : draw->type == MTLPrimitiveTypePoint ? @"corner_sized" : @"corner_vertex"];
        d.inputPrimitiveTopology = draw->ports ? MTLPrimitiveTopologyClassTriangle : draw->type == MTLPrimitiveTypePoint ? MTLPrimitiveTopologyClassPoint : draw->type == MTLPrimitiveTypeLine ? MTLPrimitiveTopologyClassLine : MTLPrimitiveTopologyClassUnspecified;
        MTLVertexDescriptor *v = [MTLVertexDescriptor vertexDescriptor];
        const struct { MTLVertexFormat format; uint8_t offset, buffer; } all[4] = {{MTLVertexFormatFloat2, 0, 1}, {MTLVertexFormatFloat, 8, 1}, {MTLVertexFormatUChar4Normalized, 12, 1},
                                                                                   {MTLVertexFormatFloat2, 0, 2}};
        for (int i = 0; i < 4; i++) {
            v.attributes[i].format = all[i].format;
            v.attributes[i].offset = all[i].offset;
            v.attributes[i].bufferIndex = all[i].buffer;
        }
        v.layouts[1].stride = draw->later ? MTLBufferLayoutStrideDynamic : sizeof(struct Vertex);
        v.layouts[2].stride = draw->later ? MTLBufferLayoutStrideDynamic : 8;
        v.layouts[2].stepFunction = MTLVertexStepFunctionPerInstance;
        d.vertexDescriptor = v;
    });
    if (state == nil) {
        unsetenv("V3DKEYED");
        return;
    }
    [e setRenderPipelineState:state];
    [e setCullMode:draw->cull];
    id<MTLBuffer> which = draw->chosen ? [gDevice newBufferWithLength:4 options:MTLResourceStorageModeShared] : nil;
    if (which != nil) {
        [e setVertexBuffer:which offset:0 atIndex:3];
    }
    if (draw->ports) {
        MTLDepthStencilDescriptor *z = [MTLDepthStencilDescriptor new];
        z.depthCompareFunction = MTLCompareFunctionAlways;
        z.depthWriteEnabled = YES;
        [e setDepthStencilState:[gDevice newDepthStencilStateWithDescriptor:z]];
        [e setViewports:(MTLViewport[]){{0, 0, 128, 128, 0, 1}, {8, 4, 128, 128, 0, 1}} count:2];
        [e setScissorRects:(MTLScissorRect[]){{0, 0, 128, 128}, {0, 0, 128, 128}} count:2];
    }
    id<MTLBuffer> both[2] = {[gDevice newBufferWithBytes:vertices.bytes length:vertices.length options:MTLResourceStorageModeShared],
                             [gDevice newBufferWithBytes:moves.bytes length:moves.length options:MTLResourceStorageModeShared]};
    for (NSUInteger b = 0; b < 2; b++) {
        if (draw->later) {
            [e setVertexBuffer:both[b] offset:kBefore + draw->beside attributeStride:b == 0 ? sizeof(struct Vertex) : 8 atIndex:1 + b];
        } else {
            [e setVertexBuffer:both[b] offset:kBefore atIndex:1 + b];
        }
    }
    const NSUInteger instances = draw->instances ?: 1;
    if (draw->indexBytes == 0 && draw->indirect) {
        const MTLDrawPrimitivesIndirectArguments counts = {(uint32_t)draw->count, (uint32_t)instances, (uint32_t)draw->first, (uint32_t)draw->baseInstance};
        id<MTLBuffer> buffer = [gDevice newBufferWithLength:16 + sizeof(counts) options:MTLResourceStorageModeShared];
        [e drawPrimitives:draw->type indirectBuffer:buffer indirectBufferOffset:16];
        memcpy((uint8_t *)buffer.contents + 16, &counts, sizeof(counts));
    } else if (draw->indexBytes == 0) {
        [e drawPrimitives:draw->type vertexStart:draw->first vertexCount:draw->count instanceCount:instances baseInstance:draw->baseInstance];
    } else {
        uint8_t indices[1024];
        const NSUInteger count = cornerIndices(draw, indices), before = (NSUInteger)draw->skipped * draw->indexBytes;
        id<MTLBuffer> buffer = [gDevice newBufferWithLength:before + count * draw->indexBytes options:MTLResourceStorageModeShared];
        if (!draw->changes) {
            memcpy((uint8_t *)buffer.contents + before, indices, count * draw->indexBytes);
        }
        const MTLIndexType type = draw->indexBytes == 2 ? MTLIndexTypeUInt16 : MTLIndexTypeUInt32;
        if (draw->indirect) { // half of what is skipped by the draw, half by its counts
            const NSUInteger half = draw->skipped / 2;
            const MTLDrawIndexedPrimitivesIndirectArguments counts = {(uint32_t)count, (uint32_t)instances, (uint32_t)(draw->skipped - half), (int32_t)draw->base, (uint32_t)draw->baseInstance};
            id<MTLBuffer> said = [gDevice newBufferWithLength:sizeof(counts) options:MTLResourceStorageModeShared];
            [e drawIndexedPrimitives:draw->type indexType:type indexBuffer:buffer indexBufferOffset:half * draw->indexBytes indirectBuffer:said indirectBufferOffset:0];
            memcpy(said.contents, &counts, sizeof(counts));
        } else {
            [e drawIndexedPrimitives:draw->type indexCount:count indexType:type indexBuffer:buffer indexBufferOffset:before instanceCount:instances baseVertex:draw->base
                        baseInstance:draw->baseInstance];
        }
        if (draw->changes) {
            memcpy((uint8_t *)buffer.contents + before, indices, count * draw->indexBytes);
        }
    }
    if (which != nil) {
        unsetenv("V3DKEYED"); // (until here, for the pipeline that the driver makes of this one for the draw)
        *(uint32_t *)which.contents = 7;
    }
}

/// Fragment functions that ask where in their triangle they are ([[barycentric_coord]]), in draws of every kind: tools/drawjobs.sh compares them with this Mac's
static void barycentricScenes(void)
{
    enum { kList = MTLPrimitiveTypeTriangle, kStrip = MTLPrimitiveTypeTriangleStrip };
    static const struct { const char *name; struct CornerDraw draw; } ones[] = {
        {"list", {.fragment = "corner_colour", .type = kList, .count = 48}}, {"linear", {.fragment = "corner_linear", .type = kList, .count = 48}},
        {"first", {.fragment = "corner_first", .type = kList, .count = 48}},
        {"both", {.type = kList, .first = 6, .count = 39, .instances = 3, .baseInstance = 1}}, {"listindirect", {.type = kList, .indirect = YES, .first = 3, .count = 45, .instances = 2, .baseInstance = 1}},
        {"listbeside", {.type = kList, .later = YES, .beside = 1, .count = 48}},
        {"strip", {.fragment = "corner_colour", .type = kStrip, .count = 16}}, {"stripfirst", {.type = kStrip, .first = 17, .count = 14, .instances = 2, .baseInstance = 2}},
        {"stripback", {.type = kStrip, .first = 1, .count = 15, .cull = MTLCullModeBack}}, {"stripfront", {.type = kStrip, .count = 16, .cull = MTLCullModeFront}},
        {"stripindirect", {.type = kStrip, .indirect = YES, .first = 16, .count = 15, .instances = 3, .baseInstance = 1}},
        {"indexed", {.fragment = "corner_colour", .type = kList, .indexBytes = 2}}, {"indexedlinear", {.fragment = "corner_linear", .type = kList, .indexBytes = 4}},
        {"indexedbase", {.type = kList, .indexBytes = 2, .skipped = 3, .base = -9, .instances = 3, .baseInstance = 1}}, {"indexedbase4", {.type = kList, .indexBytes = 4, .skipped = 1, .base = -5}},
        {"indexedback", {.type = kList, .indexBytes = 2, .cull = MTLCullModeFront, .skipped = 1}}, {"indexedbeside", {.type = kList, .indexBytes = 2, .later = YES, .beside = 3, .instances = 2}},
        {"indexedindirect", {.type = kList, .indexBytes = 2, .skipped = 6, .base = -4, .indirect = YES, .changes = YES, .instances = 2, .baseInstance = 1}},
        {"stripindexed", {.type = kStrip, .indexBytes = 2, .base = -3}}, {"striprestart", {.fragment = "corner_colour", .type = kStrip, .indexBytes = 2, .restarts = YES}},
        {"striprestart4", {.type = kStrip, .indexBytes = 4, .restarts = YES, .base = -11, .instances = 3, .skipped = 1, .cull = MTLCullModeFront}},
        {"striplate", {.type = kStrip, .indexBytes = 2, .restarts = YES, .changes = YES, .skipped = 1, .cull = MTLCullModeFront}},
        {"stripall", {.type = kStrip, .indexBytes = 2, .restarts = YES, .changes = YES, .skipped = 5, .indirect = YES, .base = -2, .instances = 2, .baseInstance = 1}},
        {"chosen", {.type = kList, .count = 48, .chosen = YES}}, {"chosenindexed", {.type = kList, .indexBytes = 2, .base = -3, .chosen = YES}},
        {"chosenstrip", {.type = kStrip, .indexBytes = 2, .restarts = YES, .changes = YES, .chosen = YES, .instances = 2}},
        {"ports", {.type = kList, .count = 48, .ports = YES}},
        {"lines", {.fragment = "corner_linear", .type = MTLPrimitiveTypeLine, .count = 32}}, {"linestrip", {.fragment = "corner_linear", .type = MTLPrimitiveTypeLineStrip, .first = 1, .count = 15}},
        {"lineindexed", {.fragment = "corner_linear", .type = MTLPrimitiveTypeLine, .indexBytes = 2}},
        {"linerestart", {.fragment = "corner_linear", .type = MTLPrimitiveTypeLineStrip, .indexBytes = 2, .restarts = YES}},
        {"points", {.fragment = "corner_linear", .type = MTLPrimitiveTypePoint, .count = 48}}, {"pointsindexed", {.fragment = "corner_linear", .type = MTLPrimitiveTypePoint, .indexBytes = 4, .instances = 3}},
    };
    for (size_t i = 0; i < sizeof(ones) / sizeof(ones[0]); i++) {
        char name[32];
        snprintf(name, sizeof(name), "barycentric%s", ones[i].name);
        const struct CornerDraw *draw = &ones[i].draw;
        patchPass(name, 1, ^(id<MTLRenderCommandEncoder> e) {
            drawCorners(e, draw);
        });
    }
    // draws of several kinds in one pass, an ordinary one among them
    static const struct CornerDraw turns[4] = {{.type = kStrip, .indexBytes = 2}, {.fragment = "scene_colour", .type = kList, .first = 18, .count = 27},
                                               {.type = kList, .count = 48, .baseInstance = 0}, {.type = kStrip, .indexBytes = 2, .restarts = YES, .instances = 3}};
    patchPass("barycentricturns", 1, ^(id<MTLRenderCommandEncoder> e) {
        for (int k = 0; k < 4; k++) {
            drawCorners(e, &turns[k]);
        }
    });
    // and with more attributes than the GPU fetches, some by instance and some the same for all
    static const struct ManyDraw many[2] = {{.corners = YES, .indexBytes = 2, .base = -7, .instances = 3, .baseInstance = 1}, {.corners = YES, .instances = 2}};
    patchPass("barycentricmany", 1, ^(id<MTLRenderCommandEncoder> e) {
        drawMany(e, &many[0]);
    });
    patchPass("barycentricmanylist", 1, ^(id<MTLRenderCommandEncoder> e) {
        drawMany(e, &many[1]);
    });
}

/// Draws of patches with everything by chance: PATCHDICE=<seed>,<how many> (tools/patchscenes.sh, or tools/linux-gpu.sh scenes dicedpatches)
static void dicedPatchScenes(void)
{
    uint32_t seed = 1, count = 60;
    if (getenv("PATCHDICE") != NULL) {
        sscanf(getenv("PATCHDICE"), "%u,%u", &seed, &count);
    }
    gDivided = getenv("DIVIDED") != NULL && atoi(getenv("DIVIDED")) != 0;
    gFault = getenv("PATCHFAULT");
    static const char *const functions[] = {NULL, NULL, NULL, "_numbers", "_said", "_any", "_curved", "_formats", "_memory"};
    for (uint32_t k = 0; k < count; k++) {
        gRandom = scattered(seed * 65537 + k) | 1; // so that one of them can be drawn again without those before it
        const BOOL quad = any(2), memory = any(9) == 0;
        struct PatchDraw d = {.function = memory ? "_memory" : functions[any(8)], .partition = (uint8_t)any(4), .step = (uint8_t)any(4), .first = any(3) == 0 ? any(8) : 0,
                              .base = any(5), .instances = 1 + (any(2) ? any(4) : 0), .everything = any(4) == 0, .listed = any(3) == 0, .indirect = any(3) == 0,
                              .lines = any(12) == 0, .culls = any(4) == 0, .turned = any(3) == 0};
        d.count = 1 + any(kPatches - d.first);
        d.largest = any(2) ? 0 : d.partition == MTLTessellationPartitionModePow2 ? 1u << any(7) : d.partition == MTLTessellationPartitionModeInteger ? 1 + any(64) : 2 * (1 + any(32));
        d.scale = any(3) != 0 ? 0 : any(8) == 0 ? -1 : 0.25f * (1 + any(16));
        if (!memory) { // that function finds everything by itself, and as it lies
            d.indexBytes = (uint8_t)(any(2) ? 0 : 2 + 2 * any(2));
            d.rate = 1 + (any(2) ? any(3) : 0);
            d.sameTint = any(6) == 0;
            d.farther = any(4) == 0;
        }
        d.numbered = d.function != NULL && strcmp(d.function, "_numbers") == 0;
        if (d.numbered) {
            d.rate = 1; // or instances lie in each other's place, and the last bit of a depth decides whose number is seen
        }
        d.points = d.function != NULL && (strcmp(d.function, "_said") == 0 || strcmp(d.function, "_any") == 0) ? (quad ? 4 : 3) + any(3) : 0;
        char name[32];
        snprintf(name, sizeof(name), "diced%u-%u", seed, k);
        const struct PatchDraw *const draw = &d;
        patchPass(name, 1, ^(id<MTLRenderCommandEncoder> e) {
            drawPatches(e, draw, quad, NO, NO);
        });
    }
}

/// "edges" (a question and not a test: not in "scenes"): 64 rectangles, all four edges of each the same way beside pixels' centres, from 32/512 of a pixel before them to
/// 31/512 behind. V3D 7.1 has corners on 64ths of a pixel, other GPUs on 256ths: tools/edges.py says from where on each edge takes the pixel in
static void edgeScenes(void)
{
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm;
    struct Vertex corners[64 * 6];
    gSide = 128;
    for (int k = 0; k < 64; k++) {
        const float off = (float)(k - 32) / 512, left = (float)(k % 8 * 16) + 4.5f + off, top = (float)(k / 8 * 16) + 4.5f + off;
        for (int c = 0; c < 6; c++) {
            static const int places[6][2] = {{0, 0}, {1, 0}, {0, 1}, {1, 0}, {1, 1}, {0, 1}};
            corners[6 * k + c] = (struct Vertex){{(left + 8 * (float)places[c][0]) / 64 - 1, 1 - (top + 8 * (float)places[c][1]) / 64, 0.5f}, {1, 1, 1, 1}};
        }
    }
    id<MTLBuffer> all = vertices(corners, 64 * 6);
    id<MTLRenderPipelineState> plain = pipeline(@"scene_colour", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
    id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead);
    scene("edges", colourPass(@[t], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:plain];
        [e setVertexBuffer:all offset:0 atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:64 * 6];
    });
    gSide = 64;
}

/// "tens" of floatScenes()
static void tenScenes(void)
{
    const MTLPixelFormat into = MTLPixelFormatRGBA8Unorm, none = MTLPixelFormatInvalid;
    const struct Vertex corners[3] = {{{-1, -1, 0.5f}, {1, 1, 1, 1}}, {{3, -1, 0.5f}, {1, 1, 1, 1}}, {{-1, 3, 0.5f}, {1, 1, 1, 1}}};
    id<MTLBuffer> q = vertices(corners, 3);
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:128 height:128 mipmapped:NO];
    id<MTLTexture> halves = filled(d, ^(uint8_t *bytes, NSUInteger n, NSUInteger level) {
        for (NSUInteger i = 0; i < n / 2; i++) {
            // 0x3c00 is 1; the channels each in another order, so that one that takes another's place is seen
            const uint16_t half = (uint16_t)((i / 4 * (i % 4 * 2 + 1) + i % 4 * 77) % 0x3c01);
            memcpy(bytes + 2 * i, &half, sizeof(half));
        }
    });
    const struct { const char *name; MTLPixelFormat format; } kinds[] = {{"tensrgb", MTLPixelFormatRGB10A2Unorm}, {"tensbgr", MTLPixelFormatBGR10A2Unorm}};
    for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); k++) {
        gSide = 128;
        id<MTLTexture> ten = texture(kinds[k].format, 1, MTLTextureUsageShaderRead), out = texture(into, 1, MTLTextureUsageShaderRead);
        id<MTLRenderPipelineState> draws = pipeline(@"scene_window_plain", &kinds[k].format, 1, none, none, 1, nil);
        id<MTLRenderPipelineState> compares = pipeline(@"scene_tens", &into, 1, none, none, 1, nil);
        id<MTLSamplerState> nearest = [gDevice newSamplerStateWithDescriptor:[MTLSamplerDescriptor new]];
        scene(kinds[k].name, colourPass(@[ten], MTLClearColorMake(0, 0, 0, 0)), @{@"colour0": ten}, ^(id<MTLRenderCommandEncoder> e) {
            const float place[4] = {1.0f / 128, 1.0f / 128, 0, 0};
            [e setRenderPipelineState:draws];
            [e setVertexBuffer:q offset:0 atIndex:0];
            [e setFragmentTexture:halves atIndex:0];
            [e setFragmentSamplerState:nearest atIndex:0];
            [e setFragmentBytes:place length:sizeof(place) atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
        snprintf(gName, sizeof(gName), "%s-nearest", kinds[k].name);
        scene(gName, colourPass(@[out], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": out}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:compares];
            [e setVertexBuffer:q offset:0 atIndex:0];
            [e setFragmentTexture:halves atIndex:0];
            [e setFragmentTexture:ten atIndex:1];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
        gSide = kSize;
    }
}

/// A texture of 32-bit floats with all its levels, each number of them another, from 0 to 1
static id<MTLTexture> wideFloats(MTLTextureType type, MTLPixelFormat format, NSUInteger width, NSUInteger height, NSUInteger depth, NSUInteger slices, NSUInteger seed)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.textureType = type;
    d.pixelFormat = format;
    d.width = width;
    d.height = height;
    d.depth = depth;
    d.arrayLength = slices;
    while ((MAX(MAX(width, height), depth) >> d.mipmapLevelCount) != 0) {
        d.mipmapLevelCount++;
    }
    d.usage = MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
    const NSUInteger channels = format == MTLPixelFormatRGBA32Float ? 4 : format == MTLPixelFormatRG32Float ? 2 : 1;
    for (NSUInteger slice = 0; slice < slices * (type == MTLTextureTypeCube ? 6 : 1); slice++) {
        for (NSUInteger level = 0; level < d.mipmapLevelCount; level++) {
            const NSUInteger w = MAX(width >> level, 1u), h = MAX(height >> level, 1u), deep = MAX(depth >> level, 1u);
            NSMutableData *data = [NSMutableData dataWithLength:w * h * deep * channels * 4];
            float *words = data.mutableBytes;
            for (NSUInteger i = 0; i < w * h * deep * channels; i++) {
                words[i] = noise(i + 4096 * slice, seed + level) / 256.0f;
            }
            [t replaceRegion:MTLRegionMake3D(0, 0, 0, w, h, deep) mipmapLevel:level slice:slice withBytes:words bytesPerRow:w * channels * 4 bytesPerImage:w * h * channels * 4];
        }
    }
    return t;
}

/// How a sampler can be asked for a mix of 32-bit floats, and of what kinds of textures: past the sides by every address mode, between levels, one filter
/// for what is drawn smaller and another for what is larger, with a bias, slopes, limits, a step aside, and by samplers and textures out of tables
static void mixedScenes(void)
{
    const MTLPixelFormat into = MTLPixelFormatRGBA32Float, none = MTLPixelFormatInvalid;
    struct Place { float right[2], down[2], from[2], number; uint32_t which; };
    enum { kLinear = MTLSamplerMinMagFilterLinear, kNear = MTLSamplerMinMagFilterNearest, kNo = MTLSamplerMipFilterNotMipmapped, kOne = MTLSamplerMipFilterNearest, kTwo = MTLSamplerMipFilterLinear };
    enum { kRepeat = MTLSamplerAddressModeRepeat, kMirror = MTLSamplerAddressModeMirrorRepeat, kEdge = MTLSamplerAddressModeClampToEdge,
           kBorder = MTLSamplerAddressModeClampToBorderColor, kOnce = MTLSamplerAddressModeMirrorClampToEdge };
    const MTLTextureType flat = MTLTextureType2D;
    id<MTLTexture> four = wideFloats(flat, into, 16, 16, 1, 1, 200), odd = wideFloats(flat, MTLPixelFormatRG32Float, 13, 10, 1, 1, 210), one = wideFloats(flat, MTLPixelFormatR32Float, 32, 16, 1, 1, 220),
                   depth = wideFloats(flat, MTLPixelFormatDepth32Float, 16, 16, 1, 1, 230), layers = wideFloats(MTLTextureType2DArray, into, 16, 16, 1, 4, 240),
                   deep = wideFloats(MTLTextureType3D, into, 16, 8, 8, 1, 250), cube = wideFloats(MTLTextureTypeCube, into, 16, 16, 1, 1, 260);
    // Two GPUs count the place between two pixels in 256 steps. Where the numbers of a place are sums of halves both take the same step; where they are not,
    // the next one may be; and where the picture's slopes choose the level each GPU has a logarithm of its own
    const float same = 0.0003f, step = 0.012f, slope = 0.04f;
    // (right and down: how much of the texture the whole picture shows)
    const struct { const char *name; NSString *function; id<MTLTexture> t; int smaller, larger, levels, across, down; float least, most; struct Place place; float apart; } scenes[] = {
        {"mixrepeat", @"mixed_level", four, kLinear, kLinear, kNo, kRepeat, kRepeat, 0, 1000, {{3, 0}, {0, 3}, {-1, -1}, 0, 0}, same},
        {"mixmirror", @"mixed_level", four, kLinear, kLinear, kNo, kMirror, kMirror, 0, 1000, {{3.5f, 0}, {0, 3.5f}, {-1.75f, -1.75f}, 0, 0}, same},
        {"mixedge", @"mixed_level", four, kLinear, kLinear, kNo, kEdge, kEdge, 0, 1000, {{2, 0}, {0, 2}, {-0.5f, -0.5f}, 0, 0}, same},
        {"mixborder", @"mixed_level", four, kLinear, kLinear, kNo, kBorder, kBorder, 0, 1000, {{2, 0}, {0, 2}, {-0.5f, -0.5f}, 0, 0}, same},
        {"mixonce", @"mixed_level", four, kLinear, kLinear, kNo, kOnce, kOnce, 0, 1000, {{3.5f, 0}, {0, 3.5f}, {-1.75f, -1.75f}, 0, 0}, same},
        {"mixtwoways", @"mixed_level", one, kLinear, kLinear, kTwo, kRepeat, kEdge, 0, 1000, {{2, 0.25f}, {-0.5f, 2}, {-0.5f, -0.5f}, 1.25f, 0}, same},
        {"mixodd", @"mixed_level", odd, kLinear, kLinear, kTwo, kMirror, kRepeat, 0, 1000, {{2, 0.25f}, {-0.5f, 2}, {-0.5f, -0.5f}, 0.75f, 0}, step},
        {"mixeight", @"mixed_level", four, kLinear, kLinear, kTwo, kRepeat, kRepeat, 0, 1000, {{2, 0}, {0, 2}, {0, 0}, 0.75f, 0}, same},
        // the level by the picture's slopes: a texture drawn larger than it is, and one of which about 2.6 or 5.6 pixels come to one of the picture;
        // then one filter for either ("mixfarnear" and "mixnearfar" are where the nearest pixel is right, and nothing mixes)
        {"mixlarger", @"mixed_picture", four, kLinear, kLinear, kTwo, kRepeat, kRepeat, 0, 1000, {{1.5f, 0.25f}, {-0.25f, 1.5f}, {0, 0}, 0, 0}, same},
        {"mixsmaller", @"mixed_picture", four, kLinear, kLinear, kTwo, kRepeat, kRepeat, 0, 1000, {{10.25f, 1.5f}, {-1.5f, 10.25f}, {0, 0}, 0, 0}, slope},
        {"mixsmallest", @"mixed_picture", one, kLinear, kLinear, kTwo, kMirror, kMirror, 0, 1000, {{11, 1.5f}, {-1.5f, 20.5f}, {0, 0}, 0, 0}, slope},
        {"mixonelevel", @"mixed_picture", four, kLinear, kLinear, kOne, kRepeat, kRepeat, 0, 1000, {{10.25f, 1.5f}, {-1.5f, 10.25f}, {0, 0}, 0, 0}, step},
        {"mixfar", @"mixed_picture", four, kLinear, kNear, kOne, kRepeat, kRepeat, 0, 1000, {{10.25f, 1.5f}, {-1.5f, 10.25f}, {0, 0}, 0, 0}, step},
        {"mixfarnear", @"mixed_picture", four, kLinear, kNear, kOne, kRepeat, kRepeat, 0, 1000, {{1.5f, 0.25f}, {-0.25f, 1.5f}, {0, 0}, 0, 0}, same},
        {"mixnear", @"mixed_picture", four, kNear, kLinear, kOne, kRepeat, kRepeat, 0, 1000, {{1.5f, 0.25f}, {-0.25f, 1.5f}, {0, 0}, 0, 0}, same},
        {"mixnearfar", @"mixed_picture", four, kNear, kLinear, kOne, kRepeat, kRepeat, 0, 1000, {{10.25f, 1.5f}, {-1.5f, 10.25f}, {0, 0}, 0, 0}, same},
        {"mixbias", @"mixed_bias", four, kLinear, kLinear, kTwo, kRepeat, kRepeat, 0, 1000, {{5.25f, 0.5f}, {-0.5f, 5.25f}, {0, 0}, 0.875f, 0}, slope},
        {"mixslopes", @"mixed_slopes", four, kLinear, kLinear, kTwo, kRepeat, kRepeat, 0, 1000, {{2.25f, 0.5f}, {-0.5f, 2.25f}, {0, 0}, 4.5f, 0}, slope},
        {"mixleast", @"mixed_picture", four, kLinear, kLinear, kTwo, kRepeat, kRepeat, 1.25f, 1000, {{1.5f, 0.25f}, {-0.25f, 1.5f}, {0, 0}, 0, 0}, same},
        {"mixmost", @"mixed_picture", four, kLinear, kLinear, kTwo, kRepeat, kRepeat, 0, 0.5f, {{10.25f, 1.5f}, {-1.5f, 10.25f}, {0, 0}, 0, 0}, same},
        {"mixownleast", @"mixed_least", four, kLinear, kLinear, kTwo, kRepeat, kRepeat, 0, 1000, {{1.5f, 0.25f}, {-0.25f, 1.5f}, {0, 0}, 1.75f, 0}, same},
        {"mixaside", @"mixed_moved", four, kLinear, kLinear, kTwo, kRepeat, kEdge, 0, 1000, {{2, 0.25f}, {-0.5f, 2}, {-0.5f, -0.5f}, 0.5f, 0}, same},
        {"mixown", @"mixed_own", four, kNear, kNear, kNo, kEdge, kEdge, 0, 1000, {{2, 0.25f}, {-0.5f, 2}, {-0.5f, -0.5f}, 0.75f, 0}, same},
        {"mixboth", @"mixed_both", four, kLinear, kLinear, kTwo, kRepeat, kRepeat, 0, 1000, {{2, 0.25f}, {-0.5f, 2}, {-0.5f, -0.5f}, 0, 0}, same},
        {"mixlayers", @"mixed_layers", layers, kLinear, kLinear, kTwo, kRepeat, kEdge, 0, 1000, {{1.5f, 0.25f}, {-0.25f, 1.5f}, {-0.25f, 0}, 0, 0}, same},
        {"mixdeep", @"mixed_deep", deep, kLinear, kLinear, kTwo, kRepeat, kEdge, 0, 1000, {{2, 0.25f}, {-0.5f, 2}, {-0.5f, -0.5f}, 0.5f, 0}, same},
        {"mixcube", @"mixed_cube", cube, kLinear, kLinear, kTwo, kEdge, kEdge, 0, 1000, {{1.75f, 0}, {0, 1.75f}, {-0.875f, -0.875f}, 0, 0}, step},
        {"mixcubez", @"mixed_cube_level", cube, kLinear, kLinear, kTwo, kEdge, kEdge, 0, 1000, {{2.5f, 0}, {0, 2.5f}, {-1.25f, -1.25f}, 0, 0}, step},
        {"mixcubex", @"mixed_cube_level", cube, kLinear, kLinear, kTwo, kEdge, kEdge, 0, 1000, {{2.5f, 0}, {0, 2.5f}, {-1.25f, -1.25f}, 1.5f, 1}, step},
        {"mixcubey", @"mixed_cube_level", cube, kLinear, kLinear, kOne, kEdge, kEdge, 0, 1000, {{2.5f, 0}, {0, 2.5f}, {-1.25f, -1.25f}, 0, 2}, step},
        {"mixdepth", @"mixed_depth", depth, kLinear, kLinear, kTwo, kRepeat, kRepeat, 0, 1000, {{10.25f, 1.5f}, {-1.5f, 10.25f}, {0, 0}, 0, 0}, slope},
        {"mixchosen", @"mixed_chosen", nil, kLinear, kLinear, kTwo, kRepeat, kRepeat, 0, 1000, {{2, 0.25f}, {-0.5f, 2}, {-0.5f, -0.5f}, 0.5f, 1}, step},
        {"mixarguments", @"mixed_arguments", nil, kLinear, kLinear, kTwo, kMirror, kRepeat, 0, 1000, {{2, 0.25f}, {-0.5f, 2}, {-0.5f, -0.5f}, 0.5f, 1}, step},
        {"mixvertex", nil, four, kLinear, kLinear, kTwo, kRepeat, kEdge, 0, 1000, {{0, 0}, {0, 0}, {0, 0}, 0.5f, 0}, same},
    };
    // eight squares a side, whose corners have places from -0.5 to 1.5 that are between the texture's pixels
    struct Vertex corners[8 * 8 * 6];
    for (int i = 0; i < 8 * 8 * 6; i++) {
        const int x = i / 6 % 8 + (i % 6 == 1 || i % 6 == 3 || i % 6 == 4), y = i / 48 + (i % 6 == 2 || i % 6 == 4 || i % 6 == 5);
        corners[i] = (struct Vertex){{x / 4.0f - 1, 1 - y / 4.0f, 0.5f}, {x * 0.2578125f - 0.5f, y * 0.2421875f - 0.5f, 0, 1}};
    }
    id<MTLBuffer> q = vertices(corners, 8 * 8 * 6);
    NSArray<id<MTLTexture>> *many = @[four, one, odd, wideFloats(flat, into, 8, 32, 1, 1, 270)];
    for (size_t k = 0; k < sizeof(scenes) / sizeof(scenes[0]); k++) {
        MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
        sd.supportArgumentBuffers = YES;
        id<MTLSamplerState> near = [gDevice newSamplerStateWithDescriptor:sd];
        sd.minFilter = (MTLSamplerMinMagFilter)scenes[k].smaller;
        sd.magFilter = (MTLSamplerMinMagFilter)scenes[k].larger;
        sd.mipFilter = (MTLSamplerMipFilter)scenes[k].levels;
        sd.sAddressMode = (MTLSamplerAddressMode)scenes[k].across;
        sd.tAddressMode = sd.rAddressMode = (MTLSamplerAddressMode)scenes[k].down;
        if (scenes[k].down == kBorder) {
            sd.borderColor = MTLSamplerBorderColorOpaqueWhite;
        }
        sd.lodMinClamp = scenes[k].least;
        sd.lodMaxClamp = scenes[k].most;
        id<MTLSamplerState> sampler = [gDevice newSamplerStateWithDescriptor:sd];
        NSString *const function = scenes[k].function;
        id<MTLRenderPipelineState> p = pipeline(function ?: @"scene_colour", &into, 1, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = function == nil ? [gLibrary newFunctionWithName:@"mixed_vertex"] : d.vertexFunction;
        });
        id<MTLBuffer> look = nil;
        if ([function isEqualToString:@"mixed_arguments"]) {
            id<MTLArgumentEncoder> encoder = [[gLibrary newFunctionWithName:function] newArgumentEncoderWithBufferIndex:1];
            look = [gDevice newBufferWithLength:encoder.encodedLength options:MTLResourceStorageModeShared];
            [encoder setArgumentBuffer:look offset:0];
            [encoder setTexture:many[0] atIndex:0];
            [encoder setSamplerState:sampler atIndex:1];
            for (NSUInteger i = 0; i < 3; i++) {
                [encoder setTexture:many[i + 1] atIndex:2 + i];
            }
        }
        const struct Place place = scenes[k].place;
        id<MTLTexture> t = scenes[k].t, target = texture(into, 1, MTLTextureUsageShaderRead);
        scene(scenes[k].name, colourPass(@[target], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": target}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:q offset:0 atIndex:0];
            if (function == nil) {
                [e setVertexTexture:t atIndex:0];
                [e setVertexSamplerState:sampler atIndex:0];
                [e setVertexBytes:&place length:sizeof(place) atIndex:1];
            } else if (t != nil) {
                [e setFragmentTexture:t atIndex:0];
            } else {
                for (NSUInteger i = 0; i < 4 && look == nil; i++) {
                    [e setFragmentTexture:many[i] atIndex:i];
                }
            }
            if (function != nil) {
                [e setFragmentSamplerState:sampler atIndex:0];
                [e setFragmentSamplerState:near atIndex:1];
                [e setFragmentBytes:&place length:sizeof(place) atIndex:0];
            }
            if (look != nil) {
                [e setFragmentBuffer:look offset:0 atIndex:1];
                for (id<MTLTexture> each in many) {
                    [e useResource:each usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
                }
            }
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:8 * 8 * 6];
        });
        if (gSystem) {
            [[NSString stringWithFormat:@"f %g", scenes[k].apart] writeToFile:[NSString stringWithFormat:@"%s/%s.colour0.raw.numbers", gFolder, scenes[k].name] atomically:YES
                                                                     encoding:NSUTF8StringEncoding error:NULL];
        }
    }
}

/// Samplers that V3D has nothing for, of a texture of 8 bits a channel, which it mixes: the bicubic filter, and the least of the pixels. The function does
/// it (compiler/mixing.c). The second is no Apple GPU's either: there it is a function that does it by hand.
static void otherSamplerScenes(void)
{
    const MTLPixelFormat into = MTLPixelFormatRGBA32Float, none = MTLPixelFormatInvalid;
    struct Place { float right[2], down[2], from[2], number; uint32_t which; };
    enum { kLinear = MTLSamplerMinMagFilterLinear, kCubic = 2 }; // (which Metal's header does not have)
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:16 height:16 mipmapped:NO];
    d.mipmapLevelCount = 3; // (of fewer than 4 pixels a side an M4 gives odd numbers)
    d.usage = MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
    for (NSUInteger level = 0; level < 3; level++) {
        uint8_t bytes[16 * 16 * 4];
        for (NSUInteger i = 0; i < sizeof(bytes); i++) {
            bytes[i] = noise(i, 280 + level);
        }
        [t replaceRegion:MTLRegionMake2D(0, 0, 16 >> level, 16 >> level) mipmapLevel:level withBytes:bytes bytesPerRow:64 >> level];
    }
    const struct { const char *name; NSString *function; NSUInteger filter; MTLSamplerMipFilter levels; MTLSamplerAddressMode sides; BOOL least; struct Place place; float apart; } scenes[] = {
        {"cubic", @"mixed_picture", kCubic, MTLSamplerMipFilterNotMipmapped, MTLSamplerAddressModeRepeat, NO, {{1.5f, 0.25f}, {-0.25f, 1.5f}, {0, 0}, 0, 0}, 0.002f},
        {"cubicborder", @"mixed_picture", kCubic, MTLSamplerMipFilterNotMipmapped, MTLSamplerAddressModeClampToBorderColor, NO, {{2, 0}, {0, 2}, {-0.5f, -0.5f}, 0, 0}, 0.002f},
        {"cubiclevel", @"mixed_level", kCubic, MTLSamplerMipFilterNearest, MTLSamplerAddressModeRepeat, NO, {{3.5f, 0}, {0, 3.5f}, {-1.75f, -1.75f}, 1, 0}, 0.002f},
        {"cubicvertex", nil, kCubic, MTLSamplerMipFilterNotMipmapped, MTLSamplerAddressModeRepeat, NO, {{0, 0}, {0, 0}, {0, 0}, 0, 0}, 0.002f},
        {"least", @"mixed_level", kLinear, MTLSamplerMipFilterLinear, MTLSamplerAddressModeRepeat, YES, {{2, 0.25f}, {-0.5f, 2}, {-0.5f, -0.5f}, 0.75f, 0}, 0.002f},
    };
    struct Vertex corners[8 * 8 * 6]; // as in mixedScenes()
    for (int i = 0; i < 8 * 8 * 6; i++) {
        const int x = i / 6 % 8 + (i % 6 == 1 || i % 6 == 3 || i % 6 == 4), y = i / 48 + (i % 6 == 2 || i % 6 == 4 || i % 6 == 5);
        corners[i] = (struct Vertex){{x / 4.0f - 1, 1 - y / 4.0f, 0.5f}, {x * 0.2578125f - 0.5f, y * 0.2421875f - 0.5f, 0, 1}};
    }
    id<MTLBuffer> q = vertices(corners, 8 * 8 * 6);
    for (size_t k = 0; k < sizeof(scenes) / sizeof(scenes[0]); k++) {
        if (scenes[k].filter == kCubic && getenv("V3DPRIVATE") == NULL) {
            continue; // a private setting, and one like it hung an M4: tools/functions.py, private()
        }
        MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
        sd.minFilter = sd.magFilter = (MTLSamplerMinMagFilter)scenes[k].filter;
        sd.mipFilter = scenes[k].levels;
        sd.sAddressMode = sd.tAddressMode = scenes[k].sides;
        sd.borderColor = scenes[k].sides == MTLSamplerAddressModeClampToBorderColor ? MTLSamplerBorderColorOpaqueWhite : MTLSamplerBorderColorTransparentBlack;
        sd.reductionMode = scenes[k].least ? MTLSamplerReductionModeMinimum : MTLSamplerReductionModeWeightedAverage;
        id<MTLSamplerState> sampler = [gDevice newSamplerStateWithDescriptor:sd];
        const BOOL vertex = scenes[k].function == nil;
        NSString *const function = vertex ? @"scene_colour" : scenes[k].least && gSystem ? @"mixed_least_by_hand" : scenes[k].function;
        id<MTLRenderPipelineState> p = pipeline(function, &into, 1, none, none, 1, ^(MTLRenderPipelineDescriptor *made) {
            made.vertexFunction = vertex ? [gLibrary newFunctionWithName:@"mixed_vertex"] : made.vertexFunction;
        });
        const struct Place place = scenes[k].place;
        id<MTLTexture> target = texture(into, 1, MTLTextureUsageShaderRead);
        scene(scenes[k].name, colourPass(@[target], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": target}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:q offset:0 atIndex:0];
            [e setVertexTexture:t atIndex:0];
            [e setVertexSamplerState:sampler atIndex:0];
            [e setVertexBytes:&place length:sizeof(place) atIndex:1];
            [e setFragmentTexture:t atIndex:0];
            [e setFragmentSamplerState:sampler atIndex:0];
            [e setFragmentBytes:&place length:sizeof(place) atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:8 * 8 * 6];
        });
        if (gSystem) {
            [[NSString stringWithFormat:@"f %g", scenes[k].apart] writeToFile:[NSString stringWithFormat:@"%s/%s.colour0.raw.numbers", gFolder, scenes[k].name] atomically:YES
                                                                     encoding:NSUTF8StringEncoding error:NULL];
        }
    }
}

/// Textures of 32-bit floats, which V3D does not mix, by samplers that ask for a mix of pixels (tools/linux-gpu.sh scenes floats, and without a GPU
/// ONLY=floats tools/drawjobs.sh). The driver has the function read the pixels and mix them (compiler/mixing.c). For each format, all drawn into 32-bit floats:
///   <format>near     a sampler of the nearest pixel: has to hold, or what the others say means nothing
///   <format>mixed    a linear sampler
///   <format>levels   the nearest pixel of two levels and a mix of those (a mip filter), level 0.5
///   <depth>soft      a comparison of four pixels, mixed, as shadows with soft edges are made: the GPU does that by itself, of 32 bits too
///   half...          the same of 16-bit floats, which V3D mixes: how far apart two GPUs are that both mix
///   depth16...       depths of 16 bits, which Mesa does not let it mix and this driver says it does (kSamplings): it does
///   fine             numbers that differ by 1/262144, which 16 bits do not have: whether the mix is of 32
///   mix...           how a sampler can be asked, and of what (mixedScenes)
///   cubic..., least  samplers that V3D has nothing for, of 8 bits a channel (otherSamplerScenes)
///   tens<format>...  every 16-bit float from 0 to 1 drawn into 10 bits a channel, and into the 2 bits of alpha, then compared with the
///                    nearest number ("-nearest"): green, red where it is another, with blue in the middle between two (scene_tens). It
///                    decides which clear colours, and whether a program's own, may be one word in the tile (RenderPass.m clearWord)
/// For a linear sampler V3D does not take the nearest pixel of 32-bit floats, nor compare that one alone: it gives one of the four, and not always
/// the nearest, and it compares all four.
static void floatScenes(void)
{
    const MTLPixelFormat into = MTLPixelFormatRGBA32Float, none = MTLPixelFormatInvalid;
    const struct Vertex corners[6] = {
        {{-1, -1, 0.5f}, {1, 1, 1, 1}}, {{1, -1, 0.5f}, {1, 1, 1, 1}}, {{-1, 1, 0.5f}, {1, 1, 1, 1}},
        {{1, -1, 0.5f}, {1, 1, 1, 1}}, {{1, 1, 0.5f}, {1, 1, 1, 1}}, {{-1, 1, 0.5f}, {1, 1, 1, 1}},
    };
    id<MTLBuffer> q = vertices(corners, 6);
    id<MTLRenderPipelineState> colours = pipeline(@"scene_sample", &into, 1, none, none, 1, nil);
    id<MTLRenderPipelineState> depths = pipeline(@"scene_sample_depth", &into, 1, none, none, 1, nil);
    id<MTLRenderPipelineState> compares = pipeline(@"scene_compare", &into, 1, none, none, 1, nil);
    const struct { const char *name; MTLPixelFormat format; int channels; BOOL half, fine; } kinds[] = {
        {"half", MTLPixelFormatRGBA16Float, 4, YES, NO}, {"r32f", MTLPixelFormatR32Float, 1, NO, NO}, {"rg32f", MTLPixelFormatRG32Float, 2, NO, NO},
        {"rgba32f", MTLPixelFormatRGBA32Float, 4, NO, NO}, {"depth32f", MTLPixelFormatDepth32Float, 1, NO, NO}, {"depth16", MTLPixelFormatDepth16Unorm, 1, NO, NO},
        {"fine", MTLPixelFormatRGBA32Float, 4, NO, YES},
    };
    for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); k++) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:kinds[k].format width:16 height:16 mipmapped:YES];
        d.usage = MTLTextureUsageShaderRead;
        d.storageMode = MTLStorageModeShared;
        id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
        const BOOL unit = kinds[k].format == MTLPixelFormatDepth16Unorm, deep = unit || kinds[k].format == MTLPixelFormatDepth32Float;
        for (NSUInteger level = 0; level < d.mipmapLevelCount; level++) {
            const NSUInteger side = 16 >> level;
            float words[16 * 16 * 4];
            _Float16 halves[16 * 16 * 4];
            uint16_t units[16 * 16 * 4];
            for (NSUInteger i = 0; i < side * side * (NSUInteger)kinds[k].channels; i++) {
                words[i] = kinds[k].fine ? 0.5f + noise(i, 90 + level) / 262144.0f : noise(i, 90 + level) / 256.0f;
                halves[i] = (_Float16)words[i];
                units[i] = (uint16_t)(words[i] * 65535);
            }
            const NSUInteger pixel = (NSUInteger)kinds[k].channels * (kinds[k].half || unit ? 2 : 4);
            [t replaceRegion:MTLRegionMake2D(0, 0, side, side) mipmapLevel:level 
                   withBytes:kinds[k].half ? (const void *)halves : unit ? (const void *)units : words bytesPerRow:side * pixel];
        }
        const struct { const char *name; BOOL mixes, levels, compares; } ways[] = {
            {"near", NO, NO, NO}, {"mixed", YES, NO, NO}, {"levels", NO, YES, NO}, {"soft", YES, NO, YES}, // the last of depths alone
        };
        for (size_t w = 0; w < (deep ? 4 : 3); w++) {
            MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
            sd.minFilter = sd.magFilter = ways[w].mixes ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest;
            sd.mipFilter = ways[w].levels ? MTLSamplerMipFilterLinear : MTLSamplerMipFilterNearest;
            sd.compareFunction = ways[w].compares ? MTLCompareFunctionLess : MTLCompareFunctionNever;
            id<MTLSamplerState> sampler = [gDevice newSamplerStateWithDescriptor:sd];
            const float level = ways[w].levels ? 0.5f : 0;
            char name[32];
            snprintf(name, sizeof(name), "%s%s", kinds[k].name, ways[w].name);
            id<MTLTexture> target = texture(into, 1, MTLTextureUsageShaderRead);
            id<MTLRenderPipelineState> p = ways[w].compares ? compares : deep ? depths : colours;
            scene(name, colourPass(@[target], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": target}, ^(id<MTLRenderCommandEncoder> e) {
                [e setRenderPipelineState:p];
                [e setVertexBuffer:q offset:0 atIndex:0];
                [e setFragmentTexture:t atIndex:0];
                [e setFragmentSamplerState:sampler atIndex:0];
                [e setFragmentBytes:&level length:sizeof(level) atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            });
            if (gSystem) {
                // two mixes are up to 1/256 apart along each side, as each GPU counts the place between two pixels in 256 steps; the nearest pixel is exact
                const BOOL exact = strcmp(ways[w].name, "near") == 0;
                NSString *numbers = exact ? @"f 0" : kinds[k].fine ? @"f 0.00001" : @"f 0.012";
                [numbers writeToFile:[NSString stringWithFormat:@"%s/%s.colour0.raw.numbers", gFolder, name] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
            }
        }
    }
    mixedScenes();
    otherSamplerScenes();
    tenScenes();
}

/// Functions with a table of 20 KiB of their module's own: the vertex function's gives colours, the fragment function's a number for each pixel. tools/drawjobs.py runs both.
/// And functions whose buffers are bound to variables of the module's, and are none of their arguments.
static void tableScenes(void)
{
    const MTLPixelFormat into = MTLPixelFormatRGBA32Float, none = MTLPixelFormatInvalid;
    struct Vertex corners[8 * 8 * 6]; // eight squares a side, so that many vertices look at the table
    for (int i = 0; i < 8 * 8 * 6; i++) {
        const int x = i / 6 % 8 + (i % 6 == 1 || i % 6 == 3 || i % 6 == 4), y = i / 48 + (i % 6 == 2 || i % 6 == 4 || i % 6 == 5);
        corners[i] = (struct Vertex){{x / 4.0f - 1, 1 - y / 4.0f, 0.5f}, {1, 1, 1, 1}};
    }
    id<MTLBuffer> q = vertices(corners, 8 * 8 * 6);
    float list[64][4];
    for (NSUInteger i = 0; i < 256; i++) {
        list[i / 4][i % 4] = noise(i, 77) / 256.0f;
    }
    id<MTLBuffer> bound = [gDevice newBufferWithBytes:list length:sizeof(list) options:MTLResourceStorageModeShared];
    // (4 and 6 are places with an even and an odd number)
    const struct { const char *name; NSString *vertex, *fragment; uint32_t which; float apart; } scenes[] = {
        {"tablevertex", @"tabled_vertex", @"scene_colour", 0, 0.001f}, {"tablefragment", @"scene_vertex", @"tabled_fragment", 4, 0},
        {"tableknown", @"scene_vertex", @"tabled_fragment", 3, 0}, {"tableother", @"scene_vertex", @"tabled_fragment", 6, 0},
        {"outsidevertex", @"bound_vertex", @"scene_colour", 5, 0.001f}, {"outsidefragment", @"scene_vertex", @"bound_fragment", 11, 0},
    };
    for (size_t k = 0; k < sizeof(scenes) / sizeof(scenes[0]); k++) {
        NSString *const vertex = scenes[k].vertex;
        id<MTLRenderPipelineState> p = pipeline(scenes[k].fragment, &into, 1, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:vertex];
        });
        id<MTLTexture> target = texture(into, 1, MTLTextureUsageShaderRead);
        const uint32_t which = scenes[k].which;
        scene(scenes[k].name, colourPass(@[target], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": target}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:q offset:0 atIndex:0];
            [e setFragmentBytes:&which length:sizeof(which) atIndex:0];
            [e setVertexBuffer:bound offset:0 atIndex:1];
            [e setVertexBytes:&which length:sizeof(which) atIndex:2];
            [e setFragmentBuffer:bound offset:0 atIndex:1];
            [e setFragmentBytes:&which length:sizeof(which) atIndex:2];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:8 * 8 * 6];
        });
        if (gSystem) {
            [[NSString stringWithFormat:@"f %g", scenes[k].apart] writeToFile:[NSString stringWithFormat:@"%s/%s.colour0.raw.numbers", gFolder, scenes[k].name] atomically:YES
                                                                     encoding:NSUTF8StringEncoding error:NULL];
        }
    }
}

/// A colour of 10 bits a channel, from -0.75 to 1.25, with its alpha apart (MTLPixelFormatRGB10A8_2P_XR10, 550, and with sRGB's curve, 551), in a surface
/// of the kind b3a8, as macOS's widgets are drawn. The alpha is "colour4": to our driver it is a render target of its own, four after the colour's.
/// tools/planes.py runs the programs of these jobs on a picture that is there already, and compares. Likewise "wide", the format with its alpha beside the
/// colours (BGRA10_XR), and "narrow", without one (BGR10_XR), which are textures like others.
static void planeScenes(void)
{
    const NSUInteger pixels = kSize * kSize;
    const MTLPixelFormat none = MTLPixelFormatInvalid, bgra = MTLPixelFormatBGRA8Unorm;
    id<MTLBuffer> quad = vertices(kStageQuad, 6), list = [gDevice newBufferWithLength:pixels * 16 options:0];
    static const float odd[] = {0, 1, -0.75f, 1.25f, -0.752941f, 1.252941f, -1, 2, 0.5f, 0.25f, 0.75f, 1e-6f, -1e-6f, 0.0031308f, 0.04045f, -0.0031308f, 100, -100, 0.001f, 1.6f};
    const NSUInteger odds = sizeof(odd) / sizeof(odd[0]);
    for (NSUInteger i = 0; i < pixels; i++) {
        for (NSUInteger k = 0; k < 4; k++) {
            const float part = (float)(noise(4 * i + k, 21) * 256 + noise(4 * i + k, 22)) / 65535;
            ((float *)list.contents)[4 * i + k] = i < odds * odds ? odd[(k == 0 ? i : k == 1 ? i / odds : k == 2 ? i * 7 : i / 3) % odds] : k == 3 ? part : part * 2.6f - 1;
        }
    }
    enum { kPut, kOver, kMix, kUnder, kMost, kRed, kNoAlpha, kFetch, kBeside, kClear, kWays };
    static const char *const names[kWays] = {"put", "over", "mix", "under", "most", "red", "noalpha", "fetch", "beside", "clear"};
    for (int kind = 0; kind < 6; kind++) {
        for (int way = 0; way < kWays; way++) {
            const int curved = kind & 1;
            const MTLPixelFormat format = (MTLPixelFormat)(550 + kind);
            const BOOL apart = kind < 2;
            IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{
                (id)kIOSurfaceWidth: @(kSize), (id)kIOSurfaceHeight: @(kSize), (id)kIOSurfacePixelFormat: @((unsigned)'b3a8'), (id)kIOSurfaceAllocSize: @(pixels * 5),
                (id)kIOSurfacePlaneInfo: @[
                    @{(id)kIOSurfacePlaneWidth: @(kSize), (id)kIOSurfacePlaneHeight: @(kSize), (id)kIOSurfacePlaneBytesPerElement: @4,
                      (id)kIOSurfacePlaneBytesPerRow: @(kSize * 4), (id)kIOSurfacePlaneOffset: @0, (id)kIOSurfacePlaneSize: @(pixels * 4)},
                    @{(id)kIOSurfacePlaneWidth: @(kSize), (id)kIOSurfacePlaneHeight: @(kSize), (id)kIOSurfacePlaneBytesPerElement: @1,
                      (id)kIOSurfacePlaneBytesPerRow: @(kSize), (id)kIOSurfacePlaneOffset: @(pixels * 4), (id)kIOSurfacePlaneSize: @(pixels)}]});
            IOSurfaceLock(surface, 0, NULL);
            uint32_t *const colours = IOSurfaceGetBaseAddressOfPlane(surface, 0);
            uint8_t *const alphas = IOSurfaceGetBaseAddressOfPlane(surface, 1);
            for (NSUInteger i = 0; i < pixels; i++) {
                colours[i] = ((uint32_t)noise(3 * i, 23) << 22 | (uint32_t)noise(3 * i + 1, 23) << 12 | (uint32_t)noise(3 * i + 2, 23) << 2) & 0x3fffffff;
                alphas[i] = noise(i, 24);
            }
            IOSurfaceUnlock(surface, 0, NULL);
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:kSize height:kSize mipmapped:NO];
            d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
            d.storageMode = MTLStorageModeShared;
            id<MTLTexture> t = apart ? [gDevice newTextureWithDescriptor:d iosurface:surface plane:0] : [gDevice newTextureWithDescriptor:d];
            d.pixelFormat = MTLPixelFormatR8Unorm;
            id<MTLTexture> alpha = [gDevice newTextureWithDescriptor:d iosurface:surface plane:1];
            CFRelease(surface);
            if (!apart) { // all bits there are, the lowest six of 16 and alphas beyond 0 and 1 too
                const NSUInteger row = kSize * (kind < 4 ? 8 : 4);
                NSMutableData *some = [NSMutableData dataWithLength:row * kSize];
                for (NSUInteger i = 0; i < some.length; i++) {
                    ((uint8_t *)some.mutableBytes)[i] = noise(i, 25);
                }
                [t replaceRegion:MTLRegionMake2D(0, 0, kSize, kSize) mipmapLevel:0 withBytes:some.bytes bytesPerRow:row];
            }
            if (t == nil || alpha == nil) {
                printf("scenes: FAILED: no texture of format %lu\n", (unsigned long)format);
                gFailures++;
                return;
            }
            const MTLPixelFormat formats[2] = {way == kBeside ? bgra : format, format};
            const NSUInteger at = way == kBeside ? 1 : 0;
            id<MTLRenderPipelineState> p = pipeline(way == kFetch ? @"scene_planes_fetch" : way == kBeside ? @"scene_planes_beside" : @"scene_listed", formats, at + 1, none, none, 1,
                                                    ^(MTLRenderPipelineDescriptor *made) {
                MTLRenderPipelineColorAttachmentDescriptor *c = made.colorAttachments[at];
                static const MTLBlendFactor factors[kWays][4] = {
                    [kOver] = {MTLBlendFactorOne, MTLBlendFactorOneMinusSourceAlpha, MTLBlendFactorOne, MTLBlendFactorOneMinusSourceAlpha},
                    [kMix] = {MTLBlendFactorSourceAlpha, MTLBlendFactorOneMinusSourceAlpha, MTLBlendFactorOne, MTLBlendFactorOneMinusSourceAlpha},
                    [kUnder] = {MTLBlendFactorOneMinusDestinationAlpha, MTLBlendFactorOne, MTLBlendFactorOneMinusDestinationAlpha, MTLBlendFactorOne},
                    [kMost] = {MTLBlendFactorOne, MTLBlendFactorOne, MTLBlendFactorOne, MTLBlendFactorOne},
                    [kBeside] = {MTLBlendFactorOne, MTLBlendFactorOneMinusSourceAlpha, MTLBlendFactorOne, MTLBlendFactorOneMinusSourceAlpha},
                    [kClear] = {MTLBlendFactorOne, MTLBlendFactorOneMinusSourceAlpha, MTLBlendFactorOne, MTLBlendFactorOneMinusSourceAlpha},
                };
                c.blendingEnabled = factors[way][0] != MTLBlendFactorZero;
                c.sourceRGBBlendFactor = c.blendingEnabled ? factors[way][0] : MTLBlendFactorOne;
                c.destinationRGBBlendFactor = factors[way][1];
                c.sourceAlphaBlendFactor = c.blendingEnabled ? factors[way][2] : MTLBlendFactorOne;
                c.destinationAlphaBlendFactor = factors[way][3];
                c.rgbBlendOperation = c.alphaBlendOperation = way == kMost ? MTLBlendOperationMax : MTLBlendOperationAdd;
                c.writeMask = way == kRed ? MTLColorWriteMaskRed | MTLColorWriteMaskAlpha : way == kNoAlpha ? MTLColorWriteMaskAll & ~MTLColorWriteMaskAlpha : MTLColorWriteMaskAll;
            });
            MTLRenderPassDescriptor *pass = colourPass(way == kBeside ? @[texture(bgra, 1, MTLTextureUsageShaderRead), t] : @[t], MTLClearColorMake(0.3, -0.4, 1.2, 0.6));
            pass.colorAttachments[at].loadAction = way == kClear ? MTLLoadActionClear : MTLLoadActionLoad;
            char name[32];
            snprintf(name, sizeof(name), "%s%s-%s", apart ? "planes" : kind < 4 ? "wide" : "narrow", curved ? "curved" : "", names[way]);
            NSString *const what = way == kBeside ? @"colour1" : @"colour0";
            scene(name, pass, apart ? @{what: t, way == kBeside ? @"colour5" : @"colour4": alpha} : @{what: t}, ^(id<MTLRenderCommandEncoder> e) {
                [e setRenderPipelineState:p];
                if (way == kClear) { // the rest shows the colour that the GPU puts there itself
                    [e setScissorRect:(MTLScissorRect){8, 8, 40, 40}];
                }
                [e setFragmentBuffer:list offset:0 atIndex:0];
                [e setVertexBuffer:quad offset:0 atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            });
        }
    }
}

/// Two samples a pixel, as Chess asks for: four to the GPU. The edges are those of four samples, so there this Mac's GPU draws with four; where a
/// primitive covers whole pixels it draws with two, and what the functions are told, give back and read one by one is the same.
static void twoScenes(void)
{
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm, none = MTLPixelFormatInvalid, deep = MTLPixelFormatDepth32Float;
    id<MTLBuffer> tri = vertices(kStageTriangle, 3), quad = vertices(kStageQuad, 6);
    const struct Vertex corners[6] = {
        {{-1, -1, 0.5f}, {1, 1, 1, 1}}, {{1, -1, 0.5f}, {1, 1, 1, 1}}, {{-1, 1, 0.5f}, {1, 1, 1, 1}},
        {{1, -1, 0.5f}, {1, 1, 1, 1}}, {{1, 1, 0.5f}, {1, 1, 1, 1}}, {{-1, 1, 0.5f}, {1, 1, 1, 1}},
    };
    id<MTLBuffer> all = vertices(corners, 6);
    MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new];
    d.depthCompareFunction = MTLCompareFunctionLess;
    d.depthWriteEnabled = YES;
    id<MTLDepthStencilState> less = [gDevice newDepthStencilStateWithDescriptor:d];
    const struct { const char *name, *function; BOOL edges, depth; } ones[] = {
        {"twoedges", "scene_colour", YES, NO}, {"twodeep", "scene_colour", YES, YES}, {"twotold", "two_told", NO, NO},
        {"twocovered", "two_covered", NO, NO}, {"twoown", "two_own", NO, NO},
    };
    for (size_t k = 0; k < sizeof(ones) / sizeof(ones[0]); k++) {
        const BOOL depth = ones[k].depth, edges = ones[k].edges;
        const NSUInteger samples = gSystem && edges ? 4 : 2;
        id<MTLTexture> many = texture(bgra, samples, 0), one = texture(bgra, 1, MTLTextureUsageShaderRead), z = depth ? texture(deep, samples, 0) : nil;
        MTLRenderPassDescriptor *pass = colourPass(@[many], MTLClearColorMake(0.1, 0.2, 0.3, 1));
        pass.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
        pass.colorAttachments[0].resolveTexture = one;
        if (depth) {
            pass.depthAttachment.texture = z;
            pass.depthAttachment.loadAction = MTLLoadActionClear;
            pass.depthAttachment.storeAction = MTLStoreActionDontCare;
            pass.depthAttachment.clearDepth = 1;
        }
        id<MTLRenderPipelineState> p = pipeline(@(ones[k].function), &bgra, 1, depth ? deep : none, none, samples, nil);
        scene(ones[k].name, pass, @{@"resolved0": one}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            if (depth) {
                [e setDepthStencilState:less];
                [e setVertexBuffer:quad offset:0 atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            }
            [e setVertexBuffer:edges ? tri : all offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:edges ? 3 : 6];
        });
    }
    // and each sample with a colour of its own, read one by one
    id<MTLTexture> many = texture(bgra, 2, MTLTextureUsageShaderRead);
    id<MTLRenderPipelineState> own = pipeline(@"samples_colour", &bgra, 1, none, none, 2, nil), reads = pipeline(@"samples_read", &bgra, 1, none, none, 1, nil);
    const struct { uint32_t layer; float scale; } how = {0, 1 / 255.0f};
    scene("to-tworead", colourPass(@[many], MTLClearColorMake(0, 0, 0, 0)), @{}, ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:own];
        [e setVertexBuffer:all offset:0 atIndex:0];
        [e setFragmentBytes:&how length:sizeof(how) atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    });
    gSide = 2 * kSize;
    id<MTLTexture> out = texture(bgra, 1, MTLTextureUsageShaderRead);
    scene("tworead", colourPass(@[out], MTLClearColorMake(0, 0, 0, 0)), @{@"colour0": out}, ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:reads];
        [e setVertexBuffer:all offset:0 atIndex:0];
        [e setFragmentTexture:many atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    });
    gSide = kSize;
}

/// Pictures of four samples in which each sample has a colour of its own, read by the sample's number: by fragment functions into a picture
/// twice as wide and high, and by kernels. The GPU samples what the pass left where it is. Of 64, 128 and 140 lines of 4 bytes a pixel Mesa
/// would store the second with XOR and the third with padding, which these are without.
static void sampleScenes(void)
{
    const MTLPixelFormat none = MTLPixelFormatInvalid;
    const struct Vertex corners[6] = {
        {{-1, -1, 0.5f}, {1, 1, 1, 1}}, {{1, -1, 0.5f}, {1, 1, 1, 1}}, {{-1, 1, 0.5f}, {1, 1, 1, 1}},
        {{1, -1, 0.5f}, {1, 1, 1, 1}}, {{1, 1, 0.5f}, {1, 1, 1, 1}}, {{-1, 1, 0.5f}, {1, 1, 1, 1}},
    };
    id<MTLBuffer> quad = vertices(corners, 6);
    struct Drawn { uint32_t layer; float scale; };
    enum { kColour, kNumbers, kDepth, kStencil };
    const struct { const char *name; MTLPixelFormat format, into; int kind; float scale; } kinds[] = {
        {"r8", MTLPixelFormatR8Unorm, MTLPixelFormatBGRA8Unorm, kColour, 1 / 255.0f}, {"rg8", MTLPixelFormatRG8Unorm, MTLPixelFormatBGRA8Unorm, kColour, 1 / 255.0f},
        {"bgra8", MTLPixelFormatBGRA8Unorm, MTLPixelFormatBGRA8Unorm, kColour, 1 / 255.0f},
        {"srgb", MTLPixelFormatRGBA8Unorm_sRGB, MTLPixelFormatRGBA8Unorm_sRGB, kColour, 1 / 255.0f},
        {"rgb10", MTLPixelFormatRGB10A2Unorm, MTLPixelFormatRGB10A2Unorm, kColour, 1 / 255.0f},
        {"rgba16f", MTLPixelFormatRGBA16Float, MTLPixelFormatRGBA16Float, kColour, 1}, {"rg32f", MTLPixelFormatRG32Float, MTLPixelFormatRGBA32Float, kColour, 1},
        {"rgba32f", MTLPixelFormatRGBA32Float, MTLPixelFormatRGBA32Float, kColour, 1},
        {"r8ui", MTLPixelFormatR8Uint, MTLPixelFormatRGBA32Uint, kNumbers, 1}, {"rgba16ui", MTLPixelFormatRGBA16Uint, MTLPixelFormatRGBA32Uint, kNumbers, 1},
        {"rgba32ui", MTLPixelFormatRGBA32Uint, MTLPixelFormatRGBA32Uint, kNumbers, 1},
        {"d32", MTLPixelFormatDepth32Float, MTLPixelFormatRGBA32Float, kDepth, 1}, {"d16", MTLPixelFormatDepth16Unorm, MTLPixelFormatRGBA32Float, kDepth, 1},
        {"d32s8", MTLPixelFormatDepth32Float_Stencil8, MTLPixelFormatRGBA32Float, kDepth, 1}, {"s8", MTLPixelFormatStencil8, MTLPixelFormatRGBA32Uint, kStencil, 1},
        {"s8ofd32", MTLPixelFormatDepth32Float_Stencil8, MTLPixelFormatRGBA32Uint, kStencil, 1},
    };
    const struct { NSUInteger width, height; } sizes[] = {{64, 64}, {128, 128}, {140, 140}, {200, 36}};
    const char *const reads[] = {"samples_read", "samples_read_numbers", "samples_read_depth", "samples_read_numbers"};
    MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new];
    d.depthCompareFunction = MTLCompareFunctionAlways;
    d.depthWriteEnabled = YES;
    id<MTLDepthStencilState> writes = [gDevice newDepthStencilStateWithDescriptor:d];
    d.depthWriteEnabled = NO;
    d.frontFaceStencil.depthStencilPassOperation = MTLStencilOperationReplace;
    d.backFaceStencil = d.frontFaceStencil;
    id<MTLDepthStencilState> marks = [gDevice newDepthStencilStateWithDescriptor:d];
    // a slice of such a texture, drawn over whole
    void (^drawn)(const char *, id<MTLTexture>, NSUInteger, int, float) = ^(const char *name, id<MTLTexture> t, NSUInteger slice, int kind, float scale) {
        const MTLPixelFormat format = t.pixelFormat;
        const BOOL colour = kind == kColour || kind == kNumbers, stencil = kind == kStencil, both = format == MTLPixelFormatDepth32Float_Stencil8;
        MTLRenderPassDescriptor *pass = colour ? colourPass(@[t], MTLClearColorMake(0, 0, 0, 0)) : [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].slice = slice;
        if (kind == kDepth || both) {
            pass.depthAttachment.texture = t;
            pass.depthAttachment.slice = slice;
            pass.depthAttachment.loadAction = MTLLoadActionClear;
            pass.depthAttachment.storeAction = MTLStoreActionStore;
        }
        if (stencil || both) {
            pass.stencilAttachment.texture = t;
            pass.stencilAttachment.slice = slice;
            pass.stencilAttachment.loadAction = MTLLoadActionClear;
            pass.stencilAttachment.storeAction = MTLStoreActionStore;
        }
        id<MTLRenderPipelineState> p = pipeline(kind == kColour ? @"samples_colour" : kind == kNumbers ? @"samples_numbers" : kind == kDepth ? @"samples_depth" : @"samples_mask",
                                                &format, colour, kind == kDepth || both ? format : none, stencil || both ? format : none, 4, nil);
        scene(name, pass, @{}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:quad offset:0 atIndex:0];
            [e setDepthStencilState:stencil ? marks : writes];
            struct Drawn how = {.layer = (uint32_t)slice, .scale = scale};
            // a stencil: every sample its own numbers in each of six parts of the picture
            for (uint32_t k = 0; k < (stencil ? 24 : 1); k++) {
                if (stencil) {
                    how.layer = 1u << k % 4;
                    [e setScissorRect:(MTLScissorRect){k / 4 % 3 * t.width / 3, k / 12 * t.height / 2, t.width / 3, t.height / 2}];
                    [e setStencilReferenceValue:(k * 37 + 11) & 255];
                }
                [e setFragmentBytes:&how length:sizeof(how) atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            }
        });
    };
    void (^read)(const char *, id<MTLTexture>, NSString *, MTLPixelFormat, uint32_t) = ^(const char *name, id<MTLTexture> t, NSString *function, MTLPixelFormat into, uint32_t layer) {
        gSide = 2 * t.width, gHigh = 2 * t.height;
        id<MTLTexture> out = texture(into, 1, MTLTextureUsageShaderRead);
        id<MTLRenderPipelineState> p = pipeline(function, &into, 1, none, none, 1, nil);
        scene(name, colourPass(@[out], MTLClearColorMake(0, 0, 0, 0)), @{@"colour0": out}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:quad offset:0 atIndex:0];
            [e setFragmentTexture:t atIndex:0];
            [e setFragmentBytes:&layer length:sizeof(layer) atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
        gSide = kSize, gHigh = 0;
    };
    char name[32];
    for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); k++) {
        for (size_t s = 0; s < sizeof(sizes) / sizeof(sizes[0]); s++) {
            const NSUInteger w = sizes[s].width, h = sizes[s].height;
            const int kind = kinds[k].kind;
            gSide = w, gHigh = h;
            id<MTLTexture> t = texture(kinds[k].format, 4, MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView);
            gSide = kSize, gHigh = 0;
            snprintf(name, sizeof(name), "to-%s-%lux%lu", kinds[k].name, (unsigned long)w, (unsigned long)h);
            drawn(name, t, 0, kind, kinds[k].scale);
            id<MTLTexture> view = kind == kStencil && kinds[k].format == MTLPixelFormatDepth32Float_Stencil8 ? [t newTextureViewWithPixelFormat:MTLPixelFormatX32_Stencil8] : t;
            read(name + 3, view, @(reads[kind]), kinds[k].into, 0);
            if (s < 2) {
                continue;
            }
            // and by a kernel
            snprintf(name, sizeof(name), "%s-%lux%lu-words", kinds[k].name, (unsigned long)w, (unsigned long)h);
            const float scale = kinds[k].scale == 1 ? 1 : 255;
            if (kinds[k].format == MTLPixelFormatRGBA8Unorm_sRGB || kinds[k].format == MTLPixelFormatRGB10A2Unorm) {
                continue; // not whole numbers
            }
            computeScene(name, kind == kColour ? @"samples_words" : kind == kDepth ? @"samples_words_depth" : @"samples_words_numbers", @[zeros(16 + w * h * 16)],
                         ^(id<MTLComputeCommandEncoder> e) {
                [e setTexture:view atIndex:0];
                [e setBytes:&scale length:sizeof(scale) atIndex:1];
                [e dispatchThreadgroups:MTLSizeMake(w / 4, h / 4, 1) threadsPerThreadgroup:MTLSizeMake(4, 4, 1)];
            });
        }
    }
    // three layers, read as an array and as a picture that is a view of one slice
    const struct { const char *name, *read, *of; MTLPixelFormat format, into; int kind; float scale; } arrays[] = {
        {"layers", "samples_read_layer", "samples_read", MTLPixelFormatBGRA8Unorm, MTLPixelFormatBGRA8Unorm, kColour, 1 / 255.0f},
        {"layers64", "samples_read_layer", "samples_read", MTLPixelFormatRGBA16Float, MTLPixelFormatRGBA16Float, kColour, 1},
        {"deeplayers", "samples_read_depth_layer", "samples_read_depth", MTLPixelFormatDepth32Float, MTLPixelFormatRGBA32Float, kDepth, 1},
    };
    for (size_t k = 0; k < sizeof(arrays) / sizeof(arrays[0]); k++) {
        MTLTextureDescriptor *a = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:arrays[k].format width:140 height:72 mipmapped:NO];
        a.textureType = MTLTextureType2DMultisampleArray;
        a.arrayLength = 3;
        a.sampleCount = 4;
        a.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        a.storageMode = MTLStorageModePrivate;
        id<MTLTexture> t = [gDevice newTextureWithDescriptor:a];
        for (uint32_t slice = 0; slice < 3; slice++) {
            snprintf(name, sizeof(name), "to-%s%u", arrays[k].name, slice);
            drawn(name, t, slice, arrays[k].kind, arrays[k].scale);
        }
        for (uint32_t slice = 0; slice < 3; slice++) {
            snprintf(name, sizeof(name), "%s%u", arrays[k].name, slice);
            read(name, t, @(arrays[k].read), arrays[k].into, slice);
        }
        snprintf(name, sizeof(name), "%sview", arrays[k].name);
        read(name, [t newTextureViewWithPixelFormat:arrays[k].format textureType:MTLTextureType2DMultisample levels:NSMakeRange(0, 1) slices:NSMakeRange(2, 1)],
             @(arrays[k].of), arrays[k].into, 0);
    }
}

/// Attachments of three floats with one exponent (RGB9E5), which the GPU has as a word that the program packs. An Apple M4 cuts off what a
/// function gives as floats and the colour of a clear, and rounds halves: the scenes whose colours come from a list compare every bit.
static void sharedScenes(void)
{
    const MTLTextureUsage read = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
    const MTLPixelFormat rgbe = MTLPixelFormatRGB9E5Float, none = MTLPixelFormatInvalid, bgra = MTLPixelFormatBGRA8Unorm;
    // its brightest channel is thousands everywhere: what the GPUs' mixing is apart is then less than a step
    struct Vertex bright[3], dark[3], whole[6];
    const float colours[3][4] = {{60000, 0, 10, 1}, {30000, 45000, 0, 0.5f}, {0, 20000, 64000, 0.25f}};
    for (int i = 0; i < 6; i++) {
        whole[i] = kStageQuad[i];
        if (i < 3) {
            bright[i] = dark[i] = kStageTriangle[i];
            for (int c = 0; c < 4; c++) {
                bright[i].colour[c] = colours[i][c];
                dark[i].colour[c] = c < 3 ? colours[i][c] / 0x1p22f : colours[i][c];
            }
        }
    }
    id<MTLBuffer> tri = vertices(bright, 3), small = vertices(dark, 3), quad = vertices(whole, 6);
    // colours of all sizes, half steps, and what is no colour
    const float odd[] = {0, -0.0f, -1, -65408, NAN, -NAN, INFINITY, -INFINITY, 1e30f, 65408, 65407.99f, 65407, 65280, 65535, 65536, 32768, 511.75f, 511.5f, 511.25f,
                         512, 1, 0.5f, 0x1p-14f, 0x1p-15f, 0x1p-16f, 0x1.ffp-16f, 0x1p-24f, 0x1.8p-24f, 0x1p-25f, 0x1.8p-25f, 0x1p-26f, 1e-30f};
    const NSUInteger odds = sizeof(odd) / sizeof(odd[0]);
    const NSUInteger pixels = kSize * kSize;
    id<MTLBuffer> list = [gDevice newBufferWithLength:pixels * 16 options:0], plainList = [gDevice newBufferWithLength:pixels * 16 options:0];
    NSMutableData *there = [NSMutableData dataWithLength:pixels * 4];
    for (NSUInteger i = 0; i < pixels; i++) {
        float *const c = (float *)list.contents + 4 * i, *const p = (float *)plainList.contents + 4 * i;
        for (NSUInteger k = 0; k < 4; k++) {
            const float part = (float)(noise(4 * i + k, 7) * 256 + noise(4 * i + k, 8)) / 65536;
            const float half = (float)(2 * noise(4 * i + k, 9) + 1) / 512; // between two steps, where the pixel's greatest is below 1 and not below 1/2
            c[k] = i < odds * odds ? (k == 0 ? odd[i % odds] : k == 1 ? odd[i / odds] : k == 2 ? odd[(i * 7 + i / odds) % odds] : 1)
                : i < odds * odds + 1024 ? (k == 0 ? 0.5f + half / 2 : half) : ldexpf(part, noise(i, 10) % 40 - 22 + noise(4 * i + k, 11) % 3);
            p[k] = k < 3 ? ldexpf(part, noise(i, 10) % 12 - 4) : part;
        }
        ((uint32_t *)there.mutableBytes)[i] = (uint32_t)noise(4 * i, 12) | (uint32_t)noise(4 * i + 1, 12) << 9 | (uint32_t)(256 + noise(4 * i + 2, 12)) << 18
            | (uint32_t)(12 + noise(i, 13) % 12) << 27;
    }
    id<MTLTexture> (^made)(void) = ^{
        id<MTLTexture> t = texture(rgbe, 1, read);
        [t replaceRegion:MTLRegionMake2D(0, 0, kSize, kSize) mipmapLevel:0 withBytes:there.bytes bytesPerRow:kSize * 4];
        return t;
    };
    {   // clears alone, to colours that do not fit (and textures that may have views: into others an M4 rounds a clear alone)
        id<MTLTexture> t[4] = {texture(rgbe, 1, read), texture(rgbe, 1, read), texture(rgbe, 1, read), texture(rgbe, 1, read)};
        MTLRenderPassDescriptor *pass = colourPass(@[t[0], t[1], t[2], t[3]], MTLClearColorMake(0, 0, 0, 1));
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0.5 + 1.0 / 1024, 0.3, 0.1, 0);
        pass.colorAttachments[1].clearColor = MTLClearColorMake(-3, 1e9, 300.7, 1);
        pass.colorAttachments[2].clearColor = MTLClearColorMake(NAN, 0x1p-25, 511.5, 1);
        pass.colorAttachments[3].clearColor = MTLClearColorMake(0x1p-25, 0, 0x1p-26, 1);
        NSMutableDictionary *back = [NSMutableDictionary dictionary];
        for (int i = 0; i < 4; i++) {
            back[[NSString stringWithFormat:@"colour%d", i]] = [t[i] newTextureViewWithPixelFormat:MTLPixelFormatR32Uint];
        }
        scene("shared-clear", pass, back, ^(id<MTLRenderCommandEncoder> e) {});
    }
    const struct { const char *name; NSString *function; } lists[] = {{"shared-listed", @"scene_listed"}, {"shared-halves", @"scene_listed_half"}};
    for (int k = 0; k < 2; k++) {
        id<MTLTexture> t = texture(rgbe, 1, read);
        id<MTLRenderPipelineState> p = pipeline(lists[k].function, &rgbe, 1, none, none, 1, nil);
        scene(lists[k].name, colourPass(@[t], MTLClearColorMake(1, 2, 3, 1)), @{@"colour0": [t newTextureViewWithPixelFormat:MTLPixelFormatR32Uint]},
              ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setFragmentBuffer:list offset:0 atIndex:0];
            [e setVertexBuffer:quad offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        });
    }
    id<MTLRenderPipelineState> plain = pipeline(@"scene_colour", &rgbe, 1, none, none, 1, nil);
    for (int k = 0; k < 2; k++) {
        id<MTLTexture> t = texture(rgbe, 1, read);
        scene(k == 0 ? "shared-bright" : "shared-dark", colourPass(@[t], MTLClearColorMake(0.7, 0.3, 0.1, 0.6)), @{@"colour0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:plain];
            [e setVertexBuffer:k == 0 ? tri : small offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
    // over what is there, twice: with alphas as factors, of which the attachment's is 1, and with operations that take the lesser and subtract
    void (^const blends[])(MTLRenderPipelineColorAttachmentDescriptor *) = {
        ^(MTLRenderPipelineColorAttachmentDescriptor *c) {
            c.sourceRGBBlendFactor = MTLBlendFactorDestinationAlpha;
            c.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        },
        ^(MTLRenderPipelineColorAttachmentDescriptor *c) {
            c.sourceRGBBlendFactor = MTLBlendFactorBlendColor;
            c.destinationRGBBlendFactor = MTLBlendFactorOne;
            c.rgbBlendOperation = MTLBlendOperationReverseSubtract;
        },
        ^(MTLRenderPipelineColorAttachmentDescriptor *c) {
            c.rgbBlendOperation = MTLBlendOperationMin;
        },
        ^(MTLRenderPipelineColorAttachmentDescriptor *c) { // leaves every word as it is
            c.sourceRGBBlendFactor = MTLBlendFactorZero;
            c.destinationRGBBlendFactor = MTLBlendFactorOne;
        },
    };
    static const char *const names[] = {"shared-over", "shared-minus", "shared-least", "shared-same"};
    for (int k = 0; k < 4; k++) {
        id<MTLTexture> t = made();
        void (^const blend)(MTLRenderPipelineColorAttachmentDescriptor *) = blends[k];
        id<MTLRenderPipelineState> p = pipeline(@"scene_listed", &rgbe, 1, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.colorAttachments[0].blendingEnabled = YES;
            blend(d.colorAttachments[0]);
        });
        MTLRenderPassDescriptor *pass = colourPass(@[t], MTLClearColorMake(0, 0, 0, 0));
        pass.colorAttachments[0].loadAction = MTLLoadActionLoad;
        scene(names[k], pass, @{@"colour0": k == 3 ? [t newTextureViewWithPixelFormat:MTLPixelFormatR32Uint] : t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setBlendColorRed:0.1f green:0.2f blue:0.3f alpha:0.8f];
            [e setFragmentBuffer:plainList offset:0 atIndex:0];
            [e setVertexBuffer:quad offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            [e setVertexBuffer:tri offset:0 atIndex:0]; // of the same list
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
    {   // the program reads the attachment itself
        id<MTLTexture> t = made();
        id<MTLRenderPipelineState> p = pipeline(@"scene_turned", &rgbe, 1, none, none, 1, nil);
        MTLRenderPassDescriptor *pass = colourPass(@[t], MTLClearColorMake(0, 0, 0, 0));
        pass.colorAttachments[0].loadAction = MTLLoadActionLoad;
        scene("shared-fetch", pass, @{@"colour0": [t newTextureViewWithPixelFormat:MTLPixelFormatR32Uint]}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
    {   // beside others, one of them blended, and one of its own kind that the pipeline does not write
        const MTLPixelFormat four[4] = {bgra, rgbe, MTLPixelFormatRGBA16Float, rgbe};
        id<MTLTexture> t[4] = {texture(bgra, 1, read), texture(rgbe, 1, read), texture(four[2], 1, read), made()};
        struct Vertex greys[3]; // the attachment's own is a half at least, for the same reason as above
        for (int i = 0; i < 3; i++) {
            greys[i] = kStageTriangle[i];
            greys[i].colour[1] = 0.5f + greys[i].colour[1];
        }
        id<MTLBuffer> v = vertices(greys, 3);
        id<MTLRenderPipelineState> p = pipeline(@"scene_four", four, 4, none, none, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.colorAttachments[0].blendingEnabled = YES;
            d.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOne;
            d.colorAttachments[3].writeMask = MTLColorWriteMaskNone;
        });
        MTLRenderPassDescriptor *pass = colourPass(@[t[0], t[1], t[2], t[3]], MTLClearColorMake(0.25, 0.5, 0.125, 1));
        pass.colorAttachments[3].loadAction = MTLLoadActionLoad;
        scene("shared-beside", pass, @{@"colour0": t[0], @"colour1": t[1], @"colour2": t[2], @"colour3": [t[3] newTextureViewWithPixelFormat:MTLPixelFormatR32Uint]},
              ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:v offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
    for (int k = 0; k < 2; k++) { // four samples, which the CPU mixes after the pass; blended too, where each has its own old colour
        id<MTLTexture> t = texture(rgbe, 1, read), m = texture(rgbe, 4, 0);
        id<MTLRenderPipelineState> first = pipeline(@"scene_colour", &rgbe, 1, none, none, 4, nil);
        id<MTLRenderPipelineState> p = pipeline(@"scene_listed", &rgbe, 1, none, none, 4, ^(MTLRenderPipelineDescriptor *d) {
            d.colorAttachments[0].blendingEnabled = YES;
            d.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        });
        MTLRenderPassDescriptor *pass = colourPass(@[m], MTLClearColorMake(0.75, 0.5, 0.25, 0.25));
        pass.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
        pass.colorAttachments[0].resolveTexture = t;
        scene(k == 0 ? "shared-mixed" : "shared-mixedover", pass, @{@"mixed0": t}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:first];
            [e setVertexBuffer:tri offset:0 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            if (k == 1) {
                [e setRenderPipelineState:p];
                [e setFragmentBuffer:plainList offset:0 atIndex:0];
                [e setVertexBuffer:quad offset:0 atIndex:0];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            }
        });
    }
}

/// Fragment functions that give a stencil value ([[stencil]]). What the stencil is in the end is drawn as a picture: red is its value, added up
/// from its eight bits, each a draw where the stencil has it.
static void stencilScenes(void)
{
    enum { kDrawn = 12 };
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm, none = MTLPixelFormatInvalid, both = MTLPixelFormatDepth32Float_Stencil8, alone = MTLPixelFormatStencil8;
    // (corners in 64ths of a pixel, and hardly an edge through the middle of one: earlyScenes)
    struct Vertex v[3 * (8 + kDrawn) + 4 + 3 * 5];
    for (int k = 0; k < 8 + 1; k++) { // all of the picture, for each bit; and once more in green
        for (int c = 0; c < 3; c++) {
            v[3 * k + c] = (struct Vertex){{c == 1 ? 3 : -1, c == 2 ? 3 : -1, 0.5078125f}, {k < 8 ? (float)(1 << k) / 255 : 0, k < 8 ? 0 : 1, 0, 0}};
        }
    }
    gRandom = 5;
    for (int k = 1; k < kDrawn; k++) { // triangles anywhere, one over the other
        const float z = (float)(1 + any(63)) / 64, red = (float)any(256) / 255, green = (float)any(200) / 255, w = (float)(32 + any(32)) / 64;
        for (int c = 0; c < 3; c++) {
            v[3 * (8 + k) + c] = (struct Vertex){{(float)any(64) / 32 - 1 + 5.0f / 2048, 1 - (float)any(64) / 32 - 11.0f / 2048, z}, {red, green, 0.25f, w}};
        }
    }
    const int strip = 3 * (8 + kDrawn);
    for (int k = 0; k < 4; k++) { // and a strip of two that lie over each other, and one with a hole for the next draws
        const float at[4][2] = {{-0.8f, -0.7f}, {0.7f, -0.6f}, {0.1f, 0.8f}, {-0.6f, -0.9f}};
        v[strip + k] = (struct Vertex){{at[k][0], at[k][1], 0.25f}, {(float)(40 + 60 * k) / 255, 0.5f, 0.25f, 1}};
    }
    for (int k = 0; k < 15; k++) {
        v[strip + 4 + k] = v[3 * 9 + k];
    }
    id<MTLBuffer> all = vertices(v, sizeof(v) / sizeof(v[0]));
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Uint width:kSize height:kSize mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> numbers = [gDevice newTextureWithDescriptor:d];
    uint8_t values[kSize * kSize];
    for (NSUInteger i = 0; i < sizeof(values); i++) {
        values[i] = noise(i, 3000);
    }
    [numbers replaceRegion:MTLRegionMake2D(0, 0, kSize, kSize) mipmapLevel:0 withBytes:values bytesPerRow:kSize];
    d.pixelFormat = MTLPixelFormatStencil8;
    d.storageMode = MTLStorageModePrivate;
    id<MTLTexture> stencils = [gDevice newTextureWithDescriptor:d];
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [c blitCommandEncoder];
    [blit copyFromBuffer:[gDevice newBufferWithBytes:values length:sizeof(values) options:0] sourceOffset:0 sourceBytesPerRow:kSize
           sourceBytesPerImage:sizeof(values) sourceSize:MTLSizeMake(kSize, kSize, 1) toTexture:stencils destinationSlice:0 destinationLevel:0
             destinationOrigin:MTLOriginMake(0, 0, 0)];
    [blit endEncoding];
    [c commit];
    [c waitUntilCompleted];

    id<MTLDepthStencilState> (^tests)(MTLCompareFunction, BOOL, MTLStencilDescriptor *, MTLStencilDescriptor *) =
        ^(MTLCompareFunction depth, BOOL writes, MTLStencilDescriptor *front, MTLStencilDescriptor *back) {
            MTLDepthStencilDescriptor *t = [MTLDepthStencilDescriptor new];
            t.depthCompareFunction = depth;
            t.depthWriteEnabled = writes;
            t.frontFaceStencil = front;
            t.backFaceStencil = back;
            return [gDevice newDepthStencilStateWithDescriptor:t];
        };
    MTLStencilDescriptor *(^face)(MTLCompareFunction, uint32_t, MTLStencilOperation, MTLStencilOperation) =
        ^(MTLCompareFunction function, uint32_t mask, MTLStencilOperation fails, MTLStencilOperation passes) {
            MTLStencilDescriptor *f = [MTLStencilDescriptor new];
            f.stencilCompareFunction = function;
            f.writeMask = mask;
            f.stencilFailureOperation = f.depthFailureOperation = fails;
            f.depthStencilPassOperation = passes;
            return f;
        };
    const MTLCompareFunction always = MTLCompareFunctionAlways;
    const MTLStencilOperation keep = MTLStencilOperationKeep, takes = MTLStencilOperationReplace;
    MTLStencilDescriptor *plain = face(always, 0xff, keep, takes);
    // draws into a stencil that begins as 0xa5 (and a depth of 0.75), and then what it is
    void (^drawn)(const char *, NSString *, MTLPixelFormat, NSUInteger, id<MTLDepthStencilState>, NSDictionary *, void (^)(id<MTLRenderCommandEncoder>)) =
        ^(const char *name, NSString *function, MTLPixelFormat format, NSUInteger samples, id<MTLDepthStencilState> state, NSDictionary *more,
          void (^draw)(id<MTLRenderCommandEncoder>)) {
            const MTLPixelFormat depth = format == both ? both : none;
            const BOOL colours = ![function isEqual:@"scene_stencil_copy"];
            id<MTLTexture> t = texture(bgra, 1, MTLTextureUsageShaderRead), many = samples == 4 ? texture(bgra, 4, 0) : t, zs = texture(format, samples, 0);
            id<MTLRenderPipelineState> p = pipeline(function, &bgra, 1, depth, format, samples, ^(MTLRenderPipelineDescriptor *p) {
                // red is for the stencil
                p.colorAttachments[0].writeMask = colours ? MTLColorWriteMaskGreen | MTLColorWriteMaskBlue : MTLColorWriteMaskNone;
            });
            id<MTLRenderPipelineState> adds = pipeline(@"scene_colour", &bgra, 1, depth, format, samples, ^(MTLRenderPipelineDescriptor *p) {
                p.colorAttachments[0].blendingEnabled = YES;
                p.colorAttachments[0].destinationRGBBlendFactor = p.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOne;
            });
            MTLRenderPassDescriptor *pass = colourPass(@[many], MTLClearColorMake(0, 0, 0, 1));
            if (samples == 4) {
                pass.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
                pass.colorAttachments[0].resolveTexture = t;
            }
            if (depth != none) {
                pass.depthAttachment.texture = zs;
                pass.depthAttachment.loadAction = MTLLoadActionClear;
                pass.depthAttachment.storeAction = MTLStoreActionDontCare;
                pass.depthAttachment.clearDepth = 0.75;
            }
            pass.stencilAttachment.texture = zs;
            pass.stencilAttachment.loadAction = MTLLoadActionClear;
            pass.stencilAttachment.storeAction = MTLStoreActionDontCare;
            pass.stencilAttachment.clearStencil = 0xa5;
            NSMutableDictionary *back = [NSMutableDictionary dictionaryWithObject:t forKey:samples == 4 ? @"resolved0" : @"colour0"];
            [back addEntriesFromDictionary:more];
            NSMutableArray *bits = [NSMutableArray array];
            for (uint32_t k = 0; k < 8; k++) {
                MTLStencilDescriptor *f = face(MTLCompareFunctionEqual, 0, keep, keep);
                f.readMask = 1u << k;
                [bits addObject:tests(always, NO, f, f)];
            }
            id<MTLDepthStencilState> behind = tests(MTLCompareFunctionLess, NO, nil, nil);
            scene(name, pass, back, ^(id<MTLRenderCommandEncoder> e) {
                [e setVertexBuffer:all offset:0 atIndex:0];
                [e setFragmentTexture:numbers atIndex:0];
                [e setRenderPipelineState:p];
                [e setDepthStencilState:state];
                [e setStencilReferenceValue:0x99]; // which the function's value is in the place of
                draw(e);
                [e setCullMode:MTLCullModeNone];
                [e setRenderPipelineState:adds];
                [e setStencilReferenceValue:0xff];
                for (NSUInteger k = 0; k < 8; k++) {
                    [e setDepthStencilState:bits[k]];
                    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:3 * k vertexCount:3];
                }
                if (depth != none) {
                    [e setDepthStencilState:behind];
                    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:3 * 8 vertexCount:3];
                }
            });
        };
    void (^whole)(id<MTLRenderCommandEncoder>) = ^(id<MTLRenderCommandEncoder> e) {
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    };
    drawn("stencilcopy", @"scene_stencil_copy", alone, 1, tests(always, NO, plain, plain), nil, ^(id<MTLRenderCommandEncoder> e) {
        [e setFragmentTexture:stencils atIndex:0];
        whole(e);
    });
    drawn("stencilcopy4", @"scene_stencil_copy", both, 4, tests(always, NO, plain, plain), nil, ^(id<MTLRenderCommandEncoder> e) {
        [e setFragmentTexture:stencils atIndex:0];
        for (NSUInteger k = 1; k < 4; k++) { // whose edges cover some samples of a pixel
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:3 * (8 + k) vertexCount:3];
        }
    });
    drawn("stencilsamples", @"scene_stencil_samples", both, 4, tests(always, NO, plain, plain), nil, whole);
    // a depth from the function too, tested with every comparison that lets some pixels through and written, in draws one over the other: what
    // fails the depth test counts
    const struct { const char *name; MTLCompareFunction function; NSUInteger samples; } depths[] = {
        {"stencildepth", MTLCompareFunctionAlways, 1}, {"stencildepthless", MTLCompareFunctionLess, 1}, {"stencildepthmore", MTLCompareFunctionGreaterEqual, 1},
        {"stencildepth4", MTLCompareFunctionLess, 4},
    };
    for (size_t k = 0; k < sizeof(depths) / sizeof(depths[0]); k++) {
        MTLStencilDescriptor *f = face(always, 0xff, MTLStencilOperationIncrementWrap, takes);
        drawn(depths[k].name, @"scene_stencil_depth", both, depths[k].samples, tests(depths[k].function, YES, f, f), nil, ^(id<MTLRenderCommandEncoder> e) {
            for (NSUInteger n = 1; n < 6; n++) {
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:3 * (8 + n) vertexCount:3];
            }
        });
    }
    // other masks for the front and the back, whose operations take the value elsewhere, in one draw of triangles over each other
    drawn("stencilmask", @"scene_stencil_colour", both, 1,
          tests(MTLCompareFunctionLess, YES, face(always, 0x5a, MTLStencilOperationInvert, takes), face(always, 0xe7, takes, MTLStencilOperationIncrementClamp)), nil,
          ^(id<MTLRenderCommandEncoder> e) {
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:3 * 9 vertexCount:3 * (kDrawn - 1)];
    });
    drawn("stencilnever", @"scene_stencil_colour", alone, 1, tests(always, NO, face(MTLCompareFunctionNever, 0x3c, takes, keep), plain), nil,
          ^(id<MTLRenderCommandEncoder> e) {
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:3 * 9 vertexCount:3 * 5];
    });
    drawn("stencilstrip", @"scene_stencil_colour", alone, 1, tests(always, NO, plain, face(always, 0x0f, keep, takes)), nil, ^(id<MTLRenderCommandEncoder> e) {
        [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:strip vertexCount:4];
    });
    uint16_t order[15];
    for (uint16_t k = 0; k < 15; k++) {
        order[k] = 14 - k;
    }
    id<MTLBuffer> indices = [gDevice newBufferWithBytes:order length:sizeof(order) options:0];
    drawn("stencilindices", @"scene_stencil_colour", alone, 4, tests(always, NO, plain, plain), nil, ^(id<MTLRenderCommandEncoder> e) {
        [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:12 indexType:MTLIndexTypeUInt16 indexBuffer:indices indexBufferOffset:6 instanceCount:1
                      baseVertex:strip + 4 baseInstance:0];
    });
    // one value for all pixels is compared too: it is less than what the stencil begins with, and not than itself
    MTLStencilDescriptor *less = face(MTLCompareFunctionLess, 0xff, MTLStencilOperationDecrementClamp, takes);
    drawn("stencilsame", @"scene_stencil_same", alone, 1, tests(always, NO, less, less), nil, ^(id<MTLRenderCommandEncoder> e) {
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:3 * 9 vertexCount:3 * 8];
    });
    // what the function writes into memory it writes once
    id<MTLBuffer> count = [gDevice newBufferWithLength:64 options:0], seen = [gDevice newBufferWithLength:4 * kSize * kSize options:0];
    for (NSUInteger i = 0; i < kSize * kSize; i++) {
        ((uint32_t *)seen.contents)[i] = 0x91000 + (uint32_t)i;
    }
    ((uint32_t *)count.contents)[1] = 0x91;
    drawn("stencilstores", @"scene_stencil_stores", both, 1, tests(MTLCompareFunctionLess, YES, plain, plain), @{@"buffer0": count, @"buffer1": seen},
          ^(id<MTLRenderCommandEncoder> e) {
        [e setFragmentBuffer:count offset:0 atIndex:0];
        [e setFragmentBuffer:seen offset:0 atIndex:1];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:3 * 9 vertexCount:3];
    });
}

/// Indices beyond the end of the vertices, behind which other numbers lie: zeros on the V3D, and this Mac's
/// GPU reads on (a question and not a test).
static void beyondScenes(void)
{
    MTLHeapDescriptor *h = [MTLHeapDescriptor new];
    h.type = MTLHeapTypePlacement;
    h.storageMode = MTLStorageModeShared;
    h.size = 65536;
    id<MTLHeap> heap = [gDevice newHeapWithDescriptor:h];
    id<MTLBuffer> few = [heap newBufferWithLength:5 * sizeof(struct Vertex) options:MTLResourceStorageModeShared offset:0];
    id<MTLBuffer> after = [heap newBufferWithLength:1024 options:MTLResourceStorageModeShared offset:512];
    float *numbers = after.contents;
    for (int k = 0; k < 256; k++) {
        numbers[k] = 100 + (float)k;
    }
    struct Vertex *v = few.contents;
    for (int k = 0; k < 5; k++) {
        v[k] = (struct Vertex){{exactly(-0.8f + 0.3f * (float)k, kSize), exactly(0.1f, kSize), 0.5f}, {1, (float)(k + 1) / 8, (float)(5 - k) / 8, 1}};
    }
    const uint16_t indices[] = {0, 1, 2, 3, 4, 4, 3, 2, 1, 0, 5, 6, 19, 20, 24, 30, 4, 0};
    id<MTLBuffer> i = [gDevice newBufferWithBytes:indices length:sizeof(indices) options:MTLResourceStorageModeShared], to = [gDevice newBufferWithLength:1024 options:MTLResourceStorageModeShared];
    MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm;
    id<MTLTexture> out = texture(bgra, 1, MTLTextureUsageShaderRead);
    id<MTLRenderPipelineState> p = pipeline(@"scene_colour", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, ^(MTLRenderPipelineDescriptor *r) {
        r.vertexFunction = [gLibrary newFunctionWithName:@"scene_keeps_vertices"];
    });
    scene("beyond", colourPass(@[out], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": out, @"vbuffer2": to}, ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:p];
        [e useResource:after usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
        [e setVertexBuffer:few offset:0 atIndex:0];
        [e setVertexBuffer:to offset:0 atIndex:2];
        [e drawIndexedPrimitives:MTLPrimitiveTypeLine indexCount:18 indexType:MTLIndexTypeUInt16 indexBuffer:i indexBufferOffset:0];
    });
    MTLStageInputOutputDescriptor *a = [MTLStageInputOutputDescriptor stageInputOutputDescriptor];
    a.attributes[0].format = MTLAttributeFormatFloat3;
    a.attributes[1].format = MTLAttributeFormatFloat4;
    a.attributes[1].offset = offsetof(struct Vertex, colour);
    a.layouts[0].stride = sizeof(struct Vertex);
    a.layouts[0].stepFunction = MTLStepFunctionThreadPositionInGridXIndexed;
    a.indexType = MTLIndexTypeUInt16;
    a.indexBufferIndex = 2;
    gAttributes = a;
    computeScene("beyondfetch", @"scene_keeps_fetched", @[few, [gDevice newBufferWithLength:1024 options:MTLResourceStorageModeShared], i], ^(id<MTLComputeCommandEncoder> e) {
        [e useResource:after usage:MTLResourceUsageRead];
        [e dispatchThreads:MTLSizeMake(18, 1, 1) threadsPerThreadgroup:MTLSizeMake(6, 1, 1)];
    });
    gAttributes = nil;
}

/* Where a fragment is said to be: the middle of its pixel, for each sample too, and in a pixel that is covered in part */
static void centreScenes(void)
{
    const struct { const char *name, *function; NSUInteger each; } kinds[] = {
        {"centreplain", "scene_centre_plain", 1}, {"centresamples", "scene_centre_samples", 4}, {"centreplace", "scene_centre_place", 4}};
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm;
    // corners on 64ths of a pixel, where the V3D puts them, and one with another w: of the places in pixels, the depth and w
    static const float at[3][4] = {{3.25f, 6.5f, 0.1f, 1}, {54.5f, 1.75f, 0.8f, 2}, {25.5f, 59.25f, 0.4f, 1}};
    float corners[3][4];
    for (int i = 0; i < 3; i++) {
        const float w = at[i][3];
        const float place[4] = {(at[i][0] / 32 - 1) * w, (1 - at[i][1] / 32) * w, at[i][2] * w, w};
        memcpy(corners[i], place, sizeof(place));
    }
    id<MTLBuffer> places = [gDevice newBufferWithBytes:corners length:sizeof(corners) options:MTLResourceStorageModeShared];
    for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); k++) {
        id<MTLBuffer> to = [gDevice newBufferWithLength:64 * 64 * 16 * kinds[k].each options:MTLResourceStorageModeShared];
        id<MTLTexture> out = texture(bgra, 4, MTLTextureUsageShaderRead);
        id<MTLRenderPipelineState> p = pipeline(@(kinds[k].function), &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 4, ^(MTLRenderPipelineDescriptor *r) {
            r.vertexFunction = [gLibrary newFunctionWithName:@"scene_centre"];
            r.vertexDescriptor = nil;
        });
        scene(kinds[k].name, colourPass(@[out], MTLClearColorMake(0, 0, 0, 1)), @{@"buffer1": to}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:places offset:0 atIndex:0];
            [e setFragmentBuffer:to offset:0 atIndex:1];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
        if (gFolder != NULL) { // the depth and w to four digits
            [@"f 0.0001" writeToFile:[NSString stringWithFormat:@"%s/%s.buffer1.raw.numbers", gFolder, kinds[k].name] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        }
    }
}

/* Points up to the largest that Metal has, 511 pixels, and those for which a function asks for more */
static void sizeScenes(void)
{
    const float sizes[] = {1.5f, 7, 63.5f, 100, 510.5f, 511, 511.75f, 1024, 5000, INFINITY, 0, 1}; // (below 1 the V3D always draws a pixel, and below 0 Metal says nothing)
    const MTLPixelFormat format = MTLPixelFormatRGBA16Float;
    id<MTLRenderPipelineState> p = pipeline(@"scene_sized_place", &format, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, ^(MTLRenderPipelineDescriptor *r) {
        r.vertexFunction = [gLibrary newFunctionWithName:@"scene_sized"];
        r.vertexDescriptor = nil;
        r.inputPrimitiveTopology = MTLPrimitiveTopologyClassPoint;
    });
    for (size_t k = 0; k < sizeof(sizes) / sizeof(sizes[0]); k++) {
        char name[32];
        snprintf(name, sizeof(name), "size%zu", k);
        const float size = sizes[k];
        id<MTLTexture> out = texture(format, 1, MTLTextureUsageShaderRead);
        scene(name, colourPass(@[out], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": out}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBytes:&size length:4 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypePoint vertexStart:0 vertexCount:1];
        });
    }
}

/* Viewports of up to 8190 pixels (from 8192 on a draw is left out: tools/calls.m) of which the picture shows a part: to the left, above, and on both sides, with and without an edge in it */
static void viewScenes(void)
{
    const MTLPixelFormat format = MTLPixelFormatRGBA16Float;
    const struct Vertex corners[4] = {{{-1, 1, 0.5f}, {0, 0, 0.25f, 1}}, {{-1, -1, 0.5f}, {0, 1, 0.5f, 1}}, {{1, 1, 0.5f}, {1, 0, 0.75f, 1}}, {{1, -1, 0.5f}, {1, 1, 1, 1}}};
    const double lengths[] = {4096, 7680, 8190};
    id<MTLRenderPipelineState> p = pipeline(@"scene_colour", &format, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
    id<MTLBuffer> v = vertices(corners, 4);
    for (size_t k = 0; k < sizeof(lengths) / sizeof(lengths[0]); k++) {
        for (int way = 0; way < 4; way++) {
            const double length = lengths[k], from = way < 2 ? -length * 0.75 : 32 - length; // the picture is in the last quarter, or past the middle
            char name[32];
            snprintf(name, sizeof(name), "view%.0f%c", length, "xyvw"[way]);
            id<MTLTexture> out = texture(format, 1, MTLTextureUsageShaderRead);
            scene(name, colourPass(@[out], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": out}, ^(id<MTLRenderCommandEncoder> e) {
                [e setRenderPipelineState:p];
                [e setVertexBuffer:v offset:0 atIndex:0];
                [e setViewport:(way & 1) ? (MTLViewport){0, from, kSize, length, 0, 1} : (MTLViewport){from, 0, length, kSize, 0, 1}];
                [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
            });
        }
    }
}

/// Draws whose vertex function chooses among viewports that lie one over the other: what comes last to a pixel is what the draw has last, whichever
/// viewport it went through. For tools/drawjobs.py
static void overlapScenes(void)
{
    enum { kCrossing, kAlike, kApart };
    static const struct { const char *name; int ports; uint32_t each; NSUInteger count, instances, indexBytes; MTLPrimitiveType type; MTLCompareFunction depth; NSUInteger views; } ones[] = {
        {"overlaplist", kCrossing, 3, 60, 1, 0, MTLPrimitiveTypeTriangle, MTLCompareFunctionAlways, 0},
        {"overlapinstances", kCrossing, 3, 9, 7, 0, MTLPrimitiveTypeTriangle, MTLCompareFunctionAlways, 0},
        {"overlapindex16", kCrossing, 3, 48, 2, 2, MTLPrimitiveTypeTriangle, MTLCompareFunctionAlways, 0},
        {"overlapindex32", kCrossing, 3, 48, 1, 4, MTLPrimitiveTypeTriangle, MTLCompareFunctionAlways, 0},
        {"overlapstrip", kCrossing, 0, 9, 6, 0, MTLPrimitiveTypeTriangleStrip, MTLCompareFunctionAlways, 0},
        {"overlapdepth", kCrossing, 3, 60, 1, 0, MTLPrimitiveTypeTriangle, MTLCompareFunctionLess, 0}, // some have one depth: the first of these stays
        {"overlapalike", kAlike, 3, 1200, 1, 0, MTLPrimitiveTypeTriangle, MTLCompareFunctionAlways, 0},
        {"overlapapart", kApart, 3, 1200, 1, 0, MTLPrimitiveTypeTriangle, MTLCompareFunctionAlways, 0},
        {"overlapviews", kCrossing, 0, 12, 1, 0, MTLPrimitiveTypeTriangle, MTLCompareFunctionAlways, 2},
    };
    const MTLPixelFormat colours[1] = {MTLPixelFormatBGRA8Unorm};
    static const MTLViewport ports[3][3] = {{{0, 0, 96, 96, 0, 1}, {40, 8, 88, 100, 0, 1}, {16, 32, 100, 96, 0, 1}},
                                     {{8, 8, 112, 112, 0, 1}, {8, 8, 112, 112, 0, 1}, {8, 8, 112, 112, 0, 1}},
                                     {{0, 0, 64, 64, 0, 1}, {64, 0, 64, 64, 0, 1}, {0, 64, 128, 64, 0, 1}}};
    for (size_t k = 0; k < sizeof(ones) / sizeof(ones[0]); k++) {
        const __typeof__(ones[0]) *one = &ones[k];
        id<MTLRenderPipelineState> state = pipeline(@"scene_colour", colours, 1, MTLPixelFormatDepth32Float, MTLPixelFormatInvalid, 1, ^(MTLRenderPipelineDescriptor *d) {
            d.vertexFunction = [gLibrary newFunctionWithName:one->views != 0 ? @"stage_overlaps_views" : @"stage_overlaps"];
            d.vertexDescriptor = nil;
            d.inputPrimitiveTopology = MTLPrimitiveTopologyClassTriangle;
            d.maxVertexAmplificationCount = MAX(one->views, (NSUInteger)1);
        });
        MTLDepthStencilDescriptor *z = [MTLDepthStencilDescriptor new];
        z.depthCompareFunction = one->depth;
        z.depthWriteEnabled = YES;
        id<MTLDepthStencilState> depth = [gDevice newDepthStencilStateWithDescriptor:z];
        // the triangles backwards, and 3 behind the base vertex
        id<MTLBuffer> list = [gDevice newBufferWithLength:4 * 64 options:MTLResourceStorageModeShared];
        for (uint32_t i = 0; i < one->count && one->indexBytes != 0; i++) {
            const uint32_t index = (uint32_t)one->count - 3 - i / 3 * 3 + i % 3;
            memcpy((uint8_t *)list.contents + one->indexBytes * (i + 2), &index, one->indexBytes);
        }
        patchPass(one->name, 1, ^(id<MTLRenderCommandEncoder> e) {
            const uint32_t overlap[2] = {3, one->each};
            [e setRenderPipelineState:state];
            [e setDepthStencilState:depth];
            [e setVertexBytes:overlap length:sizeof(overlap) atIndex:1];
            [e setViewports:ports[one->ports] count:3];
            [e setCullMode:one->type == MTLPrimitiveTypeTriangleStrip ? MTLCullModeBack : MTLCullModeNone];
            if (one->views != 0) {
                const MTLVertexAmplificationViewMapping views[2] = {{1, 0}, {0, 0}};
                [e setVertexAmplificationCount:one->views viewMappings:views];
            }
            if (one->indexBytes != 0) {
                [e drawIndexedPrimitives:one->type indexCount:one->count indexType:one->indexBytes == 2 ? MTLIndexTypeUInt16 : MTLIndexTypeUInt32 indexBuffer:list
                       indexBufferOffset:2 * one->indexBytes instanceCount:one->instances baseVertex:3 baseInstance:1];
            } else {
                [e drawPrimitives:one->type vertexStart:6 vertexCount:one->count instanceCount:one->instances baseInstance:2];
            }
        });
    }
}

/// A pipeline whose draws may be in a list of commands: its vertices as attributes, or taken from the buffer by their numbers and the instance's
static id<MTLRenderPipelineState> listedPipeline(BOOL taken)
{
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm;
    return pipeline(@"scene_colour", &bgra, 1, MTLPixelFormatDepth32Float, MTLPixelFormatInvalid, 1, ^(MTLRenderPipelineDescriptor *d) {
        d.supportIndirectCommandBuffers = YES;
        if (taken) {
            d.vertexFunction = [gLibrary newFunctionWithName:@"scene_commanded"];
            d.vertexDescriptor = nil;
        }
    });
}

static id<MTLIndirectCommandBuffer> listOf(MTLIndirectCommandType types, NSUInteger count, BOOL pipelines, BOOL buffers)
{
    MTLIndirectCommandBufferDescriptor *d = [MTLIndirectCommandBufferDescriptor new];
    d.commandTypes = types;
    d.inheritPipelineState = !pipelines;
    d.inheritBuffers = !buffers;
    d.maxVertexBufferBindCount = d.maxKernelBufferBindCount = buffers ? 2 : 0;
    d.maxFragmentBufferBindCount = 0;
    if ((types & (MTLIndirectCommandTypeConcurrentDispatch | MTLIndirectCommandTypeConcurrentDispatchThreads)) != 0) {
        d.maxKernelThreadgroupMemoryBindCount = 1;
    }
    id<MTLIndirectCommandBuffer> list = [gDevice newIndirectCommandBufferWithDescriptor:d maxCommandCount:count options:MTLResourceStorageModeShared];
    if (list == nil) {
        printf("scenes: FAILED: no list of %lu commands\n", (unsigned long)count);
        gFailures++;
    }
    return list;
}

/// Lists of draws made by the processor: with the encoder's pipeline and buffers or their own, copied, reset, with their range in a buffer, changed after they
/// were encoded, and of thousands. (In the parts of a parallel encoder this Mac's GPU ends with a fault: tools/calls.m has those.)
static void listScenes(void)
{
    enum { kTriangles = 60, kListed = 14, kMany = 3000 };
    struct Vertex corners[3 * kTriangles];
    for (int i = 0; i < 3 * kTriangles; i++) {
        const int t = i / 3, k = i % 3;
        const float x = noise(t, 11) / 160.0f - 0.9f, y = noise(t, 12) / 160.0f - 0.9f, z = noise(t, 13) / 260.0f;
        corners[i] = (struct Vertex){{x + (k == 1 ? 0.3f : 0), y + (k == 2 ? 0.35f : 0), z},
                                     {noise(i, 14) / 255.0f, noise(i, 15) / 255.0f, noise(i, 16) / 255.0f, 1}};
    }
    id<MTLBuffer> all = vertices(corners, 3 * kTriangles), others = vertices(corners + 60, 120); // (the last index is 104)
    const float steps[2][64] = {{0.11f, 0.07f}, {-0.09f, 0.12f}};
    id<MTLBuffer> step = [gDevice newBufferWithBytes:steps length:sizeof(steps) options:MTLResourceStorageModeShared];
    uint16_t backwards[90];
    for (int i = 0; i < 90; i++) {
        backwards[i] = (uint16_t)(87 - i / 3 * 3 + i % 3);
    }
    id<MTLBuffer> indices = [gDevice newBufferWithBytes:backwards length:sizeof(backwards) options:MTLResourceStorageModeShared];
    id<MTLRenderPipelineState> const states[2] = {listedPipeline(NO), listedPipeline(YES)};
    if (states[0] == nil || states[1] == nil) {
        return;
    }
    id<MTLRenderPipelineState> const plain = states[0], taken = states[1];
    // the draws at the places `first` and after, some of which stay empty
    void (^write)(id<MTLIndirectCommandBuffer>, NSUInteger, NSUInteger, BOOL, BOOL) =
        ^(id<MTLIndirectCommandBuffer> list, NSUInteger first, NSUInteger count, BOOL pipelines, BOOL buffers) {
        for (NSUInteger i = first; i < first + count; i++) {
            if (i % 5 == 3) {
                continue;
            }
            id<MTLIndirectRenderCommand> c = [list indirectRenderCommandAtIndex:i];
            if (pipelines) {
                [c setRenderPipelineState:i % 3 == 0 ? plain : taken];
            }
            if (buffers) {
                [c setVertexBuffer:i % 4 == 1 ? others : all offset:i % 2 * 3 * sizeof(struct Vertex) atIndex:0];
                [c setVertexBuffer:step offset:i % 2 * sizeof(steps[0]) atIndex:1];
            }
            if (i % 2 == 0) {
                [c drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:3 * (i % 9) vertexCount:3 + 3 * (i % 3) instanceCount:1 + i % 3 baseInstance:i % 4];
            } else {
                [c drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:3 + 3 * (i % 4) indexType:MTLIndexTypeUInt16 indexBuffer:indices
                       indexBufferOffset:6 * (i % 16) instanceCount:1 + i % 2 baseVertex:(NSInteger)(3 * (i % 5)) baseInstance:i % 3];
            }
        }
    };
    const MTLIndirectCommandType draws = MTLIndirectCommandTypeDraw | MTLIndirectCommandTypeDrawIndexed;
    // what the encoder has of its own, before the list and after it
    void (^begin)(id<MTLRenderCommandEncoder>) = ^(id<MTLRenderCommandEncoder> e) {
        MTLDepthStencilDescriptor *z = [MTLDepthStencilDescriptor new];
        z.depthCompareFunction = MTLCompareFunctionLess;
        z.depthWriteEnabled = YES;
        [e setDepthStencilState:[gDevice newDepthStencilStateWithDescriptor:z]];
        [e setRenderPipelineState:taken];
        [e setVertexBuffer:all offset:0 atIndex:0];
        [e setVertexBuffer:step offset:0 atIndex:1];
        [e useResource:all usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
        [e useResource:others usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
        [e useResource:step usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
        [e useResource:indices usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:150 vertexCount:6];
    };
    static const char *const names[] = {"listown", "listpipelines", "listbuffers", "listinherits"};
    for (int k = 0; k < 4; k++) {
        const BOOL pipelines = k < 2, buffers = k % 2 == 0;
        id<MTLIndirectCommandBuffer> list = listOf(draws, kListed, pipelines, buffers);
        write(list, 0, kListed, pipelines, buffers);
        patchPass(names[k], 1, ^(id<MTLRenderCommandEncoder> e) {
            begin(e);
            [e setScissorRect:(MTLScissorRect){10, 4, 100, 110}];
            [e executeCommandsInBuffer:list withRange:NSMakeRange(0, 6)];
            [e setScissorRect:(MTLScissorRect){0, 0, kPatchSide, kPatchSide}];
            [e setVertexBufferOffset:sizeof(steps[0]) atIndex:1];
            [e executeCommandsInBuffer:list withRange:NSMakeRange(6, kListed - 6)];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:165 vertexCount:6]; // with what the encoder has, not what the list had
        });
    }
    {   // an earlier encoder of the command buffer fills the list from another, over what it had, resets a part, and writes the range
        id<MTLIndirectCommandBuffer> from = listOf(draws, kListed, YES, YES), list = listOf(draws, kListed, YES, YES);
        write(from, 0, kListed, YES, YES);
        write(list, 8, 6, YES, YES);
        const MTLIndirectCommandBufferExecutionRange said[2] = {{99, 99}, {1, 11}};
        id<MTLBuffer> range = [gDevice newBufferWithLength:64 options:MTLResourceStorageModeShared];
        id<MTLBuffer> source = [gDevice newBufferWithBytes:said length:sizeof(said) options:MTLResourceStorageModeShared];
        void (^before)(id<MTLCommandBuffer>) = ^(id<MTLCommandBuffer> commands) {
            id<MTLBlitCommandEncoder> b = [commands blitCommandEncoder];
            [b copyIndirectCommandBuffer:from sourceRange:NSMakeRange(4, 8) destination:list destinationIndex:1];
            [b resetCommandsInBuffer:list withRange:NSMakeRange(9, 2)];
            [b optimizeIndirectCommandBuffer:list withRange:NSMakeRange(0, kListed)];
            [b copyFromBuffer:source sourceOffset:sizeof(said[0]) toBuffer:range destinationOffset:32 size:sizeof(said[0])];
            [b endEncoding];
        };
        gBefore = before;
        patchPass("listcopied", 1, ^(id<MTLRenderCommandEncoder> e) {
            begin(e);
            [e executeCommandsInBuffer:list withRange:NSMakeRange(0, kListed)];
        });
        write(list, 0, kListed, YES, YES);
        patchPass("listcounted", 1, ^(id<MTLRenderCommandEncoder> e) {
            begin(e);
            [e executeCommandsInBuffer:list indirectBuffer:range indirectBufferOffset:32];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:165 vertexCount:6];
        });
        gBefore = nil;
    }
    {   // the program writes some of it and resets some after the encoding, before the commit
        id<MTLIndirectCommandBuffer> list = listOf(draws, kListed, YES, YES);
        write(list, 0, 7, YES, YES);
        patchPass("listchanged", 1, ^(id<MTLRenderCommandEncoder> e) {
            begin(e);
            [e executeCommandsInBuffer:list withRange:NSMakeRange(0, kListed)];
            write(list, 7, kListed - 7, YES, YES);
            [list resetWithRange:NSMakeRange(1, 2)];
            [[list indirectRenderCommandAtIndex:4] reset];
        });
    }
    {   // so many that the list of the binner has several pieces
        struct Vertex *small = calloc(3 * kMany, sizeof(*small));
        for (int i = 0; i < 3 * kMany; i++) {
            const int t = i / 3, k = i % 3;
            const float x = (float)(t % 60) / 30 - 1, y = (float)(t / 60) / 25 - 1;
            small[i] = (struct Vertex){{x + (k == 1 ? 0.05f : 0), y + (k == 2 ? 0.06f : 0), 0.5f - (float)t / 10000}, {noise(t, 21) / 255.0f, noise(t, 22) / 255.0f, 0.5f, 1}};
        }
        id<MTLBuffer> buffer = vertices(small, 3 * kMany);
        free(small);
        id<MTLIndirectCommandBuffer> list = listOf(MTLIndirectCommandTypeDraw, kMany, YES, YES);
        for (NSUInteger i = 0; i < kMany; i++) {
            id<MTLIndirectRenderCommand> c = [list indirectRenderCommandAtIndex:i];
            [c setRenderPipelineState:states[i / 7 % 2]];
            [c setVertexBuffer:buffer offset:3 * i * sizeof(struct Vertex) atIndex:0];
            [c setVertexBuffer:step offset:0 atIndex:1];
            [c drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:1 baseInstance:0];
        }
        patchPass("listmany", 1, ^(id<MTLRenderCommandEncoder> e) {
            begin(e);
            [e useResource:buffer usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
            [e executeCommandsInBuffer:list withRange:NSMakeRange(0, kMany)];
        });
    }
}

/// Lists of dispatches. Each dispatch is a job and has a scene's name, with the buffer that it writes; it reads what the one before it wrote.
static void listedKernelScenes(void)
{
    enum { kSteps = 5 };
    NSError *error = nil;
    id<MTLComputePipelineState> states[2] = {nil, nil};
    for (int i = 0; i < 2; i++) {
        MTLComputePipelineDescriptor *d = [MTLComputePipelineDescriptor new];
        d.computeFunction = [gLibrary newFunctionWithName:i == 0 ? @"scene_commanded_kernel" : @"scene_commanded_other"];
        d.supportIndirectCommandBuffers = YES;
        states[i] = [gDevice newComputePipelineStateWithDescriptor:d options:MTLPipelineOptionNone reflection:nil error:&error];
    }
    static const struct { NSUInteger wide, high, groupWide, groupHigh; } sizes[kSteps] = {{4, 2, 8, 4}, {64, 4, 32, 2}, {3, 1, 16, 1}, {100, 2, 8, 2}, {8, 8, 4, 1}};
    for (int way = 0; way < 4; way++) {
        const BOOL pipelines = way != 1, own = way != 2, ranged = way == 3; // way 2: the encoder's buffers, so one dispatch for each list
        id<MTLIndirectCommandBuffer> list = listOf(MTLIndirectCommandTypeConcurrentDispatch | MTLIndirectCommandTypeConcurrentDispatchThreads, 2 * kSteps, pipelines, own);
        if (list == nil || states[0] == nil || states[1] == nil) {
            printf("scenes: FAILED: no lists of dispatches: %s\n", error.localizedDescription.UTF8String);
            gFailures++;
            return;
        }
        NSMutableArray<id<MTLBuffer>> *buffers = [NSMutableArray arrayWithObject:zeros(1024)];
        for (int i = 0; i < 256; i++) {
            ((uint32_t *)buffers[0].contents)[i] = noise(i, 31 + (NSUInteger)way) * 257;
        }
        for (int i = 0; i < kSteps; i++) {
            [buffers addObject:zeros(1024)];
            id<MTLIndirectComputeCommand> c = [list indirectComputeCommandAtIndex:(NSUInteger)(2 * i + 1)]; // between them others that do nothing
            const BOOL other = pipelines && i % 2 == 1;
            if (pipelines) {
                [c setComputePipelineState:states[other]];
            }
            if (own) {
                [c setKernelBuffer:buffers[i + 1] offset:0 atIndex:0];
                [c setKernelBuffer:buffers[i] offset:0 atIndex:1];
            }
            [c setThreadgroupMemoryLength:sizes[i].groupWide * sizes[i].groupHigh * 4 atIndex:0];
            [c setBarrier];
            const MTLSize size = MTLSizeMake(sizes[i].wide, sizes[i].high, 1), group = MTLSizeMake(sizes[i].groupWide, sizes[i].groupHigh, 1);
            if (sizes[i].wide >= sizes[i].groupWide * 2) {
                [c concurrentDispatchThreads:size threadsPerThreadgroup:group];
            } else {
                [c concurrentDispatchThreadgroups:size threadsPerThreadgroup:group];
            }
            fprintf(gList, "compute list%d%c\n", way, 'a' + i);
        }
        fflush(gList);
        id<MTLCommandBuffer> commands = [gQueue commandBuffer];
        id<MTLBuffer> range = zeros(16);
        if (ranged) {
            const MTLIndirectCommandBufferExecutionRange said = {1, 2 * kSteps - 1};
            id<MTLBlitCommandEncoder> b = [commands blitCommandEncoder];
            [b copyFromBuffer:[gDevice newBufferWithBytes:&said length:sizeof(said) options:MTLResourceStorageModeShared] sourceOffset:0 toBuffer:range destinationOffset:8 size:8];
            [b endEncoding];
        }
        id<MTLComputeCommandEncoder> e = [commands computeCommandEncoder];
        if (!pipelines) {
            [e setComputePipelineState:states[0]];
        }
        for (id<MTLBuffer> buffer in buffers) {
            [e useResource:buffer usage:MTLResourceUsageRead | MTLResourceUsageWrite];
        }
        for (int i = 0; i < (own ? 1 : kSteps); i++) {
            if (!own) {
                [e setBuffer:buffers[i + 1] offset:0 atIndex:0];
                [e setBuffer:buffers[i] offset:0 atIndex:1];
                [e executeCommandsInBuffer:list withRange:NSMakeRange((NSUInteger)(2 * i), 2)];
            } else if (ranged) {
                [e executeCommandsInBuffer:list indirectBuffer:range indirectBufferOffset:8];
            } else {
                [e executeCommandsInBuffer:list withRange:NSMakeRange(0, 2 * kSteps)];
            }
        }
        [e endEncoding];
        [commands commit];
        [commands waitUntilCompleted];
        if (gSystem && commands.error != nil) {
            printf("scenes: list%d: FAILED: %s\n", way, commands.error.localizedDescription.UTF8String);
            gFailures++;
            continue;
        }
        for (int i = 0; i < kSteps && gSystem; i++) {
            [[NSData dataWithBytes:buffers[i + 1].contents length:1024] writeToFile:[NSString stringWithFormat:@"%s/list%d%c.buffer0.raw", gFolder, way, 'a' + i] atomically:YES];
        }
        printf("scenes: list%d: %s\n", way, gSystem ? "done" : "jobs");
    }
    // commands whose image blocks have each their own size, which is neither that of the encoder before the list nor that after it
    static const struct { NSUInteger wide, high, groupWide, groupHigh; } blocks[] = {{16, 16, 8, 8}, {4, 32, 4, 16}, {5, 7, 4, 4}, {32, 4, 32, 2}};
    enum { kBlocks = sizeof(blocks) / sizeof(blocks[0]) };
    MTLComputePipelineDescriptor *d = [MTLComputePipelineDescriptor new];
    d.computeFunction = [gLibrary newFunctionWithName:@"scene_commanded_block"];
    d.supportIndirectCommandBuffers = YES;
    id<MTLComputePipelineState> state = [gDevice newComputePipelineStateWithDescriptor:d options:MTLPipelineOptionNone reflection:nil error:&error];
    id<MTLIndirectCommandBuffer> list = listOf(MTLIndirectCommandTypeConcurrentDispatch, kBlocks, YES, YES);
    if (list == nil || state == nil) {
        printf("scenes: FAILED: no list of dispatches with image blocks: %s\n", error.localizedDescription.UTF8String);
        gFailures++;
        return;
    }
    NSMutableArray<id<MTLBuffer>> *buffers = [NSMutableArray arrayWithObject:zeros(1024)];
    for (int i = 0; i < 256; i++) {
        ((uint32_t *)buffers[0].contents)[i] = noise(i, 41);
    }
    for (NSUInteger i = 0; i < kBlocks; i++) {
        [buffers addObject:zeros(1024)];
        id<MTLIndirectComputeCommand> c = [list indirectComputeCommandAtIndex:i];
        [c setComputePipelineState:state];
        [c setKernelBuffer:buffers[i + 1] offset:0 atIndex:0];
        [c setKernelBuffer:buffers[i] offset:0 atIndex:1];
        [c setImageblockWidth:blocks[i].wide height:blocks[i].high];
        [c setBarrier];
        [c concurrentDispatchThreadgroups:MTLSizeMake(2, 2, 1) threadsPerThreadgroup:MTLSizeMake(blocks[i].groupWide, blocks[i].groupHigh, 1)];
        fprintf(gList, "compute listblocks%c\n", 'a' + (int)i);
    }
    fflush(gList);
    id<MTLCommandBuffer> commands = [gQueue commandBuffer];
    id<MTLComputeCommandEncoder> e = [commands computeCommandEncoder];
    for (id<MTLBuffer> buffer in buffers) {
        [e useResource:buffer usage:MTLResourceUsageRead | MTLResourceUsageWrite];
    }
    [e setImageblockWidth:8 height:8];
    [e executeCommandsInBuffer:list withRange:NSMakeRange(0, kBlocks)];
    [e setImageblockWidth:32 height:32];
    [e endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
    if (gSystem && commands.error != nil) {
        printf("scenes: listblocks: FAILED: %s\n", commands.error.localizedDescription.UTF8String);
        gFailures++;
    }
    for (NSUInteger i = 0; i < kBlocks && gSystem; i++) {
        [[NSData dataWithBytes:buffers[i + 1].contents length:1024] writeToFile:[NSString stringWithFormat:@"%s/listblocks%c.buffer0.raw", gFolder, 'a' + (int)i] atomically:YES];
    }
}

/* What Apple's OpenGL asks of a pass: depths from -w on, and a point's own y from below. `gl` alone turns it on; the same without it is beside it */
static void openGLScenes(void)
{
    const MTLPixelFormat format = MTLPixelFormatRGBA16Float;
    const struct Vertex corners[3] = {{{-0.9f, -0.9f, -1.5f}, {1, 0, 0, 1}}, {{0.9f, -0.8f, 0.4f}, {0, 1, 0, 1}}, {{0, 0.9f, 1.3f}, {0, 0, 1, 1}}};
    const double ranges[4][2] = {{0, 1}, {0.5, 1}, {1, 0.5}, {0.25, 0.75}};
    id<MTLRenderPipelineState> p = pipeline(@"scene_colour", &format, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
    id<MTLBuffer> v = vertices(corners, 3);
    for (int gl = 0; gl < 2; gl++) {
        for (int k = 0; k < 8; k++) {
            char name[32];
            snprintf(name, sizeof(name), "%s%d%s", gl ? "behind" : "before", k % 4, k < 4 ? "" : "clamp");
            id<MTLTexture> out = texture(format, 1, MTLTextureUsageShaderRead);
            MTLRenderPassDescriptor *pass = colourPass(@[out], MTLClearColorMake(0, 0, 0, 1));
            [(id)pass setOpenGLModeEnabled:gl];
            const double near = ranges[k % 4][0], far = ranges[k % 4][1];
            scene(name, pass, @{@"colour0": out}, ^(id<MTLRenderCommandEncoder> e) {
                [e setRenderPipelineState:p];
                [e setVertexBuffer:v offset:0 atIndex:0];
                [e setDepthClipMode:k < 4 ? MTLDepthClipModeClip : MTLDepthClipModeClamp];
                [e setViewport:(MTLViewport){0, 0, kSize, kSize, near, far}];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            });
        }
        id<MTLRenderPipelineState> points = pipeline(@"scene_sized_place", &format, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, ^(MTLRenderPipelineDescriptor *r) {
            r.vertexFunction = [gLibrary newFunctionWithName:@"scene_sized"];
            r.vertexDescriptor = nil;
            r.inputPrimitiveTopology = MTLPrimitiveTopologyClassPoint;
            [(id)r setOpenGLModeEnabled:gl];
        });
        id<MTLTexture> out = texture(format, 1, MTLTextureUsageShaderRead);
        MTLRenderPassDescriptor *pass = colourPass(@[out], MTLClearColorMake(0, 0, 0, 1));
        [(id)pass setOpenGLModeEnabled:gl];
        [(id)pass setPointCoordYFlipEnabled:gl];
        scene(gl ? "pointbelow" : "pointabove", pass, @{@"colour0": out}, ^(id<MTLRenderCommandEncoder> e) {
            const float size = 40;
            [e setRenderPipelineState:points];
            [e setVertexBytes:&size length:4 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypePoint vertexStart:0 vertexCount:1];
        });
    }
}

/* A texture sampled beside its place, by a number that a function works out: each of the 16 ways in each direction */
static void shiftScenes(void)
{
    const struct { const char *name, *function; MTLTextureType type; MTLSamplerAddressMode mode; MTLSamplerMinMagFilter filter; float at[4]; } kinds[] = {
        {"shiftdeep", "scene_shifts_deep", MTLTextureType3D, MTLSamplerAddressModeRepeat, MTLSamplerMinMagFilterNearest, {0.53125f, 0.53125f, 0.53125f, 0}},
        {"shiftdeepborder", "scene_shifts_deep", MTLTextureType3D, MTLSamplerAddressModeClampToBorderColor, MTLSamplerMinMagFilterLinear, {0.5f, 0.375f, 0.625f, 0}},
        {"shiftdeepedge", "scene_shifts_deep", MTLTextureType3D, MTLSamplerAddressModeMirrorRepeat, MTLSamplerMinMagFilterNearest, {0.5625f, 0.5625f, 0.5625f, 1}},
        {"shiftdeepknown", "scene_shifts_deep_known", MTLTextureType3D, MTLSamplerAddressModeRepeat, MTLSamplerMinMagFilterNearest, {0.53125f, 0.53125f, 0.53125f, 0}},
        {"shiftflat", "scene_shifts_flat", MTLTextureType2D, MTLSamplerAddressModeRepeat, MTLSamplerMinMagFilterNearest, {0.53125f, 0.53125f, 0, 0}},
        {"shiftlayers", "scene_shifts_layers", MTLTextureType2DArray, MTLSamplerAddressModeRepeat, MTLSamplerMinMagFilterNearest, {0.53125f, 0.53125f, 0, 0}}};
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm;
    const struct Vertex all[3] = {{{-1, 3, 0.5f}, {1, 1, 1, 1}}, {{-1, -1, 0.5f}, {1, 1, 1, 1}}, {{3, -1, 0.5f}, {1, 1, 1, 1}}};
    id<MTLBuffer> whole = vertices(all, 3);
    for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); k++) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor new];
        d.textureType = kinds[k].type;
        d.pixelFormat = MTLPixelFormatRGBA8Unorm;
        d.width = d.height = 16;
        d.depth = kinds[k].type == MTLTextureType3D ? 16 : 1;
        d.arrayLength = kinds[k].type == MTLTextureType2DArray ? 4 : 1;
        d.mipmapLevelCount = 2;
        id<MTLTexture> t = filled(d, ^(uint8_t *b, NSUInteger n, NSUInteger level) {
            for (NSUInteger i = 0; i < n; i++) {
                b[i] = (i & 3) == 3 ? 255 : noise(i, 31 + level);
            }
        });
        MTLSamplerDescriptor *how = [MTLSamplerDescriptor new];
        how.sAddressMode = how.tAddressMode = how.rAddressMode = kinds[k].mode;
        how.minFilter = how.magFilter = kinds[k].filter;
        how.mipFilter = MTLSamplerMipFilterNearest;
        id<MTLSamplerState> s = [gDevice newSamplerStateWithDescriptor:how];
        id<MTLRenderPipelineState> p = pipeline(@(kinds[k].function), &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, nil);
        id<MTLTexture> out = texture(bgra, 1, MTLTextureUsageShaderRead);
        const float *at = kinds[k].at;
        scene(kinds[k].name, colourPass(@[out], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": out}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:whole offset:0 atIndex:0];
            [e setFragmentTexture:t atIndex:0];
            [e setFragmentSamplerState:s atIndex:0];
            [e setFragmentBytes:at length:16 atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        });
    }
}

/// Attributes whose distance is no multiple of 4 bytes, which Metal takes and MoltenVK does not for a GPU below Apple5. What a vertex gets is read
/// back, and drawn too, since the V3D runs the function once for sorting and once for each tile.
static void oddScenes(void)
{
    const struct { const char *name; MTLVertexFormat format; NSUInteger stride, offset; } kinds[] = {
        {"odd1", MTLVertexFormatUChar, 1, 0}, {"odd2", MTLVertexFormatUChar2, 2, 0}, {"odd3", MTLVertexFormatUChar3, 3, 0}, {"odd3at1", MTLVertexFormatUChar2, 3, 1},
        {"odd5", MTLVertexFormatUChar4, 5, 0}, {"odd5at1", MTLVertexFormatUChar4, 5, 1}, {"odd7", MTLVertexFormatUChar3, 7, 2}, {"odd2short", MTLVertexFormatUShort, 2, 0},
        {"odd6", MTLVertexFormatUShort3, 6, 0}, {"odd6at2", MTLVertexFormatUShort2, 6, 2}, {"odd10", MTLVertexFormatUShort4, 10, 2}};
    enum { kCorners = 48 };
    const MTLPixelFormat bgra = MTLPixelFormatBGRA8Unorm;
    struct Vertex corners[kCorners];
    for (int i = 0; i < kCorners; i++) { // 16 triangles, four in a row
        static const float places[3][2] = {{2, 2}, {14, 2}, {2, 14}};
        const float x = (float)(i / 3 % 4 * 16) + places[i % 3][0], y = (float)(i / 12 * 16) + places[i % 3][1];
        corners[i] = (struct Vertex){{x / 32 - 1, 1 - y / 32, 0.5f}, {1, 1, 1, 1}};
    }
    id<MTLBuffer> places = vertices(corners, kCorners);
    for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); k++) {
        id<MTLBuffer> odd = [gDevice newBufferWithLength:1024 options:MTLResourceStorageModeShared], to = [gDevice newBufferWithLength:16 * kCorners options:MTLResourceStorageModeShared];
        for (NSUInteger b = 0; b < odd.length; b++) {
            ((uint8_t *)odd.contents)[b] = (uint8_t)(b * 73 + b / 256 * 5 + 11); // no two within 256 bytes alike
        }
        id<MTLTexture> out = texture(bgra, 1, MTLTextureUsageShaderRead);
        const MTLVertexFormat format = kinds[k].format;
        const NSUInteger stride = kinds[k].stride, offset = kinds[k].offset;
        id<MTLRenderPipelineState> p = pipeline(@"scene_colour", &bgra, 1, MTLPixelFormatInvalid, MTLPixelFormatInvalid, 1, ^(MTLRenderPipelineDescriptor *r) {
            r.vertexFunction = [gLibrary newFunctionWithName:@"scene_keeps_odd"];
            r.vertexDescriptor.attributes[2].format = format;
            r.vertexDescriptor.attributes[2].bufferIndex = 1;
            r.vertexDescriptor.attributes[2].offset = offset;
            r.vertexDescriptor.layouts[1].stride = stride;
        });
        scene(kinds[k].name, colourPass(@[out], MTLClearColorMake(0, 0, 0, 1)), @{@"colour0": out, @"vbuffer2": to}, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:p];
            [e setVertexBuffer:places offset:0 atIndex:0];
            [e setVertexBuffer:odd offset:0 atIndex:1];
            [e setVertexBuffer:to offset:0 atIndex:2];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:kCorners];
        });
    }
}

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        if (argc != 3) {
            fprintf(stderr, "scenes --system <folder>, or scenes <plug-in bundle> <folder>\n");
            return 2;
        }
        gSystem = strcmp(argv[1], "--system") == 0;
        gFolder = argv[2];
        if (gSystem) {
            gDevice = MTLCreateSystemDefaultDevice();
        } else {
            NSError *error = nil;
            NSBundle *bundle = [NSBundle bundleWithPath:@(argv[1])];
            Class class = [bundle loadAndReturnError:&error] ? NSClassFromString(@"BroadcomV3D71Device") : Nil;
            // the GPU of the Pi that runs the jobs: V3DPATCH, from tools/gpu-linux.py patch
            const uint32_t patch = getenv("V3DPATCH") != NULL ? (uint32_t)atoi(getenv("V3DPATCH")) : 7;
            const struct BroadcomV3D71Info info = {.interfaceVersion = kBroadcomV3D71InterfaceVersion, .patch = patch, .cores = 1, .slices = 4, .qpus = 16,
                                                   .virtualAddressBits = 36, .physicalAddressBits = 36, .vertexBytes = 65536};
            gDevice = class != Nil ? [[class alloc] initWithInfo:&info] : nil;
            [(id)gDevice _setAcceleratorService:nil];
            [(id)gDevice initLimits];
            [(id)gDevice initFeatureQueries];
            [(id)gDevice initWorkarounds];
            setenv("V3DLISTS", argv[2], 1);
        }
        if (gDevice == nil) {
            printf("scenes: FAILED: no device\n");
            return 1;
        }
        NSString *path = [[@(argv[0]) stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"scenes.metallib"];
        NSError *error = nil;
        gLibrary = [gDevice newLibraryWithURL:[NSURL fileURLWithPath:path] error:&error];
        if (gLibrary == nil) {
            printf("scenes: FAILED: %s: %s\n", path.UTF8String, error.localizedDescription.UTF8String);
            return 1;
        }
        gQueue = [gDevice newCommandQueue];
        gList = fopen([NSString stringWithFormat:@"%s/scenes.txt", gFolder].UTF8String, "w");
        if (gList == NULL) {
            fprintf(stderr, "scenes: FAILED: nothing can be written into %s\n", gFolder);
            return 1;
        }
        // SCENES: only one of the groups, for tools/linux-gpu.sh, whose jobs then fit a smaller buffer
        const struct { const char *name; void (*make)(void); } groups[] = {
            {"passes", scenes}, {"textures", textureScenes}, {"more", moreScenes}, {"targets", targetScenes}, {"early", earlyScenes},
            {"shapes", shapeScenes}, {"stages", stageScenes}, {"layers", layerScenes}, {"pipelines", pipelineScenes},
            {"resolves", resolveScenes}, {"corners", cornerScenes}, {"compute", computeScenes}, {"orders", orderScenes}, {"aside", asideScenes}, {"stores", storeScenes},
            {"arguments", argumentScenes}, {"wide", wideScenes}, {"samples", sampleScenes}, {"two", twoScenes}, {"floats", floatScenes}, {"pairs", pairScenes},
            {"patches", patchScenes}, {"tessellation", tessellationScenes}, {"dicedpatches", dicedPatchScenes}, {"morepatches", morePatchScenes}, {"attributes", attributeScenes}, {"barycentric", barycentricScenes},
            {"shared", sharedScenes}, {"planes", planeScenes}, {"stencils", stencilScenes}, {"edges", edgeScenes}, {"beyond", beyondScenes}, {"odd", oddScenes}, {"centre", centreScenes}, {"shifts", shiftScenes}, {"sizes", sizeScenes}, {"views", viewScenes}, {"overlaps", overlapScenes}, {"tables", tableScenes}, {"opengl", openGLScenes}, {"lists", listScenes}, {"listedkernels", listedKernelScenes},
        };
        const char *only = getenv("SCENES");
        for (size_t i = 0; i < sizeof(groups) / sizeof(groups[0]); i++) {
            if (only == NULL || strcmp(only, groups[i].name) == 0) {
                groups[i].make();
            }
        }
        fclose(gList);
        printf("scenes: %s\n", gFailures == 0 ? "all made" : "FAILED");
        return gFailures != 0;
    }
}
