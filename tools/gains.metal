// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// gains.metal: kernels of our own, each of a kind that a version of the compiler makes shorter: tools/gains.m takes their times, with one version and with the next
#include <metal_stdlib>
using namespace metal;

struct Sizes { uint width, height, rounds, block; };
#define ARGS device const uchar *bytes [[buffer(0)]], device const ushort *shorts [[buffer(1)]], device const float *floats [[buffer(2)]], device float *out [[buffer(3)]], constant Sizes &s [[buffer(4)]]
#define GROUP uint2 at [[thread_position_in_threadgroup]], uint2 group [[threadgroup_position_in_grid]]
#define WAIT threadgroup_barrier(mem_flags::mem_threadgroup)

// 8 x 8 pixels to a group: how often each of 16 greys is there
[[max_total_threads_per_threadgroup(64)]] kernel void histogram(ARGS, uint2 g [[thread_position_in_grid]], uint l [[thread_index_in_threadgroup]], uint2 group [[threadgroup_position_in_grid]],
    threadgroup atomic_uint *bins [[threadgroup(0)]])
{
    if (l < 16) { atomic_store_explicit(bins + l, 0, memory_order_relaxed); }
    WAIT;
    const uint grey = bytes[g.y * s.width + g.x];
    atomic_fetch_add_explicit(bins + (grey >> 4), 1, memory_order_relaxed);
    atomic_fetch_add_explicit(bins + (grey & 15), grey > 200 ? 1 : 0, memory_order_relaxed);
    WAIT;
    if (l < 16) { out[(group.y * (s.width / 8) + group.x) * 16 + l] = atomic_load_explicit(bins + l, memory_order_relaxed); }
}

kernel void sobel_bytes(ARGS, uint2 g [[thread_position_in_grid]])
{
    device const uchar *p = bytes + g.y * s.width + g.x + s.width + 1;
    const int w = s.width;
    const float a = p[-w - 1], b = p[-w], c = p[-w + 1], d = p[-1], e = p[1], f = p[w - 1], h = p[w], i = p[w + 1];
    out[g.y * s.width + g.x] = length(float2(c + 2 * e + i - a - 2 * d - f, f + 2 * h + i - a - 2 * b - c));
}
kernel void blur_shorts(ARGS, uint2 g [[thread_position_in_grid]])
{
    device const ushort *p = shorts + g.y * s.width + g.x;
    const float w[5] = {0.0625f, 0.25f, 0.375f, 0.25f, 0.0625f};
    float sum = 0;
    for (uint y = 0; y < 5; y++) { for (uint x = 0; x < 5; x++) { sum += p[y * s.width + x] * (w[x] * w[y]); } }
    out[g.y * s.width + g.x] = sum;
}
// Weights from a buffer: the same words for all threads
kernel void filter_weights(ARGS, uint2 g [[thread_position_in_grid]], device const float *weights [[buffer(5)]])
{
    device const float *p = floats + g.y * s.width + g.x;
    float sum = 0;
    for (uint k = 0; k < s.rounds; k++) { sum += p[k] * weights[k]; }
    out[g.y * s.width + g.x] = sum;
}
// Matrix products, blocks of which are copied into threadgroup memory first: 16 threads make 16 rows of 16 columns
#define PRODUCT(NAME, ROWS, TYPE, PUT, ROW, COLUMN) \
[[max_total_threads_per_threadgroup(16)]] kernel void NAME(ARGS, GROUP, threadgroup TYPE *la [[threadgroup(0)]], threadgroup TYPE *lb [[threadgroup(1)]]) \
{ \
    const uint lx = at.x, ly = at.y, gx = group.x * 16, gy = group.y * 4 * ROWS, n = s.width; \
    float4 r[ROWS]; \
    for (uint i = 0; i < ROWS; i++) { r[i] = 0; } \
    for (uint k0 = 0; k0 < s.rounds; k0 += 16) { \
        for (uint i = 0; i < ROWS; i++) { const float4 v = float4(*(device const packed_float4 *)(floats + (gy + ly * ROWS + i) * n + k0 + lx * 4)); PUT(la, (ly * ROWS + i) * 16 + lx * 4, v); } \
        for (uint i = 0; i < 4; i++) { const float4 v = float4(*(device const packed_float4 *)(floats + (k0 + ly * 4 + i) * n + gx + lx * 4)); PUT(lb, (ly * 4 + i) * 16 + lx * 4, v); } \
        WAIT; \
        for (uint k = 0; k < 16; k++) { const float4 y = COLUMN(lb, k * 16 + lx * 4); for (uint i = 0; i < ROWS; i++) { r[i] += ROW(la, (ly * ROWS + i) * 16 + k) * y; } } \
        WAIT; \
    } \
    for (uint i = 0; i < ROWS; i++) { *(device packed_float4 *)(out + (gy + ly * ROWS + i) * n + gx + lx * 4) = packed_float4(r[i]); } \
}
#define PUT_FLOATS(p, k, v) for (uint c = 0; c < 4; c++) { p[(k) + c] = v[c]; }
#define GET_FLOATS(p, k) float4(p[k], p[(k) + 1], p[(k) + 2], p[(k) + 3])
#define GET_FLOAT(p, k) p[k]
#define PUT_VECTOR(p, k, v) p[(k) / 4] = v
#define GET_VECTOR(p, k) p[(k) / 4]
#define GET_PART(p, k) p[(k) / 4][(k) & 3]
PRODUCT(product_floats, 4, float, PUT_FLOATS, GET_FLOAT, GET_FLOATS)
PRODUCT(product_eight, 8, float, PUT_FLOATS, GET_FLOAT, GET_FLOATS)
PRODUCT(product_vectors, 4, float4, PUT_VECTOR, GET_PART, GET_VECTOR)

