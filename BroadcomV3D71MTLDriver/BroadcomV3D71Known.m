// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#import "BroadcomV3D71Known.h"
#import "BroadcomV3D71Again.h"
#import "BroadcomV3D71Texture.h"
#import "BroadcomV3D71Compiler.h"
#import "BroadcomV3D71Device.h"
#import "BroadcomV3D71Memory.h"
#import <IOKit/IOKitLib.h>
#import <malloc/malloc.h>
#import <os/lock.h>
#import <stdatomic.h>
#import <sys/sysctl.h>

enum {
    // One kernel does all layers of a network, each with arguments of its own, so there are some
    kSets = 64,           // of arguments that one general program is watched with,
    kSetBytes = 65536,    // with no more bytes than these together
    kReady = 24,          // and second programs of it
    kAll = 128,           // second programs of a process,
    kAllBytes = 4 << 20,  // with no more memory than this together, the GPU's and the process's
    kMostBytes = 4096,    // of a set of arguments: more than that are data, not sizes
    kOften = 4,           // so many dispatches,
    kMuch = 50000,        // and so many microseconds of the GPU's, before a second program is made. Again after it had to go: four times as much each time
    kMuchMore = 32,       // and as many more for each of its instructions: a long program takes long to compile
    kMuchAside = 5000,    // and instead of that so many, if the general program puts values aside: such a kernel is compiled in many ways, 6 to 10 s on a Pi for 1,300 instructions (a convolution of 32 by 32 channels)
    kTooMany = 256,       // sets that went for others without one of them having come to that: the arguments change all the time, and nobody looks for
    kRest = 10,           // seconds
    kTried = 20000,       // microseconds that a second program ran, when it is compared with the general one
};

enum { kWatched, kCompiling, kMade, kUseless };

static os_unfair_lock allLock = OS_UNFAIR_LOCK_INIT;
static NSMutableArray<BroadcomV3D71KnownArguments *> *all; // that have a second program. Never locked before a set's own lock, only after
static uint64_t allBytes;
static _Atomic uint64_t made, used, thrown;
static _Atomic BOOL ends;

BOOL BroadcomV3D71KnowsArguments(void)
{
    static BOOL knows;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *said = getenv("V3DKNOWN");
        char arguments[1024] = "";
        size_t size = sizeof(arguments) - 1;
        knows = (said == NULL || strcmp(said, "0") != 0)
            && (sysctlbyname("kern.bootargs", arguments, &size, NULL, 0) != 0 || strstr(arguments, "v3dknown=0") == NULL);
    });
    return knows;
}

/// (and none is thrown away for being slower)
BOOL BroadcomV3D71KnowsAtOnce(void)
{
    static BOOL now;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ now = getenv("V3DKNOWNNOW") != NULL; });
    return now;
}

/// Two lines of work, each one after the other: beside, below all that a person waits for; and behind, below all else
static struct Makers {
    dispatch_queue_t queue;
    _Atomic int making; // now: 0 or 1
    _Atomic int asked;  // and with all that waits for its turn
} beside, behind;
static volatile bool stops; // for the compiler, which looks there now and then

static dispatch_queue_t queueOf(struct Makers *makers)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        beside.queue = dispatch_queue_create("BroadcomV3D71 known arguments", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
        behind.queue = dispatch_queue_create("BroadcomV3D71 long kernels", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_BACKGROUND, 0));
        // A process that ends takes the compiler's own things away: not while it works, but for 5 s at most. It gives up soon what it has begun. What is waited for is a block behind that work in its queue: so
        // macOS gives the queue the rank of whoever waits (tools/lends.sh). Asked again and again whether it is done, a thread of this queue's rank got a sixteenth of a processor when all were busy
        const pid_t own = getpid();
        atexit_b(^{
            if (getpid() != own) { // (a process that came of this one by fork() has no threads that work, and no queues)
                return;
            }
            atomic_store(&ends, YES);
            stops = true;
            struct Makers *const both[] = {&beside, &behind};
            const dispatch_time_t until = dispatch_time(DISPATCH_TIME_NOW, 5 * (int64_t)NSEC_PER_SEC);
            for (int k = 0; k < 2; k++) {
                if (atomic_load(&both[k]->making) > 0) {
                    const dispatch_block_t last = dispatch_block_create(0, ^{});
                    dispatch_async(both[k]->queue, last);
                    dispatch_block_wait(last, until);
                }
            }
        });
    });
    return makers->queue;
}

