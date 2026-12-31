// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Pace.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71Pace.h"
#import "BroadcomV3D71Device.h"
#import "BroadcomV3D71RenderPass.h"
#import "BroadcomV3D71Texture.h"
#import "BroadcomV3D71Told.h"
#import <os/lock.h>
#import <pthread.h>
#import <unistd.h>

enum { kPictures = 512, kOthers = 512, kSecondsAtMost = 120, kInFlightMicroseconds = 200000, kLineLetters = 840 };

enum { kNotAsked = UINT8_MAX }; // whether a commit can return early

/// Memory that a thread gave back to the kext, in ticks
struct Given {
    uint32_t times;
    uint64_t all, longest;
};

/// Times in ticks, 0: there was none
struct Picture {
    uint32_t number;                            // 0: nothing is here
    uint64_t made, committed, firstBegan, lastEnded, ran, returned, firstCall;
    uint64_t before, since;                     // ticks of our calls before it was made, and from there to its commit
    BOOL elsewhere;                             // another thread committed it: `since` is not known
    BOOL returns;                               // its return will be told
    uint8_t notEarly;                           // enum BroadcomV3D71NotEarly
    uint64_t asking;                            // ticks that finding this out took, which lie between the commit and the first job
    uint64_t thread;                            // that committed it. 0: the program's main thread
    struct Given given;                         // since the picture before, by this thread
    uint32_t sorting, drawing, jobs, passes, draws, surface;
    uint32_t late, cached;                      // passes that were not final at the commit, and those with a buffer in the program's own memory that the CPU caches
    uint64_t counting;                          // what finding out these two took, which lies between the commit and the first job
    uint32_t longest;                           // call beyond the GPU's own time, in microseconds
    BOOL split;                                 // the two below are known
    struct BroadcomV3D71PaceSums all, last;     // between the jobs; and of that from the end of the job before the last one on
};

/// A command buffer that is no picture
struct Other {
    uint32_t number, jobs;
    uint64_t committed, returned, thread;
    uint8_t notEarly;
    BOOL returns, touches;                      // `touches`: a job works with a surface that has the name of the display's
};

_Atomic uint32_t BroadcomV3D71PaceRun;

static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;
static struct Picture gRing[kPictures], gCopy[kPictures]; // memory that costs nothing before somebody asks. The copy is the log thread's alone
static uint32_t gLast;                          // the last run that began
static struct Other gOthers[kOthers], gOthersCopy[kOthers]; // likewise
static uint32_t gCount, gOtherCount;            // its pictures, and the others
static _Atomic uint64_t gLargest;               // pixels of the largest surface that they drew into
static uint64_t gBegan, gEnded;
static uint32_t gPart;                          // nanoseconds that a part takes which does nothing
static BOOL gWaits;                             // it ended, and is not copied out of the ring yet
static BroadcomV3D71Device *gDevice;

/// Of this thread
static _Thread_local struct {
    uint32_t run, depth;
    uint64_t began;                             // the outermost call that goes on
    uint64_t sum;                               // of all in this run. It only grows: pictures may overlap, one made before the other's commit
    uint64_t first, mark;                       // since the last picture's commit returned: the first call, and the sum then
    struct Given given;                         // and the memory that went back
} gCalls;

/// The sum up to a moment, which may be in the middle of a call
static uint64_t sumAt(uint64_t moment)
{
    return gCalls.sum + (gCalls.depth != 0 ? moment - gCalls.began : 0);
}

static uint64_t microseconds(uint64_t ticks)
{
    static mach_timebase_info_data_t base;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        mach_timebase_info(&base);
    });
    return ticks * base.numer / base.denom / 1000;
}

void BroadcomV3D71PaceCallBegins(uint32_t run)
{
    const uint64_t now = mach_absolute_time();
    if (gCalls.run != run) { // the first of this run. (One that goes on from the run before counts from here)
        gCalls.run = run;
        gCalls.sum = gCalls.mark = 0;
        gCalls.first = gCalls.depth != 0 ? now : 0;
        gCalls.began = now;
        gCalls.given = (struct Given){0};
    }
    if (gCalls.depth++ == 0) {
        gCalls.began = now;
        gCalls.first = gCalls.first ?: now;
    }
}

