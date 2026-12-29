// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// The functions of tools/recorded.m: what a draw of a recorded picture does with what is there, not what it looked like
#include <metal_stdlib>
using namespace metal;

struct Corner { float2 at; float2 from[3]; float4 tint; };
struct Out { float4 position [[position]]; float2 a, b, c; float4 tint; };

static Out out(const device Corner &c, float2 at)
{
    Out o;
    o.position = float4(at, 0.5, 1);
    o.a = c.from[0];
    o.b = c.from[1];
    o.c = c.from[2];
    o.tint = c.tint;
    return o;
}
vertex Out corner(uint i [[vertex_id]], const device Corner *c [[buffer(0)]]) { return out(c[i], c[i].at); }
// nobody can say before where these go
vertex Out lost(uint i [[vertex_id]], const device Corner *c [[buffer(0)]]) { return out(c[i], sqrt(c[i].at * c[i].at) * (1 - 2 * float2(c[i].at < 0))); }

constant int textures [[function_constant(0)]];
constant bool wave [[function_constant(1)]]; // nobody can say where it looks
constant bool four [[function_constant(2)]]; // four places around one
constant bool one = textures > 0, two = textures > 1, three = textures > 2;
#define SAMPLES texture2d<float> x [[texture(0), function_constant(one)]], texture2d<float> y [[texture(1), function_constant(two)]], texture2d<float> z [[texture(2), function_constant(three)]], \
    sampler s [[sampler(0)]], constant float4 &by [[buffer(0)]]

static float4 look(texture2d<float> t, sampler s, float2 at, constant float4 &by)
{
    if (wave) {
        return t.sample(s, at + 0.02 * sin(at.yx * 9));
    }
    return four ? 0.25 * (t.sample(s, at + by.xy) + t.sample(s, at - by.xy) + t.sample(s, at + by.zw) + t.sample(s, at - by.zw)) : t.sample(s, at);
}
static float4 mixed(Out i, texture2d<float> x, texture2d<float> y, texture2d<float> z, sampler s, constant float4 &by)
{
    float4 c = i.tint;
    if (one) { c = c * 0.3 + 0.7 * look(x, s, i.a, by); }
    if (two) { c = c * 0.6 + 0.4 * y.sample(s, i.b); }
    if (three) { c = c * 0.7 + 0.3 * z.sample(s, i.c); }
    return c;
}

fragment float4 opaque(Out i [[stage_in]], SAMPLES) { return float4(mixed(i, x, y, z, s, by).rgb, 1); }
fragment float4 blends(Out i [[stage_in]], SAMPLES) { return mixed(i, x, y, z, s, by) * 0.6; }
fragment float4 drops(Out i [[stage_in]], SAMPLES)
{
    const float4 c = mixed(i, x, y, z, s, by);
    if (c.r > 0.75) {
        discard_fragment();
    }
    return float4(c.rgb, 1);
}
fragment float4 reads(Out i [[stage_in]], float4 there [[color(0)]], SAMPLES) { return float4(there.rgb * 0.5 + 0.5 * mixed(i, x, y, z, s, by).rgb, 1); }
// with the second colour, which has no memory
struct Second { float4 second [[color(1)]]; };
struct Both { float4 first [[color(0)]]; float4 second [[color(1)]]; };
fragment Second clears(Out i [[stage_in]]) { return {float4(0.25, 0.5, 0.75, 1)}; }
fragment Both both(Out i [[stage_in]], float4 there [[color(0)]], float4 laid [[color(1)]], SAMPLES)
{
    const float4 c = mixed(i, x, y, z, s, by);
    return {float4(there.rgb * 0.5 + 0.3 * c.rgb + 0.2 * laid.rgb, 1), laid * 0.5 + c * 0.5};
}
