// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  Tests.cpp
//
//  The driver's hardware code against the model. tools/test.sh builds and runs it.
//

#include <algorithm>
#include <atomic>
#include <cstdio>
#include <cstring>
#include <random>
#include <thread>
#include <vector>
#include "Model.h"
#include "Held.h"
#include "Lines.h"
#include "Sharing.h"
#include "V3DAddressSpace.h"
#include "V3DBudget.h"
#include "V3DIdentity.h"
#include "V3DMeasure.h"
#include "V3DOpens.h"
#include "V3DProgram.h"
#include "V3DSelfTest.h"
#include "V3DWindows.h"
#include "V3DHolding.h"
#include "V3DWirings.h"

#pragma mark - Bring-up. The model stops the test if the hub or the core is read too early.

static IOReturn
identify(Model &m, V3DIdentity *identity)
{
    const IOReturn result = m.powerUp();
    return result != kIOReturnSuccess ? result : identity->read(Model::words(Model::kHub), Model::words(Model::kCore));
}

static void
aPi5ComesUp()
{
    Model m;
    V3DIdentity i;
    CHECK(identify(m, &i) == kIOReturnSuccess);
    CHECK(i.patch == 7 && i.cores == 1 && i.slices == 4 && i.qpus == 16 && i.tmusPerSlice == 1);
    CHECK(i.virtualBits == 36 && i.physicalBits == 36);
    CHECK(m.pmWrites == std::vector<uint32_t>{ 0x5a001040 }); // the other bits of the register stay
}

static void
aReleasedResetLineIsLeftAlone()
{
    Model m;
    m.resetLineReleased = true;
    CHECK(m.powerUp() == kIOReturnSuccess && m.pmWrites.empty());
}

static void
aFirmwareThatDoesNotHelpStopsBringUp()
{
    Model silent;
    silent.firmwareIsSilent = true;
    CHECK(silent.powerUp() == kIOReturnTimeout && !silent.powered);
    Model without;
    without.firmwareHasNoClock = true;
    CHECK(without.powerUp() == kIOReturnNotReady && !without.powered);
}

static void
aStuckPowerControllerStopsBringUp()
{
    Model m;
    m.smsStuckAt = 1;
    CHECK(m.powerUp() == kIOReturnTimeout && !m.running);
    CHECK(m.microseconds < 450000); // and not for long
    Model resetting;
    resetting.smsStuckAt = 0xb0; // idle for the power controller, until the reset hangs
    CHECK(resetting.powerUp() == kIOReturnSuccess);
    resetting.smsStuckAt = 0xb;
    CHECK(v3dReset(Model::words(Model::kSMS)) == kIOReturnTimeout);
}

static void
anotherGPUIsRefused()
{
    Model m;
    m.coreIdent0 = 0x04443356;
    V3DIdentity i;
    CHECK(identify(m, &i) == kIOReturnUnsupported && i.coreWords[0] == 0x04443356);
}

static void
aStartThatFailsTwiceIsTriedAgain()
{
    V3DIdentity i;
    V3DStart::Report report;
    const auto isUp = [&](Model &m, unsigned tries, V3DStart::Step failed) {
        CHECK(m.start(&i, &report) == kIOReturnSuccess);
        CHECK(report.tries == tries && report.failedAt == V3DStart::kDone && report.firstFailure == failed);
        CHECK(i.patch == 7 && i.qpus == 16 && m.running && m.microseconds < tries * 700000);
    };
    {
        Model m;
        isUp(m, 1, V3DStart::kDone);
        CHECK(m.pmWrites == std::vector<uint32_t>{ 0x5a001040 } && m.microseconds < 5000);
    }
    {
        Model m;
        m.failingPower = 2;
        isUp(m, 3, V3DStart::kPower);
        CHECK(report.first == kIOReturnTimeout && m.pmWrites.size() == 1); // the line is let go of once, and never pulled again
    }
    {
        Model m;
        m.failingResets = 2;
        isUp(m, 3, V3DStart::kPower);
        CHECK(report.first == kIOReturnTimeout);
    }
    {
        Model m;
        m.wrongIdentities = 2;
        isUp(m, 3, V3DStart::kIdentity);
    }
    {
        Model m;
        m.busyFirmware = 2;
        isUp(m, 3, V3DStart::kClock);
        CHECK(m.pmWrites.size() == 1); // the GPU was not touched before
    }
    {
        Model m; // one of each
        m.busyFirmware = m.failingPower = m.failingResets = m.wrongIdentities = 1;
        isUp(m, 5, V3DStart::kClock);
    }
}

/// The start argument v3dbusy, with a firmware and, as in QEMU, without
static void
aStartCanBeMadeToFail()
{
    const auto starts = [](Model &m, uint32_t busy, bool hasFirmware, V3DStart::Report *report, uint32_t *hertz) {
        V3DIdentity i;
        V3DBusyFirmware test = { .firmware = hasFirmware ? Model::firmware : nullptr, .context = &m, .busy = busy };
        m.clocked = !hasFirmware;
        const V3DStart start = { .firmware = V3DBusyFirmware::ask, .context = &test, .pm = Model::words(Model::kPM), .sms = Model::words(Model::kSMS),
                                 .hub = Model::words(Model::kHub), .core = Model::words(Model::kCore) };
        return start.run(hertz, &i, report);
    };
    for (bool hasFirmware : { true, false }) {
        for (uint32_t busy : { 0u, 2u, V3DStart::kTries - 1, V3DStart::kTries + 0u, ~0u }) {
            Model m;
            V3DStart::Report report;
            uint32_t hertz = 0;
            const IOReturn result = starts(m, busy, hasFirmware, &report, &hertz);
            const bool works = busy < V3DStart::kTries;
            CHECK(result == (works ? kIOReturnSuccess : kIOReturnBusy) && report.tries == (works ? busy + 1 : V3DStart::kTries));
            CHECK(hertz == (works ? hasFirmware ? 960000000u : 1 : 0) && m.powered == works);
            CHECK(report.failedAt == (works ? V3DStart::kDone : V3DStart::kClock));
        }
    }
}

/// The model stops the test if the hub or the core is read without power.
static void
aStartThatFailsEachTimeEnds()
{
    V3DIdentity i;
    V3DStart::Report report;
    Model silent;
    silent.firmwareIsSilent = true;
    CHECK(silent.start(&i, &report) == kIOReturnTimeout && report.failedAt == V3DStart::kClock && report.tries == V3DStart::kTries && !silent.powered);
    Model dead;
    dead.smsStuckAt = 1;
    CHECK(dead.start(&i, &report) == kIOReturnTimeout && report.failedAt == V3DStart::kPower && report.tries == V3DStart::kTries && !dead.running);
    CHECK(dead.microseconds < 3000000 && i.hubWords[0] == 0);
    Model other;
    other.coreIdent0 = 0x04443356;
    CHECK(other.start(&i, &report) == kIOReturnUnsupported && report.failedAt == V3DStart::kIdentity && i.coreWords[0] == 0x04443356);
}

#pragma mark - Memory

static void
onlyFreeWholePagesInReachAreMapped()
{
    Model m;
    CHECK(m.memory.tables().load(m.own) != 0);
    const uint64_t physical = 0x123454000;
    CHECK(m.memory.tables().map(m.own, 0x1000, physical, 0x2000, true) == kIOReturnSuccess);
    CHECK(m.entry(m.own, 0x2000) == 0x30123455); // valid, writable, the second page
    CHECK(m.memory.tables().map(m.own, 0x2000, physical, 0x1000, true) == kIOReturnBusy);
    CHECK(m.memory.tables().map(m.own, 0x800, physical, 0x1000, true) == kIOReturnNotAligned);
    CHECK(m.memory.tables().map(m.own, 0x8000, physical + 8, 0x1000, true) == kIOReturnNotAligned);
    CHECK(m.memory.tables().map(m.own, 0x8000, physical, 0, true) == kIOReturnNotAligned);
    CHECK(m.memory.tables().map(m.own, 0, physical, 0x1000, true) == kIOReturnNoSpace); // null
    CHECK(m.memory.tables().map(m.own, 0xfffff000, physical, 0x2000, true) == kIOReturnNoSpace);
    CHECK(m.memory.tables().map(m.own, 0x8000, (1ull << 36) - 0x1000, 0x2000, true) == kIOReturnNoSpace);
    CHECK(m.memory.tables().map(m.own, 0x8000, ~0xfffull, 0x1000, true) == kIOReturnNoSpace);
    CHECK(m.memory.tables().map(m.own, 0xfffff000, physical, 0x1000, false) == kIOReturnSuccess); // the last one, read-only
    CHECK(m.entry(m.own, 0xfffff000) == 0x10123454);
}

static void
unmappedPagesCanBeMappedAgain()
{
    Model m;
    CHECK(m.memory.tables().load(m.own) != 0);
    CHECK(m.memory.tables().map(m.own, 0x4000, 0x100000, 0x4000, true) == kIOReturnSuccess);
    CHECK(m.memory.tables().unmap(m.own, 0x5000, 0x2000) == kIOReturnSuccess);
    CHECK(m.entry(m.own, 0x4000) == 0x30000100 && m.entry(m.own, 0x5000) == 0 && m.entry(m.own, 0x6000) == 0
          && m.entry(m.own, 0x7000) == 0x30000103);
    CHECK(m.memory.tables().map(m.own, 0x5000, 0x200000, 0x2000, false) == kIOReturnSuccess);
    CHECK(m.memory.tables().unmap(m.own, 0x5000, 0x800) == kIOReturnNotAligned && m.memory.tables().unmap(m.own, 0x5000, 0) == kIOReturnNotAligned);
    CHECK(m.memory.tables().unmap(m.own, 0, 0x1000) == kIOReturnNoSpace && m.memory.tables().unmap(m.own, 0xfffff000, 0x2000) == kIOReturnNoSpace);
    CHECK(m.memory.tables().unmap(m.own, 0xfffff000, 0x1000) == kIOReturnSuccess); // nothing was there
}

