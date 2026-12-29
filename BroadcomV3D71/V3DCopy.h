// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DCopy.h
//  BroadcomV3D71
//
//  A copy of a picture by the GPU's own unit for that (TFU), from rows into the GPU's order: what a program may ask for, where both ends of it
//  are, and the unit's registers. The program gives sizes and addresses and never a register's word.
//

#pragma once

#include "V3DPlatform.h"

struct BroadcomV3D71Move;

struct V3DCopy {
    /// The words of the unit's registers, by their names in Mesa's v3dx_tfu.c (MIT)
    struct Words {
        uint32_t icfg, iia, iis, ioa, ioc, ios;
    };

    static constexpr uint32_t kMostSize = 16384 - 1; // pixels each way: 14 bits
    /// Microseconds: as long as other jobs may take. 85 MB should take 15 ms, but beside programs that keep the memory busy a job was seen to take 27
    /// times as long, and a slow copy must not be taken for one that hangs. A unit that hangs costs this once, as it is not used again. (Not covered: three
    /// cores that read small blocks from all over memory made a drawing 180 times as long, V3DGPU.cpp; a copy like that would be 2.7 s.)
    static constexpr uint32_t kLimit = 2000000;

    uint64_t from, fromBytes, to, toBytes; // both ends, from the first byte that is touched
    Words words;

    /// kIOReturnBadArgument: nothing that the unit can do, or an end past the GPU's addresses, or one end in the other. Whether there is memory
    /// is not looked at: V3DTables::reaches().
    IOReturn make(const BroadcomV3D71Move &move);
};
