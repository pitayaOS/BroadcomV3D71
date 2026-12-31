// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Heap.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71Heap.h"
#import "BroadcomV3D71Pace.h"
#import "BroadcomV3D71Buffer.h"
#import "BroadcomV3D71Texture.h"
#import <os/lock.h>
#import <unistd.h>
#import <stdatomic.h>

enum { kPage = 16384 };

/// What a texture that has gone still owed to others beside it (-leave:owing:)
@interface BroadcomV3D71Remains : NSObject {
@public
    NSRange bytes;
    BroadcomV3D71Copy *copy; // `_overwritten` counts as it did
    dispatch_block_t brings;
}
@end
@implementation BroadcomV3D71Remains
@end

@implementation BroadcomV3D71Heap {
    BroadcomV3D71Device *_device;
    BroadcomV3D71Memory *_memory;
    NSUInteger _size;
    os_unfair_lock _lock;
    NSMutableIndexSet *_free;                              // in units of kBroadcomV3D71HeapUnit
    NSMutableDictionary<NSNumber *, NSNumber *> *_taken;   // units at an offset in units
    NSUInteger _used;                                      // bytes
    struct Place {
        NSRange bytes;
        __unsafe_unretained BroadcomV3D71Copy *copy;
        BOOL givenUp;
    } *_places;                                            // of the textures
    NSUInteger _placeCount, _placeRoom;
    struct Buffer {
        NSRange bytes;
        NSUInteger *place;                                 // which is the number of this one here
    } *_buffers;                                           // -enterBuffer:at:
    NSUInteger _bufferCount, _bufferRoom;
    NSMutableArray<BroadcomV3D71Remains *> *_remains;      // nil: there were none yet
    _Atomic MTLPurgeableState _purgeable;
    _Atomic int _writing;                                  // -writes:
    uint64_t _renewals;                                    // how often a buffer came
    struct BroadcomV3D71Living *_living; // among the device's heaps
}

+ (void)load
{
    static const char *const names[] = {"MTLHeapSPI"};
    BroadcomV3D71AddProtocols(self, names, 1);
    BroadcomV3D71AnswerMissing(self);
}

- (instancetype)initWithDevice:(BroadcomV3D71Device *)device descriptor:(MTLHeapDescriptor *)descriptor
{
    if (descriptor.type == MTLHeapTypeSparse || descriptor.maxCompatiblePlacementSparsePageSize != 0) {
        [device say:@"no heap for sparse textures and buffers: this GPU's have all of their memory"];
        return nil;
    }
    if (descriptor.size == 0 || descriptor.size > NSUIntegerMax - kPage) {
        return nil;
    }
    self = [super initWithType:descriptor.type options:descriptor.resourceOptions];
    if (self != nil) {
        _device = device;
        _lock = OS_UNFAIR_LOCK_INIT;
        _size = (descriptor.size + kPage - 1) / kPage * kPage; // as Metal gives it: a buffer that is a little longer than was asked for has room
        _memory = [BroadcomV3D71Memory memoryForProgramWithLength:_size written:0 device:device];
        if (_memory == nil) {
            return nil;
        }
        _free = [NSMutableIndexSet indexSetWithIndexesInRange:NSMakeRange(0, _size / kBroadcomV3D71HeapUnit)];
        _taken = [NSMutableDictionary new];
        _living = [device.addresses enter:self heap:YES address:_memory.gpuAddress length:_size contents:_memory.contents];
    }
    return self;
}

#pragma mark Places

/// The first place for `bytes` at a multiple of `alignment`. NSNotFound: there is none.
- (NSUInteger)take:(NSUInteger)bytes alignment:(NSUInteger)alignment
{
    const NSUInteger units = (bytes + kBroadcomV3D71HeapUnit - 1) / kBroadcomV3D71HeapUnit;
    const NSUInteger step = MAX(alignment, (NSUInteger)kBroadcomV3D71HeapUnit) / kBroadcomV3D71HeapUnit;
    __block NSUInteger found = NSNotFound;
    os_unfair_lock_lock(&_lock);
    [_free enumerateRangesUsingBlock:^(NSRange range, BOOL *stop) {
        const NSUInteger start = (range.location + step - 1) / step * step;
        if (start < NSMaxRange(range) && NSMaxRange(range) - start >= units) {
            found = start;
            *stop = YES;
        }
    }];
    if (found != NSNotFound && units != 0) {
        [_free removeIndexesInRange:NSMakeRange(found, units)];
        _taken[@(found)] = @(units);
        _used += units * kBroadcomV3D71HeapUnit;
    }
    os_unfair_lock_unlock(&_lock);
    return found == NSNotFound || units == 0 ? NSNotFound : found * kBroadcomV3D71HeapUnit;
}

