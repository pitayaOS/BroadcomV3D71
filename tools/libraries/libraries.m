// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// libraries.m: libraries <folder>: functions of dynamic libraries, called by every kind of function (tools/libraries/*.metal). By our plug-in on the V3D in software
// (tools/libraries.sh), or by this Mac's own GPU, which says that the numbers expected here are Metal's.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

enum { kNumbers = 64, kSide = 16 };
static id<MTLDevice> sDevice; static id<MTLLibrary> sMain; static id<MTLCommandQueue> sQueue; static int sWrong, sChecks;
static void check(BOOL right, NSString *what) { sChecks++; if (!right) { sWrong++; printf("WRONG %s\n", what.UTF8String); } }
static NSURL *fileOf(NSString *name) { return [[NSURL fileURLWithPath:NSProcessInfo.processInfo.arguments[0]].URLByDeletingLastPathComponent URLByAppendingPathComponent:name]; }

static id<MTLComputePipelineState> kernel(id<MTLLibrary> of, NSString *name, NSArray *preloaded, NSArray *visible, NSError **error)
{
    MTLComputePipelineDescriptor *d = [MTLComputePipelineDescriptor new]; d.computeFunction = [of newFunctionWithName:name]; d.preloadedLibraries = preloaded;
    if (visible) { d.linkedFunctions = [MTLLinkedFunctions linkedFunctions]; d.linkedFunctions.functions = visible; }
    return [sDevice newComputePipelineStateWithDescriptor:d options:0 reflection:nil error:error];
}
static void numbers(id<MTLLibrary> of, NSString *name, NSArray *preloaded, NSString *what, float (^expected)(uint32_t i, float a))
{
    NSError *error = nil; NSArray *visible = [name isEqual:@"tables"] ? @[[of newFunctionWithName:@"tables_add"], [of newFunctionWithName:@"tables_twice"]] : nil;
    id<MTLComputePipelineState> state = kernel(of, name, preloaded, visible, &error);
    if (state == nil) { check(NO, [NSString stringWithFormat:@"%@, %@: no pipeline: %@", name, what, error.localizedDescription]); return; }
    id<MTLBuffer> a = [sDevice newBufferWithLength:kNumbers * 4 + 64 options:0], n = [sDevice newBufferWithLength:128 options:0]; float *at = a.contents;
    for (uint32_t i = 0; i < kNumbers; i++) at[i] = 0.25f * i + 1;
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:8 height:8 mipmapped:NO];
    id<MTLTexture> t = [sDevice newTextureWithDescriptor:d]; uint8_t pixels[8][8][4];
    for (int y = 0; y < 8; y++) for (int x = 0; x < 8; x++) { pixels[y][x][0] = (uint8_t)(x * 8 + y); pixels[y][x][1] = (uint8_t)(y * 16); pixels[y][x][2] = pixels[y][x][3] = 9; }
    [t replaceRegion:MTLRegionMake2D(0, 0, 8, 8) mipmapLevel:0 withBytes:pixels bytesPerRow:32];
    MTLSamplerDescriptor *s = [MTLSamplerDescriptor new]; s.minFilter = s.magFilter = MTLSamplerMinMagFilterLinear;
    id<MTLCommandBuffer> commands = [sQueue commandBuffer]; id<MTLComputeCommandEncoder> e = [commands computeCommandEncoder];
    [e setComputePipelineState:state]; [e setBuffer:a offset:0 atIndex:0]; [e setBuffer:n offset:0 atIndex:1]; [e setTexture:t atIndex:0];
    [e setSamplerState:[sDevice newSamplerStateWithDescriptor:s] atIndex:0]; [e setThreadgroupMemoryLength:64 atIndex:0];
    if (visible) {
        MTLVisibleFunctionTableDescriptor *f = [MTLVisibleFunctionTableDescriptor visibleFunctionTableDescriptor]; f.functionCount = 2;
        id<MTLVisibleFunctionTable> table = [state newVisibleFunctionTableWithDescriptor:f];
        for (NSUInteger k = 0; k < 2; k++) [table setFunction:[state functionHandleWithFunction:visible[k]] atIndex:k];
        [e setVisibleFunctionTable:table atBufferIndex:1];
    }
    [e dispatchThreadgroups:MTLSizeMake(kNumbers / 16, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)]; [e endEncoding]; [commands commit]; [commands waitUntilCompleted];
    if (commands.error != nil) { check(NO, [NSString stringWithFormat:@"%@, %@: %@", name, what, commands.error.localizedDescription]); return; }
    for (uint32_t i = 0; i < kNumbers; i++) {
        const float right = expected(i, 0.25f * i + 1);
        if (fabsf(at[i] - right) > 1e-4f * fmaxf(1, fabsf(right))) { check(NO, [NSString stringWithFormat:@"%@, %@: number %u is %g and not %g", name, what, i, at[i], right]); return; }
    }
    check(YES, nil);
}
static void picture(NSString *what, id<MTLRenderPipelineState> state, NSError *error, BOOL mesh, BOOL other)
{
    if (state == nil) { check(NO, [NSString stringWithFormat:@"%@: no pipeline: %@", what, error.localizedDescription]); return; }
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:kSide height:kSide mipmapped:NO]; d.usage = MTLTextureUsageRenderTarget;
    id<MTLTexture> t = [sDevice newTextureWithDescriptor:d]; id<MTLBuffer> b = [sDevice newBufferWithLength:kSide * kSide * 16 + 64 options:0];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor new]; pass.colorAttachments[0].texture = t; pass.colorAttachments[0].loadAction = MTLLoadActionClear; pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> commands = [sQueue commandBuffer]; id<MTLRenderCommandEncoder> e = [commands renderCommandEncoderWithDescriptor:pass];
    [e setRenderPipelineState:state];
    if (mesh) [e drawMeshThreadgroups:MTLSizeMake(1, 1, 1) threadsPerObjectThreadgroup:MTLSizeMake(1, 1, 1) threadsPerMeshThreadgroup:MTLSizeMake(1, 1, 1)];
    else [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [e endEncoding]; id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
    [blit copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(kSide, kSide, 1) toBuffer:b destinationOffset:0 destinationBytesPerRow:kSide * 16 destinationBytesPerImage:kSide * kSide * 16];
    [blit endEncoding]; [commands commit]; [commands waitUntilCompleted];
    if (commands.error != nil) { check(NO, [NSString stringWithFormat:@"%@: %@", what, commands.error.localizedDescription]); return; }
    const float *p = b.contents; int bad = 0;
    for (int y = 0; y < kSide; y++) for (int x = 0; x < kSide; x++, p += 4) {
        const float u = (x + 0.5f) / kSide, v = 1 - (y + 0.5f) / kSide, right[4] = {other ? 0.5f : u, other ? u : v, other ? v : 0.25f, 1};
        for (int c = 0; c < 4; c++) bad += fabsf(p[c] - right[c]) > 1e-3f;
    }
    check(bad == 0, [NSString stringWithFormat:@"%@: %d channels differ", what, bad]);
}
static id<MTLRenderPipelineState> drawn(NSString *vertex, NSString *fragment, NSArray *forVertex, NSArray *forFragment, NSError **error)
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new]; d.vertexFunction = [sMain newFunctionWithName:vertex]; d.fragmentFunction = [sMain newFunctionWithName:fragment];
    d.vertexPreloadedLibraries = forVertex; d.fragmentPreloadedLibraries = forFragment; d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA32Float;
    return [sDevice newRenderPipelineStateWithDescriptor:d error:error];
}

