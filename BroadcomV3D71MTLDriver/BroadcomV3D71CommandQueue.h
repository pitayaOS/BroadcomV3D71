// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71CommandQueue.h
//  BroadcomV3D71MTLDriver
//
//  A program's work for the GPU: command buffers, which Metal's base classes keep in order and hand over when they are committed.
//  A buffer is the jobs of its encoders, in their order. When it is handed over, they run one after the other, and the buffer is
//  done when the last is: the GPU runs one job at a time.
//

#import "BroadcomV3D71Device.h"
#import "BroadcomV3D71Pace.h"

@class BroadcomV3D71Buffer, BroadcomV3D71Job, BroadcomV3D71Jump, BroadcomV3D71Memory, BroadcomV3D71Texture;
struct Pass;

/// `list` and then `more` and `one`, each of which may be nil. For lists of what a job needs: Foundation's -arrayByAddingObjectsFromArray: gives one that is in the
/// caller's autorelease pool as well, and as long as that stands so would all that is in it. Programs that measure or calculate empty theirs seldom: one can have
/// a third of the machine's memory in it.
NSArray *BroadcomV3D71Joined(NSArray *list, NSArray *more, id one) NS_RETURNS_RETAINED;

@interface BroadcomV3D71CommandQueue : _MTLCommandQueue <MTLCommandQueue>
@end

/// What speaks against a commit that returns while the GPU still draws, in this order: of several the first one is told. tools/pacering.py has these numbers, too
enum BroadcomV3D71NotEarly {
    kBroadcomV3D71Early,         // nothing
    kBroadcomV3D71NotAlone,      // it is not one buffer that is handed over
    kBroadcomV3D71NotDraws,      // a job is no pass that only draws, or an encoder ended without its job
    kBroadcomV3D71NotReady,      // some of a pass is made only when it runs, by what memory holds then
    kBroadcomV3D71NotOurs,       // a pass draws into what is neither the display's nor the driver's own memory: others look at it as soon as the commit is back
    kBroadcomV3D71NotShown,      // none draws into a surface of the display's
    kBroadcomV3D71OverSurface,   // a buffer has a surface's memory, which others write at any time
    kBroadcomV3D71InPlace,       // something is sampled where the program has it, and not out of a copy
    kBroadcomV3D71LacksTiles,    // it samples another surface whose copy is old and notes what it lacks: that is made right only when the job runs, out of what the surface holds then
    kBroadcomV3D71HasEvent, kBroadcomV3D71HasSet, kBroadcomV3D71HasSample, // it waits for an event or signals one, has a residency set, takes a time
    kBroadcomV3D71NotEarlies
};

@interface BroadcomV3D71CommandBuffer : _MTLCommandBuffer <MTLCommandBuffer>

/// What threads lock that share the buffer: not the buffer itself, which a program may have locked
@property (readonly, nonatomic) NSObject *guard;
/// Which one it is of the process's, by when they were made, from 1 on
@property (readonly, nonatomic, direct) uint64_t number;

/// From an encoder that ends: its job, or why it has none, which the buffer then fails with.
- (void)add:(BroadcomV3D71Job *)job orFailure:(NSError *)failure;

/// The same for a dispatch's job, before which the buffer does not settle() what it owes: the job itself does so before the CPU looks at memory
- (void)addDispatch:(BroadcomV3D71Job *)job;

/// Likewise, of an encoder that goes on, as that of a pass: its own job comes after this one
- (void)addInside:(BroadcomV3D71Job *)job;

// The CPU caches a program's own memory, and the GPU does not see that. Each flush of it is a call of the kext, over all of the memory, and a hundred
// dispatches in a row need no more than one before the first and one after the last, as only the GPU has anything to do with it in between. So a
// dispatch asks here for them. Before any other job, a jump's look at a buffer and the end of the command buffer the flushes that are owed are made,
// and a new one is due before the next dispatch. For the thread that runs the buffer, and not for memory that is a surface's, which other
// programs see: that is flushed each time, before they are told that it changed.
/// Before a job of the GPU: what the CPU wrote goes to the memory and the caches forget it, unless that was done and no CPU was there since
- (void)flush:(BroadcomV3D71Memory *)memory;
/// After it: the caches have to forget what they may have old of the memory, before the CPU looks at it
- (void)owesFlushOf:(BroadcomV3D71Memory *)memory;
/// Before the CPU looks at memory that jobs may have written; and with `writes` before it writes some
- (void)settles:(BOOL)writes;

/// From a parallel encoder, before the encoder of its whole pass ends: the last `parts` that ended are parts of that pass
- (void)endsWithParts:(NSUInteger)parts;

/// A job that says where the buffer goes on (its target may still be set until the commit), and the place that the next job will have
- (void)addJump:(BroadcomV3D71Jump *)jump;
- (NSUInteger)nextJob;

/// From the encoder of a pass: what the pass, or a part of it before a barrier, draws into; and whether one of these textures shows a picture that a pass before it in this buffer drew over what
/// was there (BroadcomV3D71Together.h). `first`: those of the list before it are not asked about
- (void)drawsInto:(const struct Pass *)pass of:(MTLRenderPassDescriptor *)descriptor;
- (BOOL)hasDrawnOneOf:(NSArray<BroadcomV3D71Texture *> *)textures from:(NSUInteger)first;

