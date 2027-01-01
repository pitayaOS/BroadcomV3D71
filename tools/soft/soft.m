// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  soft.m
//
//  The kext's part for tests on a Mac: what the plug-in asks of its connection (BroadcomV3D71Interface.h) is answered in this process, and the jobs run in
//  tools/soft/softgpu.c. The plug-in is the one that is shipped, and goes the way that it goes on a Pi: memory from the kext, jobs through it, results from the
//  GPU's memory. Only the calls to IOKit are caught. It is part of build/soft/soft.dylib, with tools/programs/pretend.m.
//  V3DSOFTLOG=1: a line for each job. V3DSOFTCUT=1: halves are cut where a pixel is made, as Apple's GPUs do it, where a V3D takes the nearest. V3DPATCH=10: a V3D 7.1.10, not 7.1.7. V3DSOFTSKIPS=1, V3DSOFTFAIL, V3DSOFTAGAIN=1, V3DSOFTCACHES=1: below. V3DSOFTFILL=0x5a: new memory is full of such bytes, where a kext gives zeros: what reads memory that nobody wrote is seen. V3DMOST=<MB>, V3DSOFTNONE=<n>+<m>: little memory, below. V3DSOFTBREAK=1 to 3: a mistake on purpose (softgpu.c), to see that a comparison fails; 4: every fifth job is said to be done and is not; 5: none is, to see what the processor has to do beside the GPU.
//
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <IOSurface/IOSurface.h>
#import <mach/mach_vm.h>
#import <mach/mach_time.h>
#import <stdatomic.h>
#import "BroadcomV3D71Interface.h"
#import <pthread.h>
#import <sys/sysctl.h>
#import <unistd.h>
#import "softgpu.h"

enum : uint32_t { kService = 0x5f71, kConnection = 0x5f7101, kPage = 16384, kFirst = 0x100000, kMost = 1u << 16 };
static struct { uint64_t bytes; mach_vm_address_t host; uint32_t address; BOOL own, cached; mach_port_t stored; uint32_t *pages; uint8_t *clean, *wrote; } s_memory[kMost]; // by handle; `cached`: a program's memory, which the CPU caches (that of some surfaces it does not: nothing here tells); `stored`: those caches are in the memory since the last job; `pages`: with V3DSOFTCACHES
static NSLock *s_lock;
static _Atomic unsigned s_jobs, s_failed, s_moves, s_refused;
/// The number of jobs that the kext says of itself (V3DSOFTOTHERS): as there a new one once a second, as a job ends (`ended`), so that whoever asks sees it some time after. Others' jobs end when this process has none
static _Atomic uint64_t s_saidJobs, s_saidIn;
static void sayJobs(BOOL ended)
{
    const uint64_t second = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / NSEC_PER_SEC;
    uint64_t before = atomic_load(&s_saidIn);
    const char *const others = getenv("V3DSOFTOTHERS");
    if (second != before && (ended || others != NULL) && atomic_compare_exchange_strong(&s_saidIn, &before, second)) {
        atomic_store(&s_saidJobs, second * (others != NULL ? strtoull(others, NULL, 10) : 0) + s_jobs);
    }
}
uint32_t softCopyTakes(const struct BroadcomV3D71Move *move); // copytakes.cpp
bool softTilesOpen(const struct BroadcomV3D71Draw *draw, void *memory, uint32_t address, uint32_t bytes); // tilestakes.cpp
bool softTilesCan(void);
uint32_t softTilesShorten(uint32_t *end);

/// V3DSOFTSKIPS=1: groups of tiles into which nothing was sorted are left out, as the kext does it
static BOOL skips(void)
{
    static BOOL on;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ on = getenv("V3DSOFTSKIPS") != NULL; });
    return on;
}

static uint32_t between(const struct BroadcomV3D71Draw *draw)
{
    uint32_t end = 0;
    return softTilesShorten(&end) != 0 ? end : 0;
}

/// V3DSOFTFAIL=<n>:<how>[,<n>:<how>]...: the n-th job fails: full: before anything is drawn, as there is no memory for the tiles' lists; late: when all of it is drawn;
/// none: it runs into the time limit at its first tile
static const char *failsAt(unsigned number)
{
    const char *said = getenv("V3DSOFTFAIL");
    while (said != NULL && *said != 0) {
        unsigned n = 0;
        char how[8] = "";
        if (sscanf(said, "%u:%7[a-z]", &n, how) == 2 && n == number) {
            return strcmp(how, "full") == 0 ? "full" : strcmp(how, "none") == 0 ? "none" : "late";
        }
        said = strchr(said, ',');
        said = said != NULL ? said + 1 : NULL;
    }
    return NULL;
}

/// For tools/fill.m: from now on each pass without a draw fails, in one of the ways above ("none", "late", "full"); NULL: none does. Such a pass copies a texture for sampling. And how many have
static const char *_Atomic s_failsBringing;
static _Atomic unsigned s_failedBringing;
__attribute__((visibility("default"))) void softFailsBringing(const char *how)
{
    s_failsBringing = how;
}

__attribute__((visibility("default"))) unsigned softFailedBringing(void)
{
    return s_failedBringing;
}

/// For tools/again.m: the next `many` jobs end at an address without memory, each at another one
static _Atomic unsigned s_faults;
__attribute__((visibility("default"))) void softFaults(unsigned many)
{
    s_faults = many;
}

/// For tools/fill.m: the limits that passes asked for: how many without a draw asked for 200 ms and no low rank, and how many for something else; how many with draws left it to the kext, and how many did not;
/// and how many without a draw left it to the kext: those that only clear, and of which a draw was left out
static _Atomic unsigned s_limits[5];
__attribute__((visibility("default"))) void softLimits(unsigned counts[5])
{
    for (int k = 0; k < 5; k++) {
        counts[k] = s_limits[k];
    }
}

static void noteLimit(const struct BroadcomV3D71Draw *draw)
{
    const uint32_t most = draw->milliseconds & ~(uint32_t)kBroadcomV3D71RankMask, rank = draw->milliseconds & kBroadcomV3D71RankMask;
    const BOOL drawn = draw->binEnd - draw->binStart > 32;
    s_limits[drawn ? 2 + (most != 0) : most == 0 ? 4 : !(most == 200 && (rank == kBroadcomV3D71RankOrdinary || rank == kBroadcomV3D71RankHigh))]++;
}

/// How many there were, for tools that set the numbers of those that are to fail as they go
__attribute__((visibility("default"))) unsigned softJobs(void)
{
    return s_jobs;
}

/// V3DSOFTJOBS=<folder>: a file for each job, with all that it reads and what is right after it, for a real V3D (tools/visit). Their addresses begin at V3DSOFTBASE (hexadecimal)
static const char *jobsFolder(void)
{
    static const char *folder;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ folder = getenv("V3DSOFTJOBS"); });
    return folder;
}

