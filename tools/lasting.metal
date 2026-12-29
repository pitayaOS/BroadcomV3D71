// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// lasting.metal: for tools/lasting.sh. Loops in which each lane goes along a row of its own, so that the bytes of one lookup serve several rounds (compiler/lasting.c), and rows in
// threadgroup memory that one lookup reads or writes (compiler/sharing.c). fewer_: with known arguments there must be fewer lookups than without. same_: what the loop does besides
// forbids it, or nothing is gained: the same number. any_: only the results count
#include <metal_stdlib>
using namespace metal;
struct Sizes { int rounds, stride, start, step; };
#define ARGS uint i [[thread_position_in_grid]], uint l [[thread_index_in_threadgroup]], uint n [[threads_per_threadgroup]], uint group [[threadgroup_position_in_grid]], \
    device const char *in [[buffer(0)]], device uint *out [[buffer(1)]], constant Sizes &s [[buffer(2)]], device uint *more [[buffer(3)]]
#define ROW(T) device const T *w = reinterpret_cast<device const T *>(in)
#define EACH for (int k = 0; k < s.rounds; k++)
#define PLACE (int(i) * s.stride + s.start + k * s.step)
#define MIX(a, v) a = a * 5 + uint(v)

kernel void any_short(ARGS) { ROW(ushort); uint a = 0; EACH { MIX(a, w[PLACE]); } out[i] = a; }
kernel void any_signed_short(ARGS) { ROW(short); int a = 0; EACH { a = a * 5 + w[PLACE]; } out[i] = as_type<uint>(a); }
kernel void any_half(ARGS) { ROW(half); float a = 0; EACH { a += float(w[PLACE]) * (k + 1); } out[i] = uint(a); }
kernel void any_byte(ARGS) { ROW(uchar); uint a = 0; EACH { MIX(a, w[PLACE]); } out[i] = a; }
kernel void any_signed_byte(ARGS) { ROW(char); int a = 0; EACH { a = a * 5 + w[PLACE]; } out[i] = as_type<uint>(a); }
kernel void any_word(ARGS) { ROW(uint); uint a = 0; EACH { MIX(a, w[PLACE]); } out[i] = a; }
kernel void any_word_pair(ARGS) { ROW(uint2); uint a = 0; EACH { const uint2 v = w[PLACE]; MIX(a, v.x ^ v.y << 3); } out[i] = a; }
kernel void any_word_four(ARGS) { ROW(uint4); uint a = 0; EACH { const uint4 v = w[PLACE]; MIX(a, v.x ^ v.y << 3 ^ v.z << 7 ^ v.w); } out[i] = a; }
kernel void any_word_three(ARGS) { ROW(packed_uint3); uint a = 0; EACH { const uint3 v = w[PLACE]; MIX(a, v.x ^ v.y << 3 ^ v.z << 7); } out[i] = a; }
kernel void any_short_pair(ARGS) { ROW(ushort2); uint a = 0; EACH { const ushort2 v = w[PLACE]; MIX(a, v.x + (v.y << 3)); } out[i] = a; }
kernel void any_short_four(ARGS) { ROW(ushort4); uint a = 0; EACH { const ushort4 v = w[PLACE]; MIX(a, v.x + v.y * 3 + v.z * 7 + v.w); } out[i] = a; }
kernel void any_byte_four(ARGS) { ROW(uchar4); uint a = 0; EACH { const uchar4 v = w[PLACE]; MIX(a, v.x + v.y * 3 + v.z * 7 + v.w); } out[i] = a; }
kernel void any_byte_three(ARGS) { ROW(packed_uchar3); uint a = 0; EACH { const uchar3 v = w[PLACE]; MIX(a, v.x + v.y * 3 + v.z * 7); } out[i] = a; }
kernel void any_two_rows(ARGS) { ROW(ushort); uint a = 0; EACH { MIX(a, w[PLACE]); MIX(a, w[PLACE + 1024]); } out[i] = a; }
kernel void any_two_kinds(ARGS) { ROW(ushort); device const uchar *v = reinterpret_cast<device const uchar *>(in); uint a = 0; EACH { MIX(a, w[PLACE]); MIX(a, v[PLACE + 77]); } out[i] = a; }
kernel void any_five_rows(ARGS) { ROW(ushort); uint a = 0; EACH { for (int j = 0; j < 5; j++) { MIX(a, w[PLACE + j * 333]); } } out[i] = a; }
kernel void any_backward(ARGS) { ROW(ushort); uint a = 0; for (int k = s.rounds - 1; k >= 0; k--) { MIX(a, w[PLACE]); } out[i] = a; }
kernel void any_inside(ARGS) { ROW(ushort); uint a = 0; EACH { const int p = PLACE; MIX(a, p % 7 != 3 ? w[p] : 0); } out[i] = a; }
kernel void any_lanes_apart(ARGS) { ROW(ushort); uint a = 0; EACH { MIX(a, w[PLACE + (i & 3)]); } out[i] = a; } // (the lanes need other bytes in different rounds)
kernel void any_there_and_back(ARGS) { ROW(ushort); uint a = 0; EACH { MIX(a, w[int(i) * s.stride + s.start + (k & 1 ? 40 : 0) + k / 2]); } out[i] = a; }
kernel void any_leaves_early(ARGS) { ROW(ushort); uint a = 0; EACH { const uint v = w[PLACE]; MIX(a, v); if ((v & 31) == 30) { break; } } out[i] = a; }
kernel void any_goes_on(ARGS) { ROW(ushort); uint a = 0; EACH { if ((k + i) % 5 == 2) { continue; } MIX(a, w[PLACE]); } out[i] = a; }
kernel void any_nested(ARGS) { ROW(ushort); uint a = 0; for (int j = 0; j < 3; j++) { EACH { MIX(a, w[PLACE + j * 100]); } a ^= j; } out[i] = a; }
kernel void any_moves_by_what_is_read(ARGS) { ROW(ushort); uint a = 0; int p = int(i) * s.stride + s.start; EACH { const uint v = w[p]; MIX(a, v); p += v & 1; } out[i] = a; }
kernel void fewer_neighbours(ARGS) { ROW(uint); uint a = 0; EACH { MIX(a, w[int(i) + k * 64]); } out[i] = a; }
kernel void same_volatile(ARGS) { device const volatile ushort *w = reinterpret_cast<device const volatile ushort *>(in); uint a = 0; EACH { MIX(a, w[PLACE]); } out[i] = a; }
// What a round writes the next ones read: the kept bytes would be old ones
kernel void same_writes_too(ARGS) { device ushort *w = reinterpret_cast<device ushort *>(more) + i * 64; for (int k = 0; k < 64; k++) { w[k] = k; } uint a = 0;
    EACH { MIX(a, w[k & 63]); w[(k + 1) & 63] = ushort(a); } out[i] = a; }
