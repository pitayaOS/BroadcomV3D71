// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// The functions of tools/unseen.m
#include <metal_stdlib>
using namespace metal;

struct Out { float4 at [[position]]; float2 uv; float4 tint [[flat]]; };
struct Said { float4 tint, scale; float depth, w; uint layer; float4x4 turn; }; // `scale`: what a corner is multiplied by and what is added; or `turn`: all of it
// (short, and what it reads stands together without a word between: so the driver can follow it beforehand. With the matrix it cannot, and has to draw all)
static float4 put(float2 at, constant Said &s) { return float4(at * s.scale.xy + s.scale.zw, s.depth, 1); }

vertex Out lists(uint i [[vertex_id]], const device float4 *c [[buffer(0)]], constant Said &s [[buffer(1)]]) { Out o; o.at = put(c[i].xy, s); o.uv = c[i].zw; o.tint = s.tint; return o; }
vertex Out copies(uint i [[vertex_id]], uint n [[instance_id]], const device float4 *c [[buffer(0)]], constant Said &s [[buffer(1)]], constant float2 &by [[buffer(3)]])
{
    Out o; o.at = put(c[i].xy + by * float(n), s); o.uv = c[i].zw; o.tint = s.tint; return o;
}
vertex Out turned(uint i [[vertex_id]], const device float4 *c [[buffer(0)]], constant Said &s [[buffer(1)]])
{
    Out o; o.at = s.turn * float4(c[i].xy, 0, 1); o.uv = c[i].zw; o.tint = s.tint; return o;
}
// any w, the same for all corners
vertex Out weighed(uint i [[vertex_id]], const device float4 *c [[buffer(0)]], constant Said &s [[buffer(1)]]) { Out o; o.at = put(c[i].xy, s) * s.w; o.uv = c[i].zw; o.tint = s.tint; return o; }
// The corners from the number of the vertex alone, and two uniforms
vertex Out counts(uint i [[vertex_id]], constant float4 &box [[buffer(0)]], constant Said &s [[buffer(1)]])
{
    const float2 k = float2(i & 1, i >> 1); Out o; o.at = put(mix(box.xy, box.zw, k), s); o.uv = k; o.tint = s.tint; return o;
}
struct In { float2 at [[attribute(0)]]; float2 uv [[attribute(1)]]; };
vertex Out fetched(In v [[stage_in]], constant Said &s [[buffer(1)]]) { Out o; o.at = put(v.at, s); o.uv = v.uv; o.tint = s.tint; return o; }
// A pointer that stands in memory
struct Places { const device float4 *c; };
vertex Out pointed(uint i [[vertex_id]], constant Places &p [[buffer(0)]], constant Said &s [[buffer(1)]]) { Out o; o.at = put(p.c[i].xy, s); o.uv = p.c[i].zw; o.tint = s.tint; return o; }
struct Cut { float4 at [[position]]; float clip [[clip_distance]] [1]; float2 uv; float4 tint [[flat]]; };
struct CutIn { float4 at [[position]]; float2 uv; float4 tint [[flat]]; };
vertex Cut cuts(uint i [[vertex_id]], const device float4 *c [[buffer(0)]], constant Said &s [[buffer(1)]])
{
    Cut o; o.at = put(c[i].xy, s); o.uv = c[i].zw; o.tint = s.tint; o.clip[0] = c[i].z - 0.37; return o;
}
fragment float4 cutColour(CutIn i [[stage_in]]) { return i.tint; }
struct Porty { float4 at [[position]]; uint port [[viewport_array_index]]; float2 uv; float4 tint [[flat]]; };
vertex Porty ports(uint i [[vertex_id]], uint n [[instance_id]], const device float4 *c [[buffer(0)]], constant Said &s [[buffer(1)]])
{
    Porty o; o.at = put(c[i].xy, s); o.uv = c[i].zw; o.tint = s.tint; o.port = n & 1; return o;
}
struct Layered { float4 at [[position]]; uint layer [[render_target_array_index]]; float2 uv; float4 tint [[flat]]; };
vertex Layered layers(uint i [[vertex_id]], uint n [[instance_id]], const device float4 *c [[buffer(0)]], constant Said &s [[buffer(1)]])
{
    Layered o; o.at = put(c[i].xy, s); o.uv = c[i].zw; o.tint = s.tint; o.layer = s.layer + n; return o;
}
struct Dot { float4 at [[position]]; float size [[point_size]]; float2 uv; float4 tint [[flat]]; };
vertex Dot dots(uint i [[vertex_id]], const device float4 *c [[buffer(0)]], constant Said &s [[buffer(1)]]) { Dot o; o.at = put(c[i].xy, s); o.size = 23; o.uv = 0; o.tint = s.tint; return o; }

