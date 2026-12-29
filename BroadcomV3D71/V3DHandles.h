// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DHandles.h
//  BroadcomV3D71
//
//  What a connection has of memory, by the numbers that its program calls it by, and that it is closed: from then on nothing is added. A `Held` has retain() and
//  release(); the table has a hold on each. From any thread, and all of it with one lock, in which nothing is waited for.
//

#pragma once

#include "V3DPlatform.h"

template <typename Held>
class V3DHandles {
public:
    static constexpr uint32_t kMost = 16384;

    /// false: no memory for it
    bool
    allocate()
    {
        _held = static_cast<Held **>(v3dAllocate(kBytes));
        return _held != nullptr && (_ready = _lock.allocate());
    }
    /// After closeAll(), if allocate() was true.
    void
    destroy()
    {
        if (_held != nullptr) {
            v3dFree(_held, kBytes);
            _held = nullptr;
        }
        if (_ready) {
            _lock.destroy();
            _ready = false;
        }
    }

    enum Added { kAdded, kFull, kClosed };
    Added
    add(Held *held, uint32_t *handle)
    {
        Added added = kFull;
        _lock.lock();
        if (_closed) {
            added = kClosed;
        }
        for (uint32_t i = 0; added == kFull && i < kMost; i++) {
            if (_held[i] == nullptr) {
                held->retain();
                _held[i] = held;
                *handle = i + 1;
                added = kAdded;
            }
        }
        _lock.unlock();
        return added;
    }

    /// For the caller to release, or nullptr: another thread may take it from the table meanwhile.
    Held *
    copy(uint64_t handle)
    {
        return find(handle, false);
    }
    /// The same, and the handle is free then. Of several who do this at once one gets it.
    Held *
    take(uint64_t handle)
    {
        return find(handle, true);
    }

    /// The connection closes: `each` gets everything, with the table's hold on it. Whoever comes second does nothing. Returns whether there was any.
    /// `closed` is called before that, once nothing is added any more.
    template <typename Closed, typename Each>
    bool
    closeAll(Closed closed, Each each)
    {
        if (!_ready) {
            return false;
        }
        _lock.lock();
        const bool again = _closed;
        _closed = true;
        _lock.unlock();
        closed();
        bool any = false;
        for (uint32_t i = 0; !again && i < kMost; i++) {
            if (Held *held = take(i + 1)) {
                each(held);
                any = true;
            }
        }
        return any;
    }
    bool
    isClosed()
    {
        _lock.lock();
        const bool closed = _closed;
        _lock.unlock();
        return closed;
    }
    /// `what`, unless it is closed, and it does not close meanwhile. false: closed, or `what` said so. Of other locks only ones that never wait for this.
    template <typename What>
    bool
    whileOpen(What what)
    {
        _lock.lock();
        const bool good = !_closed && what();
        _lock.unlock();
        return good;
    }

private:
    static constexpr size_t kBytes = kMost * sizeof(Held *);

    Held *
    find(uint64_t handle, bool takes)
    {
        if (handle == 0 || handle > kMost || !_ready) {
            return nullptr;
        }
        _lock.lock();
        Held *held = _held[handle - 1];
        if (takes) {
            _held[handle - 1] = nullptr; // the table's hold on it is the caller's now
        } else if (held != nullptr) {
            held->retain();
        }
        _lock.unlock();
        return held;
    }

    V3DLock _lock; // for everything below
    bool _ready = false;
    Held **_held = nullptr;
    bool _closed = false;
};
