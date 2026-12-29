// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DLineNotes.h
//  BroadcomV3D71
//
//  What is noted down when an interrupt line stays up although the GPU has nothing to tell. That was seen three times on a V3D 7.1.10 and
//  never understood, as the kext reset the GPU at once. So now the least is tried first, one thing after the other, and what took the line
//  down tells the cause.
//

#pragma once

#include "V3DPlatform.h"

/// Turns a line on for `microseconds` at most and off again: whether an interrupt came. On the thread that has the GPU, between jobs.
typedef bool (*V3DLineFunction)(void *context, unsigned line, uint32_t microseconds);

/// The calls of one line's handler. It is one processor's at a time; others read.
class V3DLineCalls {
public:
    /// Calls with nothing in the status and less than kPause between them
    struct Run {
        uint64_t first, last; // when
        uint32_t count, longestPause;
    };
    static constexpr uint32_t kPause = 100; // microseconds: a handler that is called without end comes again after a few

    void came(uint32_t status);
    Run run() const;
    /// Since the start. A line that goes quiet before V3DGPU::kMostInterrupts leaves no other trace.
    uint32_t longestRun() const { return __atomic_load_n(&_longestRun, __ATOMIC_RELAXED); }
    uint32_t count() const { return __atomic_load_n(&_count, __ATOMIC_RELAXED); }
    /// The last status that said something, and when
    uint32_t status() const { return __atomic_load_n(&_status, __ATOMIC_RELAXED); }
    uint64_t statusTime() const { return __atomic_load_n(&_statusTime, __ATOMIC_RELAXED); }

private:
    Run _run;
    uint32_t _count, _longestRun, _status;
    uint64_t _statusTime;
};

struct V3DLineNotes {
    enum Line : unsigned { kCore, kHub, kLines }; // the numbers of the kext's interrupts
    /// What was tried, in this order, when the line was found quiet
    enum End : unsigned {
        kNotAsked,   // there is no V3DLineFunction
        kBefore,     // nothing yet
        kWaiting,
        kClearing,   // all of the status, once more
        kLettingGo,  // of the fault that the MMU has latched, by writing its control word again
        kMasking,
        kResetting,
        kNothing,    // it is up still
    };
    static constexpr uint32_t kNever = ~0u;

    End end;
    Line line;
    bool otherLineIsUp;
    bool comesBack;                 // when it is unmasked again, after kMasking
    V3DLineCalls::Run run;          // the one that made it too much
    uint32_t status, sinceStatus;   // the last that this line told before, and how long before the run
    // In microseconds after the first call: when the line was known to be up for the last time, and when it was found quiet.
    uint32_t upAt, quietAt;
    uint32_t took;                  // all the trying, but for the reset
    struct {
        uint32_t coreStatus, coreMasks /* 0: not read */, hubStatus, mmu, binner, renderer, compute, power;
    } registers;

    // from V3DEvents
    char kind;                      // of the job in which the run began, or the last one before it; 0: none
    bool inside;                    // in it, and not after it
    uint32_t result;                // of that job
    uint32_t sinceReset, sinceFault; // from the end of the last one to the run
    uint32_t resetsAfter;           // from the run's begin until somebody looked
    char before[3 * 8 + 1];         // the last events up to then

    static const char *describe(End end);
    static constexpr unsigned kTexts = 3;
    /// Each fits into a line of the log.
    void print(unsigned text, char *buffer, size_t bytes) const;
};

/// The last things that the GPU did
class V3DEvents {
public:
    enum Kind : char { kSorting = 's', kDrawing = 'd', kComputing = 'c', kCopying = 'k', kReset = 'R' };
    void add(Kind kind, uint32_t result, uint64_t began, uint64_t ended);
    void tell(V3DLineNotes *notes) const;

private:
    struct Event {
        char kind; // 0: none
        uint32_t result;
        uint64_t began, ended;
    };
    static constexpr unsigned kEvents = 8;
    const Event &last(unsigned i) const { return _events[(_count - 1 - i) % kEvents]; }

    Event _events[kEvents] = {};
    unsigned _count = 0;
    Event _reset = {}, _fault = {}; // they may be long ago
};