static int revision(void)
{
    return getenv("V3DPATCH") != NULL ? atoi(getenv("V3DPATCH")) : 7;
}

/// Lines "<what><address> <bytes>" for the runs of 64 bytes that are not as in `other`
static void runs(FILE *to, const char *what, uint32_t address, const uint8_t *from, const uint8_t *other, uint32_t bytes)
{
    static const uint8_t none[64];
    for (uint32_t k = 0, last = UINT32_MAX; k < bytes; k += 64) {
        if (memcmp(from + k, other != NULL ? other + k : none, 64) != 0) {
            if (last == UINT32_MAX) {
                fprintf(to, "%s%x ", what, address + k);
            }
            for (uint32_t i = 0; i < 64; i++) {
                fprintf(to, "%02x", from[k + i]);
            }
            last = k;
        } else if (last != UINT32_MAX) {
            fputc('\n', to);
            last = UINT32_MAX;
        }
        if (k + 64 >= bytes && last != UINT32_MAX) {
            fputc('\n', to);
        }
    }
}

/// What a job has of a page: what was in it and is not 0, and what is right after the job, where that is something else
static void page(void *with, uint32_t address, const uint8_t *before, const uint8_t *after, uint32_t bytes)
{
    fprintf(with, "span %x %x\n", address, bytes);
    runs(with, "@", address, before, NULL, bytes);
    runs(with, "right ", address, after, before, bytes);
}

/// The file of a job that has just run, as tools/gpu-linux.py reads them
static void keepJob(unsigned number, const void *in, BOOL draws)
{
    FILE *to = fopen([NSString stringWithFormat:@"%s/job-%04u.txt", jobsFolder(), number].fileSystemRepresentation, "w");
    if (to == NULL) {
        fprintf(stderr, "soft: job %u: no file for it in %s\n", number, jobsFolder());
        exit(1);
    }
    if (draws) {
        const struct BroadcomV3D71Draw *d = in;
        fprintf(to, "%x %x %x %x\n# gpu 7.1.%d\ntiles %x %x %x\n", d->binStart, d->binEnd, d->renderStart, d->renderEnd, revision(), d->tileState, d->tileLists, d->tileListsBytes);
        // where the sorting half writes is the GPU's own, and this one's is elsewhere
        for (uint32_t h = 1; h < kMost; h++) {
            if (s_memory[h].bytes != 0 && d->tileState - s_memory[h].address < s_memory[h].bytes) {
                fprintf(to, "own %x %llx\n", d->tileState, s_memory[h].address + s_memory[h].bytes - d->tileState);
            }
        }
        fprintf(to, "own %x %x\n", d->tileLists, d->tileListsBytes);
    } else {
        const uint32_t *c = ((const struct BroadcomV3D71Compute *)in)->cfg;
        fprintf(to, "0 0 0 0\n# gpu 7.1.%d\ncompute %x %x %x %x %x %x %x\n", revision(), c[0], c[1], c[2], c[3], c[4], c[5], c[6]);
    }
    softgpu_told(to);
    softgpu_watched(page, to);
    if (fclose(to) != 0) {
        fprintf(stderr, "soft: job %u: its file is not whole\n", number);
        exit(1);
    }
}

/// Addresses go round, and what is still there is gone past. V3DSOFTAGAIN=1: the lowest that is free, as the kext gives them (V3DAddressSpace): what was given back a moment ago is somebody else's
static uint32_t placeFor(uint64_t bytes)
{
    static uint64_t next = kFirst;
    static BOOL again;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ again = getenv("V3DSOFTAGAIN") != NULL; });
    next = again ? kFirst : next;
    if (jobsFolder() != NULL) {
        // the lowest place that is free: a Pi's Linux has one buffer for all of it, of some hundred MB, and itself says where that begins
        next = getenv("V3DSOFTBASE") != NULL ? strtoull(getenv("V3DSOFTBASE"), NULL, 16) : kFirst;
    }
    for (int turn = 0; turn < 2; turn++) {
        for (uint64_t at = next; at + bytes <= 0xfff00000; ) {
            uint64_t after = 0;
            for (uint32_t h = 1; h < kMost && after == 0; h++) {
                if (s_memory[h].bytes != 0 && s_memory[h].address < at + bytes && at < s_memory[h].address + s_memory[h].bytes) {
                    after = s_memory[h].address + s_memory[h].bytes;
                }
            }
            if (after == 0) {
                next = at + bytes;
                return (uint32_t)at;
            }
            at = after;
        }
        next = kFirst;
    }
    return 0;
}

/// V3DMOST=<MB>: a program gets no more than this for the GPU, as from the kext, whose limit is a part of the machine's memory (V3DBudget.h)
static BOOL fits(uint64_t bytes)
{
    const char *most = getenv("V3DMOST");
    for (uint32_t h = 1; h < kMost && most != NULL; h++) {
        bytes += s_memory[h].bytes;
    }
    return most == NULL || bytes <= strtoull(most, NULL, 0) << 20;
}

/// For tests: of the asks for memory that come from now on, `many` after the first `after` are refused. The plug-in asks up to three times for a piece, and gives back in between what it can.
/// V3DSOFTNONE=<after>+<many>: the same from the start, for any program
static unsigned s_asks, s_noneFrom = UINT32_MAX, s_noneMany;
void softNone(unsigned after, unsigned many)
{
    [s_lock lock];
    s_noneFrom = after == UINT32_MAX ? UINT32_MAX : s_asks + after;
    s_noneMany = many;
    [s_lock unlock];
}

unsigned softAsks(void)
{
    [s_lock lock];
    const unsigned asks = s_asks;
    [s_lock unlock];
    return asks;
}

/// Bytes that the program has of the kext, and of its own that the kext holds
uint64_t softBytes(void)
{
    uint64_t bytes = 0;
    [s_lock lock];
    for (uint32_t h = 1; h < kMost; h++) {
        bytes += s_memory[h].bytes;
    }
    [s_lock unlock];
    return bytes;
}

static BOOL refusesNow(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *said = getenv("V3DSOFTNONE");
        if (said != NULL) {
            sscanf(said, "%u+%u", &s_noneFrom, &s_noneMany);
        }
    });
    const unsigned ask = s_asks++;
    return ask >= s_noneFrom && ask - s_noneFrom < s_noneMany;
}

#pragma mark The processor's caches

/// V3DSOFTPARTS=0: as a kext that has the caches of all of the memory written out, and of no part
static BOOL takesParts(void)
{
    static BOOL takes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ takes = getenv("V3DSOFTPARTS") == NULL || atoi(getenv("V3DSOFTPARTS")) != 0; });
    return takes;
}

