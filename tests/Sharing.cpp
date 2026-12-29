// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  Sharing.cpp
//
//  Several programs and one GPU: whose turn it is, what becomes of memory that is given back while jobs run, and of a GPU that does not
//  come back from a reset. The last test does it all at once with many threads; tools/test.sh runs it with ThreadSanitizer too.
//

#include "Sharing.h"
#include <random>
#include <tuple>
#include "Bench.h"

#pragma mark - Memory

/// A GPU that did not start, which the kext offers when WindowServer cannot do without one: nobody touches its registers, or the model stops
/// the test, and memory that is given back goes at once.
void
programsMakeMemoryWithoutAGPU()
{
    Bench b(Bench::kNoGPU);
    V3DMapping first, second, third;
    for (V3DMapping *mapping : { &first, &second, &third }) {
        b.reserve(mapping);
    }
    CHECK(b.memory.retire(&first) && b.forget() == &first);
    CHECK(b.memory.retire(&second) && b.forget(b.one, &second) == &second);
    CHECK(b.memory.retire(&third) && b.turn() == &third);
    CHECK(!b.m.gpu.handleCoreInterrupt() && !b.m.gpu.handleHubInterrupt());
    b.m.gpu.look();
    b.m.gpu.silence();
    CHECK(b.m.gpu.recover() != kIOReturnSuccess && b.m.gpu.initialize() != kIOReturnSuccess);
    CHECK(b.memory.use().given == 0 && !b.memory.isWaiting() && !b.m.powered);
}

void
memoryGoesBackOnlyWhenTheGPUHasForgottenIt()
{
    Bench b;
    V3DMapping first, second, third;
    first.made = true; // the others are wrapped
    b.reserve(&first);
    b.memory.take();
    CHECK(b.memory.tables().load(b.one) != 0);
    CHECK(!b.memory.retire(&first) && b.memory.isWaiting(&first)); // somebody has the GPU, and will see to it
    CHECK(b.entry(first) != 0);                                    // the job may still use it
    b.reserve(&second);
    CHECK(second.address != first.address && b.memory.use().given == 2 * kUnit && b.memory.use().waiting == kUnit);
    CHECK(b.memory.use().waitingMade == kUnit);
    unsigned flushes = 0;
    V3DMapping *forgotten = b.memory.forget(true, [&] {
        CHECK(b.entry(first) == 0); // before the GPU is asked, or it could read the entry again
        if (flushes++ == 0) {
            b.reserve(&third);
            CHECK(third.address > second.address);
            CHECK(!b.memory.retire(&second)); // while the GPU is asked: it is asked again
            CHECK(b.memory.use().waiting == 2 * kUnit && b.memory.use().waitingMade == kUnit);
        }
        return true;
    });
    CHECK(flushes == 2 && count(forgotten) == 2 && !b.memory.isWaiting() && !b.memory.isWaiting(&first));
    CHECK(b.memory.use().given == kUnit && b.memory.use().waiting == 0 && b.memory.use().waitingMade == 0);
    CHECK(b.memory.retire(&third)); // nobody has the GPU: whoever gives it back has to ask
    CHECK(b.memory.forget(true, [] { return true; }) == &third);
    CHECK(b.memory.use().given == 0 && b.memory.use().free == (1ull << 32) - 0x02000000);
    V3DMapping again;
    b.reserve(&again);
    CHECK(again.address == first.address);
}

void
aGPUThatDoesNotAnswerKeepsWhatItMayKnow()
{
    Bench b;
    V3DMapping before, after, other;
    b.reserve(&before);
    b.memory.take();
    b.memory.begin();
    V3DMapping during;
    b.reserve(&during); // the job finds it, if the program tells it of the address while it runs
    b.memory.retire(&before);
    b.memory.retire(&during);
    CHECK(b.memory.forget(true, [] { return false; }) == nullptr && b.memory.isWaiting(&before) && b.memory.isWaiting(&during));
    b.reserve(&after); // the job is over
    b.memory.retire(&after);
    b.reserve(&other);
    CHECK(other.address > after.address && b.memory.use().waiting == 3 * kUnit);
    CHECK(b.memory.forget(false, [] { CHECK(!"asked"); return true; }) == &after);
    CHECK(b.memory.isWaiting(&before) && b.memory.isWaiting(&during) && b.memory.use().waiting == 2 * kUnit);
    CHECK(count(b.memory.forget(true, [] { return true; })) == 2);
}

/// A job told its end twice, and the handler of the second comes only when the next job runs: that one is not over.
void
aLateEndIsNotTheNextJobs()
{
    Bench b;
    unsigned ran = 0;
    b.m.program = [&] {
        ran++;
        CHECK(!b.m.gpu.handleCoreInterrupt()); // the late one
    };
    b.m.cell(Model::kCore, 0x50) |= 1 << 0 | 1 << 1 | 1 << 6; // of every queue
    CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone && ran == 1);
}

/// Else a Pi can stand still for good, with the core's line up and its handler called without end.
void
anInterruptThatNobodyExpectsDoesNotKeepTheProcessor()
{
    {   // left standing by a reset, with nothing masked: the handler is kept off until all is masked
        Bench b;
        b.m.program = [] {};
        b.m.strange = 1 << 4 | 1 << 20;
        CHECK(b.m.gpu.recover() == kIOReturnSuccess && b.m.mostServed == 0);
        CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone && b.m.mostServed == 1); // the job's own
    }
    {   // one that comes in spite of its mask: cleared, and the job knows nothing of it
        Bench b;
        b.m.leaks = 1 << 20;
        b.m.program = [&] { b.m.cell(Model::kCore, 0x50) |= 1 << 20; };
        CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone && b.m.mostServed == 2 && b.m.log.size() == 1); // and the job's own
    }
    {   // one that cannot be cleared: the line is given up, the job fails, and the reset brings the GPU back
        Bench b;
        const uint32_t resets = b.m.resets;
        b.m.leaks = 1 << 20;
        b.m.leaksStay = true;
        b.m.program = [&] { b.m.cell(Model::kCore, 0x50) |= 1 << 20; };
        const BroadcomV3D71DrawResult result = b.compute(b.one);
        CHECK(result.failed == kBroadcomV3D71Computing && (result.coreStatus & 1 << 20) != 0 && b.m.resets == resets + 1);
        CHECK(b.m.mostServed == V3DGPU::kMostInterrupts && !b.m.gpu.isStuck());
        b.m.program = [] {};
        CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone);
    }
    {   // among many short jobs, each of which brings a hundred
        Bench b;
        b.m.leaks = 1 << 20; // (only so that the model looks at the line)
        b.m.program = [&] {
            for (int i = 0; i < 100; i++) {
                b.m.cell(Model::kCore, 0x50) |= 1 << 20;
                (void)b.m.read(Model::kCore, 0x50);
            }
        };
        unsigned jobs = 0;
        while (b.compute(b.one).failed == kBroadcomV3D71DrawDone) {
            CHECK(++jobs < 20);
        }
        CHECK(jobs > 5 && !b.m.gpu.isStuck());
    }
    {   // the line is up with nothing in the status: no job fails, and a reset at once lowers it
        Bench b;
        b.m.program = [] {};
        const uint32_t resets = b.m.resets;
        b.m.resetsUntilQuiet = 1;
        CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone && b.m.gpu.looksItself() && b.m.mostServed == V3DGPU::kMostInterrupts);
        CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone && !b.m.gpu.looksItself() && b.m.resets == resets + 1);
        b.m.microseconds += V3DJobs::kQuiet + 1;
        CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone && b.m.log.size() == 2 && b.m.log[1].find("try 1, a reset") != std::string::npos);
        // a second time: it is counted, and the first one's job stays
        b.m.resetsUntilQuiet = 1;
        CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone && b.compute(b.one).failed == kBroadcomV3D71DrawDone);
        V3DStatistics::Numbers n;
        b.m.microseconds += V3DStatistics::kPeriod;
        CHECK(b.statistics.sample(b.m.microseconds, &n) && n.lineUps == 2 && n.lineUpJob == 1 && n.jobs == 5 && n.failedJobs == 0);
        unsigned told = 0; // the second time there is a reset that may have done it, and it is told
        for (const std::string &line : b.m.log) {
            told += line.find("before that, reset ") != std::string::npos;
        }
        CHECK(told == 1);
    }
    {   // the same, but only the second try helps, which is an ordinary reset too: a V3D may not come back from a deeper one until the machine
        // is started anew. A job that takes too long and one that faults are found
        Bench b;
        b.m.program = [] {};
        b.m.resetsUntilQuiet = 3; // the one of the first try, the one after the job that hangs, and the one of the second try
        const size_t pulls = b.m.pmWrites.size();
        for (int i = 0; i < 5; i++) {
            CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone && b.m.gpu.looksItself());
        }
        b.m.neverDone = true;
        CHECK(b.compute(b.one).result == static_cast<uint32_t>(kIOReturnTimeout));
        b.m.neverDone = false;
        CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone);
        b.m.microseconds += V3DJobs::kListenPause;
        CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone && !b.m.gpu.looksItself());
        b.m.microseconds += V3DJobs::kQuiet + 1;
        CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone && b.m.log.back().find("try 2") != std::string::npos);
        CHECK(b.m.pmWrites.size() == pulls); // nobody touches the reset line of a GPU that runs
    }
    {   // nothing helps: a try now and then, less and less often, no reset after the second, and still no job fails
        Bench b;
        b.m.program = [&] { b.m.microseconds += 100000; };
        const uint32_t resets = b.m.resets;
        b.m.resetsUntilQuiet = 1000;
        for (int i = 0; i < 3000; i++) {
            CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone);
        }
        CHECK(b.m.resets == resets + 2 && b.m.log.size() == 1);
    }
    {   // one of ours that comes again and again
        Bench b;
        b.m.program = [] {};
        b.m.leaks = 1 << 6;
        b.m.leaksStay = true;
        CHECK(b.compute(b.one).failed == kBroadcomV3D71Computing && !b.m.gpu.isStuck());
        b.m.leaksStay = false;
        CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone);
    }
}

/// Programs that give memory back without a pause: the GPU goes on to the next all the same, and who gave the last piece sees to it.
void
memoryThatComesBackWithoutEndDoesNotKeepTheGPU()
{
    Bench b;
    std::vector<V3DMapping> pieces(100);
    size_t next = 0;
    bool sees = false;
    const auto give = [&] {
        b.reserve(&pieces[next]);
        sees = b.memory.retire(&pieces[next++]);
        return true;
    };
    b.memory.take();
    give();
    CHECK(!sees);
    CHECK(count(b.memory.forget(true, give)) == V3DMemory::kMostRounds && next == V3DMemory::kMostRounds + 1);
    CHECK(sees && b.memory.isWaiting() && b.memory.isWaiting(b.one) && !b.memory.isWaiting(b.m.own));
    CHECK(b.forget() == &pieces[next - 1] && !b.memory.isWaiting() && !b.memory.isWaiting(b.one));
}

void
whatWaitsHasALimit()
{
    Bench b;
    V3DMapping large, small;
    CHECK(b.memory.reserve(b.one, &large, static_cast<uint32_t>(V3DMemory::kMostWaiting)) == kIOReturnSuccess);
    b.reserve(&small);
    b.memory.take();
    CHECK(!b.memory.retire(&large) && !b.memory.isWaitingTooMuch());
    CHECK(!b.memory.retire(&small) && b.memory.isWaitingTooMuch());
    b.memory.forget(true, [] { return true; });
    CHECK(!b.memory.isWaitingTooMuch());
}

#pragma mark - Turns

void
theGPUIsGivenInTheOrderOfArrival()
{
    Bench b;
    constexpr int kThreads = 40; // many
    std::vector<uint32_t> order;
    std::vector<V3DSpace *> programs; // each thread is one
    for (int i = 0; i <= kThreads; i++) {
        programs.push_back(b.memory.openSpace());
    }
    b.m.program = [&] {
        const uint32_t who = b.m.cell(Model::kCore, 0x948);
        if (who == 0) {
            b.openUntil([&] { return b.slept == kThreads; });
        }
        order.push_back(who);
    };
    std::vector<std::thread> threads;
    for (int i = 0; i <= kThreads; i++) {
        threads.emplace_back([&, i] { CHECK(b.compute(programs[i], static_cast<uint32_t>(i)).failed == kBroadcomV3D71DrawDone); });
        while (i == 0 ? ({ const std::lock_guard<std::mutex> lock(b.gate); !b.held; }) : b.slept < i) {
            std::this_thread::yield();
        }
    }
    for (std::thread &thread : threads) {
        thread.join();
    }
    for (uint32_t i = 0; i <= kThreads; i++) {
        CHECK(order[i] == i);
        b.memory.closeSpace(programs[i]);
    }
}

/// Twenty threads of one program wait, on two connections, and then another program comes: it is next, and theirs keep their order.
void
aProgramHasOnePlaceHoweverManyThreads()
{
    Bench b;
    constexpr int kThreads = 20;
    std::vector<uint32_t> order;
    const int program = 0;
    V3DSpace *connections[2] = { b.memory.openSpace(&program), b.memory.openSpace(&program) }, *other = b.memory.openSpace(&b);
    CHECK(connections[0]->line == connections[1]->line && other->line != connections[0]->line && b.one->line != other->line);
    b.m.program = [&] {
        const uint32_t who = b.m.cell(Model::kCore, 0x948);
        if (who == 0) {
            b.openUntil([&] { return b.slept == kThreads + 2; });
        }
        order.push_back(who);
    };
    std::vector<std::thread> threads;
    for (int i = 0; i <= kThreads + 2; i++) { // the last two are the other's
        threads.emplace_back([&, i] { b.compute(i > kThreads ? other : connections[i % 2], static_cast<uint32_t>(i)); });
        while (i == 0 ? ({ const std::lock_guard<std::mutex> lock(b.gate); !b.held; }) : b.slept < i) {
            std::this_thread::yield();
        }
    }
    for (std::thread &thread : threads) {
        thread.join();
    }
    CHECK(order.size() == kThreads + 3 && order[0] == 0 && order[1] == kThreads + 1 && order[2] == 1 && order[3] == kThreads + 2);
    for (uint32_t i = 2; i <= kThreads; i++) {
        CHECK(order[i + 2] == i);
    }
    b.memory.closeSpace(connections[0]);
    b.compute(connections[1], 99); // the line is still there
    b.memory.closeSpace(connections[1]);
    b.memory.closeSpace(other);
}

