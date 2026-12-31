// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// halvesonpi.metal: passes over a whole screen with little, some and much to calculate for a pixel, and one lookup (tools/halvesonpi.m)
#include <metal_stdlib>
using namespace metal;

struct Out {
    float4 at [[position]];
    float2 uv;
};

vertex Out corners(uint i [[vertex_id]], constant float4 *places [[buffer(0)]])
{
    return {float4(places[i].xy, 0, 1), places[i].zw};
}

/// `kSteps` steps one after the other, each of which needs the last: two or three instructions
template <int kSteps> static float4 worked(float4 c, constant float4 *by)
{
    float3 x = c.rgb;
    for (int i = 0; i < kSteps; i++) {
        x = x * by[i % 4].xyz + x.zxy * by[(i + 1) % 4].w;
    }
    return float4(saturate(x), c.a);
}

fragment float4 little(Out in [[stage_in]], constant float4 *by [[buffer(0)]], texture2d<float> picture [[texture(0)]], sampler s [[sampler(0)]]) { return picture.sample(s, in.uv); }
fragment float4 some(Out in [[stage_in]], constant float4 *by [[buffer(0)]], texture2d<float> picture [[texture(0)]], sampler s [[sampler(0)]]) { return worked<9>(picture.sample(s, in.uv), by); }
fragment float4 much(Out in [[stage_in]], constant float4 *by [[buffer(0)]], texture2d<float> picture [[texture(0)]], sampler s [[sampler(0)]]) { return worked<16>(picture.sample(s, in.uv), by); }
