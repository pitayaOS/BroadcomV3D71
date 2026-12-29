// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  folds.m
//
//  What needs SIMD groups of 32 threads and cannot be compared with this Mac's GPU by functions.sh, the whole way with the software GPU behind the plug-in (tools/soft): what a
//  SIMD group copies together, against the same done here; and Metal Performance Shaders' statistics of pictures, its products of matrices and MPSGraph's attention, which
//  reckon with groups of 32 whatever a pipeline says, against sums done here. tools/folds.sh runs it.
//

#import <Metal/Metal.h>
#import <MetalPerformanceShaders/MetalPerformanceShaders.h>
#import <MetalPerformanceShadersGraph/MetalPerformanceShadersGraph.h>

extern id<MTLDevice> pretendDevice(void);
static int gFailed;

static void say(BOOL good, NSString *what)
{
    gFailed += !good;
    printf("folds: %s: %s\n", what.UTF8String, good ? "ok" : "FAILED");
}

struct Copy {
    uint32_t toRow, toStep, columns, rows, fromRow, fromStep, wide, high;
    int32_t column, row;
};

static void copies(id<MTLDevice> device, NSString *metallib)
{
    static const struct Copy cases[] = {
        {8, 1, 8, 8, 40, 1, 40, 20, 3, 5},     // from the middle
        {2, 1, 2, 8, 7, 1, 7, 9, 6, 4},        // beyond the last column, and beyond the last row
        {9, 1, 9, 7, 30, 1, 20, 20, -4, -3},   // before the first
        {20, 2, 9, 11, 31, 3, 9, 12, 1, 2},    // with steps
        {32, 1, 32, 16, 32, 1, 32, 16, 0, 0},  // more than one round
        {5, 1, 5, 5, 8, 1, 0, 3, 0, 0},        // out of nothing
        {1, 1, 0, 9, 8, 1, 8, 8, 0, 0},        // nothing
        {33, 1, 33, 3, 50, 1, 50, 9, 60, 2},   // all of it outside
    };
    static const struct { const char *name; NSUInteger bytes; BOOL near; } kinds[] = {
        {"copies_words", 4, NO}, {"copies_words_near", 4, YES}, {"copies_bytes", 1, NO}, {"copies_halves", 2, YES}, {"copies_four", 16, NO}};
    NSError *error = nil;
    id<MTLLibrary> library = [device newLibraryWithURL:[NSURL fileURLWithPath:metallib] error:&error];
    id<MTLCommandQueue> queue = [device newCommandQueue];
    for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); k++) {
        const NSUInteger bytes = kinds[k].bytes;
        id<MTLFunction> function = [library newFunctionWithName:@(kinds[k].name)];
        id<MTLComputePipelineState> state = function != nil ? [device newComputePipelineStateWithFunction:function error:&error] : nil;
        int right = 0, all = 0;
        for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]) && state != nil; i++) {
            const struct Copy c = cases[i];
            id<MTLBuffer> in = [device newBufferWithLength:3000 * bytes options:0], out = [device newBufferWithLength:1024 * bytes options:0];
            for (NSUInteger b = 0; b < in.length; b++) {
                ((uint8_t *)in.contents)[b] = (uint8_t)(b * 151 + b / 256 * 31 + 1);
            }
            id<MTLCommandBuffer> commands = [queue commandBuffer];
            id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
            [encoder setComputePipelineState:state];
            [encoder setBuffer:out offset:0 atIndex:0];
            [encoder setBuffer:in offset:0 atIndex:1];
            [encoder setBytes:&c length:sizeof(c) atIndex:2];
            [encoder dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
            [encoder endEncoding];
            [commands commit];
            [commands waitUntilCompleted];
            NSMutableData *want = [NSMutableData dataWithLength:out.length];
            uint8_t *w = want.mutableBytes;
            for (NSUInteger e = 0; e < 1024 * bytes / MIN(bytes, 4u); e++) { // the number 77, in each part of a vector
                w[e * MIN(bytes, 4u)] = 77;
            }
            for (NSUInteger group = 0; group < 2; group++) {
                for (uint32_t y = 0; y < c.rows; y++) {
                    for (uint32_t x = 0; x < c.columns; x++) {
                        int64_t sx = (int64_t)x + c.column, sy = (int64_t)y + c.row;
                        const BOOL outside = sx < 0 || sy < 0 || sx >= c.wide || sy >= c.high;
                        uint8_t *to = w + (group * 512 + y * c.toRow + x * c.toStep) * bytes;
                        if (kinds[k].near && c.wide != 0 && c.high != 0) {
                            sx = MAX(MIN(sx, (int64_t)c.wide - 1), 0);
                            sy = MAX(MIN(sy, (int64_t)c.high - 1), 0);
                        } else if (outside) {
                            if (!kinds[k].near) {
                                memset(to, 0, bytes);
                            }
                            continue;
                        }
                        memcpy(to, (const uint8_t *)in.contents + (group * 1000 + (NSUInteger)(sy * c.fromRow + sx * c.fromStep)) * bytes, bytes);
                    }
                }
            }
            all++;
            const BOOL good = commands.error == nil && memcmp(w, out.contents, want.length) == 0;
            right += good;
            if (!good) {
                NSUInteger first = 0;
                while (first < want.length && w[first] == ((uint8_t *)out.contents)[first]) {
                    first++;
                }
                printf("    copy %zu: %s, element %lu of %lu\n", i, commands.error != nil ? commands.error.localizedDescription.UTF8String : "other numbers", (unsigned long)(first / bytes),
                       (unsigned long)(want.length / bytes));
            }
        }
        say(state != nil && right == all, [NSString stringWithFormat:@"%s: %@", kinds[k].name,
                                           state == nil ? error.localizedDescription ?: @"no such function" : [NSString stringWithFormat:@"%d of %d copies", right, all]]);
    }
}

