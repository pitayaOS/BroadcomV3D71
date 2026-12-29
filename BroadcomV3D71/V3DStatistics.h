// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DStatistics.h
//  BroadcomV3D71
//
//  How busy the GPU is, and what became of the jobs. Times are microseconds since the start of the system.
//

#pragma once

#include "V3DPlatform.h"

/// From any thread.
class V3DStatistics {
public:
    /// The least time from one sample() to the next
    static constexpr uint64_t kPeriod = 1000000;

    struct Numbers {
        // Of the time since the sample before, in percent. `device` is how long somebody had the GPU, from taking it to giving it back:
        // nobody else could use it then. The other two are the GPU's own work in it, compute jobs with the renderer.
        uint32_t device, tiler, renderer;
        uint64_t jobs, failedJobs;     // since the start, the failed ones among the jobs
        uint64_t longestJob, over100ms, over1s; // of those that did not fail: the GPU's microseconds, both halves of a drawing together; and how many took so long
        uint64_t refusedJobs;          // not among those: the GPU was not working, so they were not begun
        uint64_t resets, failedResets; // that worked, and that did not
        uint64_t lastReset;            // when; 0: never
        uint64_t waits, watched, late, flushes, flushMicroseconds; // as V3DGPU::Waits has them, since the start
        uint64_t lineUps, lineUpJob;   // how often an interrupt line stayed up without a reason, and how many jobs there had been the first time
    };

    /// false: no memory for the lock. Before anything else, once.
    bool allocateLock() { return _lock.allocate(); }
    void destroyLock() { _lock.destroy(); }

    void taken(uint64_t now);
    void given(uint64_t now);
    void job(uint32_t binMicroseconds, uint32_t renderMicroseconds, bool failed);
    void refused();
    void reset(uint64_t now, bool worked);
    /// An interrupt line stays up without a reason since the last job. How many jobs there have been, that one among them.
    uint64_t lineUp();
    /// What V3DLineNotes has to say about the last time, in kLineTexts pieces; empty: there was none
    static constexpr unsigned kLineTexts = 3, kLineText = 256;
    void lineText(unsigned i, const char *text);
    void copyLineText(unsigned i, char text[kLineText]);
    void waited(uint32_t count, uint32_t watched, uint32_t lateMicroseconds, uint32_t flushes, uint32_t flushMicroseconds);
    /// How things are. false, and nothing is changed: the last time is less than kPeriod ago.
    bool sample(uint64_t now, Numbers *numbers);

private:
    V3DLock _lock;
    Numbers _numbers = {};
    uint64_t _sampled = 0;     // when
    uint64_t _takenSince = 0;  // when somebody took the GPU, or the sample since; 0: nobody has it
    uint64_t _busy = 0, _tiler = 0, _renderer = 0; // microseconds since the sample
    char _lineTexts[kLineTexts][kLineText] = {};
};