kernel void same_others_write(ARGS) { device ushort *w = reinterpret_cast<device ushort *>(more) + i * 64, *other = reinterpret_cast<device ushort *>(more) + (i ^ 1) * 64; uint a = 0;
    for (int k = 0; k < 64; k++) { w[k] = k; } threadgroup_barrier(mem_flags::mem_device);
    EACH { MIX(a, w[k & 63]); threadgroup_barrier(mem_flags::mem_device); if ((i ^ 1) / n == i / n) { other[(k + 1) & 63] = ushort(a); } threadgroup_barrier(mem_flags::mem_device); } out[i] = a; }
kernel void same_counts_too(ARGS) { ROW(ushort); uint a = 0; EACH { MIX(a, w[PLACE]); atomic_fetch_add_explicit(reinterpret_cast<device atomic_uint *>(more) + i, 1, memory_order_relaxed); } out[i] = a; }
kernel void any_waits(ARGS, threadgroup uint *t [[threadgroup(0)]]) { ROW(ushort); uint a = 0; EACH { t[l] = w[PLACE]; threadgroup_barrier(mem_flags::mem_threadgroup); MIX(a, t[(l + k) % n]); threadgroup_barrier(mem_flags::mem_threadgroup); } out[i] = a; }

#define TABLE(T) threadgroup T *t = reinterpret_cast<threadgroup T *>(raw)
#define OWN ARGS, threadgroup uint *raw [[threadgroup(0)]]
#define WAIT threadgroup_barrier(mem_flags::mem_threadgroup)
// Loops whose rounds stay apart, for what else they do: the kept bytes have to do here
#define APART t[l] = a; WAIT; a = a * 3 + t[(l + k) % n]; WAIT
kernel void fewer_apart_short(OWN) { ROW(ushort); TABLE(uint); uint a = 0; EACH { MIX(a, w[PLACE]); APART; } out[i] = a; }
kernel void fewer_apart_half(OWN) { ROW(half); TABLE(uint); uint a = 0; EACH { MIX(a, int(w[PLACE])); APART; } out[i] = a; }
kernel void fewer_apart_byte(OWN) { ROW(char); TABLE(uint); uint a = 0; EACH { MIX(a, int(w[PLACE])); APART; } out[i] = a; }
kernel void any_apart_word(OWN) { ROW(uint); TABLE(uint); uint a = 0; EACH { MIX(a, w[PLACE]); APART; } out[i] = a; }
kernel void any_apart_word_pair(OWN) { ROW(uint2); TABLE(uint); uint a = 0; EACH { const uint2 v = w[PLACE]; MIX(a, v.x ^ v.y << 3); APART; } out[i] = a; }
kernel void any_apart_short_pair(OWN) { ROW(ushort2); TABLE(uint); uint a = 0; EACH { const ushort2 v = w[PLACE]; MIX(a, v.x + (v.y << 3)); APART; } out[i] = a; }
kernel void fewer_apart_two(OWN) { ROW(ushort); TABLE(uint); uint a = 0; EACH { MIX(a, w[PLACE]); MIX(a, w[PLACE + 1024]); APART; } out[i] = a; }
kernel void fewer_apart_six(OWN) { ROW(ushort); TABLE(uint); uint a = 0; EACH { for (int j = 0; j < 6; j++) { MIX(a, w[PLACE + j * 512]); } APART; } out[i] = a; }
kernel void any_apart_lanes(OWN) { ROW(ushort); TABLE(uint); uint a = 0; EACH { MIX(a, w[PLACE + (i & 3)]); APART; } out[i] = a; }
kernel void any_apart_backward(OWN) { ROW(ushort); TABLE(uint); uint a = 0; for (int k = s.rounds - 1; k >= 0; k--) { MIX(a, w[PLACE]); APART; } out[i] = a; }
kernel void any_apart_inside(OWN) { ROW(ushort); TABLE(uint); uint a = 0; EACH { if ((k + l) % 5 != 2) { MIX(a, w[PLACE]); } APART; } out[i] = a; }
kernel void any_apart_local(OWN) { ROW(ushort); TABLE(uint); uint a = 0; EACH { MIX(a, w[int(l + group * n) * s.stride + s.start + k * s.step]); APART; } out[i] = a; }
kernel void same_apart_writes(OWN) { ROW(ushort); TABLE(uint); uint a = 0; EACH { MIX(a, w[PLACE]); more[i] = a; APART; } out[i] = a; }

