// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Together.h
//  BroadcomV3D71MTLDriver
//
//  Window servers and games draw one picture in several passes into the same texture, as others between them read what is there by then: a window's round corners, the picture under a glass. Each of these
//  passes loads its tiles, stores them, and stores them once more in the order that the GPU samples from. All jobs of a command buffer are known when it runs, so that is where this is spared:
//
//  1. The copy for sampling gets what a pass drew only if somebody reads it there. What it lacks is noted by cells of 64 x 64 pixels (BroadcomV3D71Copy.h), and whoever reads one of them,
//     whenever that is and by whatever texture over the same copy, has it made right first. V3DCOPIED=0, or the start argument v3dcopied=0: every pass stores the copy. 2, for tools: it does not
//     even if nothing is known yet of who reads the texture in later command buffers.
//  2. Passes into one texture with none between them that reads it are one: the binner's list of the first goes on in that of the next, and each tile is loaded and stored once. V3DJOINED=0,
//     v3djoined=0: they are not.
//  3. Where one between them reads, and it is known beforehand which cells: these are drawn early, into the copy alone, and the texture's own pixels stay as they were before the first pass. So
//     when the passes are drawn as one at last, nothing has to be left out. V3DWAITS=0, v3dwaits=0: a pass that is read is finished. 3, for tools: it waits also where that costs more.
//     Whether it pays goes by what the passes of this very picture draw, as their vertices say it. V3DPAYS=0, v3dpays=0: by what the last ones drew, which once stayed wrong for as long as it was.
//     2, for tools: where each of their draws goes is found out before that in any case, and kept for the job.
//
//  4. A pass without a draw that gives its picture one colour is not run if the next that touches the picture loads it: that one begins with the colour, and its tiles need no load. V3DCLEARS=0, v3dclears=0: it is.
//     (So too where the first two are off and V3DCLEARS says nothing: then each pass is drawn as it comes)
//
//  5. What a waiting pass samples gets memory of its own as soon as a job writes there; but if that job only draws over the same bytes by another texture, which has a copy of its own, the copy that is looked up stays as
//     it is, and nobody makes it anew until the pass is drawn. V3DKEEPS=0, v3dkeeps=0: it gets memory of its own there too, if it is small, and else the wait ends.
//
//  Other threads may read the same pictures meanwhile, and may not spoil them. What the copy lacks is made with the copy's _making held, by the processor or by the GPU, and nobody draws early into it then; and as
//  long as something is drawn early only the processor makes any of it, cell by cell, as the GPU makes whole groups of tiles. What a waiting pass samples gets memory of its own as soon as a job
//  writes there.
//
//  V3DTOGETHER=1, for tools: each command buffer says on the error output what was drawn together, and what ended that.
//  With V3DLISTS, which is for tools that count a job for each pass, all of it is off unless its variable says something. With V3DREADS, which notes for each pass
//  where its draws read, 2 and 3 are.
//

#pragma once

#import "BroadcomV3D71RenderPassInside.h"

@interface BroadcomV3D71Job (Together)
/// It writes nothing but what it draws into, and no pass of the command buffer reads that as a buffer (which is known once the buffer runs): so what they read out of buffers is there before it as well as
/// after it
- (BOOL)onlyDraws;
/// The textures that it draws into, resolves into, or loads, but for those without memory
@property (readonly, nonatomic) NSArray<BroadcomV3D71Texture *> *targets;
@end

@interface BroadcomV3D71Together : NSObject

/// Whether passes note where they read what others drew: something of this is on
+ (BOOL)isOn;

/// A command buffer with residency sets: its functions may read by a pointer what no encoder knows of, so its passes are drawn as they come. It is only counted
+ (void)leavesAlone:(NSArray<BroadcomV3D71Job *> *)jobs;

/// Nil: there is nothing for it to do in a buffer of these jobs. `run` runs a job of the GPU, and returns what went wrong; `fault` is told of the buffer's jobs that failed by that, before any
/// other runs
- (instancetype)initWithJobs:(NSArray<BroadcomV3D71Job *> *)jobs tells:(BOOL)tells run:(NSError * (^)(BroadcomV3D71Job *job))run fault:(void (^)(NSArray<BroadcomV3D71Job *> *jobs))fault;
/// Runs the pass at `next`, and with it those after it that can be drawn together with it or that come before that. Returns the place of the first that has not run. `error`: the first failure; it
/// has been told already.
- (NSUInteger)runsFrom:(NSUInteger)next error:(NSError **)error;
/// The buffer is done
- (void)ends;
/// For V3DPICTURE: what was drawn, and why no more of it at once
@property (readonly, nonatomic) NSArray<NSString *> *lines;

@end

