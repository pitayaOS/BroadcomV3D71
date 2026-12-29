// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DWirings.h
//  BroadcomV3D71
//
//  How many times the pages of programs are held in place for the GPU. The kernel counts that for each page in 16 bits, and panics when the count
//  goes over its end (vm_page_wire()). A program can have one page at 65,536 addresses one after the other and hand them all to the GPU, in one
//  call or in many. So such memory is held in pieces; each goes through a gate where only so many pages are at once, and is counted by page after
//  that; a page that is held too often is refused.
//
//  What the kernel's count can reach by this: others' pages at once at the gate, WindowServer's, and what is counted, which can be there twice for
//  programs, once held and once on its way out: kAtOnce + kPiece + 3 * kMost = 53,248 of 65,535.
//

#pragma once

#include "V3DPlatform.h"

class V3DWirings {
public:
    static constexpr uint32_t kPage = 16384;       // the CPU's
    static constexpr uint32_t kPiece = 8192;       // pages that may be held by one call into the kernel: 128 MiB
    static constexpr uint32_t kAtOnce = 4 * kPiece; // of all programs but WindowServer, which has one piece for itself
    static constexpr uint32_t kOfOne = 2;          // pieces of one program: one whose memory comes slowly does not hold up the others
    static constexpr uint16_t kMost = 4096;        // times that a page is held: for WindowServer twice as many, so that nobody can use up what it needs

    /// false: no memory for the lock. It stays for good, like the budget's: memory can outlive the GPU that it was made for.
    bool
    allocateLock()
    {
        _ready = _ready || _lock.allocate();
        return _ready;
    }
    /// For the tests: nothing is held any more.
    void
    destroyLock()
    {
        for (uint16_t *&part : _parts) {
            if (part != nullptr) {
                v3dFree(part, kPart * sizeof(uint16_t));
                part = nullptr;
            }
        }
        _lock.destroy();
        _ready = false;
    }

    /// Before `pages`, kPiece at most, are held for `program`. It waits for its turn, and leave() has to follow once they are held and counted, or
    /// are not held any more. false: there was none for two seconds.
    bool
    enter(const void *program, bool windowServer, uint32_t pages)
    {
        return pages <= kPiece && v3dPoll(2000000, [&] { return tryToEnter(program, windowServer, pages); });
    }
    void
    leave(const void *program, bool windowServer, uint32_t pages)
    {
        _lock.lock();
        _atOnce[windowServer] -= pages;
        for (const void *&inside : _inside[windowServer]) {
            if (inside == program) {
                inside = nullptr;
                break;
            }
        }
        _lock.unlock();
    }

    /// Between enter() and leave(). `at(offset, &bytes)` gives the physical address there and how far it goes on. false: a page of these would be held
    /// too often, or there was no memory to count in. Then nothing is counted.
    template <typename At>
    bool
    count(bool windowServer, uint64_t length, At at)
    {
        uint64_t done = 0;
        const bool all = go(length, at, &done, [&](uint32_t part, uint32_t page) {
            if (_parts[part] == nullptr && !allocatePart(part)) {
                return false;
            }
            uint16_t &times = _parts[part][page];
            if (times >= (windowServer ? 2 * kMost : kMost)) {
                return false;
            }
            times++;
            return true;
        });
        if (!all) {
            uncount(done, at);
        }
        return all;
    }

    /// Before they are let go of. enterToLeave() comes before, and leave() with nullptr for the program once they are.
    template <typename At>
    void
    uncount(uint64_t length, At at)
    {
        uint64_t done = 0;
        go(length, at, &done, [&](uint32_t part, uint32_t page) {
            _parts[part][page]--;
            return true;
        });
    }
    /// Pages on their way out need no turn, but until they are there nobody else gets one for them.
    void
    enterToLeave(bool windowServer, uint32_t pages)
    {
        _lock.lock();
        _atOnce[windowServer] += pages;
        _lock.unlock();
    }

    /// For the tests
    uint32_t
    times(uint64_t physical)
    {
        const uint64_t page = physical / kPage;
        _lock.lock();
        const uint32_t times = _parts[page / kPart] != nullptr ? _parts[page / kPart][page % kPart] : 0;
        _lock.unlock();
        return times;
    }

private:
    static constexpr uint32_t kPart = 4096;                                   // pages whose numbers are together: 8 KiB for 64 MiB
    static constexpr uint32_t kParts = (1ull << 36) / kPage / kPart;          // what the GPU reaches. There is no more memory than that

    bool
    tryToEnter(const void *program, bool windowServer, uint32_t pages)
    {
        _lock.lock();
        const void **free = nullptr;
        uint32_t own = 0;
        for (const void *&inside : _inside[windowServer]) {
            own += inside == program;
            free = inside == nullptr ? &inside : free;
        }
        const bool may = free != nullptr && own < kOfOne && _atOnce[windowServer] + pages <= (windowServer ? kPiece : kAtOnce);
        if (may) {
            *free = program;
            _atOnce[windowServer] += pages;
        }
        _lock.unlock();
        return may;
    }

    /// With the lock held, which it lets go of: v3dAllocate() may wait.
    bool
    allocatePart(uint32_t part)
    {
        _lock.unlock();
        uint16_t *fresh = static_cast<uint16_t *>(v3dAllocate(kPart * sizeof(uint16_t)));
        _lock.lock();
        if (_parts[part] == nullptr) {
            _parts[part] = fresh;
            fresh = nullptr;
        }
        const bool there = _parts[part] != nullptr;
        if (fresh != nullptr) {
            v3dFree(fresh, kPart * sizeof(uint16_t));
        }
        return there;
    }

    /// Each page, with the lock held, until `what` says false. What is beyond the GPU's reach is no memory of the machine's, and has no count.
    template <typename At, typename What>
    bool
    go(uint64_t length, At at, uint64_t *done, What what)
    {
        while (*done < length) {
            uint64_t bytes = 0;
            const uint64_t physical = at(*done, &bytes);
            if (bytes < kPage) {
                return false; // (whole pages are what programs give)
            }
            _lock.lock();
            for (uint64_t next = 0; next + kPage <= bytes && *done < length; next += kPage) {
                const uint64_t page = (physical + next) / kPage;
                if (page / kPart < kParts && !what(static_cast<uint32_t>(page / kPart), static_cast<uint32_t>(page % kPart))) {
                    _lock.unlock();
                    return false;
                }
                *done += kPage;
            }
            _lock.unlock();
        }
        return true;
    }

    V3DLock _lock; // for everything below
    bool _ready = false;
    uint64_t _atOnce[2] = {};
    const void *_inside[2][kAtOnce / kPiece * 2] = {}; // the programs at the gate, once for each piece
    uint16_t *_parts[kParts] = {};
};
