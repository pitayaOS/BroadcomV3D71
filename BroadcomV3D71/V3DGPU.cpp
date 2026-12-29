// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DGPU.cpp
//  BroadcomV3D71
//

#include "V3DGPU.h"
#include "V3DFlush.h"
#include "V3DMemoryUnit.h"
#include "V3DTables.h"
#include "V3DPower.h"
#if V3D_HOST_TESTS
#include <stdio.h>
#else
#include <libkern/libkern.h>
#endif

namespace {

enum : uint32_t {
    // the same offsets in the hub and in a core
    kIntStatus = 0x50,
    kIntClear = 0x58,
    kIntMaskSet = 0x60,
    kIntMaskClear = 0x64,

    kCoreRenderDone = 1 << 0,
    kCoreBinDone = 1 << 1,
    // The binner is out of memory for its tile lists: it waits until it is given a piece more (PTB_BPOA and PTB_BPOS).
    // Unmasked only while a binner runs that can be given one.
    kCoreOutOfMemory = 1 << 2,
    kCoreComputeDone = 1 << 6,
    kCoreEvents = kCoreRenderDone | kCoreBinDone | kCoreComputeDone,
    // an address out of range, without a valid entry, or not writable
    kHubMMUFault = 1 << 3 | 1 << 4 | 1 << 5,
    // The copy unit is done. Unmasked only while it has a job.
    kHubCopyDone = 1 << 1,

    kSliceCaches = 0x24,
    kSliceCachesClear = 0x0f0f0f0f,
    kL2TControl = 0x30,
    kL2TFlush = 1 << 0,
    kL2TClean = 2 << 1,
    kTMUWriteCombinerFlush = 1 << 8,
    kL2TFlushStart = 0x34,
    kL2TFlushEnd = 0x38,

    // the control list executor: thread 0 is the binner's, thread 1 the renderer's
    kCT0Status = 0x100,
    kCT1Status = 0x104,
    // CTRUN in the VideoCore IV's manual (V3D_CT0CS): the thread runs. See learnQueues().
    kQueueRuns = 1 << 5,
    kCT0TileState = 0x15c,
    kTileStateEnable = 1 << 1,
    kCT0Start = 0x160,
    kCT1Start = 0x164,
    kCT0Position = 0x110, // where a thread is in its list: CTnCA in the VideoCore IV's manual, at the same places here
    kCT1Position = 0x114,
    kCT0End = 0x168,
    kCT1End = 0x16c,
    kCT0TileLists = 0x170,
    kCT0TileListsBytes = 0x174,
    kBinnerOverflowAddress = 0x308,
    kBinnerOverflowBytes = 0x30c,

    kComputeStatus = 0x900,
    kComputeConfig = 0x930,

    // in the hub: the copy unit (TFU). The names are Mesa's; writing ICFG starts it.
    kCopyStatus = 0x700, // CS
    kCopyICFG = 0x708,
    kCopyIIA = 0x70c,
    kCopyICA = 0x710,
    kCopyIIS = 0x714,
    kCopyIUA = 0x718,
    kCopyIOC = 0x71c,
    kCopyIOA = 0x720,
    kCopyIOS = 0x724,
    kCopyCoefficients = 0x728, // four

    // in the hub
    kMMUCControl = 0x1000,
    kMMUControl = 0x1200,
    // for write violations, invalid entries and addresses out of range: stop the access and interrupt
    kMMUFaults = 1 << 10 | 1 << 11 | 1 << 16 | 1 << 18 | 1 << 19 | 1 << 25 | 1 << 26,
    kMMUPageTable = 0x1204,
    kMMUIllegalAddress = 0x1230,
    kMMUViolationAddress = 0x1234,

    // In microseconds. Both are over at once, but not when processors keep the memory busy: two cores that read small blocks from all
    // over made a picture of 11 ms take 300, and three nearly 2 s.
    kCacheLimit = 1000000,
    kStopLimit = 100000, // from a job's interrupt until its list is at its end
    kLooks = 8,          // times that a job is looked at within its limit
};

constexpr uint32_t
statusRegister(V3DGPU::Queue queue)
{
    return queue == V3DGPU::kBinner ? kCT0Status : queue == V3DGPU::kRenderer ? kCT1Status : kComputeStatus;
}

/// The power controller's, which takes the command for a reset too: sms 0x000
constexpr uint32_t kPowerWord = 0;

} // namespace

V3DLastInterrupts v3dLastInterrupts;

void
V3DGPU::cameInReset()
{
    __atomic_fetch_add(&_strange.inReset, 1, __ATOMIC_RELAXED);
    __atomic_fetch_add(&v3dLastInterrupts.inReset, 1, __ATOMIC_RELAXED);
}

IOReturn
V3DGPU::initialize()
{
    if (_absent) {
        return kIOReturnOffline;
    }
    silence(); // first of all: handlers may be there already
    _c.core.write(kL2TFlushStart, 0);
    _c.core.write(kL2TFlushEnd, ~0u);
    const uint32_t changes = changesNow();
    _translates = false;
    const IOReturn result = v3dStartMemoryUnit(_c.hub, _c.pageTable, _c.scratch);
    if (result != kIOReturnSuccess) {
        return result;
    }
    _seenChanges = changes;
    _translates = true;
    _c.core.write(kIntClear, ~0u);
    _c.hub.write(kIntClear, ~0u);
    waitForHandlers(); // one that found the line stuck a moment ago
    __atomic_store_n(&_interrupts, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&_causeless, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&_stuck, false, __ATOMIC_SEQ_CST);
    __atomic_store_n(&_coreEvents, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&_hubEvents, 0, __ATOMIC_RELEASE);
    unmask();
    return kIOReturnSuccess;
}

/// After silence(): what may interrupt again.
void
V3DGPU::unmask()
{
    _c.core.write(kIntMaskClear, kCoreEvents);
    _c.hub.write(kIntMaskClear, kHubMMUFault);
}

