// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// loops.metal: for tools/loops.m: loops in many shapes, over buffers of both kinds, with whole numbers: every GPU has to have the same results
#include <metal_stdlib>
using namespace metal;
struct Body { uint4 at; uint2 much; uint id, more; };
struct Odd { packed_uint3 at; uint2 much; }; // 24 bytes
#define ARGS uint i [[thread_position_in_grid]], device uint *out [[buffer(0)]], device const uint *d [[buffer(1)]], constant uint *c [[buffer(2)]], constant int &n [[buffer(3)]], \
             constant uint &from [[buffer(4)]]
// the same buffer, read as other things
#define b ((constant Body *)c)
#define o ((constant Odd *)c)
#define v ((constant uint4 *)c)
#define pairs ((constant uint2 *)c)
#define SAY out[i] = s
#define MIX(x) s = (s ^ (x)) * 16777619u + (i & 7)
#define START uint s = i
// uniform buffers: one word, two, four, structures, several places in one round, backwards, away from 0
kernel void u_word(ARGS) { START; for (int k = 0; k < n; k++) { MIX(c[k]); } SAY; }
kernel void u_two(ARGS) { START; for (int k = 0; k < n; k++) { MIX(pairs[k].x + pairs[k].y * 3); } SAY; }
kernel void u_four(ARGS) { START; for (int k = 0; k < n; k++) { MIX(v[k].x ^ v[k].y * 3 ^ v[k].z * 5 ^ v[k].w * 7); } SAY; }
kernel void u_one_of_four(ARGS) { START; for (int k = 0; k < n; k++) { MIX(v[k].z); } SAY; }
kernel void u_ends(ARGS) { START; for (int k = 0; k < n; k++) { MIX(v[k].x + v[k].w); } SAY; }
kernel void u_body(ARGS) { START; for (int k = 0; k < n; k++) { MIX(b[k].at.y + b[k].much.x * b[k].id); } SAY; }
kernel void u_odd(ARGS) { START; for (int k = 0; k < n; k++) { MIX(o[k].at[0] + o[k].at[2] * o[k].much.y); } SAY; }
kernel void u_next(ARGS) { START; for (int k = 0; k < n; k++) { MIX(c[k + 1] - c[k]); } SAY; }
kernel void u_before(ARGS) { START; for (int k = 0; k < n; k++) { MIX(c[from + k - 1] ^ c[from + k]); } SAY; }
kernel void u_turned(ARGS) { START; for (int k = 0; k < n; k++) { MIX(c[k + 3] ^ c[k + 1] * 3); } SAY; }
kernel void u_back(ARGS) { START; for (int k = n - 1; k >= 0; k--) { MIX(v[k].y); } SAY; }
kernel void u_far(ARGS) { START; for (uint k = from; k < from + uint(n); k++) { MIX(c[k]); } SAY; }
kernel void u_steps(ARGS) { START; for (int k = 0; k < n; k += 3) { MIX(c[k] + c[k + 2]); } SAY; }
kernel void u_mine(ARGS) { START; for (int k = 0; k < n; k++) { MIX(c[k + (i & 3)] + c[k]); } SAY; } // one place of its own for each lane, and one for all
kernel void u_through(ARGS) { START; for (int k = 0; k < n; k++) { MIX(c[c[k] & 255]); } SAY; }
kernel void u_if(ARGS) { START; for (int k = 0; k < n; k++) { if ((s & 1) != 0) { MIX(c[k]); } else { MIX(c[k + 1]); } } SAY; }
kernel void u_own_count(ARGS) { START; const int m = n - int(i % 5); for (int k = 0; k < m; k++) { MIX(c[k]); } SAY; }
kernel void u_leaves(ARGS) { START; for (int k = 0; k < n; k++) { MIX(c[k]); if ((s & 31) == 7) { break; } } SAY; }
kernel void u_two_deep(ARGS) { START; for (int j = 0; j < n; j += 4) { for (int k = 0; k < j; k++) { MIX(c[j * 4 + k]); } } SAY; }
kernel void u_fixed(ARGS) { START; for (int k = 0; k < 96; k++) { MIX(v[k].x + v[k].y); } SAY; }
kernel void u_fixed_odd(ARGS) { START; for (int k = 0; k < 91; k++) { MIX(c[k] ^ v[k].z); } SAY; }
kernel void u_after(ARGS) { START; int k = 0; for (; k < n; k++) { MIX(c[k]); } out[i] = s + uint(k) * 77 + c[k]; }
// buffers of the other kind, and counters of other sizes
kernel void d_all(ARGS) { START; for (int k = 0; k < n; k++) { MIX(d[k]); } SAY; }
kernel void d_mine(ARGS) { START; for (int k = 0; k < n; k++) { MIX(d[i + k * 8]); } SAY; }
kernel void d_both(ARGS) { START; for (int k = 0; k < n; k++) { MIX(d[i + k] * c[k]); } SAY; }
kernel void d_clamped(ARGS) { START; for (int k = -n; k <= n; k++) { MIX(d[clamp(int(i) + k, 0, 255)] * c[k + n]); } SAY; }
kernel void d_skips(ARGS) { START; for (int k = -n; k <= n; k++) { const int q = int(i) + k; if (q < 0 || q > 255) { continue; } MIX(d[q] * c[k + n]); } SAY; }
kernel void d_short(ARGS) { START; for (short k = 0; k < short(n); k++) { MIX(d[i + k] * c[k]); } SAY; }
kernel void d_long(ARGS) { START; for (long k = 0; k < long(n); k++) { MIX(d[i + k] * c[k]); } SAY; }
kernel void d_size(ARGS) { START; for (size_t k = 0; k < size_t(n); k++) { MIX(d[size_t(i) + k] * c[k]); } SAY; }
kernel void d_range(ARGS) { START; const int lo = max(int(i) - n, 0), hi = min(int(i) + n, 255); for (int q = lo; q <= hi; q++) { MIX(d[q] * c[q - int(i) + n]); } SAY; }
// counters that are made 32 bits wide (compiler/counters.c), and some that must not be
kernel void n_ushort(ARGS) { START; for (ushort k = 0; k < ushort(n); k++) { MIX(d[i + k] * c[k]); } SAY; }
kernel void n_ushort_int(ARGS) { START; for (ushort k = 0; k < n; k++) { MIX(d[i + k] * c[k]); } SAY; }
kernel void n_short_int(ARGS) { START; for (short k = 0; k < n; k++) { MIX(d[i + k] + uint(k)); } SAY; }
kernel void n_uchar(ARGS) { START; for (uchar k = 0; k < uchar(n); k++) { MIX(d[i + k] * c[k]); } SAY; }
kernel void n_char(ARGS) { START; for (char k = -5; k < char(n); k++) { MIX(d[int(i) + k + 5] * uint(k)); } SAY; }
kernel void n_char_over(ARGS) { START; for (char k = 100; k != char(n); k++) { MIX(d[int(i) + k + 128]); if ((s & 63) == 9) { break; } } SAY; } // goes round past 127
kernel void n_uchar_over(ARGS) { START; for (uchar k = 250; k != uchar(n); k++) { MIX(c[k]); } SAY; }                                          // and past 255
kernel void n_uchar_out(ARGS) { START; for (uchar k = 200; k < n + 200; k++) { MIX(c[k]); if (k == 20) { break; } } SAY; }                    // round, and out by the other way
kernel void n_short_down(ARGS) { START; for (short k = short(n); k > 0; k--) { MIX(d[i + k] * uint(k)); } SAY; }
kernel void n_short_below(ARGS) { START; for (short k = 9; k >= -short(n); k -= 2) { MIX(uint(k) * d[i]); } SAY; }
kernel void n_short_three(ARGS) { START; for (short k = -7; k <= short(n); k += 3) { MIX(uint(k) ^ d[i + uint(k + 7)]); } SAY; }
kernel void n_short_leaves(ARGS) { START; for (short k = 0; k < short(n); k++) { MIX(c[k]); if ((s & 31) == 7) { break; } } s += 5; SAY; }
kernel void n_short_after(ARGS) { START; short k = 0; for (; k < short(n); k++) { MIX(c[k]); } out[i] = s + uint(k) * 77; }
kernel void n_long_neg(ARGS) { START; for (long k = -long(9); k < long(n); k++) { MIX(d[long(i) + k + 9] ^ uint(k)); } SAY; }
kernel void n_long_between(ARGS) { START; for (long k = -long(n); k <= long(n); k++) { MIX(d[long(i) + k + n] ^ uint(k >> 32)); } SAY; }
kernel void n_long_uint(ARGS) { START; for (long k = 0; k < long(uint(n)); k++) { MIX(d[long(i) + k]); } SAY; }
kernel void n_long_four(ARGS) { START; for (long k = 1; k < long(n); k += 4) { MIX(d[long(i) + k]); } SAY; }
kernel void n_long_down(ARGS) { START; for (long k = long(n) - 1; k >= 0; k--) { MIX(d[long(i) + k]); } SAY; }
kernel void n_size_down(ARGS) { START; for (size_t k = size_t(n); k-- > 0;) { MIX(d[size_t(i) + k]); } SAY; }
kernel void n_size_uint(ARGS) { START; for (size_t k = 0; k < size_t(uint(n)); k++) { MIX(d[size_t(i) + k] * c[k]); } SAY; }
kernel void n_size_from(ARGS) { START; for (size_t k = size_t(from); k < size_t(from) + size_t(n); k++) { MIX(d[size_t(i) + k]); } SAY; }
kernel void n_size_until(ARGS) { START; for (size_t k = 0; k != size_t(n); k++) { MIX(d[size_t(i) + k]); } SAY; }
kernel void n_long_high(ARGS) { START; for (ulong k = 0; k < ulong(n); k++) { const ulong q = (k << 33) + k * 3; MIX(uint(q >> 32) ^ uint(q)); } SAY; } // the upper word counts too
kernel void n_long_after(ARGS) { START; ulong k = 0; for (; k < ulong(n); k++) { MIX(c[k]); } out[i] = s + uint((k * 0x123456789ul) >> 32); }
kernel void n_long_own(ARGS) { START; for (long k = 0; k < long(n) - long(i % 5); k++) { MIX(d[long(i) + k]); } SAY; }
// a range of its own for each lane
kernel void l_from_mine(ARGS) { START; for (int k = int(i & 3); k < int(i & 3) + n; k++) { MIX(d[k]); } SAY; }
kernel void l_mine_uniform(ARGS) { START; const int m = max(0, n - int(i / 16)); for (int k = 0; k < m; k++) { MIX(c[k]); } SAY; } // lanes of one row alike, for the most part
kernel void l_in_if(ARGS) { START; if ((i & 5) != 0) { for (int k = int(i & 1); k < n; k++) { MIX(c[k] + d[k]); } } SAY; }
kernel void l_none(ARGS) { START; const int m = (i & 1) != 0 ? n : 0; for (int k = 0; k < m; k++) { MIX(c[k] + d[i + k]); } SAY; }
kernel void l_deep(ARGS) { START; for (uint j = 0; j < (i & 3); j++) { for (int k = int(j); k < n; k++) { MIX(c[k] + d[j]); } } SAY; }
