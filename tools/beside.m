// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  beside.m
//
//  beside <beside.metal>: the kernels of tools/beside.metal with threadgroups of many sizes and grids that end within one, a line for each. For tools/beside.sh, which compares what this
//  Mac's GPU and our plug-in print.
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

enum { WIDE = 256, HIGH = 48, MANY = 4096 };

int main(int argc, char **argv)
{
    @autoreleasepool {
        id<MTLDevice> pretendDevice(void);
        id<MTLDevice> device = pretendDevice(); NSError *error = nil;
        id<MTLLibrary> library = argc != 2 ? nil : [device newLibraryWithSource:[NSString stringWithContentsOfFile:@(argv[1]) encoding:NSUTF8StringEncoding error:&error] options:nil error:&error];
        if (library == nil) { fprintf(stderr, "beside: %s\n", error.description.UTF8String ?: "no file"); return 1; }
        id<MTLCommandQueue> queue = [device newCommandQueue];
        id<MTLBuffer> from = [device newBufferWithLength:MANY * 16 options:0], out = [device newBufferWithLength:WIDE * HIGH * 4 options:0], row = [device newBufferWithLength:16384 options:0];
        uint32_t *a = from.contents; const uint32_t *got = out.contents;
        for (uint32_t k = 0; k < MANY * 4; k++) a[k] = (k + 1) * 2654435761u >> 7;
        for (uint32_t k = 0; k < 4096; k++) ((uint32_t *)row.contents)[k] = (k + 5) * 2654435761u >> 3;
        static const struct { uint16_t x, y; } sizes[] = {{16, 1}, {32, 1}, {64, 1}, {128, 1}, {4, 4}, {8, 8}, {16, 16}, {8, 6}, {48, 1}, {2, 8}, {1, 16}, {24, 1}, {5, 3}, {32, 4}, {4, 16}};
        const uint32_t width = WIDE; const int32_t last = 3;
        for (NSString *name in [library.functionNames sortedArrayUsingSelector:@selector(compare:)]) {
            id<MTLComputePipelineState> state = [device newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:&error];
            if (state == nil) { fprintf(stderr, "beside: %s: %s\n", name.UTF8String, error.description.UTF8String); return 1; }
            const BOOL window = [name hasPrefix:@"window"]; const uint32_t each = [name hasSuffix:@"uint4"] ? 16 : [name hasSuffix:@"uint2"] ? 8 : 4;
            for (unsigned k = 0; k < sizeof(sizes) / sizeof(*sizes); k++) @autoreleasepool {
                // whole threadgroups, and a grid that ends within one. A window's rows end with their buffers' memory, the shorter ones just after their beginning
                for (int whole = 1; whole >= 0; whole--) {
                    const MTLSize size = MTLSizeMake(sizes[k].x, sizes[k].y, 1), grid = whole ? MTLSizeMake(size.width * 2, size.height * 2, 1) : MTLSizeMake(size.width * 2 - 3 % size.width, size.height * 2 - 1, 1);
                    const int32_t count = k % 5 == 4 ? 0 : 1 + (int)(k * 3 + whole) % 14;
                    const uint32_t left = count == 0 ? 4 : count * each; // (nothing of it may be read then, and there is not even one value)
                    memset(out.contents, 0x55, out.length);
                    id<MTLCommandBuffer> buffer = [queue commandBuffer]; id<MTLComputeCommandEncoder> e = [buffer computeCommandEncoder]; [e setComputePipelineState:state];
                    [e setBuffer:window ? row : from offset:window ? row.length - left : 0 atIndex:0]; [e setBuffer:out offset:0 atIndex:1]; [e setBytes:&width length:4 atIndex:2];
                    if (window) { [e setBytes:&count length:4 atIndex:3]; [e setBytes:&last length:4 atIndex:5]; [e setBuffer:row offset:k % 3 == 0 ? 256 : row.length - left atIndex:4]; }
                    else [e setThreadgroupMemoryLength:400 * 16 atIndex:0];
                    if (whole) [e dispatchThreadgroups:MTLSizeMake(2, 2, 1) threadsPerThreadgroup:size]; else [e dispatchThreads:grid threadsPerThreadgroup:size];
                    [e endEncoding]; [buffer commit]; [buffer waitUntilCompleted];
                    if (buffer.status != MTLCommandBufferStatusCompleted) { fprintf(stderr, "beside: %s: %s\n", name.UTF8String, buffer.error.description.UTF8String); return 1; }
                    uint64_t sum = 14695981039346656037ull;
                    for (unsigned n = 0; n < WIDE * HIGH; n++) sum = (sum ^ got[n]) * 1099511628211ull;
                    printf("%-18s groups of %2lu x %2lu%s %016llx\n", name.UTF8String, (unsigned long)size.width, (unsigned long)size.height, whole ? "," : ", cut,", sum);
                }
            }
        }
        printf("end\n");
    }
    return 0;
}
