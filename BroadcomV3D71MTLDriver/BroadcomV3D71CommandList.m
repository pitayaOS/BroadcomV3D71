// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71CommandList.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71CommandList.h"
#import "BroadcomV3D71Addresses.h"
#import "BroadcomV3D71Arguments.h"
#import "BroadcomV3D71Compute.h"
#import "BroadcomV3D71Copy.h"
#import "BroadcomV3D71Mesh.h"
#import "BroadcomV3D71States.h"
#import "../compiler/commands.h"
#import <os/lock.h>
#import <stdatomic.h>

enum : NSUInteger {
    kPlainDraws = MTLIndirectCommandTypeDraw | MTLIndirectCommandTypeDrawIndexed,
    kMeshDraws = MTLIndirectCommandTypeDrawMeshThreadgroups | MTLIndirectCommandTypeDrawMeshThreads,
    kDispatches = MTLIndirectCommandTypeConcurrentDispatch | MTLIndirectCommandTypeConcurrentDispatchThreads,
};

// What a function writes (compiler/commands.c) is what is read here
#define SAME(member, place) _Static_assert(offsetof(struct BroadcomV3D71Listed, member) == place, "as in commands.h")
SAME(kind, COMMAND_KIND); SAME(waits, COMMAND_WAITS); SAME(pipeline, COMMAND_PIPELINE); SAME(depthStencil, COMMAND_DEPTH_STENCIL); SAME(primitive, COMMAND_PRIMITIVE);
SAME(count, COMMAND_COUNT); SAME(instances, COMMAND_INSTANCES); SAME(first, COMMAND_FIRST); SAME(baseInstance, COMMAND_BASE_INSTANCE); SAME(baseVertex, COMMAND_BASE_VERTEX);
SAME(indices, COMMAND_INDICES); SAME(indexType, COMMAND_INDEX_TYPE); SAME(cull, COMMAND_CULL); SAME(winding, COMMAND_WINDING); SAME(depthClip, COMMAND_DEPTH_CLIP);
SAME(fill, COMMAND_FILL); SAME(bias, COMMAND_BIAS); SAME(grid, COMMAND_GRID); SAME(group, COMMAND_GROUP); SAME(origin, COMMAND_ORIGIN); SAME(size, COMMAND_SIZE);
SAME(block, COMMAND_BLOCK); SAME(why, COMMAND_WHY);
#undef SAME
_Static_assert(sizeof(struct BroadcomV3D71Listed) == COMMAND_BYTES && sizeof(struct BroadcomV3D71ListedBuffer) == COMMAND_BUFFER_BYTES, "as in commands.h");
_Static_assert((int)kListedVertices == (int)COMMAND_VERTICES && (int)kListedIndices == (int)COMMAND_INDEXED && (int)kListedGroups == (int)COMMAND_GROUPS
               && (int)kListedThreads == (int)COMMAND_THREADS, "as in commands.h");

#pragma mark Reasons

// Why a command cannot be done is a number in its record: functions reset commands and copy them, and see nothing but records
static os_unfair_lock s_lock = OS_UNFAIR_LOCK_INIT;
static NSMutableArray<NSString *> *s_reasons; // each once; the source has some twenty

static uint32_t numberOf(NSString *reason)
{
    os_unfair_lock_lock(&s_lock);
    s_reasons = s_reasons ?: [NSMutableArray new];
    NSUInteger place = [s_reasons indexOfObject:reason];
    if (place == NSNotFound) {
        place = s_reasons.count;
        [s_reasons addObject:reason];
    }
    os_unfair_lock_unlock(&s_lock);
    return (uint32_t)place + 1;
}

static NSString *reasonOf(uint32_t number)
{
    os_unfair_lock_lock(&s_lock);
    NSString *reason = number != 0 && number <= s_reasons.count ? s_reasons[number - 1] : @"what is in its list of commands is none";
    os_unfair_lock_unlock(&s_lock);
    return reason;
}

/// One of the commands, for a program to write it. It holds its list.
@interface BroadcomV3D71ListedCommand : NSObject {
@public
    BroadcomV3D71CommandList *_list;
    NSUInteger _index;
}
- (void)setBarrier;
- (void)clearBarrier;
- (void)reset;
@end

@interface BroadcomV3D71ListedDraw : BroadcomV3D71ListedCommand <MTLIndirectRenderCommand>
@end

@interface BroadcomV3D71ListedDispatch : BroadcomV3D71ListedCommand <MTLIndirectComputeCommand>
@end

@implementation BroadcomV3D71CommandList {
    BroadcomV3D71Device *_device;
    MTLResourceOptions _options;
    NSUInteger _count;
    uint64_t _number;
    uint8_t *_own;                // the records as long as no function can write them
    BroadcomV3D71Memory *_memory; // and then: compiler/commands.h
    uint8_t *_records;            // in one of the two, each of _stride bytes
    __strong id *_objects;        // _places of them for each
    size_t _stride, _places;
    os_unfair_lock _lock;         // of the two: a program may write commands on several threads, and while a job runs
    _Atomic MTLPurgeableState _purgeable;
    BroadcomV3D71Memory *_nowhere; // nowhereOf()
    _Atomic BOOL _unwritten;
}

