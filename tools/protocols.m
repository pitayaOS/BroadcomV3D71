// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  protocols.m
//
//  All that a driver has to answer, by machine: each method and property of each protocol in Metal's public headers (the tables are made from the SDK by
//  tools/protocols.py), each value of each enumeration where a descriptor takes it, and the limits that Apple's tables promise to the families. It asks the device
//  that MTLCreateSystemDefaultDevice gives: with build/soft/soft.dylib the driver's with a V3D in software, with V3DREAL=1 this Mac's own. A line for each:
//      <name> <tab> <who has it: ours, or Metal's base class, or nobody> <tab> <what came of the simplest legal call> <tab> <the last line that was said meanwhile>
//  Each may end the program: so they run in a second process, which begins again behind the one that ended it. This Mac's GPU is given no job, no object of ray
//  tracing and nothing of its encoders' (`called on this Mac's GPU: no`): only what objects it makes and what they say of themselves.
//  protocols <library> [<part of a name>]
//
#import <Metal/Metal.h>
#import <IOSurface/IOSurface.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <spawn.h>
#import <sys/wait.h>
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#pragma clang diagnostic ignored "-Wunguarded-availability-new"
#include "protocols.inc"

#define S(...) [NSString stringWithFormat:__VA_ARGS__]

extern char **environ;
static id<MTLDevice> g; // the device
static BOOL s_real;     // this Mac's own
static id<MTLLibrary> s_library;
static id<MTLCommandQueue> s_queue;
static NSMutableDictionary<NSString *, id> *s_made;
static NSMutableArray *s_kept; // what a call was given lives as long as the process

static id kept(id thing) { if (thing != nil) { [s_kept addObject:thing]; } return thing; }
static id<MTLFunction> function(NSString *name) { return kept([s_library newFunctionWithName:name]); }

// MARK: what the calls are given

static MTLTextureDescriptor *flat(MTLPixelFormat format, NSUInteger side)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:side height:side mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
    return d;
}

static MTLRenderPipelineDescriptor *drawing(NSString *vertex, NSString *fragment, MTLPixelFormat color)
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = function(vertex);
    d.fragmentFunction = fragment != nil ? function(fragment) : nil;
    d.colorAttachments[0].pixelFormat = color;
    d.supportIndirectCommandBuffers = [vertex isEqual:@"corners"] && [fragment isEqual:@"paint"];
    return d;
}

static MTLRenderPipelineDescriptor *patching(NSString *name)
{
    MTLRenderPipelineDescriptor *d = drawing(name, @"paint", MTLPixelFormatRGBA8Unorm);
    d.vertexDescriptor.attributes[0].format = MTLVertexFormatFloat4;
    d.vertexDescriptor.layouts[0].stride = 16;
    d.vertexDescriptor.layouts[0].stepFunction = MTLVertexStepFunctionPerPatchControlPoint;
    d.maxTessellationFactor = 16;
    return d;
}

static MTLComputePipelineDescriptor *counting(NSString *name)
{
    MTLComputePipelineDescriptor *d = [MTLComputePipelineDescriptor new];
    d.computeFunction = function(name);
    return d;
}

static MTLMeshRenderPipelineDescriptor *meshing(void)
{
    MTLMeshRenderPipelineDescriptor *d = [MTLMeshRenderPipelineDescriptor new];
    d.objectFunction = function(@"sends");
    d.meshFunction = function(@"meshes");
    d.fragmentFunction = function(@"paint");
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    d.payloadMemoryLength = 16;
    d.maxTotalThreadsPerObjectThreadgroup = d.maxTotalThreadsPerMeshThreadgroup = 1;
    return d;
}

static MTLTileRenderPipelineDescriptor *tiling(void)
{
    MTLTileRenderPipelineDescriptor *d = [MTLTileRenderPipelineDescriptor new];
    d.tileFunction = function(@"tiled");
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    d.threadgroupSizeMatchesTileSize = YES;
    return d;
}

static id<MTLRenderPipelineState> drawn(MTLRenderPipelineDescriptor *d) { NSError *e = nil; id s = kept([g newRenderPipelineStateWithDescriptor:d error:&e]); if (s == nil) { fprintf(stderr, "pipeline: %s\n", e.localizedDescription.UTF8String); } return s; }
static id<MTLComputePipelineState> counted(MTLComputePipelineDescriptor *d) { NSError *e = nil; id s = kept([g newComputePipelineStateWithDescriptor:d options:0 reflection:nil error:&e]); if (s == nil) { fprintf(stderr, "pipeline: %s\n", e.localizedDescription.UTF8String); } return s; }

static NSURL *place(NSString *name) { return [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:S(@"protocols-%d-%@", getpid(), name)]; }

static MTLRenderPassDescriptor *passInto(id<MTLTexture> t)
{
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = t;
    p.colorAttachments[0].loadAction = MTLLoadActionClear;
    p.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    return p;
}