static void
addressesAreGivenOnceAndTheLowestFirst()
{
    const uint32_t unit = V3DAddressSpace::kUnit, first = 0x02000000;
    std::vector<uint64_t> map(V3DAddressSpace::kMapWords);
    V3DAddressSpace space(map.data(), first);
    CHECK(space.allocate(0) == 0);
    const uint32_t a = space.allocate(1), b = space.allocate(3 * unit), c = space.allocate(unit + 1);
    CHECK(a == first && b == first + unit && c == first + 4 * unit && space.allocatedBytes() == 6 * unit);
    CHECK(space.free(b, 3 * unit) == kIOReturnSuccess);
    CHECK(space.free(b, unit) == kIOReturnBadArgument);                      // twice
    CHECK(space.free(c, 3 * unit) == kIOReturnBadArgument);                  // more than was taken: nothing is freed
    CHECK(space.free(c + 1, unit) == kIOReturnBadArgument && space.free(0, unit) == kIOReturnBadArgument); // the kext's own
    CHECK(space.allocatedBytes() == 3 * unit);
    CHECK(space.allocate(4 * unit) == first + 6 * unit);                     // does not fit the hole of three
    CHECK(space.allocate(2 * unit) == b && space.allocate(unit) == b + 2 * unit);
    // all that is left, and then no more
    const uint64_t rest = (1ull << 32) - first - space.allocatedBytes();
    CHECK(space.allocate(rest + unit) == 0);
    const uint32_t last = space.allocate(rest);
    CHECK(last == first + 10 * unit && space.allocate(1) == 0 && space.allocatedBytes() == (1ull << 32) - first);
    CHECK(space.free(last, rest) == kIOReturnSuccess && space.allocate(unit) == last);
    CHECK(space.free(0xffffc000, 2 * unit) == kIOReturnBadArgument);         // past the end
    V3DAddressSpace none;
    CHECK(none.allocate(unit) == 0 && none.free(first, unit) == kIOReturnBadArgument);
}

/// Words of 64 units and parts of 1024 entries are only how it is done: against a list of units and one of pages, at random
static void
memoryIsWhereAListOfItSays()
{
    const uint32_t unit = V3DAddressSpace::kUnit, first = 0x02000000, page = V3DTables::kPage;
    std::minstd_rand random(1);
    {
        constexpr uint32_t kSome = 1000; // units that are used here
        std::vector<uint64_t> map(V3DAddressSpace::kMapWords);
        V3DAddressSpace space(map.data(), first);
        std::vector<bool> taken(kSome);
        for (int round = 0; round < 20000; round++) {
            const uint32_t count = 1 + random() % (round % 8 == 0 ? 200 : 9);
            if (random() % 2 != 0) {
                uint32_t at = 0, run = 0;
                while (at + run < kSome && run < count) {
                    if (taken[at + run]) {
                        at += run + 1;
                        run = 0;
                    } else {
                        run++;
                    }
                }
                if (run < count) {
                    continue; // it would lie behind the ones that are looked at
                }
                CHECK(space.allocate(static_cast<uint64_t>(count) * unit - random() % unit) == first + at * unit);
                std::fill_n(taken.begin() + at, count, true);
            } else {
                const uint32_t at = random() % (kSome - count + 1);
                const bool all = std::count(taken.begin() + at, taken.begin() + at + count, true) == count;
                CHECK(space.free(first + at * unit, static_cast<uint64_t>(count) * unit) == (all ? kIOReturnSuccess : kIOReturnBadArgument));
                if (all) {
                    std::fill_n(taken.begin() + at, count, false);
                }
            }
            CHECK(space.allocatedBytes() == static_cast<uint64_t>(std::count(taken.begin(), taken.end(), true)) * unit);
        }
    }
    Model m;
    m.prepare();
    constexpr uint32_t kSome = 3000; // pages from the last before a part: over three borders
    const uint32_t from = 0x02400000 - page;
    std::vector<uint32_t> entries(kSome);
    // the piece below the kernel's memory, of which the registry says how much the GPU was given: V3DMappedPagesLow
    constexpr uint32_t kLow = 30000, kLowEnd = 50000;
    const uint64_t before = m.memory.tables().mapped();
    CHECK(m.memory.tables().mappedLow() == 0);
    m.memory.tables().setLow(0x100000000ull + static_cast<uint64_t>(kLow) * page, static_cast<uint64_t>(kLowEnd - kLow) * page);
    uint64_t mapped = 0, low = 0;
    for (int round = 0; round < 1000; round++) {
        const uint32_t count = 1 + random() % (round % 4 == 0 ? 2500 : 40), at = random() % (kSome - count + 1);
        const uint32_t address = from + at * page;
        if (random() % 2 != 0) {
            const uint32_t place = random() % 100000;
            const bool writable = random() % 2 != 0;
            const bool free = std::count(entries.begin() + at, entries.begin() + at + count, 0) == count;
            CHECK(m.memory.tables().map(m.own, address, 0x100000000ull + static_cast<uint64_t>(place) * page, count * page, writable)
                  == (free ? kIOReturnSuccess : kIOReturnBusy));
            for (uint32_t i = 0; free && i < count; i++) {
                entries[at + i] = (writable ? 3u : 1u) << 28 | (0x100000 + place + i);
                mapped++;
                low += place + i >= kLow && place + i < kLowEnd;
            }
        } else {
            CHECK(m.memory.tables().unmap(m.own, address, count * page) == kIOReturnSuccess);
            std::fill_n(entries.begin() + at, count, 0);
        }
        for (uint32_t i = 0; i < kSome; i++) {
            CHECK(m.entry(m.own, from + i * page) == entries[i]);
        }
    }
    CHECK(m.memory.tables().unmap(m.own, from, kSome * page) == kIOReturnSuccess);
    CHECK(mapped != 0 && low != 0 && low < mapped && m.memory.tables().mapped() == before + mapped && m.memory.tables().mappedLow() == low);
}

#pragma mark - Jobs

static V3DSelfTest
selfTest(Model &m)
{
    V3DSelfTest test;
    m.prepare();
    const V3DSelfTest::Step step = test.run(m.gpu, m.patch, Model::words(Model::kCompute), Model::words(Model::kWork), Model::words(Model::kPicture));
    CHECK(step == test.step);
    return test;
}

static void
theSelfTestPassesWithOneReset()
{
    Model m;
    const V3DSelfTest t = selfTest(m);
    CHECK(t.step == V3DSelfTest::kPassed);
    CHECK(m.resets == 1 && m.hubInterrupts == 1 && m.coreInterrupts == 4); // two jobs, two halves of a picture
    CHECK((t.samples[0] >> 16 & 0xff) > 200 && (t.samples[1] >> 8 & 0xff) > 200 && (t.samples[2] & 0xff) > 200); // red, green, blue
    CHECK(t.samples[3] == V3DScene::kBackground && t.painted > 18000 && t.painted < 18700);
}

/// V3D 7.1.10, in later Pi 5s: found when the self-test refused one for its colours
static void
aLaterPi5PassesToo()
{
    Model later;
    later.patch = 10;
    V3DIdentity i;
    CHECK(identify(later, &i) == kIOReturnSuccess && i.patch == 10 && i.slices == 3 && i.qpus == 12);
    Model m;
    m.patch = 10;
    V3DSelfTest t = selfTest(m);
    CHECK(t.step == V3DSelfTest::kPassed && t.painted > 18000 && t.painted < 18700);
    // and with the record of the other one it is that very picture
    Model wrong;
    wrong.patch = 10;
    wrong.prepare();
    CHECK(t.run(wrong.gpu, 7, Model::words(Model::kCompute), Model::words(Model::kWork), Model::words(Model::kPicture)) == V3DSelfTest::kPicture);
    CHECK((t.samples[0] >> 8 & 0xff) > 200 && t.samples[0] >> 24 < 20 && t.samples[2] >> 24 > 200);
}

static void
aLostInterruptIsToldFromAJobThatHangs()
{
    Model lost;
    lost.noInterrupts = true;
    V3DSelfTest t = selfTest(lost);
    CHECK(t.step == V3DSelfTest::kCompute && t.result == kIOReturnTimeout && t.failure.coreStatus == 1 << 6);
    Model hangs;
    hangs.neverDone = true;
    t = selfTest(hangs);
    CHECK(t.step == V3DSelfTest::kCompute && t.result == kIOReturnTimeout && t.failure.coreStatus == 0);
}

/// After the self-test a job whose interrupt is lost is right all the same, when its time is over; one that hangs is not
static void
aJobThatEndedUnnoticedIsRight()
{
    Model m;
    V3DSelfTest t = selfTest(m);
    CHECK(t.step == V3DSelfTest::kPassed);
    const V3DComputeJob job = { .code = V3DSelfTest::kComputeAddress, .threads = v3dStorePattern.threads, .singleSegment = v3dStorePattern.singleSegment,
        .uniforms = V3DSelfTest::kComputeAddress + 0x1000, .groups = 128 };
    uint32_t microseconds;
    m.noInterrupts = true;
    CHECK(m.gpu.compute(job, 1000, &microseconds) == kIOReturnTimeout && m.gpu.lostEnds() == 0 && m.gpu.recover() == kIOReturnSuccess);
    m.gpu.askAtTheEnd();
    CHECK(m.gpu.compute(job, 1000, &microseconds) == kIOReturnSuccess && m.gpu.lostEnds() == 1 && microseconds == 0); // when it ended nobody knows
    CHECK(m.gpu.compute(job, 1000, &microseconds) == kIOReturnSuccess && m.gpu.lostEnds() == 2); // and the next one is not taken for it
    m.neverDone = true;
    CHECK(m.gpu.compute(job, 1000, &microseconds) == kIOReturnTimeout && m.gpu.lostEnds() == 2);
}

/// As BroadcomV3D71Accelerator::selfTestGated() does it: a GPU that was left in the middle of something gets another try
static void
aSecondTryAfterAResetPasses()
{
    Model m;
    m.neverDone = true;
    V3DSelfTest t = selfTest(m);
    CHECK(t.step == V3DSelfTest::kCompute);
    m.neverDone = false;
    CHECK(m.gpu.recover() == kIOReturnSuccess);
    t.run(m.gpu, m.patch, Model::words(Model::kCompute), Model::words(Model::kWork), Model::words(Model::kPicture));
    CHECK(t.step == V3DSelfTest::kPassed);
}

static void
aWrongWordIsFound()
{
    Model m;
    m.wrongWord = true;
    const V3DSelfTest t = selfTest(m);
    CHECK(t.step == V3DSelfTest::kComputeResult && t.mismatch.index == 77 && t.mismatch.got == 1 && t.mismatch.want == v3dPattern(77));
}