/// V3DSOFTCACHES=1: the GPU does not see the processor's caches, as on a Raspberry Pi 5. A program's own memory (kBroadcomV3D71WrapMemory) is there twice: what the program sees, and what the GPU reads and writes.
/// Only kBroadcomV3D71Sync brings one to the other, in lines of 64 bytes: what the program has changed since the last time goes over what is in memory, and with kBroadcomV3D71SyncFlush it sees the memory again. So it is
/// in the worst case on a Pi, where a line may leave the caches by itself at any time: whoever forgets to ask for it reads what is old, or has what is old written over the GPU's work.
/// Surfaces that the program reaches past the caches, as WindowServer makes them, are there once: the plug-in asks each surface that it takes (uncachedMode()).
/// Not with V3DCACHED, whose copies the plug-in brings out of the caches itself with an instruction that nobody sees here: V3DCACHED=2 is the test for those.
/// 2: planted: a flush only stores. V3DSOFTPARTS=0: the kext is one that does not take a part of the memory for that.
struct Page { uint64_t object, offset; uint8_t *gpu, *seen; uint32_t users; }; // by the page itself, which may be mapped at several places; `seen`: what the program saw when the two were the same last
static struct Page *s_cachedPages; static uint32_t s_cachedCount, s_cachedRoom;
static int caches(void)
{
    static int how;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ how = getenv("V3DSOFTCACHES") != NULL && (getenv("V3DCACHED") == NULL || atoi(getenv("V3DCACHED")) == 0) ? atoi(getenv("V3DSOFTCACHES")) : 0; });
    return how;
}

static struct { mach_vm_address_t first; uint64_t bytes; } s_uncached[256]; static _Atomic uint32_t s_uncachedCount; // the last ones
extern uint32_t IOSurfaceGetCacheMode(IOSurfaceRef surface);
static uint32_t uncachedMode(IOSurfaceRef surface)
{
    const uint32_t mode = IOSurfaceGetCacheMode(surface);
    if (caches() != 0) {
        const mach_vm_address_t first = (mach_vm_address_t)IOSurfaceGetBaseAddress(surface);
        const BOOL uncached = (mode & kIOMapCacheMask) == kIOMapWriteCombineCache || (mode & kIOMapCacheMask) == kIOMapInhibitCache;
        [s_lock lock];
        for (uint32_t k = 0; k < 256; k++) { // (another surface may have been there)
            s_uncached[k].bytes = s_uncached[k].first == first ? 0 : s_uncached[k].bytes;
        }
        if (uncached) {
            const uint32_t k = s_uncachedCount++ % 256;
            s_uncached[k].first = first;
            s_uncached[k].bytes = IOSurfaceGetAllocSize(surface);
        }
        [s_lock unlock];
    }
    return mode;
}

static BOOL isUncached(mach_vm_address_t host)
{
    for (uint32_t k = 0; k < 256; k++) {
        if (host - s_uncached[k].first < s_uncached[k].bytes) {
            return YES;
        }
    }
    return NO;
}

/// What the program has there now, by one look: another program may write there at any time. What is behind keeps the compiler from looking there once more in the place of `to`: it knows of no other program
static void lookOnce(uint8_t *to, const uint8_t *host, size_t bytes)
{
    memcpy(to, host, bytes);
    __asm__ volatile("" : : "r"(to) : "memory");
}

static struct Page *pageAt(mach_vm_address_t host)
{
    struct vm_page_info_basic info;
    mach_msg_type_number_t count = VM_PAGE_INFO_BASIC_COUNT;
    { // the page is there, and the program's own, before it is asked for its name
        mach_vm_address_t at = host; mach_vm_size_t size = 0; vm_region_basic_info_data_64_t region; mach_msg_type_number_t numbers = VM_REGION_BASIC_INFO_COUNT_64; mach_port_t name;
        const BOOL writable = mach_vm_region(mach_task_self(), &at, &size, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&region, &numbers, &name) == KERN_SUCCESS && (region.protection & VM_PROT_WRITE) != 0;
        writable ? (void)atomic_fetch_add((_Atomic uint8_t *)host, 0) : (void)*(volatile uint8_t *)host;
    }
    if (mach_vm_page_info(mach_task_self(), host, VM_PAGE_INFO_BASIC, (vm_page_info_t)&info, &count) != KERN_SUCCESS) {
        fprintf(stderr, "soft: a page of the program's has no name\n");
        exit(1);
    }
    struct Page *none = NULL;
    for (uint32_t k = 0; k < s_cachedCount; k++) {
        struct Page *const p = &s_cachedPages[k];
        if (p->users != 0 && p->object == info.object_id && p->offset == (uint64_t)info.offset) {
            return p;
        }
        none = p->users == 0 ? p : none;
    }
    if (none == NULL) {
        if (s_cachedCount == s_cachedRoom) {
            s_cachedRoom = 2 * s_cachedRoom + 256;
            s_cachedPages = reallocf(s_cachedPages, s_cachedRoom * sizeof(*s_cachedPages));
        }
        none = &s_cachedPages[s_cachedCount++];
    }
    *none = (struct Page){.object = info.object_id, .offset = (uint64_t)info.offset, .gpu = malloc(kPage), .seen = malloc(kPage)};
    lookOnce(none->gpu, (const uint8_t *)host, kPage); // (the kext brings all of it to memory when it takes it)
    memcpy(none->seen, none->gpu, kPage);
    return none;
}

/// The lines from `first` to `end` of a page
static void syncPage(struct Page *p, uint8_t *host, uint32_t first, uint32_t end, BOOL forgets)
{
    for (uint32_t k = first; k < end; k += 64) {
        uint8_t line[64]; // (with a look for `gpu` and one more for `seen` what came between the two was taken for brought, and never was)
        lookOnce(line, host + k, 64);
        if (memcmp(line, p->seen + k, 64) != 0) { // the program wrote there
            memcpy(p->gpu + k, line, 64);
        }
        if (forgets && memcmp(line, p->gpu + k, 64) != 0) {
            memcpy(line, p->gpu + k, 64);
            memcpy(host + k, line, 64);
        }
        memcpy(p->seen + k, line, 64);
    }
}

/// The program's memory as the GPU has it: the numbers of its pages, which stay held
static uint32_t *mapPages(uint32_t address, mach_vm_address_t host, uint64_t whole)
{
    uint32_t *const numbers = malloc(whole / kPage * sizeof(*numbers));
    for (uint64_t k = 0; k < whole; k += kPage) {
        struct Page *const p = pageAt(host + k);
        numbers[k / kPage] = (uint32_t)(p - s_cachedPages);
        p->users++;
        syncPage(p, (uint8_t *)host + k, 0, kPage, YES);
        softgpu_map(address + (uint32_t)k, p->gpu, kPage);
    }
    return numbers;
}

static void unmapPages(uint32_t *numbers, uint64_t whole)
{
    for (uint64_t k = 0; k < whole / kPage; k++) {
        struct Page *const p = &s_cachedPages[numbers[k]];
        if (--p->users == 0) {
            free(p->gpu);
            free(p->seen);
        }
    }
    free(numbers);
}

#pragma mark The rule for a job and the processor's caches

