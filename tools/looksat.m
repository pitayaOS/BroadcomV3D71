// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  looksat.m
//
//  looksat [<case>...]: what the driver itself looks at when a job's turn comes, and a job before it has just written: how many threadgroups, vertices or commands there are, factors of patches, argument
//  buffers, the bytes that large functions are compiled for. In memory of the program's own (newBufferWithBytesNoCopy), which the processor caches and the GPU writes past the caches, and where the program
//  has written something else right before the commit. Each case has to give what it gives with memory that the driver made. With the V3D in software that does not see the caches: see tools/looksat.sh.
//
#import <dlfcn.h>
#import <mach/mach.h>
#import <mach/mach_vm.h>
#import <Metal/Metal.h>

static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLLibrary> gLibrary;
static BOOL gOwn;
enum { kSide = 64 };

static NSString *const kSource = @R"(
#include <metal_stdlib>
using namespace metal;
kernel void gives(device uint *to [[buffer(0)]], constant uint *from [[buffer(1)]], constant uint &count [[buffer(2)]], uint k [[thread_position_in_grid]]) { if (k < count) { to[k] = from[k]; } }
kernel void counts(device atomic_uint *to [[buffer(0)]], uint k [[thread_position_in_grid]]) { atomic_fetch_add_explicit(&to[k & 63], 1, memory_order_relaxed); }
struct In { float2 at [[attribute(0)]]; };
kernel void fetches(In in [[stage_in]], device float2 *to [[buffer(1)]], uint k [[thread_position_in_grid]]) { to[k] = in.at; }
struct V { float4 at [[position]]; float4 colour; };
vertex V vtx(uint k [[vertex_id]], uint n [[instance_id]]) { V v; const float2 c = float2(k & 1, k >> 1 & 1) * 0.4 - 0.9 + 0.12 * n + 0.1 * (k / 4); v.at = float4(c, 0, 1); v.colour = float4(0.1 * n + 0.2, 0.5, 1 - 0.1 * k, 1); return v; }
fragment float4 plain(V v [[stage_in]]) { return v.colour; }
struct How { uint kind; float amount; uint rounds; uint more; };
fragment float4 keyed(V v [[stage_in]], constant How &how [[buffer(0)]]) {
    float4 c = v.colour;
    if (how.kind == 1) { c = c.zyxw; } else if (how.kind == 2) { c = sqrt(c); } else if (how.kind == 3) { c *= how.amount; } else if (how.kind == 4) { c = 1 - c; }
    for (uint k = 0; k < min(how.rounds, 8u); k++) { c = fract(c * 1.7 + 0.1); }
    if (how.more != 0) { c.x = c.y * c.z; }
    c.w = 1; return c; }
struct Args { texture2d<float> t [[id(0)]]; constant float4 *by [[id(1)]]; };
fragment float4 args(V v [[stage_in]], constant Args &a [[buffer(0)]]) { return a.t.read(uint2(v.at.xy) & 15) * a.by[0]; }
struct P { float2 at [[attribute(0)]]; };
[[patch(triangle, 3)]] vertex float4 patches(patch_control_point<P> p [[stage_in]], float3 b [[position_in_patch]]) { return float4(p[0].at * b.x + p[1].at * b.y + p[2].at * b.z, 0, 1); }
fragment float4 grey() { return float4(0.25, 0.5, 0.75, 1); }
struct MV { float4 at [[position]]; float4 colour; };
using M = mesh<MV, void, 3, 1, topology::triangle>;
[[mesh]] void meshes(M m, uint g [[threadgroup_position_in_grid]]) {
    for (uint k = 0; k < 3; k++) { MV v; v.at = float4((k == 1 ? 0.3 : -0.9) + g * 0.3, k == 2 ? 0.5 : -0.5, 0, 1); v.colour = float4(g * 0.2 + 0.1, 0.5, k * 0.5, 1); m.set_vertex(k, v); m.set_index(k, k); }
    m.set_primitive_count(1); }
fragment float4 meshed(MV v [[stage_in]]) { return v.colour; }
)";

