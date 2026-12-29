// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Counters.h
//  BroadcomV3D71MTLDriver
//
//  Metal's counters: the time alone, taken at the ends of an encoder's work, as on Apple's GPUs.
//

#import "BroadcomV3D71Device.h"

NS_ASSUME_NONNULL_BEGIN

/// Metal's "timestamp", the one set that there is, always the same object
id<MTLCounterSet> BroadcomV3D71TimestampSet(void);

/// Times in nanoseconds of the CPU's clock (sampleTimestamps:gpuTimestamp:), 0 for one that was not taken
@interface BroadcomV3D71CounterSamples : NSObject <MTLCounterSampleBuffer>
- (nullable instancetype)initWithDevice:(BroadcomV3D71Device *)device descriptor:(MTLCounterSampleBufferDescriptor *)descriptor error:(NSError **)error;

/// The time now, for each of the places. One past the end is left out.
- (void)takeAt:(NSIndexSet *)places;
@end

/// What an encoder's descriptor asks for: the buffers, and in each the places for when its work begins and when it ends. Nil: nothing.
/// A pass's vertices and its fragments have the same two times: how long the GPU was at the first alone is not known here.
typedef NSMapTable<BroadcomV3D71CounterSamples *, NSIndexSet *> BroadcomV3D71SamplePlaces;
void BroadcomV3D71SamplesOfPass(MTLRenderPassDescriptor *pass, BroadcomV3D71SamplePlaces *_Nullable *_Nonnull begins, BroadcomV3D71SamplePlaces *_Nullable *_Nonnull ends);
void BroadcomV3D71SamplesOfDispatches(MTLComputePassDescriptor *pass, BroadcomV3D71SamplePlaces *_Nullable *_Nonnull begins,
                                      BroadcomV3D71SamplePlaces *_Nullable *_Nonnull ends);
void BroadcomV3D71SamplesOfCopies(MTLBlitPassDescriptor *pass, BroadcomV3D71SamplePlaces *_Nullable *_Nonnull begins, BroadcomV3D71SamplePlaces *_Nullable *_Nonnull ends);

NS_ASSUME_NONNULL_END
