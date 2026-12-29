// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DJobs.cpp
//  BroadcomV3D71
//

#include "V3DJobs.h"

void
V3DJobs::configure(V3DGPU *gpu, V3DMemory *memory, V3DStatistics *statistics, const V3DGate &gate, V3DSpace *own)
{
    _gpu = gpu;
    _memory = memory;
    _statistics = statistics;
    _gate = gate;
    _own = own;
    _active = own->serial;
}

#pragma mark - Turns

V3DRank
V3DJobs::rank(uint32_t milliseconds)
{
    switch (milliseconds & kBroadcomV3D71RankMask) {
    case kBroadcomV3D71RankOrdinary: return V3DRank::kOrdinary;
    case kBroadcomV3D71RankHigh: return V3DRank::kHigh;
    default: return V3DRank::kLow;
    }
}

void
V3DJobs::queue(V3DSpace *client, V3DPlace *place, V3DRank rank)
{
    const bool first = client != nullptr && client->goesFirst;
    _turns.queue(place, client != nullptr ? client->line : nullptr, first ? V3DRank::kFirst : rank == V3DRank::kFirst ? V3DRank::kHigh : rank);
}

V3DPlace *
V3DJobs::placeOr(V3DPlace *given, V3DSpace *client, V3DPlace *own, V3DRank rank)
{
    if (given != nullptr) {
        return given;
    }
    queue(client, own, rank);
    return own;
}

/// `place` is from queue()
void
V3DJobs::take(V3DSpace *client, V3DPlace *place)
{
    _turns.take(place, [this](void *event) { _gate.sleep(_gate.context, event, 0); });
    _place = place;
    _line = place->line;
    _gate.hold(_gate.context, true);
    _held = true;
    _client = client;
    _used = 0; // of a job that is refused before prepare(), too
    _memory->take();
    _statistics->taken(v3dUptimeMicroseconds());
}

V3DMapping *
V3DJobs::give()
{
    V3DMapping *forgotten = forget();
    _held = false;
    _client = nullptr;
    _statistics->given(v3dUptimeMicroseconds());
    V3DPlace *place = _place;
    _place = nullptr;
    _line = nullptr;
    _turns.give(place, [this](void *event) { _gate.wake(_gate.context, event); });
    _gate.wake(_gate.context, &_client);
    _gate.hold(_gate.context, false); // last: this thread may lose its processor with that, and the others are awake now and wait for the gate
    return forgotten;
}

/// The caller has the GPU, or nobody has it and the gate stays closed. A GPU can be stuck in its reset without isBroken(): after a
/// self-test that failed there, which no job follows.
V3DMapping *
V3DJobs::forget()
{
    return _memory->forget(!isBroken() && !_gpu->isInReset(), [this] { return _gpu->forgetTranslations(); });
}

V3DMapping *
V3DJobs::forget(V3DSpace *client, const V3DMapping *own)
{
    if (!_held) {
        return forget();
    }
    while (own != nullptr && client != nullptr && _client == client && !isBroken() && _memory->isWaiting(own)) {
        _gate.sleep(_gate.context, &_client, 0);
    }
    return nullptr;
}

#pragma mark - Jobs

