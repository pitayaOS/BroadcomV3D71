// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DMemory.h
//  BroadcomV3D71
//
//  The memory of programs that the GPU has: at which of the program's addresses, and from when on it may go back to the system. A program gives
//  memory back at any time, also while a job runs. That job may have been told of the memory, so it stays as it is until the job is
//  over, and the program does not wait. Then, in this order:
//    1. its entries in the program's table are cleared,
//    2. the GPU throws away its own copies of them and says so,
//    3. the addresses may be given to somebody else, and the memory may go.
//  A GPU that does not answer never gets to 3: what it may still know of is kept until a reset has worked.
//

#pragma once

#include "V3DTables.h"

/// A piece of memory that the GPU has, from V3DMemory::reserve() until V3DMemory::forget() hands it out
struct V3DMapping {
    void *owner = nullptr;           // for the one who gets it from forget()
    V3DMapping *next = nullptr;      // in the list that it is in
    V3DSpace *space = nullptr;       // the program's addresses, which stay for as long as this has some of them
    uint32_t address = 0, bytes = 0;
    uint64_t jobs = 0;               // how many jobs were over when it was mapped: those cannot have been told of it
    bool waits = false;              // given back, and the GPU has not forgotten it yet
    bool made = false;               // by the kext, and not a program's own
};

/// From any thread, but for what is said to need the GPU.
class V3DMemory {
public:
    /// The most bytes that should wait for a job to end. Programs make and free some megabytes a frame, which a job of usual length never
    /// brings near this; but one that hangs for seconds would, and what waits is the machine's memory.
    static constexpr uint64_t kMostWaiting = 256u << 20;

    struct Use {
        uint64_t given;   // bytes that all programs have at addresses of theirs, those in `waiting` among them
        uint64_t waiting; // given back by programs, and not forgotten by the GPU yet
        uint64_t waitingMade; // of that, what the kext made
        uint64_t free;    // addresses that the program with the most memory has left
        unsigned spaces;
    };

    /// false: no memory for the locks. Before anything else, once.
    bool allocateLock();
    /// After the last closeSpace()
    void destroyLock();
    /// Where the entries are written for the GPU: V3DTables::add() first.
    V3DTables &tables() { return _tables; }
    /// `first`: where the addresses begin that programs are given, V3DAddressSpace's
    void open(uint32_t first);
    /// Gives no more addresses.
    void close();

    /// Addresses for one more program, all free. nullptr: there is no memory for it.
    /// `program` tells whose connection it is: those of one program have separate addresses, and one line for turns on the GPU.
    /// `goesFirst`: it is WindowServer's, whose jobs go before those of others.
    V3DSpace *openSpace(const void *program = nullptr, bool goesFirst = false);
    /// The program is gone, and none of its jobs runs. What it has not given back it has to have retired.
    void closeSpace(V3DSpace *space);

    /// Takes addresses for `bytes`. kIOReturnNoSpace: there are none now; if some of the program's isWaiting(), there may be after the next
    /// forget().
    IOReturn reserve(V3DSpace *space, V3DMapping *mapping, uint32_t bytes);
    /// Writes the entries for a part of it. The GPU finds them from the program's next job on.
    IOReturn enter(const V3DMapping &mapping, uint32_t offset, uint64_t physical, uint32_t length, bool writable);
    /// The program needs it no more. Afterwards it belongs to forget(). true: nobody has the GPU, so nobody would forget it soon, and
    /// the caller has to.
    bool retire(V3DMapping *mapping);
    /// Anything, something of one program's, or `mapping`, which somebody must hold on to meanwhile
    bool isWaiting();
    bool isWaiting(const V3DSpace *space);
    bool isWaiting(const V3DMapping *mapping);
    /// More than kMostWaiting: whoever frees memory now has to wait for its turn on the GPU, and so for the job.
    bool isWaitingTooMuch();