/// Whoever comes while the first job runs, in this order, and in which order they have the GPU then. A number is a program, and a job of it.
static std::vector<uint32_t>
orderOf(Bench &b, const std::vector<std::tuple<V3DSpace *, uint32_t, uint32_t>> &comers) // whose, its number, its rank
{
    std::vector<uint32_t> order;
    b.slept = 0;
    b.m.program = [&] {
        const uint32_t who = b.m.cell(Model::kCore, 0x948);
        if (who == 0) {
            b.openUntil([&] { return b.slept == static_cast<int>(comers.size()); });
        } else {
            order.push_back(who);
        }
    };
    V3DSpace *before = b.memory.openSpace();
    std::vector<std::thread> threads;
    threads.emplace_back([&] { b.compute(before, 0); });
    while (({ const std::lock_guard<std::mutex> lock(b.gate); !b.held; })) {
        std::this_thread::yield();
    }
    for (int i = 0; i < static_cast<int>(comers.size()); i++) {
        threads.emplace_back([&, i] {
            const auto &[client, who, rank] = comers[static_cast<size_t>(i)];
            CHECK(b.compute(client, who, nullptr, rank).failed == kBroadcomV3D71DrawDone);
        });
        while (b.slept <= i) {
            std::this_thread::yield();
        }
    }
    for (std::thread &thread : threads) {
        thread.join();
    }
    b.memory.closeSpace(before);
    return order;
}

void
theBestRankIsNext()
{
    Bench b;
    constexpr uint32_t kOrdinary = kBroadcomV3D71RankOrdinary, kHigh = kBroadcomV3D71RankHigh, kLow = kBroadcomV3D71RankLow;
    const int names[5] = {};
    V3DSpace *windowServer = b.memory.openSpace(&names[0], true), *p[4];
    for (int i = 0; i < 4; i++) {
        p[i] = b.memory.openSpace(&names[i + 1]);
    }
    using Order = std::vector<uint32_t>;
    // WindowServer first whatever it asks for, then by rank, and those of one rank as they came
    CHECK((orderOf(b, { { p[0], 1, kLow }, { p[1], 2, kOrdinary }, { p[2], 3, kHigh }, { p[3], 4, kOrdinary }, { windowServer, 5, kLow } }) == Order{ 5, 3, 2, 4, 1 }));
    // the jobs of one program keep their order, and a job that others hurry is not behind another program for one of its own that nobody does
    CHECK((orderOf(b, { { p[1], 1, kOrdinary }, { p[0], 2, kLow }, { p[0], 3, kHigh }, { p[2], 4, kOrdinary } }) == Order{ 2, 3, 1, 4 }));
    // but the low job after them is low again
    CHECK((orderOf(b, { { p[0], 1, kHigh }, { p[0], 2, kLow }, { p[1], 3, kOrdinary }, { p[2], 4, kOrdinary } }) == Order{ 1, 3, 4, 2 }));
    // whoever has waited longest is passed so many times, and then goes before a better one; the next that waits as long after it
    std::vector<std::tuple<V3DSpace *, uint32_t, uint32_t>> comers = { { p[0], 1, kLow }, { p[1], 2, kOrdinary } };
    for (uint32_t i = 0; i < 2 * V3DTurns::kMostPasses + 1; i++) {
        comers.push_back({ windowServer, 100 + i, kOrdinary });
    }
    const Order order = orderOf(b, comers);
    CHECK(order.size() == comers.size() && order[V3DTurns::kMostPasses] == 1 && order[2 * V3DTurns::kMostPasses + 1] == 2 && order.back() >= 100);
    b.memory.closeSpace(windowServer);
    for (V3DSpace *space : p) {
        b.memory.closeSpace(space);
    }
}

/// Programs of better ranks that never stop, and one of the lowest: it has its turns all the same, and so has everybody.
void
nobodyWaitsForEver()
{
    Bench b;
    V3DSpace *programs[4] = { b.memory.openSpace(&b.gate, true), b.memory.openSpace(), b.memory.openSpace(), b.memory.openSpace() };
    const uint32_t ranks[4] = { 0, kBroadcomV3D71RankHigh, kBroadcomV3D71RankOrdinary, kBroadcomV3D71RankLow };
    uint64_t turns = 0, last[4] = {}, longest[4] = {}, had[4] = {}; // with the gate
    std::atomic<bool> over = false;
    b.m.program = [&] {
        const uint32_t who = b.m.cell(Model::kCore, 0x948);
        turns++;
        if (last[who] != 0) {
            longest[who] = std::max(longest[who], turns - last[who]);
        }
        last[who] = turns;
        if (++had[who] >= 200 && who == 3) {
            over = true;
        }
        const auto end = std::chrono::steady_clock::now() + std::chrono::milliseconds(20);
        const int before = b.queued; // until the one before is back, so that everybody waits all the time
        b.gate.unlock();
        while (b.queued == before && !over && std::chrono::steady_clock::now() < end) {
            std::this_thread::yield();
        }
        b.gate.lock();
    };
    std::vector<std::thread> threads;
    for (uint32_t i = 0; i < 4; i++) {
        for (int k = 0; k < 2; k++) { // two, so that one of them waits when the other is through
            threads.emplace_back([&, i] {
                while (!over) {
                    CHECK(b.compute(programs[i], i, nullptr, ranks[i]).failed == kBroadcomV3D71DrawDone);
                }
            });
        }
    }
    for (std::thread &thread : threads) {
        thread.join();
    }
    // the last in a list of three, each of which goes after so many turns at the latest
    for (uint32_t i = 0; i < 4; i++) {
        CHECK(had[i] > 0 && longest[i] <= 4 * (V3DTurns::kMostPasses + 1));
        b.memory.closeSpace(programs[i]);
    }
    CHECK(had[0] > had[1] && had[0] > had[2] && had[0] > had[3]);
}

/// A kext that knows no ranks takes the bits for a long time, and gives what it gives for 0; one that does takes them off.
void
aRankIsNoTime()
{
    Bench b;
    b.m.neverDone = true;
    for (const auto &[milliseconds, expected] : { std::pair<uint32_t, uint64_t>{ 0, V3DJobs::kLimit }, { kBroadcomV3D71RankLow, V3DJobs::kLimit },
                                                  { kBroadcomV3D71RankHigh, V3DJobs::kLimit }, { 5, 5 }, { kBroadcomV3D71RankLow | 5, 5 } }) {
        V3DSpace *program = b.memory.openSpace(); // each its first that hangs
        const uint64_t began = b.m.microseconds;
        CHECK(b.compute(program, 0, nullptr, milliseconds).result == static_cast<uint32_t>(kIOReturnTimeout));
        const uint64_t took = (b.m.microseconds - began) / 1000;
        CHECK(took >= expected && took < expected + 5);
        b.memory.closeSpace(program);
    }
}

/// Jobs that never end: each program pays for its own. Good jobs between them do not help, time does, and a long job that ends well.
void
aProgramThatHangsTheGPUGetsLessAndLessTime()
{
    Bench b;
    V3DSpace *other = b.memory.openSpace();
    const auto milliseconds = [&](V3DSpace *client) {
        b.m.neverDone = true;
        const uint64_t began = b.m.microseconds;
        CHECK(b.compute(client).result == static_cast<uint32_t>(kIOReturnTimeout));
        b.m.neverDone = false;
        return (b.m.microseconds - began) / 1000;
    };
    const auto isAbout = [](uint64_t is, uint64_t expected) { return is >= expected && is < expected + 100; };
    uint32_t takes = 0;
    b.m.program = [&] { b.m.microseconds += takes; };
    for (const uint64_t expected : { 2000, 2000, 1000, 500, 250, 250 }) {
        CHECK(isAbout(milliseconds(b.one), expected));
        CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone);
    }
    CHECK(isAbout(milliseconds(other), 2000));
    b.m.microseconds += V3DJobs::kPause; // it is tried again, and then has to wait twice as long
    CHECK(isAbout(milliseconds(b.one), 2000) && isAbout(milliseconds(b.one), 250));
    b.m.microseconds += V3DJobs::kPause;
    CHECK(isAbout(milliseconds(b.one), 250));
    b.m.microseconds += V3DJobs::kPause;
    takes = 600000; // this one is well
    CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone);
    takes = 0;
    CHECK(isAbout(milliseconds(b.one), 2000) && isAbout(milliseconds(b.one), 2000) && isAbout(milliseconds(b.one), 1000));
    b.m.microseconds += V3DJobs::kForgiven + V3DJobs::kPause;
    CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone);
    CHECK(isAbout(milliseconds(b.one), 2000) && isAbout(milliseconds(b.one), 2000) && isAbout(milliseconds(b.one), 1000));
    b.memory.closeSpace(other);
}

/// Memory that others keep busy makes every job slow: one that moves on is neither failed nor counted against its program. One that stands still
/// is given up in its usual time, and one that moves on without end a while later.
void
aSlowDrawingIsNoDrawingThatHangs()
{
    Bench b;
    const V3DScene &s = v3dSmallScene;
    const BroadcomV3D71Draw draw = { s.binStart, s.binEnd, s.tileState, s.tileLists, s.end - s.tileLists, s.renderStart, s.renderEnd, 0 };
    V3DSpace *innocent = b.memory.openSpace(), *endless = b.memory.openSpace();
    for (V3DSpace *space : { innocent, endless }) {
        CHECK(b.memory.tables().map(space, s.base, Model::physical(Model::kWork), s.workBytes(), true) == kIOReturnSuccess);
        CHECK(b.memory.tables().map(space, s.target, Model::physical(Model::kPicture), s.targetBytes(), true) == kIOReturnSuccess);
    }
    BroadcomV3D71DrawResult result;
    const auto milliseconds = [&](V3DSpace *space, uint64_t takes, uint64_t moves) {
        b.m.lists[0] = b.m.lists[1] = { takes * 1000, moves * 1000 };
        const uint64_t began = b.m.microseconds;
        const std::lock_guard<std::mutex> lock(b.gate);
        b.jobs.draw(space, draw, {}, &result);
        return (b.m.microseconds - began) / 1000;
    };
    const auto isAbout = [](uint64_t is, uint64_t expected) { return is >= expected && is < expected + 100; };
    const auto timedOut = [&] { return result.failed == kBroadcomV3D71DrawBinning && result.result == static_cast<uint32_t>(kIOReturnTimeout); };
    const uint32_t resets = b.m.resets;
    for (int i = 0; i < 10; i++) { // each half for much longer than the limit
        const uint64_t took = milliseconds(innocent, 5000, i % 2 == 0 ? 20 : 1900);
        CHECK(result.failed == kBroadcomV3D71DrawDone && result.result == 0 && isAbout(took, 10000));
        CHECK(result.binMicroseconds >= 5000000 && result.renderMicroseconds >= 5000000);
    }
    CHECK(b.m.resets == resets);
    for (const uint64_t expected : { 2000, 2000, 1000, 500, 250 }) { // it has lost nothing by that, and if it hangs it is as ever
        CHECK(isAbout(milliseconds(innocent, 5000, 0), expected) && timedOut());
    }
    CHECK(b.m.resets == resets + 5);
    for (const uint64_t expected : { 2000, 2000, 1000, 500, 250 }) {
        CHECK(isAbout(milliseconds(endless, ~0u, 20), V3DGPU::kMostLimits * expected) && timedOut());
    }
    CHECK(isAbout(milliseconds(innocent, 200, 20), 400) && result.failed == kBroadcomV3D71DrawDone); // though it has only 250 for each half now
    b.memory.closeSpace(innocent);
    b.memory.closeSpace(endless);
}

/// A job that is so short that its thread never lets go of the gate: who came meanwhile waits for the gate and not asleep, and the
/// program that has just had the GPU can be back at the gate first. It must not get the next turn for that.
void
whoeverComesFirstGoesFirstEvenIfTheGateIsClosed()
{
    Bench b;
    std::vector<uint32_t> order; // with the gate
    std::atomic<int> rounds = 0;
    V3DSpace *second = b.memory.openSpace();
    constexpr int kRounds = 2000;
    b.m.program = [&] {
        const uint32_t who = b.m.cell(Model::kCore, 0x948);
        order.push_back(who);
        if (who == 1) {
            const int before = b.queued; // the gate stays closed until the other has come
            rounds++;
            const auto end = std::chrono::steady_clock::now() + std::chrono::seconds(20);
            while (b.queued == before) {
                CHECK(std::chrono::steady_clock::now() < end); // it is still at the gate with the job before: somebody passed it
                std::this_thread::yield();
            }
        }
    };
    std::thread other([&] {
        for (int i = 0; i < kRounds; i++) {
            while (rounds <= i) {
                std::this_thread::yield();
            }
            b.compute(second, 2);
        }
    });
    for (int i = 0; i < kRounds; i++) {
        b.compute(nullptr, 1);
        b.compute(nullptr, 3); // at once
    }
    other.join();
    CHECK(order.size() == 3 * kRounds);
    for (int i = 0; i < kRounds; i++) {
        CHECK(order[3 * i] == 1 && order[3 * i + 1] == 2 && order[3 * i + 2] == 3);
    }
    b.memory.closeSpace(second);
}

