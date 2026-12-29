// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71ListedDraws.m
//  BroadcomV3D71MTLDriver
//
//  Lists of draws in a render pass (executeCommandsInBuffer:). What is in a list may change until the job runs: a copy or a reset of the same command buffer
//  changes it, and a program may write it until the commit. So the encoder leaves a place in the binner's list that does nothing, and notes what was set
//  there. When the job runs it makes the draws as if they were encoded at that place, by the same methods, into a list of its own, to which the place
//  branches and which branches back.
//
//  What a pass has to know before is known only then: so much as the draws reach of the picture, what they sample and what they write goes to the job when they
//  are made. A pass cannot be cut in two any more, though, which is what a barrier for something that the same pass wrote needs here. So it is cut before a
//  list that comes after a barrier, and before what comes after a list and a barrier; a barrier within a list is refused if a draw needs it.
//

#import "BroadcomV3D71RenderPassInside.h"
#import "BroadcomV3D71CommandList.h"

// What the program had set, in the encoder and at the place of a list: plain numbers, and objects that the pass keeps
#define EACH_SET(DO)                                                                                                               \
    DO(_asked) DO(_viewports) DO(_scissors) DO(_viewportCount) DO(_scissorCount) DO(_viewCount) DO(_views) DO(_cull) DO(_winding)  \
    DO(_depthClip) DO(_fill) DO(_blendColour) DO(_alphaReference) DO(_stencilFront) DO(_stencilBack) DO(_depthBias) DO(_depthSlope) DO(_depthBiasClamp) \
    DO(_lineWidth) DO(_depthLeast) DO(_depthGreatest) DO(_visibilityAddress) DO(_vertexBuffers) DO(_fragmentBuffers)               \
    DO(_vertexTextures) DO(_fragmentTextures) DO(_vertexOffsets) DO(_fragmentOffsets) DO(_vertexStrides) DO(_lastProvokes)         \
    DO(_moves) DO(_pixels) DO(_places) DO(_behindLists) DO(_barredDraws) DO(_namedUntil) DO(_lent)

/// A place in the binner's list for the draws of a list
@interface BroadcomV3D71ListPlace : NSObject {
@public
    BroadcomV3D71CommandList *list;
    NSRange range;
    BroadcomV3D71Buffer *from; // the range is in this buffer when the job runs; nil: it is not
    NSUInteger offset;
    BOOL unwritten;            // the list was so when this was encoded: the program may put it into an argument buffer again, with success, before the job runs
    uint8_t *branch;           // V3D71_BRANCH_length bytes that do nothing until the draws are made
    uint32_t after;            // the GPU's address of what follows them
    BroadcomV3D71RenderPipelineState *_pipeline;
    BroadcomV3D71DepthStencilState *_depthStencil;
    __unsafe_unretained id<MTLRenderPipelineState> _asked;
    MTLViewport _viewports[kMostViewports];
    MTLScissorRect _scissors[kMostViewports];
    uint32_t _viewportCount, _scissorCount, _viewCount;
    MTLVertexAmplificationViewMapping _views[kBroadcomV3D71MostViews];
    MTLCullMode _cull;
    MTLWinding _winding;
    MTLDepthClipMode _depthClip;
    MTLTriangleFillMode _fill;
    float _blendColour[4], _alphaReference;
    uint32_t _stencilFront, _stencilBack;
    float _depthBias, _depthSlope, _depthBiasClamp, _lineWidth, _depthLeast, _depthGreatest;
    uint32_t _visibilityAddress;
    struct Bound _vertexBuffers[kBroadcomV3D71NoVertexBuffer + 1], _fragmentBuffers[31];
    struct BroadcomV3D71Textures _vertexTextures, _fragmentTextures;
    uint32_t _vertexOffsets[32], _fragmentOffsets[32], _vertexStrides[32];
    BOOL _lastProvokes, _moves, _pixels, _behindLists, _barredDraws;
    BroadcomV3D71ComputeSet *sets[2]; // for draws of meshes: what is set for their functions, or nil for nothing
    uint8_t _places[8];
    uint32_t _lent[31];
    uint32_t _namedUntil; // what is named for the pass after it does not count for its draws
    // (of a part of a parallel pass, which cannot be cut: a draw that needs it is told)
    NSArray<id<MTLTexture>> *_behindTextures;
    NSArray<BroadcomV3D71Buffer *> *_behindBuffers, *_behindUnder;
}
@end

