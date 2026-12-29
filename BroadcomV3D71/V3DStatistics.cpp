// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DStatistics.cpp
//  BroadcomV3D71
//

#include "V3DStatistics.h"
#include <string.h>

void
V3DStatistics::taken(uint64_t now)
{
    _lock.lock();
    _takenSince = now;
    _lock.unlock();
}

void
V3DStatistics::given(uint64_t now)
{
    _lock.lock();
    _busy += now > _takenSince ? now - _takenSince : 0; // a sample may have come in between, a moment later than `now`
    _takenSince = 0;
    _lock.unlock();
}

void
V3DStatistics::job(uint32_t binMicroseconds, uint32_t renderMicroseconds, bool failed)
{
    _lock.lock();
    _tiler += binMicroseconds;
    _renderer += renderMicroseconds;
    _numbers.jobs++;
    _numbers.failedJobs += failed;
    if (!failed) {
        const uint64_t took = static_cast<uint64_t>(binMicroseconds) + renderMicroseconds;
        _numbers.longestJob = took > _numbers.longestJob ? took : _numbers.longestJob;
        _numbers.over100ms += took > 100000;
        _numbers.over1s += took > 1000000;
    }
    _lock.unlock();
}

void
V3DStatistics::refused()
{
    _lock.lock();
    _numbers.refusedJobs++;
    _lock.unlock();
}

void
V3DStatistics::reset(uint64_t now, bool worked)
{
    _lock.lock();
    if (worked) {
        _numbers.resets++;
        _numbers.lastReset = now;
    } else {
        _numbers.failedResets++;
    }
    _lock.unlock();
}

uint64_t
V3DStatistics::lineUp()
{
    _lock.lock();
    const uint64_t jobs = _numbers.jobs;
    if (_numbers.lineUps++ == 0) {
        _numbers.lineUpJob = jobs;
    }
    _lock.unlock();
    return jobs;
}

void
V3DStatistics::lineText(unsigned i, const char *text)
{
    _lock.lock();
    strlcpy(_lineTexts[i], text, kLineText);
    _lock.unlock();
}

void
V3DStatistics::copyLineText(unsigned i, char text[kLineText])
{
    _lock.lock();
    strlcpy(text, _lineTexts[i], kLineText);
    _lock.unlock();
}

void
V3DStatistics::waited(uint32_t count, uint32_t watched, uint32_t lateMicroseconds, uint32_t flushes, uint32_t flushMicroseconds)
{
    _lock.lock();
    _numbers.waits += count;
    _numbers.watched += watched;
    _numbers.late += lateMicroseconds;
    _numbers.flushes += flushes;
    _numbers.flushMicroseconds += flushMicroseconds;
    _lock.unlock();
}

bool
V3DStatistics::sample(uint64_t now, Numbers *numbers)
{
    _lock.lock();
    const uint64_t passed = now - _sampled;
    const bool due = now > _sampled && passed >= kPeriod;
    if (due) {
        if (_takenSince != 0) { // a job that runs counts as far as it has come
            _busy += now > _takenSince ? now - _takenSince : 0;
            _takenSince = now;
        }
        // The halves of a job are counted when it is over, so one that began before the sample can come to more than the time.
        const auto percent = [passed](uint64_t microseconds) {
            return static_cast<uint32_t>(microseconds >= passed ? 100 : 100 * microseconds / passed);
        };
        _numbers.device = percent(_busy);
        _numbers.tiler = percent(_tiler);
        _numbers.renderer = percent(_renderer);
        _busy = _tiler = _renderer = 0;
        _sampled = now;
        *numbers = _numbers;
    }
    _lock.unlock();
    return due;
}
