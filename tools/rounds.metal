// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// rounds.metal: for tools/rounds.sh, by the program of tools/loops.m: loops whose counts are known and that need more registers than there are when they are written out in whole.
// Products of matrices, with whole numbers in floats, so that each sum is exact. fewer_: with rounds in groups of four or two, or all of them, words come together,
// in fewer lookups than one by one. any_: others that groups may be tried for
#include <metal_stdlib>
using namespace metal;
#define ARGS uint i [[thread_position_in_grid]], uint l [[thread_index_in_threadgroup]], device uint *out [[buffer(0)]], device const uint *d [[buffer(1)]], device const uint *c [[buffer(2)]], \
             constant int &n [[buffer(3)]], constant uint &from [[buffer(4)]], threadgroup uint *t [[threadgroup(0)]]
#define SMALL(x) float((x) & 63)
#define FOUR(p) float4(uint4(*reinterpret_cast<device const packed_uint4 *>(p)) & 63)
#define FILL t[l] = c[l + (i & 192)]; threadgroup_barrier(mem_flags::mem_threadgroup)
#define ALL4(s) (dot(s, float4(1, 3, 5, 7)))
kernel void fewer_own4_16(ARGS) { FILL; float4 r0 = 0, r1 = 0, r2 = 0, r3 = 0; for (int k = 0; k < 16; k++) { const float4 y = FOUR(d + k * 8 + (l & 15) * 4); r0 += SMALL(t[0 * 16 + k]) * y; r1 += SMALL(t[1 * 16 + k]) * y; r2 += SMALL(t[2 * 16 + k]) * y; r3 += SMALL(t[3 * 16 + k]) * y;  }
    out[i] = (uint(ALL4(r0)) * 3u) ^ (uint(ALL4(r1)) * 5u) ^ (uint(ALL4(r2)) * 7u) ^ (uint(ALL4(r3)) * 9u); }
kernel void fewer_four_16(ARGS) { FILL; float4 r0 = 0, r1 = 0, r2 = 0, r3 = 0; for (int k = 0; k < 16; k++) { const float4 y = FOUR(d + k * 8 + (l & 15) * 4); r0 += SMALL(c[0 * 40 + k + (l & 7)]) * y; r1 += SMALL(c[1 * 40 + k + (l & 7)]) * y; r2 += SMALL(c[2 * 40 + k + (l & 7)]) * y; r3 += SMALL(c[3 * 40 + k + (l & 7)]) * y;  }
    out[i] = (uint(ALL4(r0)) * 3u) ^ (uint(ALL4(r1)) * 5u) ^ (uint(ALL4(r2)) * 7u) ^ (uint(ALL4(r3)) * 9u); }
kernel void fewer_four_18(ARGS) { FILL; float4 r0 = 0, r1 = 0, r2 = 0, r3 = 0; for (int k = 0; k < 18; k++) { const float4 y = FOUR(d + k * 8 + (l & 15) * 4); r0 += SMALL(c[0 * 40 + k + (l & 7)]) * y; r1 += SMALL(c[1 * 40 + k + (l & 7)]) * y; r2 += SMALL(c[2 * 40 + k + (l & 7)]) * y; r3 += SMALL(c[3 * 40 + k + (l & 7)]) * y;  }
    out[i] = (uint(ALL4(r0)) * 3u) ^ (uint(ALL4(r1)) * 5u) ^ (uint(ALL4(r2)) * 7u) ^ (uint(ALL4(r3)) * 9u); }
kernel void fewer_four_19(ARGS) { FILL; float4 r0 = 0, r1 = 0, r2 = 0, r3 = 0; for (int k = 0; k < 19; k++) { const float4 y = FOUR(d + k * 8 + (l & 15) * 4); r0 += SMALL(c[0 * 40 + k + (l & 7)]) * y; r1 += SMALL(c[1 * 40 + k + (l & 7)]) * y; r2 += SMALL(c[2 * 40 + k + (l & 7)]) * y; r3 += SMALL(c[3 * 40 + k + (l & 7)]) * y;  }
    out[i] = (uint(ALL4(r0)) * 3u) ^ (uint(ALL4(r1)) * 5u) ^ (uint(ALL4(r2)) * 7u) ^ (uint(ALL4(r3)) * 9u); }
