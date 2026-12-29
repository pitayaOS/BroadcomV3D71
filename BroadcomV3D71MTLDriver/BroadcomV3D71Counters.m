// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Counters.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71Counters.h"
#import <stdatomic.h>
#import <time.h>

@interface BroadcomV3D71Counter : NSObject <MTLCounter>
@end

@protocol Given
- (id)_descriptorAtIndex:(NSUInteger)index;
@end

@implementation BroadcomV3D71Counter

- (NSString *)name
{
    return MTLCommonCounterTimestamp;
}

@end

@interface BroadcomV3D71CounterSet : NSObject <MTLCounterSet>
@end

@implementation BroadcomV3D71CounterSet {
    NSArray<id<MTLCounter>> *_counters;
}

- (instancetype)init
{
    self = [super init];
    if (self != nil) {
        _counters = @[[BroadcomV3D71Counter new]];
    }
    return self;
}

- (NSString *)name
{
    return MTLCommonCounterSetTimestamp;
}

- (NSArray<id<MTLCounter>> *)counters
{
    return _counters;
}

@end

id<MTLCounterSet> BroadcomV3D71TimestampSet(void)
{
    static BroadcomV3D71CounterSet *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        set = [BroadcomV3D71CounterSet new];
    });
    return set;
}

enum { kLeastBytes = 8, kMostBytes = 32768 }; // of a buffer, as on Apple's GPUs

@implementation BroadcomV3D71CounterSamples {
    BroadcomV3D71Device *_device;
    NSString *_label;
    NSUInteger _count;
    _Atomic uint64_t *_times; // written where command buffers run, and read by any thread
}

- (instancetype)initWithDevice:(BroadcomV3D71Device *)device descriptor:(MTLCounterSampleBufferDescriptor *)descriptor error:(NSError **)error
{
    self = [super init];
    const NSUInteger count = descriptor.sampleCount;
    NSString *why = descriptor.counterSet != BroadcomV3D71TimestampSet() ? @"The device has no such set of counters."
        : count < kLeastBytes / sizeof(uint64_t) || count > kMostBytes / sizeof(uint64_t)
            ? [NSString stringWithFormat:@"%lu samples: a buffer has from 1 to %lu.", (unsigned long)count, kMostBytes / sizeof(uint64_t)] : nil;
    if (self != nil && why == nil) {
        _device = device;
        _label = [descriptor.label copy];
        _count = count;
        _times = calloc(count, sizeof(uint64_t));
        why = _times == NULL ? @"There is no memory for a buffer of samples." : nil;
    }
    if (why != nil) {
        if (error != NULL) {
            *error = [NSError errorWithDomain:MTLCounterErrorDomain code:count != 0 && _count == count ? MTLCounterSampleBufferErrorOutOfMemory : MTLCounterSampleBufferErrorInvalid
                                     userInfo:@{NSLocalizedDescriptionKey : why}];
        }
        return nil;
    }
    return self;
}

- (void)dealloc
{
    free(_times);
}

- (id<MTLDevice>)device
{
    return _device;
}

- (NSString *)label
{
    return _label;
}

- (NSUInteger)sampleCount
{
    return _count;
}

- (NSData *)resolveCounterRange:(NSRange)range
{
    if (range.location > _count || range.length > _count - range.location) {
        return nil;
    }
    NSMutableData *data = [NSMutableData dataWithLength:range.length * sizeof(uint64_t)];
    uint64_t *to = data.mutableBytes;
    for (NSUInteger i = 0; i < range.length; i++) {
        to[i] = atomic_load_explicit(&_times[range.location + i], memory_order_relaxed);
    }
    return data;
}

- (void)takeAt:(NSIndexSet *)places
{
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    [places enumerateIndexesUsingBlock:^(NSUInteger place, BOOL *stop) {
        if (place < self->_count) {
            atomic_store_explicit(&self->_times[place], now, memory_order_relaxed);
        }
    }];
}

@end

static void ask(BroadcomV3D71SamplePlaces **places, id<MTLCounterSampleBuffer> buffer, NSUInteger place)
{
    if (place == MTLCounterDontSample || ![buffer isKindOfClass:[BroadcomV3D71CounterSamples class]]) {
        return;
    }
    *places = *places ?: [NSMapTable strongToStrongObjectsMapTable];
    NSMutableIndexSet *known = (NSMutableIndexSet *)[*places objectForKey:(BroadcomV3D71CounterSamples *)buffer] ?: [NSMutableIndexSet indexSet];
    [known addIndex:place];
    [*places setObject:known forKey:(BroadcomV3D71CounterSamples *)buffer];
}

enum { kAttachments = 4 }; // that a descriptor has

/// A place of a pass's list of such buffers, or nil. The usual subscript makes a descriptor for each place that the program left out, which is all of
/// them for nearly every pass, and the encoder's copy of the pass's descriptor then has them too.
static id given(id attachments, NSUInteger i)
{
    return [attachments respondsToSelector:@selector(_descriptorAtIndex:)] ? [(id<Given>)attachments _descriptorAtIndex:i] : attachments[i];
}

void BroadcomV3D71SamplesOfPass(MTLRenderPassDescriptor *pass, BroadcomV3D71SamplePlaces **begins, BroadcomV3D71SamplePlaces **ends)
{
    id const attachments = pass.sampleBufferAttachments;
    for (NSUInteger i = 0; i < kAttachments; i++) {
        MTLRenderPassSampleBufferAttachmentDescriptor *one = given(attachments, i);
        if (one.sampleBuffer != nil) {
            ask(begins, one.sampleBuffer, one.startOfVertexSampleIndex);
            ask(begins, one.sampleBuffer, one.startOfFragmentSampleIndex);
            ask(ends, one.sampleBuffer, one.endOfVertexSampleIndex);
            ask(ends, one.sampleBuffer, one.endOfFragmentSampleIndex);
        }
    }
}

void BroadcomV3D71SamplesOfDispatches(MTLComputePassDescriptor *pass, BroadcomV3D71SamplePlaces **begins, BroadcomV3D71SamplePlaces **ends)
{
    id const attachments = pass.sampleBufferAttachments;
    for (NSUInteger i = 0; i < kAttachments; i++) {
        MTLComputePassSampleBufferAttachmentDescriptor *one = given(attachments, i);
        if (one.sampleBuffer != nil) {
            ask(begins, one.sampleBuffer, one.startOfEncoderSampleIndex);
            ask(ends, one.sampleBuffer, one.endOfEncoderSampleIndex);
        }
    }
}

void BroadcomV3D71SamplesOfCopies(MTLBlitPassDescriptor *pass, BroadcomV3D71SamplePlaces **begins, BroadcomV3D71SamplePlaces **ends)
{
    id const attachments = pass.sampleBufferAttachments;
    for (NSUInteger i = 0; i < kAttachments; i++) {
        MTLBlitPassSampleBufferAttachmentDescriptor *one = given(attachments, i);
        if (one.sampleBuffer != nil) {
            ask(begins, one.sampleBuffer, one.startOfEncoderSampleIndex);
            ask(ends, one.sampleBuffer, one.endOfEncoderSampleIndex);
        }
    }
}
