// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  Held.cpp
//
//  What the kext gives back, uses again and holds, by what is IN the memory: programs that make, wrap, free and draw in any order, share
//  surfaces, end in the middle of somebody's job, and a GPU that faults, hangs, does not answer, does not come back or whose line stays up. After
//  each step every word of all memory has to be what was written there last, by whoever had the memory: a page that went back to the system while the
//  GPU could still reach it, one that was given to somebody too early, or a job that found another's table shows there. And a job with nothing wrong
//  about it has to be done, whatever happened to the ones before it.
//

#include "Held.h"
#include <cstdlib>
#include <random>
#include <set>
#include "Bench.h"

namespace {

/// Memory of the machine's, scattered. The last who lets go gives it back to the system.
struct Thing {
    uint32_t tag;
    std::vector<uint32_t> units;
    int holds = 1;
    bool isSurface = false;
};

/// A Thing at addresses of a program's: BroadcomV3D71Mapping
struct Held {
    V3DMapping gpu;
    Thing *thing;
    bool wrapped, writable;
};

struct Program {
    V3DSpace *space;
    std::vector<Held *> has;
    uint32_t mark; // what its binners leave in the memory that they are lent
    unsigned lent = 0; // the most pieces that they have asked for
};

struct House : Bench {
    static constexpr uint32_t kUnits = Model::kProgramsBytes / kUnit, kWords = kUnit / 4, kAddresses = 40;
    static constexpr uint32_t kFree = 0xf4ee0000; // what the system writes over what it gets back
    static constexpr size_t kMostPrograms = 6;    // twice as many as there are tables

    std::mt19937 random;
    std::vector<uint32_t> truth = std::vector<uint32_t>(kUnits * kWords);
    std::map<uint32_t, uint32_t> perhaps; // a job that failed may have written this, by the word
    std::vector<uint32_t> free;
    std::map<uint32_t, uint32_t> copies; // the entries that the GPU has, by the unit
    std::vector<Program *> programs;
    std::vector<Thing *> surfaces; // what the system holds on to
    Program *running = nullptr;    // whose job is under way
    std::vector<uint8_t> lists;    // a drawing's, as the kernel sees them
    bool left = false;             // a program has ended whose memory waits for the next job
    bool sticks = false;           // the caches will not answer when they are emptied for another program's table
    uint32_t tags = 0, step = 0;
    struct { uint32_t done, failed, offline, refused, made, noSpace, ended, inside, lent, copied, quietly; } counts = {};

    explicit House(uint32_t seed) : Bench(0u - kAddresses * kUnit), random(seed)
    {
        for (uint32_t unit = 0; unit < kUnits; unit++) {
            free.push_back(unit);
            fill(unit, kFree | unit);
        }
        std::shuffle(free.begin(), free.end(), random);
        m.keepsWhatItReads = true;
        m.feedsBinner = true;
        m.borrower = [this] { return jobs.client(); };
        m.endsWhileWatched = any(8);
        m.asleep = any(2);
        if (any(2)) { // a machine whose memory was in pieces when the kext started: one table for all, or two
            memory.tables().removeAll();
            for (uint32_t i = 0, tables = 1 + below(2); i < tables; i++) {
                const Model::Block block = static_cast<Model::Block>(Model::kTable + i);
                Model::words(block).clear(V3DTables::kBytes);
                memory.tables().add(Model::words(block), Model::kTablePhysical + i * static_cast<uint64_t>(V3DTables::kBytes));
            }
        }
        m.wakes = [this] { return any(4); };
        m.configure();
        CHECK(m.gpu.initialize() == kIOReturnSuccess);
        m.gpu.askAtTheEnd();
        m.gpu.askLinesBy(&Model::askLine, &m, false);
        m.copied = [this](uint32_t entry) {
            const uint64_t at = (static_cast<uint64_t>(entry & 0xffffff) << 12) - Model::physical(Model::kPrograms);
            if (at < Model::kProgramsBytes) {
                copies[static_cast<uint32_t>(at / kUnit)]++;
            }
        };
        m.forgetting = [this] { copies.clear(); };
    }

