// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// gaps.metal: a five-point stencil whose edges are written in several ways (gaps.m)
#include <metal_stdlib>
using namespace metal;
struct S { uint w, h; };
#define K(NAME, L, R, U, D) kernel void NAME(device const float *p [[buffer(0)]], device const float *d [[buffer(1)]], device float *o [[buffer(2)]], constant S &s [[buffer(3)]], uint2 at [[thread_position_in_grid]]) { \
    const uint x = at.x, y = at.y, i = y * s.w + x; o[i] = (p[L] + p[R] + p[U] + p[D] - d[i]) * 0.25f; }
K(plain, int(i) - 1, i + 1, int(i) - int(s.w), i + s.w)
K(clamped, y * s.w + (x == 0 ? 0 : x - 1), y * s.w + min(x + 1, s.w - 1), (y == 0 ? 0 : y - 1) * s.w + x, min(y + 1, s.h - 1) * s.w + x)
K(signedclamp, y * s.w + uint(max(int(x) - 1, 0)), y * s.w + uint(min(int(x) + 1, int(s.w) - 1)), uint(max(int(y) - 1, 0)) * s.w + x, uint(min(int(y) + 1, int(s.h) - 1)) * s.w + x)
K(centre, i, i + 1, int(i) - int(s.w), i + s.w)
kernel void inside(device const float *p [[buffer(0)]], device const float *d [[buffer(1)]], device float *o [[buffer(2)]], constant S &s [[buffer(3)]], uint2 at [[thread_position_in_grid]]) {
    const uint x = at.x, y = at.y, i = y * s.w + x; if (x == 0 || y == 0 || x == s.w - 1 || y == s.h - 1) { o[i] = 0; return; } o[i] = (p[i - 1] + p[i + 1] + p[i - s.w] + p[i + s.w] - d[i]) * 0.25f; }
kernel void votedclamp(device const float *p [[buffer(0)]], device const float *d [[buffer(1)]], device float *o [[buffer(2)]], constant S &s [[buffer(3)]], uint2 at [[thread_position_in_grid]]) {
    const uint x = at.x, y = at.y, i = y * s.w + x;
    if (simd_all(x > 0 && y > 0 && x < s.w - 1 && y < s.h - 1)) o[i] = (p[i - 1] + p[i + 1] + p[i - s.w] + p[i + s.w] - d[i]) * 0.25f;
    else o[i] = (p[y * s.w + uint(max(int(x) - 1, 0))] + p[y * s.w + uint(min(int(x) + 1, int(s.w) - 1))] + p[uint(max(int(y) - 1, 0)) * s.w + x] + p[uint(min(int(y) + 1, int(s.h) - 1)) * s.w + x] - d[i]) * 0.25f; }
