// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// pictures.metal: for tools/pictures.m
#include <metal_stdlib>
using namespace metal;
kernel void turned(texture2d<float, access::read> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], uint2 at [[thread_position_in_grid]])
{
    const float4 c = in.read(at);
    out.write(float4(1 - c.rgb, c.a), at);
}