/// Where a texture has its pixels and its copy for sampling: to find out quickly, and for many of them, whether two have something in common
struct BroadcomV3D71Place {
    __unsafe_unretained BroadcomV3D71Texture *texture;
    const void *copy, *memory; // only to be compared; NULL: it has none
    NSUInteger from, to;       // bytes of the memory
    uintptr_t first, last;     // the same by this program's addresses. 1 and 0: nobody has asked yet where they are, so nobody else has them
    BOOL inPlace, alone;       // BroadcomV3D71Texture.sampledInPlace, .hasMemoryAlone
};
struct BroadcomV3D71Place BroadcomV3D71PlaceOf(BroadcomV3D71Texture *texture);
/// Whether what is written into the one is in the other, or in the other's copy
BOOL BroadcomV3D71PlacesMeet(const struct BroadcomV3D71Place *a, const struct BroadcomV3D71Place *b);

/// About how many microseconds a pass takes to store so many cells into the copy as well; and what it takes to make them right later
double BroadcomV3D71TakesToStore(const struct BroadcomV3D71Cells *cells);
double BroadcomV3D71TakesToMake(BroadcomV3D71Texture *texture, const struct BroadcomV3D71Cells *cells);
/// By who has the copy's _making, and not its _lock: the GPU makes these cells of it out of the texture's rows, and all others of their groups of tiles. NO: the processor is sooner done, or the
/// GPU cannot do it
BOOL BroadcomV3D71MakesByGPU(BroadcomV3D71Texture *texture, const struct BroadcomV3D71Cells *cells);
/// A job of this program's has run, whichever: the call took so long, and the GPU worked so many microseconds for it. The rest is other programs' jobs, and the way there and back
void BroadcomV3D71JobTook(uint64_t nanoseconds, uint32_t worked);
/// The processor has made so many cells of a copy for sampling
void BroadcomV3D71CopiedByProcessor(BroadcomV3D71Texture *texture, uint32_t cells, uint64_t nanoseconds);
/// Whether the processor is sooner done with these cells, by what the last copies took, and only by that: NULL: no; "line": others are in line for the GPU, and "slow": it works longer for each than usual. Asked anew for
/// each copy (BroadcomV3D71Sooner.h). If so the processor is to make them now, and beside it the GPU is asked what it takes now
const char *BroadcomV3D71WhyLate(BroadcomV3D71Texture *texture, const struct BroadcomV3D71Cells *cells);
/// Else, in one word: why the GPU did not make them
const char *BroadcomV3D71WhyNotByGPU(BroadcomV3D71Texture *texture, const struct BroadcomV3D71Cells *cells);
/// For how many per cent the processor's time counts in that, from now on; 0: only what is reckoned counts
void BroadcomV3D71SoonerWeighs(int percent);
/// What the GPU's copies of the last second waited, and what it took them for 64 x 64 pixels then: microseconds, their means; and the share of them that stood in line. NO: there was none
BOOL BroadcomV3D71SoonerLasts(double means[3]);
/// Copies that were left to the processor so since the program began; how often the GPU was asked, and how often that is over
void BroadcomV3D71SoonerCounts(uint64_t counts[3]);
/// For a picture that is told (BroadcomV3D71Told.h): a copy for sampling was made, by whom, and in one word why by him
void BroadcomV3D71SaysCopy(BroadcomV3D71Texture *texture, BOOL byGPU, const char *why, uint64_t bytes, uint64_t nanoseconds);
/// Since the program began: such passes that failed by their own fault, copies that the processor made instead, and how often a shape rested (BroadcomV3D71Rests.h)
void BroadcomV3D71RestCounts(uint64_t counts[3]);
/// How many microseconds the GPU worked for the last of these on this thread: the rest of the time is waiting, for other programs' jobs mostly, and the call
uint32_t BroadcomV3D71BroughtIn(void);
/// Whether it could make all of a texture: its format is one that such a pass keeps, and its shape does not rest after failures
BOOL BroadcomV3D71CouldMakeByGPU(BroadcomV3D71Texture *texture);

/// Since the program began: passes that were drawn with the one before, how often some of them was drawn early, the cells of that, copies that were set aside, passes that could not wait for the next,
/// copies for sampling that a pass did not store, tiles that the GPU made of such a copy later, and command buffers with residency sets. (tools/once.m finds it by its name)
void BroadcomV3D71TogetherCounts(uint64_t counts[8]);
/// And beside these: passes that could not wait for the next only because that would not have paid; passes that only cleared and were not run, and the cells of these; and copies that stayed as they were for passes that
/// wait, while something else was drawn over their textures' bytes
enum { kBroadcomV3D71NotWorth, kBroadcomV3D71Clears, kBroadcomV3D71ClearedCells, kBroadcomV3D71Kept, kBroadcomV3D71Spares };
void BroadcomV3D71TogetherSpares(uint64_t counts[kBroadcomV3D71Spares]);
/// For v3dperf: a line of what was spared since the last one, or nil
NSString *BroadcomV3D71TogetherText(void);
