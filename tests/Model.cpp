// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  Model.cpp
//

#include "Model.h"
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <thread>
#include "V3DProgram.h"
#include "V3DSelfTest.h"

static Model *current;
static thread_local bool waited; // this thread's last step was a barrier
static thread_local bool settled; // at this thread's last barrier since a start nothing was left of the job before: else its end, noted late, is thrown away with the next one's

void
checkFailed(const char *file, int line, const char *condition)
{
    printf("%s:%d: not so: %s\n", file, line, condition);
    exit(1);
}

#pragma mark - The platform

uint32_t
V3DWords::read(uint32_t offset) const
{
    const uintptr_t at = reinterpret_cast<uintptr_t>(_base) + offset;
    return current->read(static_cast<Model::Block>(at >> 32), static_cast<uint32_t>(at));
}

void
V3DWords::write(uint32_t offset, uint32_t value) const
{
    const uintptr_t at = reinterpret_cast<uintptr_t>(_base) + offset;
    const uint32_t reg = static_cast<uint32_t>(at);
    if (at >> 32 == Model::kCore && (reg == 0x168 || reg == 0x16c)) {
        current->startsAtOnce += !waited; // what the handlers go by may not have arrived when the list is over
    }
    waited = false;
    if ((at >> 32 == Model::kCore && (reg == 0x168 || reg == 0x930)) || (at >> 32 == Model::kHub && reg == 0x708)) {
        current->startsUnsettled += !settled; // a sorting, a kernel, a copy
        settled = false;
    }
    current->write(static_cast<Model::Block>(at >> 32), static_cast<uint32_t>(at), value);
}

/// Looking at the clock takes time here: polls are not free.
uint64_t
v3dUptimeMicroseconds()
{
    current->tick();
    return current->microseconds += 2;
}

void v3dDelayMicroseconds(uint32_t microseconds) { current->microseconds += microseconds; }
void
v3dMemoryBarrier()
{
    std::atomic_thread_fence(std::memory_order_seq_cst);
    waited = true;
    settled = current != nullptr && !current->gpu.isFinished(~(1u << 2)); // (a binner's question for memory may stand: it is answered)
}

void
v3dError(const char *format, ...)
{
    char text[256];
    va_list arguments;
    va_start(arguments, format);
    vsnprintf(text, sizeof(text), format, arguments);
    va_end(arguments);
    current->log.push_back(text);
}

void
v3dDetail(const char *format, ...)
{
    char text[256];
    va_list arguments;
    va_start(arguments, format);
    vsnprintf(text, sizeof(text), format, arguments);
    va_end(arguments);
    current->details.push_back(text);
}

bool V3DLock::allocate() { return (_lock = new std::mutex) != nullptr; }
void V3DLock::lock() { static_cast<std::mutex *>(_lock)->lock(); }
void V3DLock::unlock() { static_cast<std::mutex *>(_lock)->unlock(); }

void
V3DLock::destroy()
{
    delete static_cast<std::mutex *>(_lock);
    _lock = nullptr;
}

void V3DWords::clear(uint32_t bytes) const { for (uint32_t at = 0; at < bytes; at += 4) { write(at, 0); } }
static std::atomic<int64_t> allocated = 0;
static int models = 0;
std::atomic<int> Model::allocations = -1;

void *
v3dAllocate(size_t bytes)
{
    if (Model::allocations >= 0 && Model::allocations-- == 0) {
        return nullptr;
    }
    allocated += static_cast<int64_t>(bytes);
    return calloc(1, bytes);
}

void
v3dFree(void *memory, size_t bytes)
{
    allocated -= static_cast<int64_t>(bytes);
    memset(memory, 0xdd, bytes); // whoever looks there still finds nothing that makes sense
    free(memory);
}

#pragma mark - Registers

static uint32_t
blockBytes(Model::Block block)
{
    return block >= Model::kTable && block <= Model::kLastTable ? V3DTables::kBytes : block < Model::kTable ? 0x2000 : block == Model::kSpare ? 8 << 20 : block == Model::kPrograms ? Model::kProgramsBytes : 1 << 20;
}

Model::Model()
{
    current = this;
    for (uint32_t block = kHub; block < kBlocks; block++) {
        _cells[block] = std::make_unique<std::atomic<uint32_t>[]>(blockBytes(static_cast<Block>(block)) / 4);
    }
    CHECK((models++ > 0 || allocated == 0) && memory.allocateLock());
    for (uint32_t i = 0; i < kTables; i++) {
        memory.tables().add(words(static_cast<Block>(kTable + i)), kTablePhysical + i * static_cast<uint64_t>(V3DTables::kBytes));
    }
    own = memory.openSpace();
}

Model::~Model()
{
    current = this;
    CHECK(startsUnsettled == 0);
    memory.closeSpace(own);
    memory.destroyLock();
    current = nullptr;
    if (--models == 0) { // a test can have two
        CHECK(leavesMemory || allocated == 0);
        allocated = 0;
    }
}