IOReturn
V3DGPU::recover()
{
    if (_absent) {
        return kIOReturnOffline;
    }
    // An interrupt may come on another CPU at any moment: its handler keeps off the registers from here on, and one that is at them
    // already is waited for.
    __atomic_store_n(&_inReset, true, __ATOMIC_SEQ_CST);
    while (__atomic_load_n(&_handlers, __ATOMIC_SEQ_CST) != 0) {
        v3dDelayMicroseconds(1);
    }
    const Reset last = _reset;
    const uint32_t came = __atomic_load_n(&_strange.inReset, __ATOMIC_RELAXED);
    const uint64_t event = __atomic_load_n(&_eventTime, __ATOMIC_RELAXED);
    const bool answers = last.number == 0 || last.ended;
    _reset = { .number = last.number + 1, .before = _c.sms.read(kPowerWord), .core = answers ? _c.core.read(kIntStatus) : 0, .hub = answers ? _c.hub.read(kIntStatus) : 0 };
    const uint64_t since = v3dUptimeMicroseconds() - event;
    _reset.sinceInterrupt = event == 0 ? V3DLineNotes::kNever : since < V3DLineNotes::kNever ? static_cast<uint32_t>(since) : V3DLineNotes::kNever - 1;
    if (_c.rest != 0 && answers) {
        silence();
        _c.core.write(kIntClear, ~0u);
        _c.hub.write(kMMUControl, _c.hub.read(kMMUControl)); // as takeHub()
        _c.hub.write(kIntClear, ~0u);
        (void)_c.core.read(kIntStatus);
        (void)_c.hub.read(kIntStatus);
        v3dDelayMicroseconds(_c.rest);
        _reset.rested = _c.rest;
    }
    IOReturn result = v3dReset(_c.sms);
    _reset.after = _reset.atRest = _c.sms.read(kPowerWord);
    if (result != kIOReturnSuccess) {
        return result;
    }
    _reset.ended = true;
    // What a reset leaves standing, and whether it leaves it unmasked, is not known. So the handlers stay away until all is masked: one that
    // came before would find nothing of its own, and be called again and again, with this thread waiting for its processor.
    __atomic_fetch_or(&_strange.afterReset, _c.core.read(kIntStatus), __ATOMIC_RELAXED);
    silence();
    _c.core.write(kIntClear, ~0u);
    _c.hub.write(kIntClear, ~0u);
    (void)_c.core.read(kIntStatus);
    (void)_c.hub.read(kIntStatus);
    __atomic_store_n(&_inReset, false, __ATOMIC_SEQ_CST);
    // What was written to a bad address lies in the spare page, and whoever reads from one finds it there (measured on a V3D 7.1.7 and a 7.1.10): it would be another
    // program's. Each such access is told, and no job runs after one before this.
    for (uint32_t at = 0; _c.spare.isValid() && at < 4096; at += 4) {
        _c.spare.write(at, 0);
    }
    v3dMemoryBarrier();
    result = initialize();
    _reset.atRest = _c.sms.read(kPowerWord);
    const uint32_t now = __atomic_load_n(&_strange.inReset, __ATOMIC_RELAXED);
    _reset.interrupts = now >= came ? now - came : now; // (somebody may have taken the count meanwhile)
    tellReset(last);
    return result;
}

void
V3DGPU::Reset::print(char *buffer, size_t bytes) const
{
    char since[24] = "none";
    if (sinceInterrupt != V3DLineNotes::kNever) {
        snprintf(since, sizeof(since), "%u us before it", sinceInterrupt);
    }
    snprintf(buffer, bytes, "reset %u: sms 0x%08x before, 0x%08x after, 0x%08x at rest; status before it: core 0x%x, hub 0x%x; last interrupt: %s; %u came during it; rest %u us", number, before, after, atRest, core, hub,
             since, interrupts, rested);
}

/// Each of the first ones, and of the others those at which the top bit comes or goes, with the one before: a test makes thousands
void
V3DGPU::tellReset(const Reset &last) const
{
    constexpr uint32_t kFirst = 16;
    const bool stood = (last.atRest & Reset::kTopBit) != 0, stands = (_reset.atRest & Reset::kTopBit) != 0;
    const bool told = _reset.number <= kFirst || stood != stands;
    char text[240];
    if (stood != stands && last.number > kFirst) {
        last.print(text, sizeof(text));
        v3dDetail("%s", text);
    }
    if (told) {
        _reset.print(text, sizeof(text));
        v3dDetail("%s", text);
    }
    if (stood != stands) {
        v3dError("the top bit of sms 0x000 %s at reset %u", stands ? "came" : "went", _reset.number);
    }
}

V3DGPU::MemoryUnit
V3DGPU::memoryUnit() const
{
    return { _c.hub.read(kMMUCControl), _c.hub.read(kMMUControl), _c.hub.read(kMMUPageTable), _c.hub.read(kMMUIllegalAddress) };
}

V3DGPU::Signs
V3DGPU::forgetAndLook()
{
    Signs signs;
    _c.hub.write(kMMUCControl, _c.hub.read(kMMUCControl) | 1 << 1);
    for (uint32_t &word : signs.words) {
        word = _c.hub.read(kMMUCControl);
    }
    v3dDelayMicroseconds(100);
    _c.hub.write(kMMUControl, _c.hub.read(kMMUControl) | 1 << 2);
    for (uint32_t &word : signs.control) {
        word = _c.hub.read(kMMUControl);
    }
    v3dDelayMicroseconds(100);
    return signs;
}

