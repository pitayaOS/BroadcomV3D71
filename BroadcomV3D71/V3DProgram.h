// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DProgram.h
//  BroadcomV3D71
//
//  A compiled GPU program and what it needs to run. V3DPrograms.cpp has them, made by tools/shaders.sh.
//

#pragma once

#include "V3DPlatform.h"

/// A word that the program reads.
struct V3DUniform {
    enum Kind : uint32_t {
        kConstant,
        kBufferAddress, // the GPU address of the program's buffer, plus `value`
    };
    Kind kind;
    uint32_t value;
};

struct V3DProgram {
    /// The QPU fetches this much past the last instruction, so it must be mapped too.
    static constexpr uint32_t kPrefetchBytes = 8;

    uint32_t threads;          // hardware threads that share a QPU's registers: 2 or 4
    bool singleSegment;        // the whole program is one thread segment
    const uint64_t *code;
    uint32_t instructions;
    const V3DUniform *uniforms; // in the order it reads them
    uint32_t uniformCount;
};

extern const V3DProgram v3dStorePattern;
/// Copies words from v3dCopyDistance bytes above its buffer to the buffer: buffer[i] = buffer[i + v3dCopyDistance / 4]
extern const V3DProgram v3dCopyWords;
constexpr uint32_t v3dCopyDistance = 0x07f00000; // as in shaders/generate.c
/// Reads the word v3dWaitsAt bytes above its buffer until it is not 0. It writes nothing.
extern const V3DProgram v3dWaitForEver;
constexpr uint32_t v3dWaitsAt = 0x1000;

/// What v3dStorePattern puts into word `i`.
constexpr uint32_t
v3dPattern(uint32_t i)
{
    return i * 0x01000193 ^ 0x5a5a5a5a;
}
