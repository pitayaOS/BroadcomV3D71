// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71CommandQueue.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71CommandQueue.h"
#import "BroadcomV3D71Again.h"
#import "BroadcomV3D71Pace.h"
#import "BroadcomV3D71Counters.h"
#import "BroadcomV3D71Graph.h"
#import "BroadcomV3D71ResidencySet.h"
#import "BroadcomV3D71Memory.h"
#import "BroadcomV3D71Misses.h"
#import "BroadcomV3D71Printing.h"
#import <pthread.h>
#import <unistd.h>
#import "BroadcomV3D71Compute.h"
#import <stdatomic.h>
#import "BroadcomV3D71Blit.h"
#import "BroadcomV3D71Buffer.h"
#import "BroadcomV3D71ParallelPass.h"
#import "BroadcomV3D71Texture.h"
#import "BroadcomV3D71RenderPass.h"
#import "BroadcomV3D71Role.h"
#import "BroadcomV3D71Together.h"
#import "BroadcomV3D71Told.h"
#import <mach/mach_time.h>
#import <objc/runtime.h>

// Metal's base classes have much of the protocols, which the compiler cannot know. What is missing, tools/mtlprobe counts.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wprotocol"
#pragma clang diagnostic ignored "-Wobjc-protocol-property-synthesis"

static _Thread_local uint32_t gRank; // while a queue's command buffers run on this thread

uint32_t BroadcomV3D71Rank(void)
{
    return gRank;
}

void BroadcomV3D71WithRank(uint32_t rank, void (^runs)(void))
{
    const uint32_t before = gRank;
    gRank = rank;
    runs();
    gRank = before;
}

NSArray *BroadcomV3D71Joined(NSArray *list, NSArray *more, id one)
{
    NSMutableArray *all = [[NSMutableArray alloc] initWithCapacity:list.count + more.count + 1];
    if (list != nil) {
        [all addObjectsFromArray:list];
    }
    if (more != nil) {
        [all addObjectsFromArray:more];
    }
    if (one != nil) {
        [all addObject:one];
    }
    return all;
}

@implementation BroadcomV3D71CommandQueue {
    NSObject *_guard;
    BroadcomV3D71Device *_device;
    NSUInteger _priority, _backgroundPriority;
    NSMutableSet *_sets; // the residency sets that were added
    dispatch_queue_t _runner; // where the queue's command buffers run, one after the other, apart from the thread that commits them
    struct BroadcomV3D71Misses _misses; // for whoever runs them
    uint64_t _freshFor;                 // the end of a program behind which the screen was drawn anew last,
    uint64_t _freshSince;               // the first one for which it has not been yet; 0: there is none,
    uint64_t _freshAt;                  // and when it was
    uint64_t _displayAt;                // when the last buffer that drew into a display's surface was through
    uint32_t _fresh;                    // how often that was
}

+ (void)load
{
    static const char *const names[] = {"MTLCommandQueueSPI"};
    BroadcomV3D71AddProtocols(self, names, 1);
    BroadcomV3D71AnswerMissing(self);
}

- (instancetype)initWithDevice:(id<MTLDevice>)device descriptor:(MTLCommandQueueDescriptor *)descriptor
{
    self = [super initWithDevice:device descriptor:descriptor];
    if (self != nil) {
        _guard = [NSObject new];
        _device = (BroadcomV3D71Device *)device;
        _priority = 1; // as a queue of Apple's begins
        _backgroundPriority = 2;
    }
    return self;
}

- (id<MTLDevice>)device
{
    return _device;
}

- (id<MTLCommandBuffer>)commandBuffer
{
    BROADCOMV3D71_OWN_CALL;
    return [[BroadcomV3D71CommandBuffer alloc] initWithQueue:self retainedReferences:YES];
}

/// Metal's base class makes the buffer and leaves the descriptor's log out, which drivers have to put in
- (id<MTLCommandBuffer>)commandBufferWithDescriptor:(MTLCommandBufferDescriptor *)descriptor
{
    BROADCOMV3D71_OWN_CALL;
    BroadcomV3D71CommandBuffer *buffer = (BroadcomV3D71CommandBuffer *)[super commandBufferWithDescriptor:descriptor];
    [buffer takeLog:descriptor.logState];
    return buffer;
}

- (id<MTLCommandBuffer>)commandBufferWithUnretainedReferences
{
    BROADCOMV3D71_OWN_CALL;
    return [[BroadcomV3D71CommandBuffer alloc] initWithQueue:self retainedReferences:NO];
}

// What a residency set names is in the GPU's memory anyway. The set is kept, and with it what it names, as long as the queue may use it.

- (void)addResidencySet:(id<MTLResidencySet>)set
{
    if (set != nil) {
        [self addResidencySets:&set count:1];
    }
}

- (void)addResidencySets:(const id<MTLResidencySet> __unsafe_unretained[])sets count:(NSUInteger)count
{
    @synchronized(_guard) {
        _sets = _sets ?: [NSMutableSet set];
        for (NSUInteger i = 0; i < count; i++) {
            [_sets addObject:sets[i]];
        }
    }
}

- (void)removeResidencySet:(id<MTLResidencySet>)set
{
    if (set != nil) {
        [self removeResidencySets:&set count:1];
    }
}

- (void)removeResidencySets:(const id<MTLResidencySet> __unsafe_unretained[])sets count:(NSUInteger)count
{
    @synchronized(_guard) {
        for (NSUInteger i = 0; i < count; i++) {
            [_sets removeObject:sets[i]];
        }
    }
}

- (NSArray *)residencySets
{
    @synchronized(_guard) {
        return _sets.allObjects;
    }
}

// The GPU runs one job after the other, and the kext chooses the next program by the rank that its jobs bring along: 0 goes before 1, which a
// queue begins with, and 1 before 2. What Apple's driver does for 4 is not known: it counts as 1. While nobody sees what the program draws
// (BroadcomV3D71InBackground) the priority in the background counts instead: 2 and 3 are both the lowest rank. Of the numbers that Apple's driver
// refuses it ends the program for some; here all of them are answered with NO, and the priority stays.

- (NSUInteger)getGPUPriority
{
    return _priority;
}

- (BOOL)setGPUPriority:(NSUInteger)priority
{
    if (priority > 5 || priority == 3) { // 3 is for the background alone
        return NO;
    }
    _priority = priority == 5 ? 0 : priority;
    return YES;
}

- (BOOL)setGPUPriority:(NSUInteger)priority offset:(unsigned short)offset
{
    return [self setGPUPriority:priority];
}

- (NSUInteger)getBackgroundGPUPriority
{
    return _backgroundPriority;
}

- (BOOL)setBackgroundGPUPriority:(NSUInteger)priority
{
    if (priority != 2 && priority != 3) {
        return NO;
    }
    _backgroundPriority = priority;
    return YES;
}

- (BOOL)setBackgroundGPUPriority:(NSUInteger)priority offset:(unsigned short)offset
{
    return [self setBackgroundGPUPriority:priority];
}

// Counters that a program may ask for by name: there are none. Metal's base class ends the program that asks.

- (NSArray *)availableCounters
{
    return @[];
}

- (int)requestCounters:(NSArray *)names
{
    return 0;
}

/// Where Metal's base class keeps the queue on which completions are told: it took one from the descriptor, or made one, and has
/// no method to change it. NULL: this Metal has no such place.
static void **completionQueueOf(BroadcomV3D71CommandQueue *queue)
{
    static Ivar ivar;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        ivar = class_getInstanceVariable([_MTLCommandQueue class], "_completionQueueDispatch");
    });
    return ivar == NULL ? NULL : (void **)((char *)(__bridge void *)queue + ivar_getOffset(ivar));
}