/// The objects by name, each made once. nil is an answer too: whoever needs it says so
static id thing(NSString *name)
{
    id had = s_made[name];
    if (had != nil) { return had == NSNull.null ? nil : had; }
    __block NSError *e = nil;
    id (^make)(void) = @{
        @"buffer": ^id { id<MTLBuffer> b = [g newBufferWithLength:65536 options:0]; memset(b.contents, 0, 65536); return b; },
        @"other": ^id { return [g newBufferWithLength:65536 options:0]; },
        @"indices": ^id { uint16_t i[16] = {0, 1, 2}; return [g newBufferWithBytes:i length:32 options:0]; },
        @"factors": ^id { uint16_t f[64]; for (int k = 0; k < 64; k++) { f[k] = 0x4000; } return [g newBufferWithBytes:f length:128 options:0]; },
        @"asked draw": ^id { uint32_t a[8] = {3, 1}; return [g newBufferWithBytes:a length:32 options:0]; },
        @"asked patches": ^id { uint32_t a[8] = {1, 1}; return [g newBufferWithBytes:a length:32 options:0]; },
        @"asked groups": ^id { uint32_t a[8] = {1, 1, 1, 1, 1, 1}; return [g newBufferWithBytes:a length:32 options:0]; },
        @"asked region": ^id { uint32_t a[8] = {0, 0, 0, 1, 1, 1}; return [g newBufferWithBytes:a length:32 options:0]; },
        @"asked range": ^id { uint32_t a[8] = {0, 1}; return [g newBufferWithBytes:a length:32 options:0]; },
        @"texture": ^id { return [g newTextureWithDescriptor:flat(MTLPixelFormatRGBA8Unorm, 16)]; },
        @"other texture": ^id { return [g newTextureWithDescriptor:flat(MTLPixelFormatRGBA8Unorm, 16)]; },
        @"levels": ^id { MTLTextureDescriptor *d = flat(MTLPixelFormatRGBA8Unorm, 16); d.mipmapLevelCount = 5; return [g newTextureWithDescriptor:d]; },
        @"sampler": ^id { MTLSamplerDescriptor *d = [MTLSamplerDescriptor new]; d.supportArgumentBuffers = YES; return [g newSamplerStateWithDescriptor:d]; },
        @"depth state": ^id { return [g newDepthStencilStateWithDescriptor:[MTLDepthStencilDescriptor new]]; },
        @"fence": ^id { return [g newFence]; }, @"event": ^id { return [g newEvent]; }, @"shared event": ^id { return [g newSharedEvent]; },
        @"heap": ^id { MTLHeapDescriptor *d = [MTLHeapDescriptor new]; d.size = 1 << 20; d.storageMode = MTLStorageModePrivate; return [g newHeapWithDescriptor:d]; },
        @"placing heap": ^id { MTLHeapDescriptor *d = [MTLHeapDescriptor new]; d.size = 1 << 20; d.storageMode = MTLStorageModePrivate; d.type = MTLHeapTypePlacement; return [g newHeapWithDescriptor:d]; },
        @"set": ^id { MTLResidencySetDescriptor *d = [MTLResidencySetDescriptor new]; d.initialCapacity = 4; return [g newResidencySetWithDescriptor:d error:&e]; },
        @"queue": ^id { return [g newCommandQueue]; },
        @"command buffer": ^id { MTLCommandBufferDescriptor *d = [MTLCommandBufferDescriptor new]; d.errorOptions = MTLCommandBufferErrorOptionEncoderExecutionStatus; return [s_queue commandBufferWithDescriptor:d]; },
        @"draws": ^id { return drawn(drawing(@"corners", @"paint", MTLPixelFormatRGBA8Unorm)); },
        @"draws all": ^id { return drawn(drawing(@"many", @"using_all", MTLPixelFormatRGBA8Unorm)); },
        @"patches": ^id { return drawn(patching(@"patches")); },
        @"indexed patches": ^id { MTLRenderPipelineDescriptor *d = patching(@"patches"); d.tessellationControlPointIndexType = MTLTessellationControlPointIndexTypeUInt16; return drawn(d); },
        @"meshes": ^id { return [g newRenderPipelineStateWithMeshDescriptor:meshing() options:0 reflection:nil error:&e]; },
        @"tiles": ^id { return [g newRenderPipelineStateWithTileDescriptor:tiling() options:0 reflection:nil error:&e]; },
        @"adds": ^id { MTLComputePipelineDescriptor *d = counting(@"add"); d.supportIndirectCommandBuffers = YES; return counted(d); },
        @"adds all": ^id { return counted(counting(@"add_all")); },
        @"tabled": ^id { MTLComputePipelineDescriptor *d = counting(@"tabled"); d.linkedFunctions = [MTLLinkedFunctions new]; d.linkedFunctions.functions = @[function(@"twice")]; d.supportAddingBinaryFunctions = YES; return counted(d); },
        @"draws tabled": ^id { MTLRenderPipelineDescriptor *d = drawing(@"corners", @"paint", MTLPixelFormatRGBA8Unorm); d.fragmentLinkedFunctions = [MTLLinkedFunctions new]; d.fragmentLinkedFunctions.functions = @[function(@"twice")]; d.supportAddingFragmentBinaryFunctions = YES; return drawn(d); },
        @"handle": ^id { return [thing(@"tabled") functionHandleWithFunction:function(@"twice")]; },
        @"table": ^id { MTLVisibleFunctionTableDescriptor *d = [MTLVisibleFunctionTableDescriptor new]; d.functionCount = 4; return [thing(@"tabled") newVisibleFunctionTableWithDescriptor:d]; },
        @"draws' table": ^id { MTLVisibleFunctionTableDescriptor *d = [MTLVisibleFunctionTableDescriptor new]; d.functionCount = 4; return [thing(@"draws tabled") newVisibleFunctionTableWithDescriptor:d stage:MTLRenderStageFragment]; },
        @"crossings": ^id { MTLIntersectionFunctionTableDescriptor *d = [MTLIntersectionFunctionTableDescriptor new]; d.functionCount = 4; return s_real ? nil : [thing(@"tabled") newIntersectionFunctionTableWithDescriptor:d]; },
        @"tree": ^id { return s_real ? nil : [g newAccelerationStructureWithSize:1024]; },
        @"list": ^id { MTLIndirectCommandBufferDescriptor *d = [MTLIndirectCommandBufferDescriptor new]; d.commandTypes = MTLIndirectCommandTypeDraw | MTLIndirectCommandTypeDrawIndexed; d.inheritBuffers = NO; d.inheritPipelineState = NO; d.maxVertexBufferBindCount = d.maxFragmentBufferBindCount = 4; return [g newIndirectCommandBufferWithDescriptor:d maxCommandCount:4 options:0]; },
        @"own list": ^id { MTLIndirectCommandBufferDescriptor *d = [MTLIndirectCommandBufferDescriptor new]; d.commandTypes = MTLIndirectCommandTypeDraw; d.inheritBuffers = d.inheritPipelineState = d.inheritDepthStencilState = d.inheritDepthBias = d.inheritDepthClipMode = d.inheritCullMode = d.inheritFrontFacingWinding = d.inheritTriangleFillMode = NO; return [g newIndirectCommandBufferWithDescriptor:d maxCommandCount:4 options:0]; },
        @"mesh list": ^id { MTLIndirectCommandBufferDescriptor *d = [MTLIndirectCommandBufferDescriptor new]; d.commandTypes = MTLIndirectCommandTypeDrawMeshThreadgroups | MTLIndirectCommandTypeDrawMeshThreads; d.inheritBuffers = NO; d.inheritPipelineState = NO; d.maxObjectBufferBindCount = d.maxMeshBufferBindCount = d.maxFragmentBufferBindCount = 4; d.maxObjectThreadgroupMemoryBindCount = 1; return [g newIndirectCommandBufferWithDescriptor:d maxCommandCount:4 options:0]; },
        @"patch list": ^id { MTLIndirectCommandBufferDescriptor *d = [MTLIndirectCommandBufferDescriptor new]; d.commandTypes = MTLIndirectCommandTypeDrawPatches | MTLIndirectCommandTypeDrawIndexedPatches; d.inheritBuffers = NO; d.inheritPipelineState = NO; d.maxVertexBufferBindCount = d.maxFragmentBufferBindCount = 4; return [g newIndirectCommandBufferWithDescriptor:d maxCommandCount:4 options:0]; },
        @"other list": ^id { MTLIndirectCommandBufferDescriptor *d = [MTLIndirectCommandBufferDescriptor new]; d.commandTypes = MTLIndirectCommandTypeDraw | MTLIndirectCommandTypeDrawIndexed; d.inheritBuffers = NO; d.inheritPipelineState = NO; d.maxVertexBufferBindCount = d.maxFragmentBufferBindCount = 4; return [g newIndirectCommandBufferWithDescriptor:d maxCommandCount:4 options:0]; },
        @"kernel list": ^id { MTLIndirectCommandBufferDescriptor *d = [MTLIndirectCommandBufferDescriptor new]; d.commandTypes = MTLIndirectCommandTypeConcurrentDispatch | MTLIndirectCommandTypeConcurrentDispatchThreads; d.inheritBuffers = NO; d.inheritPipelineState = NO; d.maxKernelBufferBindCount = 4; d.maxKernelThreadgroupMemoryBindCount = 1; return [g newIndirectCommandBufferWithDescriptor:d maxCommandCount:4 options:0]; },
        @"arguments": ^id { id<MTLArgumentEncoder> a = [function(@"bagged") newArgumentEncoderWithBufferIndex:0]; [a setArgumentBuffer:thing(@"buffer") offset:0]; return a; },
        @"counter samples": ^id { MTLCounterSampleBufferDescriptor *d = [MTLCounterSampleBufferDescriptor new]; d.counterSet = g.counterSets.firstObject; d.sampleCount = 8; d.storageMode = MTLStorageModeShared; return [g newCounterSampleBufferWithDescriptor:d error:&e]; },
        @"archive": ^id { return [g newBinaryArchiveWithDescriptor:[MTLBinaryArchiveDescriptor new] error:&e]; },
        @"dynamic": ^id { MTLCompileOptions *o = [MTLCompileOptions new]; o.libraryType = MTLLibraryTypeDynamic; o.installName = @"@executable_path/protocols.metallib";
            id<MTLLibrary> l = [g newLibraryWithSource:@"namespace own { int one(); int one() { return 1; } }" options:o error:&e]; return l == nil ? nil : [g newDynamicLibrary:l error:&e]; },
        @"rates": ^id { MTLRasterizationRateLayerDescriptor *l = [[MTLRasterizationRateLayerDescriptor alloc] initWithSampleCount:MTLSizeMake(4, 4, 0)]; for (int k = 0; k < 4; k++) { l.horizontalSampleStorage[k] = l.verticalSampleStorage[k] = 1; }
            return [g newRasterizationRateMapWithDescriptor:[MTLRasterizationRateMapDescriptor rasterizationRateMapDescriptorWithScreenSize:MTLSizeMake(64, 64, 0) layer:l]]; },
        @"log": ^id { MTLLogStateDescriptor *d = [MTLLogStateDescriptor new]; d.level = MTLLogLevelDebug; d.bufferSize = 4096; return [g newLogStateWithDescriptor:d error:&e]; },
        @"io queue": ^id { return [g newIOCommandQueueWithDescriptor:[MTLIOCommandQueueDescriptor new] error:&e]; },
        @"file": ^id { NSURL *u = place(@"file"); [[NSMutableData dataWithLength:65536] writeToURL:u atomically:NO]; id f = [g newIOFileHandleWithURL:u error:&e]; [NSFileManager.defaultManager removeItemAtURL:u error:nil]; return f; },
        @"io buffer": ^id { return [thing(@"io queue") commandBuffer]; },
        @"tensor": ^id { MTLTensorDescriptor *d = [MTLTensorDescriptor new]; NSInteger n[2] = {4, 4}; d.dimensions = [[MTLTensorExtents alloc] initWithRank:2 values:n]; d.dataType = MTLTensorDataTypeFloat32; d.usage = MTLTensorUsageCompute; return [g newTensorWithDescriptor:d error:&e]; },
        @"views": ^id { MTLResourceViewPoolDescriptor *d = [MTLResourceViewPoolDescriptor new]; d.resourceViewCount = 4; return [g newTextureViewPoolWithDescriptor:d error:&e]; },
        @"compiler": ^id { return [g newCompilerWithDescriptor:[MTL4CompilerDescriptor new] error:&e]; },
        @"argument table": ^id { MTL4ArgumentTableDescriptor *d = [MTL4ArgumentTableDescriptor new]; d.maxBufferBindCount = d.maxTextureBindCount = d.maxSamplerStateBindCount = 4; return [g newArgumentTableWithDescriptor:d error:&e]; },
        @"allocator": ^id { return [g newCommandAllocator]; }, @"queue 4": ^id { return [g newMTL4CommandQueue]; }, @"command buffer 4": ^id { return [g newCommandBuffer]; },
        @"counter heap": ^id { MTL4CounterHeapDescriptor *d = [MTL4CounterHeapDescriptor new]; d.type = MTL4CounterHeapTypeTimestamp; d.count = 4; return [g newCounterHeapWithDescriptor:d error:&e]; },
        @"serializer": ^id { return [g newPipelineDataSetSerializerWithDescriptor:[MTL4PipelineDataSetSerializerDescriptor new]]; },
        @"scope": ^id { return [MTLCaptureManager.sharedCaptureManager newCaptureScopeWithDevice:g]; },
        @"bindings": ^id { MTLComputePipelineReflection *r = nil; [g newComputePipelineStateWithFunction:function(@"add_all") options:MTLPipelineOptionBindingInfo reflection:&r error:&e]; return r.bindings; },
    }[name];
    id made = make != nil ? make() : nil;
    if (made == nil && e != nil) { fprintf(stderr, "no %s: %s\n", name.UTF8String, e.localizedDescription.UTF8String); }
    s_made[name] = made ?: NSNull.null;
    return made;
}

