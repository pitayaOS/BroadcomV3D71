// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Buffer.m
//  BroadcomV3D71MTLDriver
//

#import <stdatomic.h>
#import "BroadcomV3D71Buffer.h"
#import "BroadcomV3D71Pace.h"
#import "BroadcomV3D71Copy.h"
#import "BroadcomV3D71Heap.h"
#import "BroadcomV3D71Texture.h"

@implementation BroadcomV3D71Buffer {
    BroadcomV3D71Device *_device;
    BroadcomV3D71Heap *_heap;
    NSUInteger _length;
    MTLResourceOptions _options;
    int _responsible;
    BOOL _aliasable;
    NSUInteger _place; // among the heap's buffers that may lie over textures: -enterBuffer:at:
    IOSurfaceRef _surface;
    struct BroadcomV3D71Living *_living; // among the device's buffers
    _Atomic MTLPurgeableState _purgeable;
    _Atomic uint64_t _address; // 0: not known yet
    uint8_t *_at;
    ptrdiff_t _away;
    os_unfair_lock _copiesLock;
    NSHashTable<BroadcomV3D71Copy *> *_copies; // of the textures over it, weakly. Nil: it never had one
}

+ (void)load
{
    static const char *const names[] = {"MTLBufferSPI", "MTLResourceSPI"};
    BroadcomV3D71AddProtocols(self, names, 2);
    BroadcomV3D71AnswerMissing(self);
}

- (instancetype)initWithDevice:(BroadcomV3D71Device *)device memory:(BroadcomV3D71Memory *)memory offset:(NSUInteger)offset
                        length:(NSUInteger)length options:(MTLResourceOptions)options heap:(BroadcomV3D71Heap *)heap
{
    self = [super init];
    if (self != nil) {
        _device = device;
        _copiesLock = OS_UNFAIR_LOCK_INIT;
        _memory = memory;
        _memoryOffset = offset;
        _length = length;
        _options = options;
        _heap = heap;
        _at = memory.bytes + offset;
        _away = self.programsAway;
        if (heap.type == MTLHeapTypePlacement) {
            [heap enterBuffer:NSMakeRange(offset, length) at:&_place];
        }
        _living = [device.addresses enter:self heap:NO address:self.gpuAddress length:length contents:(uint8_t *)memory.contents + offset];
    }
    return self;
}

- (void)dealloc
{
    [_device.addresses leave:_living];
    if (_aliasable || _heap.type == MTLHeapTypePlacement) {
        [_heap leaveBufferAt:&_place];
    }
    if (!_aliasable) { // or the place was given back already, and may be another's by now
        [_heap giveBack:_memoryOffset];
    }
}

#pragma mark The bytes

- (NSUInteger)length
{
    return _length;
}

/// Nil for a buffer that the program asked to be the GPU's alone.
- (void *)contents
{
    return self.storageMode == MTLStorageModePrivate ? NULL : (uint8_t *)_memory.contents + _memoryOffset;
}

- (uint8_t *)bytes
{
    return _memory.bytes + _memoryOffset;
}

- (ptrdiff_t)programsAway
{
    return (ptrdiff_t)((uintptr_t)_memory.contents - (uintptr_t)_memory.bytes);
}

- (MTLGPUAddress)gpuAddress
{
    return _memory.gpuAddress + _memoryOffset;
}

- (uint64_t)address
{
    const uint64_t known = atomic_load_explicit(&_address, memory_order_relaxed);
    if (known != 0) {
        return known; // the memory keeps the address once it has one
    }
    const uint64_t address = _memory.gpuAddress;
    if (address != 0) {
        atomic_store_explicit(&_address, address + _memoryOffset, memory_order_relaxed);
    }
    return address + _memoryOffset;
}

- (uint8_t *)at
{
    return _at;
}

- (ptrdiff_t)away
{
    return _away;
}

- (NSUInteger)size
{
    return _length;
}

- (BOOL)hidden
{
    return BroadcomV3D71StorageMode(_options) == MTLStorageModePrivate;
}

/// The GPU reads the same memory: nothing is to be told.
- (void)didModifyRange:(NSRange)range
{
}

- (NSUInteger)allocatedSize
{
    return _heap != nil ? _length : _memory.length;
}

#pragma mark What it was made as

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

- (MTLResourceOptions)unfilteredResourceOptions
{
    return _options;
}

- (id<MTLHeap>)heap
{
    return _heap;
}

- (NSUInteger)heapOffset
{
    return _heap != nil ? _memoryOffset : 0;
}

#pragma mark Textures of its bytes

- (id<MTLTexture>)newTextureWithDescriptor:(MTLTextureDescriptor *)descriptor offset:(NSUInteger)offset bytesPerRow:(NSUInteger)bytesPerRow
{
    BROADCOMV3D71_OWN_CALL;
    BroadcomV3D71Texture *texture = [[BroadcomV3D71Texture alloc] initWithDevice:_device descriptor:descriptor memory:_memory
                                                                          offset:_memoryOffset + offset bytesPerRow:bytesPerRow limit:_length - MIN(offset, _length)];
    [texture cutFromBuffer:self];
    return texture;
}

- (id<MTLTexture>)newLinearTextureWithDescriptor:(MTLTextureDescriptor *)descriptor offset:(NSUInteger)offset bytesPerRow:(NSUInteger)bytesPerRow
                                   bytesPerImage:(NSUInteger)bytesPerImage
{
    BROADCOMV3D71_OWN_CALL;
    return [self newTextureWithDescriptor:descriptor offset:offset bytesPerRow:bytesPerRow];
}

