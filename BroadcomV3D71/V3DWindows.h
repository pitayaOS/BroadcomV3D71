// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DWindows.h
//  BroadcomV3D71
//
//  The surfaces of windows that programs draw into with OpenGL. One is made for each, under the number that WindowServer has given the surface, and its
//  size is said: since macOS 26 the program does this itself, by way of SkyLight; on the older way it is WindowServer. OpenGL's renderer in the program
//  finds it by the number, brings its pictures (IOSurfaces: one that it draws, one that is shown) and exchanges the two by itself; the
//  maker asks for a picture by its place. Here is only who has what. Nothing is known of what a picture is: whoever puts one in or takes one out
//  counts its references. From any thread.
//

#pragma once

#include <stdint.h>
#include "V3DPlatform.h"

class V3DWindows {
public:
    /// The places of a window's pictures, as Apple's renderer and WindowServer count them
    enum Place : uint32_t { kBack, kFront, kPlaces };
    static constexpr uint32_t kLongestSide = 16384;
    static constexpr uint32_t kMost = 1024; // windows of one program: every program may open some, and whoever looks for one goes through all of them

    struct Size {
        uint32_t width = 0, height = 0;
        bool operator==(const Size &other) const { return width == other.width && height == other.height; }
        bool isEmpty() const { return width == 0 || height == 0; }
    };
    struct State {
        uint32_t mode;    // as WindowServer said it: the lowest four bits are the kind of pixels
        Size size;        // that the pictures should have
        uint32_t has;     // a bit for each place with a picture of this size that is of the program which has the window now
        uint32_t any;     // and with one of whatever size: after a change of size it is shown until the program brings the next
        Size shown;       // the size of that, of the one in front if it is there
    };
    /// What is no longer held here and has to be released, outside of the lock
    struct Dropped {
        void *pictures[kPlaces] = {};
    };
    struct Window; // the maker's end of it

    bool allocateLock() { return _lock.allocate(); }
    void destroyLock() { _lock.destroy(); }

    /// `maker`: the only task that may draw there, and nobody else finds it by its number; nullptr, for WindowServer: the first program that comes.
    /// nullptr: no memory, or the program has kMost
    Window *open(const void *maker);
    Dropped close(Window *window);
    /// false: it has another number already, or that is none. The newest window of a number counts.
    bool name(Window *window, uint32_t number, uint32_t mode);
    /// Its pictures stay until the program brings others of the new size.
    bool shape(Window *window, Size size);
    State state(Window *window);
    /// A picture with a reference that `hold` has taken, or nullptr. WindowServer gets it whatever its size is.
    template <typename Hold> void *copy(Window *window, uint32_t place, Hold hold);

    /// For programs: `program` is the task, `connection` one of its connections. The first program that comes has the window, until that connection of
    /// its is closed: nobody else may see or change what is in it. `own`: the size that it wants its pictures to have; empty: the window's. nullptr: the
    /// program only asks, and has the window no more than before.
    bool attach(uint32_t number, const void *program, const void *connection, const Size *own, State *state);
    /// false: not its window, or not the size. `picture` is held here then, and `old` was before.
    bool give(uint32_t number, const void *program, uint32_t place, Size size, void *picture, void **old);
    /// One of the right size that is there already, from this program and not from one that had WindowServer's window before
    template <typename Hold> void *copy(uint32_t number, const void *program, uint32_t place, Hold hold);
    /// The connection is closed. The last pictures stay as long as the window does, for the maker to show; no other program gets them.
    void leave(const void *connection);

private:
    Window *find(uint32_t number, const void *program);
    static State stateOf(const Window *window);

    V3DLock _lock;
    Window *_first = nullptr; // the newest
};

struct V3DWindows::Window {
    Window *next;
    uint32_t number, mode; // 0: not named yet
    Size shape, own;
    const void *maker, *program, *connection;
    void *pictures[kPlaces];
    Size sizes[kPlaces];
    bool left[kPlaces]; // the picture is of a program that is gone, and the window may be another's next
};

inline V3DWindows::Window *
V3DWindows::open(const void *maker)
{
    Window *window = static_cast<Window *>(v3dAllocate(sizeof(Window)));
    if (window != nullptr) {
        window->maker = maker;
        uint32_t has = 0;
        _lock.lock();
        for (const Window *at = _first; at != nullptr && maker != nullptr; at = at->next) {
            has += at->maker == maker ? 1 : 0;
        }
        const bool room = has < kMost;
        if (room) {
            window->next = _first;
            _first = window;
        }
        _lock.unlock();
        if (!room) {
            v3dFree(window, sizeof(Window));
            window = nullptr;
        }
    }
    return window;
}