    bool any(uint32_t of) { return random() % of == 0; }
    uint32_t below(size_t n) { return random() % static_cast<uint32_t>(n); }

#pragma mark The machine's memory

    std::atomic<uint32_t> &word(uint32_t at) { return m.cell(Model::kPrograms, 4 * at); }
    void
    write(uint32_t at, uint32_t value)
    {
        word(at) = truth[at] = value;
        perhaps.erase(at);
    }
    void
    fill(uint32_t unit, uint32_t value)
    {
        for (uint32_t at = unit * kWords; at < (unit + 1) * kWords; at++) {
            write(at, value);
        }
    }
    void
    check()
    {
        for (uint32_t at = 0; at < truth.size(); at++) {
            const uint32_t has = word(at);
            if (has != truth[at]) {
                const auto may = perhaps.find(at);
                if (may == perhaps.end() || may->second != has) {
                    printf("step %u: word %u of unit %u is 0x%x and not 0x%x\n", step, at % kWords, at / kWords, has, truth[at]);
                    CHECK(!"memory is what was written there");
                }
                truth[at] = has;
            }
        }
        perhaps.clear();
    }

    /// A program's table has what the program has, and nothing of another's or of an earlier time.
    void
    checkTables()
    {
        unsigned borrowers[4] = {};
        for (const Program *p : programs) {
            for (unsigned i = 0; i < 4 && p->space->table != 0; i++) {
                if (m.entry(p->space, 0x01800000 + i * (2 << 20)) != 0) {
                    CHECK(i < p->lent && ++borrowers[i] == 1);
                }
            }
            if (p->space->table == 0 || memory.isWaiting(p->space)) {
                continue;
            }
            std::map<uint32_t, uint64_t> entries;
            for (const Held *held : p->has) {
                for (uint32_t i = 0; i < held->thing->units.size(); i++) {
                    entries[held->gpu.address / kUnit + i] = Model::physical(Model::kPrograms) + held->thing->units[i] * static_cast<uint64_t>(kUnit);
                }
            }
            for (uint32_t unit = 0; unit < kAddresses; unit++) {
                const uint32_t address = 0u - (unit + 1) * kUnit, entry = m.entry(p->space, address);
                const auto has = entries.find(address / kUnit);
                CHECK(has == entries.end() ? entry == 0 : (static_cast<uint64_t>(entry & 0xffffff) << 12) == has->second);
            }
        }
    }

    Thing *
    take(uint32_t units, bool isSurface)
    {
        if (free.size() < units) {
            return nullptr;
        }
        Thing *thing = new Thing{ .tag = ++tags, .isSurface = isSurface };
        for (uint32_t i = 0; i < units; i++) {
            thing->units.push_back(free.back());
            free.pop_back();
            fill(thing->units.back(), 0);
        }
        return thing;
    }
    void
    drop(Thing *thing)
    {
        if (--thing->holds != 0) {
            return;
        }
        for (uint32_t unit : thing->units) {
            CHECK(copies[unit] == 0); // or the GPU could still write there
            fill(unit, kFree | unit);
            free.insert(free.begin() + below(free.size() + 1), unit);
        }
        delete thing;
    }
    /// BroadcomV3D71Accelerator::letGo()
    void
    letGo(V3DMapping *forgotten)
    {
        while (forgotten != nullptr) {
            Held *held = static_cast<Held *>(forgotten->owner);
            forgotten = forgotten->next;
            drop(held->thing);
            delete held;
        }
    }

#pragma mark What programs do

    Program *anybody() { return programs.empty() ? nullptr : programs[below(programs.size())]; }