- (void)giveBack:(NSUInteger)offset
{
    os_unfair_lock_lock(&_lock);
    NSNumber *place = @(offset / kBroadcomV3D71HeapUnit), *units = _taken[place];
    if (units != nil) {
        [_free addIndexesInRange:NSMakeRange(place.unsignedIntegerValue, units.unsignedIntegerValue)];
        _taken[place] = nil;
        _used -= units.unsignedIntegerValue * kBroadcomV3D71HeapUnit;
    }
    os_unfair_lock_unlock(&_lock);
}

- (NSUInteger)maxAvailableSizeWithAlignment:(NSUInteger)alignment
{
    const NSUInteger step = MAX(alignment, (NSUInteger)kBroadcomV3D71HeapUnit) / kBroadcomV3D71HeapUnit;
    __block NSUInteger most = 0;
    os_unfair_lock_lock(&_lock);
    [_free enumerateRangesUsingBlock:^(NSRange range, BOOL *stop) {
        const NSUInteger start = (range.location + step - 1) / step * step;
        if (start < NSMaxRange(range)) {
            most = MAX(most, NSMaxRange(range) - start);
        }
    }];
    os_unfair_lock_unlock(&_lock);
    return most * kBroadcomV3D71HeapUnit;
}

/// Whether what is written through one of the two is in the other: BroadcomV3D71Heap.h
static BOOL areBeside(const struct Place *a, const struct Place *b)
{
    return a->copy != b->copy && !a->givenUp && !b->givenUp && NSIntersectionRange(a->bytes, b->bytes).length != 0;
}

static BOOL isIn(NSRange inner, NSRange outer)
{
    return inner.location >= outer.location && NSMaxRange(inner) <= NSMaxRange(outer);
}

- (void)enter:(BroadcomV3D71Copy *)copy bytes:(NSRange)range
{
    os_unfair_lock_lock(&_lock);
    if (_placeCount == _placeRoom) {
        _placeRoom = MAX(2 * _placeRoom, (NSUInteger)16);
        _places = reallocf(_places, _placeRoom * sizeof(_places[0]));
        if (_places == NULL) {
            abort(); // no 512 bytes for this program
        }
    }
    const struct Place place = {range, copy, NO};
    for (NSUInteger k = 0; k < _placeCount && self.type == MTLHeapTypePlacement; k++) { // (else the heap gives no place twice that was not given up)
        if (areBeside(&_places[k], &place)) {
            atomic_store(&_places[k].copy->_beside, YES);
            atomic_store(&copy->_beside, YES);
        }
    }
    _places[_placeCount++] = place;
    os_unfair_lock_unlock(&_lock);
}

/// With the lock: where the texture is, or NULL
- (const struct Place *)placeOf:(BroadcomV3D71Copy *)copy
{
    for (NSUInteger k = 0; k < _placeCount; k++) {
        if (_places[k].copy == copy) {
            return &_places[k];
        }
    }
    return NULL;
}

- (void)givesUp:(BroadcomV3D71Copy *)copy
{
    __attribute__((objc_precise_lifetime, unused)) NSArray<BroadcomV3D71Remains *> *gone = nil; // until the lock is given back
    os_unfair_lock_lock(&_lock);
    for (NSUInteger k = 0; k < _placeCount; k++) {
        _places[k].givenUp |= _places[k].copy == copy;
    }
    gone = [self takesUseless];
    os_unfair_lock_unlock(&_lock);
}

- (void)bringRowsBeside:(BroadcomV3D71Copy *)copy covered:(BOOL)covered
{
    if (!BroadcomV3D71AnyOwes()) {
        return;
    }
    os_unfair_lock_lock(&_lock);
    const struct Place *const place = [self placeOf:copy];
    const struct Place own = place != NULL ? *place : (struct Place){.givenUp = YES};
    os_unfair_lock_unlock(&_lock);
    if (!own.givenUp) {
        [self bringRowsFor:own covered:covered];
    }
}

