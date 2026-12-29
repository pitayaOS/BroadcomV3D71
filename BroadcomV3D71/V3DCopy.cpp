// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  V3DCopy.cpp
//  BroadcomV3D71
//

#include "V3DCopy.h"
#include "BroadcomV3D71Interface.h"

namespace {

constexpr uint64_t kAddresses = 1ull << 32;

// The fields: Mesa's src/broadcom/common/v3d_tfu.h (MIT)
constexpr uint32_t kInterrupts = 1 << 0; // in ICFG: the end is told
constexpr uint32_t kTypeShift = 16, kFromShift = 23, kFromRows = 0;
constexpr uint32_t kToShift = 12, kStrideShift = 16;

/// The unit does not change a bit of these: the formats that Mesa takes for exact copies, by the bytes of a pixel
constexpr uint32_t
typeOf(uint32_t pixelBytes)
{
    return pixelBytes == 1 ? 0 : pixelBytes == 2 ? 16 : pixelBytes == 4 ? 29 : pixelBytes == 8 ? 18 : 31; // R8, R16F, R32F, RGBA16F, RGBA32F
}

/// Of a block of 256 bytes of the GPU's order, in pixels
constexpr uint32_t blockWidth(uint32_t pixelBytes) { return pixelBytes <= 2 ? 16 : pixelBytes <= 8 ? 8 : 4; }
constexpr uint32_t blockHeight(uint32_t pixelBytes) { return pixelBytes == 1 ? 16 : pixelBytes <= 4 ? 8 : 4; }

} // namespace

IOReturn
V3DCopy::make(const BroadcomV3D71Move &move)
{
    const uint32_t cpp = move.pixelBytes;
    if ((cpp != 1 && cpp != 2 && cpp != 4 && cpp != 8 && cpp != 16) || move.width == 0 || move.height == 0 || move.width > kMostSize
        || move.height > kMostSize || (move.layout != kBroadcomV3D71MoveUIF && move.layout != kBroadcomV3D71MoveUIFTurned) || move.reserved != 0) {
        return kIOReturnBadArgument;
    }
    const uint32_t across = blockWidth(cpp), down = blockHeight(cpp);
    // a picture so narrow lies in another order, which nobody needs to have copied by the unit
    if (move.width <= 2 * across || move.paddedHeight % down != 0 || move.paddedHeight < move.height || move.paddedHeight / down > 0xffff
        || move.rowBytes % cpp != 0 || move.rowBytes / cpp < move.width || move.rowBytes / cpp > 0xffff || move.from % cpp != 0 || move.to % 4096 != 0) {
        return kIOReturnBadArgument;
    }
    // There a block's row is told by its number with the bit of 16 turned round: with fewer than 32 in the last lot it lies behind the end
    if (move.layout == kBroadcomV3D71MoveUIFTurned && move.paddedHeight / down % 32 != 0) {
        return kIOReturnBadArgument;
    }
    from = move.from;
    fromBytes = static_cast<uint64_t>(move.rowBytes) * (move.height - 1) + static_cast<uint64_t>(move.width) * cpp;
    to = move.to;
    // four blocks are the least that the order has across
    toBytes = static_cast<uint64_t>((move.width + 4 * across - 1) / (4 * across) * (4 * across)) * cpp * move.paddedHeight;
    if (from == 0 || to == 0 || from + fromBytes > kAddresses || to + toBytes > kAddresses || (from < to + toBytes && to < from + fromBytes)) {
        return kIOReturnBadArgument;
    }
    words = {
        .icfg = kInterrupts | typeOf(cpp) << kTypeShift | kFromRows << kFromShift,
        .iia = move.from,
        .iis = move.rowBytes / cpp,
        .ioa = move.to,
        .ioc = move.layout << kToShift | move.paddedHeight / down << kStrideShift,
        .ios = move.height << 16 | move.width,
    };
    return kIOReturnSuccess;
}
