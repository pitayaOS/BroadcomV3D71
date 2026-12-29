// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  nextto.m
//
//  nextto: a command in a list has a buffer that the program gave it, and then a function gives it the one that begins where the first ends, as buffers of a heap lie, or those that are made one after
//  the other. The command's buffer is then the second: a draw gets its vertices, and what a dispatch writes there is in it for the processor, too. With the V3D in software: see tools/nextto.sh.
//
#import <dlfcn.h>
#import "anyv3d.h"
#import <mach/mach.h>
#import <mach/mach_vm.h>
#import <Metal/Metal.h>

static id<MTLDevice> gDevice;
static id<MTLLibrary> gLibrary;
static unsigned gWrong;

static void wrong(NSString *what)
{
    gWrong++;
    printf("nextto: WRONG: %s\n", what.UTF8String);
}

static id<MTLComputePipelineState> kernel(NSString *name)
{
    MTLComputePipelineDescriptor *d = [MTLComputePipelineDescriptor new];
    d.computeFunction = [gLibrary newFunctionWithName:name];
    d.supportIndirectCommandBuffers = YES;
    NSError *error = nil;
    id<MTLComputePipelineState> k = [gDevice newComputePipelineStateWithDescriptor:d options:0 reflection:nil error:&error];
    if (k == nil) {
        printf("nextto: FAILED: %s: %s\n", name.UTF8String, error.description.UTF8String);
        exit(1);
    }
    return k;
}

/// The function `name` gives command 0 of the list the buffer `next`
static void giveNext(id<MTLCommandBuffer> c, NSString *name, id<MTLIndirectCommandBuffer> list, id<MTLBuffer> next)
{
    id<MTLArgumentEncoder> a = [[gLibrary newFunctionWithName:name] newArgumentEncoderWithBufferIndex:0];
    id<MTLBuffer> holder = [gDevice newBufferWithLength:a.encodedLength options:0];
    [a setArgumentBuffer:holder offset:0];
    [a setIndirectCommandBuffer:list atIndex:0];
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:kernel(name)];
    [e setBuffer:holder offset:0 atIndex:0];
    [e setBuffer:next offset:0 atIndex:1];
    [e useResource:list usage:MTLResourceUsageRead | MTLResourceUsageWrite];
    [e dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
    [e endEncoding];
}

static BOOL ended(id<MTLCommandBuffer> c, const char *what)
{
    [c commit];
    [c waitUntilCompleted];
    if (c.error != nil) {
        wrong([NSString stringWithFormat:@"%s: %@", what, c.error.localizedDescription]);
    }
    return c.error == nil;
}