// Two rows of writes by one lookup
kernel void any_two_short_rows(OWN) { ROW(ushort); TABLE(ushort); uint a = 0; for (int k = 0; k < 9; k++) { t[l] = w[PLACE]; t[l + 512] = w[PLACE + 1000]; WAIT; for (int j = 0; j < 4; j++) { MIX(a, t[(l * 7 + j) % n]); MIX(a, t[512 + (l * 3 + j) % n]); } WAIT; } out[i] = a; }
kernel void any_two_half_rows(OWN) { ROW(half); TABLE(half); float a = 0; for (int k = 0; k < 9; k++) { t[l] = w[PLACE]; t[l + 512] = w[PLACE + 1000]; WAIT; for (int j = 0; j < 4; j++) { a += t[(l * 7 + j) % n] * (j + 1) + t[512 + (l * 3 + j) % n]; } WAIT; } out[i] = uint(a); }
kernel void any_two_word_rows(OWN) { ROW(uint); TABLE(uint); uint a = 0; for (int k = 0; k < 9; k++) { t[l] = w[PLACE]; t[l + 512] = w[PLACE + 1000]; WAIT; for (int j = 0; j < 4; j++) { MIX(a, t[(l * 7 + j) % n]); MIX(a, t[512 + (l * 3 + j) % n]); } WAIT; } out[i] = a; }
kernel void any_two_split(OWN) { ROW(ushort); TABLE(ushort); uint a = 0; for (int k = 0; k < 9; k++) { t[(l & 31) + (l & ~31u) * 2] = w[PLACE]; t[(l & 31) + (l & ~31u) * 2 + 32] = w[PLACE + 1000]; WAIT; for (int j = 0; j < 4; j++) { const uint p = (l * 7 + j) % n; MIX(a, t[(p & 31) + (p & ~31u) * 2]); MIX(a, t[(p & 31) + (p & ~31u) * 2 + 32]); } WAIT; } out[i] = a; }
kernel void any_backward_rows(OWN) { ROW(ushort); TABLE(ushort); uint a = 0; for (int k = 0; k < 9; k++) { t[l + 512] = w[PLACE]; t[l] = w[PLACE + 1000]; WAIT; MIX(a, t[(l * 7 + 1) % n]); MIX(a, t[512 + (l * 3 + 2) % n]); WAIT; } out[i] = a; }
kernel void any_overlap(OWN) { ROW(ushort); TABLE(ushort); uint a = 0; for (int k = 0; k < 9; k++) { t[l] = w[PLACE]; WAIT; t[l + n] = w[PLACE + 50]; t[l + n + 16 * (l & 16 ? 0 : 1) * 0] = w[PLACE + 1000]; WAIT; MIX(a, t[(l * 7 + 1) % n]); MIX(a, t[n + (l * 3 + 2) % n]); WAIT; } out[i] = a; }
kernel void any_odd_start(OWN) { ROW(ushort); TABLE(ushort); uint a = 0; for (int k = 0; k < 9; k++) { t[l + 1] = w[PLACE]; t[l + 513] = w[PLACE + 1000]; WAIT; MIX(a, t[(l * 7 + 1) % n + 1]); MIX(a, t[513 + (l * 3 + 2) % n]); WAIT; } out[i] = a; }
kernel void any_read_between(OWN) { ROW(ushort); TABLE(ushort); uint a = 0; for (int k = 0; k < 9; k++) { t[l] = w[PLACE]; a += t[l]; t[l + 512] = w[PLACE + 1000]; WAIT; MIX(a, t[(l * 7 + 1) % n]); MIX(a, t[512 + (l * 3 + 2) % n]); WAIT; } out[i] = a; }
kernel void any_some_write(OWN) { ROW(ushort); TABLE(ushort); uint a = 0; t[l] = 7; t[l + 512] = 9; WAIT; for (int k = 0; k < 9; k++) { if ((l + k) % 3 != 0) { t[l] = w[PLACE]; t[l + 512] = w[PLACE + 1000]; } WAIT; MIX(a, t[(l * 7 + 1) % n]); MIX(a, t[512 + (l * 3 + 2) % n]); WAIT; } out[i] = a; }
// Rows of two words
kernel void any_pairs(OWN) { ROW(uint); TABLE(uint); uint a = 0; t[l] = w[i]; t[l + 512] = w[i + 999]; WAIT; threadgroup const uint2 *p = reinterpret_cast<threadgroup const uint2 *>(t);
    EACH { const uint2 x = p[(l + k) % (n / 2)], y = p[256 + (l + k) % (n / 2)]; MIX(a, x.x ^ x.y << 1); MIX(a, y.x ^ y.y << 1); } out[i] = a; }
kernel void any_pair_rows(OWN) { ROW(uint); TABLE(uint); uint a = 0; t[l] = w[i]; t[l + 512] = w[i + 999]; WAIT; threadgroup const uint2 *p = reinterpret_cast<threadgroup const uint2 *>(t);
    const uint r = l & 7; for (int k = 0; k < 4; k++) { const uint2 x = p[(r + k * 8 & 15) % (n / 2)], y = p[256 + (r + k * 8 & 15) % (n / 2)]; MIX(a, x.x ^ x.y << 1); MIX(a, y.x ^ y.y << 1); } out[i] = a; }
kernel void any_product(OWN) { ROW(half); TABLE(half); float a = 0; for (int k = 0; k < 9; k++) { t[l] = w[PLACE]; t[l + 512] = w[PLACE + 1000]; WAIT; for (int j = 0; j < 8; j++) { const uint row = (l >> 3) * 8 + j; a += t[row % n] * t[512 + ((l & 7) * 8 + j) % n]; } WAIT; } out[i] = uint(a); }