/// With V3DSOFTCACHES also: of a program's memory that the processor caches each line of 64 bytes that the tiles of a pass load or store has been written out for it, by the thread that runs the job and since its last one; and
/// each that they store is flushed once more after it, before that thread runs the next one. Whoever breaks that ends the program here, also where the pixels are the same by chance. (What programs read and write is not
/// looked at: for that the driver has the caches written out once for a command buffer.)
/// (A pass of several layers asks once, and runs a job for each: what was asked for is good until its thread asks for something again.)
struct Ask { uint32_t handle; mach_port_t by; BOOL used; uint64_t first, end; };  // bytes, of whole lines; `used`: a job has run since
struct Owed { uint32_t handle; mach_port_t by; unsigned job; uint8_t *lines; };   // a bit for each line that the job has written and that nobody has flushed
static struct Ask s_asked[4096]; static uint32_t s_askedCount; // the last ones
static struct Owed s_owed[4096]; static uint32_t s_owedCount;
static _Atomic uint64_t s_syncs, s_synced;
/// How often the caches of a program's memory were written out, and how many bytes in all
__attribute__((visibility("default"))) void softSynced(uint64_t *times, uint64_t *bytes)
{
    *times = s_syncs;
    *bytes = s_synced;
}

static void setLines(uint8_t *lines, uint64_t first, uint64_t end, BOOL on)
{
    for (uint64_t k = first / 64; k < end / 64; k++) {
        lines[k / 8] = (uint8_t)(on ? lines[k / 8] | 1u << k % 8 : lines[k / 8] & ~(1u << k % 8));
    }
}

/// The first byte of the first line that is set, or UINT64_MAX
static uint64_t firstLine(const uint8_t *lines, uint64_t bytes)
{
    for (uint64_t k = 0; k < bytes / 512; k++) {
        if (lines[k] != 0) {
            return 64 * (8 * k + (uint64_t)__builtin_ctz(lines[k]));
        }
    }
    return UINT64_MAX;
}

static _Noreturn void breaksTheRule(const char *what, unsigned job, uint32_t handle, uint64_t at)
{
    fflush(NULL);
    fprintf(stderr, "soft: THE CACHES: job %u %s: byte %llu of %llu of a program's memory (handle %u)\n", job, what, at, s_memory[handle].bytes, handle);
    _exit(1);
}

/// What a thread's last job wrote has been flushed; `by` 0: whoever's; `handle` 0: wherever. With the lock
static void owesNothing(mach_port_t by, uint32_t handle)
{
    for (uint32_t i = 0; i < s_owedCount; i++) {
        const struct Owed *o = &s_owed[i];
        if ((by == 0 || o->by == by) && (handle == 0 || o->handle == handle)) {
            breaksTheRule("stored tiles there, and nobody had the caches flushed after it", o->job, o->handle, firstLine(o->lines, s_memory[o->handle].bytes));
        }
    }
}

static void owesNothingAtTheEnd(void)
{
    [s_lock lock];
    const BOOL some = s_owedCount != 0;
    [s_lock unlock];
    if (some) { // (a job may have ended just now)
        usleep(300000);
        [s_lock lock];
        owesNothing(0, 0);
        [s_lock unlock];
    }
}

static void beforeJob(void)
{
    const mach_port_t me = pthread_mach_thread_np(pthread_self());
    owesNothing(me, 0);
    for (uint32_t i = 0; i < s_askedCount; i++) {
        struct Ask *a = &s_asked[i];
        if (a->by == me) {
            a->used = YES;
            setLines(s_memory[a->handle].clean, a->first, a->end, YES);
        }
    }
}

static void afterJob(unsigned job)
{
    const mach_port_t me = pthread_mach_thread_np(pthread_self());
    uint32_t at = 0;
    if (softgpu_unclean(&at)) {
        uint32_t h = 1;
        while (h + 1 < kMost && (s_memory[h].clean == NULL || at - s_memory[h].address >= s_memory[h].bytes)) {
            h++;
        }
        breaksTheRule("loaded tiles from there or stored them, and nobody had the caches written out before it", job, h, at - s_memory[h].address);
    }
    for (uint32_t i = 0; i < s_askedCount; i++) {
        const struct Ask *a = &s_asked[i];
        if (a->by == me) {
            setLines(s_memory[a->handle].clean, a->first, a->end, NO);
        }
    }
    for (uint32_t h = 1; h < kMost; h++) {
        const uint64_t bytes = s_memory[h].bytes / 512;
        if (s_memory[h].wrote == NULL || firstLine(s_memory[h].wrote, s_memory[h].bytes) == UINT64_MAX || s_owedCount == 4096) {
            continue;
        }
        s_owed[s_owedCount] = (struct Owed){.handle = h, .by = me, .job = job, .lines = malloc(bytes)};
        memcpy(s_owed[s_owedCount++].lines, s_memory[h].wrote, bytes);
        memset(s_memory[h].wrote, 0, bytes);
    }
}

/// Forgets what was asked for: of a handle, or of a thread for the jobs that it has run
static void forgetAsks(uint32_t handle, mach_port_t usedBy)
{
    for (uint32_t i = 0; i < s_askedCount;) {
        if (s_asked[i].handle == handle || (s_asked[i].used && s_asked[i].by == usedBy)) {
            s_asked[i] = s_asked[--s_askedCount];
        } else {
            i++;
        }
    }
}

/// kBroadcomV3D71Sync: all of the memory, or the whole lines of 64 bytes in which a part of it lies. (Worked out here once more: the kext's own way is V3DCaches::wholeLines().) With the lock
static kern_return_t syncs(const uint64_t *in, uint32_t inputs)
{
    if ((inputs != 2 && (inputs != 4 || !takesParts())) || in[0] >= kMost || s_memory[in[0]].bytes == 0 || in[1] > kBroadcomV3D71SyncFlush) {
        return kIOReturnBadArgument;
    }
    const uint32_t h = (uint32_t)in[0];
    const uint64_t all = s_memory[h].bytes;
    uint64_t first = 0, end = all;
    if (inputs == 4) {
        if (in[2] > all || in[3] > all - in[2]) {
            fflush(NULL);
            fprintf(stderr, "soft: THE CACHES: %llu bytes from %llu on were to be written out of memory of %llu (handle %u)\n", in[3], in[2], all, h);
            _exit(1); // the kext refuses it, and nothing would be written out
        }
        first = in[2] & ~63ull;
        end = in[3] == 0 ? first : (in[2] + in[3] + 63) & ~63ull;
    }
    s_syncs++;
    s_synced += s_memory[h].cached ? end - first : 0;
    const BOOL flushes = in[1] == kBroadcomV3D71SyncFlush;
    const mach_port_t me = pthread_mach_thread_np(pthread_self());
    if (!flushes && end - first == all) {
        s_memory[h].stored = me; // by who: another thread's job says nothing of it
    }
    if (s_memory[h].pages == NULL) {
        return KERN_SUCCESS; // one memory for both
    }
    for (uint64_t k = first / kPage * kPage; k < end; k += kPage) {
        syncPage(&s_cachedPages[s_memory[h].pages[k / kPage]], (uint8_t *)s_memory[h].host + k, first > k ? (uint32_t)(first - k) : 0, end - k < kPage ? (uint32_t)(end - k) : kPage, flushes && caches() != 2);
    }
    forgetAsks(0, me);
    BOOL after = NO;
    for (uint32_t i = 0; flushes && i < s_owedCount;) {
        struct Owed *o = &s_owed[i];
        if (o->by != me || o->handle != h) {
            i++;
            continue;
        }
        after = YES;
        setLines(o->lines, first, end, NO);
        if (firstLine(o->lines, all) == UINT64_MAX) {
            free(o->lines);
            *o = s_owed[--s_owedCount];
        } else {
            i++;
        }
    }
    if (!after && end != first) { // for the job that comes
        if (s_askedCount == 4096) {
            memmove(s_asked, s_asked + 1, sizeof(s_asked) - sizeof(s_asked[0]));
            s_askedCount--;
        }
        s_asked[s_askedCount++] = (struct Ask){.handle = h, .by = me, .first = first, .end = end};
    }
    return KERN_SUCCESS;
}

