// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// regions.metal: functions that look in textures in many ways, for tools/regions.m. Of those whose name begins with "known" the compiler has to say where they look (v3dc_regions), of
// those with "unknown" that nobody knows.
#include <metal_stdlib>
using namespace metal;

struct Args {
    float4x4 place;                     // of the vertices
    float2x2 turn;
    float2 scale, offset, low, high;
    float2 taps[4];
    int2 pixels;
    int count, which;
    float4 spare;
};
struct Vertex {
    packed_float4 at;
    packed_float2 uv, other;
};
struct V {
    float4 at [[position]];
    float2 uv, other;
    float3 deep;
};
struct Straight {
    float4 at [[position]];
    float2 uv [[center_no_perspective]];
    float2 other [[centroid_perspective]];
    float2 same [[flat]];
};
struct In {
    float4 at [[attribute(0)]];
    float2 uv [[attribute(1)]];
    float2 other [[attribute(2)]];
};

static V put(float4 at, float2 uv, float2 other)
{
    V v;
    v.at = at;
    v.uv = uv;
    v.other = other;
    v.deep = float3(uv * (1.5 + other.x * 0.1), 1.5 + other.x * 0.1);
    return v;
}
vertex V v_plain(uint n [[vertex_id]], const device Vertex *b [[buffer(0)]]) { return put(float4(b[n].at), float2(b[n].uv), float2(b[n].other)); }
vertex V v_given(In in [[stage_in]]) { return put(in.at, in.uv, in.other); }
vertex V v_matrix(uint n [[vertex_id]], const device Vertex *b [[buffer(0)]], constant Args &c [[buffer(1)]])
{
    return put(c.place * float4(b[n].at), float2(b[n].uv) * c.scale + c.offset, float2(b[n].other));
}
vertex V v_instances(uint n [[vertex_id]], uint i [[instance_id]], const device Vertex *b [[buffer(0)]], constant Args &c [[buffer(1)]])
{
    return put(float4(b[n].at) + float4(c.offset * float(i), 0, 0), float2(b[n].uv) + c.taps[1] * float(i), float2(b[n].other));
}
vertex Straight v_straight(uint n [[vertex_id]], const device Vertex *b [[buffer(0)]]) { return {float4(b[n].at), float2(b[n].uv), float2(b[n].other), float2(b[n].uv)}; }

#define LOOKS(name) fragment float4 name(V v [[stage_in]], constant Args &c [[buffer(0)]], texture2d<float> t [[texture(0)]], texture2d<float> u [[texture(1)]], sampler s [[sampler(0)]])
constexpr sampler ownRepeats(address::repeat, filter::linear);
constexpr sampler ownPixels(coord::pixel, address::clamp_to_edge, filter::linear);

LOOKS(known_plain) { return t.sample(s, v.uv); }
LOOKS(known_second) { return t.sample(s, v.other) + 0.001 * v.uv.x; }
LOOKS(known_turned) { return t.sample(s, v.uv.yx); }
LOOKS(known_both) { return t.sample(s, v.uv) * 0.5 + u.sample(s, v.other) * 0.5; }
LOOKS(known_scaled) { return t.sample(s, v.uv * c.scale + c.offset); }
LOOKS(known_numbers) { return t.sample(s, v.uv * 0.5 + float2(0.25, -0.125)); }
LOOKS(known_steps) { return t.sample(s, v.uv, int2(3, -5)) + t.sample(s, v.uv, int2(-8, 7)); }
LOOKS(known_four) { float4 sum = 0; for (int i = 0; i < 4; i++) sum += t.sample(s, v.uv + c.taps[i]); return sum / 4; }
LOOKS(known_row) { float4 sum = 0; for (int i = -4; i <= 4; i++) sum += t.sample(s, v.uv + float2(i, 0) * c.taps[0]); return sum / 9; }
LOOKS(known_kept) { return t.sample(s, clamp(v.uv, c.low, c.high)); }
LOOKS(known_full) { return t.sample(s, saturate(v.uv * c.scale)); }
LOOKS(known_rotated) { return t.sample(s, c.turn * (v.uv - 0.5) + 0.5); }
LOOKS(known_divided) { return t.sample(s, v.deep.xy / v.deep.z); }
LOOKS(known_begins) { return t.sample(s, fract(v.uv * 3)); }
LOOKS(known_coarse) { return t.sample(s, floor(v.uv * 8) / 8); }
LOOKS(known_halves) { half2 h = half2(v.uv) * half2(c.scale) + half2(0.125h); return t.sample(s, float2(h)); }
LOOKS(known_either) { return t.sample(s, v.uv.x > 0.4 ? v.uv + c.taps[0] : v.other); }
LOOKS(known_ways) { float2 p = v.uv; if (c.which > 1) p = v.other * c.scale; else p.x += c.taps[2].x; return t.sample(s, p, level(0)); }
LOOKS(known_gathers) { return t.gather(s, v.uv, int2(1, -2)); }
LOOKS(known_slopes) { return t.sample(s, v.uv, gradient2d(dfdx(v.uv) * 2, dfdy(v.uv) * 2)) + t.sample(s, v.other, bias(1)); }
LOOKS(known_place) { return t.sample(s, v.at.xy * c.scale * 0.01 + c.offset); }
LOOKS(known_reads) { return t.read(uint2(v.at.xy)); }
LOOKS(known_readsbeside) { return t.read(uint2(int2(v.at.xy) + c.pixels)) + t.read(uint2(v.at.xy) / 2); }
LOOKS(known_kept_pixels) { return t.read(uint2(clamp(int2(v.at.xy) - c.pixels, int2(0), int2(11, 13)))); }
LOOKS(known_repeats) { return t.sample(ownRepeats, v.uv * 1.5); }
LOOKS(known_counted) { return t.sample(ownPixels, v.uv * 40 + 3); }
LOOKS(known_drops) { if (v.uv.x < 0.3) discard_fragment(); return t.sample(s, v.uv); }
fragment float4 known_sample(V v [[stage_in]], uint n [[sample_id]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) { return t.sample(s, v.uv) * (1 - 0.1 * n); }
fragment float4 known_straight(Straight v [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) { return t.sample(s, v.uv); }
fragment float4 known_centroid(Straight v [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) { return t.sample(s, v.other); }
fragment float4 known_flat(Straight v [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) { return t.sample(s, v.same); }
fragment float4 known_slice(V v [[stage_in]], texture2d_array<float> t [[texture(0)]], sampler s [[sampler(0)]]) { return t.sample(s, v.uv, 0); }

LOOKS(unknown_depends) { return t.sample(s, v.uv + t.sample(s, v.other).xy * 0.2); }
LOOKS(unknown_rounds) { float4 sum = 0; for (int i = 0; i < c.count; i++) sum += t.sample(s, v.uv + float2(i) * c.taps[0]); return sum / max(c.count, 1); }
LOOKS(unknown_goes) { float2 p = v.uv; for (int i = 0; i < c.count; i++) p = p * 1.1 + c.taps[i & 3]; return t.sample(s, p); }
LOOKS(unknown_chosen) { return t.sample(s, v.uv + c.taps[int(v.other.x * 3) & 3]); }
LOOKS(unknown_waves) { return t.sample(s, v.uv + 0.1 * sin(v.other * 9)); }
LOOKS(unknown_slope) { return dfdx(t.sample(s, v.uv)); }
LOOKS(unknown_far) { return t.sample(s, v.uv) + t.sample(s, normalize(v.other)); }
LOOKS(unknown_bits) { return t.sample(s, as_type<float2>(as_type<uint2>(v.uv) ^ 1u)); }