    void
    begin()
    {
        if (programs.size() >= kMostPrograms) {
            return;
        }
        Model::allocations = any(4) ? static_cast<int>(below(4)) : -1;
        V3DSpace *space = memory.openSpace();
        Model::allocations = -1;
        if (space == nullptr) {
            return;
        }
        const V3DScene &s = v3dSmallScene; // all have the scene, and none may write its list
        CHECK(memory.tables().map(space, s.base, Model::physical(Model::kWork), s.workBytes(), false) == kIOReturnSuccess);
        CHECK(memory.tables().map(space, s.target, Model::physical(Model::kPicture), s.targetBytes(), true) == kIOReturnSuccess);
        programs.push_back(new Program{ .space = space, .mark = 0xb0000000 | ++tags });
    }

    /// As BroadcomV3D71Accelerator::mapForGPU()
    void
    make(Program *p)
    {
        const bool wraps = any(2);
        Thing *thing = nullptr;
        if (wraps && !surfaces.empty() && !any(4)) {
            thing = surfaces[below(surfaces.size())];
            thing->holds++;
        } else {
            thing = take(1 + below(5), false);
        }
        if (thing == nullptr) {
            return;
        }
        Held *held = new Held{ .thing = thing, .wrapped = wraps, .writable = !wraps || !any(3) };
        held->gpu.owner = held;
        held->gpu.made = !wraps;
        const uint32_t bytes = static_cast<uint32_t>(thing->units.size()) * kUnit;
        IOReturn result = memory.reserve(p->space, &held->gpu, bytes);
        if (result == kIOReturnNoSpace && memory.isWaiting(p->space) && !jobs.isBroken() && running == nullptr) {
            letGo(turn());
            result = memory.reserve(p->space, &held->gpu, bytes);
        }
        if (result != kIOReturnSuccess) {
            counts.noSpace++;
            drop(thing);
            delete held;
            return;
        }
        const bool runsOut = any(8);
        Model::allocations = runsOut ? 0 : -1;
        for (uint32_t i = 0; i < thing->units.size() && result == kIOReturnSuccess; i++) {
            result = memory.enter(held->gpu, i * kUnit, Model::physical(Model::kPrograms) + thing->units[i] * static_cast<uint64_t>(kUnit), kUnit, held->writable);
        }
        Model::allocations = -1;
        CHECK(result == kIOReturnSuccess || (runsOut && result == kIOReturnNoMemory)); // what was there is not there any more
        if (result != kIOReturnSuccess) { // half of it is there
            counts.refused++;
            unmake(held, nullptr);
            return;
        }
        counts.made++;
        p->has.push_back(held);
    }

    /// As BroadcomV3D71Accelerator::unmapFromGPU()
    void
    unmake(Held *held, Program *p)
    {
        const bool waits = p != nullptr && held->wrapped && p != running; // (the test has one thread: it cannot wait for its own job)
        if (memory.retire(&held->gpu) || waits) {
            letGo(forget(p != nullptr ? p->space : nullptr, waits ? &held->gpu : nullptr));
        }
    }

    void
    give(Program *p)
    {
        if (!p->has.empty()) {
            const uint32_t i = below(p->has.size());
            Held *held = p->has[i];
            p->has.erase(p->has.begin() + i);
            unmake(held, p);
        }
    }

    /// As BroadcomV3D71UserClient::stop() and free(). In the middle of its own job it frees all that it has, and ends later.
    void
    end(Program *p)
    {
        for (Held *held : p->has) {
            memory.retire(&held->gpu);
        }
        p->has.clear();
        if (p == running) {
            return;
        }
        if (running == nullptr && !any(4)) {
            letGo(turn());
        } else {
            left = true;
        }
        memory.closeSpace(p->space);
        programs.erase(std::find(programs.begin(), programs.end(), p));
        delete p;
        counts.ended++;
    }

    void
    writes(Program *p, const std::set<const Thing *> &busy)
    {
        if (p->has.empty()) {
            return;
        }
        const Held *held = p->has[below(p->has.size())];
        if (!busy.contains(held->thing)) {
            for (int i = 0; i < 20; i++) {
                write(held->thing->units[below(held->thing->units.size())] * kWords + below(kWords), random());
            }
        }
    }