enum {
    kWork = 10000000,     // nanoseconds at a time,
    kRestMs = 40,         // and so many milliseconds of rest after them while somebody draws
    kLooks = 20000000,    // ns from one look at the kext's number to the next,
    kSame = 900000000,    // and none for so long after a new one: it says one once a second. The sooner that is seen, the better it is known how many of its jobs are our own
    kDraws = 20,          // jobs of others from one number to the next: a window that moves makes hundreds, a clock that goes on a few
    kStays = 2500000000,  // ns for which that is taken to go on
    kFirst = 1500000000,
};
static _Atomic uint64_t ownJobs;
static _Atomic int waits; // for what is made behind: then there is no rest

void BroadcomV3D71CountsOwnJob(void)
{
    atomic_fetch_add_explicit(&ownJobs, 1, memory_order_relaxed);
}

/// Of the one thread that works behind
static struct Resting {
    io_registry_entry_t service;
    uint64_t since, looked, drawnUntil, jobs, newAt;
    uint64_t own, ownBefore; // our jobs at the last look; and at the last one before the kext said `jobs`, so at most those
    BOOL knows;              // there has been a new number since the first look: what that counts from nobody knows
    int always; // milliseconds, by V3DRESTS, or -1
    uint32_t rested;
    BOOL blind; // at the last look the kext said no number
} resting = {.always = -1};

/// Whether others than this process have the GPU draw. Nobody says so, as in a sandbox that does not let it ask: then yes
static BOOL othersDraw(uint64_t now)
{
    if (resting.service == IO_OBJECT_NULL) {
        return NO; // (no kext: tools)
    }
    if (now - resting.looked >= kLooks && (now - resting.newAt >= kSame || now - resting.looked >= kStays)) {
        if (now - resting.looked >= kStays) { // the first look, or the first one for long: what was then says nothing, and until the next number this is careful
            resting.knows = NO;
            resting.jobs = UINT64_MAX;
            resting.drawnUntil = now + kFirst;
        }
        resting.looked = now;
        NSDictionary *const all = CFBridgingRelease(IORegistryEntryCreateCFProperty(resting.service, CFSTR("PerformanceStatistics"), kCFAllocatorDefault, 0));
        NSNumber *const said = [all isKindOfClass:NSDictionary.class] ? all[@"V3DJobs"] : nil;
        resting.blind = ![said isKindOfClass:NSNumber.class];
        if (resting.blind) {
            resting.drawnUntil = now + kStays;
        } else {
            const uint64_t jobs = said.unsignedLongLongValue, own = BroadcomV3D71IsWindowServer() ? 0 : atomic_load_explicit(&ownJobs, memory_order_relaxed); // (it is the one that is not to wait)
            if (resting.jobs == UINT64_MAX) {
                resting.jobs = jobs; // (said at any time before)
            } else if (jobs != resting.jobs) {
                // The kext counted some time between the last look and this one. So as many as this may be our own, and what is more is others': a program that computes does not rest for itself
                const uint64_t ours = own - resting.ownBefore;
                if (resting.knows && jobs - resting.jobs > ours + kDraws) {
                    resting.drawnUntil = now + kStays;
                }
                resting.jobs = jobs;
                resting.ownBefore = resting.own;
                resting.newAt = now;
                resting.knows = YES;
            }
            resting.own = own;
        }
    }
    return now < resting.drawnUntil;
}

