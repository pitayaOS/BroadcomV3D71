// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  tables.m: functions called by tables, with all that Metal has for them: `V3DREAL=1 tables` by this Mac's GPU, `V3DBUNDLE=<plug-in> tables` by ours (with soft.dylib).
//  Each case prints what it got; tools/tables.sh compares the two.
//
#import <Metal/Metal.h>

id<MTLDevice> pretendDevice(void); // in soft.dylib
static id<MTLDevice> device;
static id<MTLCommandQueue> queue;
static id<MTLLibrary> library;

static id<MTLFunction> function(NSString *name, BOOL binary)
{
    if (!binary) {
        return [library newFunctionWithName:name];
    }
    MTLFunctionDescriptor *d = [MTLFunctionDescriptor functionDescriptor];
    d.name = name;
    d.options = MTLFunctionOptionCompileToBinary;
    return [library newFunctionWithDescriptor:d error:NULL];
}

static MTLLinkedFunctions *linked(NSArray<NSString *> *names, NSArray<NSString *> *private)
{
    MTLLinkedFunctions *to = [MTLLinkedFunctions linkedFunctions];
    NSMutableArray *all = [NSMutableArray array], *own = [NSMutableArray array];
    for (NSString *name in names) {
        [all addObject:function(name, NO)];
    }
    for (NSString *name in private) {
        [own addObject:function(name, NO)];
    }
    to.functions = all;
    to.privateFunctions = own;
    return to;
}

static id<MTLComputePipelineState> kernel(NSString *name, MTLLinkedFunctions *with)
{
    MTLComputePipelineDescriptor *d = [MTLComputePipelineDescriptor new];
    d.computeFunction = function(name, NO);
    d.linkedFunctions = with;
    d.supportAddingBinaryFunctions = YES;
    NSError *error = nil;
    id<MTLComputePipelineState> state = [device newComputePipelineStateWithDescriptor:d options:0 reflection:nil error:&error];
    if (state == nil) {
        printf("no pipeline of %s\n", name.UTF8String);
        fprintf(stderr, "%s: %s\n", name.UTF8String, error.localizedDescription.UTF8String);
    }
    return state;
}

static MTLVisibleFunctionTableDescriptor *places(NSUInteger count)
{
    MTLVisibleFunctionTableDescriptor *d = [MTLVisibleFunctionTableDescriptor visibleFunctionTableDescriptor];
    d.functionCount = count;
    return d;
}

static void print(const char *what, id<MTLBuffer> buffer)
{
    const uint32_t *at = buffer.contents;
    uint64_t sum = 0xcbf29ce484222325;
    for (NSUInteger i = 0; i < buffer.length / 4; i++) {
        sum = (sum ^ at[i]) * 0x100000001b3;
    }
    printf("%s: %016llx:", what, sum);
    for (NSUInteger i = 0; i < 12; i++) {
        printf(" %x", at[i]);
    }
    printf("\n");
}

