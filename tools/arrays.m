// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// arrays <metallib>: each kernel of tools/arrays.metal over 4096 threads: what it wrote, a line for each thread. See tools/arrays.sh
#import <Metal/Metal.h>

int main(int argc, char **argv)
{
    @autoreleasepool {
        NSError *error = nil;
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        id<MTLLibrary> library = argc < 2 ? nil : [device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error];
        id<MTLCommandQueue> queue = [device newCommandQueue];
        id<MTLBuffer> in = [device newBufferWithLength:4 * 4300 options:0], out = [device newBufferWithLength:4 * 4096 options:0];
        const uint32_t many = 9;
        for (uint32_t i = 0, random = 7; i < 4300; i++) {
            random = random * 1664525 + 1013904223;
            ((uint32_t *)in.contents)[i] = random ^ random >> 13;
        }
        if (library == nil) {
            fprintf(stderr, "arrays: %s\n", error.localizedDescription.UTF8String ?: "which metallib?");
            return 2;
        }
        for (NSString *name in [library.functionNames sortedArrayUsingSelector:@selector(compare:)]) {
            memset(out.contents, 0, out.length);
            id<MTLComputePipelineState> state = [device newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:&error];
            if (state == nil) {
                printf("%s: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
                continue;
            }
            id<MTLCommandBuffer> commands = [queue commandBuffer];
            id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
            [encoder setComputePipelineState:state];
            [encoder setBuffer:in offset:0 atIndex:0];
            [encoder setBuffer:out offset:0 atIndex:1];
            [encoder setBytes:&many length:4 atIndex:2];
            [encoder dispatchThreadgroups:MTLSizeMake(256, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
            [encoder endEncoding];
            [commands commit];
            [commands waitUntilCompleted];
            for (int i = 0; i < 4096; i++) {
                printf("%s %d %08x\n", name.UTF8String, i, ((const uint32_t *)out.contents)[i]);
            }
        }
    }
    return 0;
}