/// Three programs that draw without a pause, and one that wants the GPU now and then: that one waits for the job that runs and for the
/// ones that were there before it, and for no more.
void
aProgramWithoutAPauseDoesNotKeepTheGPU()
{
    Bench b;
    constexpr uint64_t kGreedy = 3;
    uint64_t begun = 0, asked = 0, longest = 0, turns = 0; // with the gate
    std::atomic<bool> over = false;
    b.m.program = [&] {
        begun++;
        if (b.m.cell(Model::kCore, 0x948) == 1) {
            longest = std::max(longest, begun - 1 - asked);
            turns++;
        }
        b.gate.unlock();
        std::this_thread::yield();
        b.gate.lock();
    };
    std::vector<std::thread> threads;
    for (uint64_t i = 0; i < kGreedy; i++) {
        threads.emplace_back([&] {
            while (!over) {
                b.compute(nullptr);
            }
        });
    }
    for (int i = 0; i < 200; i++) {
        BroadcomV3D71Compute compute = {};
        compute.cfg[6] = 1;
        BroadcomV3D71DrawResult result;
        b.gate.lock();
        asked = begun;
        b.jobs.compute(b.one, compute, &result);
        b.gate.unlock();
        std::this_thread::yield();
    }
    over = true;
    for (std::thread &thread : threads) {
        thread.join();
    }
    CHECK(turns == 200 && longest <= kGreedy);
}

#pragma mark - Jobs and memory

void
memoryIsMadeAndFreedWhileAJobRuns()
{
    Bench b;
    V3DMapping used, made;
    b.reserve(&used);
    std::atomic<bool> runs = false, done = false;
    b.m.program = [&] {
        uint64_t physical;
        CHECK(b.m.translate(used.address, true, &physical));
        runs = true;
        b.openUntil([&] { return done.load(); });
        b.m.forgetsByItself(); // the GPU may read the entry again at any time
        CHECK(b.m.translate(used.address, true, &physical) && physical == Model::physical(Model::kPicture));
    };
    V3DSpace *program = b.one;
    V3DMapping *forgotten = nullptr;
    std::thread job([&] { CHECK(b.compute(program, 0, &forgotten).failed == kBroadcomV3D71DrawDone); });
    while (!runs) {
        std::this_thread::yield();
    }
    b.reserve(&made);
    CHECK(!b.memory.retire(&made) && b.forget(program) == nullptr);
    CHECK(!b.memory.retire(&used) && b.forget(program) == nullptr);
    V3DSpace *other = b.memory.openSpace();
    CHECK(b.forget(other, &used) == nullptr); // the memory of a program whose job does not run
    b.memory.closeSpace(other);
    done = true;
    job.join();
    CHECK(count(forgotten) == 2 && !b.memory.isWaiting() && b.entry(used) == 0);
}

void
aProgramGetsItsOwnMemoryBackAfterItsJob()
{
    Bench b;
    V3DMapping used;
    b.reserve(&used);
    std::atomic<bool> runs = false, over = false;
    b.m.program = [&] {
        runs = true;
        b.openUntil([&] { return b.sleepers == 1; });
        over = true;
    };
    V3DSpace *program = b.one;
    std::thread job([&] { b.compute(program); });
    while (!runs) {
        std::this_thread::yield();
    }
    b.memory.retire(&used);
    b.forget(program, &used);
    CHECK(over && !b.memory.isWaiting(&used));
    job.join();
}

/// One thread gives memory back while another ends its turn: one of the two sees to the memory, whichever comes first.
void
nothingThatIsGivenBackIsLeftBehind()
{
    Bench b;
    constexpr uint32_t kRounds = 20000;
    std::atomic<uint32_t> round = 0, through = 0;
    std::thread other([&] {
        for (uint32_t i = 1; i <= kRounds; i++) {
            while (round != i) {
            }
            b.turn();
            through = i;
        }
    });
    for (uint32_t i = 1; i <= kRounds; i++) {
        V3DMapping mapping;
        b.reserve(&mapping);
        round = i;
        for (volatile uint32_t pause = i % 512; pause != 0; pause = pause - 1) {
        }
        if (b.memory.retire(&mapping)) {
            b.forget();
        }
        while (through != i) {
        }
        CHECK(!b.memory.isWaiting());
    }
    other.join();
}

#pragma mark - Copies by the unit for that

/// Two pieces of memory of a program's, and a picture to be copied from one into the other
struct Copying {
    static constexpr uint32_t kBytes = 1 << 20;
    Bench &b;
    V3DMapping from, to;
    BroadcomV3D71Move move;

    explicit Copying(Bench &bench, bool writable = true) : b(bench)
    {
        CHECK(b.memory.reserve(b.one, &from, kBytes) == kIOReturnSuccess && b.memory.reserve(b.one, &to, kBytes) == kIOReturnSuccess);
        CHECK(b.memory.enter(from, 0, Model::physical(Model::kWork), kBytes, false) == kIOReturnSuccess);
        CHECK(b.memory.enter(to, 0, Model::physical(Model::kPicture), kBytes, writable) == kIOReturnSuccess);
        move = { .from = from.address, .to = to.address, .width = 200, .height = 100, .rowBytes = 816, .paddedHeight = 104, .pixelBytes = 4, .layout = kBroadcomV3D71MoveUIF };
    }
    ~Copying()
    {
        for (V3DMapping *mapping : { &from, &to }) {
            if (mapping->space != nullptr && !b.memory.isWaiting(mapping)) {
                b.memory.retire(mapping);
            }
        }
        b.turn();
    }
    BroadcomV3D71DrawResult
    run(V3DSpace *client = nullptr)
    {
        BroadcomV3D71DrawResult result;
        const std::lock_guard<std::mutex> lock(b.gate);
        b.jobs.move(client != nullptr ? client : b.one, move, &result);
        return result;
    }
    bool
    isRefused(V3DSpace *client = nullptr)
    {
        const uint32_t copies = b.m.copies, resets = b.m.resets;
        const BroadcomV3D71DrawResult result = run(client);
        return result.failed == kBroadcomV3D71Moving && result.result == static_cast<uint32_t>(kIOReturnBadArgument) && b.m.copies == copies && b.m.resets == resets && b.jobs.copies();
    }
};

/// Every size of a pixel in both orders. Where a pixel has to be is worked out here from the end that the kext gave: no two at one place, none outside.
void
aCopyIsWhereTheTexturesLookForIt()
{
    Bench b;
    b.m.program = [] {};
    Copying c(b);
    for (const uint32_t cpp : { 1u, 2u, 4u, 8u, 16u }) {
        const uint32_t down = cpp == 1 ? 16 : cpp <= 4 ? 8 : 4, across = cpp <= 2 ? 16 : cpp <= 8 ? 8 : 4;
        for (const bool turned : { false, true }) {
            const uint32_t width = 4 * across * 2 + 3, height = turned ? 32 * down - 5 : 5 * down - 3, stride = width + 5;
            c.move = { .from = c.from.address + 16, .to = c.to.address, .width = width, .height = height, .rowBytes = stride * cpp,
                       .paddedHeight = turned ? 32 * down : 6 * down, .pixelBytes = static_cast<uint8_t>(cpp),
                       .layout = static_cast<uint8_t>(turned ? kBroadcomV3D71MoveUIFTurned : kBroadcomV3D71MoveUIF) };
            for (uint32_t at = 0; at < Copying::kBytes; at += 4) {
                b.m.cell(Model::kWork, at) = at * 2654435761u;
                b.m.cell(Model::kPicture, at) = 0x55555555;
            }
            const uint32_t resets = b.m.resets;
            const BroadcomV3D71DrawResult result = c.run();
            CHECK(result.failed == kBroadcomV3D71DrawDone && b.m.resets == resets && b.jobs.copies());
            V3DCopy copy;
            CHECK(copy.make(c.move) == kIOReturnSuccess && copy.toBytes == 3u * 4 * across * cpp * c.move.paddedHeight);
            const auto byte = [&](Model::Block block, uint64_t at) { return static_cast<uint8_t>(b.m.cell(block, static_cast<uint32_t>(at & ~3ull)) >> at % 4 * 8); };
            // the first pixel of each block of 256 bytes, by its column, its row in there, and its place across
            for (uint32_t y = 0; y < height; y += down) {
                for (uint32_t x = 0; x < width; x += across) {
                    const uint32_t column = x / (4 * across), row = y / down ^ (turned && column == 1 ? 16 : 0);
                    const uint64_t to = 256ull * (column * (c.move.paddedHeight / down) * 4 + row * 4 + x / across % 4), from = 16 + (static_cast<uint64_t>(y) * stride + x) * cpp;
                    for (uint32_t i = 0; i < cpp; i++) {
                        CHECK(byte(Model::kPicture, to + i) == byte(Model::kWork, from + i));
                    }
                }
            }
            for (uint64_t at = copy.toBytes; at < Copying::kBytes; at++) {
                CHECK(byte(Model::kPicture, at) == 0x55);
            }
        }
    }
    CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone && b.m.hubInterrupts == 10); // and a job after it
}

/// The kext looks at both ends itself: not one of these gets as far as the unit.
void
aCopyThatReachesPastItsMemoryIsRefused()
{
    {
        Bench b;
        Copying readable(b, false);
        CHECK(readable.isRefused()); // the target is not writable
    }
    Bench b;
    Copying c(b);
    const BroadcomV3D71Move good = c.move;
    CHECK(c.run().failed == kBroadcomV3D71DrawDone);
    const auto with = [&](auto change) { c.move = good; change(c.move); return c.isRefused(); };
    const uint32_t rows = 1024, last = Copying::kBytes - rows * 1024; // a source of 1024 rows of 1 KiB is all of it
    CHECK(last == 0);
    c.move = { .from = c.from.address, .to = c.to.address, .width = 128, .height = 1024, .rowBytes = 1024, .paddedHeight = 1024, .pixelBytes = 4, .layout = kBroadcomV3D71MoveUIFTurned };
    CHECK(c.run().failed == kBroadcomV3D71DrawDone);
    const BroadcomV3D71Move whole = c.move;
    c.move.from += 1024 - 512 + 4; // the last row's last pixel is the first behind the end
    CHECK(c.isRefused());
    c.move.from -= 4;
    CHECK(c.run().failed == kBroadcomV3D71DrawDone);
    c.move = whole;
    c.move.to += 4096 * 129; // 512 KiB from there are a page too many
    CHECK(c.isRefused());
    c.move.to -= 4096;
    CHECK(c.run().failed == kBroadcomV3D71DrawDone);
    CHECK(with([&](BroadcomV3D71Move &m) { m.from = c.to.address + 4096; }));                       // from the target
    CHECK(with([&](BroadcomV3D71Move &m) { m.to = c.from.address; }));                              // into what no job may write, and into itself
    CHECK(with([&](BroadcomV3D71Move &m) { m.from = c.to.address + Copying::kBytes; }));            // where nothing is mapped
    CHECK(with([&](BroadcomV3D71Move &m) { m.from = 0; }) && with([&](BroadcomV3D71Move &m) { m.to = 0; }));
    CHECK(with([&](BroadcomV3D71Move &m) { m.from = 0xfffff000; }) && with([&](BroadcomV3D71Move &m) { m.to = 0xfffff000; }));
    CHECK(with([&](BroadcomV3D71Move &m) { m.height = m.paddedHeight = 16376; m.rowBytes = 0x3fffc; })); // 4 GiB and more: past what 32 bits hold
    CHECK(with([&](BroadcomV3D71Move &m) { m.width = 0; }) && with([&](BroadcomV3D71Move &m) { m.height = 0; }));
    CHECK(with([&](BroadcomV3D71Move &m) { m.width = 16384; m.rowBytes = 65536; }) && with([&](BroadcomV3D71Move &m) { m.height = m.paddedHeight = 16384; }));
    CHECK(with([&](BroadcomV3D71Move &m) { m.width = 16; }) && with([&](BroadcomV3D71Move &m) { m.rowBytes = 796; }) && with([&](BroadcomV3D71Move &m) { m.rowBytes = 818; }));
    CHECK(with([&](BroadcomV3D71Move &m) { m.paddedHeight = 96; }) && with([&](BroadcomV3D71Move &m) { m.paddedHeight = 108; }));
    CHECK(with([&](BroadcomV3D71Move &m) { m.pixelBytes = 3; }) && with([&](BroadcomV3D71Move &m) { m.pixelBytes = 0; }) && with([&](BroadcomV3D71Move &m) { m.reserved = 1; }));
    CHECK(with([&](BroadcomV3D71Move &m) { m.layout = 0; }) && with([&](BroadcomV3D71Move &m) { m.layout = 15; }));
    CHECK(with([&](BroadcomV3D71Move &m) { m.layout = kBroadcomV3D71MoveUIFTurned; }));             // 13 rows of blocks: some would lie behind the end
    CHECK(with([&](BroadcomV3D71Move &m) { m.to += 256; }) && with([&](BroadcomV3D71Move &m) { m.from += 2; }));
    c.move = good;
    V3DSpace *other = b.memory.openSpace();
    CHECK(c.isRefused(other)); // the same addresses of another program: nothing is there
    b.memory.closeSpace(other);
    b.memory.retire(&c.to);
    b.forget();
    CHECK(c.isRefused()); // given back, and forgotten
    CHECK(b.m.hubInterrupts == b.m.copies);
}

