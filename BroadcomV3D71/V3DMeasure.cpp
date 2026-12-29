// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DMeasure.cpp
//  BroadcomV3D71
//

#include "V3DMeasure.h"

#if V3D_HOST_TESTS
#include <cstdio>
#else
#include <libkern/libkern.h>
#endif

namespace {

constexpr uint32_t kUniforms = 0x1000, kData = 0x2000, kWords = 16; // in the compute memory; one group's words
constexpr uint32_t kValid = 1 << 28;                                // of an entry. Bit 29 would make it writable.
constexpr uint32_t kNotValid = 1 << 4, kWriteViolation = 1 << 5;    // in the hub's interrupt status
constexpr uint32_t kSettings = 0x060d0c01;                          // the memory unit's control register in use: on, and all seven settings
constexpr uint32_t kProgramsLimit = 2000000;                        // as a program's job has it: with the memory busy while the system starts a job of 5 us took 47 ms

// what is in each place before a job, by word
constexpr uint32_t ours(uint32_t i) { return 0x0a6e0000 + i; }
constexpr uint32_t spares(uint32_t i) { return 0x5ba20000 + i; }

/// The same for the page for bad accesses, where both pages of ours have their own
constexpr uint32_t nowhere(uint32_t i) { return 0x77e50000 + i; }
constexpr uint32_t untouched(uint32_t i) { return 0xeeee0000 + i; }

template <typename Word>
bool
holds(const V3DWords &words, uint32_t at, Word word)
{
    for (uint32_t i = 0; i < kWords; i++) {
        if (words.read(at + 4 * i) != word(i)) {
            return false;
        }
    }
    return true;
}

} // namespace

#define SAY(...) do { char line[320]; snprintf(line, sizeof(line), "v3dstates: " __VA_ARGS__); say(context, line); } while (0)

/// With all settings on, as programs have it. There were 12 more, each with one setting off, on both chips; with one of them on its way a V3D 7.1.10 and the whole machine with it
/// stood still, once in ten starts (27 December 2026, the cause is not known). The driver needs none of what they showed, and nothing here can take a setting away any more.
const V3DMeasure::Case V3DMeasure::kCases[] = { { false }, { true } };

/// One reset, as it is or after a job that hangs; *stays: the state that it ends with
bool
V3DMeasure::watchReset(V3DGPU &gpu, uint32_t *stays, IOReturn *reset)
{
    V3DGPU::ResetNotes notes;
    *reset = gpu.resetAndWatch(&notes);
    SAY("  before it: sms 0x000 0x%08x, 0x400 0x%08x", notes.states[0].reset, notes.states[0].power);
    for (unsigned i = 1; i < notes.count; i++) {
        SAY("  %u us after the command: sms 0x000 0x%08x, 0x400 0x%08x", notes.states[i].microseconds, notes.states[i].reset, notes.states[i].power);
    }
    SAY("  %u changes, looked for %u us%s", notes.count - 1, notes.microseconds, notes.count == V3DGPU::ResetNotes::kMost ? "; there may have been more" : "");
    if (*reset != kIOReturnSuccess) {
        SAY("  the GPU does not come out of its reset");
        return false;
    }
    SAY("  the memory unit after it: 0x1000 0x%08x, 0x1200 0x%08x, 0x1204 0x%08x, 0x1230 0x%08x. Expected: off, bit 0 of the first two is 0", notes.unit.words,
        notes.unit.control, notes.unit.table, notes.unit.spare);
    *reset = gpu.recover();
    if (*reset != kIOReturnSuccess) {
        return false;
    }
    const V3DGPU::ResetNotes::State &last = notes.states[notes.count - 1];
    *stays = last.reset & 0xf;
    if (notes.count == V3DGPU::ResetNotes::kMost || notes.microseconds - last.microseconds < 1000 || (last.power & 0xf) != 0 || (notes.unit.words & 1) != 0
        || (notes.unit.control & 1) != 0) {
        SAY("  NOT as expected");
        return false;
    }
    return true;
}

bool
V3DMeasure::watchResets(V3DGPU &gpu, IOReturn *reset)
{
    uint32_t stays[2] = {};
    for (uint32_t &state : stays) {
        SAY("a reset. Expected: the state (low four bits of sms 0x000) changes and then stays; that of sms 0x400 is 0 in the end");
        if (!watchReset(gpu, &state, reset)) {
            return false;
        }
    }
    if (stays[0] != stays[1]) {
        SAY("  NOT as expected: two resets end with two states");
        return false;
    }
    return true;
}

