// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  Street.cpp
//
//  As Held.cpp, with programs of two threads each that do it all at once: one frees what the other's job is using, or closes the connection in the middle of
//  it, and then uses its own memory for something else. Surfaces belong to nobody and are drawn into by one program after the other. A page that
//  somebody gets has to be as the system left it, and one that a program has got back must not change any more.
//

#include "Held.h"
#include <cstdlib>
#include <memory>
#include <random>
#include "Bench.h"
#include "V3DHandles.h"

namespace {

constexpr uint32_t kUnits = Model::kProgramsBytes / kUnit, kAddresses = 24;
constexpr uint32_t kSamples = 64, kStep = kUnit / 4 / kSamples; // words of a unit that are looked at
constexpr uint32_t kFree = 0xf4ee0000;

struct Street;

struct Piece {
    Street *street = nullptr;
    void retain() { holds++; }
    void release();
    uint32_t handle = 0;
    std::vector<uint32_t> units;
    std::vector<uint32_t> truth; // of kSamples words for each unit
    V3DMapping gpu;
    bool wrapped = false;
    std::atomic<int> holds = 1;     // of the memory: of a call that is at work with it, the table's, and the GPU's
    std::shared_ptr<Piece> self;    // until nobody holds the memory
    // with the program's lock: how the program itself keeps its books
    bool used = false;              // by a job that waits or runs
    std::atomic<bool> runs = false; // and it runs
};
using Has = std::shared_ptr<Piece>;

struct Owner {
    V3DSpace *space = nullptr;
    V3DHandles<Piece> handles;
    std::mutex lock; // for the rest
    std::vector<Has> has;
    int calls = 0; // that are under way
    std::atomic<bool> closes = false;
};

struct Surface {
    std::mutex lock; // whose job may use it: programs tell each other when a surface is finished
    std::vector<uint32_t> units, truth;
};

enum Kind { kGood, kFaults, kFaultsLate, kHangs };

/// What a job is told
struct Order {
    struct Access {
        uint32_t address, at; // the place in `truth`
        Piece *piece;
        bool stores;
        uint32_t value, before;
    };
    Owner *owner = nullptr;
    Kind kind = kGood;
    std::vector<Access> accesses;
    std::vector<Has> pieces;
    uint32_t pauses = 0;
    unsigned failingResets = 0; // after it, if it hangs: the GPU may be gone for a while
};

struct Street : Bench {
    static constexpr int kOwners = 5, kThreads = 2; // more programs than tables
    Owner owners[kOwners];
    Surface surfaces[2];
    Order orders[kOwners * kThreads];
    std::mutex pool;
    std::vector<uint32_t> free;
    std::atomic<uint32_t> copies[kUnits] = {}; // entries that the GPU has
    std::atomic<uint32_t> done = 0, failed = 0, offline = 0, cut = 0, closed = 0, freedInAJob = 0, made = 0, drawn = 0;

    Street() : Bench(0u - kAddresses * kUnit)
    {
        for (uint32_t unit = 0; unit < kUnits; unit++) {
            free.push_back(unit);
            fill({ unit }, [](uint32_t of, uint32_t) { return kFree | of; });
        }
        for (Surface &s : surfaces) {
            s.units = take(2);
            s.truth.assign(2 * kSamples, 0);
        }
        m.keepsWhatItReads = true;
        m.gpu.askAtTheEnd();
        m.copied = [this](uint32_t entry) {
            const uint64_t at = (static_cast<uint64_t>(entry & 0xffffff) << 12) - Model::physical(Model::kPrograms);
            if (at < Model::kProgramsBytes) {
                copies[at / kUnit]++;
            }
        };
        m.forgetting = [this] {
            for (std::atomic<uint32_t> &copy : copies) {
                copy = 0;
            }
        };
        m.program = [this] { run(orders[m.cell(Model::kCore, 0x948)]); };
        for (Owner &o : owners) {
            CHECK(o.handles.allocate());
            o.space = memory.openSpace(&o);
        }
    }

#pragma mark The machine's memory