kernel void fewer_four_31(ARGS) { FILL; float4 r0 = 0, r1 = 0, r2 = 0, r3 = 0; for (int k = 0; k < 31; k++) { const float4 y = FOUR(d + k * 8 + (l & 15) * 4); r0 += SMALL(c[0 * 40 + k + (l & 7)]) * y; r1 += SMALL(c[1 * 40 + k + (l & 7)]) * y; r2 += SMALL(c[2 * 40 + k + (l & 7)]) * y; r3 += SMALL(c[3 * 40 + k + (l & 7)]) * y;  }
    out[i] = (uint(ALL4(r0)) * 3u) ^ (uint(ALL4(r1)) * 5u) ^ (uint(ALL4(r2)) * 7u) ^ (uint(ALL4(r3)) * 9u); }
kernel void fewer_eight_16(ARGS) { FILL; float4 r0 = 0, r1 = 0, r2 = 0, r3 = 0, r4 = 0, r5 = 0, r6 = 0, r7 = 0; for (int k = 0; k < 16; k++) { const float4 y = FOUR(d + k * 8 + (l & 15) * 4); r0 += SMALL(c[0 * 40 + k + (l & 7)]) * y; r1 += SMALL(c[1 * 40 + k + (l & 7)]) * y; r2 += SMALL(c[2 * 40 + k + (l & 7)]) * y; r3 += SMALL(c[3 * 40 + k + (l & 7)]) * y; r4 += SMALL(c[4 * 40 + k + (l & 7)]) * y; r5 += SMALL(c[5 * 40 + k + (l & 7)]) * y; r6 += SMALL(c[6 * 40 + k + (l & 7)]) * y; r7 += SMALL(c[7 * 40 + k + (l & 7)]) * y;  }
    out[i] = (uint(ALL4(r0)) * 3u) ^ (uint(ALL4(r1)) * 5u) ^ (uint(ALL4(r2)) * 7u) ^ (uint(ALL4(r3)) * 9u) ^ (uint(ALL4(r4)) * 11u) ^ (uint(ALL4(r5)) * 13u) ^ (uint(ALL4(r6)) * 15u) ^ (uint(ALL4(r7)) * 17u); }
kernel void fewer_eight_21(ARGS) { FILL; float4 r0 = 0, r1 = 0, r2 = 0, r3 = 0, r4 = 0, r5 = 0, r6 = 0, r7 = 0; for (int k = 0; k < 21; k++) { const float4 y = FOUR(d + k * 8 + (l & 15) * 4); r0 += SMALL(c[0 * 40 + k + (l & 7)]) * y; r1 += SMALL(c[1 * 40 + k + (l & 7)]) * y; r2 += SMALL(c[2 * 40 + k + (l & 7)]) * y; r3 += SMALL(c[3 * 40 + k + (l & 7)]) * y; r4 += SMALL(c[4 * 40 + k + (l & 7)]) * y; r5 += SMALL(c[5 * 40 + k + (l & 7)]) * y; r6 += SMALL(c[6 * 40 + k + (l & 7)]) * y; r7 += SMALL(c[7 * 40 + k + (l & 7)]) * y;  }
    out[i] = (uint(ALL4(r0)) * 3u) ^ (uint(ALL4(r1)) * 5u) ^ (uint(ALL4(r2)) * 7u) ^ (uint(ALL4(r3)) * 9u) ^ (uint(ALL4(r4)) * 11u) ^ (uint(ALL4(r5)) * 13u) ^ (uint(ALL4(r6)) * 15u) ^ (uint(ALL4(r7)) * 17u); }
kernel void any_twelve_16(ARGS) { FILL; float4 r0 = 0, r1 = 0, r2 = 0, r3 = 0, r4 = 0, r5 = 0, r6 = 0, r7 = 0, r8 = 0, r9 = 0, r10 = 0, r11 = 0; for (int k = 0; k < 16; k++) { const float4 y = FOUR(d + k * 8 + (l & 15) * 4); r0 += SMALL(c[0 * 40 + k + (l & 7)]) * y; r1 += SMALL(c[1 * 40 + k + (l & 7)]) * y; r2 += SMALL(c[2 * 40 + k + (l & 7)]) * y; r3 += SMALL(c[3 * 40 + k + (l & 7)]) * y; r4 += SMALL(c[4 * 40 + k + (l & 7)]) * y; r5 += SMALL(c[5 * 40 + k + (l & 7)]) * y; r6 += SMALL(c[6 * 40 + k + (l & 7)]) * y; r7 += SMALL(c[7 * 40 + k + (l & 7)]) * y; r8 += SMALL(c[8 * 40 + k + (l & 7)]) * y; r9 += SMALL(c[9 * 40 + k + (l & 7)]) * y; r10 += SMALL(c[10 * 40 + k + (l & 7)]) * y; r11 += SMALL(c[11 * 40 + k + (l & 7)]) * y;  }
    out[i] = (uint(ALL4(r0)) * 3u) ^ (uint(ALL4(r1)) * 5u) ^ (uint(ALL4(r2)) * 7u) ^ (uint(ALL4(r3)) * 9u) ^ (uint(ALL4(r4)) * 11u) ^ (uint(ALL4(r5)) * 13u) ^ (uint(ALL4(r6)) * 15u) ^ (uint(ALL4(r7)) * 17u) ^ (uint(ALL4(r8)) * 19u) ^ (uint(ALL4(r9)) * 21u) ^ (uint(ALL4(r10)) * 23u) ^ (uint(ALL4(r11)) * 25u); }
