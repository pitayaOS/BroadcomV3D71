// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Pace.h
//  BroadcomV3D71MTLDriver
//
//  For one question: whose the time is, in each picture of a whole drag. "pace" in /var/tmp/v3dpicture (BroadcomV3D71Told.h) starts a ring in memory, "pace end" or any other text there stops it, or 120 s,
//  and only then it goes to the log. While it runs nothing is written, formatted or allocated. A picture is a command buffer with a pass into a surface named "CA Framebuffer".
//  tools/pacering.py reads the lines, and puts them beside the display's record of its swaps.
//
//  Of each picture it also tells whether its commit could return while the GPU still draws, or the first reason why not (-[BroadcomV3D71CommandBuffer whyNotEarly:shows:]). Which surfaces are the display's only
//  that one's driver knows, and here nobody asks it: for this count it is one with that name which is as large as the largest that a picture of the same run has drawn into. And every other command buffer has a
//  line of its own: a commit that comes while a picture is prepared would have to wait for the one before.
//
//  On a Pi: start with v3dperf=3 (V3DPERF=3 for one program). Then somebody can ask, and nothing else is measured. With v3dperf=1 and 2 he gets his answer too, and the driver's other measuring is in the
//  times: after each job -countCall: reads the drawn groups once more, out of memory that no cache holds, and noteLooks() and perfNote() count. What that takes is a part of its own (kPaceMeasures); not in
//  it is what is said when a program is compiled, and what the memory's caches lost by it. So the whole gap of one with 1 beside the whole gap of one with 3 says what it costs, and that part alone a little
//  less. In a start with v3dperf=3 a program with V3DPERF=1, or one that begins while there is a file /var/tmp/v3dperf, measures as with 1: so both can be had in one start, and that file must not be there
//  by mistake. The END line says which of them it was.
//
//  The clock is mach_absolute_time(), which is the kernel's clock_get_uptime(): both leave sleep out. In the log and the tables it is in microseconds, low 32 bits.
//

#pragma once

#import <Foundation/Foundation.h>
#import <mach/mach_time.h>
#import <stdatomic.h>

@class BroadcomV3D71Device, BroadcomV3D71Job, BroadcomV3D71Texture;

/// Which run of the ring it is, or 0: nobody asks
extern _Atomic uint32_t BroadcomV3D71PaceRun __attribute__((visibility("hidden")));

/// The plug-in's own calls of weight, for the thread that makes them: textures, buffers, pipelines, filling and copying, command buffers, encoders and commits. One inside another counts once.
/// (Not the encoders' setters and draws, nor what Metal does before it calls us.)
void BroadcomV3D71PaceCallBegins(uint32_t run);
void BroadcomV3D71PaceCallEnds(void);
static inline uint32_t BroadcomV3D71PaceBeginning(void)
{
    const uint32_t run = atomic_load_explicit(&BroadcomV3D71PaceRun, memory_order_relaxed);
    if (__builtin_expect(run != 0, 0)) {
        BroadcomV3D71PaceCallBegins(run);
    }
    return run;
}
static inline void BroadcomV3D71PaceEnding(const uint32_t *run)
{
    if (__builtin_expect(*run != 0, 0)) {
        BroadcomV3D71PaceCallEnds();
    }
}
/// First in such a method: from here to its end
#define BROADCOMV3D71_OWN_CALL const uint32_t ownCall __attribute__((cleanup(BroadcomV3D71PaceEnding), unused)) = BroadcomV3D71PaceBeginning()

#pragma mark Between the jobs

