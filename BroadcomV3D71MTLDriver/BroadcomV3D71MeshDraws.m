// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71MeshDraws.m
//  BroadcomV3D71MTLDriver
//
//  Draws of meshes in a render pass (BroadcomV3D71Mesh.h). The encoder has a compute encoder for each of the two stages, which has what the program sets for
//  it and makes its jobs. Those go into the command buffer before the job of the pass, so that what they write is there when the pass begins; as Metal has it
//  for vertex functions. A draw in the pass's list is a place that does nothing until its jobs have run: it branches then to draws of instances, one for the
//  meshes that follow each other with the same number of primitives.
//

#import "BroadcomV3D71RenderPassInside.h"
#import "BroadcomV3D71Compute.h"
#import "BroadcomV3D71Memory.h"

/// The buffer or the texture has memory of one of these
static BOOL overlapsAny(id<MTLResource> resource, NSArray<id<MTLResource>> *written)
{
    for (id<MTLResource> w in written) {
        if (w == resource || BroadcomV3D71Overlap(w, resource)) {
            return YES;
        }
    }
    return NO;
}

// (the rest of the encoder's protocol is elsewhere)
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wobjc-protocol-method-implementation"
@implementation BroadcomV3D71RenderCommandEncoder (Meshes)

- (BOOL)kernelOf:(BroadcomV3D71Job *)job behind:(BOOL)behind
{
    if (behind && ![self beginAgain]) {
        return NO;
    }
    if (_late) {
        NSError *error = [job run];
        [_ranIn settles:YES]; // (as after any job but a dispatch: what comes looks at memory)
        if (error != nil) {
            [_ranIn lacks:error.localizedDescription code:(MTLCommandBufferError)error.code];
            [_device say:error.localizedDescription];
        }
        return error == nil;
    }
    if (_isPart) {
        _meshJobs = _meshJobs ?: [NSMutableArray new];
        [_meshJobs addObject:job];
    } else {
        [_buffer addInside:job];
    }
    return YES;
}

- (BroadcomV3D71ComputeCommandEncoder *)stage:(int)which
{
    if (_stages[which] == nil && !_ended) {
        _stages[which] = [[BroadcomV3D71ComputeCommandEncoder alloc] initInside:_buffer ?: _ranIn what:@"a draw of meshes"];
    }
    return _stages[which];
}

/// Whether the jobs of a draw have to be behind the draws until now: there was a barrier, and they read what those wrote, or write what those may read, or
/// nobody can tell. `jobs` keep all that is set for their functions, whether these have a use for it or not.
- (BOOL)goesBehind:(NSArray<BroadcomV3D71Job *> *)jobs writes:(BOOL)writes DIRECT
{
    if (_behindLists || (_barredDraws && writes)) {
        return YES;
    }
    if (_behindTextures == nil && _behindBuffers == nil && _behindUnder == nil) {
        return NO;
    }
    // They may read by addresses that they find in memory, of buffers that nobody named. Where the pass cannot be cut that goes by what is named.
    if ((!_isPart && !_late) || _usedCount != 0 || (_buffer ?: _ranIn).hasResidencySets) {
        return YES;
    }
    for (BroadcomV3D71Job *job in jobs) {
        for (id kept in job.resources) {
            const BOOL texture = [kept isKindOfClass:[BroadcomV3D71Texture class]];
            if ((texture || [kept isKindOfClass:[BroadcomV3D71Buffer class]])
                && (overlapsAny(kept, _behindTextures) || overlapsAny(kept, _behindBuffers) || overlapsAny(kept, _behindUnder))) {
                return YES;
            }
        }
    }
    return NO;
}

