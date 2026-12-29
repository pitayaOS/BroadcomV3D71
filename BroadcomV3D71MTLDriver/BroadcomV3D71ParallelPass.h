// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71ParallelPass.h
//  BroadcomV3D71MTLDriver
//
//  A render pass that several threads encode at the same time, each with an encoder of its own. The pass is one job: what the
//  encoders write goes one after the other into its list, in the order in which the program made them, whichever ends first.
//

#import "BroadcomV3D71RenderPass.h"

@interface BroadcomV3D71ParallelRenderCommandEncoder : _MTLParallelRenderCommandEncoder <MTLParallelRenderCommandEncoder>

/// Nil if the GPU cannot draw into what the pass names.
- (instancetype)initWithCommandBuffer:(BroadcomV3D71CommandBuffer *)buffer descriptor:(MTLRenderPassDescriptor *)descriptor;

@end
