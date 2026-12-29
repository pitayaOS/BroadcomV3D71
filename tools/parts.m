// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// parts.m: dispatches that are more than one job of the GPU's (nextPart() of BroadcomV3D71Compute.m), each thread asked where it is.
//   build/parts --system <folder>          the numbers of this Mac's GPU, into <folder>/reference
//   build/parts <plug-in's bundle> <folder> the jobs, into <folder>/<shape>: tools/parts.sh runs and compares them
#import <Metal/Metal.h>
#include "BroadcomV3D71Interface.h"

@interface NSObject (BroadcomV3D71Device)
- (instancetype)initWithInfo:(const struct BroadcomV3D71Info *)info;
- (void)_setAcceleratorService:(id)service;
- (void)initLimits;
- (void)initFeatureQueries;
- (void)initWorkarounds;
- (void)dispatchThreadsWithIndirectBuffer:(id<MTLBuffer>)buffer indirectBufferOffset:(NSUInteger)offset;
@end

static NSString *const kSource = @"#include <metal_stdlib>\nusing namespace metal;\n"
    "struct Sizes { uint3 groups, each; };\n"
    "static uint mixed(uint h, uint3 v) { return ((h * 31 + v.x) * 31 + v.y) * 31 + v.z; }\n"
    // a thread adds what it was told: twice would be another number, and so would be never
    "kernel void told(device atomic_uint *out [[buffer(0)]], constant uint &width [[buffer(1)]], constant uint &height [[buffer(2)]],\n"
    "    uint3 at [[thread_position_in_grid]], uint3 group [[threadgroup_position_in_grid]], uint3 in [[thread_position_in_threadgroup]],\n"
    "    uint3 groups [[threadgroups_per_grid]], uint3 all [[threads_per_grid]], uint3 each [[threads_per_threadgroup]], uint index [[thread_index_in_threadgroup]]) {\n"
    "    uint h = mixed(mixed(mixed(mixed(mixed(1, at), group), in), groups), each) * 31 + index;\n"
    "    atomic_fetch_add_explicit(&out[(at.z * height + at.y) * width + at.x], h | 1, memory_order_relaxed); }\n"
    // and with what a threadgroup shares
    "kernel void shared(device atomic_uint *out [[buffer(0)]], constant uint &width [[buffer(1)]], constant uint &height [[buffer(2)]],\n"
    "    threadgroup uint *own [[threadgroup(0)]], uint3 at [[thread_position_in_grid]], uint3 group [[threadgroup_position_in_grid]],\n"
    "    uint index [[thread_index_in_threadgroup]]) {\n"
    "    own[index] = mixed(7, at); threadgroup_barrier(mem_flags::mem_threadgroup);\n"
    "    atomic_fetch_add_explicit(&out[(at.z * height + at.y) * width + at.x], mixed(own[index ^ 1], group) | 1, memory_order_relaxed); }\n"
    // and with numbers of its own, 10 bytes after the last thread's: every second of them lies between words, as SceneKit has its sparse morph targets
    "struct Packed { float3 a [[attribute(0)]]; float3 b [[attribute(1)]]; };\n"
    "kernel void packed(Packed p [[stage_in]], device atomic_uint *out [[buffer(0)]], uint3 at [[thread_position_in_grid]]) {\n"
    "    atomic_fetch_add_explicit(&out[at.x], mixed(mixed(3, as_type<uint3>(p.a)), uint3(int3(round(p.b * 511)) + 512)) | 1, memory_order_relaxed); }\n"
    // and buffers that the driver's program has not set, reached up to 9 MiB from their start: zeros to read, and what is written goes nowhere
    "kernel void unset(device atomic_uint *out [[buffer(0)]], constant uint *a [[buffer(1)]], device const packed_uint3 *b [[buffer(2)]], device uchar *c [[buffer(3)]],\n"
    "    device atomic_uint *d [[buffer(4)]], constant uint &one [[buffer(5)]], uint3 at [[thread_position_in_grid]]) {\n"
    "    uint far = at.x * 7919; c[far * 4 + 1] = uchar(at.x | 1); atomic_store_explicit(&d[far], at.x | 1, memory_order_relaxed);\n"
    "    uint h = mixed(mixed(5, uint3(a[far], a[at.x], one)), uint3(b[far / 3]) + at);\n"
    "    atomic_fetch_add_explicit(&out[at.x], h | 1, memory_order_relaxed); }\n"
    // The same where the function has only an address: one of two buffers by a branch, of which one is not set. `set` is full of numbers
    "kernel void unsetways(device atomic_uint *out [[buffer(0)]], device const uint *no [[buffer(1)]], device uint *none [[buffer(2)]], device const uint *set [[buffer(6)]],\n"
    "    constant uint3 *vectors [[buffer(3)]], constant uint3 *more [[buffer(7)]], uint3 at [[thread_position_in_grid]]) {\n"
    "    uint far = 20000 + at.x * 719 % 40000; device const uint *p = no; if (at.x % 3 == 1) { p = set + 5; far = far / 2 * 2; }\n"
    "    uint h = mixed(5, uint3(p[far], p[far + 1], p[at.x])); constant uint3 *v = more; if ((set[at.x] & 1) != 0) v = vectors;\n"
    "    atomic_fetch_add_explicit(&out[at.x], mixed(h, v[far / 4]) | 1, memory_order_relaxed); }\n"
    // by a loop that goes from the one to the other and on, and back, two at a time
    "kernel void unsetloop(device atomic_uint *out [[buffer(0)]], device const uint *no [[buffer(1)]], device const uint *none [[buffer(2)]], device const uint *set [[buffer(6)]],\n"
    "    uint3 at [[thread_position_in_grid]]) {\n"
    "    uint h = 5; device const uint *p = no, *q = set;\n"
    "    for (uint i = 0; i < 6 + at.x % 5; i++) { h = h * 31 + p[117000 + at.x]; if (((at.x >> i) & 1) != 0) { device const uint *r = p; p = q; q = r; } else p += 900 + i;\n"
    "        if (i == 3 && at.x % 7 == 0) p = none; }\n"
    "    atomic_fetch_add_explicit(&out[at.x], h | 1, memory_order_relaxed); }\n"
    // by a list of three pointers
    "kernel void unsetlist(device atomic_uint *out [[buffer(0)]], constant uchar *no [[buffer(1)]], constant uchar *none [[buffer(2)]], constant uchar *set [[buffer(6)]],\n"
    "    uint3 at [[thread_position_in_grid]]) {\n"
    "    constant uchar *which[3] = {no, set, none}; constant uchar *p = which[at.x % 3];\n"
    "    atomic_fetch_add_explicit(&out[at.x], mixed(5, uint3(p[570000 + at.x * 7], p[at.x], *(constant uint *)(p + 780000 + at.x * 4))) | 1, memory_order_relaxed); }\n"
    // and what is written: numbers of all sizes, and with what an atomic one gives back
    "kernel void unsetwritten(device atomic_uint *out [[buffer(0)]], device uchar *no [[buffer(1)]], device atomic_uint *none [[buffer(2)]], device uchar *set [[buffer(6)]],\n"
    "    uint3 at [[thread_position_in_grid]]) {\n"
    "    device uchar *p = at.x % 2 == 0 ? no : set; p[590000 + at.x * 5] = uchar(at.x); *(device float3 *)(p + 700000 + at.x * 16) = float3(at);\n"
    "    device atomic_uint *a = at.x % 3 != 0 ? none : (device atomic_uint *)set; uint was = atomic_fetch_add_explicit(a + 100000 + at.x, at.x + 1, memory_order_relaxed), two = 0;\n"
    "    atomic_compare_exchange_weak_explicit(a + 101000 + at.x, &two, at.x, memory_order_relaxed, memory_order_relaxed);\n"
    "    atomic_fetch_add_explicit(&out[at.x], mixed(mixed(5, uint3(was, two, at.x % 3 == 0)), uint3(set[590000 + at.x * 5], set[700000 + at.x * 16 + 3], 1)) | 1, memory_order_relaxed); }\n";

