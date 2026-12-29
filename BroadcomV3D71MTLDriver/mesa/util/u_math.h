// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  u_math.h
//  BroadcomV3D71MTLDriver
//
//  Ours, not Mesa's: the few things of Mesa's util/u_math.h that its packers of GPU commands use. See README.txt.
//

#pragma once

#include <stdint.h>
#include <string.h>

/// The bits of a float, and back
static inline uint32_t fui(float f)
{
    uint32_t bits;
    memcpy(&bits, &f, sizeof(bits));
    return bits;
}

static inline float uif(uint32_t bits)
{
    float f;
    memcpy(&f, &bits, sizeof(f));
    return f;
}

/// The largest and smallest numbers of so many bits
static inline uint64_t u_uintN_max(unsigned bits)
{
    return bits >= 64 ? UINT64_MAX : (1ull << bits) - 1;
}

static inline int64_t u_intN_max(unsigned bits)
{
    return (int64_t)(u_uintN_max(bits) >> 1);
}

static inline int64_t u_intN_min(unsigned bits)
{
    return -u_intN_max(bits) - 1;
}
