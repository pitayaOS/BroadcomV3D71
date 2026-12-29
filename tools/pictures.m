// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// pictures: what a picture costs on its way through a kernel, phase by phase, as a photo program does it: two new textures, the program's bytes into both (the second one's are
// written over by the kernel), a kernel that reads one and writes the other, and the result back into the program's memory. For each phase the shortest of all rounds, in ms.
// `new`: the two textures; `in`: replaceRegion, both; `commit`: until commit returns, with what the driver does before a job; `gpu`: by the GPU's own clock; `wait`: from the
// commit's return until the result is there, without `gpu`; `out`: getBytes; `gone`: letting go of the textures; `all`: a whole round, the shortest.
// The lines: `new` textures in each round, or `kept` ones; `over`: textures that lie over two new buffers, into which the program writes and out of which it reads by itself, as programs do
// that have their pictures in buffers; `lent`: the same over the program's own memory (newBufferWithBytesNoCopy), which its caches have.
// Beside them `memcpy`: so many bytes from memory to memory, once with memory that is new. The last line is "pictures: ok", or what failed (the result is looked at in every round).
//   pictures [<a so many-th of each side>]
//   xcrun metal -mmacosx-version-min=26.0 -o pictures.metallib tools/pictures.metal; xcrun clang -fobjc-arc -framework Metal -framework Foundation -o pictures tools/pictures.m
#import <Metal/Metal.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

enum way { kFresh, kKept, kOver, kLent, kWays };
enum { kNew, kIn, kCommit, kGPU, kWait, kOut, kGone, kAll, kPhases, kRounds = 12 };

