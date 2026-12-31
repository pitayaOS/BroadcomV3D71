// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// The functions of tools/readers.m
#include <metal_stdlib>
using namespace metal;

struct Corner { float2 at; float2 from; };
struct Said { float4 colour; float4 by; };
struct Out { float4 position [[position]]; float2 from; float4 tint [[flat]]; };

vertex Out corners(uint i [[vertex_id]], uint n [[instance_id]], const device Corner *c [[buffer(0)]], constant Said &said [[buffer(1)]])
{
    Out o;
    o.position = float4(c[i].at + 0.11 * float(n), 0.5, 1);
    o.from = c[i].from;
    o.tint = said.colour;
    return o;
}
// with a depth in the eye's direction: numbers are not even over the triangle
vertex Out leaning(uint i [[vertex_id]], const device Corner *c [[buffer(0)]], constant Said &said [[buffer(1)]])
{
    Out o;
    const float w = 1 + (i % 3 == 1 ? 1.5 : 0);
    o.position = float4(c[i].at * w, 0.5 * w, w);
    o.from = c[i].from;
    o.tint = said.colour;
    return o;
}
// the place of a texture's pixels says where the corners are
vertex Out looking(uint i [[vertex_id]], const device Corner *c [[buffer(0)]], constant Said &said [[buffer(1)]], texture2d<float> t [[texture(0)]])
{
    Out o;
    const uint2 size = uint2(t.get_width(), t.get_height());
    const float4 there = t.read(min(uint2(c[i].from * float2(size)), size - 1));
    o.position = float4(c[i].at + 0.05 * there.xy, 0.5, 1);
    o.from = c[i].from;
    o.tint = there * said.colour;
    return o;
}
// corners that were drawn: a pixel each, x and y from 0 to 1 and where to look
vertex Out drawn(uint i [[vertex_id]], const device float4 *c [[buffer(0)]], constant Said &said [[buffer(1)]])
{
    Out o;
    o.position = float4(c[i].xy * 2 - 1, 0.5, 1);
    o.from = c[i].zw;
    o.tint = said.colour;
    return o;
}