static void
aFaultThatDoesNotComeIsFound()
{
    Model m;
    m.noFaults = true;
    CHECK(selfTest(m).step == V3DSelfTest::kFault);
}

static void
aFullBinnerShowsInTheStatus()
{
    Model m;
    m.binnerIsFull = true;
    const V3DSelfTest t = selfTest(m);
    CHECK(t.step == V3DSelfTest::kBin && t.result == kIOReturnTimeout && t.failure.coreStatus == 1 << 2);
}

static void
aBinnerGetsMemoryWhenItAsks()
{
    Model m;
    m.feedsBinner = true;
    m.binnerWantsMore = 3;
    const V3DSelfTest t = selfTest(m);
    CHECK(t.step == V3DSelfTest::kPassed && m.piecesGiven == 3);
}

/// The one before asked too, and was over before it got anything.
static void
aBinnerGetsMemoryAfterOneThatGotNone()
{
    Model m;
    m.feedsBinner = true;
    m.askedBefore = true;
    m.watches = 0; // a thread that looks would find the question of the one before, and answer it, before the model has run anything
    m.binnerWantsMore = 1;
    CHECK(selfTest(m).step == V3DSelfTest::kPassed && m.piecesGiven == 1);
}

/// A budget with a few programs that have a connection each, by name
struct Purse {
    V3DBudget budget;
    V3DBudget::Share *windowServer, *one, *two, *three;
    static constexpr char kNames[4] = {};

    Purse()
    {
        CHECK(budget.allocateLock() && budget.allocateLock());
        windowServer = open(0, true);
        one = open(1);
        two = open(2);
        three = open(3);
    }
    ~Purse()
    {
        for (V3DBudget::Share *share : { windowServer, one, two, three }) {
            CHECK(budget.close(share) != nullptr);
        }
        budget.destroyLock();
    }
    V3DBudget::Share *
    open(int which, bool server = false)
    {
        bool isNew = false;
        V3DBudget::Share *share = budget.open(&kNames[which], server, &isNew);
        CHECK(share != nullptr && isNew);
        return share;
    }
};

static void
programsHaveAShareOfTheMachinesMemory()
{
    Purse p;
    V3DBudget &b = p.budget;
    constexpr uint64_t kGiB = 1 << 30, kPage = 4096;
    CHECK(!b.take(p.one, V3DBudget::kMade, kPage)); // nothing without configure()
    b.configure(12 * kGiB);
    // everybody but WindowServer together: 6 GiB made, and 9 in all
    CHECK(b.take(p.one, V3DBudget::kMade, 3 * kGiB) && b.take(p.two, V3DBudget::kMade, 3 * kGiB) && !b.take(p.three, V3DBudget::kMade, kPage));
    CHECK(b.take(p.three, V3DBudget::kWrapped, 3 * kGiB) && !b.take(p.three, V3DBudget::kWrapped, kPage) && !b.take(p.one, V3DBudget::kWrapped, kPage));
    // WindowServer has as much for itself
    CHECK(b.take(p.windowServer, V3DBudget::kMade, 6 * kGiB) && !b.take(p.windowServer, V3DBudget::kMade, kPage));
    CHECK(b.take(p.windowServer, V3DBudget::kWrapped, 3 * kGiB) && !b.take(p.windowServer, V3DBudget::kWrapped, kPage));
    CHECK(b.made() == 12 * kGiB); // what each of them made, and not what they wrapped, which may be the same for both
    CHECK(b.give(p.windowServer, V3DBudget::kMade, 6 * kGiB) == nullptr && b.give(p.windowServer, V3DBudget::kWrapped, 3 * kGiB) == nullptr);
    CHECK(b.give(p.one, V3DBudget::kMade, 3 * kGiB) == nullptr && b.give(p.three, V3DBudget::kWrapped, 3 * kGiB) == nullptr);
    CHECK(b.made() == 3 * kGiB);
    std::vector<std::thread> threads; // one that is refused must not get in the way of another that fits
    for (int i = 0; i < 4; i++) {
        threads.emplace_back([&, i] {
            for (int round = 0; round < 20000; round++) {
                if (i == 0) {
                    CHECK(!b.take(p.one, V3DBudget::kMade, 5 * kGiB));
                } else {
                    CHECK(b.take(i == 1 ? p.one : p.three, V3DBudget::kMade, kGiB));
                    b.give(i == 1 ? p.one : p.three, V3DBudget::kMade, kGiB);
                }
            }
        });
    }
    for (std::thread &thread : threads) {
        thread.join();
    }
    CHECK(b.take(p.one, V3DBudget::kMade, 3 * kGiB) && !b.take(p.one, V3DBudget::kMade, kPage));
    b.give(p.one, V3DBudget::kMade, 3 * kGiB);
    b.give(p.two, V3DBudget::kMade, 3 * kGiB);
}

/// The kernel's count for each page of a small machine, and programs that hold ranges of addresses as BroadcomV3D71Mapping::holdPages() does it. A page
/// at a program's address is what `pages` says: the same one may be at all of them.
struct Pages {
    V3DWirings wirings;
    std::vector<std::atomic<uint32_t>> held = std::vector<std::atomic<uint32_t>>(20000);
    std::atomic<uint32_t> most = 0;
    using Range = std::vector<uint32_t>;

    Pages() { CHECK(wirings.allocateLock()); }
    ~Pages()
    {
        for (uint32_t page = 0; page < held.size(); page++) {
            CHECK(held[page] == 0 && wirings.times(uint64_t(page) * V3DWirings::kPage) == 0);
        }
        wirings.destroyLock();
    }
    static auto
    placesOf(const uint32_t *pages, size_t count)
    {
        return [=](uint64_t offset, uint64_t *bytes) { // as far as they are one after the other
            const size_t first = offset / V3DWirings::kPage;
            size_t next = first + 1;
            while (next < count && pages[next] == pages[next - 1] + 1) {
                next++;
            }
            *bytes = (next - first) * V3DWirings::kPage;
            return uint64_t(pages[first]) * V3DWirings::kPage;
        };
    }
    void
    prepare(const uint32_t *pages, size_t count)
    {
        for (size_t i = 0; i < count; i++) {
            const uint32_t now = ++held[pages[i]];
            CHECK(now <= UINT16_MAX); // the kernel panics
            for (uint32_t before = most; now > before && !most.compare_exchange_weak(before, now);) {
            }
        }
    }
    void
    letGo(bool server, const uint32_t *pages, size_t count)
    {
        for (size_t done = 0; done < count; done += V3DWirings::kPiece) {
            const uint32_t piece = uint32_t(std::min<size_t>(count - done, V3DWirings::kPiece));
            wirings.enterToLeave(server, piece);
            wirings.uncount(uint64_t(piece) * V3DWirings::kPage, placesOf(pages + done, piece));
            for (size_t i = done; i < done + piece; i++) {
                held[pages[i]]--;
            }
            wirings.leave(nullptr, server, piece);
        }
    }
    bool
    hold(const void *program, bool server, const Range &pages)
    {
        for (size_t done = 0; done < pages.size(); done += V3DWirings::kPiece) {
            const uint32_t piece = uint32_t(std::min<size_t>(pages.size() - done, V3DWirings::kPiece));
            bool good = wirings.enter(program, server, piece);
            if (good) {
                prepare(&pages[done], piece);
                good = wirings.count(server, uint64_t(piece) * V3DWirings::kPage, placesOf(&pages[done], piece));
                for (size_t i = done; !good && i < done + piece; i++) {
                    held[pages[i]]--;
                }
                wirings.leave(program, server, piece);
            }
            if (!good) {
                letGo(server, pages.data(), done);
                return false;
            }
        }
        return true;
    }
    static Range
    row(uint32_t first, uint32_t count)
    {
        Range pages(count);
        for (uint32_t i = 0; i < count; i++) {
            pages[i] = first + i;
        }
        return pages;
    }
};

/// The kernel counts in 16 bits how often a page is held, and panics beyond that. One call can name a page 65,536 times, and many calls more often.
static void
noPageIsHeldTooOften()
{
    Model m;
    static constexpr char kNames[5] = {};
    constexpr uint32_t kMost = V3DWirings::kMost;
    {
        Pages p;
        CHECK(!p.hold(&kNames[1], false, Pages::Range(65536, 7)) && p.held[7] == 0);
        const Pages::Range all = Pages::row(100, 19000), often(kMost, 7);
        CHECK(p.hold(&kNames[1], false, all) && p.hold(&kNames[2], false, all)); // what programs do goes on: many pages, and the same ones for several
        CHECK(p.hold(&kNames[1], false, often) && !p.hold(&kNames[2], false, { 7 }) && !p.hold(&kNames[1], false, { 8, 9, 7 }));
        CHECK(p.held[8] == 0 && p.wirings.times(8 * V3DWirings::kPage) == 0);
        CHECK(p.hold(&kNames[0], true, often) && !p.hold(&kNames[0], true, { 7 })); // WindowServer still gets what a program holds as often as it may
        p.letGo(true, often.data(), often.size());
        p.letGo(false, often.data(), often.size());
        CHECK(p.hold(&kNames[2], false, { 7 }));
        p.letGo(false, &often[0], 1);
        // two programs whose memory never comes: a third is not kept waiting, nor WindowServer
        for (int i = 0; i < 2 * int(V3DWirings::kOfOne) - 1; i++) {
            CHECK(p.wirings.enter(&kNames[1 + i / V3DWirings::kOfOne], false, V3DWirings::kPiece));
        }
        CHECK(!p.wirings.enter(&kNames[1], false, 1) && p.hold(&kNames[3], false, all) && p.hold(&kNames[0], true, all));
        for (int i = 0; i < 2 * int(V3DWirings::kOfOne) - 1; i++) {
            p.wirings.leave(&kNames[1 + i / V3DWirings::kOfOne], false, V3DWirings::kPiece);
        }
        for (int i = 0; i < 4; i++) {
            p.letGo(i == 3, all.data(), all.size());
        }
    }
    Pages p;
    std::atomic<uint32_t> got = 0, refused = 0;
    std::vector<std::thread> threads; // all of them after the same page, in pieces of every size, and some let go of it meanwhile
    for (int i = 0; i < 10; i++) {
        threads.emplace_back([&, i] {
            std::mt19937 random(i);
            const char *program = &kNames[i / 2];
            std::vector<Pages::Range> mine;
            for (int round = 0; round < 60; round++) {
                const uint32_t count = random() % 4 == 0 ? 1 + random() % 20000 : 1 + random() % 1500;
                Pages::Range pages(count, 7);
                if (random() % 3 == 0) {
                    pages = Pages::row(random() % 100, std::min(count, 10000u));
                }
                if (p.hold(program, i < 2, pages)) {
                    mine.push_back(std::move(pages));
                    got++;
                } else {
                    refused++;
                }
                if (!mine.empty() && random() % 3 != 0) {
                    p.letGo(i < 2, mine.back().data(), mine.back().size());
                    mine.pop_back();
                }
            }
            for (const Pages::Range &pages : mine) {
                p.letGo(i < 2, pages.data(), pages.size());
            }
        });
    }
    for (std::thread &thread : threads) {
        thread.join();
    }
    CHECK(got > 50 && refused > 50 && p.most > kMost);
    CHECK(p.most <= V3DWirings::kAtOnce + V3DWirings::kPiece + 3 * kMost && V3DWirings::kAtOnce + V3DWirings::kPiece + 3 * kMost < UINT16_MAX);
}

