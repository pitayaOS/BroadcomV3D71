// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// zeros.metal: for tools/zeros.sh, by the program of tools/loops.m: atomics whose numbers are often zero. out_: such an atomic is left out for the lanes with a zero, and as a whole where
// all have one. in_: its number is never seen to be zero, or what was there before is wanted: the same program as without
#include <metal_stdlib>
using namespace metal;
#define ARGS uint i [[thread_position_in_grid]], uint l [[thread_index_in_threadgroup]], device uint *out [[buffer(0)]], device const uint *d [[buffer(1)]], device const uint *c [[buffer(2)]], \
             constant int &n [[buffer(3)]], constant uint &from [[buffer(4)]], threadgroup atomic_uint *t [[threadgroup(0)]]
#define ADD(p, v) atomic_fetch_add_explicit(p, v, memory_order_relaxed)
#define EACH for (int k = 0; k < n; k++)
#define OUT reinterpret_cast<device atomic_uint *>(out)
#define WAIT threadgroup_barrier(mem_flags::mem_threadgroup)
// as RAW processing counts: into the threadgroup's 64 bins, then those into everybody's
kernel void out_histogram(ARGS) { atomic_store_explicit(t + l, 0, memory_order_relaxed); WAIT; EACH { ADD(t + (d[i + k] >> 28), 1); } WAIT; ADD(OUT + l, atomic_load_explicit(t + l, memory_order_relaxed)); }
kernel void out_three(ARGS) { atomic_store_explicit(t + l, 0, memory_order_relaxed); WAIT; const uint v = d[i]; ADD(t + (v & 7), 1); ADD(t + 8 + (v >> 8 & 7), 1); ADD(t + 16 + (v >> 16 & 7), n); WAIT;
    for (uint b = l; b < 64; b += 32) { ADD(OUT + b, atomic_exchange_explicit(t + b, 0, memory_order_relaxed)); } }
kernel void out_chosen(ARGS) { ADD(OUT + (i & 15), (d[i] & 3) == 0 ? i : 0); }
kernel void out_counted(ARGS) { ADD(OUT + (i & 15), uint(d[i] % 5 < 2)); }
kernel void out_or(ARGS) { atomic_fetch_or_explicit(OUT + (i & 31), d[i] & d[i + 1] & d[i + 2] & 0x111, memory_order_relaxed); }
kernel void out_xor(ARGS) { atomic_fetch_xor_explicit(OUT + (i & 31), d[i] & c[i] & 0x1010, memory_order_relaxed); }
kernel void out_max(ARGS) { atomic_fetch_max_explicit(OUT + (i & 31), d[i] & c[i] & 0x1010, memory_order_relaxed); }
kernel void out_rounds(ARGS) { EACH { ADD(OUT + ((i + k) & 63), d[i + k * 16] & 0x40); } }
kernel void in_ones(ARGS) { EACH { ADD(OUT + (d[i + k] & 63), 1); } }
kernel void in_given(ARGS) { ADD(OUT + (i & 63), n); }
kernel void in_places(ARGS) { ADD(OUT + (i & 63), i + 1); }
kernel void in_wanted(ARGS) { ADD(t + l, 0); const uint was = ADD(OUT + i, d[i] & 1); out[i + 256] = was; ADD(OUT + i, 3); }
kernel void in_min(ARGS) { atomic_fetch_min_explicit(OUT + (i & 31), d[i] & 0xff, memory_order_relaxed); }
kernel void in_and(ARGS) { atomic_fetch_and_explicit(OUT + (i & 31), d[i], memory_order_relaxed); }
kernel void in_signed_max(ARGS) { atomic_fetch_max_explicit(reinterpret_cast<device atomic_int *>(out) + (i & 31), int(d[i] & 3) - 2, memory_order_relaxed); }
kernel void in_asked_already(ARGS) { const uint v = d[i] & 1; if (v != 0) { ADD(OUT + (i & 63), v); } }
