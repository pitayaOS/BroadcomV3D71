// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  dropped.m
//
//  dropped: a command buffer that is encoded and never committed has written nothing. Whoever samples the picture after that, or draws into a part of it, finds what was there before: what the plug-in notes of
//  a picture's copy for sampling may not come from a job that never ran. Passes, kernels and blits, into textures of their own, of a heap and of a surface; the copy made before that, or not. tools/dropped.sh.
//
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <dlfcn.h>
#import <simd/simd.h>

enum { kWidth = 500, kHeight = 340 };
enum { kPass, kPart, kKernel, kBlit, kSampled, kWays }; // what the dropped one does: a whole pass, a pass that loads and draws a part, a kernel, a blit, and one that also samples it
static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLRenderPipelineState> gCopies, gPaints;
static id<MTLComputePipelineState> gFills;
static id<MTLHeap> gHeap;

static id<MTLTexture> picture(int kind)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:kWidth height:kHeight mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    if (kind == 1) {
        return [gHeap newTextureWithDescriptor:d];
    }
    if (kind == 2) {
        const IOSurfaceRef s = IOSurfaceCreate((__bridge CFDictionaryRef) @{(id)kIOSurfaceWidth : @(kWidth), (id)kIOSurfaceHeight : @(kHeight), (id)kIOSurfaceBytesPerElement : @4, (id)kIOSurfaceBytesPerRow : @(2048),
                                                                             (id)kIOSurfacePixelFormat : @((unsigned)'BGRA')});
        id<MTLTexture> t = [gDevice newTextureWithDescriptor:d iosurface:s plane:0];
        CFRelease(s);
        return t;
    }
    return [gDevice newTextureWithDescriptor:d];
}

static id<MTLRenderCommandEncoder> into(id<MTLCommandBuffer> b, id<MTLTexture> t, MTLLoadAction load, MTLClearColor clear)
{
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = t;
    p.colorAttachments[0].loadAction = load;
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    p.colorAttachments[0].clearColor = clear;
    return [b renderCommandEncoderWithDescriptor:p];
}

static void clear(id<MTLCommandBuffer> b, id<MTLTexture> t, MTLClearColor c) { [into(b, t, MTLLoadActionClear, c) endEncoding]; }

