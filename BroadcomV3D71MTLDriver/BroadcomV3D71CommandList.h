// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71CommandList.h
//  BroadcomV3D71MTLDriver
//
//  Lists of commands (indirect command buffers): draws or dispatches that a program writes once and has encoders run as often as it likes. V3D has no
//  commands that name a pipeline or a buffer, so a list is a table of what the program said. An encoder that runs one leaves a place for it, and the
//  processor makes the draws and dispatches of it when its job runs, out of what is in the table then.
//  A function may write such a table too (compiler/commands.c). It is in the program's own memory until somebody asks what stands for the list in an argument
//  buffer (gpuResourceID); then it moves into memory that the GPU has, once and for good.
//

#import "BroadcomV3D71Buffer.h"

/// A buffer of a command, by the GPU's address of the byte that the program named
struct BroadcomV3D71ListedBuffer {
    uint64_t address;           // 0: none
    uint32_t stride;            // MTLBufferLayoutStrideDynamic's; 0: none was set
    uint32_t unused;
};

/// A command, in numbers alone, so that a function can write it: what the numbers stand for is in the list's objects, or is looked for when the list is run. After it come its buffers
/// (struct BroadcomV3D71ListedBuffer), those of the vertex function or the kernel first, then those of the fragment function, then in a list that draws of
/// meshes are for those of the object and of the mesh function, and then the lengths of threadgroup memory (32 bits each; of draws the object function's). All zeros: a command that does nothing.
struct BroadcomV3D71Listed {
    enum BroadcomV3D71ListedKind : uint32_t { kListedNothing, kListedVertices, kListedIndices, kListedGroups, kListedThreads, kListedOther,
                                          kListedMeshGroups, kListedMeshThreads } kind;
    uint32_t waits;             // setBarrier
    uint64_t pipeline, depthStencil; // what stands for them in an argument buffer (gpuResourceID); 0: none
    // a draw
    uint32_t primitive, count, instances, first, baseInstance;
    int32_t baseVertex;
    uint64_t indices;
    uint32_t indexType;
    uint32_t cull, winding, depthClip, fill;
    float bias, slope, clamp;
    // a dispatch: threadgroups or threads, the threads of a threadgroup, and the region of its attributes
    // (a draw of meshes: likewise, the threads of an object threadgroup, and in `origin` those of a mesh threadgroup)
    uint32_t grid[3], group[3], origin[3], size[3];
    uint32_t block[2];          // the width and the height of its image block as the program said them; 0: it said none
    // Numbers of reasons (whyNot:): why it cannot be done, until it is reset; and why what it draws cannot be (kListedOther), until it draws something else
    uint32_t why, whyOther, unused[2];
};

/// The objects of a command, beside its numbers: these, then one for each of its buffers
enum { kListedPipeline, kListedDepthStencil, kListedIndexBuffer, kListedBuffers };

@interface BroadcomV3D71CommandList : _MTLResource <MTLIndirectCommandBuffer>

/// Nil if there is no such list here, which the log says, or no memory for it.
- (instancetype)initWithDevice:(BroadcomV3D71Device *)device descriptor:(MTLIndirectCommandBufferDescriptor *)descriptor count:(NSUInteger)count
                       options:(MTLResourceOptions)options;

/// What it was made with. Not changed.
@property (readonly, nonatomic) MTLIndirectCommandBufferDescriptor *descriptor;
/// Of dispatches, not of draws
@property (readonly, nonatomic) BOOL dispatches;
/// Whether draws of meshes are among those that it is for
@property (readonly, nonatomic) BOOL meshes;
/// How many buffers a command has: the vertex function's or the kernel's, the fragment function's, the object and the mesh function's, and lengths of
/// threadgroup memory
@property (readonly, nonatomic) uint32_t buffers, fragmentBuffers, objectBuffers, meshBuffers, lengths;

/// There was no memory for functions to write it when it went into an argument buffer: what they write goes nowhere, and who runs it is to tell the program
@property (readonly) BOOL unwritten;
/// Whether there are so many commands from there on
- (BOOL)has:(NSRange)range;
/// Some of its commands as they are now, in a list that nobody else has: the two below are for that. Nil: there is no memory for them.
- (BroadcomV3D71CommandList *)commandsNow:(NSRange)range;
- (const struct BroadcomV3D71Listed *)command:(NSUInteger)index;
- (__unsafe_unretained id const *)objectsOf:(NSUInteger)index;
/// Why the command cannot be done, or nil
- (NSString *)whyNot:(NSUInteger)index;

/// Commands of another list over some of its own; the two may be one. NO: they are not alike, or there is no memory for it.
- (BOOL)takes:(BroadcomV3D71CommandList *)from range:(NSRange)range to:(NSUInteger)index;
- (BOOL)isLike:(BroadcomV3D71CommandList *)other;

@end

/// The buffers of a command, and the lengths of threadgroup memory of it
static inline const struct BroadcomV3D71ListedBuffer *BroadcomV3D71BuffersOf(const struct BroadcomV3D71Listed *command)
{
    return (const struct BroadcomV3D71ListedBuffer *)(command + 1);
}
_Static_assert(sizeof(struct BroadcomV3D71Listed) % 16 == 0, "the buffers follow it, which functions write 16 bytes at once");