/// The source alone reaches past its memory, by its last row, and nothing lies behind it; and each end has a page in its middle that is not there.
void
aCopyOverAHoleIsRefused()
{
    Bench d;
    V3DMapping target, holed;
    CHECK(d.memory.reserve(d.one, &target, Copying::kBytes) == kIOReturnSuccess && d.memory.enter(target, 0, Model::physical(Model::kPicture), Copying::kBytes, true) == kIOReturnSuccess);
    CHECK(d.memory.reserve(d.one, &holed, Copying::kBytes) == kIOReturnSuccess);
    const uint32_t page = V3DTables::kPage, hole = 100 * page;
    CHECK(d.memory.enter(holed, 0, Model::physical(Model::kWork), hole, true) == kIOReturnSuccess);
    CHECK(d.memory.enter(holed, hole + page, Model::physical(Model::kWork) + hole + page, Copying::kBytes / 2 - hole - page, true) == kIOReturnSuccess);
    const auto refuses = [&](const BroadcomV3D71Move &m, bool refused) {
        const uint32_t copies = d.m.copies;
        BroadcomV3D71DrawResult result;
        const std::lock_guard<std::mutex> lock(d.gate);
        d.jobs.move(d.one, m, &result);
        CHECK(refused ? result.result == static_cast<uint32_t>(kIOReturnBadArgument) && d.m.copies == copies : result.failed == kBroadcomV3D71DrawDone && d.m.copies == copies + 1);
    };
    BroadcomV3D71Move m = { .from = holed.address, .to = target.address, .width = 128, .height = 400, .rowBytes = 1024, .paddedHeight = 400, .pixelBytes = 4, .layout = kBroadcomV3D71MoveUIF };
    refuses(m, false); // up to the hole
    m.height++, m.paddedHeight += 8;
    refuses(m, true); // its last row is in it
    m.height = 512, m.paddedHeight = 512;
    refuses(m, true); // over it: both ends are there
    m.from = holed.address + hole + page, m.height = 108, m.paddedHeight = 112;
    refuses(m, false); // behind it, up to the end of what is there
    m.height++;
    refuses(m, true);
    m = { .from = target.address, .to = holed.address, .width = 128, .height = 400, .rowBytes = 1024, .paddedHeight = 800, .pixelBytes = 4, .layout = kBroadcomV3D71MoveUIF };
    refuses(m, false); // 400 KiB
    m.height = m.paddedHeight = 808;
    refuses(m, true); // into the hole
    m.height = m.paddedHeight = 1008;
    refuses(m, true); // over it
    // half a lot of blocks more, turned: 48 rows of blocks
    m = { .from = holed.address, .to = target.address, .width = 128, .height = 384, .rowBytes = 1024, .paddedHeight = 384, .pixelBytes = 4, .layout = kBroadcomV3D71MoveUIFTurned };
    refuses(m, true);
    m.height = 256, m.paddedHeight = 256;
    refuses(m, false);
    CHECK(d.m.hubInterrupts == d.m.copies);
    d.memory.retire(&target);
    d.memory.retire(&holed);
    d.forget();
}

/// A program gives both ends back, and another thread of it does so while the unit is at work.
void
memoryStaysUntilItsCopyIsOver()
{
    Bench b;
    Copying c(b);
    std::atomic<bool> runs = false, asked = false, over = false;
    b.m.copying = [&] {
        runs = true;
        b.openUntil([&] { return b.sleepers == 1; });
        CHECK(asked && b.memory.isWaiting(&c.from) && b.memory.isWaiting(&c.to));
        b.m.forgetsByItself(); // the GPU may read the entries again at any time: the copy after this has to find them
        over = true;
    };
    std::thread job([&] { CHECK(c.run().failed == kBroadcomV3D71DrawDone); });
    while (!runs) {
        std::this_thread::yield();
    }
    b.memory.retire(&c.from);
    b.memory.retire(&c.to);
    asked = true;
    b.forget(b.one, &c.from); // the program's own memory: waits for the job
    CHECK(over && !b.memory.isWaiting(&c.from) && !b.memory.isWaiting(&c.to));
    job.join();
    b.m.copying = nullptr;
}

void
aCopyUnitThatHangsIsUsedNoMore()
{
    Bench b;
    b.m.program = [] {};
    Copying c(b);
    CHECK(c.run().failed == kBroadcomV3D71DrawDone && b.jobs.copies());
    b.m.copyHangs = true;
    const uint32_t resets = b.m.resets, copies = b.m.copies;
    const uint64_t began = b.m.microseconds;
    BroadcomV3D71DrawResult result = c.run();
    const uint64_t took = b.m.microseconds - began;
    CHECK(result.failed == kBroadcomV3D71Moving && result.result == static_cast<uint32_t>(kIOReturnTimeout));
    CHECK(took >= V3DCopy::kLimit && took < 2 * V3DCopy::kLimit && b.m.resets == resets + 1 && b.m.copies == copies + 1 && !b.jobs.copies());
    CHECK(took > 27 * 15000); // the slowest of all pictures beside programs that keep the memory busy
    CHECK((b.m.gpu.failure().coreStatus & V3DGPU::kCopyDone) == 0);
    b.m.copyHangs = false;
    result = c.run(); // refused, though it would work now
    CHECK(result.failed == kBroadcomV3D71Moving && result.result == static_cast<uint32_t>(kIOReturnUnsupported) && b.m.copies == copies + 1 && b.m.resets == resets + 1);
    CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone); // all else goes on
}

/// Without allowCopies() (v3dmoves=1) no copy runs, whoever asks: it is not enough that the unit is not offered.
void
aCopyUnitThatNobodyAllowedStaysOff()
{
    Bench b;
    b.m.program = [] {};
    Copying c(b);
    b.jobs.allowCopies(false);
    CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone);
    const BroadcomV3D71DrawResult result = c.run();
    CHECK(result.failed == kBroadcomV3D71Moving && result.result == static_cast<uint32_t>(kIOReturnUnsupported) && b.m.copies == 0 && !b.jobs.copies());
    CHECK(b.jobs.used() == 0); // and is not booked with the time of the job before
    V3DJobs fresh;
    CHECK(!fresh.copies());
}

/// The end of a copy counts only while there is one, and an end that was not told is not taken for a unit that hangs.
void
theEndOfACopyIsItsOwn()
{
    Bench b;
    b.m.program = [] {};
    Copying c(b);
    b.m.raise(Model::kHub, 1 << 1); // left from before
    CHECK(b.m.hubInterrupts == 0 && c.run().failed == kBroadcomV3D71DrawDone && b.m.hubInterrupts == 1);
    b.m.raise(Model::kHub, 1 << 1);
    CHECK(b.m.hubInterrupts == 1 && !b.m.listens(Model::kHub, 1 << 1)); // masked again
    b.m.copyIsNotTold = true;
    const BroadcomV3D71DrawResult result = c.run();
    CHECK(result.failed == kBroadcomV3D71Moving && result.result == static_cast<uint32_t>(kIOReturnTimeout) && (b.m.gpu.failure().coreStatus & V3DGPU::kCopyDone) != 0);
}

/// The handler takes the end just after the time is over, before anybody asks the hub: the log has to know that the unit was through.
void
anEndRightAfterTheTimeIsNoHang()
{
    Bench b;
    b.m.program = [] {};
    Copying c(b);
    b.m.copyHangs = true;
    int reads = 0;
    std::function<void()> second = [&] { // the first read is before the start
        if (++reads == 2) {
            b.m.raise(Model::kHub, 1 << 1);
        } else {
            b.m.statusRead = second;
        }
    };
    b.m.statusRead = second;
    const BroadcomV3D71DrawResult result = c.run();
    CHECK(reads == 2 && b.m.hubInterrupts == 1 && result.failed == kBroadcomV3D71Moving && result.result == static_cast<uint32_t>(kIOReturnTimeout));
    CHECK((b.m.gpu.failure().coreStatus & V3DGPU::kCopyDone) != 0 && !b.m.log.empty() && b.m.log.front().find("it was through") != std::string::npos);
    CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone);
}

/// A unit that hangs is not the doing of the program that asked for the copy: the time that its other jobs may take stays.
void
aHungCopyDoesNotCountAgainstItsProgram()
{
    Bench b;
    b.m.program = [] {};
    const auto hangs = [&] {
        b.m.neverDone = true;
        const uint64_t began = b.m.microseconds;
        CHECK(b.compute(b.one).result == static_cast<uint32_t>(kIOReturnTimeout));
        b.m.neverDone = false;
        return (b.m.microseconds - began) / 1000;
    };
    Copying c(b);
    b.m.copyHangs = true;
    CHECK(c.run().result == static_cast<uint32_t>(kIOReturnTimeout));
    b.m.copyHangs = false;
    const uint64_t first = hangs(), second = hangs(), third = hangs();
    CHECK(first >= 2000 && second >= 2000 && third < 2000); // its own second hang shortens the third
}

/// A copy that failed may still be writing. Whatever shows that after the reset, nobody gets the GPU again: another status, a late end, or an address of the
/// program's that the table has no more.
void
aCopyUnitThatGoesOnAfterAResetEndsAll()
{
    for (int how = 0; how < 3; how++) {
        Bench b;
        b.m.program = [] {};
        Copying c(b);
        CHECK(c.run().failed == kBroadcomV3D71DrawDone);
        b.m.copyHangs = true;
        const uint32_t resets = b.m.resets;
        int looks = 0;
        b.m.copyStatus = [&]() -> uint32_t {
            if (b.m.resets == resets || ++looks % 5 != 0) { // not at the first look
                return 0;
            }
            if (how == 1) {
                b.m.raise(Model::kHub, 1 << 1);
            } else if (how == 2) {
                uint64_t physical;
                CHECK(!b.m.translate(c.to.address, true, &physical));
            }
            return how == 0 ? 1 : 0;
        };
        const BroadcomV3D71DrawResult result = c.run();
        CHECK(result.failed == kBroadcomV3D71Moving && result.result == static_cast<uint32_t>(kIOReturnTimeout));
        CHECK(b.m.resets == resets + V3DRecovery::kTriesAtOnce && b.jobs.isBroken() && !b.jobs.copies());
        CHECK(b.m.log.back().find("not used any more until the next start") != std::string::npos);
        b.m.copyStatus = nullptr; // too late: nobody looks again
        for (int i = 0; i < 3; i++) {
            b.m.microseconds += 2 * V3DRecovery::kLongestWait;
            CHECK(b.compute(b.one).result == static_cast<uint32_t>(kIOReturnOffline) && b.m.resets == resets + V3DRecovery::kTriesAtOnce);
        }
    }
}

/// One that the reset has stopped, or the second one: the GPU goes on, and each program has its own memory again.
void
aCopyUnitThatRestsAfterAResetEndsNothing()
{
    for (const uint32_t needed : { 1u, 2u }) {
        Bench b;
        uint32_t reached = 0;
        Copying c(b);
        b.m.program = [&] {
            uint64_t physical;
            reached += b.m.translate(c.to.address, true, &physical);
        };
        b.m.copyStatus = [] { return 0x500u; }; // what it says at rest is not known
        CHECK(c.run().failed == kBroadcomV3D71DrawDone);
        b.m.copyHangs = true;
        const uint32_t resets = b.m.resets;
        b.m.copyStatus = [&] { return b.m.resets < resets + needed ? 0x501u : 0x500u; };
        const uint64_t began = b.m.microseconds;
        CHECK(c.run().result == static_cast<uint32_t>(kIOReturnTimeout) && b.m.resets == resets + needed && !b.jobs.isBroken() && !b.jobs.copies());
        CHECK(b.m.microseconds - began >= V3DCopy::kLimit + 50000);
        CHECK(b.m.log.back().find("at rest after the reset (status 0x500)") != std::string::npos);
        CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone && reached == 1);
    }
}

#pragma mark - Faults and resets

void
aFaultAfterItsJobDoesNotHitTheNext()
{
    Bench b;
    b.m.program = [] {};
    CHECK(b.compute(nullptr).failed == kBroadcomV3D71DrawDone);
    uint64_t physical;
    CHECK(!b.m.translate(kNowhere, true, &physical) && b.m.gpu.hasFaulted());
    const uint32_t resets = b.m.resets;
    CHECK(b.compute(nullptr).failed == kBroadcomV3D71DrawDone && b.m.resets == resets + 1 && b.m.log.size() == 1);
    CHECK(b.compute(nullptr).failed == kBroadcomV3D71DrawDone && b.m.resets == resets + 1);
}

void
interruptsKeepOffAGPUInItsReset()
{
    Bench b;
    b.m.interruptsInReset = true;
    b.m.program = [&] {
        uint64_t physical;
        b.m.translate(kNowhere, false, &physical);
    };
    const BroadcomV3D71DrawResult result = b.compute(nullptr);
    CHECK(result.failed == kBroadcomV3D71Computing && result.result == static_cast<uint32_t>(kIOReturnVMError) && result.faultAddress == kNowhere);
    CHECK(!b.m.gpu.isInReset() && !b.m.gpu.hasFaulted());
    b.m.program = [] {};
    CHECK(b.compute(nullptr).failed == kBroadcomV3D71DrawDone);
}

void
triesAfterAFailedResetGetRarerAndSoDoTheLines()
{
    V3DRecovery r;
    CHECK(!r.isBroken() && !r.isDue(~0ull) && !r.succeeded());
    uint64_t now = 5000000, wait = 1000000;
    for (unsigned i = 1; i <= 10; i++) {
        CHECK(r.failed(now) == (i == 1 || i == 2 || i == 4 || i == 8));
        CHECK(r.isBroken() && r.wait() == wait && !r.isDue(now) && !r.isDue(now + wait - 1) && r.isDue(now + wait));
        now += wait;
        wait = std::min<uint64_t>(2 * wait, 64000000);
    }
    CHECK(r.failures() == 10 && r.since() == 5000000 && r.succeeded() && !r.isBroken() && !r.succeeded());
    CHECK(r.failed(now) && r.wait() == 1000000 && r.since() == now); // the next time from the start again
}

void
aFailedResetIsNotTheEnd()
{
    Bench b;
    const auto fault = [&] {
        uint64_t physical;
        b.m.translate(kNowhere, true, &physical);
    };
    V3DMapping known, later;
    b.reserve(&known);
    // two that fail and one that works: the program sees no more than its own fault
    b.m.program = fault;
    b.m.failingResets = 2;
    CHECK(b.compute(nullptr).result == static_cast<uint32_t>(kIOReturnVMError) && !b.jobs.isBroken() && b.m.log.empty());
    // all three
    b.m.failingResets = 4;
    CHECK(b.compute(nullptr).result == static_cast<uint32_t>(kIOReturnVMError) && b.jobs.isBroken() && b.m.log.size() == 1);
    // the next jobs fail at once and touch nothing: the model stops the test at any register of a GPU in its reset
    b.m.program = [] {};
    uint32_t tried = b.m.triedResets;
    for (int i = 0; i < 100; i++) {
        CHECK(b.compute(nullptr).result == static_cast<uint32_t>(kIOReturnOffline) && b.jobs.used() == 0);
    }
    CHECK(b.m.triedResets == tried && b.m.log.size() == 1);
    // memory that the last job knew stays until the GPU is back, other memory goes
    b.reserve(&later);
    b.memory.retire(&later);
    b.memory.retire(&known);
    CHECK(b.forget() == &later && b.memory.isWaiting(&known));
    // one try a second later, which fails, and one two seconds after that
    b.m.microseconds += 1000000;
    CHECK(b.compute(nullptr).result == static_cast<uint32_t>(kIOReturnOffline) && b.m.triedResets == ++tried);
    b.m.microseconds += 1000000;
    CHECK(b.compute(nullptr).result == static_cast<uint32_t>(kIOReturnOffline) && b.m.triedResets == tried);
    b.m.microseconds += 1000000;
    V3DMapping *forgotten;
    CHECK(b.compute(nullptr, 0, &forgotten).failed == kBroadcomV3D71DrawDone && b.m.triedResets == tried + 1);
    CHECK(forgotten == &known && !b.jobs.isBroken() && b.m.log.size() == 3 && b.m.log.back().find("is back") != std::string::npos);
    V3DStatistics::Numbers n;
    CHECK(b.statistics.sample(b.m.microseconds, &n));
    CHECK(n.jobs == 3 && n.failedJobs == 2 && n.resets == 2 && n.failedResets == 2 + 3 + 1 && n.lastReset != 0);
    CHECK(n.refusedJobs == 100 + 1 + 1);
}