/// The memory of a list without commands, which all lists hold together: functions that write into one for which there is no memory have to write somewhere (LIST_HEADER, and one command
/// for what is written where there is nothing). Nil: there is no memory
static BroadcomV3D71Memory *nowhereOf(BroadcomV3D71Device *device)
{
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    static __weak BroadcomV3D71Memory *last;
    static __weak BroadcomV3D71Device *its;
    os_unfair_lock_lock(&lock);
    BroadcomV3D71Memory *nowhere = its == device ? last : nil;
    os_unfair_lock_unlock(&lock);
    if (nowhere == nil) {
        nowhere = [BroadcomV3D71Memory memoryWithLength:LIST_HEADER + COMMAND_BYTES device:device]; // zeros: no commands, no buffers
        os_unfair_lock_lock(&lock);
        last = nowhere;
        its = device;
        os_unfair_lock_unlock(&lock);
    }
    return nowhere;
}

- (BOOL)unwritten
{
    return atomic_load(&_unwritten);
}

+ (void)load
{
    static const char *const names[] = {"MTLIndirectCommandBufferSPI", "MTLResourceSPI"};
    BroadcomV3D71AddProtocols(self, names, 2);
    BroadcomV3D71AnswerMissing(self);
}

- (instancetype)initWithDevice:(BroadcomV3D71Device *)device descriptor:(MTLIndirectCommandBufferDescriptor *)descriptor count:(NSUInteger)count
                       options:(MTLResourceOptions)options
{
    const NSUInteger types = descriptor.commandTypes, kDraws = kPlainDraws | (BroadcomV3D71MakesMeshes() ? kMeshDraws : 0);
    NSString *why = count == 0 ? @"has no commands"
        : (types & kDraws) != 0 && (types & kDispatches) != 0 ? @"is for draws and for dispatches, which Metal has in no list"
        : (types & (kDraws | kDispatches)) == 0 ? ((types & kMeshDraws) != 0 ? @"is for draws of mesh functions, which there are none of" : @"is for draws of patches alone")
        : descriptor.supportRayTracing ? @"is for ray tracing" : nil;
    if (why != nil) {
        [device say:[@"no list of commands that " stringByAppendingString:why]];
        return nil;
    }
    self = [super init];
    if (self != nil) {
        _device = device;
        _descriptor = [descriptor copy];
        _options = options;
        _dispatches = (types & kDispatches) != 0;
        _meshes = (types & kDraws & kMeshDraws) != 0;
        if (!descriptor.inheritBuffers) {
            _buffers = (uint32_t)MIN(_dispatches ? descriptor.maxKernelBufferBindCount : descriptor.maxVertexBufferBindCount, (NSUInteger)31);
            _fragmentBuffers = _dispatches ? 0 : (uint32_t)MIN(descriptor.maxFragmentBufferBindCount, (NSUInteger)31);
            _objectBuffers = _meshes ? (uint32_t)MIN(descriptor.maxObjectBufferBindCount, (NSUInteger)31) : 0;
            _meshBuffers = _meshes ? (uint32_t)MIN(descriptor.maxMeshBufferBindCount, (NSUInteger)31) : 0;
        }
        _lengths = !_dispatches && !_meshes ? 0
            : (uint32_t)MIN(_dispatches ? descriptor.maxKernelThreadgroupMemoryBindCount : descriptor.maxObjectThreadgroupMemoryBindCount, (NSUInteger)31);
        _nowhere = nowhereOf(device);
        if (_nowhere == nil || ![self makeRoom:count]) {
            [device say:[NSString stringWithFormat:@"no memory for a list of %lu commands", (unsigned long)count]];
            return nil;
        }
    }
    return self;
}

- (instancetype)initLike:(BroadcomV3D71CommandList *)other count:(NSUInteger)count
{
    self = [super init];
    if (self != nil) {
        _device = other->_device;
        _descriptor = other->_descriptor;
        _options = other->_options;
        _dispatches = other->_dispatches;
        _meshes = other->_meshes;
        _objectBuffers = other->_objectBuffers;
        _meshBuffers = other->_meshBuffers;
        _buffers = other->_buffers;
        _fragmentBuffers = other->_fragmentBuffers;
        _lengths = other->_lengths;
        if (![self makeRoom:count]) {
            return nil;
        }
    }
    return self;
}

- (BOOL)makeRoom:(NSUInteger)count
{
    static _Atomic uint64_t made;
    _lock = OS_UNFAIR_LOCK_INIT;
    _number = atomic_fetch_add(&made, 1) + 1;
    const uint32_t buffers = _buffers + _fragmentBuffers + _objectBuffers + _meshBuffers;
    _stride = sizeof(struct BroadcomV3D71Listed) + buffers * sizeof(struct BroadcomV3D71ListedBuffer) + (_lengths + 3) / 4 * 16;
    _places = kListedBuffers + buffers;
    _records = _own = calloc(count, _stride);
    _objects = (__strong id *)calloc(count, _places * sizeof(id));
    _count = _records != NULL && _objects != NULL ? count : 0;
    return _count != 0;
}

