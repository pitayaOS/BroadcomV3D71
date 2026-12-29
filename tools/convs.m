// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// convs [<rounds>]: Apple's convolution for neural networks (MPSGraph), timed by the GPU's own clock, with the compiler's ways to spare lookups each taken away once: tables in
// threadgroup memory laid out the other way round (V3DC_TABLES_AS_WRITTEN takes it away) and what a loop works out from its round number, 16 rounds at once
// (V3DC_ROUNDS_AS_WRITTEN). Each way in processes of its own, by turns, in one start of the machine; and whether all leave the same numbers. On another GPU than ours all are one.
//   xcrun clang -fobjc-arc -framework Metal -framework Foundation -framework MetalPerformanceShaders -framework MetalPerformanceShadersGraph -o convs tools/convs.m
#import <MetalPerformanceShadersGraph/MetalPerformanceShadersGraph.h>
#include <spawn.h>
#include <sys/wait.h>

enum { kTimes = 3, kCases = 5, kWays = 4 };
static const struct {
    int channels, wide, side;
    MPSDataType type;
    bool swish;
    const char *name;
} kConvolutions[kCases] = {
    {32, 3, 64, MPSDataTypeFloat32, false, " 32 channels, 3 x 3, floats"},
    {64, 3, 64, MPSDataTypeFloat16, false, " 64 channels, 3 x 3, halves"},
    {128, 3, 32, MPSDataTypeFloat16, true, "128 channels, 3 x 3, halves, swish"},
    {256, 1, 32, MPSDataTypeFloat16, false, "256 channels, 1 x 1, halves"},
    {256, 1, 32, MPSDataTypeFloat16, true, "256 channels, 1 x 1, halves, swish"},
};
static const struct {
    const char *allowed, *name;
} kWay[kWays] = {{"1079927", "neither"}, {"1063543", "rounds"}, {"1071735", "tables"}, {"1055351", "both"}};

