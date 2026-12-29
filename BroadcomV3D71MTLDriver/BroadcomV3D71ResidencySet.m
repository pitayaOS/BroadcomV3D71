// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71ResidencySet.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71ResidencySet.h"

@implementation BroadcomV3D71ResidencySet {
    NSObject *_guard;
    BroadcomV3D71Device *_device;
    NSString *_label;
    NSMutableOrderedSet<id<MTLAllocation>> *_allocations; // with what is added and not committed
    uint64_t _committed;                                  // the bytes of all at the last commit
    NSArray<BroadcomV3D71Buffer *> *_programsBuffers;     // and of them those over the program's own memory
    uint64_t _generation, _expired;                       // whoever counts what the set is used for says at which number it is, and which is over
    NSMapTable<id<MTLAllocation>, NSNumber *> *_removed;  // what is not in the set any more, and at which number it was taken out
    NSOrderedSet<id<MTLAllocation>> *_committedOnes;
}

+ (void)load
{
    static const char *const names[] = {"MTLResidencySetSPI"};
    BroadcomV3D71AddProtocols(self, names, 1);
    BroadcomV3D71AnswerMissing(self);
}

- (instancetype)initWithDevice:(BroadcomV3D71Device *)device descriptor:(MTLResidencySetDescriptor *)descriptor
{
    self = [super init];
    if (self != nil) {
        _guard = [NSObject new];
        _device = device;
        _label = [descriptor.label copy];
        _allocations = [NSMutableOrderedSet orderedSet];
        _committedOnes = [NSOrderedSet orderedSet];
        _removed = [NSMapTable strongToStrongObjectsMapTable];
        _generation = _expired = 1;
    }
    return self;
}

- (id<MTLDevice>)device
{
    return _device;
}

- (NSString *)label
{
    return _label;
}

- (void)addAllocation:(id<MTLAllocation>)allocation
{
    if (allocation != nil) {
        [self addAllocations:&allocation count:1];
    }
}

- (void)addAllocations:(const id<MTLAllocation> __unsafe_unretained[])allocations count:(NSUInteger)count
{
    @synchronized(_guard) {
        [_allocations addObjects:allocations count:count];
        for (NSUInteger i = 0; i < count && _removed.count != 0; i++) {
            [_removed removeObjectForKey:allocations[i]];
        }
    }
}

- (void)removeAllocation:(id<MTLAllocation>)allocation
{
    if (allocation != nil) {
        [self removeAllocations:&allocation count:1];
    }
}

- (void)removeAllocations:(const id<MTLAllocation> __unsafe_unretained[])allocations count:(NSUInteger)count
{
    @synchronized(_guard) {
        for (NSUInteger i = 0; i < count; i++) {
            [_allocations removeObject:allocations[i]];
            [self remember:allocations[i]];
        }
    }
}

- (void)removeAllAllocations
{
    @synchronized(_guard) {
        [_allocations removeAllObjects];
        for (id<MTLAllocation> allocation in _committedOnes) {
            [self remember:allocation];
        }
    }
}

/// With the lock held: `allocation` was taken out, after a commit that had it
- (void)remember:(id<MTLAllocation>)allocation
{
    if ([_committedOnes containsObject:allocation] && [_removed objectForKey:allocation] == nil) {
        [_removed setObject:@(_generation) forKey:allocation];
    }
}

- (BOOL)containsAllocation:(id<MTLAllocation>)allocation
{
    @synchronized(_guard) {
        return [_allocations containsObject:allocation];
    }
}

- (NSArray<id<MTLAllocation>> *)allAllocations
{
    @synchronized(_guard) {
        return [_allocations.array copy];
    }
}

- (NSUInteger)allocationCount
{
    @synchronized(_guard) {
        return _allocations.count;
    }
}

- (void)commit
{
    // what was taken out is let go of now, also in a program whose thread has no pool of its own
    @autoreleasepool {
        [self commitLocked];
    }
}

- (void)commitLocked
{
    @synchronized(_guard) {
        _committed = 0;
        NSMutableArray<BroadcomV3D71Buffer *> *buffers = [NSMutableArray array];
        for (id<MTLAllocation> allocation in _allocations) {
            _committed += allocation.allocatedSize;
            id buffer = [(id)allocation conformsToProtocol:@protocol(MTLTexture)] ? [(id<MTLTexture>)allocation buffer] : allocation;
            if ([buffer isKindOfClass:[BroadcomV3D71Buffer class]] && [(BroadcomV3D71Buffer *)buffer memory].programs) {
                [buffers addObject:buffer];
            }
        }
        _programsBuffers = [buffers copy];
        NSMutableOrderedSet<id<MTLAllocation>> *committed = [_allocations mutableCopy];
        for (id<MTLAllocation> allocation in _removed.keyEnumerator.allObjects) {
            if ([_removed objectForKey:allocation].unsignedLongLongValue <= _expired) {
                [_removed removeObjectForKey:allocation];
            } else {
                [committed addObject:allocation]; // what still runs may use it
            }
        }
        _committedOnes = committed;
    }
}

// What Metal's layer for developers (MTL_DEBUG_LAYER=1) asks, to tell a program that uses what is in no set. It counts the uses and sets
// the numbers itself; the answers are those that Apple's sets give after the same steps.

- (uint64_t)currentGeneration
{
    @synchronized(_guard) {
        return _generation;
    }
}

- (void)setCurrentGeneration:(uint64_t)generation
{
    @synchronized(_guard) {
        _generation = generation;
    }
}

- (uint64_t)expiredGeneration
{
    @synchronized(_guard) {
        return _expired;
    }
}

- (void)setExpiredGeneration:(uint64_t)generation
{
    @synchronized(_guard) {
        _expired = generation;
    }
}

/// When it was taken out, of what was committed; 0: it was not
- (uint64_t)generationForAllocation:(id<MTLAllocation>)allocation
{
    @synchronized(_guard) {
        return [_removed objectForKey:allocation].unsignedLongLongValue;
    }
}

- (NSArray<id<MTLAllocation>> *)allCommittedAllocations
{
    @synchronized(_guard) {
        return _committedOnes.array;
    }
}

- (NSArray<BroadcomV3D71Buffer *> *)programsBuffers
{
    @synchronized(_guard) {
        return _programsBuffers;
    }
}

- (uint64_t)allocatedSize
{
    @synchronized(_guard) {
        return _committed;
    }
}

// There is nothing to bring to the GPU, or to take from it.

- (void)requestResidency
{
}

- (void)endResidency
{
}

@end
