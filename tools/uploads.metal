// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// For tools/uploads.m
#include <metal_stdlib>
using namespace metal;

vertex float4 corner(uint k [[vertex_id]])
{
    return float4(k == 1 ? 3 : -1, k == 2 ? 3 : -1, 0, 1);
}

/// The pixel at the same place, of level 0
fragment float4 shows(float4 at [[position]], texture2d<float> from [[texture(0)]])
{
    return from.read(uint2(at.xy), 0);
}

/// The pixel at the same place of a picture of twice the size, with the bits of its colours turned round
fragment float4 turns(float4 at [[position]], texture2d<float> from [[texture(0)]])
{
    return 1 - from.read(2 * uint2(at.xy), 0);
}

struct Both {
    float4 first [[color(0)]], second [[color(1)]];
};

/// The second target gets red and green of what the first one has there already, and blue of a texture
fragment Both reads(float4 at [[position]], float4 is [[color(0)]], texture2d<float> from [[texture(0)]])
{
    return {is, float4(is.rg, from.read(uint2(at.xy), 0).b, 1)};
}

/// Every level gets pixels that say where they are
kernel void writes(texture2d<float, access::write> to [[texture(0)]], constant uint &salt [[buffer(0)]], uint2 at [[thread_position_in_grid]])
{
    if (at.x < to.get_width() && at.y < to.get_height()) {
        to.write(float4(at.x % 251, at.y % 241, (at.x + at.y + salt) % 239, 255) / 255, at);
    }
}