/// The memory of this handle goes. With the lock
static void forgetLines(uint32_t h)
{
    if (s_memory[h].clean == NULL) {
        return;
    }
    owesNothing(0, h);
    forgetAsks(h, 0);
    softgpu_lines(s_memory[h].address, NULL, NULL, s_memory[h].bytes);
    free(s_memory[h].clean);
    free(s_memory[h].wrote);
}

/// `fresh`: nobody has written there yet
static kern_return_t memory(mach_vm_address_t host, uint64_t bytes, BOOL fresh, uint64_t *out)
{
    if (refusesNow()) {
        return kIOReturnNoMemory;
    }
    uint32_t h = 1;
    while (h < kMost && s_memory[h].bytes != 0) {
        h++;
    }
    const uint32_t inside = (uint32_t)(host % kPage);
    const uint64_t whole = (inside + bytes + kPage - 1) / kPage * kPage;
    if (!fits(whole)) {
        return kIOReturnNoMemory;
    }
    const uint32_t address = h == kMost ? 0 : placeFor(whole);
    if (address == 0) {
        return kIOReturnNoSpace;
    }
    const BOOL own = host == 0;
    if (own && mach_vm_allocate(mach_task_self(), &host, whole, VM_FLAGS_ANYWHERE) != KERN_SUCCESS) {
        return kIOReturnNoMemory;
    }
    if (fresh && getenv("V3DSOFTFILL") != NULL) {
        memset((void *)host, (int)strtol(getenv("V3DSOFTFILL"), NULL, 0), own ? whole : bytes);
    }
    s_memory[h].bytes = whole;
    s_memory[h].host = host - inside;
    s_memory[h].address = address;
    s_memory[h].own = own;
    const BOOL twice = !fresh && caches() != 0 && !isUncached(host);
    s_memory[h].pages = twice ? mapPages(address, host - inside, whole) : NULL;
    if (twice) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{ atexit(owesNothingAtTheEnd); });
        s_memory[h].clean = calloc(1, whole / 512);
        s_memory[h].wrote = calloc(1, whole / 512);
        softgpu_lines(address, s_memory[h].clean, s_memory[h].wrote, whole);
    }
    twice ? (void)0 : softgpu_map(address, (void *)(host - inside), whole);
    out[0] = h;
    out[1] = address + inside;
    out[2] = whole;
    return KERN_SUCCESS;
}

/// For tools/again.m: the kext answers the next `many` who want to open it with `result`; and how often somebody wanted to
static _Atomic unsigned s_noOpens, s_opens;
static kern_return_t s_opensNot;
__attribute__((visibility("default"))) void softNoOpens(unsigned many, kern_return_t result)
{
    s_opensNot = result;
    s_noOpens = many;
}
__attribute__((visibility("default"))) unsigned softOpens(void)
{
    return s_opens;
}

static kern_return_t openService(io_service_t service, task_port_t task, uint32_t type, io_connect_t *connection)
{
    if (service != kService) {
        return IOServiceOpen(service, task, type, connection);
    }
    s_opens++;
    if (s_noOpens != 0) {
        s_noOpens--;
        return s_opensNot;
    }
    s_lock = s_lock ?: [NSLock new];
    *connection = kConnection;
    return KERN_SUCCESS;
}

static kern_return_t closeService(io_connect_t connection)
{
    return connection == kConnection ? KERN_SUCCESS : IOServiceClose(connection);
}

static kern_return_t scalars(io_connect_t connection, uint32_t selector, const uint64_t *in, uint32_t inputs, uint64_t *out, uint32_t *outputs)
{
    if (connection != kConnection) {
        return IOConnectCallScalarMethod(connection, selector, in, inputs, out, outputs);
    }
    if (selector == kBroadcomV3D71FreeBuffer && getenv("V3DSOFTFREES") != NULL) { // each giving back takes so many microseconds longer, as while a job runs (tools/notearly.sh)
        usleep((useconds_t)atoi(getenv("V3DSOFTFREES")));
    }
    [s_lock lock];
    kern_return_t result = KERN_SUCCESS;
    switch (selector) {
    case kBroadcomV3D71CreateBuffer: result = memory(inputs == 2 ? in[1] : 0, in[0], YES, out); break; // (two: the plug-in has made it)
    case kBroadcomV3D71WrapMemory: result = memory(in[0], in[1], NO, out); if (result == KERN_SUCCESS) { s_memory[out[0]].cached = YES; } break;
    case kBroadcomV3D71FreeBuffer:
        if (in[0] < kMost && s_memory[in[0]].bytes != 0) {
            forgetLines((uint32_t)in[0]);
            softgpu_map(s_memory[in[0]].address, NULL, s_memory[in[0]].bytes);
            if (s_memory[in[0]].pages != NULL) {
                unmapPages(s_memory[in[0]].pages, s_memory[in[0]].bytes);
            }
            if (s_memory[in[0]].own) {
                mach_vm_deallocate(mach_task_self(), s_memory[in[0]].host, s_memory[in[0]].bytes);
            }
            memset(&s_memory[in[0]], 0, sizeof(s_memory[0]));
        }
        break;
    case kBroadcomV3D71Sync: result = syncs(in, inputs); break;
    default: result = kIOReturnUnsupported;
    }
    [s_lock unlock];
    return result;
}

/// What a job is said to have taken: 1, or by V3DSOFTMICROS=<n>+<m>: n for the first one, and m more for each after it (or less, with 0 > m). Of a pass one of them is the sorting's, if there is more than one: as with a real one 0 for
/// either half says that nobody knows
static uint32_t microseconds(void)
{
    static uint32_t first = 1, more;
    static _Atomic uint32_t jobs;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *said = getenv("V3DSOFTMICROS");
        if (said != NULL) {
            sscanf(said, "%u+%u", &first, &more);
        }
    });
    return first + more * atomic_fetch_add(&jobs, 1);
}