void BroadcomV3D71PaceCallEnds(void)
{
    if (--gCalls.depth == 0) {
        gCalls.sum += mach_absolute_time() - gCalls.began;
    }
}

void BroadcomV3D71PaceGaveBack(uint64_t began)
{
    const uint64_t took = mach_absolute_time() - began;
    if (gCalls.run == atomic_load_explicit(&BroadcomV3D71PaceRun, memory_order_relaxed)) {
        gCalls.given.times++;
        gCalls.given.all += took;
        gCalls.given.longest = MAX(gCalls.given.longest, took);
    }
}

void BroadcomV3D71PaceMade(struct BroadcomV3D71PaceNote *note, uint32_t run)
{
    // The queue's method, which is a call of ours itself, began to make it. Inside of another call, a handler of a commit's for one, it is now
    const BOOL alone = gCalls.run == run && gCalls.depth == 1;
    note->run = run;
    note->made = alone ? gCalls.began : mach_absolute_time();
    pthread_threadid_np(NULL, &note->thread); // (an address would be the next thread's when this one has ended)
    if (gCalls.run == run) {
        note->sum = sumAt(note->made);
        note->before = note->sum - gCalls.mark;
        note->firstCall = gCalls.first < note->made ? gCalls.first : 0;
    }
}

#pragma mark Between the jobs

static _Thread_local struct BroadcomV3D71PaceSplit *gSplit; // of the picture that this thread runs, or NULL

struct BroadcomV3D71PaceSplit *BroadcomV3D71PaceSplits(struct BroadcomV3D71PaceSplit *split)
{
    struct BroadcomV3D71PaceSplit *const before = gSplit;
    gSplit = split;
    return before;
}

/// What went by until now is the time of the part that was at work
static void charges(struct BroadcomV3D71PaceSplit *s, uint64_t now)
{
    s->now.of[s->part] += now - s->since;
    s->since = now;
}

/// 0: this thread runs no picture. Else 1 more than the part that goes on after this one
uint32_t BroadcomV3D71PacePartBegins(uint32_t part)
{
    struct BroadcomV3D71PaceSplit *const s = gSplit;
    if (s == NULL) {
        return 0;
    }
    const uint32_t before = s->part;
    if (s->since != 0) {
        charges(s, mach_absolute_time());
        s->now.of[kPaceStretches]++;
    }
    s->part = part;
    return before + 1;
}

/// Also when nobody asks any more: the part before goes on in any case
void BroadcomV3D71PacePartEnds(uint32_t before)
{
    struct BroadcomV3D71PaceSplit *const s = gSplit;
    if (s->since != 0) {
        charges(s, mach_absolute_time());
    }
    s->part = before - 1;
}

void BroadcomV3D71PaceJob(uint64_t asked, uint64_t ended, uint32_t gpu, BOOL timed)
{
    struct BroadcomV3D71PaceSplit *const s = gSplit;
    if (s == NULL) {
        return;
    }
    s->since = s->since ?: asked; // the first: what was before it lies between no jobs
    charges(s, asked);
    s->now.of[kPaceCalls] += ended - asked;
    s->now.of[kPaceGPU] += gpu;
    s->now.of[kPaceUntimed] += !timed;
    const uint64_t took = microseconds(ended - asked);
    s->longest = MAX(s->longest, took - MIN(took, gpu));
    s->since = ended;
    s->done = s->now;
    s->within = s->part == kPaceCopies;
    if (!s->within) {
        s->before = s->top;
        s->top = s->now;
    }
}

