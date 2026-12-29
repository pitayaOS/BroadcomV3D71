// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71LookingDraw.h
//  BroadcomV3D71MTLDriver
//
//  A draw that samples textures, as it was encoded, and the question which of a texture's pixels it reads: asked when its job is about to run, and answered by BroadcomV3D71Regions.h.
//  Nothing in the driver goes by the answer yet: the log tells it (V3DPICTURE), and tools/regions.sh compares it with what the V3D in software reads.
//
//  V3DREGIONS=0, or the start argument v3dregions=0: the answer is always "unknown".
//  V3DREADS=<file>, for tools: each pass adds to it which texture has which address, and for each draw and each texture that the pass samples what the answer is.
//

#pragma once
#import "BroadcomV3D71RenderPassInside.h"
#include "BroadcomV3D71Regions.h"

@interface BroadcomV3D71LookingDraw : NSObject
/// Why nothing can be known of it, or nil
@property (readonly, nonatomic) NSString *unknown;
@end

@interface BroadcomV3D71RenderCommandEncoder (LookingDraw)
/// The draw that was just encoded, or nil: it samples nothing. `keyed`: or its programs are looked at once more when the job runs. (Some thousand instructions: for draws of which
/// somebody will ask.)
- (BroadcomV3D71LookingDraw *)looksOf:(const struct BroadcomV3D71Drawing *)drawing reach:(const struct BroadcomV3D71Reach *)reach keyed:(BroadcomV3D71KeyedDraw *)keyed
                              indices:(id<MTLBuffer>)indices;
@end

/// Whether somebody wants to know of every draw: V3DREADS
BOOL BroadcomV3D71TellsReads(void);

@interface BroadcomV3D71Job (LookingDraw)
/// Which tiles of a level and slice of `texture` one of this job's draws may read, tiles of `width` x `height` pixels (1 x 1: which pixels), by whatever texture or view it reads that memory:
/// `boxes` gets rectangles of tiles, at most kBroadcomV3D71MostRegions. All jobs before this one have run, and this one has not. Returns how many, 0 if it reads none; or
/// kBroadcomV3D71Unknown: any of them, and `why`, which may be NULL, says why.
- (uint32_t)tilesOf:(BroadcomV3D71Texture *)texture level:(NSUInteger)level slice:(NSUInteger)slice width:(uint32_t)width height:(uint32_t)height readBy:(BroadcomV3D71LookingDraw *)draw
               into:(struct BroadcomV3D71Box *)boxes why:(NSString **)why;
/// For V3DREADS, before the GPU runs
- (void)tellsReads;
@end