/// Something that the program encoded is not done, for `why`: a copy that cannot be made, a command that is not written. The jobs run
/// all the same, so that a picture lacks no more than that, and the buffer ends with this error if with no other: a program that
/// looks knows that it has not got all it asked for.
- (void)lacks:(NSString *)why;
- (void)lacks:(NSString *)why code:(MTLCommandBufferError)code;

/// A draw is left out, for `why`. A program is told as above. WindowServer is told by the same error, but not each time (BroadcomV3D71Misses.h)
- (void)misses:(NSString *)why;
/// WindowServer's: the first of these, or nil
@property (readonly, nonatomic) NSError *missing;
/// WindowServer's: it drew into a surface of a display
@property (readonly, nonatomic) BOOL drewDisplay;

/// The same of an encoder that the program asked for and did not get: none of those that it has is at fault.
- (void)lacksEncoder:(NSString *)why;

/// Whether the queue or this buffer has residency sets: a program names in its encoders no resource that is in one. From the commit on what it was then
@property (readonly, nonatomic) BOOL hasResidencySets;
/// The buffers over the program's own memory that these name, those of the queue first, or nil. Likewise
@property (readonly, nonatomic) NSArray<BroadcomV3D71Buffer *> *buffersOfSets;
/// It is committed (-commit is in BroadcomV3D71Graph.m), and runs when those before it in the queue have: what the two above say stays. And every IOSurface that the jobs work with counts as in use from
/// now on (IOSurfaceIsInUse, for all programs) until they have run, as Apple's drivers have it, so that nobody takes one for a next frame that is still to be read.
- (void)noteCommit;

/// After -noteCommit and before it runs: whether its commit may return before the GPU is done, or the first reason why not. `count`: so many buffers are handed over at once. `shows`: whether a texture is one
/// of the display's. It only looks
- (enum BroadcomV3D71NotEarly)whyNotEarly:(NSUInteger)count shows:(BOOL (^)(BroadcomV3D71Texture *texture))shows;

/// For BroadcomV3D71Pace.h: from each way to commit, as it begins and as it returns; and what is noted of a picture, or NULL of any other buffer.
/// The first gives the buffer back, or nil while nobody asks: the program may let go of it in a handler before the commit returns, so it is held until then, and not touched otherwise
- (BroadcomV3D71CommandBuffer *)paceCommits;
- (void)paceReturns;
/// Between the two, as it is handed over with so many: what -whyNotEarly:shows: says goes to the recorder. Nothing goes by it
- (void)paceAsks:(NSUInteger)count;
@property (readonly, nonatomic) const struct BroadcomV3D71PaceNote *paced;

/// Runs the jobs, and lets go of the surfaces. Nil, or the first failure: of the jobs after it only those run that signal events.
/// `scheduled` is called once, when what the jobs draw is there and before the surfaces are let go: a program shows its drawable
/// when it is told that the buffer is scheduled (presentDrawable: does so), and nothing here makes the program that reads the
/// surface wait for the GPU. A buffer whose jobs have to wait for an event calls it before the first such wait: the program may
/// give the event its value only when it is told.
- (NSError *)runWithScheduled:(void (^)(void))scheduled;

/// Where the text goes that its functions print: that of its descriptor, or of the queue, or nil. The queue gives the descriptor's.
@property (readonly, nonatomic) id<MTLLogState> log;
- (void)takeLog:(id<MTLLogState>)log;
/// When the buffer is done, before the program is told: the handlers of the descriptor's hear the text
- (void)tellOwnLog;
/// While the buffer runs: the memory in which a job leaves its lines (BroadcomV3D71Printing.h), one for all of the buffer's jobs, made for the first that
/// asks. Nil: nobody hears of them, or there is no memory, which the log says.
@property (readonly, nonatomic) BroadcomV3D71Memory *lines;
/// After such a job, whatever became of it: what is in `lines` goes to the log, and they are empty for the next. `code`: the job's program
- (void)tellLinesOf:(BroadcomV3D71Memory *)code;

/// For tools/mtlprobe
@property (readonly) NSArray<BroadcomV3D71Job *> *jobs;

@end

/// For the job that this thread hands to the kext: the rank of the queue whose command buffer it runs, as BroadcomV3D71Draw::milliseconds and
/// BroadcomV3D71Compute::milliseconds have it
uint32_t BroadcomV3D71Rank(void);
/// What `runs` hands over has this one instead
void BroadcomV3D71WithRank(uint32_t rank, void (^runs)(void));

/// Hands a job to the kext (kBroadcomV3D71Draw, ...Compute or ...Move) and waits for it. All of the GPU's work goes through here: for the command buffer that this
/// thread runs it is noted when the GPU began and ended, which are the buffer's GPUStartTime and GPUEndTime.
kern_return_t BroadcomV3D71RunOnGPU(BroadcomV3D71Device *device, uint32_t selector, const void *job, size_t bytes, struct BroadcomV3D71DrawResult *result);

/// With V3DLISTS: the place of a job among all that the process writes, render and compute alike, for the runner's order
unsigned BroadcomV3D71NextJobOrder(void);

/// Whether another thread runs command buffers now: jobs that may read what this one is about to write
BOOL BroadcomV3D71OthersRun(void);
