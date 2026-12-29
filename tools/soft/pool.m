// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  pool.m
//
//  pool [<case>...]: what a program still has after work whose buffers and textures it has let go of, on a thread that empties no autorelease pool meanwhile, as programs
//  that measure or calculate often do. With ARC or without, what they made themselves is gone then; Metal's command buffers and encoders are not: Metal gives those
//  autoreleased, so they stay until the pool goes. A driver whose encoders keep what was set in them keeps all of that memory, too.
//
//  short: all of the memory is taken (V3DMOST=<MB> says how much there is), and then a kernel samples a texture that has no second copy yet: the command buffer has to
//  fail for want of memory and with that error, and to work once there is some again.
//
//  Each case works kTimes times with new memory and lets go of it. V3DREAL=1: this Mac's own GPU, which shows what a program may expect.
//

#import <Metal/Metal.h>
#import <dlfcn.h>
#import <MetalPerformanceShaders/MetalPerformanceShaders.h>
#import <MetalPerformanceShadersGraph/MetalPerformanceShadersGraph.h>

extern id<MTLDevice> pretendDevice(void);
extern void _objc_autoreleasePoolPrint(void); // the runtime's own

enum { kTimes = 24, kSide = 512, kBytes = kSide * kSide * 4 };
static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLLibrary> gLibrary;
static id<MTLComputePipelineState> gDouble, gPicture;
static id<MTLRenderPipelineState> gDraw;

static id<MTLTexture> picture(MTLStorageMode mode) __attribute__((ns_returns_retained));
static id<MTLTexture> picture(MTLStorageMode mode)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.pixelFormat = MTLPixelFormatRGBA8Unorm;
    d.width = d.height = kSide;
    d.storageMode = mode;
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
    return [gDevice newTextureWithDescriptor:d];
}

static id<MTLBuffer> bytes(void) __attribute__((ns_returns_retained));
static id<MTLBuffer> bytes(void) { return [gDevice newBufferWithLength:kBytes options:MTLResourceStorageModeShared]; }

static void ends(id<MTLCommandBuffer> buffer)
{
    [buffer commit];
    [buffer waitUntilCompleted];
}

static void copies(void)
{
    id<MTLBuffer> a = bytes(), b = bytes();
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    id<MTLBlitCommandEncoder> e = [buffer blitCommandEncoder];
    [e copyFromBuffer:a sourceOffset:0 toBuffer:b destinationOffset:0 size:kBytes];
    [e endEncoding];
    ends(buffer);
}

static void copiesPictures(void)
{
    id<MTLTexture> a = picture(MTLStorageModePrivate), b = picture(MTLStorageModePrivate);
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    id<MTLBlitCommandEncoder> e = [buffer blitCommandEncoder];
    [e copyFromTexture:a sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(kSide, kSide, 1) toTexture:b destinationSlice:0 destinationLevel:0
        destinationOrigin:MTLOriginMake(0, 0, 0)];
    [e endEncoding];
    ends(buffer);
}