uint32_t
Model::entry(const V3DSpace *space, uint32_t address)
{
    return space->table != 0 ? cell(static_cast<Block>(kTable + space->table - 1), address / 1024).load() : 0;
}

std::atomic<uint32_t> &
Model::cell(Block block, uint32_t at)
{
    CHECK(block >= kHub && block < kBlocks && at % 4 == 0 && at < blockBytes(block));
    return _cells[block][at / 4];
}

uint32_t
Model::smsState(uint32_t busy)
{
    if (smsStuckAt != 0) {
        return smsStuckAt;
    }
    if (_powerFails || _lost) {
        return busy;
    }
    return smsPolls > 0 ? smsPolls--, busy : 0;
}

void
Model::clearRegisters()
{
    for (Block block : { kHub, kCore }) {
        for (uint32_t at = 0; at < blockBytes(block); at += 4) {
            cell(block, at) = 0;
        }
        unmasked(block) = 0;
    }
    if (strange != 0) {
        cell(kCore, 0x50) = strange;
        unmasked(kCore) = ~0u;
    }
}

/// The core's line, as a processor sees it that takes interrupts: while it is up the handler is called again, and nothing else runs. As in
/// BroadcomV3D71Accelerator::filterInterrupt(), it is turned off for a GPU in its reset, and for one whose line does not go quiet.
void
Model::serve()
{
    const bool holds = held[0].hold != kFree || held[1].hold != kFree;
    if (_serving || gpu.looksItself() || ((strange | leaks) == 0 && resetsUntilQuiet == 0 && !holds && !gpu.ignoresInterrupts())) {
        return;
    }
    _serving = true;
    uint32_t served = 0;
    while (!gpu.isInReset() && !gpu.isStuck() && !gpu.looksItself() && (isUp(V3DLineNotes::kCore) || (holds && isUp(V3DLineNotes::kHub)))) {
        isUp(V3DLineNotes::kCore) ? gpu.handleCoreInterrupt() : gpu.handleHubInterrupt();
        CHECK(++served < 100000); // the processor is gone for good
    }
    mostServed = std::max(mostServed, served);
    _serving = false;
}

bool
Model::isUp(unsigned line)
{
    Held &h = held[line];
    const Block block = line == V3DLineNotes::kCore ? kCore : kHub;
    if (h.hold == kUntilTime && microseconds >= h.time) {
        h = {};
    }
    return (h.hold != kFree && (h.hold != kWhileUnmasked || unmasked(block) != 0)) || (block == kCore && resetsUntilQuiet != 0)
        || (cell(block, 0x50) & (unmasked(block) | (block == kCore ? leaks : 0))) != 0;
}

/// As the kext does it: the handler is called once and says that the line is to be turned off, as V3DGPU::looksItself() still
bool
Model::askLine(void *context, unsigned line, uint32_t microseconds)
{
    Model &m = *static_cast<Model *>(context);
    CHECK(m.running && !m._serving && m.gpu.looksItself() && !m._job && microseconds <= 1000); // between jobs
    m.asked.push_back(line);
    if (!m.isUp(line)) {
        m.microseconds += microseconds;
        return false;
    }
    line == V3DLineNotes::kCore ? m.gpu.handleCoreInterrupt() : m.gpu.handleHubInterrupt();
    return true;
}

