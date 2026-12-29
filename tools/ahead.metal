// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// ahead.metal: fragment functions for tools/ahead.sh: what the compiler tidies up before Mesa, and what it reads ahead of a function's branches.
// What each must come to is in ahead.sh. What each file's name begins with there: s and t for a program that gets shorter, o for one with a buffer
// that may be missing, in which nothing is read ahead.
#include <metal_stdlib>
using namespace metal;

struct Out {
    float4 at [[position]];
    float2 uv;
    float4 tint;
};

vertex Out corners(uint i [[vertex_id]], constant float4 *places [[buffer(0)]])
{
    return {places[i], places[i].zw, places[i + 4]};
}

/// A curve in two parts, as a film's transfer functions are: which part, and its numbers, are in a buffer
static float curve(float x, constant float *c)
{
    if (x <= c[0]) {
        return x * c[1];
    }
    return c[2] * powr(x * c[3] + c[4], c[5]) + c[6];
}

fragment float4 s_film(Out in [[stage_in]], constant float *c [[buffer(0)]], constant float *d [[buffer(3)]], texture2d<float> t [[texture(0)]],
                       sampler s [[sampler(0)]])
{
    float4 x = t.sample(s, in.uv);
    x.r = curve(x.r, c);
    x.g = curve(x.g, c);
    x.b = curve(x.b, c);
    const float3 y = float3x3(d[0], d[1], d[2], d[3], d[4], d[5], d[6], d[7], d[8]) * x.rgb;
    return float4(curve(y.r, d + 9), curve(y.g, d + 9), curve(y.b, d + 9), x.a);
}

/// The first part of it, and one more number out of a buffer that may be missing
fragment float4 o_film(Out in [[stage_in]], constant float *c [[buffer(0)]], constant float *d [[buffer(3)]], texture2d<float> t [[texture(0)]],
                       sampler s [[sampler(0)]])
{
    float4 x = t.sample(s, in.uv);
    x.r = curve(x.r, c);
    x.g = curve(x.g, c);
    x.b = curve(x.b, c);
    if (d != nullptr) {
        x.a = d[40];
    }
    return x;
}

/// A small blur: a copy of numbers in a buffer, read by a count of 16 bits
fragment float4 t_blur(Out in [[stage_in]], constant float *c [[buffer(0)]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]])
{
    const float own[12] = {c[0], c[1], c[2], c[3], c[4], c[5], c[6], c[7], c[8], c[9], c[10], c[11]};
    float4 sum = 0;
#pragma clang loop unroll(disable)
    for (ushort i = 0; i < 4; i++) {
        const float2 off = float2(own[2 * i], own[2 * i + 1]);
        sum += (t.sample(s, in.uv - off) + t.sample(s, in.uv + off)) * own[8 + i];
    }
    return sum;
}

struct Two {
    float4 a [[color(0)]], b [[color(1)]];
};

/// Two targets, the second one a texture's colour as it is, which shows only once the loop is written out: its count is in a buffer, and none of its turns is
/// the one that mixes. tools/kept.c makes it for targets of other kinds.
fragment Two k_two(Out in [[stage_in]], constant uint &turns [[buffer(0)]], constant float *c [[buffer(1)]], texture2d<float> t [[texture(0)]],
                   texture2d<float> u [[texture(1)]], sampler s [[sampler(0)]])
{
    Two x = {t.sample(s, in.uv), u.sample(s, in.uv)};
#pragma clang loop unroll(disable)
    for (uint i = 0; i < turns; i++) {
        if (i == 5) {
            x.b = x.b * c[0] + c[1];
        }
    }
    return x;
}

struct Glass {
    float2 size;
    float time, shape;
};

/// Two ways by a kind that is kept as a float, as a glass surface's shape is: a program for each kind is right
fragment float4 k_shape(Out in [[stage_in]], constant Glass &g [[buffer(0)]])
{
    switch (int(g.shape)) {
    case 1: return in.tint * g.size.x;
    case 2: return sin(in.tint) + g.time;
    default: return in.tint.wzyx;
    }
}

/// Two ways by a clock: a program for each number that it has would be one for each picture
fragment float4 k_clock(Out in [[stage_in]], constant Glass &g [[buffer(0)]])
{
    return int(g.time) % 2 == 0 ? in.tint * g.size.x : sin(in.tint) + g.shape;
}
