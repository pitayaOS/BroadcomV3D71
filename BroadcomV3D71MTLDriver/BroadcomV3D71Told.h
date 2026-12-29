// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Told.h
//  BroadcomV3D71MTLDriver
//
//  For one question: what the passes of ONE picture of WindowServer's are. With the boot argument v3dperf=1 (or V3DPERF) a program looks after each command buffer whether the file
//  /var/tmp/v3dpicture has changed; its text is "<pictures> <passes> [jobs]". Then the next so many command buffers with at least so many passes into the largest surface that is drawn into are
//  told, job by job and draw by draw: the log's lines begin with "v3dpicture". So one run on a Pi answers it, at the moment that is wanted, and without the switch nothing is noted.
//
//  A program that may not look for the file tells three pictures of at least one such pass every 15 seconds, if v3dperf=2 is set, and no jobs.
//
//  What is noted costs the picture's encoding some time, and the times of its jobs nothing: what takes long is done when its last job is through, and that picture is shown later by it.
//

#pragma once

#import <Metal/Metal.h>
#include "BroadcomV3D71Covered.h"
#include "BroadcomV3D71Interface.h"

@class BroadcomV3D71Device, BroadcomV3D71Job, BroadcomV3D71LookingDraw;

/// What a job had of the GPU, all of its calls together, and when: nanoseconds of CLOCK_UPTIME_RAW
struct BroadcomV3D71ToldCalls {
    uint64_t firstBegan, lastEnded, nanoseconds;
    uint64_t looked;                    // of those before the first call, looking for what the draws cover
    uint32_t calls, sorting, drawing;   // the last two in microseconds
    uint32_t remade;                    // copies for sampling that the CPU made anew for it
};

@interface BroadcomV3D71ToldDraw : NSObject {
@public
    NSString *label, *vertex, *fragment;
    uint32_t instructions, lookups;     // of the fragment program, as they stand there: a loop's count once
    uint32_t count, instances;
    BOOL known;                         // its programs were known when it was encoded; else none of the above but the counts
    BOOL blends, readsTile, drops, byNumbers; // `byNumbers`: some of its textures are found in buffers
    struct BroadcomV3D71Reach reach;
    NSArray<id<MTLTexture>> *textures;  // that the fragment program samples
    NSArray<NSNumber *> *places;        // where each is bound
    BroadcomV3D71LookingDraw *looking;  // which pixels of them it reads; nil: it samples nothing
}
@end

/// Of a job: what the encoder said of it, and what became of it
@interface BroadcomV3D71ToldJob : NSObject {
@public
    uint64_t encoderBegan, encoderEnded, began, ended;
    struct BroadcomV3D71ToldCalls calls;
    NSArray<BroadcomV3D71ToldDraw *> *draws; // nil: not a pass's
    uint32_t late;                      // draws, lists and patches of it that are made only as the job runs
    BOOL failed;
}
@end

/// Whether the command buffer that begins now, or the pass of one, is to note what it is made of
BOOL BroadcomV3D71TellsPictures(void);
/// After each command buffer: has somebody asked?
void BroadcomV3D71AsksForPictures(void);
/// The numbers of the job that this thread runs, or NULL
struct BroadcomV3D71ToldCalls *BroadcomV3D71ToldNow(void);
void BroadcomV3D71TellsNow(struct BroadcomV3D71ToldCalls *calls);

/// How many of a program's instructions ask the texture unit for a pixel
uint32_t BroadcomV3D71Lookups(const uint64_t *code, uint32_t instructions);

/// The names that a picture's textures have in its lines: T0, T1 ... One for each memory: views, and textures over the same surface, have the same
@interface BroadcomV3D71ToldTextures : NSObject
- (NSString *)nameOf:(id<MTLTexture>)texture;
/// A line for each, in their order
@property (readonly, nonatomic) NSArray<NSString *> *lines;
@end

/// When the jobs of a buffer have run and before anybody is told: its lines, if it is one of those that were asked for. `together`: what was drawn at once (BroadcomV3D71Together.lines)
void BroadcomV3D71TellPicture(BroadcomV3D71Device *device, NSArray<BroadcomV3D71Job *> *jobs, NSArray<NSString *> *together, uint64_t made, uint64_t committed);