IOReturn
V3DGPU::resetAndWatch(ResetNotes *notes)
{
    constexpr uint32_t kResetWord = 0x000, kPowerWord = 0x400, kLooksFor = 3000, kLooksAtOnce = 1000;
    *notes = {};
    __atomic_store_n(&_inReset, true, __ATOMIC_SEQ_CST); // the handlers keep off, as in recover()
    while (__atomic_load_n(&_handlers, __ATOMIC_SEQ_CST) != 0) {
        v3dDelayMicroseconds(1);
    }
    notes->states[0] = { 0, _c.sms.read(kResetWord), _c.sms.read(kPowerWord) };
    notes->count = 1;
    const uint64_t began = v3dUptimeMicroseconds();
    _c.sms.write(kResetWord, 1 << 2);
    for (uint32_t looks = 0; notes->microseconds < kLooksFor; looks++) {
        const uint32_t reset = _c.sms.read(kResetWord), power = _c.sms.read(kPowerWord);
        notes->microseconds = static_cast<uint32_t>(v3dUptimeMicroseconds() - began);
        const ResetNotes::State &last = notes->states[notes->count - 1];
        if ((reset != last.reset || power != last.power) && notes->count < ResetNotes::kMost) {
            notes->states[notes->count++] = { notes->microseconds, reset, power };
        }
        if (looks >= kLooksAtOnce) { // the first without a pause: a state may be short
            v3dDelayMicroseconds(1);
        }
    }
    const IOReturn result = v3dReset(_c.sms); // which knows when the hub may be read
    if (result == kIOReturnSuccess) {
        notes->unit = memoryUnit();
    }
    return result;
}

void
V3DGPU::silence()
{
    if (_absent) {
        return;
    }
    _c.core.write(kIntMaskSet, ~0u);
    _c.hub.write(kIntMaskSet, ~0u);
}

/// false: the registers are not to be touched. Else leaveHandler() must follow.
bool
V3DGPU::enterHandler()
{
    __atomic_fetch_add(&_handlers, 1, __ATOMIC_SEQ_CST);
    if (!isInReset() && !_absent) {
        return true;
    }
    leaveHandler();
    return false;
}

void
V3DGPU::leaveHandler()
{
    v3dMemoryBarrier(); // what was written to the registers has arrived
    __atomic_fetch_sub(&_handlers, 1, __ATOMIC_SEQ_CST);
}

/// A job is about to start, or gets the memory that it asked for: it may tell a few interrupts. Not as many as it likes, or many short jobs
/// would hide a line that never goes quiet.
void
V3DGPU::expectInterrupts()
{
    uint32_t *const counts[] = { &_interrupts, &_causeless };
    for (uint32_t *count : counts) {
        uint32_t before = __atomic_load_n(count, __ATOMIC_RELAXED);
        while (!__atomic_compare_exchange_n(count, &before, before > kInterruptsOfAJob ? before - kInterruptsOfAJob : 0, true, __ATOMIC_RELAXED,
                                            __ATOMIC_RELAXED)) {
        }
    }
}

/// In a handler that found something: false if this one is too many. Then all is masked, and the line is the caller's to turn off (isStuck()).
bool
V3DGPU::mayGoOn(const V3DWords &block)
{
    const uint32_t count = __atomic_add_fetch(&_interrupts, 1, __ATOMIC_RELAXED);
    __atomic_store_n(&v3dLastInterrupts.count, count, __ATOMIC_RELAXED);
    if (count < _c.mostInterrupts) {
        return true;
    }
    if (!isStuck()) {
        __atomic_store_n(&_strange.stuckWith, block.read(kIntStatus), __ATOMIC_RELAXED);
        silence();
        __atomic_store_n(&_eventTime, v3dUptimeMicroseconds(), __ATOMIC_RELAXED);
        __atomic_store_n(&_stuck, true, __ATOMIC_SEQ_CST);
    }
    return false;
}

/// In a handler that found nothing of its own: whatever else holds the line is cleared and masked for good. It is told after the next job.
void
V3DGPU::quiet(const V3DWords &block, uint32_t status, uint32_t *seen)
{
    if (status != 0) {
        block.write(kIntMaskSet, status);
        block.write(kIntClear, status);
        __atomic_fetch_or(seen, status, __ATOMIC_RELAXED);
    }
}

/// In a handler that found nothing at all in the status
void
V3DGPU::cameForNothing()
{
    const uint32_t count = __atomic_add_fetch(&_causeless, 1, __ATOMIC_RELAXED);
    __atomic_store_n(&v3dLastInterrupts.count, count, __ATOMIC_RELAXED);
    if (count >= _c.mostInterrupts) {
        __atomic_store_n(&_looks, true, __ATOMIC_SEQ_CST);
    }
}

/// What the core's status, `all`, tells is taken from it. false: nothing of ours
bool
V3DGPU::takeCore(uint32_t all)
{
    const uint32_t status = all & (kCoreEvents | kCoreOutOfMemory);
    if (status == 0) {
        quiet(_c.core, all, &_strange.core);
        return false;
    }
    if (status & kCoreOutOfMemory) {
        // it stays until the binner is given memory: quiet until then, which bin() does
        _c.core.write(kIntMaskSet, kCoreOutOfMemory);
    }
    _c.core.write(kIntClear, status); // before the renderer starts, which may be through at once
    const Stage now = stage();
    // the renderer's end is none of this drawing's before it was started
    const uint32_t events = now == kSeparate || now == kDrawing ? status : status & ~kCoreRenderDone;
    __atomic_store_n(&_eventTime, v3dUptimeMicroseconds(), __ATOMIC_RELAXED);
    __atomic_fetch_or(&_coreEvents, events, __ATOMIC_SEQ_CST); // for watch(), and before step(): see letRendererGo()
    if ((status & kCoreBinDone) != 0 && step(kSorting, kStarting)) {
        startRenderer();
    }
    return true;
}

/// true: it was at `from`, and nobody else has done this.
bool
V3DGPU::step(Stage from, Stage to)
{
    return __atomic_compare_exchange_n(&_stage, &from, to, false, __ATOMIC_SEQ_CST, __ATOMIC_ACQUIRE);
}

