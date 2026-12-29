// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DBudget.h
//  BroadcomV3D71
//
//  How much memory programs may have held in place for the GPU. Each connection has 4 GiB of addresses, so without this a few of them could
//  take the whole machine's. There are two accounts, one for WindowServer and one for everybody else: whoever uses up the one leaves the
//  other as it was. And of the account for everybody else one program gets two thirds and no more, or it could leave the others with nothing
//  until it ends. A connection costs the kernel memory too, which is in no account (a table of its buffers, 128 KiB, and its page tables): so one
//  program has only so many. From any thread; the lock is held for a few lines.
//

#pragma once

#include "V3DPlatform.h"

class V3DBudget {
public:
    enum Kind : unsigned { kMade, kWrapped, kKinds }; // for the GPU (by the kext or by the driver in the program), or the program's own, which several programs can wrap at once: then it counts for each

    static constexpr uint32_t kConnections = 256; // of one program: the plug-in opens one for each Metal device, of which programs make one or two

    /// What one program has, over all its connections. It is there as long as one of them is open or there is some of the memory: a program can
    /// close its connection and still have the memory mapped.
    struct Share {
        const void *program;
        bool windowServer;
        Share *next;
        uint64_t holders; // connections and pieces of memory
        uint32_t connections;
        uint64_t pages[kKinds];
    };

    /// false: no memory for the lock. It may be called again, and the lock stays for good: memory can outlive the GPU that it was made for.
    bool
    allocateLock()
    {
        _ready = _ready || _lock.allocate();
        return _ready;
    }
    /// For the tests: nobody has a share any more.
    void
    destroyLock()
    {
        _lock.destroy();
        _ready = false;
    }

    /// `bytes`: the machine's memory. Of it one account may have half made, and three quarters made and wrapped.
    void
    configure(uint64_t bytes)
    {
        _lock.lock();
        _mostMade = bytes / 2 / kPage;
        _most = bytes / 4 * 3 / kPage;
        _lock.unlock();
    }

    /// For a connection: the program's share, a new one if it has none. close() has to follow. nullptr: there is no memory for it,
    /// or it has kConnections.
    /// `isNew`: the caller sees to it that nothing else gets the address `program` until close() or give() returns it.
    Share *
    open(const void *program, bool windowServer, bool *isNew)
    {
        Share *fresh = static_cast<Share *>(v3dAllocate(sizeof(Share)));
        if (fresh == nullptr) {
            return nullptr;
        }
        _lock.lock();
        Share *share = _shares;
        while (share != nullptr && share->program != program) {
            share = share->next;
        }
        *isNew = share == nullptr;
        if (share == nullptr) {
            *fresh = { .program = program, .windowServer = windowServer, .next = _shares };
            share = _shares = fresh;
            fresh = nullptr;
        }
        const bool fits = share->connections < kConnections;
        if (fits) {
            share->holders++;
            share->connections++;
        }
        _lock.unlock();
        if (fresh != nullptr) {
            v3dFree(fresh, sizeof(Share));
        }
        return fits ? share : nullptr;
    }

    /// The connection ends. Returns the program if nothing of it is left here, else nullptr.
    const void *close(Share *share) { return drop(share, kMade, 0, 1); }

    /// One piece of memory. false: it would be too much, and nothing has changed. `bytes` are whole pages.
    bool
    take(Share *share, Kind kind, uint64_t bytes)
    {
        const uint64_t pages = bytes / kPage;
        _lock.lock();
        uint64_t *account = _accounts[share->windowServer];
        const bool fits = isWithin(account, kind, pages, _mostMade, _most)
            && (share->windowServer || isWithin(share->pages, kind, pages, _mostMade / 3 * 2, _most / 3 * 2));
        if (fits) {
            account[kind] += pages;
            share->pages[kind] += pages;
            share->holders++;
        }
        _lock.unlock();
        return fits;
    }

    /// Bytes that were made for programs now, by the kext or by the driver in the program, WindowServer's among them. Not what programs have wrapped, which may count for several.
    uint64_t
    made()
    {
        _lock.lock();
        const uint64_t pages = _accounts[0][kMade] + _accounts[1][kMade];
        _lock.unlock();
        return pages * kPage;
    }

    /// The same piece again. Returns the program if nothing of it is left here, else nullptr.
    const void *give(Share *share, Kind kind, uint64_t bytes) { return drop(share, kind, bytes / kPage, 0); }

private:
    static constexpr uint64_t kPage = 4096;

    static bool
    isWithin(const uint64_t has[kKinds], Kind kind, uint64_t more, uint64_t mostMade, uint64_t most)
    {
        return (kind != kMade || has[kMade] + more <= mostMade) && has[kMade] + has[kWrapped] + more <= most;
    }

    const void *
    drop(Share *share, Kind kind, uint64_t pages, uint32_t connections)
    {
        _lock.lock();
        _accounts[share->windowServer][kind] -= pages;
        share->pages[kind] -= pages;
        share->connections -= connections;
        const bool ends = --share->holders == 0;
        if (ends) {
            Share **at = &_shares;
            while (*at != share) {
                at = &(*at)->next;
            }
            *at = share->next;
        }
        _lock.unlock();
        if (!ends) {
            return nullptr;
        }
        const void *program = share->program;
        v3dFree(share, sizeof(Share));
        return program;
    }

    V3DLock _lock; // for everything below
    bool _ready = false;
    Share *_shares = nullptr;
    uint64_t _mostMade = 0, _most = 0;
    uint64_t _accounts[2][kKinds] = {}; // pages
};
