// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  same.m
//
//  For tools/same.sh, which says what has to come out.
//  same names <file.bc>...                  each one's name by BroadcomV3D71Same.h, whether it was read (1) or taken by its bytes (0), how long the slowest of three took in ms, and the file
//  same turned <how many> <seed> <file.bc> <to>  so many times a bit, or two, of the module turned, or its end cut off, or a word put in: it must not crash. Those whose name stays go into the folder <to>
//  same settings <to> <metallib> <number>   the functions of tools/same.metal with that number for their setting, as this Mac's Metal makes them; nothing runs on a GPU
//  same programs <plug-in bundle> <metallib> <number>  a pipeline and a kernel of them on a V3D that is not there, with the folder of kept programs that V3DCACHE names
//
#import "BroadcomV3D71Interface.h"
#import "BroadcomV3D71Same.h"
#import <Metal/Metal.h>

@interface NSObject (WhatMetalCalls)
- (id)initWithInfo:(const struct BroadcomV3D71Info *)info;
- (void)_setAcceleratorService:(id)service;
- (void)initLimits;
- (void)initFeatureQueries;
- (void)initWorkarounds;
- (NSData *)bitcodeData;
@end

static NSString *nameOf(NSData *bytes, bool *read)
{
    uint8_t is[kBroadcomV3D71SameBytes];
    *read = BroadcomV3D71Same(bytes.bytes, bytes.length, is);
    NSMutableString *name = [NSMutableString string];
    for (size_t i = 0; i < sizeof(is); i++) {
        [name appendFormat:@"%02x", is[i]];
    }
    return name;
}

static int names(int count, char **files)
{
    for (int i = 0; i < count; i++) {
        NSData *bytes = [NSData dataWithContentsOfFile:@(files[i])];
        bool read = false;
        double slowest = 0;
        NSString *name = nil;
        for (int k = 0; k < 3; k++) {
            const uint64_t began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID);
            name = nameOf(bytes, &read);
            slowest = MAX(slowest, (clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6);
        }
        printf("%s %d %.3f %s\n", name.UTF8String, read, slowest, files[i]);
    }
    return 0;
}

static uint64_t chance;
static uint64_t next(uint64_t below)
{
    chance ^= chance << 13;
    chance ^= chance >> 7;
    chance ^= chance << 17;
    return chance % below;
}

static int turned(long count, uint64_t seed, const char *file, NSString *to)
{
    NSData *bytes = [NSData dataWithContentsOfFile:@(file)];
    bool read = false;
    NSString *const was = nameOf(bytes, &read);
    chance = 88172645463325252ull ^ (seed + 1) * 0x9e3779b97f4a7c15ull;
    long stay = 0, byBytes = 0;
    for (long i = 0; i < count; i++) {
        @autoreleasepool {
            // in memory of its own length: whoever reads behind it is noticed (-fsanitize=address)
            NSMutableData *other = [NSMutableData dataWithData:bytes];
            uint8_t *b = other.mutableBytes;
            const uint64_t way = next(16);
            if (way == 0) {
                other.length = next(bytes.length);
            } else if (way == 1) {
                memcpy(b + 4 * next(bytes.length / 4), (uint32_t[1]){next(2) != 0 ? UINT32_MAX : (uint32_t)next(1ull << 32)}, 4);
            } else {
                for (uint64_t k = way == 2 ? 2 : 1; k != 0; k--) {
                    const uint64_t bit = next(8 * bytes.length);
                    b[bit / 8] ^= (uint8_t)(1u << bit % 8);
                }
            }
            if ([other isEqual:bytes]) {
                continue;
            }
            bool one = false;
            const BOOL same = [nameOf(other, &one) isEqual:was];
            byBytes += !one;
            stay += same;
            if (same) {
                [other writeToFile:[to stringByAppendingFormat:@"/%s-%llu-%ld.bc", strrchr(file, '/') + 1, seed, i] atomically:NO];
            }
        }
    }
    printf("%ld changed, %ld taken by their bytes, %ld with the same name\n", count, byBytes, stay);
    return !read;
}

