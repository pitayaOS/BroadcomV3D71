// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71TileFunctions.m
//  BroadcomV3D71MTLDriver
//
//  Functions that run for the tiles of a render pass, between its draws (dispatchThreadsPerTile:), and the threadgroup memory that a pass has for each of its tiles.
//
//  The GPU has none of it. What it has is fragment programs that read and write a tile's pixels as the draws before left them. So a function of tiles which looks at no pixel but its
//  own becomes a fragment program, and a dispatch the draw of one triangle over the whole pass; with that a pass stays one job, and its tiles go nowhere. Metal's tiles are not the
//  GPU's then, whose size goes by how many bytes a pixel has: where in its tile a pixel is, and in which, is worked out from its place in the picture. The compiler refuses the
//  functions that this cannot be (compiler/tiledata.c): those that look at other pixels, or wait for the tile's other threads.
//
//  What a function keeps in the tile beside the colours is in render targets that are no attachments (BroadcomV3D71RenderPass.m, dataBytesOf). Its threadgroup memory is ordinary memory.
//

#import "BroadcomV3D71RenderPassInside.h"
#import "BroadcomV3D71TileFunctions.h"
#import "BroadcomV3D71Archive.h"
#import "BroadcomV3D71Arguments.h"
#import "BroadcomV3D71Buffer.h"
#import "BroadcomV3D71Compiler.h"
#import "BroadcomV3D71FunctionTables.h"

#import <sys/sysctl.h>

BOOL BroadcomV3D71PromisesTiles(void)
{
    static BOOL promises;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        char arguments[1024] = "";
        size_t size = sizeof(arguments) - 1;
        const char *set = getenv("V3DAPPLE4");
        promises = set != NULL ? atoi(set) != 0 : sysctlbyname("kern.bootargs", arguments, &size, NULL, 0) == 0 && strstr(arguments, "v3dapple4=1") != NULL;
    });
    return promises;
}

#pragma mark Pipelines

/// Why there is no such pipeline, before its function is looked at, or nil
static NSString *whyNoneOf(MTLTileRenderPipelineDescriptor *descriptor)
{
    const MTLFunctionType is = descriptor.tileFunction.functionType;
    if (is != MTLFunctionTypeKernel && is != MTLFunctionTypeFragment) {
        return @"a pipeline for tiles needs a kernel or a function for fragments";
    }
    if (descriptor.rasterSampleCount > 1) {
        return [NSString stringWithFormat:@"it is for passes of %lu samples a pixel, and functions of tiles are written for one", (unsigned long)descriptor.rasterSampleCount];
    }
    for (NSUInteger i = 0; i < 8; i++) {
        const MTLPixelFormat format = descriptor.colorAttachments[i].pixelFormat;
        if (format != MTLPixelFormatInvalid && !BroadcomV3D71DrawsInto(format)) {
            return [NSString stringWithFormat:@"its colour attachment %lu has pixel format %lu, which the GPU does not draw into", (unsigned long)i, (unsigned long)format];
        }
    }
    return nil;
}

@implementation BroadcomV3D71Device (TileFunctions)