/// What textures have that are beside this place, or were when they went
- (void)bringRowsFor:(struct Place)own covered:(BOOL)covered
{
    for (BOOL goes = BroadcomV3D71AnyOwes(); goes;) {
        NSMutableArray<BroadcomV3D71Remains *> *remains = nil;
        NSMutableArray<BroadcomV3D71Texture *> *owners = nil; // (let go of without the lock: one that goes takes it)
        goes = NO;
        os_unfair_lock_lock(&_lock);
        for (NSUInteger k = 0; k < _placeCount; k++) {
            const struct Place *const place = &_places[k];
            if (areBeside(place, &own) && atomic_load(&place->copy->_owes) && !atomic_load(&place->copy->_overwritten)) {
                if (covered && isIn(place->bytes, own.bytes)) {
                    atomic_store(&place->copy->_overwritten, YES); // from now on: its texture may go while a job writes the bytes, and would bring its rows over that. (-bringOwnRows waits for one that does it now)
                }
                BroadcomV3D71Texture *owner = place->copy->_owner;
                goes |= owner == nil; // another thread lets go of its last hold at this moment, and leaves here what brings them
                if (owner != nil) {
                    owners = owners ?: [NSMutableArray array];
                    [owners addObject:owner];
                }
            }
        }
        for (BroadcomV3D71Remains *one in _remains) {
            if (NSIntersectionRange(one->bytes, own.bytes).length != 0) {
                if (covered && isIn(one->bytes, own.bytes)) {
                    atomic_store(&one->copy->_overwritten, YES);
                }
                remains = remains ?: [NSMutableArray array];
                [remains addObject:one];
            }
        }
        os_unfair_lock_unlock(&_lock);
        for (BroadcomV3D71Remains *one in remains) {
            one->brings(); // (and waits for another thread that does)
        }
        if (remains != nil) {
            os_unfair_lock_lock(&_lock);
            for (BroadcomV3D71Remains *one in remains) { // (which are let go of without the lock: `remains` has them)
                [_remains removeObjectIdenticalTo:one];
            }
            os_unfair_lock_unlock(&_lock);
        }
        for (BroadcomV3D71Texture *owner in owners) {
            [owner bringOwnRows];
        }
        if (goes) {
            usleep(20);
        }
    }
}

/// With the lock: whether there is a texture beside one that was there
- (BOOL)isAnyBeside:(NSRange)bytes
{
    for (NSUInteger k = 0; k < _placeCount; k++) {
        if (!_places[k].givenUp && NSIntersectionRange(_places[k].bytes, bytes).length != 0) {
            return YES;
        }
    }
    return NO;
}

/// With the lock: what nobody can ask for any more goes. To be let go of without it
- (NSArray<BroadcomV3D71Remains *> *)takesUseless
{
    NSArray<BroadcomV3D71Remains *> *const before = _remains.count != 0 ? [_remains copy] : nil;
    for (BroadcomV3D71Remains *one in before) {
        if (atomic_load(&one->copy->_overwritten) || ![self isAnyBeside:one->bytes]) {
            [_remains removeObjectIdenticalTo:one];
        }
    }
    return before;
}

- (void)leave:(BroadcomV3D71Copy *)copy owing:(dispatch_block_t)brings
{
    __attribute__((objc_precise_lifetime, unused)) NSArray<BroadcomV3D71Remains *> *gone = nil; // until the lock is given back
    os_unfair_lock_lock(&_lock);
    for (NSUInteger k = 0; k < _placeCount; k++) {
        if (_places[k].copy == copy) {
            const struct Place place = _places[k];
            _places[k] = _places[--_placeCount];
            if (brings != nil && !place.givenUp && [self isAnyBeside:place.bytes]) {
                BroadcomV3D71Remains *const one = [BroadcomV3D71Remains new];
                one->bytes = place.bytes;
                one->copy = copy;
                one->brings = brings;
                _remains = _remains ?: [NSMutableArray new];
                [_remains addObject:one];
            }
            break;
        }
    }
    gone = [self takesUseless];
    os_unfair_lock_unlock(&_lock);
}

