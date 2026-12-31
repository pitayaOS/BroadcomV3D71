// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Again.h
//  BroadcomV3D71MTLDriver
//
//  A failure is never for good: what failed is left out or done in a slower way once, and the next goes the usual way again. What was not to be had for a reason that may pass, want of memory or a file that could not
//  be read, is tried again when it is needed next. Only what the shader compiler refuses stays refused, as that cannot change.
//
//  And here is counted how often something failed, and how often it was well again after that.
//

#import <Foundation/Foundation.h>

enum BroadcomV3D71Failing {
    kBroadcomV3D71FailedBuffers,  // command buffers that ended with an error. Well again: the next one of any queue had none
    kBroadcomV3D71FailedPrograms, // a pipeline's programs, all of them or those for some contents of its buffers
    kBroadcomV3D71FailedKernels,  // a kernel's program for some size of its threadgroups
    kBroadcomV3D71FailedSeconds,  // and the one that it gets beside that for known arguments
    kBroadcomV3D71FailedCompiler, // the shader compiler did not load
    kBroadcomV3D71FailedNumber,   // it could not be read which one it is, by which programs are kept
    kBroadcomV3D71FailedFolder,   // the folder for kept programs could not be used
    kBroadcomV3D71FailedSurface,  // no surface to find out how it shows that a program has written into one
    kBroadcomV3D71FailedOpening,  // the kext did not let the program in
    kBroadcomV3D71FailedConverter, // Apple's converter for the functions of OpenGL did not load
    kBroadcomV3D71FailedDraws,    // draws that were left out. Well again: the next command buffer of the same queue lacks none
    kBroadcomV3D71FailingKinds,
};

/// One more failure
void BroadcomV3D71Failed(enum BroadcomV3D71Failing kind);
/// It went well: the first time after a failure counts, and the others cost next to nothing
void BroadcomV3D71WentWell(enum BroadcomV3D71Failing kind);
/// Since the program began: for each kind its failures and how often it was well again. (Tools find it by its name)
void BroadcomV3D71FailureCounts(uint64_t counts[2 * kBroadcomV3D71FailingKinds]);
/// For v3dperf: a line of these, or nil if nothing has failed since the last one was made and nothing got well
NSString *BroadcomV3D71FailureText(void);

/// Of one thing that may fail for a reason that passes. All 0: it has not failed. Its owner has a lock
struct BroadcomV3D71Again {
    uint64_t next; // not to be tried before, by CLOCK_UPTIME_RAW
};
/// Whether it may be tried now: at once if it has not failed, else a second after the last time. And a program has no more than a tenth of its time for all that it tries again: where that fails, all others
/// wait nine times as long as it took, or ten seconds if that is less. Then the one that has waited the longest is first, so that one that fails always keeps no other from its turn
BOOL BroadcomV3D71TriesNow(const struct BroadcomV3D71Again *again);
/// The same for what others need when they are tried, the compiler itself and its like: only by its own time. (Two that are asked for one after the other, once a second, would never both have their turn else)
BOOL BroadcomV3D71IsDue(const struct BroadcomV3D71Again *again);
/// It failed, after it had been tried from `began` on
void BroadcomV3D71FailedForNow(struct BroadcomV3D71Again *again, enum BroadcomV3D71Failing kind, uint64_t began);
/// The same where that is counted already
void BroadcomV3D71TriesLater(struct BroadcomV3D71Again *again, uint64_t began);
/// It is there
void BroadcomV3D71IsThere(struct BroadcomV3D71Again *again, enum BroadcomV3D71Failing kind);
