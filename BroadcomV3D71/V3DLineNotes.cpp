// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DLineNotes.cpp
//  BroadcomV3D71
//

#include "V3DLineNotes.h"
#include "V3DGPU.h"
#if V3D_HOST_TESTS
#include <stdio.h>
#else
#include <libkern/libkern.h>
#endif

#pragma mark - The handler's part

void
V3DLineCalls::came(uint32_t status)
{
    const uint64_t now = v3dUptimeMicroseconds();
    __atomic_fetch_add(&_count, 1, __ATOMIC_RELAXED);
    if (status != 0) {
        __atomic_store_n(&_status, status, __ATOMIC_RELAXED);
        __atomic_store_n(&_statusTime, now, __ATOMIC_RELAXED);
        return;
    }
    const uint64_t last = __atomic_exchange_n(&_run.last, now, __ATOMIC_RELAXED), pause = now - last;
    if (last == 0 || pause >= kPause) {
        __atomic_store_n(&_run.first, now, __ATOMIC_RELAXED);
        __atomic_store_n(&_run.longestPause, 0, __ATOMIC_RELAXED);
        __atomic_store_n(&_run.count, 0, __ATOMIC_RELAXED);
    } else if (pause > __atomic_load_n(&_run.longestPause, __ATOMIC_RELAXED)) {
        __atomic_store_n(&_run.longestPause, static_cast<uint32_t>(pause), __ATOMIC_RELAXED);
    }
    const uint32_t count = __atomic_add_fetch(&_run.count, 1, __ATOMIC_RELAXED);
    if (count > longestRun()) {
        __atomic_store_n(&_longestRun, count, __ATOMIC_RELAXED);
    }
}

V3DLineCalls::Run
V3DLineCalls::run() const
{
    return { __atomic_load_n(&_run.first, __ATOMIC_RELAXED), __atomic_load_n(&_run.last, __ATOMIC_RELAXED),
             __atomic_load_n(&_run.count, __ATOMIC_RELAXED), __atomic_load_n(&_run.longestPause, __ATOMIC_RELAXED) };
}

#pragma mark - The GPU's part

namespace {

enum : uint32_t {
    kIntStatus = 0x50,
    kIntClear = 0x58,
    // Which of the core's interrupts are masked, on a 7.1.10. Whether the hub's can be read is not known, so it is not read: to read the
    // write-only register before it, 0x54, ends the machine.
    kIntMasks = 0x5c,
    kCT0Status = 0x100,
    kCT1Status = 0x104,
    kComputeStatus = 0x900,
    kMMUControl = 0x1200,
    kPowerStatus = 0,

    kAsking = 200,                             // microseconds that a line has to show that it is up
    kFirstWait = 500, kLongestWait = 8000,     // each twice as long as the one before: 15.5 ms
};

uint32_t
between(uint64_t from, uint64_t to)
{
    return to <= from ? 0 : to - from >= V3DLineNotes::kNever ? V3DLineNotes::kNever - 1 : static_cast<uint32_t>(to - from);
}

} // namespace

/// Whether the line of `notes` is up now, and that this was after `tried`
bool
V3DGPU::isUp(V3DLineNotes *notes, V3DLineNotes::End tried)
{
    const bool up = _askLine(_askContext, notes->line, kAsking);
    const uint32_t at = between(notes->run.first, v3dUptimeMicroseconds());
    if (up) {
        notes->upAt = at;
        notes->end = V3DLineNotes::kNothing;
    } else {
        notes->quietAt = at;
        notes->end = tried;
    }
    return up;
}

bool
V3DGPU::examineLine(V3DLineNotes *notes)
{
    const uint64_t began = v3dUptimeMicroseconds();
    V3DLineNotes &n = *notes;
    n = {};
    const V3DLineCalls::Run core = _calls[V3DLineNotes::kCore].run(), hub = _calls[V3DLineNotes::kHub].run();
    n.line = core.count >= hub.count ? V3DLineNotes::kCore : V3DLineNotes::kHub;
    n.run = n.line == V3DLineNotes::kCore ? core : hub;
    n.status = _calls[n.line].status();
    n.sinceStatus = n.status != 0 ? between(_calls[n.line].statusTime(), n.run.first) : V3DLineNotes::kNever;
    n.upAt = between(n.run.first, n.run.last);
    n.registers = { _c.core.read(kIntStatus), _readsMasks ? _c.core.read(kIntMasks) : 0, _c.hub.read(kIntStatus), _c.hub.read(kMMUControl),
                    _c.core.read(kCT0Status), _c.core.read(kCT1Status), _c.core.read(kComputeStatus), _c.sms.read(kPowerStatus) };
    if (_askLine == nullptr) {
        return false;
    }
    n.otherLineIsUp = _askLine(_askContext, n.line == V3DLineNotes::kCore ? V3DLineNotes::kHub : V3DLineNotes::kCore, kAsking);

    bool up = isUp(notes, V3DLineNotes::kBefore);
    for (uint32_t wait = kFirstWait; up && wait <= kLongestWait; wait *= 2) {
        v3dDelayMicroseconds(wait);
        up = isUp(notes, V3DLineNotes::kWaiting);
    }
    if (up) {
        look(); // nothing that a job has told is lost
        _c.core.write(kIntClear, ~0u);
        _c.hub.write(kIntClear, ~0u);
        up = isUp(notes, V3DLineNotes::kClearing);
    }
    if (up) {
        _c.hub.write(kMMUControl, _c.hub.read(kMMUControl));
        up = isUp(notes, V3DLineNotes::kLettingGo);
    }
    if (up) {
        silence();
        up = isUp(notes, V3DLineNotes::kMasking);
        unmask();
        if (!up) {
            n.comesBack = up = _askLine(_askContext, n.line, kAsking);
        }
    }
    n.took = between(began, v3dUptimeMicroseconds());
    return !up;
}

