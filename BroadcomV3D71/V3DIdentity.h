// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DIdentity.h
//  BroadcomV3D71
//
//  What the GPU says it is.
//

#pragma once

#include "V3DPlatform.h"

struct V3DIdentity {
    uint32_t hubWords[4], coreWords[2], mmuWord; // as read
    uint32_t patch;                              // 7.1.patch
    uint32_t cores, slices, qpus;
    uint32_t tmusPerSlice;
    uint32_t virtualBits, physicalBits;          // of the addresses the GPU's MMU takes and gives
    uint32_t vertexBytes;                        // of memory for vertices on their way through

    /// Only for a GPU that is powered and out of reset. Anything but a V3D 7.1 is kIOReturnUnsupported.
    IOReturn read(const V3DWords &hub, const V3DWords &core);
};
