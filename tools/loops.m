// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// loops <loops.metallib>: the kernels of tools/loops.metal with counts from 0 to 13 and some larger ones; a line for each with a sum over its results. tools/loops.sh compares them.
#import <Metal/Metal.h>

enum { kThreads = 256, kWords = 4096 };

int main(int argc, char **argv)
{
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        NSError *error = nil;
        id<MTLLibrary> library = argc == 2 ? [device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error] : nil;
        if (library == nil) {
            fprintf(stderr, "loops <loops.metallib>: %s\n", error.localizedDescription.UTF8String ?: "");
            return 2;
        }
        id<MTLCommandQueue> queue = [device newCommandQueue];
        id<MTLBuffer> words = [device newBufferWithLength:kWords * 4 options:0], other = [device newBufferWithLength:kWords * 4 options:0];
        for (uint32_t i = 0; i < kWords; i++) {
            ((uint32_t *)words.contents)[i] = (i + 1) * 2654435761u ^ i;
            ((uint32_t *)other.contents)[i] = (i + 3) * 2246822519u;
        }
        static const int counts[] = {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 31, 64, 100};
        for (NSString *name in [library.functionNames sortedArrayUsingSelector:@selector(compare:)]) {
            id<MTLComputePipelineState> state = [device newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:&error];
            if (state == nil) {
                printf("%s FAILED: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
                continue;
            }
            for (size_t k = 0; k < sizeof(counts) / sizeof(counts[0]); k++) {
                if (getenv("LOOPS") != NULL && counts[k] != atoi(getenv("LOOPS"))) { // only this count
                    continue;
                }
                @autoreleasepool {
                    id<MTLBuffer> out = [device newBufferWithLength:kThreads * 32 options:0];
                    id<MTLCommandBuffer> commands = [queue commandBuffer];
                    id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
                    const uint32_t from = 37;
                    [encoder setComputePipelineState:state];
                    [encoder setBuffer:out offset:0 atIndex:0];
                    [encoder setBuffer:other offset:0 atIndex:1];
                    [encoder setBuffer:words offset:0 atIndex:2];
                    [encoder setBytes:&counts[k] length:4 atIndex:3];
                    [encoder setBytes:&from length:4 atIndex:4];
                    [encoder setThreadgroupMemoryLength:256 atIndex:0];
                    [encoder dispatchThreads:MTLSizeMake(kThreads, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
                    [encoder endEncoding];
                    [commands commit];
                    [commands waitUntilCompleted];
                    uint64_t sum = 0xcbf29ce484222325;
                    for (size_t i = 0; i < kThreads; i++) {
                        sum = (sum ^ ((const uint32_t *)out.contents)[i]) * 0x100000001b3;
                    }
                    printf("%s %d %016llx%s\n", name.UTF8String, counts[k], sum, commands.error != nil ? " FAILED" : "");
                }
            }
        }
        return 0;
    }
}