inline V3DWindows::Dropped
V3DWindows::close(Window *window)
{
    Dropped dropped;
    _lock.lock();
    for (Window **at = &_first; *at != nullptr; at = &(*at)->next) {
        if (*at == window) {
            *at = window->next;
            break;
        }
    }
    _lock.unlock();
    for (uint32_t i = 0; i < kPlaces; i++) {
        dropped.pictures[i] = window->pictures[i];
    }
    v3dFree(window, sizeof(Window));
    return dropped;
}

inline bool
V3DWindows::name(Window *window, uint32_t number, uint32_t mode)
{
    _lock.lock();
    const bool good = number != 0 && (window->number == 0 || window->number == number);
    if (good) {
        window->number = number;
        window->mode = mode;
    }
    _lock.unlock();
    return good;
}

inline bool
V3DWindows::shape(Window *window, Size size)
{
    if (size.width > kLongestSide || size.height > kLongestSide) {
        return false;
    }
    _lock.lock();
    window->shape = {size.width != 0 ? size.width : 1, size.height != 0 ? size.height : 1};
    _lock.unlock();
    return true;
}

inline V3DWindows::State
V3DWindows::stateOf(const Window *window)
{
    State state = {window->mode, window->own.isEmpty() ? window->shape : window->own, 0, 0, {}};
    for (uint32_t i = 0; i < kPlaces; i++) {
        if (window->pictures[i] != nullptr) {
            state.has |= window->sizes[i] == state.size && !window->left[i] ? 1u << i : 0;
            state.any |= 1u << i;
            state.shown = window->sizes[i]; // the front one is the last
        }
    }
    return state;
}

inline V3DWindows::State
V3DWindows::state(Window *window)
{
    _lock.lock();
    const State state = stateOf(window);
    _lock.unlock();
    return state;
}

inline V3DWindows::Window *
V3DWindows::find(uint32_t number, const void *program)
{
    Window *window = number != 0 ? _first : nullptr;
    while (window != nullptr && (window->number != number || (window->maker != nullptr && window->maker != program))) {
        window = window->next;
    }
    return window;
}

template <typename Hold>
void *
V3DWindows::copy(Window *window, uint32_t place, Hold hold)
{
    void *picture = nullptr;
    _lock.lock();
    if (place < kPlaces && window->pictures[place] != nullptr) {
        picture = window->pictures[place];
        hold(picture);
    }
    _lock.unlock();
    return picture;
}

inline bool
V3DWindows::attach(uint32_t number, const void *program, const void *connection, const Size *own, State *state)
{
    if (own != nullptr && (own->width > kLongestSide || own->height > kLongestSide)) {
        return false;
    }
    _lock.lock();
    Window *window = find(number, program);
    const bool good = window != nullptr && !window->shape.isEmpty() && (window->program == nullptr || window->program == program);
    if (good) {
        if (own != nullptr && window->program == nullptr) {
            window->program = program;
            window->connection = connection;
        }
        if (own != nullptr) {
            window->own = *own;
        }
        *state = stateOf(window);
    }
    _lock.unlock();
    return good;
}

inline bool
V3DWindows::give(uint32_t number, const void *program, uint32_t place, Size size, void *picture, void **old)
{
    _lock.lock();
    Window *window = find(number, program);
    const bool good = window != nullptr && window->program == program && place < kPlaces && stateOf(window).size == size;
    if (good) {
        *old = window->pictures[place];
        window->pictures[place] = picture;
        window->sizes[place] = size;
        window->left[place] = false;
    }
    _lock.unlock();
    return good;
}

template <typename Hold>
void *
V3DWindows::copy(uint32_t number, const void *program, uint32_t place, Hold hold)
{
    void *picture = nullptr;
    _lock.lock();
    Window *window = find(number, program);
    if (window != nullptr && window->program == program && place < kPlaces && (stateOf(window).has & 1u << place) != 0) {
        picture = window->pictures[place];
        hold(picture);
    }
    _lock.unlock();
    return picture;
}

inline void
V3DWindows::leave(const void *connection)
{
    _lock.lock();
    for (Window *window = _first; window != nullptr; window = window->next) {
        if (window->program != nullptr && window->connection == connection) {
            window->program = window->connection = nullptr;
            window->own = {};
            for (bool &left : window->left) {
                left = window->maker == nullptr; // else nobody but the same program finds it: another connection of its goes on with what is there
            }
        }
    }
    _lock.unlock();
}