- (id<MTLRenderPipelineState>)tilePipelineWithDescriptor:(MTLTileRenderPipelineDescriptor *)descriptor options:(MTLPipelineOption)options
                                              reflection:(MTLRenderPipelineReflection *__autoreleasing *)reflection told:(BOOL)told error:(NSError **)error
{
    if (reflection != NULL) {
        *reflection = nil;
    }
    if (error != NULL) {
        *error = nil;
    }
    NSString *name = descriptor.tileFunction.name ?: @"no function";
    NSString *why = whyNoneOf(descriptor);
    BroadcomV3D71RenderPipelineState *state = nil;
    BOOL missed = NO;
    if (why == nil) {
        // As a pipeline for draws: all of the pixel's colours are written as the function leaves them, and those that it says nothing of it leaves alone itself
        MTLRenderPipelineDescriptor *drawn = [MTLRenderPipelineDescriptor new];
        if (descriptor.label != nil) {
            drawn.label = descriptor.label;
        }
        drawn.fragmentFunction = descriptor.tileFunction;
        drawn.binaryArchives = descriptor.binaryArchives;
        drawn.fragmentLinkedFunctions = descriptor.linkedFunctions;
        drawn.fragmentPreloadedLibraries = descriptor.preloadedLibraries ?: @[];
        for (NSUInteger i = 0; i < 8; i++) {
            const MTLPixelFormat format = descriptor.colorAttachments[i].pixelFormat;
            if (format != MTLPixelFormatInvalid) {
                drawn.colorAttachments[i].pixelFormat = format;
            }
        }
        BROADCOMV3D71_LOOKING(looking, descriptor.binaryArchives);
        looking->only = told && (options & MTLPipelineOptionFailOnBinaryArchiveMiss) != 0 && descriptor.binaryArchives.count != 0;
        [self note:[NSString stringWithFormat:@"a pipeline \"%@\" of %@ for tiles, to format %lu", descriptor.label ?: @"", name,
                                             (unsigned long)descriptor.colorAttachments[0].pixelFormat]];
        state = [[BroadcomV3D71RenderPipelineState alloc] initWithDevice:self tileDescriptor:descriptor drawn:drawn];
        missed = looking->missed;
        why = missed ? nil : state.refused;
    }
    if (missed || (why != nil && (told || state == nil))) {
        NSString *text = missed ? [NSString stringWithFormat:@"The pipeline of %@ is not in its binary archives.", name]
                                : [NSString stringWithFormat:@"The driver has no program for the function %@ of tiles: %@.", name, why];
        if (!missed) {
            [self say:text];
        }
        if (error != NULL) {
            *error = [NSError errorWithDomain:@"MTLRenderPipelineError" code:3 userInfo:@{NSLocalizedDescriptionKey : text}];
        }
        return nil;
    }
    if ((options & (MTLPipelineOptionBindingInfo | MTLPipelineOptionBufferTypeInfo)) != 0 && reflection != NULL) {
        *reflection = BroadcomV3D71ReflectionOfTile(self, descriptor, options);
    }
    return state;
}

// (these three are of the device's protocol, and Metal's base class has them)
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wobjc-protocol-method-implementation"

- (id<MTLRenderPipelineState>)newRenderPipelineStateWithTileDescriptor:(MTLTileRenderPipelineDescriptor *)descriptor options:(MTLPipelineOption)options
                                                             reflection:(MTLAutoreleasedRenderPipelineReflection *)reflection error:(NSError **)error
{
    return [self tilePipelineWithDescriptor:[descriptor copy] options:options reflection:reflection told:BroadcomV3D71TellsCaller() error:error];
}

- (void)newRenderPipelineStateWithTileDescriptor:(MTLTileRenderPipelineDescriptor *)descriptor options:(MTLPipelineOption)options
                               completionHandler:(MTLNewRenderPipelineStateWithReflectionCompletionHandler)handler
{
    descriptor = [descriptor copy];
    const BOOL told = BroadcomV3D71TellsCaller();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        MTLRenderPipelineReflection *reflection = nil;
        NSError *error = nil;
        id<MTLRenderPipelineState> state = [self tilePipelineWithDescriptor:descriptor options:options reflection:&reflection told:told error:&error];
        handler(state, reflection, error);
    });
}

// Private forms of the same

- (id<MTLRenderPipelineState>)newRenderPipelineStateWithTileDescriptor:(MTLTileRenderPipelineDescriptor *)descriptor error:(NSError **)error
{
    return [self tilePipelineWithDescriptor:[descriptor copy] options:MTLPipelineOptionNone reflection:NULL told:BroadcomV3D71TellsCaller() error:error];
}

- (void)newRenderPipelineStateWithTileDescriptor:(MTLTileRenderPipelineDescriptor *)descriptor completionHandler:(MTLNewRenderPipelineStateCompletionHandler)handler
{
    [self newRenderPipelineStateWithTileDescriptor:descriptor options:MTLPipelineOptionNone
                                 completionHandler:^(id<MTLRenderPipelineState> state, MTLRenderPipelineReflection *reflection, NSError *error) {
                                     handler(state, error);
                                 }];
}

