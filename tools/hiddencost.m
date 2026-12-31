// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  hiddencost.m
//
//  What it takes the processor to look for draws that a later one covers (BroadcomV3D71Hidden.h), in instructions, most of all where there are none. The GPU does nothing here (V3DSOFTBREAK=5), so all that is
//  counted is encoding and running. tools/hiddencost.sh compares the plug-in with one of before, and with V3DHIDDEN=0.
//
//  hiddencost <functions, tools/hidden.metal> <rounds>    a line for each scene: the least instructions of a round to encode a command buffer and to run it, in thousands, and how many draws were hidden
//      desk      the tiles of a desktop beside one another, opaque, two icons on each                     film      one opaque draw over all of the screen
//      page      a window whose page goes up: 60 opaque tiles, with text of 60 draws on them             video     a film in a window: two opaque draws, and five that blend
//      game      300 draws with depths, a clear at the beginning                                          sprites   600 blended draws and a load
//      many      5,000 draws in a pass that loads: a covering one first, small blended ones after it       passes    40 passes of 6 draws, each into the same picture
//      reads     60 draws that read the tile, over an opaque one                                          face      a window's six fills, and 120 draws of text
//      layers    30 opaque draws over one another, each a little smaller: nothing is hidden               under     the same, each a little larger: all but one are
//      drag      a window that is dragged, with as many vertices in each draw as WindowServer has: eight opaque parts of the frame around it, its shadow (168 vertices), two frames (24 each), the six fills (30, 18,
//                18, 6, 6, 6), and text. What of the fills is seen to be hidden depends on kTilesForAVertex                draglast  and at last an opaque draw of 210 vertices, as in one of the six pictures
//      drag2, draglast2   the same with 8 bytes a pixel, so tiles of 64 x 32, as WindowServer's joined job has               dragsmall2  a window of 1,200 x 800
//      quilt     30 opaque tiles with a gap between them, over 30 blended ones that go over the gaps: as many boxes as can be, and nothing that is wholly under one
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <dlfcn.h>
#import <libproc.h>
#import <mach-o/dyld.h>
#import <simd/simd.h>

enum { kWidth = 3840, kHeight = 2160 };
struct Corner { simd_float2 at, from; };
struct Said { simd_float4 colour; simd_float2 size; float depth, shift; };

static id<MTLDevice> gDevice;
static id<MTLLibrary> gLibrary;
static id<MTLRenderPipelineState> gOpaque, gBlends, gTakes, gReads, gDeep;
static id<MTLDepthStencilState> gNearer;
static id<MTLRenderPipelineState> gOpaque2, gBlends2;
static id<MTLTexture> gScreen, gScreen2, gDepth, gPattern;
static MTLPixelFormat gFormat = MTLPixelFormatBGRA8Unorm;
static id<MTLBuffer> gCorners;
static id<MTLSamplerState> gSampler;
static NSUInteger gUsed;

static uint64_t instructions(void)
{
    struct rusage_info_v4 now = {0};
    return proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&now) == 0 ? now.ri_instructions : 0;
}

static id<MTLRenderPipelineState> pipeline(NSString *fragment, BOOL blends, BOOL deep)
{
    MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
    p.vertexFunction = [gLibrary newFunctionWithName:@"corners"];
    p.fragmentFunction = [gLibrary newFunctionWithName:fragment];
    p.colorAttachments[0].pixelFormat = gFormat;
    p.colorAttachments[0].blendingEnabled = blends;
    p.colorAttachments[0].destinationRGBBlendFactor = p.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    p.depthAttachmentPixelFormat = deep ? MTLPixelFormatDepth32Float : MTLPixelFormatInvalid;
    NSError *error = nil;
    id<MTLRenderPipelineState> state = [gDevice newRenderPipelineStateWithDescriptor:p error:&error];
    if (state == nil) {
        fprintf(stderr, "hiddencost: FAILED: %s\n", error.localizedDescription.UTF8String);
        exit(2);
    }
    return state;
}

