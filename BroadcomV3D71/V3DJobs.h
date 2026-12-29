// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DJobs.h
//  BroadcomV3D71
//
//  The jobs of programs, one at a time. Programs have the GPU by their rank and in the order in which they came (V3DTurns), and the jobs of
//  one program run in their order; but a program has only one place among the others, or one with fifty threads would have the GPU fifty times as often. And what has to happen between two of them: a reset after
//  one that failed, and memory that programs gave back leaves the GPU for good. Everything here is done with the gate held, on the
//  thread of the program whose job it is. The gate is open while a thread waits for its turn, for the GPU, or for the pause between
//  two resets.
//

#pragma once

#include "BroadcomV3D71Interface.h"
#include "V3DGPU.h"
#include "V3DMemory.h"
#include "V3DRecovery.h"
#include "V3DStatistics.h"
#include "V3DTiles.h"
#include "V3DTurns.h"

/// The lock that guards the GPU, which can be let go of while its holder sleeps. The kext's is its command gate.
struct V3DGate {
    void *context;
    /// Opens the gate until somebody wakes `event`, or for `limit` microseconds if that is not 0, and closes it again.
    void (*sleep)(void *context, void *event, uint32_t limit);
    /// Wakes all who sleep on `event`.
    void (*wake)(void *context, void *event);
    /// This thread has the GPU from now on, or no more: others wait for it, so it should not have to wait for a processor.
    void (*hold)(void *context, bool holds);
};

class V3DJobs {
public:
    /// The most milliseconds that each half of a drawing may stand still, and that a compute job may take. A drawing that moves on has
    /// V3DGPU::kMostLimits times as many.
    static constexpr uint32_t kLimit = 2000;
    /// A program whose jobs take too long time after time gets half as many from the second on, and again, down to this: it keeps the GPU
    /// from all others. Good jobs between them do not help it, but time does: after kPause it is tried with all of kLimit, and after twice
    /// as long if that fails too, up to kLongestPause. It is forgiven when a job ends well that needed more than it was given, or when
    /// there was no such job for kForgiven and the pause.
    static constexpr uint32_t kLeastLimit = 250;
    static constexpr uint64_t kPause = 10 * 1000000, kLongestPause = 160 * 1000000, kForgiven = 60 * 1000000;

    /// A GPU whose interrupt line stays up without a reason is asked itself, which costs a little of a processor. The line is listened to again
    /// after kListenPause, then after twice as long and so on; it is quiet if nothing came for kQuiet.
    static constexpr uint64_t kListenPause = 1000000, kLongestListenPause = 64000000, kQuiet = 500000;

    /// false: no memory for the lock. Before anything else, once.
    bool allocateLock() { return _turns.allocateLock(); }
    void destroyLock() { _turns.destroyLock(); }
    /// `own`: the kext's own addresses. The GPU is configured with their table.
    void configure(V3DGPU *gpu, V3DMemory *memory, V3DStatistics *statistics, const V3DGate &gate, V3DSpace *own);

    /// A place in the order of jobs, for one of the calls below, which has to follow. Without the gate: whoever comes later runs later.
    /// `client`: whose job it is; null: the kext's own. WindowServer's rank is V3DRank::kFirst whatever `rank` says, and nobody else's.
    void queue(V3DSpace *client, V3DPlace *place, V3DRank rank = V3DRank::kOrdinary);
    /// What a program asks for with its job: the top bits of `milliseconds` in BroadcomV3D71Draw and BroadcomV3D71Compute
    static V3DRank rank(uint32_t milliseconds);