#pragma clang diagnostic pop

@end

#pragma mark In a pass

@implementation BroadcomV3D71TileTables
@end

/// How many of the program's tiles the pass has, one way and the other
static MTLSize tilesOf(const struct Pass *pass)
{
    return MTLSizeMake((pass->width + pass->metalWidth - 1) / pass->metalWidth, (pass->height + pass->metalHeight - 1) / pass->metalHeight, pass->layers);
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wobjc-protocol-method-implementation"
@implementation BroadcomV3D71RenderCommandEncoder (TileFunctions)

- (uint32_t)bytesLent DIRECT
{
    return (uint32_t)((MIN(_descriptor.threadgroupMemoryLength, (NSUInteger)1 << 28) + 15) / 16 * 16); // of each tile
}

- (BOOL)word:(uint32_t)which ofTiles:(uint32_t *)word DIRECT
{
    if (_pass.metalWidth == 0 || _pass.metalHeight == 0) {
        _lacking = [NSString stringWithFormat:@"its function asks about the pass's tiles, and those are of %lu x %lu pixels, which is no size that Metal has: 16 or 32 each way",
                                              (unsigned long)_descriptor.tileWidth, (unsigned long)_descriptor.tileHeight];
        return NO;
    }
    if (which >= V3DC_THREADGROUP_WORD) {
        const uint32_t index = which - V3DC_THREADGROUP_WORD;
        *word = index < 31 ? _lent[index] : 0;
        if (*word == 0) {
            _lacking = _lentWhy ?: [NSString stringWithFormat:@"the threadgroup memory at index %u that its function uses has no length (setThreadgroupMemoryLength:offset:atIndex:)", index];
            return NO;
        }
        _lentUsed = YES;
        return YES;
    }
    const MTLSize tiles = tilesOf(&_pass);
    switch ((enum v3dc_tile_word)(which - V3DC_TILE_WORD)) {
    case V3DC_TILE_LAST_X: *word = _pass.metalWidth - 1; break;
    case V3DC_TILE_LAST_Y: *word = _pass.metalHeight - 1; break;
    case V3DC_TILE_WIDE: *word = (uint32_t)__builtin_ctz(_pass.metalWidth); break;
    case V3DC_TILE_HIGH: *word = (uint32_t)__builtin_ctz(_pass.metalHeight); break;
    case V3DC_TILES_ACROSS: *word = (uint32_t)tiles.width; break;
    case V3DC_TILES_DOWN: *word = (uint32_t)tiles.height; break;
    case V3DC_TILE_BYTES: *word = [self bytesLent]; break;
    }
    return YES;
}

/// Memory that a pass has for each of its tiles, as long as it lasts. What was in it before is nobody's: Metal says nothing of it
- (void)setThreadgroupMemoryLength:(NSUInteger)length offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    if (index >= 31 || _ended || _lost) {
        return;
    }
    _bound = YES;
    _lent[index] = 0;
    _lentWhy = nil;
    const uint32_t whole = [self bytesLent];
    if (length == 0) {
        return;
    }
    if (_isPart) {
        _lentWhy = @"threadgroup memory of a pass in an encoder of a parallel encoder is not written";
    } else if (length > whole || offset > whole - length || offset % 16 != 0) {
        _lentWhy = [NSString stringWithFormat:@"%lu bytes of threadgroup memory from %lu on are not in the %lu that the pass has for a tile (threadgroupMemoryLength), or begin at no multiple of 16",
                                              (unsigned long)length, (unsigned long)offset, (unsigned long)_descriptor.threadgroupMemoryLength];
    } else if (_pass.metalWidth != 0 && _pass.metalHeight != 0) {
        if (_lentMemory == nil) {
            const MTLSize tiles = tilesOf(&_pass);
            _lentMemory = (BroadcomV3D71Buffer *)[_device newBufferWithLength:(uint64_t)whole * tiles.width * tiles.height * tiles.depth options:MTLResourceStorageModePrivate];
            if (_lentMemory != nil) {
                [_kept addObject:_lentMemory];
            }
        }
        if (_lentMemory == nil) {
            _lentWhy = [NSString stringWithFormat:@"there is no memory for the %u bytes of threadgroup memory of each of the pass's tiles", whole];
        } else {
            _lent[index] = (uint32_t)(_lentMemory.address + offset);
        }
    }
}

