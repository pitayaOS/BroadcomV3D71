// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// knowns <metallib> [cost | ends | floats | <rounds>]: kernels whose arguments come with setBytes, again and again and changed by a byte, beside the processor. The driver makes programs of their own for
// such arguments (BroadcomV3D71Known.h); a program for other bytes than those of its dispatch would give a wrong number here, whichever byte it is.
// <rounds>: of the longer jobs at the end, 2000 or, for a GPU in software, fewer. cost: how long the encoding of a dispatch takes where the arguments change every time, and where they never do
#import <Metal/Metal.h>
#include "knowns.h"

static id<MTLDevice> gDevice;
static id<MTLLibrary> gLibrary;
static id<MTLCommandQueue> gQueue;
static _Atomic uint64_t gChecks, gWrong;

static id<MTLComputePipelineState> stateOf(NSString *name)
{
    NSError *error = nil;
    id<MTLComputePipelineState> state = [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:name] error:&error];
    if (state == nil) {
        printf("knowns: FAILED: %s: %s\n", name.UTF8String, error.description.UTF8String);
        exit(1);
    }
    return state;
}

struct given { struct sizes sizes; uint32_t more[kMore]; };

static struct given first(uint32_t salt)
{
    struct given g;
    uint32_t s = salt * 7919 + 12345;
    for (int i = 0; i < 16; i++) { g.sizes.of[i] = s = s * 1664525u + 1013904223u; }
    for (int i = 0; i < kMore; i++) { g.more[i] = s = s * 1664525u + 1013904223u; }
    g.sizes.of[7] = 3;
    return g;
}