void BroadcomV3D71PaceAdds(uint32_t which, uint64_t bytes)
{
    struct BroadcomV3D71PaceSplit *const s = gSplit;
    if (s == NULL || s->since == 0) {
        return;
    }
    if (which == kPaceCopiedBytes) {
        s->byUnit += bytes;
        return;
    }
    if (which == kPaceCopied) {
        bytes -= MIN(bytes, s->byUnit);
        s->byUnit = 0;
        if (bytes == 0) {
            return;
        }
    }
    s->now.of[which]++;
    if (which != kPaceListsMade) {
        s->now.of[which + 1] += bytes;
    }
}

#pragma mark A picture

/// The display's surface that the buffer draws into, or NULL; and how much it draws
static IOSurfaceRef displayOf(NSArray<BroadcomV3D71Job *> *jobs, uint32_t *passes, uint32_t *draws)
{
    IOSurfaceRef found = NULL;
    for (BroadcomV3D71Job *job in jobs) {
        MTLRenderPassDescriptor *const into = job.attachments;
        if (into == nil) {
            continue;
        }
        *passes += 1;
        *draws += job.draws;
        BroadcomV3D71Texture *const texture = found == NULL ? (BroadcomV3D71Texture *)into.colorAttachments[0].texture : nil;
        found = texture.isOfDisplay ? texture.iosurface : found;
    }
    return found;
}

static uint64_t pixelsOf(IOSurfaceRef surface)
{
    return (uint64_t)IOSurfaceGetWidth(surface) * IOSurfaceGetHeight(surface);
}

BOOL BroadcomV3D71PaceLooksShown(BroadcomV3D71Texture *texture)
{
    return texture.isOfDisplay && pixelsOf(texture.iosurface) >= atomic_load_explicit(&gLargest, memory_order_relaxed);
}

/// Whether a job draws into, samples or copies a surface that is named like the display's
static BOOL touchesDisplay(NSArray<BroadcomV3D71Job *> *jobs)
{
    for (BroadcomV3D71Job *job in jobs) {
        for (id resource in job.resources) {
            if ([resource isKindOfClass:[BroadcomV3D71Texture class]] && [(BroadcomV3D71Texture *)resource isOfDisplay]) {
                return YES;
            }
        }
    }
    return NO;
}

void BroadcomV3D71PaceCommits(struct BroadcomV3D71PaceNote *note, NSArray<BroadcomV3D71Job *> *jobs, BOOL returns)
{
    if (note->committed != 0) {
        return;
    }
    // (a commit of ours has begun a call; one that came in another way has not)
    note->committed = returns && gCalls.run == note->run && gCalls.depth == 1 ? gCalls.began : mach_absolute_time();
    struct Picture p = {.made = note->made, .committed = note->committed, .firstCall = note->firstCall, .before = note->before, .returns = returns};
    uint64_t thread;
    pthread_threadid_np(NULL, &thread);
    p.elsewhere = note->thread != thread || gCalls.run != note->run;
    p.since = p.elsewhere ? 0 : sumAt(note->committed) - note->sum;
    p.given = gCalls.given;
    p.thread = pthread_main_np() != 0 ? 0 : thread;
    p.notEarly = kNotAsked;
    const IOSurfaceRef surface = displayOf(jobs, &p.passes, &p.draws);
    if (surface == NULL) {
        struct Other o = {.jobs = (uint32_t)jobs.count, .committed = p.committed, .thread = p.thread, .notEarly = kNotAsked, .returns = returns, .touches = touchesDisplay(jobs)};
        os_unfair_lock_lock(&gLock);
        if (atomic_load_explicit(&BroadcomV3D71PaceRun, memory_order_relaxed) == note->run) {
            note->other = o.number = ++gOtherCount;
            gOthers[(o.number - 1) % kOthers] = o;
        }
        os_unfair_lock_unlock(&gLock);
        return;
    }
    p.surface = IOSurfaceGetID(surface);
    const uint64_t counts = mach_absolute_time(); // (now, as a job that has run has given back what this looks at)
    for (BroadcomV3D71Job *job in jobs) {
        p.late += job.attachments != nil && job.makesDrawsLate;
        p.cached += job.attachments != nil && job.keepsCachedMemory;
    }
    p.counting = mach_absolute_time() - counts;
    os_unfair_lock_lock(&gLock);
    if (atomic_load_explicit(&BroadcomV3D71PaceRun, memory_order_relaxed) == note->run) {
        note->picture = p.number = ++gCount;
        atomic_store_explicit(&gLargest, MAX(atomic_load_explicit(&gLargest, memory_order_relaxed), pixelsOf(surface)), memory_order_relaxed);
        gRing[(p.number - 1) % kPictures] = p;
    }
    os_unfair_lock_unlock(&gLock);
}

