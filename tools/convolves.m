// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// convolves: how long convolutions by MPSGraph take, to be run with one version of the plug-in and with the next one. MPSGraph takes a kernel of its own for each.
// `first`: the shortest of the first three runs; `known`: the shortest of all, after the arguments have come often enough for a program of their
// own (v3dknown). The number at the end is one of all bits of the result: the versions have to agree in it. The last line is "convolves: ok", or what failed.
//   convolves [1]: with an argument each runs once only, for a GPU in software. ONLY=<so many-th>: this one alone
//   xcrun clang -fobjc-arc -framework Metal -framework Foundation -framework MetalPerformanceShaders -framework MetalPerformanceShadersGraph -o convolves tools/convolves.m
#import <MetalPerformanceShadersGraph/MetalPerformanceShadersGraph.h>

// channels in and out, how wide the filter is, pixels each way, halves instead of floats, relu, the step, pixels before channels
static const struct Shape { uint16_t in, out, wide, side; bool half, relu; uint8_t step; bool last; } shapes[] = {
    {32, 32, 3, 112, true, false, 1, true},
    {32, 32, 3, 112, false, false, 1, true},
    {64, 64, 3, 56, true, true, 1, true},
    {32, 64, 3, 112, true, true, 2, true},
    {16, 32, 5, 112, true, true, 1, true},
    {128, 64, 1, 56, true, false, 1, true},
    {32, 32, 3, 112, true, true, 1, false},
    {3, 16, 3, 224, true, true, 2, true},
};
enum { kFirst = 3, kMost = 300 };

static void
put(void *into, NSUInteger i, bool half, float v)
{
    if (half) {
        ((__fp16 *)into)[i] = (__fp16)v;
    } else {
        ((float *)into)[i] = v;
    }
}

static bool
run(id<MTLDevice> device, id<MTLCommandQueue> queue, const struct Shape *s, bool once)
{
    const MPSDataType type = s->half ? MPSDataTypeFloat16 : MPSDataTypeFloat32;
    const NSUInteger bytes = s->half ? 2 : 4, after = (s->side + s->step - 1) / s->step;
    NSArray<NSNumber *> *const from = s->last ? @[@1, @(s->side), @(s->side), @(s->in)] : @[@1, @(s->in), @(s->side), @(s->side)];
    NSArray<NSNumber *> *const to = s->last ? @[@1, @(after), @(after), @(s->out)] : @[@1, @(s->out), @(after), @(after)];
    MPSGraph *graph = [MPSGraph new];
    MPSGraphTensor *x = [graph placeholderWithShape:from dataType:type name:nil];
    const NSUInteger count = (NSUInteger)s->in * s->out * s->wide * s->wide;
    NSMutableData *weights = [NSMutableData dataWithLength:bytes * count];
    for (NSUInteger i = 0; i < count; i++) {
        put(weights.mutableBytes, i, s->half, ((i * 7919) % 1000 / 1000.0f - 0.5f) * 4 / s->in);
    }
    MPSGraphConvolution2DOpDescriptor *how = [MPSGraphConvolution2DOpDescriptor descriptorWithStrideInX:s->step strideInY:s->step dilationRateInX:1 dilationRateInY:1 groups:1
        paddingStyle:MPSGraphPaddingStyleTF_SAME dataLayout:s->last ? MPSGraphTensorNamedDataLayoutNHWC : MPSGraphTensorNamedDataLayoutNCHW weightsLayout:MPSGraphTensorNamedDataLayoutOIHW];
    MPSGraphTensor *y = [graph convolution2DWithSourceTensor:x weightsTensor:[graph constantWithData:weights shape:@[@(s->out), @(s->in), @(s->wide), @(s->wide)] dataType:type]
        descriptor:how name:nil];
    if (s->relu) {
        y = [graph reLUWithTensor:y name:nil];
    }
    MPSGraphCompilationDescriptor *plain = [MPSGraphCompilationDescriptor new];
    plain.optimizationLevel = MPSGraphOptimizationLevel0; // for the GPU
    MPSGraphExecutable *made = [graph compileWithDevice:[MPSGraphDevice deviceWithMTLDevice:device] feeds:@{x : [[MPSGraphShapedType alloc] initWithShape:from dataType:type]}
        targetTensors:@[y] targetOperations:nil compilationDescriptor:plain];
    // (64 bytes more: in software nothing is known of what lies behind whole pages)
    id<MTLBuffer> have = [device newBufferWithLength:bytes * s->in * s->side * s->side + 64 options:0], result = [device newBufferWithLength:bytes * s->out * after * after + 64 options:0];
    if (made == nil || have == nil || result == nil) {
        printf("FAILED: not compiled\n");
        return false;
    }
    for (NSUInteger i = 0; i < (NSUInteger)s->in * s->side * s->side; i++) {
        put(have.contents, i, s->half, (i * 104729) % 997 / 997.0f);
    }
    MPSGraphTensorData *input = [[MPSGraphTensorData alloc] initWithMTLBuffer:have shape:from dataType:type], *output = [[MPSGraphTensorData alloc] initWithMTLBuffer:result shape:to dataType:type];
    double first = 1e9, known = 1e9, spent = 0;
    for (int turn = 0; turn < (once ? 1 : kMost) && (turn < 30 || spent < 1500); turn++) {
        @autoreleasepool {
            MPSCommandBuffer *commands = [MPSCommandBuffer commandBufferFromCommandQueue:queue];
            id<MTLCommandBuffer> last = commands.rootCommandBuffer;
            [made encodeToCommandBuffer:commands inputsArray:@[input] resultsArray:@[output] executionDescriptor:nil];
            [commands commit];
            [commands waitUntilCompleted];
            if (last.error != nil) {
                printf("FAILED: %s\n", last.error.localizedDescription.UTF8String);
                return false;
            }
            const double ms = (last.GPUEndTime - last.GPUStartTime) * 1e3;
            spent += ms;
            if (turn < kFirst) {
                first = MIN(first, ms);
            }
            known = MIN(known, ms);
        }
    }
    uint64_t bits = 14695981039346656037ull;
    for (NSUInteger i = 0; i < bytes * s->out * after * after; i++) {
        bits = (bits ^ ((const uint8_t *)result.contents)[i]) * 1099511628211ull;
    }
    printf("%10.3f %10.3f   %016llx\n", first, known, bits);
    return true;
}

int
main(int argc, char **argv)
{
    (void)argv;
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        id<MTLCommandQueue> queue = [device newCommandQueue];
        if (queue == nil) {
            printf("convolves: FAILED: no device\n");
            return 1;
        }
        const char *only = getenv("ONLY");
        unsigned failed = 0;
        printf("on %s\n%-34s %10s %10s   result\n", device.name.UTF8String, "what", "first ms", "known ms");
        for (int k = 0; k < (int)(sizeof(shapes) / sizeof(shapes[0])); k++) {
            struct Shape s = shapes[k];
            if (only != NULL && atoi(only) != k) {
                continue;
            }
            if (argc > 1) {
                s.side = 16;
            }
            char name[64];
            snprintf(name, sizeof(name), "%u to %u, %ux%u, %s%s%s%s", s.in, s.out, s.wide, s.wide, s.half ? "halves" : "floats", s.relu ? ", relu" : "", s.step == 2 ? ", step 2" : "",
                     s.last ? "" : ", planes");
            printf("%-34s ", name);
            fflush(stdout);
            failed += !run(device, queue, &s, argc > 1);
            fflush(stdout);
        }
        printf(failed == 0 ? "convolves: ok\n" : "convolves: FAILED: %u\n", failed);
        return failed != 0;
    }
}
