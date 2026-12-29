// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DMemory.cpp
//  BroadcomV3D71
//

#include "V3DMemory.h"

namespace {

constexpr size_t kMapBytes = V3DAddressSpace::kMapWords * sizeof(uint64_t), kPartsBytes = V3DTables::kParts * sizeof(uint32_t *);

} // namespace

bool
V3DMemory::allocateLock()
{
    return _lock.allocate() && _tables.allocateLock();
}

void
V3DMemory::destroyLock()
{
    _lock.destroy();
    _tables.destroyLock();
}

void
V3DMemory::open(uint32_t first)
{
    _lock.lock();
    _first = first;
    _lock.unlock();
}

void
V3DMemory::close()
{
    _lock.lock();
    _first = 0;
    _spare = {};
    _lock.unlock();
}

#pragma mark - Programs

V3DSpace *
V3DMemory::openSpace(const void *program, bool goesFirst)
{
    V3DLine *line = static_cast<V3DLine *>(v3dAllocate(sizeof(V3DLine)));
    V3DSpace *space = static_cast<V3DSpace *>(v3dAllocate(sizeof(V3DSpace)));
    uint64_t *map = static_cast<uint64_t *>(v3dAllocate(kMapBytes));
    uint32_t **parts = static_cast<uint32_t **>(v3dAllocate(kPartsBytes));
    if (line == nullptr || space == nullptr || map == nullptr || parts == nullptr) {
        if (line != nullptr) {
            v3dFree(line, sizeof(V3DLine));
        }
        if (space != nullptr) {
            v3dFree(space, sizeof(V3DSpace));
        }
        if (map != nullptr) {
            v3dFree(map, kMapBytes);
        }
        if (parts != nullptr) {
            v3dFree(parts, kPartsBytes);
        }
        return nullptr;
    }
    _lock.lock();
    *space = { .addresses = _first != 0 ? V3DAddressSpace(map, _first) : V3DAddressSpace(), .map = map, .next = _spaces, .serial = ++_serial, .goesFirst = goesFirst, .parts = parts };
    _spaces = space;
    V3DLine *found = program != nullptr ? _lines : nullptr;
    while (found != nullptr && found->program != program) {
        found = found->next;
    }
    space->line = found;
    if (found == nullptr) {
        *line = { .program = program, .next = _lines };
        space->line = _lines = line;
    }
    space->line->connections++;
    _lock.unlock();
    if (found != nullptr) {
        v3dFree(line, sizeof(V3DLine));
    }
    return space;
}

void
V3DMemory::closeSpace(V3DSpace *space)
{
    _lock.lock();
    space->closed = true;
    V3DLine *line = space->line; // no call of this connection is under way
    space->line = nullptr;
    if (--line->connections == 0) {
        V3DLine **at = &_lines;
        while (*at != line) {
            at = &(*at)->next;
        }
        *at = line->next;
    } else {
        line = nullptr;
    }
    const bool ends = space->mappings == 0; // else with the last of them, in forget()
    if (ends) {
        remove(space);
        space->next = nullptr;
    }
    _lock.unlock();
    if (line != nullptr) {
        v3dFree(line, sizeof(V3DLine));
    }
    if (ends) {
        destroy(space);
    }
}

void
V3DMemory::remove(V3DSpace *space)
{
    for (V3DSpace *&borrower : _borrowers) {
        if (borrower == space) {
            borrower = nullptr;
        }
    }
    for (V3DSpace **at = &_spaces; *at != nullptr; at = &(*at)->next) {
        if (*at == space) {
            *at = space->next;
            return;
        }
    }
}

void
V3DMemory::destroy(V3DSpace *spaces)
{
    while (spaces != nullptr) {
        V3DSpace *next = spaces->next;
        _tables.drop(spaces);
        v3dFree(spaces->map, kMapBytes);
        v3dFree(spaces->parts, kPartsBytes);
        v3dFree(spaces, sizeof(V3DSpace));
        spaces = next;
    }
}

#pragma mark - Memory for binners

void
V3DMemory::setSpare(const Spare &spare)
{
    _lock.lock();
    _spare = spare;
    _lock.unlock();
}

