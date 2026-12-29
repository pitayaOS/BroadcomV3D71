// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// crowds.metal: for tools/crowds.sh, by the program of tools/loops.m: loops with more sums and places in memory than there are registers. fewer_: fewer lookups than with the first
// order of instructions (V3DC_FIRST_ORDER), for less is put aside. any_: only the results count
#include <metal_stdlib>
using namespace metal;
#define ARGS uint i [[thread_position_in_grid]], uint t [[thread_index_in_threadgroup]], device uint *out [[buffer(0)]], device const uint *d [[buffer(1)]], device const uint *e [[buffer(2)]], constant int &n [[buffer(3)]]
#define ROWS(what) what(0) what(1) what(2) what(3) what(4) what(5) what(6) what(7)
#define ALL(r) h ^= s[r].x + s[r].y * 3 + s[r].z * 5 + s[r].w * 7 + r;
#define END uint h = 0; ROWS(ALL) out[i] = h;
#define START uint4 s[8]; for (uint r = 0; r < 8; r++) s[r] = uint4(i, r, i ^ r, 1);

kernel void any_rows(ARGS) { START const uint row = (i & 7) * 8;
#define ONE(r) s[r] += d[((row + r) * 64 + (k & 63)) & 4095] * y;
	for (int k = 0; k < n; k++) { const uint4 y = uint4(e[k & 63], e[(k + 64) & 127], k, 5); ROWS(ONE) } END }
#undef ONE
kernel void any_nested(ARGS) { START const uint row = (i & 7) * 8;
#define ONE(r) s[r] = s[r] * 3 + d[((row + r) * 64 + (k + j & 63)) & 4095] * y;
	for (int k = 0; k < n; k += 3) { s[k & 7].x ^= e[(row * 64 + 128 + k) & 4095]; for (int j = 0; j < (k & 3) + 1; j++) { const uint4 y = uint4(e[j], e[k], k, j); ROWS(ONE) } } END }
#undef ONE
kernel void any_after(ARGS) { START const uint row = (i & 7) * 8; uint last = 0;
#define ONE(r) s[r] += d[((row + r) * 64 + (k & 63)) & 4095] * y;
#define AFTER(r) last += e[((row + r) * 64) & 4095] ^ ((row + r) * 64);
	for (int k = 0; k < n; k++) { const uint4 y = uint4(e[k & 63], e[(k + 64) & 127], k, 5); ROWS(ONE) } ROWS(AFTER) END out[i] += last; }
#undef ONE
kernel void fewer_steps(ARGS) { START const uint a = i * 5, b = e[i & 255] & 255; // places that begin with two things, by several steps
#define ONE(r) s[r] += d[(((a ^ (r << 6)) + b) >> 1 | r << 8) + uint(k) & 4095] * y + (b << r);
	for (int k = 0; k < n; k++) { const uint4 y = uint4(e[k & 63], k, 3, 5); ROWS(ONE) } END }
#undef ONE
kernel void any_leaves(ARGS) { START const uint row = (i & 7) * 8; // lanes that leave at other times
#define ONE(r) s[r] += d[((row + r) * 64 + (k & 63)) & 4095] * y;
	for (int k = 0; k < n; k++) { const uint4 y = uint4(e[(k + i) & 63], e[(k + 64) & 127], k, 5); ROWS(ONE) if ((s[0].x & 7) == 3) break; } END }
#undef ONE
kernel void fewer_table(ARGS) { START threadgroup uint a[512]; const uint row = t * 8;
#define PUT(r) a[row + r] = d[((i * 8 + r) + k) & 4095];
#define ONE(r) s[r] += a[((row ^ 8) + r) & 511] * y;
	for (int k = 0; k < n; k++) { ROWS(PUT) threadgroup_barrier(mem_flags::mem_threadgroup); const uint4 y = uint4(e[k & 63], k, 3, 5); ROWS(ONE) threadgroup_barrier(mem_flags::mem_threadgroup); } END }