static void calculates(void)
{
    id<MTLBuffer> a = bytes();
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    id<MTLComputeCommandEncoder> e = [buffer computeCommandEncoder];
    [e setComputePipelineState:gDouble];
    [e setBuffer:a offset:0 atIndex:0];
    [e dispatchThreads:MTLSizeMake(64, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
    [e endEncoding];
    ends(buffer);
}

static void filters(MTLStorageMode mode)
{
    id<MTLTexture> a = picture(mode), b = picture(mode);
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    id<MTLComputeCommandEncoder> e = [buffer computeCommandEncoder];
    [e setComputePipelineState:gPicture];
    [e setTexture:a atIndex:0];
    [e setTexture:b atIndex:1];
    [e dispatchThreads:MTLSizeMake(16, 16, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [e endEncoding];
    ends(buffer);
}
static void filtersShared(void) { filters(MTLStorageModeShared); }
static void filtersPrivate(void) { filters(MTLStorageModePrivate); }

static void draws(void)
{
    id<MTLTexture> a = picture(MTLStorageModePrivate), into = picture(MTLStorageModePrivate);
    id<MTLBuffer> b = bytes();
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor new];
    pass.colorAttachments[0].texture = into;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:pass];
    [e setRenderPipelineState:gDraw];
    [e setScissorRect:(MTLScissorRect){0, 0, 16, 16}];
    [e setFragmentTexture:a atIndex:0];
    [e setFragmentBuffer:b offset:0 atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    ends(buffer);
}

static void outOfHeaps(void)
{
    MTLHeapDescriptor *d = [MTLHeapDescriptor new];
    d.size = 4 * kBytes;
    d.storageMode = MTLStorageModePrivate;
    d.hazardTrackingMode = MTLHazardTrackingModeTracked;
    id<MTLHeap> heap = [gDevice newHeapWithDescriptor:d];
    id<MTLBuffer> a = [heap newBufferWithLength:kBytes options:MTLResourceStorageModePrivate | MTLResourceHazardTrackingModeTracked];
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    id<MTLComputeCommandEncoder> e = [buffer computeCommandEncoder];
    [e setComputePipelineState:gDouble];
    [e setBuffer:a offset:0 atIndex:0];
    [e dispatchThreads:MTLSizeMake(64, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
    [e endEncoding];
    ends(buffer);
}

/// Nothing is done with them
static void makes(void)
{
    id<MTLTexture> a = picture(MTLStorageModeShared);
    id<MTLBuffer> b = bytes();
    id<MTLTexture> view = [a newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm];
    (void)b.contents, (void)view.width, (void)a.device;
}

static void uploads(void)
{
    id<MTLTexture> a = picture(MTLStorageModeShared);
    static uint8_t some[kBytes];
    [a replaceRegion:MTLRegionMake2D(0, 0, kSide, kSide) mipmapLevel:0 withBytes:some bytesPerRow:kSide * 4];
    [a getBytes:some bytesPerRow:kSide * 4 fromRegion:MTLRegionMake2D(0, 0, kSide, kSide) mipmapLevel:0];
}

static void blurs(void)
{
    static MPSImageGaussianBlur *blur;
    blur = blur ?: [[MPSImageGaussianBlur alloc] initWithDevice:gDevice sigma:2];
    id<MTLTexture> a = picture(MTLStorageModePrivate), b = picture(MTLStorageModePrivate);
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    blur.clipRect = MTLRegionMake2D(0, 0, 32, 32);
    [blur encodeToCommandBuffer:buffer sourceTexture:a destinationTexture:b];
    ends(buffer);
}

/// A graph, made once, with new numbers each time
static void graphs(void)
{
    static MPSGraph *graph;
    static MPSGraphTensor *in, *out;
    NSArray<NSNumber *> *const shape = @[@64, @64];
    if (graph == nil) {
        graph = [MPSGraph new];
        in = [graph placeholderWithShape:shape dataType:MPSDataTypeFloat32 name:nil];
        out = [graph softMaxWithTensor:[graph matrixMultiplicationWithPrimaryTensor:in secondaryTensor:in name:nil] axis:1 name:nil];
    }
    id<MTLBuffer> a = bytes();
    MPSGraphTensorData *data = [[MPSGraphTensorData alloc] initWithMTLBuffer:a shape:shape dataType:MPSDataTypeFloat32];
    (void)[graph runWithMTLCommandQueue:gQueue feeds:@{in : data} targetTensors:@[out] targetOperations:nil];
}

static const struct { const char *name; void (*work)(void); BOOL apples; } kCases[] = { // `apples`: with Apple's own driver it holds memory as well
    {"makes", makes, YES}, {"uploads", uploads, NO}, {"copies", copies, NO}, {"copies-pictures", copiesPictures, NO}, {"calculates", calculates, NO}, {"filters-shared", filtersShared, NO},
    {"filters-private", filtersPrivate, NO}, {"draws", draws, NO}, {"heaps", outOfHeaps, NO}, {"mps-blur", blurs, NO}, {"mps-graph", graphs, YES},
};

static MTLCommandBufferError filterOnce(id<MTLTexture> a, id<MTLTexture> b)
{
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    id<MTLComputeCommandEncoder> e = [buffer computeCommandEncoder];
    [e setComputePipelineState:gPicture];
    [e setTexture:a atIndex:0];
    [e setTexture:b atIndex:1];
    [e dispatchThreads:MTLSizeMake(16, 16, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [e endEncoding];
    ends(buffer);
    return buffer.status == MTLCommandBufferStatusCompleted ? MTLCommandBufferErrorNone : (MTLCommandBufferError)buffer.error.code;
}

static int isShort(void)
{
    id<MTLTexture> a = picture(MTLStorageModePrivate), b = picture(MTLStorageModePrivate);
    NSMutableArray *all = [NSMutableArray new];
    while (all.count < 100000) {
        id<MTLBuffer> more = [gDevice newBufferWithLength:65536 options:MTLResourceStorageModeShared];
        if (more == nil) {
            break;
        }
        [all addObject:more];
    }
    const MTLCommandBufferError without = filterOnce(a, b);
    const NSUInteger had = all.count;
    [all removeAllObjects];
    const MTLCommandBufferError with = filterOnce(a, b);
    const BOOL good = had < 100000 && without == MTLCommandBufferErrorOutOfMemory && with == MTLCommandBufferErrorNone;
    printf("pool: short            %s after %lu buffers a kernel ended with error %lu (8 is out of memory), and with room again with %lu\n", good ? "ok   " : "WRONG", had, without, with);
    return !good;
}

int main(int argc, const char **argv)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    int bad = 0;
    @autoreleasepool {
        gDevice = pretendDevice();
        gQueue = [gDevice newCommandQueue];
        NSError *error = nil;
        gLibrary = [gDevice newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\n"
            "kernel void twice(device float *a [[buffer(0)]], uint i [[thread_position_in_grid]]) { a[i] = a[i] * 2 + 1; }\n"
            "kernel void picture(texture2d<float> a [[texture(0)]], texture2d<float, access::write> b [[texture(1)]], uint2 i [[thread_position_in_grid]]) { b.write(a.read(i) * 0.5f, i); }\n"
            "vertex float4 v(uint i [[vertex_id]]) { return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1); }\n"
            "fragment float4 f(float4 at [[position]], texture2d<float> a [[texture(0)]], constant float4 &b [[buffer(0)]]) { return a.read(uint2(at.xy)) + b; }\n"
                                          options:nil error:&error];
        gDouble = [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:@"twice"] error:&error];
        gPicture = [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:@"picture"] error:&error];
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [gLibrary newFunctionWithName:@"v"];
        d.fragmentFunction = [gLibrary newFunctionWithName:@"f"];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        gDraw = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
        if (gDouble == nil || gPicture == nil || gDraw == nil) {
            printf("pool: FAILED: no programs: %s\n", error.localizedDescription.UTF8String);
            return 1;
        }
    }
    printf("pool: on %s\n", gDevice.name.UTF8String);
    for (size_t i = 0; i < sizeof(kCases) / sizeof(kCases[0]); i++) {
        BOOL asked = argc < 2;
        for (int k = 1; k < argc; k++) {
            asked |= strcmp(argv[k], kCases[i].name) == 0;
        }
        if (!asked) {
            continue;
        }
        double before = 0, inside = 0;
        @autoreleasepool {
            for (int n = 0; n < 4; n++) { // what the frameworks and the driver keep for good is there after these
                @autoreleasepool {
                    kCases[i].work();
                }
            }
            before = (double)gDevice.currentAllocatedSize;
            void (*trace)(void) = getenv("TRACE") != NULL ? dlsym(dlopen(getenv("TRACE"), RTLD_NOW), "traceCopies") : NULL; // a library of one's own that says who does it
            if (trace != NULL) {
                trace();
            }
            for (int n = 0; n < kTimes; n++) {
                kCases[i].work();
            }
            inside = (double)gDevice.currentAllocatedSize;
            if (getenv("SHOW") != NULL) {
                _objc_autoreleasePoolPrint();
            }
        }
        const double after = (double)gDevice.currentAllocatedSize, each = (inside - before) / kTimes / (1 << 20);
        const BOOL holds = each > 0.1;
        bad += holds && !kCases[i].apples;
        printf("pool: %-16s %s %6.2f MB more for each time while the pool stands; %6.1f MB more when it is empty\n", kCases[i].name, !holds ? "ok   " : kCases[i].apples ? "as M4" : "HOLDS", each, (after - before) / (1 << 20));
    }
    if (getenv("V3DMOST") != NULL) {
        @autoreleasepool {
            bad += isShort();
        }
    }
    printf("pool: %d of the cases hold memory that the program has let go of\n", bad);
    return bad != 0;
}
