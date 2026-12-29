// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DRecovery.h
//  BroadcomV3D71
//
//  What to do with a GPU that does not come back from a reset: a few more tries at once, and then one now and then, by the jobs that
//  come. In between jobs fail without waiting. The pauses get longer, so that a GPU that is gone for good costs next to nothing, and
//  so do those between the lines in the log.
//

#pragma once

#include <stdint.h>

/// With the GPU, but for isBroken().
class V3DRecovery {
public:
    /// Resets in a row after a job that failed, and the pause between them, in microseconds as all here
    static constexpr unsigned kTriesAtOnce = 3;
    static constexpr uint32_t kPause = 20000;
    /// From the time when those failed until the next try, twice as long after each
    static constexpr uint64_t kFirstWait = 1000000, kLongestWait = 64000000;

    /// The last reset did not work: the GPU cannot be used, nor its registers read. From any thread.
    bool isBroken() const { return __atomic_load_n(&_broken, __ATOMIC_ACQUIRE); }
    /// It is broken, and time for another try.
    bool isDue(uint64_t now) const { return isBroken() && now >= _next; }

    /// true: this is one for the log, the 1st, 2nd, 4th, 8th ... time in a row.
    bool
    failed(uint64_t now)
    {
        if (!isBroken()) {
            _since = now;
            _failures = 0;
            _wait = kFirstWait;
        } else {
            _wait = _wait >= kLongestWait / 2 ? kLongestWait : 2 * _wait;
        }
        _next = now + _wait;
        _failures++;
        __atomic_store_n(&_broken, true, __ATOMIC_RELEASE);
        return (_failures & (_failures - 1)) == 0;
    }

    /// true: it was broken, which is one for the log.
    bool
    succeeded()
    {
        return __atomic_exchange_n(&_broken, false, __ATOMIC_ACQ_REL);
    }

    /// No other try: it cannot be used until the next start.
    void
    giveUp()
    {
        _next = UINT64_MAX;
        __atomic_store_n(&_broken, true, __ATOMIC_RELEASE);
    }

    uint32_t failures() const { return _failures; } // since it broke
    uint64_t since() const { return _since; }
    uint64_t wait() const { return _wait; }

private:
    bool _broken = false;
    uint32_t _failures = 0;
    uint64_t _since = 0, _next = 0, _wait = 0;
};