V3DMapping *
V3DJobs::draw(V3DSpace *client, const BroadcomV3D71Draw &draw, const V3DTiles &tiles, BroadcomV3D71DrawResult *result, V3DPlace *place)
{
    *result = { .failed = kBroadcomV3D71DrawBinning, .result = static_cast<uint32_t>(kIOReturnOffline) };
    submitted(client);
    V3DPlace own;
    take(client, placeOr(place, client, &own, rank(draw.milliseconds)));
    const IOReturn ready = prepare(client);
    if (ready == kIOReturnSuccess) {
        begin();
        *result = {};
        IOReturn status = kIOReturnSuccess;
        const V3DBinJob sorting = { draw.binStart, draw.binEnd, draw.tileState, draw.tileLists, draw.tileListsBytes };
        const bool sorts = draw.binStart != draw.binEnd, both = sorts && !tiles.canShorten(); // else the renderer's list is known only after the binner
        if (both) {
            bool renders = false;
            status = _gpu->draw(sorting, draw.renderStart, draw.renderEnd, limit(draw.milliseconds), &renders, &result->binMicroseconds,
                                &result->renderMicroseconds);
            result->failed = renders ? kBroadcomV3D71DrawRendering : kBroadcomV3D71DrawBinning;
        } else if (sorts) {
            result->failed = kBroadcomV3D71DrawBinning;
            status = _gpu->bin(sorting, limit(draw.milliseconds), &result->binMicroseconds);
        }
        if (status == kIOReturnTimeout && result->failed == kBroadcomV3D71DrawBinning && (_gpu->failure().coreStatus & V3DGPU::kBinnerFull) != 0) {
            status = kIOReturnNoSpace;
        }
        uint32_t renderEnd = draw.renderEnd;
        bool renders = !both;
        if (status == kIOReturnSuccess && tiles.canShorten()) {
            // what the binner wrote may be in the GPU's caches still
            status = _gpu->bringWhatWasSorted();
            renders = status == kIOReturnSuccess && tiles.shorten(&renderEnd) != 0;
        }
        if (renders && status == kIOReturnSuccess) {
            result->failed = kBroadcomV3D71DrawRendering;
            status = _gpu->render(draw.renderStart, renderEnd, limit(draw.milliseconds), &result->renderMicroseconds);
        }
        end(status, result);
    } else {
        result->result = static_cast<uint32_t>(ready);
        _statistics->refused();
    }
    return give();
}

V3DMapping *
V3DJobs::compute(V3DSpace *client, const BroadcomV3D71Compute &compute, BroadcomV3D71DrawResult *result, V3DPlace *place)
{
    *result = { .failed = kBroadcomV3D71Computing, .result = static_cast<uint32_t>(kIOReturnOffline) };
    submitted(client);
    V3DPlace own;
    take(client, placeOr(place, client, &own, rank(compute.milliseconds)));
    const IOReturn ready = prepare(client);
    if (ready == kIOReturnSuccess) {
        begin();
        *result = { .failed = kBroadcomV3D71Computing };
        end(_gpu->compute(compute.cfg, limit(compute.milliseconds), &result->renderMicroseconds), result);
    } else {
        result->result = static_cast<uint32_t>(ready);
        _statistics->refused();
    }
    return give();
}

V3DMapping *
V3DJobs::move(V3DSpace *client, const BroadcomV3D71Move &move, BroadcomV3D71DrawResult *result, V3DPlace *place)
{
    *result = { .failed = kBroadcomV3D71Moving, .result = static_cast<uint32_t>(kIOReturnOffline) };
    submitted(client);
    V3DPlace own;
    take(client, placeOr(place, client, &own, rank(move.milliseconds)));
    V3DCopy copy;
    IOReturn ready = !copies() ? kIOReturnUnsupported : copy.make(move);
    // With the GPU in hand: what is mapped now stays until give(), however soon it is given back
    if (ready == kIOReturnSuccess
        && (!_memory->tables().reaches(client, copy.from, copy.fromBytes, false) || !_memory->tables().reaches(client, copy.to, copy.toBytes, true))) {
        ready = kIOReturnBadArgument;
    }
    ready = ready == kIOReturnSuccess ? prepare(client) : ready;
    if (ready == kIOReturnSuccess) {
        begin();
        *result = { .failed = kBroadcomV3D71Moving };
        _limit = V3DCopy::kLimit;
        const IOReturn status = _gpu->copy(copy.words, _limit, &result->renderMicroseconds);
        if (status != kIOReturnSuccess) {
            __atomic_store_n(&_copyFailed, true, __ATOMIC_RELAXED);
            _copyIsUnsure = true;
            v3dError("the copy unit failed (0x%x, status 0x%x%s): it is not used any more", static_cast<uint32_t>(status), _gpu->failure().queueStatus,
                     (_gpu->failure().coreStatus & V3DGPU::kCopyDone) != 0 ? ", it was through, but too late or not told" : "");
        }
        end(status, result);
    } else {
        result->result = static_cast<uint32_t>(ready);
        _statistics->refused();
    }
    return give();
}

