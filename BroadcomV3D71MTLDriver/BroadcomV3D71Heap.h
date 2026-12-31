// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Heap.h
//  BroadcomV3D71MTLDriver
//
//  One piece of the GPU's memory that buffers and textures are cut from, so that making one costs no call into the kernel.
//

#import "BroadcomV3D71Copy.h"
#import "BroadcomV3D71Memory.h"

/// What a buffer in a heap is rounded up to and placed at
enum { kBroadcomV3D71HeapUnit = 256, kBroadcomV3D71TextureAlignment = 4096 };

@interface BroadcomV3D71Heap : _MTLHeap <MTLHeap>

/// Nil for a sparse heap, or one whose pages are to be mapped into sparse textures and buffers, which this GPU has not; or without memory.
- (instancetype)initWithDevice:(BroadcomV3D71Device *)device descriptor:(MTLHeapDescriptor *)descriptor;

/// All of it
@property (readonly, nonatomic) BroadcomV3D71Memory *memory;

/// What was cut from the heap at `offset` is free again. Nothing happens for a heap whose places the program chooses itself.
- (void)giveBack:(NSUInteger)offset;

/// The copy for sampling of a texture that these bytes are for. Places may overlap, where the program chooses them or has made them
/// aliasable: what is written through one texture is then in another. The texture says when it goes: the heap does not hold the copy.
/// Two textures are beside each other if the program has placed both itself, they have bytes in common, and neither has given them up (-makeAliasable): what is written through the one, the other has, as
/// MoltenVK counts on. Metal promises that to nobody, and nobody is told that it is not so. The `_beside` of both copies is set then, for good.
- (void)enter:(BroadcomV3D71Copy *)copy bytes:(NSRange)range;
/// The texture goes. `brings`: nil, or what brings the rows that it still owes, once however often it is called. They do not come now, as nobody knows whether the bytes are still the texture's: a kernel may
/// just be writing another resource there. They come before somebody looks at a texture beside it or writes there, or never
- (void)leave:(BroadcomV3D71Copy *)copy owing:(dispatch_block_t)brings;
/// The texture has said that its bytes may be another's from here on: what it had there is lost
- (void)givesUp:(BroadcomV3D71Copy *)copy;
/// What kernels or the processor wrote into textures beside this one, and only the copies of those have yet, comes into the bytes. To be called before somebody reads or writes them by the texture with this
/// copy, whose `_beside` is set, and with no lock of a copy. `covered`: he writes all of them, so only what goes beyond them is needed
- (void)bringRowsBeside:(BroadcomV3D71Copy *)copy covered:(BOOL)covered;
/// These bytes changed: the copies of textures that have some of them are old, but for one
- (void)bytes:(NSRange)range changedBeside:(BroadcomV3D71Copy *)current;
/// A buffer has these bytes, among which there may be textures: one over all of a heap where the program chooses the places, as MoltenVK has it, or one that was made aliasable and is still named.
/// Nobody says what of it a job writes or the program itself: so such a texture never owes its rows, and has them when this returns.
/// `place` is the buffer's own, for the heap to write to until the buffer has left.
- (void)enterBuffer:(NSRange)bytes at:(NSUInteger *)place;
- (void)leaveBufferAt:(NSUInteger *)place;
/// Whether there is such a buffer over some of these bytes
- (BOOL)hasBufferIn:(NSRange)range;

// For -contentsNumber (BroadcomV3D71Texture.h):
/// Something writes into one of the heap's textures from here on, or has done so and has told of it
- (void)writes:(BOOL)begins;
/// How many buffers there have been. kBroadcomV3D71NotKnown: somebody writes into the heap now, a buffer lies over the bytes of this copy's texture, or the texture has given them up
- (uint64_t)renewalsFor:(BroadcomV3D71Copy *)copy;

@end