kernel void any_unknown(ARGS) { FILL; float4 r0 = 0, r1 = 0, r2 = 0, r3 = 0, r4 = 0, r5 = 0, r6 = 0, r7 = 0; for (int k = 0; k < n; k++) { const float4 y = FOUR(d + k * 8 + (l & 15) * 4); r0 += SMALL(c[0 * 40 + k + (l & 7)]) * y; r1 += SMALL(c[1 * 40 + k + (l & 7)]) * y; r2 += SMALL(c[2 * 40 + k + (l & 7)]) * y; r3 += SMALL(c[3 * 40 + k + (l & 7)]) * y; r4 += SMALL(c[4 * 40 + k + (l & 7)]) * y; r5 += SMALL(c[5 * 40 + k + (l & 7)]) * y; r6 += SMALL(c[6 * 40 + k + (l & 7)]) * y; r7 += SMALL(c[7 * 40 + k + (l & 7)]) * y;  }
    out[i] = (uint(ALL4(r0)) * 3u) ^ (uint(ALL4(r1)) * 5u) ^ (uint(ALL4(r2)) * 7u) ^ (uint(ALL4(r3)) * 9u) ^ (uint(ALL4(r4)) * 11u) ^ (uint(ALL4(r5)) * 13u) ^ (uint(ALL4(r6)) * 15u) ^ (uint(ALL4(r7)) * 17u); }
kernel void any_wrapped_17(ARGS) { FILL; float4 r0 = 0, r1 = 0, r2 = 0, r3 = 0; for (int k = 0; k < 17; k++) { const float4 y = FOUR(d + k * 8 + (l & 15) * 4); r0 += SMALL(t[(0 * 16 + k) & 63]) * y; r1 += SMALL(t[(1 * 16 + k) & 63]) * y; r2 += SMALL(t[(2 * 16 + k) & 63]) * y; r3 += SMALL(t[(3 * 16 + k) & 63]) * y;  }
    out[i] = (uint(ALL4(r0)) * 3u) ^ (uint(ALL4(r1)) * 5u) ^ (uint(ALL4(r2)) * 7u) ^ (uint(ALL4(r3)) * 9u); }
kernel void any_stores_16(ARGS) { FILL; float4 r0 = 0, r1 = 0, r2 = 0, r3 = 0; for (int k = 0; k < 16; k++) { const float4 y = FOUR(d + k * 8 + (l & 15) * 4); r0 += SMALL(c[0 * 40 + k + (l & 7)]) * y; r1 += SMALL(c[1 * 40 + k + (l & 7)]) * y; r2 += SMALL(c[2 * 40 + k + (l & 7)]) * y; r3 += SMALL(c[3 * 40 + k + (l & 7)]) * y; if ((k & 3) == 1) { out[256 + i + (k >> 2) * 256] = as_type<uint>(r0.x + r3.w); } }
    out[i] = (uint(ALL4(r0)) * 3u) ^ (uint(ALL4(r1)) * 5u) ^ (uint(ALL4(r2)) * 7u) ^ (uint(ALL4(r3)) * 9u); }
