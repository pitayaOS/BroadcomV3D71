// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// blurs [<rounds> [<width> <height>]]: Apple's blur kernels (MPSImageConvolution), timed by the GPU's own clock, with the compiler's two orders of a program: the one that saves
// registers, and the first one (V3DC_FIRST_ORDER). Each in processes of its own, by turns, in one start of the machine; and whether both leave the same picture.
// On another GPU than ours both are the same program.
//   xcrun clang -fobjc-arc -framework Metal -framework Foundation -framework MetalPerformanceShaders -o blurs tools/blurs.m
#import <MetalPerformanceShaders/MetalPerformanceShaders.h>
#include <spawn.h>
#include <sys/wait.h>

enum { kTimes = 6, kCases = 6 };
static size_t kWidth = 1920, kHeight = 1080;
static const struct {
    int wide, high;
    MTLPixelFormat format;
    const char *name;
} kBlurs[kCases] = {
    {31, 1, MTLPixelFormatRGBA8Unorm, "31 x  1, 8 bits"}, {1, 31, MTLPixelFormatRGBA8Unorm, " 1 x 31, 8 bits"},
    {31, 1, MTLPixelFormatRGBA16Float, "31 x  1, 16 bits"}, {1, 31, MTLPixelFormatRGBA16Float, " 1 x 31, 16 bits"},
    {9, 1, MTLPixelFormatRGBA8Unorm, " 9 x  1, 8 bits"}, {1, 9, MTLPixelFormatRGBA8Unorm, " 1 x  9, 8 bits"},
};

/// The child: a line for each blur, the shortest time in ms and the picture's sum
static int blurs(void)
{
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    id<MTLCommandQueue> queue = [device newCommandQueue];
    printf("%s\n", device.name.UTF8String);
    for (int n = 0; n < kCases; n++) {
        @autoreleasepool {
            const NSUInteger bytes = kWidth * (kBlurs[n].format == MTLPixelFormatRGBA8Unorm ? 4 : 8);
            MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:kBlurs[n].format width:kWidth height:kHeight mipmapped:NO];
            descriptor.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
            id<MTLTexture> from = [device newTextureWithDescriptor:descriptor], to = [device newTextureWithDescriptor:descriptor];
            NSMutableData *rows = [NSMutableData dataWithLength:bytes * kHeight];
            uint32_t random = 1;
            for (size_t i = 0; i < kWidth * kHeight * 4; i++) {
                random = random * 1664525 + 1013904223;
                if (bytes == kWidth * 4) {
                    ((uint8_t *)rows.mutableBytes)[i] = random >> 24;
                } else {
                    ((__fp16 *)rows.mutableBytes)[i] = (random >> 8) / 16777216.0f;
                }
            }
            [from replaceRegion:MTLRegionMake2D(0, 0, kWidth, kHeight) mipmapLevel:0 withBytes:rows.bytes bytesPerRow:bytes];
            const int weights = kBlurs[n].wide * kBlurs[n].high;
            float weight[31], sum = 0;
            for (int k = 0; k < weights; k++) {
                sum += weight[k] = 1 + (k * 7 % 11) * 0.2f;
            }
            for (int k = 0; k < weights; k++) {
                weight[k] /= sum;
            }
            MPSImageConvolution *blur = [[MPSImageConvolution alloc] initWithDevice:device kernelWidth:kBlurs[n].wide kernelHeight:kBlurs[n].high weights:weight];
            blur.edgeMode = MPSImageEdgeModeClamp;
            double best = 1e9;
            for (int k = 0; k <= kTimes; k++) { // the first one makes the program
                id<MTLCommandBuffer> commands = [queue commandBuffer];
                [blur encodeToCommandBuffer:commands sourceTexture:from destinationTexture:to];
                [commands commit];
                [commands waitUntilCompleted];
                if (commands.error != nil) {
                    printf("FAILED %s\n", commands.error.localizedDescription.UTF8String);
                    return 1;
                }
                best = k > 0 ? MIN(best, (commands.GPUEndTime - commands.GPUStartTime) * 1e3) : best;
            }
            [to getBytes:rows.mutableBytes bytesPerRow:bytes fromRegion:MTLRegionMake2D(0, 0, kWidth, kHeight) mipmapLevel:0];
            uint64_t hash = 0xcbf29ce484222325;
            for (size_t i = 0; i < rows.length; i++) {
                hash = (hash ^ ((const uint8_t *)rows.bytes)[i]) * 0x100000001b3;
            }
            printf("%.3f %016llx\n", best, hash);
        }
    }
    return 0;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc > 3) {
            kWidth = strtoul(argv[2], NULL, 0);
            kHeight = strtoul(argv[3], NULL, 0);
        }
        if (argc > 1 && strcmp(argv[1], "child") == 0) {
            return blurs();
        }
        const int rounds = argc > 1 ? atoi(argv[1]) : 3;
        extern char **environ;
        double best[2][kCases];
        unsigned long long hash[2][kCases] = {{0}};
        char device[200] = "";
        bool same = true, failed = false;
        for (int which = 0; which < 2; which++) {
            for (int n = 0; n < kCases; n++) {
                best[which][n] = 1e9;
            }
        }
        for (int turn = 0; turn < 2 * rounds; turn++) {
            const int which = turn & 1; // 0: the first order
            setenv("V3DALLOW", which == 0 ? "1655" : "631", 1);
            int ends[2];
            pipe(ends);
            posix_spawn_file_actions_t actions;
            posix_spawn_file_actions_init(&actions);
            posix_spawn_file_actions_adddup2(&actions, ends[1], 1);
            posix_spawn_file_actions_addclose(&actions, ends[0]);
            char wide[24], high[24];
            snprintf(wide, sizeof(wide), "%zu", kWidth);
            snprintf(high, sizeof(high), "%zu", kHeight);
            pid_t child = 0;
            const bool runs = posix_spawn(&child, argv[0], &actions, NULL, (char *[]){argv[0], "child", wide, high, NULL}, environ) == 0;
            close(ends[1]);
            FILE *said = fdopen(ends[0], "r");
            bool whole = runs && fgets(device, sizeof(device), said) != NULL;
            for (int n = 0; n < kCases && whole; n++) {
                double time;
                unsigned long long sum;
                whole = fscanf(said, "%lf %llx", &time, &sum) == 2;
                if (whole) {
                    best[which][n] = MIN(best[which][n], time);
                    same &= hash[which][n] == 0 || hash[which][n] == sum;
                    hash[which][n] = sum;
                }
            }
            fclose(said);
            int status = 1;
            failed |= !whole || waitpid(child, &status, 0) != child || status != 0;
        }
        printf("on %s%zu x %zu pixels, the shortest of %d, ms of the GPU:\n", device, kWidth, kHeight, rounds * kTimes);
        for (int n = 0; n < kCases; n++) {
            same &= hash[0][n] == hash[1][n];
            printf("  %-17s before %8.2f   now %8.2f   %5.2f times as fast   pictures %s\n", kBlurs[n].name, best[0][n], best[1][n], best[0][n] / best[1][n],
                   hash[0][n] == hash[1][n] ? "the same" : "DIFFER");
        }
        printf("blurs: %s\n", failed ? "FAILED: a process ended early" : same ? "ok" : "FAILED: pictures differ");
        return failed || !same;
    }
}