    void
    surface()
    {
        if (surfaces.size() < 4) {
            if (Thing *thing = take(1 + below(5), true)) {
                surfaces.push_back(thing);
            }
        } else {
            const uint32_t i = below(surfaces.size());
            Thing *thing = surfaces[i];
            surfaces.erase(surfaces.begin() + i);
            drop(thing); // who has wrapped it has it still
        }
    }

    /// Anything but a job. While one runs: with the gate open.
    void
    anything(const std::set<const Thing *> &busy)
    {
        Program *p = anybody();
        switch (below(12)) {
        case 0: return begin();
        case 1: return surface();
        case 2: return p != nullptr && any(2) ? end(p) : void();
        case 3: case 4: case 5: case 6: return p != nullptr ? make(p) : void();
        case 7: case 8: return p != nullptr ? give(p) : void();
        default: return p != nullptr ? writes(p, busy) : void();
        }
    }

#pragma mark Jobs

    /// Something is wrong with the GPU, or will be when it is asked next, and that is no job's doing.
    bool isDisturbed() { return m.held[0].hold != Model::kFree || m.held[1].hold != Model::kFree || m.resetsUntilQuiet != 0 || needsAReset(); }
    bool
    needsAReset()
    {
        return m.stuckForgets != 0 || m.stuckFlushes != 0
            || (m.running && ((m.cell(Model::kHub, 0x1200) & 1 << 7) != 0 || (m.cell(Model::kHub, 0x50) & 7 << 3) != 0 || m.gpu.hasFaulted()));
    }

    struct Access {
        uint32_t address, word;
        bool stores;
        uint32_t value;
    };
    enum Kind { kGood, kFaults, kFaultsLate, kHangs, kIsLost, kForbidden, kKinds };

    void
    inside(const std::set<const Thing *> &busy)
    {
        if (m.endsWhileWatched) {
            return; // the thread that looks has the gate
        }
        gate.unlock();
        for (uint32_t i = below(4); i > 0; i--) {
            counts.inside++;
            anything(busy);
        }
        gate.lock();
        if (any(4)) {
            m.forgetsByItself(); // the GPU may read the entries again at any time
            copies.clear();
        }
    }

    /// A flush of the caches that nobody waits for, before a job of the same program, is found by that job itself. So it is another's.
    void
    before(const Program *p)
    {
        sticks |= std::exchange(m.stuckFlushes, 0) != 0; // the job before did not get as far
        const uint64_t table = Model::kTablePhysical + (p->space->table - 1) * static_cast<uint64_t>(V3DTables::kBytes);
        if (sticks && (p->space->table == 0 || (m.running && m.cell(Model::kHub, 0x1204) != table / V3DTables::kPage))) {
            m.stuckFlushes = 1;
            sticks = false;
        }
    }

    /// What is known before a job of what may come of it, and after
    void
    judge(const BroadcomV3D71DrawResult &result, IOReturn wanted, const std::vector<Access> &accesses, bool wasBroken, bool disturbed, unsigned failing, bool asks = false)
    {
        const bool resets = wanted != kIOReturnSuccess || disturbed || wasBroken || m.gpu.looksItself() || m.resetsUntilQuiet != 0;
        const bool maybeOffline = wasBroken || (resets && failing >= V3DRecovery::kTriesAtOnce);
        if (result.failed == kBroadcomV3D71DrawDone) {
            CHECK(wanted == kIOReturnSuccess);
            for (const Access &a : accesses) {
                if (a.stores) {
                    truth[a.word] = a.value;
                }
            }
            counts.done++;
            counts.quietly += disturbed;
        } else if (result.result == static_cast<uint32_t>(kIOReturnOffline)) {
            if (!maybeOffline) {
                printf("step %u: no GPU for a job, though it was not broken (disturbed %d, wanted 0x%x, %u resets that fail were left, the line %d %u)\n", step, disturbed, wanted, failing, m.gpu.looksItself(), m.resetsUntilQuiet);
                for (const std::string &line : m.log) { printf("%s\n", line.c_str()); }
            }
            CHECK(maybeOffline); // nothing ran
            counts.offline++;
        } else if (asks && result.result == static_cast<uint32_t>(kIOReturnNotResponding)) {
            counts.failed++; // the memory unit was asked in the middle of the job: for the memory that its binner was lent, or as the table changed between the two halves
        } else {
            if (result.result != static_cast<uint32_t>(wanted)) {
                printf("step %u: a job that should end with 0x%x ended with 0x%x at %u (disturbed %d)\n", step, wanted, result.result, result.failed, disturbed);
            }
            CHECK(result.result == static_cast<uint32_t>(wanted));
            for (const Access &a : accesses) {
                if (a.stores) {
                    perhaps[a.word] = a.value;
                }
            }
            counts.failed++;
        }
    }

