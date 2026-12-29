// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DTables.cpp
//  BroadcomV3D71
//

#include "V3DTables.h"

namespace {

constexpr uint32_t kWritable = 1 << 29;
constexpr uint32_t kValid = 1 << 28;
constexpr uint64_t kPhysicalLimit = 1ull << 36;
constexpr uint32_t kPages = V3DTables::kBytes / 4;
constexpr uint32_t kPart = V3DTables::kPartEntries;

IOReturn
check(uint32_t address, uint32_t length)
{
    if (address % V3DTables::kPage != 0 || length % V3DTables::kPage != 0 || length == 0) {
        return kIOReturnNotAligned;
    }
    const uint32_t first = address / V3DTables::kPage;
    return first == 0 || first + length / V3DTables::kPage > kPages ? kIOReturnNoSpace : kIOReturnSuccess;
}

/// Calls `each` with the entries from `first` to `end`, those of one part at a time, until it returns false.
template <typename Each>
bool
forParts(uint32_t first, uint32_t end, Each each)
{
    while (first < end) {
        const uint32_t part = (first / kPart + 1) * kPart, next = part < end ? part : end;
        if (!each(first, next)) {
            return false;
        }
        first = next;
    }
    return true;
}

} // namespace

void
V3DTables::add(const V3DWords &words, uint64_t physical)
{
    if (_count < kMost) {
        _tables[_count++] = { .words = words, .physical = physical };
    }
}

void
V3DTables::removeAll()
{
    _lock.lock();
    for (unsigned i = 0; i < _count; i++) {
        if (_tables[i].space != nullptr) {
            _tables[i].space->table = 0;
        }
        _tables[i] = {};
    }
    _count = 0;
    _lock.unlock();
}

IOReturn
V3DTables::map(V3DSpace *space, uint32_t address, uint64_t physical, uint32_t length, bool writable)
{
    const IOReturn result = check(address, length);
    if (result != kIOReturnSuccess || physical % kPage != 0) {
        return result != kIOReturnSuccess ? result : kIOReturnNotAligned;
    }
    if (physical >= kPhysicalLimit || length > kPhysicalLimit - physical) {
        return kIOReturnNoSpace;
    }
    const uint32_t first = entries(address), count = entries(length);
    // The memory for entries is taken without the lock, as that can take a while. Another thread may bring the same part meanwhile.
    for (uint32_t part = first / kPart; part <= (first + count - 1) / kPart; part++) {
        _lock.lock();
        const bool there = space->parts[part] != nullptr;
        _lock.unlock();
        if (there) {
            continue;
        }
        uint32_t *made = static_cast<uint32_t *>(v3dAllocate(kPart * sizeof(uint32_t)));
        if (made == nullptr) {
            return kIOReturnNoMemory;
        }
        _lock.lock();
        if (space->parts[part] == nullptr) {
            space->parts[part] = made;
            made = nullptr;
        }
        _lock.unlock();
        if (made != nullptr) {
            v3dFree(made, kPart * sizeof(uint32_t));
        }
    }
    _lock.lock();
    const bool free = forParts(first, first + count, [space](uint32_t at, uint32_t end) {
        const uint32_t *entries = space->parts[at / kPart] + at % kPart;
        uint32_t taken = 0;
        for (uint32_t i = 0; i < end - at; i++) {
            taken |= entries[i];
        }
        return taken == 0;
    });
    if (!free) {
        _lock.unlock();
        return kIOReturnBusy;
    }
    // for the entry of the address 0
    const uint32_t entry = (kValid | (writable ? kWritable : 0) | static_cast<uint32_t>(physical / kPage)) - first;
    forParts(first, first + count, [this, space, entry](uint32_t at, uint32_t end) {
        uint32_t *entries = space->parts[at / kPart] + at % kPart;
        for (uint32_t i = 0; i < end - at; i++) {
            entries[i] = entry + at + i;
        }
        if (space->table != 0) {
            const V3DWords words = _tables[space->table - 1].words;
            for (uint32_t i = at; i < end; i++) {
                words.write(4 * i, entry + i);
            }
        }
        return true;
    });
    changed(space);
    const uint64_t from = physical > _low.start ? physical : _low.start, end = physical + length, lowEnd = _low.start + _low.length, to = end < lowEnd ? end : lowEnd;
    __atomic_store_n(&_mapped, _mapped + count, __ATOMIC_RELAXED);
    __atomic_store_n(&_mappedLow, _mappedLow + (to > from ? (to - from) / kPage : 0), __ATOMIC_RELAXED);
    _lock.unlock();
    return kIOReturnSuccess;
}

