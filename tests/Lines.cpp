// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  Lines.cpp
//
//  An interrupt line that stays up although the GPU has nothing to tell (V3DLineNotes): the model has it for one cause after the other, and the
//  notes must name each of them, and none of the others.
//

#include "Lines.h"
#include <cstdio>
#include <cstdlib>
#include "Model.h"
#include "V3DJobs.h"

namespace {

constexpr V3DLineNotes::Line kCore = V3DLineNotes::kCore, kHub = V3DLineNotes::kHub;

/// A program whose jobs come one after the other, and the kext around it
struct Alone {
    Model m;
    V3DStatistics statistics;
    V3DJobs jobs;
    V3DSpace *space;

    explicit Alone(bool asks = true, bool hasMasks = true)
    {
        m.hasMasks = hasMasks;
        m.prepare();
        CHECK(m.gpu.initialize() == kIOReturnSuccess && statistics.allocateLock() && jobs.allocateLock());
        if (asks) {
            m.gpu.askLinesBy(Model::askLine, &m, hasMasks);
        }
        m.memory.open(0x02000000);
        space = m.memory.openSpace();
        jobs.configure(&m.gpu, &m.memory, &statistics, {
            .context = &m,
            .sleep = [](void *context, void *, uint32_t limit) { static_cast<Model *>(context)->microseconds += limit; },
            .wake = [](void *, void *) {},
            .hold = [](void *, bool) {},
        }, m.own);
        m.program = [] {};
    }
    ~Alone()
    {
        m.memory.closeSpace(space);
        jobs.destroyLock();
        statistics.destroyLock();
    }

    /// Whether it went well. `during` is called while it runs.
    bool
    job(std::function<void()> during = [] {})
    {
        m.program = during;
        BroadcomV3D71DrawResult result;
        jobs.compute(space, {}, &result);
        return result.failed == kBroadcomV3D71DrawDone;
    }

    /// One that writes where no memory is
    void
    fault()
    {
        CHECK(!job([this] {
            uint64_t physical;
            m.translate(0x00001000, true, &physical);
        }));
    }

    bool
    logs(const char *words) const
    {
        for (const std::string &line : m.log) {
            CHECK(line.size() < 240); // V3DPlatform.cpp's has 256
            if (line.find(words) != std::string::npos) {
                return true;
            }
        }
        return false;
    }

    std::string
    text(unsigned i)
    {
        char text[V3DStatistics::kLineText];
        statistics.copyLineText(i, text);
        return text;
    }
};

const char *
told(V3DLineNotes::End end)
{
    return V3DLineNotes::describe(end);
}

/// For whoever wants to see the notes: V3DLINES=1 build/tests
void
show(const Alone &a, const char *what)
{
    if (getenv("V3DLINES") != nullptr) {
        for (const std::string &line : a.m.log) {
            printf("    %s: %s\n", what, line.c_str());
        }
    }
}

/// That these notes name `end` and nothing else
void
checkCause(const Alone &a, V3DLineNotes::End end)
{
    show(a, told(end));
    for (unsigned i = V3DLineNotes::kNotAsked; i <= V3DLineNotes::kNothing; i++) {
        const V3DLineNotes::End other = static_cast<V3DLineNotes::End>(i);
        const std::string words = std::string(told(other)) + (other == V3DLineNotes::kMasking ? "" : ":");
        CHECK(a.logs(words.c_str()) == (other == end));
    }
}

} // namespace

/// As the notes are if the GPU holds the core's line for good, whatever is done: a V3D 7.1.10 can do so, and why is not known
void
aLineThatNothingTakesDownIsTold()
{
    Alone a;
    CHECK(a.job() && a.job());
    a.fault();
    const uint32_t resets = a.m.resets;
    CHECK(a.job([&] { a.m.held[kCore].hold = Model::kForEver; }) && a.m.gpu.looksItself());
    const uint64_t before = a.m.microseconds;
    CHECK(a.job() && a.m.resets == resets + 1 && a.m.gpu.looksItself());
    CHECK(a.m.microseconds - before < 30000); // other programs wait meanwhile
    checkCause(a, V3DLineNotes::kNothing);
    CHECK(a.logs("the core's line, 1000 calls") && a.logs("it began in c (0x0), after a reset") && a.logs("; before: c c c! R c"));
    CHECK(a.logs("the other line is quiet") && a.logs("masked 0xffffffbc")); // the three ends of jobs are not masked, which is as it should be
    CHECK(a.text(2).find(told(V3DLineNotes::kNothing)) == 0);
    // and from then on it costs a question now and then, no storm, no more than one more reset, and no job
    const uint32_t calls = a.m.gpu.calls(kCore).count();
    for (int i = 0; i < 3000; i++) {
        CHECK(a.job([&] { a.m.microseconds += 100000; }));
    }
    CHECK(a.m.resets == resets + 2 && a.m.gpu.calls(kCore).count() - calls < 20);
}

