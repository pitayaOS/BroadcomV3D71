// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  quick.m
//
//  quick <quick.metallib> <what> <kernel>...: a kernel that takes long to compile gets a first program at once, a full one that takes its place, and the best one for the next process (BroadcomV3D71CompileKernelSoon()). For tools/quick.sh, with the V3D
//  in software. Each dispatch's numbers are compared with what the processor calculates. Exit 1: one is wrong. The kernel "conv" is MetalPerformanceShaders' own of a convolution from 64 channels to 64, whose best
//  program takes seconds: of numbers so small that each sum is exact, however it is grouped.
//    swap <kernel>         dispatches until the full program has done ten and the best one is made, 120 s at most
//    two <kernel>          two pipelines of it, side by side, the same
//    same conv             of any floats, always the same ones: as long as swap, and every dispatch has to leave the same bits as the first
//    same quick_floats     likewise
//    pictures <kernel> <n> a new pipeline of the kernel for each of so many dispatches, as Core Image does it, and then until the best program is made
//    once <kernel> <ms>    one dispatch, and the process ends so many milliseconds later
//    busy <kernel> <ms>    one dispatch, and for so many milliseconds many short ones of quick_short, as a program that computes without a break
//    many <kernel> <n>     so many dispatches, whichever program does them
//    archive <kernel>      the pipeline is added to an archive, which is written
//
#import <Metal/Metal.h>
#import <MetalPerformanceShaders/MetalPerformanceShaders.h>
#import <dlfcn.h>
#import <objc/runtime.h>

enum { kThreads = 48, kGroup = 16 };
static void (*soonCounts)(uint64_t[4]);
static uint32_t seed = 4711;
static void (^meanwhile)(void); // when a dispatch has its first program, and has not run yet

static uint32_t some(void)
{
    seed = seed * 1664525u + 1013904223u;
    return seed ^ seed >> 13;
}

enum { kSide = 8, kChannels = 64, kWide = 5 };

/// MPS' convolution of small numbers; NO: a number is wrong, or the job failed. `floats`: of any, always the same, and every time has to leave the bits of the first
static BOOL isRightConvolution(id<MTLCommandQueue> queue, BOOL floats)
{
    static MPSCNNConvolution *filter;
    static float weights[kChannels][kWide][kWide][kChannels];
    id<MTLDevice> device = queue.device;
    if (filter == nil) {
        for (uint32_t i = 0; i < sizeof(weights) / sizeof(float); i++) {
            (&weights[0][0][0][0])[i] = floats ? (float)(int32_t)some() / 0x1p31f : (float)(some() % 3) - 1;
        }
        MPSCNNConvolutionDescriptor *d = [MPSCNNConvolutionDescriptor cnnConvolutionDescriptorWithKernelWidth:kWide kernelHeight:kWide inputFeatureChannels:kChannels outputFeatureChannels:kChannels neuronFilter:nil];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        filter = [[MPSCNNConvolution alloc] initWithDevice:device convolutionDescriptor:d kernelWeights:&weights[0][0][0][0] biasTerms:NULL flags:MPSCNNConvolutionFlagsNone];
#pragma clang diagnostic pop
    }
    static float in[kSide][kSide][kChannels], out[kSide][kSide][kChannels], before[kSide][kSide][kChannels];
    static BOOL there;
    seed = floats ? 815 : seed;
    for (uint32_t i = 0; i < sizeof(in) / sizeof(float); i++) {
        (&in[0][0][0])[i] = !floats ? some() & 1 : i == 4000 ? NAN : (float)(int32_t)some() / 0x1p31f;
    }
    MPSImageDescriptor *d = [MPSImageDescriptor imageDescriptorWithChannelFormat:MPSImageFeatureChannelFormatFloat32 width:kSide height:kSide featureChannels:kChannels];
    MPSImage *from = [[MPSImage alloc] initWithDevice:device imageDescriptor:d], *to = [[MPSImage alloc] initWithDevice:device imageDescriptor:d];
    [from writeBytes:in dataLayout:MPSDataLayoutHeightxWidthxFeatureChannels imageIndex:0];
    id<MTLCommandBuffer> commands = [queue commandBuffer];
    [filter encodeToCommandBuffer:commands sourceImage:from destinationImage:to];
    [commands commit];
    [commands waitUntilCompleted];
    if (commands.error != nil) {
        printf("quick: WRONG: conv: %s\n", commands.error.localizedDescription.UTF8String);
        return NO;
    }
    [to readBytes:out dataLayout:MPSDataLayoutHeightxWidthxFeatureChannels imageIndex:0];
    if (floats) {
        if (!there) {
            memcpy(before, out, sizeof(out));
            there = YES;
        }
        uint32_t others = 0;
        for (uint32_t i = 0; i < sizeof(out) / sizeof(float); i++) {
            others += ((const uint32_t *)out)[i] != ((const uint32_t *)before)[i];
        }
        static BOOL said;
        if (others != 0 && !said) {
            printf("quick: WRONG: conv: %u of %zu numbers have other bits than at first\n", others, sizeof(out) / sizeof(float));
            said = YES;
        }
        return others == 0;
    }
    for (int y = 0; y < kSide; y++) {
        for (int x = 0; x < kSide; x++) {
            for (int o = 0; o < kChannels; o++) {
                float sum = 0;
                for (int b = 0; b < kWide; b++) {
                    for (int a = 0; a < kWide; a++) {
                        const int p = x + a - kWide / 2, q = y + b - kWide / 2;
                        for (int i = 0; i < kChannels && p >= 0 && q >= 0 && p < kSide && q < kSide; i++) {
                            sum += in[q][p][i] * weights[o][b][a][i];
                        }
                    }
                }
                if (out[y][x][o] != sum) {
                    printf("quick: WRONG: conv: pixel %d %d, channel %d: %g and not %g\n", x, y, o, out[y][x][o], sum);
                    return NO;
                }
            }
        }
    }
    return YES;
}

