// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// writtenlists.m: writtenlists <writtenlists.metallib> [old]: lists of draws and of dispatches that functions write (tools/writtenlists.metal), run by our plug-in on the V3D in
// software (tools/writtenlists.sh), and the same draws and dispatches encoded by this program: the same pixels and numbers, or a line that says what differs.
// old: the library is one for macOS 13, whose functions set no sides, no winding and no tests: those are the encoder's then, for the lists and for the draws beside them.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

enum { kDraws = 21, kSide = 64, kDispatches = 10, kResults = 5 * 64 };
struct Place { float at[2], size[2]; float colour[4]; };
static id<MTLDevice> sDevice; static id<MTLLibrary> sLibrary; static id<MTLCommandQueue> sQueue; static int sWrong, sChecks; static BOOL sOld;
static id<MTLRenderPipelineState> sPipelines[2]; static id<MTLDepthStencilState> sTests;
static id<MTLBuffer> sPlaces, sMoves, sTints, sShorts, sWords, sNumbers;

static void check(BOOL right, NSString *what) { sChecks++; if (!right) { sWrong++; printf("WRONG %s\n", what.UTF8String); } }
static id<MTLFunction> function(NSString *name) { return [sLibrary newFunctionWithName:name]; }
static id<MTLComputePipelineState> kernel(NSString *name, BOOL listed)
{
    MTLComputePipelineDescriptor *d = [MTLComputePipelineDescriptor new]; d.computeFunction = function(name); d.supportIndirectCommandBuffers = listed; NSError *error = nil;
    id<MTLComputePipelineState> state = [sDevice newComputePipelineStateWithDescriptor:d options:0 reflection:nil error:&error];
    if (state == nil) { check(NO, [NSString stringWithFormat:@"%@: no pipeline: %@", name, error.localizedDescription]); exit(1); }
    return state;
}
static id<MTLRenderPipelineState> pipeline(NSString *vertex, NSString *fragment)
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new]; d.vertexFunction = function(vertex); d.fragmentFunction = function(fragment);
    if (d.vertexFunction.vertexAttributes.count != 0) {
        MTLVertexDescriptor *v = [MTLVertexDescriptor vertexDescriptor]; v.attributes[0].format = MTLVertexFormatFloat4; v.attributes[0].bufferIndex = 2; v.layouts[2].stride = MTLBufferLayoutStrideDynamic; d.vertexDescriptor = v;
    }
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm; d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float; d.supportIndirectCommandBuffers = YES; NSError *error = nil;
    id<MTLRenderPipelineState> state = [sDevice newRenderPipelineStateWithDescriptor:d error:&error];
    if (state == nil) { check(NO, [NSString stringWithFormat:@"%@: no pipeline: %@", vertex, error.localizedDescription]); exit(1); }
    return state;
}
static id<MTLIndirectCommandBuffer> list(BOOL inherits, NSUInteger count)
{
    MTLIndirectCommandBufferDescriptor *d = [MTLIndirectCommandBufferDescriptor new]; d.commandTypes = MTLIndirectCommandTypeDraw | MTLIndirectCommandTypeDrawIndexed;
    d.inheritPipelineState = d.inheritBuffers = inherits; d.maxVertexBufferBindCount = 3; d.maxFragmentBufferBindCount = 1;
    d.inheritCullMode = d.inheritFrontFacingWinding = d.inheritDepthStencilState = inherits || sOld;
    return [sDevice newIndirectCommandBufferWithDescriptor:d maxCommandCount:count options:0];
}
// What `Draws` is: by an argument encoder, or by the program itself as Metal 3 has it
static id<MTLBuffer> drawsArgument(id<MTLIndirectCommandBuffer> list, id<MTLIndirectCommandBuffer> other, BOOL encoder)
{
    if (encoder) {
        id<MTLArgumentEncoder> e = [function(@"writes_draws") newArgumentEncoderWithBufferIndex:0]; id<MTLBuffer> buffer = [sDevice newBufferWithLength:e.encodedLength + 64 options:0];
        [e setArgumentBuffer:buffer offset:0]; [e setIndirectCommandBuffer:list atIndex:0]; [e setIndirectCommandBuffer:other atIndex:1];
        [e setRenderPipelineStates:sPipelines withRange:NSMakeRange(2, 2)]; if (!sOld) [e setDepthStencilState:sTests atIndex:4];
        [e setBuffers:(const id<MTLBuffer>[]){sPlaces, sMoves, sTints, sShorts, sWords} offsets:(const NSUInteger[5]){0} withRange:NSMakeRange(5, 5)];
        return buffer;
    }
    uint64_t *a; id<MTLBuffer> buffer = [sDevice newBufferWithLength:80 + 64 options:0]; a = buffer.contents;
    a[0] = list.gpuResourceID._impl; a[1] = other.gpuResourceID._impl; a[2] = sPipelines[0].gpuResourceID._impl; a[3] = sPipelines[1].gpuResourceID._impl; a[4] = sTests.gpuResourceID._impl;
    a[5] = sPlaces.gpuAddress; a[6] = sMoves.gpuAddress; a[7] = sTints.gpuAddress; a[8] = sShorts.gpuAddress; a[9] = sWords.gpuAddress;
    return buffer;
}
static void state(id<MTLRenderCommandEncoder> e, MTLCullMode sides) { [e setCullMode:sides]; [e setFrontFacingWinding:MTLWindingClockwise]; [e setDepthStencilState:sTests]; }
static void draw(id<MTLRenderCommandEncoder> e, NSUInteger i) // as encode() in the kernels
{
    if (i % 7 == 3) return;
    [e setRenderPipelineState:sPipelines[i & 1]];
    [e setVertexBuffer:sPlaces offset:i * sizeof(struct Place) atIndex:0]; [e setVertexBuffer:sMoves offset:i % 3 * 8 atIndex:1]; [e setFragmentBuffer:sTints offset:i % 5 * 16 atIndex:0];
    if (!sOld) state(e, i % 4 == 0 ? MTLCullModeBack : MTLCullModeNone);
    if (i % 3 == 0) [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:1 + i % 2];
    else [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:6 indexType:i % 3 == 1 ? MTLIndexTypeUInt16 : MTLIndexTypeUInt32 indexBuffer:i % 3 == 1 ? sShorts : sWords
                indexBufferOffset:i % 3 == 1 ? 12 * (i % 2) : 0];
}
static void dispatch(id<MTLCommandBuffer> b, NSString *name, id<MTLBuffer> argument, NSUInteger count, NSArray *lists)
{
    id<MTLComputeCommandEncoder> e = [b computeCommandEncoder]; [e setComputePipelineState:kernel(name, NO)]; [e setBuffer:argument offset:0 atIndex:0];
    for (id l in lists) [e useResource:l usage:MTLResourceUsageRead | MTLResourceUsageWrite];
    [e dispatchThreads:MTLSizeMake(count, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)]; [e endEncoding];
}
static NSData *pass(id<MTLCommandBuffer> b, void (^draws)(id<MTLRenderCommandEncoder> e), NSString **failed)
{
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:kSide height:kSide mipmapped:NO]; t.usage = MTLTextureUsageRenderTarget;
    id<MTLTexture> colour = [sDevice newTextureWithDescriptor:t]; t.pixelFormat = MTLPixelFormatDepth32Float; t.storageMode = MTLStorageModePrivate; id<MTLTexture> depth = [sDevice newTextureWithDescriptor:t];
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor new]; p.colorAttachments[0].texture = colour; p.colorAttachments[0].loadAction = MTLLoadActionClear; p.colorAttachments[0].storeAction = MTLStoreActionStore;
    p.colorAttachments[0].clearColor = MTLClearColorMake(0.2, 0, 0.4, 1); p.depthAttachment.texture = depth; p.depthAttachment.loadAction = MTLLoadActionClear; p.depthAttachment.clearDepth = 1;
    id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:p]; if (sOld) state(e, MTLCullModeNone); draws(e); [e endEncoding]; [b commit]; [b waitUntilCompleted];
    if (failed != NULL) *failed = b.error.localizedDescription; else if (b.error != nil) check(NO, [@"a command buffer failed: " stringByAppendingString:b.error.localizedDescription]);
    NSMutableData *pixels = [NSMutableData dataWithLength:4 * kSide * kSide]; [colour getBytes:pixels.mutableBytes bytesPerRow:4 * kSide fromRegion:MTLRegionMake2D(0, 0, kSide, kSide) mipmapLevel:0];
    return pixels;
}
static void same(NSString *what, NSData *a, NSData *b)
{
    const uint32_t *x = a.bytes, *y = b.bytes; NSUInteger other = 0, drawn = 0;
    for (NSUInteger i = 0; i < a.length / 4; i++) { other += x[i] != y[i]; drawn += y[i] != y[0]; }
    check(other == 0 && drawn > 200, [NSString stringWithFormat:@"%@: %lu of %lu pixels differ, %lu are drawn", what, other, a.length / 4, drawn]);
}
static NSData *plain(BOOL (^with)(NSUInteger i)) { return pass([sQueue commandBuffer], ^(id<MTLRenderCommandEncoder> e) { for (NSUInteger i = 0; i < kDraws; i++) if (with(i)) draw(e, i); }, NULL); }