/// A few milliseconds, and it is over by itself. A reset at once would only be taken for the cure.
void
aLineThatGoesDownByItselfNeedsNoReset()
{
    Alone a;
    CHECK(a.job());
    const uint32_t resets = a.m.resets;
    CHECK(a.job([&] { a.m.held[kCore] = { Model::kUntilTime, a.m.microseconds + 11000 }; }) && a.m.gpu.looksItself());
    CHECK(a.job() && a.m.resets == resets && !a.m.gpu.looksItself());
    checkCause(a, V3DLineNotes::kWaiting);
    CHECK(a.logs("a reset never, a fault never"));
    // one that is over before anybody looks
    CHECK(a.job([&] { a.m.held[kCore] = { Model::kUntilTime, a.m.microseconds + 6000 }; }));
    a.m.microseconds += V3DJobs::kListenPause + 100000;
    CHECK(a.job() && a.m.resets == resets && !a.m.gpu.looksItself());
    CHECK(a.text(2).find(told(V3DLineNotes::kBefore)) == 0 || a.text(2).find(told(V3DLineNotes::kWaiting)) == 0);
    a.m.microseconds += V3DJobs::kQuiet + 1;
    CHECK(a.job() && a.logs("by itself"));
}

/// If a reset is what starts it, another one is no cure: the line is up again, for as long
void
aLineThatEachResetStartsAgainIsLeftAlone()
{
    {
        Alone a;
        CHECK(a.job());
        a.m.burst = 12000;
        a.fault();
        const uint32_t resets = a.m.resets;
        CHECK(a.job() && a.m.resets == resets && !a.m.gpu.looksItself());
        checkCause(a, V3DLineNotes::kWaiting);
        CHECK(a.logs("in R (0x0)") || a.logs("after R (0x0)") || a.logs("in c (0xe00002")); // the reset, or the job that made it necessary
    }
    {   // one that is longer than anybody waits: the reset makes it worse, which shows a second later
        Alone a;
        CHECK(a.job());
        a.m.burst = 200000;
        a.fault();
        const uint32_t resets = a.m.resets;
        CHECK(a.job() && a.m.resets == resets + 1 && a.m.gpu.looksItself());
        checkCause(a, V3DLineNotes::kNothing);
        a.m.microseconds += V3DJobs::kListenPause;
        CHECK(a.job() && a.m.resets == resets + 1 && !a.m.gpu.looksItself());
        CHECK(a.text(2).find(told(V3DLineNotes::kWaiting)) == 0);
    }
    {   // one that is too short to be given up shows in the longest run of calls
        Alone a;
        CHECK(a.job() && a.m.gpu.calls(kCore).longestRun() < 10);
        a.m.burst = 2000;
        a.fault();
        CHECK(a.job() && !a.m.gpu.looksItself());
        CHECK(a.m.gpu.calls(kCore).longestRun() > 100 && a.m.gpu.calls(kCore).longestRun() < V3DGPU::kMostInterrupts);
    }
}

void
aFaultThatTheMMUHoldsIsTold()
{
    Alone a;
    a.fault();
    const uint32_t resets = a.m.resets;
    CHECK(a.job([&] { a.m.held[kHub].hold = Model::kUntilLetGo; }) && a.m.gpu.looksItself());
    CHECK(a.job() && a.m.resets == resets && !a.m.gpu.looksItself());
    checkCause(a, V3DLineNotes::kLettingGo);
    CHECK(a.logs("the hub's line, 1000 calls") && !a.logs("the core's line"));
}