kernel void any_ends_early(ARGS) { FILL; float4 r0 = 0, r1 = 0, r2 = 0, r3 = 0; for (int k = 0; k < 24; k++) { const float4 y = FOUR(d + k * 8 + (l & 15) * 4); r0 += SMALL(c[0 * 40 + k + (l & 7)]) * y; r1 += SMALL(c[1 * 40 + k + (l & 7)]) * y; r2 += SMALL(c[2 * 40 + k + (l & 7)]) * y; r3 += SMALL(c[3 * 40 + k + (l & 7)]) * y; if (r1.y > float(from) * 900.0f + 40000.0f) { break; } }
    out[i] = (uint(ALL4(r0)) * 3u) ^ (uint(ALL4(r1)) * 5u) ^ (uint(ALL4(r2)) * 7u) ^ (uint(ALL4(r3)) * 9u); }
kernel void any_twice(ARGS) { FILL; float4 r[6] = {}; for (int j = 0; j < n; j++) { for (int k = 0; k < 12; k++) { const float4 y = FOUR(d + k * 8 + j + (l & 15) * 4);
    for (int m = 0; m < 6; m++) { r[m] += SMALL(t[(m * 8 + k) & 63]) * y; } } for (int m = 0; m < 6; m++) { r[m] = fmod(r[m], 4096.0f); } } uint s = 0; for (int m = 0; m < 6; m++) { s = s * 31 + uint(ALL4(r[m])); } out[i] = s; }
// Numbers of vectors, one after the other: which vector and which of its numbers is known for each of four rounds that have become one
#define T4 reinterpret_cast<threadgroup uint4 *>(t)
#define C4 reinterpret_cast<device const uint4 *>(c)
#define SUMS4 float4 r0 = 0, r1 = 0, r2 = 0, r3 = 0
#define TAKE4(a) const float4 y = FOUR(d + k * 8 + (l & 15) * 4); r0 += SMALL(a(0)) * y; r1 += SMALL(a(1)) * y; r2 += SMALL(a(2)) * y; r3 += SMALL(a(3)) * y
#define SAY4 out[i] = (uint(ALL4(r0)) * 3u) ^ (uint(ALL4(r1)) * 5u) ^ (uint(ALL4(r2)) * 7u) ^ (uint(ALL4(r3)) * 9u)
kernel void fewer_number_own(ARGS) { FILL; SUMS4; for (int k = 0; k < 16; k++) {
#define A(m) T4[m * 4 + k / 4][k & 3]
    TAKE4(A);
#undef A
    } SAY4; }
kernel void fewer_number_lines(ARGS) { FILL; SUMS4; for (uint k = 0; k < 16; k++) { const uint b = (l & 7) * 4 + k;
#define A(m) C4[m * 8 + (b >> 2)][b & 3]
    TAKE4(A);
#undef A
    } SAY4; }
// and what only looks so: from any number on, from 1 on, from below 0, rings that come back after eight rounds or not at all, places that begin again at 0
kernel void any_number_from(ARGS) { FILL; SUMS4; for (uint k = 0; k < 16; k++) { const uint b = from + (l & 3) + k;
#define A(m) C4[m * 8 + ((b >> 2) & 7)][b & 3]
    TAKE4(A);
#undef A
    } SAY4; }
kernel void any_number_one(ARGS) { FILL; SUMS4; for (int k = 1; k < 17; k++) {
#define A(m) C4[m * 8 + k / 4][k % 4]
    TAKE4(A);
#undef A
    } SAY4; }
kernel void any_number_below(ARGS) { FILL; SUMS4; for (int q = -8; q < 8; q++) { const int k = q + 8, b = q * 2 + int(l & 4);
#define A(m) C4[m * 8 + 6 + (b >> 2)][(b + 3) & 3]
    TAKE4(A);
#undef A
    } SAY4; }
kernel void any_ring(ARGS) { FILL; SUMS4; uint p = 0, q = 2, s = 5; for (uint k = 0; k < 16; k++) {
#define A(m) C4[m * 8 + p][(q + s) & 3]
    TAKE4(A);
#undef A
    p = (p + 3) & 7; q = (q + 1) & 3; s = k == 9 ? s + 1 : s; } SAY4; }
kernel void any_number_over(ARGS) { FILL; SUMS4; for (uint k = 0; k < 16; k++) { const uint b = 0xfffffff8u + (l & 1) * 4 + k;
#define A(m) C4[m * 8 + (b >> 2 & 7) + (b >> 28 & 1)][b & 3]
    TAKE4(A);
#undef A
    } SAY4; }
