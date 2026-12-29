// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#include <metal_stdlib>
using namespace metal;
struct Pair { float a; uint b; };
struct Wide { float4 a; uint b; float c[3]; };
extern float inner_scale(float x, uint k);
static float hidden(float x) { return x * 2; }
float outer_mix(Pair p) { return inner_scale(p.a, p.b) + 1; }
Wide outer_wide(Wide w) { w.a = w.a.wzyx; w.c[w.b % 3] += hidden(w.a.x); w.b++; return w; }
void outer_store(device float *to, uint i, float x) { to[i] += x; }
uint outer_count(device atomic_uint *n) { return atomic_fetch_add_explicit(n, 1, memory_order_relaxed); }
float outer_pixel(texture2d<float> t, sampler s, float2 at) { constexpr sampler own(filter::nearest); return t.sample(s, at, level(0)).x + t.sample(own, at, level(0)).y; }
void outer_turn(threadgroup float *all, uint i) { float x = all[15 - i]; threadgroup_barrier(mem_flags::mem_threadgroup); all[i] = x; threadgroup_barrier(mem_flags::mem_threadgroup); }
uint outer_sum(uint x) { return simd_sum(x); }
float4 outer_colour(float2 at) { return float4(at, 0.25, 1); }
float4 outer_place(uint i) { return float4(i & 1 ? 1 : -1, i & 2 ? 1 : -1, 0, 1); }