void
whatTakesALineDownIsTold()
{
    {
        Alone a;
        CHECK(a.job([&] { a.m.held[kCore].hold = Model::kUntilCleared; }) && a.job());
        checkCause(a, V3DLineNotes::kClearing);
        CHECK(a.m.resets == 0 && !a.m.gpu.looksItself());
    }
    {   // what the status does not show: it is back as soon as it is not masked, and then a reset is tried
        Alone a;
        CHECK(a.job([&] { a.m.held[kCore].hold = Model::kWhileUnmasked; }) && a.job());
        checkCause(a, V3DLineNotes::kMasking);
        CHECK(a.logs("back when unmasked") && a.m.resets == 1 && a.m.gpu.looksItself());
    }
    {
        Alone a;
        CHECK(a.job([&] { a.m.resetsUntilQuiet = 1; }) && a.job());
        checkCause(a, V3DLineNotes::kResetting);
        CHECK(a.m.resets == 1 && !a.m.gpu.looksItself());
    }
    {   // both at once
        Alone a;
        CHECK(a.job([&] { a.m.held[kCore].hold = a.m.held[kHub].hold = Model::kForEver; }) && a.job());
        CHECK(a.logs("the other line is up too"));
    }
    {   // a job that fails while the line is up: its reset is among the notes, and its fault is still told
        Alone a;
        CHECK(a.job());
        a.m.resetsUntilQuiet = 5;
        a.fault();
        CHECK(a.job() && a.logs("1 resets since"));
    }
}

void
aLineThatNobodyAsksIsAsBefore()
{
    Alone a(false);
    CHECK(a.job([&] { a.m.resetsUntilQuiet = 1; }) && a.job());
    CHECK(a.m.resets == 1 && !a.m.gpu.looksItself() && a.m.asked.empty() && a.m.log.size() == 1 && a.text(0).empty());
}

/// Each time that the line goes up has a cause of its own, also soon after the last time, and the notes are of that time alone
void
aLineThatGoesUpAgainIsLookedIntoAgain()
{
    Alone a;
    CHECK(a.job([&] { a.m.held[kCore].hold = Model::kUntilCleared; }) && a.job() && !a.m.gpu.looksItself());
    CHECK(a.logs("a fault never"));
    a.m.microseconds += 100000; // less than V3DJobs::kQuiet
    a.m.log.clear();
    a.fault();
    const uint32_t resets = a.m.resets;
    CHECK(a.job([&] { a.m.held[kHub].hold = Model::kUntilLetGo; }) && a.m.gpu.looksItself());
    a.m.microseconds += V3DJobs::kListenPause;
    CHECK(a.job() && a.m.resets == resets && !a.m.gpu.looksItself());
    checkCause(a, V3DLineNotes::kLettingGo);
    CHECK(a.text(0).find("the hub's line") == 0 && a.text(0).find("a fault never") == std::string::npos);
}

/// A V3D 7.1.7, of whose register of masks it is not known whether it can be read
void
aRegisterThatNobodyKnowsIsNotRead()
{
    Alone a(true, false);
    CHECK(a.job([&] { a.m.held[kCore].hold = Model::kUntilCleared; }) && a.job() && !a.m.gpu.looksItself());
    checkCause(a, V3DLineNotes::kClearing);
    CHECK(a.logs("masked 0x0"));
}

/// Looking into a line masks everything meanwhile, and unmasks the ends of jobs again. So does a reset.
void
lookingIntoALineLeavesTheMasksAsTheyWere()
{
    constexpr uint32_t kEnds = 0x43;
    Alone a;
    CHECK(a.job() && a.m.resets == 0 && (a.m.read(Model::kCore, 0x5c) & kEnds) == 0);
    uint32_t unmasked = 0;
    a.m.takes = [&](uint32_t at, uint32_t value) {
        unmasked += at == 0x64 && (value & kEnds) != 0;
        return false;
    };
    CHECK(a.job([&] { a.m.held[kCore].hold = Model::kForEver; }) && a.job() && a.logs(told(V3DLineNotes::kNothing)));
    CHECK(a.m.resets == 1 && unmasked == 2);
}