- (void)setCompletionQueue:(dispatch_queue_t)queue
{
    void **place = completionQueueOf(self);
    if (place == NULL || queue == nil) {
        [_device say:@"a command queue's completion queue stays as it is"];
        return;
    }
    // The reference that is put here goes with the queue, and the one before it is released now.
    void *previous = *place;
    *place = (__bridge_retained void *)queue;
    if (previous != NULL) {
        CFRelease(previous);
    }
}

/// Metal calls this with the buffers that are committed, in their order, and they run on the thread that calls. For a queue that commits synchronously
/// (WindowServer's, for its frames) that is the thread that commits: done when commit returns. Else it is a thread of Metal's own: a plain commit returns
/// before, here as with Apple's drivers, and a program that hands a surface on waits until the commit is scheduled (tools/handed.m).
///
/// V3DASYNC=1 runs them on the queue's own serial queue instead, the program going on meanwhile, as on a Mac. Not for use: a
/// program hands a surface on (to WindowServer) as soon as it has committed the drawing into it, and nothing here makes the
/// other's command buffer wait for that, as Apple's kernel does. On a Raspberry Pi 5 windows lose their contents for a frame then, and
/// WindowServer falls in a blit's copy from a buffer whose memory is gone.
- (void)submitCommandBuffers:(const id<MTLCommandBuffer>[])buffers count:(NSUInteger)count
{
    NSArray *committed = [NSArray arrayWithObjects:buffers count:count];
    for (BroadcomV3D71CommandBuffer *buffer in committed) {
        [buffer noteCommit]; // (one that came here in another way than by -commit)
        [buffer paceAsks:count];
    }
    static BOOL synchronous;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        synchronous = getenv("V3DASYNC") == NULL;
    });
    if (synchronous) {
        [self runCommandBuffers:committed];
        return;
    }
    @synchronized(_guard) {
        if (_runner == nil) {
            dispatch_queue_attr_t attributes = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0);
            _runner = dispatch_queue_create("BroadcomV3D71 command buffers", attributes);
        }
    }
    dispatch_async(_runner, ^{
        [self runCommandBuffers:committed];
    });
}

/// When the GPU worked for a command buffer, in mach_absolute_time()'s units. `ended` is 0: it did not
struct Worked {
    uint64_t began, ended;
    struct BroadcomV3D71PaceJobs *pace; // BroadcomV3D71Pace.h, or NULL
};
static _Thread_local struct Worked *gWorked; // of the buffer that this thread runs, or NULL

static uint64_t ticksOf(uint64_t microseconds)
{
    static mach_timebase_info_data_t base;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        mach_timebase_info(&base);
    });
    return microseconds * 1000 * base.denom / base.numer;
}

/// Whether the GPU worked on a job at all: of one that failed the kext says so by the reason
static BOOL wasRun(const struct BroadcomV3D71DrawResult *result)
{
    const IOReturn why = (IOReturn)result->result;
    return result->failed == kBroadcomV3D71DrawDone || (why != kIOReturnOffline && why != kIOReturnNoMemory && why != kIOReturnBadArgument && why != kIOReturnUnsupported);
}

/// Whether the kext told how long the GPU worked, of both halves of a pass: of a job that failed it does not, nor where it found the end without an interrupt
static BOOL isTimed(uint32_t selector, const void *job, const struct BroadcomV3D71DrawResult *result)
{
    const struct BroadcomV3D71Draw *const draw = selector == kBroadcomV3D71Draw ? job : NULL;
    return result->failed == kBroadcomV3D71DrawDone && result->renderMicroseconds != 0 && (draw == NULL || draw->binStart == draw->binEnd || result->binMicroseconds != 0);
}

kern_return_t BroadcomV3D71RunOnGPU(BroadcomV3D71Device *device, uint32_t selector, const void *job, size_t bytes, struct BroadcomV3D71DrawResult *result)
{
    const uint64_t asked = mach_absolute_time();
    size_t size = sizeof(*result);
    struct BroadcomV3D71ToldCalls *const told = BroadcomV3D71ToldNow();
    const uint64_t from = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    const kern_return_t called = IOConnectCallStructMethod(device.connection, selector, job, bytes, result, &size);
    const uint64_t until = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    BroadcomV3D71CountsOwnJob();
    if (called == KERN_SUCCESS && isTimed(selector, job, result)) {
        BroadcomV3D71JobTook(until - from, result->binMicroseconds + result->renderMicroseconds);
    }
    if (told != NULL) {
        told->lastEnded = until;
        told->firstBegan = told->calls++ == 0 ? from : told->firstBegan;
        told->nanoseconds += told->lastEnded - from;
        told->sorting += called == KERN_SUCCESS ? result->binMicroseconds : 0;
        told->drawing += called == KERN_SUCCESS ? result->renderMicroseconds : 0;
    }
    if (gWorked != NULL && gWorked->pace != NULL) {
        struct BroadcomV3D71PaceJobs *const pace = gWorked->pace;
        const uint64_t ended = mach_absolute_time();
        BroadcomV3D71PaceJob(asked, ended, called == KERN_SUCCESS ? result->binMicroseconds + result->renderMicroseconds : 0, called == KERN_SUCCESS && isTimed(selector, job, result));
        pace->lastEnded = ended;
        pace->firstBegan = pace->jobs++ == 0 ? asked : pace->firstBegan;
        pace->sorting += called == KERN_SUCCESS ? result->binMicroseconds : 0;
        pace->drawing += called == KERN_SUCCESS ? result->renderMicroseconds : 0;
    }
    if (gWorked != NULL && called == KERN_SUCCESS && wasRun(result)) {
        gWorked->ended = mach_absolute_time();
        if (gWorked->began == 0) {
            // The call also waits for other programs' jobs, which the measured time leaves out. One that failed was not measured, or only its sorting, and not the
            // drawing that hung for seconds: all of the call counts
            const uint64_t took = result->failed == kBroadcomV3D71DrawDone ? ticksOf((uint64_t)result->binMicroseconds + result->renderMicroseconds) : 0;
            gWorked->began = took != 0 && took < gWorked->ended - asked ? gWorked->ended - took : asked;
        }
    }
    return called;
}

static _Atomic int gRunning; // calls of -runCommandBuffers:, of all threads
static __thread int gOwn;    // and of this one, which may be in a block that such a call calls

BOOL BroadcomV3D71OthersRun(void)
{
    return atomic_load(&gRunning) > gOwn;
}