/// The binner is through, and whoever is here has made the stage kStarting: a handler, or the thread. The caches forget what they have read,
/// then the list's start and its end, which starts it: as run() and render() do it, and as Mesa's simulator does it once the binner's count of
/// pictures has gone up (src/broadcom/simulator/v3dx_simulator.c: v3d_invalidate_caches(), V3D_CLE_0_CT1QBA, V3D_CLE_0_CT1QEA). The page table
/// may have changed since the binner began, but not where this job has its memory. After a fault nothing is started: _hubEvents ends the wait.
void
V3DGPU::startRenderer()
{
    // in this order: takeHub() writes the one before it clears the other
    if ((_c.hub.read(kIntStatus) & kHubMMUFault) != 0) {
        return;
    }
    v3dMemoryBarrier();
    if (hasFaulted()) {
        return;
    }
    if (_c.overflow != nullptr) {
        _c.core.write(kIntMaskSet, kCoreOutOfMemory);
    }
    _c.core.write(kL2TControl, kL2TFlush);
    _c.core.write(kSliceCaches, kSliceCachesClear);
    _c.core.write(kIntClear, kCoreRenderDone);
    __atomic_store_n(&_renderBegan, v3dUptimeMicroseconds(), __ATOMIC_RELAXED);
    __atomic_store_n(&_stage, kDrawing, __ATOMIC_SEQ_CST);
    _c.core.write(kCT1Start, _renderStart);
    v3dMemoryBarrier(); // the stage too is there before the GPU has the list: another processor may take the end, and one that comes too early is thrown away
    _c.core.write(kCT1End, _renderEnd); // starts it
}

/// For the thread: from now on nobody starts the renderer. false: the binner was through before, and the renderer runs if there was no fault.
bool
V3DGPU::holdRenderer()
{
    if (step(kSorting, kHeld)) {
        return true;
    }
    waitForHandlers(); // one may be starting it
    return false;
}

/// After holdRenderer(). A handler writes the event and then looks at the stage, and this the other way round: so one of the two starts the
/// renderer if the binner came to its end meanwhile.
void
V3DGPU::letRendererGo()
{
    __atomic_store_n(&_stage, kSorting, __ATOMIC_SEQ_CST);
    if ((__atomic_load_n(&_coreEvents, __ATOMIC_SEQ_CST) & kCoreBinDone) != 0 && step(kSorting, kStarting)) {
        startRenderer();
    }
}

/// Likewise the hub's. A GPU that has faulted stays silent until recover(): a job can fault without end.
bool
V3DGPU::takeHub(uint32_t all)
{
    const uint32_t status = all & kHubMMUFault;
    const bool copied = (all & kHubCopyDone) != 0 && __atomic_load_n(&_copies, __ATOMIC_SEQ_CST);
    if (copied) {
        _c.hub.write(kIntClear, kHubCopyDone);
        __atomic_store_n(&_eventTime, v3dUptimeMicroseconds(), __ATOMIC_RELAXED);
        __atomic_fetch_or(&_coreEvents, static_cast<uint32_t>(kCopyDone), __ATOMIC_SEQ_CST);
    }
    if (status == 0) {
        if (!copied) {
            quiet(_c.hub, all, &_strange.hub);
        }
        return copied;
    }
    _c.hub.write(kIntMaskSet, kHubMMUFault);
    _c.hub.write(kMMUControl, _c.hub.read(kMMUControl)); // lets go of the latched fault
    __atomic_store_n(&_eventTime, v3dUptimeMicroseconds(), __ATOMIC_RELAXED);
    __atomic_fetch_or(&_hubEvents, status, __ATOMIC_SEQ_CST);
    v3dMemoryBarrier(); // startRenderer(), on another processor, finds one or the other
    _c.hub.write(kIntClear, status);
    return true;
}

bool
V3DGPU::handleCoreInterrupt()
{
    if (!enterHandler()) {
        return false;
    }
    const uint32_t all = _c.core.read(kIntStatus);
    __atomic_store_n(&v3dLastInterrupts.core, all, __ATOMIC_RELAXED);
    _calls[V3DLineNotes::kCore].came(all);
    bool ours = false;
    if (all == 0) {
        cameForNothing();
    } else if (!mayGoOn(_c.core)) {
        ours = true;
    } else if (!ignoresInterrupts()) {
        ours = takeCore(all);
    }
    leaveHandler();
    return ours;
}

bool
V3DGPU::handleHubInterrupt()
{
    if (!enterHandler()) {
        return false;
    }
    const uint32_t all = _c.hub.read(kIntStatus);
    __atomic_store_n(&v3dLastInterrupts.hub, all, __ATOMIC_RELAXED);
    _calls[V3DLineNotes::kHub].came(all);
    bool ours = false;
    if (all == 0) {
        cameForNothing();
    } else if (!mayGoOn(_c.hub)) {
        ours = true;
    } else {
        ours = takeHub(all);
    }
    leaveHandler();
    return ours;
}

uint32_t
V3DGPU::look()
{
    if (!enterHandler()) {
        return 0;
    }
    const uint32_t core = _c.core.read(kIntStatus), hub = _c.hub.read(kIntStatus);
    if ((core & (kCoreEvents | kCoreOutOfMemory)) != 0) {
        takeCore(core);
    }
    const bool copied = (hub & kHubCopyDone) != 0 && __atomic_load_n(&_copies, __ATOMIC_SEQ_CST);
    if ((hub & kHubMMUFault) != 0 || copied) {
        takeHub(hub);
    }
    leaveHandler();
    return (core & (kCoreEvents | kCoreOutOfMemory)) | (copied ? static_cast<uint32_t>(kCopyDone) : 0);
}

void
V3DGPU::listenAgain()
{
    __atomic_store_n(&_causeless, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&_looks, false, __ATOMIC_SEQ_CST);
}

bool
V3DGPU::isFinished(uint32_t done) const
{
    return hasFaulted() || (__atomic_load_n(&_coreEvents, __ATOMIC_ACQUIRE) & done) != 0;
}

