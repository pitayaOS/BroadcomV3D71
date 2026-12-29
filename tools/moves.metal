// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// moves.metal: for tools/moves.m
#include <metal_stdlib>
using namespace metal;
kernel void all(texture2d<uint, access::read> t [[texture(0)]], device uint4 *o [[buffer(0)]], uint2 at [[thread_position_in_grid]]) { o[at.y * t.get_width() + at.x] = t.read(at); }
kernel void sum(texture2d<uint, access::read> t [[texture(0)]], device uint4 *o [[buffer(0)]], uint2 at [[thread_position_in_grid]]) { o[at.x] = t.read(at * uint2(t.get_width() / 64, 1) + uint2(at.x % 7, t.get_height() - 1)); }

vertex float4 whole(uint i [[vertex_id]]) { return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1); }
fragment uint4 shows(float4 at [[position]], texture2d<uint, access::read> t [[texture(0)]]) { return t.read(uint2(at.xy)); }