/// The left `width` pixels in one colour, the others as they were
static void part(id<MTLCommandBuffer> b, id<MTLTexture> t, NSUInteger width, simd_float4 colour)
{
    id<MTLRenderCommandEncoder> e = into(b, t, MTLLoadActionLoad, MTLClearColorMake(0, 0, 0, 0));
    [e setRenderPipelineState:gPaints];
    [e setScissorRect:(MTLScissorRect){0, 0, width, kHeight}];
    [e setFragmentBytes:&colour length:sizeof(colour) atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
}

static id<MTLTexture> sample(id<MTLCommandBuffer> b, id<MTLTexture> from)
{
    id<MTLTexture> to = picture(0);
    id<MTLRenderCommandEncoder> e = into(b, to, MTLLoadActionDontCare, MTLClearColorMake(0, 0, 0, 0));
    [e setRenderPipelineState:gCopies];
    [e setFragmentTexture:from atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    return to;
}

static void run(void (^encodes)(id<MTLCommandBuffer>))
{
    id<MTLCommandBuffer> b = [gQueue commandBuffer];
    encodes(b);
    [b commit];
    [b waitUntilCompleted];
}

/// How many pixels are not `left` in the first `width` columns, or not `right` in the others
static int wrong(id<MTLTexture> t, NSUInteger width, uint32_t left, uint32_t right)
{
    static uint32_t all[kHeight][kWidth];
    [t getBytes:all bytesPerRow:sizeof(all[0]) fromRegion:MTLRegionMake2D(0, 0, kWidth, kHeight) mipmapLevel:0];
    int n = 0;
    for (NSUInteger y = 0; y < kHeight; y++) {
        for (NSUInteger x = 0; x < kWidth; x++) {
            n += all[y][x] != (x < width ? left : right);
        }
    }
    return n;
}

int main(void)
{
    @autoreleasepool {
        id<MTLDevice> (*const soft)(void) = (id<MTLDevice> (*)(void))dlsym(RTLD_DEFAULT, "pretendDevice");
        [[NSBundle bundleWithPath:@(getenv("V3DBUNDLE") ?: "")] load];
        gDevice = soft != NULL ? soft() : MTLCreateSystemDefaultDevice();
        if ([gDevice.name rangeOfString:@"V3D"].location == NSNotFound) {
            printf("dropped: FAILED: no V3D\n");
            return 1;
        }
        NSError *error = nil;
        id<MTLLibrary> l = [gDevice newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; vertex float4 v(uint k [[vertex_id]]) { return float4(k == 1 ? 3 : -1, k == 2 ? 3 : -1, 0, 1); }"
            "fragment float4 f(float4 p [[position]], texture2d<float> t [[texture(0)]]) { constexpr sampler s(coord::pixel); return t.sample(s, p.xy); }"
            "fragment float4 paint(constant float4 &c [[buffer(0)]]) { return c; }"
            "kernel void k(texture2d<float, access::write> t [[texture(0)]], uint2 at [[thread_position_in_grid]]) { t.write(float4(0, 1, 0, 1), at); }" options:nil error:&error];
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [l newFunctionWithName:@"v"];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        d.fragmentFunction = [l newFunctionWithName:@"f"];
        gCopies = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
        d.fragmentFunction = [l newFunctionWithName:@"paint"];
        gPaints = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
        gFills = [gDevice newComputePipelineStateWithFunction:[l newFunctionWithName:@"k"] error:&error];
        gQueue = [gDevice newCommandQueue];
        MTLHeapDescriptor *h = [MTLHeapDescriptor new];
        h.storageMode = MTLStorageModeShared;
        h.hazardTrackingMode = MTLHazardTrackingModeTracked;
        h.size = 64 << 20;
        gHeap = [gDevice newHeapWithDescriptor:h];
        if (gCopies == nil || gPaints == nil || gFills == nil || gHeap == nil) {
            printf("dropped: FAILED: %s\n", error.description.UTF8String);
            return 1;
        }
        const uint32_t red = 0xffff0000, blue = 0xff0000ff;
        const MTLClearColor isRed = MTLClearColorMake(1, 0, 0, 1), isGreen = MTLClearColorMake(0, 1, 0, 1);
        const simd_float4 green = {0, 1, 0, 1}, inBlue = {0, 0, 1, 1};
        id<MTLTexture> const greens = picture(0);
        run(^(id<MTLCommandBuffer> b) { clear(b, greens, isGreen); });
        int cases = 0, bad = 0;
        for (int kind = 0; kind < 3; kind++) {
            for (int way = 0; way < kWays; way++) {
                for (int known = 0; known < 3; known++) { // the copy: not made yet; made, and right; made, and lacks what a later pass drew
                    for (int kept = 0; kept < 2; kept++) { // the dropped one is gone before the next, or still there
                        @autoreleasepool {
                            id<MTLTexture> const t = picture(kind);
                            run(^(id<MTLCommandBuffer> b) { clear(b, t, isRed); });
                            if (known != 0) {
                                run(^(id<MTLCommandBuffer> b) { sample(b, t); });
                            }
                            if (known == 2) {
                                run(^(id<MTLCommandBuffer> b) { clear(b, t, isRed); });
                            }
                            id<MTLCommandBuffer> dropped = nil;
                            @autoreleasepool {
                                dropped = [gQueue commandBuffer];
                                if (way == kPass || way == kSampled) {
                                    clear(dropped, t, isGreen);
                                } else if (way == kPart) {
                                    part(dropped, t, 130, green);
                                } else if (way == kKernel) {
                                    id<MTLComputeCommandEncoder> e = [dropped computeCommandEncoder];
                                    [e setComputePipelineState:gFills];
                                    [e setTexture:t atIndex:0];
                                    [e dispatchThreads:MTLSizeMake(kWidth, kHeight, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
                                    [e endEncoding];
                                } else {
                                    id<MTLBlitCommandEncoder> e = [dropped blitCommandEncoder];
                                    [e copyFromTexture:greens toTexture:t];
                                    [e endEncoding];
                                }
                                if (way == kSampled) {
                                    sample(dropped, t);
                                }
                            }
                            if (getenv("DROPPEDRUNS") != NULL) { // to see that this notices a job that ran
                                [dropped commit];
                                [dropped waitUntilCompleted];
                            }
                            if (!kept) {
                                dropped = nil;
                            }
                            __block id<MTLTexture> got = nil, after = nil;
                            run(^(id<MTLCommandBuffer> b) { got = sample(b, t); });
                            const int one = wrong(got, 0, red, red), rows = wrong(t, 0, red, red);
                            run(^(id<MTLCommandBuffer> b) {
                                part(b, t, 200, inBlue);
                                after = sample(b, t);
                            });
                            const int two = wrong(after, 200, blue, red), last = wrong(t, 200, blue, red);
                            cases++;
                            if (one + rows + two + last != 0) {
                                bad++;
                                static const char *const kinds[] = {"its own", "a heap's", "a surface's"}, *const ways[] = {"a pass", "a part", "a kernel", "a blit", "a pass that is sampled"};
                                printf("WRONG: %s memory, %s dropped, copy %d, %s: pixels wrong: sampled %d, read %d; after a pass into a part: sampled %d, read %d\n", kinds[kind], ways[way], known, kept ? "still there" : "gone", one, rows,
                                       two, last);
                            }
                            (void)dropped;
                        }
                    }
                }
            }
        }
        printf("dropped: %s: %d cases, %d wrong\n", bad == 0 ? "ok" : "FAILED", cases, bad);
        return bad != 0;
    }
}