/// The kernel's part of V3DHolding, which fails now and then: `Pages` counts what it holds.
struct FailingKernel {
    struct Memory {
        std::vector<uint32_t> pages;
        std::vector<Memory *> parts; // of one that was joined
        uint64_t whole;              // so many bytes have a physical address, or all
        bool holds = false;
        int references = 1;
    };
    Pages *all;
    const Pages::Range *program; // what is at the program's addresses, from 0 on
    std::mt19937 *random;
    uint32_t rarely;             // one of so many calls fails; 0: none
    int *live;

    bool fails() const { return rarely != 0 && (*random)() % rarely == 0; }
    Memory *
    describe(uint64_t first, uint64_t bytes) const
    {
        if (fails()) {
            return nullptr;
        }
        const auto from = program->begin() + static_cast<long>(first / V3DWirings::kPage);
        ++*live;
        return new Memory{ .pages = { from, from + static_cast<long>(bytes / V3DWirings::kPage) }, .whole = fails() ? (*random)() % bytes / V3DWirings::kPage * V3DWirings::kPage : bytes };
    }
    IOReturn
    prepare(Memory *memory) const
    {
        if (fails()) {
            return kIOReturnVMError;
        }
        CHECK(!memory->holds);
        memory->holds = true;
        all->prepare(memory->pages.data(), memory->pages.size());
        return kIOReturnSuccess;
    }
    void
    complete(Memory *memory) const
    {
        CHECK(memory->holds); // each time once: the kernel panics at a page that nobody holds
        memory->holds = false;
        for (Memory *part : memory->parts) {
            complete(part);
        }
        for (uint32_t page : memory->parts.empty() ? memory->pages : std::vector<uint32_t>()) {
            CHECK(all->held[page]-- > 0);
        }
    }
    Memory *
    join(Memory **pieces, unsigned count) const
    {
        if (fails()) {
            return nullptr;
        }
        Memory *memory = new Memory{ .parts = { pieces, pieces + count }, .holds = true };
        for (Memory *part : memory->parts) {
            CHECK(part->holds);
            part->references++;
            memory->pages.insert(memory->pages.end(), part->pages.begin(), part->pages.end());
        }
        memory->whole = bytes(memory);
        ++*live;
        return memory;
    }
    void
    release(Memory *memory) const
    {
        if (--memory->references == 0) {
            CHECK(!memory->holds);
            for (Memory *part : memory->parts) {
                release(part);
            }
            --*live;
            delete memory;
        }
    }
    uint64_t bytes(Memory *memory) const { return memory->pages.size() * uint64_t(V3DWirings::kPage); }
    auto
    at(Memory *memory) const
    {
        return [memory, places = Pages::placesOf(memory->pages.data(), memory->pages.size())](uint64_t offset, uint64_t *length) {
            const uint64_t physical = places(offset, length);
            *length = offset >= memory->whole ? 0 : std::min(*length, memory->whole - offset);
            return physical;
        };
    }
};

/// Holding a program's pages may fail at any piece and in any of its steps: then none is held or counted, nor the gate narrower. With pages that are at several
/// addresses at once, and ones that are held as often as they may.
static void
aHoldThatFailsHalfWayLeavesNothing()
{
    Model m;
    Pages p;
    using Holding = V3DHolding<FailingKernel>;
    static constexpr char kNames[4] = {};
    std::mt19937 random(5);
    int live = 0;
    uint32_t held = 0, failed[4] = {};
    struct Has {
        FailingKernel::Memory *memory;
        int program;
    };
    std::vector<Has> has;
    std::vector<uint32_t> wanted(p.held.size());
    const auto letGo = [&](size_t i) {
        for (uint32_t page : has[i].memory->pages) {
            wanted[page]--;
        }
        Holding({ .all = &p, .live = &live }, p.wirings, &kNames[has[i].program], has[i].program == 0).letGo(has[i].memory);
        has.erase(has.begin() + static_cast<long>(i));
    };
    for (int round = 0; round < 1500; round++) {
        const int program = static_cast<int>(random() % 4);
        const uint32_t count = random() % 4 != 0 ? 1 + random() % 50 : 1 + random() % (3 * V3DWirings::kPiece);
        Pages::Range pages = random() % 3 == 0 ? Pages::Range(count % 3000 + 1, 7) : Pages::row(random() % (p.held.size() - count % 15000), count % 15000 + 1);
        while (random() % 3 == 0 && pages.size() < count) { // the same once more behind it
            pages.insert(pages.end(), pages.begin(), pages.end());
        }
        const FailingKernel kernel = { &p, &pages, &random, random() % 3 ? 2 + random() % 20 : 0, &live };
        Model::allocations = random() % 16 == 0 ? static_cast<int>(random() % 3) : -1;
        IOReturn result = kIOReturnError;
        FailingKernel::Memory *memory = Holding(kernel, p.wirings, &kNames[program], program == 0).hold(0, pages.size() * uint64_t(V3DWirings::kPage), &result);
        Model::allocations = -1;
        CHECK((memory != nullptr) == (result == kIOReturnSuccess));
        if (memory != nullptr) {
            CHECK(memory->holds && memory->pages == pages);
            for (uint32_t page : pages) {
                wanted[page]++;
            }
            has.push_back({ memory, program });
            held++;
        } else {
            CHECK(result == kIOReturnNoMemory || result == kIOReturnVMError);
            failed[std::min<size_t>(pages.size() / V3DWirings::kPiece, 3)]++;
        }
        for (uint32_t page = 0; page < p.held.size(); page++) {
            CHECK(p.held[page] == wanted[page] && p.wirings.times(uint64_t(page) * V3DWirings::kPage) == wanted[page]);
        }
        while (!has.empty() && (has.size() > 12 || random() % 3 == 0)) {
            letGo(random() % has.size());
        }
    }
    while (!has.empty()) {
        letGo(0);
    }
    printf("    held %u times, failed %u times with one piece, %u with two and %u with more\n", held, failed[0], failed[1], failed[2] + failed[3]);
    CHECK(live == 0 && held > 300 && failed[0] > 50 && failed[1] > 10 && failed[2] + failed[3] > 3);
    for (int i = 0; i < 5; i++) { // as many as may be at the gate at once, and WindowServer
        CHECK(p.wirings.enter(&kNames[(i + 1) % 4], i == 3, V3DWirings::kPiece));
    }
    for (int i = 0; i < 5; i++) {
        p.wirings.leave(&kNames[(i + 1) % 4], i == 3, V3DWirings::kPiece);
    }
}

/// One that takes all it can get, on as many connections as it likes, and closes them with the memory still mapped: the others get some still.
static void
oneProgramLeavesMemoryToTheOthers()
{
    Purse p;
    V3DBudget &b = p.budget;
    constexpr uint64_t kPiece = 64 << 20;
    b.configure(8ull << 30);
    const auto takeAll = [&](V3DBudget::Share *share, V3DBudget::Kind kind) {
        uint64_t pieces = 0;
        while (b.take(share, kind, kPiece)) {
            pieces++;
        }
        return pieces;
    };
    const uint64_t made = takeAll(p.one, V3DBudget::kMade), wrapped = takeAll(p.one, V3DBudget::kWrapped);
    CHECK(made == 42 && made + wrapped == 64); // two thirds of 4 GiB, and of 6
    bool isNew = true;
    V3DBudget::Share *again = b.open(&Purse::kNames[1], false, &isNew); // a second connection
    CHECK(again == p.one && !isNew && b.close(p.one) == nullptr && b.close(again) == nullptr); // and none
    again = b.open(&Purse::kNames[1], false, &isNew);
    CHECK(again == p.one && !isNew && !b.take(again, V3DBudget::kMade, kPiece) && !b.take(again, V3DBudget::kWrapped, kPiece));
    CHECK(b.take(p.two, V3DBudget::kMade, kPiece) && b.take(p.three, V3DBudget::kMade, 1ull << 30) && b.take(p.two, V3DBudget::kWrapped, kPiece));
    b.give(p.two, V3DBudget::kMade, kPiece);
    b.give(p.two, V3DBudget::kWrapped, kPiece);
    b.give(p.three, V3DBudget::kMade, 1ull << 30);
    // the program ends: its memory goes after its connection, and the last piece says whose it was
    CHECK(b.close(again) == nullptr);
    for (uint64_t i = 1; i < made; i++) {
        CHECK(b.give(p.one, V3DBudget::kMade, kPiece) == nullptr);
    }
    for (uint64_t i = 0; i < wrapped; i++) {
        CHECK(b.give(p.one, V3DBudget::kWrapped, kPiece) == nullptr);
    }
    CHECK(b.give(p.one, V3DBudget::kMade, kPiece) == &Purse::kNames[1]);
    p.one = p.open(1); // one that gets the same address begins with nothing
    CHECK(takeAll(p.one, V3DBudget::kMade) == 42);
    for (uint64_t i = 0; i < 42; i++) {
        b.give(p.one, V3DBudget::kMade, kPiece);
    }
}

