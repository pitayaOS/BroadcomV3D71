// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DTurns.h
//  BroadcomV3D71
//
//  Who has the GPU: one after the other. A program has one place among the programs, however many of its jobs wait, and its jobs keep their
//  order. Of the programs that wait the one of the best rank is next, and of several the one that came first. But whoever has waited
//  longest goes first after so many others have passed it, so that nobody waits for ever. Whoever gives the GPU back and wants it again at once
//  is behind all of its rank that wait, so a program that draws without a pause gets every second turn at most while another one like it waits.
//
//  A place is taken with a lock of its own and before the command gate, whose holder may keep it for a whole short job: who waits for the gate
//  alone would be passed by whoever is quicker to take it. All the rest is done with the gate.
//

#pragma once

#include "V3DPlatform.h"

/// The best one first. WindowServer's is its own: whatever a program does, the desktop goes on.
enum class V3DRank : uint8_t { kFirst, kHigh, kOrdinary, kLow };

struct V3DLine;

/// Where a job stands. It lies with the thread whose job it is, from V3DTurns::queue() until V3DTurns::give(), and is not copied.
struct V3DPlace {
    V3DPlace() = default;
    V3DPlace(const V3DPlace &) = delete;
    V3DPlace &operator=(const V3DPlace &) = delete;

    V3DLine *line = nullptr;     // of its program; null: it stands alone, as the kext's own
    V3DRank rank = V3DRank::kOrdinary;
    // with V3DTurns' lock
    V3DRank best = V3DRank::kOrdinary; // of this and all behind it in the line: a job must not wait for one of its own program that nobody hurries
    V3DPlace *behind = nullptr;  // in the line
    V3DPlace *next = nullptr;    // among the programs
    bool isTurn = false;         // read without the lock too
};

/// Where the threads of one program wait for each other: only the first of them has a place among the programs.
struct V3DLine {
    const void *program; // whose it is; null: of one connection alone
    V3DLine *next;       // V3DMemory's list, with its lock, as the number of connections
    uint32_t connections;
    V3DPlace *first, *last; // with V3DTurns' lock
    // with the program's turn, in microseconds:
    uint32_t timeouts;   // of its jobs, until they are forgiven
    uint64_t lastTimeout;
    uint64_t pause;      // for how long its jobs have less time, and
    uint64_t fullAt;     // when they have all of it again
};

class V3DTurns {
public:
    /// The most turns in a row that go to somebody else than the one who has waited longest. WindowServer has some jobs a frame: about a
    /// frame of its own is done before it has to let another program's job by, and then one.
    static constexpr unsigned kMostPasses = 7;

    /// false: no memory for the lock. Before anything else, once.
    bool allocateLock() { return _lock.allocate(); }
    void destroyLock() { _lock.destroy(); }

    /// Takes a place. From any thread, without the gate. take() must follow, or nobody after it gets a turn.
    void
    queue(V3DPlace *place, V3DLine *line, V3DRank rank)
    {
        place->line = line;
        place->rank = place->best = rank;
        _lock.lock();
        if (line != nullptr && line->last != nullptr) {
            line->last->behind = place;
            line->last = place;
            line->first->best = better(line->first->best, rank);
        } else {
            if (line != nullptr) {
                line->first = line->last = place;
            }
            enter(place);
            if (!_taken) {
                start(choose());
            }
        }
        _lock.unlock();
    }

    /// Waits for the turn. `sleep(event)` lets go of the gate until somebody wakes `event`, or for a while, and takes it again.
    template <typename Sleep>
    void
    take(V3DPlace *place, Sleep sleep)
    {
        while (!__atomic_load_n(&place->isTurn, __ATOMIC_SEQ_CST)) {
            sleep(place);
        }
    }

    /// Ends the turn, which `place` has. `wake(event)` wakes the one who sleeps on `event`.
    template <typename Wake>
    void
    give(V3DPlace *place, Wake wake)
    {
        _lock.lock();
        if (V3DLine *line = place->line) {
            line->first = place->behind;
            if (line->first == nullptr) {
                line->last = nullptr;
            } else { // the program's next job goes behind all others that wait
                for (const V3DPlace *other = line->first; other != nullptr; other = other->behind) {
                    line->first->best = better(line->first->best, other->rank);
                }
                enter(line->first);
            }
        }
        V3DPlace *next = choose();
        _taken = next != nullptr;
        start(next);
        _lock.unlock();
        if (next != nullptr) {
            wake(next); // it may be about to come instead, and finds that it has the turn
        }
    }

private:
    static V3DRank better(V3DRank a, V3DRank b) { return a < b ? a : b; }

    void
    enter(V3DPlace *place)
    {
        V3DPlace **at = &_waiting;
        while (*at != nullptr) {
            at = &(*at)->next;
        }
        *at = place;
    }

    void
    start(V3DPlace *place)
    {
        if (place != nullptr) {
            _taken = true;
            __atomic_store_n(&place->isTurn, true, __ATOMIC_SEQ_CST);
        }
    }

    /// Takes the next one out of the list, or nullptr if nobody waits.
    V3DPlace *
    choose()
    {
        if (_waiting == nullptr) {
            _passes = 0;
            return nullptr;
        }
        V3DPlace **best = &_waiting;
        for (V3DPlace **at = &_waiting; *at != nullptr && _passes < kMostPasses; at = &(*at)->next) {
            best = (*at)->best < (*best)->best ? at : best;
        }
        _passes = best == &_waiting ? 0 : _passes + 1;
        V3DPlace *chosen = *best;
        *best = chosen->next;
        chosen->next = nullptr;
        return chosen;
    }

    V3DLock _lock; // for everything below, and the lines
    V3DPlace *_waiting = nullptr; // one for each program, in the order of their coming
    bool _taken = false; // somebody has the GPU, or is about to come or wake up and have it
    unsigned _passes = 0; // turns in a row that went past the first of the list
};