/// 64 threads, whose results go to buffer 8
static void dispatch(const char *what, id<MTLComputePipelineState> state, void (^set)(id<MTLComputeCommandEncoder>))
{
    id<MTLBuffer> out = [device newBufferWithLength:4 * 64 * 4 options:0];
    memset(out.contents, 0, out.length);
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    id<MTLComputeCommandEncoder> e = [buffer computeCommandEncoder];
    if (state != nil) {
        [e setComputePipelineState:state];
        [e setBuffer:out offset:0 atIndex:8];
        set(e);
        [e dispatchThreadgroups:MTLSizeMake(4, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
    }
    [e endEncoding];
    [buffer commit];
    [buffer waitUntilCompleted];
    if (buffer.error != nil) {
        printf("%s: an error\n", what);
    }
    print(what, out);
}

static void kernels(void)
{
    id<MTLComputePipelineState> state = kernel(@"looks", linked(@[@"one", @"two", @"three"], nil));
    id<MTLVisibleFunctionTable> t = [state newVisibleFunctionTableWithDescriptor:places(5)], u = [state newVisibleFunctionTableWithDescriptor:places(2)];
    id<MTLFunctionHandle> one = [state functionHandleWithFunction:function(@"one", NO)], two = [state functionHandleWithFunction:function(@"two", NO)],
                          three = [state functionHandleWithName:@"three"];
    printf("handles: %d %d %d, %s %s %s, %ld; of one that is not linked: %d; by a name there is not: %d\n", one != nil, two != nil, three != nil, one.name.UTF8String,
           two.name.UTF8String, three.name.UTF8String, (long)one.functionType, [state functionHandleWithFunction:function(@"four", NO)] != nil,
           [state functionHandleWithName:@"five"] != nil);
    printf("table: storage %ld, its device %d, a number %d\n", (long)t.storageMode, t.device == device, t.gpuResourceID._impl != 0);
    const id<MTLFunctionHandle> some[3] = {two, nil, one};
    [t setFunction:three atIndex:0];
    [t setFunctions:some withRange:NSMakeRange(1, 3)];
    t.label = @"a table";
    printf("label: %s\n", t.label.UTF8String);
    void (^both)(id<MTLComputeCommandEncoder>) = ^(id<MTLComputeCommandEncoder> e) {
        const id<MTLVisibleFunctionTable> all[2] = {t, u};
        [e setVisibleFunctionTables:all withBufferRange:NSMakeRange(1, 2)];
    };
    dispatch("looks", state, both);
    // what is in a table changes between two command buffers
    [t setFunction:one atIndex:2];
    [t setFunction:nil atIndex:0];
    dispatch("looks, changed", state, both);
    dispatch("looks, no table at one place", state, ^(id<MTLComputeCommandEncoder> e) {
        both(e);
        [e setVisibleFunctionTable:nil atBufferIndex:2];
    });

    state = kernel(@"inside", linked(@[@"one", @"two"], @[@"three"]));
    printf("private: %d, by name %d\n", [state functionHandleWithFunction:function(@"three", NO)] != nil, [state functionHandleWithName:@"three"] != nil);
    t = [state newVisibleFunctionTableWithDescriptor:places(2)];
    u = [state newVisibleFunctionTableWithDescriptor:places(1)];
    [t setFunction:[state functionHandleWithFunction:function(@"one", NO)] atIndex:0];
    [t setFunction:[state functionHandleWithFunction:function(@"two", NO)] atIndex:1];
    [u setFunction:[state functionHandleWithFunction:function(@"two", NO)] atIndex:0];
    id<MTLArgumentEncoder> encoder = [function(@"inside", NO) newArgumentEncoderWithBufferIndex:0];
    id<MTLBuffer> arguments = [device newBufferWithLength:encoder.encodedLength options:0];
    printf("encoded: %lu bytes\n", (unsigned long)encoder.encodedLength);
    [encoder setArgumentBuffer:arguments offset:0];
    [encoder setVisibleFunctionTable:t atIndex:0];
    *(uint32_t *)[encoder constantDataAtIndex:1] = 7;
    const id<MTLVisibleFunctionTable> all[2] = {u, t};
    [encoder setVisibleFunctionTables:all withRange:NSMakeRange(2, 2)];
    void (^argument)(id<MTLComputeCommandEncoder>) = ^(id<MTLComputeCommandEncoder> e) {
        [e setBuffer:arguments offset:0 atIndex:0];
        [e useResource:t usage:MTLResourceUsageRead];
        [e useResource:u usage:MTLResourceUsageRead];
    };
    dispatch("in an argument buffer", state, argument);
    // and written there by the program itself, with a residency set in place of -useResource:
    ((MTLResourceID *)arguments.contents)[0] = u.gpuResourceID;
    id<MTLResidencySet> set = [device newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:NULL];
    [set addAllocation:t];
    [set addAllocation:u];
    [set commit];
    [queue addResidencySet:set];
    dispatch("by the program", state, ^(id<MTLComputeCommandEncoder> e) { [e setBuffer:arguments offset:0 atIndex:0]; });
    [queue removeResidencySet:set];

    // functions that come to a pipeline that is there: the handles and tables are the new one's
    state = kernel(@"looks", linked(@[@"one"], nil));
    NSError *error = nil;
    id<MTLFunction> four = function(@"four", YES);
    id<MTLComputePipelineState> more = [state newComputePipelineStateWithAdditionalBinaryFunctions:@[four] error:&error];
    printf("more: %d; the first knows it: %d, the second %d, and the old one %d\n", more != nil, [state functionHandleWithFunction:four] != nil,
           [more functionHandleWithFunction:four] != nil, [more functionHandleWithFunction:function(@"one", NO)] != nil);
    t = [more newVisibleFunctionTableWithDescriptor:places(5)];
    for (NSUInteger k = 0; k < 5; k++) {
        [t setFunction:[more functionHandleWithFunction:k % 3 == 0 ? four : function(@"one", NO)] atIndex:k];
    }
    dispatch("with one more", more, ^(id<MTLComputeCommandEncoder> e) {
        [e setVisibleFunctionTable:t atBufferIndex:1];
        [e setVisibleFunctionTable:t atBufferIndex:2];
    });
}

static id<MTLRenderPipelineState> drawing(MTLRenderPipelineFunctionsDescriptor *additional)
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = function(@"corners", NO);
    d.fragmentFunction = function(@"colours", NO);
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA32Uint;
    d.vertexLinkedFunctions = linked(@[@"left", @"right"], nil);
    d.fragmentLinkedFunctions = linked(@[@"one", @"two", @"three"], nil);
    d.supportAddingFragmentBinaryFunctions = YES;
    NSError *error = nil;
    id<MTLRenderPipelineState> state = [device newRenderPipelineStateWithDescriptor:d error:&error];
    if (state != nil && additional != nil) {
        state = [state newRenderPipelineStateWithAdditionalBinaryFunctions:additional error:&error];
    }
    if (state == nil) {
        printf("no pipeline to draw\n");
        fprintf(stderr, "%s\n", error.localizedDescription.UTF8String);
    }
    return state;
}

static void draws(BOOL more)
{
    MTLRenderPipelineFunctionsDescriptor *additional = nil;
    id<MTLFunction> four = nil;
    if (more) {
        additional = [MTLRenderPipelineFunctionsDescriptor new];
        four = function(@"four", YES);
        additional.fragmentAdditionalBinaryFunctions = @[four];
    }
    id<MTLRenderPipelineState> state = drawing(additional);
    id<MTLVisibleFunctionTable> v = [state newVisibleFunctionTableWithDescriptor:places(2) stage:MTLRenderStageVertex],
                                f = [state newVisibleFunctionTableWithDescriptor:places(4) stage:MTLRenderStageFragment];
    [v setFunction:[state functionHandleWithFunction:function(@"left", NO) stage:MTLRenderStageVertex] atIndex:0];
    [v setFunction:[state functionHandleWithFunction:function(@"right", NO) stage:MTLRenderStageVertex] atIndex:1];
    [f setFunction:[state functionHandleWithFunction:function(@"one", NO) stage:MTLRenderStageFragment] atIndex:0];
    [f setFunction:[state functionHandleWithFunction:function(@"two", NO) stage:MTLRenderStageFragment] atIndex:1];
    // (by its name Apple's own driver finds none in a pipeline to which functions were added, and then calls nothing)
    id<MTLFunctionHandle> three = more ? [state functionHandleWithFunction:function(@"three", NO) stage:MTLRenderStageFragment] : [state functionHandleWithName:@"three" stage:MTLRenderStageFragment];
    [f setFunction:three atIndex:2];
    [f setFunction:more ? [state functionHandleWithFunction:four stage:MTLRenderStageFragment] : [state functionHandleWithFunction:function(@"one", NO) stage:MTLRenderStageFragment] atIndex:3];
    printf("handles for draws: %d %d, %d %d %d %d\n", [state functionHandleWithFunction:function(@"left", NO) stage:MTLRenderStageVertex] != nil,
           [state functionHandleWithFunction:function(@"right", NO) stage:MTLRenderStageVertex] != nil, [state functionHandleWithFunction:function(@"one", NO) stage:MTLRenderStageFragment] != nil,
           [state functionHandleWithFunction:function(@"two", NO) stage:MTLRenderStageFragment] != nil, three != nil,
           !more || [state functionHandleWithFunction:four stage:MTLRenderStageFragment] != nil);
    printf("tables for draws: %d %d\n", v != nil, f != nil);
    printf("a fragment's function asked of the vertices: %d\n", [state functionHandleWithFunction:function(@"one", NO) stage:MTLRenderStageVertex] != nil);
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Uint width:70 height:50 mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget;
    id<MTLTexture> into = [device newTextureWithDescriptor:d];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = into;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:pass];
    if (state != nil) {
        [e setRenderPipelineState:state];
        [e setVertexVisibleFunctionTable:v atBufferIndex:3];
        [e setFragmentVisibleFunctionTables:&f withBufferRange:NSMakeRange(4, 1)];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:2];
    }
    [e endEncoding];
    id<MTLBuffer> out = [device newBufferWithLength:70 * 50 * 16 options:0];
    id<MTLBlitCommandEncoder> b = [buffer blitCommandEncoder];
    [b copyFromTexture:into sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(70, 50, 1) toBuffer:out destinationOffset:0
        destinationBytesPerRow:70 * 16 destinationBytesPerImage:70 * 16 * 50];
    [b endEncoding];
    [buffer commit];
    [buffer waitUntilCompleted];
    print(more ? "drawn with one more" : "drawn", out);
}