void
V3DJobs::begin()
{
    _memory->begin();
    _began = v3dUptimeMicroseconds();
}

void
V3DJobs::submitted(V3DSpace *client)
{
    __atomic_store_n(&client->usage.lastSubmitted, v3dUptimeMicroseconds(), __ATOMIC_RELAXED);
}

V3DUsage
V3DJobs::usage(const V3DSpace *space)
{
    return { __atomic_load_n(&space->usage.microseconds, __ATOMIC_RELAXED), __atomic_load_n(&space->usage.lastSubmitted, __ATOMIC_RELAXED) };
}

/// What a program has that let jobs take too long, in milliseconds
uint32_t
V3DJobs::shortened() const
{
    uint32_t most = kLimit;
    for (uint32_t i = 1; i < _line->timeouts && most > kLeastLimit; i++) {
        most /= 2;
    }
    return most;
}

uint32_t
V3DJobs::limit(uint32_t milliseconds)
{
    const uint32_t most = v3dUptimeMicroseconds() < _line->fullAt ? shortened() : kLimit;
    milliseconds &= ~static_cast<uint32_t>(kBroadcomV3D71RankMask);
    _limit = (milliseconds == 0 || milliseconds > most ? most : milliseconds) * 1000;
    return _limit;
}

void
V3DJobs::judge(IOReturn status, const BroadcomV3D71DrawResult &result)
{
    V3DLine &line = *_line;
    const uint64_t now = v3dUptimeMicroseconds();
    if (line.timeouts != 0 && now - line.lastTimeout > kForgiven + line.pause) {
        line.timeouts = 0;
        line.pause = line.fullAt = 0;
    }
    if (status == kIOReturnTimeout && _limit >= kLeastLimit * 1000) { // less is what it asked for itself
        line.timeouts++;
        line.lastTimeout = now;
        if (line.timeouts > 1 && now >= line.fullAt) {
            line.pause = line.pause == 0 ? kPause : line.pause * 2 < kLongestPause ? line.pause * 2 : kLongestPause;
            line.fullAt = now + line.pause;
        }
    } else if (status == kIOReturnSuccess && line.timeouts > 1
               && (result.binMicroseconds > shortened() * 1000 || result.renderMicroseconds > shortened() * 1000)) {
        line.timeouts = 0;
        line.pause = line.fullAt = 0;
    }
}

void
V3DJobs::end(IOReturn status, BroadcomV3D71DrawResult *result)
{
    const bool failed = status != kIOReturnSuccess;
    _events.add(result->failed == kBroadcomV3D71Moving ? V3DEvents::kCopying : result->failed == kBroadcomV3D71Computing ? V3DEvents::kComputing : result->failed == kBroadcomV3D71DrawBinning ? V3DEvents::kSorting
                                                                                                                     : V3DEvents::kDrawing,
                static_cast<uint32_t>(status), _began, v3dUptimeMicroseconds());
    if (result->failed != kBroadcomV3D71Moving) { // a unit that hangs is not the program's doing, and a copy says nothing of its other jobs
        judge(status, *result);
    }
    // a job that failed has no times, or not all, and a program that hangs the GPU is the one to be seen
    const uint64_t used = failed ? v3dUptimeMicroseconds() - _began : static_cast<uint64_t>(result->binMicroseconds) + result->renderMicroseconds;
    __atomic_fetch_add(&_client->usage.microseconds, used, __ATOMIC_RELAXED);
    _used = used;
    _statistics->job(result->binMicroseconds, result->renderMicroseconds, failed);
    const V3DGPU::Waits waits = _gpu->takeWaits();
    _statistics->waited(waits.count, waits.watched, waits.lateMicroseconds, waits.flushes, waits.flushMicroseconds);
    tellStrange();
    if (!failed) {
        result->failed = kBroadcomV3D71DrawDone;
        return;
    }
    result->result = static_cast<uint32_t>(status);
    result->faultAddress = _gpu->failure().address;
    result->coreStatus = _gpu->failure().coreStatus;
    result->queueStatus = _gpu->failure().queueStatus;
    reset(V3DRecovery::kTriesAtOnce);
    tellStrange();
}