bool
V3DMemory::lend(V3DSpace *space, unsigned piece, uint32_t *address, uint32_t *bytes)
{
    _lock.lock();
    const Spare spare = _spare;
    if (piece >= spare.pieces || piece >= kMostSpares) {
        _lock.unlock();
        return false;
    }
    const uint32_t offset = piece * spare.bytes;
    *address = spare.address + offset;
    *bytes = spare.bytes;
    V3DSpace *before = _borrowers[piece];
    if (before == space) {
        _lock.unlock();
        return true;
    }
    if (before != nullptr) {
        _tables.unmap(before, *address, spare.bytes); // with the lock, or it could end meanwhile
    }
    const bool soiled = _soiled[piece];
    _borrowers[piece] = nullptr;
    _lock.unlock();
    // nobody else is here: whoever has the GPU is alone
    if (soiled) {
        spare.words.from(offset).clear(spare.bytes);
    }
    const bool mapped = _tables.map(space, *address, spare.physical + offset, spare.bytes, true) == kIOReturnSuccess;
    v3dMemoryBarrier();
    _lock.lock();
    _soiled[piece] = mapped;
    _borrowers[piece] = mapped ? space : nullptr;
    _lock.unlock();
    return mapped;
}

#pragma mark - Memory of programs

IOReturn
V3DMemory::reserve(V3DSpace *space, V3DMapping *mapping, uint32_t bytes)
{
    _lock.lock();
    mapping->address = _first != 0 ? space->addresses.allocate(bytes) : 0;
    mapping->bytes = bytes;
    mapping->jobs = _runs ? _jobs - 1 : _jobs;
    if (mapping->address != 0) {
        mapping->space = space;
        space->mappings++;
    }
    _lock.unlock();
    return mapping->address != 0 ? kIOReturnSuccess : kIOReturnNoSpace;
}

IOReturn
V3DMemory::enter(const V3DMapping &mapping, uint32_t offset, uint64_t physical, uint32_t length, bool writable)
{
    if (offset >= mapping.bytes || length > mapping.bytes - offset) {
        return kIOReturnBadArgument;
    }
    return _tables.map(mapping.space, mapping.address + offset, physical, length, writable);
}

bool
V3DMemory::retire(V3DMapping *mapping)
{
    _lock.lock();
    mapping->next = nullptr;
    mapping->waits = true;
    mapping->space->waiting++;
    prepend(&_waiting, mapping);
    _waitingBytes += mapping->bytes;
    _waitingMade += mapping->made ? mapping->bytes : 0;
    const bool idle = !_taken;
    _lock.unlock();
    return idle;
}

bool
V3DMemory::isWaiting()
{
    _lock.lock();
    const bool waiting = _waiting != nullptr;
    _lock.unlock();
    return waiting;
}

bool
V3DMemory::isWaiting(const V3DSpace *space)
{
    _lock.lock();
    const bool waiting = space->waiting != 0;
    _lock.unlock();
    return waiting;
}

bool
V3DMemory::isWaiting(const V3DMapping *mapping)
{
    _lock.lock();
    const bool waits = mapping->waits;
    _lock.unlock();
    return waits;
}

bool
V3DMemory::isWaitingTooMuch()
{
    _lock.lock();
    const bool much = _waitingBytes > kMostWaiting;
    _lock.unlock();
    return much;
}

void
V3DMemory::take()
{
    _lock.lock();
    _taken = true;
    _lock.unlock();
}

void
V3DMemory::begin()
{
    _lock.lock();
    _jobs++;
    _runs = true;
    _lock.unlock();
}

V3DMemory::Use
V3DMemory::use()
{
    _lock.lock();
    Use use = { .waiting = _waitingBytes, .waitingMade = _waitingMade };
    uint64_t most = 0;
    for (const V3DSpace *space = _spaces; space != nullptr; space = space->next) {
        const uint64_t given = space->addresses.allocatedBytes();
        use.given += given;
        most = given > most ? given : most;
        use.spaces++;
    }
    use.free = _first != 0 ? (1ull << 32) - _first - most : 0;
    _lock.unlock();
    return use;
}

V3DMapping *
V3DMemory::takeWaiting(bool all)
{
    V3DMapping *taken = nullptr;
    if (all) {
        taken = _waiting;
        _waiting = nullptr;
        return taken;
    }
    for (V3DMapping **at = &_waiting; *at != nullptr;) {
        V3DMapping *mapping = *at;
        if (mapping->jobs == _jobs) {
            *at = mapping->next;
            mapping->next = taken;
            taken = mapping;
        } else {
            at = &mapping->next;
        }
    }
    return taken;
}

/// Nothing depends on the order in the list.
void
V3DMemory::prepend(V3DMapping **list, V3DMapping *more)
{
    if (more == nullptr) {
        return;
    }
    V3DMapping *last = more;
    while (last->next != nullptr) {
        last = last->next;
    }
    last->next = *list;
    *list = more;
}