// MARK: a method called with the simplest that it takes

/// What a call answers, in a few words that are the same from run to run
static NSString *worded(NSInvocation *call, const char *type)
{
    while (*type == 'r' || *type == 'V' || *type == 'n' || *type == 'N' || *type == 'o' || *type == 'O') { type++; }
    if (*type == 'v') { return @"done"; }
    if (*type == '@' || *type == '#') {
        __unsafe_unretained id a = nil;
        [call getReturnValue:&a];
        if (a == nil) { return @"nil"; }
        if ([a isKindOfClass:NSString.class]) { return S(@"\"%@\"", a); }
        if ([a isKindOfClass:NSArray.class] || [a isKindOfClass:NSDictionary.class] || [a isKindOfClass:NSSet.class]) { return S(@"%lu of them", (unsigned long)[a count]); }
        return @"an object";
    }
    uint8_t bytes[1024] = {0};
    [call getReturnValue:bytes];
    switch (*type) {
    case 'B': case 'c': return bytes[0] ? @"YES" : @"NO";
    case 'f': { float f; memcpy(&f, bytes, 4); return S(@"%g", f); }
    case 'd': { double f; memcpy(&f, bytes, 8); return S(@"%g", f); }
    case 'I': case 'i': { uint32_t v; memcpy(&v, bytes, 4); return S(@"%u", v); }
    case 'Q': case 'q': case 'L': case 'l': { uint64_t v; memcpy(&v, bytes, 8); return S(@"%llu", v); }
    case '^': case '*': { void *p; memcpy(&p, bytes, 8); return p != NULL ? @"a pointer" : @"NULL"; }
    }
    NSMutableString *said = [NSMutableString string]; // a structure, as numbers of 64 bits
    for (NSUInteger k = 0; k * 8 < call.methodSignature.methodReturnLength && k < 8; k++) { uint64_t v; memcpy(&v, bytes + k * 8, 8); [said appendFormat:@"%s%llu", k ? ", " : "{", v]; }
    return [said stringByAppendingString:@"}"];
}

static union { uint8_t bytes[4096]; __unsafe_unretained id things[8]; MTLRegion region; uint64_t numbers[16]; } s_room[12]; // what pointers point at
static NSError *s_error;
static void *s_slot, *s_gives; // where an error and a reflection are written, both autoreleased
static BOOL s_answered; // by a handler
static dispatch_semaphore_t s_called;

static BOOL has(NSString *in, NSString *word) { return [in rangeOfString:word options:NSCaseInsensitiveSearch].location != NSNotFound; }