/// Whether the screen is to be drawn anew with this picture, as a program has ended. When one goes that still draws, a strip of its window can stay on the screen, in all of WindowServer's surfaces: its place then counts as
/// drawn, or as the same as before, and is copied from one surface to the next until something changes there (seen on macOS 26.5 with programs that end by exit()). Nothing in what we are
/// asked to draw shows that. So behind each end everything is drawn once more, at most once a second (and not by the limit for draws that are left out: where a program ends every few seconds that would let one through a minute). Not at once: the pictures without the window come first; and not in the middle of a movement, as it is a large picture, but within a second.
/// V3DFRESH=0, v3dfresh=0, or "pace fresh=0" while macOS runs: not
- (BOOL)isFresh:(BroadcomV3D71CommandBuffer *)buffer
{
    enum : uint64_t { kMoment = 100 * NSEC_PER_MSEC, kLatest = NSEC_PER_SEC, kStill = 150 * NSEC_PER_MSEC, kBetween = NSEC_PER_SEC }; // (still: longer than one picture takes, and a film's come more often)
    static BOOL never;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        never = !BroadcomV3D71IsWindowServer() || !BroadcomV3D71IsOn("V3DFRESH", "v3dfresh=0");
    });
    if (never || !buffer.drewDisplay || BroadcomV3D71IsOff(kBroadcomV3D71OffFresh)) {
        return NO;
    }
    const uint64_t ended = BroadcomV3D71ProgramEnded(_device.registryID), now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), before = _displayAt;
    _displayAt = now;
    if (ended > _freshFor && _freshSince == 0) {
        _freshSince = ended;
    }
    const BOOL early = now < ended + kMoment;
    if (_freshSince == 0 || (now < _freshSince + kLatest && (early || now < before + kStill)) || (_freshAt != 0 && now < _freshAt + kBetween)) {
        return NO;
    }
    // (another one has ended just now, and its window may still be there: that one's turn comes a second later)
    _freshFor = early ? _freshFor : ended;
    _freshSince = early ? ended : 0;
    _freshAt = now;
    [_device note:[NSString stringWithFormat:@"v3dfresh: a program ended %.2f s ago, and the screen is drawn anew: %u times so far; %u helpers ended without it", (double)(now - ended) / NSEC_PER_SEC, ++_fresh,
                                             BroadcomV3D71HelpersEnded()]];
    return YES;
}

/// The error of a buffer that has run. One that WindowServer is told by, where draws were left out of this one or of others before it or a program has ended, else its own
- (NSError *)endsWith:(NSError *)error of:(BroadcomV3D71CommandBuffer *)buffer
{
    const BOOL fresh = [self isFresh:buffer];
    NSError *const missing = buffer.missing;
    if (missing == nil) {
        BroadcomV3D71WentWell(kBroadcomV3D71FailedDraws);
    }
    if (error != nil) {
        _misses.owes = false; // (it is told by that)
        return error;
    }
    if (fresh) {
        _misses.owes = false; // (all is drawn anew by that, too)
    } else if ((missing == nil && !_misses.owes) || !BroadcomV3D71MissesTells(&_misses, clock_gettime_nsec_np(CLOCK_UPTIME_RAW), missing != nil)) {
        return nil;
    }
    return missing ?: [NSError errorWithDomain:MTLCommandBufferErrorDomain code:MTLCommandBufferErrorInvalidResource
                                      userInfo:@{NSLocalizedDescriptionKey : @"nothing is wrong with this picture: all is to be drawn anew, as a program has ended, or as a draw was left out before it"}];
}

- (void)runCommandBuffers:(NSArray *)buffers
{
    gOwn++;
    atomic_fetch_add(&gRunning, 1);
    const NSUInteger priority = BroadcomV3D71InBackground() ? _backgroundPriority : _priority;
    const uint32_t before = gRank; // a program can commit to another queue in a block that is called here
    gRank = priority == 0 ? kBroadcomV3D71RankHigh : priority == 2 || priority == 3 ? (uint32_t)kBroadcomV3D71RankLow : kBroadcomV3D71RankOrdinary;
    void **place = completionQueueOf(self);
    dispatch_queue_t completions = place != NULL ? (__bridge dispatch_queue_t)*place : nil;
    for (NSUInteger i = 0; i < buffers.count; i++) {
        @autoreleasepool { // this may be the program's own thread, and what a job names for a moment has the memory of all its textures
            BroadcomV3D71CommandBuffer *buffer = (BroadcomV3D71CommandBuffer *)buffers[i];
            // V3DSLOWJOBS=<ms>: each buffer waits so long before it runs, for tools that look at what a program sees meanwhile
            static int slow;
            static dispatch_once_t slowOnce;
            dispatch_once(&slowOnce, ^{
                slow = getenv("V3DSLOWJOBS") != NULL ? atoi(getenv("V3DSLOWJOBS")) : 0;
            });
            if (slow > 0) {
                usleep((useconds_t)slow * 1000);
            }
            const uint64_t start = mach_absolute_time();
            BroadcomV3D71PerfCommitBegins();
            struct BroadcomV3D71PaceJobs pace = {0};
            const struct BroadcomV3D71PaceNote *const paced = buffer.paced;
            struct Worked worked = {.pace = paced != NULL ? &pace : NULL}, *const outer = gWorked; // (a program can commit to another queue in a block that is called here)
            gWorked = &worked;
            struct BroadcomV3D71PaceSplit split, *outerSplit = NULL;
            const BOOL asked = atomic_load_explicit(&BroadcomV3D71PaceRun, memory_order_relaxed) != 0; // (else nobody looks at whose parts these are)
            if (paced != NULL) {
                memset(&split, 0, sizeof(split));
            }
            if (asked || paced != NULL) {
                outerSplit = BroadcomV3D71PaceSplits(paced != NULL ? &split : NULL);
            }
            NSError *error = [buffer runWithScheduled:^{
                [buffer didScheduleWithStartTime:start endTime:start error:nil];
            }]; // (no way leads past what follows: Metal calls this in a block of libdispatch's, and what a handler throws ends the program there)
            error = [self endsWith:error of:buffer];
            gWorked = outer;
            const uint64_t end = mach_absolute_time();
            if (asked || paced != NULL) {
                BroadcomV3D71PaceSplits(outerSplit);
            }
            if (paced != NULL) {
                BroadcomV3D71PaceRan(paced, &pace, &split, end);
            }
            BroadcomV3D71AsksForPictures(_device);
            // What the program is told: from the beginning of the first job to the end of the last. Waits for events, compiling and copying before the first are not
            // the GPU's time, by which games choose how much they draw. Both lie between `start` and `end`, so a queue's buffers follow each other. A buffer without
            // a job of the GPU's has all of its run. V3DTIMES=0, v3dtimes=0: every buffer has all of its run.
            static BOOL ofJobs;
            static dispatch_once_t ofJobsOnce;
            dispatch_once(&ofJobsOnce, ^{
                ofJobs = BroadcomV3D71IsOn("V3DTIMES", "v3dtimes=0");
            });
            const BOOL known = ofJobs && worked.ended != 0;
            const uint64_t began = known ? worked.began : start, ended = known ? worked.ended : end;
            BroadcomV3D71PerfCommitEnds(_device, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
            if (error != nil) {
                BroadcomV3D71Failed(kBroadcomV3D71FailedBuffers);
                [_device say:[NSString stringWithFormat:@"a command buffer failed: %@", error.localizedDescription]];
            } else {
                BroadcomV3D71WentWell(kBroadcomV3D71FailedBuffers);
            }
            // A program is told of completions on the queue that it chose for them, in the order of the buffers.
            if (completions != nil) {
                dispatch_async(completions, ^{
                    [buffer tellOwnLog];
                    [self commandBufferDidComplete:buffer startTime:began completionTime:ended error:error];
                });
            } else {
                [buffer tellOwnLog];
                [self commandBufferDidComplete:buffer startTime:began completionTime:ended error:error];
            }
        }
    }
    gRank = before;
    atomic_fetch_sub(&gRunning, 1);
    gOwn--;
}

@end

static const char *const kBufferProtocols[] = {"MTLCommandBuffer", "MTLCommandBufferSPI"};

@implementation BroadcomV3D71CommandBuffer {
    NSMutableArray<BroadcomV3D71Job *> *_jobs; // a buffer is encoded by one thread at a time, and run after that
    NSSet *_surfaces;                          // that count as in use for it
    NSMutableArray *_sets;                     // the residency sets that it uses, kept until it is done
    BOOL _took;                                // it was committed, and has from then on:
    NSArray *_attached;                        // the sets of the queue and its own, or nil
    NSArray<NSArray *> *_lists;                // what each of these named when somebody looked last
    NSMutableOrderedSet<BroadcomV3D71Buffer *> *_named; // all that any of them has named since the commit
    NSSet<BroadcomV3D71Memory *> *_namedMemory;         // and the memory of these
    NSError *_failure;                         // nothing runs then
    NSError *_lacking;                         // all runs, and the buffer still ends with it
    NSError *_missing;                         // WindowServer's: a draw is left out
    BOOL _drewDisplay;                         // and a job of it has drawn into a display's surface
    NSUInteger _parts;                         // of the pass that ends next
    NSMutableIndexSet *_faulted;               // the encoders that got an error
    NSRange _running;                          // the encoders of the job that runs
    NSUInteger _stopped;                       // the first encoder that did not run, or NSNotFound
    BOOL _runs;                                // `_running` counts
    void (^_scheduled)(void);                  // while it runs, until the program is told that it is scheduled
    NSMutableArray<void (^)(void)> *_atScheduling; // the events that get their values right before that
    NSUInteger _protection;
    BroadcomV3D71SamplePlaces *_ends;          // the times to take when the encoder that was made last is through
    NSMutableIndexSet *_dispatches;            // of the jobs, those of -addDispatch:
    // While it runs: the program's own memory that the CPU has not touched since it was flushed, and that which a job may have written since
    NSMutableSet<BroadcomV3D71Memory *> *_flushed, *_owed;
    id<MTLLogState> _own;                      // the descriptor's log
    BroadcomV3D71Memory *_lines;               // while it runs
    BOOL _askedForLines;                       // there are `_lines`, or there will be none
    BOOL _tells;                               // V3DPICTURE (BroadcomV3D71Told.h): each job is to say what it is, and when
    uint64_t _made;
    struct BroadcomV3D71PaceNote _paced;       // BroadcomV3D71Pace.h
    NSMutableData *_drawn;                     // -drawsInto:of: (struct BroadcomV3D71Place)
}

- (instancetype)initWithQueue:(id<MTLCommandQueue>)queue retainedReferences:(BOOL)retained
{
    self = [super initWithQueue:queue retainedReferences:retained];
    if (self != nil) {
        _stopped = NSNotFound;
        _guard = [NSObject new];
        static _Atomic uint64_t buffers;
        _number = atomic_fetch_add_explicit(&buffers, 1, memory_order_relaxed) + 1;
        _tells = BroadcomV3D71TellsPictures();
        _made = _tells ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) : 0;
        const uint32_t run = atomic_load_explicit(&BroadcomV3D71PaceRun, memory_order_relaxed);
        if (__builtin_expect(run != 0, 0)) {
            BroadcomV3D71PaceMade(&_paced, run);
        }
        BroadcomV3D71GraphBegins(self);
    }
    return self;
}