static void draws(void)
{
    NSData *const all = plain(^BOOL(NSUInteger i) { (void)i; return YES; }), *const even = plain(^BOOL(NSUInteger i) { return i % 2 == 0; });
    for (int encoder = 0; encoder < 2; encoder++) {
        NSString *how = encoder ? @" (argument encoder)" : @" (written by the program)";
        id<MTLIndirectCommandBuffer> one = list(NO, kDraws), other = list(NO, kDraws + 5); id<MTLBuffer> a = drawsArgument(one, other, encoder); NSArray *both = @[one, other];
        void (^run)(id<MTLRenderCommandEncoder>) = ^(id<MTLRenderCommandEncoder> e) { [e executeCommandsInBuffer:one withRange:NSMakeRange(0, kDraws)]; };
        id<MTLCommandBuffer> b = [sQueue commandBuffer]; dispatch(b, @"writes_draws", a, kDraws, both); same([@"draws that a kernel wrote" stringByAppendingString:how], pass(b, run, NULL), all);
        same([@"the same list once more" stringByAppendingString:how], pass([sQueue commandBuffer], run, NULL), all);
        b = [sQueue commandBuffer]; dispatch(b, @"thins", a, kDraws, both); same([@"every second one reset by a kernel" stringByAppendingString:how], pass(b, run, NULL), even);
        b = [sQueue commandBuffer]; id<MTLBlitCommandEncoder> blit = [b blitCommandEncoder]; [blit resetCommandsInBuffer:one withRange:NSMakeRange(0, kDraws)]; [blit endEncoding];
        NSData *none = pass(b, run, NULL); check(((const uint32_t *)none.bytes)[kSide * kSide / 2] == ((const uint32_t *)none.bytes)[0], @"a list that the blit reset still draws");
        b = [sQueue commandBuffer]; dispatch(b, @"writes_beside", a, kDraws, both); dispatch(b, @"copies_draws", a, kDraws, both);
        same([@"copied by a kernel from another list" stringByAppendingString:how], pass(b, run, NULL), all);
        // the blit's copy of what a kernel wrote, into a list that no function ever sees
        id<MTLIndirectCommandBuffer> unseen = list(NO, kDraws); b = [sQueue commandBuffer]; dispatch(b, @"writes_draws", a, kDraws, both);
        blit = [b blitCommandEncoder]; [blit copyIndirectCommandBuffer:one sourceRange:NSMakeRange(0, kDraws) destination:unseen destinationIndex:0]; [blit endEncoding];
        same([@"copied by the blit" stringByAppendingString:how], pass(b, ^(id<MTLRenderCommandEncoder> e) { [e executeCommandsInBuffer:unseen withRange:NSMakeRange(0, kDraws)]; }, NULL), all);
        // the program writes over some of a kernel's commands
        b = [sQueue commandBuffer]; dispatch(b, @"thins", a, kDraws, both); [b commit]; [b waitUntilCompleted];
        for (NSUInteger i = 1; i < kDraws; i += 2) {
            id<MTLIndirectRenderCommand> c = [one indirectRenderCommandAtIndex:i]; if (i % 7 == 3) continue;
            [c setRenderPipelineState:sPipelines[1]]; [c setVertexBuffer:sPlaces offset:i * sizeof(struct Place) atIndex:0]; [c setVertexBuffer:sMoves offset:i % 3 * 8 atIndex:1]; [c setFragmentBuffer:sTints offset:i % 5 * 16 atIndex:0];
            if (!sOld) { [c setFrontFacingWinding:MTLWindingClockwise]; [c setDepthStencilState:sTests]; }
            if (i % 3 == 0) [c drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:2 baseInstance:0];
            else [c drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:6 indexType:i % 3 == 1 ? MTLIndexTypeUInt16 : MTLIndexTypeUInt32 indexBuffer:i % 3 == 1 ? sShorts : sWords
                        indexBufferOffset:i % 3 == 1 ? 12 : 0 instanceCount:1 baseVertex:0 baseInstance:0];
        }
        same([@"half by a kernel, half by the program" stringByAppendingString:how], pass([sQueue commandBuffer], run, NULL), all);
        // in the pass that runs it
        b = [sQueue commandBuffer]; blit = [b blitCommandEncoder]; [blit resetCommandsInBuffer:one withRange:NSMakeRange(0, kDraws)]; [blit endEncoding];
        same([@"written by a vertex function of the same pass" stringByAppendingString:how], pass(b, ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:pipeline(@"writes_in_pass", @"nothing")]; [e setVertexBuffer:a offset:0 atIndex:0]; [e useResource:one usage:MTLResourceUsageRead | MTLResourceUsageWrite stages:MTLRenderStageVertex];
            [e drawPrimitives:MTLPrimitiveTypePoint vertexStart:0 vertexCount:kDraws]; [e memoryBarrierWithScope:MTLBarrierScopeBuffers afterStages:MTLRenderStageVertex beforeStages:MTLRenderStageVertex];
            [e executeCommandsInBuffer:one withRange:NSMakeRange(0, kDraws)]; }, NULL), all);
        // the encoder's pipeline and buffers
        id<MTLIndirectCommandBuffer> counts = list(YES, kDraws); void (^set)(id<MTLRenderCommandEncoder>) = ^(id<MTLRenderCommandEncoder> e) {
            [e setRenderPipelineState:sPipelines[0]]; [e setVertexBuffer:sPlaces offset:0 atIndex:0]; [e setVertexBuffer:sMoves offset:0 atIndex:1]; [e setFragmentBuffer:sTints offset:0 atIndex:0]; };
        b = [sQueue commandBuffer]; dispatch(b, @"writes_counts", drawsArgument(counts, other, encoder), kDraws, @[counts]);
        same([@"with the encoder's pipeline and buffers" stringByAppendingString:how], pass(b, ^(id<MTLRenderCommandEncoder> e) { set(e); [e executeCommandsInBuffer:counts withRange:NSMakeRange(0, kDraws)]; }, NULL),
             pass([sQueue commandBuffer], ^(id<MTLRenderCommandEncoder> e) { set(e); for (NSUInteger i = 0; i < kDraws; i++) [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:1 baseInstance:i]; }, NULL));
        // what cannot be drawn is left out with a reason, and the rest is drawn
        const struct { NSString *name, *words; } wrongs[] = {{@"wrong_buffer", @"a buffer that there is not"}, {@"no_pipeline", @"no pipeline"}};
        for (int k = 0; k < 2; k++) {
            NSString *said = nil; b = [sQueue commandBuffer]; dispatch(b, wrongs[k].name, a, kDraws, both); pass(b, run, &said);
            check([said containsString:wrongs[k].words], [NSString stringWithFormat:@"%@: the error is \"%@\"", wrongs[k].name, said]);
        }
    }
    id<MTLIndirectCommandBuffer> one = list(NO, kDraws); id<MTLBuffer> a = drawsArgument(one, one, NO); NSString *said = nil;
    // a buffer without a stride, and one with it, for a pipeline that goes by them
    id<MTLRenderPipelineState> strided = pipeline(@"strided", @"shows"); ((uint64_t *)a.contents)[2] = strided.gpuResourceID._impl;
    id<MTLCommandBuffer> with = [sQueue commandBuffer]; dispatch(with, @"writes_strides", a, 2, @[one]);
    same(@"buffers with a stride and without", pass(with, ^(id<MTLRenderCommandEncoder> e) { [e executeCommandsInBuffer:one withRange:NSMakeRange(0, 2)]; }, NULL),
         pass([sQueue commandBuffer], ^(id<MTLRenderCommandEncoder> e) {
             [e setRenderPipelineState:strided]; [e setFragmentBuffer:sTints offset:0 atIndex:0];
             for (NSUInteger i = 0; i < 2; i++) {
                 [e setVertexBuffer:sPlaces offset:sizeof(struct Place) + 16 attributeStride:i == 1 && !sOld ? sizeof(struct Place) : 0 atIndex:2];
                 [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:1 baseInstance:i];
             } }, NULL));
    // a pipeline that is gone
    a = drawsArgument(one, one, NO);
    @autoreleasepool { ((uint64_t *)a.contents)[3] = pipeline(@"plain", @"shows").gpuResourceID._impl; }
    id<MTLCommandBuffer> b = [sQueue commandBuffer]; dispatch(b, @"writes_draws", a, kDraws, @[one]); pass(b, ^(id<MTLRenderCommandEncoder> e) { [e executeCommandsInBuffer:one withRange:NSMakeRange(0, kDraws)]; }, &said);
    check([said containsString:@"a pipeline that there is not"], [NSString stringWithFormat:@"a pipeline that is gone: the error is \"%@\"", said]);
}