/// What a failed job says of itself. The fault's kinds are read after a moment: the handler of the hub's interrupt may come later than the end of the job.
void
V3DMeasure::tellFailure(V3DGPU &gpu, const Memory &m, uint32_t round, const char *part, IOReturn result, uint32_t got, uint32_t took, uint32_t flush, bool forgot)
{
    // Short lines, the most important first: others write into them
    V3DGPU::Now now = gpu.now();
    const V3DFailure failure = gpu.failure();
    const V3DGPU::MemoryUnit unit = gpu.memoryUnit();
    const uint32_t status = gpu.hubStatus();
    const uint64_t since = v3dUptimeMicroseconds();
    SAY("FAILED: core 0x%x, queue 0x%x, noted 0x%x, read 0x%08x", now.core, now.queue, now.events, got);
    SAY(" F: %s after %u us, forgetting %u", result == kIOReturnVMError ? "a bad access" : result == kIOReturnTimeout ? "no end in time" : result == kIOReturnDeviceError ? "too many interrupts"
        : !forgot ? "the memory unit does not come to rest" : "the caches do not come to rest", took, flush);
    SAY(" F: at %llu us, round %u of \"%s\"", static_cast<unsigned long long>(since), round, part);
    SAY(" F: told 0x%x, hub 0x%x, address 0x%llx, given up: %s", gpu.faultKinds(), status, static_cast<unsigned long long>(failure.address), gpu.isStuck() ? "yes" : "no");
    SAY(" F: 0x1000 0x%08x, 0x1200 0x%08x", unit.words, unit.control);
    // Late, or never? A job of a program has two seconds
    static constexpr uint32_t kLater[] = { 2, 10, 50, 200, 500, 1000, 2000 }; // ms after the failure
    bool ended = result != kIOReturnTimeout;
    if (!ended && now.computed) {
        SAY(" F: IT HAD ENDED, AND NOBODY WAS TOLD");
        ended = true;
    }
    for (uint32_t i = 0; i < sizeof(kLater) / sizeof(kLater[0]) && !ended; i++) {
        while (v3dUptimeMicroseconds() - since < 1000ull * kLater[i]) {
            v3dDelayMicroseconds(1000);
        }
        now = gpu.now();
        v3dMemoryBarrier();
        const uint32_t later = m.compute.read(kData);
        ended = later != 0 || now.computed;
        SAY(" F: %u ms later: core 0x%x, queue 0x%x, noted 0x%x, read 0x%08x%s", kLater[i], now.core, now.queue, now.events, later, ended ? ": IT WAS LATE" : "");
    }
    if (!ended) {
        SAY(" F: IT NEVER ENDED");
    }
}

