// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// writes.metal: kernels that write textures, one with a sampler of its own, and fragment functions that name an input too many, for tools/calls.m. tools/build-plugin.sh compiles it for macOS 10.12 too: what Metal's
// compiler made then calls the same functions with other operands, and programs that were built then still bring it.
#include <metal_stdlib>
using namespace metal;

kernel void writes_2d(texture2d<float, access::write> t [[texture(0)]], uint2 at [[thread_position_in_grid]]) { t.write(float4(at.x), at); }
kernel void writes_array(texture2d_array<uint, access::write> t [[texture(0)]], uint2 at [[thread_position_in_grid]]) { t.write(uint4(at.y), at, 1); }
kernel void writes_3d(texture3d<float, access::write> t [[texture(0)]], uint3 at [[thread_position_in_grid]]) { t.write(float4(1), at); }

kernel void own_sampler(texture2d<float> t [[texture(0)]], device float4 *out [[buffer(0)]], uint2 at [[thread_position_in_grid]])
{
    constexpr sampler s(coord::pixel, filter::linear, address::clamp_to_edge);
    out[at.y * 16 + at.x] = t.sample(s, float2(at) + 0.25f, level(0));
}

// Two fragment functions that name an input which the vertex function does not hand on: one takes it. (Metal's
// compiler of today says of the other that nobody uses its input; what it made for macOS 10.12 does not say so.)
struct Given { float4 at [[position]]; float4 colour; };
struct Named { float2 place; uint kind [[flat]]; float4 colour; };
vertex Given gives(uint i [[vertex_id]]) { return { float4(i & 1, i >> 1, 0, 1), float4(1) }; }
fragment float4 names_only(Named in [[stage_in]]) { return in.colour; }
fragment float4 takes(Named in [[stage_in]]) { return in.colour + in.place.x + float(in.kind); }