/// A function for tiles that calls by a table, after a draw
static void tiles(void)
{
    MTLTileRenderPipelineDescriptor *d = [MTLTileRenderPipelineDescriptor new];
    d.tileFunction = function(@"changes", NO);
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA32Uint;
    d.threadgroupSizeMatchesTileSize = YES;
    d.linkedFunctions = linked(@[@"one", @"two", @"three"], nil);
    NSError *error = nil;
    id<MTLRenderPipelineState> tile = [device newRenderPipelineStateWithTileDescriptor:d options:0 reflection:nil error:&error], state = drawing(nil);
    if (tile == nil) {
        printf("no pipeline for tiles\n");
        fprintf(stderr, "%s\n", error.localizedDescription.UTF8String);
        return;
    }
    id<MTLVisibleFunctionTable> v = [state newVisibleFunctionTableWithDescriptor:places(2) stage:MTLRenderStageVertex],
                                f = [state newVisibleFunctionTableWithDescriptor:places(4) stage:MTLRenderStageFragment],
                                t = [tile newVisibleFunctionTableWithDescriptor:places(3) stage:MTLRenderStageTile];
    [v setFunction:[state functionHandleWithFunction:function(@"left", NO) stage:MTLRenderStageVertex] atIndex:0];
    [v setFunction:[state functionHandleWithFunction:function(@"right", NO) stage:MTLRenderStageVertex] atIndex:1];
    for (NSUInteger k = 0; k < 4; k++) {
        [f setFunction:[state functionHandleWithFunction:function(k & 1 ? @"one" : @"two", NO) stage:MTLRenderStageFragment] atIndex:k];
    }
    for (NSUInteger k = 0; k < 3; k++) {
        [t setFunction:[tile functionHandleWithFunction:function(@[@"three", @"one", @"two"][k], NO) stage:MTLRenderStageTile] atIndex:k];
    }
    MTLTextureDescriptor *p = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Uint width:70 height:50 mipmapped:NO];
    p.usage = MTLTextureUsageRenderTarget;
    id<MTLTexture> into = [device newTextureWithDescriptor:p];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = into;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.tileWidth = pass.tileHeight = 32;
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:pass];
    [e setRenderPipelineState:state];
    [e setVertexVisibleFunctionTable:v atBufferIndex:3];
    [e setFragmentVisibleFunctionTable:f atBufferIndex:4];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3 instanceCount:2];
    [e setRenderPipelineState:tile];
    [e setTileVisibleFunctionTable:t atBufferIndex:5];
    [e dispatchThreadsPerTile:MTLSizeMake(32, 32, 1)];
    [e endEncoding];
    id<MTLBuffer> out = [device newBufferWithLength:70 * 50 * 16 options:0];
    id<MTLBlitCommandEncoder> b = [buffer blitCommandEncoder];
    [b copyFromTexture:into sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(70, 50, 1) toBuffer:out destinationOffset:0
        destinationBytesPerRow:70 * 16 destinationBytesPerImage:70 * 16 * 50];
    [b endEncoding];
    [buffer commit];
    [buffer waitUntilCompleted];
    print("changed by tiles", out);
}