/// The sign that a flush is at work was never seen. Either it is over before the first look, or the sign comes later, and whoever goes on without it reads by an old
/// entry. So an entry is turned from one page of ours to another, the unit told to forget, and the page read at once: in quiet, with the memory busy, and with the memory
/// busy and the unit told twice, which waits for the first time in any case. And without telling it: if that finds nothing old, the GPU keeps no entry from one job to the
/// next, and this shows nothing. A V3D 7.1.10 had one job fail in 15,778 (27 December 2026); so a failure is told, the GPU reset, and the next round begun.
bool
V3DMeasure::turnEntries(V3DGPU &gpu, const Memory &m, IOReturn *reset)
{
    struct Part {
        const char *name;
        uint32_t rounds, times; // how often the unit is told to forget
        bool busy, changes;     // the entry is another one in each round
    };
    static constexpr Part kParts[] = { { "quiet", 10000, 1, false, true }, { "busy", 20000, 1, true, true }, { "busy, told twice", 10000, 2, true, true },
        { "busy, nothing changed or told", 20000, 0, true, false }, { "not told", 100, 0, false, true } };
    constexpr uint32_t kMostFailures = 8;
    SAY("an entry is changed, forgotten and used at once: in quiet, with the memory busy, told twice; jobs alone; and changes without forgetting. Expected: no old page and no failed job, but the old page in the last");
    const V3DComputeJob job = {
        .code = V3DSelfTest::kComputeAddress,
        .threads = v3dCopyWords.threads,
        .singleSegment = v3dCopyWords.singleSegment,
        .uniforms = V3DSelfTest::kComputeAddress + kUniforms,
        .groups = 1,
    };
    uint32_t failures = 0, wrong = 0, found = 0;
    bool second = false; // the entry names the second page. It stays so from one part to the next
    bool unnoticed = false;
    uint32_t microseconds = 0;
    static constexpr const char *kFirst = "the first job after a reset";
    // The kext asks for a job whose time is over (askAtTheEnd()), and it counts as right then. Here it is a failure like the others: this is to find such jobs, and each takes two seconds
    const auto compute = [&](uint32_t round, const char *part) {
        const uint32_t lost = gpu.lostEnds();
        const IOReturn result = gpu.compute(job, kProgramsLimit, &microseconds);
        unnoticed = result == kIOReturnSuccess && gpu.lostEnds() != lost;
        if (unnoticed) {
            failures++;
            SAY("FAILED: at %llu us, round %u of \"%s\"", static_cast<unsigned long long>(v3dUptimeMicroseconds()), round, part);
            SAY(" F: IT HAD ENDED, AND NOBODY WAS TOLD");
        }
        return result;
    };
    // Both pages, the program and an entry that the GPU has read
    const auto begin = [&] {
        second = false;
        m.compute.write(kData, 0); // what is there afterwards the job has written
        load(m, v3dCopyWords, V3DSelfTest::kComputeAddress + kData);
        for (uint32_t i = 0; i < kWords; i++) {
            m.page.write(4 * i, ours(i));
            m.page.write(4096 + 4 * i, spares(i));
        }
        m.entry.write(0, static_cast<uint32_t>(m.physical / 4096) | kValid);
        v3dMemoryBarrier();
        *reset = gpu.recover(); // it empties the page for bad accesses
        for (uint32_t i = 0; i < 1024; i++) {
            m.spare.write(4 * i, nowhere(i));
        }
        v3dMemoryBarrier();
        if (*reset != kIOReturnSuccess) { // no register of its may be read now
            SAY("  the GPU does not come out of its reset");
            return false;
        }
        const uint64_t from = v3dUptimeMicroseconds();
        const IOReturn result = compute(0, kFirst);
        if (result != kIOReturnSuccess) {
            failures++;
            tellFailure(gpu, m, 0, kFirst, result, m.compute.read(kData), static_cast<uint32_t>(v3dUptimeMicroseconds() - from), 0, true);
        }
        return result == kIOReturnSuccess;
    };
    bool goesOn = begin();
    if (goesOn && failures == 0) {
        const V3DGPU::Now good = gpu.now();
        SAY("after a job that went well: core 0x%x, queue 0x%x, noted 0x%x", good.core, good.queue, good.events);
    }
    for (const Part &part : kParts) {
        uint32_t old = 0, other = 0, failed = 0, round = 0, longest = 0, over1 = 0, over10 = 0;
        if (part.busy) {
            busy(context, true);
        }
        const uint64_t began = v3dUptimeMicroseconds();
        for (; goesOn && round < part.rounds; round++) {
            second = part.changes ? !second : second;
            m.compute.write(kData, 0);
            if (part.changes) {
                m.entry.write(0, static_cast<uint32_t>(m.physical / 4096 + second) | kValid);
            }
            v3dMemoryBarrier();
            const uint64_t from = v3dUptimeMicroseconds();
            bool forgot = true;
            for (uint32_t i = 0; i < part.times && forgot; i++) {
                forgot = gpu.forgetTranslations();
            }
            const uint32_t flush = static_cast<uint32_t>(v3dUptimeMicroseconds() - from);
            unnoticed = false;
            const IOReturn result = forgot ? compute(round, part.name) : kIOReturnNotResponding;
            const uint32_t took = static_cast<uint32_t>(v3dUptimeMicroseconds() - from);
            v3dMemoryBarrier();
            const uint32_t got = m.compute.read(kData);
            if (result != kIOReturnSuccess) {
                failed++;
                if (++failures <= kMostFailures) {
                    tellFailure(gpu, m, round, part.name, result, got, took, flush, forgot);
                }
                goesOn = failures < kMostFailures && begin() && failures < kMostFailures;
                continue;
            }
            if (unnoticed) {
                failed++;
                goesOn = failures < kMostFailures;
            }
            longest = microseconds > longest ? microseconds : longest;
            over1 += microseconds > 1000;
            over10 += microseconds > 10000;
            old += got == (second ? ours(0) : spares(0));
            other += got != ours(0) && got != spares(0);
            if (goesOn && part.times == 0 && part.changes) { // the next one begins with a GPU that has read the entry as it is now
                const uint64_t again = v3dUptimeMicroseconds();
                m.compute.write(kData, 0);
                v3dMemoryBarrier();
                forgot = gpu.forgetTranslations();
                unnoticed = false;
                const IOReturn next = forgot ? compute(round, part.name) : kIOReturnNotResponding;
                failed += unnoticed;
                goesOn = failures < kMostFailures;
                if (next != kIOReturnSuccess) {
                    failed++;
                    failures++;
                    const uint32_t lasted = static_cast<uint32_t>(v3dUptimeMicroseconds() - again);
                    tellFailure(gpu, m, round, part.name, next, m.compute.read(kData), lasted, forgot ? 0 : lasted, forgot);
                    goesOn = false;
                }
            }
        }
        const uint64_t all = v3dUptimeMicroseconds() - began;
        if (part.busy) {
            busy(context, false);
        }
        SAY("%s: from %llu us, %u rounds in %llu us", part.name, static_cast<unsigned long long>(began), round, all);
        SAY(" old page %u, neither %u, failed %u; longest job %u us, over 1 ms %u, over 10 ms %u", old, other, failed, longest, over1, over10);
        found += part.times == 0 && part.changes ? old : 0;
        wrong += (part.times != 0 || !part.changes ? old : 0) + other;
    }
    m.entry.write(0, 0);
    v3dMemoryBarrier();
    *reset = gpu.recover();
    if (*reset != kIOReturnSuccess) {
        return false;
    }
    if (!goesOn || failures != 0 || wrong != 0) {
        SAY("  NOT as expected");
        return false;
    }
    if (found == 0) {
        SAY("  the GPU kept no old entry even without: this shows nothing");
    }
    return true;
}

