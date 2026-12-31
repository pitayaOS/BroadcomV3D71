// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// The functions of tools/middles.m: each looks at one place, by a sampler that is bound, one of its own, or one that counts in pixels
#include <metal_stdlib>
using namespace metal;

// places: x, y, z (or the slice), and the level
kernel void bound(texture2d<float> picture [[texture(0)]], sampler how [[sampler(0)]], constant float4 *places [[buffer(0)]], device float4 *out [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    out[i] = picture.sample(how, places[i].xy, level(places[i].w));
}

kernel void own(texture2d<half> picture [[texture(0)]], constant float4 *places [[buffer(0)]], device float4 *out [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    constexpr sampler how(filter::linear, address::clamp_to_edge);
    out[i] = float4(picture.sample(how, places[i].xy));
}

kernel void pixels(texture2d<float> picture [[texture(0)]], constant float4 *places [[buffer(0)]], device float4 *out [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    constexpr sampler how(coord::pixel, filter::linear, address::clamp_to_edge);
    out[i] = picture.sample(how, places[i].xy);
}

kernel void slices(texture2d_array<float> picture [[texture(0)]], sampler how [[sampler(0)]], constant float4 *places [[buffer(0)]], device float4 *out [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    out[i] = picture.sample(how, places[i].xy, uint(places[i].z), level(places[i].w));
}

kernel void line(texture1d<float> picture [[texture(0)]], sampler how [[sampler(0)]], constant float4 *places [[buffer(0)]], device float4 *out [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    out[i] = picture.sample(how, places[i].x);
}

kernel void deep(texture3d<float> picture [[texture(0)]], sampler how [[sampler(0)]], constant float4 *places [[buffer(0)]], device float4 *out [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    out[i] = picture.sample(how, places[i].xyz, level(places[i].w));
}

kernel void faces(texturecube<float> picture [[texture(0)]], sampler how [[sampler(0)]], constant float4 *places [[buffer(0)]], device float4 *out [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    out[i] = picture.sample(how, places[i].xyz, level(0));
}

struct Argued {
    texture2d<float> picture [[id(0)]];
    sampler how [[id(1)]];
};

kernel void argued(constant Argued &all [[buffer(2)]], constant float4 *places [[buffer(0)]], device float4 *out [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    out[i] = all.picture.sample(all.how, places[i].xy, level(places[i].w));
}

// ---- draws: a rectangle over the whole target, whose corners say which part of the picture is there

struct Corner {
    float4 at [[position]];
    float2 place;
};

vertex Corner corners(uint i [[vertex_id]], constant float4 *all [[buffer(0)]])
{
    return {float4(all[i].xy, 0, 1), all[i].zw};
}

fragment float4 drawn(Corner in [[stage_in]], texture2d<float> picture [[texture(0)]], sampler how [[sampler(0)]])
{
    return picture.sample(how, in.place);
}

// As who draws a part of a large picture smaller and keeps to that part: from a hair before the middle of its first pixel to a hair before the middle of its last
fragment float4 kept(Corner in [[stage_in]], texture2d<float> picture [[texture(0)]], sampler how [[sampler(0)]], constant float4 &part [[buffer(0)]])
{
    const float2 size = float2(picture.get_width(), picture.get_height());
    return picture.sample(how, clamp(in.place, part.xy, part.zw) / size);
}

// ---- places as the vertices hand them on. The corners have a fourth number each, for a perspective

struct Tilted {
    float4 at [[position]];
    float2 place;
};

vertex Tilted tilted(uint i [[vertex_id]], constant float *all [[buffer(0)]])
{
    constant float *corner = all + 5 * i;
    return {float4(corner[0] * corner[4], corner[1] * corner[4], 0, corner[4]), float2(corner[2], corner[3])};
}

fragment float4 handed_bound(Tilted in [[stage_in]], texture2d<float> picture [[texture(0)]], sampler how [[sampler(0)]])
{
    return picture.sample(how, in.place);
}

fragment float4 handed_own(Tilted in [[stage_in]], texture2d<float> picture [[texture(0)]])
{
    constexpr sampler how(filter::linear, address::clamp_to_edge);
    return picture.sample(how, in.place);
}

fragment float4 handed_pixels(Tilted in [[stage_in]], texture2d<float> picture [[texture(0)]])
{
    constexpr sampler how(coord::pixel, filter::linear, address::clamp_to_edge);
    return picture.sample(how, in.place);
}

// two textures of two sizes at one place, and one place that is a colour as well: these the vertices must leave alone
fragment float4 handed_two(Tilted in [[stage_in]], texture2d<float> picture [[texture(0)]], texture2d<float> other [[texture(1)]], sampler how [[sampler(0)]])
{
    return float4(picture.sample(how, in.place).xy, other.sample(how, in.place).xy);
}

fragment float4 handed_shown(Tilted in [[stage_in]], texture2d<float> picture [[texture(0)]], sampler how [[sampler(0)]])
{
    return float4(picture.sample(how, in.place).x, fract(in.place * float2(picture.get_width(), picture.get_height())), 1);
}

// A lookup by the vertex function: a point for each place
struct Point {
    float4 at [[position]];
    float size [[point_size]];
    float4 colour [[flat]];
};

vertex Point asks(uint i [[vertex_id]], texture2d<float> picture [[texture(0)]], sampler how [[sampler(0)]], constant float4 *places [[buffer(0)]], constant uint &count [[buffer(1)]])
{
    return {float4((float(i) + 0.5) / float(count) * 2 - 1, 0, 0, 1), 1, picture.sample(how, places[i].xy, level(places[i].w))};
}

fragment float4 handed(Point in [[stage_in]])
{
    return in.colour;
}
