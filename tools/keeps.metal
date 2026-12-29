// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// keeps.metal: for tools/keeps.sh, by the program of tools/loops.m (256 threads, groups of 64): numbers that a SIMD group writes to threadgroup memory and reads back itself
// (compiler/sharing.c, keep_own()). none_: no lookup of threadgroup memory is left. fewer_: some are left, for others to read. same_: they may not be left out
#include <metal_stdlib>
using namespace metal;
#define ARGS uint i [[thread_position_in_grid]], uint t [[thread_index_in_threadgroup]], uint g [[threadgroup_position_in_grid]], device uint *out [[buffer(0)]], device const uint *d [[buffer(1)]], device const uint *e [[buffer(2)]], constant int &n [[buffer(3)]]
#define WAIT threadgroup_barrier(mem_flags::mem_threadgroup)
#define ROUNDS uint s = i; for (int k = 0; k < n; k++)
kernel void none_rows(ARGS) { threadgroup uint a[64]; ROUNDS { a[t] = d[i + k] ^ s; WAIT; for (uint c = 0; c < 8; c++) s += a[(t & ~7u) + c] * (c + 3); WAIT; } out[i] = s; }
kernel void none_vectors(ARGS) { threadgroup uint4 a[64]; ROUNDS { a[t] = uint4(d[i + k], s, i, k); WAIT; for (uint c = 0; c < 4; c++) { const uint4 v = a[(t & ~3u) + c]; s += v.x * (c + 1) + (v.y ^ v.z) + v.w; } WAIT; } out[i] = s; }
kernel void none_two(ARGS) { threadgroup uint a[64], b[64]; ROUNDS { a[t] = d[i + k] ^ s; b[t] = e[i + k] + s; WAIT; s = a[t ^ 1] + b[t ^ 2] * 5; WAIT; } out[i] = s; }
kernel void none_itself(ARGS) { threadgroup uint a[64]; ROUNDS { a[t] = d[i + k] ^ s; WAIT; s = s * 3 + a[t]; WAIT; } out[i] = s; }
kernel void none_in_if(ARGS) { threadgroup uint a[64]; ROUNDS { a[t] = d[i + k] ^ s; WAIT; if (k & 1) s += a[t ^ 4] * 7; else s ^= a[t ^ 8]; WAIT; } out[i] = s; }
kernel void none_pairs(ARGS) { threadgroup uint a[64]; ROUNDS { if ((k & 1) == 0) s += d[i]; a[t / 2 * 2 + (t & 1)] = d[i + k] ^ s; WAIT; s = a[t / 2 * 2] * 3 + a[t / 2 * 2 + 1]; WAIT; } out[i] = s; }
kernel void fewer_blocks(ARGS) { threadgroup uint a[64], b[64]; ROUNDS { a[t] = d[i + k] ^ s; b[t] = e[i + k] + s; WAIT; for (uint c = 0; c < 8; c++) s += a[(t & ~7u) + c] * b[c * 8 + (t & 7)]; WAIT; } out[i] = s; }
kernel void same_columns(ARGS) { threadgroup uint a[64]; ROUNDS { a[t] = d[i + k] ^ s; WAIT; for (uint c = 0; c < 8; c++) s += a[c * 8 + (t & 7)] * (c + 3); WAIT; } out[i] = s; }
kernel void same_other_group(ARGS) { threadgroup uint a[64]; ROUNDS { a[t] = d[i + k] ^ s; WAIT; s = a[t ^ 16] * 3; WAIT; } out[i] = s; }
kernel void same_over(ARGS) { threadgroup uint a[64]; ROUNDS { a[t] = d[i + k] ^ s; WAIT; a[t ^ 16] = s + e[i + k]; WAIT; s = a[t] * 3; WAIT; } out[i] = s; } // others have written there since
kernel void same_over_some(ARGS) { threadgroup uint a[64]; ROUNDS { a[t] = d[i + k] ^ s; WAIT; if ((t + k) % 3 == 0) a[t ^ 16] = s; WAIT; s = a[t] * 3; WAIT; } out[i] = s; }
kernel void same_over_place(ARGS) { threadgroup uint a[64]; ROUNDS { a[t] = d[i + k] ^ s; WAIT; if (t == 5) a[d[k] & 63] = s; WAIT; s = a[t] * 3 + a[t ^ 1]; WAIT; } out[i] = s; }
kernel void same_over_round(ARGS) { threadgroup uint a[64]; uint s = i; a[t] = s * 3; for (int k = 0; k < n; k++) { WAIT; s += a[t] * 5; WAIT; a[t ^ 16] = s ^ k; } out[i] = s; } // a later round's write
kernel void same_count(ARGS) { threadgroup atomic_uint a[64]; ROUNDS { atomic_store_explicit(&a[t], d[i + k], memory_order_relaxed); WAIT; atomic_fetch_add_explicit(&a[t ^ 16], 3, memory_order_relaxed); WAIT; s += atomic_load_explicit(&a[t], memory_order_relaxed); WAIT; } out[i] = s; }
kernel void same_some_write(ARGS) { threadgroup uint a[64]; ROUNDS { a[t] = s; WAIT; if ((i ^ k) & 1) a[t] = d[i + k]; WAIT; s = a[t ^ 1] * 3 + a[t]; WAIT; } out[i] = s; }
kernel void same_one_place(ARGS) { threadgroup uint a[64]; ROUNDS { a[t / 16] = d[g + k]; WAIT; s = s * 3 + a[t / 16]; WAIT; } out[i] = s; } // 16 lanes write to one place (the same)