- (void)takeLog:(id<MTLLogState>)log
{
    _own = log;
}

- (id<MTLLogState>)log
{
    if (_own != nil) {
        return _own;
    }
    // the queue's, which Metal's base class has taken; with MTL_LOG_LEVEL set it has made one itself
    static Ivar ivar;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        ivar = class_getInstanceVariable([_MTLCommandBuffer class], "_logState");
    });
    return ivar != NULL ? object_getIvar(self, ivar) : nil;
}

- (BroadcomV3D71Memory *)lines
{
    id<MTLLogState> log = _askedForLines ? nil : self.log;
    if (log != nil) {
        BroadcomV3D71Device *device = (BroadcomV3D71Device *)self.device;
        _lines = BroadcomV3D71NewLines(device, log);
        if (_lines == nil) {
            [device say:@"what functions print goes nowhere: there is no memory for it, or the log is none of Metal's own"];
        }
    }
    _askedForLines = YES;
    return _lines;
}

- (void)tellLinesOf:(BroadcomV3D71Memory *)code
{
    if (_lines != nil) {
        BroadcomV3D71TellLines(self.log, _lines, code);
    }
}

/// The base class tells the handlers of the queue's log when the buffer is done; of the descriptor's it does not know
- (void)tellOwnLog
{
    if ([(id)_own respondsToSelector:@selector(decodeLog)]) {
        [(id)_own decodeLog];
    }
}

/// What is not written of a command buffer says so in the log and does nothing.
+ (BOOL)resolveInstanceMethod:(SEL)selector
{
    return BroadcomV3D71AnswerNothing(self, selector, kBufferProtocols, 2) || [super resolveInstanceMethod:selector];
}

+ (void)load
{
    static const char *const names[] = {"MTLCommandBufferSPI"};
    BroadcomV3D71AddProtocols(self, names, 1);
    BroadcomV3D71AnswerMissing(self);
}

- (id<MTLDevice>)device
{
    return self.commandQueue.device;
}

/// The times that an encoder's descriptor asks for: `begins` before its work, `ends` after it, which is before the next thing in the buffer
- (void)takeTimes:(BroadcomV3D71SamplePlaces *)begins thenAtEnd:(BroadcomV3D71SamplePlaces *)ends
{
    [self takeLastTimes];
    [self takeTimes:begins];
    _ends = ends;
}

- (void)takeTimes:(BroadcomV3D71SamplePlaces *)places
{
    if (places != nil) {
        BroadcomV3D71Job *const job = [BroadcomV3D71Job jobWithBlock:^NSError * {
            for (BroadcomV3D71CounterSamples *samples in places) {
                [samples takeAt:[places objectForKey:samples]];
            }
            return nil;
        }];
        job.notEarly = kBroadcomV3D71HasSample;
        [self add:job of:NSMakeRange([self endedEncoders], 0)];
    }
}

- (void)takeLastTimes
{
    BroadcomV3D71SamplePlaces *ends = _ends;
    _ends = nil;
    [self takeTimes:ends];
}

- (id<MTLRenderCommandEncoder>)renderCommandEncoderWithDescriptor:(MTLRenderPassDescriptor *)descriptor
{
    BROADCOMV3D71_OWN_CALL;
    BroadcomV3D71SamplePlaces *begins = nil, *ends = nil;
    BroadcomV3D71SamplesOfPass(descriptor, &begins, &ends);
    [self takeTimes:begins thenAtEnd:ends];
    return [[BroadcomV3D71RenderCommandEncoder alloc] initWithCommandBuffer:self descriptor:descriptor];
}

- (id<MTLParallelRenderCommandEncoder>)parallelRenderCommandEncoderWithDescriptor:(MTLRenderPassDescriptor *)descriptor
{
    BROADCOMV3D71_OWN_CALL;
    BroadcomV3D71SamplePlaces *begins = nil, *ends = nil;
    BroadcomV3D71SamplesOfPass(descriptor, &begins, &ends);
    [self takeTimes:begins thenAtEnd:ends];
    return [[BroadcomV3D71ParallelRenderCommandEncoder alloc] initWithCommandBuffer:self descriptor:descriptor];
}

- (id<MTLComputeCommandEncoder>)computeCommandEncoder
{
    return [self computeCommandEncoderWithDispatchType:MTLDispatchTypeSerial];
}

- (id<MTLComputeCommandEncoder>)computeCommandEncoderWithDispatchType:(MTLDispatchType)type
{
    BROADCOMV3D71_OWN_CALL;
    [self takeLastTimes];
    return [[BroadcomV3D71ComputeCommandEncoder alloc] initWithCommandBuffer:self dispatchType:type];
}

