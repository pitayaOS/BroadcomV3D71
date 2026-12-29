// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// For tools/idle.m
#include <metal_stdlib>
using namespace metal;

struct Out { float4 place [[position]]; float2 at; };
struct Two { float4 one [[color(0)]]; half4 two [[color(1)]]; };
struct Third { float4 one [[color(0)]]; half4 three [[color(2)]]; };

vertex Out corner(uint i [[vertex_id]], constant float4 &box [[buffer(0)]]) // left, bottom, right, top
{
    const float2 at = float2(i & 1, i >> 1);
    return {float4(mix(box.xy, box.zw, at), 0.5, 1), at};
}

fragment float4 plain(Out in [[stage_in]], constant float4 &colour [[buffer(0)]]) { return float4(in.at, 0.25, 1) * colour; }
fragment Two both(Out in [[stage_in]], constant float4 &colour [[buffer(0)]]) { return {float4(in.at, 0.25, 1) * colour, half4(half(in.at.y), 0.5h, half(in.at.x), 1)}; }
fragment float4 reads(Out in [[stage_in]], half4 two [[color(1)]]) { return float4(two); }
fragment float4 readsFirst(Out in [[stage_in]], float4 one [[color(0)]]) { return float4(one.brg, 1); }
// Which way it goes the buffer says when the job runs, and not when the draw is encoded
fragment float4 choosesFirst(Out in [[stage_in]], float4 one [[color(0)]], constant float4 &colour [[buffer(0)]], constant uint &way [[buffer(1)]])
{
    float4 sum = float4(in.at, 0.25, 1) * colour;
    if (way != 0) {
        return float4(one.brg, 1);
    }
    for (uint i = 0; i < 4; i++) {
        sum.xy = fract(sum.yx * 1.5f + 0.125f);
    }
    return sum;
}
fragment float4 chooses(Out in [[stage_in]], half4 two [[color(1)]], constant float4 &colour [[buffer(0)]], constant uint &way [[buffer(1)]])
{
    if (way != 0) {
        return float4(two);
    }
    float4 sum = float4(in.at, 0.25, 1) * colour;
    for (uint i = 0; i < 4; i++) {
        sum.xy = fract(sum.yx * 1.5f + 0.125f);
    }
    return sum;
}
fragment Third writesThird(Out in [[stage_in]], constant float4 &colour [[buffer(0)]]) { return {float4(in.at, 0.25, 1) * colour, half4(half(in.at.x), 0.75h, 0, 1)}; }
fragment Third choosesThird(Out in [[stage_in]], constant float4 &colour [[buffer(0)]], constant uint &way [[buffer(1)]]) // gives the same colour in any case, and another one there
{
    float4 sum = float4(in.at, 0.25, 1) * colour;
    if (way != 0) {
        for (uint i = 0; i < 3; i++) {
            sum.xy = fract(sum.yx * 1.25f + 0.25f);
        }
    }
    return {float4(in.at, 0.25, 1) * colour, half4(half3(sum.xyz), 1)};
}
fragment float4 readsBoth(Out in [[stage_in]], float4 one [[color(0)]], half4 two [[color(1)]]) { return float4(float3(two.gbr) * 0.5f + one.rgb * 0.5f, 1); }
fragment float4 readsFifth(Out in [[stage_in]], half4 five [[color(4)]]) { return float4(half4(five.gbr, 1)); }
// Of the second and the third the buffer says which
fragment float4 choosesOne(Out in [[stage_in]], half4 two [[color(1)]], half4 three [[color(2)]], constant uint &way [[buffer(1)]])
{
    if (way != 0) {
        return float4(float3(three.bgr), 1);
    }
    float4 sum = float4(two);
    for (uint i = 0; i < 4; i++) {
        sum.xy = fract(sum.yx * 1.5f + 0.125f);
    }
    return sum;
}
// A function of tiles that has two of the colours, reads both, and changes the first
kernel void takesSecond(imageblock<Two, imageblock_layout_implicit> pixels, ushort2 at [[thread_position_in_threadgroup]])
{
    Two two = pixels.read(at);
    two.one = float4(float3(two.two.gbr) * 0.5f + two.one.rgb * 0.5f, 1);
    pixels.write(two, at);
}
fragment float4 readsThird(Out in [[stage_in]], half4 three [[color(2)]]) { return float4(float3(three.gbr), 1); }
