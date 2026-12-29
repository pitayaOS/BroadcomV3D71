// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// knowns-gain <knowns-gain.metallib>: each kernel with 2, 5 and 9 rounds, for the log that tools/knowns.sh reads: with V3DKNOWNNOW a loop that is written out is a longer program for more rounds
#import <Metal/Metal.h>

int main(int argc, char **argv)
{
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        id<MTLLibrary> library = argc == 2 ? [device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:nil] : nil;
        id<MTLCommandQueue> queue = [device newCommandQueue];
        for (NSString *name in @[ @"sums", @"clamped" ]) {
            id<MTLComputePipelineState> state = [device newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:nil];
            if (state == nil)
                return 1;
            for (int rounds = 2; rounds <= 9; rounds += rounds == 2 ? 3 : 4) {
                id<MTLBuffer> buffer = [device newBufferWithLength:4096 options:0];
                id<MTLCommandBuffer> commands = [queue commandBuffer];
                id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
                [encoder setComputePipelineState:state];
                [encoder setBuffer:buffer offset:0 atIndex:0];
                [encoder setBuffer:buffer offset:2048 atIndex:1];
                [encoder setBytes:&rounds length:4 atIndex:2];
                [encoder setBuffer:buffer offset:1024 atIndex:3];
                [encoder dispatchThreads:MTLSizeMake(256, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
                [encoder endEncoding];
                [commands commit];
                [commands waitUntilCompleted];
            }
        }
        return 0;
    }
}