- (id<MTLComputeCommandEncoder>)computeCommandEncoderWithDescriptor:(MTLComputePassDescriptor *)descriptor
{
    BROADCOMV3D71_OWN_CALL;
    BroadcomV3D71SamplePlaces *begins = nil, *ends = nil;
    BroadcomV3D71SamplesOfDispatches(descriptor, &begins, &ends);
    [self takeTimes:begins thenAtEnd:ends];
    return [[BroadcomV3D71ComputeCommandEncoder alloc] initWithCommandBuffer:self dispatchType:descriptor.dispatchType];
}

- (id<MTLBlitCommandEncoder>)blitCommandEncoder
{
    BROADCOMV3D71_OWN_CALL;
    [self takeLastTimes];
    return [[BroadcomV3D71BlitCommandEncoder alloc] initWithCommandBuffer:self];
}

- (id<MTLBlitCommandEncoder>)blitCommandEncoderWithDescriptor:(MTLBlitPassDescriptor *)descriptor
{
    BROADCOMV3D71_OWN_CALL;
    BroadcomV3D71SamplePlaces *begins = nil, *ends = nil;
    BroadcomV3D71SamplesOfCopies(descriptor, &begins, &ends);
    [self takeTimes:begins thenAtEnd:ends];
    return [[BroadcomV3D71BlitCommandEncoder alloc] initWithCommandBuffer:self];
}

/// By when the program wants it done: the GPU runs one job after the other, whatever is said here. (Metal's base class does not even commit
/// it, and whoever waits for the buffer waits for ever. Its commitAndWaitUntilSubmittedWithDeadline: calls this.)
- (void)commitWithDeadline:(uint64_t)deadline
{
    [self commit];
}

// Metal's base class ends the program for these three of its developers' tools. Without counters they have nothing to do.

- (void)encodeDashboardTagForResourceGroup:(id)group
{
}

- (void)encodeDashboardFinalizeForResourceGroup:(id)group dashboard:(NSUInteger)dashboard value:(NSUInteger)value forIndex:(NSUInteger)index
{
}

- (void)encodeDashboardFinalizeForResourceGroup:(id)group dashboard:(NSUInteger)dashboard values:(const NSUInteger *)values
                                        indices:(const NSUInteger *)indices count:(NSUInteger)count
{
}

/// The samples of counters, of which there are none
- (void)postProcessSamples:(const void *)samples toUserDst:(uint64_t *)to numSamples:(NSUInteger)count
{
}

// Protected pictures, which only some screens may show: this GPU has none, and the wish is kept.

- (NSUInteger)protectionOptions
{
    return _protection;
}

- (void)setProtectionOptions:(NSUInteger)options
{
    _protection = options;
}

/// An event gets its value when the jobs before this are done.
- (void)encodeSignalEvent:(id<MTLEvent>)event value:(uint64_t)value
{
    if (![event respondsToSelector:@selector(setSignaledValue:)]) {
        [self leavesOut:@"signalling an event that is not shared"];
        return;
    }
    [self takeLastTimes];
    BroadcomV3D71Job *job = [BroadcomV3D71Job jobWithBlock:^NSError * {
        [(id<MTLSharedEvent>)event setSignaledValue:value];
        return nil;
    }];
    job.always = YES;
    job.notEarly = kBroadcomV3D71HasEvent;
    [self add:job of:NSMakeRange([self endedEncoders], 0)];
}

/// An event that gets its value when the buffer is scheduled: when the program is told of that, and also in a buffer that fails
- (void)encodeSignalEventScheduled:(id<MTLEvent>)event value:(uint64_t)value
{
    if (![event respondsToSelector:@selector(setSignaledValue:)]) {
        [self leavesOut:@"signalling an event that is not shared"];
        return;
    }
    _atScheduling = _atScheduling ?: [NSMutableArray array];
    [_atScheduling addObject:^{
        [(id<MTLSharedEvent>)event setSignaledValue:value];
    }];
}

/// The jobs after this wait until the event has the value. Whoever gives it the value may be a command buffer of this same queue
/// that comes later, and then never gets to, as a commit returns when its jobs are done: the wait ends after a while, and with it the buffer,
/// whose other jobs would work with what is not there yet. WindowServer's goes on: rather an old picture than none.
- (void)encodeWaitForEvent:(id<MTLEvent>)event value:(uint64_t)value
{
    [self waitForEvent:event value:value atMost:UINT32_MAX];
}

/// The same with a time limit of the program's, in seconds. A longer one than there is anyway changes nothing.
- (void)encodeWaitForEvent:(id<MTLEvent>)event value:(uint64_t)value timeout:(uint32_t)timeout
{
    [self waitForEvent:event value:value atMost:timeout];
}

- (void)waitForEvent:(id<MTLEvent>)event value:(uint64_t)value atMost:(uint32_t)most
{
    if (![event respondsToSelector:@selector(waitUntilSignaledValue:timeoutMS:)]) {
        [self leavesOut:@"waiting for an event that is not shared"];
        return;
    }
    [self takeLastTimes];
    BroadcomV3D71Device *device = (BroadcomV3D71Device *)self.device;
    __weak BroadcomV3D71CommandBuffer *weakly = self; // which has the job
    BroadcomV3D71Job *job = [BroadcomV3D71Job jobWithBlock:^NSError * {
        if ([(id<MTLSharedEvent>)event signaledValue] >= value) {
            return nil;
        }
        [weakly sayScheduled];
        const uint32_t seconds = MIN(most, pthread_main_np() != 0 || BroadcomV3D71IsWindowServer() ? 2 : 10); // a program's window stands still meanwhile
        if ([(id<MTLSharedEvent>)event waitUntilSignaledValue:value timeoutMS:1000u * seconds]) {
            return nil;
        }
        NSString *text = [NSString stringWithFormat:@"an event did not reach %llu in %u s", value, seconds];
        if (BroadcomV3D71IsWindowServer()) {
            [device say:[text stringByAppendingString:@": the command buffer goes on"]];
            return nil;
        }
        [device say:[text stringByAppendingString:@": the command buffer ends"]];
        return [NSError errorWithDomain:MTLCommandBufferErrorDomain code:MTLCommandBufferErrorTimeout userInfo:@{NSLocalizedDescriptionKey : text}];
    }];
    job.notEarly = kBroadcomV3D71HasEvent;
    [self add:job of:NSMakeRange([self endedEncoders], 0)];
}

/// How many encoders have ended, if the program wants to know what became of each: Metal's base class keeps a list for its error then, to
/// which an encoder comes as it ends, and has no method for it. Else 0.
- (NSUInteger)endedEncoders
{
    if (self.errorOptions == MTLCommandBufferErrorOptionNone) {
        return 0;
    }
    static Ivar list;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        list = class_getInstanceVariable([_MTLCommandBuffer class], "_encoderInfos");
    });
    return list == NULL ? 0 : [(NSArray *)object_getIvar(self, list) count];
}

- (void)endsWithParts:(NSUInteger)parts
{
    _parts = parts;
}

/// The encoder that ends now, and with the whole of a parallel pass its parts before it and the parallel encoder after it
- (NSRange)endingEncoders
{
    const NSUInteger ended = [self endedEncoders], parts = MIN(_parts, ended);
    const NSRange ending = _parts != 0 ? NSMakeRange(ended - parts, parts + 2) : NSMakeRange(ended, 1);
    _parts = 0;
    if (_faulted != nil && [_faulted indexGreaterThanOrEqualToIndex:ending.location] != NSNotFound) {
        [_faulted addIndexesInRange:ending]; // one of the parts lacks something: which one is not known, as they end in any order
    }
    return ending;
}

