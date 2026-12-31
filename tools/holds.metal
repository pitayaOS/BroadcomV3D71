// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// The functions of tools/holds.m
#include <metal_stdlib>
using namespace metal;
struct Out { float4 position [[position]]; float2 from; };
vertex Out corner(uint i [[vertex_id]]) { const float2 at(float(i & 1) * 2, float(i >> 1) * 2); return {float4(at.x * 2 - 1, 1 - at.y * 2, 0, 1), at}; }
vertex Out corners(uint i [[vertex_id]], const device float4 *places [[buffer(0)]]) { return {float4(places[i].xy, 0, 1), places[i].zw}; }
constexpr sampler nearest_(filter::nearest);
fragment half4 colour() { return half4(0.25, 0.5, 0.75, 1); }
// as a glass has it: what is behind it, and a shape
fragment half4 glass_shows(Out i [[stage_in]], texture2d<half> behind [[texture(3)]], texture2d<float> shape [[texture(4)]])
{
    return behind.sample(nearest_, i.from) * 0.5h + half4(saturate(shape.sample(nearest_, i.from))) * 0.25h;
}
fragment half4 icon_shows(Out i [[stage_in]], texture2d<float> icon [[texture(0)]]) { return half4(saturate(icon.sample(nearest_, i.from))); }
// numbers out of a buffer into a texture, by a pass and by a kernel
fragment half4 puts(Out i [[stage_in]], const device half4 *pixels [[buffer(0)]], constant uint &width [[buffer(1)]]) { const uint2 at = uint2(i.position.xy); return pixels[at.y * width + at.x]; }
kernel void writes(texture2d<half, access::write> to [[texture(0)]], const device half4 *pixels [[buffer(0)]], constant uint &width [[buffer(1)]], uint2 at [[thread_position_in_grid]]) { to.write(pixels[at.y * width + at.x], at); }