/// An object that an argument's type names
static id given(NSString *type, NSString *name, NSString *method, NSString *protocol)
{
    NSString *kind = [[type stringByReplacingOccurrencesOfString:@"id<" withString:@""] componentsSeparatedByString:@">"].firstObject;
    const BOOL second = has(name, @"destination") || has(name, @"toTexture");
    if ([kind isEqual:@"MTLBuffer"]) {
        if (has(name, @"indirect")) { return thing(has(method, @"executeCommands") ? @"asked range" : has(method, @"stageIn") ? @"asked region" : has(method, @"Patches") ? @"asked patches" : has(method, @"dispatch") || has(method, @"Mesh") ? @"asked groups" : @"asked draw"); }
        return thing(has(name, @"index") ? @"indices" : has(name, @"factor") || has(method, @"TessellationFactor") ? @"factors" : second || [method hasPrefix:@"setKernelBuffer"] ? @"other" : @"buffer");
    }
    if ([kind isEqual:@"MTLTexture"]) { return thing(second ? @"other texture" : has(method, @"Mipmaps") ? @"levels" : @"texture"); }
    if ([kind isEqual:@"MTLIndirectCommandBuffer"]) { return thing(has(name, @"destination") ? @"other list" : [protocol isEqual:@"MTLComputeCommandEncoder"] ? @"kernel list" : @"list"); }
    if ([kind isEqual:@"MTLRenderPipelineState"]) { return has(protocol, @"Encoder") && has(method, @"setRender") ? thing(@"draws") : thing(@"draws"); }
    if ([kind isEqual:@"MTLFunction"]) { return function(has(method, @"Handle") ? @"twice" : @"add"); }
    if ([kind isEqual:@"MTLEvent"]) { return thing(@"shared event"); }
    if ([kind isEqual:@"MTLVisibleFunctionTable"]) { return thing(has(method, @"Fragment") ? @"draws' table" : @"table"); }
    if ([kind isEqual:@"MTLDevice"]) { return g; }
    if ([kind isEqual:@"MTLLibrary"]) { return s_library; }
    if ([kind isEqual:@"MTLHeap"]) { return thing(@"heap"); }
    if ([kind isEqual:@"MTLBufferBinding"]) { NSError *e = nil; MTLComputePipelineReflection *r = nil; [g newComputePipelineStateWithFunction:function(@"bagged_small") options:MTLPipelineOptionBindingInfo | MTLPipelineOptionBufferTypeInfo reflection:&r error:&e]; for (id<MTLBinding> b in r.bindings) { if (b.index == 0) { return kept(b); } } return nil; }
    NSString *mine = @{@"MTLSamplerState": @"sampler", @"MTLComputePipelineState": @"adds", @"MTLDepthStencilState": @"depth state", @"MTLFence": @"fence", @"MTLSharedEvent": @"shared event", @"MTLResidencySet": @"set", @"MTLResource": @"buffer",
                       @"MTLAllocation": @"buffer", @"MTLFunctionHandle": @"handle", @"MTLIntersectionFunctionTable": @"crossings", @"MTLAccelerationStructure": @"tree", @"MTLCounterSampleBuffer": @"counter samples", @"MTLIOFileHandle": @"file",
                       @"MTLTensor": @"tensor", @"MTL4ArgumentTable": @"argument table", @"MTL4CounterHeap": @"counter heap", @"MTL4CommandAllocator": @"allocator", @"MTL4CommandBuffer": @"command buffer 4", @"MTLResourceViewPool": @"views",
                       @"MTLDrawable": @"drawable"}[kind];
    if (mine != nil) { return thing(mine); }
    // descriptors, and what else has a class
    kind = [type componentsSeparatedByString:@" "].firstObject;
    if ([kind isEqual:@"NSString"]) { return has(method, @"nstallName") ? @"@rpath/a" : has(name, @"function") || has(method, @"FunctionWithName") ? @"add" : @"a"; }
    if ([kind isEqual:@"NSURL"]) { NSURL *u = place(has(method, @"Library") ? @"lib.metallib" : @"new"); if (has(method, @"IO") || has(method, @"newLibraryWithURL")) { NSURL *l = place(@"there"); [NSFileManager.defaultManager removeItemAtURL:l error:nil]; [NSFileManager.defaultManager copyItemAtPath:@(getenv("PROTOCOLSLIBRARY")) toPath:l.path error:nil]; return l; } return u; }
    if ([kind isEqual:@"NSBundle"]) { return NSBundle.mainBundle; }
    if ([kind isEqual:@"dispatch_data_t"]) { NSData *d = [NSData dataWithContentsOfFile:@(getenv("PROTOCOLSLIBRARY"))]; return kept(dispatch_data_create(d.bytes, d.length, nil, DISPATCH_DATA_DESTRUCTOR_DEFAULT)); }
    if ([kind isEqual:@"MTLTextureDescriptor"]) { MTLTextureDescriptor *d = flat(MTLPixelFormatRGBA8Unorm, 16); if (has(protocol, @"Heap") || has(method, @"Shared")) { d.storageMode = MTLStorageModePrivate; } if (has(method, @"WithBuffer") || [protocol isEqual:@"MTLBuffer"]) { d.usage = MTLTextureUsageShaderRead; } return d; }
    if ([kind isEqual:@"MTLTextureViewDescriptor"]) { MTLTextureViewDescriptor *d = [MTLTextureViewDescriptor new]; d.pixelFormat = MTLPixelFormatRGBA8Unorm; d.textureType = MTLTextureType2D; d.levelRange = NSMakeRange(0, 1); d.sliceRange = NSMakeRange(0, 1); return d; }
    if ([kind isEqual:@"MTLHeapDescriptor"]) { MTLHeapDescriptor *d = [MTLHeapDescriptor new]; d.size = 65536; d.storageMode = MTLStorageModePrivate; return d; }
    if ([kind isEqual:@"MTLRenderPipelineDescriptor"]) { return drawing(@"corners", @"paint", MTLPixelFormatRGBA8Unorm); }
    if ([kind isEqual:@"MTLComputePipelineDescriptor"]) { return counting(@"add"); }
    if ([kind isEqual:@"MTLMeshRenderPipelineDescriptor"]) { return meshing(); }
    if ([kind isEqual:@"MTLTileRenderPipelineDescriptor"]) { return tiling(); }
    if ([kind isEqual:@"MTLRenderPassDescriptor"]) { return passInto(thing(@"texture")); }
    if ([kind isEqual:@"MTLIndirectCommandBufferDescriptor"]) { MTLIndirectCommandBufferDescriptor *d = [MTLIndirectCommandBufferDescriptor new]; d.commandTypes = MTLIndirectCommandTypeDraw; return d; }
    if ([kind isEqual:@"MTLCounterSampleBufferDescriptor"]) { MTLCounterSampleBufferDescriptor *d = [MTLCounterSampleBufferDescriptor new]; d.counterSet = g.counterSets.firstObject; d.sampleCount = 2; d.storageMode = MTLStorageModeShared; return d; }
    if ([kind isEqual:@"MTLRasterizationRateMapDescriptor"]) { float one[2] = {1, 1}; return [MTLRasterizationRateMapDescriptor rasterizationRateMapDescriptorWithScreenSize:MTLSizeMake(64, 64, 0) layer:[[MTLRasterizationRateLayerDescriptor alloc] initWithSampleCount:MTLSizeMake(2, 2, 0) horizontal:one vertical:one]]; }
    if ([kind isEqual:@"MTLFunctionDescriptor"] || [kind isEqual:@"MTLIntersectionFunctionDescriptor"]) { MTLFunctionDescriptor *d = [NSClassFromString(kind) new]; d.name = @"add"; return d; }
    if ([kind isEqual:@"MTLStitchedLibraryDescriptor"]) { MTLStitchedLibraryDescriptor *d = [MTLStitchedLibraryDescriptor new]; return d; }
    if ([kind isEqual:@"MTLTensorDescriptor"]) { MTLTensorDescriptor *d = [MTLTensorDescriptor new]; NSInteger n[2] = {4, 4}, s[2] = {1, 4}; d.dimensions = [[MTLTensorExtents alloc] initWithRank:2 values:n]; if ([protocol isEqual:@"MTLBuffer"]) { d.strides = [[MTLTensorExtents alloc] initWithRank:2 values:s]; } d.dataType = MTLTensorDataTypeFloat32; d.usage = MTLTensorUsageCompute; return d; }
    if ([kind isEqual:@"MTLTensorExtents"]) { NSInteger n[2] = {has(name, @"origin") ? 0 : 1, has(name, @"origin") ? 0 : has(name, @"strides") ? 4 : 1}; return [[MTLTensorExtents alloc] initWithRank:2 values:n]; }
    if ([kind isEqual:@"MTLSharedTextureHandle"]) { MTLTextureDescriptor *d = flat(MTLPixelFormatRGBA8Unorm, 16); d.storageMode = MTLStorageModePrivate; return [kept([g newSharedTextureWithDescriptor:d]) newSharedTextureHandle]; }
    if ([kind isEqual:@"MTLSharedEventHandle"]) { return [thing(@"shared event") newSharedEventHandle]; }
    if ([kind isEqual:@"MTLSharedEventListener"]) { return [[MTLSharedEventListener alloc] initWithDispatchQueue:dispatch_get_global_queue(0, 0)]; }
    if ([kind isEqual:@"MTLArgumentDescriptor"] || [type hasPrefix:@"NSArray<MTLArgumentDescriptor"]) { MTLArgumentDescriptor *a = [MTLArgumentDescriptor argumentDescriptor]; a.dataType = MTLDataTypePointer; a.index = 0; return @[a]; }
    if ([type hasPrefix:@"NSArray<id<MTLFunction>"]) { MTLBinaryArchiveDescriptor *x = nil; (void)x; MTLFunctionDescriptor *d = [MTLFunctionDescriptor functionDescriptor]; d.name = @"thrice"; d.options = MTLFunctionOptionCompileToBinary; NSError *e = nil; id f = [s_library newFunctionWithDescriptor:d error:&e]; if (f == nil) { fprintf(stderr, "no binary function: %s\n", e.localizedDescription.UTF8String); } return f != nil ? @[f] : @[]; }
    if ([kind isEqual:@"MTLRenderPipelineFunctionsDescriptor"]) { MTLRenderPipelineFunctionsDescriptor *d = [MTLRenderPipelineFunctionsDescriptor new]; d.fragmentAdditionalBinaryFunctions = given(@"NSArray<id<MTLFunction>> *", name, method, protocol); return d; }
    if ([kind isEqual:@"MTLVisibleFunctionTableDescriptor"]) { MTLVisibleFunctionTableDescriptor *d = [MTLVisibleFunctionTableDescriptor new]; d.functionCount = 2; return d; }
    if ([kind isEqual:@"MTLResourceViewPoolDescriptor"]) { MTLResourceViewPoolDescriptor *d = [MTLResourceViewPoolDescriptor new]; d.resourceViewCount = 2; return d; }
    if ([kind isEqual:@"MTL4ArgumentTableDescriptor"]) { MTL4ArgumentTableDescriptor *d = [MTL4ArgumentTableDescriptor new]; d.maxBufferBindCount = 2; return d; }
    if ([kind isEqual:@"MTL4CounterHeapDescriptor"]) { MTL4CounterHeapDescriptor *d = [MTL4CounterHeapDescriptor new]; d.type = MTL4CounterHeapTypeTimestamp; d.count = 2; return d; }
    if ([kind isEqual:@"MTLLogicalToPhysicalColorAttachmentMap"]) { MTLLogicalToPhysicalColorAttachmentMap *m = [MTLLogicalToPhysicalColorAttachmentMap new]; return m; }
    Class c = NSClassFromString(kind);
    return c != nil ? [c new] : nil;
}

/// The number that an enumeration's type or an argument's name asks for
static uint64_t numberFor(NSString *type, NSString *name, NSString *method, NSString *protocol)
{
    if (has(method, @"NoCopy") && [name isEqual:@"length"]) { return 16384; }
    NSDictionary *kinds = @{@"MTLPixelFormat": @(MTLPixelFormatRGBA8Unorm), @"MTLTextureType": @(MTLTextureType2D), @"MTLStoreAction": @(MTLStoreActionStore), @"MTLPrimitiveType": @(MTLPrimitiveTypeTriangle), @"MTLIndexType": @0, @"MTLPurgeableState": @(MTLPurgeableStateKeepCurrent),
                            @"MTLResourceUsage": @(MTLResourceUsageRead), @"MTLBarrierScope": @(MTLBarrierScopeBuffers), @"MTLGPUFamily": @(MTLGPUFamilyCommon1), @"MTLFeatureSet": @10000, @"MTLDataType": @(MTLDataTypeUInt), @"MTLSparsePageSize": @(MTLSparsePageSize16),
                            @"MTLIOCompressionMethod": @(MTLIOCompressionMethodLZ4), @"MTLResourceOptions": @([protocol isEqual:@"MTLHeap"] || has(method, @"placementSparse") ? MTLResourceStorageModePrivate : 0), @"MTLStages": @(MTLStageDispatch), @"MTLVisibilityResultMode": @(MTLVisibilityResultModeCounting)};
    if (kinds[type] != nil) { return [kinds[type] unsignedLongLongValue]; }
    if ([type isEqual:@"MTLRenderStages"]) { return has(name, @"before") || has(method, @"functionHandle") || has(method, @"Table") ? MTLRenderStageFragment : MTLRenderStageVertex; }
    if (![type isEqual:@"NSUInteger"] && ![type isEqual:@"const NSUInteger"] && ![type isEqual:@"uint64_t"] && ![type isEqual:@"NSInteger"] && ![type isEqual:@"BOOL"] && ![type isEqual:@"uint32_t"] && ![type isEqual:@"uint8_t"]) { return 0; }
    if (has(name, @"vertexCount") || has(name, @"indexCount")) { return 3; }
    if (has(name, @"bytesPerImage")) { return 4096; }
    if (has(name, @"bytesPerRow")) { return 256; }
    if (has(name, @"offset") || has(name, @"slice") == (has(name, @"count") == NO && has(name, @"slice"))) { if (has(name, @"offset") || has(name, @"slice")) { return 0; } }
    if (has(name, @"stride")) { return has(name, @"instance") ? 0 : 16; }
    if (has(name, @"width") || has(name, @"height")) { return 16; }
    if (has(name, @"alignment")) { return 256; }
    if (has(name, @"maxCommandBufferCount")) { return 8; }
    if (has(name, @"length") || has(name, @"size")) { return has(method, @"Buffer") && !has(method, @"Bytes:") ? 1024 : 16; }
    if (has(name, @"count")) { return 1; }
    return 0;
}