    /// Words of a program's memory, read and written in any order
    std::vector<Access>
    choose(Program *p, std::set<const Thing *> *busy)
    {
        std::vector<Access> accesses;
        for (uint32_t i = p->has.empty() ? 0 : below(12); i > 0; i--) {
            const Held *held = p->has[below(p->has.size())];
            const uint32_t unit = below(held->thing->units.size()), at = below(kWords);
            accesses.push_back({ held->gpu.address + unit * kUnit + 4 * at, held->thing->units[unit] * kWords + at, held->writable && any(2), static_cast<uint32_t>(random()) });
            busy->insert(held->thing);
        }
        return accesses;
    }

    void
    compute(Program *p)
    {
        std::set<const Thing *> busy;
        std::vector<Access> accesses = choose(p, &busy);
        const Kind kind = any(2) ? kGood : static_cast<Kind>(below(kKinds));
        if ((kind == kHangs || kind == kFaults) && any(4)) {
            m.failingResets = V3DRecovery::kTriesAtOnce + below(4); // it does not come back from this one
        }
        before(p);
        const bool wasBroken = jobs.isBroken(), disturbed = isDisturbed();
        const unsigned failing = m.failingResets + m.stuckForgets;
        const Held *only = nullptr; // memory that the program may read, and the job writes to
        for (const Held *held : p->has) {
            only = kind == kForbidden && !held->writable ? held : only;
        }
        bool ran = false;
        const Held *touched = nullptr;
        m.hangs = kind == kHangs;
        m.loses = kind == kIsLost ? 1 << 6 : 0;
        m.program = [&] {
            ran = true;
            for (uint32_t at = 0; at < V3DTables::kPage; at += 4) {
                CHECK(m.cell(Model::kScratch, at) == 0); // what somebody wrote to a bad address, and this program would read from one
            }
            std::map<uint32_t, uint32_t> stored; // by the word, whatever its address
            for (size_t i = 0; i < accesses.size(); i++) {
                if (i == accesses.size() / 2) {
                    inside(busy);
                    if (!p->has.empty() && !busy.contains(p->has.back()->thing)) { // the program has just told the job of it, by memory that both have
                        const Held *held = p->has.back();
                        const auto knows = m.translations.find(held->gpu.address / V3DTables::kPage);
                        uint32_t value = 0;
                        touched = held;
                        CHECK((knows != m.translations.end() && knows->second == 0) || // it looked there before
                               (m.load(held->gpu.address, &value) && value == truth[held->thing->units[0] * kWords]));
                    }
                }
                const Access &a = accesses[i];
                if (a.stores) {
                    m.store(a.address, a.value);
                    stored[a.word] = a.value;
                    continue;
                }
                uint32_t value = 0;
                CHECK(m.load(a.address, &value)); // also what the program has given back meanwhile
                if (stored.count(a.word) == 0) {
                    CHECK(value == truth[a.word]);
                }
            }
            if (kind == kFaults) {
                uint64_t physical;
                CHECK(!m.translate(kNowhere, any(2), &physical));
            } else if (kind == kFaultsLate) {
                m.store(kNowhere, 1);
            } else if (only != nullptr) {
                m.store(only->gpu.address + 4 * below(kWords), 0xbad);
            }
            uint32_t looked = below(8); // it may have looked where nothing is, and remembers that: where the next memory will be
            for (uint32_t i = 0; i < kAddresses && looked != 0; i++) {
                const uint32_t address = 0u - (kAddresses - i) * kUnit;
                if (m.entry(p->space, address) == 0) {
                    m.translations.emplace(address / V3DTables::kPage, 0);
                    looked--;
                }
            }
        };
        running = p;
        V3DMapping *forgotten = nullptr;
        const uint64_t began = m.microseconds;
        const uint32_t resetsBefore = m.triedResets;
        const BroadcomV3D71DrawResult result = Bench::compute(p->space, 0, &forgotten);
        if (result.failed == kBroadcomV3D71DrawDone && kind == kGood && !disturbed && m.triedResets == resetsBefore) {
            if (m.microseconds - began >= 100000) {
                printf("step %u: a job was told %llu us late (the kext's way of waiting %d, watched %d, line off %d, resets until it is quiet %u, disturbed %d)\n", step,
                       static_cast<unsigned long long>(m.microseconds - began), m.asleep, m.endsWhileWatched, m.gpu.looksItself(), m.resetsUntilQuiet, disturbed);
            }
            CHECK(m.microseconds - began < 100000); // whether its interrupt comes or the line is off: it is not found when its time is over
        }
        running = nullptr;
        m.hangs = false;
        m.loses = 0;
        const IOReturn wanted = kind == kFaults || kind == kFaultsLate || only != nullptr ? kIOReturnVMError : kind == kHangs ? kIOReturnTimeout : kIOReturnSuccess;
        CHECK(ran || result.result == static_cast<uint32_t>(kIOReturnOffline) || disturbed);
        judge(result, wanted, accesses, wasBroken, disturbed, failing);
        letGo(forgotten);
        if (const auto at = std::find(p->has.begin(), p->has.end(), touched); at != p->has.end() && jobs.isBroken()) {
            Held *held = *at; // no job was told of it when it began, and the GPU may know of it all the same
            p->has.erase(at);
            unmake(held, p);
        }
    }