/// The smallest, the largest, the mean and the variance of pictures
static void statistics(id<MTLDevice> device)
{
    static const NSUInteger sizes[][2] = {{67, 45}, {300, 200}, {9, 5}, {640, 17}};
    int right = 0, all = 0;
    for (size_t s = 0; s < sizeof(sizes) / sizeof(sizes[0]); s++) {
        const NSUInteger width = sizes[s][0], height = sizes[s][1];
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:width height:height mipmapped:NO];
        d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        id<MTLTexture> picture = [device newTextureWithDescriptor:d];
        NSMutableData *bytes = [NSMutableData dataWithLength:width * height * 16];
        float *p = bytes.mutableBytes;
        double least[4] = {INFINITY, INFINITY, INFINITY, INFINITY}, most[4] = {0}, sum[4] = {0}, squares[4] = {0};
        for (NSUInteger i = 0; i < width * height * 4; i++) {
            p[i] = 3 + (float)((i * 7919) % 1009) / 64 + (float)(i % 4);
            least[i % 4] = MIN(least[i % 4], p[i]);
            most[i % 4] = MAX(most[i % 4], p[i]);
            sum[i % 4] += p[i];
            squares[i % 4] += (double)p[i] * p[i];
        }
        [picture replaceRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0 withBytes:p bytesPerRow:width * 16];
        MPSUnaryImageKernel *kernels[3] = {[[MPSImageStatisticsMinAndMax alloc] initWithDevice:device], [[MPSImageStatisticsMean alloc] initWithDevice:device],
                                           [[MPSImageStatisticsMeanAndVariance alloc] initWithDevice:device]};
        for (int k = 0; k < 3; k++) {
            const NSUInteger pixels = k == 1 ? 1 : 2;
            d.width = pixels;
            d.height = 1;
            id<MTLTexture> made = [device newTextureWithDescriptor:d];
            id<MTLCommandBuffer> commands = [[device newCommandQueue] commandBuffer];
            [kernels[k] encodeToCommandBuffer:commands sourceTexture:picture destinationTexture:made];
            [commands commit];
            [commands waitUntilCompleted];
            float got[8] = {0};
            [made getBytes:got bytesPerRow:16 * pixels fromRegion:MTLRegionMake2D(0, 0, pixels, 1) mipmapLevel:0];
            BOOL good = commands.error == nil;
            const double count = (double)(width * height);
            for (int c = 0; c < 4; c++) {
                const double mean = sum[c] / count, variance = squares[c] / count - mean * mean;
                const double first = k == 0 ? least[c] : mean, second = k == 0 ? most[c] : variance;
                good &= fabs(got[c] - first) <= 1e-4 * first && (pixels == 1 || fabs(got[4 + c] - second) <= (k == 0 ? 0 : 1e-3) * second);
            }
            all++;
            right += good;
            if (!good) {
                printf("    %s of %lu x %lu: %g %g %g %g, %g %g %g %g (%s)\n", object_getClassName(kernels[k]), (unsigned long)width, (unsigned long)height, got[0], got[1], got[2], got[3],
                       got[4], got[5], got[6], got[7], commands.error.localizedDescription.UTF8String ?: "no error");
            }
        }
    }
    say(right == all, [NSString stringWithFormat:@"%d of %d statistics of pictures", right, all]);
}