static uint64_t gFirstLine;
static void linger(void)
{
    fprintf(stderr, "soft: ran %llu ms since the first line\n", (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - gFirstLine) / 1000000);
    usleep((useconds_t)atoi(getenv("V3DSOFTLINGER")) * 1000);
}

static kern_return_t structs(io_connect_t connection, uint32_t selector, const void *in, size_t bytes, void *out, size_t *room)
{
    if (connection != kConnection) {
        return IOConnectCallStructMethod(connection, selector, in, bytes, out, room);
    }
    if (selector == kBroadcomV3D71Log) { // V3DSOFTLOG=1: what comes to the kext for the kernel's log, and what is too long for it. V3DSOFTLOGMS=14: each line takes so long, as with a serial console.
        // V3DSOFTLINGER=<ms>: at the program's end, how long it ran since the first line; then it waits so long for lines that are still to come
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            gFirstLine = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            if (getenv("V3DSOFTLINGER") != NULL) { atexit(linger); }
        });
        if (getenv("V3DSOFTLOGMS") != NULL) { usleep((useconds_t)atoi(getenv("V3DSOFTLOGMS")) * 1000); }
        if (getenv("V3DSOFTLOG") != NULL) {
            fprintf(stderr, bytes > kBroadcomV3D71LogBytes ? "kernel: TOO LONG: %.*s\n" : "kernel: %.*s\n", (int)bytes, (const char *)in);
        }
        return bytes > kBroadcomV3D71LogBytes ? kIOReturnBadArgument : KERN_SUCCESS;
    }
    if (selector == kBroadcomV3D71GetInfo) {
        const struct BroadcomV3D71Info info = {.interfaceVersion = kBroadcomV3D71InterfaceVersion, .patch = (uint32_t)revision(), .cores = 1, .slices = 4, .qpus = 16, .virtualAddressBits = 36,
                                               .physicalAddressBits = 36, .vertexBytes = 65536, .clockHertz = 960000000, .works = kBroadcomV3D71Works | kBroadcomV3D71KeepsApart
                                                   // V3DSOFTMOVES: the copy unit too; 2: that fails at its second copy; in the middle; planted mistakes: 3: takes one order for the other; 4: rows a pixel short; 5: too few rows
                                                   // of blocks; 6: says that it is through in the middle
                                                   | (getenv("V3DSOFTMOVES") != NULL ? kBroadcomV3D71Moves : 0u) | (skips() ? kBroadcomV3D71SkipsTiles : 0u) | (takesParts() ? kBroadcomV3D71SyncsParts : 0u)
                                                   // V3DOWNMEMORY=1: as the kext does. This Mac's CPU, which is the GPU here, reads that memory slowly
                                                   | (getenv("V3DOWNMEMORY") != NULL ? kBroadcomV3D71TakesOwnMemory : 0u)};
        memcpy(out, &info, sizeof(info));
        *room = sizeof(info);
        return KERN_SUCCESS;
    }
    if (selector == kBroadcomV3D71Move && getenv("V3DSOFTMOVES") != NULL) {
        static unsigned moves;
        char why[200] = "";
        [s_lock lock];
        struct BroadcomV3D71Move move = *(const struct BroadcomV3D71Move *)in;
        const int planted = atoi(getenv("V3DSOFTMOVES"));
        move.layout = planted == 3 ? kBroadcomV3D71MoveUIF : move.layout;
        move.rowBytes -= planted == 4 ? move.pixelBytes : 0;
        move.paddedHeight = planted == 5 ? move.height : move.paddedHeight;
        const uint32_t takes = softCopyTakes(in);
        const bool half = (planted == 2 || planted == 6) && moves >= 1;
        if (takes == 0) {
            moves++;
            for (uint32_t h = 0; h < kMost; h++) { // the program's memory: the unit goes past the CPU's caches
                if (s_memory[h].bytes != 0 && s_memory[h].cached && move.from - s_memory[h].address < s_memory[h].bytes) {
                    if (s_memory[h].stored != pthread_mach_thread_np(pthread_self())) {
                        snprintf(why, sizeof(why), "a copy by the unit from memory that the caches have not been brought to");
                    }
                    s_memory[h].stored = 0;
                }
            }
            if (half) { // the lower half is rubbish
                move.height /= 2;
            }
        }
        beforeJob();
        const bool good = takes == 0 && why[0] == 0 && softgpu_move(&move, why, sizeof(why)) && !(half && planted == 2);
        afterJob(s_jobs + 1);
        s_moves += good;
        s_refused += takes != 0;
        [s_lock unlock];
        if (why[0] != 0) {
            fprintf(stderr, "soft: %s\n", why);
            s_failed++;
        }
        const struct BroadcomV3D71DrawResult result = {.failed = good ? kBroadcomV3D71DrawDone : kBroadcomV3D71Moving, .result = good ? 0 : takes != 0 ? takes : (uint32_t)kIOReturnTimeout, .renderMicroseconds = 1};
        memcpy(out, &result, sizeof(result));
        *room = sizeof(result);
        return KERN_SUCCESS;
    }
    if (selector != kBroadcomV3D71Draw && selector != kBroadcomV3D71Compute) {
        return kIOReturnUnsupported;
    }
    [s_lock lock];
    char why[400] = "";
    const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    const bool draws = selector == kBroadcomV3D71Draw;
    for (uint32_t h = 0; h < kMost; h++) { // what was brought to memory for this job says nothing of what the program writes after it
        s_memory[h].stored = s_memory[h].stored == pthread_mach_thread_np(pthread_self()) ? 0 : s_memory[h].stored;
    }
    if (jobsFolder() != NULL) {
        softgpu_watch();
    }
    if (draws) {
        noteLimit(in);
    }
    const char *fails = failsAt(s_jobs + 1);
    if (draws && s_failsBringing != NULL && ((const struct BroadcomV3D71Draw *)in)->binEnd - ((const struct BroadcomV3D71Draw *)in)->binStart <= 32) { // (no more than the begin and the end of sorting)
        fails = s_failsBringing;
        s_failedBringing++;
    }
    const BOOL faults = s_faults != 0;
    if (faults) {
        s_faults--;
        fails = "none";
    }
    softgpu_between = NULL;
    if (draws && skips() && bytes > kBroadcomV3D71DrawBytes && ((const struct BroadcomV3D71Draw *)in)->handle != 0) {
        const struct BroadcomV3D71Draw *d = in;
        const uint32_t h = d->handle % kMost;
        if (!softTilesOpen(d, (void *)s_memory[h].host, s_memory[h].address, (uint32_t)s_memory[h].bytes)) {
            [s_lock unlock];
            fprintf(stderr, "soft: a pass whose groups of tiles do not make sense\n");
            s_failed++;
            return kIOReturnBadArgument;
        }
        softgpu_between = softTilesCan() ? between : NULL;
    }
    if (draws && fails != NULL && strcmp(fails, "full") == 0) {
        s_jobs++;
        [s_lock unlock];
        const struct BroadcomV3D71DrawResult full = {.failed = kBroadcomV3D71DrawBinning, .result = (uint32_t)kIOReturnNoSpace};
        memcpy(out, &full, sizeof(full));
        *room = sizeof(full);
        return KERN_SUCCESS;
    }
    const int breaks = getenv("V3DSOFTBREAK") != NULL ? atoi(getenv("V3DSOFTBREAK")) : 0;
    const bool forgotten = (breaks == 4 && (s_jobs + 1) % 5 == 0) || breaks == 5 || (fails != NULL && strcmp(fails, "none") == 0);
    beforeJob();
    const bool good = forgotten ? true : draws ? softgpu_draw(in, why, sizeof(why)) : softgpu_compute(((const struct BroadcomV3D71Compute *)in)->cfg, why, sizeof(why));
    afterJob(s_jobs + 1);
    softgpu_between = NULL;
    const uint32_t us = (uint32_t)((clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1000);
    const unsigned number = ++s_jobs;
    sayJobs(YES);
    if (jobsFolder() != NULL) {
        keepJob(number, in, draws);
    }
    [s_lock unlock];
    s_failed += !good;
    if (!good || getenv("V3DSOFTLOG") != NULL) {
        fprintf(stderr, "soft: job %u, %s: %s, %u us\n", number, draws ? "a pass" : "a dispatch", good ? "done" : why, us);
    }
    const uint32_t took = microseconds(), sorting = draws && took > 1;
    struct BroadcomV3D71DrawResult result = {.failed = good ? kBroadcomV3D71DrawDone : draws ? kBroadcomV3D71DrawRendering : kBroadcomV3D71Computing,
                                             .result = good ? 0 : (uint32_t)kIOReturnUnsupported, .binMicroseconds = sorting, .renderMicroseconds = took - sorting};
    if (fails != NULL) {
        result.failed = draws ? kBroadcomV3D71DrawRendering : kBroadcomV3D71Computing;
        result.result = (uint32_t)(faults ? kIOReturnVMError : kIOReturnTimeout);
        result.faultAddress = faults ? 0x1abc000ull + number * 0x1f3000ull : 0;
    }
    memcpy(out, &result, sizeof(result));
    *room = sizeof(result);
    return KERN_SUCCESS;
}

