// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// clocks: how long a GPU takes for each basic thing, by its own clock: tools/clocks.metal has the kernels. A line for each: the kernel, threads of a threadgroup, how many
// threads, rounds, the mask of places in words, and the shortest and the middle time of five in ms.
// clocks.metallib has to lie beside the program. Some seconds.
//   xcrun metal -mmacosx-version-min=26.0 -o clocks.metallib tools/clocks.metal; xcrun clang -fobjc-arc -framework Metal -framework Foundation -o clocks tools/clocks.m
#import <Metal/Metal.h>

enum { kTimes = 5, kWords = 1 << 22, kAll = 0x4000 };
static const struct Try {
    const char *name;
    uint32_t group, threads, rounds, mask;
} kTries[] = {
    {"nothing", 64, kAll, 0, 0}, {"nothing", 64, 64, 0, 0}, {"sums", 64, kAll, 200, 0}, {"sums", 64, kAll, 400, 0}, {"shuffles", 64, kAll, 200, 0}, {"shuffles", 64, kAll, 400, 0},
    {"branches", 64, kAll, 200, 0}, {"constants", 64, kAll, 200, 0}, {"constants", 64, kAll, 400, 0},
    // from places that lie in 1 KB, up to 16 MB
    {"read1", 64, kAll, 200, 0xff}, {"read1", 64, kAll, 200, 0x3ff}, {"read1", 64, kAll, 200, 0x7ff}, {"read1", 64, kAll, 200, 0xfff}, {"read1", 64, kAll, 200, 0x3fff}, {"read1", 64, kAll, 200, 0xffff}, {"read1", 64, kAll, 200, 0x3ffff},
    {"read1", 64, kAll, 200, 0x3fffff}, {"read2", 64, kAll, 200, 0xff}, {"read2", 64, kAll, 200, 0x3fff}, {"read2", 64, kAll, 200, 0x3fffff}, {"read4", 64, kAll, 200, 0xff}, {"read4", 64, kAll, 200, 0x3ff}, {"read4", 64, kAll, 200, 0x7ff},
    {"read4", 64, kAll, 200, 0xfff}, {"read4", 64, kAll, 200, 0x1fff}, {"read4", 64, kAll, 200, 0x3fff}, {"read4", 64, kAll, 200, 0x7fff}, {"read4", 64, kAll, 200, 0xffff}, {"read4", 64, kAll, 200, 0x3ffff}, {"read4", 64, kAll, 200, 0x3fffff},
    {"same4", 64, kAll, 200, 0xff}, {"same4", 64, kAll, 200, 0x3fff}, {"same4", 64, kAll, 200, 0x3fffff}, {"far1", 64, kAll, 100, 0xff}, {"far1", 64, kAll, 100, 0x3fff}, {"far1", 64, kAll, 100, 0xffff}, {"far1", 64, kAll, 100, 0x3fffff},
    {"far4", 64, kAll, 100, 0xff}, {"far4", 64, kAll, 100, 0x3fff}, {"far4", 64, kAll, 100, 0x3fffff},
    // one SIMD group alone, then all
    {"chase", 16, 16, 4000, 0xff}, {"chase", 16, 16, 4000, 0xfff}, {"chase", 16, 16, 4000, 0x3fff}, {"chase", 16, 16, 4000, 0xffff}, {"chase", 16, 16, 4000, 0x3fffff}, {"chase", 64, kAll, 100, 0xff}, {"chase", 64, kAll, 100, 0x3fff}, {"chase", 64, kAll, 100, 0x3fffff},
    {"write1", 64, kAll, 200, 0xff}, {"write1", 64, kAll, 200, 0x3fff}, {"write1", 64, kAll, 200, 0x3fffff}, {"write4", 64, kAll, 200, 0xff}, {"write4", 64, kAll, 200, 0x3fff}, {"write4", 64, kAll, 200, 0x3fffff},
    {"shared1", 64, kAll, 200, 0}, {"shared4", 64, kAll, 200, 0}, {"lay1", 64, kAll, 200, 0}, {"lay4", 64, kAll, 200, 0}, {"shared4", 128, kAll, 200, 0}, {"shared4", 256, kAll, 200, 0},
    // lookups and calculations in one round
    {"mixed4", 64, kAll, 100, 0x3fff}, {"mixed16", 64, kAll, 100, 0x3fff}, {"mixed32", 64, kAll, 100, 0x3fff}, {"mixed64", 64, kAll, 100, 0x3fff}, {"mixed128", 64, kAll, 100, 0x3fff}, {"barriers", 16, kAll, 100, 0}, {"barriers", 64, kAll, 100, 0}, {"barriers", 128, kAll, 100, 0}, {"barriers", 256, kAll, 100, 0},
    // textures, counting, divisions
    {"texel1", 64, kAll, 200, 0}, {"texel4", 64, kAll, 200, 0}, {"texel4h", 64, kAll, 200, 0}, {"sample4", 64, kAll, 200, 0}, {"mixed4c", 64, kAll, 200, 0}, {"mixed4h", 64, kAll, 200, 0},
    {"gather1", 64, kAll, 200, 0}, {"gather4", 64, kAll, 200, 0}, {"around", 64, kAll, 100, 0}, {"corners", 64, kAll, 100, 0}, {"puts4", 64, kAll, 200, 0}, {"puts1", 64, kAll, 200, 0},
    {"count1", 64, kAll, 100, 0}, {"counts", 64, kAll, 100, 0xffff}, {"bins", 64, kAll, 100, 0xff}, {"bins", 64, kAll, 100, 0xffff}, {"own_bins", 64, kAll, 100, 0xff}, {"own_bins", 256, kAll, 100, 0xff},
    // atomics of 0, 1, 2, 4, 8 and all 16 lanes
    {"some", 64, kAll, 100, 0}, {"some", 64, kAll, 100, 1}, {"some", 64, kAll, 100, 2}, {"some", 64, kAll, 100, 4}, {"some", 64, kAll, 100, 8}, {"some", 64, kAll, 100, 16}, {"own_some", 64, kAll, 100, 0}, {"own_some", 64, kAll, 100, 1}, {"own_some", 64, kAll, 100, 2}, {"own_some", 64, kAll, 100, 4}, {"own_some", 64, kAll, 100, 8}, {"own_some", 64, kAll, 100, 16},
    {"divides", 64, kAll, 100, 0}, {"divides_place", 64, kAll, 100, 0},
};