static double
now(void)
{
    return (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6;
}

static bool
run(id<MTLDevice> device, id<MTLCommandQueue> queue, id<MTLComputePipelineState> state, NSUInteger width, NSUInteger height, enum way way)
{
    const bool keep = way == kKept, buffers = way == kOver || way == kLent;
    const NSUInteger least64 = MAX([device minimumLinearTextureAlignmentForPixelFormat:MTLPixelFormatRGBA8Unorm], (NSUInteger)64);
    width = buffers ? width / (least64 / 4) * (least64 / 4) : width; // rows without gaps
    const NSUInteger row = width * 4, bytes = row * height, page = (NSUInteger)getpagesize(), paged = (bytes + page - 1) / page * page;
    uint32_t *from = malloc(bytes), *to = malloc(bytes);
    void *lent[2] = {NULL, NULL};
    if (way == kLent && (posix_memalign(&lent[0], page, paged) != 0 || posix_memalign(&lent[1], page, paged) != 0)) {
        printf("FAILED: no memory\n");
        return false;
    }
    double least[kPhases], copied = 1e9, first = 1e9;
    for (int k = 0; k < kPhases; k++) {
        least[k] = 1e9;
    }
    if (from == NULL || to == NULL) {
        printf("FAILED: no memory\n");
        return false;
    }
    for (NSUInteger i = 0; i < bytes / 4; i++) {
        from[i] = (uint32_t)i * 2654435761u;
    }
    memset(to, 1, bytes);
    MTLTextureDescriptor *how = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:width height:height mipmapped:NO];
    how.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    how.storageMode = MTLStorageModeShared;
    const MTLRegion all = MTLRegionMake2D(0, 0, width, height);
    id<MTLTexture> kept[2] = {nil, nil};
    bool right = true;
    for (int round = 0; round < kRounds && right; round++) {
        double at[kPhases + 1];
        double gpu = 0;
        @autoreleasepool {
            at[0] = now();
            id<MTLBuffer> under[2] = {nil, nil};
            for (int k = 0; k < 2 && buffers; k++) {
                under[k] = way == kLent ? [device newBufferWithBytesNoCopy:lent[k] length:paged options:MTLResourceStorageModeShared deallocator:nil]
                                        : [device newBufferWithLength:bytes options:MTLResourceStorageModeShared];
            }
            id<MTLTexture> in = kept[0] ?: buffers ? [under[0] newTextureWithDescriptor:how offset:0 bytesPerRow:row] : [device newTextureWithDescriptor:how];
            id<MTLTexture> out = kept[1] ?: buffers ? [under[1] newTextureWithDescriptor:how offset:0 bytesPerRow:row] : [device newTextureWithDescriptor:how];
            at[1] = now();
            if (buffers) {
                memcpy(under[0].contents, from, bytes);
                memcpy(under[1].contents, from, bytes);
            } else {
                [in replaceRegion:all mipmapLevel:0 withBytes:from bytesPerRow:row];
                [out replaceRegion:all mipmapLevel:0 withBytes:from bytesPerRow:row];
            }
            at[2] = now();
            id<MTLCommandBuffer> commands = [queue commandBuffer];
            id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
            [encoder setComputePipelineState:state];
            [encoder setTexture:in atIndex:0];
            [encoder setTexture:out atIndex:1];
            [encoder dispatchThreads:MTLSizeMake(width, height, 1) threadsPerThreadgroup:MTLSizeMake(16, 8, 1)];
            [encoder endEncoding];
            [commands commit];
            at[3] = now();
            [commands waitUntilCompleted];
            at[4] = now();
            gpu = (commands.GPUEndTime - commands.GPUStartTime) * 1e3;
            right = commands.error == nil;
            if (buffers) {
                memcpy(to, under[1].contents, bytes);
            } else {
                [out getBytes:to bytesPerRow:row fromRegion:all mipmapLevel:0];
            }
            at[5] = now();
            if (keep) {
                kept[0] = in;
                kept[1] = out;
            }
        }
        at[6] = now();
        const double phases[kPhases] = {at[1] - at[0], at[2] - at[1], at[3] - at[2], gpu, at[4] - at[3] - gpu, at[5] - at[4], at[6] - at[5], at[6] - at[0]};
        for (int k = 0; k < kPhases; k++) {
            least[k] = MIN(least[k], phases[k]);
        }
        for (NSUInteger i = 0; i < bytes / 4 && right; i++) {
            right = to[i] == (from[i] ^ 0xffffff);
        }
        const double began = now();
        memcpy(to, from, bytes);
        copied = MIN(copied, now() - began);
        const double again = now();
        uint32_t *fresh = malloc(bytes);
        if (fresh != NULL) {
            memcpy(fresh, from, bytes);
        }
        first = MIN(first, now() - again);
        right = right && fresh != NULL && fresh[bytes / 4 - 1] == from[bytes / 4 - 1];
        free(fresh);
    }
    printf("%5lu x %-5lu %-4s", (unsigned long)width, (unsigned long)height, (const char *const[]){"new", "kept", "over", "lent"}[way]);
    for (int k = 0; k < kPhases; k++) {
        printf(" %8.2f", least[k]);
    }
    printf("   %8.2f %8.2f%s\n", copied, first, right ? "" : "   FAILED: a wrong picture");
    fflush(stdout);
    free(from);
    free(to);
    free(lent[0]);
    free(lent[1]);
    return right;
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        NSError *error = nil;
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        id<MTLLibrary> library = [device newLibraryWithURL:[[[NSURL fileURLWithPath:@(argv[0])] URLByDeletingLastPathComponent] URLByAppendingPathComponent:@"pictures.metallib"] error:&error];
        id<MTLComputePipelineState> state = library == nil ? nil : [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"turned"] error:&error];
        id<MTLCommandQueue> queue = [device newCommandQueue];
        if (state == nil || queue == nil) {
            printf("pictures: FAILED: %s\n", error.localizedDescription.UTF8String ?: "no queue");
            return 1;
        }
        const NSUInteger less = argc > 1 ? (NSUInteger)MAX(1, atoi(argv[1])) : 1;
        printf("on %s, ms\n%-18s %8s %8s %8s %8s %8s %8s %8s %8s   %8s %8s\n", device.name.UTF8String, "", "new", "in", "commit", "gpu", "wait", "out", "gone", "all", "memcpy", "to new");
        static const NSUInteger sizes[][2] = {{3884, 5616}, {1920, 1080}, {512, 512}};
        bool right = true;
        for (size_t k = 0; k < sizeof(sizes) / sizeof(sizes[0]); k++) {
            for (enum way way = kFresh; way < kWays; way++) {
                right = run(device, queue, state, sizes[k][0] / less, sizes[k][1] / less, way) && right;
            }
        }
        printf(right ? "pictures: ok\n" : "pictures: FAILED\n");
        return !right;
    }
}