- (void)bytes:(NSRange)range changedBeside:(BroadcomV3D71Copy *)current
{
    os_unfair_lock_lock(&_lock);
    for (NSUInteger k = 0; k < _placeCount; k++) {
        if (_places[k].copy != current && NSIntersectionRange(_places[k].bytes, range).length != 0) {
            atomic_fetch_add(&_places[k].copy->_changes, 1);
            atomic_store(&_places[k].copy->_overwritten, YES);
        }
    }
    __attribute__((objc_precise_lifetime, unused)) NSArray<BroadcomV3D71Remains *> *gone = nil; // until the lock is given back
    if (_remains.count != 0) {
        for (BroadcomV3D71Remains *one in _remains) {
            if (NSIntersectionRange(one->bytes, range).length != 0) {
                atomic_store(&one->copy->_overwritten, YES);
            }
        }
        gone = [self takesUseless];
    }
    os_unfair_lock_unlock(&_lock);
}

- (void)enterBuffer:(NSRange)bytes at:(NSUInteger *)place
{
    NSMutableArray<BroadcomV3D71Copy *> *copies = nil;
    os_unfair_lock_lock(&_lock);
    if (_bufferCount == _bufferRoom) {
        _bufferRoom = MAX(2 * _bufferRoom, (NSUInteger)16);
        _buffers = reallocf(_buffers, _bufferRoom * sizeof(_buffers[0]));
        if (_buffers == NULL) {
            abort(); // no 256 bytes for this program
        }
    }
    *place = _bufferCount;
    _buffers[_bufferCount++] = (struct Buffer){bytes, place};
    _renewals++; // what the program writes by its address nobody is told
    for (NSUInteger k = 0; k < _placeCount; k++) { // (also if none owes rows yet: another thread's job may be about to)
        if (NSIntersectionRange(_places[k].bytes, bytes).length != 0) {
            copies = copies ?: [NSMutableArray array];
            [copies addObject:_places[k].copy]; // which its texture holds until it has called -leave:
        }
    }
    os_unfair_lock_unlock(&_lock);
    for (BroadcomV3D71Copy *copy in copies) { // a job's end that has not seen the buffer yet is over then
        os_unfair_lock_lock(&copy->_making);
        os_unfair_lock_unlock(&copy->_making);
    }
    if (self.type == MTLHeapTypePlacement) { // elsewhere such a texture has lost its place
        [self bringRowsFor:(struct Place){.bytes = bytes} covered:NO];
    }
}

- (void)leaveBufferAt:(NSUInteger *)place
{
    os_unfair_lock_lock(&_lock);
    _buffers[*place] = _buffers[--_bufferCount]; // the last one, there
    *_buffers[*place].place = *place;
    os_unfair_lock_unlock(&_lock);
}

- (void)writes:(BOOL)begins
{
    atomic_fetch_add(&_writing, begins ? 1 : -1);
}

- (uint64_t)renewalsFor:(BroadcomV3D71Copy *)copy
{
    if (atomic_load(&_writing) != 0) { // (first of all: what is written is counted before that is over)
        return kBroadcomV3D71NotKnown;
    }
    os_unfair_lock_lock(&_lock);
    const uint64_t renewals = _renewals;
    const struct Place *const own = [self placeOf:copy];
    BOOL known = own != NULL && !own->givenUp;
    for (NSUInteger k = 0; k < _bufferCount && known; k++) {
        known = NSIntersectionRange(_buffers[k].bytes, own->bytes).length == 0;
    }
    os_unfair_lock_unlock(&_lock);
    return known ? renewals : kBroadcomV3D71NotKnown;
}

- (BOOL)hasBufferIn:(NSRange)range
{
    BOOL has = NO;
    os_unfair_lock_lock(&_lock);
    for (NSUInteger k = 0; k < _bufferCount && !has; k++) {
        has = NSIntersectionRange(_buffers[k].bytes, range).length != 0;
    }
    os_unfair_lock_unlock(&_lock);
    return has;
}

- (void)dealloc
{
    [_device.addresses leave:_living];
    free(_places);
    free(_buffers);
}

#pragma mark What the program asks

- (id<MTLDevice>)device
{
    return _device;
}

- (NSUInteger)size
{
    return _size;
}

- (NSUInteger)usedSize
{
    os_unfair_lock_lock(&_lock);
    const NSUInteger used = _used;
    os_unfair_lock_unlock(&_lock);
    return used;
}

