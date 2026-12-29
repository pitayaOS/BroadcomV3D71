// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  Bench.h
//
//  The kext around V3DJobs, for the tests that have several programs: Sharing.cpp and Held.cpp.
//

#pragma once

#include <chrono>
#include <condition_variable>
#include <mutex>
#include <thread>
#include "Model.h"
#include "V3DJobs.h"
#include "V3DSelfTest.h"

constexpr uint32_t kUnit = V3DAddressSpace::kUnit;
constexpr uint32_t kNowhere = V3DSelfTest::kUnmappedAddress;

/// The kext around V3DJobs: the gate, the self-test's memory, and memory of programs that is counted.
struct Bench {
    Model m;
    V3DMemory &memory = m.memory;
    V3DSpace *one = nullptr;          // a program, for those tests that need no more than one
    V3DStatistics statistics;
    V3DJobs jobs;

    std::mutex gate;
    std::condition_variable woken;
    std::map<void *, uint64_t> wakes; // with the gate
    std::atomic<int> sleepers = 0, slept = 0; // now, and how often somebody went to sleep
    std::atomic<int> queued = 0;      // places taken by compute()
    bool held = false;                // with the gate

    /// `first`: where the programs' addresses begin
    explicit Bench(uint32_t first = 0x02000000, bool starts = true)
    {
        m.prepare();
        CHECK(!starts || m.gpu.initialize() == kIOReturnSuccess);
        v3dSmallScene.load(Model::words(Model::kWork), m.patch);
        open(first);
    }
    enum NoGPU { kNoGPU };
    explicit Bench(NoGPU)
    {
        m.gpu.setAbsent(true);
        open(0x02000000);
    }
    void
    open(uint32_t first)
    {
        CHECK(statistics.allocateLock());
        memory.open(first);
        one = memory.openSpace();
        CHECK(jobs.allocateLock());
        jobs.configure(&m.gpu, &memory, &statistics, { .context = this, .sleep = sleep, .wake = wake, .hold = hold }, m.own);
        jobs.allowCopies(true);
    }
    ~Bench()
    {
        m.leavesMemory = one->mappings != 0; // a test's that did not give back all
        memory.closeSpace(one);
        jobs.destroyLock();
        statistics.destroyLock();
    }

    static void
    sleep(void *context, void *event, uint32_t limit)
    {
        Bench &b = *static_cast<Bench *>(context);
        std::unique_lock<std::mutex> lock(b.gate, std::adopt_lock);
        if (limit != 0) {
            b.m.microseconds += limit;
            lock.unlock();
            std::this_thread::yield();
            lock.lock();
        } else {
            const uint64_t seen = b.wakes[event];
            b.sleepers++;
            b.slept++;
            b.woken.wait(lock, [&] { return b.wakes[event] != seen; });
            b.sleepers--;
        }
        lock.release();
    }

    static void
    wake(void *context, void *event)
    {
        Bench &b = *static_cast<Bench *>(context);
        b.wakes[event]++;
        b.woken.notify_all();
    }

    static void
    hold(void *context, bool holds)
    {
        Bench &b = *static_cast<Bench *>(context);
        CHECK(b.held != holds);
        b.held = holds;
    }

    /// While a job runs, on its thread: the gate is open.
    template <typename Condition>
    void
    openUntil(Condition condition)
    {
        gate.unlock();
        const auto end = std::chrono::steady_clock::now() + std::chrono::seconds(20);
        while (!condition()) {
            CHECK(std::chrono::steady_clock::now() < end); // else a thread waits for this job that should not
            std::this_thread::yield();
        }
        gate.lock();
    }

    BroadcomV3D71DrawResult
    compute(V3DSpace *client, uint32_t word = 0, V3DMapping **forgotten = nullptr, uint32_t rank = 0)
    {
        BroadcomV3D71Compute compute = {};
        compute.cfg[6] = word;
        compute.milliseconds = rank;
        BroadcomV3D71DrawResult result;
        client = client != nullptr ? client : one;
        V3DPlace place;
        jobs.queue(client, &place, V3DJobs::rank(rank));
        queued++;
        gate.lock();
        V3DMapping *list = jobs.compute(client, compute, &result, &place);
        gate.unlock();
        if (forgotten != nullptr) {
            *forgotten = list;
        }
        return result;
    }

    V3DMapping *
    turn()
    {
        const std::lock_guard<std::mutex> lock(gate);
        return jobs.pass();
    }

    V3DMapping *
    forget(V3DSpace *client = nullptr, const V3DMapping *own = nullptr)
    {
        const std::lock_guard<std::mutex> lock(gate);
        return jobs.forget(client, own);
    }

    void
    reserve(V3DMapping *mapping, uint32_t bytes = kUnit)
    {
        CHECK(memory.reserve(one, mapping, bytes) == kIOReturnSuccess);
        CHECK(memory.enter(*mapping, 0, Model::physical(Model::kPicture), bytes, true) == kIOReturnSuccess);
    }

    uint32_t entry(const V3DMapping &mapping) { return m.entry(one, mapping.address); }
};

inline unsigned
count(const V3DMapping *list)
{
    unsigned n = 0;
    for (; list != nullptr; list = list->next) {
        n++;
    }
    return n;
}