// Forces among bodies: two ways to say the same
kernel void forces(ARGS, uint2 g [[thread_position_in_grid]])
{
    device const float4 *in = (device const float4 *)floats;
    const float4 me = in[g.y * s.width + g.x];
    float3 a = 0;
    for (uint j = 0; j < s.rounds; j++) { const float4 o = in[j]; const float3 r = o.xyz - me.xyz; const float v = rsqrt(dot(r, r) + 0.01f); a += r * (o.w * v * v * v); }
    ((device float4 *)out)[g.y * s.width + g.x] = float4(a, 0);
}
kernel void forces_divided(ARGS, uint2 g [[thread_position_in_grid]])
{
    device const float4 *in = (device const float4 *)floats;
    const float4 me = in[g.y * s.width + g.x];
    float3 a = 0;
    for (uint j = 0; j < s.rounds; j++) { const float4 o = in[j]; const float3 r = o.xyz - me.xyz; const float d = sqrt(dot(r, r) + 0.01f); a += r * o.w / (d * d * d); }
    ((device float4 *)out)[g.y * s.width + g.x] = float4(a, 0);
}
// A small network's layer: 32 numbers in, 32 out, weights from a buffer
kernel void layer(ARGS, uint2 g [[thread_position_in_grid]], device const float *weights [[buffer(5)]])
{
    float have[32], next[32];
    for (uint k = 0; k < 32; k++) { have[k] = floats[(g.y * s.width + g.x) * 4 + k]; }
    for (uint o = 0; o < 32; o++) { float sum = 0; for (uint k = 0; k < 32; k++) { sum += have[k] * weights[o * 32 + k]; } next[o] = tanh(sum); }
    float sum = 0;
    for (uint k = 0; k < 32; k++) { sum += next[k]; }
    out[g.y * s.width + g.x] = sum;
}
// Down and along the lines of a picture, the last one repeated at its edges
#define FILTER(NAME, X, Y) \
kernel void NAME(ARGS, uint2 g [[thread_position_in_grid]], device const float *weights [[buffer(5)]]) \
{ \
    const int x = g.x, y = g.y, r = s.rounds / 2, w = s.width, h = s.height; \
    float sum = 0; \
    for (int k = -r; k <= r; k++) { sum += floats[clamp(Y, 0, h - 1) * w + clamp(X, 0, w - 1)] * weights[k + r]; } \
    out[g.y * s.width + g.x] = sum; \
}
FILTER(filter_down, x, y + k)
FILTER(filter_along, x + k, y)
// Down and along at once, as far as the picture goes: with `rounds` of 3 no loop here has more than three (item 58 of mesa.patch)
kernel void blur_edges(ARGS, uint2 g [[thread_position_in_grid]])
{
    const int x = g.x, y = g.y, r = s.rounds / 2, w = s.width, h = s.height;
    float sum = 0, all = 0;
    for (int Y = max(y - r, 0); Y <= min(y + r, h - 1); Y++) {
        for (int X = max(x - r, 0); X <= min(x + r, w - 1); X++) {
            const float v = exp(-float((X - x) * (X - x) + (Y - y) * (Y - y)) * 0.5f);
            sum += bytes[Y * w + X] * v;
            all += v;
        }
    }
    out[g.y * s.width + g.x] = sum / all;
}