// Counters of so few rounds that what they reach is known (item 54 of mesa.patch), and those of which it is not
#define NEXT(x) s = s * 31u + uint(x)
kernel void any_most_up(ARGS) { FILL; uint s = t[l & 63]; for (int k = 0; k < 36; k++) { NEXT(k / 9 * 5 + k % 9); NEXT(k / 3 % 3); if (k < 40) { s ^= c[k + (l & 3)]; } if (k < 35) { s += 7u; }
    if (max(l & 31u, uint(k)) < 32u) { s ^= 0x55u; } if (k == int(l & 31) + 3) { s += from; } } out[i] = s; }
kernel void any_most_down(ARGS) { FILL; uint s = t[l & 63]; for (int k = 35; k >= 0; k--) { NEXT(k / 7); NEXT((k - 20) / 6); NEXT(uint(k - 1) % 5u); if (k < 35) { s ^= c[k]; } if (k > -1) { s += 3u; } } out[i] = s; }
kernel void any_most_steps(ARGS) { FILL; uint s = t[l & 63]; for (int k = 0, m = 0; m < 20; m++) { NEXT(k / 5); if (k < 20) { s ^= c[k]; } if (k < 39) { s += 11u; } if ((c[(m + l) & 63] & 3u) == 1u) { k += 1; continue; } k += 2; } out[i] = s; }
kernel void any_most_wraps(ARGS) { FILL; uint s = t[l & 63]; uint k = 0xffffffe0u; int j = 0x7ffffff0; for (int m = 0; m < 40; m++) { NEXT(k / 9u); if (k < 9u) { s += 5u; } NEXT(as_type<uint>(j) / 11u); if (as_type<int>(k) < 3) { s ^= 0x77u; }
    if (k + l < k) { s += 13u; } if (k + 40u < k) { s ^= from; } k += 1; j = as_type<int>(as_type<uint>(j) + 1u); } out[i] = s; }
kernel void any_most_behind(ARGS) { FILL; uint s = 0; int k = 0; for (; k < 24; k++) { s = s * 3u + c[(k + l) & 63]; if ((s & 31u) == (l & 31u)) { break; } } if (k < 24) { s ^= 0x1234u; } NEXT(k / 7); NEXT(k); out[i] = s; }
kernel void any_most_carried(ARGS) { FILL; ulong s = t[l & 63]; for (uint k = 0; k < 30; k++) { s += ulong(k * 9u + (l & 7)) + ulong(c[(k + l) & 63]) * 0x1fffffffful; s ^= ulong(k) << 31; } out[i] = uint(s) ^ uint(s >> 32) * 3u; }
kernel void any_most_chosen(ARGS) { FILL; uint a[7] = {}; uint s = l; for (uint k = 0, m = 0; k < 30; k++) { const uint v = c[(k + l) & 63] + k, w = k; m = k == 5 ? k : m; a[w % 7] = v; s += w == 3 ? v : w == (l & 15) ? 9u : m; k = w == 11 ? k + 2 : k; s ^= w == 13 ? a[w % 5] : k; }
    for (uint m = 0; m < 7; m++) { NEXT(a[m]); } out[i] = s; }
kernel void any_most_unknown(ARGS) { FILL; uint s = t[l & 63]; for (uint k = from; k < from + 20u + n; k++) { NEXT(k / 9u); if (k < 32u) { s ^= c[k & 63]; } NEXT(max(l & 31u, k) < 32u); } out[i] = s; }
// Divisions that the kernel gets as multipliers: x / 9, x / 3 and x / 7 of small numbers, of thread places, and of any; and multipliers that are no division
#define TIMES9 0xc71c71c8u
static uint by_sum(uint x, uint m, uint s) { const uint h = mulhi(x, m), sum = h + x; return (sum >> s) | (sum < h ? 1u << (32 - s) : 0u); }
kernel void any_magic_small(ARGS) { FILL; uint s = t[l & 63]; for (uint k = 0; k < 30; k++) { const uint x = k + (l & 15), q = by_sum(x, TIMES9, 4), r = x - 9 * q, p = by_sum(r, 0x55555556u, 2), e = r - 3 * p;
    NEXT(q); NEXT(r); NEXT(p * 5 + e); NEXT(mulhi(x, 0x55555556u)); NEXT(mulhi(x * 100u, 0x51eb851fu) >> 5); s ^= c[(q * 8 + e) & 63]; } out[i] = s; }
