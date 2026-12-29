// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  unchanged.m
//
//  unchanged <plug-in bundle> <scenes.metallib>: a descriptor that a program gives the driver is afterwards equal to what it was, and has the same
//  hash. Programs keep what they made by descriptor, Apple's OpenGL for one: if asking changes it they never find it, and make it anew each time.
//  Without a kext (V3DPRETEND). Exit 0 when all hold.
//
#import <Metal/Metal.h>
#import "BroadcomV3D71Interface.h"

@interface NSObject (WhatMetalCalls)
- (id)initWithInfo:(const struct BroadcomV3D71Info *)info;
- (void)_setAcceleratorService:(id)service;
- (void)initLimits;
- (void)initFeatureQueries;
- (void)initWorkarounds;
@end

static int gFailed, gChecked;

static void check(const char *what, NSObject<NSCopying> *descriptor, id (^make)(void))
{
    NSObject *before = [descriptor copyWithZone:nil];
    const NSUInteger hash = descriptor.hash;
    if (![before isEqual:descriptor]) {
        printf("%s: FAILED: a copy is not equal even before\n", what);
        gFailed++;
        return;
    }
    id made = make();
    const BOOL equal = [before isEqual:descriptor] && [descriptor isEqual:before], same = hash == descriptor.hash;
    printf("%s: %s%s%s\n", what, made == nil ? "FAILED: nothing was made " : "", equal ? "" : "FAILED: no longer equal ", same ? "" : "FAILED: another hash");
    gFailed += made == nil || !equal || !same;
    gChecked++;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc != 3) {
            fprintf(stderr, "unchanged <plug-in bundle> <scenes.metallib>\n");
            return 2;
        }
        setenv("V3DPRETEND", "1", 1);
        [[NSBundle bundleWithPath:@(argv[1])] load];
        const struct BroadcomV3D71Info info = {.interfaceVersion = kBroadcomV3D71InterfaceVersion, .patch = 7, .cores = 1, .slices = 4, .qpus = 16,
                                               .virtualAddressBits = 36, .physicalAddressBits = 36, .vertexBytes = 65536};
        id<MTLDevice> device = [[NSClassFromString(@"BroadcomV3D71Device") alloc] initWithInfo:&info];
        [(id)device _setAcceleratorService:nil];
        [(id)device initLimits];
        [(id)device initFeatureQueries];
        [(id)device initWorkarounds];
        id<MTLLibrary> library = [device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[2])] error:nil];
        NSError *source = nil;
        id<MTLLibrary> own = [device newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\n"
                                                           "vertex float4 v(uint i [[vertex_id]]) { return float4(i & 1, i >> 1, 0, 1); }\n"
                                                           "fragment float4 f() { return 1; }\n"
                                                           "kernel void k(device uint *b [[buffer(0)]], uint i [[thread_position_in_grid]]) { b[i] = i; }\n"
                                                  options:nil error:&source];
        if (own == nil) {
            printf("unchanged: FAILED: no functions: %s\n", source.localizedDescription.UTF8String);
            return 1;
        }
        // without a descriptor of vertices, as OpenGL's own functions are drawn with, and with one
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [own newFunctionWithName:@"v"];
        d.fragmentFunction = [own newFunctionWithName:@"f"];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        MTLRenderPipelineDescriptor *r = [d copy], *a = [d copy]; // now: a driver that changes the first would hide what it does to them
        check("a render pipeline", d, ^id { return [device newRenderPipelineStateWithDescriptor:d error:nil]; });
        check("a render pipeline, with its reflection", r, ^id {
            MTLRenderPipelineReflection *reflection = nil;
            return [device newRenderPipelineStateWithDescriptor:r options:MTLPipelineOptionBindingInfo reflection:&reflection error:nil];
        });
        check("a render pipeline for a handler", a, ^id {
            __block id made = nil;
            dispatch_semaphore_t done = dispatch_semaphore_create(0);
            [device newRenderPipelineStateWithDescriptor:a completionHandler:^(id<MTLRenderPipelineState> state, __unused NSError *error) {
                made = state;
                dispatch_semaphore_signal(done);
            }];
            dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
            return made;
        });
        MTLRenderPipelineDescriptor *w = [MTLRenderPipelineDescriptor new];
        w.vertexFunction = [library newFunctionWithName:@"scene_vertex"];
        w.fragmentFunction = [library newFunctionWithName:@"scene_sample"];
        w.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        MTLVertexDescriptor *v = [MTLVertexDescriptor vertexDescriptor];
        v.attributes[0].format = MTLVertexFormatFloat3;
        v.attributes[1].format = MTLVertexFormatFloat4;
        v.attributes[1].offset = 12;
        v.layouts[0].stride = 28;
        w.vertexDescriptor = v;
        check("a render pipeline with vertices", w, ^id { return [device newRenderPipelineStateWithDescriptor:w error:nil]; });
        MTLComputePipelineDescriptor *c = [MTLComputePipelineDescriptor new];
        c.computeFunction = [own newFunctionWithName:@"k"];
        check("a compute pipeline", c, ^id { return [device newComputePipelineStateWithDescriptor:c options:0 reflection:nil error:nil]; });
        MTLDepthStencilDescriptor *z = [MTLDepthStencilDescriptor new];
        z.depthCompareFunction = MTLCompareFunctionLess;
        check("a depth state", z, ^id { return [device newDepthStencilStateWithDescriptor:z]; });
        MTLSamplerDescriptor *s = [MTLSamplerDescriptor new];
        check("a sampler", s, ^id { return [device newSamplerStateWithDescriptor:s]; });
        MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:64 height:64 mipmapped:NO];
        check("a texture", t, ^id { return [device newTextureWithDescriptor:t]; });
    }
    printf("unchanged: %d kinds, %d FAILED\n", gChecked, gFailed);
    return gFailed != 0;
}
