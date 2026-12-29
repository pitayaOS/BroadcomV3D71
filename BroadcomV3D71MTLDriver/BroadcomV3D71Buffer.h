// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Buffer.h
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71Memory.h"

@class BroadcomV3D71Copy, BroadcomV3D71Heap;

/// What a resource says of itself from its options, the same for buffers and textures
static inline MTLStorageMode BroadcomV3D71StorageMode(MTLResourceOptions options)
{
    return (MTLStorageMode)((options & MTLResourceStorageModeMask) >> MTLResourceStorageModeShift);
}

static inline MTLCPUCacheMode BroadcomV3D71CacheMode(MTLResourceOptions options)
{
    return (MTLCPUCacheMode)((options & MTLResourceCPUCacheModeMask) >> MTLResourceCPUCacheModeShift);
}

static inline MTLHazardTrackingMode BroadcomV3D71TrackingMode(MTLResourceOptions options)
{
    const MTLHazardTrackingMode mode = (MTLHazardTrackingMode)((options & MTLResourceHazardTrackingModeMask) >> MTLResourceHazardTrackingModeShift);
    return mode == MTLHazardTrackingModeDefault ? MTLHazardTrackingModeTracked : mode;
}

/// The options as a resource tells them, with the tracking that it has and not that nobody said which
static inline MTLResourceOptions BroadcomV3D71ToldOptions(MTLResourceOptions options)
{
    return (options & ~(MTLResourceOptions)MTLResourceHazardTrackingModeMask) | (MTLResourceOptions)BroadcomV3D71TrackingMode(options) << MTLResourceHazardTrackingModeShift;
}

@interface BroadcomV3D71Buffer : _MTLResource <MTLBuffer>

/// `length` bytes of `memory` from `offset` on. With a heap, the bytes go back to it when the buffer goes.
- (instancetype)initWithDevice:(BroadcomV3D71Device *)device memory:(BroadcomV3D71Memory *)memory offset:(NSUInteger)offset
                        length:(NSUInteger)length options:(MTLResourceOptions)options heap:(BroadcomV3D71Heap *)heap;

@property (readonly, nonatomic) BroadcomV3D71Memory *memory;
@property (readonly, nonatomic) NSUInteger memoryOffset;
/// Where its bytes are in this program, for the driver's own reading and writing: also of a private buffer, whose `contents` is
/// NULL to the program
@property (readonly, nonatomic) uint8_t *bytes;
/// What to add to `bytes` for the address that the program has the same memory at: two buffers over the same memory of a program have the
/// same address there, while the driver has it mapped once for each.
@property (readonly, nonatomic) ptrdiff_t programsAway;

/// `gpuAddress`, `length`, `bytes`, `programsAway` and whether it is private, for every buffer that is set: calls, and not a dozen messages to it and its memory
@property (readonly, nonatomic, direct) uint64_t address;
@property (readonly, nonatomic, direct) NSUInteger size;
@property (readonly, nonatomic, direct) uint8_t *at;
@property (readonly, nonatomic, direct) ptrdiff_t away;
@property (readonly, nonatomic, direct) BOOL hidden;

/// The buffer is this surface's memory, which it holds: `iosurface` from now on
- (void)isOfSurface:(IOSurfaceRef)surface;
- (IOSurfaceRef)iosurface;

/// A texture over the buffer has this copy, which the buffer does not hold: it goes when the program gives the buffer's contents up
- (void)hasCopy:(BroadcomV3D71Copy *)copy;

/// The GPU or a copy wrote into it: if it is a surface's memory, other programs see that the surface changed
- (void)contentsChanged;
/// The same for a part of its memory, through a texture over the buffer, whose copy (`current`) is not old by it
- (void)memory:(NSRange)range changedBeside:(BroadcomV3D71Copy *)current;

@end

/// For v3dperf: which surfaces each command buffer writes, and how long it takes. The writes between the two calls on one thread are its own.
void BroadcomV3D71PerfWrote(IOSurfaceRef surface);
/// For the same: the surfaces that the GPU gets, and which of them the CPU has without its caches (write-combined, mostly)
void BroadcomV3D71PerfMapped(IOSurfaceRef surface, BOOL uncached);
void BroadcomV3D71PerfCommitBegins(void);
void BroadcomV3D71PerfCommitEnds(BroadcomV3D71Device *device, uint64_t nanoseconds);

/// Tells every program that a surface's contents changed: its seed (IOSurfaceGetSeed) goes up by one, as Apple's drivers have it
/// after a command buffer that wrote into the surface. To be called when the writing is done: who sees the new seed reads.
static inline void BroadcomV3D71SurfaceChanged(IOSurfaceRef surface)
{
    BroadcomV3D71PerfWrote(surface);
    // a lock for writing counts as a change; it waits for nobody
    IOSurfaceLock(surface, kIOSurfaceLockAvoidSync, NULL);
    IOSurfaceUnlock(surface, kIOSurfaceLockAvoidSync, NULL);
}