static float nth(NSUInteger i)
{
    return (float)((i * 7919) % 101) / 64 - 0.7f;
}

static void products(id<MTLDevice> device)
{
    static const NSUInteger sizes[][3] = {{40, 40, 40}, {7, 33, 12}, {64, 16, 65}, {1, 128, 100}}; // rows, inner, columns
    int right = 0, all = 0;
    for (size_t s = 0; s < sizeof(sizes) / sizeof(sizes[0]); s++) {
        const NSUInteger rows = sizes[s][0], inner = sizes[s][1], columns = sizes[s][2];
        id<MTLBuffer> a = [device newBufferWithLength:rows * inner * 4 options:0], b = [device newBufferWithLength:inner * columns * 4 options:0],
                      c = [device newBufferWithLength:rows * columns * 4 options:0];
        for (NSUInteger i = 0; i < rows * inner; i++) {
            ((float *)a.contents)[i] = nth(i);
        }
        for (NSUInteger i = 0; i < inner * columns; i++) {
            ((float *)b.contents)[i] = nth(i + 5);
        }
        MPSMatrix *(^matrix)(id<MTLBuffer>, NSUInteger, NSUInteger) = ^(id<MTLBuffer> buffer, NSUInteger r, NSUInteger w) {
            return [[MPSMatrix alloc] initWithBuffer:buffer descriptor:[MPSMatrixDescriptor matrixDescriptorWithRows:r columns:w rowBytes:w * 4 dataType:MPSDataTypeFloat32]];
        };
        MPSMatrixMultiplication *product = [[MPSMatrixMultiplication alloc] initWithDevice:device resultRows:rows resultColumns:columns interiorColumns:inner];
        id<MTLCommandBuffer> commands = [[device newCommandQueue] commandBuffer];
        [product encodeToCommandBuffer:commands leftMatrix:matrix(a, rows, inner) rightMatrix:matrix(b, inner, columns) resultMatrix:matrix(c, rows, columns)];
        [commands commit];
        [commands waitUntilCompleted];
        NSUInteger wrong = 0;
        for (NSUInteger y = 0; y < rows; y++) {
            for (NSUInteger x = 0; x < columns; x++) {
                double sum = 0;
                for (NSUInteger k = 0; k < inner; k++) {
                    sum += (double)nth(y * inner + k) * nth(k * columns + x + 5);
                }
                wrong += !(fabs(((float *)c.contents)[y * columns + x] - sum) < 1e-3);
            }
        }
        all++;
        right += wrong == 0 && commands.error == nil;
        if (wrong != 0 || commands.error != nil) {
            printf("    %lu x %lu x %lu: %lu of %lu are others (%s)\n", (unsigned long)rows, (unsigned long)inner, (unsigned long)columns, (unsigned long)wrong, (unsigned long)(rows * columns),
                   commands.error.localizedDescription.UTF8String ?: "no error");
        }
    }
    say(right == all, [NSString stringWithFormat:@"%d of %d products of matrices", right, all]);
}

