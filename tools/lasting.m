// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// lasting <library>: every kernel of tools/lasting.metal for several threadgroups, rows and starts: a line for each, with a number made of all that it wrote. ONLY=<kernel>: that one,
// WAY=<k>: only the k-th. For tools/lasting.sh
#import <Metal/Metal.h>

enum { BYTES = 1 << 21, THREADS = 256 };

int main(int count, char **arguments)
{
    @autoreleasepool {
        if (count != 2) {
            fprintf(stderr, "lasting <library>\n");
            return 2;
        }
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        NSError *error = nil;
        id<MTLLibrary> library = [device newLibraryWithURL:[NSURL fileURLWithPath:@(arguments[1])] error:&error];
        id<MTLCommandQueue> queue = [device newCommandQueue];
        // (not whole pages: a program that may read a word behind the end is not used where memory ends there, and in software only the program's own memory gets a page more)
        id<MTLBuffer> in = [device newBufferWithLength:BYTES + 64 options:MTLResourceStorageModeShared], out = [device newBufferWithLength:4 * THREADS options:MTLResourceStorageModeShared];
        id<MTLBuffer> more = [device newBufferWithLength:128 * THREADS options:MTLResourceStorageModeShared];
        // threads of a group; rounds, how far the rows of two threads are apart, where they begin, and what a round goes on (in numbers); where the buffer begins (in bytes)
        static const struct { int across, rounds, stride, start, step, offset; } ways[] = {
            {128, 288, 288, 0, 1, 0}, {32, 9, 64, 3, 1, 4}, {64, 240, 100, 1, 1, 8}, {16, 300, 256, 5, 1, 12}, {64, 17, 96, 0, 2, 0}, {128, 223, 40, 7, 3, 20}, {32, 5, 288, 2, 1, 0}, {24, 200, 77, 0, 1, 4},
            {8, 120, 64, 0, 1, 0}, {128, 236, 288, 1, 1, 2}, {64, 300, 33, 0, 1, 6}, {256, 200, 128, 3, 1, 0}, {48, 11, 1, 0, 1, 0},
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
            const BOOL words = [name containsString:@"word"] || [name containsString:@"pair"] || [name containsString:@"four"] || [name containsString:@"neighbours"];
            const BOOL halves = [name containsString:@"half"] || [name containsString:@"product"];
            for (size_t k = 0; k < sizeof(ways) / sizeof(ways[0]); k++) {
                if (way != NULL && atoi(way) != (int)k) {
                    continue;
                }
                for (int i = 0; i < BYTES / 2; i++) { // (as halves: whole numbers, so that a GPU has no choice how to round)
                    ((uint16_t *)in.contents)[i] = halves ? (uint16_t)(0x3c00 + (i * 7919 % 13 << 8 & 0x1c00)) : (uint16_t)(i * 40503u >> 3);
                }
                memset(out.contents, 0, out.length);
                memset(more.contents, 0, more.length);
                const struct { int32_t rounds, stride, start, step; } sizes = {ways[k].rounds, ways[k].stride, ways[k].start, ways[k].step};
                const NSUInteger offset = (NSUInteger)(words ? ways[k].offset / 16 * 16 : ways[k].offset); // (what a vector's place in memory has to be a multiple of)
                id<MTLCommandBuffer> buffer = [queue commandBuffer];
                id<MTLComputeCommandEncoder> encoder = [buffer computeCommandEncoder];
                [encoder setComputePipelineState:pipeline];
                [encoder setBuffer:in offset:offset atIndex:0];
                [encoder setBuffer:out offset:0 atIndex:1];
                [encoder setBytes:&sizes length:sizeof(sizes) atIndex:2];
                [encoder setBuffer:more offset:0 atIndex:3];
                [encoder setThreadgroupMemoryLength:4096 + 64 atIndex:0];
                [encoder dispatchThreads:MTLSizeMake((NSUInteger)(THREADS / ways[k].across * ways[k].across), 1, 1) threadsPerThreadgroup:MTLSizeMake((NSUInteger)ways[k].across, 1, 1)];
                [encoder endEncoding];
                [buffer commit];
                [buffer waitUntilCompleted];
                failed |= buffer.error != nil;
                uint64_t sum = 14695981039346656037ull;
                for (NSUInteger i = 0; i < out.length / 4; i++) {
                    sum = (sum ^ ((uint32_t *)out.contents)[i]) * 1099511628211ull;
                }
                for (NSUInteger i = 0; i < more.length / 4; i++) {
                    sum = (sum ^ ((uint32_t *)more.contents)[i]) * 1099511628211ull;
                }
                printf("%s %zu: %016llx%s\n", name.UTF8String, k, sum, buffer.error != nil ? " FAILED" : "");
            }
        }
        return failed;
    }
}
