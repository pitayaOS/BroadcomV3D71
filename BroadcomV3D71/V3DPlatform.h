// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DPlatform.h
//  BroadcomV3D71
//
//  What the hardware code needs from the system around it. The kext has it in V3DPlatform.cpp, the tests on the Mac in tests/Model.cpp.
//

#pragma once

#include <stdint.h>
#include <stddef.h>
#include <IOKit/IOReturn.h>

uint64_t v3dUptimeMicroseconds();
/// From a millisecond up the thread sleeps: not for interrupt context.
void v3dDelayMicroseconds(uint32_t microseconds);
/// Everything written to memory before is there for the GPU after.
void v3dMemoryBarrier();

/// Zeros, or nullptr. It may wait for memory: not with a lock, and not for interrupt context.
void *v3dAllocate(size_t bytes);
void v3dFree(void *memory, size_t bytes);

/// A line in the kernel's log, in every build and on the serial port: something failed, or works again after that
void v3dError(const char *format, ...) __attribute__((format(printf, 1, 2)));
/// Likewise what is no error: a release build has none of it.
void v3dDetail(const char *format, ...) __attribute__((format(printf, 1, 2)));

/// Held for a moment only, and never while waiting for the GPU. A thread may sleep until it is free: not for interrupt context.
class V3DLock {
public:
    /// false: there is no memory for it
    bool allocate();
    /// Nobody holds it, or will.
    void destroy();
    void lock();
    void unlock();

private:
    void *_lock = nullptr;
};

/// 32-bit words at offsets in bytes: a block of registers, or memory that the CPU maps uncached.
class V3DWords {
public:
    V3DWords() = default;
    explicit V3DWords(volatile void *base) : _base(static_cast<volatile uint32_t *>(base)) {}

#if V3D_HOST_TESTS
    uint32_t read(uint32_t offset) const;
    void write(uint32_t offset, uint32_t value) const;
#else
    uint32_t read(uint32_t offset) const { return _base[offset / 4]; }
    void write(uint32_t offset, uint32_t value) const { _base[offset / 4] = value; }
#endif
    /// Zeros in the first `bytes`, which are whole words of memory
    void clear(uint32_t bytes) const;
    bool isValid() const { return _base != nullptr; }
    /// The same memory from `offset` on.
    V3DWords from(uint32_t offset) const { return V3DWords(_base + offset / 4); }

private:
    volatile uint32_t *_base = nullptr;
};

/// Polls until `done()` is true, for `limit` microseconds at most: without a pause at first, as the hardware is mostly quick, then once
/// a millisecond. By the clock and not by the number of polls, since one poll can take much longer than its pause.
template <typename Done>
bool
v3dPoll(uint32_t limit, Done done)
{
    const uint64_t start = v3dUptimeMicroseconds();
    while (!done()) {
        const uint64_t waited = v3dUptimeMicroseconds() - start;
        if (waited >= limit) {
            return done();
        }
        v3dDelayMicroseconds(waited < 100 ? 1 : 1000);
    }
    return true;
}