/// _watched and the events are written and read in one order that all see. So either the handler sees that nobody watches any more, or
/// this sees what the handler wrote.
bool
V3DGPU::watch(uint32_t done, uint32_t limit)
{
    __atomic_store_n(&_watched, true, __ATOMIC_SEQ_CST);
    const uint64_t began = v3dUptimeMicroseconds();
    while (!isFinished(done) && v3dUptimeMicroseconds() - began < limit) {
        if (looksItself()) {
            look();
        }
        __builtin_arm_yield();
    }
    __atomic_store_n(&_watched, false, __ATOMIC_SEQ_CST);
    const bool finished = __atomic_load_n(&_hubEvents, __ATOMIC_SEQ_CST) != 0 || isStuck() || (__atomic_load_n(&_coreEvents, __ATOMIC_SEQ_CST) & done) != 0;
    _waits.watched += finished;
    return finished;
}

void
V3DGPU::wait(uint32_t done, uint32_t limit)
{
    __atomic_store_n(&_awaited, done, __ATOMIC_SEQ_CST); // before the thread looks for the events: hasToWake()
    _c.wait(_c.waitContext, done, limit);
    if (isFinished(done)) {
        _waits.count++;
        const uint64_t event = __atomic_load_n(&_eventTime, __ATOMIC_RELAXED), now = v3dUptimeMicroseconds();
        _waits.lateMicroseconds += now > event ? static_cast<uint32_t>(now - event) : 0; // another interrupt may have come just now
    }
}

/// Where the queue is in its list, for comparing only. 0 for a compute job, which is one dispatch: how far that is no register is known to tell.
uint32_t
V3DGPU::position(Queue queue) const
{
    return queue < kListQueues ? _c.core.read(queue == kBinner ? kCT0Position : kCT1Position) : 0;
}

/// Waits for `done` as long as the job moves on, but not past kMostLimits times `limit` after `began`, when it was started. It is given up
/// when it has stood at one place of its list for `limit`. A slow job is no job that hangs: memory that others keep busy makes any job slow.
/// The binner of a drawing (draw()) is followed to the renderer, which was started without this thread: it has the same times for itself, from
/// its own start on, and only its end counts then.
void
V3DGPU::waitWhileItMoves(uint32_t done, Queue queue, uint32_t limit, uint64_t began)
{
    uint64_t most = began + static_cast<uint64_t>(kMostLimits) * limit;
    uint32_t place = position(queue);
    uint64_t now = v3dUptimeMicroseconds(), moved = now;
    for (;;) {
        if (queue == kBinner && stage() == kDrawing) {
            queue = kRenderer;
            done = kCoreRenderDone;
            moved = __atomic_load_n(&_renderBegan, __ATOMIC_RELAXED);
            most = moved + static_cast<uint64_t>(kMostLimits) * limit;
            place = position(queue);
        }
        const uint64_t ends = moved + limit < most ? moved + limit : most;
        if (now >= ends) {
            return;
        }
        const uint64_t left = ends - now, look = limit / kLooks + 1;
        wait(done, static_cast<uint32_t>(left < look ? left : look));
        if (isFinished(done)) {
            return;
        }
        now = v3dUptimeMicroseconds();
        const uint32_t next = position(queue);
        if (next != place) {
            place = next;
            moved = now;
        }
    }
}

V3DGPU::Strange
V3DGPU::takeStrange()
{
    Strange taken;
    taken.core = __atomic_exchange_n(&_strange.core, 0, __ATOMIC_RELAXED);
    taken.hub = __atomic_exchange_n(&_strange.hub, 0, __ATOMIC_RELAXED);
    taken.stuckWith = __atomic_exchange_n(&_strange.stuckWith, 0, __ATOMIC_RELAXED);
    taken.afterReset = __atomic_exchange_n(&_strange.afterReset, 0, __ATOMIC_RELAXED);
    taken.inReset = __atomic_exchange_n(&_strange.inReset, 0, __ATOMIC_RELAXED);
    return taken;
}

V3DGPU::Waits
V3DGPU::takeWaits()
{
    const Waits waits = _waits;
    _waits = {};
    return waits;
}

IOReturn
V3DGPU::tellFault()
{
    if (isStuck() && __atomic_load_n(&_hubEvents, __ATOMIC_ACQUIRE) == 0) {
        _failure.coreStatus = __atomic_load_n(&_strange.stuckWith, __ATOMIC_RELAXED);
        return kIOReturnDeviceError;
    }
    _failure.address = static_cast<uint64_t>(_c.hub.read(kMMUViolationAddress)) << 4; // 32 bits for an address of 36
    return kIOReturnVMError;
}

IOReturn
V3DGPU::tellTimeout(Queue queue)
{
    _failure.coreStatus = _c.core.read(kIntStatus);
    if (queue == kBinner && stage() != kDrawing) { // it asks for memory, and there is none to give: look() may have taken that from the status
        _failure.coreStatus |= __atomic_load_n(&_coreEvents, __ATOMIC_ACQUIRE) & kCoreOutOfMemory;
    }
    // (the handler may just have taken the hub's bit: it notes the end after that, so its note is looked at last)
    if (queue == kCopy && ((_c.hub.read(kIntStatus) & kHubCopyDone) != 0 || (__atomic_load_n(&_coreEvents, __ATOMIC_ACQUIRE) & kCopyDone) != 0)) {
        _failure.coreStatus |= kCopyDone;
    }
    _failure.queueStatus = queue == kCopy ? _c.hub.read(kCopyStatus) : _c.core.read(statusRegister(queue == kBinner && stage() == kDrawing ? kRenderer : queue));
    return kIOReturnTimeout;
}