uint32_t
Model::read(Block block, uint32_t at)
{
    CHECK(at % 4 == 0);
    switch (block) {
    case kHub:
    case kCore:
        CHECK(clocked && resetLineReleased && powered && running); // else a bus error
        accesses++;
        serve();
        break;
    case kSMS:
        CHECK(at == 0x400 || at == 0);
        if (at == 0 && looksAtReset < resetStates.size()) {
            return resetStates[looksAtReset++];
        }
        if (at == 0 && triedResets > 0) {
            if (interruptsInReset) {
                CHECK(!gpu.handleCoreInterrupt() && !gpu.handleHubInterrupt());
            }
            const uint32_t state = resetFails ? 0xb : smsState(0xb);
            running = running || state == 0;
            return state | (smsLatched ? V3DGPU::Reset::kTopBit : 0);
        }
        return smsState(at == 0x400 ? 1 : 0xb);
    case kPM:
        CHECK(at == 0x304);
        return 0x1000 | (resetLineReleased ? 1 << 6 : 0);
    default:
        return cell(block, at);
    }
    // Words that decode to what a real Pi 5 reported, to this driver and under Linux. The size of the memory for
    // vertices, in the top bits of the core's second word, is left at 0 here.
    static const std::map<uint32_t, uint32_t> hub = { { 0x08, 0x42554856 }, { 0x0c, 0x00040117 }, { 0x10, 0x100 }, { 0x1238, 0x660 } };
    if (block == kHub && at == 0x14) {
        return patch << 8;
    }
    if (block == kHub && hub.count(at)) {
        return hub.at(at);
    }
    if (block == kCore && at <= 4) {
        if (at == 0 && wrongIdentities > 0) {
            wrongIdentities--;
            return 0xdeadbeef;
        }
        return at == 0 ? coreIdent0 : patch >= 10 ? 0x1431 : 0x1441;
    }
    CHECK(at != 0x54 && (block != kHub || at != 0x5c)); // a 7.1.10 answers the first with a bus error; what comes of the second is not known
    if (block == kCore && at == 0x5c) {
        CHECK(hasMasks);
        return ~unmasked(kCore);
    }
    if (block == kCore && (at == 0x100 || at == 0x104)) {
        const uint64_t ends = _listEnds[at == 0x104];
        return ends > microseconds && !queueStatusIsSilent ? 0x20 : 0;
    }
    if (block == kCore && (at == 0x110 || at == 0x114) && _list == (at == 0x114) && _job && lists[_list].moves != 0) {
        return 0x10000 + static_cast<uint32_t>((microseconds - _listBegan) / lists[_list].moves);
    }
    if (block == kHub && at == 0x1000 && _wordsWork > 0) {
        _wordsWork--;
        return cell(block, at) | 1 << 2;
    }
    if (block == kHub && at == 0x1200 && _translationsWork > 0) {
        _translationsWork--;
        return cell(block, at) | 1 << 7;
    }
    if (block == kHub && at == 0x700 && copyStatus) {
        return copyStatus();
    }
    const uint32_t value = cell(block, at);
    if (block == kCore && at == 0x50 && statusRead) {
        const std::function<void()> told = statusRead;
        statusRead = nullptr;
        told();
    }
    return value;
}