/// What the thread that runs a picture does from the first job's start to the last job's end while no job of it runs, for each of these its ticks; and some numbers of the same time. One inside of another
/// counts for the inner one alone, so all of them, the rest and the calls beyond the GPU's own time are together what lies between the jobs.
///
/// The calls beyond the GPU's own time are not the kext's own work alone. Each is the whole call without what the kext says of sorting and drawing. So these are in it, too: the wait for another program's job
/// (V3DJobs::take()); what is done between sorting and drawing where the list of tiles is shortened; and all of the GPU's work of which the kext told no time, which is of a job that failed, or whose end no
/// interrupt told (V3DGPU::lostEnds()). kPaceUntimed counts the last, and the longest one of a picture is told, by which a wait shows.
enum {
    kPaceRest,       // none of those below
    kPaceChooses,    // which pass can be drawn with those that wait: -nextPart:..., -whyNot:before:now:aside:, -whyNoPart
    kPaceLooks,      // where passes look: -asks:, -asksOf:
    kPaceJoins,      // several passes as one job, and each its own again: +jobOf:early:, +partsAgain:
    kPaceTracks,     // what copies lack and whether they are stored: -tracks:from:plain:, -storesCopyOf:..., -oldIsLacking, -isAheadIn:
    kPaceAside,      // copies of copies: -setsAside:
    kPaceCopies,     // what a job samples and draws into is made right: -getsPictures
    kPaceCovers,     // what is covered, and what nobody sees by that: -seesWhatIsCovered, -putsAllBack. More than following vertices, for which it is the most that they can take: sorting out what is hidden and
                     // the clip windows are in it. (v3dperf=1 says every 5 s what looking took alone)
    kPaceLate,       // draws that go by what memory holds now: -makesWhatIsLate
    kPaceLists,      // -writeLists
    kPaceFlushes,    // memory that caches hold, before and after a job and before the vertices in it are followed, and the beginning and end of storing into copies
    kPaceDrew,       // what the job drew: -drawnCells:whole:, -drew:..., -tellsDrawnPartOf:
    kPaceWritten,    // -writtenWithCopy:, with the surface's seed
    kPaceGivesBack,  // memory that nobody has any more
    kPaceOthers,     // jobs that are no pass: waits for events and what the program does when it is told, copies, kernels
    kPaceMeasures,   // what v3dperf=1 and 2 count
    kPaceParts,

    kPaceCalls = kPaceParts, // the calls into the kext, whole
    kPaceGPU,        // microseconds of the GPU's own time in them
    kPaceListsMade,  // how often the lists were written
    kPaceCopied,     // copies that the processor made of a texture's rows, or of parts of them, and their bytes
    kPaceCopiedBytes,
    kPaceTaken,      // and the other way: rows that it brought back out of a copy. (Not counted: a new copy that is only filled with zeros, and what a blit copies. Their time is where it belongs)
    kPaceTakenBytes,
    kPaceSetAside,   // copies that were set aside, and their bytes
    kPaceSetAsideBytes,
    kPaceUntimed,    // calls with work of the GPU's of which the kext told no time, or not of both halves. (Also a pass that turned out to have nothing to draw)
    kPaceStretches,  // how often a part began: each reads the clock twice, which is what this itself costs
    kPaceSums,
};
struct BroadcomV3D71PaceSums {
    uint64_t of[kPaceSums];
};
/// Of a command buffer that is a picture, while it runs. On the stack of the thread that runs it, and that thread's alone
struct BroadcomV3D71PaceSplit {
    uint32_t part;                       // that is at work
    BOOL within;                         // the last job was one that makes a copy right (BroadcomV3D71MakesByGPU, or the copy unit) for a job that comes after it
    uint64_t since;                      // when that part began or went on. 0: no job has begun, and nothing counts yet
    uint64_t byUnit;                     // bytes of the copy that is being made which the GPU's copy unit made
    uint64_t longest;                    // of the calls beyond the GPU's own time the longest, in microseconds
    struct BroadcomV3D71PaceSums now;    // until `since`
    struct BroadcomV3D71PaceSums done;   // up to the end of the last job
    struct BroadcomV3D71PaceSums top, before; // up to the end of the last job that was not `within`, and of the one before that
};

/// From here on this thread's parts count for this buffer; NULL: for none, as in another buffer that a handler commits. The one until now, to be put back
struct BroadcomV3D71PaceSplit *BroadcomV3D71PaceSplits(struct BroadcomV3D71PaceSplit *split);
/// A job of the GPU, from before the call to after it, and the GPU's own time. `timed`: the kext told all of that
void BroadcomV3D71PaceJob(uint64_t asked, uint64_t ended, uint32_t microseconds, BOOL timed);

