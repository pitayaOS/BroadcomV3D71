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

/// Since the program began: passes that were drawn with the one before, how often some of them was drawn early, the cells of that, copies that were set aside, passes that could not wait for the next,
/// copies for sampling that a pass did not store, tiles that the GPU made of such a copy later, and command buffers with residency sets. (tools/once.m finds it by its name)
void BroadcomV3D71TogetherCounts(uint64_t counts[8]);
/// For v3dperf: a line of what was spared since the last one, or nil
NSString *BroadcomV3D71TogetherText(void);