static void dispatches(void)
{
    MTLIndirectCommandBufferDescriptor *d = [MTLIndirectCommandBufferDescriptor new]; d.commandTypes = MTLIndirectCommandTypeConcurrentDispatch | MTLIndirectCommandTypeConcurrentDispatchThreads;
    d.inheritPipelineState = d.inheritBuffers = NO; d.maxKernelBufferBindCount = 2; d.maxKernelThreadgroupMemoryBindCount = 1;
    id<MTLIndirectCommandBuffer> list = [sDevice newIndirectCommandBufferWithDescriptor:d maxCommandCount:kDispatches options:0];
    id<MTLComputePipelineState> adds = kernel(@"adds", YES), sums = kernel(@"sums", YES); id<MTLBuffer> results[2], a = [sDevice newBufferWithLength:40 + 64 options:0];
    for (int k = 0; k < 2; k++) { results[k] = [sDevice newBufferWithLength:4 * kResults + 64 options:0]; memset(results[k].contents, 1, 4 * kResults); }
    uint64_t *w = a.contents; w[0] = list.gpuResourceID._impl; w[1] = adds.gpuResourceID._impl; w[2] = sums.gpuResourceID._impl; w[3] = results[0].gpuAddress; w[4] = sNumbers.gpuAddress;
    id<MTLCommandBuffer> b = [sQueue commandBuffer]; dispatch(b, @"writes_dispatches", a, kDispatches, @[list]);
    id<MTLComputeCommandEncoder> e = [b computeCommandEncoder]; [e useResource:results[0] usage:MTLResourceUsageWrite]; [e useResource:sNumbers usage:MTLResourceUsageRead];
    [e executeCommandsInBuffer:list withRange:NSMakeRange(0, kDispatches)]; [e memoryBarrierWithScope:MTLBarrierScopeBuffers];
    for (NSUInteger i = 0; i < kDispatches; i++) { // the same by the program, into the other buffer
        if (i % 5 == 4) continue;
        [e setComputePipelineState:i & 1 ? sums : adds]; [e setBuffer:results[1] offset:256 * (i / 2) atIndex:0]; [e setBuffer:sNumbers offset:4 * i atIndex:1];
        if (i & 1) { [e setThreadgroupMemoryLength:64 atIndex:0]; [e dispatchThreadgroups:MTLSizeMake(4, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)]; }
        else [e dispatchThreads:MTLSizeMake(50 + i, 1, 1) threadsPerThreadgroup:MTLSizeMake(8, 1, 1)];
        [e memoryBarrierWithScope:MTLBarrierScopeBuffers];
    }
    [e endEncoding]; [b commit]; [b waitUntilCompleted]; const uint32_t *x = results[0].contents, *y = results[1].contents; int other = 0, changed = 0;
    for (int i = 0; i < kResults; i++) { other += x[i] != y[i]; changed += y[i] != 0x01010101; }
    check(b.error == nil && other == 0 && changed > 200, [NSString stringWithFormat:@"dispatches that a kernel wrote: %d of %d numbers differ, %d are changed; %@", other, kResults, changed, b.error]);
}

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        if (argc != 2 && argc != 3) return 2;
        sOld = argc == 3; setvbuf(stdout, NULL, _IOLBF, 0); sDevice = MTLCreateSystemDefaultDevice(); sQueue = [sDevice newCommandQueue]; NSError *error = nil;
        sLibrary = [sDevice newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error]; if (sLibrary == nil) { printf("no library: %s\n", error.description.UTF8String); return 1; }
        if (![sDevice.name containsString:@"V3D"] && ![sDevice.name containsString:@"VideoCore"]) { printf("not our device: %s\n", sDevice.name.UTF8String); return 1; } // (never on this Mac's own GPU)
        sPipelines[0] = pipeline(@"plain", @"shows"); sPipelines[1] = pipeline(@"plain", @"stripes");
        MTLDepthStencilDescriptor *t = [MTLDepthStencilDescriptor new]; t.depthCompareFunction = MTLCompareFunctionLess; t.depthWriteEnabled = YES;
        sTests = [sDevice newDepthStencilStateWithDescriptor:t];
        struct Place places[2 * kDraws]; float tints[5][4], moves[3][2] = {{0, 0}, {0.05f, 0.1f}, {-0.1f, 0.02f}}; uint32_t numbers[256]; srandom(5);
        for (int i = 0; i < 2 * kDraws; i++) places[i] = (struct Place){.at = {(i * 37 % 100) / 60.f - 0.95f, (i * 53 % 100) / 60.f - 0.95f}, .size = {0.2f + i % 4 * 0.1f, 0.25f + i % 3 * 0.1f}, .colour = {i % 5 / 4.f, i % 7 / 6.f, i % 3 / 2.f, i % 11 / 11.f}};
        for (int i = 0; i < 5; i++) for (int k = 0; k < 4; k++) tints[i][k] = k == 3 ? 1 : 0.4f + (i + k) % 5 * 0.15f;
        for (int i = 0; i < 256; i++) numbers[i] = (uint32_t)random() % 1000;
        const uint16_t shorts[] = {0, 1, 2, 2, 1, 3, 0, 1, 2, 1, 3, 2}; const uint32_t words[] = {0, 1, 2, 2, 1, 3};
#define BUFFER(what) ({ id<MTLBuffer> made = [sDevice newBufferWithLength:sizeof(what) + 64 options:0]; memcpy(made.contents, what, sizeof(what)); made; })
        sPlaces = BUFFER(places); sMoves = BUFFER(moves); sTints = BUFFER(tints); sShorts = BUFFER(shorts); sWords = BUFFER(words); sNumbers = BUFFER(numbers);
        draws(); dispatches();
        printf("%d checks, %d wrong\n", sChecks, sWrong);
    }
    return sWrong != 0;
}