@implementation BroadcomV3D71ListPlace
@end

void BroadcomV3D71NamedAfter(NSArray<BroadcomV3D71ListPlace *> *places, uint32_t said)
{
    for (BroadcomV3D71ListPlace *place in places) {
        place->_namedUntil += said;
    }
}

/// Whether some of the buffer's memory is in one of these
static BOOL isIn(BroadcomV3D71Buffer *buffer, NSArray<BroadcomV3D71Buffer *> *buffers)
{
    for (BroadcomV3D71Buffer *b in buffer != nil ? buffers : nil) {
        if (BroadcomV3D71Overlap(b, buffer)) {
            return YES;
        }
    }
    return NO;
}

// (two of them are of the encoder's protocol, the rest of which is elsewhere)
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wobjc-protocol-method-implementation"
@implementation BroadcomV3D71RenderCommandEncoder (ListedDraws)

- (void)executeCommandsInBuffer:(id<MTLIndirectCommandBuffer>)list withRange:(NSRange)range
{
    [self runs:(BroadcomV3D71CommandList *)list range:range from:nil offset:0];
}

- (void)executeCommandsInBuffer:(id<MTLIndirectCommandBuffer>)list indirectBuffer:(id<MTLBuffer>)buffer indirectBufferOffset:(NSUInteger)offset
{
    if (![(id)buffer isKindOfClass:[BroadcomV3D71Buffer class]] || offset > buffer.length || buffer.length - offset < sizeof(MTLIndirectCommandBufferExecutionRange)) {
        [self leftOut:@"a list of commands has its range in a buffer that is too short, or none"];
        return;
    }
    [self runs:(BroadcomV3D71CommandList *)list range:NSMakeRange(0, 0) from:(BroadcomV3D71Buffer *)buffer offset:offset];
}

/// Whether the draws of a list may write buffers or textures, as far as that is known before the job runs
- (BOOL)writesInList:(BroadcomV3D71CommandList *)list
{
    const struct BroadcomV3D71Drawing *drawing = list.descriptor.inheritPipelineState ? _pipelineDrawing : NULL;
    return drawing == NULL || (drawing->programs->vertex_written | drawing->programs->fragment_written | drawing->programs->vertex_images
                               | drawing->programs->fragment_images | drawing->programs->threadgroup_buffers) != 0;
}

- (void)runs:(BroadcomV3D71CommandList *)list range:(NSRange)range from:(BroadcomV3D71Buffer *)from offset:(NSUInteger)offset
{
    if (_ended || _lost) {
        return;
    }
    if (![list isKindOfClass:[BroadcomV3D71CommandList class]] || list.dispatches || ![list has:range]) {
        [self leftOut:![list isKindOfClass:[BroadcomV3D71CommandList class]] ? @"a list of commands is none of this device's"
                     : list.dispatches ? @"a list of commands in a render pass is one of dispatches"
                                       : @"a list of commands has fewer than the pass wants of it"];
        return;
    }
    if (range.length == 0 && from == nil) {
        return;
    }
    // A list that functions of this pass write is made into draws after they have run: in a pass of its own
    const BOOL written = [_writtenLists containsObject:list];
    if (written && _isPart) {
        [self leftOut:@"a list of commands is written by the functions of a parallel pass that runs it, which cannot be cut in two"];
        return;
    }
    // What the list reads is not known now, and later the pass cannot be cut
    if (!_isPart && (_behindTextures != nil || _behindBuffers != nil || _behindUnder != nil || _behindLists || _behindReads || _behindShown || _behindLooked || _behindLent || written || (_behindDrawn && [self writesInList:list])
                     || (_barredDraws && list.meshes)) && ![self beginAgain]) {
        return;
    }
    uint32_t after = 0;
    uint8_t *branch = [self placeForBranch:&after];
    if (branch == NULL) {
        return;
    }
    BroadcomV3D71ListPlace *place = [BroadcomV3D71ListPlace new];
    place->list = list;
    place->range = range;
    place->from = from;
    place->unwritten = list.unwritten;
    place->offset = offset;
    place->branch = branch;
    place->after = after;
    place->_pipeline = _pipeline;
    place->_depthStencil = _depthStencil;
    place->_behindTextures = _behindTextures;
    place->_behindBuffers = _behindBuffers;
    place->_behindUnder = _behindUnder;
#define KEEP(what)                                                                          \
    _Static_assert(sizeof(place->what) == sizeof(self->what), "the same in both");          \
    memcpy((void *)&place->what, (const void *)&self->what, sizeof(self->what));
    EACH_SET(KEEP)
#undef KEEP
    for (int i = 0; i < 2 && list.meshes; i++) {
        place->sets[i] = [_stages[i] whatIsSet];
    }
    [_kept addObject:list];
    if (from != nil) {
        [_kept addObject:from];
    }
    _lists = _lists ?: [NSMutableArray new];
    [_lists addObject:place];
    _listsWrite |= [self writesInList:list];
    // the next draw tells everything anew: the list's own draws were told something else
    _stateChanged = kToldEverything;
    _apartOf = NULL;
}

