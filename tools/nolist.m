// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  nolist.m
//
//  nolist: a list of commands goes into an argument buffer, so that functions can write it, when there is no memory for that. Metal's call has no way to say so. The command buffers that write and run the
//  list end with an error that speaks of memory, and none of them by a job of the GPU's that fails: a fault costs all programs a reset. With memory again, and the list put into the argument buffer once
//  more, all is right. With the V3D in software: see tools/nolist.sh, which counts the jobs that failed.
//
#import <dlfcn.h>
#import <Metal/Metal.h>

@interface NSObject (WhatTheDriverHas)
- (id)pool;
- (void)empty;
@end

static id<MTLDevice> gDevice;
static id<MTLLibrary> gLibrary;
static unsigned gWrong;

static id<MTLComputePipelineState> kernel(NSString *name)
{
    MTLComputePipelineDescriptor *d = [MTLComputePipelineDescriptor new];
    d.computeFunction = [gLibrary newFunctionWithName:name];
    d.supportIndirectCommandBuffers = YES;
    return [gDevice newComputePipelineStateWithDescriptor:d options:0 reflection:nil error:NULL];
}

/// Writes the list by a kernel, and runs it, after an event if there is one
static id<MTLCommandBuffer> encoded(id<MTLIndirectCommandBuffer> list, id<MTLBuffer> holder, BOOL draws, id<MTLBuffer> to, id<MTLTexture> *drawn, id<MTLSharedEvent> event)
{
    id<MTLCommandBuffer> c = [[gDevice newCommandQueue] commandBuffer];
    event != nil ? [c encodeWaitForEvent:event value:1] : (void)0;
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:kernel(draws ? @"writes_draws" : @"writes")];
    [e setBuffer:holder offset:0 atIndex:0];
    [e setBuffer:to offset:0 atIndex:1];
    [e useResource:list usage:MTLResourceUsageRead | MTLResourceUsageWrite];
    [e dispatchThreads:MTLSizeMake(4, 1, 1) threadsPerThreadgroup:MTLSizeMake(4, 1, 1)];
    id<MTLTexture> picture = nil;
    if (draws) {
        [e endEncoding];
        MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:16 height:16 mipmapped:NO];
        t.usage = MTLTextureUsageRenderTarget;
        picture = [gDevice newTextureWithDescriptor:t];
        MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
        p.colorAttachments[0].texture = picture;
        p.colorAttachments[0].loadAction = MTLLoadActionClear;
        p.colorAttachments[0].storeAction = MTLStoreActionStore;
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [gLibrary newFunctionWithName:@"quarter"];
        d.fragmentFunction = [gLibrary newFunctionWithName:@"white"];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        d.supportIndirectCommandBuffers = YES;
        id<MTLRenderCommandEncoder> r = [c renderCommandEncoderWithDescriptor:p];
        [r setRenderPipelineState:[gDevice newRenderPipelineStateWithDescriptor:d error:NULL]];
        [r executeCommandsInBuffer:list withRange:NSMakeRange(0, 4)];
        [r endEncoding];
    } else {
        [e setComputePipelineState:kernel(@"counts")];
        [e useResource:to usage:MTLResourceUsageWrite];
        [e executeCommandsInBuffer:list withRange:NSMakeRange(0, 4)];
        [e endEncoding];
    }
    drawn != NULL ? (*drawn = picture) : nil;
    return c;
}

/// The error, or nil and what came out is right
static NSError *run(id<MTLIndirectCommandBuffer> list, id<MTLBuffer> holder, BOOL draws)
{
    id<MTLBuffer> to = [gDevice newBufferWithLength:256 options:0];
    id<MTLTexture> picture = nil;
    id<MTLCommandBuffer> c = encoded(list, holder, draws, to, &picture, nil);
    [c commit];
    [c waitUntilCompleted];
    if (c.error == nil) {
        uint32_t pixels[256], right = 0;
        draws ? [picture getBytes:pixels bytesPerRow:64 fromRegion:MTLRegionMake2D(0, 0, 16, 16) mipmapLevel:0] : (void)0;
        for (uint32_t k = 0; k < (draws ? 256 : 32); k++) {
            right += draws ? pixels[k] == UINT32_MAX : ((const uint32_t *)to.contents)[k] == 5;
        }
        if (right != (draws ? 256 : 32)) {
            gWrong++;
            printf("nolist: WRONG: %s: no error, and %u of %u are right\n", draws ? "draws" : "dispatches", right, draws ? 256 : 32);
        }
    }
    return c.error;
}