- (void)drawMeshes:(MTLSize)grid threads:(BOOL)threads object:(MTLSize)object mesh:(MTLSize)mesh indirect:(BroadcomV3D71Buffer *)indirect
            offset:(NSUInteger)offset
{
    if (_ended || _lost) {
        return;
    }
    __unsafe_unretained BroadcomV3D71MeshPipeline *const meshes = _pipeline.meshes;
    if (meshes == nil) {
        [self leftOut:_pipeline == nil ? @"it draws meshes, and no pipeline is set"
                                       : [NSString stringWithFormat:@"it draws meshes, and its pipeline of %@ and %@ has no mesh function", _pipeline.descriptor.vertexFunction.name,
                                                                    _pipeline.descriptor.fragmentFunction.name ?: @"nothing"]];
        return;
    }
    if (_viewCount > 1) {
        [self leftOut:@"a mesh drawn for several views (setVertexAmplificationCount:), which is not written"];
        return;
    }
    if (_pixels) {
        [self leftOut:@"a mesh whose positions are pixels (setViewportTransformEnabled:), which is not written"];
        return;
    }
    // Threads of a grid that is no multiple of the threadgroup: an object function's threadgroups at its end are smaller, a mesh function's are left out
    const BOOL objects = meshes.object != nil;
    const MTLSize each = objects ? object : mesh;
    MTLSize groups = grid;
    uint8_t bounded = 0;
    if (threads && each.width * each.height * each.depth != 0) { // (without a size the job says what is wrong)
        const MTLSize more = objects ? MTLSizeMake(each.width - 1, each.height - 1, each.depth - 1) : MTLSizeMake(0, 0, 0);
        groups = MTLSizeMake((grid.width + more.width) / each.width, (grid.height + more.height) / each.height, (grid.depth + more.depth) / each.depth);
        bounded = objects ? BroadcomV3D71Cut(grid, groups, each) : 0;
    }
    if (indirect == nil && (groups.width == 0 || groups.height == 0 || groups.depth == 0)) {
        return;
    }
    if (MAX(MAX(groups.width, groups.height), groups.depth) > UINT32_MAX) {
        [self leftOut:@"it has more threadgroups than the GPU counts"];
        return;
    }
    if (_rarely || _isPart) { // what the pipeline's own programs read
        BroadcomV3D71PatchDraw *none = [BroadcomV3D71PatchDraw new];
        [self goBehind:meshes.corners == 1 ? MTLPrimitiveTypePoint : meshes.corners == 2 ? MTLPrimitiveTypeLine : MTLPrimitiveTypeTriangle indices:nil indirect:indirect
                 patch:none];
    }

    BroadcomV3D71MeshDraw *draw = [BroadcomV3D71MeshDraw new];
    draw->device = _device;
    draw->pipeline = meshes;
    draw->total = _meshTotal = _meshTotal ?: [BroadcomV3D71MeshTotal new];
    draw->addresses = [NSMutableData new];
    if (indirect != nil) {
        [_kept addObject:indirect];
    }
    NSMutableArray *named = nil, *written = nil;
    for (uint32_t k = 0; k < _usedCount; k++) {
        if (_late && _used[k].said > _namedUntil) {
            continue; // after the list whose draws are made
        }
        named = named ?: [NSMutableArray new];
        [named addObject:_used[k].object];
        if (_used[k].written != 0 && [_used[k].object isKindOfClass:[BroadcomV3D71Buffer class]]) {
            written = written ?: [NSMutableArray new];
            [written addObject:_used[k].object];
        }
    }
    NSMutableArray<BroadcomV3D71Job *> *jobs = [NSMutableArray new];
    BOOL writes = NO;
    for (int which = objects ? kOfObjects : kOfMeshes; which >= kOfMeshes; which--) {
        BroadcomV3D71ComputeCommandEncoder *encoder = [self stage:which];
        BroadcomV3D71MeshStage *stage = [draw stageOfObjects:which == kOfObjects];
        const BOOL first = which == kOfObjects || !objects; // whose threadgroups the draw says
        [encoder setComputePipelineState:which == kOfObjects ? meshes.object : meshes.mesh];
        [encoder keepsOnly:named written:written];
        BroadcomV3D71Job *job = [encoder jobOf:first ? groups : MTLSizeMake(1, 1, 1) threads:which == kOfObjects ? object : mesh grid:first && threads ? grid : MTLSizeMake(0, 0, 0)
                                       bounded:first ? bounded : 0 indirect:first ? indirect : nil offset:offset byThreads:NO stage:stage];
        if (job == nil) {
            return; // which has been told
        }
        writes |= stage->writes;
        [jobs addObject:job];
    }
    BOOL behind = [self goesBehind:jobs writes:writes];
    for (BroadcomV3D71Job *job in jobs) {
        if (![self kernelOf:job behind:behind]) {
            return;
        }
        behind = NO;
    }
    if (_pipeline.withoutPixels) {
        return; // it was for what its functions write
    }
    BroadcomV3D71PatchDraw *patch = [BroadcomV3D71PatchDraw new];
    patch->mesh = draw;
    [self drawEverywhere:patch];
}

- (void)drawMeshThreadgroups:(MTLSize)groups threadsPerObjectThreadgroup:(MTLSize)object threadsPerMeshThreadgroup:(MTLSize)mesh
{
    [self drawMeshes:groups threads:NO object:object mesh:mesh indirect:nil offset:0];
}

- (void)drawMeshThreads:(MTLSize)threads threadsPerObjectThreadgroup:(MTLSize)object threadsPerMeshThreadgroup:(MTLSize)mesh
{
    [self drawMeshes:threads threads:YES object:object mesh:mesh indirect:nil offset:0];
}