static id<MTLRenderCommandEncoder> begin(id<MTLCommandBuffer> buffer, BOOL clears, BOOL deep)
{
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = gScreen;
    p.colorAttachments[0].loadAction = clears ? MTLLoadActionClear : MTLLoadActionLoad;
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    if (deep) {
        p.depthAttachment.texture = gDepth;
        p.depthAttachment.loadAction = MTLLoadActionClear;
        p.depthAttachment.storeAction = MTLStoreActionDontCare;
    }
    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:p];
    const struct Said said = {.colour = {0.2f, 0.3f, 0.4f, 0.5f}, .size = {2.0f / kWidth, 2.0f / kHeight}, .depth = 0.5f};
    [e setVertexBuffer:gCorners offset:0 atIndex:0];
    [e setVertexBytes:&said length:sizeof(said) atIndex:1];
    [e setFragmentTexture:gPattern atIndex:0];
    [e setFragmentSamplerState:gSampler atIndex:0];
    return e;
}

static void quad(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> state, float x, float y, float right, float bottom)
{
    struct Corner *c = (struct Corner *)((uint8_t *)gCorners.contents + gUsed);
    const struct Corner a = {{x, y}, {0, 0}}, b = {{right, y}, {1, 0}}, d = {{x, bottom}, {0, 1}}, g = {{right, bottom}, {1, 1}};
    c[0] = a, c[1] = b, c[2] = d, c[3] = b, c[4] = g, c[5] = d;
    [e setRenderPipelineState:state];
    [e setVertexBufferOffset:gUsed atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    gUsed += 256;
}

/// A rectangle with a smooth edge on each side, rows of it, or a frame of 8 pixels in small pieces: `quads` in all
static void quads(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> state, float x, float y, float right, float bottom, int quads)
{
    const NSUInteger first = gUsed;
    id<MTLRenderCommandEncoder> const none = nil;
    if (quads == 5) {
        quad(none, state, x + 1, y + 1, right - 1, bottom - 1), quad(none, state, x, y, right, y + 1), quad(none, state, x, bottom - 1, right, bottom);
        quad(none, state, x, y + 1, x + 1, bottom - 1), quad(none, state, right - 1, y + 1, right, bottom - 1);
    } else if (quads == 3) {
        quad(none, state, x, y, right, y + 40), quad(none, state, x, y + 40, right, bottom - 40), quad(none, state, x, bottom - 40, right, bottom);
    } else {
        for (int i = 0; i < quads; i++) {
            const float at = y + (bottom - y) / (float)quads * (float)i;
            quad(none, state, x, at, x + 8, at + (bottom - y) / (float)quads);
        }
    }
    // (each has 256 bytes of its own: together)
    struct Corner *c = (struct Corner *)((uint8_t *)gCorners.contents + first);
    for (int i = 1; i < quads; i++) {
        memmove(c + 6 * i, (uint8_t *)c + 256 * i, 6 * sizeof(*c));
    }
    [e setRenderPipelineState:state];
    [e setVertexBufferOffset:first atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 * (NSUInteger)quads];
}

static void small(id<MTLRenderCommandEncoder> e, id<MTLRenderPipelineState> state, int count, float left, float top)
{
    for (int i = 0; i < count; i++) {
        const float x = left + (float)(i % 90) * 20, y = top + (float)(i / 90) * 24;
        quad(e, state, x, y, x + 16, y + 20);
    }
}

static void scene(NSString *name, id<MTLCommandBuffer> b)
{
    id<MTLRenderCommandEncoder> e = nil;
    const BOOL two = [name hasSuffix:@"2"];
    if ([name hasPrefix:@"drag"]) {
        id<MTLRenderPipelineState> opaque = two ? gOpaque2 : gOpaque, blends = two ? gBlends2 : gBlends;
        id<MTLTexture> const other = gScreen;
        gScreen = two ? gScreen2 : gScreen;
        e = begin(b, NO, NO);
        gScreen = other;
        // (the window of the six pictures, or one of 1,200 x 800)
        const float l = 1200, t = 200, r = [name hasPrefix:@"dragsmall"] ? 2400 : 3617, d = [name hasPrefix:@"dragsmall"] ? 1000 : 1717;
        const float frame[8][4] = {{l - 67, d, r + 56, d + 74}, {l - 67, d - 25, l + 25, d}, {r - 25, d - 25, r + 56, d}, {l - 67, t + 25, l, d - 25}, {r, t + 25, r + 56, d - 25}, {l - 67, t, l + 25, t + 25}, {r - 25, t, r + 56, t + 25},
                                   {l - 67, t - 38, r + 56, t}};
        for (int i = 0; i < 8; i++) {
            quad(e, opaque, frame[i][0], frame[i][1], frame[i][2], frame[i][3]);
        }
        quads(e, blends, l - 67, t - 38, r + 56, t - 17, 5); // (what WindowServer draws at the top before its shadow)
        quads(e, blends, l - 56, t - 38, r + 56, d + 74, 28), quads(e, blends, l - 3, t - 3, r + 4, d + 4, 4), quads(e, blends, l - 3, t - 3, r + 4, d + 4, 4);
        quads(e, blends, l - 1, t - 1, r + 2, d + 2, 5), quads(e, opaque, l, t, r, d, 3), quads(e, blends, l - 1, t - 1, r + 2, d + 2, 3);
        quad(e, opaque, l, t + 32, r, d), quad(e, opaque, l, t + 32, r, d), quad(e, blends, l - 1, t + 31, r + 2, d + 2);
        small(e, blends, 40, 1220, 260);
        quad(e, opaque, l, t, r, t + 32), quad(e, opaque, l, t, r, t + 31);
        if ([name hasPrefix:@"draglast"]) {
            quads(e, opaque, l - 100, t - 38, l - 67, d + 74, 35);
        }
    } else if ([name isEqual:@"desk"]) {
        e = begin(b, NO, NO);
        for (int i = 0; i < 16; i++) {
            const float x = (float)(i % 4) * 960, y = (float)(i / 4) * 540;
            quad(e, gTakes, x, y, x + 960, y + 540);
        }
        small(e, gBlends, 32, 100, 100);
    } else if ([name isEqual:@"film"]) {
        e = begin(b, NO, NO);
        quad(e, gTakes, 0, 0, kWidth, kHeight);
    } else if ([name isEqual:@"video"]) {
        e = begin(b, NO, NO);
        quad(e, gTakes, 600, 400, 1880, 1120);
        quad(e, gTakes, 600, 360, 1880, 400);
        small(e, gBlends, 5, 620, 370);
    } else if ([name isEqual:@"page"]) {
        e = begin(b, NO, NO);
        for (int i = 0; i < 60; i++) {
            const float x = 400 + (float)(i % 10) * 256, y = 200 + (float)(i / 10) * 256;
            quad(e, gTakes, x, y, x + 256, y + 256);
        }
        small(e, gBlends, 60, 420, 220);
    } else if ([name isEqual:@"game"]) {
        e = begin(b, YES, YES);
        [e setDepthStencilState:gNearer];
        small(e, gDeep, 300, 100, 100);
    } else if ([name isEqual:@"sprites"]) {
        e = begin(b, NO, NO);
        small(e, gBlends, 600, 100, 100);
    } else if ([name isEqual:@"many"]) {
        e = begin(b, NO, NO);
        quad(e, gOpaque, 0, 0, kWidth, kHeight);
        small(e, gBlends, 4999, 100, 100);
    } else if ([name isEqual:@"passes"]) {
        for (int i = 0; i < 40; i++) {
            e = begin(b, NO, NO);
            quad(e, gOpaque, (float)(i % 8) * 400, (float)(i / 8) * 400, (float)(i % 8) * 400 + 390, (float)(i / 8) * 400 + 390);
            small(e, gBlends, 5, (float)(i % 8) * 400, (float)(i / 8) * 400);
            if (i != 39) {
                [e endEncoding];
            }
        }
    } else if ([name isEqual:@"reads"]) {
        e = begin(b, NO, NO);
        quad(e, gOpaque, 0, 0, kWidth, kHeight);
        small(e, gReads, 60, 100, 100);
    } else if ([name isEqual:@"face"]) {
        e = begin(b, NO, NO);
        for (int i = 0; i < 6; i++) {
            const float more = i % 2 == 0 ? 1.5f : 0;
            quad(e, i % 2 == 0 ? gBlends : gOpaque, 600 - more, 300 - more, 3000 + more, 1800 + more);
        }
        small(e, gBlends, 120, 620, 320);
    } else if ([name isEqual:@"layers"] || [name isEqual:@"under"]) {
        e = begin(b, NO, NO);
        for (int i = 0; i < 30; i++) {
            const float in = (float)([name isEqual:@"layers"] ? i : 30 - i) * 30;
            quad(e, gOpaque, in, in, kWidth - in, kHeight - in);
        }
    } else if ([name isEqual:@"quilt"]) {
        e = begin(b, NO, NO);
        for (int way = 0; way < 2; way++) {
            for (int i = 0; i < 30; i++) {
                const float x = (float)(i % 6) * 600, y = (float)(i / 6) * 400, more = way == 0 ? 30 : 0;
                quad(e, way == 0 ? gBlends : gOpaque, x + 40 - more, y + 40 - more, x + 560 + more, y + 360 + more);
            }
        }
    }
    [e endEncoding];
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        gDevice = MTLCreateSystemDefaultDevice();
        if (argc < 3 || ![gDevice.name containsString:@"V3D"]) { // (never a Mac's own GPU)
            fprintf(stderr, "hiddencost <functions> <rounds>, by the V3D in software; this is %s\n", gDevice.name.UTF8String);
            return 2;
        }
        NSError *error = nil;
        gLibrary = [gDevice newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error];
        gOpaque = pipeline(@"plain", NO, NO), gBlends = pipeline(@"plain", YES, NO), gTakes = pipeline(@"take", NO, NO), gReads = pipeline(@"over", NO, NO), gDeep = pipeline(@"plain", NO, YES);
        MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:kWidth height:kHeight mipmapped:NO];
        t.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        t.storageMode = MTLStorageModeShared;
        gScreen = [gDevice newTextureWithDescriptor:t];
        t.pixelFormat = gFormat = MTLPixelFormatRGBA16Float;
        gScreen2 = [gDevice newTextureWithDescriptor:t];
        gOpaque2 = pipeline(@"plain", NO, NO), gBlends2 = pipeline(@"plain", YES, NO);
        t.pixelFormat = MTLPixelFormatBGRA8Unorm;
        t.width = t.height = 256;
        gPattern = [gDevice newTextureWithDescriptor:t];
        t.width = kWidth, t.height = kHeight, t.pixelFormat = MTLPixelFormatDepth32Float, t.usage = MTLTextureUsageRenderTarget, t.storageMode = MTLStorageModeMemoryless;
        gDepth = [gDevice newTextureWithDescriptor:t];
        gCorners = [gDevice newBufferWithLength:4 << 20 options:MTLResourceStorageModeShared];
        gSampler = [gDevice newSamplerStateWithDescriptor:[MTLSamplerDescriptor new]];
        MTLDepthStencilDescriptor *z = [MTLDepthStencilDescriptor new];
        z.depthCompareFunction = MTLCompareFunctionLess;
        z.depthWriteEnabled = YES;
        gNearer = [gDevice newDepthStencilStateWithDescriptor:z];
        void (*tell)(uint64_t *) = NULL;
        for (uint32_t i = 0; i < _dyld_image_count() && tell == NULL; i++) {
            void *image = strstr(_dyld_get_image_name(i), "BroadcomV3D71MTLDriver") != NULL ? dlopen(_dyld_get_image_name(i), RTLD_NOLOAD) : NULL;
            tell = image != NULL ? (void (*)(uint64_t *))dlsym(image, "BroadcomV3D71HiddenCounts") : NULL;
        }
        id<MTLCommandQueue> queue = [gDevice newCommandQueue];
        for (NSString *name in @[@"desk", @"film", @"video", @"page", @"game", @"sprites", @"many", @"passes", @"reads", @"face", @"layers", @"under", @"quilt", @"drag", @"draglast", @"drag2", @"draglast2", @"dragsmall2"]) {
            uint64_t encoding = UINT64_MAX, running = UINT64_MAX, counts[2][3] = {{0}};
            for (int round = 0; round < atoi(argv[2]); round++) {
                @autoreleasepool {
                    gUsed = 0;
                    if (tell != NULL) {
                        tell(counts[0]);
                    }
                    const uint64_t began = instructions();
                    id<MTLCommandBuffer> buffer = [queue commandBuffer];
                    scene(name, buffer);
                    const uint64_t encoded = instructions();
                    [buffer commit];
                    [buffer waitUntilCompleted];
                    const uint64_t done = instructions();
                    if (buffer.status != MTLCommandBufferStatusCompleted) {
                        printf("%s: FAILED: %s\n", name.UTF8String, buffer.error.localizedDescription.UTF8String);
                        return 1;
                    }
                    encoding = MIN(encoding, encoded - began);
                    running = MIN(running, done - encoded);
                    if (tell != NULL) {
                        tell(counts[1]);
                    }
                }
            }
            printf("%s encoding %.1f running %.1f thousand; %llu left out, %llu cut, %llu areas\n", name.UTF8String, encoding / 1e3, running / 1e3, counts[1][0] - counts[0][0], counts[1][1] - counts[0][1],
                   (counts[1][2] - counts[0][2]) / 4096);
        }
    }
    return 0;
}