void
Model::write(Block block, uint32_t at, uint32_t value)
{
    CHECK(at % 4 == 0);
    if (block == kSMS) {
        if (at == 0x400) {
            CHECK(value == 1 << 29);
            _powerFails = failingPower > 0;
            failingPower -= _powerFails;
            powered = true;
        } else {
            CHECK(at == 0 && value == 1 << 2 && powered);
            running = false;
            triedResets++;
            resetFails = failingResets > 0 || _lost;
            if (resetFails) {
                failingResets -= failingResets > 0;
                return;
            }
            wedged = binned = false;
            standsAtReset = cell(kHub, 0x50) | cell(kCore, 0x50) | unmasked(kHub) | unmasked(kCore);
            clearRegisters();
            cell(kHub, 0x1200) = afterReset;
            looksAtReset = 0;
            smsLatched |= latchesAtReset == resets + 1;
            _cache.clear();
            _read.clear();
            _combined.clear();
            slicesCleared = false;
            _job = nullptr;
            _listEnds[0] = _listEnds[1] = 0;
            if (forgetting) {
                forgetting();
            }
            forgetsByItself();
            _wordsWork = _translationsWork = 0;
            resets++;
            if (burst != 0) {
                held[V3DLineNotes::kCore] = { kUntilTime, microseconds + burst };
            }
            if (resetsUntilQuiet > 0) {
                resetsUntilQuiet--;
            }
        }
        smsPolls = 3;
        return;
    }
    if (block == kPM) {
        CHECK(at == 0x304 && value >> 24 == 0x5a);
        pmWrites.push_back(value);
        _lost |= resetLineReleased && powered && (value & 1 << 6) == 0;
        CHECK(resetLineReleased || (value & 1 << 6) != 0);
        if ((value & 1 << 6) == 0) {
            CHECK(!running || gpu.isInReset() || _starts); // the handlers keep off
            running = powered = false;
        }
        resetLineReleased = value & 1 << 6;
        return;
    }
    if (block != kHub && block != kCore) {
        cell(block, at) = value;
        return;
    }
    CHECK(clocked && resetLineReleased && powered && running);
    accesses++;
    serve();
    if (block == kHub && at == 0x58 && _endWaits.exchange(false)) {
        cell(block, 0x50) &= ~value;
        raise(kCore, 1 << 1);
    }
    if (block == kCore && at == 0x30c) {
        _asked = false;
    }
    if (block == kCore && takes && takes(at, value)) {
        return;
    }
    switch (at) {
    case 0x58:
        if (Held &h = held[block == kCore ? V3DLineNotes::kCore : V3DLineNotes::kHub]; h.hold == kUntilCleared && value == ~0u) {
            h = {};
        }
        cell(block, 0x50) &= ~(leaksStay && block == kCore ? value & ~leaks : value) | (asksOn && _asked && block == kCore ? 1 << 2 : 0);
        return;
    case 0x60: unmasked(block) &= ~value; return;
    case 0x64:
        unmasked(block) |= value;
        if (block == kCore && (value & 1 << 2) != 0 && std::exchange(askedBefore, false)) {
            raise(kCore, 1 << 2);
        }
        if (const uint32_t pending = block == kCore ? cell(block, 0x50) & value & 0x43 : 0; pending != 0) {
            raise(kCore, pending); // its line goes up now
        }
        return;
    case 0x30: // commands that are done at once
        if (block == kCore) {
            if (value == 1 << 8) {
                _cache.insert(_cache.end(), _combined.begin(), _combined.end());
                _combined.clear();
            } else if (value == (1 << 0 | 2 << 1)) {
                clean();
            } else if (value == 1 << 0) {
                cachesEmptied = stuckFlushes == 0;
                _read.clear();
                if (stuckFlushes > 0) {
                    stuckFlushes--;
                    cell(block, at) = value;
                }
                if (emptied) {
                    std::exchange(emptied, nullptr)();
                }
            }
            return;
        }
        break;
    case 0x24:
        if (block == kCore) {
            CHECK(!_job && value == 0x0f0f0f0f);
            slicesCleared = true;
        }
        break;
    case 0x1000:
        if (block == kHub) {
            CHECK(_wordsWork == 0); // a command to a unit at work may be lost
            if (value & 2) {
                CHECK(!_job);
                tableWords.clear();
                _wordsWork = 2;
            }
            value &= 1;
        }
        break;
    case 0x1204:
        if (block == kHub && value != cell(block, at)) {
            CHECK(!_job && _cache.empty() && (cachesEmptied || cell(block, at) == 0)); // else one program's data comes to the other's
            tableChanges++;
        }
        break;
    case 0x1200:
        if (block == kHub && held[V3DLineNotes::kHub].hold == kUntilLetGo) {
            held[V3DLineNotes::kHub] = {};
        }
        if (block == kHub && (value & 4)) {
            CHECK(!_job && _wordsWork == 0 && _translationsWork == 0); // not while something runs
            CHECK(tableWords.empty()); // the words first, or a translation could be made from an old one right after this
            value &= ~4u;
            if (stuckForgets > 0) {
                stuckForgets--;
                value |= 1 << 7;
                break;
            }
            _translationsWork = 2;
            if (forgetting) {
                forgetting();
            }
            translations.clear();
            translationFlushes++;
        }
        break;
    }
    cell(block, at) = value;
    if (block == kHub && at == 0x708 && !wedged) {
        CHECK(!_job && (value & 1) != 0 && (unmasked(kHub) & 1 << 1) != 0 && (cell(kHub, 0x50) & 1 << 1) == 0 && cachesEmptied);
        copies++;
        for (uint32_t i = 0; i < 13; i++) { // what is written after the start comes too late
            _unit[i] = cell(kHub, 0x708 + 4 * i);
            cell(kHub, 0x708 + 4 * i) = 0xdeadbeef; // and the next copy finds nothing of this one's
        }
        CHECK(_unit[2] == 0 && _unit[4] == 0 && _unit[8] == 0 && _unit[9] == 0 && _unit[10] == 0 && _unit[11] == 0); // of other formats and orders
        _list = 2;
        if (!copyHangs) {
            _job = [this] { copyPicture(); };
        }
        return;
    }
    if (block != kCore || wedged || neverDone) {
        return;
    }
    switch (at) {
    case 0x930:
        CHECK(!_job && std::exchange(slicesCleared, false)); // else it reads the last one's program and numbers
        _job = [this] { dispatch(); };
        _list = 2;
        break;
    case 0x168: start(0, &Model::bin); break;
    case 0x30c: if (value != 0) { moreForBinner(); } break;
    case 0x16c: start(1, &Model::render); break;
    }
}

void
Model::start(unsigned list, void (Model::*job)())
{
    CHECK(!_job); // one after the other
    CHECK(std::exchange(slicesCleared, false)); // else it reads the last one's programs, numbers and textures
    drawn += list == 1;
    _listEnds[list] = ~0ull;
    _list = list;
    _listBegan = microseconds;
    _job = [this, list, job] {
        _listEnds[list] = microseconds;
        (this->*job)();
    };
}

/// The job that was started comes to its end, if it does within `limit`.
bool
Model::runJob(uint32_t limit)
{
    if (_list < 2 && lists[_list].takes != 0 && !v3dPoll(limit, [&] { return microseconds - _listBegan >= lists[_list].takes; })) {
        return false;
    }
    std::exchange(_job, nullptr)();
    return true;
}

/// For a thread that looks for the end of its job
void
Model::tick()
{
    if (endsWhileWatched && _job && gpu.isWatched() && (_list == 2 || microseconds - _listBegan >= lists[_list].takes)) {
        std::exchange(_job, nullptr)();
    }
}