static void breath(void)
{
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (now - resting.since < kWork) {
        return;
    }
    const int rest = resting.always >= 0 ? resting.always : othersDraw(now) ? kRestMs : 0;
    if (rest != 0 && !stops && atomic_load_explicit(&waits, memory_order_relaxed) == 0) {
        usleep((useconds_t)rest * 1000);
        resting.rested += (uint32_t)((clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - now) / 1000000);
    }
    resting.since = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

const char *BroadcomV3D71WhyItRested(void)
{
    return resting.always >= 0 ? "as V3DRESTS says" : resting.blind ? "as the kext does not say whether others draw" : "as others drew, or as that was not known yet";
}

uint32_t BroadcomV3D71HasRested(void)
{
    return resting.rested;
}

static void makes(struct Makers *makers, qos_class_t rank, dispatch_block_t work)
{
    atomic_fetch_add(&makers->asked, 1);
    const dispatch_block_t turn = ^{
        atomic_fetch_add(&makers->making, 1);
        if (!atomic_load(&ends)) {
            BroadcomV3D71StopsWith(&stops);
            resting.since = makers == &behind ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) : resting.since;
            BroadcomV3D71BreathesWith(makers == &behind ? breath : NULL);
            @autoreleasepool {
                work();
            }
            BroadcomV3D71BreathesWith(NULL);
            BroadcomV3D71StopsWith(NULL);
        }
        atomic_fetch_sub(&makers->making, 1);
        atomic_fetch_sub(&makers->asked, 1);
    };
    dispatch_async(queueOf(makers), rank == QOS_CLASS_UNSPECIFIED ? turn : dispatch_block_create_with_qos_class(DISPATCH_BLOCK_ENFORCE_QOS_CLASS, rank, 0, turn));
}

void BroadcomV3D71MakesBeside(dispatch_block_t work)
{
    makes(&beside, QOS_CLASS_UNSPECIFIED, work);
}

void BroadcomV3D71MakesBehind(io_registry_entry_t service, dispatch_block_t work)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *const said = getenv("V3DRESTS");
        resting.always = said != NULL ? atoi(said) : -1;
        resting.service = service; // (there is one kext, and it stays as long as the process; the device that said so may not)
        if (service != IO_OBJECT_NULL) {
            IOObjectRetain(service);
        }
    });
    makes(&behind, QOS_CLASS_UNSPECIFIED, work);
}

void BroadcomV3D71MakesBehindFirst(dispatch_block_t work)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{ makes(&behind, QOS_CLASS_UTILITY, work); });
}

void BroadcomV3D71WaitsForBehind(void)
{
    atomic_fetch_add(&waits, 1);
    do { // (a full program asks for the best one, which comes behind this block)
        const dispatch_block_t last = dispatch_block_create(0, ^{});
        dispatch_async(queueOf(&behind), last);
        dispatch_block_wait(last, DISPATCH_TIME_FOREVER);
    } while (atomic_load(&behind.asked) > 0 && !atomic_load(&ends));
    atomic_fetch_sub(&waits, 1);
}

@interface BroadcomV3D71KnownSets ()
- (BroadcomV3D71KernelProgram *)programFor:(BroadcomV3D71KnownArguments *)set never:(BOOL *)never __attribute__((objc_direct));
@end

@implementation BroadcomV3D71KnownArguments {
@public
    __weak BroadcomV3D71KnownSets *_sets;
    struct v3dc_known _pieces[V3DC_KNOWN];
    uint32_t _count;
    uint64_t _sum;                          // of all that is compared, to find it among many. Equal sums say nothing: isOf: does
    NSData *_bytes;                         // of all pieces, one after the other
    os_unfair_lock _lock;                   // of what follows
    int _state;
    BroadcomV3D71KernelProgram *_program;   // the second one, in the state kMade
    uint64_t _usedAt;                       // of the process's dispatches with a second program, which one was the last with this
    uint32_t _times, _gone;                 // dispatches; how often its program had to go, for others or as it seemed slower, without having paid for itself
    uint64_t _took[2], _threads[2];         // by the general program, by the second one
    BOOL _tried;
    uint32_t _instructions;                 // of the general program,
    BOOL _aside;                            // which puts values aside
    uint32_t _most[3];                      // the most threadgroups that a dispatch had so far, which the second program counts on
    BOOL _anyGroups;                        // it does not, after a dispatch had more than that
    struct BroadcomV3D71Again _again;       // there was no memory for the second program
}

- (BOOL)isOf:(const struct BroadcomV3D71Piece *)pieces count:(uint32_t)count __attribute__((objc_direct))
{
    if (count != _count) {
        return NO;
    }
    for (uint32_t i = 0; i < count; i++) {
        if (pieces[i].place != _pieces[i].buffer || pieces[i].length != _pieces[i].count || memcmp(pieces[i].bytes, _pieces[i].bytes, pieces[i].length) != 0) {
            return NO;
        }
    }
    return YES;
}