- (void)dealloc
{
    for (size_t i = 0; i < _count * _places; i++) {
        _objects[i] = nil;
    }
    free(_objects);
    free(_own);
}

/// The address of the list for functions. The first who asks has the commands moved to where functions can write them. If there is no memory for that it is that of a list of no commands
- (uint64_t)addressForFunctions
{
    os_unfair_lock_lock(&_lock);
    BroadcomV3D71Memory *memory = _memory;
    os_unfair_lock_unlock(&_lock);
    if (memory != nil) {
        return memory.gpuAddress;
    }
    memory = [BroadcomV3D71Memory memoryWithLength:LIST_HEADER + (_count + 1) * _stride device:_device]; // one more, for what is written where there is nothing
    if (memory == nil || memory.gpuAddress == 0 || _count > UINT32_MAX) {
        [_device say:[NSString stringWithFormat:@"no memory for a list of %lu commands that functions may write", (unsigned long)_count]];
        atomic_store(&_unwritten, YES); // until it is asked for once more
        return _nowhere.gpuAddress;
    }
    atomic_store(&_unwritten, NO);
    const uint32_t header[] = {(uint32_t)_count, (uint32_t)_stride, _buffers, _fragmentBuffers, _lengths};
    _Static_assert(LIST_COUNT == 0 && LIST_STRIDE == 4 && LIST_BUFFERS == 8 && LIST_FRAGMENT_BUFFERS == 12 && LIST_LENGTHS == 16, "as in commands.h");
    memcpy(memory.bytes, header, sizeof(header));
    uint8_t *before = NULL;
    os_unfair_lock_lock(&_lock);
    if (_memory == nil) { // (else another thread was faster)
        memcpy(memory.bytes + LIST_HEADER, _records, _count * _stride);
        before = _own;
        _own = NULL;
        _memory = memory;
        _records = memory.bytes + LIST_HEADER;
    }
    memory = _memory;
    os_unfair_lock_unlock(&_lock);
    free(before);
    return memory.gpuAddress;
}

#pragma mark The commands

- (BOOL)has:(NSRange)range
{
    return range.location <= _count && range.length <= _count - range.location;
}

- (struct BroadcomV3D71Listed *)record:(NSUInteger)index
{
    return (struct BroadcomV3D71Listed *)(_records + index * _stride);
}

- (const struct BroadcomV3D71Listed *)command:(NSUInteger)index
{
    return [self record:index];
}

- (__unsafe_unretained id const *)objectsOf:(NSUInteger)index
{
    return (__unsafe_unretained id const *)(void *)(_objects + index * _places);
}

- (NSString *)whyNot:(NSUInteger)index
{
    const struct BroadcomV3D71Listed *command = [self record:index];
    return command->why != 0 ? reasonOf(command->why) : command->kind == kListedOther ? reasonOf(command->whyOther) : nil;
}

- (BroadcomV3D71CommandList *)commandsNow:(NSRange)range
{
    return [self commandsNow:range toRun:YES];
}

/// `run`: a command with something that there is not gets a reason why it cannot be done
- (BroadcomV3D71CommandList *)commandsNow:(NSRange)range toRun:(BOOL)run
{
    BOOL byFunctions = NO;
    BroadcomV3D71CommandList *now = [self has:range] ? [[BroadcomV3D71CommandList alloc] initLike:self count:MAX(range.length, 1ul)] : nil;
    if (now != nil) {
        os_unfair_lock_lock(&_lock);
        memcpy(now->_records, _records + range.location * _stride, range.length * _stride);
        for (size_t i = 0; i < range.length * _places; i++) {
            now->_objects[i] = _objects[range.location * _places + i];
        }
        byFunctions = _memory != nil;
        os_unfair_lock_unlock(&_lock);
    }
    for (NSUInteger i = 0; i < range.length && byFunctions && now != nil; i++) {
        NSString *why = [now looksForObjectsOf:i];
        if (why != nil && run) {
            struct BroadcomV3D71Listed *command = [now record:i];
            command->why = command->why ?: numberOf(why);
        }
    }
    return now;
}

/// The buffer that has an address. `beside`: the one that the command had when the processor wrote it, or the command before it: the same mostly
static BroadcomV3D71Buffer *bufferAt(BroadcomV3D71Device *device, uint64_t address, BroadcomV3D71Buffer *own, BroadcomV3D71Buffer *before)
{
    if (own != nil && address - own.gpuAddress < own.length) {
        return own;
    }
    if (before != nil && before.heap == nil && address - before.gpuAddress < before.length) { // (in a heap several may have it)
        return before;
    }
    BroadcomV3D71Buffer *found = nil;
    for (BroadcomV3D71Buffer *buffer in [device.addresses buffersAt:address]) {
        if ([buffer isKindOfClass:[BroadcomV3D71Buffer class]] && (found == nil || buffer.gpuAddress + buffer.length > found.gpuAddress + found.length)) {
            found = buffer;
        }
    }
    // One that is named by its end, of which a command has nothing. (Only if no other begins there: a function gives the buffer behind it by the same number)
    return found != nil ? found : own != nil && address - own.gpuAddress == own.length ? own : nil;
}