/// Tiled as Apple's GPUs have it: not here.
- (id<MTLTexture>)newTiledTextureWithDescriptor:(MTLTextureDescriptor *)descriptor offset:(NSUInteger)offset bytesPerRow:(NSUInteger)bytesPerRow
{
    BROADCOMV3D71_OWN_CALL;
    return nil;
}

#pragma mark What a GPU with memory of its own, or a second GPU, would need

- (id<MTLBuffer>)remoteStorageBuffer
{
    return nil;
}

- (id<MTLBuffer>)newRemoteBufferViewForDevice:(id<MTLDevice>)device
{
    return nil;
}

- (IOSurfaceRef)iosurface
{
    return _surface; // its memory holds it
}

- (void)isOfSurface:(IOSurfaceRef)surface
{
    _surface = surface;
}

- (void)contentsChanged
{
    [self memory:NSMakeRange(_memoryOffset, _length) changedBeside:nil];
}

- (void)memory:(NSRange)range changedBeside:(BroadcomV3D71Copy *)current
{
    [_heap bytes:range changedBeside:current];
    if (_surface != NULL) {
        BroadcomV3D71SurfaceChanged(_surface);
    } else if (_memory.programs) {
        [_device.copies bytes:(const uint8_t *)_memory.contents + range.location length:range.length];
    }
}

- (IOSurfaceRef)_aneIOSurface
{
    return NULL;
}

#pragma mark Housekeeping

- (void)addDebugMarker:(NSString *)marker range:(NSRange)range
{
}

- (void)removeAllDebugMarkers
{
}

/// A heap's bytes and a program's own, but for a surface's, are not the buffer's to give up, and are never volatile: so it is with Apple's drivers.
- (MTLPurgeableState)setPurgeableState:(MTLPurgeableState)state
{
    if (_heap != nil || (_memory.programs && _surface == NULL)) {
        return MTLPurgeableStateNonVolatile;
    }
    const MTLPurgeableState before = BroadcomV3D71Purgeable(&_purgeable, state);
    if (state == MTLPurgeableStateEmpty) {
        @autoreleasepool { // for the list and what is in it
            os_unfair_lock_lock(&_copiesLock);
            NSArray<BroadcomV3D71Copy *> *copies = _copies.allObjects;
            os_unfair_lock_unlock(&_copiesLock);
            for (BroadcomV3D71Copy *copy in copies) {
                [copy drop];
            }
        }
    }
    return before;
}

- (void)hasCopy:(BroadcomV3D71Copy *)copy
{
    if (copy != nil) {
        os_unfair_lock_lock(&_copiesLock);
        _copies = _copies ?: [NSHashTable weakObjectsHashTable];
        @autoreleasepool { // the table takes a hold of others that it compares with
            [_copies addObject:copy];
        }
        os_unfair_lock_unlock(&_copiesLock);
    }
}

- (BOOL)isPurgeable
{
    return [self setPurgeableState:MTLPurgeableStateKeepCurrent] != MTLPurgeableStateNonVolatile;
}

- (kern_return_t)setOwnerWithIdentity:(task_id_token_t)token
{
    return [_memory handOnTo:token]; // a heap's: all of the heap, as memory has one owner
}

- (id<MTLTensor>)newTensorWithDescriptor:(MTLTensorDescriptor *)descriptor offset:(NSUInteger)offset error:(NSError **)error
{
    return BroadcomV3D71Lacks((BroadcomV3D71Device *)self.device, @"tensors", error);
}

- (int)responsibleProcess
{
    return _responsible;
}

- (void)setResponsibleProcess:(int)process
{
    _responsible = process;
}

- (NSUInteger)protectionOptions
{
    return 0;
}

/// Where the GPU has the buffer
- (uint64_t)virtualAddress
{
    return self.gpuAddress;
}

- (BOOL)isAliasable
{
    return _aliasable;
}

/// In a heap: the bytes may be given to another resource while this one lives.
- (void)makeAliasable
{
    if (_heap != nil && !_aliasable) {
        _aliasable = YES;
        if (_heap.type != MTLHeapTypePlacement) { // (or the heap knows it from the start)
            [_heap enterBuffer:NSMakeRange(_memoryOffset, _length) at:&_place];
        }
        [_heap giveBack:_memoryOffset];
    }
}

- (BOOL)doesAliasResource:(id<MTLResource>)resource
{
    return BroadcomV3D71Overlap(self, resource);
}

- (BOOL)doesAliasAnyResources:(const id<MTLResource>[])resources count:(NSUInteger)count
{
    for (NSUInteger i = 0; i < count; i++) {
        if (BroadcomV3D71Overlap(self, resources[i])) {
            return YES;
        }
    }
    return NO;
}

- (BOOL)doesAliasAllResources:(const id<MTLResource>[])resources count:(NSUInteger)count
{
    for (NSUInteger i = 0; i < count; i++) {
        if (!BroadcomV3D71Overlap(self, resources[i])) {
            return NO;
        }
    }
    return YES;
}

// The memory is there from the start: nothing is copied to the GPU that one could wait for.

- (BOOL)isComplete
{
    return YES;
}

- (BOOL)isWriteComplete
{
    return YES;
}

- (void)waitUntilComplete
{
}

@end
