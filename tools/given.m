// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  given.m
//
//  given <plug-in bundle> make <patch> <file.v3dca>...: the programs that files of V3DASKED or v3dasked=1 ask for, for a V3D 7.1.<patch>, into the folder that
//  V3DCACHE names. A line for each: who asked and for what, and whether it was made. Exit 1: a file is not of this version of the compiler.
//  given <plug-in bundle> ask <scenes.metallib>: a program that asks for some pipelines and kernels of ours, for tools/given.sh test. It says whether the
//  compiler was loaded for them, and what all of it took. Without a kext (V3DPRETEND), and nothing is drawn.
//
#import <Metal/Metal.h>
#import <dlfcn.h>
#import <libproc.h>
#import <mach-o/dyld.h>
#import "BroadcomV3D71Interface.h"

@interface NSObject (WhatMetalCalls)
- (id)initWithInfo:(const struct BroadcomV3D71Info *)info;
- (void)_setAcceleratorService:(id)service;
- (void)initLimits;
- (void)initFeatureQueries;
- (void)initWorkarounds;
@end

static id<MTLDevice> deviceOf(const char *bundle, unsigned patch)
{
    if (![[NSBundle bundleWithPath:@(bundle)] load]) {
        return nil;
    }
    const struct BroadcomV3D71Info info = {.interfaceVersion = kBroadcomV3D71InterfaceVersion, .patch = patch, .cores = 1, .slices = 4, .qpus = 16,
                                           .virtualAddressBits = 36, .physicalAddressBits = 36, .vertexBytes = 65536};
    id<MTLDevice> device = [[NSClassFromString(@"BroadcomV3D71Device") alloc] initWithInfo:&info];
    [(id)device _setAcceleratorService:nil];
    [(id)device initLimits];
    [(id)device initFeatureQueries];
    [(id)device initWorkarounds];
    return device;
}

/// What this process has run so far: instructions, and cycles
static struct rusage_info_v4 work(void)
{
    struct rusage_info_v4 r = {0};
    proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&r);
    return r;
}

static BOOL compilerLoaded(void)
{
    BOOL loaded = NO;
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        loaded |= strstr(_dyld_get_image_name(i) ?: "", "libBroadcomV3D71Compiler") != NULL;
    }
    return loaded;
}

static int make(id<MTLDevice> device, int count, char **files)
{
    NSString *(*makeAsked)(id, NSString *, BOOL *) = dlsym(RTLD_DEFAULT, "BroadcomV3D71MakeAsked");
    if (makeAsked == NULL) { // (a bundle's functions are not among those that everybody finds)
        Dl_info where;
        void *plugin = dladdr((__bridge const void *)[device class], &where) != 0 ? dlopen(where.dli_fname, RTLD_NOW | RTLD_NOLOAD) : NULL;
        makeAsked = plugin != NULL ? dlsym(plugin, "BroadcomV3D71MakeAsked") : NULL;
    }
    if (makeAsked == NULL) {
        printf("given: FAILED: this plug-in does not make what is asked for\n");
        return 1;
    }
    unsigned made = 0, not = 0, others = 0;
    const struct rusage_info_v4 before = work();
    for (int i = 0; i < count; i++) {
        @autoreleasepool {
            BOOL is = NO;
            NSString *what = makeAsked(device, @(files[i]), &is);
            if (what == nil) {
                printf("given: FAILED: %s is damaged, or of another version of the compiler\n", files[i]);
                others++;
            } else {
                printf("%s %s\n", is ? "made" : "does not compile", what.UTF8String);
                *(is ? &made : &not) += 1;
            }
        }
    }
    if (!compilerLoaded()) { // (nothing compiled then, whatever was asked for; what was kept already needs none)
        printf("given: %sthe compiler was not loaded\n", made == 0 ? "FAILED: " : "");
        others += made == 0;
    }
    const struct rusage_info_v4 after = work();
    printf("given: %u made, %u that do not compile, %u not read, %.1f million instructions, %.1f million cycles\n", made, not, others,
           (after.ri_instructions - before.ri_instructions) / 1e6, (after.ri_cycles - before.ri_cycles) / 1e6);
    return others != 0;
}