/// Interrupts that should not be: the 1st, 2nd, 4th, 8th ... time
void
V3DJobs::tellStrange()
{
    const V3DGPU::Strange s = _gpu->takeStrange();
    if ((s.core | s.hub | s.stuckWith | s.afterReset | s.inReset) != 0) {
        _strangeTimes++;
        if ((_strangeTimes & (_strangeTimes - 1)) == 0) {
            v3dError("interrupts that nobody expects (time %u): core 0x%x, hub 0x%x; a line that stayed up with 0x%x; after a reset 0x%x; %u came during one",
                   _strangeTimes, s.core, s.hub, s.stuckWith, s.afterReset, s.inReset);
        }
    }
}

#pragma mark - Resets

/// The 1st, 2nd, 4th, 8th ... time in the log, and the last one always in the registry
void
V3DJobs::tellLine()
{
    _lineTimes++;
    const bool isLogged = (_lineTimes & (_lineTimes - 1)) == 0;
    for (unsigned i = 0; i < V3DLineNotes::kTexts; i++) {
        char text[V3DStatistics::kLineText];
        _lineNotes.print(i, text, sizeof(text));
        _statistics->lineText(i, text);
        if (isLogged) {
            v3dError("%s", text);
        }
    }
}

/// With the GPU, before a job: an interrupt line that is up without a reason. V3DGPU::examineLine() finds out why, and it may be quiet after
/// that. If it is not: a reset at once, another one later, and from then on only a try now and then. false: the GPU did not come back from
/// the reset.
bool
V3DJobs::listen()
{
    const uint64_t now = v3dUptimeMicroseconds();
    if (!_gpu->looksItself()) {
        if (_lineUp && now - _listened > kQuiet) {
            _lineUp = false;
            v3dError("the interrupt line is quiet again, %llu ms after it went up: try %u, %s", (now - _upSince) / 1000, _listens,
                   _byReset ? "a reset" : "by itself");
        }
        return true;
    }
    _gpu->look(); // for a fault since the job before
    if (!_lineUp) {
        _lineUp = true;
        _upSince = _listensNext = now;
        _listenPause = kListenPause;
        _listens = 0;
        _wasQuiet = false;
        v3dError("the interrupt line stays up although the GPU has nothing to tell, since job %llu: it is off, and the jobs are looked at instead",
               _statistics->lineUp());
        if (_gpu->lastReset().number != 0) {
            char text[240];
            _gpu->lastReset().print(text, sizeof(text));
            v3dError("before that, %s", text);
        }
    }
    if (now < _listensNext) {
        return true;
    }
    _listens++;
    _listened = now;
    _listensNext = now + _listenPause;
    _listenPause = _listenPause >= kLongestListenPause / 2 ? kLongestListenPause : 2 * _listenPause;
    const bool first = _listens == 1 || _wasQuiet; // quiet in between: this is another time, with a cause of its own
    bool quiet = first ? _gpu->examineLine(&_lineNotes) : _gpu->examineAgain(&_lineNotes, false) && _lineNotes.end != V3DLineNotes::kNotAsked;
    if (first) {
        _events.tell(&_lineNotes);
    }
    _byReset = !quiet && _listens <= 2;
    if (_byReset) {
        if (!reset(V3DRecovery::kTriesAtOnce)) {
            _gpu->listenAgain();
            return false;
        }
        quiet = _gpu->examineAgain(&_lineNotes, true);
    }
    const bool asks = _lineNotes.end != V3DLineNotes::kNotAsked;
    _wasQuiet = asks && quiet;
    if (asks && (first || quiet)) {
        tellLine();
    }
    if (quiet || !asks) {
        _gpu->listenAgain();
    }
    return true;
}

/// With the GPU, before a job: whether it can run one.
bool
V3DJobs::isReady()
{
    if (isBroken()) {
        return _recovery.isDue(v3dUptimeMicroseconds()) && reset(1);
    }
    if (!listen()) {
        return false;
    }
    if (_gpu->hasFaulted()) {
        // The job that did it was told as done. The next one is not to pay for it.
        _lateFaults++;
        if ((_lateFaults & (_lateFaults - 1)) == 0) {
            v3dError(_gpu->isStuck() ? "an interrupt did not go away after its job was over (time %u)" : "a bad address was found after its job was over (time %u)",
                   _lateFaults);
        }
        return reset(V3DRecovery::kTriesAtOnce);
    }
    return true;
}

