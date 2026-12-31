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
//  With "jobs" each job is a file too, in the folder "told" beside the kept programs: what the GPU was told of it, the programs, their numbers, and the program's buffers of up to 1 MB, where the vertices
//  are (tools/jobcorners.py finds the corners of each draw with that). No textures are in it, but a buffer may hold pixels. The line that begins with "JOBS" says when all of them are there. That folder never has more than 1 GB
//  or a twentieth of what is free, nothing is written when the disk is short, and what is older than a week goes (BroadcomV3D71Compiler.h).
//
//  Behind the two numbers "holds=<word>" asks what a texture has in it, and this file has to be root's: the next picture is told in which a draw reads a texture of floats, by a fragment function
//  with that word in its name; or one of that size, "holds=3776x320". Not told are surfaces, as another program's picture is in them, and what a pass of the same picture draws into. The lines say which
//  columns and rows are bit for bit as the one before them, and for each row where the longest stretch of like pixels is and what these are; and ALL ITS PIXELS go into a file in the folder "told", by the
//  same rules. It is the copy for sampling that is read, as the GPU's lookups find it, and not the texture's own rows. The request holds for one picture; if none came in a minute a line says so,
//  and why the last did not count.
//
//  The text "pace" is another question, of all pictures and their times alone: BroadcomV3D71Pace.h. And "sooner=<n>" is none: from then on the processor's time counts for n per cent where it is asked who is to make a
//  copy for sampling, 100 being what it takes, and 0 that nobody asks (BroadcomV3D71Sooner.h). Nor is "pace parts=<n>": a kernel of any program but WindowServer has the GPU for n microseconds at a time from then on,
//  for as long as WindowServer's own with 0, and as without a word with 1. Every program that may look for the file goes by it from its next command buffer on.
//
//  A program that may not look for the file tells three pictures of at least one such pass every 15 seconds, if v3dperf=2 is set, and no jobs.
//
//  What is noted costs the picture's encoding some time, and the times of its jobs nothing: what takes long is done when its last job is through, and that picture is shown later by it.
//

#pragma once

#import <Metal/Metal.h>
#import <stdatomic.h>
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

enum { kLongProgram = 100, kMostNumbers = 1024 }; // instructions from which on a draw's numbers are told as well, and bytes

@interface BroadcomV3D71ToldDraw : NSObject {
@public
    NSString *label, *vertex, *fragment;
    uint32_t instructions, lookups;     // of the fragment program, as they stand there: a loop's count once
    uint32_t general;                   // of a program for the draw's numbers: how many the one for any numbers has. 0: it is that
    uint32_t count, instances;
    BOOL known;                         // its programs were known when it was encoded; else none of the above but the counts
    BOOL blends, readsTile, drops, byNumbers; // `byNumbers`: some of its textures are found in buffers
    struct BroadcomV3D71Reach reach;
    NSArray<id<MTLTexture>> *textures;  // that the fragment program samples
    NSArray<NSNumber *> *places;        // where each is bound
    BroadcomV3D71LookingDraw *looking;  // which pixels of them it reads; nil: it samples nothing
    NSArray<NSData *> *numbers;         // of a long fragment program: what its buffers held when the draw was encoded, kMostNumbers bytes of each at most
    NSArray<NSNumber *> *numbersOf;     // and which buffers these are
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
void BroadcomV3D71AsksForPictures(BroadcomV3D71Device *device);
/// Where the lines go out to the log, slowly: it throws away what comes too fast
dispatch_queue_t BroadcomV3D71TellsOn(void);
/// Whether the caller runs on that queue
BOOL BroadcomV3D71OnTellsQueue(void);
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

/// Short cuts of the driver that somebody has turned off while the program runs, for comparing within one start: "pace pays=0", and "pace pays=1" for on again. From the next command buffer on. What the environment or a
/// start argument has turned off stays off
enum {
    kBroadcomV3D71OffPays = 1 << 0, // BroadcomV3D71Together.h
    kBroadcomV3D71OffFresh = 1 << 30, // the screen drawn anew behind a program's end (BroadcomV3D71CommandQueue.m)
    kBroadcomV3D71OffClears = 1 << 1,
    kBroadcomV3D71OffKeeps = 1 << 2,
};
extern _Atomic uint32_t BroadcomV3D71Off __attribute__((visibility("hidden")));
static inline BOOL BroadcomV3D71IsOff(uint32_t what)
{
    return (atomic_load_explicit(&BroadcomV3D71Off, memory_order_relaxed) & what) != 0;
}

/// All draws are drawn from the next encoder on, whatever a later one covers: for comparing within one start ("pace hidden=0"). In BroadcomV3D71RenderPass.m
extern _Atomic BOOL BroadcomV3D71HidesNothing __attribute__((visibility("hidden")));
/// Whether passes that may have their tiles in two halves of the GPU's memory for them; -1: nobody has asked yet
extern _Atomic int BroadcomV3D71Halves __attribute__((visibility("hidden")));
