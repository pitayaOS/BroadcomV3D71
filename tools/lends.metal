// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0
//
//  lends.metal: functions for tools/lends.m that take long to compile, each as often as it is wanted for the first time
//

#include <metal_stdlib>
using namespace metal;

/// 24 steps, of which no two are the same; `n` makes another function of it
template <uint n, uint k> struct Steps {
    static float4 of(float4 a, constant float4 *in)
    {
        a = Steps<n, k - 1>::of(a, in);
        a = a.x > k * 0.5f + n ? sin(a.yzwx * (k + 0.25f)) + in[(k * 7 + n) & 31].zxyw : cos(a.wxyz + k * 1.75f) * in[k & 31];
        a = fmod(a, float4(k + 1.5f)) + exp2(-abs(a.wzyx)) * in[(k + n) & 31].y;
        return a.w < a.z ? rsqrt(abs(a) + 1.0f) : a * log2(abs(a.zwxy) + 2.0f);
    }
};
template <uint n> struct Steps<n, 0> {
    static float4 of(float4 a, constant float4 *in) { return a + in[0]; }
};

/// Its program goes by how many threads a group has
kernel void kernel_long(device float4 *out [[buffer(0)]], constant float4 *in [[buffer(1)]], uint3 at [[thread_position_in_threadgroup]], uint3 size [[threads_per_threadgroup]],
                        uint3 place [[thread_position_in_grid]])
{
    out[place.x] = Steps<1, 24>::of(float4(at.x, at.y, size.x, size.y), in);
}

/// Its program goes by the number of rounds, once that has stayed the same for some dispatches
kernel void kernel_rounds(device float4 *out [[buffer(0)]], constant float4 *in [[buffer(1)]], constant uint &rounds [[buffer(2)]], uint place [[thread_position_in_grid]])
{
    float4 a = float4(place);
    for (uint i = 0; i < rounds; i++) {
        a = Steps<2, 24>::of(a, in);
    }
    out[place] = a;
}

struct Between {
    float4 position [[position]];
    float4 colour;
};

template <uint n> vertex Between vertex_long(uint id [[vertex_id]], constant float4 *in [[buffer(0)]])
{
    return {float4(float(id & 1) * 4 - 1, float(id >> 1) * 4 - 1, 0.5f, 1) + 0.001f * Steps<n, 24>::of(float4(id), in), float4(id)};
}

template <uint n> fragment float4 fragment_long(Between between [[stage_in]], constant float4 *in [[buffer(0)]])
{
    return Steps<n + 100, 24>::of(between.colour, in);
}

#define PAIR(n) \
    template [[host_name("vertex_" #n)]] vertex Between vertex_long<n>(uint, constant float4 *); \
    template [[host_name("fragment_" #n)]] fragment float4 fragment_long<n>(Between, constant float4 *);
PAIR(0) PAIR(1) PAIR(2) PAIR(3) PAIR(4) PAIR(5) PAIR(6) PAIR(7) PAIR(8) PAIR(9) PAIR(10) PAIR(11) PAIR(12) PAIR(13) PAIR(14) PAIR(15)
