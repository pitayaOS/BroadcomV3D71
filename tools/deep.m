// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  deep.m
//
//  deep: a fragment function that gives a depth of its own beyond 0 to 1. It is stored, and compared, as the nearest of 0 and 1. Four strips of a picture with a depth of 32 bits: -0.5, 0.25, 1.5 and
//  1000 are given; then a triangle at depth 1 is drawn where the picture holds just that depth: in the last two strips.
//  tools/mends.sh runs it, on a V3D or with the one in software.
//
#import "anyv3d.h"

int main(void)
{
    @autoreleasepool {
        id<MTLDevice> const device = anyV3D();
        NSError *error = nil;
        id<MTLLibrary> library = [device newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;"
            "vertex float4 far(uint k [[vertex_id]]) { return float4(k == 1 ? 3 : -1, k == 2 ? 3 : -1, 1, 1); }"
            "struct Out { float4 colour [[color(0)]]; float depth [[depth(any)]]; };"
            "fragment Out gives(float4 p [[position]], constant float *d [[buffer(0)]]) { return {float4(0, 0, 0, 1), d[uint(p.x) / 16]}; }"
            "fragment float4 white() { return 1; }" options:nil error:&error];
        if (library == nil) {
            printf("deep: FAILED: %s\n", error == nil ? "no V3D" : error.description.UTF8String);
            return 2;
        }
        id<MTLRenderPipelineState> states[2];
        for (int k = 0; k < 2; k++) {
            MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
            d.vertexFunction = [library newFunctionWithName:@"far"];
            d.fragmentFunction = [library newFunctionWithName:k == 0 ? @"gives" : @"white"];
            d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
            d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
            states[k] = [device newRenderPipelineStateWithDescriptor:d error:&error];
            if (states[k] == nil) {
                printf("deep: FAILED: %s\n", error.description.UTF8String);
                return 2;
            }
        }
        MTLDepthStencilDescriptor *z = [MTLDepthStencilDescriptor new];
        z.depthWriteEnabled = YES;
        z.depthCompareFunction = MTLCompareFunctionAlways;
        id<MTLDepthStencilState> const always = [device newDepthStencilStateWithDescriptor:z];
        z.depthWriteEnabled = NO;
        z.depthCompareFunction = MTLCompareFunctionEqual;
        id<MTLDepthStencilState> const equal = [device newDepthStencilStateWithDescriptor:z];
        enum { W = 64, H = 64 };
        MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:W height:H mipmapped:NO];
        t.usage = MTLTextureUsageRenderTarget;
        t.storageMode = MTLStorageModePrivate;
        id<MTLTexture> const colour = [device newTextureWithDescriptor:t];
        t.pixelFormat = MTLPixelFormatDepth32Float;
        id<MTLTexture> const depth = [device newTextureWithDescriptor:t];
        id<MTLBuffer> const pixels = [device newBufferWithLength:W * H * 4 options:0], depths = [device newBufferWithLength:W * H * 4 options:0];
        static const float given[4] = {-0.5f, 0.25f, 1.5f, 1000}, stored[4] = {0, 0.25f, 1, 1};
        id<MTLCommandBuffer> const c = [[device newCommandQueue] commandBuffer];
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = colour;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.depthAttachment.texture = depth;
        pass.depthAttachment.loadAction = MTLLoadActionClear;
        pass.depthAttachment.clearDepth = 0.5;
        pass.depthAttachment.storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> const e = [c renderCommandEncoderWithDescriptor:pass];
        [e setRenderPipelineState:states[0]];
        [e setDepthStencilState:always];
        [e setFragmentBytes:given length:sizeof(given) atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e setRenderPipelineState:states[1]];
        [e setDepthStencilState:equal];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e endEncoding];
        id<MTLBlitCommandEncoder> const b = [c blitCommandEncoder];
        [b copyFromTexture:colour sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(W, H, 1) toBuffer:pixels destinationOffset:0 destinationBytesPerRow:W * 4 destinationBytesPerImage:0];
        [b copyFromTexture:depth sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(W, H, 1) toBuffer:depths destinationOffset:0 destinationBytesPerRow:W * 4 destinationBytesPerImage:0];
        [b endEncoding];
        [c commit];
        [c waitUntilCompleted];
        if (c.status != MTLCommandBufferStatusCompleted) {
            printf("deep: FAILED: %s\n", c.error.description.UTF8String);
            return 2;
        }
        unsigned wrong = 0;
        for (unsigned strip = 0; strip < 4; strip++) {
            unsigned held = 0, drawn = 0;
            float first = stored[strip];
            for (unsigned y = 0; y < H; y++) {
                for (unsigned x = strip * 16; x < strip * 16 + 16; x++) {
                    const float is = ((const float *)depths.contents)[y * W + x];
                    if (is != stored[strip] && held++ == 0) {
                        first = is;
                    }
                    drawn += (((const uint32_t *)pixels.contents)[y * W + x] == 0xffffffff) != (stored[strip] == 1);
                }
            }
            if (held != 0 || drawn != 0) {
                wrong++;
                printf("deep: WRONG: depth %g given, %g wanted: %u of 1024 pixels hold another, the first %g; %u are drawn otherwise at depth 1\n", given[strip], stored[strip], held, first, drawn);
            }
        }
        printf("deep: %s\n", wrong == 0 ? "ok" : "WRONG");
        return wrong != 0;
    }
}