void
drawingsGoThroughBothHalves()
{
    Bench b;
    const V3DScene &s = v3dSmallScene;
    BroadcomV3D71Draw draw = { s.binStart, s.binEnd, s.tileState, s.tileLists, s.end - s.tileLists, s.renderStart, s.renderEnd, 0 };
    BroadcomV3D71DrawResult result;
    const std::lock_guard<std::mutex> lock(b.gate);
    b.jobs.draw(b.m.own, draw, {}, &result);
    CHECK(result.failed == kBroadcomV3D71DrawDone && result.result == 0 && result.renderMicroseconds != 0);
    b.m.binnerIsFull = true;
    b.jobs.draw(b.m.own, draw, {}, &result);
    CHECK(result.failed == kBroadcomV3D71DrawBinning && result.result == static_cast<uint32_t>(kIOReturnNoSpace));
    CHECK((result.coreStatus & V3DGPU::kBinnerFull) != 0);
    b.m.binnerIsFull = false;
    b.jobs.draw(b.m.own, draw, {}, &result);
    CHECK(result.failed == kBroadcomV3D71DrawDone);
}

/// The GPU's copies of a table's entries stay from job to job, and go before the first job after a change, whoever's it is.
void
translationsAreForgottenOnlyAfterAChange()
{
    Bench b;
    b.m.program = [] {};
    CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone);
    uint32_t flushes = b.m.translationFlushes;
    for (int i = 0; i < 5; i++) {
        CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone);
    }
    CHECK(b.m.translationFlushes == flushes);
    V3DMapping mapping;
    b.reserve(&mapping);
    CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone && b.m.translationFlushes == flushes + 1);
    b.m.program = [&] { // made while a job runs, which looked there too early
        CHECK(b.memory.tables().map(b.one, 0x70000000, Model::physical(Model::kPicture), kUnit, true) == kIOReturnSuccess);
    };
    CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone);
    b.m.program = [] {};
    flushes = b.m.translationFlushes;
    CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone && b.m.translationFlushes == flushes + 1);
    CHECK(b.memory.tables().unmap(b.one, 0x70000000, kUnit) == kIOReturnSuccess);
    CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone && b.m.translationFlushes == flushes + 2);
    CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone && b.m.translationFlushes == flushes + 2);
}

namespace {
/// How the next ones are drawn: Model::endsWhileWatched
bool theyAreShort = false;

/// The self-test's scene as a program draws it, with the time that it takes in the model
struct Drawing {
    Bench b;
    const V3DScene &s = v3dSmallScene;
    BroadcomV3D71Draw draw = { s.binStart, s.binEnd, s.tileState, s.tileLists, s.end - s.tileLists, s.renderStart, s.renderEnd, 0 };
    BroadcomV3D71DrawResult result;
    uint32_t drawn = 0;     // the renderer's lists that the last drawing began
    uint32_t resets = 0;    // after it
    uint64_t milliseconds = 0;
    V3DGPU::Waits waits = {};
    V3DStatistics::Numbers numbers = {};

    explicit Drawing(bool feeds = false)
    {
        b.m.feedsBinner = feeds;
        b.m.endsWhileWatched = theyAreShort;
        b.m.configure();
        CHECK(b.m.gpu.initialize() == kIOReturnSuccess);
    }
    void
    run(const V3DTiles &tiles = {})
    {
        const uint32_t drawnBefore = b.m.drawn, resetsBefore = b.m.resets;
        const uint64_t began = b.m.microseconds;
        {
            const std::lock_guard<std::mutex> lock(b.gate);
            b.jobs.draw(b.m.own, draw, tiles, &result);
        }
        milliseconds = (b.m.microseconds - began) / 1000;
        drawn = b.m.drawn - drawnBefore;
        resets = b.m.resets - resetsBefore;
        const uint64_t waitsBefore = numbers.waits;
        b.m.microseconds += V3DStatistics::kPeriod;
        CHECK(b.statistics.sample(b.m.microseconds, &numbers));
        waits.count = static_cast<uint32_t>(numbers.waits - waitsBefore);
    }
    bool wentWell() const { return result.failed == kBroadcomV3D71DrawDone && result.result == 0 && drawn == 1 && resets == 0; }
    bool
    failed(uint32_t half, IOReturn how) const
    {
        return result.failed == half && result.result == static_cast<uint32_t>(how) && resets == 1;
    }
    bool took(uint64_t expected) const { return milliseconds >= expected && milliseconds < expected + 100; }
};

} // namespace

/// The renderer starts from the interrupt that tells the binner's end: the thread waits once for both halves, and each has its time.
void
aDrawingIsOneWait()
{
    for (const bool feeds : { false, true }) {
        for (const uint32_t watches : { 0, 30 }) {
            for (const bool quick : { false, true }) {
                Drawing d(feeds);
                d.b.m.watches = watches;
                d.b.m.endsWhileWatched = quick;
                for (int i = 0; i < 3; i++) {
                    d.run();
                    const uint32_t interrupts = 2 * (static_cast<uint32_t>(i) + 1);
                    CHECK(d.wentWell() && d.waits.count == 1 && d.b.m.coreInterrupts == interrupts);
                    CHECK(d.b.m.startsAtOnce == 0);
                }
                d.b.m.endsWhileWatched = false;
                d.b.m.lists[0] = { 3000, 100 };
                d.b.m.lists[1] = { 7000, 100 };
                d.run();
                CHECK(d.wentWell() && d.result.binMicroseconds >= 3000 && d.result.binMicroseconds < 3300);
                CHECK(d.result.renderMicroseconds >= 7000 && d.result.renderMicroseconds < 7300);
            }
        }
    }
}

/// Each half has 2 s at one place of its list and 6 in all, the renderer from its own start on, which the thread did not see.
void
eachHalfHasItsOwnTime()
{
    constexpr uint64_t k = 1000, kEver = ~0u * k;
    static const struct {
        Model::Pace binner, renderer;
        uint32_t failed;
        uint64_t milliseconds;
    } cases[] = {
        { { 5000 * k, 20 * k }, { 5000 * k, 20 * k }, kBroadcomV3D71DrawDone, 10000 },
        { { 1990 * k, 0 }, { 1990 * k, 0 }, kBroadcomV3D71DrawDone, 3980 },         // through just before the time is over
        { { 1990 * k, 0 }, { 5900 * k, 1900 * k }, kBroadcomV3D71DrawDone, 7890 },
        { { 5900 * k, 1900 * k }, { 5900 * k, 1900 * k }, kBroadcomV3D71DrawDone, 11800 },
        { { kEver, 0 }, { 0, 0 }, kBroadcomV3D71DrawBinning, 2000 },
        { { kEver, 20 * k }, { 0, 0 }, kBroadcomV3D71DrawBinning, 6000 },
        { { 0, 0 }, { kEver, 0 }, kBroadcomV3D71DrawRendering, 2000 },
        { { 0, 0 }, { kEver, 20 * k }, kBroadcomV3D71DrawRendering, 6000 },
        { { 5000 * k, 20 * k }, { kEver, 0 }, kBroadcomV3D71DrawRendering, 7000 },
        { { 5000 * k, 20 * k }, { kEver, 20 * k }, kBroadcomV3D71DrawRendering, 11000 },
        { { 1990 * k, 0 }, { kEver, 0 }, kBroadcomV3D71DrawRendering, 3990 },
    };
    for (const auto &c : cases) {
        for (const bool lineIsUp : { false, true }) { // then nobody calls a handler, and the thread looks itself
            Drawing d;
            if (lineIsUp) {
                d.b.m.resetsUntilQuiet = ~0u;
                (void)d.b.m.read(Model::kCore, 0x50);
                CHECK(d.b.m.gpu.looksItself());
                for (int i = 0; i < 2; i++) { // the resets that it is worth
                    d.run();
                    d.b.m.microseconds += 2 * V3DJobs::kListenPause;
                }
                d.b.m.microseconds -= V3DJobs::kListenPause;
            }
            d.b.m.lists[0] = c.binner;
            d.b.m.lists[1] = c.renderer;
            const uint32_t failures = c.failed != kBroadcomV3D71DrawDone;
            d.run();
            CHECK(d.took(c.milliseconds) && d.result.failed == c.failed && d.resets == failures && d.b.m.gpu.looksItself() == lineIsUp);
            CHECK(d.result.result == (failures != 0 ? static_cast<uint32_t>(kIOReturnTimeout) : 0) && d.drawn == (c.failed != kBroadcomV3D71DrawBinning));
            CHECK(c.failed != kBroadcomV3D71DrawRendering || d.result.binMicroseconds >= c.binner.takes); // its half went well
            d.b.m.lists[0] = d.b.m.lists[1] = {};
            d.run();
            CHECK(d.wentWell());
        }
    }
}

/// The hub's handler can be earlier than the core's, later, or in the middle on another processor.
void
aBinnerThatFaultsStartsNoRenderer()
{
    for (int i = 0; i < 6; i++) {
        Drawing d(i % 2 != 0);
        d.b.m.hubIsLate = i / 2 == 1;
        d.b.m.endsWithinHubHandler = i / 2 == 2;
        d.b.m.binnerFaults = true;
        d.run();
        CHECK(d.failed(kBroadcomV3D71DrawBinning, kIOReturnVMError) && d.drawn == 0 && d.result.faultAddress == 0x70000000 && d.milliseconds < 100);
        d.b.m.binnerFaults = d.b.m.hubIsLate = d.b.m.endsWithinHubHandler = false;
        d.run();
        CHECK(d.wentWell());
    }
}

void
aBinnerThatGetsMemoryStartsTheRenderer()
{
    Drawing d(true);
    for (unsigned pieces = 1; pieces <= V3DGPU::kMostOverflows; pieces++) {
        d.b.m.binnerWantsMore = pieces;
        d.b.m.piecesGiven = 0;
        d.run();
        CHECK(d.wentWell() && d.b.m.piecesGiven == pieces && d.waits.count == pieces + 1); // one for each question, and one for all that comes after
    }
    d.b.m.binnerWantsMore = V3DGPU::kMostOverflows + 1;
    d.run();
    CHECK(d.failed(kBroadcomV3D71DrawBinning, kIOReturnNoSpace) && d.drawn == 0 && (d.result.coreStatus & V3DGPU::kBinnerFull) != 0);
    d.b.m.binnerWantsMore = 0;
    d.run();
    CHECK(d.wentWell());
    // and one that nobody gives any: it stands still
    Drawing without;
    without.b.m.binnerIsFull = true;
    without.run();
    CHECK(without.failed(kBroadcomV3D71DrawBinning, kIOReturnNoSpace) && without.drawn == 0 && without.took(2000));
    without.b.m.binnerIsFull = false;
    without.run();
    CHECK(without.wentWell());
}

/// It asks, and is through all the same: at that very moment, before the thread has seen the question, and while the thread looks for a piece.
void
aBinnerThatNeedsNoAnswerIsNotFailed()
{
    for (const uint64_t takes : { 0, 5000000 }) { // the renderer, which has all of its time after that
        Drawing d(true);
        d.b.m.lists[1] = { takes, 20000 };
        d.b.m.asksAtItsEnd = true;
        d.run();
        CHECK(d.wentWell() && d.b.m.piecesGiven == 0);
        d.b.m.asksAtItsEnd = false;
        d.b.m.binnerWantsMore = 1;
        d.b.m.endsBeforeItsAnswer = true;
        d.run();
        CHECK(d.wentWell() && d.b.m.piecesGiven == 0);
        d.b.m.endsBeforeItsAnswer = false;
        d.b.m.binnerWantsMore = 1;
        d.b.m.borrower = [&] {
            d.b.m.binnerWantsMore = 0;
            d.b.m.raise(Model::kCore, 1 << 0); // an end of some renderer before, which is none of this drawing's
            d.b.m.endSorting();
            CHECK(!d.b.m.isBusy()); // the thread starts it
            return d.b.m.own;
        };
        d.run();
        CHECK(d.wentWell() && d.b.m.piecesGiven == 0 && d.result.renderMicroseconds >= takes);
        // the same with a renderer that hangs
        d.b.m.lists[1] = { ~0ull, 0 };
        d.b.m.binnerWantsMore = 1;
        d.run();
        CHECK(d.failed(kBroadcomV3D71DrawRendering, kIOReturnTimeout) && d.took(2000) && d.drawn == 1);
    }
}

/// The job is given up when its end is not told, and says so by the bit in the status. Nothing of it is started afterwards.
void
aDrawingWhoseInterruptIsLostEnds()
{
    for (const bool feeds : { false, true }) {
        Drawing d(feeds);
        d.b.m.loses = 1 << 1;
        d.run();
        CHECK(d.failed(kBroadcomV3D71DrawBinning, kIOReturnTimeout) && d.took(2000) && d.drawn == 0 && d.result.coreStatus == 1 << 1);
        d.run();
        CHECK(d.wentWell());
        d.b.m.loses = 1 << 0;
        d.run();
        CHECK(d.failed(kBroadcomV3D71DrawRendering, kIOReturnTimeout) && d.took(2000) && d.drawn == 1 && d.result.coreStatus == 1 << 0);
        d.run();
        CHECK(d.wentWell());
    }
}