    static uint64_t physical(uint32_t unit) { return Model::physical(Model::kPrograms) + unit * static_cast<uint64_t>(kUnit); }
    std::atomic<uint32_t> &word(const std::vector<uint32_t> &units, uint32_t at) { return m.cell(Model::kPrograms, units[at / kSamples] * kUnit + at % kSamples * kStep * 4); }
    template <typename Value>
    void
    fill(const std::vector<uint32_t> &units, Value value)
    {
        for (uint32_t at = 0; at < units.size() * kSamples; at++) {
            word(units, at) = value(units[at / kSamples], at);
        }
    }
    std::vector<uint32_t>
    take(uint32_t count)
    {
        std::vector<uint32_t> units;
        {
            const std::lock_guard<std::mutex> lock(pool);
            if (free.size() < count) {
                return units;
            }
            units.assign(free.end() - count, free.end());
            free.resize(free.size() - count);
        }
        for (uint32_t at = 0; at < count * kSamples; at++) {
            CHECK(word(units, at) == (kFree | units[at / kSamples])); // or somebody wrote there after it was given back
            word(units, at) = 0;
        }
        return units;
    }
    void
    drop(Piece *piece)
    {
        if (--piece->holds != 0) {
            return;
        }
        for (uint32_t unit : piece->units) {
            CHECK(copies[unit] == 0);
        }
        fill(piece->units, [](uint32_t unit, uint32_t) { return kFree | unit; });
        {
            const std::lock_guard<std::mutex> lock(pool);
            free.insert(free.begin(), piece->units.begin(), piece->units.end());
        }
        const Has last = std::move(piece->self);
    }
    void
    letGo(V3DMapping *forgotten)
    {
        while (forgotten != nullptr) {
            V3DMapping *next = forgotten->next;
            static_cast<Piece *>(forgotten->owner)->release();
            forgotten = next;
        }
    }

#pragma mark Calls into the kext

    bool
    enter(Owner &o)
    {
        const std::lock_guard<std::mutex> lock(o.lock);
        if (o.closes) {
            return false;
        }
        o.calls++;
        return true;
    }
    void
    leave(Owner &o)
    {
        const std::lock_guard<std::mutex> lock(o.lock);
        o.calls--;
    }

    /// BroadcomV3D71Accelerator::mapForGPU()
    bool
    map(Owner &o, V3DMapping *gpu, const std::vector<uint32_t> &units, bool writable)
    {
        const uint32_t bytes = static_cast<uint32_t>(units.size()) * kUnit;
        IOReturn result = memory.reserve(o.space, gpu, bytes);
        if (result == kIOReturnNoSpace && memory.isWaiting(o.space)) {
            letGo(turn());
            result = memory.reserve(o.space, gpu, bytes);
        }
        if (result == kIOReturnSuccess) {
            static_cast<Piece *>(gpu->owner)->retain(); // until letGo()
        }
        for (uint32_t i = 0; i < units.size() && result == kIOReturnSuccess; i++) {
            CHECK(memory.enter(*gpu, i * kUnit, physical(units[i]), kUnit, writable) == kIOReturnSuccess);
        }
        return result == kIOReturnSuccess;
    }
    /// BroadcomV3D71Accelerator::unmapFromGPU()
    void
    unmap(Owner &o, V3DMapping *gpu, bool wrapped)
    {
        if (memory.retire(gpu) || wrapped) {
            letGo(forget(o.space, wrapped ? gpu : nullptr));
        }
    }

    void
    make(Owner &o, std::mt19937 &random)
    {
        const Has piece = std::make_shared<Piece>();
        piece->units = take(1 + random() % 3);
        if (piece->units.empty()) {
            return;
        }
        piece->street = this;
        piece->self = piece;
        piece->wrapped = random() % 2;
        piece->gpu.owner = piece.get();
        for (uint32_t at = 0; at < piece->units.size() * kSamples; at++) {
            piece->truth.push_back(random());
            word(piece->units, at) = piece->truth.back();
        }
        if (map(o, &piece->gpu, piece->units, true)) {
            made++;
            // BroadcomV3D71UserClient::adopt()
            if (o.handles.add(piece.get(), &piece->handle) == V3DHandles<Piece>::kAdded) {
                const std::lock_guard<std::mutex> lock(o.lock);
                o.has.push_back(piece); // of a connection that has been closed since it has the number of nothing
            } else {
                CHECK(o.closes);
                unmap(o, &piece->gpu, false);
            }
        }
        piece->release();
    }

    void
    give(Owner &o, std::mt19937 &random)
    {
        Has piece;
        {
            const std::lock_guard<std::mutex> lock(o.lock);
            size_t best = o.has.size();
            for (size_t i = 0; i < o.has.size(); i++) { // the best is one that a job has just now. One whose job still waits has to stay
                if (o.has[i]->runs || (best == o.has.size() && !o.has[i]->used)) {
                    best = i;
                }
            }
            if (best < o.has.size()) {
                piece = o.has[best];
                o.has.erase(o.has.begin() + static_cast<long>(best));
            }
        }
        if (piece == nullptr || o.handles.take(piece->handle) == nullptr) { // the connection closes: it has given it back
            CHECK(piece == nullptr || o.closes);
            return;
        }
        freedInAJob += piece->runs;
        unmap(o, &piece->gpu, piece->wrapped);
        if (piece->wrapped) { // it is the program's again, for whatever it likes
            CHECK(!piece->runs);
            const uint32_t mark = static_cast<uint32_t>(random());
            fill(piece->units, [&](uint32_t, uint32_t at) { return mark + at; });
            for (int i = 0; i < 20; i++) {
                std::this_thread::yield();
            }
            for (uint32_t at = 0; at < piece->units.size() * kSamples; at++) {
                CHECK(word(piece->units, at) == mark + at);
            }
        }
        piece->release();
    }

