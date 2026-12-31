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

/// What a pane of glass goes by. Numbers of 16 bits stand here with gaps between them, in which nobody writes
struct Glass {
    float2 size;
    float depth, width, power, spread, lift;
    half gain;
    half3 red, green, blue;
    half4 tint;
    half2 soft;
};

/// A pane of glass: what is behind it is looked up beside the pixel, further away the nearer the shape's edge is, and gets other colours. The shape is a picture of how far the edge is. Fast arithmetic has
/// much to change in here
fragment half4 film_glass(Out in [[stage_in]], constant Glass &g [[buffer(1)]], texture2d<half> shape [[texture(0)]], texture2d<half> behind [[texture(1)]], sampler s [[sampler(0)]])
{
    const float2 pixel = in.uv * g.size;
    const float far = float(shape.sample(s, in.uv).r) * 64 - 8;
    const half cover = saturate(half(far) * g.soft.x + g.soft.y);
    if (cover == 0) {
        discard_fragment();
    }
    const float2 to = float2(behind.sample(s, in.uv * 0.5f + 0.25f).rg) * 2 - 1;
    const float edge = saturate(1 - far / g.width), by = powr(edge, g.power) * g.depth;
    const float2 place = (pixel + to * by) / g.size, beside = (pixel + to * by + g.spread) / g.size;
    half3 c = half3(behind.sample(s, place).rg, shape.sample(s, beside).r) + half3(behind.sample(s, beside).rg, shape.sample(s, place).r);
    c = c * half(0.5);
    c = c.r * g.red + c.g * g.green + c.b * g.blue;
    c = mix(c, g.tint.rgb, g.tint.a) * g.gain + half(g.lift * edge);
    return half4(min(c, half3(1)) * cover, cover);
}

/// How bright the line along the edge is here, by the way in which the edge faces: lit from five sides
static half lineOf(float2 uv, float edge, constant Glass &g)
{
    const float2 pixel = uv * g.size, towards[5] = {float2(g.depth, g.spread), float2(g.spread, g.depth), float2(g.width, 1), float2(1, g.width), float2(g.width, g.depth)};
    float lit = 0;
    for (int k = 0; k < 5; k++) {
        const float one = dot(normalize(pixel - g.size * float2(0.5f, 0.2f * float(k + 1))), normalize(towards[k]));
        lit += powr(saturate(one * g.lift + 0.75f), g.power + float(k)) * (0.4f - 0.05f * float(k));
    }
    const half3 whole = g.red + g.green + g.blue;
    return saturate(half(1 - abs(edge * 255 - 120 - g.width) / g.power)) * half(saturate(lit)) * saturate(dot(whole, g.tint.rgb + half(0.4)) + half(0.2));
}

static half3 lightOf(half3 c, half line, constant Glass &g)
{
    for (int i = 0; i < 4; i++) {
        c = c.r * g.red + c.g * g.green + c.b * g.blue + half(0.01) * line;
        c = half3(powr(saturate(float3(c)), g.power)) * half(g.lift) + mix(c, g.tint.rgb, g.tint.a) * line;
    }
    return c;
}

/// The light on its edge: a line that is drawn as a rectangle over all of the glass. Most pixels are given up, and for the others there is much to do: by numbers that decided it already, so that a program which
/// ends where none of 16 pixels is left has nothing to fetch behind that
fragment half4 film_rim(Out in [[stage_in]], constant Glass &g [[buffer(1)]], texture2d<half> shape [[texture(0)]], sampler s [[sampler(0)]])
{
    const half line = lineOf(in.uv, float(shape.sample(s, in.uv).r), g);
    if (line <= half(0)) {
        discard_fragment();
    }
    return half4(lightOf(half3(half2(in.uv), line), line, g) * line, line);
}

/// The light on a pane's edge, for a target whose colours the function mixes itself: it asks what the tile holds, before the pixels are given up of which nothing is to be seen
fragment half4 film_held(Out in [[stage_in]], half4 held [[color(0)]], constant Glass &g [[buffer(1)]], texture2d<half> shape [[texture(0)]], sampler s [[sampler(0)]])
{
    const half line = lineOf(in.uv, float(shape.sample(s, in.uv).r), g) * saturate(held.a + half(0.5));
    if (line <= half(0)) {
        discard_fragment();
    }
    const half3 c = lightOf(half3(half2(in.uv), line) + held.rgb, line, g);
    return half4(mix(held.rgb, c, line), line + held.a * (1 - line));
}