/// Of a list that nobody else has: a function may have written the command, which leaves numbers and no objects. So each object whose number is not the one
/// that the command has now is looked for by that. Why it cannot be done, or nil
- (NSString *)looksForObjectsOf:(NSUInteger)index
{
    const struct BroadcomV3D71Listed *command = [self record:index];
    __strong id *objects = _objects + index * _places, *before = index != 0 ? objects - _places : NULL;
    if (command->kind == kListedNothing || command->kind == kListedOther) {
        return nil;
    }
    const BOOL dispatch = command->kind == kListedGroups || command->kind == kListedThreads;
    if (command->kind > kListedMeshThreads || dispatch != _dispatches || (command->kind >= kListedMeshGroups && !_meshes)
        || (command->kind == kListedIndices && command->indexType > MTLIndexTypeUInt32) || command->primitive > MTLPrimitiveTypeTriangleStrip
        || command->cull > MTLCullModeBack || command->winding > MTLWindingCounterClockwise || command->depthClip > MTLDepthClipModeClamp
        || command->fill > MTLTriangleFillModeLines) {
        return @"a function wrote something into its list of commands that is none of the commands which the list is for";
    }
    NSString *why = nil;
    const Class pipeline = _dispatches ? [BroadcomV3D71ComputePipelineState class] : [BroadcomV3D71RenderPipelineState class];
    if (command->pipeline == 0) {
        objects[kListedPipeline] = nil;
    } else if ([objects[kListedPipeline] gpuResourceID]._impl != command->pipeline) {
        id found = before != NULL && [before[kListedPipeline] gpuResourceID]._impl == command->pipeline ? before[kListedPipeline] : [_device.numbers objectOf:command->pipeline];
        objects[kListedPipeline] = [found isKindOfClass:pipeline] ? found : nil;
        why = objects[kListedPipeline] == nil && !_descriptor.inheritPipelineState ? @"a function gave it a pipeline that there is not, or not any more" : nil;
    }
    if (command->depthStencil == 0) {
        objects[kListedDepthStencil] = nil;
    } else if ([objects[kListedDepthStencil] gpuResourceID]._impl != command->depthStencil) {
        id found = [_device.numbers objectOf:command->depthStencil];
        objects[kListedDepthStencil] = [found isKindOfClass:[BroadcomV3D71DepthStencilState class]] ? found : nil;
        why = why ?: objects[kListedDepthStencil] == nil ? @"a function gave it a state for depth and stencil that there is not, or not any more" : nil;
    }
    const struct BroadcomV3D71ListedBuffer *listed = BroadcomV3D71BuffersOf(command);
    for (size_t k = kListedIndexBuffer; k < _places; k++) {
        const uint64_t address = k != kListedIndexBuffer ? listed[k - kListedBuffers].address : command->kind == kListedIndices ? command->indices : 0;
        objects[k] = address != 0 ? bufferAt(_device, address, objects[k], before != NULL ? before[k] : nil) : nil;
        if (address != 0 && objects[k] == nil) {
            why = why ?: @"a function gave it a buffer that there is not, or not any more";
        }
    }
    return why;
}

- (BOOL)isLike:(BroadcomV3D71CommandList *)other
{
    MTLIndirectCommandBufferDescriptor *a = _descriptor, *b = other->_descriptor;
    return a.commandTypes == b.commandTypes && a.inheritPipelineState == b.inheritPipelineState && a.inheritBuffers == b.inheritBuffers
        && _buffers == other->_buffers && _fragmentBuffers == other->_fragmentBuffers && _lengths == other->_lengths
        && _objectBuffers == other->_objectBuffers && _meshBuffers == other->_meshBuffers
        && a.inheritDepthStencilState == b.inheritDepthStencilState && a.inheritDepthBias == b.inheritDepthBias
        && a.inheritDepthClipMode == b.inheritDepthClipMode && a.inheritCullMode == b.inheritCullMode
        && a.inheritFrontFacingWinding == b.inheritFrontFacingWinding && a.inheritTriangleFillMode == b.inheritTriangleFillMode;
}

- (BOOL)takes:(BroadcomV3D71CommandList *)from range:(NSRange)range to:(NSUInteger)index
{
    // (by way of a third, as the two may be one, and never two locks at once)
    NS_VALID_UNTIL_END_OF_SCOPE BroadcomV3D71CommandList *now = [self isLike:from] && [self has:NSMakeRange(index, range.length)] ? [from commandsNow:range toRun:NO] : nil;
    if (now == nil) {
        return NO;
    }
    os_unfair_lock_lock(&_lock);
    memcpy(_records + index * _stride, now->_records, range.length * _stride);
    for (size_t i = 0; i < range.length * _places; i++) {
        // what was there goes with the third, not under the lock
        id old = _objects[index * _places + i];
        _objects[index * _places + i] = now->_objects[i];
        now->_objects[i] = old;
    }
    os_unfair_lock_unlock(&_lock);
    return YES;
}