/// MPSGraph's scaled dot product attention, whose encoder reckons its threadgroup memory for SIMD groups of 32
static void attention(id<MTLDevice> device)
{
    enum { kHeads = 2, kQueries = 20, kKeys = 24, kDepth = 16 };
    MPSGraph *graph = [MPSGraph new];
    NSData *(^numbers)(NSUInteger, NSUInteger) = ^(NSUInteger count, NSUInteger from) {
        NSMutableData *bytes = [NSMutableData dataWithLength:count * 4];
        for (NSUInteger i = 0; i < count; i++) {
            ((float *)bytes.mutableBytes)[i] = nth(i + from);
        }
        return bytes;
    };
    NSArray<NSNumber *> *of[3] = {@[@1, @(kHeads), @(kQueries), @(kDepth)], @[@1, @(kHeads), @(kKeys), @(kDepth)], @[@1, @(kHeads), @(kKeys), @(kDepth)]};
    MPSGraphTensor *in[3];
    NSData *data[3];
    NSMutableDictionary *feeds = [NSMutableDictionary dictionary];
    for (int i = 0; i < 3; i++) {
        in[i] = [graph placeholderWithShape:of[i] dataType:MPSDataTypeFloat32 name:nil];
        data[i] = numbers(kHeads * (i == 0 ? kQueries : kKeys) * kDepth, (NSUInteger)i * 11);
        feeds[in[i]] = [[MPSGraphTensorData alloc] initWithDevice:[MPSGraphDevice deviceWithMTLDevice:device] data:data[i] shape:of[i] dataType:MPSDataTypeFloat32];
    }
    MPSGraphTensor *made = [graph scaledDotProductAttentionWithQueryTensor:in[0] keyTensor:in[1] valueTensor:in[2] scale:0.25f name:nil];
    NSDictionary *results = [graph runWithMTLCommandQueue:[device newCommandQueue] feeds:feeds targetTensors:@[made] targetOperations:nil];
    static float got[kHeads * kQueries * kDepth];
    [[(MPSGraphTensorData *)results[made] mpsndarray] readBytes:got strideBytes:NULL];
    const float *q = data[0].bytes, *k = data[1].bytes, *v = data[2].bytes;
    NSUInteger wrong = 0;
    for (NSUInteger h = 0; h < kHeads; h++) {
        for (NSUInteger i = 0; i < kQueries; i++) {
            double weights[kKeys], total = 0;
            for (NSUInteger j = 0; j < kKeys; j++) {
                double sum = 0;
                for (NSUInteger d = 0; d < kDepth; d++) {
                    sum += (double)q[(h * kQueries + i) * kDepth + d] * k[(h * kKeys + j) * kDepth + d];
                }
                weights[j] = exp(sum * 0.25);
                total += weights[j];
            }
            for (NSUInteger d = 0; d < kDepth; d++) {
                double sum = 0;
                for (NSUInteger j = 0; j < kKeys; j++) {
                    sum += weights[j] / total * v[(h * kKeys + j) * kDepth + d];
                }
                wrong += !(fabs(got[(h * kQueries + i) * kDepth + d] - sum) < 1e-4);
            }
        }
    }
    say(wrong == 0, [NSString stringWithFormat:@"attention: %lu of %d numbers are others", (unsigned long)wrong, kHeads * kQueries * kDepth]);
}