#pragma mark When the job runs

- (BOOL)makeListed:(NSArray<BroadcomV3D71ListPlace *> *)places ofJob:(BroadcomV3D71Job *)job keeping:(NSMutableArray *)kept
{
    if (![self takesUp:job keeping:kept]) {
        return NO;
    }
    NSArray *const sampled = job.sampled;
    _late = YES;
    _behindReads = _behindShown = _behindLooked = _behindDrawn = NO; // (of a barrier behind the list, maybe; and the pass was cut before the list if there was one before it)
    _ended = NO;
    _pass = job.pass;
    _keyed = nil;
    _patches = nil;
    _unsharedDraws = nil;
    _notes = [job.notes mutableCopy];
    _draws = YES; // the pass's list is begun: these are pieces of it
    for (BroadcomV3D71ListPlace *place in places) {
        [self makeListed:place];
    }
    for (BroadcomV3D71ListPlace *place in places) {
        if (isIn(place->from, _stored)) {
            [self leftOut:@"a list of commands has its range in a buffer that the same pass writes, which the processor reads before it"];
        }
    }
    // A picture that such a draw samples keeps the copy that it has for that while the pass draws into it, as after a barrier (jobDrawing:)
    NSMutableArray *copied = [job.copied mutableCopy];
    for (uint32_t i = 0; i < _pass.targets; i++) {
        BroadcomV3D71Texture *into = _pass.colours[i].storesCopy ? (BroadcomV3D71Texture *)_descriptor.colorAttachments[i].texture : nil;
        for (BroadcomV3D71Texture *texture in into != nil ? _sampled : nil) {
            if ((texture == into || BroadcomV3D71Overlap(texture, into)) && (sampled == nil || [sampled indexOfObjectIdenticalTo:texture] == NSNotFound)) {
                _pass.colours[i].storesCopy = NO;
                [copied removeObjectIdenticalTo:into];
                break;
            }
        }
    }
    job.copied = copied;
    job.notes = _notes;
    if (_keyed.count != 0) { // they are looked at after this, with those of the pass itself, when all that it writes is known
        job.keyed = BroadcomV3D71Joined(job.keyed, _keyed, nil);
    }
    if (_unsharedDraws.count != 0) { // likewise: how many vertices they have
        job.unshared = BroadcomV3D71Joined(job.unshared, _unsharedDraws, nil);
    }
    if (_patches.count != 0) { // and draws of meshes, whose own jobs have run by now
        job.patches = BroadcomV3D71Joined(job.patches, _patches, nil);
    }
    _keyed = nil;
    _patches = nil;
    _unsharedDraws = nil;
    [self handsBackTo:job];
    _ended = YES;
    _late = NO;
    if (!_lost && ![job drawsAsIn:&_pass]) {
        [self leftOut:@"a pass with lists of commands does not fit its memory"];
        _lost = YES;
    }
    return !_lost;
}

