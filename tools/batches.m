// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// batches: ways for a convolution to fetch its tables and wait for them (tools/batches.metal says which). A line for each way: the shortest of seven times in ms, the
// clocks of a slice for 16 threads, and a number of all bits of the result, which has to be the same everywhere.
// batches.metallib has to lie beside the program. ONLY=<way>: that one alone. The last line is "batches: ok", or what failed.
//   batches [<MHz of the GPU, 960>] [<times>] [<lines of pixels, 128; fewer for the GPU in software>]
//   xcrun metal -mmacosx-version-min=26.0 -o batches.metallib tools/batches.metal; xcrun clang -fobjc-arc -framework Metal -framework Foundation -o batches tools/batches.m
#import <Metal/Metal.h>

enum { kPixels = 128, kChannels = 32, kWide = kPixels + 2, kTaps = 9 };

int
main(int argc, char **argv)
{
    @autoreleasepool {
        NSError *error = nil;
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        id<MTLLibrary> library = [device newLibraryWithURL:[[[NSURL fileURLWithPath:@(argv[0])] URLByDeletingLastPathComponent] URLByAppendingPathComponent:@"batches.metallib"] error:&error];
        id<MTLCommandQueue> queue = [device newCommandQueue];
        // (64 bytes more: in software nothing is known of what lies behind whole pages)
        const NSUInteger inputs = kWide * kWide * kChannels, weights = kChannels * kChannels * kTaps, outputs = kPixels * kPixels * kChannels;
        id<MTLBuffer> in = [device newBufferWithLength:inputs * 2 + 64 options:0], with = [device newBufferWithLength:weights * 2 + 64 options:0], out = [device newBufferWithLength:outputs * 2 + 64 options:0];
        if (library == nil || queue == nil || in == nil || with == nil || out == nil) {
            printf("batches: FAILED: %s\n", error.localizedDescription.UTF8String ?: "no buffers");
            return 1;
        }
        // small whole numbers over a power of two: every sum is exact, in whatever order
        for (NSUInteger k = 0; k < inputs; k++) {
            ((__fp16 *)in.contents)[k] = (__fp16)((int)(k * 2654435761u >> 28) - 8) / 8;
        }
        for (NSUInteger k = 0; k < weights; k++) {
            ((__fp16 *)with.contents)[k] = (__fp16)((int)(k * 2246822519u >> 29) - 4) / 8;
        }
        const double mhz = argc > 1 ? atof(argv[1]) : 960;
        const int times = argc > 2 ? atoi(argv[2]) : 7, slices = 4, lines = argc > 3 ? MAX(2, atoi(argv[3])) : kPixels;
        printf("on %s\n%-10s %10s %22s   %s\n", device.name.UTF8String, "way", "ms", "slice clocks per 16", "result");
        static const struct { const char *name; NSUInteger tables; } ways[] = {{"twice", 1}, {"turns", 2}, {"ahead", 2}, {"batch2", 2}, {"batch4", 4}};
        uint64_t before = 0;
        bool right = true;
        for (size_t k = 0; k < sizeof(ways) / sizeof(ways[0]); k++) {
            if (getenv("ONLY") != NULL && strcmp(getenv("ONLY"), ways[k].name) != 0) {
                continue;
            }
            @autoreleasepool {
                id<MTLComputePipelineState> state = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@(ways[k].name)] error:&error];
                double least = 1e9;
                memset(out.contents, 0, out.length);
                for (int time = 0; time < times && state != nil; time++) {
                    id<MTLCommandBuffer> commands = [queue commandBuffer];
                    id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
                    [encoder setComputePipelineState:state];
                    [encoder setBuffer:in offset:0 atIndex:0];
                    [encoder setBuffer:with offset:0 atIndex:1];
                    [encoder setBuffer:out offset:0 atIndex:2];
                    [encoder setThreadgroupMemoryLength:ways[k].tables * 512 atIndex:0];
                    [encoder dispatchThreadgroups:MTLSizeMake(kPixels / 4, (NSUInteger)lines / 2, 1) threadsPerThreadgroup:MTLSizeMake(128, 1, 1)];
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
                    printf("%-10s FAILED: %s\n", ways[k].name, error.localizedDescription.UTF8String ?: "");
                    right = false;
                    continue;
                }
                uint64_t sum = 14695981039346656037ull;
                for (NSUInteger i = 0; i < outputs; i++) {
                    sum = (sum ^ ((const uint16_t *)out.contents)[i]) * 1099511628211ull;
                }
                const bool same = before == 0 || sum == before;
                before = sum;
                right = right && same;
                printf("%-10s %10.3f %22.0f   %016llx%s\n", ways[k].name, least, least * 1e-3 * mhz * 1e6 * slices / (kPixels * lines / 8 * 8), sum, same ? "" : "   FAILED: another result");
                fflush(stdout);
            }
        }
        printf(right ? "batches: ok\n" : "batches: FAILED\n");
        return !right;
    }
}
