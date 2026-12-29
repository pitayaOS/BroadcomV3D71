// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// leaks.metal: fragment functions for tools/leaks.sh. The first holds more values at a time than the GPU has registers, so that the compiler tries
// several ways to make it and throws all but one away; the others go the short way.
#include <metal_stdlib>
using namespace metal;
struct Place { float4 at [[position]]; float2 uv; };
vertex Place corners(uint n [[vertex_id]]) { const float2 p(n & 1, n >> 1); return { float4(p * 2 - 1, 0, 1), p }; }

#define EIGHT(x, n) x(n) x(n + 1) x(n + 2) x(n + 3) x(n + 4) x(n + 5) x(n + 6) x(n + 7)
#define ALL(x) EIGHT(x, 0) EIGHT(x, 8) EIGHT(x, 16) EIGHT(x, 24) EIGHT(x, 32) EIGHT(x, 40)
#define LOOK(n) v[n] = t.sample(s, in.uv * k[n].xy + k[n].zw);
#define TURN(n) sum = max(sum.yzwx * sin(in.uv.xyxy * float4(n + 1, n + 2, n + 3.5f, n + 4.25f)), sum);
// (the sines are the same in each pass: some of the ways work them all out before the loop, and those that are much more crowded than the best one
// are never finished)
fragment float4 crowded(Place in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], constant float4 *k [[buffer(0)]])
{
    float4 sum = in.uv.xyxy;
    for (int i = 0; i < int(k[0].x); i++)
        if (sum.x > k[i].y) { ALL(TURN) }
    return sum;
}
fragment float4 roomy(Place in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], constant float4 *k [[buffer(0)]])
{
    float4 v[8], sum = 0;
    EIGHT(LOOK, 0)
    sum = v[0] * v[7] + v[1] * v[6] + v[2] * v[5] + v[3] * v[4];
    return sum;
}
fragment half4 image(Place in [[stage_in]], texture2d<half> t [[texture(0)]], sampler s [[sampler(0)]], constant half4 &tint [[buffer(0)]]) { return t.sample(s, in.uv) * tint; }