IOReturn
V3DTables::unmap(V3DSpace *space, uint32_t address, uint32_t length)
{
    const IOReturn result = check(address, length);
    if (result != kIOReturnSuccess) {
        return result;
    }
    const uint32_t first = entries(address), count = entries(length);
    _lock.lock();
    forParts(first, first + count, [this, space](uint32_t at, uint32_t end) {
        uint32_t *part = space->parts[at / kPart];
        if (part == nullptr) {
            return true;
        }
        const V3DWords words = space->table != 0 ? _tables[space->table - 1].words : V3DWords();
        for (uint32_t i = at; i < end; i++) {
            if (part[i % kPart] != 0) {
                part[i % kPart] = 0;
                if (words.isValid()) {
                    words.write(4 * i, 0);
                }
            }
        }
        return true;
    });
    changed(space);
    _lock.unlock();
    return kIOReturnSuccess;
}

bool
V3DTables::reaches(const V3DSpace *space, uint64_t address, uint64_t bytes, bool writes)
{
    if (bytes == 0 || address >= 1ull << 32 || bytes > (1ull << 32) - address) {
        return false;
    }
    const uint32_t wanted = kValid | (writes ? kWritable : 0);
    _lock.lock();
    const bool all = forParts(static_cast<uint32_t>(address / kPage), static_cast<uint32_t>((address + bytes - 1) / kPage + 1), [space, wanted](uint32_t at, uint32_t end) {
        const uint32_t *part = space->parts[at / kPart];
        uint32_t has = part != nullptr ? wanted : 0;
        for (uint32_t i = at; part != nullptr && i < end; i++) {
            has &= part[i % kPart];
        }
        return has == wanted;
    });
    _lock.unlock();
    return all;
}

/// The entries are in memory before anybody sees the number. A table that no space has is not the GPU's.
void
V3DTables::changed(const V3DSpace *space)
{
    if (space->table != 0) {
        v3dMemoryBarrier();
        __atomic_fetch_add(&_changes, 1, __ATOMIC_RELEASE);
    }
}

uint64_t
V3DTables::load(V3DSpace *space)
{
    _lock.lock();
    if (_count == 0) {
        _lock.unlock();
        return 0;
    }
    if (space->table == 0) {
        unsigned oldest = 0;
        for (unsigned i = 1; i < _count; i++) {
            const Table &a = _tables[i], &b = _tables[oldest];
            if (b.space != nullptr && (a.space == nullptr || a.used < b.used)) {
                oldest = i;
            }
        }
        Table &table = _tables[oldest];
        for (uint32_t part = 0; part < kParts; part++) {
            const uint32_t *from = space->parts[part];
            if (from == nullptr && (table.space == nullptr || table.space->parts[part] == nullptr)) {
                continue; // nothing there before, and nothing now
            }
            for (uint32_t i = 0; i < kPart; i++) {
                table.words.write(4 * (part * kPart + i), from != nullptr ? from[i] : 0);
            }
        }
        if (table.space != nullptr) {
            table.space->table = 0;
        }
        table.space = space;
        space->table = oldest + 1;
        changed(space);
    }
    Table &table = _tables[space->table - 1];
    table.used = ++_loads;
    const uint64_t physical = table.physical;
    _lock.unlock();
    return physical;
}

void
V3DTables::drop(V3DSpace *space)
{
    _lock.lock();
    Table *table = space->table != 0 ? &_tables[space->table - 1] : nullptr;
    for (uint32_t part = 0; part < kParts; part++) {
        if (space->parts[part] == nullptr) {
            continue;
        }
        for (uint32_t i = 0; table != nullptr && i < kPart; i++) {
            table->words.write(4 * (part * kPart + i), 0);
        }
        v3dFree(space->parts[part], kPart * sizeof(uint32_t));
        space->parts[part] = nullptr;
    }
    if (table != nullptr) {
        changed(space);
        table->space = nullptr;
        space->table = 0;
    }
    _lock.unlock();
}