/// Where it stands, with the lock; NULL: later ones are there, or it is another run's
static struct Picture *pictureOf(const struct BroadcomV3D71PaceNote *note)
{
    struct Picture *const p = &gRing[(note->picture - 1) % kPictures];
    return note->run == gLast && p->number == note->picture ? p : NULL;
}

/// The same of one that is no picture
static struct Other *otherOf(const struct BroadcomV3D71PaceNote *note)
{
    struct Other *const o = note->other != 0 ? &gOthers[(note->other - 1) % kOthers] : NULL;
    return o != NULL && note->run == gLast && o->number == note->other ? o : NULL;
}

void BroadcomV3D71PaceAsked(const struct BroadcomV3D71PaceNote *note, uint8_t notEarly, uint64_t began)
{
    const uint64_t took = mach_absolute_time() - began;
    os_unfair_lock_lock(&gLock);
    struct Picture *const p = note->picture != 0 ? pictureOf(note) : NULL;
    struct Other *const o = otherOf(note);
    if (p != NULL) {
        p->notEarly = notEarly;
        p->asking = took;
    } else if (o != NULL) {
        o->notEarly = notEarly;
    }
    os_unfair_lock_unlock(&gLock);
}

void BroadcomV3D71PaceRan(const struct BroadcomV3D71PaceNote *note, const struct BroadcomV3D71PaceJobs *jobs, const struct BroadcomV3D71PaceSplit *split, uint64_t ended)
{
    if (note->picture == 0) {
        return;
    }
    // Of a picture in whose middle another thread ended the run the parts that began after that are not known
    const BOOL whole = atomic_load_explicit(&BroadcomV3D71PaceRun, memory_order_relaxed) == note->run;
    const struct BroadcomV3D71PaceSums *const job = split->within ? &split->top : &split->before; // up to the end of the job before the last
    os_unfair_lock_lock(&gLock);
    struct Picture *const p = pictureOf(note);
    if (p != NULL) {
        p->firstBegan = jobs->firstBegan;
        p->lastEnded = jobs->lastEnded;
        p->sorting = jobs->sorting;
        p->drawing = jobs->drawing;
        p->jobs = jobs->jobs;
        p->ran = ended;
        p->split = whole;
        p->longest = (uint32_t)MIN(split->longest, (uint64_t)UINT32_MAX);
        p->all = split->done;
        for (uint32_t i = 0; i < kPaceSums; i++) {
            p->last.of[i] = split->done.of[i] - job->of[i];
        }
    }
    os_unfair_lock_unlock(&gLock);
}

void BroadcomV3D71PaceReturns(const struct BroadcomV3D71PaceNote *note)
{
    const uint64_t now = mach_absolute_time();
    os_unfair_lock_lock(&gLock);
    struct Picture *const p = note->picture != 0 ? pictureOf(note) : NULL;
    struct Other *const o = otherOf(note);
    if (p != NULL) {
        p->returned = now;
    } else if (o != NULL) {
        o->returned = now;
    }
    os_unfair_lock_unlock(&gLock);
    if (note->picture != 0 && gCalls.run == note->run) { // from here on it is the next picture's time. The commit itself, which is a call that ends in a moment, belongs to neither
        gCalls.mark = sumAt(now);
        gCalls.first = gCalls.depth > 1 ? now : 0;
        gCalls.given = (struct Given){0};
    }
}

