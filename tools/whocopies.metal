// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// For tools/whocopies.m: a draw that looks at one pixel of a texture. The driver cannot know at which, and has to have all of it in the GPU's own order
#include <metal_stdlib>
using namespace metal;

vertex float4 corner(uint k [[vertex_id]])
{
    return float4(k == 1 ? 3 : -1, k == 2 ? 3 : -1, 0, 1);
}

fragment float4 onePixel(texture2d<float> from [[texture(0)]], constant uint2 &at [[buffer(0)]])
{
    return from.read(at);
}