- (void)makeListed:(BroadcomV3D71ListPlace *)place
{
    NSRange range = place->range;
    if (place->from != nil) {
        MTLIndirectCommandBufferExecutionRange now;
        [place->from.memory syncWritten:YES]; // what the jobs before this one wrote is there
        memcpy(&now, place->from.bytes + place->offset, sizeof(now));
        range = NSMakeRange(now.location, now.length);
        if (![place->list has:range]) {
            [self leftOut:@"a list of commands has fewer than a buffer wants of it"];
            return;
        }
    }
    if (place->unwritten || place->list.unwritten) {
        [self leftOut:@"there was no memory for a list of commands that functions write, when it went into an argument buffer"];
        return;
    }
    BroadcomV3D71CommandList *list = [place->list commandsNow:range];
    const uint32_t start = list != nil ? [self nextCommand] : 0;
    if (start == 0) {
        _lost = YES;
        return;
    }
    // as if the encoder was at that place
    const uint32_t until = _namedUntil;
#define SET(what) memcpy((void *)&self->what, (const void *)&place->what, sizeof(self->what));
    EACH_SET(SET)
#undef SET
    [self takePipeline:place->_pipeline];
    _depthStencil = place->_depthStencil;
    _behindTextures = place->_behindTextures;
    _behindBuffers = place->_behindBuffers;
    _behindUnder = place->_behindUnder;
    _ports = kPortsUnknown;
    _apartOf = NULL;
    if (_namedUntil != until) { // the lists before it found others named. (Else they are noted already: hundreds, for each of hundreds of lists)
        _foundNamed = _foundEarly = _foundSpans = _foundSpansYet = NO;
    }
    _part = kWhole;
    _view = 0;
    [self looksForRare];
    [self turnToViewport:0];
    _stateChanged = kToldEverything; // where the list branches here the GPU has what the pass's last draw before was told
    if (!list.descriptor.inheritBuffers) {
        memset(_vertexBuffers, 0, sizeof(_vertexBuffers));
        memset(_fragmentBuffers, 0, sizeof(_fragmentBuffers));
        memset(_vertexStrides, 0, sizeof(_vertexStrides));
    }
    [self forgetsWhatIsBound];
    _setThen[0] = place->sets[0];
    _setThen[1] = place->sets[1];
    for (NSUInteger i = 0; i < range.length && !_lost; i++) {
        [self makeCommand:i of:list];
    }
    [self goOnAt:place->after];
    if (!_lost) {
        [self branch:place->branch to:start];
    }
}

/// The buffers of a command, in the place of those that the one before it had
- (void)take:(uint32_t)count buffers:(const struct BroadcomV3D71ListedBuffer *)listed objects:(__unsafe_unretained id const *)objects vertices:(BOOL)vertices
{
    struct Bound *bound = vertices ? _vertexBuffers : _fragmentBuffers;
    for (uint32_t i = 0; i < count; i++) {
        __unsafe_unretained BroadcomV3D71Buffer *buffer = objects[i];
        const BOOL same = buffer == nil ? !bound[i].bound : bound[i].bound && bound[i].buffer == buffer && bound[i].address == (uint32_t)listed[i].address;
        if (same && (!vertices || _vertexStrides[i] == listed[i].stride)) {
            continue; // draw after draw has the same, mostly
        }
        const NSUInteger offset = buffer != nil ? listed[i].address - buffer.gpuAddress : 0;
        if (vertices) {
            [self setVertexBuffer:buffer offset:offset attributeStride:listed[i].stride atIndex:i];
        } else {
            [self setFragmentBuffer:buffer offset:offset atIndex:i];
        }
    }
}

/// `objects`: those of the command's buffers
- (void)drawMeshesOf:(const struct BroadcomV3D71Listed *)command in:(BroadcomV3D71CommandList *)list objects:(__unsafe_unretained id const *)objects
{
    const uint32_t first = list.buffers + list.fragmentBuffers;
    const struct BroadcomV3D71ListedBuffer *buffers = list.descriptor.inheritBuffers ? NULL : BroadcomV3D71BuffersOf(command) + first;
    const uint32_t *lengths = (const uint32_t *)(BroadcomV3D71BuffersOf(command) + first + list.objectBuffers + list.meshBuffers);
    [[self stage:kOfObjects] takesUp:_setThen[kOfObjects] buffers:buffers count:list.objectBuffers objects:objects + first];
    for (uint32_t k = 0; k < list.lengths; k++) {
        if (lengths[k] != 0) {
            [[self stage:kOfObjects] setThreadgroupMemoryLength:lengths[k] atIndex:k];
        }
    }
    [[self stage:kOfMeshes] takesUp:_setThen[kOfMeshes] buffers:buffers != NULL ? buffers + list.objectBuffers : NULL count:list.meshBuffers
                            objects:objects + first + list.objectBuffers];
    [self drawMeshes:MTLSizeMake(command->grid[0], command->grid[1], command->grid[2]) threads:command->kind == kListedMeshThreads
              object:MTLSizeMake(command->group[0], command->group[1], command->group[2])
                mesh:MTLSizeMake(command->origin[0], command->origin[1], command->origin[2]) indirect:nil offset:0];
}