    void
    draw(Program *p)
    {
        const V3DScene &s = v3dSmallScene;
        BroadcomV3D71Draw draw = { s.binStart, s.binEnd, s.tileState, s.tileLists, s.end - s.tileLists, s.renderStart, s.renderEnd, 0 };
        // Half of them are looked through between the two halves, and some have nothing to draw then. (The kernel's view of the lists is memory of the test's.)
        const bool looks = any(2), empty = looks && any(2), badAddress = any(8);
        V3DTiles tiles;
        if (looks) {
            lists.assign(s.end - s.base, 0xa5);
            draw.renderEnd += 3;
            draw.handle = draw.groupWidth = draw.groupHeight = draw.tilesDown = draw.bottom = 1;
            draw.tilesAcross = draw.right = 2;
            draw.tileListBytes = 128;
            draw.coordinates = s.renderEnd - 4;
            CHECK(tiles.open(draw, lists.data(), s.base, static_cast<uint32_t>(lists.size())));
            m.brought = [&] {
                lists[s.tileLists - s.base] = 18; // it goes back, with nothing in it
                lists[s.tileLists - s.base + 128] = empty ? 18 : 56;
            };
        }
        before(p);
        const bool wasBroken = jobs.isBroken(), disturbed = isDisturbed();
        const unsigned failing = m.failingResets + m.stuckForgets, wants = any(2) ? below(7) : 0;
        const bool hangs = any(8);
        m.binnerWantsMore = wants;
        m.spareMark = p->mark;
        m.foundInSpare = 0;
        m.hangs = hangs;
        const bool runsOut = wants != 0 && any(6);
        bool told = false;
        m.during = [&] {
            inside({});
            if (badAddress && !std::exchange(told, true)) {
                m.store(kNowhere, 1); // by the binner's half
            }
            Model::allocations = runsOut ? 0 : -1; // for the entries of what the binner is lent
        };
        running = p;
        BroadcomV3D71DrawResult result;
        V3DPlace place;
        jobs.queue(p->space, &place);
        gate.lock();
        V3DMapping *forgotten = jobs.draw(p->space, draw, tiles, &result, &place);
        gate.unlock();
        const bool ranOut = runsOut && Model::allocations != 0;
        Model::allocations = -1;
        running = nullptr;
        m.during = nullptr;
        m.brought = nullptr;
        m.hangs = false;
        CHECK(m.foundInSpare == 0 || m.foundInSpare == p->mark); // nothing of another's
        counts.lent += wants != 0;
        p->lent = std::max(p->lent, wants);
        judge(result, wants > V3DGPU::kMostOverflows || ranOut ? kIOReturnNoSpace : badAddress && (looks || !hangs) ? kIOReturnVMError : hangs && !empty ? kIOReturnTimeout : kIOReturnSuccess, {}, wasBroken, disturbed, failing, disturbed && (wants != 0 || looks));
        m.binnerWantsMore = 0;
        letGo(forgotten);
    }