/// The job has ended, or its time is over. In the second case: is the job over, too, and nobody was told? Whether it has ended, or faulted. A binner of a drawing that is found so has started its
/// renderer, which gets the time that it has. Once that runs its end alone counts: the binner's question for memory stands in the status until it is answered, and nobody answers it any more.
bool
V3DGPU::askIfOver(uint32_t done, Queue queue, uint32_t limit)
{
    for (;;) {
        const bool drew = stage() == kDrawing;
        if (drew && !isFinished(kCoreRenderDone)) { // since the wait, perhaps. It returns at once if the renderer's time is over
            waitWhileItMoves(done, queue, limit, _began);
        }
        if (isFinished(drew ? kCoreRenderDone : done)) {
            return true;
        }
        const uint32_t found = _asksAtTheEnd ? look() : 0;
        waitForHandlers(); // one may be starting the renderer
        if (hasFaulted()) {
            return true;
        }
        if (!drew && stage() == kDrawing) {
            _lostEnds += (found & kCoreBinDone) != 0;
            _askedSorting |= (found & kCoreBinDone) != 0;
            continue;
        }
        if (!isFinished(drew ? kCoreRenderDone : done)) {
            // Given up. From here on nobody starts the renderer of a drawing, unless a handler has just done it: then it gets its time
            if (!drew && stage() != kSeparate && !holdRenderer() && stage() == kDrawing) {
                continue;
            }
            return false;
        }
        if ((found & (drew ? kCoreRenderDone : done)) != 0) { // else a handler was here just now
            _lostEnds++;
            (stage() == kSorting ? _askedSorting : _askedEnd) = true;
        }
        return true;
    }
}

/// The microseconds from the start of the job to its end, or 0: not known
uint32_t
V3DGPU::taken() const
{
    return _askedSorting || _askedEnd ? 0 : static_cast<uint32_t>(__atomic_load_n(&_eventTime, __ATOMIC_RELAXED) - _began);
}

/// Starts a job and waits for its interrupt, `done`.
template <typename Start>
IOReturn
V3DGPU::run(uint32_t done, Queue queue, uint32_t limit, uint32_t *microseconds, Start start)
{
    _failure = {};
    if (hasFaulted()) { // since the last look: the GPU tells no other fault until it is reset
        return tellFault();
    }
    // Only if a table has changed: a job that finds the last one's translations saves the way to memory for them too.
    if (!followTables()) {
        return kIOReturnNotResponding;
    }
    _c.core.write(kL2TControl, kL2TFlush);
    _c.core.write(kSliceCaches, kSliceCachesClear);
    // A job before may have told more than one end, and the handler not have come yet: it finds nothing now, or is through
    _c.core.write(kIntClear, kCoreEvents);
    (void)_c.core.read(kIntStatus);
    waitForHandlers();
    expectInterrupts();
    __atomic_store_n(&_coreEvents, 0, __ATOMIC_RELAXED);
    v3dMemoryBarrier();

    _askedSorting = _askedEnd = false;
    _began = v3dUptimeMicroseconds();
    start();
    if (_learns && queue < kListQueues) {
        for (int i = 0; i < 20 && (_queues[queue].during & kQueueRuns) == 0 && !isFinished(done); i++) {
            _queues[queue].during |= _c.core.read(statusRegister(queue));
        }
    }
    waitWhileItMoves(done, queue, limit, _began);
    const bool ended = askIfOver(done, queue, limit);
    if (hasFaulted()) {
        return tellFault();
    }
    if (!ended) {
        return tellTimeout(queue);
    }
    *microseconds = taken();
    return kIOReturnSuccess;
}

void
V3DGPU::learnQueues(bool learns)
{
    _learns = learns;
    for (QueueStatus &queue : _queues) {
        if (learns) {
            queue = {};
        } else {
            queue.isChecked = (queue.during & kQueueRuns) != 0 && (queue.after & kQueueRuns) == 0;
        }
    }
}

/// After a job's interrupt. A list may have more in it after the command that raised it, and memory of the program must not go back to
/// the system while the GPU still works on it.
bool
V3DGPU::hasStopped(Queue queue)
{
    if (queue >= kListQueues) {
        return true; // a compute job is one dispatch and not a list, and so is a copy: when it is done there is nothing to go on with
    }
    QueueStatus &status = _queues[queue];
    if (!_learns && !status.isChecked) {
        return true;
    }
    const uint64_t began = v3dUptimeMicroseconds();
    const bool stopped = v3dPoll(kStopLimit, [&] {
        status.after = _c.core.read(statusRegister(queue));
        return (status.after & kQueueRuns) == 0;
    });
    status.microseconds = static_cast<uint32_t>(v3dUptimeMicroseconds() - began);
    return stopped || !status.isChecked;
}

/// Until every interrupt handler that is at the registers now is through
void
V3DGPU::waitForHandlers()
{
    v3dMemoryBarrier();
    while (__atomic_load_n(&_handlers, __ATOMIC_SEQ_CST) != 0) {
        v3dDelayMicroseconds(1);
    }
}

/// After a job that went well so far: its queue must stand still, and what it wrote must go to memory. That goes through the MMU, which
/// may find a bad address only now.
IOReturn
V3DGPU::finish(IOReturn result, Queue queue)
{
    if (result != kIOReturnSuccess) {
        return result;
    }
    if (!hasStopped(queue)) {
        return tellTimeout(queue);
    }
    // What the binner's programs wrote is brought to memory after the renderer.
    if (queue != kBinner && !cleanCaches()) {
        return kIOReturnNotResponding;
    }
    return tellLateFault();
}

/// After the caches were cleaned. A fault is in the hub's status until the handler has taken it from there, and in _hubEvents once the handler is through.
IOReturn
V3DGPU::tellLateFault()
{
    const bool faulted = (_c.hub.read(kIntStatus) & kHubMMUFault) != 0;
    waitForHandlers();
    return faulted || hasFaulted() ? tellFault() : kIOReturnSuccess;
}