fragment float4 plain(Out i [[stage_in]]) { return i.tint; }
fragment float4 take(Out i [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) { return t.sample(s, i.from); }
fragment float4 mixed(Out i [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) { return t.sample(s, i.from) * i.tint; }
fragment float4 two(Out i [[stage_in]], texture2d<float> t [[texture(0)]], texture2d<float> u [[texture(1)]], sampler s [[sampler(0)]]) { return t.sample(s, i.from) * 0.5 + u.sample(s, i.from.yx) * i.tint * 0.5; }
fragment float4 beside(Out i [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], constant Said &said [[buffer(0)]])
{
    return (t.sample(s, i.from + said.by.xy) + t.sample(s, i.from - said.by.xy) + t.sample(s, i.from + said.by.zw) + t.sample(s, i.from - said.by.zw)) * 0.25;
}
fragment float4 wave(Out i [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) { return t.sample(s, i.from + 0.3 * sin(i.from.yx * 9.0)); }
// by the pixel's own place
fragment float4 there(Out i [[stage_in]], texture2d<float> t [[texture(0)]], constant Said &said [[buffer(0)]])
{
    return t.read(min(uint2(i.position.xy) + uint2(said.by.xy * 100), uint2(t.get_width(), t.get_height()) - 1)) * 0.9;
}
fragment float4 gathers(Out i [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) { return t.gather(s, i.from, int2(3, -2)); }
fragment float4 again(Out i [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) { return t.sample(s, i.from + 0.2 * t.sample(s, i.from).xy); }
fragment float4 leaves(Out i [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]])
{
    if (fract(i.from.x * 7) < 0.4) { discard_fragment(); }
    return t.sample(s, i.from);
}
// draws, and writes six corners into a buffer (as `drawn` has them): the place `from`, whole
fragment float4 stores(Out i [[stage_in]], constant Said &said [[buffer(0)]], device float4 *to [[buffer(3)]])
{
    for (uint k = 0; k < 6; k++) {
        const float2 c = float2(k % 3 == 1 || k == 4, k > 1 && k != 3);
        to[k] = float4(c, said.by.xy + c * said.by.zw);
    }
    return i.tint;
}
// what is in the tile
fragment float4 over(Out i [[stage_in]], float4 is [[color(0)]]) { return float4(is.rgb * 0.5 + i.tint.rgb * 0.4 * is.a, is.g * 0.5 + 0.3); }
struct Two { float4 first [[color(0)]]; float4 second [[color(1)]]; };
struct Lay { float4 second [[color(1)]]; };
fragment Lay lay(Out i [[stage_in]]) { Lay o; o.second = float4(i.from, i.tint.z, 1); return o; }
fragment float4 use(Out i [[stage_in]], float4 laid [[color(1)]]) { return float4(laid.rgb * i.tint.rgb, 1) * 0.5; }
struct Three { float4 first [[color(0)]]; float4 second [[color(1)]]; float4 third [[color(2)]]; };
fragment Three three(Out i [[stage_in]]) { return {float4(i.tint.rgb, 1), i.tint, i.tint.bgra}; }
fragment Two both(Out i [[stage_in]]) { Two o; o.first = i.tint * 0.5; o.second = float4(i.from.yx, 0.5, 1); return o; }

struct Given { texture2d<float> t [[id(0)]]; };
fragment float4 given(Out i [[stage_in]], constant Given &g [[buffer(2)]], sampler s [[sampler(0)]]) { return g.t.sample(s, i.from) * 0.9; }
fragment float4 oneof(Out i [[stage_in]], array<texture2d<float>, 4> t [[texture(4)]], sampler s [[sampler(0)]], constant Said &said [[buffer(0)]]) { return t[uint(said.by.w * 3.99)].sample(s, i.from) * 0.8 + 0.1; }
fragment float4 sliced(Out i [[stage_in]], texture2d_array<float> t [[texture(0)]], sampler s [[sampler(0)]], constant Said &said [[buffer(0)]]) { return t.sample(s, i.from, uint(said.by.w * 2.99)); }
fragment uint4 number(Out i [[stage_in]], texture2d<uint> t [[texture(0)]]) { const uint v = t.read(uint2(i.from * float2(t.get_width() - 1, t.get_height() - 1))).x; return uint4(v, 0, 0, 0); }
fragment float4 numbered(Out i [[stage_in]], texture2d<uint> t [[texture(0)]]) { const uint v = t.read(uint2(i.from * float2(t.get_width() - 1, t.get_height() - 1))).x; return unpack_unorm4x8_to_float(v); }

kernel void whole(texture2d<float> t [[texture(0)]], device float4 *to [[buffer(0)]], uint2 at [[thread_position_in_grid]]) { to[at.y * t.get_width() + at.x] = t.read(at); }
kernel void tint(texture2d<float> from [[texture(0)]], texture2d<float, access::write> to [[texture(1)]], uint2 at [[thread_position_in_grid]])
{
    if (at.x < to.get_width() && at.y < to.get_height()) {
        const uint2 size = uint2(from.get_width(), from.get_height());
        to.write(from.read(at * size / uint2(to.get_width(), to.get_height())).bgra * 0.9 + 0.05, at);
    }
}
kernel void place(device Corner *c [[buffer(0)]], constant Said &said [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    const uint k = i % 6;
    const bool r = k % 3 == 1 || k == 4, b = k > 1 && k != 3;
    c[i].at = float2(r ? max(said.colour.x, said.colour.y) : min(said.colour.x, said.colour.y), b ? said.colour.z : said.colour.w) * 2 - 1;
    c[i].from = float2(r ? said.by.x : said.by.y, b ? said.by.z : said.by.w);
}