/// Each connection costs the kernel memory that no account has. One that opens without end is refused, and the others are not.
static void
oneProgramHasOnlySoManyConnections()
{
    Purse p;
    V3DBudget &b = p.budget;
    b.configure(8ull << 30);
    bool isNew = true;
    CHECK(b.take(p.one, V3DBudget::kMade, 1 << 20)); // memory is no connection
    for (uint32_t i = 1; i < V3DBudget::kConnections; i++) {
        CHECK(b.open(&Purse::kNames[1], false, &isNew) == p.one && !isNew);
    }
    CHECK(b.open(&Purse::kNames[1], false, &isNew) == nullptr && !isNew && b.open(&Purse::kNames[1], false, &isNew) == nullptr);
    V3DBudget::Share *other = b.open(&Purse::kNames[2], false, &isNew);
    CHECK(other == p.two && !isNew && b.close(other) == nullptr);
    CHECK(b.close(p.one) == nullptr && b.open(&Purse::kNames[1], false, &isNew) == p.one); // one that is closed makes room
    b.give(p.one, V3DBudget::kMade, 1 << 20);
    for (uint32_t i = 1; i < V3DBudget::kConnections; i++) {
        CHECK(b.close(p.one) == nullptr); // (~Purse closes the last, with which the share goes)
    }
}

static void
aBinnerThatAsksTooOftenFails()
{
    Model m;
    m.feedsBinner = true;
    m.binnerWantsMore = V3DGPU::kMostOverflows + 1;
    const V3DSelfTest t = selfTest(m);
    CHECK(t.step == V3DSelfTest::kBin && t.result == kIOReturnNoSpace && (t.failure.coreStatus & V3DGPU::kBinnerFull) != 0
          && m.piecesGiven == V3DGPU::kMostOverflows);
}

static void
aWrongPixelIsFoundWhereverItIs()
{
    static const struct { uint32_t x, y, pixel; } stains[] = { { 0, 0, 0xff203041 }, { 128, 150, V3DScene::kBackground }, { 255, 255, 0 } };
    for (const auto &s : stains) {
        Model m;
        m.stainAt = 1024 * s.y + 4 * s.x;
        m.stain = s.pixel;
        const V3DSelfTest t = selfTest(m);
        CHECK(t.step == V3DSelfTest::kPicture && t.mismatch.index == 256 * s.y + s.x && t.mismatch.got == s.pixel);
    }
}

static V3DSelfTest::Probe
probe(Model &m)
{
    V3DSelfTest test;
    m.prepare();
    const V3DWords compute = Model::words(Model::kCompute), work = Model::words(Model::kWork);
    CHECK(test.run(m.gpu, m.patch, compute, work, Model::words(Model::kPicture)) == V3DSelfTest::kPassed);
    return test.probe(m.gpu, compute, work, Model::words(Model::kList));
}

static void
aBadAddressThatOnlyTheCachesFindIsTold()
{
    Model m;
    const V3DSelfTest::Probe p = probe(m);
    CHECK(p.write == kIOReturnVMError && p.writeAddress == V3DSelfTest::kUnmappedAddress && p.reset == kIOReturnSuccess);
}

struct Measured {
    bool good;
    int busy, turns; // whether somebody keeps the memory busy, and how often that began
    IOReturn reset;
    std::vector<std::string> lines;
    bool says(const char *text) const { return std::any_of(lines.begin(), lines.end(), [&](const std::string &l) { return l.find(text) != std::string::npos; }); }
    /// "N of 2 cases tried"
    int cases() const { const size_t at = lines.back().find("; "); return atoi(lines.back().c_str() + at + 2); }
};

/// What v3dstates=1 does, on a GPU whose programs go on after a fault, with what is stopped going to a page aside
static Measured
measure(Model &m, std::vector<uint32_t> resetStates = {}, bool astray = false, bool all = true) // astray: what is stopped is read from nobody knows where
{
    Measured r = {};
    const V3DWords compute = Model::words(Model::kCompute), page = Model::words(Model::kList), spare = Model::words(Model::kScratch);
    V3DSelfTest test;
    m.prepare();
    CHECK(test.run(m.gpu, m.patch, compute, Model::words(Model::kWork), Model::words(Model::kPicture)) == V3DSelfTest::kPassed);
    m.goesOn = true;
    m.resetStates = resetStates; // from here on
    m.interruptsInReset = true; // whose handlers have to keep off
    const uint32_t data = V3DSelfTest::kComputeAddress + 0x2000;
    m.program = [&] {
        // which program it is, by its last instructions but some, and where it writes, by its uniforms: the buffer's address is the last
        if (compute.read(8) == static_cast<uint32_t>(v3dWaitForEver.code[1]) && compute.read(0) == static_cast<uint32_t>(v3dWaitForEver.code[0])) {
            CHECK(compute.read(0x2000 + v3dWaitsAt) == 0 && compute.read(0x1000) == data);
            m.wedged = true; // it hangs, and nothing is told
            return;
        }
        const bool copies = compute.read(8 * 11) == static_cast<uint32_t>(v3dCopyWords.code[11]);
        const uint32_t to = compute.read(0x1000 + 4 * ((copies ? v3dCopyWords : v3dStorePattern).uniformCount - 1));
        CHECK(to == (copies ? data : V3DMeasure::kTestAddress)); // nothing is written anywhere else
        const auto word = [&](uint32_t address, bool writes, V3DWords *where) {
            uint64_t at;
            if (!m.translate(address, writes, &at)) {
                *where = spare.from(address % 4096);
                return;
            }
            const uint64_t block = (at - Model::physical(static_cast<Model::Block>(0))) >> 24;
            CHECK(block == Model::kCompute || (block == Model::kList && at % (1 << 24) < 8192));
            *where = Model::words(static_cast<Model::Block>(block)).from(at % (1 << 24));
        };
        for (uint32_t i = 0; i < 16; i++) {
            V3DWords from, target;
            if (copies) {
                word(to + v3dCopyDistance + 4 * i, false, &from);
            }
            word(to + 4 * i, true, &target);
            target.write(0, !copies ? v3dPattern(i) : astray && m.gpu.faultKinds() != 0 ? 0x12345678 : from.read(0));
        }
    };
    const uint32_t table = m.own->table;
    CHECK(table != 0);
    const V3DWords entry = Model::words(static_cast<Model::Block>(Model::kTable + table - 1)).from(V3DMeasure::kTestAddress / 1024);
    V3DMeasure measure = { .say = [](void *lines, const char *line) { static_cast<Measured *>(lines)->lines.push_back(line); },
        .busy = [](void *measured, bool keeps) { static_cast<Measured *>(measured)->busy += keeps ? 1 : -1; static_cast<Measured *>(measured)->turns += keeps; }, .context = &r };
    if (m.beforeMeasuring) {
        m.beforeMeasuring();
    }
    r.good = measure.run(m.gpu, { .compute = compute, .page = page, .physical = Model::physical(Model::kList), .spare = spare, .entry = entry }, all, &r.reset);
    CHECK(entry.read(0) == 0 && (r.reset != kIOReturnSuccess || (Model::words(Model::kHub).read(0x1200) == 0x060d0c01 && !m.gpu.hasFaulted())));
    return r;
}

static void
aGPUThatIsMeasuredSaysWhatItDoes()
{
    Model m;
    const Measured r = measure(m, { 0xa, 0xa, 0xb, 0xb, 0xb });
    CHECK(r.good && r.reset == kIOReturnSuccess && r.cases() == 2 && r.says("all as expected") && r.says("a job that never ends") && r.says("timeout"));
    CHECK(r.says("told to forget, and read at once"));
    CHECK(r.says("busy: from") && r.says("20000 rounds in") && r.says("100 rounds in") && r.says("old page 100, neither 0, failed 0;"));
    CHECK(r.busy == 0 && r.turns == 3 && !r.says("FAILED"));
    CHECK(r.says("sms 0x000 0x0000000a") && r.says("sms 0x000 0x0000000b") && r.says("the spare page's") && !r.says("something else"));
    CHECK(r.says("told to forget, and read at once"));
    // and drawing works after it
    m.program = nullptr;
    m.goesOn = false;
    m.resetStates.clear();
    V3DSelfTest test;
    CHECK(test.run(m.gpu, m.patch, Model::words(Model::kCompute), Model::words(Model::kWork), Model::words(Model::kPicture)) == V3DSelfTest::kPassed);
}

/// v3dstates=1: no bad access, no job that hangs, and the only resets are those around it
static void
measuringALittleMakesNoFault()
{
    Model m;
    const Measured r = measure(m, {}, false, false);
    CHECK(r.good && r.cases() == 0 && r.says("all as expected") && r.says("busy: from") && !r.says("a bad access") && !r.says("only be read") && !r.says("a reset. Expected") && !r.says("never ends"));
}

/// What one program wrote to a bad address must not be there when another one reads from one
static void
aResetEmptiesThePageForBadAddresses()
{
    Model m;
    m.prepare();
    CHECK(m.gpu.initialize() == kIOReturnSuccess);
    const V3DWords spare = Model::words(Model::kScratch);
    for (uint32_t at = 0; at < 4096; at += 4) {
        spare.write(at, 0xdeadbeef);
    }
    CHECK(m.gpu.recover() == kIOReturnSuccess);
    for (uint32_t at = 0; at < 4096; at += 4) {
        CHECK(spare.read(at) == 0);
    }
}