    /// 40 x 128 pixels of 4 bytes, from rows of 512: four units into two
    void
    copy(Program *p)
    {
        const Held *from = nullptr, *to = nullptr;
        for (const Held *held : p->has) {
            if (held->thing->units.size() >= 4 && from == nullptr) {
                from = held;
            } else if (held->thing->units.size() >= 2 && held->writable) {
                to = held;
            }
        }
        if (from == nullptr || to == nullptr || from->thing == to->thing || !jobs.copies()) {
            return;
        }
        const BroadcomV3D71Move move = { .from = from->gpu.address, .to = to->gpu.address, .width = 40, .height = 128, .rowBytes = 512, .paddedHeight = 128, .pixelBytes = 4, .layout = kBroadcomV3D71MoveUIF };
        std::vector<Access> accesses;
        for (uint32_t y = 0; y < 128; y++) {
            for (uint32_t x = 0; x < 40; x++) {
                const uint32_t at = x / 32 * kUnit + y / 8 * 1024 + x % 32 / 8 * 256 + (y % 8 / 4 * 2 + x % 8 / 4) * 64 + (y % 4 * 4 + x % 4) * 4, source = y * 512 + 4 * x;
                accesses.push_back({ 0, to->thing->units[at / kUnit] * kWords + at % kUnit / 4, true, truth[from->thing->units[source / kUnit] * kWords + source % kUnit / 4] });
            }
        }
        const std::set<const Thing *> busy = { from->thing, to->thing };
        before(p);
        const bool wasBroken = jobs.isBroken(), disturbed = isDisturbed(), hangs = any(40);
        const unsigned failing = m.failingResets + m.stuckForgets;
        m.copyHangs = hangs;
        if (hangs && any(6)) {
            m.copyStatus = [this] { return m.resets != 0 ? 1 + m.resets : 0; }; // it goes on after the reset: the end of all jobs
        }
        m.copying = [&] { inside(busy); };
        running = p;
        BroadcomV3D71DrawResult result;
        gate.lock();
        V3DMapping *forgotten = jobs.move(p->space, move, &result);
        gate.unlock();
        running = nullptr;
        m.copying = nullptr;
        m.copyHangs = false;
        counts.copied++;
        judge(result, hangs ? kIOReturnTimeout : kIOReturnSuccess, accesses, wasBroken, disturbed, failing);
        letGo(forgotten);
    }