int main(void)
{
    @autoreleasepool {
        sDevice = MTLCreateSystemDefaultDevice(); sQueue = [sDevice newCommandQueue]; NSError *error = nil;
        printf("%s: dynamic libraries %d, for drawing %d\n", sDevice.name.UTF8String, sDevice.supportsDynamicLibraries, sDevice.supportsRenderDynamicLibraries);
        sMain = [sDevice newLibraryWithURL:fileOf(@"main.metallib") error:&error];
        id<MTLLibrary> alone = [sDevice newLibraryWithURL:fileOf(@"alone.metallib") error:&error];
        if (sMain == nil || alone == nil) { printf("WRONG no library: %s\n", error.localizedDescription.UTF8String); return 1; }
        id<MTLDynamicLibrary> other = [sDevice newDynamicLibraryWithURL:fileOf(@"other.metallib") error:&error];
        check(other != nil, [NSString stringWithFormat:@"other.metallib: %@", error.localizedDescription]);
        id<MTLDynamicLibrary> outer = [sDevice newDynamicLibraryWithURL:fileOf(@"outer.metallib") error:&error];
        check(outer != nil && [outer.installName isEqual:@"@executable_path/outer.metallib"], [NSString stringWithFormat:@"outer.metallib: %@ %@", outer.installName, error.localizedDescription]);
        static const float table[4] = {3, 5, 7, 11}, shared[4] = {1, 2, 4, 8};
        float (^mix)(uint32_t, float) = ^(uint32_t i, float a) { return a * table[i & 3] + 1; }, (^mixOther)(uint32_t, float) = ^(uint32_t i, float a) { (void)i; return a - 1000; };
        NSString *named = @"found by name";
        numbers(sMain, @"mixes", @[], named, mix);
        numbers(sMain, @"stores", @[], named, ^(uint32_t i, float a) { (void)i; return a + a + 0.5f; });
        numbers(sMain, @"wides", @[], named, ^(uint32_t i, float a) { float c[3] = {4, 5, 6}; c[i % 3] += 2 * (float)i; return a * 1000 + i * 100.0f + (i + 1) * 10.0f + c[0] + c[1] * 2 + c[2] * 3; });
        numbers(sMain, @"counts", @[], named, ^(uint32_t i, float a) { (void)i; (void)a; return 1.0f; });
        numbers(sMain, @"pixels", @[], named, ^(uint32_t i, float a) { (void)a; return ((i % 8) * 8 + i / 8 + (i / 8) * 16) / 255.0f; });
        numbers(sMain, @"turns", @[], named, ^(uint32_t i, float a) { (void)a; return 0.25f * (i / 16 * 16 + 15 - i % 16) + 1; });
        numbers(sMain, @"sums", @[], named, ^(uint32_t i, float a) { (void)a; return (float)(i / 16 + 1); });
        numbers(sMain, @"shares", @[], named, ^(uint32_t i, float a) { return a + shared[i & 3]; });
        numbers(sMain, @"tables", @[], named, ^(uint32_t i, float a) { return (i & 1 ? a * 2 : a + 1) + 0.5f; });
        if (other != nil) numbers(sMain, @"mixes", @[other], @"another library first", mixOther);
        // a library that names none itself: only what the program gives is there
        if (outer != nil) numbers(alone, @"mixes", @[outer], @"given by the program", mix);
        if (outer != nil && other != nil) numbers(alone, @"mixes", @[other, outer], @"the first of two", mixOther);
        id<MTLComputePipelineState> none = kernel(alone, @"mixes", @[], nil, &error);
        check(none == nil && error != nil, @"a function that no library has makes a pipeline"); printf("without a library: %s\n", error.localizedDescription.UTF8String);
        // made of text while the program runs, written to a file and read again
        // (its name is a whole path: a library made of text comes from no file, and to such a one the Metal of macOS 26.5 refuses @executable_path; that of macOS 27 does not)
        MTLCompileOptions *options = [MTLCompileOptions new]; options.libraryType = MTLLibraryTypeDynamic; options.installName = fileOf(@"written.metallib").path;
        id<MTLLibrary> text = [sDevice newLibraryWithSource:@"struct Pair { float a; uint b; }; float outer_mix(Pair p) { return p.a * 100; }" options:options error:&error];
        id<MTLDynamicLibrary> made = text ? [sDevice newDynamicLibrary:text error:&error] : nil;
        check(made != nil, [NSString stringWithFormat:@"a library made of text: %@", error.localizedDescription]);
        float (^hundred)(uint32_t, float) = ^(uint32_t i, float a) { (void)i; return a * 100; };
        if (made != nil) {
            numbers(alone, @"mixes", @[made], @"made of text", hundred);
            const BOOL written = [made serializeToURL:fileOf(@"written.metallib") error:&error]; check(written, [NSString stringWithFormat:@"not written: %@", error.localizedDescription]);
            id<MTLDynamicLibrary> again = written ? [sDevice newDynamicLibraryWithURL:fileOf(@"written.metallib") error:&error] : nil;
            check(again != nil, [NSString stringWithFormat:@"not read again: %@", error.localizedDescription]);
            if (again != nil) numbers(alone, @"mixes", @[again], @"written and read again", hundred);
            options.libraries = @[made]; options.libraryType = MTLLibraryTypeExecutable; options.installName = nil;
            id<MTLLibrary> user = [sDevice newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; struct Pair { float a; uint b; }; extern float outer_mix(Pair p); kernel void mixes(device float *a [[buffer(0)]], uint i "
                                   "[[thread_position_in_grid]]) { Pair p = {a[i], i}; a[i] = outer_mix(p); }" options:options error:&error];
            if (user != nil) numbers(user, @"mixes", @[], @"compiled against it", hundred); else check(NO, [NSString stringWithFormat:@"compiled against it: %@", error.localizedDescription]);
        }
        id<MTLRenderPipelineState> state = drawn(@"places", @"colours_own", @[], @[], &error); picture(@"a vertex function", state, error, NO, NO);
        state = drawn(@"places_own", @"colours", @[], @[], &error); picture(@"a fragment function", state, error, NO, NO);
        if (other != nil) { state = drawn(@"places", @"colours", @[], @[other], &error); picture(@"both, another library first for the fragment function", state, error, NO, YES); }
        if ([sDevice supportsFamily:MTLGPUFamilyApple7] || [sDevice.name hasPrefix:@"Broadcom"]) {
            MTLMeshRenderPipelineDescriptor *d = [MTLMeshRenderPipelineDescriptor new]; d.objectFunction = [sMain newFunctionWithName:@"asks"]; d.meshFunction = [sMain newFunctionWithName:@"meshes"];
            d.fragmentFunction = [sMain newFunctionWithName:@"colours"]; d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA32Float; d.payloadMemoryLength = 16;
            state = [sDevice newRenderPipelineStateWithMeshDescriptor:d options:0 reflection:nil error:&error]; picture(@"object, mesh and fragment functions", state, error, YES, NO);
        } else printf("NOT RUN: mesh functions\n");
        printf("%d checks, %d wrong\n", sChecks, sWrong);
        return sWrong != 0;
    }
}