/// The words of the queue's registers are as Mesa's v3d_launch_grid makes them for V3D 7.1.6 and later: before, the number of batches
/// was one less.
IOReturn
V3DGPU::compute(const V3DComputeJob &job, uint32_t limit, uint32_t *microseconds)
{
    constexpr uint32_t kOne = 1 << 16; // the count, above the first group's number
    constexpr uint32_t kLanes = 16, kGroupsPerSupergroup = 1 << 8, kSingleSegment = 1 << 1, kFourThreads = 1 << 0;
    const uint32_t config[8] = {
        job.groups << 16,
        kOne,
        kOne,
        kGroupsPerSupergroup | kLanes,
        job.groups,
        job.code | (job.singleSegment ? kSingleSegment : 0) | (job.threads == 4 ? kFourThreads : 0),
        job.uniforms,
        0,
    };
    const IOReturn result = run(kCoreComputeDone, kCompute, limit, microseconds, [&] {
        for (int i = 7; i >= 0; i--) { // register 0 last: it starts the job
            _c.core.write(kComputeConfig + 4 * static_cast<uint32_t>(i), config[i]);
        }
    });
    return finish(result, kCompute);
}

IOReturn
V3DGPU::compute(const uint32_t config[7], uint32_t limit, uint32_t *microseconds)
{
    const IOReturn result = run(kCoreComputeDone, kCompute, limit, microseconds, [&] {
        _c.core.write(kComputeConfig + 4 * 7, 0);
        for (int i = 6; i >= 0; i--) { // register 0 last: it starts the job
            _c.core.write(kComputeConfig + 4 * static_cast<uint32_t>(i), config[i]);
        }
    });
    return finish(result, kCompute);
}

/// In the order of Mesa's simulator (src/broadcom/simulator/v3dx_simulator.c, MIT)
IOReturn
V3DGPU::copy(const V3DCopy::Words &words, uint32_t limit, uint32_t *microseconds)
{
    if (!_hasCopied) {
        _copyAtRest = _c.hub.read(kCopyStatus);
        _hasCopied = true;
    }
    const IOReturn result = run(kCopyDone, kCopy, limit, microseconds, [&] {
        _c.hub.write(kIntClear, kHubCopyDone);
        __atomic_store_n(&_copies, true, __ATOMIC_SEQ_CST);
        _c.hub.write(kIntMaskClear, kHubCopyDone);
        _c.hub.write(kCopyIIA, words.iia);
        _c.hub.write(kCopyIIS, words.iis);
        _c.hub.write(kCopyICA, 0);
        _c.hub.write(kCopyIUA, 0);
        _c.hub.write(kCopyIOA, words.ioa);
        _c.hub.write(kCopyIOC, words.ioc);
        _c.hub.write(kCopyIOS, words.ios);
        for (uint32_t i = 0; i < 4; i++) {
            _c.hub.write(kCopyCoefficients + 4 * i, 0);
        }
        v3dMemoryBarrier();
        _c.hub.write(kCopyICFG, words.icfg);
    });
    __atomic_store_n(&_copies, false, __ATOMIC_SEQ_CST);
    _c.hub.write(kIntMaskSet, kHubCopyDone);
    return finish(result, kCopy);
}

bool
V3DGPU::copyRests(uint32_t *status) const
{
    *status = _c.hub.read(kCopyStatus);
    return *status == _copyAtRest && (_c.hub.read(kIntStatus) & (kHubCopyDone | kHubMMUFault)) == 0 && !hasFaulted();
}

/// Runs the binner, and gives it memory when it asks. If it `draws`, the renderer after it as well: see draw().
IOReturn
V3DGPU::sort(const V3DBinJob &job, uint32_t limit, uint32_t *microseconds, bool draws)
{
    _overflows = 0;
    const bool feeds = _c.overflow != nullptr;
    const uint32_t end = draws ? kCoreRenderDone : kCoreBinDone;
    IOReturn result = run(end | (feeds ? kCoreOutOfMemory : 0), kBinner, limit, microseconds, [&] {
        _c.core.write(kBinnerOverflowBytes, 0);
        if (feeds) { // not before run() has thrown away old events: a binner before may have asked and ended without an answer
            _c.core.write(kIntClear, kCoreOutOfMemory);
            _c.core.write(kIntMaskClear, kCoreOutOfMemory);
        }
        _c.core.write(kCT0TileLists, job.tileLists);
        _c.core.write(kCT0TileListsBytes, job.tileListsBytes);
        _c.core.write(kCT0TileState, job.tileState | kTileStateEnable);
        _c.core.write(kCT0Start, job.start);
        if (draws) { // nor this: a late end of a binner before would start the renderer
            __atomic_store_n(&_stage, kSorting, __ATOMIC_SEQ_CST);
            v3dMemoryBarrier(); // before the list runs: a handler on another processor that saw the stage before would start nothing
        }
        _c.core.write(kCT0End, job.end); // starts it
    });
    // While the binner asks for memory and there is some, a piece more, and the wait goes on: asking is moving on
    while (result == kIOReturnSuccess && feeds && (__atomic_load_n(&_coreEvents, __ATOMIC_ACQUIRE) & end) == 0) {
        if (draws && !holdRenderer()) { // it came to its end without an answer
            __atomic_fetch_and(&_coreEvents, ~kCoreOutOfMemory, __ATOMIC_RELEASE);
        } else {
            result = feed();
            if (result != kIOReturnSuccess) {
                return result;
            }
        }
        waitWhileItMoves(end | kCoreOutOfMemory, kBinner, limit, _began);
        const bool ended = askIfOver(end | kCoreOutOfMemory, kBinner, limit);
        if (hasFaulted()) {
            return tellFault();
        }
        if (!ended) {
            return tellTimeout(kBinner);
        }
        *microseconds = taken();
    }
    return result;
}

