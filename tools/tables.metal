// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// The functions of tools/tables.m
#include <metal_stdlib>
using namespace metal;
typedef uint F(uint);
typedef float2 P(uint);
[[visible]] uint one(uint x) { return x + 1; }
[[visible]] uint two(uint x) { return x * 2 + 100; }
[[visible]] uint three(uint x) { uint s = 0; for (uint k = 0; k < (x & 15); k++) { s = s * 3 + k; } return s; }
[[visible]] uint four(uint x) { return x ^ 0xf0f0; }
[[visible]] float2 left(uint i) { return float2(i & 1, i >> 1) * 4 - 1; }
[[visible]] float2 right(uint i) { return 1 - float2(i & 1, i >> 1) * 2.6f; }

// what is in a table of five places, and whether the second table is there
kernel void looks(visible_function_table<F> t [[buffer(1)]], visible_function_table<F> u [[buffer(2)]], device uint4 *o [[buffer(8)]], uint i [[thread_position_in_grid]])
{
    F *f = t[i % 5];
    o[i] = uint4(f != nullptr ? f(i) : 0xeeee, t.size(), is_null_visible_function_table(u) ? 77 : u.size(), i);
}

struct Inside { visible_function_table<F> t; uint n; array<visible_function_table<F>, 2> two; };
kernel void inside(constant Inside &a [[buffer(0)]], device uint4 *o [[buffer(8)]], uint i [[thread_position_in_grid]])
{
    o[i] = uint4(a.t[i % a.t.size()](i), a.two[0][0](a.n), a.two[1][(i >> 1) & 1](i), a.two[i & 1].size());
}

vertex float4 corners(uint i [[vertex_id]], uint j [[instance_id]], visible_function_table<P> t [[buffer(3)]]) { return float4(t[j](i), 0, 1); }
fragment uint4 colours(float4 at [[position]], visible_function_table<F> t [[buffer(4)]])
{
    const uint2 p = uint2(at.xy);
    return uint4(t[(p.x + p.y * 3) & 3](p.x), t[(p.x >> 3) & 3](p.y), p);
}

struct Pixel { uint4 c [[color(0)]]; };
kernel void changes(imageblock<Pixel, imageblock_layout_implicit> tile, visible_function_table<F> t [[buffer(5)]], ushort2 at [[thread_position_in_threadgroup]])
{
    Pixel p = tile.read(at);
    p.c.x = t[(at.x + at.y) % 3](p.c.x);
    p.c.w += t.size();
    tile.write(p, at);
}