/// Something done together in a branch where not every thread goes: a thread's address, or texture, that is not there may be nowhere, and must not be read. A job that
/// reads where there is no memory fails.
static void guarded(id<MTLDevice> device)
{
    NSString *source = @"#include <metal_stdlib>\nusing namespace metal;\n"
                        "kernel void constants(device uint *out [[buffer(0)]], const device uint *in [[buffer(1)]], constant uint *c [[buffer(2)]], uint i [[thread_position_in_grid]])\n"
                        "{ uint r = 7; if (in[i] < 32) { r = c[in[i]]; r += simd_sum(1u); } out[i] = r; }\n"
                        "struct Pictures { array<texture2d<uint>, 32> all; };\n"
                        "kernel void pictures(device uint *out [[buffer(0)]], const device uint *in [[buffer(1)]], constant Pictures &p [[buffer(2)]], uint i [[thread_position_in_grid]])\n"
                        "{ uint r = 7; if (in[i] < 32) { r = p.all[in[i]].read(uint2(1, 0)).x; r += simd_sum(1u); } out[i] = r; }\n";
    NSError *error = nil;
    id<MTLLibrary> library = [device newLibraryWithSource:source options:nil error:&error];
    enum { kThreads = 512, kThere = 32 };
    id<MTLBuffer> in = [device newBufferWithLength:kThreads * 4 options:0], constants = [device newBufferWithLength:kThere * 8 options:0], handles = [device newBufferWithLength:kThere * 8 options:0];
    uint32_t *from = in.contents, there[kThreads / 32] = {0};
    NSMutableArray<id<MTLTexture>> *textures = [NSMutableArray array];
    MTLTextureDescriptor *form = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Uint width:2 height:1 mipmapped:NO];
    for (uint32_t k = 0; k < kThere; k++) {
        const uint32_t row[2] = {0, k * 1000 + 5};
        ((uint32_t *)constants.contents)[k] = row[1];
        [textures addObject:[device newTextureWithDescriptor:form]];
        [textures[k] replaceRegion:MTLRegionMake2D(0, 0, 2, 1) mipmapLevel:0 withBytes:row bytesPerRow:8];
        ((MTLResourceID *)handles.contents)[k] = textures[k].gpuResourceID;
    }
    for (uint32_t i = 0; i < kThreads; i++) {
        const uint32_t mixed = i * 2654435761u;
        from[i] = mixed >> 31 ? mixed >> 8 & (kThere - 1) : 0x02000000 + (mixed >> 4); // or far from everything
        there[i / 32] += from[i] < kThere;
    }
    for (NSString *name in @[@"constants", @"pictures"]) {
        id<MTLFunction> function = [library newFunctionWithName:name];
        id<MTLComputePipelineState> state = function != nil ? [device newComputePipelineStateWithFunction:function error:&error] : nil;
        id<MTLBuffer> out = [device newBufferWithLength:kThreads * 4 options:0];
        id<MTLCommandBuffer> commands = [[device newCommandQueue] commandBuffer];
        id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
        BOOL good = state != nil && state.threadExecutionWidth == 32;
        if (good) {
            [encoder setComputePipelineState:state];
            [encoder setBuffer:out offset:0 atIndex:0];
            [encoder setBuffer:in offset:0 atIndex:1];
            [encoder setBuffer:[name isEqual:@"pictures"] ? handles : constants offset:0 atIndex:2];
            for (id<MTLTexture> texture in textures) {
                [encoder useResource:texture usage:MTLResourceUsageRead];
            }
            [encoder dispatchThreads:MTLSizeMake(kThreads, 1, 1) threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
        }
        [encoder endEncoding];
        [commands commit];
        [commands waitUntilCompleted];
        good &= commands.error == nil;
        for (uint32_t i = 0; i < kThreads; i++) {
            good &= ((uint32_t *)out.contents)[i] == (from[i] < kThere ? from[i] * 1000 + 5 + there[i / 32] : 7);
        }
        say(good, [NSString stringWithFormat:@"%@ read only by the threads that are there%@", name, commands.error != nil ? [@": " stringByAppendingString:commands.error.localizedDescription] : @""]);
    }
}