// Fragments that give a colour
fragment float4 plain(Out i [[stage_in]]) { return i.tint; }
fragment float4 ramp(Out i [[stage_in]]) { return i.tint * float4(0.2 + 0.8 * i.uv.x, 0.3 + 0.7 * i.uv.y, 1 - 0.5 * i.uv.x * i.uv.y, 1); }
fragment float4 slopes(Out i [[stage_in]]) { return float4(fwidth(i.uv) * 20, dfdx(i.at.y * i.at.x) * 0.002, i.tint.a); }
// (not the number of the primitive: the V3D in software has none)
fragment float4 placed(Out i [[stage_in]], bool front [[front_facing]]) { return float4(fract(i.at.xy * 0.03), front ? 0.25 : 0.75, i.tint.a); }
fragment float4 looks(Out i [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) { return t.sample(s, i.uv * 3) * i.tint.a; }
fragment float4 drops(Out i [[stage_in]]) { if (fract((i.at.x - i.at.y) / 18.0) < 0.35) { discard_fragment(); } return i.tint; }
struct Masked { float4 colour [[color(0)]]; uint mask [[sample_mask]]; };
fragment Masked masks(Out i [[stage_in]], uint in [[sample_mask]]) { Masked o; o.colour = i.tint; o.mask = fract(i.at.y / 26.0) < 0.5 ? 0u : in; return o; }
struct Deep { float4 colour [[color(0)]]; float depth [[depth(any)]]; };
fragment Deep deep(Out i [[stage_in]]) { Deep o; o.colour = i.tint; o.depth = 0.1 + 0.8 * i.uv.y; return o; }
struct Both { float4 a [[color(0), index(0)]]; float4 b [[color(0), index(1)]]; };
fragment Both twice(Out i [[stage_in]]) { Both o; o.a = i.tint; o.b = float4(i.uv, 0.5, 0.75); return o; }
// that go by what is in the tile
fragment float4 turns(Out i [[stage_in]], float4 there [[color(0)]]) { return float4(1 - there.b, there.r * 0.5 + 0.1, there.g, 1) * 0.9 + 0.05 * i.tint; }
fragment float4 alphas(Out i [[stage_in]], float4 there [[color(0)]]) { return float4(there.a, 1 - there.a, there.a * 0.5, there.a); }
// and by what is in the tile beside the pixel, in its square of four
fragment float4 steps(Out i [[stage_in]], float4 there [[color(0)]]) { return float4(abs(dfdx(there.rg)) + abs(dfdy(there.rg)), there.b, 1); }
fragment float4 mean(Out i [[stage_in]], float4 there [[color(0)]]) { return quad_sum(there) * 0.25; }
fragment float4 across(Out i [[stage_in]], float4 there [[color(0)]]) { return quad_shuffle_xor(there, 3); }
fragment float4 helped(Out i [[stage_in]]) { const float n = quad_sum(simd_is_helper_thread() ? 0.0f : 1.0f); return float4(n * 0.25, i.tint.g, 1 - n * 0.25, i.tint.a); }
// the picture itself, behind a barrier: the left half of it reads the right one
fragment float4 beside(Out i [[stage_in]], texture2d<float> t [[texture(2)]]) { return t.read(uint2(i.at.xy) + uint2(t.get_width() / 2, 0)).grba * 0.9 + 0.05; }
// the picture as the buffer that it is made over, or by an address of it that stands in memory; and a texture by its number in memory
fragment float4 asBuffer(Out i [[stage_in]], const device uchar4 *b [[buffer(4)]], constant uint &row [[buffer(5)]]) { return float4(b[uint(i.at.y) * 3 * row + uint(i.at.x) * 4]) / 255; }
struct Row { const device uchar4 *b; };
fragment float4 byAddress(Out i [[stage_in]], constant Row &r [[buffer(4)]], constant uint &row [[buffer(5)]]) { return float4(r.b[uint(i.at.y) * 3 * row + uint(i.at.x) * 4]) / 255; }
struct Numbered { texture2d<float> t; };
fragment float4 byNumber(Out i [[stage_in]], constant Numbered &n [[buffer(4)]]) { return n.t.read(uint2(i.at.xy) * uint2(4, 3)); }
// with a second colour
struct Two { float4 a [[color(0)]]; float4 b [[color(1)]]; };
struct Second { float4 b [[color(1)]]; };
fragment Two pair(Out i [[stage_in]]) { Two o; o.a = i.tint; o.b = float4(i.uv.y, i.tint.g, i.uv.x, 1); return o; }
fragment Second behind(Out i [[stage_in]]) { Second o; o.b = float4(i.uv, i.tint.r, 1); return o; }
fragment Second keeps(Out i [[stage_in]], float4 there [[color(0)]]) { Second o; o.b = there; return o; }
fragment float4 brings(Out i [[stage_in]], float4 kept [[color(1)]]) { return kept; }
fragment Two swaps(Two there) { Two o; o.a = there.b; o.b = there.a; return o; }
// that write
fragment float4 tells(Out i [[stage_in]], device atomic_uint *n [[buffer(2)]]) { atomic_fetch_add_explicit(&n[uint(i.at.x) / 32], 1, memory_order_relaxed); return i.tint; }
fragment float4 notes(Out i [[stage_in]], texture2d<float, access::write> to [[texture(1)]]) { to.write(i.tint, uint2(i.at.xy) % 64); return i.tint; }

kernel void shrinks(texture2d<float> from [[texture(0)]], texture2d<float, access::write> to [[texture(1)]], uint2 at [[thread_position_in_grid]]) { to.write(from.read(at * 3 + 5).gbra, at); }
// Corners that a kernel changes, after the pass was encoded
kernel void moves(device float4 *c [[buffer(0)]], constant float4 &by [[buffer(1)]], uint i [[thread_position_in_grid]]) { c[i] += by; }

// Functions of tiles
struct Kept { half4 a [[color(0)]]; half4 b [[color(1)]]; };
struct One { half4 a [[color(0)]]; };
kernel void tileKeeps(imageblock<Kept> t, ushort2 at [[thread_position_in_threadgroup]]) { Kept k = t.read(at); k.b = k.a; t.write(k, at); }
kernel void tileTurns(imageblock<One> t, ushort2 at [[thread_position_in_threadgroup]]) { One k = t.read(at); k.a = half4(k.a.gbr, 1); t.write(k, at); }

// Meshes and patches
struct MeshPoint { float4 at [[position]]; float2 uv; };
struct MeshFace { float4 tint [[flat]]; };
using Quad = mesh<MeshPoint, MeshFace, 4, 2, topology::triangle>;
[[mesh]] void meshed(Quad out, constant float4 &box [[buffer(0)]], constant Said &s [[buffer(1)]], uint i [[thread_index_in_threadgroup]])
{
    const uint order[6] = {0, 1, 2, 1, 3, 2};
    if (i < 4) { MeshPoint p; p.uv = float2(i & 1, i >> 1); p.at = put(mix(box.xy, box.zw, p.uv), s); out.set_vertex(i, p); }
    if (i < 6) { out.set_index(i, order[i]); }
    if (i < 2) { MeshFace f; f.tint = s.tint; out.set_primitive(i, f); }
    if (i == 0) { out.set_primitive_count(2); }
}
struct MeshIn { MeshPoint p; MeshFace f; };
fragment float4 meshColour(MeshIn i [[stage_in]]) { return i.f.tint; }
fragment Second meshKeeps(MeshIn i [[stage_in]], float4 there [[color(0)]]) { Second o; o.b = there; return o; }
struct Control { float2 at [[attribute(0)]]; float2 uv [[attribute(1)]]; };
[[patch(quad, 4)]] vertex Out patched(patch_control_point<Control> c [[stage_in]], float2 at [[position_in_patch]], constant Said &s [[buffer(1)]])
{
    Out o; o.at = put(mix(mix(c[0].at, c[1].at, at.x), mix(c[2].at, c[3].at, at.x), at.y), s); o.uv = at; o.tint = s.tint; return o;
}
