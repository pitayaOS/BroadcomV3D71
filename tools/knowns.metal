// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#include <metal_stdlib>
using namespace metal;
#include "knowns.h"
kernel void known(device uint *out [[buffer(0)]], constant sizes &a [[buffer(1)]], constant uint *more [[buffer(2)]], uint p [[thread_position_in_grid]])
{ KNOWNS_RESULT(a, more, p, out[p]); }
// it goes on from what the last dispatch left, and takes a while
kernel void longer(device uint *out [[buffer(0)]], constant sizes &a [[buffer(1)]], constant uint *more [[buffer(2)]], uint p [[thread_position_in_grid]])
{ uint s = 0; for (uint k = 0; k < a.of[7]; k++) { uint one; KNOWNS_RESULT(a, more, p + k, one); s ^= one; } out[p] = s; }
// the arguments are one word that it reads and one that it does not
kernel void idle(device uint *out [[buffer(0)]], constant sizes &a [[buffer(1)]], uint p [[thread_position_in_grid]]) { out[p] = p * 3; }

// Numbers with a point: the second program has to leave the very bits that the general one leaves, as it takes over in the middle of an app's work
struct shape { int width, height, radius, mode; float a, b, c, d; };
#define SAME(name, value) kernel void same_##name(device float *out [[buffer(0)]], constant shape &s [[buffer(1)]], device const float *in [[buffer(2)]], uint p [[thread_position_in_grid]]) \
    { const float x = in[p], y = in[p + 256]; out[p] = value; }
SAME(divide, x / s.a + y / float(s.width))
SAME(power, pow(abs(x), s.a) + exp(-x * x * s.b))
SAME(angle, x * cos(s.a) - y * sin(s.a))
SAME(root, x * sqrt(s.b) + y * rsqrt(s.c) + log2(s.d) * x)
SAME(sums, ((x * s.a) * s.b + (y * s.a) * s.c) * s.d + s.a + x + s.b)
SAME(place, (float(p % uint(s.width)) + 0.5f) / float(s.width) * x + (float(p / uint(s.width)) + 0.5f) / float(s.height) * y)
SAME(mix, mix(x, y, s.a) + smoothstep(s.b, s.c, x) + clamp(x * s.d, s.a, s.c))
SAME(mode, s.mode == 1 ? x / s.a : s.mode == 2 ? y * s.b : s.a > 0 ? x * s.c + y : x - y)
SAME(gamma, x <= s.a ? x / s.b : pow((abs(x) + s.c) / (1.0f + s.c), s.d))
kernel void same_gauss(device float *out [[buffer(0)]], constant shape &s [[buffer(1)]], device const float *in [[buffer(2)]], uint p [[thread_position_in_grid]])
{
    float sum = 0, all = 0;
    for (int i = -s.radius; i <= s.radius; i++) { const float w = exp(-float(i * i) / (2 * s.a * s.a)); sum += w * in[clamp(int(p) + i, 0, s.width - 1)]; all += w; }
    out[p] = sum / all;
}
kernel void same_halves(device half *out [[buffer(0)]], constant shape &s [[buffer(1)]], device const float *in [[buffer(2)]], uint p [[thread_position_in_grid]])
{ const half x = half(in[p]), k = half(s.a); out[p] = x / k + sqrt(k) * x + half(s.width) * half(s.b); }
kernel void same_box(device float *out [[buffer(0)]], constant shape &s [[buffer(1)]], device const float *in [[buffer(2)]], uint p [[thread_position_in_grid]])
{ float sum = 0; for (int i = 0; i < s.radius; i++) sum += in[p + i] * s.b; out[p] = sum / float(s.radius) + s.a * s.c; }
kernel void same_affine(device float4 *out [[buffer(0)]], constant float4x4 &m [[buffer(1)]], device const float4 *in [[buffer(2)]], uint p [[thread_position_in_grid]])
{ const float4 v = m * float4(in[p].xyz, 1); out[p] = v / v.w; }
// what a loop's round is part of, once the rounds are put one after the other; and a sum that has one use less once a branch is gone
kernel void same_ramp(device float *out [[buffer(0)]], constant shape &s [[buffer(1)]], device const float *in [[buffer(2)]], uint p [[thread_position_in_grid]])
{ float sum = 0; for (int i = 0; i < s.radius; i++) sum += in[p + i] * float(i) * 0.3f + float(i) * 0.7f; out[p] = sum; }
kernel void same_steps(device float *out [[buffer(0)]], constant shape &s [[buffer(1)]], device const float *in [[buffer(2)]], uint p [[thread_position_in_grid]])
{ float sum = 0, all = 0; for (int i = -s.radius; i <= s.radius; i++) { const float at = (in[p] + float(i) * s.a) * 0.7f; sum += at * at - at * s.b; all += at; } out[p] = sum * all; }
kernel void same_product(device float *out [[buffer(0)]], constant shape &s [[buffer(1)]], device const float *in [[buffer(2)]], uint p [[thread_position_in_grid]])
{ float all = 1, x = in[p], y = in[p + 256]; for (int i = 0; i < s.radius; i++) { all = all * x + y; all = all * 0.9f + float(i); } out[p] = all; }
SAME(once, (s.mode == 1 ? (x * s.a + y * s.b) * 2.5f : (x * s.a + y * s.b) + x))
SAME(once_more, ({ const float t = x * s.a + y * s.b, u = t + 0.3f; s.mode == 1 ? t * u : s.mode == 2 ? u + x : u + 0.7f; }))
SAME(once_first, ({ const float t = x * s.a, u = t * s.b; s.radius > 4 ? t + u : u * s.c + y * s.b; }))
kernel void same_groups(device float *out [[buffer(0)]], constant shape &s [[buffer(1)]], device const float *in [[buffer(2)]], uint p [[thread_position_in_grid]])
{
    float4 sum = 0;
    for (int j = 0; j < s.radius; j++) for (int i = 0; i < s.radius; i++) { const float4 v = float4(in[p + i], in[p + j], in[p + i + j], 1); sum += v * s.b + v * float(j); if (s.mode == 3) sum += v.yzwx; }
    out[p] = sum.x / sum.w + sum.y * sum.z;
}
kernel void same_fold(device half *out [[buffer(0)]], constant shape &s [[buffer(1)]], device const float *in [[buffer(2)]], uint p [[thread_position_in_grid]])
{ half sum = 0; for (int i = 0; i <= s.radius; i++) sum += half(in[p + i]) * half(s.b) + half(i) * half(0.3h); out[p] = s.mode > 1 ? sum * half(s.width) : sum / half(s.radius); }