/// What a SIMD group takes from one of its threads, in threadgroups where one of the GPU's threads does the work of threads of several SIMD groups: each group has its own
static void taken(id<MTLDevice> device)
{
    NSString *source = @"#include <metal_stdlib>\nusing namespace metal;\n"
                        "[[max_total_threads_per_threadgroup(1024)]] kernel void taken(device uint4 *out [[buffer(0)]], const device uint *in [[buffer(1)]], constant uint &one [[buffer(2)]],\n"
                        "    uint i [[thread_position_in_grid]], uint lane [[thread_index_in_simdgroup]])\n"
                        "{ const uint x = simd_broadcast(in[i], 0), y = simd_shuffle(in[i], ushort(one)); uint z = 0; if (simd_broadcast(in[i], 21) & 1) z = simd_sum(in[i]);\n"
                        "  out[i] = uint4(x, y, z, simd_shuffle(in[i], ushort(31 - lane))); }\n";
    NSError *error = nil;
    id<MTLLibrary> library = [device newLibraryWithSource:source options:nil error:&error];
    id<MTLFunction> function = [library newFunctionWithName:@"taken"];
    id<MTLComputePipelineState> state = function != nil ? [device newComputePipelineStateWithFunction:function error:&error] : nil;
    enum { kThreads = 2048 };
    id<MTLBuffer> in = [device newBufferWithLength:kThreads * 4 options:0];
    uint32_t *from = in.contents;
    for (uint32_t i = 0; i < kThreads; i++) {
        from[i] = (i * 2654435761u) >> 7;
    }
    for (NSUInteger size = 256; size <= 1024 && state != nil; size += 256) {
        id<MTLBuffer> out = [device newBufferWithLength:kThreads * 16 options:0];
        id<MTLCommandBuffer> commands = [[device newCommandQueue] commandBuffer];
        id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
        const uint32_t one = 17;
        [encoder setComputePipelineState:state];
        [encoder setBuffer:out offset:0 atIndex:0];
        [encoder setBuffer:in offset:0 atIndex:1];
        [encoder setBytes:&one length:4 atIndex:2];
        [encoder dispatchThreadgroups:MTLSizeMake(kThreads / size, 1, 1) threadsPerThreadgroup:MTLSizeMake(size, 1, 1)];
        [encoder endEncoding];
        [commands commit];
        [commands waitUntilCompleted];
        BOOL good = commands.error == nil && state.threadExecutionWidth == 32;
        for (uint32_t i = 0; i < kThreads / size * size; i++) {
            const uint32_t group = i & ~31u, *got = (const uint32_t *)out.contents + 4 * i;
            uint32_t sum = 0;
            for (uint32_t k = 0; k < 32; k++) {
                sum += from[group + k];
            }
            good &= got[0] == from[group] && got[1] == from[group + one] && got[2] == ((from[group + 21] & 1) != 0 ? sum : 0) && got[3] == from[group + 31 - (i & 31)];
        }
        say(good, [NSString stringWithFormat:@"taken from one thread of each SIMD group, threadgroups of %lu%@", (unsigned long)size,
                   commands.error != nil ? [@": " stringByAppendingString:commands.error.localizedDescription] : @""]);
    }
    if (state == nil) {
        say(NO, @"no kernel to take with");
    }
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        id<MTLDevice> device = pretendDevice();
        NSString *only = argc > 2 ? @(argv[2]) : @"";
        const struct { NSString *name; void (^run)(void); } parts[] = {
            {@"copies", ^{ copies(device, @(argv[1])); }}, {@"statistics", ^{ statistics(device); }}, {@"products", ^{ products(device); }}, {@"attention", ^{ attention(device); }}, {@"guarded", ^{ guarded(device); }}, {@"taken", ^{ taken(device); }}};
        for (int i = 0; i < 6; i++) {
            if (only.length == 0 || [only isEqual:parts[i].name]) {
                parts[i].run();
            }
        }
        printf("folds: %d failed\n", gFailed);
        return gFailed != 0;
    }
}
