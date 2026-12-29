// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// filters <library>: every kernel of tools/filters.metal for several shapes of threadgroups, pictures and radii: a line for each, with a number made of all that it wrote.
// ONLY=<kernel>: that one, WAY=<k>: only the k-th of the shapes. For tools/filters.sh
#import <Metal/Metal.h>

enum { STRIDE = 192, ROWS = 160, FLOATS = STRIDE * ROWS * 4 };

int main(int count, char **arguments)
{
    @autoreleasepool {
        if (count != 2) {
            fprintf(stderr, "filters <library>\n");
            return 2;
        }
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        NSError *error = nil;
        id<MTLLibrary> library = [device newLibraryWithURL:[NSURL fileURLWithPath:@(arguments[1])] error:&error];
        id<MTLCommandQueue> queue = [device newCommandQueue];
        id<MTLBuffer> in = [device newBufferWithLength:FLOATS * 4 options:MTLResourceStorageModeShared], out = [device newBufferWithLength:FLOATS * 4 options:MTLResourceStorageModeShared];
        id<MTLBuffer> weights = [device newBufferWithLength:4096 options:MTLResourceStorageModeShared], more = [device newBufferWithLength:FLOATS * 4 options:MTLResourceStorageModeShared];
        for (int k = 0; k < 1024; k++) {
            ((float *)weights.contents)[k] = (float)(k * 5 % 9 + 1);
        }
        // the threadgroup, the picture, and the radius: whole numbers throughout, so that a GPU has no choice how to round
        static const struct { int across, down, width, height, radius; } ways[] = {
            {16, 1, 64, 5, 4}, {32, 1, 128, 3, 2}, {16, 16, 64, 32, 3}, {16, 4, 64, 8, 9}, {64, 2, 128, 4, 1}, {128, 1, 128, 3, 12}, {8, 8, 32, 16, 4}, {4, 4, 32, 8, 2}, {24, 2, 48, 4, 3}, {16, 1, 48, 3, 20},
            {16, 16, 48, 29, 4}, {16, 4, 41, 9, 3}, {32, 2, 71, 5, 5}, {48, 1, 96, 3, 4}, {5, 3, 20, 6, 2}, {1, 1, 9, 3, 2},
        };
        const char *only = getenv("ONLY"), *way = getenv("WAY");
        int failed = library == nil;
        for (NSString *name in [library.functionNames sortedArrayUsingSelector:@selector(compare:)]) {
            if (only != NULL && strcmp(only, name.UTF8String) != 0) {
                continue;
            }
            id<MTLComputePipelineState> pipeline = [device newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:&error];
            if (pipeline == nil) {
                printf("%s: no pipeline: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
                failed = 1;
                continue;
            }
            for (size_t k = 0; k < sizeof(ways) / sizeof(ways[0]); k++) {
                if (way != NULL && atoi(way) != (int)k) {
                    continue;
                }
                for (int i = 0; i < FLOATS; i++) {
                    // (bytes, halves of words and whole numbers up to 4,095 of floats alike)
                    ((float *)in.contents)[i] = (float)(i * 7919 % 251);
                    ((float *)out.contents)[i] = (float)(i % 17);
                    ((uint32_t *)more.contents)[i] = 0;
                }
                const struct { int32_t width, height, radius, stride; } sizes = {ways[k].width, ways[k].height, ways[k].radius, STRIDE};
                // the picture, more than the picture with the same arguments, and the picture: a program that counts on the size of the first grid is not for the second one
                BOOL wrong = NO;
                for (int turn = 0; turn < 3; turn++) {
                    const BOOL more_threads = turn == 1;
                    const MTLSize grid = MTLSizeMake(ways[k].width + (more_threads && ways[k].width + ways[k].across <= STRIDE ? ways[k].across : 0), ways[k].height + (more_threads ? ways[k].down : 0), 1);
                    id<MTLCommandBuffer> buffer = [queue commandBuffer];
                    id<MTLComputeCommandEncoder> encoder = [buffer computeCommandEncoder];
                    [encoder setComputePipelineState:pipeline];
                    [encoder setBuffer:in offset:0 atIndex:0];
                    [encoder setBuffer:out offset:0 atIndex:1];
                    [encoder setBuffer:weights offset:0 atIndex:2];
                    [encoder setBytes:&sizes length:sizeof(sizes) atIndex:3];
                    [encoder setBuffer:weights offset:256 atIndex:4];
                    [encoder setBuffer:more offset:0 atIndex:5];
                    [encoder dispatchThreads:grid threadsPerThreadgroup:MTLSizeMake(ways[k].across, ways[k].down, 1)];
                    [encoder endEncoding];
                    [buffer commit];
                    [buffer waitUntilCompleted];
                    failed |= buffer.error != nil;
                    wrong |= buffer.error != nil;
                }
                uint64_t sum = 14695981039346656037ull;
                for (int i = 0; i < FLOATS; i++) {
                    sum = (sum ^ ((uint32_t *)out.contents)[i]) * 1099511628211ull;
                    sum = (sum ^ ((uint32_t *)more.contents)[i]) * 1099511628211ull;
                }
                printf("%s %zu: %016llx%s\n", name.UTF8String, k, sum, wrong ? " FAILED" : "");
            }
        }
        return failed;
    }
}