/// These jobs failed. (Of several passes that were drawn as one nobody knows whose draw it was)
- (void)stopsAfter:(NSArray<BroadcomV3D71Job *> *)jobs
{
    for (BroadcomV3D71Job *job in jobs) {
        _stopped = _stopped == NSNotFound ? NSMaxRange(job.encoders) : MAX(_stopped, NSMaxRange(job.encoders));
        [self faulted:job.encoders];
    }
}

- (void)faulted:(NSRange)encoders
{
    _faulted = _faulted ?: [NSMutableIndexSet indexSet];
    [_faulted addIndexesInRange:encoders];
}

/// What there is no job for: said in the log, and in the buffer's error, of which WindowServer is not told
- (void)leavesOut:(NSString *)what
{
    [(BroadcomV3D71Device *)self.device say:[@"not written: " stringByAppendingString:what]];
    if (!BroadcomV3D71IsWindowServer()) {
        [self lacks:[NSString stringWithFormat:@"The driver does not have %@.", what]];
    }
}

- (void)add:(BroadcomV3D71Job *)job orFailure:(NSError *)failure
{
    const NSRange ending = [self endingEncoders];
    if (job != nil) {
        [self add:job of:ending];
    } else if (_failure == nil) {
        _failure = failure;
        _stopped = 0; // the encoders before it do not run either
        [self faulted:ending];
    }
}

- (void)addDispatch:(BroadcomV3D71Job *)job
{
    _dispatches = _dispatches ?: [NSMutableIndexSet indexSet];
    [_dispatches addIndex:_jobs.count];
    [self add:job orFailure:nil];
}

- (void)addInside:(BroadcomV3D71Job *)job
{
    _dispatches = _dispatches ?: [NSMutableIndexSet indexSet];
    [_dispatches addIndex:_jobs.count];
    [self add:job of:NSMakeRange([self endedEncoders], 1)];
}

/// Whether the program's memory is a surface's, by its address: other programs may write it at any time, and look at it as soon as they are told
- (BOOL)othersSee:(BroadcomV3D71Memory *)memory
{
    return [((BroadcomV3D71Device *)self.device).copies hasSurfaceWithBytes:memory.contents length:memory.length];
}

- (void)flush:(BroadcomV3D71Memory *)memory
{
    if (memory.programs && (![_flushed containsObject:memory] || [self othersSee:memory])) {
        [memory syncWritten:YES];
        _flushed = _flushed ?: [NSMutableSet set];
        [_flushed addObject:memory];
    }
}

- (void)owesFlushOf:(BroadcomV3D71Memory *)memory
{
    if (memory.programs && [self othersSee:memory]) {
        [memory syncWritten:YES]; // now: they are told next
    } else if (memory.programs) {
        _owed = _owed ?: [NSMutableSet set];
        [_owed addObject:memory];
    }
}

- (void)settles:(BOOL)writes
{
    BROADCOMV3D71_PACE(Flushes);
    for (BroadcomV3D71Memory *memory in _owed) {
        [memory syncWritten:YES];
    }
    [_owed removeAllObjects];
    if (writes) {
        [_flushed removeAllObjects];
    }
}

- (void)add:(BroadcomV3D71Job *)job of:(NSRange)encoders
{
    if (_jobs == nil) {
        _jobs = [NSMutableArray new];
    }
    job.encoders = encoders;
    if (_tells && job.told == nil) {
        job.told = [BroadcomV3D71ToldJob new];
    }
    [_jobs addObject:job];
}

/// Metal's base class asks this for its error (MTLCommandBufferEncoderInfoErrorKey), with one object for each encoder in the order of their
/// ending: what became of it.
- (void)getDriverEncoderInfoData:(NSArray *)infos
{
    NSUInteger i = 0;
    for (_MTLCommandBufferEncoderInfo *info in infos) {
        info.errorState = [_faulted containsIndex:i] ? MTLCommandEncoderErrorStateFaulted
            : i >= _stopped ? MTLCommandEncoderErrorStatePending : MTLCommandEncoderErrorStateCompleted;
        i++;
    }
}

- (void)drawsInto:(const struct Pass *)pass of:(MTLRenderPassDescriptor *)descriptor
{
    for (uint32_t i = 0; i < pass->targets && [BroadcomV3D71Together isOn]; i++) {
        const struct Colour *c = &pass->colours[i];
        if (c->target != NULL && c->loads && c->stores && !c->isAlpha && !c->isData) {
            BroadcomV3D71Texture *texture = (BroadcomV3D71Texture *)descriptor.colorAttachments[i].texture; // which the job keeps
            const struct BroadcomV3D71Place *const drawn = _drawn.bytes;
            BOOL known = NO;
            for (NSUInteger k = 0; k < _drawn.length / sizeof(*drawn); k++) {
                known |= drawn[k].texture == texture;
            }
            if (!known) {
                const struct BroadcomV3D71Place place = BroadcomV3D71PlaceOf(texture);
                _drawn = _drawn ?: [NSMutableData data];
                [_drawn appendBytes:&place length:sizeof(place)];
            }
        }
    }
}

- (BOOL)hasDrawnOneOf:(NSArray<BroadcomV3D71Texture *> *)textures from:(NSUInteger)first
{
    const struct BroadcomV3D71Place *const drawn = _drawn.bytes;
    const NSUInteger count = _drawn.length / sizeof(*drawn);
    for (NSUInteger i = first; i < textures.count; i++) {
        if (textures[i].notesWhatItLacks) {
            return YES;
        }
        const struct BroadcomV3D71Place place = count != 0 ? BroadcomV3D71PlaceOf(textures[i]) : (struct BroadcomV3D71Place){0};
        for (NSUInteger k = 0; k < count; k++) {
            if (BroadcomV3D71PlacesMeet(&place, &drawn[k])) {
                return YES;
            }
        }
    }
    return NO;
}

- (void)addJump:(BroadcomV3D71Jump *)jump
{
    BroadcomV3D71Job *job = [BroadcomV3D71Job jobWithBlock:^NSError * {
        return nil;
    }];
    job.jump = jump;
    job.resources = jump->buffer != nil ? @[jump->buffer] : @[];
    [self add:job of:NSMakeRange([self endedEncoders], 0)];
}

- (NSUInteger)nextJob
{
    return _jobs.count;
}

- (void)useResidencySet:(id<MTLResidencySet>)set
{
    if (set != nil) {
        [self useResidencySets:&set count:1];
    }
}

- (void)useResidencySets:(const id<MTLResidencySet> __unsafe_unretained[])sets count:(NSUInteger)count
{
    _sets = _sets ?: [NSMutableArray array];
    for (NSUInteger i = 0; i < count; i++) {
        [_sets addObject:sets[i]];
    }
}

- (BroadcomV3D71CommandBuffer *)paceCommits
{
    if (_paced.run == 0) {
        return nil;
    }
    BroadcomV3D71PaceCommits(&_paced, _jobs, YES);
    return self;
}

- (void)paceReturns
{
    BroadcomV3D71PaceReturns(&_paced);
}

- (void)paceAsks:(NSUInteger)count
{
    if (__builtin_expect(_paced.picture != 0 || _paced.other != 0, 0)) {
        const uint64_t began = mach_absolute_time();
        // Only the display's driver knows which surfaces are its own, and is not asked here: the name and the size stand for that
        const enum BroadcomV3D71NotEarly why = [self whyNotEarly:count shows:^BOOL(BroadcomV3D71Texture *texture) {
            return BroadcomV3D71PaceLooksShown(texture);
        }];
        BroadcomV3D71PaceAsked(&_paced, why, began);
    }
}

