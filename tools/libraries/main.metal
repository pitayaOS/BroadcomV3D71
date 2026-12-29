// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#include <metal_stdlib>
using namespace metal;
struct Pair { float a; uint b; };
struct Wide { float4 a; uint b; float c[3]; };
extern float outer_mix(Pair p);
extern Wide outer_wide(Wide w);
extern void outer_store(device float *to, uint i, float x);
extern uint outer_count(device atomic_uint *n);
extern float inner_hidden(float x);
extern float outer_pixel(texture2d<float> t, sampler s, float2 at);
extern void outer_turn(threadgroup float *all, uint i);
extern uint outer_sum(uint x);
extern float4 outer_colour(float2 at);
extern float4 outer_place(uint i);
extern constant float kShared[4];

kernel void mixes(device float *a [[buffer(0)]], uint i [[thread_position_in_grid]]) { Pair p = {a[i], i}; a[i] = outer_mix(p); }
kernel void stores(device float *a [[buffer(0)]], uint i [[thread_position_in_grid]]) { outer_store(a, i, inner_hidden(a[i])); }
kernel void wides(device float *a [[buffer(0)]], uint i [[thread_position_in_grid]])
{
    Wide w = {float4(a[i], 1, 2, i), i, {4, 5, 6}}; w = outer_wide(w); a[i] = w.a.w * 1000 + w.a.x * 100 + w.b * 10 + w.c[0] + w.c[1] * 2 + w.c[2] * 3;
}
kernel void counts(device float *a [[buffer(0)]], device atomic_uint *n [[buffer(1)]], uint i [[thread_position_in_grid]]) { a[i] = outer_count(n) < 64; }
kernel void pixels(device float *a [[buffer(0)]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], uint i [[thread_position_in_grid]])
{ a[i] = outer_pixel(t, s, (float2(i % 8, i / 8) + 0.5) / 8); }
kernel void turns(device float *a [[buffer(0)]], threadgroup float *all [[threadgroup(0)]], uint i [[thread_position_in_grid]], uint l [[thread_position_in_threadgroup]])
{ all[l] = a[i]; threadgroup_barrier(mem_flags::mem_threadgroup); outer_turn(all, l); a[i] = all[l]; }
kernel void sums(device float *a [[buffer(0)]], uint i [[thread_position_in_grid]], uint g [[threadgroup_position_in_grid]]) { a[i] = outer_sum(1) * 0 + outer_sum(g + 1) / simd_sum(1u); }
kernel void shares(device float *a [[buffer(0)]], uint i [[thread_position_in_grid]]) { a[i] += kShared[i & 3]; }
[[visible]] float tables_add(float x) { return x + 1; }
[[visible]] float tables_twice(float x) { return x * 2; }
kernel void tables(device float *a [[buffer(0)]], visible_function_table<float(float)> t [[buffer(1)]], uint i [[thread_position_in_grid]]) { a[i] = inner_hidden(t[i & 1](a[i])); }

struct Corner { float4 at [[position]]; float2 where; };
vertex Corner places(uint i [[vertex_id]]) { float4 p = outer_place(i); return {p, p.xy * 0.5 + 0.5}; }
vertex Corner places_own(uint i [[vertex_id]]) { float4 p = float4(i & 1 ? 1 : -1, i & 2 ? 1 : -1, 0, 1); return {p, p.xy * 0.5 + 0.5}; }
fragment float4 colours(Corner in [[stage_in]]) { return outer_colour(in.where); }
fragment float4 colours_own(Corner in [[stage_in]]) { return float4(in.where, 0.25, 1); }
using Mesh = metal::mesh<Corner, void, 4, 2, topology::triangle>;
struct Load { uint first; };
[[object, max_total_threadgroups_per_mesh_grid(1)]] void asks(object_data Load &load [[payload]], mesh_grid_properties grid) { load.first = uint(outer_colour(float2(7)).x) - 7; grid.set_threadgroups_per_grid(uint3(1)); }
[[mesh]] void meshes(Mesh out, object_data const Load &load [[payload]], uint i [[thread_index_in_threadgroup]])
{
    if (i == 0) { for (uint k = 0; k < 4; k++) { float4 p = outer_place(load.first + k); out.set_vertex(k, {p, p.xy * 0.5 + 0.5}); } for (uint k = 0; k < 6; k++) out.set_index(k, "\0\1\2\1\2\3"[k]); out.set_primitive_count(2); }
}