- (NSUInteger)currentAllocatedSize
{
    return _memory.length;
}

- (NSUInteger)allocatedSize
{
    return _memory.length;
}

- (MTLPurgeableState)setPurgeableState:(MTLPurgeableState)state
{
    const MTLPurgeableState before = BroadcomV3D71Purgeable(&_purgeable, state);
    if (state == MTLPurgeableStateEmpty) {
        __attribute__((objc_precise_lifetime, unused)) NSArray *gone = nil;
        os_unfair_lock_lock(&_lock);
        gone = _remains;
        _remains = nil;
        for (NSUInteger k = 0; k < _placeCount; k++) {
            [_places[k].copy drop];
        }
        os_unfair_lock_unlock(&_lock);
    }
    return before;
}

/// What a resource of the heap has: the heap's storage, cache and tracking, whatever was asked for it (so an M4 Max, whichever way it is asked). Nothing here goes by the tracking
- (MTLResourceOptions)optionsFor:(MTLResourceOptions)options
{
    return self.resourceOptions;
}

- (id<MTLBuffer>)newBufferWithLength:(NSUInteger)length options:(MTLResourceOptions)options
{
    BROADCOMV3D71_OWN_CALL;
    const NSUInteger offset = self.type == MTLHeapTypeAutomatic ? [self take:length alignment:kBroadcomV3D71HeapUnit] : NSNotFound;
    if (offset == NSNotFound) {
        return nil;
    }
    return [[BroadcomV3D71Buffer alloc] initWithDevice:_device memory:_memory offset:offset length:length options:[self optionsFor:options] heap:self];
}

- (id<MTLBuffer>)newBufferWithLength:(NSUInteger)length options:(MTLResourceOptions)options atOffset:(NSUInteger)offset
{
    BROADCOMV3D71_OWN_CALL;
    if (self.type != MTLHeapTypePlacement || length == 0 || offset > _size || length > _size - offset) {
        return nil;
    }
    return [[BroadcomV3D71Buffer alloc] initWithDevice:_device memory:_memory offset:offset length:length options:[self optionsFor:options] heap:self];
}

- (id<MTLTexture>)newTextureWithDescriptor:(MTLTextureDescriptor *)descriptor
{
    BROADCOMV3D71_OWN_CALL;
    const NSUInteger bytes = [BroadcomV3D71Texture bytesForDescriptor:descriptor bytesPerRow:0];
    if (bytes == 0) {
        [_device say:[NSString stringWithFormat:@"no texture on a heap of format %lu, type %lu, %lux%lux%lu, %lu samples%@", (unsigned long)descriptor.pixelFormat,
                      (unsigned long)descriptor.textureType, (unsigned long)descriptor.width, (unsigned long)descriptor.height, (unsigned long)descriptor.depth,
                      (unsigned long)descriptor.sampleCount, [BroadcomV3D71Texture whyNot:descriptor]]];
    }
    const NSUInteger offset = self.type == MTLHeapTypeAutomatic && bytes != 0 ? [self take:bytes alignment:kBroadcomV3D71TextureAlignment] : NSNotFound;
    if (offset == NSNotFound) {
        return nil;
    }
    return [self textureWithDescriptor:descriptor offset:offset];
}

- (id<MTLTexture>)newTextureWithDescriptor:(MTLTextureDescriptor *)descriptor atOffset:(NSUInteger)offset
{
    BROADCOMV3D71_OWN_CALL;
    return self.type == MTLHeapTypePlacement && offset <= _size ? [self textureWithDescriptor:descriptor offset:offset] : nil;
}

- (id<MTLTexture>)textureWithDescriptor:(MTLTextureDescriptor *)descriptor offset:(NSUInteger)offset
{
    MTLTextureDescriptor *own = [descriptor copy];
    own.resourceOptions = [self optionsFor:descriptor.resourceOptions];
    BroadcomV3D71Texture *texture = [[BroadcomV3D71Texture alloc] initWithDevice:_device descriptor:own memory:_memory offset:offset
                                                                     bytesPerRow:0 limit:_size - offset];
    if (texture == nil) {
        [self giveBack:offset];
    }
    [texture cutFromHeap:self];
    return texture;
}

- (NSUInteger)protectionOptions
{
    return 0;
}

@end
