// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// widens <widens.metallib>: whether a V3D widens a half float inside a multiplication or an addition as it does in an instruction of its own, for all 65,536 half floats in the lower
// and in the upper half of a word; and whether two threads may write the two halves of one word of threadgroup memory at the same time. Less than a second, six dispatches.
//   xcrun metal -mmacosx-version-min=26.0 -o widens.metallib tools/widens.metal; xcrun clang -fobjc-arc -framework Metal -framework Foundation -o widens tools/widens.m
#import <Metal/Metal.h>

enum { kCount = 65536 };
static bool isNaN(uint32_t u) { return (u & 0x7fffffff) > 0x7f800000; }

int main(int argc, char **argv)
{
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        NSError *error = nil;
        id<MTLLibrary> library = argc == 2 ? [device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error] : nil;
        if (library == nil) {
            printf("widens: FAILED: widens <widens.metallib>: %s\n", error.localizedDescription.UTF8String ?: "");
            return 2;
        }
        printf("on %s\n", device.name.UTF8String);
        id<MTLCommandQueue> queue = [device newCommandQueue];
        id<MTLBuffer> in = [device newBufferWithLength:kCount * 4 options:0];
        uint32_t *const words = in.contents;
        for (uint32_t i = 0; i < kCount; i++) {
            words[i] = i | (i * 40503 + 7) << 16; // each half once below and once above
        }
        const float numbers[4] = {1.0f, 1.5f, -0.0f, 0};
        NSMutableDictionary<NSString *, id<MTLBuffer>> *results = [NSMutableDictionary dictionary];
        for (NSString *name in @[@"alone", @"times", @"plus", @"times_wide", @"plus_wide", @"beside"]) {
            id<MTLComputePipelineState> state = [device newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:&error];
            id<MTLBuffer> out = [device newBufferWithLength:kCount * 16 options:0];
            memset(out.contents, 0x5a, out.length);
            id<MTLCommandBuffer> commands = [queue commandBuffer];
            id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
            if (state == nil) {
                printf("widens: FAILED: %s: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
                return 2;
            }
            [encoder setComputePipelineState:state];
            [encoder setBuffer:in offset:0 atIndex:0];
            [encoder setBuffer:out offset:0 atIndex:1];
            [encoder setBytes:numbers length:sizeof(numbers) atIndex:2];
            [encoder setBuffer:results[@"alone"] ?: in offset:0 atIndex:3];
            [encoder setThreadgroupMemoryLength:128 atIndex:0];
            [encoder dispatchThreadgroups:MTLSizeMake(kCount / 64, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
            [encoder endEncoding];
            [commands commit];
            [commands waitUntilCompleted];
            if (commands.error != nil) {
                printf("widens: FAILED: %s: %s\n", name.UTF8String, commands.error.localizedDescription.UTF8String);
                return 2;
            }
            results[name] = out;
        }
        size_t failed = 0;
        // widened by an instruction of its own, beside the processor
        const uint32_t *const alone = results[@"alone"].contents;
        size_t wrong = 0, nans = 0;
        for (size_t i = 0; i < kCount; i++) {
            for (int k = 0; k < 2; k++) {
                const union { uint16_t u; __fp16 f; } half = {.u = (uint16_t)(words[i] >> 16 * k)};
                const union { float f; uint32_t u; } want = {.f = half.f};
                const uint32_t got = alone[4 * i + (size_t)k];
                const bool both = isNaN(got) && isNaN(want.u);
                nans += both && got != want.u;
                wrong += !both && got != want.u;
            }
        }
        printf("widened alone, beside the processor: %zu of %d differ; NaNs with other bits: %zu\n", wrong, 2 * kCount, nans);
        failed += wrong;
        // inside a multiplication and an addition, beside the same on floats that were widened before
        static const char *const what[2][4] = {{"lower x 1", "upper x 1", "lower x upper", "lower x 1.5"}, {"lower + -0", "upper + -0", "lower + upper", "upper - lower"}};
        for (int o = 0; o < 2; o++) {
            const uint32_t *const a = results[o == 0 ? @"times" : @"plus"].contents, *const b = results[o == 0 ? @"times_wide" : @"plus_wide"].contents;
            for (size_t k = 0; k < 4; k++) {
                size_t differ = 0, other = 0, first = 0;
                for (size_t i = 0; i < kCount; i++) {
                    const uint32_t x = a[4 * i + k], y = b[4 * i + k];
                    const bool both = isNaN(x) && isNaN(y);
                    other += both && x != y;
                    first = !both && x != y && differ == 0 ? i : first;
                    differ += !both && x != y;
                }
                printf("%-14s as halves and as floats: %zu of %d differ; NaNs with other bits: %zu\n", what[o][k], differ, kCount, other);
                if (differ != 0) {
                    printf("    the first: word %08x, as halves %08x, as floats %08x\n", words[first], a[4 * first + k], b[4 * first + k]);
                }
                failed += differ;
            }
        }
        const uint32_t *const beside = results[@"beside"].contents;
        wrong = 0;
        for (size_t i = 0; i < kCount; i++) {
            const size_t l = i % 64, group = i - l, pair = group + 2 * ((l / 2 + 5) % 32);
            wrong += beside[4 * i] != ((words[pair] & 0xffff) | words[pair + 1] << 16) || beside[4 * i + 1] != (words[group + (l + 9) % 64] & 0xffff);
        }
        printf("two threads that write the halves of one word: %zu of %d wrong\n", wrong, kCount);
        failed += wrong;
        printf("widens: %s\n", failed == 0 ? "ok" : "FAILED");
        return failed != 0;
    }
}
