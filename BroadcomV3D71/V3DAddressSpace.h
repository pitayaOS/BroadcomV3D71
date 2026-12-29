// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DAddressSpace.h
//  BroadcomV3D71
//
//  Which of a program's 4 GiB of addresses are taken. Every program has a set of its own: see V3DTables.h.
//

#pragma once

#include "V3DPlatform.h"

class V3DAddressSpace {
public:
    /// What is given out is a multiple of this, the CPU's page, which is four of the GPU's.
    static constexpr uint32_t kUnit = 16384;
    /// One bit a unit
    static constexpr uint32_t kMapWords = (1ull << 32) / kUnit / 64;

    V3DAddressSpace() = default;
    /// `map` is kMapWords words of zeros. Addresses below `first`, a multiple of kUnit and not 0, are never given out.
    V3DAddressSpace(uint64_t *map, uint32_t first);

    /// Addresses for `bytes`, rounded up to kUnit, the lowest that are free. 0: there are none, or `bytes` is 0.
    uint32_t allocate(uint64_t bytes);
    /// Gives back what allocate() gave, whole or in part. kIOReturnBadArgument, and nothing freed, if any of it is not taken or
    /// was never to be given out.
    IOReturn free(uint32_t address, uint64_t bytes);
    uint64_t allocatedBytes() const { return static_cast<uint64_t>(_taken) * kUnit; }

private:
    uint64_t *_map = nullptr;
    uint32_t _first = 0; // in units
    uint32_t _taken = 0; // units
};