/// (with the lock held) What it had, for the caller to let go of without the lock
- (BroadcomV3D71KernelProgram *)becomes:(int)state __attribute__((objc_direct))
{
    BroadcomV3D71KernelProgram *program = _program;
    _program = nil;
    _state = state;
    _times = 0;
    memset(_took, 0, sizeof(_took));
    memset(_threads, 0, sizeof(_threads));
    _tried = NO;
    return program;
}

/// What a second program costs, in microseconds
- (uint64_t)cost __attribute__((objc_direct))
{
    return kMuch + _instructions * (uint64_t)(_aside ? kMuchAside : kMuchMore);
}

/// Microseconds of the GPU's before a second program is made
- (uint64_t)worth __attribute__((objc_direct))
{
    return [self cost] << 2 * MIN(_gone, 10u);
}

/// (with the lock held) Its program goes: becomes:. The next one is waited for four times as long, unless this one has paid for itself: then as at first. It has if the general one would have taken so much longer for
/// the same threads, and not if it was only run for long: one that is slower, or hardly faster, would be made again and again
- (BroadcomV3D71KernelProgram *)goes __attribute__((objc_direct))
{
    const double saved = (double)_took[0] / _threads[0] * _threads[1] - _took[1];
    BroadcomV3D71KernelProgram *had = [self becomes:kWatched];
    _gone = saved >= [self cost] ? 0 : _gone + 1;
    return had;
}

static uint64_t bytesOf(BroadcomV3D71KernelProgram *program)
{
    return program != nil ? program->code.length + malloc_size(program->kernel) : 0;
}

/// Among those of the process, and what goes for it
static void enter(BroadcomV3D71KnownArguments *set, BroadcomV3D71KernelProgram *program)
{
    const uint64_t bytes = bytesOf(program);
    os_unfair_lock_lock(&allLock);
    all = all ?: [NSMutableArray array];
    [all addObject:set];
    allBytes += bytes;
    os_unfair_lock_unlock(&allLock);
    for (;;) {
        BroadcomV3D71KnownArguments *oldest = nil;
        os_unfair_lock_lock(&allLock);
        if (all.count > kAll || allBytes > kAllBytes) {
            for (BroadcomV3D71KnownArguments *k in all) {
                oldest = k != set && (oldest == nil || k->_usedAt < oldest->_usedAt) ? k : oldest;
            }
            [all removeObjectIdenticalTo:oldest];
        }
        os_unfair_lock_unlock(&allLock);
        if (oldest == nil) {
            return; // there is room, or none but this one
        }
        os_unfair_lock_lock(&oldest->_lock);
        BroadcomV3D71KernelProgram *had = oldest->_state == kMade ? [oldest goes] : nil;
        os_unfair_lock_unlock(&oldest->_lock);
        if (had != nil) { // (else another thread has just taken it, and its bytes off)
            os_unfair_lock_lock(&allLock);
            allBytes -= bytesOf(had);
            os_unfair_lock_unlock(&allLock);
            atomic_fetch_add(&thrown, 1);
        }
    }
}

static void leave(BroadcomV3D71KnownArguments *set, BroadcomV3D71KernelProgram *program)
{
    os_unfair_lock_lock(&allLock);
    [all removeObjectIdenticalTo:set];
    allBytes -= bytesOf(program);
    os_unfair_lock_unlock(&allLock);
}

/// Its second program is made, in this thread
- (void)make __attribute__((objc_direct))
{
    BOOL never = NO;
    const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    BroadcomV3D71KernelProgram *program = [_sets programFor:self never:&never];
    if (program == nil) {
        os_unfair_lock_lock(&_lock);
        _state = kUseless;
        if (!never) {
            [self becomes:kWatched];
            BroadcomV3D71FailedForNow(&_again, kBroadcomV3D71FailedSeconds, began);
        }
        os_unfair_lock_unlock(&_lock);
        return;
    }
    atomic_fetch_add(&made, 1);
    os_unfair_lock_lock(&_lock);
    BroadcomV3D71IsThere(&_again, kBroadcomV3D71FailedSeconds);
    _usedAt = atomic_load(&used); // (before it is among the others, of which the oldest goes)
    _program = program;
    _state = kMade;
    os_unfair_lock_unlock(&_lock);
    enter(self, program);
}