    /// These run a job in its turn. `client` is whose it is: it sees that program's memory and nothing else. They return memory that programs gave back meanwhile and that
    /// nothing reaches any more: the caller lets go of it, better without the gate, as that takes a while.
    /// Of a drawing with `tiles` that can be shortened only the groups of tiles are rendered that have something in them.
    V3DMapping *draw(V3DSpace *client, const BroadcomV3D71Draw &draw, const V3DTiles &tiles, BroadcomV3D71DrawResult *result,
                     V3DPlace *place = nullptr);
    V3DMapping *compute(V3DSpace *client, const BroadcomV3D71Compute &compute, BroadcomV3D71DrawResult *result, V3DPlace *place = nullptr);
    /// kIOReturnBadArgument in the result, and nothing ran: not everything of both ends is the program's. The limit is V3DCopy's.
    V3DMapping *move(V3DSpace *client, const BroadcomV3D71Move &move, BroadcomV3D71DrawResult *result, V3DPlace *place = nullptr);
    /// The copy unit may be used and has not failed. Nobody uses it before allowCopies(), whatever a program asks for, nor after a failure: whether a
    /// reset brings it back is not known.
    bool copies() const { return _copiesAllowed && !__atomic_load_n(&_copyFailed, __ATOMIC_RELAXED); }
    /// Once, before the first program
    void allowCopies(bool allows) { _copiesAllowed = allows; }
    /// Has the GPU for one turn, for a job of the kext's own.
    template <typename Work>
    V3DMapping *
    turn(Work work, V3DPlace *place = nullptr)
    {
        V3DPlace own;
        take(nullptr, placeOr(place, nullptr, &own));
        _client = _own;
        if (activate(_own) == kIOReturnSuccess) {
            work();
        }
        return give();
    }
    /// Without a job, in the line of `client` or for the kext. All that was given back before the call is forgotten after it, if the GPU answers.
    V3DMapping *
    pass(V3DSpace *client = nullptr, V3DPlace *place = nullptr)
    {
        V3DPlace own;
        take(client, placeOr(place, client, &own));
        return give();
    }
    static V3DUsage usage(const V3DSpace *space);
    /// Microseconds of the GPU that the last draw() or compute() had, 0 if it was not run. With the gate, which the caller has not let go of since.
    uint64_t used() const { return _used; }
    /// Whose job has the GPU, for whoever is called while one runs
    V3DSpace *client() const { return _client; }

    /// After V3DMemory::retire(): makes the GPU forget what waits if nobody has it at the moment. Else whoever has it does that at the
    /// end of the turn, and there is nothing to wait for: no job starts before, and the one that runs is over then.
    /// But if `own` is not null, it is memory of the program itself, which the program, `client`, may use for something else as soon
    /// as it is free. Should the job that runs be the program's own, it may have been told of the memory, and is waited for.
    V3DMapping *forget(V3DSpace *client, const V3DMapping *own);

    /// The GPU did not come back from its last reset. From any thread.
    bool isBroken() const { return _recovery.isBroken(); }

private:
    /// `given`, or `own` in the order now
    V3DPlace *placeOr(V3DPlace *given, V3DSpace *client, V3DPlace *own, V3DRank rank = V3DRank::kOrdinary);
    void take(V3DSpace *client, V3DPlace *place);
    V3DMapping *give();
    V3DMapping *forget();
    bool isReady();
    void tellStrange();
    IOReturn activate(V3DSpace *space);
    IOReturn prepare(V3DSpace *space);
    static void submitted(V3DSpace *client);
    void begin();
    void end(IOReturn status, BroadcomV3D71DrawResult *result);
    bool reset(unsigned tries);
    bool watchCopyUnit();
    bool listen();
    void tellLine();
    uint32_t limit(uint32_t milliseconds); // in microseconds
    uint32_t shortened() const;
    void judge(IOReturn status, const BroadcomV3D71DrawResult &result);

    V3DGPU *_gpu = nullptr;
    V3DMemory *_memory = nullptr;
    V3DStatistics *_statistics = nullptr;
    V3DGate _gate = {};
    V3DTurns _turns; // of the programs, and of the kext
    V3DPlace *_place = nullptr; // of whoever has the GPU
    V3DRecovery _recovery;
    bool _held = false;            // somebody has the GPU, and not only a turn for which to wake up
    V3DSpace *_client = nullptr;   // whose job it is that has it
    uint64_t _began = 0;           // its job, in microseconds
    uint32_t _limit = 0;           // of the half of its job that ran last, in microseconds
    V3DLine *_line = nullptr;      // of its program; null: a turn of the kext's own
    V3DSpace *_own = nullptr;
    uint64_t _active = 0; // the serial number of the addresses that the GPU translates by; 0: not known
    uint32_t _lateFaults = 0, _strangeTimes = 0;
    uint64_t _used = 0;
    bool _copiesAllowed = false;
    bool _copyFailed = false; // read without the gate
    bool _copyIsUnsure = false; // since a copy failed, until the unit was seen at rest after a reset
    // while V3DGPU::looksItself(), and until its line is known to be quiet again: since when, the last try and the next, and how many
    bool _lineUp = false;
    uint64_t _upSince = 0, _listened = 0, _listensNext = 0, _listenPause = 0;
    uint32_t _listens = 0;
    bool _byReset = false, _wasQuiet = false; // when listen() looked last
    V3DLineNotes _lineNotes = {};
    V3DEvents _events;
    uint32_t _lineTimes = 0;
};
