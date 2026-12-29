// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71ResidencySet.h
//  BroadcomV3D71MTLDriver
//
//  A list of buffers, textures and heaps that a program wants to have in the GPU's memory together. Here all memory that a program
//  has of this device is there from its making to its end: the set keeps the list, and what it names, and asks for nothing.
//

#import "BroadcomV3D71Buffer.h"
#import "BroadcomV3D71Device.h"

@interface BroadcomV3D71ResidencySet : NSObject <MTLResidencySet>

- (instancetype)initWithDevice:(BroadcomV3D71Device *)device descriptor:(MTLResidencySetDescriptor *)descriptor;

/// Of what the set named at its last commit, the buffers over memory of the program's own (also those that textures are made over): the
/// CPU's caches may hold something of it when a function comes there by a pointer
@property (readonly) NSArray<BroadcomV3D71Buffer *> *programsBuffers;

@end