/// The memory in question
static id<MTLBuffer> memory(NSUInteger length)
{
    if (!gOwn) {
        return [gDevice newBufferWithLength:length options:0];
    }
    mach_vm_address_t pages = 0;
    const NSUInteger whole = round_page(length);
    mach_vm_allocate(mach_task_self(), &pages, whole, VM_FLAGS_ANYWHERE);
    return [gDevice newBufferWithBytesNoCopy:(void *)pages length:whole options:0 deallocator:nil];
}

static id<MTLComputePipelineState> kernel(NSString *name, MTLStageInputOutputDescriptor *input)
{
    MTLComputePipelineDescriptor *d = [MTLComputePipelineDescriptor new];
    d.computeFunction = [gLibrary newFunctionWithName:name];
    d.stageInputDescriptor = input;
    d.supportIndirectCommandBuffers = input == nil;
    NSError *error = nil;
    id<MTLComputePipelineState> k = [gDevice newComputePipelineStateWithDescriptor:d options:0 reflection:nil error:&error];
    if (k == nil) {
        printf("looksat: FAILED: %s: %s\n", name.UTF8String, error.description.UTF8String);
        exit(1);
    }
    return k;
}

static id<MTLRenderPipelineState> drawer(NSString *vertex, NSString *fragment, void (^more)(MTLRenderPipelineDescriptor *d))
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [gLibrary newFunctionWithName:vertex];
    d.fragmentFunction = [gLibrary newFunctionWithName:fragment];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    more != nil ? more(d) : (void)0;
    NSError *error = nil;
    id<MTLRenderPipelineState> state = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
    if (state == nil) {
        printf("looksat: FAILED: %s: %s\n", fragment.UTF8String, error.description.UTF8String);
        exit(1);
    }
    return state;
}

/// A kernel writes these words, at a time when the processor's caches have others
static id<MTLBuffer> given(id<MTLCommandBuffer> c, const void *words, NSUInteger bytes)
{
    id<MTLBuffer> b = memory(4096);
    memset(b.contents, 0, b.length);
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:kernel(@"gives", nil)];
    [e setBuffer:b offset:0 atIndex:0];
    [e setBytes:words length:bytes atIndex:1];
    const uint32_t count = (uint32_t)bytes / 4;
    [e setBytes:&count length:4 atIndex:2];
    [e dispatchThreads:MTLSizeMake(64, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
    [e endEncoding];
    return b;
}

static NSData *ended(id<MTLCommandBuffer> c, id<MTLBuffer> of)
{
    [c commit];
    [c waitUntilCompleted];
    if (c.error != nil) {
        printf("looksat: WRONG: a command buffer failed: %s\n", c.error.localizedDescription.UTF8String);
        return nil;
    }
    return [NSData dataWithBytes:of.contents length:1024];
}

static NSData *picture(id<MTLCommandBuffer> c, void (^draws)(id<MTLRenderCommandEncoder> e))
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:kSide height:kSide mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget;
    id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = t;
    p.colorAttachments[0].loadAction = MTLLoadActionClear;
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:p];
    draws(e);
    [e endEncoding];
    [c commit];
    [c waitUntilCompleted];
    if (c.error != nil) {
        printf("looksat: WRONG: a command buffer failed: %s\n", c.error.localizedDescription.UTF8String);
        return nil;
    }
    NSMutableData *pixels = [NSMutableData dataWithLength:kSide * kSide * 4];
    [t getBytes:pixels.mutableBytes bytesPerRow:kSide * 4 fromRegion:MTLRegionMake2D(0, 0, kSide, kSide) mipmapLevel:0];
    return pixels;
}

#pragma mark The cases

static NSData *groups(void)
{
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    const uint32_t count[3] = {5, 1, 1};
    id<MTLBuffer> by = given(c, count, sizeof(count)), to = memory(1024);
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:kernel(@"counts", nil)];
    [e setBuffer:to offset:0 atIndex:0];
    [e dispatchThreadgroupsWithIndirectBuffer:by indirectBufferOffset:0 threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
    [e endEncoding];
    return ended(c, to);
}

