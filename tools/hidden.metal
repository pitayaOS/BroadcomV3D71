// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// The functions of tools/hidden.m
#include <metal_stdlib>
using namespace metal;

struct Out { float4 position [[position]]; float2 from; float4 tint [[flat]]; };
struct Said { float4 colour; float2 size; float depth, shift; };
struct Corner { float2 at, from; };

// places in pixels
static float4 placed(float2 at, constant Said &said) { return float4(at.x * said.size.x - 1.0, 1.0 - at.y * said.size.y, said.depth, 1); }
vertex Out corners(uint i [[vertex_id]], uint n [[instance_id]], const device Corner *c [[buffer(0)]], constant Said &said [[buffer(1)]])
{
    Out o;
    o.position = placed(c[i].at + said.shift * float(n), said);
    o.from = c[i].from;
    o.tint = said.colour;
    return o;
}
// nobody knows before where these are
vertex Out bent(uint i [[vertex_id]], const device Corner *c [[buffer(0)]], constant Said &said [[buffer(1)]])
{
    Out o;
    o.position = placed(c[i].at + 9.0 * sin(c[i].at.yx * 0.02), said);
    o.from = c[i].from;
    o.tint = said.colour;
    return o;
}
struct Deep { float4 colour [[color(0)]]; float depth [[depth(any)]]; };
struct Two { float4 first [[color(0)]]; float4 second [[color(1)]]; };
struct Second { float4 second [[color(1)]]; };
struct Some { float4 colour [[color(0)]]; uint mask [[sample_mask]]; };

fragment float4 plain(Out i [[stage_in]]) { return i.tint; }
fragment float4 ramp(Out i [[stage_in]]) { return float4(i.tint.rgb * (0.3 + 0.7 * i.from.x) + 0.2 * i.from.y, 1) * i.tint.a; }
fragment float4 take(Out i [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) { return t.sample(s, i.from); }
// what is in the tile
fragment float4 over(Out i [[stage_in]], float4 there [[color(0)]]) { return float4(there.bgr * 0.6 + i.tint.rgb * 0.4, 1); }
// what is in the tile beside the pixel, in its square of 2 x 2; and how many of the four are drawn. No window may cut such a square, and what asks the GPU for others is drawn whole
fragment float4 steps(Out i [[stage_in]], float4 there [[color(0)]]) { return float4(abs(dfdx(there.rg)) + abs(dfdy(there.rg)), there.b, 1); }
fragment float4 group(Out i [[stage_in]]) { const float n = quad_sum(simd_is_helper_thread() ? 0.0f : 1.0f); return float4(n * 0.25, i.tint.g, 1 - n * 0.25, i.tint.a); }
fragment Second keep(Out i [[stage_in]], float4 there [[color(0)]]) { Second o; o.second = there; return o; }
// the same for the second colour, where it is still seen when somebody has painted over the first
fragment Second aside(Out i [[stage_in]], float4 there [[color(0)]]) { Second o; o.second = float4(abs(dfdx(there.rg)) + abs(dfdy(there.rg)), there.b, 1); return o; }
fragment float4 use(Out i [[stage_in]], float4 laid [[color(1)]]) { return float4(laid.gbr * 0.7 + 0.2 * i.tint.rgb, 1); }
fragment Two both(Out i [[stage_in]]) { Two o; o.first = i.tint; o.second = float4(i.from, i.tint.r, 1); return o; }
fragment Second lay(Out i [[stage_in]]) { Second o; o.second = float4(i.from.yx, i.tint.g, 1); return o; }
fragment float4 drops(Out i [[stage_in]]) { if (fract((i.position.x + i.position.y) / 24.0) < 0.4) { discard_fragment(); } return i.tint; }
fragment Some masked(Out i [[stage_in]]) { Some o; o.colour = i.tint; o.mask = fract(i.position.x / 32.0) < 0.5 ? 0u : 15u; return o; }
fragment Deep deep(Out i [[stage_in]]) { Deep o; o.colour = i.tint; o.depth = 0.2 + 0.6 * i.from.x; return o; }
// and what must run
fragment float4 counted(Out i [[stage_in]], device atomic_uint *count [[buffer(1)]]) { atomic_fetch_add_explicit(count, 1, memory_order_relaxed); return i.tint; }
fragment float4 noted(Out i [[stage_in]], texture2d<float, access::write> to [[texture(1)]]) { to.write(i.tint + 0.1, uint2(i.position.xy) % 64); return i.tint; }

kernel void tint(texture2d<float> from [[texture(0)]], texture2d<float, access::write> to [[texture(1)]], uint2 at [[thread_position_in_grid]]) { to.write(from.read(at * 4 + 9).bgra * 0.9, at); }
