// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// roots.metal: for tools/roots.sh, by the program of tools/loops.m: divisions that a reciprocal root saves (compiler/roots.c), with numbers whose roots are exact, so that all bits are the
// same whichever way is taken. fewer_: one special function (rsqrt, recip) less for each number, or two. same_: no way round the division, or Metal's compiler has found it
#include <metal_stdlib>
using namespace metal;
#define ARGS uint i [[thread_position_in_grid]], device uint *out [[buffer(0)]], device const uint *d [[buffer(1)]], constant int &n [[buffer(3)]], constant uint &from [[buffer(4)]]
static float power(uint i, uint k) { return as_type<float>(0x3f800000 + ((int((i * 3 + k) % 13) - 6) << 24)); } // 4 to the power of -6 ... 6
#define TRY(what) float s = float(i & 3); for (int k = 0; k < n; k++) { const float x = power(i, k), m = float((i + k) & 7); s = s * 0.5f + (what); } out[i] = as_type<uint>(s);
kernel void fewer_cubed(ARGS) { TRY(m / (sqrt(x) * sqrt(x) * sqrt(x))) }
kernel void fewer_product(ARGS) { TRY(m / (x * sqrt(x))) }
kernel void fewer_forces(ARGS) { float3 a = 0; for (int k = 0; k < n; k++) { const float3 r = float3(power(i, k), 0, 0); const float q = dot(r, r), w = sqrt(q); a += r * float(k + 1) / (q * w); } out[i] = as_type<uint>(a.x) ^ as_type<uint>(a.y); }
kernel void fewer_both(ARGS) { uint s = 0; for (int k = 0; k < n; k++) { const float y = power(i, k), x = y * y; s = s * 3 + (as_type<uint>(rsqrt(x)) ^ (as_type<uint>(1 / x) >> 5)); } out[i] = s; }
kernel void same_twice(ARGS) { TRY(1 / (x * (1 / as_type<float>(0x3f800000 + ((i + k & 3) << 23))))) }
kernel void same_sign(ARGS) { float s = 0; for (int k = 0; k < n; k++) { const float x = (k & 1) != 0 ? -power(i, k) : power(i, k); const float y = 1 / x; s += x > 0 ? rsqrt(x) + y : y; } out[i] = as_type<uint>(s); }
kernel void same_precise(ARGS) { TRY(precise::divide(m, x * precise::sqrt(x))) }
kernel void same_root(ARGS) { TRY(sqrt(x) * m) }