- (void)drawMeshThreadgroupsWithIndirectBuffer:(id<MTLBuffer>)buffer indirectBufferOffset:(NSUInteger)offset
                   threadsPerObjectThreadgroup:(MTLSize)object threadsPerMeshThreadgroup:(MTLSize)mesh
{
    if (![(id)buffer isKindOfClass:[BroadcomV3D71Buffer class]] || buffer.length < sizeof(MTLDispatchThreadgroupsIndirectArguments)
        || offset > buffer.length - sizeof(MTLDispatchThreadgroupsIndirectArguments)) {
        [self leftOut:@"the buffer of an indirect draw of meshes is too short, or none"];
        return;
    }
    [self drawMeshes:MTLSizeMake(0, 0, 0) threads:NO object:object mesh:mesh indirect:(BroadcomV3D71Buffer *)buffer offset:offset];
}

#pragma mark What the program sets for the two stages

#define STAGE(Name, which)                                                                                                                                         \
    -(void)set##Name##Bytes : (const void *)bytes length : (NSUInteger)length atIndex : (NSUInteger)index                                                          \
    {                                                                                                                                                              \
        [[self stage:which] setBytes:bytes length:length atIndex:index];                                                                                           \
    }                                                                                                                                                              \
    -(void)set##Name##Buffer : (id<MTLBuffer>)buffer offset : (NSUInteger)offset atIndex : (NSUInteger)index                                                       \
    {                                                                                                                                                              \
        [[self stage:which] setBuffer:buffer offset:offset atIndex:index];                                                                                         \
    }                                                                                                                                                              \
    -(void)set##Name##BufferOffset : (NSUInteger)offset atIndex : (NSUInteger)index                                                                                \
    {                                                                                                                                                              \
        [[self stage:which] setBufferOffset:offset atIndex:index];                                                                                                 \
    }                                                                                                                                                              \
    -(void)set##Name##Buffers : (const id<MTLBuffer> __unsafe_unretained[])buffers offsets : (const NSUInteger[])offsets withRange : (NSRange)range                \
    {                                                                                                                                                              \
        [[self stage:which] setBuffers:buffers offsets:offsets withRange:range];                                                                                   \
    }                                                                                                                                                              \
    -(void)set##Name##Texture : (id<MTLTexture>)texture atIndex : (NSUInteger)index                                                                                \
    {                                                                                                                                                              \
        [[self stage:which] setTexture:texture atIndex:index];                                                                                                     \
    }                                                                                                                                                              \
    -(void)set##Name##Textures : (const id<MTLTexture> __unsafe_unretained[])textures withRange : (NSRange)range                                                   \
    {                                                                                                                                                              \
        [[self stage:which] setTextures:textures withRange:range];                                                                                                 \
    }                                                                                                                                                              \
    -(void)set##Name##SamplerState : (id<MTLSamplerState>)sampler atIndex : (NSUInteger)index                                                                      \
    {                                                                                                                                                              \
        [[self stage:which] setSamplerState:sampler atIndex:index];                                                                                                \
    }                                                                                                                                                              \
    -(void)set##Name##SamplerStates : (const id<MTLSamplerState> __unsafe_unretained[])samplers withRange : (NSRange)range                                         \
    {                                                                                                                                                              \
        [[self stage:which] setSamplerStates:samplers withRange:range];                                                                                            \
    }                                                                                                                                                              \
    -(void)set##Name##SamplerState : (id<MTLSamplerState>)sampler lodMinClamp : (float)least lodMaxClamp : (float)greatest atIndex : (NSUInteger)index             \
    {                                                                                                                                                              \
        [[self stage:which] setSamplerState:sampler lodMinClamp:least lodMaxClamp:greatest atIndex:index];                                                         \
    }                                                                                                                                                              \
    -(void)set##Name##SamplerStates : (const id<MTLSamplerState> __unsafe_unretained[])samplers lodMinClamps : (const float[])least                                \
        lodMaxClamps : (const float[])greatest withRange : (NSRange)range                                                                                          \
    {                                                                                                                                                              \
        [[self stage:which] setSamplerStates:samplers lodMinClamps:least lodMaxClamps:greatest withRange:range];                                                   \
    }
STAGE(Object, kOfObjects)
STAGE(Mesh, kOfMeshes)
#undef STAGE

- (void)setObjectThreadgroupMemoryLength:(NSUInteger)length atIndex:(NSUInteger)index // (a mesh function takes none)
{
    [[self stage:kOfObjects] setThreadgroupMemoryLength:length atIndex:index];
}

#pragma mark When the job runs