void
Model::wait(uint32_t done, uint32_t limit)
{
    cachesEmptied = cachesEmptied && !_job;
    if (asleep) {
        gpu.waitAsleep(done, limit, watches, [&](uint32_t microseconds) { sleep(done, microseconds); });
        return;
    }
    if (!waiting && watches != 0 && gpu.watch(done, std::min(limit, watches))) {
        return;
    }
    if (waiting && _job) {
        waiting(std::exchange(_job, nullptr), done);
        return;
    }
    const uint64_t began = microseconds;
    while (_job) {
        const uint64_t spent = microseconds - began;
        if (spent >= limit || !runJob(static_cast<uint32_t>(limit - spent))) {
            return;
        }
    }
    serve();
    // A handler that is a thread of the test can lose its processor half way, which one in the kernel cannot: the clock waits for it.
    while (strayInterrupts && !gpu.isFinished(done)) {
        std::this_thread::yield();
    }
    v3dPoll(limit, [&] {
        if (gpu.looksItself()) {
            gpu.look();
        }
        return gpu.isFinished(done);
    });
}

/// commandSleep(): until an interrupt says that `done` is there. A line that is off wakes nobody.
void
Model::sleep(uint32_t done, uint32_t limit)
{
    CHECK(limit != 0);
    if (wakes && wakes()) {
        return;
    }
    const uint64_t until = microseconds + limit;
    const bool lineWasOff = gpu.looksItself();
    while (_job && microseconds < until && runJob(static_cast<uint32_t>(until - microseconds))) {
    }
    serve();
    if (gpu.looksItself() && !lineWasOff) {
        return; // the kext wakes the thread when it turns a line off
    }
    if (microseconds < until && (lineWasOff || !gpu.isFinished(done))) {
        microseconds = until;
    }
}

/// The handlers run at once.
void
Model::raise(Block block, uint32_t bit)
{
    _asked = _asked || (block == kCore && (bit & 1 << 2) != 0);
    cell(block, 0x50) |= bit;
    if (block == kCore && (loses & bit) != 0) {
        loses &= ~bit;
        return;
    }
    if (block == kHub && hubIsLate && !_hubWaits) {
        _hubWaits = true;
        return;
    }
    if ((unmasked(block) & bit) == 0 || noInterrupts || gpu.looksItself()) { // then both lines are off
        return;
    }
    if ((block == kCore && ((strange | leaks) != 0 || resetsUntilQuiet != 0 || gpu.ignoresInterrupts())) || held[0].hold != kFree || held[1].hold != kFree) {
        serve();
        return;
    }
    if (gpu.isInReset() && !strayInterrupts) { // as BroadcomV3D71Accelerator::filterInterrupt(): the handlers keep off, and it is counted
        CHECK(!(block == kHub ? gpu.handleHubInterrupt() : gpu.handleCoreInterrupt()));
        gpu.cameInReset();
        return;
    }
    if (block == kHub) {
        CHECK(gpu.handleHubInterrupt() || strayInterrupts);
        CHECK(!gpu.handleHubInterrupt());
        hubInterrupts++;
    } else {
        CHECK(gpu.handleCoreInterrupt() || strayInterrupts);
        CHECK(!gpu.handleCoreInterrupt() || strayInterrupts || asksOn); // unless another thread has raised the next one meanwhile
        coreInterrupts++;
    }
}

#pragma mark - The copy unit

/// It goes by its registers alone. The places of the pixels: Mesa's v3d_get_uif_pixel_offset() (src/broadcom/common/v3d_tiling.c, MIT), a pixel at a time.
void
Model::copyPicture()
{
    if (copying) {
        copying();
    }
    const uint32_t icfg = _unit[0], from = _unit[1], stride = _unit[3], ioc = _unit[5], to = _unit[6], ios = _unit[7];
    static const std::map<uint32_t, uint32_t> bytes = { { 0, 1 }, { 16, 2 }, { 29, 4 }, { 18, 8 }, { 31, 16 } };
    const uint32_t cpp = bytes.at(icfg >> 16 & 0x7f), width = ios & 0xffff, height = ios >> 16, order = ioc >> 12 & 7, rows = ioc >> 16;
    CHECK(icfg >> 23 == 0 && (order == 6 || order == 7) && (ioc & 0x8fff) == 0);
    const uint32_t utileW = cpp <= 2 ? 8 : cpp <= 8 ? 4 : 2, utileH = cpp == 1 ? 8 : cpp <= 4 ? 4 : 2;
    for (uint32_t y = 0; y < height; y++) {
        for (uint32_t x = 0; x < width; x++) {
            const uint32_t blockX = x / (2 * utileW), column = blockX / 4, blockY = y / (2 * utileH) ^ (order == 7 && column % 2 == 1 ? 16 : 0);
            const uint32_t inX = x % (2 * utileW), inY = y % (2 * utileH);
            const uint32_t at = (column * rows * 4 + blockY * 4 + blockX % 4) * 256 + (inY >= utileH ? 128 : 0) + (inX >= utileW ? 64 : 0)
                + (inY % utileH * utileW + inX % utileW) * cpp;
            for (uint32_t i = 0; i < cpp; i++) {
                uint8_t byte;
                if (!moveByte(from + (y * stride + x) * cpp + i, false, &byte) || !moveByte(to + at + i, true, &byte)) {
                    return; // the fault was told
                }
            }
        }
    }
    if (copyIsNotTold) {
        cell(kHub, 0x50) |= 1 << 1;
        return;
    }
    raise(kHub, 1 << 1);
}