- (BroadcomV3D71TileTables *)ofTiles DIRECT
{
    return _ofTiles = _ofTiles ?: [BroadcomV3D71TileTables new];
}

- (void)setTileBytes:(const void *)bytes length:(NSUInteger)length atIndex:(NSUInteger)index
{
    BroadcomV3D71TileTables *t = [self ofTiles];
    if ([self bind:t->buffers bytes:bytes length:length atIndex:index]) {
        t->offsets[index] = 0;
    }
}

- (void)setTileBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    BroadcomV3D71TileTables *t = [self ofTiles];
    [self bind:t->buffers buffer:buffer offset:offset atIndex:index];
    t->offsets[index < 31 ? index : 31] = (uint32_t)offset;
}

- (void)setTileVisibleFunctionTable:(id<MTLVisibleFunctionTable>)table atBufferIndex:(NSUInteger)index
{
    [self setTileBuffer:(BroadcomV3D71FunctionTable *)table offset:0 atIndex:index];
}

- (void)setTileVisibleFunctionTables:(const id<MTLVisibleFunctionTable> __unsafe_unretained[])tables withBufferRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setTileVisibleFunctionTable:tables[i] atBufferIndex:range.location + i];
    }
}

- (void)setTileBufferOffset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    BroadcomV3D71TileTables *t = [self ofTiles];
    if (index < 31 && t->buffers[index].bound) {
        [self move:&t->buffers[index] from:t->offsets[index] to:offset];
        t->offsets[index] = (uint32_t)offset;
    }
}

- (void)setTileBuffers:(const id<MTLBuffer> __unsafe_unretained[])buffers offsets:(const NSUInteger[])offsets withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setTileBuffer:buffers[i] offset:offsets[i] atIndex:range.location + i];
    }
}

- (void)setTileTexture:(id<MTLTexture>)texture atIndex:(NSUInteger)index
{
    [self bind:&[self ofTiles]->textures texture:texture atIndex:index];
}

- (void)setTileTextures:(const id<MTLTexture> __unsafe_unretained[])textures withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setTileTexture:textures[i] atIndex:range.location + i];
    }
}

- (void)setTileSamplerState:(id<MTLSamplerState>)sampler atIndex:(NSUInteger)index
{
    [self bind:&[self ofTiles]->textures sampler:sampler atIndex:index];
}

- (void)setTileSamplerStates:(const id<MTLSamplerState> __unsafe_unretained[])samplers withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setTileSamplerState:samplers[i] atIndex:range.location + i];
    }
}

- (void)setTileSamplerState:(id<MTLSamplerState>)sampler lodMinClamp:(float)least lodMaxClamp:(float)greatest atIndex:(NSUInteger)index
{
    [self bind:&[self ofTiles]->textures sampler:sampler least:least greatest:greatest atIndex:index];
}

- (void)setTileSamplerStates:(const id<MTLSamplerState> __unsafe_unretained[])samplers lodMinClamps:(const float[])least lodMaxClamps:(const float[])greatest withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setTileSamplerState:samplers[i] lodMinClamp:least[i] lodMaxClamp:greatest[i] atIndex:range.location + i];
    }
}

