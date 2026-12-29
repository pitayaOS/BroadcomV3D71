// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// halves <halves.metallib>: half floats that a kernel widens into threadgroup memory, all 65,536 of them, and what is read, multiplied and added after it. A line for each kernel
// with a sum over all its results: tools/halves.sh compares those of the driver's two ways. The processor checks the widened numbers and what is calculated with them.
#import <Metal/Metal.h>

enum { kThreads = 65536, kGroup = 64 };

static uint32_t bits(float x) { union { float f; uint32_t u; } v = {.f = x}; return v.u; }
static float widened(uint32_t half) { union { uint16_t u; __fp16 f; } v = {.u = (uint16_t)half}; return v.f; }
static bool isNaN(uint32_t u) { return (u & 0x7fffffff) > 0x7f800000; }
static bool isTiny(uint32_t u) { return (u & 0x7f800000) == 0; } // (a V3D takes a float below the normal ones for 0)

int main(int argc, char **argv)
{
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        NSError *error = nil;
        id<MTLLibrary> library = argc == 2 ? [device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error] : nil;
        if (library == nil) {
            printf("halves: FAILED: halves <halves.metallib>: %s\n", error.localizedDescription.UTF8String ?: "");
            return 2;
        }
        id<MTLCommandQueue> queue = [device newCommandQueue];
        id<MTLBuffer> in = [device newBufferWithLength:kThreads * 2 options:0], out = [device newBufferWithLength:kThreads * 16 options:0];
        for (uint32_t i = 0; i < kThreads; i++) {
            ((uint16_t *)in.contents)[i] = (uint16_t)i;
        }
        size_t wrong = 0;
        for (NSString *name in [library.functionNames sortedArrayUsingSelector:@selector(compare:)]) {
            id<MTLComputePipelineState> state = [device newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:&error];
            if (state == nil) {
                printf("halves: FAILED: %s: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
                return 1;
            }
            memset(out.contents, 0x5a, out.length);
            id<MTLCommandBuffer> commands = [queue commandBuffer];
            id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
            [encoder setComputePipelineState:state];
            [encoder setBuffer:in offset:0 atIndex:0];
            [encoder setBuffer:out offset:0 atIndex:1];
            [encoder setThreadgroupMemoryLength:kGroup * 4 atIndex:0];
            [encoder setThreadgroupMemoryLength:kGroup * 4 atIndex:1];
            [encoder dispatchThreadgroups:MTLSizeMake(kThreads / kGroup, 1, 1) threadsPerThreadgroup:MTLSizeMake(kGroup, 1, 1)];
            [encoder endEncoding];
            [commands commit];
            [commands waitUntilCompleted];
            if (commands.error != nil) {
                printf("halves: FAILED: %s: %s\n", name.UTF8String, commands.error.localizedDescription.UTF8String);
                return 1;
            }
            const uint32_t *got = out.contents;
            if (getenv("HALVES") != NULL) { // a folder: all results, a file for each kernel
                [[NSData dataWithBytes:got length:out.length] writeToFile:[@(getenv("HALVES")) stringByAppendingPathComponent:name] atomically:NO];
            }
            uint64_t sum = 0xcbf29ce484222325;
            for (size_t w = 0; w < kThreads * 4; w++) {
                // (of two NaNs that are added either may be left over: only a calculated number is any NaN, not one that was read)
                const bool calculated = w % 4 != 0 && ![name hasSuffix:@"_as_bits"] && ![name hasSuffix:@"_in_parts"];
                sum = (sum ^ (calculated && isNaN(got[w]) ? 0x7fc00000 : got[w])) * 0x100000001b3;
            }
            size_t off = 0, first = 0;
            for (uint32_t i = 0; i < kThreads && [name isEqual:@"may_widened"]; i++) {
                const uint32_t l = i % kGroup, pair = i - l + 2 * ((l / 2 + 17) % 32);
                const float a = widened(pair), b = widened(pair + 1), v = (l & 1) != 0 ? b : a;
                const uint32_t want[4] = {bits(v), bits(v * 1.5f), bits(v + a), bits(v * b)};
                for (int k = 0; k < 4; k++) {
                    const uint32_t have = got[4 * i + (uint32_t)k];
                    const bool same = have == want[k] || (isNaN(have) && isNaN(want[k])) || (isTiny(have) && isTiny(want[k]));
                    first = !same && off == 0 ? 4 * i + (size_t)k : first;
                    off += !same;
                }
            }
            printf("%s %016llx%s\n", name.UTF8String, sum, [name isEqual:@"may_widened"] ? off == 0 ? " as the processor says" : " WRONG" : "");
            if (off != 0) {
                printf("  %zu words are not what the processor has, the first is %zu: %08x\n", off, first, got[first]);
            }
            wrong += off != 0;
        }
        printf("halves: %s\n", wrong == 0 ? "ok" : "FAILED");
        return wrong != 0;
    }
}