/// Right in memory: the unit goes past the caches of the core.
bool
Model::moveByte(uint32_t address, bool write, uint8_t *byte)
{
    Block block;
    uint32_t offset;
    if (!find(address, write, &block, &offset)) {
        return false;
    }
    std::atomic<uint32_t> &word = cell(block, offset & ~3u);
    const uint32_t shift = offset % 4 * 8;
    if (write) {
        word = (word & ~(0xffu << shift)) | static_cast<uint32_t>(*byte) << shift;
    } else {
        *byte = static_cast<uint8_t>(word >> shift);
    }
    return true;
}

#pragma mark - Memory, as the GPU sees it

bool
Model::translate(uint32_t address, bool write, uint64_t *physical)
{
    const uint32_t table = (cell(kHub, 0x1204) - static_cast<uint32_t>(kTablePhysical / 4096)) / (V3DTables::kBytes / 4096);
    CHECK(table < kTables && (cell(kHub, 0x1200) & 1));
    if (wedged) {
        return false; // after a fault nothing goes on
    }
    const uint32_t page = address / 4096;
    auto copy = translations.find(page);
    if (copy == translations.end()) {
        const uint32_t key = table << 20 | page;
        auto kept = tableWords.find(key);
        const uint32_t entry = kept != tableWords.end() ? kept->second : cell(static_cast<Block>(kTable + table), 4 * page).load();
        if (entry & 1 << 28) {
            tableWords.insert({ key, entry });
            copy = translations.insert({ page, entry }).first;
            if (copied) {
                copied(entry);
            }
        }
    }
    const uint32_t entry = copy != translations.end() ? copy->second : 0;
    const bool valid = entry & 1 << 28, writable = entry & 1 << 29;
    if (!valid || (write && !writable)) {
        // the settings that tell and that stop, for each kind; what does nothing is as if it were always on
        const uint32_t settings = cell(kHub, 0x1200) | dead;
        const bool tells = settings & (valid ? 1 << 10 : 1 << 18), stops = settings & (valid ? 1 << 11 : 1 << 19);
        if (!noFaults && tells && !(valid && hidesWrites)) {
            wedged = !goesOn;
            cell(kHub, 0x1234) = address >> 4;
            if (listens(kHub, valid ? 1 << 5 : 1 << 4)) {
                raise(kHub, valid ? 1 << 5 : 1 << 4);
            }
        }
        if (stops || wedged) {
            return false;
        }
        if (!valid) { // it goes where the entry says all the same
            *physical = static_cast<uint64_t>(cell(static_cast<Block>(kTable + table), 4 * page) & 0xffffff) << 12 | address % 4096;
            return true;
        }
    }
    *physical = static_cast<uint64_t>(entry & 0xffffff) << 12 | address % 4096;
    return true;
}

bool
Model::find(uint32_t address, bool write, Block *block, uint32_t *offset)
{
    uint64_t at;
    if (!translate(address, write, &at)) {
        return false;
    }
    at -= physical(static_cast<Block>(0));
    *block = static_cast<Block>(at >> 24);
    *offset = at & 0xffffff;
    CHECK(*block > kLastTable && *block < kBlocks);
    return true;
}

bool
Model::load(uint32_t address, uint32_t *value)
{
    Block block;
    uint32_t offset;
    for (const auto *written : { &_combined, &_cache }) { // a job finds what it has written itself, wherever it is on its way
        for (auto word = written->rbegin(); word != written->rend(); word++) {
            if (word->first == address) {
                *value = word->second;
                return true;
            }
        }
    }
    if (const auto kept = _read.find(address); kept != _read.end()) {
        *value = kept->second;
        return true;
    }
    if (!find(address, false, &block, &offset)) {
        return false;
    }
    *value = cell(block, offset);
    if (keepsWhatItReads) {
        _read[address] = *value;
    }
    return true;
}

/// Brings what jobs wrote to memory, and only now looks where that is.
void
Model::clean()
{
    for (const auto &word : _cache) {
        Block block;
        uint32_t offset;
        if (find(word.first, true, &block, &offset)) {
            cell(block, offset) = word.second;
            if (keepsWhatItReads) {
                _read[word.first] = word.second; // written back, and still in the cache
            }
        } else if (!noFaults) {
            cell(kScratch, word.first % V3DTables::kPage) = word.second; // the page for that, whose contents whoever reads from a bad address finds
            break;
        }
    }
    _cache.clear();
    if (brought) {
        brought();
    }
}

#pragma mark - Jobs

