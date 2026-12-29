// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// gains: how long the kernels of tools/gains.metal take, of our own and each of a kind that a version of the compiler makes shorter: to be run with one version of the
// plug-in and with the next one. Each a second time after its arguments have come often enough for a program of their own (v3dknown). The shortest of all runs counts.
// The sums say that the results are the same: they may differ in their last digit. The last line is "gains: ok", or what failed.
//   gains [<a so many-th>]: of the pixels and rounds, for a GPU in software. ONLY=<name>: this one alone. EXTRA=1: buffers that do not end with a page
//   xcrun metal -mmacosx-version-min=26.0 -o gains.metallib tools/gains.metal; xcrun clang -fobjc-arc -framework Metal -framework Foundation -o gains tools/gains.m
#import <Metal/Metal.h>

struct Sizes { uint32_t width, height, rounds, block; };
static const struct Kind { const char *name; uint32_t width, height, rounds, side, times, lengths[2]; } kinds[] = { // threads each way (or, with threadgroup memory, groups times `side`)
    {"histogram", 1024, 1024, 0, 8, 4, {64, 0}},
    {"sobel_bytes", 1024, 1024, 0, 8, 4, {0, 0}},
    {"blur_shorts", 1024, 1024, 0, 8, 2, {0, 0}},
    {"filter_weights", 1024, 1024, 27, 8, 2, {0, 0}},
    {"product_floats", 512, 512, 512, 4, 1, {1024, 1024}},
    {"product_eight", 512, 512, 512, 4, 1, {2048, 1024}},
    {"product_vectors", 512, 512, 512, 4, 1, {1024, 1024}},
    {"forces", 64, 128, 8192, 8, 1, {0, 0}},
    {"forces_divided", 64, 128, 8192, 8, 1, {0, 0}},
    {"layer", 256, 256, 0, 8, 1, {0, 0}},
    {"filter_down", 1024, 1024, 9, 16, 2, {0, 0}},
    {"filter_along", 1024, 1024, 9, 16, 2, {0, 0}},
    {"blur_edges", 1024, 1024, 3, 8, 2, {0, 0}},
};
enum { kFirst = 3, kMost = 400, kBytes = 1 << 23 };

int main(int argc, char **argv)
{
    @autoreleasepool {
        NSError *error = nil;
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        id<MTLLibrary> library = [device newLibraryWithURL:[[[NSURL fileURLWithPath:@(argv[0])] URLByDeletingLastPathComponent] URLByAppendingPathComponent:@"gains.metallib"] error:&error];
        id<MTLCommandQueue> queue = [device newCommandQueue];
        const NSUInteger length = kBytes + (getenv("EXTRA") != NULL ? 64 : 0); // (in software nothing is known of what lies behind whole pages)
        id<MTLBuffer> bytes = [device newBufferWithLength:length options:0], floats = [device newBufferWithLength:length options:0], out = [device newBufferWithLength:kBytes options:0];
        if (library == nil || queue == nil || bytes == nil || floats == nil || out == nil) {
            printf("gains: FAILED: %s\n", error.localizedDescription.UTF8String ?: "no buffers");
            return 1;
        }
        for (uint32_t i = 0; i < kBytes / 4; i++) {
            const uint32_t chance = (i * 2654435761u) ^ (i * 2654435761u >> 15);
            ((uint32_t *)bytes.contents)[i] = chance;
            ((float *)floats.contents)[i] = (chance >> 8) * 0x1p-24f - 0.5f;
        }
        const uint32_t less = argc > 1 ? (uint32_t)MAX(1, atoi(argv[1])) : 1;
        unsigned failed = 0;
        printf("on %s\n%-16s %10s %10s   sum\n", device.name.UTF8String, "what", "first ms", "known ms");
        for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); k++) {
            const struct Kind *const kind = &kinds[k];
            const char *only = getenv("ONLY");
            if (only != NULL && strcmp(only, kind->name) != 0) {
                continue;
            }
            const bool product = strncmp(kind->name, "product", 7) == 0, eight = strcmp(kind->name, "product_eight") == 0;
            const uint32_t height = MAX(kind->height / less, 16u);
            const struct Sizes sizes = {kind->width, kind->height, product ? kind->rounds / MIN(less, 16u) : MAX(kind->rounds / less, MIN(kind->rounds, 27u)), 0};
            id<MTLComputePipelineState> state = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@(kind->name)] error:&error];
            if (state == nil) {
                printf("%-16s FAILED: %s\n", kind->name, error.localizedDescription.UTF8String);
                failed++;
                continue;
            }
            const MTLSize group = MTLSizeMake(kind->side, kind->side, 1);
            // (a group of a product makes 16 columns, and 16 or 32 rows)
            const MTLSize groups = product ? MTLSizeMake(kind->width / 16, height / (eight ? 32 : 16) ?: 1, 1) : MTLSizeMake(kind->width / kind->side, height / kind->side, 1);
            memset(out.contents, 0, kBytes);
            double first = 1e9, known = 1e9, spent = 0;
            const int most = less > 1 ? 1 : kMost;
            bool ran = true;
            for (int turn = 0; turn < most && (turn < 20 || spent < 1200); turn++) {
                @autoreleasepool {
                    id<MTLCommandBuffer> commands = [queue commandBuffer];
                    id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
                    [encoder setComputePipelineState:state];
                    [encoder setBuffer:bytes offset:0 atIndex:0];
                    [encoder setBuffer:bytes offset:0 atIndex:1];
                    [encoder setBuffer:floats offset:0 atIndex:2];
                    [encoder setBuffer:out offset:0 atIndex:3];
                    [encoder setBytes:&sizes length:sizeof(sizes) atIndex:4];
                    [encoder setBuffer:floats offset:4096 atIndex:5];
                    for (int m = 0; m < 2 && kind->lengths[m] != 0; m++) {
                        [encoder setThreadgroupMemoryLength:kind->lengths[m] atIndex:m];
                    }
                    for (uint32_t i = 0; i < (less > 1 ? 1 : kind->times); i++) {
                        [encoder dispatchThreadgroups:groups threadsPerThreadgroup:group];
                    }
                    [encoder endEncoding];
                    [commands commit];
                    [commands waitUntilCompleted];
                    ran = commands.error == nil;
                    const double ms = (commands.GPUEndTime - commands.GPUStartTime) * 1e3 / (less > 1 ? 1 : kind->times);
                    spent += ms * kind->times;
                    if (turn < kFirst) {
                        first = MIN(first, ms);
                    }
                    known = MIN(known, ms);
                }
                if (!ran) {
                    break;
                }
            }
            double sum = 0;
            for (uint32_t i = 0; i < kBytes / 4; i++) {
                sum += ((float *)out.contents)[i];
            }
            printf(ran ? "%-16s %10.3f %10.3f   %.4g\n" : "%-16s FAILED: a dispatch\n", kind->name, first, known, sum);
            fflush(stdout);
            failed += !ran;
        }
        printf(failed == 0 ? "gains: ok\n" : "gains: FAILED: %u\n", failed);
        return failed != 0;
    }
}
