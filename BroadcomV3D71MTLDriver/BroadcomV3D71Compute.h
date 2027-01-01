// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Compute.h
//  BroadcomV3D71MTLDriver
//
//  Kernels. A compute pipeline keeps its function, and a program is compiled for each size of threadgroup and each set of
//  threadgroup memory lengths it is dispatched with: V3D's compiler takes both as fixed (Mesa's compute shaders have a fixed local
//  size too). A dispatch is a job of the GPU's compute dispatcher (CSD), run in its command buffer's order with the others.
//

#import "BroadcomV3D71Device.h"
#import "pipeline.h"

struct BroadcomV3D71ListedBuffer;
@class BroadcomV3D71Buffer, BroadcomV3D71ComputeSet, BroadcomV3D71CommandBuffer, BroadcomV3D71Job, BroadcomV3D71Memory, BroadcomV3D71MeshStage;

@class BroadcomV3D71KnownSets;

/// A kernel's program in the GPU's memory
@interface BroadcomV3D71KernelProgram : NSObject {
@public
    const struct v3dc_kernel *kernel;
    BroadcomV3D71Memory *code, *spill;
    _Atomic uint32_t threadsAtOnce[2]; // that one of the GPU's jobs runs, by what the last ones took: where nobody else waits, and a short one; 0: none has run
    _Atomic uint64_t tooLongAt;     // when that was, in ns since the start of the machine
    _Atomic uint32_t mostAtOnce;    // and never more, since a job of many times that took too long; 0: none did
    BroadcomV3D71KnownSets *known;  // the programs for known arguments that it has beside it (BroadcomV3D71Known.h), or nil
    BroadcomV3D71KernelProgram *full; // of a program that was had soon: the one that takes its place, once `isFull` says that it is there
    _Atomic BOOL isFull, saidFull;
}
@end

/// How many threads the first job of a program runs, before any has said how long it takes
uint32_t BroadcomV3D71FirstThreads(const struct v3dc_program *program, BOOL isShort);

/// For how many microseconds a kernel of this program has the GPU at a time from here on, "pace parts=<n>" (BroadcomV3D71Told.h). 0: as long as one of WindowServer's own, for which this does not count; 1: as without a word
void BroadcomV3D71PartsTake(int microseconds);

@interface BroadcomV3D71ComputePipelineState : _MTLComputePipelineState <MTLComputePipelineState>
/// `checked`: `refused` is found out now, which translates the kernel once
- (instancetype)initWithDevice:(BroadcomV3D71Device *)device descriptor:(MTLComputePipelineDescriptor *)descriptor checked:(BOOL)checked;
/// The same for an object or a mesh function (BroadcomV3D71Mesh.h): v3dc_kernel_options.after_objects and .payload_bytes
- (instancetype)initWithDevice:(BroadcomV3D71Device *)device descriptor:(MTLComputePipelineDescriptor *)descriptor checked:(BOOL)checked
                  afterObjects:(BOOL)afterObjects payloadBytes:(uint32_t)payloadBytes;
/// A program that was compiled, into the GPU's memory, if it is not there. NO: there is none for it
- (BOOL)intoMemory:(BroadcomV3D71KernelProgram *)program;
@property (readonly, nonatomic) id<MTLFunction> function;
/// Why nothing can ever be computed with it, or nil (also if nobody checked it)
@property (readonly, nonatomic) NSString *refused;
/// The kernel has been compiled, and some of its textures are not at the places of the encoder's table that their numbers say
@property (readonly, nonatomic) BOOL elsewhere;
/// Why no dispatch can have threadgroups of that size, or nil
- (NSString *)whyNotOfSize:(MTLSize)size;
/// Why no dispatch can have an image block of that width and height with threadgroup buffers of `lengths` (31), or nil
- (NSString *)whyNotOfBlock:(const uint32_t *)block lengths:(const uint32_t *)lengths;
/// The program for threadgroups of `size`, threadgroup buffers of `lengths` (31), and with threads beyond the grid left out
/// where `bounded` says that there are some (V3DC_CUT_X and so on); `wide`: Mesa's units whose textures give 32 bits a channel. Nil: none, or no memory for it now; the log says why.
- (BroadcomV3D71KernelProgram *)programForSize:(MTLSize)size lengths:(const uint32_t *)lengths bounded:(uint8_t)bounded wide:(uint32_t)wide;
@end

/// The sides on which a grid of threads ends within a threadgroup, for v3dc_kernel_options.bounded
static inline uint8_t BroadcomV3D71Cut(MTLSize grid, MTLSize groups, MTLSize size)
{
    const uint8_t cut = (groups.width * size.width != grid.width ? V3DC_CUT_X : 0) | (groups.height * size.height != grid.height ? V3DC_CUT_Y : 0)
                        | (groups.depth * size.depth != grid.depth ? V3DC_CUT_Z : 0);
    return cut | ((cut & V3DC_CUT_X) != 0 && grid.width % 16 == 0 && size.width % 16 == 0 ? V3DC_CUT_WHOLE_ROWS : 0);
}

@interface BroadcomV3D71ComputeCommandEncoder : _MTLCommandEncoder <MTLComputeCommandEncoder>
- (instancetype)initWithCommandBuffer:(BroadcomV3D71CommandBuffer *)buffer dispatchType:(MTLDispatchType)type;
/// One inside another encoder of `buffer`, for the jobs of the object or the mesh functions of its draws: it is never ended, adds no job by itself, and has
/// what the program sets for that stage. `what`: what is left out if a job cannot be, as the errors say it
- (instancetype)initInside:(BroadcomV3D71CommandBuffer *)buffer what:(NSString *)what;
/// What is set in it, for a list of commands whose draws are made when its job runs; and that again, or nil for nothing at all, with `count` buffers of a
/// command in the place of all buffers if `listed` is not NULL
- (BroadcomV3D71ComputeSet *)whatIsSet;
- (void)takesUp:(BroadcomV3D71ComputeSet *)set buffers:(const struct BroadcomV3D71ListedBuffer *)listed count:(uint32_t)count
        objects:(__unsafe_unretained id const *)objects;
/// What each job from here on keeps beside what is set (in the place of what it was told before), and the buffers of it that the jobs may write
- (void)keepsOnly:(NSArray *)objects written:(NSArray<BroadcomV3D71Buffer *> *)written;
/// The job of one dispatch, which nobody has added yet. Nil: it is left out, and the command buffer has been told why
- (BroadcomV3D71Job *)jobOf:(MTLSize)groups threads:(MTLSize)size grid:(MTLSize)grid bounded:(uint8_t)bounded indirect:(id<MTLBuffer>)indirect
                     offset:(NSUInteger)indirectOffset byThreads:(BOOL)byThreads stage:(BroadcomV3D71MeshStage *)stage;
@end