- (void)ran:(uint64_t)threads microseconds:(uint32_t)microseconds second:(BOOL)second
{
    if (BroadcomV3D71KnowsAtOnce()) {
        return;
    }
    BOOL makes = NO;
    BroadcomV3D71KernelProgram *slower = nil;
    os_unfair_lock_lock(&_lock);
    _took[second] += microseconds;
    _threads[second] += threads;
    if (!second && _state == kWatched && _times >= kOften && _took[0] >= [self worth] && BroadcomV3D71TriesNow(&_again)) {
        _state = kCompiling;
        makes = YES;
    } else if (second && _state == kMade && !_tried && _took[1] >= kTried) {
        // By the clock: a program with fewer instructions may still be the slower one, with half as many threads at once. Or others were at the memory just then: so it may come again
        _tried = YES;
        if ((double)_took[1] * _threads[0] > (double)_took[0] * _threads[1] * 1.02) {
            slower = [self goes];
        }
    }
    os_unfair_lock_unlock(&_lock);
    if (slower != nil) {
        leave(self, slower);
        atomic_fetch_add(&thrown, 1);
    }
    if (makes) {
        BroadcomV3D71MakesBeside(^{ [self make]; });
    }
}

@end

@implementation BroadcomV3D71KnownSets {
    BroadcomV3D71Device *_device;
    id<MTLFunction> _function;
    struct v3dc_kernel_options _options;
    __weak BroadcomV3D71KernelProgram *_general;
    uint32_t _instructions;
    BOOL _aside;
    __weak id _keeper;
    os_unfair_lock _lock;                                // of what follows
    NSMutableArray<BroadcomV3D71KnownArguments *> *_all;
    uint32_t _went;                                      // for others, and none had a program
    uint64_t _newFrom;                                   // after too many of these: no new ones before that time,
    _Atomic uint64_t _looksFrom;                         // and if none has a program nobody looks. 0: all do
}

- (instancetype)initWithDevice:(BroadcomV3D71Device *)device function:(id<MTLFunction>)function options:(const struct v3dc_kernel_options *)options
                       general:(BroadcomV3D71KernelProgram *)general keeper:(id)keeper
{
    self = [super init];
    if (self != nil) {
        _device = device;
        _function = function;
        _options = *options;
        _general = general;
        _instructions = general->kernel->program.instructions;
        _aside = general->kernel->program.spill_bytes != 0;
        _keeper = keeper;
        _lock = OS_UNFAIR_LOCK_INIT;
        _all = [NSMutableArray array];
    }
    return self;
}

- (void)dealloc
{
    for (BroadcomV3D71KnownArguments *set in _all) {
        os_unfair_lock_lock(&set->_lock);
        BroadcomV3D71KernelProgram *had = set->_state == kMade ? [set becomes:kUseless] : nil;
        os_unfair_lock_unlock(&set->_lock);
        if (had != nil) {
            leave(set, had);
        }
    }
}