#pragma mark Beginning and end

/// The parts in microseconds and the numbers as they are, each with a comma before it
static void putSums(NSMutableString *text, const struct BroadcomV3D71PaceSums *sums)
{
    for (uint32_t i = 0; i < kPaceSums; i++) {
        [text appendFormat:@",%llu", i <= kPaceCalls ? microseconds(sums->of[i]) : sums->of[i]];
    }
}

/// On the log's thread: what was in the ring, in lines
static void tell(BroadcomV3D71Device *device)
{
    os_unfair_lock_lock(&gLock);
    const uint32_t others = gOtherCount, othersKept = MIN(others, (uint32_t)kOthers);
    const uint32_t count = gCount, run = gLast, kept = MIN(count, (uint32_t)kPictures), part = gPart;
    const uint64_t took = microseconds(gEnded) - microseconds(gBegan);
    memcpy(gCopy, gRing, sizeof(gCopy));
    memcpy(gOthersCopy, gOthers, sizeof(gOthersCopy));
    gWaits = NO;
    gDevice = nil;
    os_unfair_lock_unlock(&gLock);
    NSString *const head = [NSString stringWithFormat:@"v3dpicture pace %d.%u", getpid(), run];
    NSMutableString *line = [NSMutableString string];
    __block uint32_t check = 2166136261u; // FNV-1a over all pictures' texts, each with a space behind it
    __block unsigned lines = 0;
    void (^out)(void) = ^{
        [device note:[NSString stringWithFormat:@"%@ %03u %@", head, lines++, line]];
        [line setString:@""];
        usleep(2000); // the log throws away what comes too fast
    };
    void (^put)(NSString *) = ^(NSString *text) {
        for (const char *c = text.UTF8String; *c != 0; c++) {
            check = (check ^ (uint8_t)*c) * 16777619u;
        }
        if (line.length + text.length > kLineLetters) {
            out();
        }
        [line appendString:text];
    };
    uint32_t told = 0, othersTold = 0;
    for (uint32_t i = 0; i < kept; i++) {
        const struct Picture *const p = &gCopy[(count - kept + i) % kPictures];
        if (p->ran == 0 || p->notEarly == kNotAsked || (p->returns && p->returned == 0)) {
            continue; // it was on its way
        }
        const uint64_t made = microseconds(p->made);
        // the time from its making on; -1: there was none
        long long (^after)(uint64_t) = ^long long(uint64_t ticks) { return ticks == 0 ? -1 : (long long)(microseconds(ticks) - made); };
        NSMutableString *const text = [NSMutableString stringWithFormat:@"%u,%lld,%lld,%lld,%lld,%lld,%lld,%llu,%lld,%u,%u,%u,%u,%u,%u", (uint32_t)made, after(p->committed), after(p->firstBegan), after(p->lastEnded),
                                                                        after(p->ran), after(p->returned), p->firstCall == 0 ? -1 : (long long)(made - microseconds(p->firstCall)), microseconds(p->before),
                                                                        p->elsewhere ? -1 : (long long)microseconds(p->since), p->sorting, p->drawing, p->jobs, p->passes, p->draws, p->surface];
        [text appendFormat:@",%llu,%u,%llu", p->thread, p->notEarly, microseconds(p->asking)];
        if (p->elsewhere) { // who prepared it is not the one that was asked
            [text appendString:@",-1,-1,-1"];
        } else {
            [text appendFormat:@",%u,%llu,%llu", p->given.times, microseconds(p->given.all), microseconds(p->given.longest)];
        }
        if (p->split) { // else the picture ends here, as all of them did before there were parts
            [text appendFormat:@",%u,%u,%llu,%u", p->late, p->cached, microseconds(p->counting), p->longest];
            putSums(text, &p->all);
            putSums(text, &p->last);
        }
        [text appendString:@" "];
        put(text);
        told++;
    }
    for (uint32_t i = 0; i < othersKept; i++) {
        const struct Other *const o = &gOthersCopy[(others - othersKept + i) % kOthers];
        if (o->notEarly == kNotAsked || (o->returns && o->returned == 0)) {
            continue;
        }
        put([NSString stringWithFormat:@"c%u,%lld,%llu,%u,%d,%u ", (uint32_t)microseconds(o->committed), o->returned == 0 ? -1 : (long long)(microseconds(o->returned) - microseconds(o->committed)), o->thread,
                                       o->notEarly, o->touches, o->jobs]);
        othersTold++;
    }
    if (line.length != 0) {
        out();
    }
    [line appendFormat:@"END %u pictures of %u, %u not through, %u other commits of %u, in %llu ms, v3dperf=%d, %u ns a part, check %08x", told, count, kept - told, othersTold, others, took / 1000, BroadcomV3D71PerfWay(), part,
                       check];
    out();
}