/// Why nothing is dispatched as it is asked for, or nil
- (NSString *)whyNoTiles:(MTLSize)size DIRECT
{
    if (_pipeline == nil || _pipeline.of == kOfDraws) {
        return _pipeline == nil ? @"it is a dispatch over the pass's tiles, and no pipeline is set" : @"it is a dispatch over the pass's tiles, and its pipeline is one for draws";
    }
    if (_pass.samples4) {
        return @"it is a dispatch over the tiles of a pass of several samples a pixel, which is not written";
    }
    if (_pass.metalWidth == 0 || _pass.metalHeight == 0) {
        return [NSString stringWithFormat:@"it is a dispatch over tiles of %lu x %lu pixels, which is no size that Metal has: 16 or 32 each way", (unsigned long)_descriptor.tileWidth,
                                          (unsigned long)_descriptor.tileHeight];
    }
    NSString *name = _pipeline.descriptor.fragmentFunction.name;
    if (size.width != _pass.metalWidth || size.height != _pass.metalHeight || size.depth != 1) {
        return [NSString stringWithFormat:@"it runs %@ for %lu x %lu x %lu threads of a tile of %u x %u pixels: only a thread for each pixel is written", name,
                                          (unsigned long)size.width, (unsigned long)size.height, (unsigned long)size.depth, _pass.metalWidth, _pass.metalHeight];
    }
    const MTLSize fixed = _pipeline.requiredThreadsPerTileThreadgroup;
    if (fixed.width * fixed.height * fixed.depth != 0 && (fixed.width != size.width || fixed.height != size.height || fixed.depth != size.depth)) {
        return [NSString stringWithFormat:@"it runs %@ for %lu x %lu threads of a tile, and its pipeline is for %lu x %lu (requiredThreadsPerThreadgroup)", name,
                                          (unsigned long)size.width, (unsigned long)size.height, (unsigned long)fixed.width, (unsigned long)fixed.height];
    }
    // Apple's GPUs run all threads of the tiles over the picture's edges, too (an M4 does). Here there is a thread for each pixel, which nobody sees but by what they write into memory
    const struct v3dc_pipeline *programs = _pipelineDrawing != NULL ? _pipelineDrawing->programs : NULL;
    if (_pipeline.of == kOfTileKernel && programs != NULL && (programs->fragment_written | programs->fragment_images | programs->threadgroup_buffers) != 0
        && (_pass.width % _pass.metalWidth != 0 || _pass.height % _pass.metalHeight != 0)) {
        return [NSString stringWithFormat:@"it runs %@, which writes memory, in a pass of %u x %u pixels, whose last tiles go over its edges: threads outside the picture are not written",
                                          name, _pass.width, _pass.height];
    }
    return nil;
}

