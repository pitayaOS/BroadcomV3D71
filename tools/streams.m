// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// streams: words that are the same for all lanes, from a constant buffer (the V3D's stream of uniforms) and from a device buffer (a lookup): tools/streams.metal. First whether a stream that
// reads a buffer to its last word touches what lies behind it: buffers of whole pages, of which every other one has been let go. Then times, of which the shortest of five counts.
// Some seconds. The last line is "streams: ok", or what was wrong.
//   xcrun metal -mmacosx-version-min=26.0 -o streams.metallib tools/streams.metal; xcrun clang -fobjc-arc -framework Metal -framework Foundation -o streams tools/streams.m
#import <Metal/Metal.h>

enum { kTimes = 5, kThreads = 0x1000, kGroup = 64, kVectors = 1 << 20, kPages = 64 };
static id<MTLDevice> device;
static id<MTLLibrary> library;
static id<MTLCommandQueue> queue;

static id<MTLComputePipelineState> stateOf(NSString *name)
{
    NSError *error = nil;
    id<MTLComputePipelineState> state = [device newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:&error];
    if (state == nil) {
        printf("streams: FAILED: %s: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
        exit(1);
    }
    return state;
}

/// Runs it, and says how many ms the GPU took; below 0 if it failed
static double run(id<MTLComputePipelineState> state, id<MTLBuffer> in, id<MTLBuffer> out, uint32_t rounds, uint32_t mask, uint32_t threads)
{
    @autoreleasepool {
        const uint32_t numbers[4] = {rounds, mask, 0, 0};
        id<MTLCommandBuffer> commands = [queue commandBuffer];
        id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
        [encoder setComputePipelineState:state];
        [encoder setBuffer:in offset:0 atIndex:0];
        [encoder setBuffer:out offset:0 atIndex:1];
        [encoder setBytes:numbers length:sizeof(numbers) atIndex:2];
        [encoder setBuffer:in offset:0 atIndex:3];
        [encoder dispatchThreadgroups:MTLSizeMake(threads / kGroup, 1, 1) threadsPerThreadgroup:MTLSizeMake(kGroup, 1, 1)];
        [encoder endEncoding];
        [commands commit];
        [commands waitUntilCompleted];
        if (commands.error != nil) {
            printf("  a dispatch failed: %s\n", commands.error.localizedDescription.UTF8String);
            return -1;
        }
        return (commands.GPUEndTime - commands.GPUStartTime) * 1e3;
    }
}

/// How many results were wrong or not there
static unsigned ends(id<MTLBuffer> out)
{
    unsigned wrong = 0;
    id<MTLComputePipelineState> whole = stateOf(@"whole"), last = stateOf(@"last");
    for (uint32_t pages = 1; pages <= 4; pages *= 2) {
        const uint32_t words = pages * 4096;
        NSMutableArray<id<MTLBuffer>> *buffers = [NSMutableArray array];
        @autoreleasepool {
            NSMutableArray<id<MTLBuffer>> *all = [NSMutableArray array];
            for (unsigned k = 0; k < kPages; k++) {
                id<MTLBuffer> one = [device newBufferWithLength:words * 4 options:MTLResourceStorageModeShared];
                for (uint32_t i = 0; i < words; i++) {
                    ((uint32_t *)one.contents)[i] = i * 2654435761u + k;
                }
                [all addObject:one];
                run(last, one, out, words / 4, 0, kGroup); // (the GPU has seen each)
            }
            for (unsigned k = 0; k < kPages; k += 2) {
                [buffers addObject:all[k]];
            }
        }
        for (unsigned k = 0; k < buffers.count; k++) {
            uint32_t sum = 0;
            const uint32_t *const has = buffers[k].contents;
            for (uint32_t i = 0; i < words; i++) {
                sum += has[i];
            }
            memset(out.contents, 0xee, kGroup * 4);
            const bool ran = run(whole, buffers[k], out, words / 4, 0, kGroup) >= 0;
            bool right = ran && ((uint32_t *)out.contents)[0] == sum && ((uint32_t *)out.contents)[kGroup - 1] == sum;
            right &= run(last, buffers[k], out, words / 4, 0, kGroup) >= 0 && ((uint32_t *)out.contents)[0] == has[words - 1];
            wrong += !right;
        }
        printf("%u KB, read to the last word, with others let go beside: %u of %lu wrong\n", words / 256, wrong, buffers.count);
    }
    return wrong;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        NSError *error = nil;
        device = MTLCreateSystemDefaultDevice();
        library = [device newLibraryWithURL:[[[NSURL fileURLWithPath:@(argv[0])] URLByDeletingLastPathComponent] URLByAppendingPathComponent:@"streams.metallib"] error:&error];
        queue = [device newCommandQueue];
        id<MTLBuffer> in = [device newBufferWithLength:16 * kVectors options:MTLResourceStorageModeShared], out = [device newBufferWithLength:4 * kThreads options:MTLResourceStorageModeShared];
        if (library == nil || in == nil || out == nil) {
            printf("streams: FAILED: %s\n", error.localizedDescription.UTF8String ?: "no buffers");
            return 1;
        }
        for (uint32_t i = 0; i < 4 * kVectors; i++) {
            ((uint32_t *)in.contents)[i] = (i * 2654435761u >> 9) | 0x3f000000; // (as a float: from 0.5 up to 2)
        }
        printf("on %s\n", device.name.UTF8String);
        unsigned wrong = ends(out);
        const uint32_t less = argc > 1 ? (uint32_t)MAX(1, atoi(argv[1])) : 1, threads = MAX(kGroup, kThreads / less); // for a GPU in software: a so many-th of the threads and of the rounds
        uint32_t *const kept = malloc(4 * kThreads);
        printf("%-8s %9s  %9s %9s   ms; %u threads, 1000 and 2000 rounds\n", "what", "of KB", "stream", "lookup", threads);
        for (NSString *what in @[ @"after", @"lines", @"jumps", @"beside", @"filter" ]) {
            id<MTLComputePipelineState> states[2] = {stateOf([what stringByAppendingString:@"_stream"]), stateOf([what stringByAppendingString:@"_lookup"])};
            for (uint32_t mask = 0x3f; mask < 0x4000; mask = mask * 16 + 15) { // 1, 16, 256 KB
                double best[2][2] = {{1e9, 1e9}, {1e9, 1e9}};
                for (int turn = 0; turn < kTimes; turn++) {
                    for (int longer = 0; longer < 2; longer++) {
                        for (int way = 0; way < 2; way++) {
                            const double ms = run(states[way], in, out, (longer ? 2000 : 1000) / less, mask, threads);
                            best[way][longer] = ms < 0 ? -1 : MIN(best[way][longer], ms);
                            if (way == 0) {
                                memcpy(kept, out.contents, 4 * threads);
                            } else if (memcmp(kept, out.contents, 4 * threads) != 0) {
                                wrong++;
                            }
                        }
                    }
                }
                printf("%-8s %9u  %9.3f %9.3f   %9.3f %9.3f\n", what.UTF8String, (mask + 1) / 64, best[0][0], best[1][0], best[0][1], best[1][1]);
            }
        }
        printf(wrong == 0 ? "streams: ok\n" : "streams: FAILED: %u results are others\n", wrong);
        return wrong != 0;
    }
}