/// The child: a line for each convolution, the shortest time in ms and the numbers' sum
static int convolutions(void)
{
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    id<MTLCommandQueue> queue = [device newCommandQueue];
    printf("%s\n", device.name.UTF8String);
    for (int n = 0; n < kCases; n++) {
        @autoreleasepool {
            const int channels = kConvolutions[n].channels, wide = kConvolutions[n].wide, side = kConvolutions[n].side;
            const MPSDataType type = kConvolutions[n].type;
            const NSUInteger bytes = type == MPSDataTypeFloat16 ? 2 : 4, count = (NSUInteger)channels * side * side;
            NSArray<NSNumber *> *shape = @[@1, @(channels), @(side), @(side)];
            MPSGraph *graph = [MPSGraph new];
            MPSGraphTensor *in = [graph placeholderWithShape:shape dataType:type name:nil];
            NSMutableData *weights = [NSMutableData dataWithLength:bytes * channels * channels * wide * wide], *bias = [NSMutableData dataWithLength:bytes * channels];
            for (int i = 0; i < channels * channels * wide * wide; i++) {
                const float value = ((i * 7919) % 1000 / 1000.0f - 0.5f) * 4 / channels;
                bytes == 2 ? (void)(((__fp16 *)weights.mutableBytes)[i] = value) : (void)(((float *)weights.mutableBytes)[i] = value);
            }
            for (int i = 0; i < channels; i++) {
                bytes == 2 ? (void)(((__fp16 *)bias.mutableBytes)[i] = i / 512.0f) : (void)(((float *)bias.mutableBytes)[i] = i / 512.0f);
            }
            MPSGraphConvolution2DOpDescriptor *how = [MPSGraphConvolution2DOpDescriptor descriptorWithStrideInX:1 strideInY:1 dilationRateInX:1 dilationRateInY:1 groups:1
                paddingStyle:MPSGraphPaddingStyleTF_SAME dataLayout:MPSGraphTensorNamedDataLayoutNCHW weightsLayout:MPSGraphTensorNamedDataLayoutOIHW];
            MPSGraphTensor *out = [graph convolution2DWithSourceTensor:in weightsTensor:[graph constantWithData:weights shape:@[@(channels), @(channels), @(wide), @(wide)] dataType:type]
                                                            descriptor:how name:nil];
            out = [graph additionWithPrimaryTensor:out secondaryTensor:[graph constantWithData:bias shape:@[@1, @(channels), @1, @1] dataType:type] name:nil];
            out = kConvolutions[n].swish ? [graph multiplicationWithPrimaryTensor:out secondaryTensor:[graph sigmoidWithTensor:out name:nil] name:nil] : [graph reLUWithTensor:out name:nil];
            MPSGraphCompilationDescriptor *plain = [MPSGraphCompilationDescriptor new];
            plain.optimizationLevel = MPSGraphOptimizationLevel0; // on the GPU, whatever else the machine has
            MPSGraphExecutable *made = [graph compileWithDevice:[MPSGraphDevice deviceWithMTLDevice:device] feeds:@{in : [[MPSGraphShapedType alloc] initWithShape:shape dataType:type]}
                                                  targetTensors:@[out] targetOperations:nil compilationDescriptor:plain];
            id<MTLBuffer> from = [device newBufferWithLength:bytes * count options:MTLResourceStorageModeShared], to = [device newBufferWithLength:bytes * count options:MTLResourceStorageModeShared];
            for (NSUInteger i = 0; i < count; i++) {
                const float value = (i * 104729) % 997 / 997.0f;
                bytes == 2 ? (void)(((__fp16 *)from.contents)[i] = value) : (void)(((float *)from.contents)[i] = value);
            }
            MPSGraphTensorData *source = [[MPSGraphTensorData alloc] initWithMTLBuffer:from shape:shape dataType:type], *result = [[MPSGraphTensorData alloc] initWithMTLBuffer:to shape:shape dataType:type];
            double best = 1e9;
            for (int k = 0; k <= kTimes; k++) { // the first one makes the program
                MPSCommandBuffer *commands = [MPSCommandBuffer commandBufferFromCommandQueue:queue];
                [made encodeToCommandBuffer:commands inputsArray:@[source] resultsArray:@[result] executionDescriptor:nil];
                id<MTLCommandBuffer> last = commands.rootCommandBuffer;
                [commands commit];
                [commands waitUntilCompleted];
                if (last.error != nil) {
                    printf("FAILED %s\n", last.error.localizedDescription.UTF8String);
                    return 1;
                }
                best = k > 0 ? MIN(best, (last.GPUEndTime - last.GPUStartTime) * 1e3) : best;
            }
            uint64_t hash = 0xcbf29ce484222325;
            for (NSUInteger i = 0; i < bytes * count; i++) {
                hash = (hash ^ ((const uint8_t *)to.contents)[i]) * 0x100000001b3;
            }
            printf("%.3f %016llx\n", best, hash);
        }
    }
    return 0;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc > 1 && strcmp(argv[1], "child") == 0) {
            return convolutions();
        }
        const int rounds = argc > 1 ? atoi(argv[1]) : 2;
        extern char **environ;
        double best[kWays][kCases];
        unsigned long long hash[kWays][kCases] = {{0}};
        char device[200] = "";
        bool same = true, failed = false;
        for (int way = 0; way < kWays; way++) {
            for (int n = 0; n < kCases; n++) {
                best[way][n] = 1e9;
            }
        }
        for (int turn = 0; turn < kWays * rounds; turn++) {
            const int way = turn % kWays;
            setenv("V3DALLOW", kWay[way].allowed, 1);
            int ends[2];
            pipe(ends);
            posix_spawn_file_actions_t actions;
            posix_spawn_file_actions_init(&actions);
            posix_spawn_file_actions_adddup2(&actions, ends[1], 1);
            posix_spawn_file_actions_addclose(&actions, ends[0]);
            pid_t child = 0;
            const bool runs = posix_spawn(&child, argv[0], &actions, NULL, (char *[]){argv[0], "child", NULL}, environ) == 0;
            close(ends[1]);
            FILE *said = fdopen(ends[0], "r");
            bool whole = runs && fgets(device, sizeof(device), said) != NULL;
            for (int n = 0; n < kCases && whole; n++) {
                double time;
                unsigned long long sum;
                whole = fscanf(said, "%lf %llx", &time, &sum) == 2;
                if (whole) {
                    best[way][n] = MIN(best[way][n], time);
                    same &= hash[way][n] == 0 || hash[way][n] == sum;
                    hash[way][n] = sum;
                }
            }
            fclose(said);
            int status = 1;
            failed |= !whole || !runs || waitpid(child, &status, 0) != child || status != 0;
        }
        printf("on %sthe shortest of %d, ms of the GPU:\n%-36s", device, rounds * kTimes, "");
        for (int way = 0; way < kWays; way++) {
            printf("%16s", kWay[way].name);
        }
        printf("\n");
        for (int n = 0; n < kCases; n++) {
            printf("%-36s", kConvolutions[n].name);
            bool alike = true;
            for (int way = 0; way < kWays; way++) {
                alike &= hash[way][n] == hash[0][n];
                printf("%16.2f", best[way][n]);
            }
            same &= alike;
            printf("   %5.2f times as fast   numbers %s\n", best[0][n] / best[kWays - 1][n], alike ? "the same" : "DIFFER");
        }
        printf("convs: %s\n", failed ? "FAILED: a process ended early" : same ? "ok" : "FAILED: numbers differ");
        return failed || !same;
    }
}