- (BroadcomV3D71KernelProgram *)programFor:(BroadcomV3D71KnownArguments *)set never:(BOOL *)never
{
    id keeper = _keeper; // has what the options point to
    BroadcomV3D71KernelProgram *general = _general;
    *never = keeper == nil || general == nil;
    if (*never) {
        return nil;
    }
    struct v3dc_kernel_options options = _options;
    struct v3dc_known pieces[V3DC_KNOWN];
    memcpy(pieces, set->_pieces, sizeof(pieces));
    options.known = pieces;
    options.known_count = set->_count;
    uint32_t most[3] = {0};
    os_unfair_lock_lock(&set->_lock);
    if (!set->_anyGroups && set->_count < V3DC_KNOWN) {
        memcpy(most, set->_most, sizeof(most));
    }
    os_unfair_lock_unlock(&set->_lock);
    if (most[0] != 0 && most[1] != 0 && most[2] != 0) { // places beyond which there is no thread: a picture's edge need not be looked for there
        pieces[options.known_count++] = (struct v3dc_known){.buffer = V3DC_KNOWN_GROUPS, .bytes = most, .count = sizeof(most)};
    }
    options.known_plain = general->kernel->plain;
    options.known_apart = general->kernel->apart;
    options.known_rounds = general->kernel->rounds;
    const struct v3dc_kernel *kernel = BroadcomV3D71CompileKernel(_device, _function, &options, never);
    if (kernel == NULL) {
        return nil;
    }
    BroadcomV3D71KernelProgram *program = [BroadcomV3D71KernelProgram new];
    program->kernel = kernel;
    // One that depends on none of the bytes is the one there is
    *never = !kernel->known_used;
    if (*never || ![keeper intoMemory:program]) {
        return nil;
    }
    if (BroadcomV3D71PerfWanted()) { // for whom it is: how long a kernel takes goes by these numbers more than by anything else
        NSMutableString *said = [NSMutableString string];
        for (uint32_t i = 0; i < options.known_count; i++) {
            const struct v3dc_known k = pieces[i];
            [said appendString:k.buffer == V3DC_KNOWN_GROUPS ? @"; groups" : [NSString stringWithFormat:@"; at %u", k.buffer]];
            for (uint32_t at = 0; at + 4 <= k.count && at < 64; at += 4) {
                uint32_t word;
                memcpy(&word, (const uint8_t *)k.bytes + at, 4);
                [said appendFormat:word < 1 << 24 ? @" %u" : @" 0x%x", word];
            }
        }
        [_device note:[NSString stringWithFormat:@"v3dperf: %@(known) of %u instructions is for%@", _function.name, kernel->program.instructions - kernel->program.table_words, said]];
    }
    // It begins with jobs as large as the other's now are, or would be: with known arguments a loop may be gone, and with it the sign that a thread may take long
    const uint32_t both[2] = {atomic_load(&general->threadsAtOnce[0]), atomic_load(&general->threadsAtOnce[1])};
    for (int k = 0; k < 2; k++) {
        atomic_store(&program->threadsAtOnce[k], both[0] != 0 || both[1] != 0 ? both[k] : BroadcomV3D71FirstThreads(&general->kernel->program, k == 1));
    }
    atomic_store(&program->tooLongAt, atomic_load(&general->tooLongAt));
    atomic_store(&program->mostAtOnce, atomic_load(&general->mostAtOnce));
    return program;
}