/// Checks that the program is the one it should be, and does what it does.
void
Model::dispatch()
{
    if (program) {
        program();
        if (!wedged && !hangs) {
            raise(kCore, 1 << 6);
        }
        return;
    }
    const auto config = [&](uint32_t i) { return cell(kCore, 0x930 + 4 * i).load(); };
    const uint32_t code = config(5), uniforms = config(6);
    CHECK(config(0) == 128 << 16 && config(1) == 1 << 16 && config(2) == 1 << 16 && config(3) == 0x110 && config(4) == 128 && config(7) == 0);
    CHECK((code & 7) == 1); // four threads, more than one segment
    for (uint32_t i = 0; i < 2 * v3dStorePattern.instructions; i++) {
        uint32_t word;
        if (!load((code & ~7u) + 4 * i, &word)) {
            if (noFaults) {
                raise(kCore, 1 << 6);
            }
            return;
        }
        CHECK(word == static_cast<uint32_t>(v3dStorePattern.code[i / 2] >> (i % 2 * 32)));
    }
    uint32_t target = 0;
    for (uint32_t i = 0; i < v3dStorePattern.uniformCount; i++) {
        uint32_t word;
        if (!load(uniforms + 4 * i, &word)) {
            return;
        }
        if (v3dStorePattern.uniforms[i].kind == V3DUniform::kBufferAddress) {
            target = word;
        }
    }
    for (uint32_t i = 0; i < 128 * 16; i++) {
        store(target + 4 * i, wrongWord && i == 77 ? 1 : v3dPattern(i));
    }
    raise(kCore, 1 << 6);
}

void
Model::bin()
{
    const V3DScene &s = v3dSmallScene;
    const auto r = [&](uint32_t at) { return cell(kCore, at).load(); };
    CHECK(r(0x160) == s.binStart && r(0x168) == s.binEnd && r(0x15c) == (s.tileState | 2));
    CHECK(r(0x170) == s.tileLists && r(0x174) == s.end - s.tileLists && r(0x30c) == 0);
    if (during) {
        during();
    }
    if (binnerIsFull || binnerWantsMore > 0) {
        for (uint32_t piece = 0; piece < 4; piece++) { // it may have looked before there was something, and remembers that
            translations[(0x01800000 + (piece + 1) * (2 << 20) - 4) / 4096] = 0;
        }
        raise(kCore, 1 << 2);
        if (endsBeforeItsAnswer) {
            binnerWantsMore = 0;
            _job = [this] { binned = true; raise(kCore, 1 << 1); };
            _list = 2;
        }
        return;
    }
    binned = true;
    if (binnerFaults) {
        uint64_t at;
        _endWaits = endsWithinHubHandler;
        (void)translate(0x70000000, false, &at);
        if (endsWithinHubHandler) {
            return;
        }
    }
    raise(kCore, 1 << 1 | (asksAtItsEnd ? 1 << 2 : 0));
    if (std::exchange(_hubWaits, false)) {
        _hubWaits = true;
        raise(kHub, 1 << 4);
        _hubWaits = false;
    }
}

/// A piece of memory more for a binner that asked: PTB_BPOA, then PTB_BPOS
void
Model::moreForBinner()
{
    const auto r = [&](uint32_t at) { return cell(kCore, at).load(); };
    CHECK(binnerWantsMore > 0 && r(0x308) != 0 && r(0x30c) != 0);
    Block block;
    uint32_t offset;
    CHECK(find(r(0x308) + r(0x30c) - 4, true, &block, &offset) && block == kSpare); // the end of it, as the binner that asked sees it
    foundInSpare |= cell(block, offset).exchange(spareMark);
    piecesGiven++;
    if (--binnerWantsMore > 0) {
        raise(kCore, 1 << 2);
        return;
    }
    binned = true;
    raise(kCore, 1 << 1);
}