    /// Memory for binners that run out of it: `pieces` of `bytes` each, in one block of zeros. A program that is lent some finds it at
    /// `address`, and no other program sees it then. Once, before the first lend().
    struct Spare {
        V3DWords words;
        uint64_t physical;
        uint32_t address, pieces, bytes;
    };
    static constexpr unsigned kMostSpares = 4;
    void setSpare(const Spare &spare);
    /// For the job that runs, by whoever has the GPU: one of the pieces, without what another program's job left there. The GPU has to
    /// forget its translations after it. It stays the program's until another one needs it. false: there is none.
    bool lend(V3DSpace *space, unsigned piece, uint32_t *address, uint32_t *bytes);

    /// Somebody has the GPU, until forget().
    void take();
    /// A job starts, by whoever has the GPU.
    void begin();

    /// How often forget() looks for more. Programs that give memory back without a pause would keep it, and the GPU, for ever.
    static constexpr unsigned kMostRounds = 4;
    /// Everything that was given back, once the GPU has forgotten it: a list of what may go, with the lock not held. No job runs, and
    /// the caller sees to it that none starts meanwhile and that nobody else is here. `flush` makes the GPU forget its copies of the
    /// table and returns whether it has; if not, everything waits for the next time.
    /// `answers` is false for a GPU that did not come back from a reset. It cannot be asked, and may still use what its last job was
    /// told of, for ever if need be: all that is kept. Only what was mapped since then goes, or programs that go on making and freeing
    /// memory would use up the machine's.
    template <typename Flush>
    V3DMapping *
    forget(bool answers, Flush flush)
    {
        V3DMapping *forgotten = nullptr;
        _lock.lock();
        for (unsigned round = 1; round <= kMostRounds; round++) { // more may have come during the flush, with nobody else to see to it
            V3DMapping *some = takeWaiting(answers);
            if (some == nullptr) {
                break;
            }
            if (round == kMostRounds) {
                _taken = false; // who gives something back from now on is told to see to it, and waits at the gate for this to be over
            }
            _lock.unlock();
            for (const V3DMapping *m = some; m != nullptr; m = m->next) {
                _tables.unmap(m->space, m->address, m->bytes);
            }
            v3dMemoryBarrier();
            const bool done = !answers || flush();
            _lock.lock();
            if (!done) {
                prepend(&_waiting, some);
                break;
            }
            V3DSpace *ended = nullptr;
            for (V3DMapping *m = some; m != nullptr; m = m->next) {
                m->space->addresses.free(m->address, m->bytes);
                _waitingBytes -= m->bytes;
                _waitingMade -= m->made ? m->bytes : 0;
                m->waits = false;
                m->space->waiting--;
                if (--m->space->mappings == 0 && m->space->closed) {
                    remove(m->space);
                    m->space->next = ended;
                    ended = m->space;
                }
                m->space = nullptr;
            }
            prepend(&forgotten, some);
            if (ended != nullptr) {
                _lock.unlock();
                destroy(ended);
                _lock.lock();
            }
        }
        _taken = false;
        _runs = false;
        _lock.unlock();
        return forgotten;
    }

    Use use();

private:
    /// With the lock: all that waits, or only what no job can have been told of
    V3DMapping *takeWaiting(bool all);
    static void prepend(V3DMapping **list, V3DMapping *more);
    /// With the lock: nobody finds it here any more.
    void remove(V3DSpace *space);
    /// Without: a list of what was removed
    void destroy(V3DSpace *spaces);

    V3DTables _tables;
    V3DLock _lock; // for everything below. The tables' own may be taken inside.
    V3DSpace *_spaces = nullptr;
    V3DLine *_lines = nullptr;
    uint64_t _serial = 0;
    uint32_t _first = 0; // 0: nothing is given out
    Spare _spare = {};
    V3DSpace *_borrowers[kMostSpares] = {};
    bool _soiled[kMostSpares] = {}; // somebody had it
    V3DMapping *_waiting = nullptr;
    uint64_t _waitingBytes = 0, _waitingMade = 0;
    uint64_t _jobs = 0; // that have begun
    bool _runs = false; // the last of them is not over: it finds what is mapped now, if it knows the address
    bool _taken = false;
};
