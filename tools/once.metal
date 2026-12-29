// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// The functions of tools/once.m
#include <metal_stdlib>
using namespace metal;

struct Corner { float2 at; float2 from; };
struct Out { float4 position [[position]]; float2 from; float4 tint [[flat]]; };
struct Other { float4 position [[position]]; float4 tint; float2 before; float2 from; };
struct Said { float4 colour; float4 by; };

vertex Out corners(uint i [[vertex_id]], uint n [[instance_id]], const device Corner *c [[buffer(0)]], constant Said &said [[buffer(1)]])
{
    Out o;
    o.position = float4(c[i].at + 0.13 * float(n), 0.5, 1);
    o.from = c[i].from;
    o.tint = said.colour * (i < 3 ? 1.0 : 0.8);
    return o;
}
// the same in another order, and with numbers before the one that says where to look
vertex Other others(uint i [[vertex_id]], const device Corner *c [[buffer(0)]], constant Said &said [[buffer(1)]])
{
    Other o;
    o.position = float4(c[i].at, 0.5, 1);
    o.before = c[i].at * 0.01 + 0.9;
    o.tint = said.colour;
    o.from = c[i].from;
    return o;
}
// what is in the picture says the colour, and a little of the place: read by the vertices
vertex Out looking(uint i [[vertex_id]], const device Corner *c [[buffer(0)]], constant Said &said [[buffer(1)]], texture2d<float> t [[texture(0)]])
{
    Out o;
    const uint2 size = uint2(t.get_width(), t.get_height());
    const float4 there = t.read(min(uint2(c[i].from * float2(size)), size - 1));
    o.position = float4(c[i].at + 0.05 * there.xy, 0.5, 1);
    o.from = c[i].from;
    o.tint = there;
    return o;
}

fragment float4 paint(Out i [[stage_in]], constant Said &said [[buffer(0)]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]])
{
    return float4(i.tint.rgb * (0.5 + 0.5 * i.from.x) * t.sample(s, i.from).rgb, 1) * i.tint.a;
}
fragment float4 plain(Out i [[stage_in]]) { return i.tint; }
fragment float4 take(Out i [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) { return t.sample(s, i.from); }
fragment float4 darker(Out i [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) { return t.sample(s, i.from) * 0.75; }
fragment float4 beside(Out i [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], constant Said &said [[buffer(0)]])
{
    return (t.sample(s, i.from + said.by.xy) + t.sample(s, i.from - said.by.xy) + t.sample(s, i.from + said.by.zw) + t.sample(s, i.from - said.by.zw)) * 0.25;
}
fragment float4 second(Other i [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) { return t.sample(s, i.from) * i.tint + 0.001 * i.before.x; }
// nobody knows before where this looks
fragment float4 wave(Out i [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) { return t.sample(s, i.from + 0.4 * sin(i.from.yx * 9.0)); }
fragment float4 vertexs(Out i [[stage_in]]) { return i.tint; }
// what is in the tile already
fragment float4 over(Out i [[stage_in]], float4 there [[color(0)]]) { return float4(there.rgb * 0.5 + i.tint.rgb * 0.4, 1); }
struct Two { float4 first [[color(0)]]; float4 second [[color(1)]]; };
struct Lay { float4 second [[color(1)]]; };
fragment Lay lay(Out i [[stage_in]]) { Lay o; o.second = float4(i.from, i.tint.z, 1); return o; }
fragment float4 use(Out i [[stage_in]], float4 laid [[color(1)]]) { return float4(laid.rgb * i.tint.rgb, 1) * 0.5; }
fragment Two both(Out i [[stage_in]]) { Two o; o.first = i.tint * 0.5; o.second = float4(i.from.yx, 0.5, 1); return o; }
// it writes a buffer as well
fragment float4 counted(Out i [[stage_in]], device atomic_uint *count [[buffer(1)]]) { atomic_fetch_add_explicit(count, 1, memory_order_relaxed); return i.tint * 0.5; }

kernel void tint(texture2d<float> from [[texture(0)]], texture2d<float, access::write> to [[texture(1)]], uint2 at [[thread_position_in_grid]])
{
    if (at.x < to.get_width() && at.y < to.get_height()) {
        const uint2 size = uint2(from.get_width(), from.get_height());
        to.write(from.read(at * size / uint2(to.get_width(), to.get_height())).bgra * 0.9 + 0.05, at);
    }
}
kernel void place(device Corner *c [[buffer(0)]], constant Said &said [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    c[i].at = float2(i % 3 == 1 || i == 4 ? said.colour.x : said.colour.y, i > 1 && i != 3 ? said.colour.z : said.colour.w) * 2 - 1;
    c[i].from = float2(i % 3 == 1 || i == 4 ? said.by.x : said.by.y, i > 1 && i != 3 ? said.by.z : said.by.w);
}
// a picture's memory as a buffer: `by` has its pixels a row and a height
fragment float4 bytes(Out i [[stage_in]], constant Said &said [[buffer(0)]], const device uchar4 *p [[buffer(1)]])
{
    const uint2 at = uint2(i.from * said.by.xy);
    return float4(p[at.y * uint(said.by.x) + at.x]).bgra / 255;
}
// a texture out of an argument buffer
struct Given { texture2d<float> t; };
fragment float4 given(Out i [[stage_in]], constant Given &g [[buffer(2)]], sampler s [[sampler(0)]]) { return g.t.sample(s, i.from); }