/// The word of the power controller around each reset: its top bit is told when it comes, though no job fails by it; thousands of resets do not fill the log; and after a reset that does not end nothing is
/// read of the GPU (the model stops the test if it is)
static void
aResetSaysWhatStoodInThePowerControllersWord()
{
    const auto says = [](const std::vector<std::string> &lines, const char *what) {
        unsigned n = 0;
        for (const std::string &line : lines) {
            n += line.find(what) != std::string::npos;
        }
        return n;
    };
    Model m;
    m.latchesAtReset = 0;
    m.prepare();
    CHECK(m.gpu.initialize() == kIOReturnSuccess);
    CHECK(m.gpu.recover() == kIOReturnSuccess && m.details.size() == 1 && says(m.details, "reset 1: sms 0x00000000 before, 0x00000000 after, 0x00000000 at rest") == 1 && says(m.details, "rest 0 us") == 1);
    for (unsigned i = 0; i < 2000; i++) {
        CHECK(m.gpu.recover() == kIOReturnSuccess);
    }
    CHECK(m.details.size() == 16 && says(m.log, "top bit") == 0);
    m.latchesAtReset = m.resets + 2; // the next but one
    CHECK(m.gpu.recover() == kIOReturnSuccess && m.details.size() == 16);
    CHECK(m.gpu.recover() == kIOReturnSuccess && m.gpu.recover() == kIOReturnSuccess);
    CHECK(m.details.size() == 18 && says(m.details, "reset 2002:") == 1 && says(m.details, "reset 2003: sms 0x00000000 before, 0x80000000 after, 0x80000000 at rest") == 1);
    CHECK(says(m.log, "the top bit of sms 0x000 came at reset 2003") == 1 && says(m.log, "top bit") == 1);
    CHECK((m.gpu.lastReset().before & V3DGPU::Reset::kTopBit) != 0 && m.gpu.lastReset().number == 2004);

    for (const uint32_t rest : { 0u, 10u }) { // v3drest: nothing stands and nothing is unmasked when the reset comes, though a job has just faulted or is still there
        Model r;
        r.rest = rest;
        const Measured said = measure(r); // it resets after faults and after a job that hangs
        CHECK(said.good && said.reset == kIOReturnSuccess);
        CHECK(r.gpu.recover() == kIOReturnSuccess && r.gpu.lastReset().rested == rest && (r.standsAtReset == 0) == (rest != 0));
        Model::words(Model::kHub).write(0x50, 1 << 4); // a fault that no handler has taken yet, and the end of a job
        Model::words(Model::kCore).write(0x50, 1 << 6);
        CHECK(r.gpu.recover() == kIOReturnSuccess && r.gpu.lastReset().hub == 1 << 4 && r.gpu.lastReset().core == 1 << 6 && (r.standsAtReset == 0) == (rest != 0));
    }

    Model lost;
    lost.rest = 10; // after a reset that did not end it touches nothing either
    lost.prepare();
    CHECK(lost.gpu.initialize() == kIOReturnSuccess);
    lost.failingResets = 2;
    CHECK(lost.gpu.recover() != kIOReturnSuccess && !lost.gpu.lastReset().ended && lost.gpu.recover() != kIOReturnSuccess);
    CHECK(lost.gpu.recover() == kIOReturnSuccess && lost.gpu.lastReset().ended && lost.gpu.lastReset().number == 3);
}

static void
measuringEndsAtTheFirstAnswerThatIsNotAsExpected()
{
    Model silent; // a write to a page that may only be read is not told
    silent.hidesWrites = true;
    Measured r = measure(silent);
    CHECK(!r.good && r.reset == kIOReturnSuccess && r.cases() == 2 && r.says("2 cases tried, 1 of them not as expected; the GPU is well")
          && r.says("a job that never ends") && r.says("timeout"));
    Model astray; // whose bad reads bring something that is in no page of ours: nothing more is tried, and all is as it was (measure() looks)
    r = measure(astray, {}, true);
    CHECK(!r.good && r.reset == kIOReturnSuccess && r.cases() == 1 && r.says("No further case") && r.says("something else") && !r.says("a job that never ends"));
    Model on; // whose reset leaves the memory unit on
    on.afterReset = 1;
    r = measure(on);
    CHECK(!r.good && r.reset == kIOReturnSuccess && r.cases() == 0);
    Model restless; // and one whose state goes on changing, and never says that it is through
    std::vector<uint32_t> states;
    for (uint32_t i = 0; i < 1000000; i++) {
        states.push_back(i / 10 % 2 != 0 ? 0xa : 0xb);
    }
    r = measure(restless, states);
    CHECK(!r.good && r.cases() == 0 && r.reset != kIOReturnSuccess && r.says("there may have been more"));
}

/// One bad access among thousands: it is told with all that is known of it, the rest is done, and the job that hangs is tried too
static void
aJobThatFailsWhileMeasuredIsTold()
{
    Model m;
    unsigned forgotten = 0;
    m.forgetting = [&] {
        if (++forgotten == 15000) { // the entry that is read next is none
            Model::words(static_cast<Model::Block>(Model::kTable + m.own->table - 1)).from(V3DMeasure::kTestAddress / 1024).write(0, 0);
        }
    };
    const Measured r = measure(m);
    CHECK(!r.good && r.reset == kIOReturnSuccess && r.cases() == 2 && r.says("a bad access after") && r.says("told 0x10") && r.says("read 0x77e50000") && r.says("failed 1;") && r.says("given up: no"));
    CHECK(r.says("busy, told twice: from") && r.says("through, but not all is as expected") && r.says("timeout") && r.busy == 0);
}

static void
aGPUThatDoesNotComeBackFromBeingMeasuredIsTold()
{
    Model m;
    m.failingResets = 0;
    m.forgetting = [&] { m.failingResets = m.resets >= 4 ? 1000 : 0; }; // each start of the memory unit; not at the self-test's
    const Measured r = measure(m);
    CHECK(!r.good && r.reset != kIOReturnSuccess && r.says("DOES NOT COME BACK"));
}

/// The first reset of the measurement itself does not end: nothing may be read of such a GPU (Model.cpp looks at that), and it is told
static void
aGPUWhoseFirstMeasuredResetFailsIsLeftAlone()
{
    Model m;
    m.beforeMeasuring = [&] { m.failingResets = 1000; };
    const Measured r = measure(m, {}, false, false);
    CHECK(!r.good && r.reset != kIOReturnSuccess && r.busy == 0 && r.says("does not come out of its reset") && r.says("DOES NOT COME BACK") && !r.says("went well") && !r.says("FAILED"));
}

/// The entry names the second page or the first when a job fails, and an even or an odd number of rounds is left: the next part, which changes nothing, has to know where it stands
static void
aJobThatFailsMakesNoOldPages()
{
    for (const unsigned failing : { 45000u, 45001u, 45002u, 45003u }) {
        Model m;
        unsigned forgotten = 0;
        m.forgetting = [&] {
            if (++forgotten == failing) {
                Model::words(static_cast<Model::Block>(Model::kTable + m.own->table - 1)).from(V3DMeasure::kTestAddress / 1024).write(0, 0);
            }
        };
        const Measured r = measure(m, {}, false, false);
        CHECK(!r.good && r.says(" F: at ") && r.says("of \"busy, told twice\"") && !r.says("old page 20000") && r.says("old page 100, neither 0, failed 0;"));
    }
}

/// One whose end nobody was told is no job that never ended, and the first job of all is told like the others
static void
aMeasuredJobWithoutAnInterruptIsToldSo()
{
    Model m;
    m.beforeMeasuring = [&] { m.loses = 1 << 6; };
    const Measured r = measure(m, {}, false, false);
    CHECK(!r.good && r.reset == kIOReturnSuccess && r.says("the first job after a reset") && r.says("IT HAD ENDED, AND NOBODY WAS TOLD") && !r.says("IT NEVER ENDED") && !r.says("went well"));
}

/// As the kext does it, which asks for a job at its end: such a job is right for a program, and a failure here. If no end is told any more the measurement stops, after a few times two seconds
static void
aMeasuredJobThatIsAskedForIsAFailure()
{
    Model one;
    unsigned forgotten = 0;
    one.forgetting = [&] { if (++forgotten == 15000) { one.loses = 1 << 6; } };
    one.beforeMeasuring = [&] { one.gpu.askAtTheEnd(); };
    Measured r = measure(one, {}, false, false);
    CHECK(!r.good && r.reset == kIOReturnSuccess && one.gpu.lostEnds() == 1 && r.says("IT HAD ENDED, AND NOBODY WAS TOLD") && r.says("of \"busy\"") && r.says("failed 1;") && !r.says("old page 20000")
          && r.says("100 rounds in") && !r.says("all as expected"));
    Model well; // the very first job
    well.beforeMeasuring = [&] { well.gpu.askAtTheEnd(); well.loses = 1 << 6; };
    r = measure(well, {}, false, false);
    CHECK(!r.good && r.says("NOBODY WAS TOLD") && !r.says("went well"));
    Model ninth; // seven bad accesses, and the first job after the seventh is the eighth: there is no ninth
    unsigned n = 0, bad = 0;
    bool loses = false;
    ninth.beforeMeasuring = [&] {
        ninth.gpu.askAtTheEnd();
        ninth.forgetting = [&] {
            if (std::exchange(loses, false)) {
                ninth.loses = 1 << 6;
            }
            if (++n % 100 == 0 && bad < 8) {
                loses = ++bad == 7;
                Model::words(static_cast<Model::Block>(Model::kTable + ninth.own->table - 1)).from(V3DMeasure::kTestAddress / 1024).write(0, 0);
            }
        };
    };
    r = measure(ninth, {}, false, false);
    CHECK(!r.good && bad == 7 && ninth.gpu.lostEnds() == 1 && r.busy == 0);
    Model none;
    none.beforeMeasuring = [&] { none.gpu.askAtTheEnd(); none.noInterrupts = true; };
    const uint64_t began = none.microseconds;
    r = measure(none, {}, false, false);
    CHECK(!r.good && r.reset == kIOReturnSuccess && none.gpu.lostEnds() == 8 && none.microseconds - began < 20000000 && r.busy == 0);
}

/// What the job before has written is no sign that this one was late
static void
aMeasuredJobThatHangsIsNotSaidToBeLate()
{
    Model first;
    first.beforeMeasuring = [&] { first.neverDone = true; };
    Measured r = measure(first, {}, false, false);
    CHECK(!r.good && r.says("the first job after a reset") && r.says("IT NEVER ENDED") && !r.says("IT WAS LATE"));
}

/// v3dcheck=1 on a Pi does the same with the real line
static void
aJobWhoseInterruptNobodyAnswersEnds()
{
    Model m;
    const V3DSelfTest::Probe p = probe(m);
    CHECK(p.ignored == kIOReturnDeviceError && p.afterIgnored == kIOReturnSuccess && p.reset == kIOReturnSuccess);
    CHECK(m.mostServed == V3DGPU::kMostInterrupts && m.gpu.takeStrange().stuckWith == 1 << 6 && !m.gpu.isStuck());
}

static void
aListThatGoesOnIsNotOver()
{
    Model quick;
    quick.listGoesOn = 300;
    V3DSelfTest::Probe p = probe(quick);
    CHECK(quick.gpu.queueStatus(V3DGPU::kBinner).isChecked && p.queue.isChecked && p.queue.during == 0x20 && p.queue.after == 0);
    CHECK(p.list == kIOReturnSuccess && p.queue.microseconds >= 300 && p.queue.microseconds < 2000);
    Model slow;
    slow.listGoesOn = 1000000;
    p = probe(slow);
    CHECK(p.list == kIOReturnTimeout && p.queue.after == 0x20 && p.queue.microseconds >= 100000 && p.queue.microseconds < 110000 && p.reset == kIOReturnSuccess);
    // a status that never said that a list ran is not believed when it says that none does, nor waited for
    Model silent;
    silent.queueStatusIsSilent = true;
    silent.listGoesOn = 1000000;
    p = probe(silent);
    CHECK(p.list == kIOReturnSuccess && !p.queue.isChecked && p.queue.during == 0);
}