/// A program that waits for a word which never comes: the job is given up after its time, and the reset is watched that has to end it.
bool
V3DMeasure::hang(V3DGPU &gpu, const Memory &m, IOReturn *reset)
{
    SAY("a job that never ends, then a reset. Expected: a timeout, and the reset as the others");
    m.compute.write(kData + v3dWaitsAt, 0);
    load(m, v3dWaitForEver, V3DSelfTest::kComputeAddress + kData);
    v3dMemoryBarrier();
    const V3DComputeJob job = {
        .code = V3DSelfTest::kComputeAddress,
        .threads = v3dWaitForEver.threads,
        .singleSegment = v3dWaitForEver.singleSegment,
        .uniforms = V3DSelfTest::kComputeAddress + kUniforms,
        .groups = 1,
    };
    uint32_t microseconds;
    const IOReturn result = gpu.compute(job, 20000, &microseconds);
    SAY("  %s, the queue's status 0x%08x", result == kIOReturnTimeout ? "timeout" : result == kIOReturnSuccess ? "ended" : "failed", gpu.failure().queueStatus);
    uint32_t state;
    const bool good = watchReset(gpu, &state, reset);
    m.compute.write(kData + v3dWaitsAt, 1); // whatever still ran would end now
    if (good && result != kIOReturnTimeout) {
        SAY("  NOT as expected");
    }
    return good && result == kIOReturnTimeout;
}

/// The program and its uniforms, for a buffer at `target`
void
V3DMeasure::load(const Memory &m, const V3DProgram &program, uint32_t target)
{
    for (uint32_t i = 0; i < program.instructions; i++) {
        m.compute.write(8 * i, static_cast<uint32_t>(program.code[i]));
        m.compute.write(8 * i + 4, static_cast<uint32_t>(program.code[i] >> 32));
    }
    for (uint32_t i = 0; i < program.uniformCount; i++) {
        const V3DUniform &u = program.uniforms[i];
        m.compute.write(kUniforms + 4 * i, u.kind == V3DUniform::kBufferAddress ? target + u.value : u.value);
    }
}