/// The call's arguments. NO, with the reason in the log, for one that nobody here has
static BOOL fill(NSInvocation *call, NSString *method, NSString *protocol, NSString *takes)
{
    NSUInteger n = 2;
    for (NSString *one in takes.length > 0 ? [takes componentsSeparatedByString:@";"] : @[]) {
        NSArray<NSString *> *two = [one componentsSeparatedByString:@"|"];
        NSString *type = two[0], *name = two[1];
        const char *code = [call.methodSignature getArgumentTypeAtIndex:n];
        while (strchr("rVnNoO", *code) != NULL) { code++; }
        typeof(s_room[0]) *room = &s_room[n];
        const BOOL array = [type hasSuffix:@"[]"];
        if ([type hasPrefix:@"NSError"]) { void **p = &s_slot; [call setArgument:&p atIndex:n];
        } else if ([type hasPrefix:@"MTLAutoreleased"]) { void **p = &s_gives; [call setArgument:&p atIndex:n];
        } else if (code[0] == '@' && code[1] == '?') {
            id block = has(type, @"IOCommandBuffer") || has(type, @"CommandBufferHandler") || has(type, @"PresentedHandler") ? (id)^(id a) { dispatch_semaphore_signal(s_called); } :
                has(type, @"deallocator") || has(type, @"void *pointer") ? (id)^(void *p, NSUInteger l) { } : has(type, @"NotificationBlock") ? (id)^(id a, uint64_t v) { dispatch_semaphore_signal(s_called); } :
                has(type, @"subSystem") ? (id)^(NSString *a, NSString *b, MTLLogLevel l, NSString *m) { } :
                has(type, @"Reflection") ? (id)^(id a, id r, NSError *e) { s_answered = a != nil; s_error = e; if (a == nil) { fprintf(stderr, "handler: %s\n", e.localizedDescription.UTF8String); } dispatch_semaphore_signal(s_called); } :
                (id)^(id a, NSError *e) { s_answered = a != nil; s_error = e; if (a == nil) { fprintf(stderr, "handler: %s\n", e.localizedDescription.UTF8String); } dispatch_semaphore_signal(s_called); };
            block = kept([block copy]); __unsafe_unretained id p = block; [call setArgument:&p atIndex:n];
        } else if (code[0] == '@' || code[0] == '#') {
            id o = kept(given(type, name, method, protocol)); __unsafe_unretained id p = o;
            if (o == nil) { fprintf(stderr, "there is no %s to give\n", type.UTF8String); return NO; }
            [call setArgument:&p atIndex:n];
        } else if ([type isEqual:@"IOSurfaceRef"]) {
            IOSurfaceRef s = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @16, (id)kIOSurfaceHeight: @16, (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA')}); [call setArgument:&s atIndex:n];
        } else if (*code == '^' || *code == '*' || *code == '[') {
            memset(room, 0, sizeof *room);
            if (array && [type hasPrefix:@"id<"]) {
                id o = kept(given([[type componentsSeparatedByString:@">"].firstObject stringByAppendingString:@">"], name, method, protocol));
                if (o == nil) { fprintf(stderr, "there is no %s to give\n", type.UTF8String); return NO; }
                room->things[0] = o;
            } else if (has(type, @"MTLRegion")) { room->region = MTLRegionMake2D(0, 0, 16, 16);
            } else if (has(type, @"MTLViewport")) { *(MTLViewport *)room = (MTLViewport){0, 0, 16, 16, 0, 1};
            } else if (has(type, @"MTLScissorRect")) { *(MTLScissorRect *)room = (MTLScissorRect){0, 0, 16, 16};
            } else if (has(name, @"stride")) { room->numbers[0] = 16;
            }
            void *p = has(method, @"NoCopy") ? mmap(NULL, 16384, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0) : room;
            [call setArgument:&p atIndex:n];
        } else if (*code == '{') {
            NSUInteger bytes = 0; NSGetSizeAndAlignment(code, &bytes, NULL);
            uint8_t whole[512] = {0};
            if ([method isEqual:@"dispatchThreadsPerTile:"]) { MTLSize s = MTLSizeMake(32, 32, 1); memcpy(whole, &s, sizeof s);
            } else if (has(type, @"MTLSize")) { const BOOL big = has(name, @"sourceSize") || [name isEqual:@"size"]; MTLSize s = big ? MTLSizeMake(16, 16, 1) : has(name, @"tileSize") ? MTLSizeMake(32, 32, 1) : MTLSizeMake(1, 1, 1); memcpy(whole, &s, sizeof s);
            } else if (has(type, @"MTLRegion")) { MTLRegion r = has(method, @"StageIn") ? MTLRegionMake1D(0, 1) : MTLRegionMake2D(0, 0, 16, 16); memcpy(whole, &r, sizeof r);
            } else if (has(type, @"NSRange")) { NSRange r = NSMakeRange(0, has(method, @"fillBuffer") || has(method, @"addDebugMarker") ? 16 : 1); memcpy(whole, &r, sizeof r);
            } else if (has(type, @"MTLViewport")) { MTLViewport v = {0, 0, 16, 16, 0, 1}; memcpy(whole, &v, sizeof v);
            } else if (has(type, @"MTLScissorRect")) { MTLScissorRect v = {0, 0, 16, 16}; memcpy(whole, &v, sizeof v);
            } else if (has(type, @"MTLTextureSwizzleChannels")) { MTLTextureSwizzleChannels v = MTLTextureSwizzleChannelsDefault; memcpy(whole, &v, sizeof v);
            } else if (has(type, @"MTL4BufferRange")) { MTL4BufferRange v = {[thing(@"buffer") gpuAddress], 1024}; memcpy(whole, &v, sizeof v); }
            [call setArgument:whole atIndex:n];
        } else if (*code == 'f') { float f = has(name, @"min") ? 0 : 1; [call setArgument:&f atIndex:n];
        } else if (*code == 'd') { double f = 0; [call setArgument:&f atIndex:n];
        } else { uint64_t v = [type isEqual:@"MTLGPUAddress"] ? [thing(@"buffer") gpuAddress] : numberFor(type, name, method, protocol); [call setArgument:&v atIndex:n]; }
        n++;
    }
    return YES;
}

/// How a command buffer ended
static NSString *ended(id<MTLCommandBuffer> c)
{
    [c commit];
    [c waitUntilCompleted];
    return c.status == MTLCommandBufferStatusCompleted ? @"completed" : S(@"FAILED: %@", c.error.localizedDescription);
}

/// Whether the simplest draw or dispatch that went with a call is there: every pixel of the texture that is drawn into, or one more in the number that the kernel counts
static void forget(void) { if (!s_real) { uint8_t none[1024] = {0}; [thing(@"texture") replaceRegion:MTLRegionMake2D(0, 0, 16, 16) mipmapLevel:0 withBytes:none bytesPerRow:64]; memset([(id<MTLBuffer>)thing(@"other") contents], 0, 1024); } }
static NSString *seen(BOOL draws)
{
    if (!draws) { return *(uint32_t *)[(id<MTLBuffer>)thing(@"other") contents] == 1 ? @", counted" : @", NOTHING COUNTED"; }
    uint8_t pixels[1024] = {0};
    [thing(@"texture") getBytes:pixels bytesPerRow:64 fromRegion:MTLRegionMake2D(0, 0, 16, 16) mipmapLevel:0];
    NSUInteger there = 0;
    for (int k = 0; k < 256; k++) { there += pixels[4 * k] != 0; }
    return there == 256 ? @", drawn" : S(@", %lu OF 256 PIXELS DRAWN", (unsigned long)there);
}

/// The object that a protocol's methods are asked of, made for one call where it is used up by it
static id receiver(NSString *protocol, NSString *method, id<MTLCommandBuffer> *buffer, void (^*after)(id))
{
    *after = nil;
    if ([protocol isEqual:@"MTLDevice"]) { return g; }
    if ([protocol isEqual:@"MTLCommandBuffer"]) { return *buffer = kept(thing(@"command buffer")); }
    if ([@[@"MTLCommandEncoder", @"MTLRenderCommandEncoder", @"MTLParallelRenderCommandEncoder", @"MTLComputeCommandEncoder", @"MTLBlitCommandEncoder", @"MTLResourceStateCommandEncoder", @"MTLAccelerationStructureCommandEncoder"] containsObject:protocol]) {
        id<MTLCommandBuffer> c = *buffer = kept(thing(@"command buffer"));
        if ([protocol isEqual:@"MTLBlitCommandEncoder"] || [protocol isEqual:@"MTLCommandEncoder"]) { return kept([c blitCommandEncoder]); }
        if ([protocol isEqual:@"MTLResourceStateCommandEncoder"]) { return kept([c resourceStateCommandEncoder]); }
        if ([protocol isEqual:@"MTLAccelerationStructureCommandEncoder"]) { return s_real ? nil : kept([c accelerationStructureCommandEncoder]); }
        if ([protocol isEqual:@"MTLComputeCommandEncoder"]) {
            id<MTLComputeCommandEncoder> e = kept([c computeCommandEncoder]);
            const BOOL sets = [method hasPrefix:@"setBuffer"] || [method hasPrefix:@"setBytes"] || [method hasPrefix:@"setTexture"] || [method hasPrefix:@"setSampler"] || [method hasPrefix:@"setThreadgroup"], table = has(method, @"VisibleFunctionTable");
            [e setComputePipelineState:thing(sets ? @"adds all" : @"adds")];
            [e setBuffer:thing(@"other") offset:0 atIndex:0]; [e setTexture:thing(@"texture") atIndex:0]; [e setSamplerState:thing(@"sampler") atIndex:0];
            if (sets) { [e setThreadgroupMemoryLength:16 atIndex:0]; }
            if (has(method, @"executeCommands")) { id<MTLIndirectComputeCommand> l = [thing(@"kernel list") indirectComputeCommandAtIndex:0]; [l setComputePipelineState:thing(@"adds")]; [l setKernelBuffer:thing(@"other") offset:0 atIndex:0]; [l concurrentDispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)]; }
            if (has(method, @"StageIn")) { MTLComputePipelineDescriptor *d = counting(@"staged_count"); d.stageInputDescriptor = [MTLStageInputOutputDescriptor stageInputOutputDescriptor]; d.stageInputDescriptor.attributes[0].format = MTLAttributeFormatFloat4; d.stageInputDescriptor.layouts[0].stride = 16; d.stageInputDescriptor.layouts[0].stepFunction = MTLStepFunctionThreadPositionInGridX; [e setComputePipelineState:counted(d)]; [e setBuffer:thing(@"other") offset:0 atIndex:1]; }
            if (![method hasPrefix:@"dispatch"] && ![method hasPrefix:@"execute"]) { *after = ^(id<MTLComputeCommandEncoder> x) { if (table) { [x setComputePipelineState:thing(@"tabled")]; [thing(@"table") setFunction:thing(@"handle") atIndex:0]; [x setVisibleFunctionTable:thing(@"table") atBufferIndex:1]; } if (![method hasPrefix:@"setBytes"]) { [x setBuffer:thing(@"other") offset:0 atIndex:0]; } [x dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)]; }; }
            return e;
        }
        MTLRenderPassDescriptor *p = passInto(thing(@"texture"));
        if (has(method, @"StoreAction")) { p.colorAttachments[0].storeAction = MTLStoreActionUnknown; if (has(method, @"Depth") || has(method, @"Stencil")) { p.colorAttachments[0].storeAction = MTLStoreActionStore; id<MTLTexture> t = kept([g newTextureWithDescriptor:({ MTLTextureDescriptor *d = flat(MTLPixelFormatDepth32Float_Stencil8, 16); d.usage = MTLTextureUsageRenderTarget; d.storageMode = MTLStorageModePrivate; d; })]); p.depthAttachment.texture = p.stencilAttachment.texture = t; if (has(method, @"Depth")) { p.depthAttachment.storeAction = MTLStoreActionUnknown; } else { p.stencilAttachment.storeAction = MTLStoreActionUnknown; } } }
        const BOOL options = has(method, @"StoreActionOptions");
        void (^stores)(id) = ^(id x) { if (options) { if (has(method, @"Color")) { [x setColorStoreAction:MTLStoreActionStore atIndex:0]; } else if (has(method, @"Depth")) { [x setDepthStoreAction:MTLStoreActionStore]; } else { [x setStencilStoreAction:MTLStoreActionStore]; } } };
        if (has(method, @"setVisibility")) { p.visibilityResultBuffer = thing(@"other"); }
        if ([protocol isEqual:@"MTLParallelRenderCommandEncoder"]) { id e = kept([c parallelRenderCommandEncoderWithDescriptor:p]); if (![method isEqual:@"renderCommandEncoder"]) { [kept([e renderCommandEncoder]) endEncoding]; } *after = stores; return e; }
        const BOOL meshes = has(method, @"Mesh") || has(method, @"Object"), patches = has(method, @"Patches") || has(method, @"Tessellation"), tiles = has(method, @"Tile"), indexed = has(method, @"IndexedPatches"), depth = has(method, @"Depth") || has(method, @"Stencil");
        id<MTLRenderCommandEncoder> e = kept([c renderCommandEncoderWithDescriptor:p]);
        id state = nil;
        if (depth && has(method, @"StoreAction")) { MTLRenderPipelineDescriptor *d = drawing(@"corners", @"paint", MTLPixelFormatRGBA8Unorm); d.depthAttachmentPixelFormat = d.stencilAttachmentPixelFormat = MTLPixelFormatDepth32Float_Stencil8; state = drawn(d); }
        else { state = thing(meshes ? @"meshes" : indexed ? @"indexed patches" : patches ? @"patches" : tiles ? @"tiles" : has(method, @"Texture") || has(method, @"Sampler") || has(method, @"Buffer") || has(method, @"Bytes") ? @"draws all" : @"draws"); }
        if (state == nil) { fprintf(stderr, "there is no pipeline for it\n"); return e; }
        [e setRenderPipelineState:state];
        [e setVertexBuffer:thing(@"buffer") offset:0 atIndex:0]; [e setFragmentBuffer:thing(@"buffer") offset:0 atIndex:0];
        [e setVertexTexture:thing(@"other texture") atIndex:0]; [e setFragmentTexture:thing(@"other texture") atIndex:0]; [e setVertexSamplerState:thing(@"sampler") atIndex:0]; [e setFragmentSamplerState:thing(@"sampler") atIndex:0];
        if (patches && !has(method, @"setTess")) { [e setTessellationFactorBuffer:thing(@"factors") offset:0 instanceStride:0]; }
        if (has(method, @"executeCommands")) { id<MTLIndirectRenderCommand> l = [thing(@"list") indirectRenderCommandAtIndex:0]; [l setRenderPipelineState:thing(@"draws")]; [l drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:1 baseInstance:0]; }
        const BOOL draws = [method hasPrefix:@"draw"] || [method hasPrefix:@"dispatch"] || [method hasPrefix:@"execute"];
        if (!draws) { *after = ^(id<MTLRenderCommandEncoder> x) { stores(x); if (meshes) { [x drawMeshThreadgroups:MTLSizeMake(1, 1, 1) threadsPerObjectThreadgroup:MTLSizeMake(1, 1, 1) threadsPerMeshThreadgroup:MTLSizeMake(1, 1, 1)]; } else if (tiles) { [x dispatchThreadsPerTile:MTLSizeMake(x.tileWidth, x.tileHeight, 1)]; }
            else if (patches) { if (!has(method, @"FactorBuffer")) { [x setTessellationFactorBuffer:thing(@"factors") offset:0 instanceStride:0]; } [x drawPatches:3 patchStart:0 patchCount:1 patchIndexBuffer:nil patchIndexBufferOffset:0 instanceCount:1 baseInstance:0]; } else { [x drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3]; } }; }
        return e;
    }
    if ([protocol isEqual:@"MTLIndirectRenderCommand"]) {
        const BOOL meshes = has(method, @"Mesh") || has(method, @"Object"), patches = has(method, @"Patches");
        NSString *list = meshes ? @"mesh list" : patches ? @"patch list" : [@[@"setDepthStencilState:", @"setDepthBias:slopeScale:clamp:", @"setDepthClipMode:", @"setCullMode:", @"setFrontFacingWinding:", @"setTriangleFillMode:"] containsObject:method] ? @"own list" : @"list";
        id<MTLIndirectRenderCommand> l = [thing(list) indirectRenderCommandAtIndex:0];
        if (l == nil) { return nil; }
        MTLRenderPipelineDescriptor *pd = has(method, @"Indexed") ? nil : patching(@"patches"); pd.supportIndirectCommandBuffers = YES; MTLMeshRenderPipelineDescriptor *md = meshing(); md.supportIndirectCommandBuffers = YES;
        id state = meshes ? kept([g newRenderPipelineStateWithMeshDescriptor:md options:0 reflection:nil error:nil]) : patches && pd != nil ? drawn(pd) : patches ? drawn(({ MTLRenderPipelineDescriptor *d = patching(@"patches"); d.supportIndirectCommandBuffers = YES; d.tessellationControlPointIndexType = MTLTessellationControlPointIndexTypeUInt16; d; })) : thing(@"draws");
        [l setRenderPipelineState:state]; if (patches) { [l setVertexBuffer:thing(@"buffer") offset:0 atIndex:0]; }
        if (!s_real) { *buffer = kept(thing(@"command buffer")); }
        *after = ^(id<MTLIndirectRenderCommand> x) { if (![method hasPrefix:@"draw"]) { if ([method isEqual:@"reset"]) { [x setRenderPipelineState:state]; } if (meshes) { [x drawMeshThreadgroups:MTLSizeMake(1, 1, 1) threadsPerObjectThreadgroup:MTLSizeMake(1, 1, 1) threadsPerMeshThreadgroup:MTLSizeMake(1, 1, 1)]; } else { [x drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:1 baseInstance:0]; } }
            if (!s_real) { id<MTLRenderCommandEncoder> e = [s_made[@"command buffer"] renderCommandEncoderWithDescriptor:passInto(thing(@"texture"))]; [e useResource:thing(@"buffer") usage:MTLResourceUsageRead stages:MTLRenderStageVertex]; [e executeCommandsInBuffer:thing(list) withRange:NSMakeRange(0, 1)]; [e endEncoding]; } };
        return kept(l);
    }
    if ([protocol isEqual:@"MTLIndirectComputeCommand"]) {
        id<MTLIndirectComputeCommand> l = [thing(@"kernel list") indirectComputeCommandAtIndex:0];
        [l setComputePipelineState:thing(@"adds")]; [l setKernelBuffer:thing(@"other") offset:0 atIndex:0];
        if (!s_real) { *buffer = kept(thing(@"command buffer")); }
        *after = ^(id<MTLIndirectComputeCommand> x) { if (![method hasPrefix:@"concurrent"]) { if ([method isEqual:@"reset"]) { [x setComputePipelineState:thing(@"adds")]; [x setKernelBuffer:thing(@"other") offset:0 atIndex:0]; } [x concurrentDispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)]; }
            if (!s_real) { id<MTLComputeCommandEncoder> e = [s_made[@"command buffer"] computeCommandEncoder]; [e useResource:thing(@"other") usage:MTLResourceUsageRead | MTLResourceUsageWrite]; [e executeCommandsInBuffer:thing(@"kernel list") withRange:NSMakeRange(0, 1)]; [e endEncoding]; } };
        return kept(l);
    }
    if ([protocol isEqual:@"MTLRenderPipelineState"]) { return thing(has(method, @"Table") || has(method, @"Handle") || has(method, @"Binary") ? @"draws tabled" : @"draws"); }
    if ([protocol isEqual:@"MTLComputePipelineState"]) { return thing(has(method, @"Table") || has(method, @"Handle") || has(method, @"Binary") ? @"tabled" : @"adds"); }
    if ([protocol isEqual:@"MTLHeap"]) { return thing(has(method, @"offset:") ? @"placing heap" : @"heap"); }
    if ([protocol isEqual:@"MTLResource"]) { return thing(has(method, @"liasable") || has(method, @"heap") ? @"heap buffer" : @"buffer") ?: kept([thing(@"heap") newBufferWithLength:1024 options:MTLResourceStorageModePrivate]); }
    if ([protocol isEqual:@"MTLLibrary"]) { return s_library; }
    if ([protocol isEqual:@"MTLFunction"]) { return function(@"bagged"); }
    if ([protocol isEqual:@"MTLCounterSet"]) { return kept(g.counterSets.firstObject); }
    if ([protocol isEqual:@"MTLCounter"]) { return kept([g.counterSets.firstObject counters].firstObject); }
    if ([protocol hasSuffix:@"Binding"]) { for (id<MTLBinding> b in thing(@"bindings")) { if ([b conformsToProtocol:NSProtocolFromString(protocol)]) { return b; } } return nil; }
    if ([protocol isEqual:@"MTLArgumentEncoder"]) { return thing(@"arguments"); }
    if ([protocol isEqual:@"MTLDrawable"]) { return thing(@"drawable"); }
    if ([protocol isEqual:@"MTLResourceViewPool"]) { return thing(@"views"); }
    if ([protocol isEqual:@"MTL4CompilerTask"]) { return nil; }
    NSString *mine = @{@"MTLAllocation": @"buffer", @"MTLBuffer": @"buffer", @"MTLTexture": @"texture", @"MTLSamplerState": @"sampler", @"MTLDepthStencilState": @"depth state", @"MTLFence": @"fence", @"MTLEvent": @"event", @"MTLSharedEvent": @"shared event", @"MTLCommandQueue": @"queue",
                       @"MTLResidencySet": @"set", @"MTLIndirectCommandBuffer": has(method, @"Compute") ? @"kernel list" : @"list", @"MTLCounterSampleBuffer": @"counter samples", @"MTLBinaryArchive": @"archive", @"MTLDynamicLibrary": @"dynamic", @"MTLRasterizationRateMap": @"rates",
                       @"MTLLogState": @"log", @"MTLIOCommandQueue": @"io queue", @"MTLIOFileHandle": @"file", @"MTLIOCommandBuffer": @"io buffer", @"MTLTensor": @"tensor", @"MTLTextureViewPool": @"views", @"MTLFunctionHandle": @"handle", @"MTLVisibleFunctionTable": @"table",
                       @"MTLIntersectionFunctionTable": @"crossings", @"MTLAccelerationStructure": @"tree", @"MTLCaptureScope": @"scope", @"MTL4Compiler": @"compiler", @"MTL4ArgumentTable": @"argument table", @"MTL4CommandAllocator": @"allocator", @"MTL4CommandQueue": @"queue 4",
                       @"MTL4CommandBuffer": @"command buffer 4", @"MTL4CounterHeap": @"counter heap", @"MTL4PipelineDataSetSerializer": @"serializer"}[protocol];
    return mine != nil ? thing(mine) : nil;
}