static int byTime(const void *a, const void *b)
{
    const double x = *(const double *)a, y = *(const double *)b;
    return (x > y) - (x < y);
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        NSError *error = nil;
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        NSURL *const beside = [[[NSURL fileURLWithPath:@(argv[0])] URLByDeletingLastPathComponent] URLByAppendingPathComponent:@"clocks.metallib"];
        id<MTLLibrary> library = [device newLibraryWithURL:beside error:&error];
        id<MTLCommandQueue> queue = [device newCommandQueue];
        id<MTLBuffer> in = [device newBufferWithLength:4 * kWords options:MTLResourceStorageModeShared], out = [device newBufferWithLength:4 * kWords options:MTLResourceStorageModeShared];
        if (library == nil || in == nil || out == nil) {
            printf("clocks: FAILED: %s\n", error.localizedDescription.UTF8String ?: "no buffers");
            return 1;
        }
        static const MTLPixelFormat formats[5] = {MTLPixelFormatR32Float, MTLPixelFormatRGBA8Unorm, MTLPixelFormatRGBA16Float, MTLPixelFormatRGBA8Unorm, MTLPixelFormatR32Float};
        id<MTLTexture> textures[5];
        for (int k = 0; k < 5; k++) {
            MTLTextureDescriptor *what = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:formats[k] width:1024 height:1024 mipmapped:NO];
            what.usage = k < 3 ? MTLTextureUsageShaderRead : MTLTextureUsageShaderWrite;
            textures[k] = [device newTextureWithDescriptor:what];
            if (k < 3) { // (floats: small numbers, and none that is none)
                [textures[k] replaceRegion:MTLRegionMake2D(0, 0, 1024, 1024) mipmapLevel:0 withBytes:in.contents bytesPerRow:k == 2 ? 8192 : 4096];
            }
        }
        const unsigned less = argc > 1 ? (unsigned)MAX(1, atoi(argv[1])) : 1; // for a GPU in software: a so many-th of the threads
        for (uint32_t i = 0; i < kWords; i++) {
            ((uint32_t *)in.contents)[i] = i * 2654435761u >> 9;
        }
        printf("on %s\n", device.name.UTF8String);
        for (size_t k = 0; k < sizeof(kTries) / sizeof(kTries[0]); k++) {
            const struct Try t = kTries[k];
            const uint32_t numbers[4] = {t.rounds, t.mask, 0, 0}, threads = MAX(t.group, t.threads / less);
            id<MTLComputePipelineState> state = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@(t.name)] error:&error];
            if (state == nil) {
                printf("clocks: FAILED: %s: %s\n", t.name, error.localizedDescription.UTF8String);
                return 1;
            }
            double times[kTimes];
            for (int turn = -1; turn < kTimes; turn++) { // the first makes the program
                id<MTLCommandBuffer> commands = [queue commandBuffer];
                id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
                [encoder setComputePipelineState:state];
                [encoder setBuffer:in offset:0 atIndex:0];
                [encoder setBuffer:out offset:0 atIndex:1];
                [encoder setBytes:numbers length:sizeof(numbers) atIndex:2];
                [encoder setBuffer:in offset:0 atIndex:3];
                for (int i = 0; i < 5; i++) {
                    [encoder setTexture:textures[i] atIndex:i];
                }
                [encoder setThreadgroupMemoryLength:4096 atIndex:0];
                [encoder dispatchThreadgroups:MTLSizeMake(threads / t.group, 1, 1) threadsPerThreadgroup:MTLSizeMake(t.group, 1, 1)];
                [encoder endEncoding];
                [commands commit];
                [commands waitUntilCompleted];
                if (commands.error != nil) {
                    printf("clocks: FAILED: %s: %s\n", t.name, commands.error.localizedDescription.UTF8String);
                    return 1;
                }
                if (turn >= 0) {
                    times[turn] = (commands.GPUEndTime - commands.GPUStartTime) * 1e3;
                }
            }
            qsort(times, kTimes, sizeof(times[0]), byTime);
            printf("%-13s %4u %6u %5u %8x %9.3f %9.3f\n", t.name, t.group, threads, t.rounds, t.mask, times[0], times[kTimes / 2]);
        }
        printf("clocks: ok\n");
    }
    return 0;
}
