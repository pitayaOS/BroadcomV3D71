// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// widens.metal: for tools/widens.m
#include <metal_stdlib>
using namespace metal;
#define ARGS device const uint *in [[buffer(0)]], device uint4 *out [[buffer(1)]], constant float4 &c [[buffer(2)]], device const uint4 *wide [[buffer(3)]], uint i [[thread_position_in_grid]]
#define HALVES const half2 h = as_type<half2>(in[i]); const float x = float(h.x), y = float(h.y)
#define FLOATS const float x = as_type<float>(wide[i].x), y = as_type<float>(wide[i].y)
kernel void alone(ARGS) { HALVES; out[i] = uint4(as_type<uint>(x), as_type<uint>(y), in[i], i); }
kernel void times(ARGS) { HALVES; out[i] = as_type<uint4>(float4(x * c.x, y * c.x, x * y, x * c.y)); }
kernel void plus(ARGS) { HALVES; out[i] = as_type<uint4>(float4(x + c.z, y + c.z, x + y, y - x)); }
kernel void times_wide(ARGS) { FLOATS; out[i] = as_type<uint4>(float4(x * c.x, y * c.x, x * y, x * c.y)); }
kernel void plus_wide(ARGS) { FLOATS; out[i] = as_type<uint4>(float4(x + c.z, y + c.z, x + y, y - x)); }
// two threads write the two halves of one word at the same time; read as words
kernel void beside(ARGS, threadgroup half *t [[threadgroup(0)]], uint l [[thread_index_in_threadgroup]])
{
    t[l] = as_type<half2>(in[i]).x;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    out[i] = uint4(reinterpret_cast<threadgroup const uint *>(t)[(l / 2 + 5) % 32], as_type<ushort>(t[(l + 9) % 64]), l, 0);
}
