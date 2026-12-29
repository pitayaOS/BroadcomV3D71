// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// waits: what a loop waits for: lookups beside each other, lookups one after the other, and barriers, with four threads on a processor and with two (tools/waits.metal has
// the kernels). A line for each: its name, the shortest of five times in ms, and the clocks of a processor that one SIMD group's round took of it, at the clock rate given.
// waits.metallib has to lie beside the program. The last line is "waits: ok", or what failed (the time of a job that failed is none).
//   waits [<MHz of the GPU, 960>] [<rounds, 200>]
//   xcrun metal -mmacosx-version-min=26.0 -o waits.metallib tools/waits.metal; xcrun clang -fobjc-arc -framework Metal -framework Foundation -o waits tools/waits.m
#import <Metal/Metal.h>

enum { kGroup = 128, kThreads = 128 * 128 };

int
main(int argc, char **argv)
{
    @autoreleasepool {
        NSError *error = nil;
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        id<MTLLibrary> library = [device newLibraryWithURL:[[[NSURL fileURLWithPath:@(argv[0])] URLByDeletingLastPathComponent] URLByAppendingPathComponent:@"waits.metallib"] error:&error];
        id<MTLCommandQueue> queue = [device newCommandQueue];
        // (64 bytes more: in software nothing is known of what lies behind whole pages)
        id<MTLBuffer> in = [device newBufferWithLength:64 * 16 + 64 options:0], out = [device newBufferWithLength:kThreads * 4 + 64 options:0];
        if (library == nil || queue == nil || in == nil || out == nil) {
            printf("waits: FAILED: %s\n", error.localizedDescription.UTF8String ?: "no buffers");
            return 1;
        }
        for (int i = 0; i < 64 * 4; i++) {
            ((float *)in.contents)[i] = i % 4 == 3 ? 0 : (float)(i % 7) / 1024;
        }
        const double mhz = argc > 1 ? atof(argv[1]) : 960;
        const uint32_t setup[2] = {argc > 2 ? (uint32_t)atoi(argv[2]) : 200, 60};
        const int processors = 16; // four slices; with three of them the last column is a quarter too large, for all lines alike
        printf("on %s, %u rounds\n%-18s %10s %18s\n", device.name.UTF8String, setup[0], "", "ms", "clocks a round");
        static const char *const names[] = {"sums", "look2", "look6", "chain2", "chain6", "bars", "look6_bars"};
        bool right = true;
        for (int live = 0; live < 2; live++) {
            for (size_t k = 0; k < sizeof(names) / sizeof(names[0]); k++) {
                @autoreleasepool {
                    NSString *name = [NSString stringWithFormat:@"%s_%s", live ? "many" : "few", names[k]];
                    id<MTLComputePipelineState> state = [device newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:&error];
                    double least = 1e9;
                    for (int time = 0; time < (argc > 2 ? 1 : 5) && state != nil; time++) {
                        id<MTLCommandBuffer> commands = [queue commandBuffer];
                        id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
                        [encoder setComputePipelineState:state];
                        [encoder setBuffer:in offset:0 atIndex:0];
                        [encoder setBuffer:out offset:0 atIndex:1];
                        [encoder setBytes:setup length:sizeof(setup) atIndex:2];
                        [encoder setThreadgroupMemoryLength:kGroup * 4 atIndex:0];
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
                        printf("%-18s FAILED: %s\n", name.UTF8String, error.localizedDescription.UTF8String ?: "");
                        right = false;
                        continue;
                    }
                    printf("%-18s %10.3f %18.0f\n", name.UTF8String, least, least * 1e-3 * mhz * 1e6 * processors / (kThreads / 16) / setup[0]);
                    fflush(stdout);
                }
            }
        }
        printf(right ? "waits: ok\n" : "waits: FAILED\n");
        return !right;
    }
}