static const struct Shape {
    const char *name, *function;
    unsigned groups[3], each[3]; // one after the other, as MTLDispatchThreadsIndirectArguments has them; `threads`: the grid's threads in place of its threadgroups. Both `threads` and `indirect`: `each` is in the buffer too
    bool threads, indirect;
    unsigned part;               // V3DPART, 0: as programs get it
} kShapes[] = {
    {"long", "told", {70000, 1, 1}, {1, 1, 1}, false, false, 0},
    {"high", "told", {2, 66000, 1}, {1, 1, 1}, false, false, 0},
    {"deep", "told", {1, 2, 131071}, {1, 1, 1}, false, false, 0},
    {"told", "told", {70000, 1, 1}, {2, 1, 1}, false, true, 0},
    {"rows", "told", {7, 5, 3}, {4, 4, 2}, false, false, 600},
    {"pieces", "told", {7, 5, 3}, {4, 4, 2}, false, false, 100},
    {"layers", "told", {7, 5, 9}, {4, 4, 2}, false, false, 2400},
    {"cut", "told", {100, 9, 5}, {8, 4, 2}, true, false, 300},
    {"asked", "told", {100, 9, 5}, {8, 4, 2}, true, true, 300},
    {"even", "shared", {72, 20, 2}, {8, 4, 1}, true, true, 200},
    {"share", "shared", {9, 5, 2}, {8, 4, 1}, false, false, 200},
    {"one", "shared", {9, 5, 2}, {8, 4, 1}, false, true, 1},
    {"packed", "packed", {300, 1, 1}, {8, 1, 1}, true, false, 100},
    {"unset", "unset", {300, 1, 1}, {8, 1, 1}, true, false, 100},
    {"unsetways", "unsetways", {300, 1, 1}, {8, 1, 1}, true, false, 100},
    {"unsetloop", "unsetloop", {300, 1, 1}, {8, 1, 1}, true, false, 100},
    {"unsetlist", "unsetlist", {300, 1, 1}, {8, 1, 1}, true, false, 100},
    {"unsetwritten", "unsetwritten", {300, 1, 1}, {8, 1, 1}, true, false, 100},
};

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc != 3) {
            fprintf(stderr, "parts --system|<bundle> <folder>\n");
            return 2;
        }
        const bool system = strcmp(argv[1], "--system") == 0;
        // the plug-in reads its settings once: a process for each shape
        const char *only = getenv("SHAPE");
        id<MTLDevice> device = nil;
        if (system) {
            device = MTLCreateSystemDefaultDevice();
        } else {
            NSError *error = nil;
            Class class = [[NSBundle bundleWithPath:@(argv[1])] loadAndReturnError:&error] ? NSClassFromString(@"BroadcomV3D71Device") : Nil;
            const uint32_t patch = getenv("V3DPATCH") != NULL ? (uint32_t)atoi(getenv("V3DPATCH")) : 7;
            const struct BroadcomV3D71Info info = {.interfaceVersion = kBroadcomV3D71InterfaceVersion, .patch = patch, .cores = 1, .slices = 4, .qpus = 16,
                                                   .virtualAddressBits = 36, .physicalAddressBits = 36, .vertexBytes = 65536};
            device = class != Nil ? [[class alloc] initWithInfo:&info] : nil;
            [(id)device _setAcceleratorService:nil];
            [(id)device initLimits];
            [(id)device initFeatureQueries];
            [(id)device initWorkarounds];
        }
        if (device == nil) {
            printf("parts: FAILED: no device\n");
            return 1;
        }
        int failed = 0;
        for (size_t k = 0; k < sizeof(kShapes) / sizeof(kShapes[0]); k++) {
            const struct Shape *const s = &kShapes[k];
            if (only != NULL && strcmp(only, s->name) != 0) {
                continue;
            }
            printf("shape %s %u\n", s->name, s->part);
            NSError *error = nil;
            id<MTLLibrary> library = [device newLibraryWithSource:kSource options:nil error:&error];
            MTLComputePipelineDescriptor *p = [MTLComputePipelineDescriptor new];
            p.computeFunction = [library newFunctionWithName:@(s->function)];
            const bool packed = strcmp(s->function, "packed") == 0;
            if (packed) {
                p.stageInputDescriptor = [MTLStageInputOutputDescriptor stageInputOutputDescriptor];
                p.stageInputDescriptor.attributes[0].format = MTLAttributeFormatHalf3;
                p.stageInputDescriptor.attributes[1].format = MTLAttributeFormatInt1010102Normalized;
                p.stageInputDescriptor.attributes[0].bufferIndex = p.stageInputDescriptor.attributes[1].bufferIndex = 3;
                p.stageInputDescriptor.attributes[1].offset = 6;
                p.stageInputDescriptor.layouts[3].stride = 10;
                p.stageInputDescriptor.layouts[3].stepFunction = MTLStepFunctionThreadPositionInGridX;
            }
            id<MTLComputePipelineState> kernel = [device newComputePipelineStateWithDescriptor:p options:MTLPipelineOptionNone reflection:NULL error:&error];
            const unsigned w = s->groups[0] * (s->threads ? 1 : s->each[0]), h = s->groups[1] * (s->threads ? 1 : s->each[1]),
                           d = s->groups[2] * (s->threads ? 1 : s->each[2]);
            id<MTLBuffer> out = [device newBufferWithLength:(NSUInteger)w * h * d * 4 options:MTLResourceStorageModeShared];
            id<MTLBuffer> counts = [device newBufferWithBytes:s->groups length:24 options:MTLResourceStorageModeShared];
            id<MTLCommandBuffer> commands = [[device newCommandQueue] commandBuffer];
            id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
            if (kernel == nil || encoder == nil) {
                printf("parts: %s: FAILED: %s\n", s->name, error.localizedDescription.UTF8String);
                failed++;
                continue;
            }
            [encoder setComputePipelineState:kernel];
            [encoder setBuffer:out offset:0 atIndex:0];
            const bool unset = strncmp(s->function, "unset", 5) == 0;
            if (!unset) {
                [encoder setBytes:&w length:4 atIndex:1];
                [encoder setBytes:&h length:4 atIndex:2];
            }
            for (NSUInteger i = 1; i < 6 && system && unset; i++) { // this Mac's GPU gets what the driver has to do without
                [encoder setBuffer:[device newBufferWithLength:16 << 20 options:MTLResourceStorageModeShared] offset:0 atIndex:i];
            }
            if (unset) { // the one buffer that both have
                id<MTLBuffer> set = [device newBufferWithLength:1 << 20 options:MTLResourceStorageModeShared];
                uint32_t *words = set.contents;
                for (uint32_t i = 0; i < 1 << 18; i++) {
                    words[i] = i * 2654435761u ^ i >> 3;
                }
                if (strcmp(s->function, "unsetwritten") == 0) {
                    memset(words, 0, 1 << 20);
                }
                [encoder setBuffer:set offset:0 atIndex:6];
                [encoder setBuffer:set offset:0 atIndex:7];
            }
            if (packed) {
                id<MTLBuffer> numbers = [device newBufferWithLength:(NSUInteger)w * 10 options:MTLResourceStorageModeShared];
                uint8_t *bytes = numbers.contents;
                for (unsigned i = 0; i < w * 10; i++) {
                    bytes[i] = i % 10 < 6 && i % 2 == 1 ? 0x30 + i % 11 : (uint8_t)(i * 37 + i / 7); // (halves of ordinary sizes)
                }
                [encoder setBuffer:numbers offset:0 atIndex:3];
            }
            const MTLSize each = MTLSizeMake(s->each[0], s->each[1], s->each[2]), groups = MTLSizeMake(s->groups[0], s->groups[1], s->groups[2]);
            if (strcmp(s->function, "shared") == 0) {
                [encoder setThreadgroupMemoryLength:MAX(each.width * each.height * each.depth * 4, 16) atIndex:0];
            }
            if (s->indirect && s->threads) {
                [(id)encoder dispatchThreadsWithIndirectBuffer:counts indirectBufferOffset:0];
            } else if (s->indirect) {
                [encoder dispatchThreadgroupsWithIndirectBuffer:counts indirectBufferOffset:0 threadsPerThreadgroup:each];
            } else if (s->threads) {
                [encoder dispatchThreads:groups threadsPerThreadgroup:each];
            } else {
                [encoder dispatchThreadgroups:groups threadsPerThreadgroup:each];
            }
            [encoder endEncoding];
            [commands commit];
            [commands waitUntilCompleted];
            if (system) {
                failed += commands.error != nil;
                [[NSData dataWithBytes:out.contents length:out.length] writeToFile:[NSString stringWithFormat:@"%s/reference/%s.raw", argv[2], s->name] atomically:YES];
            }
        }
        return failed;
    }
}