/// One dispatch of `pipeline`; NO: a number is wrong, or the job failed
static BOOL isRight(id<MTLCommandQueue> queue, id<MTLComputePipelineState> pipeline, NSString *name)
{
    if (pipeline == nil) {
        return isRightConvolution(queue, NO);
    }
    const BOOL floats = [name isEqualToString:@"quick_floats"];
    seed = floats ? 4242 : seed;
    const uint32_t in = [name isEqualToString:@"quick_short"] ? 8 : 112, out = in == 112 ? 12 : 4, more = [name isEqualToString:@"quick_told"] ? 5 : 0;
    id<MTLDevice> device = queue.device;
    id<MTLBuffer> a = [device newBufferWithLength:4 * in * kThreads options:0], w = [device newBufferWithLength:4 * in * out options:0], r = [device newBufferWithLength:4 * out * kThreads options:0];
    uint32_t *x = a.contents, *y = w.contents;
    for (uint32_t i = 0; i < in * kThreads; i++) {
        x[i] = some();
    }
    for (uint32_t i = 0; i < in * out; i++) {
        y[i] = some();
    }
    id<MTLCommandBuffer> commands = [queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
    [encoder setComputePipelineState:pipeline];
    [encoder setBuffer:a offset:0 atIndex:0];
    [encoder setBuffer:w offset:0 atIndex:1];
    [encoder setBuffer:r offset:0 atIndex:2];
    [encoder setBytes:&more length:sizeof(more) atIndex:3];
    [encoder dispatchThreadgroups:MTLSizeMake(kThreads / kGroup, 1, 1) threadsPerThreadgroup:MTLSizeMake(kGroup, 1, 1)];
    [encoder endEncoding];
    if (meanwhile != nil) {
        meanwhile();
    }
    [commands commit];
    [commands waitUntilCompleted];
    if (commands.error != nil) {
        printf("quick: WRONG: %s: %s\n", name.UTF8String, commands.error.localizedDescription.UTF8String);
        return NO;
    }
    if (floats) {
        static NSData *before;
        NSData *const now = [NSData dataWithBytes:r.contents length:r.length];
        before = before ?: now;
        if (![before isEqual:now]) {
            printf("quick: WRONG: %s: other bits than at first\n", name.UTF8String);
        }
        return [before isEqual:now];
    }
    for (uint32_t at = 0; at < kThreads; at++) {
        for (uint32_t o = 0; o < out; o++) {
            uint32_t sum = o + (o < more ? o : 0);
            for (uint32_t i = 0; i < in; i++) {
                sum += (x[at * in + i] ^ (at % kGroup * 0x9e3779b9u + i)) * y[o * in + i];
            }
            if (((const uint32_t *)r.contents)[at * out + o] != sum) {
                printf("quick: WRONG: %s: thread %u, number %u: %08x and not %08x\n", name.UTF8String, at, o, ((const uint32_t *)r.contents)[at * out + o], sum);
                return NO;
            }
        }
    }
    return YES;
}

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        NSString *what = @(argc > 2 ? argv[2] : ""), *name = @(argc > 3 ? argv[3] : "");
        Dl_info where;
        void *plugin = dladdr((__bridge const void *)[device class], &where) != 0 ? dlopen(where.dli_fname, RTLD_NOW | RTLD_NOLOAD) : NULL;
        soonCounts = plugin != NULL ? dlsym(plugin, "BroadcomV3D71SoonCounts") : NULL;
        id<MTLLibrary> library = argc > 3 ? [device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:nil] : nil;
        id<MTLFunction> function = [library newFunctionWithName:name];
        const BOOL conv = [name isEqualToString:@"conv"];
        if (soonCounts == NULL || (function == nil && !conv)) {
            printf("quick: FAILED: no such plug-in, or no such kernel\n");
            return 2;
        }
        id<MTLCommandQueue> queue = [device newCommandQueue];
        if ([what isEqualToString:@"archive"]) {
            MTLComputePipelineDescriptor *d = [MTLComputePipelineDescriptor new];
            d.computeFunction = function;
            d.maxTotalThreadsPerThreadgroup = kGroup;
            id<MTLBinaryArchive> archive = [device newBinaryArchiveWithDescriptor:[MTLBinaryArchiveDescriptor new] error:nil];
            NSError *error = nil;
            const BOOL added = [archive addComputePipelineFunctionsWithDescriptor:d error:&error];
            const uint64_t before = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            __block BOOL written = NO;
            __block NSError *why = nil;
            meanwhile = ^{
                NSError *e = nil;
                written = [archive serializeToURL:[NSURL fileURLWithPath:@(argv[4])] error:&e];
                why = e;
            };
            const BOOL right = isRight(queue, [device newComputePipelineStateWithDescriptor:d options:0 reflection:nil error:nil], name);
            error = why ?: error;
            printf("archive: added %d, written %d, the dispatch %s, %.0f ms %s\n", added, written, right ? "right" : "wrong", (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - before) / 1e6, error.localizedDescription.UTF8String ?: "");
            return !(added && written && right);
        }
        if ([what isEqualToString:@"from"]) { // archive <kernel>'s file: nothing else is asked
            MTLComputePipelineDescriptor *d = [MTLComputePipelineDescriptor new];
            d.computeFunction = function;
            d.maxTotalThreadsPerThreadgroup = kGroup;
            MTLBinaryArchiveDescriptor *from = [MTLBinaryArchiveDescriptor new];
            from.url = [NSURL fileURLWithPath:@(argv[4])];
            d.binaryArchives = @[[device newBinaryArchiveWithDescriptor:from error:nil]];
            const BOOL right = isRight(queue, [device newComputePipelineStateWithDescriptor:d options:0 reflection:nil error:nil], name);
            uint64_t counts[4];
            soonCounts(counts);
            printf("from: %s, %llu first programs\n", right ? "right" : "wrong", counts[0]);
            return !right;
        }
        id<MTLComputePipelineState> pipelines[2] = {conv ? nil : [device newComputePipelineStateWithFunction:function error:nil]};
        const uint32_t each = [what isEqualToString:@"two"] ? 2 : 1;
        pipelines[1] = each == 2 ? [device newComputePipelineStateWithFunction:function error:nil] : nil;
        const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        uint64_t counts[4] = {0};
        uint32_t wrong = 0, all = 0, before = 0;
        double first = 0;
        const BOOL anew = [what isEqualToString:@"pictures"];
        const uint32_t many = [what isEqualToString:@"many"] && argc > 4 ? (uint32_t)atoi(argv[4]) : 0;
        do {
            pipelines[0] = anew ? [device newComputePipelineStateWithFunction:function error:nil] : pipelines[0];
            for (uint32_t k = 0; k < each; k++) {
                @autoreleasepool {
                    wrong += !([what isEqualToString:@"same"] && conv ? isRightConvolution(queue, YES) : isRight(queue, pipelines[k], name));
                }
            }
            all += each;
            soonCounts(counts);
            before += counts[2] == 0 ? each : 0;
            first = first == 0 ? (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1e6 : first;
        } while (anew && argc > 4 ? all < (uint32_t)atoi(argv[4]) : many != 0 ? all < many : ![what isEqualToString:@"once"] && ![what isEqualToString:@"busy"] && counts[0] != 0 && (counts[2] < 10 * each || counts[3] != 0) && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began < 120 * NSEC_PER_SEC);
        for (; anew && counts[3] != 0 && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began < 120 * NSEC_PER_SEC; soonCounts(counts)) {
            usleep(10000);
        }
        printf("%s: %u dispatches, %u wrong, %u before the full program, which did %llu; first programs %llu, full ones %llu, best ones to come %llu; the first dispatch after %.0f ms\n", what.UTF8String, all, wrong, before, counts[2], counts[0],
               counts[1], counts[3], first);
        fflush(stdout);
        if (many != 0) {
            usleep(500000); // (what is to be made beside has begun then, and the log has a line of it)
        }
        if ([what isEqualToString:@"busy"] && argc > 4) {
            id<MTLComputePipelineState> brief = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"quick_short"] error:nil];
            const uint64_t from = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            uint32_t jobs = 0;
            for (; clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - from < (uint64_t)atoi(argv[4]) * NSEC_PER_MSEC; jobs++) {
                @autoreleasepool {
                    wrong += !isRight(queue, brief, @"quick_short");
                }
            }
            printf("busy: %u short dispatches, %u wrong\n", jobs, wrong);
            fflush(stdout);
        }
        if ([what isEqualToString:@"once"] && argc > 4) {
            usleep((useconds_t)atoi(argv[4]) * 1000);
        }
        return wrong != 0;
    }
}
