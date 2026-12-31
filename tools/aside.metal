// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// aside.metal: for tools/aside.sh, drawn by tools/aside.m: fragment functions that hold more numbers than there are registers. All with whole numbers, so that each compiler gives the same.
#include <metal_stdlib>
using namespace metal;
struct Out { float4 position [[position]]; };
vertex Out all_of_it(uint v [[vertex_id]]) { return {float4(v == 1 ? 3 : -1, v == 2 ? 3 : -1, 0, 1)}; }
#define ARGS Out in [[stage_in]], device const uint *d [[buffer(0)]], device const uint *e [[buffer(1)]]
#define I (uint(in.position.y) * 64 + uint(in.position.x))
#define N int(d[1024 + (i & 15)]) // (the same everywhere, which the compiler does not know)
#define TEN(m) m(0) m(1) m(2) m(3) m(4) m(5) m(6) m(7) m(8) m(9)
#define FIFTEEN(m) TEN(m) m(10) m(11) m(12) m(13) m(14)
#define TWENTY(m) TEN(m) m(10) m(11) m(12) m(13) m(14) m(15) m(16) m(17) m(18) m(19)
// each needs the one before, so that none can wait for its first use. (Nothing is multiplied: the compiler never puts aside what is)
#define NEXT (x ^= x << 13, x ^= x >> 17, x ^= x << 5)
#define HOLD(k) const uint4 v##k = uint4(NEXT ^ d[x & 1023], NEXT, NEXT, NEXT);
#define USE(k) s = (s ^ v##k.x) * 3; s = (s + v##k.y) ^ s >> 3; s = (s ^ v##k.z) * 5; s = (s - v##k.w) ^ s >> 5;

// 40 numbers that are used eight times after a loop, and 45 that it uses once in each round, beside the one word that it reads: that is the only lookup which a round may make
#define ONCE(k) const uint a##k = NEXT, b##k = NEXT, c##k = NEXT;
#define TURN(k) r = (r ^ a##k) * 3 + b##k; r ^= c##k;
fragment uint4 held(ARGS)
{
    const uint i = I; uint x = d[i & 1023];
    TEN(HOLD) FIFTEEN(ONCE)
    uint r = i;
    for (int k = 0; k < N; k++) { const uint w = e[(r ^ uint(k)) & 1023]; r += w; FIFTEEN(TURN) if (w == r) break; } // (it never is, and keeps the compiler from making several rounds one)
    uint s = r;
    TEN(USE) TEN(USE) TEN(USE) TEN(USE) TEN(USE) TEN(USE) TEN(USE) TEN(USE)
    return uint4(s, r, i, 1);
}

// and in a kernel, which has an order of its own that saves registers: 30 for the loop, and the others are used four times
kernel void kept(uint i [[thread_position_in_grid]], device const uint *d [[buffer(0)]], device const uint *e [[buffer(1)]], device uint4 *out [[buffer(2)]])
{
    uint x = d[i & 1023];
    TEN(HOLD) TEN(ONCE)
    uint r = i;
    for (int k = 0; k < N; k++) { const uint w = e[(r ^ uint(k)) & 1023]; r += w; TEN(TURN) if (w == r) break; }
    uint s = r;
    TEN(USE) TEN(USE) TEN(USE) TEN(USE)
    out[i] = uint4(s, r, i, 1);
}

// likewise with a loop in a loop: 20 numbers are made anew in each round of the outer one, and the inner one uses each once
#define ANEW(k) const uint a##k = NEXT;
#define DEEP(k) r = (r ^ a##k) + (r >> 9); r ^= r << 7; r = (r >> 3) + (r << 11);
fragment uint4 nested(ARGS)
{
    const uint i = I; uint x = d[i & 1023];
    TEN(HOLD)
    uint r = i;
    for (int j = 0; j < N; j++) {
        x ^= r; TWENTY(ANEW)
        for (int k = 0; k < N; k++) { const uint w = e[(r ^ uint(k)) & 1023]; r += w; TWENTY(DEEP) if (w == r) break; }
        if (r == x) break;
    }
    uint s = r;
    TEN(USE) TEN(USE) TEN(USE)
    return uint4(s, r, i, 1);
}