static void tries(BOOL draws, void (*none)(unsigned, unsigned))
{
    const char *const what = draws ? "draws" : "dispatches";
    MTLIndirectCommandBufferDescriptor *d = [MTLIndirectCommandBufferDescriptor new];
    d.commandTypes = draws ? MTLIndirectCommandTypeDraw : MTLIndirectCommandTypeConcurrentDispatchThreads;
    d.inheritPipelineState = YES;
    draws ? (d.inheritBuffers = YES) : (d.maxKernelBufferBindCount = 1);
    id<MTLIndirectCommandBuffer> list = [gDevice newIndirectCommandBufferWithDescriptor:d maxCommandCount:4 options:0];
    id<MTLArgumentEncoder> a = [[gLibrary newFunctionWithName:@"writes"] newArgumentEncoderWithBufferIndex:0];
    id<MTLBuffer> holder = [gDevice newBufferWithLength:a.encodedLength options:0];
    [a setArgumentBuffer:holder offset:0];
    [[(id)gDevice pool] empty];
    none(0, 1u << 30);
    [a setIndirectCommandBuffer:list atIndex:0];
    none(UINT32_MAX, 0);
    for (int k = 0; k < 2; k++) {
        NSError *const error = run(list, holder, draws);
        if (error == nil || ![error.localizedDescription containsString:@"memory"] || [error.localizedDescription containsString:@"GPU"]) {
            gWrong++;
            printf("nolist: WRONG: %s, without memory for the list: %s\n", what, error == nil ? "nobody is told" : error.localizedDescription.UTF8String);
        }
    }
    // A command buffer that has the list as it was is still to run when the program puts the list, with memory again, into its next argument buffer
    id<MTLSharedEvent> event = [gDevice newSharedEvent];
    id<MTLBuffer> to = [gDevice newBufferWithLength:256 options:0];
    id<MTLCommandBuffer> waits = encoded(list, holder, draws, to, NULL, event);
    [waits commit];
    id<MTLBuffer> next = [gDevice newBufferWithLength:a.encodedLength options:0];
    [a setArgumentBuffer:next offset:0];
    [a setIndirectCommandBuffer:list atIndex:0];
    event.signaledValue = 1;
    [waits waitUntilCompleted];
    if (waits.error == nil) {
        gWrong++;
        printf("nolist: WRONG: %s, without memory for the list, which was asked for again before the command buffer ran: nobody is told\n", what);
    }
    NSError *const error = run(list, next, draws);
    if (error != nil) {
        gWrong++;
        printf("nolist: WRONG: %s, with memory again: %s\n", what, error.localizedDescription.UTF8String);
    }
}

int main(void)
{
    @autoreleasepool {
        id<MTLDevice> (*const soft)(void) = (id<MTLDevice> (*)(void))dlsym(RTLD_DEFAULT, "pretendDevice");
        void (*const none)(unsigned, unsigned) = (void (*)(unsigned, unsigned))dlsym(RTLD_DEFAULT, "softNone");
        gDevice = soft != NULL ? soft() : nil;
        NSError *error = nil;
        MTLCompileOptions *options = [MTLCompileOptions new];
        options.languageVersion = MTLLanguageVersion3_0;
        gLibrary = [gDevice newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;"
            "struct Lists { command_buffer list [[id(0)]]; };"
            "kernel void writes(device Lists &l [[buffer(0)]], device uint *to [[buffer(1)]], uint k [[thread_position_in_grid]]) { compute_command c(l.list, k); c.set_kernel_buffer(to + 8 * k, 0);"
            "    c.concurrent_dispatch_threads(uint3(8, 1, 1), uint3(8, 1, 1)); }"
            "kernel void writes_draws(device Lists &l [[buffer(0)]], uint k [[thread_position_in_grid]]) { render_command c(l.list, k); c.draw_primitives(primitive_type::triangle_strip, 0, 4, 1, k); }"
            "kernel void counts(device uint *to [[buffer(0)]], uint k [[thread_position_in_grid]]) { to[k] = 5; }"
            "vertex float4 quarter(uint k [[vertex_id]], uint n [[instance_id]]) { return float4(float(n & 1) - 1 + (k & 1), float(n >> 1) - 1 + (k >> 1), 0, 1); }"
            "fragment float4 white() { return 1; }" options:options error:&error];
        if (gLibrary == nil || none == NULL) {
            printf("nolist: FAILED: %s\n", error == nil ? "without the V3D in software" : error.description.UTF8String);
            return 1;
        }
        tries(NO, none);
        tries(YES, none);
        printf("nolist: %s\n", gWrong == 0 ? "ok" : "WRONG");
        return gWrong != 0;
    }
}