static NSData *region(void) // of a stage_in
{
    MTLStageInputOutputDescriptor *d = [MTLStageInputOutputDescriptor stageInputOutputDescriptor];
    d.attributes[0].format = MTLAttributeFormatFloat2;
    d.layouts[0].stride = 8;
    d.layouts[0].stepFunction = MTLStepFunctionThreadPositionInGridX;
    float points[64];
    for (int k = 0; k < 64; k++) {
        points[k] = k + 0.5f;
    }
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    const uint32_t said[6] = {3, 0, 0, 12, 1, 1};
    id<MTLBuffer> by = given(c, said, sizeof(said)), to = memory(1024);
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:kernel(@"fetches", d)];
    [e setBytes:points length:sizeof(points) atIndex:0];
    [e setBuffer:to offset:0 atIndex:1];
    [e setStageInRegionWithIndirectBuffer:by indirectBufferOffset:0];
    [e dispatchThreads:MTLSizeMake(16, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
    [e endEncoding];
    return ended(c, to);
}

static NSData *vertices(void)
{
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    const uint32_t said[4] = {4, 5, 0, 1};
    id<MTLBuffer> by = given(c, said, sizeof(said));
    return picture(c, ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:drawer(@"vtx", @"plain", nil)];
        [e drawPrimitives:MTLPrimitiveTypeTriangleStrip indirectBuffer:by indirectBufferOffset:0];
    });
}

static NSData *indices(void)
{
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    const uint32_t said[5] = {6, 3, 0, 2, 0};
    const uint16_t order[6] = {0, 1, 2, 2, 1, 3};
    id<MTLBuffer> by = given(c, said, sizeof(said)), with = given(c, order, sizeof(order));
    return picture(c, ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:drawer(@"vtx", @"plain", nil)];
        [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexType:MTLIndexTypeUInt16 indexBuffer:with indexBufferOffset:0 indirectBuffer:by indirectBufferOffset:0];
    });
}

static NSData *commands(void) // how many of a list's
{
    MTLIndirectCommandBufferDescriptor *d = [MTLIndirectCommandBufferDescriptor new];
    d.commandTypes = MTLIndirectCommandTypeDraw;
    d.inheritPipelineState = d.inheritBuffers = YES;
    id<MTLIndirectCommandBuffer> list = [gDevice newIndirectCommandBufferWithDescriptor:d maxCommandCount:6 options:0];
    for (NSUInteger k = 0; k < 6; k++) {
        [[list indirectRenderCommandAtIndex:k] drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:1 baseInstance:k];
    }
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    const MTLIndirectCommandBufferExecutionRange some = {1, 4};
    id<MTLBuffer> by = given(c, &some, sizeof(some));
    return picture(c, ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:drawer(@"vtx", @"plain", ^(MTLRenderPipelineDescriptor *p) { p.supportIndirectCommandBuffers = YES; })];
        [e executeCommandsInBuffer:list indirectBuffer:by indirectBufferOffset:0];
    });
}

static NSData *dispatches(void) // likewise
{
    MTLIndirectCommandBufferDescriptor *d = [MTLIndirectCommandBufferDescriptor new];
    d.commandTypes = MTLIndirectCommandTypeConcurrentDispatch;
    d.inheritPipelineState = d.inheritBuffers = YES;
    id<MTLIndirectCommandBuffer> list = [gDevice newIndirectCommandBufferWithDescriptor:d maxCommandCount:6 options:0];
    for (NSUInteger k = 0; k < 6; k++) {
        [[list indirectComputeCommandAtIndex:k] concurrentDispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(8 * (k + 1), 1, 1)];
    }
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    const MTLIndirectCommandBufferExecutionRange some = {1, 4};
    id<MTLBuffer> by = given(c, &some, sizeof(some)), to = memory(1024);
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:kernel(@"counts", nil)];
    [e setBuffer:to offset:0 atIndex:0];
    [e executeCommandsInBuffer:list indirectBuffer:by indirectBufferOffset:0];
    [e endEncoding];
    return ended(c, to);
}

static NSData *keyed(void) // a function that is compiled for what a buffer says (V3DKEYED=1: small ones too)
{
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    const struct { uint32_t kind; float amount; uint32_t rounds, more; } how = {4, 0.5, 3, 1};
    id<MTLBuffer> by = given(c, &how, sizeof(how));
    return picture(c, ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:drawer(@"vtx", @"keyed", nil)];
        [e setFragmentBuffer:by offset:0 atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:6];
    });
}

