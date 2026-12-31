// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71ParallelPass.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71ParallelPass.h"
#import "BroadcomV3D71Pace.h"
#import "BroadcomV3D71CommandQueue.h"

// Metal's base class has part of the protocol, which the compiler cannot know; and what is not written here is answered by
// +resolveInstanceMethod: below.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wprotocol"
#pragma clang diagnostic ignored "-Wobjc-protocol-property-synthesis"
#pragma clang diagnostic ignored "-Wincomplete-implementation"

static const char *const kProtocols[] = {"MTLParallelRenderCommandEncoder", "MTLParallelRenderCommandEncoderSPI", "MTLCommandEncoder", "MTLCommandEncoderSPI"};

@implementation BroadcomV3D71ParallelRenderCommandEncoder {
    NSObject *_guard;
    BroadcomV3D71RenderCommandEncoder *_whole;                     // the pass: it loads, clears and stores
    NSMutableArray<BroadcomV3D71RenderCommandEncoder *> *_parts;   // the encoders that the program has, in the order of their making
}

+ (void)load
{
    static const char *const names[] = {"MTLParallelRenderCommandEncoderSPI", "MTLCommandEncoderSPI"};
    BroadcomV3D71AddProtocols(self, names, 2);
    BroadcomV3D71AnswerMissing(self);
}

+ (BOOL)resolveInstanceMethod:(SEL)selector
{
    return BroadcomV3D71AnswerNothing(self, selector, kProtocols, sizeof(kProtocols) / sizeof(kProtocols[0]))
        || [super resolveInstanceMethod:selector];
}

- (instancetype)initWithCommandBuffer:(BroadcomV3D71CommandBuffer *)buffer descriptor:(MTLRenderPassDescriptor *)descriptor
{
    BroadcomV3D71RenderCommandEncoder *whole = [[BroadcomV3D71RenderCommandEncoder alloc] initWithCommandBuffer:buffer descriptor:descriptor];
    if (whole == nil) {
        return nil;
    }
    // after the whole's, so that the command buffer has this one for the encoder that is open
    self = [super initWithCommandBuffer:buffer renderPassDescriptor:descriptor];
    if (self != nil) {
        _guard = [NSObject new];
        _whole = whole;
        _parts = [NSMutableArray array];
    }
    return self;
}

/// The base class makes a command buffer for each: here they all belong to the pass's own.
- (id<MTLRenderCommandEncoder>)renderCommandEncoder
{
    BROADCOMV3D71_OWN_CALL;
    @synchronized(_guard) {
        BroadcomV3D71RenderCommandEncoder *part = [_whole newPart];
        if (part != nil) {
            [_parts addObject:part];
        }
        return part;
    }
}

- (void)setColorStoreAction:(MTLStoreAction)action atIndex:(NSUInteger)index
{
    [_whole setColorStoreAction:action atIndex:index];
}

- (void)setDepthStoreAction:(MTLStoreAction)action
{
    [_whole setDepthStoreAction:action];
}

- (void)setStencilStoreAction:(MTLStoreAction)action
{
    [_whole setStencilStoreAction:action];
}

- (void)setColorStoreActionOptions:(MTLStoreActionOptions)options atIndex:(NSUInteger)index
{
}

- (void)setDepthStoreActionOptions:(MTLStoreActionOptions)options
{
}

- (void)setStencilStoreActionOptions:(MTLStoreActionOptions)options
{
}

- (void)endEncoding
{
    BROADCOMV3D71_OWN_CALL;
    if (_whole == nil) {
        return; // ended before: the base class has let go of the command buffer
    }
    for (BroadcomV3D71RenderCommandEncoder *part in _parts) {
        [_whole append:part];
    }
    [(BroadcomV3D71CommandBuffer *)self.commandBuffer endsWithParts:_parts.count];
    _whole.label = self.label;
    [_whole endEncoding];
    _whole = nil;
    _parts = nil;
    [super endEncoding];
}

@end

#pragma clang diagnostic pop