/// What a program sets in one of its commands. An object that is replaced must not go while the lock is held: a buffer's deallocator is the program's, and may
/// write into this list or wait for a thread that does, and the program may have tied such a buffer to a pipeline or to tests (objc_setAssociatedObject). So
/// the block hands what was there to a variable of the caller's.
- (void)write:(NSUInteger)index by:(void (^)(struct BroadcomV3D71Listed *command, __strong id *objects))block
{
    os_unfair_lock_lock(&_lock);
    block([self record:index], _objects + index * _places);
    os_unfair_lock_unlock(&_lock);
}

- (void)resetWithRange:(NSRange)range
{
    if (![self has:range]) {
        [_device say:[NSString stringWithFormat:@"a list of %lu commands is reset from %lu on for %lu, which are not there", (unsigned long)_count,
                                                (unsigned long)range.location, (unsigned long)range.length]];
        range.location = MIN(range.location, _count);
        range.length = MIN(range.length, _count - range.location);
    }
    // what was there goes with another list, not under the lock: see -write:by:. (Without memory for that the commands are reset all the same.)
    NS_VALID_UNTIL_END_OF_SCOPE BroadcomV3D71CommandList *gone = [[BroadcomV3D71CommandList alloc] initLike:self count:MAX(range.length, 1ul)];
    os_unfair_lock_lock(&_lock);
    memset(_records + range.location * _stride, 0, range.length * _stride);
    for (size_t i = 0; i < range.length * _places; i++) {
        if (gone != nil) {
            gone->_objects[i] = _objects[range.location * _places + i];
        }
        _objects[range.location * _places + i] = nil;
    }
    os_unfair_lock_unlock(&_lock);
}

- (id)command:(Class)class at:(NSUInteger)index dispatches:(BOOL)dispatches
{
    if (index >= _count || dispatches != _dispatches) {
        [_device say:dispatches != _dispatches ? [NSString stringWithFormat:@"a %s is asked of a list that is for others", dispatches ? "dispatch" : "draw"]
                                               : [NSString stringWithFormat:@"command %lu is asked of a list of %lu", (unsigned long)index, (unsigned long)_count]];
        return nil;
    }
    BroadcomV3D71ListedCommand *command = [class new];
    command->_list = self;
    command->_index = index;
    return command;
}

- (id<MTLIndirectRenderCommand>)indirectRenderCommandAtIndex:(NSUInteger)index
{
    return [self command:[BroadcomV3D71ListedDraw class] at:index dispatches:NO];
}

- (id<MTLIndirectComputeCommand>)indirectComputeCommandAtIndex:(NSUInteger)index
{
    return [self command:[BroadcomV3D71ListedDispatch class] at:index dispatches:YES];
}

#pragma mark What a program sees of it

/// As Apple's drivers have it: how many commands there are
- (NSUInteger)size
{
    return _count;
}

/// What stands for the list in an argument buffer: where functions find it
- (MTLResourceID)gpuResourceID
{
    return (MTLResourceID){[self addressForFunctions]};
}

- (uint64_t)uniqueIdentifier
{
    return _number;
}

- (uint64_t)gpuHandle
{
    return [self addressForFunctions];
}

- (NSUInteger)allocatedSize
{
    return (_count * (_stride + _places * sizeof(id)) + 16383) / 16384 * 16384;
}

- (id<MTLDevice>)device
{
    return _device;
}

- (MTLStorageMode)storageMode
{
    return BroadcomV3D71StorageMode(_options);
}

- (MTLCPUCacheMode)cpuCacheMode
{
    return BroadcomV3D71CacheMode(_options);
}

- (MTLHazardTrackingMode)hazardTrackingMode
{
    return BroadcomV3D71TrackingMode(_options);
}

- (MTLResourceOptions)resourceOptions
{
    return BroadcomV3D71ToldOptions(_options);
}

- (id<MTLHeap>)heap
{
    return nil;
}

- (NSUInteger)heapOffset
{
    return 0;
}

- (BOOL)isAliasable
{
    return NO;
}

- (void)makeAliasable
{
}

- (MTLPurgeableState)setPurgeableState:(MTLPurgeableState)state
{
    return BroadcomV3D71Purgeable(&_purgeable, state);
}

- (kern_return_t)setOwnerWithIdentity:(task_id_token_t)token
{
    return MACH_PORT_VALID(token) ? KERN_SUCCESS : kIOReturnBadArgument; // the commands stay this program's own, wherever they are
}

@end

#pragma mark One command

@implementation BroadcomV3D71ListedCommand

+ (void)load
{
    BroadcomV3D71AnswerMissing(self);
}

/// Something that the list was not made for, or that there is not here: the command is not run, and who runs it is told why
- (void)cannot:(NSString *)why
{
    const uint32_t number = numberOf(why);
    [_list write:_index by:^(struct BroadcomV3D71Listed *command, __strong id *objects) {
        command->why = command->why ?: number;
    }];
}

/// The same of what it draws, until it is told to draw something else
- (void)cannotDraw:(NSString *)why
{
    const uint32_t number = numberOf(why);
    [_list write:_index by:^(struct BroadcomV3D71Listed *command, __strong id *objects) {
        command->kind = kListedOther;
        command->whyOther = number;
    }];
}

- (BOOL)isFor:(MTLIndirectCommandType)type
{
    if ((_list.descriptor.commandTypes & type) == 0) {
        [self cannotDraw:@"it is of a kind that its list of commands was not made for (commandTypes)"];
        return NO;
    }
    return YES;
}

