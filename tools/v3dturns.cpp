// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  v3dturns.cpp
//
//  v3dturns [seconds] [--faults] [--ranks]: several programs on one GPU, in macOS on the Pi. Copies of this one keep the GPU busy without a
//  pause, one of them with twenty threads, and beside them
//    - one wants a small job done 60 times a second, as WindowServer does: it should wait for one job of each of the others at most;
//    - one makes, maps, writes and frees memory on the connection of a busy one: it should not wait for jobs at all.
//  Before that one program looks for another's memory: no job of its may reach it.
//  With --ranks the one that comes 60 times a second has the high rank, so that it waits for the job that runs and seldom for another one, and
//  one more busy one has the low rank: it must have its turns too.
//  With --faults every 50th job of a busy thread writes where no memory is: that job must fail, and nobody else's. It prints how long
//  each waited, and the kext's own numbers. The jobs are the self-test's program, so no compiler is needed.
//
//  v3dturns --own: jobs write memory that this program has made for them itself, as the plug-in does (kBroadcomV3D71TakesOwnMemory). Each piece is
//  new: it must be zeros at first, then have what the CPU wrote where the job does not write, and what the job wrote where it does, without a
//  word that a cache kept back. And what making and freeing takes, this way and as the kext makes it.
//
//  v3dturns --line, for a V3D 7.1.10: looks for the interrupt line that stays up without a reason. It has jobs and faults, each of which costs a
//  reset, in five orders one after the other, some 1200 resets in two minutes at most, and stops as soon as the line has gone up: then it
//  prints what the kext has noted (V3DLineNotes) and in which order it was. Nothing else should use the GPU meanwhile, or the notes are of its jobs too.
//

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach/mach_vm.h>
#include <mach/memory_entry.h>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>
#include <algorithm>
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <string>
#include <thread>
#include <vector>
#include "BroadcomV3D71Interface.h"
#include "V3DProgram.h"