- (void)makeCommand:(NSUInteger)index of:(BroadcomV3D71CommandList *)list
{
    const struct BroadcomV3D71Listed *command = [list command:index];
    __unsafe_unretained id const *objects = [list objectsOf:index];
    if (command->waits != 0) {
        [self memoryBarrierWithScope:MTLBarrierScopeBuffers | MTLBarrierScopeTextures | MTLBarrierScopeRenderTargets
                         afterStages:MTLRenderStageVertex | MTLRenderStageFragment beforeStages:MTLRenderStageVertex | MTLRenderStageFragment];
    }
    if (command->kind == kListedNothing) {
        return;
    }
    NSString *why = [list whyNot:index];
    MTLIndirectCommandBufferDescriptor *inherits = list.descriptor;
    if (why == nil && !inherits.inheritPipelineState && objects[kListedPipeline] == nil) {
        why = @"it has no pipeline in its list of commands, nor does that take the encoder's";
    }
    if (why == nil && inherits.inheritPipelineState && _pipeline == nil) {
        why = @"its list of commands takes the encoder's pipeline, and there was none";
    }
    if (why == nil && command->kind == kListedIndices && objects[kListedIndexBuffer] == nil) {
        why = @"it has no index buffer in its list of commands";
    }
    if (why != nil) {
        [self leftOut:why];
        return;
    }
    if (!inherits.inheritPipelineState) {
        [self setRenderPipelineState:objects[kListedPipeline]];
    }
    if (!inherits.inheritBuffers) {
        const struct BroadcomV3D71ListedBuffer *buffers = BroadcomV3D71BuffersOf(command);
        [self take:list.buffers buffers:buffers objects:objects + kListedBuffers vertices:YES];
        [self take:list.fragmentBuffers buffers:buffers + list.buffers objects:objects + kListedBuffers + list.buffers vertices:NO];
    }
    // what a command does not say is as in a new encoder
    if (!inherits.inheritDepthStencilState) {
        [self setDepthStencilState:objects[kListedDepthStencil]];
    }
    if (!inherits.inheritDepthBias && (_depthBias != command->bias || _depthSlope != command->slope || _depthBiasClamp != command->clamp)) {
        [self setDepthBias:command->bias slopeScale:command->slope clamp:command->clamp];
    }
    if (!inherits.inheritDepthClipMode && _depthClip != command->depthClip) {
        [self setDepthClipMode:command->depthClip];
    }
    if (!inherits.inheritCullMode && _cull != command->cull) {
        [self setCullMode:command->cull];
    }
    if (!inherits.inheritFrontFacingWinding && _winding != command->winding) {
        [self setFrontFacingWinding:command->winding];
    }
    if (!inherits.inheritTriangleFillMode && _fill != command->fill) {
        [self setTriangleFillMode:command->fill];
    }
    if (command->kind == kListedMeshGroups || command->kind == kListedMeshThreads) {
        [self drawMeshesOf:command in:list objects:objects + kListedBuffers];
        return;
    }
    BroadcomV3D71Buffer *indices = command->kind == kListedIndices ? objects[kListedIndexBuffer] : nil;
    [self draw:command->primitive first:command->first count:command->count instances:command->instances indices:indices indexType:command->indexType
         indexOffset:indices != nil ? command->indices - indices.gpuAddress : 0 baseVertex:command->baseVertex baseInstance:command->baseInstance];
}

@end
#pragma clang diagnostic pop