/// `first`: the list's number of the function's first buffer, of `count`
- (void)setBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset stride:(NSUInteger)stride at:(NSUInteger)index first:(uint32_t)first of:(uint32_t)count
{
    if (_list.descriptor.inheritBuffers || index >= count) {
        [self cannot:_list.descriptor.inheritBuffers ? @"it has a buffer of its own in a list of commands that takes the encoder's (inheritBuffers)"
                                                     : @"it has a buffer at a place that its list of commands was not made with"];
        return;
    }
    BroadcomV3D71Buffer *ours = [(id)buffer isKindOfClass:[BroadcomV3D71Buffer class]] ? (BroadcomV3D71Buffer *)buffer : nil;
    __block __unused id old = nil;
    [_list write:_index by:^(struct BroadcomV3D71Listed *command, __strong id *objects) {
        ((struct BroadcomV3D71ListedBuffer *)(command + 1))[first + index] =
            (struct BroadcomV3D71ListedBuffer){.address = ours != nil ? ours.gpuAddress + MIN(offset, ours.length) : 0, .stride = (uint32_t)stride};
        old = objects[kListedBuffers + first + index];
        objects[kListedBuffers + first + index] = ours;
    }];
}

/// Of threadgroup memory; `buffers`: how many of a command come before the lengths
- (void)setLength:(NSUInteger)length at:(NSUInteger)index after:(uint32_t)buffers
{
    if (index >= _list.lengths) {
        [self cannot:@"it has threadgroup memory at a place that its list of commands was not made with"];
        return;
    }
    [_list write:_index by:^(struct BroadcomV3D71Listed *command, __strong id *objects) {
        ((uint32_t *)((struct BroadcomV3D71ListedBuffer *)(command + 1) + buffers))[index] = (uint32_t)length;
    }];
}

- (void)setPipeline:(id)pipeline
{
    if (_list.descriptor.inheritPipelineState) {
        [self cannot:@"it has a pipeline of its own in a list of commands that takes the encoder's (inheritPipelineState)"];
        return;
    }
    const uint64_t number = pipeline != nil ? [pipeline gpuResourceID]._impl : 0; // what a function would write
    __block __unused id old = nil;
    [_list write:_index by:^(struct BroadcomV3D71Listed *command, __strong id *objects) {
        command->pipeline = number;
        old = objects[kListedPipeline];
        objects[kListedPipeline] = pipeline;
    }];
}

- (void)setBarrier
{
    [_list write:_index by:^(struct BroadcomV3D71Listed *command, __strong id *objects) {
        command->waits = 1;
    }];
}

- (void)clearBarrier
{
    [_list write:_index by:^(struct BroadcomV3D71Listed *command, __strong id *objects) {
        command->waits = 0;
    }];
}

- (void)reset
{
    [_list resetWithRange:NSMakeRange(_index, 1)];
}

@end

@implementation BroadcomV3D71ListedDraw

- (void)setRenderPipelineState:(id<MTLRenderPipelineState>)state
{
    [self setPipeline:[(id)state isKindOfClass:[BroadcomV3D71RenderPipelineState class]] ? state : nil];
}

- (void)setVertexBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    [self setBuffer:buffer offset:offset stride:0 at:index first:0 of:_list.buffers];
}

- (void)setVertexBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset attributeStride:(NSUInteger)stride atIndex:(NSUInteger)index
{
    [self setBuffer:buffer offset:offset stride:stride at:index first:0 of:_list.buffers];
}

- (void)setFragmentBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    [self setBuffer:buffer offset:offset stride:0 at:index first:_list.buffers of:_list.fragmentBuffers];
}

- (void)drawPrimitives:(MTLPrimitiveType)type vertexStart:(NSUInteger)start vertexCount:(NSUInteger)count instanceCount:(NSUInteger)instances
          baseInstance:(NSUInteger)baseInstance
{
    if (![self isFor:MTLIndirectCommandTypeDraw]) {
        return;
    }
    __block __unused id old = nil;
    [_list write:_index by:^(struct BroadcomV3D71Listed *command, __strong id *objects) {
        command->kind = kListedVertices;
        command->primitive = (uint32_t)type;
        command->first = (uint32_t)start;
        command->count = (uint32_t)count;
        command->instances = (uint32_t)instances;
        command->baseVertex = 0;
        command->baseInstance = (uint32_t)baseInstance;
        command->indices = 0;
        old = objects[kListedIndexBuffer];
        objects[kListedIndexBuffer] = nil;
    }];
}

