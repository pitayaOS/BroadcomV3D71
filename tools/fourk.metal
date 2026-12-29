// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// The functions of tools/fourk.m: what a compositor draws, about as long as such programs are.
#include <metal_stdlib>
using namespace metal;

struct Rect { float4 place, from; float2 screen; float opacity, radius; }; // in pixels: left, top, width, height; of the texture likewise, from 0 to 1
struct Out { float4 place [[position]]; float2 at, inside; };

vertex Out corners(uint i [[vertex_id]], constant Rect &r [[buffer(0)]])
{
    const float2 corner = float2(i & 1, i >> 1), at = r.place.xy + corner * r.place.zw;
    return {float4(at / r.screen * float2(2, -2) + float2(-1, 1), 0, 1), r.from.xy + corner * r.from.zw, corner * r.place.zw};
}

fragment half4 plain(Out in [[stage_in]], constant Rect &r [[buffer(0)]]) { return half4(half3(0.2h, 0.4h, 0.6h) * half(r.opacity), half(r.opacity)); }

fragment half4 picture(Out in [[stage_in]], texture2d<half> t [[texture(0)]]) { return t.sample(sampler(filter::linear, coord::normalized), in.at); }

// a window: its picture, opaque but for round corners
fragment half4 window(Out in [[stage_in]], constant Rect &r [[buffer(0)]], texture2d<half> t [[texture(0)]])
{
    const float2 half_ = r.place.zw / 2, far = abs(in.inside - half_) - half_ + r.radius;
    const float out = length(max(far, 0)) - r.radius;
    return t.sample(sampler(filter::linear, coord::normalized), in.at) * half(saturate(0.5f - out) * r.opacity);
}

// its shadow: black, less and less from the window's edge on
fragment half4 shadow(Out in [[stage_in]], constant Rect &r [[buffer(0)]])
{
    const float2 half_ = r.place.zw / 2, far = max(abs(in.inside - half_) - half_ + r.radius, 0);
    const float a = saturate(1 - length(far) / r.radius);
    return half4(0, 0, 0, half(a * a * 0.5f * r.opacity));
}

// glass: nine places of what lies below
fragment half4 blurred(Out in [[stage_in]], constant Rect &r [[buffer(0)]], texture2d<half> t [[texture(0)]])
{
    constexpr sampler s(filter::linear, coord::normalized);
    const float2 step = 3 * r.from.zw / r.place.zw;
    half4 sum = 0;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            sum += t.sample(s, in.at + float2(x, y) * step);
        }
    }
    return sum / 9;
}
