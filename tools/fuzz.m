// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  fuzz.m
//
//  fuzz --system <folder>, or fuzz <plug-in bundle> <folder>: each kernel of <folder>/fuzz.metallib once over the grid that
//  fuzz.txt gives it (tools/fuzz.py made both). With this Mac's GPU what it wrote goes to <folder>/reference; with the plug-in the
//  jobs go to <folder>/jobs (V3DLISTS), for tools/linux-gpu.sh, and a line for each says which job it is or why there is none.
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import "BroadcomV3D71Interface.h"

@interface NSObject (WhatMetalCalls)
- (id)initWithInfo:(const struct BroadcomV3D71Info *)info;
- (void)_setAcceleratorService:(id)service;
- (void)initLimits;
- (void)initFeatureQueries;
- (void)initWorkarounds;
@end

static id<MTLDevice> ours(NSString *bundle, NSString *jobs)
{
    NSError *error = nil;
    Class class = [[NSBundle bundleWithPath:bundle] loadAndReturnError:&error] ? NSClassFromString(@"BroadcomV3D71Device") : Nil;
    const uint32_t patch = getenv("V3DPATCH") != NULL ? (uint32_t)atoi(getenv("V3DPATCH")) : 7;
    const struct BroadcomV3D71Info info = {.interfaceVersion = kBroadcomV3D71InterfaceVersion, .patch = patch, .cores = 1, .slices = 4, .qpus = 16,
                                           .virtualAddressBits = 36, .physicalAddressBits = 36, .vertexBytes = 65536};
    id device = class != Nil ? [[class alloc] initWithInfo:&info] : nil;
    [device _setAcceleratorService:nil];
    [device initLimits];
    [device initFeatureQueries];
    [device initWorkarounds];
    setenv("V3DLISTS", jobs.UTF8String, 1);
    return device;
}

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        if (argc != 3) {
            fprintf(stderr, "fuzz --system|<bundle> <folder>\n");
            return 1;
        }
        const BOOL system = strcmp(argv[1], "--system") == 0;
        NSString *folder = @(argv[2]);
        id<MTLDevice> device = system ? MTLCreateSystemDefaultDevice() : ours(@(argv[1]), [folder stringByAppendingString:@"/jobs"]);
        NSError *error = nil;
        id<MTLLibrary> library = [device newLibraryWithURL:[NSURL fileURLWithPath:[folder stringByAppendingString:@"/fuzz.metallib"]] error:&error];
        NSData *in = [NSData dataWithContentsOfFile:[folder stringByAppendingString:@"/in.raw"]];
        NSString *names = [NSString stringWithContentsOfFile:[folder stringByAppendingString:@"/fuzz.txt"] encoding:NSUTF8StringEncoding error:NULL];
        if (library == nil || in == nil || names == nil) {
            fprintf(stderr, "fuzz: no device, or no kernels: %s\n", error.localizedDescription.UTF8String);
            return 1;
        }
        id<MTLBuffer> input = [device newBufferWithBytes:in.bytes length:in.length options:MTLResourceStorageModeShared];
        id<MTLCommandQueue> queue = [device newCommandQueue];
        int job = 0;
        for (NSString *line in [names componentsSeparatedByString:@"\n"]) {
            @autoreleasepool {
                NSArray<NSString *> *w = [line componentsSeparatedByString:@" "];
                if (w.count != 7) continue;
                const NSTimeInterval begun = NSDate.timeIntervalSinceReferenceDate;
                id<MTLFunction> function = [library newFunctionWithName:w[0]];
                id<MTLComputePipelineState> state = function != nil ? [device newComputePipelineStateWithFunction:function error:&error] : nil;
                if (state == nil) {
                    printf("refused %s: %s\n", w[0].UTF8String, error.localizedDescription.UTF8String);
                    continue;
                }
                const MTLSize grid = MTLSizeMake(w[1].integerValue, w[2].integerValue, w[3].integerValue);
                const MTLSize size = MTLSizeMake(w[4].integerValue, w[5].integerValue, w[6].integerValue);
                id<MTLBuffer> out = [device newBufferWithLength:grid.width * grid.height * grid.depth * 32 options:MTLResourceStorageModeShared];
                id<MTLBuffer> sum = [device newBufferWithLength:256 options:MTLResourceStorageModeShared];
                id<MTLCommandBuffer> commands = [queue commandBuffer];
                id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
                [encoder setComputePipelineState:state];
                [encoder setBuffer:input offset:0 atIndex:0];
                [encoder setBuffer:out offset:0 atIndex:1];
                [encoder setBuffer:input offset:0 atIndex:2];
                [encoder setBuffer:sum offset:0 atIndex:3];
                [encoder setThreadgroupMemoryLength:1024 atIndex:0];
                [encoder dispatchThreads:grid threadsPerThreadgroup:size];
                [encoder endEncoding];
                [commands commit];
                [commands waitUntilCompleted];
                NSString *file = [NSString stringWithFormat:@"%@/jobs/compute-%03d.txt", folder, job];
                if (system ? commands.error != nil : ![NSFileManager.defaultManager fileExistsAtPath:file]) {
                    printf("refused %s: %s\n", w[0].UTF8String, commands.error.localizedDescription.UTF8String);
                } else if (system) {
                    [[NSData dataWithBytes:out.contents length:out.length] writeToFile:[NSString stringWithFormat:@"%@/reference/%@.1.raw", folder, w[0]] atomically:YES];
                    [[NSData dataWithBytes:sum.contents length:sum.length] writeToFile:[NSString stringWithFormat:@"%@/reference/%@.3.raw", folder, w[0]] atomically:YES];
                } else {
                    printf("job %d %s\n", job++, w[0].UTF8String);
                    const NSTimeInterval took = NSDate.timeIntervalSinceReferenceDate - begun;
                    if (took > 5) printf("slow %s: %.1f s to compile\n", w[0].UTF8String, took);
                }
                fflush(stdout);
            }
        }
        return 0;
    }
}
