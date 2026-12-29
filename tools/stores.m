// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// stores: what reads and writes of a threadgroup's memory cost, by the lines of 64 bytes that the 16 lanes of a SIMD group touch (tools/stores.metal has the kernels). A line for
// each: its name and the words between one thread and the next, the shortest of five times in ms, and the clocks of a slice for one access of a SIMD group, without what the sums alone take.
// Every sum is compared with the CPU's, and every word written is read again. stores.metallib has to lie beside the program. The last line is "stores: ok", or what failed.
//   stores [<MHz of the GPU, 960>] [<rounds, 200>] [<slices, 4>]
//   xcrun metal -mmacosx-version-min=26.0 -o stores.metallib tools/stores.metal; xcrun clang -fobjc-arc -framework Metal -framework Foundation -o stores tools/stores.m
#import <Metal/Metal.h>

enum { kGroup = 128, kThreads = 128 * 128, kWords = 4096, kShift = 260 }; // (four words further each time, and in another line)

int
main(int argc, char **argv)
{
    @autoreleasepool {
        NSError *error = nil;
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        id<MTLLibrary> library = [device newLibraryWithURL:[[[NSURL fileURLWithPath:@(argv[0])] URLByDeletingLastPathComponent] URLByAppendingPathComponent:@"stores.metallib"] error:&error];
        id<MTLCommandQueue> queue = [device newCommandQueue];
        id<MTLBuffer> out = [device newBufferWithLength:kThreads * 4 options:0];
        if (library == nil || queue == nil || out == nil) {
            printf("stores: FAILED: %s\n", error.localizedDescription.UTF8String ?: "no buffers");
            return 1;
        }
        const double mhz = argc > 1 ? atof(argv[1]) : 960;
        const uint32_t rounds = argc > 2 ? (uint32_t)atoi(argv[2]) : 200;
        const int slices = argc > 3 ? atoi(argv[3]) : 4;
        printf("on %s, %u rounds\n%-12s %10s %18s\n", device.name.UTF8String, rounds, "", "ms", "clocks an access");
        static const char *const names[] = {"sums", "reads", "writes", "fours"};
        bool right = true;
        double sums = 0;
        for (int k = 0; k < 4; k++) {
            for (uint32_t step = 1; step <= 16; step *= 2) {
                @autoreleasepool {
                    if ((k == 0 && step != 1) || (k == 3 && step < 4)) {
                        continue;
                    }
                    const uint32_t setup[3] = {rounds, step, kShift}, mask = k == 3 ? kWords - 4 : kWords - 1;
                    id<MTLComputePipelineState> state = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@(names[k])] error:&error];
                    double least = 1e9;
                    for (int time = 0; time < (argc > 2 ? 1 : 5) && state != nil; time++) {
                        id<MTLCommandBuffer> commands = [queue commandBuffer];
                        id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
                        [encoder setComputePipelineState:state];
                        [encoder setBuffer:out offset:0 atIndex:0];
                        [encoder setBytes:setup length:sizeof(setup) atIndex:1];
                        [encoder setThreadgroupMemoryLength:kWords * 4 atIndex:0];
                        [encoder dispatchThreads:MTLSizeMake(kThreads, 1, 1) threadsPerThreadgroup:MTLSizeMake(kGroup, 1, 1)];
                        [encoder endEncoding];
                        [commands commit];
                        [commands waitUntilCompleted];
                        if (commands.error != nil) {
                            error = commands.error;
                            state = nil;
                        }
                        least = MIN(least, (commands.GPUEndTime - commands.GPUStartTime) * 1e3);
                    }
                    if (state == nil) {
                        printf("%-7s %4u FAILED: %s\n", names[k], step, error.localizedDescription.UTF8String ?: "");
                        right = false;
                        continue;
                    }
                    uint32_t wrong = 0;
                    for (uint32_t lane = 0; lane < kGroup; lane++) {
                        uint32_t sum = 0;
                        for (uint32_t i = 0; i < rounds * 8; i++) {
                            sum += (lane * step + i * kShift) & mask;
                        }
                        for (uint32_t at = lane; at < kThreads; at += kGroup) {
                            wrong += ((const uint32_t *)out.contents)[at] != sum;
                        }
                    }
                    sums = k == 0 ? least : sums;
                    printf("%-7s %4u %10.3f %18.1f%s\n", names[k], step, least, (least - (k == 0 ? 0 : sums)) * 1e-3 * mhz * 1e6 * slices / (kThreads / 16) / rounds / 8, wrong != 0 ? "  WRONG" : "");
                    right = right && wrong == 0;
                    fflush(stdout);
                }
            }
        }
        printf(right ? "stores: ok\n" : "stores: FAILED\n");
        return !right;
    }
}