/// What a function says of its tables to the program
static void told(void)
{
    MTLComputePipelineDescriptor *d = [MTLComputePipelineDescriptor new];
    d.computeFunction = function(@"inside", NO);
    d.linkedFunctions = linked(@[@"one"], nil);
    MTLComputePipelineReflection *r = nil;
    [device newComputePipelineStateWithDescriptor:d options:MTLPipelineOptionBindingInfo | MTLPipelineOptionBufferTypeInfo reflection:&r error:NULL];
    for (id<MTLBinding> b in r.bindings) {
        printf("told: %s, kind %ld, at %lu\n", b.name.UTF8String, (long)b.type, (unsigned long)b.index);
        if (b.type == MTLBindingTypeBuffer) {
            for (MTLStructMember *m in ((id<MTLBufferBinding>)b).bufferStructType.members) {
                printf("told: %s, offset %lu, type %lu, at %lu\n", m.name.UTF8String, (unsigned long)m.offset, (unsigned long)m.dataType, (unsigned long)m.argumentIndex);
            }
        }
    }
}

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        device = pretendDevice(); // (V3DREAL=1: this Mac's own)
        queue = [device newCommandQueue];
        NSError *error = nil;
        library = [device newLibraryWithSource:[NSString stringWithContentsOfFile:@(argv[argc - 1]) encoding:NSUTF8StringEncoding error:NULL] options:nil error:&error];
        if (library == nil) {
            printf("no library: %s\n", error.localizedDescription.UTF8String);
            return 1;
        }
        printf("tables of functions: %d, for draws %d\n", device.supportsFunctionPointers, device.supportsFunctionPointersFromRender);
        kernels();
        draws(NO);
        draws(YES);
        tiles();
        told();
        printf("end\n");
    }
    return 0;
}
