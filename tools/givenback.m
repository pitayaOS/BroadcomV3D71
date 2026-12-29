// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  givenback.m
//
//  givenback: a picture that passes alone have drawn, whose copy for sampling is given back because nobody sampled it for five seconds, and that is sampled again then: a window at rest that
//  Core Animation keeps as one picture. It has to be what was drawn, and not transparent. With the V3D in software: DYLD_INSERT_LIBRARIES=<soft.dylib> V3DBUNDLE=<plug-in bundle>.
//
#import <dlfcn.h>
#import <Metal/Metal.h>

static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLRenderPipelineState> gCopies;

static id<MTLTexture> picture(NSUInteger width, NSUInteger height)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:width height:height mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | (width == 640 ? MTLTextureUsageShaderWrite : 0);
    return [gDevice newTextureWithDescriptor:d];
}

/// `from` nil: only clears to a dark colour, as a window's fill
static void pass(id<MTLTexture> into, id<MTLTexture> from)
{
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = into;
    p.colorAttachments[0].loadAction = MTLLoadActionClear;
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    p.colorAttachments[0].clearColor = from == nil ? MTLClearColorMake(0.2, 0.4, 0.6, 1) : MTLClearColorMake(1, 1, 1, 1);
    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:p];
    if (from != nil) {
        [e setRenderPipelineState:gCopies];
        [e setFragmentTexture:from atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    }
    [e endEncoding];
    [buffer commit];
    [buffer waitUntilCompleted];
}

/// The same by a kernel
static void kernel(id<MTLComputePipelineState> fills, id<MTLTexture> into)
{
    id<MTLCommandBuffer> buffer = [gQueue commandBuffer];
    id<MTLComputeCommandEncoder> e = [buffer computeCommandEncoder];
    [e setComputePipelineState:fills];
    [e setTexture:into atIndex:0];
    [e dispatchThreads:MTLSizeMake(into.width, into.height, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [e endEncoding];
    [buffer commit];
    [buffer waitUntilCompleted];
}

static uint32_t sampled(id<MTLTexture> from)
{
    id<MTLTexture> into = picture(16, 16);
    pass(into, from);
    uint32_t pixel = 0;
    [into getBytes:&pixel bytesPerRow:64 fromRegion:MTLRegionMake2D(8, 8, 1, 1) mipmapLevel:0];
    return pixel;
}

int main(void)
{
    @autoreleasepool {
        id<MTLDevice> (*const soft)(void) = (id<MTLDevice> (*)(void))dlsym(RTLD_DEFAULT, "pretendDevice");
        [[NSBundle bundleWithPath:@(getenv("V3DBUNDLE") ?: "")] load];
        gDevice = soft != NULL ? soft() : MTLCreateSystemDefaultDevice();
        if ([gDevice.name rangeOfString:@"V3D"].location == NSNotFound) {
            printf("givenback: FAILED: no V3D\n");
            return 1;
        }
        NSError *error = nil;
        id<MTLLibrary> library = [gDevice newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; vertex float4 v(uint k [[vertex_id]]) { return float4(k == 1 ? 3 : -1, k == 2 ? 3 : -1, 0, 1); }"
            "fragment float4 f(float4 p [[position]], texture2d<float> t [[texture(0)]]) { constexpr sampler s(coord::pixel); return t.sample(s, p.xy); }"
            "kernel void k(texture2d<float, access::write> t [[texture(0)]], uint2 at [[thread_position_in_grid]]) { t.write(float4(0.2, 0.4, 0.6, 1), at); }" options:nil error:&error];
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [library newFunctionWithName:@"v"];
        d.fragmentFunction = [library newFunctionWithName:@"f"];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        gCopies = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
        gQueue = [gDevice newCommandQueue];
        if (gCopies == nil || gQueue == nil) {
            printf("givenback: FAILED: %s\n", error.description.UTF8String);
            return 1;
        }
        const uint32_t right = 0xff336699;
        // the first of its size: from it the driver learns that such pictures are sampled. The second gets its copy with the first pass into it
        id<MTLTexture> first = picture(740, 625), second = picture(740, 625);
        pass(first, nil);
        const uint32_t one = sampled(first);
        pass(second, nil);
        const uint32_t two = sampled(second);
        id<MTLComputePipelineState> fills = [gDevice newComputePipelineStateWithFunction:[library newFunctionWithName:@"k"] error:&error];
        id<MTLTexture> third = picture(640, 480); // by a kernel, which writes into the copy too
        kernel(fills, third);
        const uint32_t three = sampled(third);
        // more than 256 MB, as WindowServer has at 3840 x 2160: from there on copies that nobody has sampled for 5 s are given back when another one is made
        id<MTLBuffer> much = [gDevice newBufferWithLength:300ul << 20 options:MTLResourceStorageModeShared];
        [NSThread sleepForTimeInterval:5.5];
        id<MTLTexture> other = picture(300, 200);
        pass(other, nil);
        sampled(other);
        const uint32_t firstAgain = sampled(first), again = sampled(second), still = sampled(second), thirdAgain = sampled(third);
        uint32_t rows = 0;
        [second getBytes:&rows bytesPerRow:740 * 4 fromRegion:MTLRegionMake2D(8, 8, 1, 1) mipmapLevel:0];
        pass(second, nil);
        const uint32_t anew = sampled(second);
        printf("sampled at once: %08x %08x; after its copy was given back: %08x (first), %08x (second), once more %08x; its own rows %08x; drawn anew: %08x (%lu MB)\n", one, two, firstAgain, again, still, rows, anew,
               (unsigned long)(gDevice.currentAllocatedSize >> 20));
        printf("written by a kernel: %08x; after its copy was given back: %08x\n", three, thirdAgain);
        const BOOL good = three == right && thirdAgain == right && one == right && two == right && firstAgain == right && again == right && still == right && rows == right && anew == right && much != nil;
        printf("givenback: %s\n", good ? "ok" : "WRONG");
        return !good;
    }
}