    /// BroadcomV3D71UserClient::discardAll(), while the other thread is in a call; and free() once it is not
    void
    close(Owner &o)
    {
        {
            const std::lock_guard<std::mutex> lock(o.lock);
            if (o.closes.exchange(true)) {
                return;
            }
        }
        const bool any = o.handles.closeAll([] {}, [this](Piece *piece) {
            memory.retire(&piece->gpu);
            piece->release();
        });
        if (any) {
            letGo(turn());
        }
        for (;;) {
            {
                const std::lock_guard<std::mutex> lock(o.lock);
                if (o.calls == 0) {
                    break;
                }
            }
            std::this_thread::yield();
        }
        memory.closeSpace(o.space);
        o.handles.destroy();
        const std::lock_guard<std::mutex> lock(o.lock);
        o.has.clear();
        // the next connection
        o.space = memory.openSpace(&o);
        std::destroy_at(&o.handles);
        CHECK(std::construct_at(&o.handles)->allocate());
        closed++;
        o.closes = false;
    }

#pragma mark Jobs

    /// On the GPU. The gate is closed but for the pauses.
    void
    run(Order &order)
    {
        for (const Has &piece : order.pieces) {
            piece->runs = true;
        }
        m.hangs = order.kind == kHangs;
        if (order.kind == kHangs) {
            m.failingResets = order.failingResets;
        }
        bool whole = true;
        for (size_t i = 0; i < order.accesses.size() && whole; i++) {
            const Order::Access &a = order.accesses[i];
            uint32_t value = 0;
            if (a.stores) {
                m.store(a.address, a.value);
                continue;
            }
            whole = m.load(a.address, &value);
            CHECK((whole && value == a.before) || order.owner->closes); // of a connection that was closed before the job's turn there is nothing left, or something newer
            if (i % 4 == 3 && order.pauses-- > 0) {
                gate.unlock();
                std::this_thread::sleep_for(std::chrono::microseconds(100));
                gate.lock();
            }
        }
        if (whole && order.kind == kFaults) {
            uint64_t nothing;
            CHECK(!m.translate(kNowhere, true, &nothing));
        } else if (order.kind == kFaultsLate) {
            m.store(kNowhere, 1);
        }
        for (const Has &piece : order.pieces) {
            piece->runs = false;
        }
    }