/// But not once jobs are asked for themselves (askAtTheEnd()): the binner's end starts the renderer then, which gets its time, and the drawing is right. Also after the binner has asked for memory,
/// and when that question is not told. What nobody saw has no time: it is not counted as a job of two seconds.
void
aDrawingThatEndedUnnoticedIsRight()
{
    for (const bool feeds : { false, true }) {
        for (const uint32_t loses : { 1u << 1, 1u << 0, 1u << 1 | 1u << 0, 1u << 2 }) {
            if (loses == 1u << 2 && !feeds) {
                continue;
            }
            Drawing d(feeds);
            d.b.m.gpu.askAtTheEnd();
            d.run();
            CHECK(d.wentWell() && d.b.m.gpu.lostEnds() == 0 && d.result.binMicroseconds != 0 && d.result.renderMicroseconds != 0);
            d.b.m.binnerWantsMore = feeds;
            d.b.m.loses = loses;
            d.run();
            const uint32_t lost = static_cast<uint32_t>(__builtin_popcount(loses));
            CHECK(d.wentWell() && d.b.m.gpu.lostEnds() == lost && d.took(2000 * lost));
            CHECK((d.result.binMicroseconds == 0) == ((loses & (1 << 1 | 1 << 2)) != 0) && (d.result.renderMicroseconds == 0) == ((loses & 1) != 0));
            CHECK(d.numbers.longestJob < 100000 && d.numbers.over100ms == 0 && d.numbers.over1s == 0);
            d.run();
            CHECK(d.wentWell() && d.b.m.gpu.lostEnds() == lost && d.took(0));
        }
        // a binner that asked and ended all the same, and whose question stands on: the renderer after it hangs, and is given up, and that is no end that nobody was told of
        for (const bool stands : { false, true }) {
            if (!feeds) {
                break;
            }
            Drawing d(true);
            d.b.m.gpu.askAtTheEnd();
            d.b.m.asksOn = stands;
            d.b.m.asksAtItsEnd = true;
            d.b.m.lists[1] = { ~0ull, 0 };
            d.run();
            CHECK(d.failed(kBroadcomV3D71DrawRendering, kIOReturnTimeout) && d.took(2000) && d.b.m.gpu.lostEnds() == 0);
        }
        // a binner whose end comes just as it is given up, at one of the looks at the status: the renderer that it starts gets its time, or none is started
        for (int at = 1; at <= 4; at++) {
            Drawing d(feeds);
            Model &m = d.b.m;
            m.gpu.askAtTheEnd();
            m.lists[0] = { ~0ull, 0 };
            int reads = 0;
            std::function<void()> look = [&] {
                if (++reads < at) {
                    m.statusRead = look;
                    return;
                }
                m.lists[0] = {};
                if (m.isBusy()) {
                    m.endNow();
                }
            };
            m.statusRead = look;
            d.run();
            CHECK(d.wentWell() || (d.failed(kBroadcomV3D71DrawBinning, kIOReturnTimeout) && d.drawn == 0));
            m.statusRead = nullptr;
        }
        // a renderer that hangs after it is told as the renderer's
        Drawing d(feeds);
        d.b.m.gpu.askAtTheEnd();
        d.b.m.loses = 1 << 1;
        d.b.m.lists[1] = { ~0ull, 0 };
        d.run();
        CHECK(d.failed(kBroadcomV3D71DrawRendering, kIOReturnTimeout) && d.took(4000) && d.result.coreStatus == 0);
    }
}

/// A binner that wants memory where the kext has none to give is full, and does not hang: the program tries again with longer lists. However the question is found
void
aFullBinnerIsNoHangWhoeverAsks()
{
    for (const bool asks : { false, true }) {
        for (const bool stands : { false, true }) {
            Drawing d;
            if (asks) {
                d.b.m.gpu.askAtTheEnd();
            }
            d.b.m.asksOn = stands;
            d.b.m.binnerIsFull = true;
            d.run();
            CHECK(d.failed(kBroadcomV3D71DrawBinning, kIOReturnNoSpace) && d.drawn == 0 && (d.result.coreStatus & V3DGPU::kBinnerFull) != 0 && d.b.m.gpu.lostEnds() == 0);
        }
    }
}

/// The end of a binner of the job before, whose handler comes while the next drawing is being prepared
void
aLateEndStartsNoRenderer()
{
    Drawing d;
    for (const uint32_t bits : { 1 << 1, 1 << 0, 3 }) {
        d.b.m.emptied = [&] { d.b.m.raise(Model::kCore, bits); };
        d.run();
        CHECK(d.wentWell());
    }
}

/// The GPU is a thread. The binner's end can come at any moment, also while the program's thread is about to answer its question: the renderer is
/// started once in each drawing, by the one or the other.
void
theRendererIsStartedOnceWhoeverSeesTheEnd()
{
    Model m;
    m.strayInterrupts = true;
    m.prepare();
    std::atomic<uint32_t> sorts = 0, answers = 0, starts = 0;
    std::atomic<bool> over = false;
    const auto until = [](auto condition) {
        const auto end = std::chrono::steady_clock::now() + std::chrono::seconds(20);
        while (!condition()) {
            CHECK(std::chrono::steady_clock::now() < end);
            std::this_thread::yield();
        }
    };
    m.takes = [&](uint32_t at, uint32_t value) {
        sorts += at == 0x168;
        starts += at == 0x16c;
        answers += at == 0x30c && value != 0;
        return at == 0x168 || at == 0x16c || at == 0x30c;
    };
    m.gpu.configure({
        .hub = Model::words(Model::kHub),
        .core = Model::words(Model::kCore),
        .sms = Model::words(Model::kSMS),
        .pageTable = m.memory.tables().load(m.own),
        .scratch = Model::kScratchPhysical,
        .wait = [](void *context, uint32_t done, uint32_t) {
            V3DGPU &gpu = static_cast<Model *>(context)->gpu;
            (void)gpu.watch(done, 2);
            const auto end = std::chrono::steady_clock::now() + std::chrono::seconds(20);
            while (!gpu.isFinished(done)) {
                CHECK(std::chrono::steady_clock::now() < end);
                std::this_thread::yield();
            }
        },
        .waitContext = &m,
        .overflow = [](void *, unsigned, uint32_t *address, uint32_t *bytes) { return *address = 0x01800000, *bytes = 0x1000, true; },
        .mostInterrupts = ~0u,
        .changes = m.memory.tables().changes(),
    });
    CHECK(m.gpu.initialize() == kIOReturnSuccess);
    constexpr uint32_t kRounds = 20000;
    uint32_t unanswered = 0;
    std::thread gpu([&] {
        std::minstd_rand random(1);
        for (uint32_t round = 1; round <= kRounds; round++) {
            until([&] { return sorts == round; });
            const uint32_t kind = random() % 4, before = answers;
            if (kind != 0) {
                m.raise(Model::kCore, 1 << 2);
            }
            if (kind == 1) {
                until([&] { return answers != before; });
            } else {
                for (uint32_t i = random() % 300; i > 0; i--) {
                    __builtin_arm_yield();
                }
            }
            unanswered += kind > 1 && answers == before;
            m.raise(Model::kCore, 1 << 1);
            until([&] { return starts == round; });
            m.raise(Model::kCore, 1 << 0);
        }
        over = true;
    });
    for (uint32_t round = 1; round <= kRounds; round++) {
        bool renders = false;
        uint32_t sorting = 0, drawing = 0;
        CHECK(m.gpu.draw({ .start = 1, .end = 2 }, 3, 4, 1000000, &renders, &sorting, &drawing) == kIOReturnSuccess);
        CHECK(renders && starts == round);
    }
    gpu.join();
    CHECK(over && unanswered > kRounds / 100 && answers > kRounds / 5);
}

/// Faults and more memory in drawings that are over while the thread looks, and in others
void
aShortDrawingLosesNothing()
{
    for (const bool areShort : { true, false }) {
        theyAreShort = areShort;
        aBinnerThatFaultsStartsNoRenderer();
        aBinnerThatGetsMemoryStartsTheRenderer();
    }
    theyAreShort = false;
}

/// Two groups of tiles, of which the binner finds one empty, or both. The renderer's list in the model ends after one group.
void
aDrawingRendersOnlyWhatWasSorted()
{
    Bench b;
    const V3DScene &s = v3dSmallScene;
    std::vector<uint8_t> memory(s.end - s.base, 0xa5); // as the kernel sees what the GPU has at s.base
    BroadcomV3D71Draw draw = { .binStart = s.binStart, .binEnd = s.binEnd, .tileState = s.tileState, .tileLists = s.tileLists,
                               .tileListsBytes = s.end - s.tileLists, .renderStart = s.renderStart, .renderEnd = s.renderEnd + 3, .handle = 1,
                               .tilesAcross = 2, .tilesDown = 1, .tileListBytes = 128, .groupWidth = 1, .groupHeight = 1, .right = 2, .bottom = 1,
                               .coordinates = s.renderEnd - 4 };
    uint8_t first = 18, second = 56;
    b.m.brought = [&] { // what the binner wrote is in the caches until they are cleaned
        if (b.m.binned) {
            memory[s.tileLists - s.base] = first;
            memory[s.tileLists - s.base + 128] = second;
        }
    };
    BroadcomV3D71DrawResult result;
    V3DTiles tiles;
    const std::lock_guard<std::mutex> lock(b.gate);
    CHECK(tiles.open(draw, memory.data(), s.base, static_cast<uint32_t>(memory.size())));
    b.jobs.draw(b.m.own, draw, tiles, &result); // the model checks where the list ends
    CHECK(result.failed == kBroadcomV3D71DrawDone && result.renderMicroseconds != 0 && !b.m.binned);
    CHECK(memory[draw.coordinates - s.base] == 23 && memory[draw.coordinates - s.base + 1] == 1 && memory[draw.coordinates - s.base + 3] == 13);
    // nothing anywhere: the renderer has nothing to do
    second = 18;
    CHECK(tiles.open(draw, memory.data(), s.base, static_cast<uint32_t>(memory.size())));
    b.jobs.draw(b.m.own, draw, tiles, &result);
    CHECK(result.failed == kBroadcomV3D71DrawDone && result.result == 0 && result.binMicroseconds != 0 && result.renderMicroseconds == 0 && b.m.binned);
    // a binner that fails is told as ever
    b.m.binnerIsFull = true;
    b.jobs.draw(b.m.own, draw, tiles, &result);
    CHECK(result.failed == kBroadcomV3D71DrawBinning && result.result == static_cast<uint32_t>(kIOReturnNoSpace));
}

/// Programs for vertices write into buffers too, and a bad address of theirs may be found only when the caches are cleaned after them. With nothing to draw there is no
/// other half that would find it, and the job would be told as done: what it should have written is nowhere, and nobody would know.
void
aBadAddressIsToldWhenThereIsNothingToDraw()
{
    Bench b;
    const V3DScene &s = v3dSmallScene;
    std::vector<uint8_t> memory(s.end - s.base, 0xa5);
    BroadcomV3D71Draw draw = { .binStart = s.binStart, .binEnd = s.binEnd, .tileState = s.tileState, .tileLists = s.tileLists,
                               .tileListsBytes = s.end - s.tileLists, .renderStart = s.renderStart, .renderEnd = s.renderEnd + 3, .handle = 1,
                               .tilesAcross = 2, .tilesDown = 1, .tileListBytes = 128, .groupWidth = 1, .groupHeight = 1, .right = 2, .bottom = 1,
                               .coordinates = s.renderEnd - 4 };
    bool writes = true;
    b.m.during = [&] {
        if (writes) {
            b.m.store(kNowhere, 1);
        }
    };
    b.m.brought = [&] { memory[s.tileLists - s.base] = memory[s.tileLists - s.base + 128] = 18; };
    BroadcomV3D71DrawResult result;
    V3DTiles tiles;
    const std::lock_guard<std::mutex> lock(b.gate);
    CHECK(tiles.open(draw, memory.data(), s.base, static_cast<uint32_t>(memory.size())));
    b.jobs.draw(b.m.own, draw, tiles, &result);
    CHECK(result.failed == kBroadcomV3D71DrawBinning && result.result == static_cast<uint32_t>(kIOReturnVMError) && result.faultAddress == kNowhere);
    writes = false;
    CHECK(tiles.open(draw, memory.data(), s.base, static_cast<uint32_t>(memory.size())));
    b.jobs.draw(b.m.own, draw, tiles, &result);
    CHECK(result.failed == kBroadcomV3D71DrawDone && result.renderMicroseconds == 0);
}

/// A single group of tiles is drawn without a look between the halves, whatever is in it, and two are looked at.
void
aSingleGroupOfTilesIsNotLookedAt()
{
    Drawing d;
    const V3DScene &s = d.s;
    std::vector<uint8_t> memory(s.end - s.base, 0xa5);
    d.draw = { .binStart = s.binStart, .binEnd = s.binEnd, .tileState = s.tileState, .tileLists = s.tileLists, .tileListsBytes = s.end - s.tileLists,
               .renderStart = s.renderStart, .renderEnd = s.renderEnd, .handle = 1, .tilesAcross = 2, .tilesDown = 1, .tileListBytes = 128,
               .groupWidth = 1, .groupHeight = 1, .right = 2, .bottom = 1, .coordinates = s.renderEnd - 7 };
    for (const uint32_t groups : { 1, 2 }) {
        for (const uint8_t first : { 18, 56 }) {
            d.draw.right = static_cast<uint8_t>(groups);
            d.b.m.brought = [&] {
                if (d.b.m.binned) {
                    memory[s.tileLists - s.base] = memory[s.tileLists - s.base + 128] = first;
                }
            };
            V3DTiles tiles;
            CHECK(tiles.open(d.draw, memory.data(), s.base, static_cast<uint32_t>(memory.size())) && tiles.canShorten() == (groups == 2));
            d.run(tiles);
            CHECK(d.result.failed == kBroadcomV3D71DrawDone && d.drawn == (groups == 1 || first != 18) && d.waits.count == (groups == 1 ? 1 : 1 + d.drawn));
            CHECK((memory[d.draw.coordinates - s.base] == 0xa5) == (groups == 1)); // the list is as the program wrote it
        }
    }
}