#pragma mark - The picture

static void
theExpectedPictureIsATriangle()
{
    uint32_t inside = 0, edge = 0, pixel;
    for (uint32_t i = 0; i < 256 * 256; i++) {
        if (!v3dSmallScene.expectedPixel(i % 256, i / 256, &pixel)) {
            edge++;
        } else if (pixel != V3DScene::kBackground) {
            inside++;
        }
    }
    CHECK(inside <= 192 * 192 / 2 && inside + edge >= 192 * 192 / 2 && edge < 200);
    CHECK(v3dSmallScene.expectedPixel(128, 34, &pixel) && (pixel >> 16 & 0xff) > 250);  // red at the top
    CHECK(v3dSmallScene.expectedPixel(221, 222, &pixel) && (pixel >> 8 & 0xff) > 245);  // green on the right
    CHECK(v3dSmallScene.expectedPixel(34, 222, &pixel) && (pixel & 0xff) > 245);        // blue on the left
}

/// The first and the last command of each list, and that nothing lies on anything else.
static void
theScenesAreWhole()
{
    for (const V3DScene *s : { &v3dSmallScene, &v3dScreenScene }) {
        const auto byte = [&](uint32_t at) { return s->image[(at - s->base) / 4] >> (at % 4 * 8) & 0xff; };
        CHECK(byte(s->binStart) == 119 && byte(s->binEnd - 1) == 4);       // layers, flush
        CHECK(byte(s->renderStart) == 121 && byte(s->renderEnd - 1) == 13); // mode, end of rendering
        CHECK(s->base + 4 * s->imageWords + 1024 <= s->tileState);         // the list reader reads ahead
        const uint32_t tiles = (s->width + 63) / 64 * ((s->height + 63) / 64);
        CHECK(s->tileState + 256 * tiles <= s->tileLists && s->tileLists + 128 * tiles < s->end);
        CHECK(s->tileState % 4096 == 0 && s->tileLists % 4096 == 0 && s->target % 4096 == 0);
    }
    // the CPU's pages are 16 KiB, so that is how much is mapped
    const auto round = [](uint32_t bytes) { return (bytes + 0x3fff) & ~0x3fffu; };
    const V3DScene &a = v3dSmallScene, &b = v3dScreenScene;
    CHECK(V3DSelfTest::kComputeAddress + V3DSelfTest::kComputeBytes <= V3DSelfTest::kListAddress);
    CHECK(V3DSelfTest::kListAddress + V3DSelfTest::kListBytes <= a.base);
    CHECK(a.base + round(a.workBytes()) <= a.target && a.target + round(a.targetBytes()) <= b.base);
    CHECK(b.base + round(b.workBytes()) <= b.target && b.target + round(b.targetBytes()) <= V3DSelfTest::kUnmappedAddress);
}

#pragma mark - The windows that programs draw into with OpenGL. A picture here is a number that counts its references.

static void
hold(void *picture)
{
    ++*static_cast<int *>(picture);
}

static void
aWindowsPicturesGoFromTheProgramToWindowServer()
{
    V3DWindows all;
    CHECK(all.allocateLock());
    int program = 0, connection = 0, first = 1, second = 1, third = 1;
    void *old = nullptr;
    const V3DWindows::Size window = {}, small = {640, 480}, large = {800, 600}, tooLarge = {V3DWindows::kLongestSide + 1, 1};
    V3DWindows::State state;
    V3DWindows::Window *w = all.open(nullptr);
    CHECK(w != nullptr && !all.attach(7, &program, &connection, &window, &state)); // it has no number
    CHECK(!all.name(w, 0, 0x4024) && all.name(w, 7, 0x4024) && !all.name(w, 8, 0x4024));
    CHECK(!all.attach(7, &program, &connection, &window, &state));                 // and no size
    CHECK(!all.shape(w, tooLarge) && all.shape(w, small));
    CHECK(all.attach(7, &program, &connection, &window, &state) && state.size == small && state.has == 0 && state.mode == 0x4024);
    CHECK(all.state(w).any == 0 && all.copy(w, V3DWindows::kFront, hold) == nullptr);
    CHECK(!all.give(7, &program, V3DWindows::kFront, large, &first, &old) && !all.give(7, &program, V3DWindows::kPlaces, small, &first, &old));
    CHECK(all.give(7, &program, V3DWindows::kFront, small, &first, &old) && old == nullptr);
    CHECK(all.copy(w, V3DWindows::kFront, hold) == &first && first == 2 && all.copy(w, V3DWindows::kPlaces, hold) == nullptr);

    // another size: WindowServer has the old picture until the program brings the next
    CHECK(all.shape(w, large) && all.state(w).has == 0 && all.state(w).any == 2 && all.state(w).shown == small && all.state(w).size == large);
    CHECK(all.copy(w, V3DWindows::kFront, hold) == &first && all.copy(7, &program, V3DWindows::kFront, hold) == nullptr);
    CHECK(all.give(7, &program, V3DWindows::kFront, large, &second, &old) && old == &first);
    CHECK(all.give(7, &program, V3DWindows::kBack, large, &third, &old) && old == nullptr && all.state(w).has == 3);
    CHECK(all.copy(7, &program, V3DWindows::kFront, hold) == &second);

    // a size of the program's own, which stays when the window's changes
    CHECK(all.attach(7, &program, &connection, &small, &state) && state.size == small && state.has == 0);
    CHECK(all.shape(w, tooLarge) == false && all.shape(w, large) && all.state(w).size == small && !all.attach(7, &program, &connection, &tooLarge, &state));

    const V3DWindows::Dropped dropped = all.close(w);
    CHECK(dropped.pictures[V3DWindows::kFront] == &second && dropped.pictures[V3DWindows::kBack] == &third);
    CHECK(!all.attach(7, &program, &connection, &window, &state) && !all.give(7, &program, V3DWindows::kFront, large, &first, &old));
    all.destroyLock();
}

static void
aWindowBelongsToOneProgram()
{
    V3DWindows all;
    CHECK(all.allocateLock());
    int one = 0, other = 0, connection = 0, another = 0, third = 0, picture = 1;
    void *old = nullptr;
    const V3DWindows::Size window = {}, size = {64, 64};
    V3DWindows::State state;
    V3DWindows::Window *w = all.open(nullptr), *before = all.open(nullptr);
    CHECK(all.name(before, 9, 4) && all.shape(before, size) && all.name(w, 7, 4) && all.shape(w, size));
    CHECK(all.attach(7, &other, &another, nullptr, &state) && state.size == size); // who only asks has nothing
    CHECK(all.attach(7, &one, &connection, &window, &state) && !all.attach(7, &other, &another, &window, &state));
    CHECK(!all.attach(7, &other, &another, nullptr, &state));
    CHECK(all.give(7, &one, V3DWindows::kFront, size, &picture, &old));
    CHECK(!all.give(7, &other, V3DWindows::kFront, size, &picture, &old) && all.copy(7, &other, V3DWindows::kFront, hold) == nullptr);
    all.leave(&another);
    CHECK(!all.attach(7, &other, &another, &window, &state));
    all.leave(&connection); // the program ends: what it drew stays to see, and only WindowServer sees it
    CHECK(all.copy(w, V3DWindows::kFront, hold) == &picture && all.copy(7, &one, V3DWindows::kFront, hold) == nullptr);
    CHECK(all.attach(7, &other, &another, &window, &state) && state.has == 0 && all.copy(7, &other, V3DWindows::kFront, hold) == nullptr); // nor does the next program
    CHECK(all.copy(w, V3DWindows::kFront, hold) == &picture && all.state(w).any == 1u << V3DWindows::kFront);
    all.leave(&another);
    CHECK(all.close(w).pictures[V3DWindows::kFront] == &picture && all.close(before).pictures[V3DWindows::kFront] == nullptr);
    // a window that a program has opened for itself: another neither draws there nor stands before it with one of the same number
    V3DWindows::Window *own = all.open(&one), *shadow = all.open(&other);
    CHECK(all.name(own, 9, 4) && all.shape(own, size) && all.name(shadow, 9, 5) && all.shape(shadow, size));
    CHECK(all.attach(9, &one, &connection, &window, &state) && state.mode == 4 && all.give(9, &one, V3DWindows::kFront, size, &picture, &old));
    CHECK(all.copy(own, V3DWindows::kFront, hold) == &picture && all.copy(shadow, V3DWindows::kFront, hold) == nullptr);
    all.leave(&connection); // the program makes another device, and goes on with its own window as it is
    CHECK(all.attach(9, &one, &third, &window, &state) && state.has == 1u << V3DWindows::kFront && all.copy(9, &one, V3DWindows::kFront, hold) == &picture);
    all.close(shadow);
    CHECK(!all.attach(9, &other, &another, &window, &state) && all.copy(9, &other, V3DWindows::kFront, hold) == nullptr);
    CHECK(all.close(own).pictures[V3DWindows::kFront] == &picture);
    // a program that opens windows without end has so many and no more, which is nothing to the others
    std::vector<V3DWindows::Window *> many;
    for (uint32_t i = 0; i < V3DWindows::kMost; i++) {
        many.push_back(all.open(&one));
        CHECK(many.back() != nullptr);
    }
    CHECK(all.open(&one) == nullptr);
    many.push_back(all.open(&other));
    many.push_back(all.open(nullptr));
    CHECK(many[V3DWindows::kMost] != nullptr && many.back() != nullptr);
    all.close(many[0]);
    many[0] = all.open(&one);
    CHECK(many[0] != nullptr);
    for (V3DWindows::Window *w : many) {
        all.close(w);
    }
    all.destroyLock();
}

#pragma mark - Who may open the GPU

