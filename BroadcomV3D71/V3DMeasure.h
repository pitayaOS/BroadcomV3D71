// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DMeasure.h
//  BroadcomV3D71
//
//  Facts of the chip that no document has, measured on one (v3dstates=1): what its power controller says on the way through a reset, what the memory unit's
//  registers hold after one, also after a job that hung, and what becomes of bad accesses.
//
//  What is expected stands in V3DMeasure.cpp. Each step is said before it is done. A bad access with another answer than expected
//  does not end it, as long as it touched pages of ours only and the GPU came back; anything else does. A page without a valid entry is only read, its
//  entry names a page of ours all the same, and what is written to is a valid page of ours that may only be read.
//

#pragma once

#include "V3DGPU.h"
#include "V3DProgram.h"
#include "V3DSelfTest.h"

struct V3DMeasure {
    /// Where the bad accesses go: v3dCopyWords reads there when it writes to the compute memory's data. Nothing else is mapped there.
    static constexpr uint32_t kTestAddress = V3DSelfTest::kComputeAddress + 0x2000 + v3dCopyDistance;

    struct Memory {
        V3DWords compute;      // V3DSelfTest::kComputeBytes at V3DSelfTest::kComputeAddress
        V3DWords page;         // two pages of ours, 4 KiB each, one behind the other,
        uint64_t physical;     // and where the first is
        V3DWords spare;        // the page that V3DGPU was configured with for illegal addresses
        V3DWords entry;        // the word for kTestAddress in the table that the GPU has; 0, and again after this
    };
    void (*say)(void *context, const char *line);
    void (*busy)(void *context, bool keeps); // the other processors keep the memory busy from now on, or no longer
    void *context;

    /// `all`: the resets, the bad accesses and the job that hangs too, else only how the memory unit forgets and how long small jobs take.
    /// After the self-test has passed, with no program at the GPU. true: all is as expected. The GPU is as after recover() in any case; *reset says whether that went well.
    bool run(V3DGPU &gpu, const Memory &memory, bool all, IOReturn *reset);

private:
    struct Case {
        bool writes;           // to a page that may only be read; else reads one whose entry is not valid
    };
    static const Case kCases[];
    bool watchReset(V3DGPU &gpu, uint32_t *stays, IOReturn *reset);
    bool watchResets(V3DGPU &gpu, IOReturn *reset);
    bool turnEntries(V3DGPU &gpu, const Memory &memory, IOReturn *reset);
    void tellFailure(V3DGPU &gpu, const Memory &memory, uint32_t round, const char *part, IOReturn result, uint32_t got, uint32_t took, uint32_t flush, bool forgot);
    bool hang(V3DGPU &gpu, const Memory &memory, IOReturn *reset);
    void load(const Memory &memory, const V3DProgram &program, uint32_t target);
    bool tryCase(V3DGPU &gpu, const Memory &memory, const Case &c, unsigned *others, IOReturn *reset); // *others: goes up with an answer that was not expected
};