/// Whose the method is, and whether there is anything in it
static NSString *whose(id object, SEL selector)
{
    if (![object respondsToSelector:selector]) { return @"nobody"; }
    Method m = class_getInstanceMethod(object_getClass(object), selector);
    if (m == NULL) { return @"forwarded"; }
    Class owner = object_getClass(object);
    for (Class c = owner; c != Nil && class_getInstanceMethod(c, selector) == m; c = class_getSuperclass(c)) { owner = c; }
    const uint32_t *code = (const uint32_t *)(const void *)method_getImplementation(m);
    Dl_info info = {0};
    dladdr(code, &info);
    const char *image = info.dli_fname != NULL ? strrchr(info.dli_fname, '/') : NULL;
    image = image != NULL ? image + 1 : "?";
    if (code[0] == 0xd503245f || code[0] == 0xd503233f || code[0] == 0xd503237f) { code++; } // bti c, paciasp, pacibsp
    const BOOL empty = code[0] == 0xd65f03c0 || ((code[0] & 0xffe0001f) == 0x52800000 || (code[0] & 0xffe0001f) == 0xd2800000 ? code[1] == 0xd65f03c0 : NO);
    return S(@"%@%s", strncmp(image, "BroadcomV3D71", 13) == 0 ? @"ours" : S(@"%s %s", image, class_getName(owner)), empty ? ", empty" : "");
}