static int ask(id<MTLDevice> device, const char *metallib)
{
    id<MTLLibrary> library = [device newLibraryWithURL:[NSURL fileURLWithPath:@(metallib)] error:nil];
    const uint64_t began = work().ri_instructions, at = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:64 height:64 mipmapped:NO];
    t.usage = MTLTextureUsageRenderTarget;
    t.storageMode = MTLStorageModeShared;
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = [device newTextureWithDescriptor:t];
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> commands = [[device newCommandQueue] commandBuffer]; // never committed: what a draw compiles is compiled as it is written
    id<MTLRenderCommandEncoder> draws = [commands renderCommandEncoderWithDescriptor:pass];
    unsigned pipelines = 0, kernels = 0, wanted = 0;
    NSUInteger width = 0;
    for (NSString *name in @[@"scene_colour", @"scene_facing", @"scene_sample", @"scene_sample_all", @"scene_array", @"scene_cube", @"scene_fields", @"mixed_level",
                             @"scene_linked", @"scene_keyed"]) {
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        const BOOL keyed = [name isEqualToString:@"scene_keyed"];
        d.vertexFunction = [library newFunctionWithName:keyed ? @"scene_vertex_keyed" : @"scene_vertex"];
        d.fragmentFunction = [library newFunctionWithName:name];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        for (int i = 0; i < 2 && !keyed; i++) {
            d.vertexDescriptor.attributes[i].format = i == 0 ? MTLVertexFormatFloat3 : MTLVertexFormatFloat4;
            d.vertexDescriptor.attributes[i].offset = 12u * (unsigned)i;
        }
        d.vertexDescriptor.layouts[0].stride = 28;
        if ([name isEqualToString:@"scene_linked"]) {
            MTLLinkedFunctions *linked = [MTLLinkedFunctions linkedFunctions];
            linked.functions = @[[library newFunctionWithName:@"scene_tint"]];
            d.fragmentLinkedFunctions = linked;
        }
        id<MTLRenderPipelineState> pipeline = [device newRenderPipelineStateWithDescriptor:d error:nil];
        wanted++;
        pipelines += pipeline != nil;
        for (uint32_t kind = 0; keyed && pipeline != nil && kind < 3; kind++) { // compiled for what its buffers hold (V3DKEYED): three contents
            const uint32_t k[8] = {kind, kind + 1};
            [draws setRenderPipelineState:pipeline];
            [draws setVertexBytes:k length:sizeof(k) atIndex:1];
            [draws setFragmentBytes:k length:sizeof(k) atIndex:1];
            [draws drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
        }
    }
    [draws endEncoding];
    if (getenv("GIVENSWAP") != NULL) { // a file and the compiler's, in two lines: another build is put into the bundle while this process runs
        NSArray<NSString *> *files = [@(getenv("GIVENSWAP")) componentsSeparatedByString:@"\n"];
        rename([files[0] fileSystemRepresentation], [files[1] fileSystemRepresentation]);
    }
    id<MTLBuffer> buffer = [device newBufferWithLength:65536 options:MTLResourceStorageModeShared];
    id<MTLComputeCommandEncoder> dispatches = [commands computeCommandEncoder];
    for (NSString *name in @[@"scene_add", @"scene_grid", @"scene_edges_copies", @"scene_lanes"]) {
        id<MTLComputePipelineState> kernel = [device newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:nil];
        wanted++;
        kernels += kernel != nil;
        if (kernel != nil) {
            width = kernel.threadExecutionWidth; // (the last one has SIMD groups)
            [dispatches setComputePipelineState:kernel];
            for (NSUInteger i = 0; i < 3; i++) {
                [dispatches setBuffer:buffer offset:0 atIndex:i];
            }
            [dispatches dispatchThreadgroups:MTLSizeMake(4, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
        }
    }
    [dispatches endEncoding];
    Dl_info where; // (what was compiled is written by another thread, for which a process that ends does not wait)
    void *plugin = dladdr((__bridge const void *)[device class], &where) != 0 ? dlopen(where.dli_fname, RTLD_NOW | RTLD_NOLOAD) : NULL;
    void (*allIsWritten)(void) = plugin != NULL ? dlsym(plugin, "BroadcomV3D71AllIsWritten") : NULL;
    const double millions = (work().ri_instructions - began) / 1e6, ms = (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - at) / 1e6;
    const BOOL loaded = compilerLoaded();
    printf("asked: %u pipelines and %u kernels of %u, the compiler was %s, SIMD groups of %lu, %.1f million instructions, %.1f ms\n", pipelines, kernels, wanted,
           loaded ? "loaded" : "not loaded", (unsigned long)width, millions, ms);
    if (allIsWritten != NULL) {
        allIsWritten();
    }
    return pipelines + kernels != wanted;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        const BOOL makes = argc > 4 && strcmp(argv[2], "make") == 0, asks = argc == 4 && strcmp(argv[2], "ask") == 0;
        if (!makes && !asks) {
            fprintf(stderr, "given <plug-in bundle> make <patch> <file.v3dca>...\ngiven <plug-in bundle> ask <scenes.metallib>\n");
            return 2;
        }
        setenv("V3DPRETEND", "1", 1);
        id<MTLDevice> device = deviceOf(argv[1], makes ? (unsigned)atoi(argv[3]) : 10);
        if (device == nil) {
            printf("given: FAILED: no device from %s\n", argv[1]);
            return 1;
        }
        return makes ? make(device, argc - 4, argv + 4) : ask(device, argv[3]);
    }
}