    void
    job(Owner &o, uint32_t slot, std::mt19937 &random)
    {
        Order &order = orders[slot];
        order = {};
        order.owner = &o;
        order.kind = random() % 4 != 0 ? kGood : static_cast<Kind>(random() % 4);
        order.pauses = random() % 4;
        order.failingResets = random() % 3 == 0 ? random() % 6 : 0;
        const auto choose = [&](Piece *piece, uint32_t address, const std::vector<uint32_t> &truth) {
            for (uint32_t n = 0; n < 6; n++) {
                const uint32_t at = random() % truth.size();
                bool twice = false; // each word once: what it holds after a job that failed is one of two
                for (const Order::Access &other : order.accesses) {
                    twice |= other.piece == piece && other.at == at;
                }
                if (!twice) {
                    order.accesses.push_back({ address + at / kSamples * kUnit + at % kSamples * kStep * 4, at, piece, random() % 2 != 0, static_cast<uint32_t>(random()), truth[at] });
                }
            }
        };
        Surface *surface = random() % 3 == 0 ? &surfaces[random() % 2] : nullptr;
        std::unique_lock<std::mutex> turnOfIts;
        Has window; // the program's hold on the surface
        if (surface != nullptr) {
            turnOfIts = std::unique_lock<std::mutex>(surface->lock);
            window = std::make_shared<Piece>();
            window->self = window;
            window->street = this; // without units: they are the surface's, which is there for good
            window->gpu.owner = window.get();
            if (!map(o, &window->gpu, surface->units, true)) {
                window->release();
                return;
            }
            if (o.handles.add(window.get(), &window->handle) != V3DHandles<Piece>::kAdded) {
                unmap(o, &window->gpu, true);
                window->release();
                return;
            }
            choose(nullptr, window->gpu.address, surface->truth);
            drawn++;
        }
        {
            const std::lock_guard<std::mutex> lock(o.lock);
            for (const Has &piece : o.has) {
                if (!piece->used && order.pieces.size() < 3 && random() % 2) {
                    piece->used = true;
                    order.pieces.push_back(piece);
                    choose(piece.get(), piece->gpu.address, piece->truth);
                }
            }
        }
        std::shuffle(order.accesses.begin(), order.accesses.end(), random);
        V3DMapping *forgotten;
        const BroadcomV3D71DrawResult result = compute(o.space, slot, &forgotten);
        letGo(forgotten);
        const bool ended = result.failed == kBroadcomV3D71DrawDone;
        if (ended) {
            CHECK(order.kind == kGood);
            done++;
        } else if (result.result == static_cast<uint32_t>(kIOReturnOffline)) { // nothing ran
            offline++;
            m.microseconds += 200000;
            for (Order::Access &a : order.accesses) {
                a.stores = false;
            }
        } else {
            const IOReturn wanted = order.kind == kHangs ? kIOReturnTimeout : kIOReturnVMError;
            CHECK(order.kind != kGood || o.closes);
            CHECK(o.closes || result.result == static_cast<uint32_t>(wanted));
            failed++;
            cut += order.kind == kGood;
        }
        const auto look = [&](const std::vector<uint32_t> &units, std::vector<uint32_t> &truth, const Order::Access &a) {
            const uint32_t has = word(units, a.at);
            CHECK(has == (a.stores ? a.value : a.before) || ((!ended || o.closes) && has == a.before));
            truth[a.at] = has;
        };
        {
            const std::lock_guard<std::mutex> lock(o.lock);
            for (const Has &piece : order.pieces) {
                piece->used = false;
                if (!o.closes && std::find(o.has.begin(), o.has.end(), piece) != o.has.end()) { // still the program's
                    for (const Order::Access &a : order.accesses) {
                        if (a.piece == piece.get()) {
                            look(piece->units, piece->truth, a);
                        }
                    }
                }
            }
        }
        if (surface != nullptr) {
            if (o.handles.take(window->handle) != nullptr) { // else the connection has closed with this in use
                unmap(o, &window->gpu, true);
                window->release();
            }
            window->release();
            for (const Order::Access &a : order.accesses) {
                if (a.piece == nullptr) {
                    look(surface->units, surface->truth, a);
                }
            }
            for (uint32_t at = 0; at < surface->truth.size(); at++) { // also what an earlier program's job might have written since
                CHECK(word(surface->units, at) == surface->truth[at]);
            }
        }
    }

    void
    live(uint32_t slot, uint32_t seed, uint32_t steps)
    {
        std::mt19937 random(seed * 100 + slot);
        Owner &o = owners[slot % kOwners];
        for (uint32_t i = 0; i < steps; i++) {
            const uint32_t what = random() % 60;
            if (what == 0) {
                close(o);
                continue;
            }
            if (!enter(o)) {
                std::this_thread::yield();
                continue;
            }
            what < 20 ? make(o, random) : what < 38 ? give(o, random) : job(o, slot, random);
            leave(o);
        }
    }

    void
    live(uint32_t seed, uint32_t steps)
    {
        std::vector<std::thread> threads;
        for (uint32_t slot = 0; slot < kOwners * kThreads; slot++) {
            threads.emplace_back([this, slot, seed, steps] { live(slot, seed, steps); });
        }
        for (std::thread &thread : threads) {
            thread.join();
        }
        m.failingResets = 0;
        m.microseconds += 200000000;
        orders[0] = {};
        orders[0].owner = &owners[0];
        V3DMapping *kept;
        CHECK(compute(nullptr, 0, &kept).failed == kBroadcomV3D71DrawDone); // the GPU is back, and lets go of what it had
        letGo(kept);
        for (Owner &o : owners) {
            close(o);
            CHECK(o.space->mappings == 0);
            memory.closeSpace(o.space);
            o.handles.destroy();
        }
        CHECK(!held && !memory.isWaiting() && memory.use().given == 0 && free.size() == kUnits - 4);
    }
};

void Piece::release() { street->drop(this); }

} // namespace

void
programsOnThreadsKeepWhatIsTheirs()
{
    const char *seed = getenv("HELDSEED"), *rounds = getenv("HELDROUNDS");
    const uint32_t first = seed != nullptr ? static_cast<uint32_t>(atoi(seed)) : 1, count = rounds != nullptr ? static_cast<uint32_t>(atoi(rounds)) : 2;
    for (uint32_t i = first; i < first + count; i++) {
        Street s;
        s.live(i, 500);
        printf("    order %u: %u jobs done, %u failed, %u of them because their connection was closed, %u had no GPU; %u drew into a surface; %u pieces of memory made, %u given back while a job had them; %u connections closed\n",
               i, s.done.load(), s.failed.load(), s.cut.load(), s.offline.load(), s.drawn.load(), s.made.load(), s.freedInAJob.load(), s.closed.load());
    }
}