/// One dispatch for each of `all`, in one command buffer, each into its own part of a buffer; and each part beside the processor's
static void run(NSString *name, id<MTLComputePipelineState> state, const struct given *all, int count, NSString *what)
{
    __attribute__((objc_precise_lifetime)) id<MTLBuffer> out = [gDevice newBufferWithLength:(NSUInteger)count * kThreads * 4 options:0];
    id<MTLCommandBuffer> commands = [gQueue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
    [encoder setComputePipelineState:state];
    for (int k = 0; k < count; k++) {
        [encoder setBuffer:out offset:(NSUInteger)k * kThreads * 4 atIndex:0];
        [encoder setBytes:&all[k].sizes length:sizeof(all[k].sizes) atIndex:1];
        [encoder setBytes:all[k].more length:sizeof(all[k].more) atIndex:2];
        [encoder dispatchThreadgroups:MTLSizeMake(kThreads / 64, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
    }
    [encoder endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
    const uint32_t *is = out.contents;
    uint64_t wrong = commands.status != MTLCommandBufferStatusCompleted;
    for (int k = 0; k < count; k++) {
        BOOL same = YES;
        for (uint32_t p = 0; p < kThreads; p++) {
            uint32_t should = 0;
            if ([name isEqual:@"longer"]) {
                for (uint32_t r = 0; r < all[k].sizes.of[7]; r++) { uint32_t one; KNOWNS_RESULT(all[k].sizes, all[k].more, p + r, one); should ^= one; }
            } else {
                KNOWNS_RESULT(all[k].sizes, all[k].more, p, should);
            }
            same &= is[(size_t)k * kThreads + p] == should;
        }
        gChecks++;
        wrong += !same;
    }
    if (wrong != 0 || what != nil) {
        printf("%-90s %llu of %d wrong\n", what.UTF8String ?: "", wrong, count);
    }
    gWrong += wrong;
}

static double encoding(id<MTLComputePipelineState> state, BOOL changes)
{
    enum { kEach = 200, kBuffers = 20 };
    id<MTLBuffer> out = [gDevice newBufferWithLength:kThreads * 4 options:0];
    double best = 1e9;
    static uint32_t n;
    for (int b = 0; b < kBuffers; b++) {
        @autoreleasepool {
            id<MTLCommandBuffer> commands = [gQueue commandBuffer];
            id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
            [encoder setComputePipelineState:state];
            [encoder setBuffer:out offset:0 atIndex:0];
            struct given g = first(1);
            const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            for (int k = 0; k < kEach; k++) {
                g.sizes.of[15] = changes ? ++n : 0;
                [encoder setBytes:&g.sizes length:sizeof(g.sizes) atIndex:1];
                [encoder setBytes:g.more length:sizeof(g.more) atIndex:2];
                [encoder dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
            }
            best = MIN(best, (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1e3 / kEach);
            [encoder endEncoding];
            [commands commit];
            [commands waitUntilCompleted];
        }
    }
    return best;
}

/// Numbers with a point: every kernel same_* by the general program (its arguments in a buffer) and by the second one, which has to leave the same bits
static void floats(void)
{
    uint64_t kernels = 0, apart = 0, nowhere = 0;
    __attribute__((objc_precise_lifetime)) id<MTLBuffer> in = [gDevice newBufferWithLength:4096 * 16 options:0];
    for (uint32_t i = 0; i < in.length / 4; i++) {
        ((float *)in.contents)[i] = (float)(i * 2654435761u >> 8) / (1 << 22) - (i % 3 == 0 ? 0 : 1.7f);
    }
    for (NSString *name in [gLibrary.functionNames sortedArrayUsingSelector:@selector(compare:)]) {
        if (![name hasPrefix:@"same_"]) {
            continue;
        }
        uint64_t words = 0, neither = 0; // (`neither`: no number in both, with other bits)
        uint32_t first[3] = {0};
        float most = 0;
        kernels++;
        id<MTLComputePipelineState> state = stateOf(name);
        for (int set = 0; set < 12; set++) {
            static const float values[] = {0.3f, 1.7f, 2.2f, 1, 0.5f, 2, 0.055f, 3.1415927f, 0.0031308f, 12.92f, 0.04045f, 2.4f, 7.3f, 0};
            union { struct { int whole[4]; float parts[4]; } shape; float matrix[16]; } u;
            for (int i = 0; i < 16; i++) {
                u.matrix[i] = values[(set * 5 + i * 3) % 13];
            }
            if (![name hasSuffix:@"affine"]) {
                const int whole[4] = {100 + set * 37, 77 + set, 1 + set, set % 4};
                memcpy(u.shape.whole, whole, sizeof(whole));
            }
            __attribute__((objc_precise_lifetime)) id<MTLBuffer> outs = [gDevice newBufferWithLength:2 * 4096 options:0], given = [gDevice newBufferWithBytes:&u length:sizeof(u) options:0];
            id<MTLCommandBuffer> commands = [gQueue commandBuffer];
            id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
            [encoder setComputePipelineState:state];
            [encoder setBuffer:in offset:0 atIndex:2];
            for (int second = 0; second < 2; second++) {
                [encoder setBuffer:outs offset:(NSUInteger)second * 4096 atIndex:0];
                second ? [encoder setBytes:&u length:sizeof(u) atIndex:1] : [encoder setBuffer:given offset:0 atIndex:1];
                [encoder dispatchThreadgroups:MTLSizeMake(kThreads / 64, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
            }
            [encoder endEncoding];
            [commands commit];
            [commands waitUntilCompleted];
            const uint32_t *is = outs.contents;
            for (int w = 0; w < 1024; w++) {
                const float general = ((const float *)is)[w], other = ((const float *)is)[w + 1024];
                if (is[w] == is[w + 1024]) {
                    continue;
                }
                if (isnan(general) && isnan(other)) {
                    neither++;
                    continue;
                }
                if (words++ == 0) {
                    memcpy(first, (uint32_t[3]){(uint32_t)set, is[w], is[w + 1024]}, sizeof(first));
                }
                most = fmaxf(most, fabsf(general / other - 1));
            }
        }
        if (words != 0) {
            printf("%s: %llu words of the second program are others, by up to %.2g of the number; the first with arguments %u, %#x and %#x\n", name.UTF8String, words, most, first[0], first[1], first[2]);
            apart++;
        }
        nowhere += neither != 0;
    }
    printf("%-90s %llu\n", "kernels where what is no number in both has other bits", nowhere);
    printf("%-90s %llu of %llu wrong\n", "kernels with floats, the general program's bits and the second one's", apart, kernels);
    gChecks += kernels;
    gWrong += apart;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        gDevice = MTLCreateSystemDefaultDevice();
        NSError *error = nil;
        gLibrary = argc > 1 ? [gDevice newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error] : nil;
        gQueue = [gDevice newCommandQueue];
        if (gLibrary == nil) {
            printf("knowns <metallib> [cost]: %s\n", error.description.UTF8String ?: "");
            return 2;
        }
        printf("on %s\n", gDevice.name.UTF8String);
        if (argc > 2 && strcmp(argv[2], "cost") == 0) {
            const double same = encoding(stateOf(@"known"), NO), other = encoding(stateOf(@"known"), YES);
            printf("encoding a dispatch: %.2f us with the same arguments, %.2f us where they change every time\n", same, other);
            return 0;
        }
        if (argc > 2 && strcmp(argv[2], "floats") == 0) {
            floats();
            return gWrong != 0;
        }
        if (argc > 2 && strcmp(argv[2], "ends") == 0) { // it ends at once after what lets the driver make a program
            id<MTLComputePipelineState> state = stateOf(@"longer");
            struct given g[6];
            for (int k = 0; k < 6; k++) {
                g[k] = first(1);
            }
            run(@"longer", state, g, 5, nil);
            run(@"longer", state, g, 1, nil);
            return gWrong != 0;
        }
        // every byte by itself: the first set, one that differs in this byte alone, the first set again
        for (NSString *name in @[@"known", @"longer"]) {
            enum { kBytes = sizeof(struct given) };
            __attribute__((objc_precise_lifetime)) NSMutableData *all = [NSMutableData dataWithLength:3 * kBytes * sizeof(struct given)];
            struct given *g = all.mutableBytes;
            for (int b = 0; b < kBytes; b++) {
                g[3 * b] = g[3 * b + 2] = first(1);
                g[3 * b + 1] = first(1);
                if (b / 4 == 7 && [name isEqual:@"longer"]) { // (the rounds: not millions of them)
                    g[3 * b + 1].sizes.of[7] = 4 + b % 4;
                } else {
                    ((uint8_t *)&g[3 * b + 1])[b] ^= 0x35; // (one bit alone, the highest, can cancel itself out in the sums)
                }
            }
            for (int b = 0; b < kBytes; b++) { // a pipeline of its own for each, where the first set has its program when the other one comes
                run(name, stateOf(name), g + 3 * b, 3, nil);
            }
            run(name, stateOf(name), g, 3 * kBytes, [name stringByAppendingString:@": each byte changed by itself, one pipeline"]);
        }
        // sets by turns, more than are kept, over and over
        for (int sets = 2; sets <= 150; sets = sets * 3 / 2 + 1) {
            enum { kDispatches = 600 };
            __attribute__((objc_precise_lifetime)) NSMutableData *all = [NSMutableData dataWithLength:kDispatches * sizeof(struct given)];
            for (int k = 0; k < kDispatches; k++) {
                ((struct given *)all.mutableBytes)[k] = first((uint32_t)(k * 7 % sets));
            }
            run(@"known", stateOf(@"known"), all.bytes, kDispatches, [NSString stringWithFormat:@"%d sets of arguments by turns", sets]);
        }
        // eight threads at one pipeline, each with sets that others have too
        {
            id<MTLComputePipelineState> state = stateOf(@"known");
            dispatch_apply(8, DISPATCH_APPLY_AUTO, ^(size_t thread) {
                for (uint32_t k = 0; k < 30; k++) {
                    struct given g[4];
                    for (uint32_t i = 0; i < 4; i++) {
                        g[i] = first((k * 5 + i + (uint32_t)thread * 3) % 24);
                    }
                    run(@"known", state, g, 4, nil);
                }
            });
            printf("eight threads at one pipeline\n");
        }
        // many pipelines, more than a process keeps programs for, twice
        NSMutableArray *states = [NSMutableArray array];
        for (int k = 0; k < 160; k++) {
            [states addObject:stateOf(@"known")];
        }
        for (int turn = 0; turn < 2; turn++) {
            for (int k = 0; k < 160; k++) {
                const struct given g[2] = {first((uint32_t)k), first((uint32_t)k)};
                run(@"known", states[(NSUInteger)k], g, 2, turn == 1 && k == 159 ? @"160 pipelines, twice" : nil);
            }
        }
        // the same place from a buffer, whose contents change after the dispatch was encoded
        {
            id<MTLComputePipelineState> state = stateOf(@"known");
            struct given g = first(1);
            run(@"known", state, (struct given[4]){g, g, g, g}, 4, nil);
            uint64_t wrong = 0;
            for (int k = 0; k < 20; k++) {
                id<MTLBuffer> out = [gDevice newBufferWithLength:kThreads * 4 options:0], sizes = [gDevice newBufferWithBytes:&g.sizes length:sizeof(g.sizes) options:0];
                id<MTLCommandBuffer> commands = [gQueue commandBuffer];
                id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
                [encoder setComputePipelineState:state];
                [encoder setBuffer:out offset:0 atIndex:0];
                [encoder setBuffer:sizes offset:0 atIndex:1];
                [encoder setBytes:g.more length:sizeof(g.more) atIndex:2];
                [encoder dispatchThreadgroups:MTLSizeMake(kThreads / 64, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
                [encoder endEncoding];
                struct sizes now = g.sizes;
                now.of[k % 16] ^= 1u << k;
                now.of[7] = 3;
                memcpy(sizes.contents, &now, sizeof(now));
                [commands commit];
                [commands waitUntilCompleted];
                BOOL same = YES;
                for (uint32_t p = 0; p < kThreads; p++) {
                    uint32_t should;
                    KNOWNS_RESULT(now, g.more, p, should);
                    same &= ((const uint32_t *)out.contents)[p] == should;
                }
                gChecks++;
                wrong += !same;
            }
            printf("%-90s %llu of 20 wrong\n", "a buffer in the bytes' place, changed after the dispatch was encoded", wrong);
            gWrong += wrong;
        }
        // arguments that nothing depends on
        {
            id<MTLComputePipelineState> state = stateOf(@"idle");
            id<MTLBuffer> out = [gDevice newBufferWithLength:kThreads * 4 options:0];
            for (uint32_t k = 0; k < 8; k++) {
                const struct given g = first(k / 4);
                id<MTLCommandBuffer> commands = [gQueue commandBuffer];
                id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
                [encoder setComputePipelineState:state];
                [encoder setBuffer:out offset:0 atIndex:0];
                [encoder setBytes:&g.sizes length:sizeof(g.sizes) atIndex:1];
                [encoder dispatchThreadgroups:MTLSizeMake(kThreads / 64, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
                [encoder endEncoding];
                [commands commit];
                [commands waitUntilCompleted];
                gChecks++;
                gWrong += ((const uint32_t *)out.contents)[100] != 300;
            }
        }
        floats();
        // as an app has it: the same for a long time, the job long enough to be worth it, then another, and the first again. The driver decides
        {
            id<MTLComputePipelineState> state = stateOf(@"longer");
            struct given a = first(3), b = first(4);
            a.sizes.of[7] = b.sizes.of[7] = argc > 2 ? (uint32_t)MAX(1, atoi(argv[2])) : 2000;
            uint64_t took[4] = {0};
            for (int k = 0; k < 40; k++) {
                const struct given g = k / 10 % 2 ? b : a;
                const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
                run(@"longer", state, &g, 1, k == 39 ? @"the same for ten dispatches, then others for ten, twice" : nil);
                took[k / 10] += clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began;
                usleep(20000);
            }
            printf("ms for ten: %.1f, others %.1f, the first again %.1f, the others again %.1f\n", took[0] / 1e6, took[1] / 1e6, took[2] / 1e6, took[3] / 1e6);
        }
        printf(gWrong == 0 ? "knowns: ok, %llu dispatches\n" : "knowns: FAILED: of %llu dispatches %llu wrong\n", (uint64_t)gChecks, (uint64_t)gWrong);
        if (getenv("V3DPERF") != NULL) {
            sleep(11); // (the driver says what it did every ten seconds)
        }
        return gWrong != 0;
    }
}