/// For tools/whocopies.m: from now on each call for a pass that draws nothing, as one that copies a texture for sampling, takes so much longer before anything of it is done
static _Atomic useconds_t s_longerCopies;
__attribute__((visibility("default"))) void softLongerCopies(unsigned microseconds)
{
    s_longerCopies = microseconds;
}

void softLater(uint64_t nanoseconds);
/// For the same, with V3DSOFTCLOCK=0: how long each job waits for its turn and how long the GPU works then, and how long the processor needed that has looked at a surface, as when it copies it itself. Microseconds, by
/// which the clock goes on. A job is 'd' if it draws, 'c' if it does not, as one that copies a texture for sampling; and 'a' if the driver only asks what such a copy takes now, on a queue of its own (asksGPU() in
/// BroadcomV3D71Together.m). After that the clock goes on only for its thread, until it is moved for all: whatever is done meanwhile is done beside it
typedef void (*JobTakes)(char kind, unsigned *waits, unsigned *works);
typedef unsigned (*ProcessorTakes)(IOSurfaceRef surface);
static _Thread_local uint64_t t_ahead, t_since; // nanoseconds, and after which move of the clock: 0 is none
static _Atomic uint64_t s_moved;
static _Atomic(JobTakes) s_jobTakes;
static _Atomic(ProcessorTakes) s_processorTakes;
__attribute__((visibility("default"))) void softTakes(JobTakes job, ProcessorTakes processor)
{
    s_jobTakes = job;
    s_processorTakes = processor;
}

/// What a job of this V3D really takes has nothing to do with the microseconds that it says, and the driver would take the rest for waiting (BroadcomV3D71Sooner.h): so that counts only for a test that asks for it
__attribute__((constructor)) static void nobodyIsInLine(void)
{
    setenv("V3DSOONER", "0", 0);
}

/// V3DSOFTTIMES=<file>: a line for each job, when its call began and ended, in microseconds of CLOCK_UPTIME_RAW. V3DSOFTCALLS=<us>: each takes so much longer, as if the way into the kext were so long (tools/pacering.sh)
static kern_return_t timed(io_connect_t connection, uint32_t selector, const void *in, size_t bytes, void *out, size_t *room)
{
    static FILE *times;
    static useconds_t longer;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        times = getenv("V3DSOFTTIMES") != NULL ? fopen(getenv("V3DSOFTTIMES"), "w") : NULL;
        longer = getenv("V3DSOFTCALLS") != NULL ? (useconds_t)atoi(getenv("V3DSOFTCALLS")) : 0;
    });
    if (connection != kConnection || (selector != kBroadcomV3D71Draw && selector != kBroadcomV3D71Compute && selector != kBroadcomV3D71Move)) {
        return structs(connection, selector, in, bytes, out, room);
    }
    const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    const BOOL copies = selector == kBroadcomV3D71Draw && ((const struct BroadcomV3D71Draw *)in)->binEnd - ((const struct BroadcomV3D71Draw *)in)->binStart <= 32;
    const useconds_t more = longer + (copies ? s_longerCopies : 0);
    if (more != 0) {
        usleep(more);
    }
    const kern_return_t result = structs(connection, selector, in, bytes, out, room);
    const JobTakes takes = s_jobTakes;
    if (takes != NULL && result == KERN_SUCCESS) {
        const char kind = strcmp(dispatch_queue_get_label(DISPATCH_CURRENT_QUEUE_LABEL), "BroadcomV3D71 asks the GPU") == 0 ? 'a' : copies ? 'c' : 'd';
        unsigned waits = 0, works = 2;
        takes(kind, &waits, &works);
        struct BroadcomV3D71DrawResult *const told = out;
        told->binMicroseconds = selector == kBroadcomV3D71Draw;
        told->renderMicroseconds = works - told->binMicroseconds;
        if (kind != 'a') {
            softLater((uint64_t)(waits + works) * 1000);
        } else {
            t_ahead = (t_since == s_moved + 1 ? t_ahead : 0) + (uint64_t)(waits + works) * 1000;
            t_since = s_moved + 1;
        }
    }
    if (times != NULL) {
        fprintf(times, "%llu %llu\n", began / 1000, clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000);
        fflush(times);
    }
    return result;
}

