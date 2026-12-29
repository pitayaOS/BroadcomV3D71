// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// between.metal: for tools/between.sh, by the program of tools/loops.m: whether numbers lie between 0 and a limit (compiler/between.c), of all kinds: the least, the largest, those
// around 0 and around the limits. fewer_: in fewer instructions than as written, with limits that only our compiler sees
// are not negative (Metal's own joins what it can: some of those too). same_: nothing is left to join
#include <metal_stdlib>
using namespace metal;
#define ARGS uint i [[thread_position_in_grid]], device uint *out [[buffer(0)]], device const uint *d [[buffer(1)]], constant int &n [[buffer(3)]], constant uint &from [[buffer(4)]]
static int of(uint i, uint k) { const int edges[8] = {0, -1, 1, INT_MIN, INT_MAX, 99, 100, 101}; const uint w = i * 5 + k; return edges[w & 7] - (w & 128 ? 63 : 0) + (w & 8 ? int(w >> 4 & 3) : 0); }
#define W int(from & 0xffff) /* 37 */
#define TRY(what) uint s = 0; for (int k = 0; k < n; k++) { const int x = of(i, k * 3), y = of(i >> 3, k * 7 + 1); s = s * 2 + ((what) ? 1 : 0); } out[i] = s + d[0] * 0;
kernel void fewer_below(ARGS) { TRY(x >= 0 && x < W) }
kernel void fewer_up_to(ARGS) { TRY(x > -1 && x <= W) }
kernel void same_turned(ARGS) { TRY(W > x && 0 <= x) }
kernel void fewer_outside(ARGS) { TRY(x < 0 || x >= W) }
kernel void fewer_beyond(ARGS) { TRY(x <= -1 || W < x) }
kernel void same_two(ARGS) { TRY(x >= 0 && y >= 0 && x < W && y < W) }
kernel void same_two_outside(ARGS) { TRY(x < 0 || y < 0 || y > W || x > W) }
kernel void same_three_limits(ARGS) { TRY(x >= 0 && x < W && x < int(from) && y != 3) }
kernel void fewer_small_limit(ARGS) { const int most = int(from & 0xffff); TRY(x >= 0 && x < most) }
kernel void fewer_shared(ARGS) { uint s = 0; for (int k = 0; k < n; k++) { const int x = of(i, k * 3), y = of(i >> 3, k); const bool in = x >= 0 && x < W; s = s * 8 + (in ? 1 : 0) + (in && y >= 0 && y < W ? 2 : 0) + (in && y > 3 ? 4 : 0); } out[i] = s; }
kernel void same_constant(ARGS) { TRY(x >= 0 && x < 100) }
kernel void same_negative(ARGS) { TRY(x >= 0 && x < int(from) - 40) } // (37 - 40)
kernel void same_other(ARGS) { TRY(x >= 0 && y < 100) }
kernel void same_mixed(ARGS) { TRY(x >= 0 || x < -100) }
kernel void same_words(ARGS) { uint s = 0; for (int k = 0; k < n; k++) { const int x = of(i, k * 3); s = s * 3 + (uint(x >= 0) & uint(x)) + (uint(x < 100) | uint(x)); } out[i] = s; }
