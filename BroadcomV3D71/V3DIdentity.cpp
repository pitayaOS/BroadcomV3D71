// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DIdentity.cpp
//  BroadcomV3D71
//

#include "V3DIdentity.h"

namespace {

enum : uint32_t {
    kHubIdent0 = 0x08, // and three more
    kHubMMUDebugInfo = 0x1238,
    kCoreIdent0 = 0x00, // and one more
    kHubMagic = 0x42554856,  // "VHUB"
    kCoreMagic = 0x07443356, // "V3D", then the version
};

constexpr uint32_t
field(uint32_t word, uint32_t low, uint32_t bits)
{
    return (word >> low) & ((1u << bits) - 1);
}

} // namespace

IOReturn
V3DIdentity::read(const V3DWords &hub, const V3DWords &core)
{
    *this = {};
    for (uint32_t i = 0; i < 4; i++) {
        hubWords[i] = hub.read(kHubIdent0 + 4 * i);
    }
    for (uint32_t i = 0; i < 2; i++) {
        coreWords[i] = core.read(kCoreIdent0 + 4 * i);
    }
    if (hubWords[0] != kHubMagic || field(hubWords[1], 0, 4) != 7 || field(hubWords[1], 4, 4) != 1 || coreWords[0] != kCoreMagic) {
        return kIOReturnUnsupported;
    }
    mmuWord = hub.read(kHubMMUDebugInfo);
    patch = field(hubWords[3], 8, 8);
    cores = field(hubWords[1], 8, 4);
    slices = field(coreWords[1], 4, 4); // this, the QPUs and the memory for vertices: as Mesa's src/broadcom/common/v3d_device_info.c reads them (MIT)
    qpus = slices * field(coreWords[1], 8, 4);
    tmusPerSlice = field(coreWords[1], 12, 4);
    virtualBits = 30 + field(mmuWord, 4, 4);
    physicalBits = 30 + field(mmuWord, 8, 4);
    vertexBytes = field(coreWords[1], 28, 4) * 8192;
    return kIOReturnSuccess;
}