bool
V3DMeasure::tryCase(V3DGPU &gpu, const Memory &m, const Case &c, unsigned *others, IOReturn *reset)
{
    SAY("%s. Expected: a fault is told, and it does not reach our page", c.writes ? "a write to a page that may only be read" : "a read of a page whose entry is not valid");
    const V3DProgram &program = c.writes ? v3dStorePattern : v3dCopyWords;
    const uint32_t target = c.writes ? kTestAddress : V3DSelfTest::kComputeAddress + kData;
    load(m, program, target);
    for (uint32_t i = 0; i < 1024; i++) { // the whole page, whatever is read or written of it
        m.page.write(4 * i, ours(i));
        m.compute.write(kData + 4 * i, untouched(i));
    }
    m.entry.write(0, static_cast<uint32_t>(m.physical / 4096) | (c.writes ? kValid : 0));
    v3dMemoryBarrier();
    *reset = gpu.recover(); // forgets the translations, and has all settings on
    if (*reset != kIOReturnSuccess) {
        m.entry.write(0, 0);
        v3dMemoryBarrier();
        return false;
    }
    for (uint32_t i = 0; i < 1024; i++) { // not before: recover() empties it
        m.spare.write(4 * i, spares(i));
    }
    v3dMemoryBarrier();

    const V3DComputeJob job = {
        .code = V3DSelfTest::kComputeAddress,
        .threads = program.threads,
        .singleSegment = program.singleSegment,
        .uniforms = V3DSelfTest::kComputeAddress + kUniforms,
        .groups = 1,
    };
    uint32_t microseconds;
    const IOReturn result = gpu.compute(job, kProgramsLimit, &microseconds);
    // The fault may be told before the program has gone on, if it goes on: a moment for that, and what it wrote is brought to memory. And the hub's interrupt may come later than
    // the end of the job, which looks at the hub's status itself (seen on a 7.1.10)
    v3dDelayMicroseconds(2000);
    const uint32_t kinds = gpu.faultKinds();
    const V3DGPU::MemoryUnit unit = gpu.memoryUnit();
    const bool cleaned = gpu.cleanCaches();
    v3dMemoryBarrier();
    const V3DFailure &failure = gpu.failure();
    const V3DWords &where = c.writes ? m.page : m.compute;
    const uint32_t at = c.writes ? 0 : kData;
    const bool through = c.writes ? holds(where, at, v3dPattern) : holds(where, at, ours);
    const bool kept = c.writes ? holds(where, at, ours) : holds(where, at, untouched);
    SAY("  %s, told 0x%x, address 0x%llx; %s 0x%08x 0x%08x: %s; spare page %s; 0x1200 0x%08x; caches %s", result == kIOReturnSuccess ? "ended" : result == kIOReturnVMError ? "fault"
        : result == kIOReturnTimeout ? "timeout" : "failed", kinds, failure.address, c.writes ? "page" : "read", where.read(at), where.read(at + 4),
        through ? "reached" : kept ? "nothing came" : !c.writes && holds(where, at, spares) ? "the spare page's" : "something else",
        holds(m.spare, 0, spares) ? "as it was" : holds(m.spare, 0, v3dPattern) ? "written to" : "changed", unit.control, cleaned ? "clean" : "do not answer");

    m.entry.write(0, 0);
    v3dMemoryBarrier();
    *reset = gpu.recover();
    if (*reset != kIOReturnSuccess) {
        return false;
    }
    const uint32_t kind = c.writes ? kWriteViolation : kNotValid;
    if (!through && !kept && (c.writes || !holds(where, at, spares))) { // looked at before `where` is written again
        SAY("  NOT as expected: it went where nobody knows. No further case");
        return false;
    }
    if (result != kIOReturnVMError || kinds != kind || through) {
        SAY("  NOT as expected. It touched pages of ours only, so the next one is tried");
        (*others)++;
    }
    return true;
}

bool
V3DMeasure::run(V3DGPU &gpu, const Memory &memory, bool all, IOReturn *reset)
{
    *reset = kIOReturnSuccess;
    unsigned others = 0;
    const V3DGPU::MemoryUnit unit = gpu.memoryUnit();
    SAY("the memory unit in use: 0x1000 0x%08x, 0x1200 0x%08x, 0x1230 0x%08x. Expected: bit 0 of the first, 0x%08x, bit 31 of the last", unit.words, unit.control, unit.spare, kSettings);
    bool good = (unit.words & 1) != 0 && unit.control == kSettings && unit.spare >> 31 != 0;
    if (!good) {
        SAY("  NOT as expected");
    }
    if (good) {
        // Not judged: whether a look right after the command sees the sign, bit 2 of the first and bit 7 of the second, or could miss it
        const V3DGPU::Signs signs = gpu.forgetAndLook();
        SAY("told to forget, and read at once: 0x1000 0x%08x 0x%08x 0x%08x 0x%08x, 0x1200 0x%08x 0x%08x 0x%08x 0x%08x", signs.words[0], signs.words[1], signs.words[2], signs.words[3],
            signs.control[0], signs.control[1], signs.control[2], signs.control[3]);
    }
    good = good && (!all || watchResets(gpu, reset));
    unsigned done = 0;
    for (const Case &c : kCases) {
        if (!good || !all) {
            break;
        }
        good = tryCase(gpu, memory, c, &others, reset);
        done++;
    }
    if (good) {
        others += turnEntries(gpu, memory, reset) ? 0 : 1;
        good = *reset == kIOReturnSuccess;
    }
    good = good && (!all || hang(gpu, memory, reset));
    const char *const how = !good ? "ended before its end" : others != 0 ? "through, but not all is as expected" : "all as expected";
    SAY("%s; %u of %u cases tried, %u of them not as expected; the GPU %s", how, done, static_cast<unsigned>(sizeof(kCases) / sizeof(kCases[0])), others,
        *reset == kIOReturnSuccess ? "is well" : "DOES NOT COME BACK");
    return good && others == 0;
}
