// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// holes.metal: for tools/holes.sh, by the program of tools/loops.m: words near each other with one or two between them that nobody asked for. one_: a lookup brings both sides of a hole.
// two_: it cannot, or must not. Those with "own" read the threadgroup's memory; "written": the word in the hole changes between the two reads, and is read too
#include <metal_stdlib>
using namespace metal;
#define ARGS uint i [[thread_position_in_grid]], uint l [[thread_index_in_threadgroup]], device uint *out [[buffer(0)]], device const uint *d [[buffer(1)]], device const uint *c [[buffer(2)]], \
             constant int &n [[buffer(3)]], constant uint &from [[buffer(4)]], threadgroup uint *t [[threadgroup(0)]]
#define HASH(a, b) (((a) * 16777619u) ^ ((b) * 3u))
kernel void one_beside(ARGS) { out[i] = HASH(d[i], d[i + 2]); }
kernel void one_wide(ARGS) { out[i] = HASH(d[i + 1], d[i + 4]); }
kernel void one_pair(ARGS) { const uint2 p = *reinterpret_cast<device const packed_uint2 *>(d + i); out[i] = HASH(p.x ^ p.y, d[i + 3]); }
kernel void one_in_loop(ARGS) { uint s = i; for (int k = 0; k < n; k++) { s = HASH(s ^ d[i + k * 4], d[i + k * 4 + 2]); } out[i] = s; }
kernel void one_cross(ARGS) { const uint w = from & 15; out[i] = d[i + 31] + d[i + 33] * 5 + d[i + 32 - w] * 7 + d[i + 32 + w] * 11; }
kernel void one_fields(ARGS) { struct F { uint a, b, c, e; }; device const F &f = reinterpret_cast<device const F *>(d)[i & 63]; out[i] = HASH(f.a, f.e); }
kernel void one_floats(ARGS) { device const float *f = reinterpret_cast<device const float *>(d); out[i] = as_type<uint>(float(d[i] & 255) + float(d[i + 2] & 255)) ^ as_type<uint>(f[i + 5]); }
kernel void one_own(ARGS) { t[l] = d[i]; threadgroup_barrier(mem_flags::mem_threadgroup); out[i] = HASH(t[(l & 60)], t[(l & 60) + 3]); }
kernel void two_far(ARGS) { out[i] = HASH(d[i], d[i + 4]); }
kernel void one_written(ARGS) { const uint a = out[i * 4 + 1024]; out[i * 4 + 1025] = a + i; const uint b = out[i * 4 + 1026], m = out[i * 4 + 1025]; out[i] = HASH(a, b) + m; }
kernel void two_end_written(ARGS) { const uint a = out[i * 4 + 1024]; out[i * 4 + 1026] = a ^ i; const uint b = out[i * 4 + 1026]; out[i] = HASH(a, b); }
kernel void two_waits(ARGS) { t[l] = d[i]; threadgroup_barrier(mem_flags::mem_threadgroup); const uint a = t[l & 60]; threadgroup_barrier(mem_flags::mem_threadgroup); if ((l & 3) == 2) { t[l] = a + 1; }
    threadgroup_barrier(mem_flags::mem_threadgroup); out[i] = HASH(a, t[(l & 60) + 2]) + t[(l & 60) + 1]; }
kernel void two_volatile(ARGS) { device const volatile uint *v = d; out[i] = HASH(v[i], v[i + 2]); }
kernel void two_bytes(ARGS) { device const uchar *b = reinterpret_cast<device const uchar *>(d); out[i] = HASH(b[i], b[i + 8]); }
