// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DPlatform.cpp
//  BroadcomV3D71
//

#include "V3DPlatform.h"
#include "BroadcomV3D71Log.h"
#include <IOKit/IOLib.h>
#include <kern/clock.h>

uint64_t
v3dUptimeMicroseconds()
{
    uint64_t now, nanoseconds;
    clock_get_uptime(&now);
    absolutetime_to_nanoseconds(now, &nanoseconds);
    return nanoseconds / NSEC_PER_USEC;
}

void
v3dDelayMicroseconds(uint32_t microseconds)
{
    if (microseconds >= 1000) {
        IOSleep((microseconds + 999) / 1000);
    } else {
        IODelay(microseconds);
    }
}

void
v3dMemoryBarrier()
{
    __asm__ volatile ("dsb sy" ::: "memory");
}

void *
v3dAllocate(size_t bytes)
{
    return IOMallocZero(bytes);
}

void
v3dFree(void *memory, size_t bytes)
{
    IOFree(memory, bytes);
}

void
v3dError(const char *format, ...)
{
    char text[256];
    va_list arguments;
    va_start(arguments, format);
    vsnprintf(text, sizeof(text), format, arguments);
    va_end(arguments);
    PiError("%s", text);
}

void
v3dDetail(const char *format, ...)
{
    char text[256];
    va_list arguments;
    va_start(arguments, format);
    vsnprintf(text, sizeof(text), format, arguments);
    va_end(arguments);
    PiDetail("%s", text);
}

void
V3DWords::clear(uint32_t bytes) const
{
    bzero(const_cast<uint32_t *>(_base), bytes);
}

bool
V3DLock::allocate()
{
    _lock = IOLockAlloc();
    return _lock != nullptr;
}

void
V3DLock::destroy()
{
    if (_lock != nullptr) {
        IOLockFree(static_cast<IOLock *>(_lock));
        _lock = nullptr;
    }
}

void
V3DLock::lock()
{
    IOLockLock(static_cast<IOLock *>(_lock));
}

void
V3DLock::unlock()
{
    IOLockUnlock(static_cast<IOLock *>(_lock));
}
