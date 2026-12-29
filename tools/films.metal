// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// films.metal: what a compositor does for each pixel of a film, for tools/films.m: brightness and colour out of two planes, a matrix, a curve to light, a matrix for the screen's colours, and
// a curve back. All its numbers are in buffers.
#include <metal_stdlib>
using namespace metal;

struct Out {
    float4 at [[position]];
    float2 uv;
};

struct Matrix {
    packed_float3 red, green, blue, add;
};

struct Curve { // x * slope + start below `until`, else (x * scale + shift) ^ power + add
    packed_float4 until, slope, start, scale, shift, power, add;
};

struct Film {
    Matrix yuv;
    Curve toLight;
    Matrix screen;
    Curve toScreen;
};

vertex Out corners(uint i [[vertex_id]], constant float4 *places [[buffer(0)]])
{
    return {float4(places[i].xy, 0, 1), places[i].zw};
}

/// The numbers of the draw itself, from another buffer: its fragments are to see these
vertex Out corners_hands(uint i [[vertex_id]], constant float4 *places [[buffer(0)]], device float *to [[buffer(1)]], constant float *from [[buffer(2)]])
{
    for (uint k = 0; k < sizeof(Film) / 4; k++) {
        to[k] = from[k];
    }
    return {float4(places[i].xy, 0, 1), places[i].zw};
}

static float3 mixed(float3 x, constant Matrix &m)
{
    return x.x * float3(m.red) + x.y * float3(m.green) + x.z * float3(m.blue) + float3(m.add);
}

static float3 curved(float3 x, constant Curve &c)
{
    for (int i = 0; i < 3; i++) {
        const float a = abs(x[i]);
        const float y = a < c.until[i] ? a * c.slope[i] + c.start[i] : powr(a * c.scale[i] + c.shift[i], c.power[i]) + c.add[i];
        x[i] = x[i] < 0 ? -y : y;
    }
    return x;
}

static float3 planes(Out in, texture2d<half> brightness, texture2d<half> colour, sampler s)
{
    return float3(brightness.sample(s, in.uv).r, float2(colour.sample(s, in.uv).rg));
}

fragment half4 film(Out in [[stage_in]], constant Film &f [[buffer(1)]], texture2d<half> brightness [[texture(0)]], texture2d<half> colour [[texture(1)]], sampler s [[sampler(0)]])
{
    const float3 x = saturate(mixed(planes(in, brightness, colour, s), f.yuv));
    return half4(half3(curved(mixed(curved(x, f.toLight), f.screen), f.toScreen)), 1);
}

/// Which way it goes is in a buffer too, and what the other way would read may be anything
fragment half4 film_kinds(Out in [[stage_in]], constant Film &f [[buffer(1)]], constant int &kind [[buffer(2)]], texture2d<half> brightness [[texture(0)]],
                          texture2d<half> colour [[texture(1)]], sampler s [[sampler(0)]])
{
    float3 x = saturate(mixed(planes(in, brightness, colour, s), f.yuv));
    if (kind == 0) {
        x = curved(x, f.toLight);
    } else {
        x = curved(saturate(mixed(x, f.screen)), f.toScreen);
    }
    return half4(half3(x), 1);
}

/// The same with the tests before the function, so that nothing else of its program says that it leaves pixels out
[[early_fragment_tests]] fragment half4 film_early(Out in [[stage_in]], constant Film &f [[buffer(1)]], constant int &whole [[buffer(2)]], texture2d<half> brightness [[texture(0)]],
                                                   texture2d<half> colour [[texture(1)]], sampler s [[sampler(0)]])
{
    const float3 x = saturate(mixed(planes(in, brightness, colour, s), f.yuv));
    if (whole == 0 && in.uv.x > 0.3f) {
        discard_fragment();
    }
    return half4(half3(curved(mixed(curved(x, f.toLight), f.screen), f.toScreen)), 1);
}

/// Numbers that are none where the known ones make them so, and fast arithmetic that may do with these what it likes: never another picture for a second program
fragment half4 film_odd(Out in [[stage_in]], constant Film &f [[buffer(1)]], texture2d<half> brightness [[texture(0)]], texture2d<half> colour [[texture(1)]], sampler s [[sampler(0)]])
{
    const float3 x = mixed(planes(in, brightness, colour, s), f.yuv);
    const float3 y = float3(fmod(x.x, f.toScreen.shift[0]), sqrt(x.y - f.toLight.scale[1]), x.z / f.toScreen.shift[2]) * f.toLight.slope[0];
    return half4(half3(y + curved(x, f.toLight)), 1);
}

/// A number decides whether some pixels are left as they were
fragment half4 film_drops(Out in [[stage_in]], constant Film &f [[buffer(1)]], constant int &whole [[buffer(2)]], texture2d<half> brightness [[texture(0)]],
                          texture2d<half> colour [[texture(1)]], sampler s [[sampler(0)]])
{
    const float3 x = saturate(mixed(planes(in, brightness, colour, s), f.yuv));
    if (whole == 0 && in.uv.x > 0.3f) {
        discard_fragment();
    }
    return half4(half3(curved(mixed(curved(x, f.toLight), f.screen), f.toScreen)), 1);
}