/// `indices`: the buffers have the indices, not the vertices
static void draws(id<MTLBuffer> first, id<MTLBuffer> next, BOOL indices, const char *where)
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [gLibrary newFunctionWithName:@"placed"];
    d.fragmentFunction = [gLibrary newFunctionWithName:@"white"];
    d.vertexDescriptor = [MTLVertexDescriptor vertexDescriptor];
    d.vertexDescriptor.attributes[0].format = MTLVertexFormatFloat4;
    d.vertexDescriptor.layouts[0].stride = 16;
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    d.supportIndirectCommandBuffers = YES;
    NSError *error = nil;
    id<MTLRenderPipelineState> state = [gDevice newRenderPipelineStateWithDescriptor:d error:&error];
    if (state == nil) {
        printf("nextto: FAILED: %s\n", error.description.UTF8String);
        exit(1);
    }
    MTLIndirectCommandBufferDescriptor *l = [MTLIndirectCommandBufferDescriptor new];
    l.commandTypes = indices ? MTLIndirectCommandTypeDrawIndexed : MTLIndirectCommandTypeDraw;
    l.inheritPipelineState = YES;
    l.maxVertexBufferBindCount = 1;
    id<MTLIndirectCommandBuffer> list = [gDevice newIndirectCommandBufferWithDescriptor:l maxCommandCount:1 options:0];
    // the first one's are nowhere, the next one's all over the picture
    memset(first.contents, 0, first.length);
    const float all[12] = {-1, -1, 0, 1, 3, -1, 0, 1, -1, 3, 0, 1};
    id<MTLBuffer> vertices = [gDevice newBufferWithBytes:all length:sizeof(all) options:0];
    const uint16_t order[3] = {0, 1, 2};
    indices ? memcpy(next.contents, order, sizeof(order)) : memcpy(next.contents, all, sizeof(all));
    id<MTLIndirectRenderCommand> one = [list indirectRenderCommandAtIndex:0];
    [one setVertexBuffer:indices ? vertices : first offset:0 atIndex:0];
    if (indices) {
        [one drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:3 indexType:MTLIndexTypeUInt16 indexBuffer:first indexBufferOffset:0 instanceCount:1 baseVertex:0 baseInstance:0];
    } else {
        [one drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:1 baseInstance:0];
    }
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:16 height:16 mipmapped:NO];
    t.usage = MTLTextureUsageRenderTarget;
    id<MTLTexture> to = [gDevice newTextureWithDescriptor:t];
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = to;
    p.colorAttachments[0].loadAction = MTLLoadActionClear;
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> c = [[gDevice newCommandQueue] commandBuffer];
    giveNext(c, indices ? @"gives_indices" : @"gives_draw", list, next);
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:p];
    [e setRenderPipelineState:state];
    [e useResource:first usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
    [e useResource:vertices usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
    [e useResource:next usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
    [e executeCommandsInBuffer:list withRange:NSMakeRange(0, 1)];
    [e endEncoding];
    char what[200];
    snprintf(what, sizeof(what), "a draw with the %s of the next buffer%s", indices ? "indices" : "vertices", where);
    if (ended(c, what)) {
        uint32_t pixels[256];
        [to getBytes:pixels bytesPerRow:64 fromRegion:MTLRegionMake2D(0, 0, 16, 16) mipmapLevel:0];
        unsigned drawn = 0;
        for (int k = 0; k < 256; k++) {
            drawn += pixels[k] == UINT32_MAX;
        }
        drawn != 256 ? wrong([NSString stringWithFormat:@"%s: %u of 256 pixels are drawn", what, drawn]) : (void)0;
    }
}

static void dispatches(id<MTLBuffer> first, id<MTLBuffer> next, const char *where)
{
    MTLIndirectCommandBufferDescriptor *l = [MTLIndirectCommandBufferDescriptor new];
    l.commandTypes = MTLIndirectCommandTypeConcurrentDispatch;
    l.maxKernelBufferBindCount = 1;
    id<MTLIndirectCommandBuffer> list = [gDevice newIndirectCommandBufferWithDescriptor:l maxCommandCount:1 options:0];
    memset(first.contents, 0x11, first.length);
    memset(next.contents, 0x22, next.length);
    id<MTLIndirectComputeCommand> one = [list indirectComputeCommandAtIndex:0];
    [one setComputePipelineState:kernel(@"counts")];
    [one setKernelBuffer:first offset:0 atIndex:0];
    [one concurrentDispatchThreadgroups:MTLSizeMake(4, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
    id<MTLCommandBuffer> c = [[gDevice newCommandQueue] commandBuffer];
    giveNext(c, @"gives_dispatch", list, next);
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e useResource:first usage:MTLResourceUsageRead | MTLResourceUsageWrite];
    [e useResource:next usage:MTLResourceUsageRead | MTLResourceUsageWrite];
    [e executeCommandsInBuffer:list withRange:NSMakeRange(0, 1)];
    [e endEncoding];
    char what[200];
    snprintf(what, sizeof(what), "a dispatch that writes the next buffer%s", where);
    if (ended(c, what)) {
        const uint32_t *const is = next.contents, *const before = first.contents;
        for (uint32_t k = 0; k < 64; k++) {
            if (is[k] != k + 7 || before[k] != 0x11111111) {
                wrong([NSString stringWithFormat:@"%s: number %u is %08x, and that of the first %08x", what, k, is[k], before[k]]);
                break;
            }
        }
    }
}

/// Two buffers of which the GPU has the second right behind the first; NO: there were none
static BOOL two(int how, id<MTLBuffer> __strong *first, id<MTLBuffer> __strong *next)
{
    NSMutableArray<id<MTLBuffer>> *all = [NSMutableArray array];
    MTLHeapDescriptor *d = [MTLHeapDescriptor new];
    d.size = 1 << 20;
    d.storageMode = MTLStorageModeShared;
    id<MTLHeap> heap = [gDevice newHeapWithDescriptor:d];
    for (int k = 0; k < 8; k++) {
        mach_vm_address_t pages = 0;
        how == 2 ? (void)mach_vm_allocate(mach_task_self(), &pages, PAGE_SIZE, VM_FLAGS_ANYWHERE) : (void)0;
        id<MTLBuffer> b = how == 0 ? [heap newBufferWithLength:4096 options:0] : how == 1 ? [gDevice newBufferWithLength:PAGE_SIZE options:0]
            : [gDevice newBufferWithBytesNoCopy:(void *)pages length:PAGE_SIZE options:0 deallocator:nil];
        for (id<MTLBuffer> other in all) {
            if (other.gpuAddress + other.length == b.gpuAddress) {
                *first = other;
                *next = b;
                return YES;
            }
        }
        [all addObject:b];
    }
    return NO;
}

int main(void)
{
    @autoreleasepool {
        gDevice = anyV3D();
        NSError *error = nil;
        MTLCompileOptions *options = [MTLCompileOptions new];
        options.languageVersion = MTLLanguageVersion3_0;
        gLibrary = [gDevice newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;"
            "struct Draws { command_buffer list [[id(0)]]; };"
            "kernel void gives_draw(device Draws &d [[buffer(0)]], const device float4 *next [[buffer(1)]]) { render_command c(d.list, 0); c.set_vertex_buffer(next, 0); c.draw_primitives(primitive_type::triangle, 0, 3, 1, 0); }"
            "kernel void gives_indices(device Draws &d [[buffer(0)]], const device ushort *next [[buffer(1)]]) { render_command c(d.list, 0); c.draw_indexed_primitives(primitive_type::triangle, 3, next, 1, 0, 0); }"
            "kernel void gives_dispatch(device Draws &d [[buffer(0)]], device uint *next [[buffer(1)]]) { compute_command c(d.list, 0); c.set_kernel_buffer(next, 0); }"
            "kernel void counts(device uint *to [[buffer(0)]], uint k [[thread_position_in_grid]]) { to[k] = k + 7; }"
            "struct V { float4 at [[attribute(0)]]; };"
            "vertex float4 placed(V v [[stage_in]]) { return v.at; }"
            "fragment float4 white() { return 1; }" options:options error:&error];
        if (gLibrary == nil) {
            printf("nextto: FAILED: %s\n", error == nil ? "no V3D" : error.description.UTF8String);
            return 1;
        }
        static const char *const where[] = {", in a heap", "", ", both of the program's memory"};
        for (int how = 0; how < 3; how++) {
            id<MTLBuffer> first = nil, next = nil;
            if (!two(how, &first, &next)) {
                printf("nextto: FAILED: no two buffers one after the other%s\n", where[how]);
                return 1;
            }
            draws(first, next, NO, where[how]);
            draws(first, next, YES, where[how]);
            dispatches(first, next, where[how]);
        }
        printf("nextto: %s\n", gWrong == 0 ? "ok" : "WRONG");
        return gWrong != 0;
    }
}