static NSString *member(const struct Member *m)
{
    NSString *protocol = @(m->protocol), *method = @(m->selector);
    const BOOL rays = has(method, @"accelerationStructure") || has(method, @"ntersection") || has(protocol, @"ntersection") || has(protocol, @"AccelerationStructure") || has(protocol, @"MachineLearning");
    if (s_real && rays) { return @"not asked\tnot on this Mac's GPU"; }
    id<MTLCommandBuffer> c = nil;
    void (^after)(id) = nil;
    const BOOL draws = [protocol isEqual:@"MTLRenderCommandEncoder"] || [protocol isEqual:@"MTLIndirectRenderCommand"], counts = [protocol isEqual:@"MTLComputeCommandEncoder"] || [protocol isEqual:@"MTLIndirectComputeCommand"];
    if (draws || counts) { forget(); }
    const BOOL own = has(method, @"setBytes") || m->property == 1; // the kernel's number is in the bytes then, and nothing is run for a property
    id object = receiver(protocol, method, &c, &after);
    if (object == nil) { return @"no object\t"; }
    SEL selector = sel_registerName(m->selector);
    NSString *who = whose(object, selector);
    if ([who isEqual:@"nobody"]) { return @"nobody\t"; }
    const BOOL encodes = [object conformsToProtocol:@protocol(MTLCommandEncoder)];
    if (s_real && [protocol hasPrefix:@"MTL4"] && m->property != 1) { return S(@"%@\tnot called on this Mac's GPU", who); }
    if (s_real && encodes && m->property != 1) { [object endEncoding]; ended(c); return S(@"%@\tnot called on this Mac's GPU", who); } // (committed, or the queue is full at 64)
    // what waits for something that nobody does
    if ([method isEqual:@"waitUntilCompleted"] || [method isEqual:@"waitUntilScheduled"]) { [object commit]; }
    if ([method isEqual:@"popDebugGroup"]) { [object pushDebugGroup:@"a"]; }
    if ([method isEqual:@"endScope"]) { [object beginScope]; }
    if ([protocol isEqual:@"MTLIOCommandBuffer"] && ![method hasPrefix:@"commit"] && ![method isEqual:@"enqueue"] && s_real && ![object isKindOfClass:NSObject.class]) { return who; }
    if ([method hasPrefix:@"resolveCounter"] && !s_real) { }
    NSInvocation *call = [NSInvocation invocationWithMethodSignature:[object methodSignatureForSelector:selector]];
    call.selector = selector;
    NSString *said;
    if (m->property == 2) { // a property is set to what it says
        NSArray<NSString *> *two = [@(m->takes) componentsSeparatedByString:@"|"];
        if ([two[0] hasPrefix:@"NSString"]) { [object setValue:@"a name" forKey:two[1]]; said = [[object valueForKey:two[1]] isEqual:@"a name"] ? @"kept" : S(@"NOT KEPT: %@", [object valueForKey:two[1]]); }
        else { id was = [object valueForKey:two[1]]; [object setValue:was forKey:two[1]]; said = @"set"; }
    } else {
        s_error = nil; s_slot = NULL;
        s_called = dispatch_semaphore_create(0);
        const BOOL sure = fill(call, method, protocol, @(m->takes));
        if (!sure) { if (encodes) { [object endEncoding]; } return S(@"%@\tnot called", who); }
        @try { [call invokeWithTarget:object]; } @catch (NSException *x) { return S(@"%@\tEXCEPTION: %@", who, x.reason); }
        said = worded(call, call.methodSignature.methodReturnType);
        if (has(method, @"completionHandler:")) { said = dispatch_semaphore_wait(s_called, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC)) != 0 ? @"THE HANDLER IS NOT CALLED" : s_answered ? @"the handler has it" : @"nil"; }
        if (s_slot != NULL) { s_error = (__bridge NSError *)s_slot; }
        if (s_error != nil) { said = [said stringByAppendingFormat:@", error: %@", s_error.localizedDescription]; }
        else if ([said isEqual:@"nil"] && has(@(m->takes), @"NSError")) { said = @"nil WITHOUT AN ERROR"; }
        if (*call.methodSignature.methodReturnType == '@' && call.methodSignature.methodReturnLength == 8 && [method hasSuffix:@"CommandEncoder"]) { __unsafe_unretained id a = nil; [call getReturnValue:&a]; [a endEncoding]; }
        else if (has(method, @"CommandEncoderWith")) { __unsafe_unretained id a = nil; [call getReturnValue:&a]; [a endEncoding]; }
    }
    if (after != nil) { after(object); }
    if ([method hasPrefix:@"pushDebugGroup"]) { [object popDebugGroup]; }
    if (encodes && ![method isEqual:@"endEncoding"]) { [object endEncoding]; }
    if ([protocol isEqual:@"MTLIOCommandBuffer"] && ![method isEqual:@"waitUntilCompleted"]) { id<MTLIOCommandBuffer> io = object; if (![method isEqual:@"commit"]) { [io commit]; } [io waitUntilCompleted]; said = [said stringByAppendingFormat:@", io %@", io.status == MTLIOStatusComplete ? @"completed" : S(@"status %ld: %@", (long)io.status, io.error.localizedDescription)]; }
    if (c != nil) {
        if ([method isEqual:@"commit"] || [method isEqual:@"waitUntilCompleted"] || [method isEqual:@"waitUntilScheduled"]) { [c waitUntilCompleted]; said = [said stringByAppendingFormat:@", %@", c.status == MTLCommandBufferStatusCompleted ? @"completed" : @"FAILED"]; }
        else { said = [said stringByAppendingFormat:@", %@", ended(c)]; if ((draws || counts) && !own && !s_real && c.status == MTLCommandBufferStatusCompleted) { said = [said stringByAppendingString:seen(draws)]; } }
    }
    return S(@"%@\t%@", who, said);
}