/// A function for all pixels of the pass, after the draws until now and before those that follow
- (void)dispatchThreadsPerTile:(MTLSize)size
{
    if (_ended || _lost || size.width * size.height * size.depth == 0) {
        return;
    }
    NSString *why = [self whyNoTiles:size];
    if (why != nil) {
        [self leftOut:why];
        return;
    }
    // It waits for what the draws before wrote, and the draws after wait for what it writes. Attachments are not in that: nobody may sample them in the same pass
    const struct v3dc_pipeline *programs = _pipelineDrawing != NULL ? _pipelineDrawing->programs : NULL;
    const MTLRenderStages all = MTLRenderStageVertex | MTLRenderStageFragment;
    [self memoryBarrierWithScope:(_stored != nil ? MTLBarrierScopeBuffers : 0) | (_imaged != nil ? MTLBarrierScopeTextures : 0) afterStages:all beforeStages:all];

    // What the program set for draws, which a dispatch does not go by
    struct {
        struct Bound buffers[31];
        struct BroadcomV3D71Textures textures;
        MTLViewport viewports[kMostViewports];
        MTLScissorRect scissors[kMostViewports];
        uint32_t viewportCount, scissorCount, viewCount, visibility;
        MTLCullMode cull;
        MTLTriangleFillMode fill;
        MTLDepthClipMode clip;
        float bias[3], bounds[2];
        BOOL pixels;
    } before;
    memcpy(before.buffers, _fragmentBuffers, sizeof(before.buffers));
    memcpy((void *)&before.textures, (const void *)&_fragmentTextures, sizeof(before.textures));
    memcpy(before.viewports, _viewports, sizeof(before.viewports));
    memcpy(before.scissors, _scissors, sizeof(before.scissors));
    before.viewportCount = _viewportCount;
    before.scissorCount = _scissorCount;
    before.viewCount = _viewCount;
    before.visibility = _visibilityAddress;
    before.cull = _cull;
    before.fill = _fill;
    before.clip = _depthClip;
    memcpy(before.bias, (float[]){_depthBias, _depthSlope, _depthBiasClamp}, sizeof(before.bias));
    memcpy(before.bounds, (float[]){_depthLeast, _depthGreatest}, sizeof(before.bounds));
    BroadcomV3D71DepthStencilState *const tests = _depthStencil;
    before.pixels = _pixels;

    BroadcomV3D71TileTables *const t = [self ofTiles];
    memcpy(_fragmentBuffers, t->buffers, sizeof(_fragmentBuffers));
    memcpy((void *)&_fragmentTextures, (const void *)&t->textures, sizeof(_fragmentTextures));
    _viewports[0] = (MTLViewport){0, 0, _pass.width, _pass.height, 0, 1};
    _scissors[0] = (MTLScissorRect){0, 0, _pass.width, _pass.height};
    _viewportCount = _scissorCount = _viewCount = 1;
    _visibilityAddress = 0;
    _cull = MTLCullModeNone;
    _fill = MTLTriangleFillModeFill;
    _depthClip = MTLDepthClipModeClip;
    _depthBias = _depthSlope = _depthBiasClamp = 0;
    _depthLeast = 0;
    _depthGreatest = 1;
    _pixels = NO;
    _depthStencil = nil;
    _pipelineWithoutPixels = NO;
    [self forgetsWhatIsBound];
    _apartOf = NULL;
    _ports = kPortsUnknown;
    [self turnToViewport:0];
    [self looksForRare];
    _stateChanged = kToldEverything;
    [self draw:MTLPrimitiveTypeTriangle first:0 count:3 instances:1 indices:nil indexType:MTLIndexTypeUInt16 indexOffset:0 baseVertex:0 baseInstance:0];

    memcpy(_fragmentBuffers, before.buffers, sizeof(_fragmentBuffers));
    memcpy((void *)&_fragmentTextures, (const void *)&before.textures, sizeof(_fragmentTextures));
    memcpy(_viewports, before.viewports, sizeof(_viewports));
    memcpy(_scissors, before.scissors, sizeof(_scissors));
    _viewportCount = before.viewportCount;
    _scissorCount = before.scissorCount;
    _viewCount = before.viewCount;
    _visibilityAddress = before.visibility;
    if (_visibilityAddress != 0) { // (if the pass was cut for this, the job from here on counts there too)
        _visibilitySlots = _visibilitySlots ?: [NSMutableIndexSet indexSet];
        [_visibilitySlots addIndex:_visibilityOffset];
    }
    _cull = before.cull;
    _fill = before.fill;
    _depthClip = before.clip;
    _depthBias = before.bias[0];
    _depthSlope = before.bias[1];
    _depthBiasClamp = before.bias[2];
    _depthLeast = before.bounds[0];
    _depthGreatest = before.bounds[1];
    _depthStencil = tests;
    _pixels = before.pixels;
    _pipelineWithoutPixels = _pipeline.withoutVertices;
    [self forgetsWhatIsBound];
    _apartOf = NULL;
    _ports = kPortsUnknown;
    [self turnToViewport:0];
    [self looksForRare];
    _stateChanged = kToldEverything;

    programs = _pipelineDrawing != NULL ? _pipelineDrawing->programs : programs;
    if (programs != NULL && (programs->fragment_written | programs->fragment_images | programs->threadgroup_buffers) != 0) {
        [self memoryBarrierWithScope:(programs->fragment_written != 0 ? MTLBarrierScopeBuffers : 0) | (programs->fragment_images != 0 ? MTLBarrierScopeTextures : 0)
                         afterStages:all beforeStages:all];
    }
}

@end
#pragma clang diagnostic pop