static NSData *arguments(void) // a texture and an address, whose places a kernel fills
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:16 height:16 mipmapped:NO];
    id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
    uint32_t pixels[256];
    for (uint32_t k = 0; k < 256; k++) {
        pixels[k] = k * 0x01030507 | 0xff000000;
    }
    [t replaceRegion:MTLRegionMake2D(0, 0, 16, 16) mipmapLevel:0 withBytes:pixels bytesPerRow:64];
    const float by[4] = {1, 0.5, 0.75, 1};
    id<MTLBuffer> times = memory(256);
    memcpy(times.contents, by, sizeof(by));
    id<MTLArgumentEncoder> a = [[gLibrary newFunctionWithName:@"args"] newArgumentEncoderWithBufferIndex:0];
    id<MTLBuffer> right = [gDevice newBufferWithLength:a.encodedLength options:0];
    [a setArgumentBuffer:right offset:0];
    [a setTexture:t atIndex:0];
    [a setBuffer:times offset:0 atIndex:1];
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLBuffer> filled = given(c, right.contents, a.encodedLength);
    return picture(c, ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:drawer(@"vtx", @"args", nil)];
        [e useResource:t usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
        [e useResource:times usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
        [e setFragmentBuffer:filled offset:0 atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:6];
    });
}

static NSData *factors(void) // of patches, and their corners
{
    static const float corners[] = {-0.9, -0.9, 0.9, -0.9, 0, 0.9, -0.2, -0.9, 0.9, 0, -0.9, 0.9};
    const uint16_t six = 0x4600, many[8] = {six, six, six, six, six, six, 0x4000, six};
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLBuffer> by = given(c, many, sizeof(many)), points = given(c, corners, sizeof(corners));
    return picture(c, ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:drawer(@"patches", @"grey", ^(MTLRenderPipelineDescriptor *q) {
            MTLVertexDescriptor *v = [MTLVertexDescriptor vertexDescriptor];
            v.attributes[0].format = MTLVertexFormatFloat2;
            v.layouts[0].stride = 8;
            v.layouts[0].stepFunction = MTLVertexStepFunctionPerPatchControlPoint;
            q.vertexDescriptor = v;
            q.maxTessellationFactor = 16;
        })];
        [e setTriangleFillMode:MTLTriangleFillModeLines];
        [e setVertexBuffer:points offset:0 atIndex:0];
        [e setTessellationFactorBuffer:by offset:0 instanceStride:0];
        [e drawPatches:3 patchStart:0 patchCount:2 patchIndexBuffer:nil patchIndexBufferOffset:0 instanceCount:1 baseInstance:0];
    });
}

static NSData *patches(void) // how many of them
{
    static const float corners[] = {-0.9, -0.9, 0.9, -0.9, 0, 0.9, -0.2, -0.9, 0.9, 0, -0.9, 0.9};
    const uint16_t six = 0x4600, many[8] = {six, six, six, six, six, six, 0x4000, six};
    const uint32_t said[4] = {2, 1, 0, 0};
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLBuffer> by = given(c, said, sizeof(said)), divides = given(c, many, sizeof(many));
    return picture(c, ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:drawer(@"patches", @"grey", ^(MTLRenderPipelineDescriptor *q) {
            MTLVertexDescriptor *v = [MTLVertexDescriptor vertexDescriptor];
            v.attributes[0].format = MTLVertexFormatFloat2;
            v.layouts[0].stride = 8;
            v.layouts[0].stepFunction = MTLVertexStepFunctionPerPatchControlPoint;
            q.vertexDescriptor = v;
            q.maxTessellationFactor = 16;
        })];
        [e setTriangleFillMode:MTLTriangleFillModeLines];
        [e setVertexBytes:corners length:sizeof(corners) atIndex:0];
        [e setTessellationFactorBuffer:divides offset:0 instanceStride:0];
        [e drawPatches:3 patchIndexBuffer:nil patchIndexBufferOffset:0 indirectBuffer:by indirectBufferOffset:0];
    });
}