static kern_return_t mapped(io_connect_t connection, uint32_t type, task_port_t task, mach_vm_address_t *at, mach_vm_size_t *bytes, IOOptionBits options)
{
    if (connection != kConnection) {
        return IOConnectMapMemory64(connection, type, task, at, bytes, options);
    }
    *at = s_memory[type % kMost].host;
    *bytes = s_memory[type % kMost].bytes;
    return KERN_SUCCESS;
}

static kern_return_t unmapped(io_connect_t connection, uint32_t type, task_port_t task, mach_vm_address_t at)
{
    return connection != kConnection ? IOConnectUnmapMemory64(connection, type, task, at) : KERN_SUCCESS;
}

/// The service to make the device with
uint32_t softService(void)
{
    softgpu_revision(revision());
    atexit_b(^{ fprintf(stderr, "soft: %u jobs, %u failed\n", (unsigned)s_jobs, (unsigned)s_failed);
               if (s_moves != 0) fprintf(stderr, "soft: %u copies by the unit\n", s_moves);
               if (s_refused != 0) fprintf(stderr, "soft: %u copies refused for their shape\n", s_refused); });
    return kService;
}

#define INSTEAD(ours, theirs) \
    __attribute__((used, section("__DATA,__interpose"))) static const struct { const void *own, *systems; } place_##theirs = {(const void *)(ours), (const void *)(theirs)};
/// For tools/again.m: from now on it is so many nanoseconds later, for the driver and the program
static _Atomic uint64_t s_later;
__attribute__((visibility("default"))) void softLater(uint64_t nanoseconds)
{
    s_later += nanoseconds;
    s_moved++;
}

/// V3DSOFTCLOCK=0: for the driver and the program time stands still, but for softLater() and softTakes(). V3DSOFTCLOCK=<n>: it goes n times slower. This V3D takes seconds for a large picture, and what the driver does by the clock (a copy that nobody has sampled for two seconds is
/// stored into no longer) is then done as with a real one: without it the same program had its passes joined in other ways from run to run
static uint64_t slowly(clockid_t clock)
{
    static uint64_t by, from;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        by = getenv("V3DSOFTCLOCK") != NULL ? strtoull(getenv("V3DSOFTCLOCK"), NULL, 0) : 1;
        from = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    });
    const uint64_t now = clock_gettime_nsec_np(clock) + (clock == CLOCK_UPTIME_RAW ? s_later : 0);
    if (by == 0 && clock == CLOCK_UPTIME_RAW) {
        return from + s_later + (t_since == s_moved + 1 ? t_ahead : 0);
    }
    return by <= 1 || clock != CLOCK_UPTIME_RAW ? now : from + (now - from) / by;
}
static IOReturn unlocks(IOSurfaceRef surface, IOSurfaceLockOptions options, uint32_t *seed)
{
    const ProcessorTakes takes = s_processorTakes;
    if (takes != NULL && (options & kIOSurfaceLockReadOnly) != 0) {
        softLater((uint64_t)takes(surface) * 1000);
    }
    return IOSurfaceUnlock(surface, options, seed);
}
/// V3DSOFTFOLDER=<path>: the user's folder for caches is that one
static size_t users(int name, char *to, size_t room)
{
    const char *const said = name == _CS_DARWIN_USER_CACHE_DIR ? getenv("V3DSOFTFOLDER") : NULL;
    return said != NULL ? strlcpy(to, said, room) + 1 : confstr(name, to, room);
}
/// For tools/again.m: there is no memory for the next `many` surfaces of 16 x 16 pixels, such as the driver makes for a test
static _Atomic unsigned s_noSurfaces;
__attribute__((visibility("default"))) void softNoSurfaces(unsigned many)
{
    s_noSurfaces = many;
}
static IOSurfaceRef CF_RETURNS_RETAINED noSurface(CFDictionaryRef properties)
{
    NSDictionary *const asked = (__bridge NSDictionary *)properties;
    if (s_noSurfaces != 0 && [asked[(id)kIOSurfaceWidth] isEqual:@16] && [asked[(id)kIOSurfaceHeight] isEqual:@16]) {
        s_noSurfaces--;
        return NULL;
    }
    return IOSurfaceCreate(properties);
}
/// V3DSOFTDEAF=<n>: macOS has nothing for the next n who want to hear that memory is short
static dispatch_source_t DISPATCH_RETURNS_RETAINED deaf(dispatch_source_type_t type, uintptr_t handle, uintptr_t mask, dispatch_queue_t queue)
{
    static _Atomic int asked;
    if (type == DISPATCH_SOURCE_TYPE_MEMORYPRESSURE && getenv("V3DSOFTDEAF") != NULL && asked++ < atoi(getenv("V3DSOFTDEAF"))) {
        return nil;
    }
    return dispatch_source_create(type, handle, mask, queue);
}
/// V3DSOFTBOOT=<text>: these are the machine's boot arguments, for the driver
static int boots(const char *name, void *old, size_t *length, void *new, size_t bytes)
{
    const char *const said = strcmp(name, "kern.bootargs") == 0 && old != NULL && length != NULL ? getenv("V3DSOFTBOOT") : NULL;
    if (said == NULL || *length <= strlen(said)) {
        return sysctlbyname(name, old, length, new, bytes);
    }
    *length = strlen(said) + 1;
    memcpy(old, said, *length);
    return 0;
}
/// V3DSOFTOTHERS=<n>: the kext says of itself that other programs have the GPU do n jobs a second, beside those of this one; "none": it says nothing, as to a program in a sandbox (tools/programs/pretend.m gives the device a service then)
static CFTypeRef CF_RETURNS_RETAINED property(io_registry_entry_t entry, CFStringRef key, CFAllocatorRef allocator, IOOptionBits options)
{
    if (!CFEqual(key, CFSTR("PerformanceStatistics"))) { // (as BroadcomV3D71Accelerator::publishStatistics() has it: the number stands nowhere else)
        return IORegistryEntryCreateCFProperty(entry, key, allocator, options);
    }
    const char *const said = getenv("V3DSOFTOTHERS") ?: "0";
    sayJobs(NO);
    return strcmp(said, "none") == 0 ? NULL : CFBridgingRetain(@{@"V3DJobs" : @(atomic_load(&s_saidJobs))});
}
INSTEAD(property, IORegistryEntryCreateCFProperty)
INSTEAD(users, confstr)
INSTEAD(noSurface, IOSurfaceCreate)
INSTEAD(deaf, dispatch_source_create)
INSTEAD(boots, sysctlbyname)
INSTEAD(slowly, clock_gettime_nsec_np)
INSTEAD(unlocks, IOSurfaceUnlock)
INSTEAD(openService, IOServiceOpen)
INSTEAD(closeService, IOServiceClose)
INSTEAD(scalars, IOConnectCallScalarMethod)
INSTEAD(timed, IOConnectCallStructMethod)
INSTEAD(mapped, IOConnectMapMemory64)
INSTEAD(unmapped, IOConnectUnmapMemory64)
INSTEAD(uncachedMode, IOSurfaceGetCacheMode)