// a list of elements of 64 bytes that is gone through sixty times, in twenty loops, by a function of more than 4,096 numbers: four lookups for an element, whose places are all known at once
static uint2 nearest(device const uint *e, uint3 p, int n, uint from)
{
    uint2 best = uint2(~0u, 0);
    for (int k = 0; k < n; k++) {
        device const packed_uint4 *w = (device const packed_uint4 *)(e + ((from + uint(k) * 16) & 1023));
        const uint4 a = uint4(w[0]) >> 20, b = uint4(w[1]) >> 20; const uint3 q = (p ^ a.xyz) + b.xyz; const uint m = (q.x + a.w) ^ (q.y - b.w);
        const uint4 c = uint4(w[2]) >> 20, f = uint4(w[3]) >> 20; const uint3 h = (q ^ c.xyz) + (f.xyz ^ m); const uint l = ((h.x ^ h.y) + (h.z ^ c.w) + f.w) & 0xffffff;
        if (l < best.x) best = uint2(l, m + uint(k));
    }
    return best;
}
#define LOOK(k) const uint4 v##k = uint4(d[(i + k * 19) & 1023], d[(i * 3 + k * 23) & 1023], d[(i + k * 29) & 1023], e[(i + k) & 1023]);
#define GO(k) { const uint2 r = nearest(e, p ^ uint3(k, 2 * k, 3), n, from + k * 3); s += r.x ^ (r.y << (k & 7)); p += uint3(r.y & 15, 1, r.x > 4096 ? 1 : 2); }
#define ROW(k) for (int j = 0; j < 2; j++) { GO(k) p.z ^= v##k.x >> 20; if (s == 77) break; } s ^= (v##k.y >> 9) + p.x; GO(k + 20)
fragment uint4 large(ARGS)
{
    const uint i = I; uint s = i; uint3 p = uint3(i & 63, i >> 6, 1); const uint from = (d[i & 1023] & 15) * 16; const int n = N;
    TWENTY(LOOK) TWENTY(ROW) TWENTY(USE)
    return uint4(s, p);
}

// the distance to a list of curves: what is worked out before the loops takes the registers unless it stays where it is written
static float2 far(device const uint *e, float3 p, int n, uint from)
{
    float2 r = float2(1e6, 0);
    for (int k = 0; k < min(n, 6); k++) {
        device const packed_uint4 *w = (device const packed_uint4 *)(e + ((from + uint(k) * 16) & 1023));
        const float4 a = float4(uint4(w[0]) >> 24), b = float4(uint4(w[1]) >> 24), c = float4(uint4(w[2]) >> 24), f = float4(uint4(w[3]) >> 24);
        const float3 q = p - a.xyz, u = b.xyz - c.xyz; const float t = clamp(dot(q, u) * (1.0f / 65536.0f), 0.0f, 1.0f);
        const float3 near = q - u * t + f.xyz * (t * t); const float l = dot(near, near) + a.w * t + b.w * (1 - t) + c.w * f.w;
        if (l < r.x) r = float2(l, t + float(k));
    }
    return r;
}
#define HELD(k) const float3 h##k = float3(uint3(d[(i + k * 19) & 1023], d[(i * 3 + k * 23) & 1023], d[(i + k * 29) & 1023]) >> 26);
#define FAR(k) { const float2 r = far(e, p + float3(k, 2 * k, 3), n, from + k * 3); sum += r * float2(1.0f / 1024.0f, float(k + 1)); p += float3(r.y, 1, r.x > 4096.0f ? 1 : 2) * (1.0f / float(1 << (k & 3))); }
#define FARS(k) for (int j = 0; j < (n & 3); j++) { FAR(k) p.z += h##k.x; } sum += h##k.yz * p.xy; FAR(k + 20)
#define LATER(k) sum += h##k.xy * float2(h##k.z, 2) + sum.yx * (1.0f / 1024.0f);
fragment uint4 distances(ARGS)
{
    const uint i = I; const int n = N; float3 p = float3(i & 63, i >> 6, 1); float2 sum = 0; const uint from = (d[i & 1023] & 15) * 16;
    TWENTY(HELD) TWENTY(FARS) TWENTY(LATER)
    return uint4(uint(clamp(sum.x + sum.y, 0.0f, 1e6f)), 0, 0, 1);
}

// and the same in a kernel
kernel void listed(uint i [[thread_position_in_grid]], device const uint *d [[buffer(0)]], device const uint *e [[buffer(1)]], device uint4 *out [[buffer(2)]])
{
    const int n = N; float3 p = float3(i & 63, i >> 6, 1); float2 sum = 0; const uint from = (d[i & 1023] & 15) * 16;
    TWENTY(HELD) TWENTY(FARS) TWENTY(LATER)
    out[i] = uint4(uint(clamp(sum.x + sum.y, 0.0f, 1e6f)), 0, 0, 1);
}