- (BroadcomV3D71KnownArguments *)setOf:(const struct BroadcomV3D71Piece *)pieces count:(uint32_t)count groups:(const uint32_t *)groups program:(BroadcomV3D71KernelProgram **)program
{
    *program = nil;
    const uint64_t from = atomic_load_explicit(&_looksFrom, memory_order_relaxed);
    if (count == 0 || count > V3DC_KNOWN || (from != 0 && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < from)) {
        return nil;
    }
    size_t bytes = 0;
    for (uint32_t i = 0; i < count; i++) {
        bytes += pieces[i].length;
    }
    if (bytes > kMostBytes) {
        return nil;
    }
    // (for tests every set has the same sum: they are to see what the comparison alone says)
    uint64_t sum = 0;
    for (uint32_t i = 0; i < count && !BroadcomV3D71KnowsAtOnce(); i++) {
        sum = (sum ^ pieces[i].place ^ (uint64_t)pieces[i].length << 8) * 0x9e3779b97f4a7c15ull;
        for (uint32_t at = 0; at < pieces[i].length; at += 8) {
            uint64_t word = 0;
            memcpy(&word, pieces[i].bytes + at, MIN(8u, pieces[i].length - at));
            sum = (sum ^ word ^ sum >> 29) * 0x9e3779b97f4a7c15ull;
        }
    }
    BroadcomV3D71KnownArguments *set = nil, *gone = nil;
    BroadcomV3D71KernelProgram *had = nil;
    os_unfair_lock_lock(&_lock);
    for (NSUInteger k = _all.count; k > 0; k--) { // the last ones are the newest
        BroadcomV3D71KnownArguments *one = _all[k - 1];
        if (one->_sum == sum && [one isOf:pieces count:count]) {
            set = one;
            break;
        }
    }
    if (set == nil && _went >= kTooMany) { // some have programs, and what comes beside them changes all the time
        if (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < _newFrom) {
            os_unfair_lock_unlock(&_lock);
            return nil;
        }
        _went = 0;
        atomic_store(&_looksFrom, 0);
    }
    if (set == nil) {
        if (_all.count >= kSets || (_all.count + 1) * bytes > kSetBytes) {
            // the one that took the least of those without a program. None, where few large sets all have theirs: then others go the general way
            uint64_t least = UINT64_MAX;
            uint32_t ready = 0;
            for (BroadcomV3D71KnownArguments *k in _all) {
                os_unfair_lock_lock(&k->_lock);
                const int state = k->_state;
                const uint64_t took = k->_took[0];
                os_unfair_lock_unlock(&k->_lock);
                ready += state == kMade;
                if (state != kMade && state != kCompiling && took < least) {
                    least = took;
                    gone = k;
                }
            }
            if (gone != nil) {
                [_all removeObjectIdenticalTo:gone];
            }
            _went += gone != nil;
            if (gone == nil || _went >= kTooMany) {
                if (_went >= kTooMany) {
                    _newFrom = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + kRest * NSEC_PER_SEC;
                    if (ready == 0) {
                        atomic_store(&_looksFrom, _newFrom);
                        [_all removeAllObjects];
                    }
                }
                os_unfair_lock_unlock(&_lock);
                return nil;
            }
        }
        set = [BroadcomV3D71KnownArguments new];
        set->_lock = OS_UNFAIR_LOCK_INIT;
        set->_sets = self;
        set->_count = count;
        set->_sum = sum;
        set->_instructions = _instructions;
        set->_aside = _aside;
        NSMutableData *copy = [NSMutableData dataWithLength:bytes];
        uint8_t *to = copy.mutableBytes;
        for (uint32_t i = 0; i < count; i++) {
            memcpy(to, pieces[i].bytes, pieces[i].length);
            set->_pieces[i] = (struct v3dc_known){.buffer = (uint8_t)pieces[i].place, .bytes = to, .count = pieces[i].length};
            to += pieces[i].length;
        }
        set->_bytes = copy;
        memcpy(set->_most, groups, sizeof(set->_most));
        [_all addObject:set];
    }
    if (BroadcomV3D71KnowsAtOnce()) {
        os_unfair_lock_lock(&set->_lock);
        const BOOL makes = set->_state == kWatched && BroadcomV3D71TriesNow(&set->_again);
        set->_state = makes ? kCompiling : set->_state;
        os_unfair_lock_unlock(&set->_lock);
        if (makes) {
            os_unfair_lock_unlock(&_lock);
            [set make];
            os_unfair_lock_lock(&_lock);
        }
    }
    uint32_t ready = 0;
    BroadcomV3D71KnownArguments *oldest = nil;
    for (BroadcomV3D71KnownArguments *k in _all) {
        if (k->_state == kMade) { // (a look: at worst one more is there for a while)
            ready++;
            oldest = k != set && (oldest == nil || k->_usedAt < oldest->_usedAt) ? k : oldest;
        }
    }
    if (ready > kReady && oldest != nil) {
        os_unfair_lock_lock(&oldest->_lock);
        had = oldest->_state == kMade ? [oldest goes] : nil;
        os_unfair_lock_unlock(&oldest->_lock);
    }
    BroadcomV3D71KernelProgram *small = nil;
    os_unfair_lock_lock(&set->_lock);
    set->_times++;
    for (int side = 0; side < 3; side++) {
        set->_most[side] = MAX(set->_most[side], groups[side]);
        if (set->_state == kMade && small == nil && set->_program->kernel->most_groups[side] != 0 && groups[side] > set->_program->kernel->most_groups[side]) {
            // the same arguments for more threads than before: the next program is for any number of them
            set->_anyGroups = YES;
            small = [set becomes:kWatched];
        }
    }
    if (set->_state == kMade) {
        *program = set->_program;
        set->_usedAt = atomic_fetch_add(&used, 1) + 1;
    }
    os_unfair_lock_unlock(&set->_lock);
    os_unfair_lock_unlock(&_lock);
    if (had != nil) {
        leave(oldest, had);
        atomic_fetch_add(&thrown, 1);
    }
    if (small != nil) {
        leave(set, small);
        atomic_fetch_add(&thrown, 1);
    }
    return set;
}

@end

NSString *BroadcomV3D71KnownSaid(void)
{
    if (atomic_load(&made) == 0) {
        return nil;
    }
    os_unfair_lock_lock(&allLock);
    const NSUInteger count = all.count;
    const uint64_t bytes = allBytes;
    os_unfair_lock_unlock(&allLock);
    return [NSString stringWithFormat:@"made %llu, used %llu times, thrown away %llu; %lu there now, %.0f KB for them", atomic_load(&made), atomic_load(&used), atomic_load(&thrown),
                                      (unsigned long)count, bytes / 1024.0];
}