bool
V3DGPU::examineAgain(V3DLineNotes *notes, bool afterReset)
{
    if (_askLine == nullptr) {
        return true;
    }
    const V3DLineNotes::End before = notes->end;
    const bool up = isUp(notes, afterReset ? V3DLineNotes::kResetting : V3DLineNotes::kWaiting);
    if (before == V3DLineNotes::kMasking) { // it stays the best that is known
        notes->end = before;
    }
    return !up;
}

#pragma mark - What the GPU did before

void
V3DEvents::add(Kind kind, uint32_t result, uint64_t began, uint64_t ended)
{
    const Event event = { kind, result, began, ended };
    _events[_count++ % kEvents] = event;
    if (kind == kReset) {
        _reset = event;
    } else if (result == static_cast<uint32_t>(kIOReturnVMError)) {
        _fault = event;
    }
}

void
V3DEvents::tell(V3DLineNotes *notes) const
{
    const uint64_t first = notes->run.first;
    notes->kind = 0;
    notes->resetsAfter = 0;
    notes->sinceReset = _reset.kind != 0 && _reset.ended <= first ? between(_reset.ended, first) : V3DLineNotes::kNever;
    notes->sinceFault = _fault.kind != 0 && _fault.ended <= first ? between(_fault.ended, first) : V3DLineNotes::kNever;
    size_t length = 0;
    for (unsigned i = _count < kEvents ? _count : kEvents; i-- > 0;) { // from the oldest
        const Event &event = last(i);
        if (event.began > first) {
            notes->resetsAfter += event.kind == kReset;
            continue;
        }
        notes->kind = event.kind;
        notes->inside = first <= event.ended;
        notes->result = event.result;
        if (event.ended <= first) {
            notes->sinceReset = event.kind == kReset ? between(event.ended, first) : notes->sinceReset;
            notes->sinceFault = event.result == static_cast<uint32_t>(kIOReturnVMError) ? between(event.ended, first) : notes->sinceFault;
        }
        notes->before[length++] = event.kind;
        if (event.result != 0) {
            notes->before[length++] = '!';
        }
        notes->before[length++] = ' ';
    }
    notes->before[length > 0 ? length - 1 : 0] = 0;
}

#pragma mark - In words

const char *
V3DLineNotes::describe(End end)
{
    switch (end) {
    case kNotAsked: return "nobody could ask whether it is up";
    case kBefore: return "it went down by itself, before anybody looked";
    case kWaiting: return "it went down by itself";
    case kClearing: return "it went down when the status was cleared once more";
    case kLettingGo: return "it went down when the MMU let go of a fault";
    case kMasking: return "it went down when all was masked, so something holds it that the status does not show";
    case kResetting: return "it went down with a reset, and with nothing less";
    default: return "nothing takes it down, not even a reset";
    }
}

/// "never", or a number of microseconds
static const char *
time(uint32_t microseconds, char *buffer, size_t bytes)
{
    if (microseconds == V3DLineNotes::kNever) {
        snprintf(buffer, bytes, "never");
    } else {
        snprintf(buffer, bytes, "%u us", microseconds);
    }
    return buffer;
}

void
V3DLineNotes::print(unsigned text, char *buffer, size_t bytes) const
{
    char a[16], b[16], c[16];
    switch (text) {
    case 0:
        snprintf(buffer, bytes, "the %s's line, %u calls in %u us, longest pause %u us; it began %s %c (0x%x), after a reset %s, a fault %s, its own status 0x%x %s; before: %s",
                 line == kCore ? "core" : "hub", run.count, between(run.first, run.last), run.longestPause, inside ? "in" : "after", kind != 0 ? kind : '-',
                 result, time(sinceReset, a, sizeof(a)), time(sinceFault, b, sizeof(b)), status, time(sinceStatus, c, sizeof(c)), before);
        break;
    case 1:
        snprintf(buffer, bytes, "core status 0x%x, masked 0x%x, hub status 0x%x, MMU 0x%x, queues 0x%x 0x%x 0x%x, power 0x%x; the other line is %s; %u resets since",
                 registers.coreStatus, registers.coreMasks, registers.hubStatus, registers.mmu, registers.binner, registers.renderer, registers.compute,
                 registers.power, otherLineIsUp ? "up too" : "quiet", resetsAfter);
        break;
    default:
        snprintf(buffer, bytes, "%s%s: up at %u us, %s%u us, %u us of trying", describe(end), comesBack ? ", and back when unmasked" : "", upAt,
                 end == kNothing || end == kNotAsked ? "last asked: " : "quiet at ", end == kNothing || end == kNotAsked ? upAt : quietAt, took);
        break;
    }
}