- (void)drawIndexedPrimitives:(MTLPrimitiveType)type indexCount:(NSUInteger)count indexType:(MTLIndexType)indexType indexBuffer:(id<MTLBuffer>)buffer
            indexBufferOffset:(NSUInteger)offset instanceCount:(NSUInteger)instances baseVertex:(NSInteger)baseVertex baseInstance:(NSUInteger)baseInstance
{
    if (![self isFor:MTLIndirectCommandTypeDrawIndexed]) {
        return;
    }
    BroadcomV3D71Buffer *ours = [(id)buffer isKindOfClass:[BroadcomV3D71Buffer class]] ? (BroadcomV3D71Buffer *)buffer : nil;
    __block __unused id old = nil;
    [_list write:_index by:^(struct BroadcomV3D71Listed *command, __strong id *objects) {
        command->kind = kListedIndices;
        command->primitive = (uint32_t)type;
        command->first = 0;
        command->count = (uint32_t)count;
        command->instances = (uint32_t)instances;
        command->baseVertex = (int32_t)baseVertex;
        command->baseInstance = (uint32_t)baseInstance;
        command->indexType = (uint32_t)indexType;
        command->indices = ours != nil ? ours.gpuAddress + offset : 0;
        old = objects[kListedIndexBuffer];
        objects[kListedIndexBuffer] = ours;
    }];
}

// What the encoder has for a draw, unless the list was made to have it in its commands

- (void)setDepthStencilState:(id<MTLDepthStencilState>)state
{
    if (_list.descriptor.inheritDepthStencilState) {
        [self cannot:@"it has depth and stencil tests of its own in a list of commands that takes the encoder's (inheritDepthStencilState)"];
        return;
    }
    id ours = [(id)state isKindOfClass:[BroadcomV3D71DepthStencilState class]] ? state : nil;
    const uint64_t number = ours != nil ? [ours gpuResourceID]._impl : 0;
    __block __unused id old = nil;
    [_list write:_index by:^(struct BroadcomV3D71Listed *command, __strong id *objects) {
        command->depthStencil = number;
        old = objects[kListedDepthStencil];
        objects[kListedDepthStencil] = ours;
    }];
}

- (void)setDepthBias:(float)bias slopeScale:(float)slope clamp:(float)clamp
{
    if (_list.descriptor.inheritDepthBias) {
        [self cannot:@"it has a depth bias of its own in a list of commands that takes the encoder's (inheritDepthBias)"];
        return;
    }
    [_list write:_index by:^(struct BroadcomV3D71Listed *command, __strong id *objects) {
        command->bias = bias;
        command->slope = slope;
        command->clamp = clamp;
    }];
}

#define SET(setter, type, inherits, member, what)                                                                                      \
    - (void)setter:(type)value                                                                                                         \
    {                                                                                                                                  \
        if (_list.descriptor.inherits) {                                                                                               \
            [self cannot:@"it has " what " of its own in a list of commands that takes the encoder's (" #inherits ")"];                 \
            return;                                                                                                                    \
        }                                                                                                                              \
        [_list write:_index by:^(struct BroadcomV3D71Listed *command, __strong id *objects) {                                           \
            command->member = (uint32_t)value;                                                                                         \
        }];                                                                                                                            \
    }
SET(setDepthClipMode, MTLDepthClipMode, inheritDepthClipMode, depthClip, "a depth clip mode")
SET(setCullMode, MTLCullMode, inheritCullMode, cull, "a cull mode")
SET(setFrontFacingWinding, MTLWinding, inheritFrontFacingWinding, winding, "a winding")
SET(setTriangleFillMode, MTLTriangleFillMode, inheritTriangleFillMode, fill, "a fill mode")
#undef SET

// What is not done: the draw is left out, and the command buffer that runs it ends with the reason

static NSString *const kPatches = @"it is one of patches in a list of commands, which is not written";
static NSString *const kMeshes = @"it is one of mesh functions in a list of commands that was not made for them (commandTypes)";

static void numbersOf(uint32_t numbers[3], MTLSize size)
{
    numbers[0] = (uint32_t)MIN(size.width, (NSUInteger)UINT32_MAX);
    numbers[1] = (uint32_t)MIN(size.height, (NSUInteger)UINT32_MAX);
    numbers[2] = (uint32_t)MIN(size.depth, (NSUInteger)UINT32_MAX);
}

- (void)drawPatches:(NSUInteger)points patchStart:(NSUInteger)start patchCount:(NSUInteger)count patchIndexBuffer:(id<MTLBuffer>)patches
    patchIndexBufferOffset:(NSUInteger)patchesOffset instanceCount:(NSUInteger)instances baseInstance:(NSUInteger)baseInstance
    tessellationFactorBuffer:(id<MTLBuffer>)factors tessellationFactorBufferOffset:(NSUInteger)factorsOffset
    tessellationFactorBufferInstanceStride:(NSUInteger)stride
{
    [self cannotDraw:kPatches];
}

- (void)drawIndexedPatches:(NSUInteger)points patchStart:(NSUInteger)start patchCount:(NSUInteger)count patchIndexBuffer:(id<MTLBuffer>)patches
    patchIndexBufferOffset:(NSUInteger)patchesOffset controlPointIndexBuffer:(id<MTLBuffer>)indices controlPointIndexBufferOffset:(NSUInteger)indicesOffset
    instanceCount:(NSUInteger)instances baseInstance:(NSUInteger)baseInstance tessellationFactorBuffer:(id<MTLBuffer>)factors
    tessellationFactorBufferOffset:(NSUInteger)factorsOffset tessellationFactorBufferInstanceStride:(NSUInteger)stride
{
    [self cannotDraw:kPatches];
}

- (void)setObjectThreadgroupMemoryLength:(NSUInteger)length atIndex:(NSUInteger)index
{
    if (!_list.meshes) {
        [self cannot:kMeshes];
        return;
    }
    [self setLength:length at:index after:_list.buffers + _list.fragmentBuffers + _list.objectBuffers + _list.meshBuffers];
}

- (void)setObjectBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    if (!_list.meshes) {
        [self cannot:kMeshes];
        return;
    }
    [self setBuffer:buffer offset:offset stride:0 at:index first:_list.buffers + _list.fragmentBuffers of:_list.objectBuffers];
}