- (const struct BroadcomV3D71PaceNote *)paced
{
    return _paced.picture != 0 ? &_paced : NULL;
}

// It may run long after the commit: Metal hands the driver the buffers of a queue one after the other, and this one gets the next when the one before has run. Metal attaches the queue's sets
// to a buffer when that is committed, and they stay attached if the queue loses them. What is taken out of a set by the time the buffer runs still counts, which is more than Metal promises, and what comes into one
// counts from then on (-looksAtSets). And who looks for a surface that is not in use must not find one of this buffer's.
- (void)noteCommit
{
    if (_paced.run != 0) { // (of one that came in another way than by a commit in BroadcomV3D71Graph.m)
        BroadcomV3D71PaceCommits(&_paced, _jobs, NO);
    }
    if (!_took) {
        NSArray *const ofQueue = [(BroadcomV3D71CommandQueue *)self.commandQueue residencySets];
        _attached = ofQueue.count + _sets.count != 0 ? [ofQueue ?: @[] arrayByAddingObjectsFromArray:_sets ?: @[]] : nil;
        _took = YES;
        [self looksAtSets];
        [self holdSurfaces];
    }
}

- (enum BroadcomV3D71NotEarly)whyNotEarly:(NSUInteger)count shows:(BOOL (^)(BroadcomV3D71Texture *))shows
{
    if (count != 1) {
        return kBroadcomV3D71NotAlone;
    }
    enum BroadcomV3D71NotEarly why = _failure != nil ? kBroadcomV3D71NotDraws : _atScheduling != nil ? kBroadcomV3D71HasEvent : self.hasResidencySets ? kBroadcomV3D71HasSet
        : _ends != nil ? kBroadcomV3D71HasSample : kBroadcomV3D71NotEarlies;
    BOOL shown = NO;
    for (BroadcomV3D71Job *job in _jobs) {
        if (job.attachments == nil) {
            why = MIN(why, job.notEarly != 0 ? job.notEarly : kBroadcomV3D71NotDraws);
            continue;
        }
        // (one with a list of commands is both, and it is the list that is told)
        why = MIN(why, job.makesDrawsLate ? kBroadcomV3D71NotReady : [job onlyDraws] ? kBroadcomV3D71NotEarlies : kBroadcomV3D71NotDraws);
        for (BroadcomV3D71Texture *texture in job.targets) {
            if (shows(texture)) {
                shown = YES;
            } else if (texture.iosurface != NULL || texture.buffer != nil || texture.memory.programs) {
                why = MIN(why, kBroadcomV3D71NotOurs);
            }
        }
        for (id resource in job.resources) {
            BroadcomV3D71Buffer *const buffer = [resource isKindOfClass:[BroadcomV3D71Buffer class]] ? resource : nil;
            if (buffer.iosurface != NULL || (buffer.memory.programs && [self othersSee:buffer.memory])) {
                why = MIN(why, kBroadcomV3D71OverSurface);
            }
        }
        for (BroadcomV3D71Texture *texture in job.sampled) {
            if (texture.sampledInPlace) {
                why = MIN(why, kBroadcomV3D71InPlace);
            } else if (texture.iosurface != NULL && texture.notesWhatItLacks && !shows(texture) && !texture.copyIsCurrent) {
                why = MIN(why, kBroadcomV3D71LacksTiles);
            }
        }
    }
    why = shown ? why : MIN(why, kBroadcomV3D71NotShown);
    return why == kBroadcomV3D71NotEarlies ? kBroadcomV3D71Early : why;
}

/// After the commit: what the sets name now comes to what they have named since. Before each job, as one may have waited for an event meanwhile: cheap if no set was committed again
- (void)looksAtSets
{
    BOOL same = _lists != nil;
    NSMutableArray<NSArray *> *lists = nil;
    for (NSUInteger i = 0; i < _attached.count; i++) {
        NSArray *const its = [_attached[i] isKindOfClass:[BroadcomV3D71ResidencySet class]] ? [(BroadcomV3D71ResidencySet *)_attached[i] programsBuffers] ?: @[] : @[]; // a new one for each commit of the set
        lists = lists ?: [NSMutableArray array];
        [lists addObject:its];
        same = same && _lists[i] == its;
    }
    if (same || lists == nil) {
        return;
    }
    _lists = lists;
    NSMutableSet<BroadcomV3D71Memory *> *memory = nil;
    for (NSArray<BroadcomV3D71Buffer *> *its in lists) {
        if (its.count != 0) {
            _named = _named ?: [NSMutableOrderedSet orderedSet];
            [_named addObjectsFromArray:its];
        }
    }
    for (BroadcomV3D71Buffer *buffer in _named) {
        memory = memory ?: [NSMutableSet set];
        [memory addObject:buffer.memory];
    }
    _namedMemory = memory;
}

- (BOOL)hasResidencySets
{
    return _took ? _attached != nil : _sets.count != 0 || [(BroadcomV3D71CommandQueue *)self.commandQueue residencySets].count != 0;
}

- (NSArray<BroadcomV3D71Buffer *> *)buffersOfSets
{
    if (_took) {
        [self looksAtSets];
        return _named.array;
    }
    NSMutableArray<BroadcomV3D71Buffer *> *all = nil;
    for (NSArray *sets in @[[(BroadcomV3D71CommandQueue *)self.commandQueue residencySets] ?: @[], _sets ?: @[]]) {
        for (id set in sets) {
            NSArray<BroadcomV3D71Buffer *> *const its = [set isKindOfClass:[BroadcomV3D71ResidencySet class]] ? [(BroadcomV3D71ResidencySet *)set programsBuffers] : nil;
            if (its.count != 0) {
                all = all ?: [NSMutableArray array];
                [all addObjectsFromArray:its];
            }
        }
    }
    return all;
}

/// Out of memory is an error of its own, which programs look for
static MTLCommandBufferError codeOf(NSString *why)
{
    return [why containsString:@"no memory"] ? MTLCommandBufferErrorOutOfMemory : MTLCommandBufferErrorInvalidResource;
}

- (void)lacks:(NSString *)why
{
    [self lacks:why code:codeOf(why)];
}

- (void)lacks:(NSString *)why code:(MTLCommandBufferError)code
{
    @synchronized(_guard) { // the encoders of a parallel encoder are used by several threads
        [self faulted:_runs ? _running : NSMakeRange([self endedEncoders], 1)];
        [self lacksEncoder:why code:code];
    }
}

- (void)misses:(NSString *)why
{
    BroadcomV3D71Failed(kBroadcomV3D71FailedDraws);
    if (!BroadcomV3D71IsWindowServer()) {
        [self lacks:why];
        return;
    }
    @synchronized(_guard) {
        _missing = _missing ?: [NSError errorWithDomain:MTLCommandBufferErrorDomain code:codeOf(why) userInfo:@{NSLocalizedDescriptionKey : why}];
    }
}

- (NSError *)missing
{
    @synchronized(_guard) {
        return _missing;
    }
}

- (BOOL)drewDisplay
{
    return _drewDisplay;
}

- (void)lacksEncoder:(NSString *)why
{
    [self lacksEncoder:why code:codeOf(why)];
}

- (void)lacksEncoder:(NSString *)why code:(MTLCommandBufferError)code
{
    BroadcomV3D71GraphLacks(self, why);
    @synchronized(_guard) {
        _lacking = _lacking ?: [NSError errorWithDomain:MTLCommandBufferErrorDomain code:code
                                               userInfo:@{NSLocalizedDescriptionKey : why}];
    }
}