- (BOOL)putMeshes:(BroadcomV3D71PatchDraw *)patch into:(BroadcomV3D71Memory *__strong *)memory used:(uint64_t *)used all:(uint64_t *)all
          keeping:(NSMutableArray *)kept triangles:(uint64_t *)triangles
{
    _Static_assert(V3D71_BASE_VERTEX_BASE_INSTANCE_length + V3D71_VERTEX_ARRAY_INSTANCED_PRIMS_length == (int)kBroadcomV3D71RunBytes, "a run's commands");
    BroadcomV3D71MeshDraw *const draw = patch->mesh;
    if (draw->meshes == 0 || draw->slotBytes == 0) {
        return YES; // nothing to draw, and the places stay as they are
    }
    // Meshes that follow each other with the same number of primitives are instances of one draw, in which the instance is the mesh
    struct Run { uint32_t first, count, primitives; };
    NSMutableData *runs = [NSMutableData data];
    struct Run run = {0, 0, 0};
    uint64_t primitives = 0;
    for (uint64_t i = 0; i <= draw->meshes; i++) {
        const uint32_t has = i < draw->meshes ? [draw primitivesIn:i] : 0;
        if (run.count != 0 && has == run.primitives) {
            run.count++;
            continue;
        }
        if (run.count != 0) {
            [runs appendBytes:&run length:sizeof(run)];
            primitives += (uint64_t)run.count * run.primitives;
        }
        run = (struct Run){(uint32_t)i, has != 0, has};
    }
    const NSUInteger count = runs.length / sizeof(run), places = patch->places.length / sizeof(struct PatchPlace);
    if (count == 0 || places == 0) {
        return YES;
    }
    const uint64_t commands = places * ((uint64_t)count * kBroadcomV3D71RunBytes + V3D71_BRANCH_length), bytes = (commands + kReadAhead + 31) / 32 * 32;
    if (*all + bytes > kMostPatchBytesOfJob) {
        [self leftOut:[NSString stringWithFormat:@"the commands for the meshes of its pass take more than %d MB", kMostPatchBytesOfJob >> 20]];
        return YES;
    }
    *all += bytes;
    if (*memory == nil || (*memory).length - *used < bytes) {
        *memory = [BroadcomV3D71Memory memoryForJobWithLength:MAX(bytes, (uint64_t)kPieceBytes) device:_device];
        *used = 0;
        if (*memory == nil) {
            return NO;
        }
        [kept addObject:*memory];
    }
    const uint32_t mode = draw->pipeline.corners == 1 ? V3D_PRIM_POINTS : draw->pipeline.corners == 2 ? V3D_PRIM_LINES : V3D_PRIM_TRIANGLES;
    struct List list = {.bytes = (uint8_t *)(*memory).contents + *used, .limit = (uint32_t)commands, .address = (uint32_t)((*memory).gpuAddress + *used)};
    *used += bytes;
    BroadcomV3D71BeginPacking();
    for (NSUInteger p = 0; p < places; p++) {
        const struct PatchPlace *where = (const struct PatchPlace *)patch->places.bytes + p;
        uint8_t branch[V3D71_BRANCH_length];
        struct List way = {.bytes = branch, .limit = sizeof(branch)};
        put_command(&way, BRANCH, .address = here(&list, 1));
        for (NSUInteger i = 0; i < count; i++) {
            const struct Run *r = (const struct Run *)runs.bytes + i;
            put_command(&list, BASE_VERTEX_BASE_INSTANCE, .base_vertex = 0, .base_instance = r->first);
            put_command(&list, VERTEX_ARRAY_INSTANCED_PRIMS, .mode = mode, .index_of_first_vertex = 0, .number_of_instances = r->count,
                .instance_length = r->primitives * draw->pipeline.corners);
        }
        put_command(&list, BRANCH, .address = where->after);
        NSString *unpacked = BroadcomV3D71Unpacked();
        if (list.full || unpacked != nil) {
            [self leftOut:unpacked != nil ? [NSString stringWithFormat:@"the commands for its meshes do not fit the GPU: %@", unpacked]
                                           : @"there is no room for the commands of its meshes"];
            return YES;
        }
        memcpy(where->commands, branch, sizeof(branch));
    }
    uint32_t *const *addresses = draw->addresses.bytes;
    for (NSUInteger i = 0; i < draw->addresses.length / sizeof(*addresses); i++) {
        *addresses[i] += draw->parts[V3DC_MESH_SLOTS].address;
    }
    *triangles += primitives * places;
    // the pass reads it: for the job's file, and so that it is there until the job has run
    [kept addObject:draw->parts[V3DC_MESH_SLOTS].memory];
    return YES;
}

@end
#pragma clang diagnostic pop