- (void)setMeshBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    if (!_list.meshes) {
        [self cannot:kMeshes];
        return;
    }
    [self setBuffer:buffer offset:offset stride:0 at:index first:_list.buffers + _list.fragmentBuffers + _list.objectBuffers of:_list.meshBuffers];
}

- (void)draw:(enum BroadcomV3D71ListedKind)kind meshes:(MTLSize)grid object:(MTLSize)object mesh:(MTLSize)mesh
{
    if (!_list.meshes) {
        [self cannotDraw:kMeshes];
        return;
    }
    if (![self isFor:kind == kListedMeshThreads ? MTLIndirectCommandTypeDrawMeshThreads : MTLIndirectCommandTypeDrawMeshThreadgroups]) {
        return;
    }
    __block __unused id old = nil;
    [_list write:_index by:^(struct BroadcomV3D71Listed *command, __strong id *objects) {
        command->kind = kind;
        numbersOf(command->grid, grid);
        numbersOf(command->group, object);
        numbersOf(command->origin, mesh);
        old = objects[kListedIndexBuffer];
        objects[kListedIndexBuffer] = nil;
    }];
}

- (void)drawMeshThreadgroups:(MTLSize)groups threadsPerObjectThreadgroup:(MTLSize)object threadsPerMeshThreadgroup:(MTLSize)mesh
{
    [self draw:kListedMeshGroups meshes:groups object:object mesh:mesh];
}

- (void)drawMeshThreads:(MTLSize)threads threadsPerObjectThreadgroup:(MTLSize)object threadsPerMeshThreadgroup:(MTLSize)mesh
{
    [self draw:kListedMeshThreads meshes:threads object:object mesh:mesh];
}

@end

@implementation BroadcomV3D71ListedDispatch

- (void)setComputePipelineState:(id<MTLComputePipelineState>)state
{
    [self setPipeline:[(id)state isKindOfClass:[BroadcomV3D71ComputePipelineState class]] ? state : nil];
}

- (void)setKernelBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    [self setBuffer:buffer offset:offset stride:0 at:index first:0 of:_list.buffers];
}

- (void)setKernelBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset attributeStride:(NSUInteger)stride atIndex:(NSUInteger)index
{
    [self setBuffer:buffer offset:offset stride:stride at:index first:0 of:_list.buffers];
}

- (void)dispatch:(enum BroadcomV3D71ListedKind)kind grid:(MTLSize)grid group:(MTLSize)group
{
    [_list write:_index by:^(struct BroadcomV3D71Listed *command, __strong id *objects) {
        command->kind = kind;
        command->grid[0] = (uint32_t)grid.width;
        command->grid[1] = (uint32_t)grid.height;
        command->grid[2] = (uint32_t)grid.depth;
        command->group[0] = (uint32_t)group.width;
        command->group[1] = (uint32_t)group.height;
        command->group[2] = (uint32_t)group.depth;
    }];
}

- (void)concurrentDispatchThreadgroups:(MTLSize)groups threadsPerThreadgroup:(MTLSize)group
{
    if ([self isFor:MTLIndirectCommandTypeConcurrentDispatch]) {
        [self dispatch:kListedGroups grid:groups group:group];
    }
}

- (void)concurrentDispatchThreads:(MTLSize)threads threadsPerThreadgroup:(MTLSize)group
{
    if ([self isFor:MTLIndirectCommandTypeConcurrentDispatchThreads]) {
        [self dispatch:kListedThreads grid:threads group:group];
    }
}

/// The command's own, which the encoder that runs it rounds as it does its own
- (void)setImageblockWidth:(NSUInteger)width height:(NSUInteger)height
{
    [_list write:_index by:^(struct BroadcomV3D71Listed *command, __strong id *objects) {
        command->block[0] = (uint32_t)MIN(width, (NSUInteger)UINT32_MAX);
        command->block[1] = (uint32_t)MIN(height, (NSUInteger)UINT32_MAX);
    }];
}

- (void)setThreadgroupMemoryLength:(NSUInteger)length atIndex:(NSUInteger)index
{
    [self setLength:length at:index after:_list.buffers];
}

- (void)setStageInRegion:(MTLRegion)region
{
    [_list write:_index by:^(struct BroadcomV3D71Listed *command, __strong id *objects) {
        command->origin[0] = (uint32_t)region.origin.x;
        command->origin[1] = (uint32_t)region.origin.y;
        command->origin[2] = (uint32_t)region.origin.z;
        command->size[0] = (uint32_t)region.size.width;
        command->size[1] = (uint32_t)region.size.height;
        command->size[2] = (uint32_t)region.size.depth;
    }];
}

@end