static void leave(int signal) { _exit(100 + signal); } // without a report of a crash in the user's folder
typedef NSString *(^Question)(void);
static NSMutableArray<NSArray *> *s_questions;
static void ask(NSString *name, Question question) { [s_questions addObject:@[name, [question copy]]]; }
#include "protocols-values.h"

// MARK: a process for all of it, and another behind each that ends

int main(int argc, char **argv)
{
    if (argc < 2) { fprintf(stderr, "protocols <library> [<part of a name>]\n"); return 2; }
    setenv("PROTOCOLSLIBRARY", argv[1], 1);
    const char *part = argc > 2 ? argv[2] : "";
    s_real = getenv("V3DREAL") != NULL;
    if (getenv("PROTOCOLSFROM") == NULL) {
        char me[4096]; uint32_t length = sizeof me;
        _NSGetExecutablePath(me, &length);
        for (long from = 0;;) {
            char number[32]; snprintf(number, sizeof number, "%ld", from); setenv("PROTOCOLSFROM", number, 1);
            int ends[2]; pipe(ends);
            posix_spawn_file_actions_t with; posix_spawn_file_actions_init(&with); posix_spawn_file_actions_adddup2(&with, ends[1], 1); posix_spawn_file_actions_addclose(&with, ends[0]);
            pid_t child = 0;
            if (posix_spawn(&child, me, &with, NULL, argv, environ) != 0) { return 1; }
            close(ends[1]);
            FILE *in = fdopen(ends[0], "r"); char *line = NULL; size_t room = 0; ssize_t got; NSString *begun = nil; long at = from;
            while ((got = getline(&line, &room, in)) > 0) {
                line[strcspn(line, "\n")] = 0;
                if (line[0] == '>') { char *name = NULL; at = strtol(line + 1, &name, 10); begun = @(name + 1); } else { puts(line); fflush(stdout); begun = nil; }
            }
            fclose(in); free(line);
            int how = 0; waitpid(child, &how, 0);
            if (begun == nil) { if (how != 0) { printf("protocols: a process ended with %d between two questions\n", how); return 1; } return 0; }
            NSString *log = [NSString stringWithContentsOfFile:@(getenv("PROTOCOLSLOG") ?: "/dev/null") encoding:NSUTF8StringEncoding error:nil] ?: @"";
            NSArray *lines = [[log stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsSeparatedByString:@"\n"];
            printf("%s\t?\tENDS THE PROGRAM: %s\t%s\n", begun.UTF8String, WIFSIGNALED(how) ? strsignal(WTERMSIG(how)) : WEXITSTATUS(how) > 100 && WEXITSTATUS(how) < 132 ? strsignal(WEXITSTATUS(how) - 100) : S(@"exit %d", WEXITSTATUS(how)).UTF8String, [[[lines subarrayWithRange:NSMakeRange(lines.count > 3 ? lines.count - 3 : 0, MIN(lines.count, 3ul))] componentsJoinedByString:@" / "] UTF8String]); fflush(stdout);
            from = at + 1;
        }
    }
    for (int k = 0; k < 6; k++) { signal((int[]){SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGALRM}[k], leave); }
    @autoreleasepool {
        s_questions = [NSMutableArray array];
        for (size_t k = 0; k < sizeof kMembers / sizeof kMembers[0]; k++) { const struct Member *m = &kMembers[k]; ask(S(@"%s %s%s%s", m->protocol, m->selector, m->optional ? " (optional)" : "", m->since > 265 ? " (after macOS 26.5)" : ""), ^{ return member(m); }); }
        askValues();
        FILE *out = fdopen(dup(1), "w");
        NSString *log = @(getenv("PROTOCOLSLOG") ?: "/dev/null");
        const long from = atol(getenv("PROTOCOLSFROM"));
        for (long k = from; k < (long)s_questions.count; k++) { @autoreleasepool {
            NSString *name = s_questions[k][0];
            if (*part != 0 && !has(name, @(part))) { continue; }
            fprintf(out, ">%ld %s\n", k, name.UTF8String); fflush(out);
            fflush(stderr); int to = open(log.fileSystemRepresentation, O_CREAT | O_TRUNC | O_RDWR | O_APPEND, 0644); dup2(to, 2); dup2(to, 1); close(to);
            if (g == nil) { s_made = [NSMutableDictionary dictionary]; s_kept = [NSMutableArray array]; g = MTLCreateSystemDefaultDevice(); s_queue = [g newCommandQueue]; s_library = [g newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:nil]; }
            for (NSString *used in @[@"command buffer", @"io buffer", @"list", @"own list", @"mesh list", @"patch list", @"kernel list"]) { [s_made removeObjectForKey:used]; }
            alarm(40);
            NSString *said = ((Question)s_questions[k][1])();
            alarm(0); fflush(stderr);
            NSString *told = [NSString stringWithContentsOfFile:log encoding:NSUTF8StringEncoding error:nil] ?: @"";
            told = [[told stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsSeparatedByString:@"\n"].lastObject;
            fprintf(out, "%s\t%s\t%s\n", name.UTF8String, [said stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String, told.UTF8String); fflush(out);
        } }
    }
    return 0;
}
