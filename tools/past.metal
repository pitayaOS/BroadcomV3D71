// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// past.metal: for tools/past.m
#include <metal_stdlib>
using namespace metal;
/// Every bit of a pixel the other way round; `most`: all bits of a channel, as a write of more than it holds gives the most it holds
kernel void turned2(texture2d<uint, access::read> in [[texture(0)]], texture2d<uint, access::write> out [[texture(1)]], constant uint &most [[buffer(0)]], uint2 at [[thread_position_in_grid]])
{
    out.write(in.read(at) ^ most, at);
}
kernel void turned3(texture3d<uint, access::read> in [[texture(0)]], texture3d<uint, access::write> out [[texture(1)]], constant uint &most [[buffer(0)]], uint3 at [[thread_position_in_grid]])
{
    out.write(in.read(at) ^ most, at);
}
struct Corner { float4 at [[position]]; };
vertex Corner corner(uint n [[vertex_id]], constant float4 &box [[buffer(0)]])
{
    return {float4(n & 1 ? box.z : box.x, n & 2 ? box.w : box.y, 0, 1)};
}
fragment uint4 seven()
{
    return uint4(7);
}