- (NSArray<BroadcomV3D71Job *> *)jobs
{
    return [_jobs copy] ?: @[];
}

- (void)holdSurfaces
{
    NSMutableSet *surfaces = nil;
    for (BroadcomV3D71Job *job in _jobs) {
        // (what a function finds by an argument buffer is among those that it samples, and not always among its resources)
        for (id resource in job.sampled.count != 0 ? [job.resources arrayByAddingObjectsFromArray:job.sampled] ?: job.sampled : job.resources) {
            IOSurfaceRef surface = NULL;
            if ([resource isKindOfClass:[BroadcomV3D71Texture class]]) {
                BroadcomV3D71Texture *texture = resource;
                surface = texture.iosurface ?: [(BroadcomV3D71Buffer *)texture.buffer iosurface];
            } else if ([resource isKindOfClass:[BroadcomV3D71Buffer class]]) {
                surface = [(BroadcomV3D71Buffer *)resource iosurface];
            }
            if (surface != NULL && ![surfaces containsObject:(__bridge id)surface]) {
                surfaces = surfaces ?: [NSMutableSet set];
                [surfaces addObject:(__bridge id)surface];
                IOSurfaceIncrementUseCount(surface);
            }
        }
    }
    _surfaces = surfaces;
}

- (void)sayScheduled
{
    NSArray<void (^)(void)> *before = _atScheduling;
    _atScheduling = nil;
    for (void (^signal)(void) in before) {
        signal();
    }
    void (^scheduled)(void) = _scheduled;
    _scheduled = nil;
    if (scheduled != nil) {
        scheduled();
    }
}

/// The memory of the program's own that only residency sets name, the queue's and this buffer's, now that a job of it runs: a function may come there by a pointer that
/// it read, and no encoder knows. Nil, as in most programs: there is none.
- (NSSet<BroadcomV3D71Memory *> *)memoryOfSets
{
    [self looksAtSets];
    return _namedMemory;
}

/// How long the loops of a buffer may go on, in nanoseconds: a condition that nothing changes would hold up the thread that commits for ever.
/// V3DLOOPS, for tools: other seconds than 60
static uint64_t longestLoops(void)
{
    static uint64_t most;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *seconds = getenv("V3DLOOPS");
        most = (seconds != NULL ? strtoull(seconds, NULL, 0) : 60) * NSEC_PER_SEC;
    });
    return most;
}

/// One job, and what is to be done before and after each. `named`: the memory of the residency sets
- (NSError *)runs:(BroadcomV3D71Job *)job named:(NSSet<BroadcomV3D71Memory *> *)named dispatches:(BOOL)dispatches
{
    for (BroadcomV3D71Memory *memory in named) {
        [self flush:memory]; // what the CPU has written, and nothing of it left that could come over what the GPU writes
    }
    _running = job.encoders;
    _runs = YES;
    BroadcomV3D71ToldJob *const told = _tells ? job.told : nil;
    struct BroadcomV3D71ToldCalls *const toldBefore = BroadcomV3D71ToldNow(); // (a program can commit in a block that is called here)
    if (told != nil) {
        told->calls = (struct BroadcomV3D71ToldCalls){0};
        told->began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        BroadcomV3D71TellsNow(&told->calls);
    }
    NSError *failed = [job run];
    if (BroadcomV3D71IsWindowServer() && !_drewDisplay) {
        for (id texture in job.written) {
            _drewDisplay |= [texture isKindOfClass:[BroadcomV3D71Texture class]] && [(BroadcomV3D71Texture *)texture isOfDisplay];
        }
    }
    if (told != nil) {
        BroadcomV3D71TellsNow(toldBefore);
        told->ended = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        told->failed = failed != nil;
    }
    for (BroadcomV3D71Memory *memory in named) {
        [self owesFlushOf:memory]; // nor anything old that the CPU could read
    }
    if (!dispatches) {
        [self settles:YES];
    }
    BroadcomV3D71GivesBack((BroadcomV3D71Device *)self.device, kBroadcomV3D71GiveBackAfterJobs);
    return failed;
}

- (NSError *)runWithScheduled:(void (^)(void))scheduled
{
    const uint64_t committed = _tells ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) : 0;
    [self takeLastTimes];
    _scheduled = scheduled;
    NSError *error = _failure;
    // For tools on a Mac, where the first job fails for want of a GPU: with V3DLISTS each job still writes what it would tell one
    const BOOL all = BroadcomV3D71ListsFolder() != NULL;
    uint64_t looping = 0; // since when
    // Passes that can be drawn together. (Not where a function may read by a pointer what no encoder knows of)
    BroadcomV3D71Together *const together = self.hasResidencySets ? nil : [[BroadcomV3D71Together alloc] initWithJobs:_jobs tells:_tells run:^NSError *(BroadcomV3D71Job *job) {
        return [self runs:job named:nil dispatches:NO];
    } fault:^(NSArray<BroadcomV3D71Job *> *jobs) {
        [self stopsAfter:jobs];
    }];
    if (self.hasResidencySets) {
        [BroadcomV3D71Together leavesAlone:_jobs];
    }
    for (NSUInteger next = 0; next < _jobs.count;) {
        const BOOL dispatches = [_dispatches containsIndex:next];
        BroadcomV3D71Job *job = _jobs[next++];
        if (error != nil && !all && !job.always) {
            continue;
        }
        if (!dispatches) {
            [self settles:YES]; // whatever it is, it may look at memory and write it
        }
        if (job.jump != nil) {
            // after a failure (V3DLISTS) each job once, whatever the buffers hold
            const NSUInteger to = error == nil ? [job.jump after:next error:&error] : next;
            if (to < next) {
                const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
                looping = looping != 0 ? looping : now;
                if (now - looping > longestLoops()) {
                    error = [NSError errorWithDomain:MTLCommandBufferErrorDomain code:MTLCommandBufferErrorTimeout
                                            userInfo:@{NSLocalizedDescriptionKey : @"A loop of a command buffer did not end."}];
                    continue;
                }
            }
            next = to;
            continue;
        }
        if (together != nil && error == nil && !dispatches && job.attachments != nil) {
            next = [together runsFrom:next - 1 error:&error];
            continue;
        }
        NSError *failed = [self runs:job named:[self memoryOfSets] dispatches:dispatches];
        if (error == nil && failed != nil) {
            [self stopsAfter:@[job]];
        }
        error = error ?: failed;
    }
    [self settles:YES]; // before the program is told anything
    [together ends];
    if (_tells) {
        BroadcomV3D71TellPicture((BroadcomV3D71Device *)self.device, _jobs, together.lines, _made, committed); // while the program may not write yet what the draws are made of
    }
    [self sayScheduled];
    // before the program is told that the buffer is done: it may look for a free surface then
    for (id surface in _surfaces) {
        IOSurfaceDecrementUseCount((__bridge IOSurfaceRef)surface);
    }
    _surfaces = nil;
    // what the jobs kept goes with them
    _jobs = nil;
    _lines = nil;
    _sets = nil;
    _attached = _lists = nil;
    _named = nil;
    _namedMemory = nil;
    BroadcomV3D71GivesBack((BroadcomV3D71Device *)self.device, kBroadcomV3D71GiveBackAfterBuffers);
    return BroadcomV3D71GraphRan(self, error ?: _lacking);
}

@end

#pragma clang diagnostic pop

unsigned BroadcomV3D71NextJobOrder(void)
{
    static _Atomic unsigned order;
    return atomic_fetch_add(&order, 1);
}