static void stops(uint32_t run)
{
    os_unfair_lock_lock(&gLock);
    BroadcomV3D71Device *const device = gDevice;
    const BOOL ends = run != 0 && atomic_load_explicit(&BroadcomV3D71PaceRun, memory_order_relaxed) == run;
    if (ends) {
        atomic_store_explicit(&BroadcomV3D71PaceRun, 0, memory_order_relaxed);
        gWaits = YES;
        gEnded = mach_absolute_time();
    }
    os_unfair_lock_unlock(&gLock);
    if (ends) { // a little later: who stops it does so out of a commit, whose return is still to be noted
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kInFlightMicroseconds * (int64_t)NSEC_PER_USEC), BroadcomV3D71TellsOn(), ^{
            tell(device);
        });
    }
}

void BroadcomV3D71PaceStops(void)
{
    stops(atomic_load_explicit(&BroadcomV3D71PaceRun, memory_order_relaxed));
}

/// What the recorder itself takes for a part, in nanoseconds: of 1000 that do nothing, so they have what they touch in the nearest cache, and one between other work takes somewhat more
static uint32_t costOfPart(void)
{
    enum { kTimes = 1000 }; // as many as there are nanoseconds in a microsecond
    struct BroadcomV3D71PaceSplit none = {.since = mach_absolute_time()}, *const outer = BroadcomV3D71PaceSplits(&none);
    const uint64_t began = mach_absolute_time();
    for (int i = 0; i < kTimes; i++) {
        BroadcomV3D71PacePartEnds(BroadcomV3D71PacePartBegins(kPaceChooses));
    }
    const uint64_t took = mach_absolute_time() - began;
    BroadcomV3D71PaceSplits(outer);
    return (uint32_t)microseconds(took);
}

BOOL BroadcomV3D71PaceStarts(BroadcomV3D71Device *device)
{
    const uint32_t part = costOfPart();
    const char *const said = getenv("V3DPACEFOR");
    const int64_t seconds = said != NULL ? atoi(said) : kSecondsAtMost;
    os_unfair_lock_lock(&gLock);
    const BOOL waits = gWaits, starts = !waits && atomic_load_explicit(&BroadcomV3D71PaceRun, memory_order_relaxed) == 0;
    if (starts) {
        memset(gRing, 0, sizeof(gRing)); // which brings its pages, too, before the first picture
        memset(gOthers, 0, sizeof(gOthers));
        gCount = gOtherCount = 0;
        atomic_store_explicit(&gLargest, 0, memory_order_relaxed);
        gPart = part;
        gDevice = device;
        gBegan = mach_absolute_time();
        gLast++;
        atomic_store_explicit(&BroadcomV3D71PaceRun, gLast, memory_order_relaxed);
    }
    const uint32_t run = gLast;
    os_unfair_lock_unlock(&gLock);
    if (starts) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, seconds * (int64_t)NSEC_PER_SEC), BroadcomV3D71TellsOn(), ^{
            stops(run);
        });
    }
    return !waits;
}