static void
everyProgramMayOpenTheGPUUnlessTheMachineStartsOtherwise()
{
    const auto may = [](const char *program, const char *clients, uint32_t level) {
        char name[V3DOpens::kName] = "";
        strncpy(name, program, sizeof(name) - 1);
        return V3DOpens::toProgram(name, clients, level);
    };
    // what the kernel is told of WindowServer: yes without an argument, and no wherever it gets no GPU
    CHECK(V3DOpens::toWindowServer(nullptr, V3DOpens::kMetal) && !V3DOpens::toWindowServer(nullptr, 1) && !V3DOpens::toWindowServer(nullptr, 0));
    CHECK(V3DOpens::toWindowServer("Dock,WindowServer", 0) && !V3DOpens::toWindowServer("Dock", V3DOpens::kMetal) && !V3DOpens::toWindowServer("", V3DOpens::kMetal));
    // without an argument, as the driver ships: all of them, OpenGL's too
    CHECK(may("WindowServer", nullptr, V3DOpens::kMetal) && may("Safari", nullptr, V3DOpens::kMetal) && may("", nullptr, V3DOpens::kMetal) && V3DOpens::kOpenGL != 0);
    CHECK(may("Safari", nullptr, 1) && !may("WindowServer", nullptr, 1) && may("WindowServerX", nullptr, 1));
    CHECK(!may("Safari", nullptr, 0) && !may("WindowServer", nullptr, 0) && !may("", nullptr, 0));
    // the driver's own tools, whatever is said
    for (const char *tool : { "v3dmem", "mtlprobe", "caprobe" }) {
        CHECK(may(tool, nullptr, 0) && may(tool, "Dock", 2) && may(tool, "", 0));
    }
    // a list lets in those that are in it, and nobody else
    CHECK(may("Dock", "WindowServer,Dock", 0) && may("WindowServer", "WindowServer,Dock", 1) && !may("Safari", "WindowServer,Dock", 2) && !may("", "Dock", 2));
    CHECK(!may("Dock", "", 2) && !may("Doc", "Dock", 2) && !may("Docks", "Dock", 2));
    CHECK(may("NotificationCent", "NotificationCenter", 0) && may("NotificationCenter", "NotificationCen", 0) && !may("Notification", "NotificationCenter", 0));
}

/// All of them, or those that are named
int
main(int count, char **names)
{
#define TEST(name) { #name, name }
    static const struct { const char *name; void (*run)(); } tests[] = {
        TEST(aPi5ComesUp), TEST(aReleasedResetLineIsLeftAlone), TEST(aFirmwareThatDoesNotHelpStopsBringUp),
        TEST(aStuckPowerControllerStopsBringUp), TEST(anotherGPUIsRefused), TEST(aStartThatFailsTwiceIsTriedAgain), TEST(aStartThatFailsEachTimeEnds), TEST(aStartCanBeMadeToFail),
        TEST(programsMakeMemoryWithoutAGPU), TEST(onlyFreeWholePagesInReachAreMapped),
        TEST(unmappedPagesCanBeMappedAgain), TEST(addressesAreGivenOnceAndTheLowestFirst), TEST(memoryIsWhereAListOfItSays),
        TEST(theSelfTestPassesWithOneReset), TEST(aLaterPi5PassesToo), TEST(aLostInterruptIsToldFromAJobThatHangs), TEST(aJobThatEndedUnnoticedIsRight), TEST(aSecondTryAfterAResetPasses),
        TEST(aWrongWordIsFound),
        TEST(aFaultThatDoesNotComeIsFound), TEST(aFullBinnerShowsInTheStatus), TEST(aWrongPixelIsFoundWhereverItIs),
        TEST(theExpectedPictureIsATriangle), TEST(theScenesAreWhole), TEST(aBinnerGetsMemoryWhenItAsks), TEST(aBinnerGetsMemoryAfterOneThatGotNone),
        TEST(programsHaveAShareOfTheMachinesMemory), TEST(oneProgramLeavesMemoryToTheOthers), TEST(oneProgramHasOnlySoManyConnections), TEST(noPageIsHeldTooOften), TEST(aHoldThatFailsHalfWayLeavesNothing), TEST(aBinnerThatAsksTooOftenFails),
        TEST(aBadAddressThatOnlyTheCachesFindIsTold), TEST(aJobWhoseInterruptNobodyAnswersEnds), TEST(aGPUThatIsMeasuredSaysWhatItDoes), TEST(aResetEmptiesThePageForBadAddresses), TEST(aResetSaysWhatStoodInThePowerControllersWord), TEST(measuringEndsAtTheFirstAnswerThatIsNotAsExpected),
        TEST(aGPUThatDoesNotComeBackFromBeingMeasuredIsTold), TEST(aGPUWhoseFirstMeasuredResetFailsIsLeftAlone), TEST(aJobThatFailsMakesNoOldPages),
        TEST(aMeasuredJobWithoutAnInterruptIsToldSo), TEST(aMeasuredJobThatIsAskedForIsAFailure), TEST(aMeasuredJobThatHangsIsNotSaidToBeLate), TEST(aJobThatFailsWhileMeasuredIsTold), TEST(measuringALittleMakesNoFault), TEST(aListThatGoesOnIsNotOver),
        TEST(memoryGoesBackOnlyWhenTheGPUHasForgottenIt), TEST(aGPUThatDoesNotAnswerKeepsWhatItMayKnow),
        TEST(whatWaitsHasALimit), TEST(memoryThatComesBackWithoutEndDoesNotKeepTheGPU), TEST(twoBinnersInTurnAreLentTheSameMemory),
        TEST(aGPUThatHasNotStartedIsAskedNothing), TEST(aChangeOfProgramsThatFailsIsNotTheProgramsFault), TEST(aFaultThatIsToldWhileTheTablesAreFollowedIsNotTheNextJobs), TEST(memoryThatComesDuringAFlushNeedsAnother), TEST(aProgramWithoutAPageTableIsNotToldThatTheGPUIsGone),
        TEST(aLateEndIsNotTheNextJobs), TEST(anInterruptThatNobodyExpectsDoesNotKeepTheProcessor),
        TEST(aProgramHasOnePlaceHoweverManyThreads), TEST(theBestRankIsNext), TEST(nobodyWaitsForEver), TEST(aRankIsNoTime),
        TEST(aProgramThatHangsTheGPUGetsLessAndLessTime), TEST(aSlowDrawingIsNoDrawingThatHangs),
        TEST(theGPUIsGivenInTheOrderOfArrival), TEST(aProgramWithoutAPauseDoesNotKeepTheGPU),
        TEST(memoryIsMadeAndFreedWhileAJobRuns), TEST(aProgramGetsItsOwnMemoryBackAfterItsJob),
        TEST(nothingThatIsGivenBackIsLeftBehind), TEST(aFaultAfterItsJobDoesNotHitTheNext),
        TEST(interruptsKeepOffAGPUInItsReset), TEST(triesAfterAFailedResetGetRarerAndSoDoTheLines), TEST(aFailedResetIsNotTheEnd),
        TEST(aDrawingIsOneWait), TEST(eachHalfHasItsOwnTime),
        TEST(aBinnerThatFaultsStartsNoRenderer), TEST(aBinnerThatGetsMemoryStartsTheRenderer),
        TEST(aBinnerThatNeedsNoAnswerIsNotFailed), TEST(aDrawingWhoseInterruptIsLostEnds), TEST(aDrawingThatEndedUnnoticedIsRight), TEST(aFullBinnerIsNoHangWhoeverAsks),
        TEST(aLateEndStartsNoRenderer), TEST(theRendererIsStartedOnceWhoeverSeesTheEnd),
        TEST(aShortDrawingLosesNothing),
        TEST(drawingsGoThroughBothHalves), TEST(translationsAreForgottenOnlyAfterAChange),
        TEST(aDrawingRendersOnlyWhatWasSorted), TEST(aBadAddressIsToldWhenThereIsNothingToDraw), TEST(aSingleGroupOfTilesIsNotLookedAt),
        TEST(onlyTilesWithSomethingAreNamed),
        TEST(numbersOfTilesThatMakeNoSenseAreRefused), TEST(theStatisticsAddUp), TEST(eachProgramsTimeIsCounted), TEST(aThreadThatWatchesMissesNoInterrupt),
        TEST(whoeverComesFirstGoesFirstEvenIfTheGateIsClosed),
        TEST(aProgramSeesNoOtherProgramsMemory), TEST(whatABinnerIsLentIsEmptyAndNobodyElsesToSee),
        TEST(manyProgramsShareTheGPU),
        TEST(aCopyIsWhereTheTexturesLookForIt), TEST(aCopyThatReachesPastItsMemoryIsRefused), TEST(memoryStaysUntilItsCopyIsOver), TEST(aCopyOverAHoleIsRefused), TEST(aCopyUnitThatHangsIsUsedNoMore), TEST(aCopyUnitThatNobodyAllowedStaysOff), TEST(theEndOfACopyIsItsOwn), TEST(anEndRightAfterTheTimeIsNoHang), TEST(aHungCopyDoesNotCountAgainstItsProgram), TEST(aCopyUnitThatGoesOnAfterAResetEndsAll), TEST(aCopyUnitThatRestsAfterAResetEndsNothing),
        TEST(aWindowsPicturesGoFromTheProgramToWindowServer), TEST(aWindowBelongsToOneProgram),
        TEST(aLineThatNothingTakesDownIsTold), TEST(aLineThatGoesDownByItselfNeedsNoReset), TEST(aLineThatEachResetStartsAgainIsLeftAlone),
        TEST(aFaultThatTheMMUHoldsIsTold), TEST(whatTakesALineDownIsTold), TEST(aLineThatNobodyAsksIsAsBefore),
        TEST(aLineThatGoesUpAgainIsLookedIntoAgain), TEST(aRegisterThatNobodyKnowsIsNotRead),
        TEST(lookingIntoALineLeavesTheMasksAsTheyWere),
        TEST(whatIsHeldIsWhatWasWritten), TEST(programsOnThreadsKeepWhatIsTheirs), TEST(aWindowsPicturesAreNobodyElses), TEST(aConnectionThatClosesKeepsNoWindow),
        TEST(everyProgramMayOpenTheGPUUnlessTheMachineStartsOtherwise),
    };
    size_t passed = 0;
    for (const auto &test : tests) {
        bool wanted = count < 2;
        for (int i = 1; i < count; i++) {
            wanted |= strcmp(names[i], test.name) == 0;
        }
        if (wanted) {
            test.run();
            printf("ok  %s\n", test.name);
            passed++;
        }
    }
    printf("%zu tests passed\n", passed);
    return passed == 0;
}
