// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// shared-reads.metal: for tools/shared-reads.sh, by the program of tools/loops.m: words of buffers that all lanes share. may_: the stream of uniforms may bring them. not_: it must not, as
// something before may have changed a buffer, or cannot, or a lookup is quicker in the loop, and then the program is the same with and without it. any_: near the border
// between the two, only the results count. ..._constant:
// of a constant buffer, which are in the stream without it too: may_: a lookup is quicker
#include <metal_stdlib>
using namespace metal;
#define ARGS uint i [[thread_position_in_grid]], uint l [[thread_index_in_threadgroup]], device uint *out [[buffer(0)]], device const uint *d [[buffer(1)]], device const uint *c [[buffer(2)]], \
             constant int &n [[buffer(3)]], constant uint &from [[buffer(4)]], threadgroup uint *t [[threadgroup(0)]]
#define MIX(x) s = (s ^ (x)) * 16777619u + (i & 7)
#define EACH for (int k = 0; k < n; k++)
kernel void may_weights(ARGS) { uint s = i; EACH { MIX(d[i + k] * c[k]); } out[i] = s; }
kernel void may_vectors(ARGS) { uint s = i; EACH { const uint4 v = *reinterpret_cast<device const uint4 *>(c + k * 4); MIX(v.x + v.y * 3 + v.w + d[i + k]); } out[i] = s; }
kernel void any_four_alone(ARGS) { uint s = i; EACH { const uint4 v = *reinterpret_cast<device const uint4 *>(c + k * 4); MIX(v.x + v.y * 3 + v.w); } out[i] = s; } // (four rounds together: 16 words in one stream)
kernel void not_alone(ARGS) { uint s = i; EACH { const uint4 v = *reinterpret_cast<device const uint4 *>(c + k * 36); MIX(v.x + v.y * 3 + v.w); } out[i] = s; }
kernel void may_one(ARGS) { out[i] = c[from] + d[i]; }
kernel void may_first(ARGS) { uint s = c[from + 3]; EACH { MIX(d[i + k]); } out[i] = s; }
kernel void may_in_branch(ARGS) { uint s = d[i]; if (n > 5) { MIX(c[from + n]); } else { MIX(c[from]); } out[i] = s; }
kernel void may_before_store(ARGS) { const uint a = c[from]; out[i] = a * d[i]; }
kernel void may_beside_group(ARGS) { t[l] = i; uint s = i; EACH { MIX(c[k]); t[(l + k * 5) & 63] = i & ~63u; } threadgroup_barrier(mem_flags::mem_threadgroup); MIX(c[from] + t[l]); out[i] = s; }
kernel void may_until_store(ARGS) { uint s = i; EACH { MIX(c[k] + d[i + k]); } out[i] = s; EACH { MIX(d[(i + k) & 255]); } out[i] ^= s; }
kernel void not_after_store(ARGS) { out[i + 256] = i * 3; uint s = i; EACH { MIX(c[k]); } out[i] = s; }
kernel void not_after_round(ARGS) { uint s = i; EACH { MIX(c[k]); out[256 + i + (k & 3) * 256] = s; } out[i] = s; }
kernel void not_after_branch(ARGS) { uint s = i; if (n > 3) { out[i] = 5; } EACH { MIX(c[k]); } out[i] = s; }
kernel void not_after_barrier(ARGS) { threadgroup_barrier(mem_flags::mem_device); uint s = i; EACH { MIX(c[k]); } out[i] = s; }
kernel void not_beside_atomic(ARGS) { const uint a = c[from]; atomic_fetch_add_explicit(reinterpret_cast<device atomic_uint *>(out + 1024), 1, memory_order_relaxed); out[i] = a * d[i]; }
kernel void not_after_atomic(ARGS) { const uint a = atomic_fetch_add_explicit(reinterpret_cast<device atomic_uint *>(out + 1024 + i), 5, memory_order_relaxed); uint s = i + a; EACH { MIX(c[k]); } out[i] = s; }
kernel void not_volatile(ARGS) { uint s = i; EACH { MIX(reinterpret_cast<volatile device const uint *>(c)[k]); } out[i] = s; }
kernel void not_mine(ARGS) { uint s = i; EACH { MIX(c[(i + k) & 1023]); } out[i] = s; }
kernel void may_bytes(ARGS) { uint s = i; EACH { MIX(reinterpret_cast<device const uchar *>(c)[k * 3]); } out[i] = s; }
#define CONSTANTS uint i [[thread_position_in_grid]], device uint *out [[buffer(0)]], device const uint *d [[buffer(1)]], constant uint *u [[buffer(2)]], constant int &n [[buffer(3)]]
kernel void may_alone_constant(CONSTANTS) { uint s = i; EACH { MIX(u[k]); } out[i] = s; }
kernel void may_vectors_constant(CONSTANTS) { uint s = i; EACH { const uint4 v = *reinterpret_cast<constant uint4 *>(u + k * 4); MIX(v.x + v.y * 3 + v.z * 5 + v.w); } out[i] = s; }
kernel void may_much_beside_constant(CONSTANTS) { uint s = i; EACH { const uint x = d[i + k] * u[k]; for (int j = 0; j < 12; j++) { MIX(x + (s >> 3)); } } out[i] = s; }
kernel void not_weights_constant(CONSTANTS) { uint s = i; EACH { s += d[(i + k * 7) & 1023] ^ u[k * 20]; } out[i] = s; }
kernel void not_crossing_constant(CONSTANTS) { uint s = i; EACH { const uint4 v = *reinterpret_cast<constant packed_uint4 *>(u + k * 4 + 1); MIX(v.x + v.y * 3 + v.z * 5 + v.w); } out[i] = s; }
// Loops whose arithmetic takes longer than their lookups, once handed from lane to lane and once in the stream, whichever is quicker (share_lookups()): much is done with each word
#define BODY(p) const uint4 v = *reinterpret_cast<device const uint4 *>(p); const uint3 r = v.xyz - me; const uint q = (r.x ^ r.y) + (r.z ^ v.w); a += r ^ q; e = max(e, q)
#define FORCE uint3 me = uint3(i, i >> 2, l), a = 0; uint e = 0
#define SAY out[i] = (a.x * 3 + a.y * 5 + a.z * 7) ^ e
kernel void may_forces(ARGS) { FORCE; for (int k = 0; k < 64; k++) { BODY(c + k * 4); } SAY; }
kernel void any_forces(ARGS) { FORCE; EACH { BODY(c + k * 4); } SAY; }
kernel void any_few(ARGS) { FORCE; for (int k = 0; k < 6; k++) { BODY(c + from + k * 4); } a += d[i] & 3; SAY; }
kernel void not_forces_after_store(ARGS) { out[i + 256] = i * 3; FORCE; for (int k = 0; k < 64; k++) { BODY(c + k * 4); } SAY; }
kernel void any_forces_in_branch(ARGS) { FORCE; for (int k = 0; k < 64; k++) { if (((k + i) & 5) != 1) { BODY(c + k * 4); } } SAY; }
kernel void any_forces_of_two(ARGS) { FORCE; for (int k = 0; k < 32; k++) { { BODY(c + k * 4); } { BODY(d + k * 12 + from); } { BODY(c + 512 - k * 4); } } SAY; }
kernel void any_forces_then_store(ARGS) { FORCE; for (int k = 0; k < 64; k++) { BODY(c + k * 4); } out[i + 256] = e; for (int k = 0; k < 32; k++) { BODY(c + k * 8); } SAY; }
