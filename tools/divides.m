// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// divides <metallib>: divisions of whole numbers by the GPU, each beside this computer's processor, and how near the GPU's reciprocal is: divide_small() in
// compiler/sharing.c counts on two steps at most. A few seconds.
#import <Metal/Metal.h>
#include "divides.h"

struct given { uint32_t from, salt; int32_t a, b, c; };
enum { kMany = 1 << 20 };
static id<MTLDevice> gDevice;
static id<MTLLibrary> gLibrary;
static id<MTLCommandQueue> gQueue;
static id<MTLBuffer> gOut;
static uint64_t gWrong;

/// `counts`: from a buffer, as threadgroups
static BOOL run(NSString *name, struct given g, MTLSize grid, MTLSize group, BOOL counts)
{
    NSError *error = nil;
    static NSMutableDictionary *states;
    states = states ?: [NSMutableDictionary dictionary];
    id<MTLComputePipelineState> state = states[name] ?: [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:name] error:&error];
    states[name] = state;
    id<MTLCommandBuffer> commands = [gQueue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
    memset(gOut.contents, 0, gOut.length);
    [encoder setComputePipelineState:state];
    [encoder setBuffer:gOut offset:0 atIndex:0];
    [encoder setBytes:&g length:sizeof(g) atIndex:1];
    if (counts) {
        const uint32_t many[3] = {(uint32_t)((grid.width + group.width - 1) / group.width), (uint32_t)((grid.height + group.height - 1) / group.height), 1};
        [encoder dispatchThreadgroupsWithIndirectBuffer:[gDevice newBufferWithBytes:many length:12 options:0] indirectBufferOffset:0 threadsPerThreadgroup:group];
    } else {
        [encoder dispatchThreads:grid threadsPerThreadgroup:group];
    }
    [encoder endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
    if (state == nil || commands.error != nil) {
        printf("%s: %s\n", name.UTF8String, (error ?: commands.error).localizedDescription.UTF8String);
        gWrong++;
        return NO;
    }
    return YES;
}

static void say(const char *what, uint64_t wrong, uint64_t of)
{
    printf("%-72s %llu of %llu wrong\n", what, wrong, of);
    gWrong += wrong;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        gDevice = MTLCreateSystemDefaultDevice();
        gLibrary = argc < 2 ? nil : [gDevice newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:NULL];
        gQueue = [gDevice newCommandQueue];
        gOut = [gDevice newBufferWithLength:4 * (kMany + 4096) options:0];
        const uint32_t *out = gOut.contents;
        if (gLibrary == nil) {
            return fprintf(stderr, "divides: which metallib?\n"), 2;
        }
        printf("on %s\n", gDevice.name.UTF8String);
        // every float from 1 to 2, and a part of those from 2^23 on, as most divisors are smaller
        uint64_t steps[9] = {0};
        for (uint32_t part = 0; part < 9; part++) {
            const uint32_t from = part < 8 ? 0x3f800000 + part * kMany : 0x4b000000;
            if (!run(@"reciprocals", (struct given){.from = from}, MTLSizeMake(kMany, 1, 1), MTLSizeMake(256, 1, 1), NO)) {
                break;
            }
            for (uint32_t i = 0; i < kMany; i++) {
                const uint32_t bits = from + i;
                float x, near;
                memcpy(&x, &bits, 4);
                near = 1.0f / x;
                uint32_t wanted;
                memcpy(&wanted, &near, 4);
                const int64_t apart = (int64_t)out[i] - wanted;
                steps[apart < -4 ? 0 : apart > 4 ? 8 : apart + 4]++;
            }
        }
        printf("reciprocals beside the nearest float, in steps: -3 or more %llu, -2 %llu, -1 %llu, the same %llu, 1 %llu, 2 %llu, 3 or more %llu\n", steps[0] + steps[1], steps[2], steps[3], steps[4],
               steps[5], steps[6], steps[7] + steps[8]);
        gWrong += steps[0] + steps[1] + steps[7] + steps[8];
        static const int32_t by[5][3] = {{9, 16, 5}, {-7, 3, -11}, {1, 1, 1}, {4097, -13, 640}, {2, 0x7fffffff, 3}};
        for (int k = 0; k < 5; k++) {
            const struct given g = {k * kMany, 12345u * k, by[k][0], by[k][1], by[k][2]};
            uint64_t wrong = 0;
            for (uint32_t i = run(@"numbers", g, MTLSizeMake(kMany, 1, 1), MTLSizeMake(256, 1, 1), NO) ? 0 : kMany; i < kMany; i++) {
                wrong += out[i] != divided(i + g.from, g.salt, g.a, g.b, g.c);
            }
            say([NSString stringWithFormat:@"numbers below 2^24 by %d, %d, %d and others", by[k][0], by[k][1], by[k][2]].UTF8String, wrong, kMany);
        }
        // grids that end below 2^24, at the most that a program counts on, and beyond
        static const uint32_t ends[4] = {1 << 20, (1 << 24) - 1024, (1 << 24) + 4000, (1 << 25) + 77};
        for (int k = 0; k < 8; k++) {
            const uint32_t end = ends[k / 2], from = end - 4000;
            const struct given g = {from, 0, 9, 16, 5};
            uint64_t wrong = 0;
            for (uint32_t p = run(@"places", g, MTLSizeMake(end, 1, 1), MTLSizeMake(1024, 1, 1), k % 2) ? from : end; p < end; p++) {
                wrong += out[p - from] != place_divided(p, g.a, g.b, g.c);
            }
            say([NSString stringWithFormat:@"places of a grid of %u threads%s", end, k % 2 ? ", from a buffer" : ""].UTF8String, wrong, 4000);
        }
        const struct given g = {1000, 0, 3, 7, 5};
        uint64_t wrong = 0;
        for (uint32_t p = run(@"rows", g, MTLSizeMake(16, 1300, 1), MTLSizeMake(16, 8, 1), NO) ? 0 : 4800; p < 4800; p++) {
            wrong += out[p] != place_divided(1000 + p / 16, g.a, g.b, g.c) + p % 16;
        }
        say("places in a row", wrong, 4800);
        printf("divides: %s\n", gWrong == 0 ? "ok" : "FAILED");
        return gWrong != 0;
    }
}