    /// Between two jobs something goes wrong with the GPU, which is nobody's doing.
    void
    disturb()
    {
        if (jobs.isBroken() || m.gpu.isInReset()) {
            return;
        }
        uint64_t physical;
        switch (below(5)) {
        case 0:
            if (m.running && !m.gpu.hasFaulted()) {
                CHECK(!m.translate(kNowhere, true, &physical)); // an address of the job before, found late
            }
            break;
        case 1:
            m.stuckForgets = 1;
            break;
        case 2:
            sticks = true;
            break;
        case 3:
            m.held[below(2)] = { any(3) ? Model::kUntilCleared : any(2) ? Model::kUntilLetGo : Model::kUntilTime, m.microseconds + below(8000000) }; // a line that is up for another cause
            break;
        default:
            if (m.resetsUntilQuiet == 0) {
                m.resetsUntilQuiet = 1 + below(4);
            }
            break;
        }
    }

    void
    run(uint32_t steps)
    {
        for (step = 0; step < steps; step++) {
            m.microseconds += any(8) ? 1000000ull * below(100) : below(1000);
            if (any(12)) {
                disturb();
            }
            if (m.failingResets == 0 && any(40)) {
                m.failingResets = below(8);
            }
            if (jobs.isBroken()) {
                m.microseconds += below(8) * 1000000ull;
            }
            Program *p = anybody();
            const uint32_t what = below(8), jobsBefore = counts.done;
            if (p == nullptr || what < 4) {
                anything({});
            } else if (what < 6) {
                compute(p);
            } else if (what == 6) {
                draw(p);
            } else {
                copy(p);
            }
            left = left && counts.done == jobsBefore;
            CHECK(!held && (left || jobs.isBroken() || needsAReset() || !memory.isWaiting()));
            check();
            checkTables();
        }
    }

    ~House()
    {
        m.failingResets = m.resetsUntilQuiet = m.stuckForgets = m.stuckFlushes = 0;
        m.microseconds += 200 * 1000000ull;
        m.program = [] {};
        V3DMapping *forgotten = nullptr;
        bool ended = false;
        if (Bench::compute(one, 0, &forgotten).failed != kBroadcomV3D71DrawDone) { // unless the copy unit has ended it all
            CHECK(jobs.isBroken() && !jobs.copies());
            ended = true;
        }
        letGo(forgotten);
        while (!programs.empty()) {
            end(programs.back());
        }
        letGo(turn());
        if (ended) { // BroadcomV3D71Accelerator::tearDown(): after a last reset the GPU knows of nothing
            copies.clear();
            letGo(memory.forget(true, [] { return true; }));
        }
        while (!surfaces.empty()) {
            drop(surfaces.back());
            surfaces.pop_back();
        }
        check();
        CHECK(memory.use().given == 0 && memory.use().spaces == 2 && free.size() == kUnits);
    }
};

} // namespace

#if __has_feature(thread_sanitizer)
constexpr uint32_t kOrders = 1; // there is one thread, and it takes long
#else
constexpr uint32_t kOrders = 5;
#endif

/// HELDSEED and HELDROUNDS: another order than the first, and more of them (tools/held.sh)
void
whatIsHeldIsWhatWasWritten()
{
    const char *seed = getenv("HELDSEED"), *rounds = getenv("HELDROUNDS");
    const uint32_t first = seed != nullptr ? static_cast<uint32_t>(atoi(seed)) : 1, count = rounds != nullptr ? static_cast<uint32_t>(atoi(rounds)) : kOrders;
    for (uint32_t i = first; i < first + count; i++) {
        House h(i);
        printf("    order %u: ", i);
        fflush(stdout);
        h.run(1000);
        const auto &c = h.counts;
        printf("%u jobs done, %u of them after something that was nobody's doing, %u failed, %u without a GPU; %u drawings that were lent memory, %u copies; %u pieces of memory made, "
               "%u without addresses, %u refused half way; %u programs ended; %u things while a job ran; %u resets of %u\n",
               c.done, c.quietly, c.failed, c.offline, c.lent, c.copied, c.made, c.noSpace, c.refused, c.ended, c.inside, h.m.resets, h.m.triedResets);
    }
}