/// The scene's list, from wherever it is; it may have empty commands after its end.
void
Model::render()
{
    const V3DScene &s = v3dSmallScene;
    const uint32_t start = cell(kCore, 0x164), bytes = cell(kCore, 0x16c) - start, own = s.renderEnd - s.renderStart;
    CHECK(binned && bytes >= own);
    binned = false;
    if (during) {
        during();
    }
    for (uint32_t i = 0; i < s.imageWords; i++) {
        uint32_t word;
        CHECK(load(s.base + 4 * i, &word) && (word == s.image[i] || s.base + 4 * i == s.record));
    }
    // What V3D 7.1.7 and 7.1.10 make of the shader record's first word, whose bits are in other places on the two (v3d_packet.xml)
    uint32_t record;
    CHECK(load(s.record, &record));
    const bool later = patch >= 10, clips = record >> 1 & 1, numbersFirst = record >> (later ? 18 : 15) & 1, realW = record >> (later ? 15 : 12) & 1;
    CHECK(clips && record >> 24 == 4); // four varyings
    for (uint32_t i = 0; i < bytes; i++) {
        const uint32_t from = s.renderStart - s.base + i;
        uint32_t word;
        CHECK(load((start + i) & ~3u, &word));
        CHECK((word >> ((start + i) % 4 * 8) & 0xff) == (i < own ? s.image[from / 4] >> (from % 4 * 8) & 0xff : 1));
    }
    for (uint32_t y = 0; y < s.height; y++) {
        for (uint32_t x = 0; x < s.width; x++) {
            uint32_t pixel;
            if (!s.expectedPixel(x, y, &pixel)) {
                pixel = 0x12345678; // on an edge it may be anything
            } else if (pixel != V3DScene::kBackground && numbersFirst) {
                // the triangle's number, 0, is the program's red, red its green, and so on: what a V3D 7.1.10 does
                pixel = (pixel & 0xff) << 24 | (pixel >> 8 & 0xffff);
            } else if (pixel != V3DScene::kBackground && !realW) {
                pixel = 0; // the program asks for it
            }
            const uint32_t at = y * s.stride + 4 * x;
            store(s.target + at, at == stainAt ? stain : pixel);
        }
    }
    if (bytes > own) {
        _listEnds[1] = microseconds + listGoesOn;
    }
    if (hangs) {
        return;
    }
    raise(kCore, 1 << 0);
}

#pragma mark - What the driver does

IOReturn
Model::firmware(void *context, uint32_t tag, uint32_t *words, uint32_t count)
{
    Model *model = static_cast<Model *>(context);
    if (model->firmwareIsSilent) {
        return kIOReturnTimeout;
    }
    if (model->busyFirmware > 0) {
        model->busyFirmware--;
        return kIOReturnBusy;
    }
    CHECK(words[0] == 5 && count == (tag == 0x00038002 ? 3 : 2)); // about the GPU's clock
    switch (tag) {
    case 0x00038001:
        if (model->firmwareHasNoClock) {
            words[1] = 2;
        } else {
            model->clocked = words[1] & 1;
        }
        return kIOReturnSuccess;
    case 0x00030004:
        words[1] = 960000000;
        return kIOReturnSuccess;
    case 0x00038002:
        CHECK(words[1] == 960000000);
        return kIOReturnSuccess;
    }
    CHECK(!"a known tag");
}

IOReturn
Model::powerUp()
{
    uint32_t hertz = 0;
    bool clockFailed;
    const IOReturn result = v3dBringUp(firmware, this, words(kPM), words(kSMS), &hertz, &clockFailed);
    CHECK(result != kIOReturnSuccess || hertz == 960000000);
    return result;
}

IOReturn
Model::start(V3DIdentity *identity, V3DStart::Report *report)
{
    uint32_t hertz = 0;
    const V3DStart start = { .firmware = firmware, .context = this, .pm = words(kPM), .sms = words(kSMS), .hub = words(kHub), .core = words(kCore) };
    _starts = true; // there are no handlers yet
    const IOReturn result = start.run(&hertz, identity, report);
    _starts = false;
    CHECK(result != kIOReturnSuccess || hertz == 960000000);
    return result;
}

void
Model::prepare()
{
    CHECK(powerUp() == kIOReturnSuccess);
    resets = 0;
    CHECK(memory.tables().map(own, V3DSelfTest::kComputeAddress, physical(kCompute), V3DSelfTest::kComputeBytes, true) == kIOReturnSuccess);
    CHECK(memory.tables().map(own, v3dSmallScene.base, physical(kWork), v3dSmallScene.workBytes(), true) == kIOReturnSuccess);
    CHECK(memory.tables().map(own, v3dSmallScene.target, physical(kPicture), v3dSmallScene.targetBytes(), true) == kIOReturnSuccess);
    CHECK(memory.tables().map(own, V3DSelfTest::kListAddress, physical(kList), V3DSelfTest::kListBytes, true) == kIOReturnSuccess);
    configure();
}

void
Model::configure()
{
    if (feedsBinner) {
        memory.setSpare({ .words = words(kSpare), .physical = physical(kSpare), .address = 0x01800000, .pieces = 4, .bytes = 2u << 20 });
    }
    gpu.configure({
        .hub = words(kHub),
        .core = words(kCore),
        .sms = words(kSMS),
        .pageTable = memory.tables().load(own),
        .scratch = kScratchPhysical,
        .wait = [](void *context, uint32_t done, uint32_t limit) { static_cast<Model *>(context)->wait(done, limit); },
        .waitContext = this,
        .overflow = feedsBinner ? [](void *context, unsigned piece, uint32_t *address, uint32_t *bytes) {
            Model *m = static_cast<Model *>(context);
            return m->memory.lend(m->borrower != nullptr ? m->borrower() : m->own, piece, address, bytes);
        } : nullptr,
        .overflowContext = this,
        .mostInterrupts = strayInterrupts ? ~0u : V3DGPU::kMostInterrupts,
        .changes = memory.tables().changes(),
        .spare = words(kScratch),
        .rest = rest,
    });
}
