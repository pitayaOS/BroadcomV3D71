// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Blit.h
//  BroadcomV3D71MTLDriver
//
//  Copies between buffers and textures. The CPU makes them, when the command buffer's jobs run and in their order: buffers and
//  textures are memory that the program has too, and a texture's pixels are kept line after line. The GPU has a unit for copies of
//  pictures, which is not used for these; and what the kext made of this memory is slow for the CPU to read.
//

#import "BroadcomV3D71Device.h"

@class BroadcomV3D71CommandBuffer;

@interface BroadcomV3D71BlitCommandEncoder : _MTLCommandEncoder <MTLBlitCommandEncoder>
- (instancetype)initWithCommandBuffer:(BroadcomV3D71CommandBuffer *)buffer;
@end