static NSData *meshes(void)
{
    MTLMeshRenderPipelineDescriptor *d = [MTLMeshRenderPipelineDescriptor new];
    d.meshFunction = [gLibrary newFunctionWithName:@"meshes"];
    d.fragmentFunction = [gLibrary newFunctionWithName:@"meshed"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    id<MTLRenderPipelineState> state = [gDevice newRenderPipelineStateWithMeshDescriptor:d options:0 reflection:nil error:NULL];
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    const uint32_t said[3] = {4, 1, 1};
    id<MTLBuffer> by = given(c, said, sizeof(said));
    return picture(c, ^(id<MTLRenderCommandEncoder> e) {
        [e setRenderPipelineState:state];
        [e drawMeshThreadgroupsWithIndirectBuffer:by indirectBufferOffset:0 threadsPerObjectThreadgroup:MTLSizeMake(1, 1, 1) threadsPerMeshThreadgroup:MTLSizeMake(1, 1, 1)];
    });
}

static NSData *lines(void) // into a picture and out of it again, by the blit
{
    uint32_t some[60];
    for (uint32_t k = 0; k < 60; k++) {
        some[k] = k * 0x01020304 + 5;
    }
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:15 height:4 mipmapped:NO];
    id<MTLTexture> t = [gDevice newTextureWithDescriptor:d];
    id<MTLCommandBuffer> c = [gQueue commandBuffer];
    id<MTLBuffer> from = given(c, some, sizeof(some)), to = memory(1024);
    memset(to.contents, 0, 1024);
    id<MTLBlitCommandEncoder> b = [c blitCommandEncoder];
    [b copyFromBuffer:from sourceOffset:0 sourceBytesPerRow:60 sourceBytesPerImage:240 sourceSize:MTLSizeMake(15, 4, 1) toTexture:t destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
    [b copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(15, 4, 1) toBuffer:to destinationOffset:0 destinationBytesPerRow:64 destinationBytesPerImage:256];
    [b copyFromBuffer:from sourceOffset:4 toBuffer:to destinationOffset:512 size:100];
    [b endEncoding];
    return ended(c, to);
}

static const struct { const char *name; NSData *(*run)(void); } kCases[] = {{"groups", groups}, {"region", region}, {"vertices", vertices}, {"indices", indices}, {"commands", commands},
    {"dispatches", dispatches}, {"keyed", keyed}, {"arguments", arguments}, {"factors", factors}, {"patches", patches}, {"meshes", meshes}, {"lines", lines}};

int main(int count, char **names)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        id<MTLDevice> (*const soft)(void) = (id<MTLDevice> (*)(void))dlsym(RTLD_DEFAULT, "pretendDevice");
        gDevice = soft != NULL ? soft() : nil;
        gQueue = [gDevice newCommandQueue];
        MTLCompileOptions *options = [MTLCompileOptions new];
        options.languageVersion = MTLLanguageVersion3_0;
        NSError *error = nil;
        gLibrary = [gDevice newLibraryWithSource:kSource options:options error:&error];
        if (gLibrary == nil) {
            printf("looksat: FAILED: %s\n", error == nil ? "without the V3D in software" : error.description.UTF8String);
            return 1;
        }
        unsigned wrong = 0;
        for (size_t k = 0; k < sizeof(kCases) / sizeof(kCases[0]); k++) {
            BOOL wanted = count == 1;
            for (int i = 1; i < count; i++) {
                wanted |= strcmp(names[i], kCases[k].name) == 0;
            }
            if (!wanted) {
                continue;
            }
            @autoreleasepool {
                gOwn = NO;
                NSData *const right = kCases[k].run();
                gOwn = YES;
                NSData *const own = kCases[k].run();
                NSUInteger others = 0, some = 0;
                for (NSUInteger i = 0; right != nil && i < right.length / 4; i++) {
                    some += ((const uint32_t *)right.bytes)[i] != 0;
                    others += own == nil || ((const uint32_t *)right.bytes)[i] != ((const uint32_t *)own.bytes)[i];
                }
                if (some == 0 || others != 0) {
                    wrong++;
                    printf("looksat: WRONG: %s: %lu words are others with the program's own memory; %lu of %lu are something\n", kCases[k].name, (unsigned long)others, (unsigned long)some, (unsigned long)right.length / 4);
                }
            }
        }
        printf("looksat: %s\n", wrong == 0 ? "ok" : "WRONG");
        return wrong != 0;
    }
}