#pragma mark - Statistics

/// Activity Monitor's numbers, by connection
void
eachProgramsTimeIsCounted()
{
    Bench b;
    V3DSpace *other = b.memory.openSpace();
    const auto used = [](const V3DSpace *space) { return V3DJobs::usage(space).microseconds; };
    const auto isAbout = [](uint64_t is, uint64_t expected) { return is >= expected && is < expected + expected / 50; };
    CHECK(used(b.one) == 0 && V3DJobs::usage(b.one).lastSubmitted == 0 && used(other) == 0);
    b.m.microseconds += 5000000;
    uint32_t takes = 3000;
    b.m.program = [&] { b.m.microseconds += takes; };
    uint64_t told = 0;
    for (int i = 0; i < 10; i++) {
        const uint32_t one = b.compute(b.one).renderMicroseconds;
        CHECK(one != 0 && b.jobs.used() == one);
        told += one;
    }
    const uint64_t now = b.m.microseconds;
    CHECK(used(b.one) == told && isAbout(told, 30000) && used(other) == 0);
    b.m.microseconds += 1000000; // a pause counts for nobody
    takes = 7000;
    b.compute(other);
    CHECK(used(b.one) == told && isAbout(used(other), 7000));
    CHECK(V3DJobs::usage(b.one).lastSubmitted < now && now - V3DJobs::usage(b.one).lastSubmitted < 4000);
    CHECK(V3DJobs::usage(other).lastSubmitted >= now + 1000000 && V3DJobs::usage(other).lastSubmitted < b.m.microseconds);
    b.m.neverDone = true; // the GPU was not free for anybody else all the while
    CHECK(b.compute(other).result == static_cast<uint32_t>(kIOReturnTimeout));
    b.m.neverDone = false;
    CHECK(isAbout(used(other), 2007000) && used(b.one) == told && isAbout(b.jobs.used(), 2000000));
    b.turn(); // the kext's own, and a turn without a job
    CHECK(used(b.one) == told && used(b.m.own) == 0);
    b.memory.closeSpace(other);
}

void
theStatisticsAddUp()
{
    V3DStatistics s;
    V3DStatistics::Numbers n;
    CHECK(s.allocateLock());
    CHECK(s.sample(10000000, &n) && n.device == 0 && n.jobs == 0);
    CHECK(!s.sample(10999999, &n) && !s.sample(9000000, &n)); // too soon, and a thread whose clock was read before
    s.taken(10100000);
    s.job(100000, 300000, false);
    s.given(10600000);
    s.taken(11900000);
    CHECK(s.sample(12000000, &n) && n.device == 30 && n.tiler == 5 && n.renderer == 15 && n.jobs == 1); // half a second and a tenth, of two
    s.job(0, 5000000, true); // one that began before
    s.given(12500000);
    s.reset(12500000, false);
    s.reset(12600000, true);
    CHECK(s.sample(13000000, &n) && n.device == 50 && n.tiler == 0 && n.renderer == 100);
    CHECK(n.jobs == 2 && n.failedJobs == 1 && n.resets == 1 && n.failedResets == 1 && n.lastReset == 12600000);
    s.waited(2, 1, 30, 3, 5);
    s.waited(1, 1, 4, 0, 0);
    CHECK(s.sample(14000000, &n) && n.device == 0 && n.renderer == 0 && n.jobs == 2 && n.waits == 3 && n.watched == 2 && n.late == 34 && n.flushes == 3 && n.flushMicroseconds == 5);
    s.destroyLock();
}

/// The GPU is a thread here. The handler wakes the program's thread only if that does not watch, as in the kext, and a wake-up while
/// nobody sleeps is lost: so if the two could miss each other, the program would sleep for good.
void
aThreadThatWatchesMissesNoInterrupt()
{
    Model m;
    m.strayInterrupts = true; // when the interrupts are unmasked two of them may come for one end
    m.prepare();
    CHECK(m.gpu.initialize() == kIOReturnSuccess);
    std::mutex gate;
    std::condition_variable event, started;
    std::function<void()> job;
    bool over = false;
    uint32_t sleeps = 0;
    std::thread gpu([&] {
        std::unique_lock<std::mutex> lock(gate);
        for (;;) {
            started.wait(lock, [&] { return over || job; });
            if (over) {
                return;
            }
            const std::function<void()> now = std::exchange(job, nullptr);
            lock.unlock();
            now(); // calls the handler
            const bool wakes = m.gpu.hasToWake();
            lock.lock(); // as the work loop does: the program's thread sleeps or has not looked yet
            if (wakes) {
                event.notify_all();
            }
        }
    });
    uint32_t round = 0;
    m.waiting = [&](std::function<void()> given, uint32_t done) {
        std::unique_lock<std::mutex> lock(gate);
        job = std::move(given);
        started.notify_all();
        lock.unlock();
        const bool finished = m.gpu.watch(done, round % 7); // in the kext with the gate, which the handler does without
        lock.lock();
        while (!finished && !m.gpu.isFinished(done)) {
            sleeps++;
            CHECK(event.wait_for(lock, std::chrono::seconds(20)) == std::cv_status::no_timeout);
        }
    };
    m.program = [] {};
    for (; round < 20000; round++) {
        uint32_t microseconds;
        const uint32_t config[7] = {};
        CHECK(m.gpu.compute(config, 1000, &microseconds) == kIOReturnSuccess);
    }
    {
        const std::lock_guard<std::mutex> lock(gate);
        over = true;
        started.notify_all();
    }
    gpu.join();
    const V3DGPU::Waits waits = m.gpu.takeWaits();
    CHECK(waits.count == round && waits.watched <= round && waits.watched + sleeps >= round / 2);
    CHECK(m.gpu.takeWaits().count == 0);
}

#pragma mark - Programs apart

/// Eight programs, more than there are tables, each with memory at the same addresses. A job finds its program's, and faults at what only
/// another has.
void
aProgramSeesNoOtherProgramsMemory()
{
    Bench b;
    constexpr uint32_t kPrograms = 8;
    static_assert(kPrograms > Model::kTables);
    struct {
        V3DSpace *space;
        V3DMapping both, first;
    } programs[kPrograms];
    const auto physicalOf = [](uint32_t i) { return 0x150000000ull + i * static_cast<uint64_t>(kUnit); };
    for (uint32_t i = 0; i < kPrograms; i++) {
        auto &p = programs[i];
        p.space = b.memory.openSpace();
        CHECK(b.memory.reserve(p.space, &p.both, kUnit) == kIOReturnSuccess && p.both.address == 0x02000000);
        CHECK(b.memory.enter(p.both, 0, physicalOf(i), kUnit, i % 2 == 0) == kIOReturnSuccess);
        if (i == 0) { // the only one with something here
            CHECK(b.memory.reserve(p.space, &p.first, kUnit) == kIOReturnSuccess);
            CHECK(b.memory.enter(p.first, 0, physicalOf(100), kUnit, true) == kIOReturnSuccess);
        }
    }
    uint32_t who = 0;
    b.m.program = [&] {
        uint64_t physical;
        CHECK(b.m.translate(0x02000000, false, &physical) && physical == physicalOf(who));
        if (who == 0) {
            CHECK(b.m.translate(programs[0].first.address, true, &physical) && physical == physicalOf(100));
        }
        CHECK(!b.m.translate(v3dSmallScene.base, false, &physical) || !"the kext's own memory is seen"); // faults
    };
    for (int round = 0; round < 3; round++) {
        for (who = 0; who < kPrograms; who++) {
            CHECK(b.compute(programs[who].space).result == static_cast<uint32_t>(kIOReturnVMError));
        }
    }
    CHECK(b.m.tableChanges >= 3 * kPrograms - 1);
    b.m.program = [&] {
        uint64_t physical;
        b.m.translate(programs[0].first.address, false, &physical);
    };
    CHECK(b.compute(programs[0].space).failed == kBroadcomV3D71DrawDone);
    const unsigned changes = b.m.tableChanges;
    CHECK(b.compute(programs[0].space).failed == kBroadcomV3D71DrawDone && b.m.tableChanges == changes); // the same program again
    for (uint32_t i = 1; i < kPrograms; i++) {
        const BroadcomV3D71DrawResult result = b.compute(programs[i].space);
        CHECK(result.result == static_cast<uint32_t>(kIOReturnVMError) && result.faultAddress == programs[0].first.address);
    }
    // what is mapped while the program has no table is there when it gets one, and what is taken away is not
    V3DMapping later;
    CHECK(programs[1].space->table == 0 || b.compute(programs[0].space).failed == kBroadcomV3D71DrawDone);
    CHECK(b.memory.reserve(programs[1].space, &later, kUnit) == kIOReturnSuccess && later.address == programs[0].first.address);
    CHECK(b.memory.enter(later, 0, physicalOf(200), kUnit, true) == kIOReturnSuccess);
    CHECK(b.compute(programs[1].space).failed == kBroadcomV3D71DrawDone);
    b.memory.retire(&later);
    CHECK(b.forget() == &later);
    CHECK(b.compute(programs[1].space).result == static_cast<uint32_t>(kIOReturnVMError));
    for (auto &p : programs) {
        b.memory.retire(&p.both);
        if (p.first.address != 0) {
            b.memory.retire(&p.first);
        }
        b.memory.closeSpace(p.space); // before the GPU has forgotten its memory: it goes with that
    }
    CHECK(b.memory.use().spaces == kPrograms + 2 && count(b.forget()) == kPrograms + 1 && b.memory.use().spaces == 2);
}

/// Memory that binners are lent: only the program that has it sees it, and it finds nothing there of the one before.
void
whatABinnerIsLentIsEmptyAndNobodyElsesToSee()
{
    Bench b;
    b.memory.setSpare({ .words = Model::words(Model::kSpare), .physical = Model::physical(Model::kSpare), .address = 0x01800000, .pieces = 4, .bytes = 2u << 20 });
    V3DSpace *other = b.memory.openSpace();
    uint32_t address = 0, bytes = 0;
    V3DSpace *whose = b.one;
    bool lends = true;
    uint32_t found = 0;
    b.m.program = [&] {
        CHECK(!lends || (b.memory.lend(whose, 1, &address, &bytes) && address == 0x01a00000 && bytes == 2u << 20));
        uint64_t physical;
        if (b.m.translate(0x01a00010, true, &physical)) {
            CHECK(physical == Model::physical(Model::kSpare) + (2u << 20) + 0x10);
            found = b.m.cell(Model::kSpare, (2u << 20) + 0x10).exchange(0x5ec7e7);
        }
    };
    CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone && found == 0);
    CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone && found == 0x5ec7e7); // its own
    whose = other;
    CHECK(b.compute(other).failed == kBroadcomV3D71DrawDone && found == 0);
    lends = false;
    CHECK(b.compute(other).failed == kBroadcomV3D71DrawDone && found == 0x5ec7e7);
    CHECK(b.compute(b.one).result == static_cast<uint32_t>(kIOReturnVMError)); // had it before
    b.memory.closeSpace(other); // while it has it
    lends = true;
    whose = b.one;
    CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone && found == 0);
    CHECK(!b.memory.lend(b.one, 4, &address, &bytes));
}

/// Two programs that draw, and both binners run out of memory: each is given what is its own, in the middle of its job.
void
twoBinnersInTurnAreLentTheSameMemory()
{
    Bench b;
    b.m.feedsBinner = true;
    b.m.borrower = [&] { return b.jobs.client(); };
    b.m.configure();
    const V3DScene &s = v3dSmallScene;
    const BroadcomV3D71Draw draw = { s.binStart, s.binEnd, s.tileState, s.tileLists, s.end - s.tileLists, s.renderStart, s.renderEnd, 0 };
    V3DSpace *spaces[2] = { b.memory.openSpace(), b.memory.openSpace() };
    for (V3DSpace *space : spaces) { // a scene that both have
        CHECK(b.memory.tables().map(space, s.base, Model::physical(Model::kWork), s.workBytes(), true) == kIOReturnSuccess);
        CHECK(b.memory.tables().map(space, s.target, Model::physical(Model::kPicture), s.targetBytes(), true) == kIOReturnSuccess);
    }
    for (int round = 0; round < 6; round++) {
        b.m.binnerWantsMore = 2;
        b.m.foundInSpare = 0;
        BroadcomV3D71DrawResult result;
        const std::lock_guard<std::mutex> lock(b.gate);
        b.jobs.draw(spaces[round / 2 % 2], draw, {}, &result);
        CHECK(result.failed == kBroadcomV3D71DrawDone && result.result == 0);
        CHECK((b.m.foundInSpare != 0) == (round % 2 == 1)); // its own of the time before, and nothing of the other's
    }
    for (V3DSpace *space : spaces) {
        b.memory.closeSpace(space);
    }
}

/// The kext's first turn is the self-test's, and only that starts the memory unit. Before it nobody asks the unit for anything: whether one that is off answers
/// is not known, and one that does not costs a second and a reset.
void
aGPUThatHasNotStartedIsAskedNothing()
{
    Bench b(0x02000000, false);
    bool ran = false;
    const std::lock_guard<std::mutex> lock(b.gate);
    const uint32_t before = b.m.accesses;
    b.jobs.turn([&] {
        ran = true;
        CHECK(b.m.accesses == before && b.m.translationFlushes == 0);
        CHECK(b.m.gpu.initialize() == kIOReturnSuccess && b.m.translationFlushes == 1);
    });
    CHECK(ran && b.m.resets == 0);
}

