// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// unread.metal: the functions of tools/unread.m, which read a picture as a texture, as a buffer, or by an address that they find
#include <metal_stdlib>
using namespace metal;

struct Vertex {
    packed_float4 at;
    packed_float2 uv;
};
struct V {
    float4 at [[position]];
    float2 uv, more;
};
struct Args {
    float2 offset;
    int2 pixels;
};
struct Finds {
    const device uchar4 *pixels [[id(0)]];
};
struct Names {
    texture2d<float> t [[id(0)]];
};

static V put(const device Vertex &b, float2 more) { return {float4(b.at), float2(b.uv), more}; }
static uint pixelAt(float4 at) { return uint(at.x) % 64 + 64 * (uint(at.y) % 64); }

vertex V v_plain(uint n [[vertex_id]], const device Vertex *b [[buffer(0)]]) { return put(b[n], 0); }
vertex V v_texture(uint n [[vertex_id]], const device Vertex *b [[buffer(0)]], texture2d<float> t [[texture(0)]]) { return put(b[n], t.read(uint2(7 * n, 50)).xy); }
vertex V v_buffer(uint n [[vertex_id]], const device Vertex *b [[buffer(0)]], const device uchar4 *pixels [[buffer(1)]]) { return put(b[n], float2(pixels[700 * n].xy) / 255); }

fragment float4 f_colour(V v [[stage_in]]) { return float4(v.more, 0, 1); }
fragment float4 f_plain(V v [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) { return t.sample(s, v.uv); }
// (a place so far away that a float has no single pixels there any more, as the texture unit in software makes it)
fragment float4 f_far(V v [[stage_in]], constant Args &c [[buffer(0)]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) { return t.sample(s, float2(v.uv.x, c.offset.y), int2(0, -6)); }
fragment float4 f_buffer(V v [[stage_in]], const device uchar4 *pixels [[buffer(1)]]) { return float4(pixels[pixelAt(v.at)]) / 255; }
fragment float4 f_bufferand(V v [[stage_in]], const device uchar4 *pixels [[buffer(1)]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]])
{
    return float4(pixels[pixelAt(v.at)]) / 510 + t.sample(s, v.uv) / 2;
}
fragment float4 f_finds(V v [[stage_in]], constant Finds &found [[buffer(1)]]) { return float4(found.pixels[pixelAt(v.at)]) / 255; }
fragment float4 f_findsand(V v [[stage_in]], constant Finds &found [[buffer(1)]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]])
{
    return float4(found.pixels[pixelAt(v.at)]) / 510 + t.sample(s, v.uv) / 2;
}
fragment float4 f_names(V v [[stage_in]], constant Names &names [[buffer(1)]], sampler s [[sampler(0)]]) { return names.t.sample(s, v.uv); }
// (the least whole number is its own opposite, and as large without its sign)
fragment float4 f_opposite(V v [[stage_in]], constant Args &c [[buffer(0)]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) { return t.sample(s, v.uv + float2(int2(-uint2(c.pixels)))); }
fragment float4 f_size(V v [[stage_in]], constant Args &c [[buffer(0)]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) { return t.sample(s, v.uv + float2(abs(c.pixels))); }
struct Tile {
    float4 colour [[color(0)]];
};
kernel void k_tile(imageblock<Tile> b, ushort2 own [[thread_position_in_threadgroup]], ushort2 at [[thread_position_in_grid]], texture2d<float> t [[texture(0)]]) { b.write(Tile{t.read(uint2(at))}, own); }