/// The binner stands still and asks for memory. In draw() after holdRenderer(), and the renderer may be started again after this.
IOReturn
V3DGPU::feed()
{
    uint32_t address = 0, bytes = 0;
    if (_overflows >= kMostOverflows || !_c.overflow(_c.overflowContext, _overflows, &address, &bytes)) {
        _failure.coreStatus = _c.core.read(kIntStatus) | kBinnerFull;
        _failure.queueStatus = _c.core.read(kCT0Status);
        _c.core.write(kIntMaskSet, kCoreOutOfMemory);
        return kIOReturnNoSpace;
    }
    _overflows++;
    // It may have been another program's a moment ago. The binner stands still, and nothing else runs.
    if (!flushTranslations()) {
        _c.core.write(kIntMaskSet, kCoreOutOfMemory);
        return kIOReturnNotResponding;
    }
    // the interrupt is cleared and listened to before the memory is given: the binner may ask again at once
    expectInterrupts();
    __atomic_fetch_and(&_coreEvents, ~kCoreOutOfMemory, __ATOMIC_RELEASE);
    _c.core.write(kIntClear, kCoreOutOfMemory);
    _c.core.write(kIntMaskClear, kCoreOutOfMemory);
    if (stage() == kHeld) {
        letRendererGo();
        if (stage() != kSorting) {
            return kIOReturnSuccess; // the binner is through without it
        }
    }
    _c.core.write(kBinnerOverflowAddress, address);
    _c.core.write(kBinnerOverflowBytes, bytes);
    return kIOReturnSuccess;
}

IOReturn
V3DGPU::bin(const V3DBinJob &job, uint32_t limit, uint32_t *microseconds)
{
    const IOReturn result = sort(job, limit, microseconds, false);
    if (_c.overflow != nullptr) {
        _c.core.write(kIntMaskSet, kCoreOutOfMemory);
    }
    return finish(result, kBinner);
}

IOReturn
V3DGPU::draw(const V3DBinJob &job, uint32_t start, uint32_t end, uint32_t limit, bool *renders, uint32_t *binMicroseconds, uint32_t *renderMicroseconds)
{
    _renderStart = start;
    _renderEnd = end;
    __atomic_store_n(&_stage, kHeld, __ATOMIC_SEQ_CST); // sort() lets it go with the binner's start
    uint32_t both;
    IOReturn result = sort(job, limit, &both, true);
    holdRenderer(); // after a failure it might be started still
    *renders = stage() == kDrawing;
    __atomic_store_n(&_stage, kSeparate, __ATOMIC_SEQ_CST);
    const uint64_t between = __atomic_load_n(&_renderBegan, __ATOMIC_RELAXED);
    if (*renders) {
        *binMicroseconds = _askedSorting ? 0 : static_cast<uint32_t>(between - _began);
    }
    if (result == kIOReturnSuccess && (!*renders || !hasStopped(kBinner))) { // there was no time to look at it before the renderer
        *renders = false;
        return tellTimeout(kBinner);
    }
    result = finish(result, kRenderer);
    if (result == kIOReturnSuccess) {
        *renderMicroseconds = _askedEnd ? 0 : static_cast<uint32_t>(__atomic_load_n(&_eventTime, __ATOMIC_RELAXED) - between);
    }
    return result;
}

IOReturn
V3DGPU::render(uint32_t start, uint32_t end, uint32_t limit, uint32_t *microseconds)
{
    const IOReturn result = run(kCoreRenderDone, kRenderer, limit, microseconds, [&] {
        _c.core.write(kCT1Start, start);
        _c.core.write(kCT1End, end); // starts it
    });
    return finish(result, kRenderer);
}

bool
V3DGPU::useTable(uint64_t table)
{
    _c.pageTable = table;
    // What the job before has written is in memory already (finish()): this throws away what it has read.
    _c.core.write(kL2TControl, kL2TFlush);
    if (!v3dPoll(kCacheLimit, [&] { return (_c.core.read(kL2TControl) & kL2TFlush) == 0; })) {
        return false;
    }
    _c.core.write(kSliceCaches, kSliceCachesClear);
    _c.hub.write(kMMUPageTable, static_cast<uint32_t>(table / V3DTables::kPage));
    return flushTranslations();
}

uint32_t
V3DGPU::changesNow() const
{
    return _c.changes != nullptr ? __atomic_load_n(_c.changes, __ATOMIC_ACQUIRE) : 0;
}

V3DGPU::Now
V3DGPU::now() const
{
    const uint32_t core = _c.core.read(kIntStatus), queue = _c.core.read(kComputeStatus), events = __atomic_load_n(&_coreEvents, __ATOMIC_ACQUIRE);
    return { core, queue, events, ((core | events) & kCoreComputeDone) != 0 };
}

bool
V3DGPU::followTables()
{
    return !_translates || (_c.changes != nullptr && __atomic_load_n(_c.changes, __ATOMIC_ACQUIRE) == _seenChanges) || flushTranslations();
}

/// Makes the GPU forget translations. Only between jobs.
bool
V3DGPU::flushTranslations()
{
    if (_absent) {
        return true;
    }
    const uint32_t changes = changesNow(); // before: what changes meanwhile counts for the next time
    const uint64_t began = v3dUptimeMicroseconds();
    const bool forgot = v3dForgetTranslations(_c.hub, kCacheLimit);
    _waits.flushes++;
    _waits.flushMicroseconds += static_cast<uint32_t>(v3dUptimeMicroseconds() - began);
    if (!forgot) {
        return false;
    }
    _seenChanges = changes;
    return true;
}

IOReturn
V3DGPU::bringWhatWasSorted()
{
    return cleanCaches() ? tellLateFault() : kIOReturnNotResponding;
}

/// Brings what the job wrote to memory.
bool
V3DGPU::cleanCaches()
{
    _c.core.write(kL2TControl, kTMUWriteCombinerFlush);
    if (!v3dPoll(kCacheLimit, [&] { return (_c.core.read(kL2TControl) & kTMUWriteCombinerFlush) == 0; })) {
        return false;
    }
    _c.core.write(kL2TControl, kL2TFlush | kL2TClean);
    return v3dPoll(kCacheLimit, [&] { return (_c.core.read(kL2TControl) & kL2TFlush) == 0; });
}
