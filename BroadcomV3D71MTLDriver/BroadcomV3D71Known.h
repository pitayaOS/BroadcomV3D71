// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// Programs for a kernel's known arguments. What an app hands over with setBytes, sizes, strides and switches mostly, the general program reads and calculates with
// anew in each thread. Where the same kernel comes again and again with the same of them and takes real time, a second program is made for them, beside the running
// work: the compiler has these bytes as numbers. Nothing here knows an app or a kernel. That a second program is run for other arguments than its own is impossible,
// not unlikely: all bytes that it was made for are compared at each dispatch.
#import "BroadcomV3D71Metal.h"
#import "BroadcomV3D71Compute.h"

/// Bytes that one dispatch has from setBytes, at one place
struct BroadcomV3D71Piece {
    uint32_t place, length;
    const uint8_t *bytes;
};

/// One set of arguments of one general program: how often it came, what it took, and its own program once there is one
@interface BroadcomV3D71KnownArguments : NSObject
/// What a job of a dispatch with these arguments took, by the general program or by the second one (`second`). It may decide to have the second one made,
/// which a thread of low priority does, or to throw it away
- (void)ran:(uint64_t)threads microseconds:(uint32_t)microseconds second:(BOOL)second;
@end

/// The sets of arguments of one general program
@interface BroadcomV3D71KnownSets : NSObject
/// `options`: those that `general` was made with. What they point to `keeper` has, which this does not keep: it has this
- (instancetype)initWithDevice:(BroadcomV3D71Device *)device function:(id<MTLFunction>)function options:(const struct v3dc_kernel_options *)options
                       general:(BroadcomV3D71KernelProgram *)general keeper:(id)keeper;
/// For a dispatch with these, of so many threadgroups (0: not known yet): `program` becomes the second program, if there is one, or nil. The answer is what is to hear the times of its jobs; nil: nothing is.
- (BroadcomV3D71KnownArguments *)setOf:(const struct BroadcomV3D71Piece *)pieces count:(uint32_t)count groups:(const uint32_t *)groups program:(BroadcomV3D71KernelProgram **)program;
@end

/// Whether there are second programs at all: not with the start argument v3dknown=0, nor with V3DKNOWN=0 in the environment
BOOL BroadcomV3D71KnowsArguments(void);

/// "made 3, used 1200 times, thrown away 1; 2 there now, 40 KB for them", since the process began. Nil: there was none
NSString *BroadcomV3D71KnownSaid(void);

/// For tests (V3DKNOWNNOW=1): second programs are made at the first dispatch or draw, right there
BOOL BroadcomV3D71KnowsAtOnce(void);
/// Does this one after the other with all that makes second programs, below all that a person waits for. Not at all if the process ends
void BroadcomV3D71MakesBeside(dispatch_block_t work);