static id<MTLFunction> with(id<MTLLibrary> library, NSString *name, uint32_t setting)
{
    MTLFunctionConstantValues *values = [MTLFunctionConstantValues new];
    [values setConstantValue:&setting type:MTLDataTypeUInt atIndex:3];
    NSError *error = nil;
    id<MTLFunction> function = [library newFunctionWithName:name constantValues:values error:&error];
    if (function == nil) {
        printf("same: FAILED: no %s: %s\n", name.UTF8String, error.localizedDescription.UTF8String ?: "");
        exit(1);
    }
    return function;
}

static int settings(NSString *to, const char *metallib, uint32_t setting)
{
    id<MTLLibrary> library = [MTLCreateSystemDefaultDevice() newLibraryWithURL:[NSURL fileURLWithPath:@(metallib)] error:nil];
    for (NSString *name in @[@"same_kernel", @"same_set"]) {
        if (![[(id)with(library, name, setting) bitcodeData] writeToFile:[to stringByAppendingFormat:@"/%@.bc", name] atomically:NO]) {
            printf("same: FAILED: no bitcode of %s\n", name.UTF8String);
            return 1;
        }
    }
    return 0;
}

static int programs(const char *bundle, const char *metallib, uint32_t setting)
{
    setenv("V3DPRETEND", "1", 1);
    if (![[NSBundle bundleWithPath:@(bundle)] load]) {
        printf("same: FAILED: no plug-in\n");
        return 1;
    }
    const struct BroadcomV3D71Info info = {.interfaceVersion = kBroadcomV3D71InterfaceVersion, .patch = 10, .cores = 1, .slices = 4, .qpus = 16,
                                           .virtualAddressBits = 36, .physicalAddressBits = 36, .vertexBytes = 65536};
    id<MTLDevice> device = [[NSClassFromString(@"BroadcomV3D71Device") alloc] initWithInfo:&info];
    [(id)device _setAcceleratorService:nil];
    [(id)device initLimits];
    [(id)device initFeatureQueries];
    [(id)device initWorkarounds];
    id<MTLLibrary> library = [device newLibraryWithURL:[NSURL fileURLWithPath:@(metallib)] error:nil];
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [library newFunctionWithName:@"same_vertex"];
    d.fragmentFunction = with(library, @"same_set", setting);
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    NSError *error = nil;
    id<MTLRenderPipelineState> pipeline = [device newRenderPipelineStateWithDescriptor:d error:&error];
    id<MTLComputePipelineState> kernel = pipeline != nil ? [device newComputePipelineStateWithFunction:with(library, @"same_kernel", setting) error:&error] : nil;
    if (kernel == nil) {
        printf("same: FAILED: no pipeline: %s\n", error.localizedDescription.UTF8String ?: "");
        return 1;
    }
    id<MTLCommandBuffer> commands = [[device newCommandQueue] commandBuffer]; // never committed
    id<MTLComputeCommandEncoder> dispatches = [commands computeCommandEncoder];
    [dispatches setComputePipelineState:kernel];
    for (NSUInteger i = 0; i < 3; i++) {
        [dispatches setBuffer:[device newBufferWithLength:4096 options:MTLResourceStorageModeShared] offset:0 atIndex:i];
    }
    [dispatches dispatchThreadgroups:MTLSizeMake(4, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
    [dispatches endEncoding];
    printf("both are there\n");
    return 0;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        const char *what = argc > 2 ? argv[1] : "";
        if (strcmp(what, "names") == 0) {
            return names(argc - 2, argv + 2);
        }
        if (strcmp(what, "turned") == 0 && argc == 6) {
            return turned(atol(argv[2]), strtoull(argv[3], NULL, 0), argv[4], @(argv[5]));
        }
        if (strcmp(what, "settings") == 0 && argc == 5) {
            return settings(@(argv[2]), argv[3], (uint32_t)atoi(argv[4]));
        }
        if (strcmp(what, "programs") == 0 && argc == 5) {
            return programs(argv[2], argv[3], (uint32_t)atoi(argv[4]));
        }
        fprintf(stderr, "same names | turned | settings | programs: see tools/same.sh\n");
        return 2;
    }
}