uint32_t BroadcomV3D71PacePartBegins(uint32_t part);
void BroadcomV3D71PacePartEnds(uint32_t before);
void BroadcomV3D71PaceAdds(uint32_t which, uint64_t bytes);
static inline uint32_t BroadcomV3D71PacePartBeginning(uint32_t part)
{
    return __builtin_expect(atomic_load_explicit(&BroadcomV3D71PaceRun, memory_order_relaxed) != 0, 0) ? BroadcomV3D71PacePartBegins(part) : 0;
}
static inline void BroadcomV3D71PacePartEnding(const uint32_t *before)
{
    if (__builtin_expect(*before != 0, 0)) {
        BroadcomV3D71PacePartEnds(*before);
    }
}
/// First in a block or a method: from here to its end, by whatever way that is left, the time is this part's
#define BROADCOMV3D71_PACE(part) const uint32_t pacePart __attribute__((cleanup(BroadcomV3D71PacePartEnding), unused)) = BroadcomV3D71PacePartBeginning(kPace##part)
/// One more of kPaceListsMade, kPaceCopied, kPaceTaken or kPaceSetAside; `bytes` go to the number behind it, if that has bytes. kPaceCopiedBytes alone: the GPU's copy unit made so many bytes of the copy that is said next
static inline void BroadcomV3D71PaceCounts(uint32_t which, uint64_t bytes)
{
    if (__builtin_expect(atomic_load_explicit(&BroadcomV3D71PaceRun, memory_order_relaxed) != 0, 0)) {
        BroadcomV3D71PaceAdds(which, bytes);
    }
}

#pragma mark Memory that goes back

/// Around the calls that give memory back to the kext, where they wait while a job runs: how many and how long is told of the picture that this thread prepares, from its last one's return to the commit
void BroadcomV3D71PaceGaveBack(uint64_t began);
static inline uint64_t BroadcomV3D71PaceGiving(void)
{
    return __builtin_expect(atomic_load_explicit(&BroadcomV3D71PaceRun, memory_order_relaxed) != 0, 0) ? mach_absolute_time() : 0;
}
static inline void BroadcomV3D71PaceGave(uint64_t began)
{
    if (__builtin_expect(began != 0, 0)) {
        BroadcomV3D71PaceGaveBack(began);
    }
}

#pragma mark A picture

/// What a command buffer keeps until it is known whether it is a picture. `run` is 0: it was made while nobody asked, and none of the functions below may be called
struct BroadcomV3D71PaceNote {
    uint32_t run;
    uint32_t picture;         // its number in the run, from 1; 0: it is none
    uint32_t other;           // and among the others, once it is committed. 0: it is a picture
    uint64_t made, committed;
    uint64_t firstCall;       // of the thread's calls since its picture before, if any was before `made`
    uint64_t before;          // how long these took
    uint64_t sum;             // of all calls of the thread until it was made
    uint64_t thread;          // that made it
};
/// What the GPU had to do for a command buffer
struct BroadcomV3D71PaceJobs {
    uint64_t firstBegan, lastEnded;
    uint32_t sorting, drawing, jobs; // the first two in microseconds
};

/// In order, of one command buffer: it is made, committed (the second time says nothing new), its jobs have run, on whatever thread, and the commit returns to the program (the last time counts).
/// `returns`: it is a commit of ours that will say so, and the picture is not told before
void BroadcomV3D71PaceMade(struct BroadcomV3D71PaceNote *note, uint32_t run);
void BroadcomV3D71PaceCommits(struct BroadcomV3D71PaceNote *note, NSArray<BroadcomV3D71Job *> *jobs, BOOL returns);
/// As it is handed over, on whatever thread: what was said of an early return (enum BroadcomV3D71NotEarly), and since when it was asked
void BroadcomV3D71PaceAsked(const struct BroadcomV3D71PaceNote *note, uint8_t notEarly, uint64_t began);
/// Whether a texture's surface passes for one of the display's: by its name and its size
BOOL BroadcomV3D71PaceLooksShown(BroadcomV3D71Texture *texture);
void BroadcomV3D71PaceRan(const struct BroadcomV3D71PaceNote *note, const struct BroadcomV3D71PaceJobs *jobs, const struct BroadcomV3D71PaceSplit *split, uint64_t ended);
void BroadcomV3D71PaceReturns(const struct BroadcomV3D71PaceNote *note);

/// NO: the run before is not out of the ring yet, to be asked again. While one runs it just goes on. V3DPACEFOR=<seconds>, for tools: another end than after 120
BOOL BroadcomV3D71PaceStarts(BroadcomV3D71Device *device);
/// Harmless if none runs
void BroadcomV3D71PaceStops(void);