kernel void any_magic_places(ARGS) { FILL; uint s = t[l & 63]; const uint x = i * 3u + 1u, q = by_sum(x, TIMES9, 4), r = x - 9 * q; NEXT(q); NEXT(r); NEXT(by_sum(r, 0x55555556u, 2)); NEXT(by_sum(i, 0x24924925u, 2)); NEXT(i - 3 * mulhi(i, 0x55555556u)); out[i] = s; }
kernel void any_magic_large(ARGS) { FILL; uint s = t[l & 63]; for (uint k = 0; k < 6; k++) { const uint x = c[(l + k) & 63] * 0x9e3779b9u + from, q = by_sum(x, TIMES9, 4); NEXT(q); NEXT(x - 9 * q); NEXT(by_sum(x, 0x55555556u, 2)); NEXT(mulhi(x, 0x55555556u)); } out[i] = s; }
kernel void any_magic_none(ARGS) { FILL; uint s = t[l & 63]; for (uint k = 0; k < 40; k++) { const uint x = (k * 1000u + l * 7u) & 0xffffu; NEXT(mulhi(x, 0x9e3779b9u)); NEXT(mulhi(x, 0x9e3779b9u) >> 3); NEXT(by_sum(x, 0x12345678u, 5)); NEXT(by_sum(x, 0x24924920u, 2)); NEXT(mulhi(x << 8, 0x01010101u) >> 1); NEXT(x - 9u * (x / 11u)); } out[i] = s; }
kernel void any_magic_short(ARGS) { FILL; uint s = t[l & 63]; for (uint k = 0; k < 1000; k += 7) { const uint x = k + l; NEXT(x / 3u); NEXT(x / 7u + x % 11u); NEXT(x * 60u / 641u); NEXT(int(x) / -5 + int(100 - int(x)) / 13); NEXT(x * 4000u / 999u); NEXT((x * 16000u + 7u) % 1021u); } out[i] = s; }
// From one before to one behind a place, but not beyond an edge: three rounds at most, so that no four of them ever go together (item 58 of mesa.patch): short_
kernel void short_three_at_most(ARGS) { const int x = i & 31, y = i >> 5; float a = 0, b = 0;
    for (int Y = max(y - 1, 0); Y <= min(y + 1, 7); Y++) { for (int X = max(x - 1, 0); X <= min(x + 1, 31); X++) { const float v = SMALL(c[(Y - y + 1) * 3 + X - x + 1]); a += SMALL(d[Y * 32 + X]) * v; b += v; } }
    out[i] = uint(a) * 31 + uint(b); }
// Loops of exactly two rounds, of which Apple's compiler makes a flag and an index instead of a counter (count_by_trying() in air.c), and what they index in memory of the thread's own
kernel void any_pair(ARGS) { FILL; uint4 s[2] = {uint4(l, 1, 2, 3), uint4(from)}; for (uint k = 0; k < 20u + n; k++) { const uint v = c[(k + l) & 63]; for (uint x = 0; x < 2; x++) {
    s[x] += v * uint4(c[(k + x * 4) & 63], c[(k + x * 4 + 1) & 63], c[(k + x * 4 + 2) & 63], c[(k + x * 4 + 3) & 63]); } } uint r = t[l & 63]; for (uint x = 0; x < 2; x++) { r = (r * 31u + s[x].x) ^ (s[x].y * 7u + s[x].z * 5u + s[x].w); } out[i] = r; }
kernel void any_pair_left(ARGS) { FILL; uint a[2] = {l, from}; uint s = t[l & 63]; for (uint k = 0; k < 12u + n; k++) { for (int x = 1; x >= 0; x--) { a[x] = a[x] * 5u + c[(k + uint(x)) & 63]; if ((a[x] & 7u) == (l & 7u)) { s += 3u; break; }
    NEXT(a[1 - x]); } } out[i] = s ^ a[0] ^ a[1] * 9u; }
// (the flag from what is in memory: once or twice, and with the index the other way round)
kernel void any_pair_asked(ARGS) { FILL; uint a[2] = {l, from}, b[2] = {from, l}; uint s = t[l & 63]; for (uint k = 0; k < 12u + n; k++) { const uint v = c[(k + l) & 63]; bool more = (v & 3u) != 1u, down = (v & 4u) != 0u; uint x = 0;
    for (;;) { a[x] = a[x] * 5u + v; NEXT(a[1 - x]); if (!more) { break; } more = false; x = 1; } x = 1; for (;;) { b[x] ^= v * 9u + x; NEXT(b[1 - x]); if (!down) { break; } down = false; x = 0; } } out[i] = s ^ a[0] ^ a[1] * 9u ^ b[0] * 5u ^ b[1]; }
