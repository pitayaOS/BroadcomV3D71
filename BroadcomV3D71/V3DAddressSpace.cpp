// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DAddressSpace.cpp
//  BroadcomV3D71
//

#include "V3DAddressSpace.h"

namespace {

constexpr uint32_t kUnits = V3DAddressSpace::kMapWords * 64;

/// Calls `each` with the words that the units from `first` to `end` are in, and their bits in it, until it returns false.
template <typename Each>
bool
forWords(uint32_t first, uint32_t end, Each each)
{
    while (first < end) {
        const uint32_t next = (first | 63) + 1 < end ? (first | 63) + 1 : end, count = next - first;
        if (!each(first / 64, (~0ull >> (64 - count)) << (first % 64))) {
            return false;
        }
        first = next;
    }
    return true;
}

} // namespace

V3DAddressSpace::V3DAddressSpace(uint64_t *map, uint32_t first) : _map(map), _first(first / kUnit) {}

uint32_t
V3DAddressSpace::allocate(uint64_t bytes)
{
    const uint64_t wanted = (bytes + kUnit - 1) / kUnit;
    if (_map == nullptr || wanted == 0 || wanted > kUnits - _first) {
        return 0;
    }
    uint32_t at = _first;
    while (at < kUnits) {
        const uint64_t free = ~_map[at / 64] >> (at % 64); // from here to the word's end; what comes from above is 0 and counts as taken
        if (free == 0) {
            at = (at | 63) + 1;
            continue;
        }
        at += static_cast<uint32_t>(__builtin_ctzll(free));
        if (wanted > kUnits - at) {
            return 0;
        }
        const uint32_t needed = at + static_cast<uint32_t>(wanted);
        uint32_t end = at; // of what is free
        while (end < needed) {
            const uint64_t used = _map[end / 64] >> (end % 64);
            if (used != 0) {
                end += static_cast<uint32_t>(__builtin_ctzll(used));
                break;
            }
            end = (end | 63) + 1;
        }
        if (end >= needed) {
            forWords(at, needed, [this](uint32_t word, uint64_t bits) {
                _map[word] |= bits;
                return true;
            });
            _taken += static_cast<uint32_t>(wanted);
            return at * kUnit;
        }
        at = end;
    }
    return 0;
}

IOReturn
V3DAddressSpace::free(uint32_t address, uint64_t bytes)
{
    const uint32_t first = address / kUnit;
    const uint64_t count = (bytes + kUnit - 1) / kUnit;
    if (_map == nullptr || address % kUnit != 0 || count == 0 || first < _first || count > kUnits - first) {
        return kIOReturnBadArgument;
    }
    const uint32_t end = first + static_cast<uint32_t>(count);
    if (!forWords(first, end, [this](uint32_t word, uint64_t bits) { return (_map[word] & bits) == bits; })) {
        return kIOReturnBadArgument;
    }
    forWords(first, end, [this](uint32_t word, uint64_t bits) {
        _map[word] &= ~bits;
        return true;
    });
    _taken -= static_cast<uint32_t>(count);
    return kIOReturnSuccess;
}
