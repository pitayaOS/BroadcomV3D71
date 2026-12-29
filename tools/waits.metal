// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// waits.metal: for tools/waits.m. Each kernel does s.rounds rounds in threadgroups of 128 threads, eight SIMD groups. What differs is in the name:
//   sums<n>: n steps of arithmetic a round, one after the other; look<n>: and n lookups that do not depend on each other; chain<n>: n that do; bars<n>: and n barriers
//   few / many: 8 or 40 numbers live through the loop, so that 4 or 2 threads share a processor
#include <metal_stdlib>
using namespace metal;
struct Setup { uint rounds, mask; };

// The numbers live as vectors with names of their own: an array that a loop goes through would lie in memory
struct Eight {
    float4 a, b;
    void begin(device const float4 *in, uint at) { a = in[at & 63]; b = in[(at + 1) & 63]; }
    void steps(float4 got) { a = fma(a, got, b.wxyz); b = fma(b, got, a.yzwx); }
    float sum() { return dot(a + b, 1); }
};
struct Forty {
    Eight e[5];
    void begin(device const float4 *in, uint at) { e[0].begin(in, at); e[1].begin(in, at + 2); e[2].begin(in, at + 4); e[3].begin(in, at + 6); e[4].begin(in, at + 8); }
    void steps(float4 got) { e[0].steps(got); e[1].steps(got); e[2].steps(got); e[3].steps(got); e[4].steps(got); }
    float sum() { return e[0].sum() + e[1].sum() + e[2].sum() + e[3].sum() + e[4].sum(); }
};
template <typename T, int TIMES> struct Repeat { static void steps(thread T &v, float4 got) { v.steps(got); Repeat<T, TIMES - 1>::steps(v, got); } };
template <typename T> struct Repeat<T, 0> { static void steps(thread T &, float4) {} };

template <typename LIVE, int TIMES, int LOOKS, int CHAIN, int BARS> static void
work(device const float4 *in, device float *out, constant Setup &s, threadgroup float *own, uint at, uint lane)
{
    LIVE v;
    v.begin(in, at);
    uint place = at & 3; // all lanes in one line of 64 bytes, and the same few lines all the time: no wait for the memory itself
    for (uint r = 0; r < s.rounds; r++) {
        float4 got = float4(1.0f / 1024);
        if (LOOKS > 0) { got += in[((r + 0) * 4 & s.mask) + (at & 3)]; got += in[((r + 2) * 4 & s.mask) + (at & 3)]; }
        if (LOOKS > 2) { got += in[((r + 4) * 4 & s.mask) + (at & 3)]; got += in[((r + 6) * 4 & s.mask) + (at & 3)]; got += in[((r + 1) * 4 & s.mask) + (at & 3)]; got += in[((r + 3) * 4 & s.mask) + (at & 3)]; }
        if (CHAIN > 0) { place = (place + 4 + uint(in[place & (s.mask | 3)].w)); place = (place + 4 + uint(in[place & (s.mask | 3)].w)); }
        if (CHAIN > 2) { place = (place + 4 + uint(in[place & (s.mask | 3)].w)); place = (place + 4 + uint(in[place & (s.mask | 3)].w)); place = (place + 4 + uint(in[place & (s.mask | 3)].w)); place = (place + 4 + uint(in[place & (s.mask | 3)].w)); }
        Repeat<LIVE, TIMES>::steps(v, got);
        if (BARS > 0) { threadgroup_barrier(mem_flags::mem_threadgroup); own[lane] = got.x; threadgroup_barrier(mem_flags::mem_threadgroup); }
    }
    out[at] = v.sum() + place + (BARS > 0 ? own[lane ^ 16] : 0);
}
#define WORK(NAME, LIVE, TIMES, LOOKS, CHAIN, BARS) \
kernel void NAME(device const float4 *in [[buffer(0)]], device float *out [[buffer(1)]], constant Setup &s [[buffer(2)]], threadgroup float *own [[threadgroup(0)]], \
                 uint at [[thread_position_in_grid]], uint lane [[thread_position_in_threadgroup]]) \
{ work<LIVE, TIMES, LOOKS, CHAIN, BARS>(in, out, s, own, at, lane); }
// 80 steps each: 10 times eight, 2 times forty
#define BOTH(NAME, LOOKS, CHAIN, BARS) WORK(few_##NAME, Eight, 10, LOOKS, CHAIN, BARS) WORK(many_##NAME, Forty, 2, LOOKS, CHAIN, BARS)
BOTH(sums, 0, 0, 0)
BOTH(look2, 2, 0, 0)
BOTH(look6, 6, 0, 0)
BOTH(chain2, 0, 2, 0)
BOTH(chain6, 0, 6, 0)
BOTH(bars, 0, 0, 2)
BOTH(look6_bars, 6, 0, 2)