/// With the GPU, before a job. kIOReturnOffline is told only of a GPU that did not come back from a reset: programs take it for one that is gone.
IOReturn
V3DJobs::prepare(V3DSpace *space)
{
    _used = 0;
    return isReady() ? activate(space) : kIOReturnOffline;
}

/// With a GPU that is ready: it is to see the memory of `space` and nothing else.
IOReturn
V3DJobs::activate(V3DSpace *space)
{
    if (space->serial == _active) { // its table is still loaded: only this function loads others
        // The GPU may not have answered when memory was given back after the job before, or tells only now of a bad address of that job. Neither is to be this one's fault.
        return (_gpu->followTables() && !_gpu->hasFaulted()) || reset(V3DRecovery::kTriesAtOnce) ? kIOReturnSuccess : kIOReturnOffline;
    }
    _active = 0;
    const uint64_t table = _memory->tables().load(space);
    if (table == 0) {
        return kIOReturnNoMemory;
    }
    // If it does not answer, or tells only now of a bad address of the job before, that is not to be this program's fault.
    if ((!_gpu->useTable(table) || _gpu->hasFaulted()) && !reset(V3DRecovery::kTriesAtOnce)) {
        return kIOReturnOffline;
    }
    _active = space->serial;
    return kIOReturnSuccess;
}

/// After a reset that followed a copy that failed, with the GPU in hand: whether the reset has stopped the unit. Nobody's memory is in the table that is loaded
/// now, so a unit that goes on meets a bad address. The first copies on a chip must not find out by what they write over.
bool
V3DJobs::watchCopyUnit()
{
    constexpr uint32_t kLooks = 10, kPause = 5000;
    uint32_t status = 0;
    for (uint32_t i = 0; i < kLooks; i++) {
        if (!_gpu->copyRests(&status)) {
            v3dError("the copy unit is not at rest %u ms after the reset (status 0x%x)", i * kPause / 1000, status);
            return false;
        }
        _gate.sleep(_gate.context, &_recovery, kPause); // nobody wakes it
    }
    v3dError("the copy unit is at rest after the reset (status 0x%x)", status);
    return true;
}

bool
V3DJobs::reset(unsigned tries)
{
    if (_copyIsUnsure) {
        const uint64_t table = _memory->tables().load(_own);
        if (table != 0) {
            _active = 0; // whoever comes next loads his own
            _gpu->willUseTable(table);
        }
    }
    for (;;) {
        const uint64_t began = v3dUptimeMicroseconds();
        IOReturn result = _gpu->recover();
        if (result == kIOReturnSuccess && _copyIsUnsure) {
            _copyIsUnsure = !watchCopyUnit();
            result = _copyIsUnsure ? kIOReturnStillOpen : result;
        }
        const uint64_t now = v3dUptimeMicroseconds();
        _events.add(V3DEvents::kReset, static_cast<uint32_t>(result), began, now);
        _statistics->reset(now, result == kIOReturnSuccess);
        if (result == kIOReturnSuccess) {
            if (_recovery.succeeded()) {
                v3dError("the GPU is back, after %u failures and %llu ms", _recovery.failures(), (now - _recovery.since()) / 1000);
            }
            return true;
        }
        if (--tries == 0) {
            if (result == kIOReturnStillOpen) {
                _recovery.giveUp();
                v3dError("the copy unit goes on after a reset: the GPU is not used any more until the next start");
                return false;
            }
            if (_recovery.failed(now)) {
                v3dError("the GPU does not come back from a reset (0x%x, failure %u): no jobs for %llu s, then another try", result,
                       _recovery.failures(), _recovery.wait() / 1000000);
            }
            return false;
        }
        _gate.sleep(_gate.context, &_recovery, V3DRecovery::kPause); // nobody wakes it
    }
}