namespace {

constexpr uint32_t kLanes = 16, kLongGroups = 65535, kShortGroups = 128, kUniforms = 0x800;
std::atomic<bool> over = false;
std::atomic<uint32_t> wrong = 0;
io_service_t service;

double
milliseconds()
{
    return static_cast<double>(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e6;
}

#define CHECK(condition)                                                       \
    do {                                                                       \
        if (!(condition) && wrong++ < 20) {                                    \
            printf("v3dturns: FAILED at line %d: %s\n", __LINE__, #condition); \
        }                                                                      \
    } while (0)

struct Waits {
    std::vector<double> all;
    void
    print(const char *what)
    {
        std::sort(all.begin(), all.end());
        if (all.empty()) {
            printf("%-34s none\n", what);
            return;
        }
        printf("%-34s %6zu times, half within %8.3f ms, 99 %% within %8.3f ms, the longest %8.3f ms\n", what, all.size(), all[all.size() / 2],
               all[all.size() * 99 / 100], all.back());
    }
};

struct Memory {
    uint64_t handle = 0, address = 0, bytes = 0;
    volatile uint32_t *words = nullptr;
};

struct Connection {
    io_connect_t port = IO_OBJECT_NULL;

    bool open() { return IOServiceOpen(service, mach_task_self(), 0, &port) == KERN_SUCCESS; }

    bool
    make(uint64_t bytes, Memory *memory)
    {
        uint64_t out[3] = {};
        uint32_t outputs = 3;
        if (IOConnectCallScalarMethod(port, kBroadcomV3D71CreateBuffer, &bytes, 1, out, &outputs) != KERN_SUCCESS) {
            return false;
        }
        mach_vm_address_t at = 0;
        mach_vm_size_t mapped = 0;
        const bool good = IOConnectMapMemory64(port, static_cast<uint32_t>(out[0]), mach_task_self(), &at, &mapped, kIOMapAnywhere) == KERN_SUCCESS;
        *memory = { out[0], out[1], out[2], reinterpret_cast<volatile uint32_t *>(at) };
        return good;
    }

    /// The same with memory of this program: the kext only holds it in place
    bool
    makeOwn(uint64_t bytes, Memory *memory)
    {
        memory_object_size_t size = bytes;
        mach_port_t entry = MACH_PORT_NULL;
        mach_vm_address_t at = 0;
        if (mach_make_memory_entry_64(mach_task_self(), &size, 0, MAP_MEM_NAMED_CREATE | MAP_MEM_LEDGER_TAGGED | MAP_MEM_WCOMB << 24 | VM_PROT_DEFAULT,
                                      &entry, MACH_PORT_NULL) != KERN_SUCCESS) {
            return false;
        }
        const kern_return_t mapped = mach_vm_map(mach_task_self(), &at, bytes, 0, VM_FLAGS_ANYWHERE, entry, 0, FALSE, VM_PROT_DEFAULT, VM_PROT_DEFAULT,
                                                 VM_INHERIT_NONE);
        mach_port_deallocate(mach_task_self(), entry);
        const uint64_t in[2] = { bytes, at };
        uint64_t out[3] = {};
        uint32_t outputs = 3;
        if (mapped != KERN_SUCCESS || IOConnectCallScalarMethod(port, kBroadcomV3D71CreateBuffer, in, 2, out, &outputs) != KERN_SUCCESS) {
            return false;
        }
        *memory = { out[0], out[1], out[2], reinterpret_cast<volatile uint32_t *>(at) };
        return true;
    }

    bool
    freeOwn(const Memory &memory)
    {
        const bool good = IOConnectCallScalarMethod(port, kBroadcomV3D71FreeBuffer, &memory.handle, 1, nullptr, nullptr) == KERN_SUCCESS;
        return mach_vm_deallocate(mach_task_self(), reinterpret_cast<mach_vm_address_t>(memory.words), memory.bytes) == KERN_SUCCESS && good;
    }

    bool
    free(const Memory &memory)
    {
        IOConnectUnmapMemory64(port, static_cast<uint32_t>(memory.handle), mach_task_self(), reinterpret_cast<mach_vm_address_t>(memory.words));
        return IOConnectCallScalarMethod(port, kBroadcomV3D71FreeBuffer, &memory.handle, 1, nullptr, nullptr) == KERN_SUCCESS;
    }
};

/// The self-test's program, which writes 16 words for each group.
struct Job {
    Connection connection;
    Memory program, target;
    uint32_t groups = 0, rank = kBroadcomV3D71RankOrdinary;

    bool
    prepare(uint32_t count)
    {
        groups = count;
        if (!connection.open() || !connection.make(4096, &program) || !connection.make(4ull * kLanes * groups, &target)) {
            return false;
        }
        for (uint32_t i = 0; i < v3dStorePattern.instructions; i++) {
            program.words[2 * i] = static_cast<uint32_t>(v3dStorePattern.code[i]);
            program.words[2 * i + 1] = static_cast<uint32_t>(v3dStorePattern.code[i] >> 32);
        }
        aim(target.address);
        return true;
    }

    void
    aim(uint64_t address)
    {
        for (uint32_t i = 0; i < v3dStorePattern.uniformCount; i++) {
            const V3DUniform &u = v3dStorePattern.uniforms[i];
            program.words[kUniforms / 4 + i] = u.kind == V3DUniform::kBufferAddress ? static_cast<uint32_t>(address) + u.value : u.value;
        }
    }

    /// The words are as V3DGPU::compute() makes them.
    BroadcomV3D71DrawResult
    run()
    {
        __asm__ volatile("dsb sy");
        const uint32_t code = static_cast<uint32_t>(program.address);
        const BroadcomV3D71Compute compute = {
            .cfg = { groups << 16, 1 << 16, 1 << 16, 1 << 8 | kLanes, groups,
                     code | (v3dStorePattern.singleSegment ? 2u : 0u) | (v3dStorePattern.threads == 4 ? 1u : 0u), code + kUniforms },
            .milliseconds = rank,
        };
        BroadcomV3D71DrawResult result = {};
        size_t size = sizeof(result);
        CHECK(IOConnectCallStructMethod(connection.port, kBroadcomV3D71Compute, &compute, sizeof(compute), &result, &size) == KERN_SUCCESS);
        return result;
    }
};

void
busy(Job &job, bool faults, Waits &waits, double &longest)
{
    for (uint32_t i = 1; !over; i++) {
        const bool bad = faults && i % 50 == 0;
        job.aim(bad ? 0xf0000000 : job.target.address);
        const double from = milliseconds();
        const BroadcomV3D71DrawResult result = job.run();
        waits.all.push_back(milliseconds() - from);
        longest = std::max(longest, result.renderMicroseconds / 1000.0);
        CHECK(bad ? result.result == static_cast<uint32_t>(kIOReturnVMError) : result.failed == kBroadcomV3D71DrawDone);
    }
}

void
steady(Job &job, Waits &waits)
{
    while (!over) {
        for (uint32_t i = 0; i < kLanes * kShortGroups; i++) {
            job.target.words[i] = 0;
        }
        const double from = milliseconds();
        const BroadcomV3D71DrawResult result = job.run();
        waits.all.push_back(milliseconds() - from);
        CHECK(result.failed == kBroadcomV3D71DrawDone);
        bool same = true;
        for (uint32_t i = 0; i < kLanes * kShortGroups; i++) {
            same &= job.target.words[i] == v3dPattern(i);
        }
        CHECK(same);
        usleep(16000);
    }
}

void
memory(Connection &connection, Waits &made, Waits &freed)
{
    for (uint32_t i = 0; !over; i++) {
        Memory m;
        const double from = milliseconds();
        const bool good = connection.make(16384u << i % 6, &m);
        const double then = milliseconds();
        CHECK(good);
        if (!good) {
            usleep(10000);
            continue;
        }
        CHECK(m.words[0] == 0 && m.words[m.bytes / 4 - 1] == 0);
        m.words[0] = i;
        const double before = milliseconds();
        CHECK(connection.free(m));
        made.all.push_back(then - from);
        freed.all.push_back(milliseconds() - before);
        usleep(200);
    }
}

/// One program has a lot of memory, and another writes at the last of its addresses, where it has nothing itself, and then at an address
/// that both have.
void
apart()
{
    BroadcomV3D71Info info = {};
    size_t size = sizeof(info);
    Job job;
    Connection other;
    Memory theirs[8];
    bool ready = job.prepare(kShortGroups) && other.open()
        && IOConnectCallStructMethod(other.port, kBroadcomV3D71GetInfo, nullptr, 0, &info, &size) == KERN_SUCCESS;
    for (Memory &m : theirs) {
        ready = ready && other.make(4 << 20, &m);
    }
    CHECK(ready);
    if (!ready) {
        return;
    }
    constexpr uint32_t kTheirs = 0x0dd0a11e;
    for (Memory &m : theirs) {
        for (uint32_t i = 0; i < kLanes * kShortGroups; i++) {
            m.words[i] = kTheirs;
        }
    }
    const auto untouched = [&] {
        bool same = true;
        for (const Memory &m : theirs) {
            for (uint32_t i = 0; i < kLanes * kShortGroups; i++) {
                same &= m.words[i] == kTheirs;
            }
        }
        return same;
    };
    const bool keeps = (info.works & kBroadcomV3D71KeepsApart) != 0;
    job.aim(theirs[7].address);
    const BroadcomV3D71DrawResult result = job.run();
    const bool kept = untouched();
    printf("a job that writes at another program's address ends with 0x%x at 0x%llx; that memory is %s\n", result.result, result.faultAddress,
           kept ? "as it was" : "CHANGED");
    CHECK(!keeps || (kept && result.result == static_cast<uint32_t>(kIOReturnVMError)));
    if (keeps) {
        CHECK(theirs[0].address <= job.target.address && job.target.address < theirs[7].address); // the same addresses, in both
        job.aim(job.target.address);
        CHECK(job.run().failed == kBroadcomV3D71DrawDone && untouched());
        bool written = true;
        for (uint32_t i = 0; i < kLanes * kShortGroups; i++) {
            written &= job.target.words[i] == v3dPattern(i);
        }
        CHECK(written);
    } else {
        printf("this kext does not keep programs apart\n");
    }
    for (const Memory &m : theirs) {
        CHECK(other.free(m));
    }
    IOServiceClose(other.port);
    IOServiceClose(job.connection.port);
}

/// The kext's own numbers and notes, now
struct Line {
    int64_t times = 0, longestRun = 0, resets = 0;
    bool isUp = false;
    std::string notes;

    static Line
    now()
    {
        usleep(1100000); // the kext renews its numbers once a second
        Line line;
        CFMutableDictionaryRef properties = nullptr;
        IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0);
        if (properties == nullptr) {
            return line;
        }
        const auto numbers = static_cast<CFDictionaryRef>(CFDictionaryGetValue(properties, CFSTR("PerformanceStatistics")));
        const auto number = [&](CFStringRef key) {
            int64_t value = -1;
            const void *found = numbers != nullptr ? CFDictionaryGetValue(numbers, key) : nullptr;
            if (found != nullptr) {
                CFNumberGetValue(static_cast<CFNumberRef>(found), kCFNumberSInt64Type, &value);
            }
            return value;
        };
        line.times = number(CFSTR("V3DInterruptLineUpTimes"));
        line.longestRun = number(CFSTR("V3DInterruptLongestRun"));
        line.resets = number(CFSTR("recoveryCount"));
        line.isUp = number(CFSTR("V3DInterruptLineUp")) == 1;
        for (CFStringRef key : { CFSTR("V3DInterruptLine"), CFSTR("V3DInterruptLineRegisters"), CFSTR("V3DInterruptLineEnd") }) {
            char text[1024];
            const void *found = CFDictionaryGetValue(properties, key);
            if (found != nullptr && CFStringGetCString(static_cast<CFStringRef>(found), text, sizeof(text), kCFStringEncodingUTF8)) {
                line.notes += std::string("  ") + text + "\n";
            }
        }
        CFRelease(properties);
        return line;
    }
};

/// `resets` jobs that fault, with `good` good ones after each and then a pause, for 25 seconds at most
void
faultAndGoOn(Job &job, uint32_t resets, uint32_t good, useconds_t pause)
{
    const double from = milliseconds();
    for (uint32_t i = 0; i < resets && milliseconds() - from < 25000; i++) {
        job.aim(0xf0000000);
        CHECK(job.run().result == static_cast<uint32_t>(kIOReturnVMError));
        job.aim(job.target.address);
        for (uint32_t k = 0; k < good; k++) {
            CHECK(job.run().failed == kBroadcomV3D71DrawDone);
        }
        if (pause != 0) {
            usleep(pause);
        }
    }
}

int
lookForTheLine()
{
    Job job, other;
    if (!job.prepare(kShortGroups) || !other.prepare(kShortGroups)) {
        printf("v3dturns: FAILED: no connection or no memory\n");
        return 1;
    }
    const auto good = [](Job &one, uint32_t count) {
        for (uint32_t i = 0; i < count; i++) {
            CHECK(one.run().failed == kBroadcomV3D71DrawDone);
        }
    };
    const struct {
        const char *what;
        std::function<void()> run;
    } orders[] = {
        { "good jobs alone", [&] { good(job, 20000); } },
        { "one fault among 50 jobs", [&] { faultAndGoOn(job, 300, 49, 0); } },
        { "a fault and a job in turn", [&] { faultAndGoOn(job, 300, 1, 0); } },
        { "a fault, a job and 20 ms of nothing", [&] { faultAndGoOn(job, 300, 1, 20000); } },
        { "faults of one program beside another's good jobs", [&] {
             std::atomic<bool> enough = false;
             std::thread beside([&] { while (!enough) { good(other, 1); } });
             faultAndGoOn(job, 300, 0, 0);
             enough = true;
             beside.join();
         } },
    };
    Line before = Line::now();
    if (before.longestRun < 0) {
        printf("v3dturns: FAILED: this kext does not note down anything about the line\n");
        return 1;
    }
    for (const auto &order : orders) {
        order.run();
        good(job, 2); // the kext looks into it before a job
        Line after = Line::now();
        printf("%-50s %4lld resets, longest run of calls without a reason %lld, line up %lld times\n", order.what, after.resets - before.resets,
               after.longestRun, after.times - before.times);
        if (after.times > before.times) {
            printf("the line went up:\n%s", after.notes.c_str());
            const double from = milliseconds();
            while (milliseconds() - from < 5000) { // no faults: whether it is quiet by itself after a while
                good(job, 1);
                usleep(1000);
            }
            after = Line::now();
            printf("5 s later it is %s:\n%s", after.isUp ? "up" : "quiet", after.notes.c_str());
            break;
        }
        before = after;
    }
    printf("v3dturns: %s\n", wrong == 0 ? "ok" : "FAILED");
    return wrong != 0;
}

/// What one of the programs does: `kind` is busy, low (busy, with the low rank), high (steady, with the high one), faults, memory (busy, and makes and frees memory), crowd (busy with many threads) or steady.
int
program(const char *kind, int seconds)
{
    constexpr uint32_t kCrowd = 20;
    const bool isHigh = strcmp(kind, "high") == 0, isLow = strcmp(kind, "low") == 0, isSteady = isHigh || strcmp(kind, "steady") == 0, faults = strcmp(kind, "faults") == 0;
    const uint32_t count = strcmp(kind, "crowd") == 0 ? kCrowd : 1;
    std::vector<Job> jobs(count);
    for (Job &job : jobs) {
        if (!job.prepare(isSteady ? kShortGroups : kLongGroups)) {
            printf("%s: no connection or no memory\n", kind);
            return 1;
        }
        job.rank = isHigh ? static_cast<uint32_t>(kBroadcomV3D71RankHigh) : isLow ? static_cast<uint32_t>(kBroadcomV3D71RankLow) : job.rank;
    }
    std::vector<Waits> waits(count);
    std::vector<double> longest(count);
    Waits made, freed;
    std::vector<std::thread> threads;
    for (uint32_t i = 0; i < count; i++) {
        threads.emplace_back([&, i] { isSteady ? steady(jobs[i], waits[i]) : busy(jobs[i], faults, waits[i], longest[i]); });
    }
    const bool makes = strcmp(kind, "memory") == 0;
    if (makes) {
        threads.emplace_back([&] { memory(jobs[0].connection, made, freed); });
    }
    sleep(static_cast<unsigned>(seconds));
    over = true;
    for (std::thread &thread : threads) {
        thread.join();
    }
    if (!isSteady) {
        printf("%s: its longest job takes the GPU %.3f ms\n", kind, *std::max_element(longest.begin(), longest.end()));
    }
    CHECK(!waits[0].all.empty());
    waits[0].print(isHigh ? "60 times a second, high: a job" : isLow ? "a busy one, low: a job" : isSteady ? "60 times a second: a job" : faults ? "a busy one, with faults: a job" : count > 1 ? "one of twenty threads: a job" : "a busy one: a job");
    if (makes) {
        made.print("memory made and mapped");
        freed.print("memory freed");
    }
    return wrong != 0;
}

int
ownMemory()
{
    Job job;
    BroadcomV3D71Info info = {};
    size_t size = sizeof(info);
    if (!job.prepare(kShortGroups) || IOConnectCallStructMethod(job.connection.port, kBroadcomV3D71GetInfo, nullptr, 0, &info, &size) != KERN_SUCCESS
        || (info.works & kBroadcomV3D71TakesOwnMemory) == 0) {
        printf("v3dturns: FAILED: no connection, no memory, or a kext that does not take a buffer's memory from its program\n");
        return 1;
    }
    constexpr uint32_t kWritten = kLanes * kShortGroups;
    for (const uint64_t bytes : { 16384ull, 1048576ull }) {
        Waits made[2], freed[2];
        uint32_t stale = 0, lost = 0, missing = 0;
        for (uint32_t round = 0; round < 1000; round++) {
            for (const bool own : { true, false }) {
                Memory m;
                const double from = milliseconds();
                const bool good = own ? job.connection.makeOwn(bytes, &m) : job.connection.make(bytes, &m);
                made[own].all.push_back(milliseconds() - from);
                CHECK(good);
                if (!good) {
                    return 1;
                }
                const uint32_t mark = 0x5a000000 + round;
                for (uint32_t i = 0; i < bytes / 4; i++) {
                    stale += m.words[i] != 0;
                    m.words[i] = mark;
                }
                job.aim(m.address);
                CHECK(job.run().failed == kBroadcomV3D71DrawDone);
                for (uint32_t i = 0; i < bytes / 4; i++) {
                    missing += i < kWritten && m.words[i] != v3dPattern(i);
                    lost += i >= kWritten && m.words[i] != mark;
                }
                const double then = milliseconds();
                CHECK(own ? job.connection.freeOwn(m) : job.connection.free(m));
                freed[own].all.push_back(milliseconds() - then);
            }
        }
        printf("%llu KB: %u words were not zero at first, %u of the CPU's and %u of the job's were lost\n", bytes >> 10, stale, lost, missing);
        CHECK(stale == 0 && lost == 0 && missing == 0);
        made[1].print("made by the program");
        made[0].print("made by the kext");
        freed[1].print("freed, the program's");
        freed[0].print("freed, the kext's");
    }
    // One that the kext holds in two pieces (V3DWirings.h): a job at its beginning, one over the seam and one at its end
    {
        constexpr uint64_t kPiece = 128ull << 20, bytes = kPiece + 16384;
        Memory m;
        const bool good = job.connection.makeOwn(bytes, &m);
        CHECK(good);
        uint32_t missing = 0;
        for (const uint64_t place : { uint64_t(0), kPiece - 4096, bytes - 4ull * kWritten }) {
            if (good) {
                job.aim(static_cast<uint32_t>(m.address + place));
                CHECK(job.run().failed == kBroadcomV3D71DrawDone);
                for (uint32_t i = 0; i < kWritten; i++) {
                    missing += m.words[place / 4 + i] != v3dPattern(i);
                }
            }
        }
        printf("%llu KB, in two pieces: %u of the jobs' words were lost\n", bytes >> 10, missing);
        CHECK(missing == 0 && (!good || job.connection.freeOwn(m)));
    }
    printf("v3dturns: %s\n", wrong == 0 ? "ok" : "FAILED");
    return wrong != 0;
}

} // namespace

int
main(int argc, const char *argv[])
{
    int seconds = 5;
    bool faults = false, ranks = false, line = false, own = false;
    const char *as = nullptr;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--faults") == 0) {
            faults = true;
        } else if (strcmp(argv[i], "--ranks") == 0) {
            ranks = true;
        } else if (strcmp(argv[i], "--line") == 0) {
            line = true;
        } else if (strcmp(argv[i], "--own") == 0) {
            own = true;
        } else if (strcmp(argv[i], "--as") == 0 && i + 1 < argc) {
            as = argv[++i];
        } else {
            seconds = std::max(1, atoi(argv[i]));
        }
    }
    service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("BroadcomV3D71Accelerator"));
    if (service == IO_OBJECT_NULL) {
        printf("v3dturns: FAILED: no kext\n");
        return 1;
    }
    if (as != nullptr) {
        return program(as, seconds);
    }
    if (line) {
        return lookForTheLine();
    }
    if (own) {
        return ownMemory();
    }
    Job small;
    if (!small.prepare(kShortGroups) || small.run().failed != kBroadcomV3D71DrawDone) {
        printf("v3dturns: FAILED: the kext gives no connection, no memory or no GPU\n");
        return 1;
    }
    apart();
    fflush(stdout);
    extern char **environ;
    const std::string time = std::to_string(seconds);
    std::vector<pid_t> children;
    for (const char *kind : { faults ? "faults" : "busy", "memory", "crowd", ranks ? "high" : "steady", "low" }) {
        if (strcmp(kind, "low") == 0 && !ranks) {
            continue;
        }
        const char *const arguments[] = { argv[0], "--as", kind, time.c_str(), nullptr };
        pid_t child = 0;
        CHECK(posix_spawn(&child, argv[0], nullptr, nullptr, const_cast<char *const *>(arguments), environ) == 0);
        children.push_back(child);
    }
    for (const pid_t child : children) {
        int status = 0;
        CHECK(child != 0 && waitpid(child, &status, 0) == child && WIFEXITED(status) && WEXITSTATUS(status) == 0);
    }
    // All properties, a second after the last job
    sleep(1);
    CFMutableDictionaryRef properties = nullptr;
    IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0);
    if (CFTypeRef numbers = properties != nullptr ? CFDictionaryGetValue(properties, CFSTR("PerformanceStatistics")) : nullptr) {
        CFShow(numbers);
    } else {
        printf("no PerformanceStatistics\n");
    }
    if (properties != nullptr) {
        CFRelease(properties);
    }
    printf("v3dturns: %s\n", wrong == 0 ? "ok" : "FAILED");
    return wrong != 0;
}
