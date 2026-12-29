// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71TileFunctions.h
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71Device.h"

NS_ASSUME_NONNULL_BEGIN

@interface BroadcomV3D71Device (TileFunctions)
/// `told`: who asked is told of a pipeline that cannot work (BroadcomV3D71TellsCaller() on their thread)
- (nullable id<MTLRenderPipelineState>)tilePipelineWithDescriptor:(MTLTileRenderPipelineDescriptor *)descriptor options:(MTLPipelineOption)options
                                                       reflection:(MTLRenderPipelineReflection *_Nullable __autoreleasing *_Nullable)reflection told:(BOOL)told
                                                            error:(NSError *_Nullable *_Nullable)error __attribute__((ns_returns_retained));
@end

/// Whether programs are told that there are functions of tiles (MTLGPUFamilyApple4, supportsTileShaders). NO, as they are untried on a V3D: V3DAPPLE4=1 in the environment, or the
/// boot argument v3dapple4=1. A program that does not ask gets its pipelines in any case.
BOOL BroadcomV3D71PromisesTiles(void);

NS_ASSUME_NONNULL_END