/// The GPU does not answer while the table is changed: a reset, and the program notices nothing. Or if the resets fail: no job, and the next
/// one that finds the GPU again has its own table.
void
aChangeOfProgramsThatFailsIsNotTheProgramsFault()
{
    Bench b;
    V3DSpace *other = b.memory.openSpace();
    b.m.program = [] {};
    CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone);
    b.m.stuckFlushes = 1;
    const uint32_t resets = b.m.resets;
    CHECK(b.compute(other).failed == kBroadcomV3D71DrawDone && b.m.resets == resets + 1 && b.m.stuckFlushes == 0);
    b.m.stuckFlushes = 1;
    b.m.failingResets = V3DRecovery::kTriesAtOnce;
    CHECK(b.compute(b.one).result == static_cast<uint32_t>(kIOReturnOffline) && b.jobs.isBroken());
    b.m.microseconds += 1000000;
    V3DMapping mapping;
    b.reserve(&mapping);
    b.m.program = [&] {
        uint64_t physical;
        CHECK(b.m.translate(mapping.address, true, &physical));
    };
    CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone);
    b.memory.closeSpace(other);
}

/// A bad address that is told no sooner than when the translations are forgotten is not the next job's: neither if that is the same program's, whose memory has changed,
/// nor another's.
void
aFaultThatIsToldWhileTheTablesAreFollowedIsNotTheNextJobs()
{
    Bench b;
    b.m.program = [] {};
    CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone);
    V3DMapping mapping;
    b.reserve(&mapping);
    bool late = true;
    b.m.forgetting = [&] {
        uint64_t physical;
        if (std::exchange(late, false)) {
            CHECK(!b.m.translate(kNowhere, true, &physical));
        }
    };
    const uint32_t resets = b.m.resets;
    const BroadcomV3D71DrawResult result = b.compute(b.one);
    CHECK(!late && result.failed == kBroadcomV3D71DrawDone && b.m.resets == resets + 1);
    CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone && b.m.resets == resets + 1);
    V3DSpace *other = b.memory.openSpace();
    late = true;
    CHECK(b.compute(other).failed == kBroadcomV3D71DrawDone && !late && b.m.resets == resets + 2);
    b.m.forgetting = nullptr;
    b.memory.closeSpace(other);
}

/// Memory that comes while the GPU forgets may be one that it has just looked for: that flush does not count for it.
void
memoryThatComesDuringAFlushNeedsAnother()
{
    Bench b;
    b.m.program = [] {};
    CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone);
    V3DMapping first, second;
    b.reserve(&first);
    bool comes = true;
    b.m.forgetting = [&] {
        if (std::exchange(comes, false)) {
            b.reserve(&second);
        }
    };
    const uint32_t flushes = b.m.translationFlushes;
    CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone && b.m.translationFlushes == flushes + 2);
    CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone && b.m.translationFlushes == flushes + 2);
    b.m.forgetting = nullptr;
}

/// A program is told that the GPU is gone only if it is. Without a page table its job is not run either, but the GPU is well.
void
aProgramWithoutAPageTableIsNotToldThatTheGPUIsGone()
{
    Bench b;
    V3DSpace *other = b.memory.openSpace();
    b.m.program = [] {};
    CHECK(b.compute(b.one).failed == kBroadcomV3D71DrawDone);
    b.memory.tables().removeAll();
    const BroadcomV3D71DrawResult r = b.compute(other);
    CHECK(r.failed == kBroadcomV3D71Computing && r.result == static_cast<uint32_t>(kIOReturnNoMemory) && !b.jobs.isBroken());
    V3DStatistics::Numbers n;
    b.m.microseconds += V3DStatistics::kPeriod;
    CHECK(b.statistics.sample(b.m.microseconds, &n) && n.jobs == 1 && n.refusedJobs == 1 && n.failedJobs == 0 && n.resets == 0);
    b.memory.closeSpace(other);
}

#pragma mark - Everything at once

namespace {

/// Memory of a program, scattered over the machine's. Whoever drops the last hold on it gives it back.
struct Piece {
    V3DMapping gpu;
    std::atomic<int> holds = 1;
    std::vector<uint32_t> units;
    uint32_t tag;
};

struct Machine : Bench {
    static constexpr uint32_t kUnits = 96, kAddresses = 24; // so few for each program that both run out
    static constexpr uint64_t kPhysical = 0x140000000;
    std::atomic<uint32_t> owner[kUnits] = {};  // a piece's tag; 0: the system has it
    std::atomic<uint32_t> copies[kUnits] = {}; // of its entries that the GPU has
    std::mutex lock;                           // for the two below
    std::vector<uint32_t> free;
    uint32_t tags = 0;
    std::atomic<uint32_t> made = 0, noSpace = 0, waitedFor = 0;

    Machine() : Bench(0u - kAddresses * kUnit)
    {
        for (uint32_t i = 0; i < kUnits; i++) {
            free.push_back(i);
        }
        m.copied = [this](uint32_t entry) {
            const uint64_t at = static_cast<uint64_t>(entry & 0xffffff) << 12;
            if (at >= kPhysical && at < kPhysical + kUnits * static_cast<uint64_t>(kUnit)) {
                copies[(at - kPhysical) / kUnit]++;
            }
        };
        m.forgetting = [this] {
            for (std::atomic<uint32_t> &c : copies) {
                c = 0;
            }
        };
    }

    void
    drop(Piece *piece)
    {
        if (--piece->holds != 0) {
            return;
        }
        {
            const std::lock_guard<std::mutex> l(lock);
            for (uint32_t unit : piece->units) {
                CHECK(copies[unit] == 0); // or the GPU could still write there
                CHECK(owner[unit] == piece->tag);
                owner[unit] = 0;
                free.push_back(unit);
            }
        }
        delete piece;
    }

    void
    letGo(V3DMapping *forgotten)
    {
        while (forgotten != nullptr) {
            V3DMapping *next = forgotten->next;
            drop(static_cast<Piece *>(forgotten->owner));
            forgotten = next;
        }
    }

    /// As BroadcomV3D71Accelerator::mapForGPU()
    Piece *
    make(V3DSpace *space, uint32_t units)
    {
        Piece *piece = new Piece;
        piece->gpu.owner = piece;
        {
            const std::lock_guard<std::mutex> l(lock);
            piece->tag = ++tags;
            while (piece->units.size() < units && !free.empty()) {
                piece->units.push_back(free.front());
                free.erase(free.begin());
                CHECK(owner[piece->units.back()] == 0);
                owner[piece->units.back()] = piece->tag;
            }
        }
        IOReturn result = piece->units.size() < units ? kIOReturnNoMemory : memory.reserve(space, &piece->gpu, units * kUnit);
        if (result == kIOReturnNoSpace && memory.isWaiting(space) && !jobs.isBroken()) {
            letGo(turn());
            waitedFor++;
            result = memory.reserve(space, &piece->gpu, units * kUnit);
        }
        if (result != kIOReturnSuccess) {
            noSpace++;
            drop(piece);
            return nullptr;
        }
        piece->holds++;
        for (uint32_t i = 0; i < units; i++) {
            CHECK(memory.enter(piece->gpu, i * kUnit, kPhysical + piece->units[i] * static_cast<uint64_t>(kUnit), kUnit, true) == kIOReturnSuccess);
        }
        made++;
        return piece;
    }

    /// As BroadcomV3D71Accelerator::unmapFromGPU()
    void
    unmake(Piece *piece, V3DSpace *client)
    {
        if (memory.retire(&piece->gpu) || client != nullptr) {
            letGo(forget(client, client != nullptr ? &piece->gpu : nullptr));
        }
        drop(piece);
    }
};

struct Program {
    V3DSpace *space;
    std::mutex lock;
    std::vector<Piece *> pieces;
};

/// What a job is told of. Not the pieces themselves: nothing but V3DMemory keeps them for the job.
struct Told {
    Program *program;
    struct Address {
        const Piece *piece;
        uint32_t address, tag;
        std::vector<uint32_t> units;
    };
    std::vector<Address> addresses;
    bool faults;
    unsigned failingResets;
};

} // namespace

void
manyProgramsShareTheGPU()
{
    Machine b;
    constexpr int kPrograms = 6, kJobThreads = 2, kMemoryThreads = 1, kJobs = 200; // twice as many programs as tables
    constexpr uint32_t kSlots = kPrograms * kJobThreads;
    Program programs[kPrograms];
    for (Program &program : programs) {
        program.space = b.memory.openSpace();
    }
    Told told[kSlots];
    std::atomic<uint32_t> working = kSlots, offline = 0, faults = 0, done = 0;
    b.m.strayInterrupts = true; // more than any line that is stuck would bring
    b.m.configure();
    b.m.program = [&] {
        Told &t = told[b.m.cell(Model::kCore, 0x948)];
        std::vector<Told::Address> alive;
        {
            // What the program has freed before the job began is the program's mistake. From here on it is ours.
            const std::lock_guard<std::mutex> lock(t.program->lock);
            for (const Told::Address &a : t.addresses) {
                for (const Piece *piece : t.program->pieces) {
                    if (piece == a.piece && piece->tag == a.tag) {
                        alive.push_back(a);
                    }
                }
            }
        }
        for (int round = 0; round < 3; round++) {
            for (const Told::Address &a : alive) {
                for (uint32_t i = 0; i < a.units.size(); i++) {
                    uint64_t physical;
                    CHECK(b.m.translate(a.address + i * kUnit, true, &physical));
                    CHECK(physical == Machine::kPhysical + a.units[i] * static_cast<uint64_t>(kUnit) && b.owner[a.units[i]] == a.tag);
                }
            }
            b.gate.unlock();
            std::this_thread::sleep_for(std::chrono::microseconds(20));
            b.gate.lock();
        }
        if (t.faults) {
            uint64_t physical;
            b.m.failingResets = t.failingResets;
            CHECK(!b.m.translate(kNowhere, true, &physical));
        }
    };

    std::vector<std::thread> threads;
    for (uint32_t slot = 0; slot < kSlots; slot++) {
        threads.emplace_back([&, slot] {
            std::mt19937 random(slot);
            Program &program = programs[slot % kPrograms];
            Told &t = told[slot];
            for (int i = 0; i < kJobs; i++) {
                t = { .program = &program, .faults = random() % 16 == 0, .failingResets = random() % 2 ? static_cast<unsigned>(random() % 6) : 0 };
                {
                    const std::lock_guard<std::mutex> lock(program.lock);
                    for (const Piece *piece : program.pieces) {
                        t.addresses.push_back({ piece, piece->gpu.address, piece->tag, piece->units });
                    }
                }
                V3DMapping *forgotten;
                const BroadcomV3D71DrawResult result = b.compute(program.space, slot, &forgotten);
                b.letGo(forgotten);
                if (result.failed == kBroadcomV3D71DrawDone) {
                    CHECK(!t.faults);
                    done++;
                } else if (result.result == static_cast<uint32_t>(kIOReturnOffline)) {
                    offline++;
                    b.m.microseconds += 200000;
                } else {
                    CHECK(t.faults && result.result == static_cast<uint32_t>(kIOReturnVMError) && result.faultAddress == kNowhere);
                    faults++;
                }
            }
            working--;
        });
    }
    for (int i = 0; i < kPrograms * kMemoryThreads; i++) {
        threads.emplace_back([&, i] {
            std::mt19937 random(static_cast<uint32_t>(100 + i));
            Program &program = programs[i % kPrograms];
            while (working != 0) {
                Piece *old = nullptr;
                {
                    const std::lock_guard<std::mutex> lock(program.lock);
                    if (!program.pieces.empty() && random() % 2) {
                        const size_t at = random() % program.pieces.size();
                        old = program.pieces[at];
                        program.pieces.erase(program.pieces.begin() + static_cast<long>(at));
                    }
                }
                if (old != nullptr) {
                    b.unmake(old, random() % 4 == 0 ? program.space : nullptr);
                } else if (Piece *piece = b.make(program.space, 1 + random() % 4)) {
                    const std::lock_guard<std::mutex> lock(program.lock);
                    program.pieces.push_back(piece);
                }
                std::this_thread::sleep_for(std::chrono::microseconds(random() % 40));
            }
        });
    }
    threads.emplace_back([&] { // interrupts that come when they like, a reset among those times
        while (working != 0) {
            b.m.gpu.handleCoreInterrupt();
            b.m.gpu.handleHubInterrupt();
        }
    });
    threads.emplace_back([&] {
        while (working != 0) {
            V3DStatistics::Numbers numbers;
            b.statistics.sample(b.m.microseconds, &numbers);
            const V3DMemory::Use use = b.memory.use();
            CHECK(use.given >= use.waiting && use.free <= Machine::kAddresses * static_cast<uint64_t>(kUnit) && use.spaces == kPrograms + 2);
        }
    });
    for (std::thread &thread : threads) {
        thread.join();
    }

    CHECK(b.jobs.isBroken() || !b.memory.isWaiting());

    // The programs end. A GPU that is still broken comes back when a job tries it.
    b.m.failingResets = 0;
    b.m.microseconds += 100000000;
    b.m.program = [] {};
    V3DMapping *kept;
    CHECK(b.compute(nullptr, 0, &kept).failed == kBroadcomV3D71DrawDone);
    b.letGo(kept);
    for (Program &program : programs) {
        for (Piece *piece : program.pieces) {
            b.memory.retire(&piece->gpu);
            b.drop(piece);
        }
    }
    b.letGo(b.turn());
    CHECK(b.memory.use().given == 0 && b.memory.use().waiting == 0 && b.free.size() == Machine::kUnits);
    for (Program &program : programs) {
        CHECK(b.memory.tables().load(program.space) != 0);
        for (uint32_t i = 0; i < Machine::kAddresses; i++) {
            CHECK(b.m.entry(program.space, 0u - (i + 1) * kUnit) == 0);
        }
        b.memory.closeSpace(program.space);
    }
    CHECK(b.m.tableChanges > kJobs);
    CHECK(done > kJobs && faults > 10 && offline > 0 && b.made > 100 && b.waitedFor > 0 && !b.held);
    printf("    %u jobs done, %u with a bad address, %u without a GPU; %u resets of %u worked; %u pieces of memory made, %u waited for space, %u without\n",
           done.load(), faults.load(), offline.load(), b.m.resets, b.m.triedResets, b.made.load(), b.waitedFor.load(), b.noSpace.load());
}
