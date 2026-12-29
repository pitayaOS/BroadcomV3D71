// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0
// the functions of tools/protocols.m: one of each kind, as small as they can be
#include <metal_stdlib>
using namespace metal;
struct Place { float4 at [[position]]; float2 uv; };
static float2 corner(uint i) { return float2(i == 1 ? 3 : -1, i == 2 ? 3 : -1); }
vertex Place corners(uint i [[vertex_id]], uint base [[base_vertex]]) { Place p; p.at = float4(corner((i - base) % 3), .5, 1); p.uv = p.at.xy; return p; }
struct Numbers { float4 v [[attribute(0)]]; }; struct Wholes { int4 v [[attribute(0)]]; }; struct Counts { uint4 v [[attribute(0)]]; };
vertex Place fetched(Numbers n [[stage_in]], uint i [[vertex_id]]) { Place p; p.at = float4(corner(i % 3), .5, 1); p.uv = n.v.xy; return p; }
vertex Place fetched_int(Wholes n [[stage_in]], uint i [[vertex_id]]) { Place p; p.at = float4(corner(i % 3), .5, 1); p.uv = float2(n.v.xy); return p; }
vertex Place fetched_uint(Counts n [[stage_in]], uint i [[vertex_id]]) { Place p; p.at = float4(corner(i % 3), .5, 1); p.uv = float2(n.v.xy); return p; }
vertex Place many(uint i [[vertex_id]], constant float4 *b0 [[buffer(0)]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) { Place p; p.at = float4(corner(i % 3), .5, 1); p.uv = b0[0].xy * 0 + t.sample(s, float2(.5), level(0)).xy; return p; }
fragment float4 paint(Place p [[stage_in]]) { return float4(.75, .5, .25, 1); }
fragment int4 paint_int(Place p [[stage_in]]) { return int4(3, 2, 1, 1); }
fragment uint4 paint_uint(Place p [[stage_in]]) { return uint4(3, 2, 1, 1); }
struct Two { float4 a [[color(0), index(0)]]; float4 b [[color(0), index(1)]]; };
fragment Two paint_two(Place p [[stage_in]]) { return {float4(.75, .5, .25, 1), float4(.5)}; }
fragment float4 using_all(Place p [[stage_in]], constant float4 *b0 [[buffer(0)]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) { return b0[0] * 0 + t.sample(s, p.uv) + .25; }
kernel void add(device uint *b [[buffer(0)]], uint i [[thread_position_in_grid]]) { b[i] += 1; }
kernel void add_all(device uint *b [[buffer(0)]], threadgroup uint *g [[threadgroup(0)]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], uint i [[thread_position_in_grid]]) { g[0] = uint(t.sample(s, float2(.5), level(0)).x); b[i] += 1 + g[0] * 0; }
kernel void staged(Numbers n [[stage_in]], device float4 *b [[buffer(1)]], uint i [[thread_position_in_grid]]) { b[i] = n.v; }
kernel void staged_count(Numbers n [[stage_in]], device uint *b [[buffer(1)]], uint i [[thread_position_in_grid]]) { b[i] = uint(n.v.x) + 1; }
kernel void staged_int(Wholes n [[stage_in]], device int4 *b [[buffer(1)]], uint i [[thread_position_in_grid]]) { b[i] = n.v; }
kernel void staged_uint(Counts n [[stage_in]], device uint4 *b [[buffer(1)]], uint i [[thread_position_in_grid]]) { b[i] = n.v; }
template <typename T> kernel void write_one(texture2d<T, access::write> t [[texture(0)]], uint2 i [[thread_position_in_grid]]) { t.write(vec<T, 4>(1), i); }
template [[host_name("write_float")]] kernel void write_one<float>(texture2d<float, access::write>, uint2);
template [[host_name("write_int")]] kernel void write_one<int>(texture2d<int, access::write>, uint2);
template [[host_name("write_uint")]] kernel void write_one<uint>(texture2d<uint, access::write>, uint2);
template <typename T> kernel void both_one(texture2d<T, access::read_write> t [[texture(0)]], uint2 i [[thread_position_in_grid]]) { t.write(t.read(i) + vec<T, 4>(1), i); }
template [[host_name("both_float")]] kernel void both_one<float>(texture2d<float, access::read_write>, uint2);
template [[host_name("both_int")]] kernel void both_one<int>(texture2d<int, access::read_write>, uint2);
template [[host_name("both_uint")]] kernel void both_one<uint>(texture2d<uint, access::read_write>, uint2);
template <typename T> kernel void read_one(texture2d<T> t [[texture(0)]], device vec<T, 4> *b [[buffer(0)]], uint2 i [[thread_position_in_grid]]) { b[i.x] = t.read(i); }
template [[host_name("read_float")]] kernel void read_one<float>(texture2d<float>, device float4 *, uint2);
template [[host_name("read_int")]] kernel void read_one<int>(texture2d<int>, device int4 *, uint2);
template [[host_name("read_uint")]] kernel void read_one<uint>(texture2d<uint>, device uint4 *, uint2);
kernel void sample_one(texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], device float4 *b [[buffer(0)]], uint i [[thread_position_in_grid]]) { b[i] = t.sample(s, float2(.3, .6), level(.5)); }
kernel void compare_one(depth2d<float> t [[texture(0)]], sampler s [[sampler(0)]], device float4 *b [[buffer(0)]], uint i [[thread_position_in_grid]]) { b[i] = t.sample_compare(s, float2(.3, .6), .5); }
struct Bag { device uint *b [[id(0)]]; texture2d<float> t [[id(1)]]; sampler s [[id(2)]]; command_buffer list [[id(3)]]; render_pipeline_state draws [[id(4)]]; compute_pipeline_state counts [[id(5)]]; visible_function_table<uint(uint)> table [[id(6)]]; float number [[id(7)]]; depth_stencil_state deep [[id(8)]]; };
struct Small { device uint *b [[id(0)]]; float number [[id(1)]]; };
kernel void bagged(constant Bag &bag [[buffer(0)]], device uint *b [[buffer(1)]], uint i [[thread_position_in_grid]]) { b[i] = uint(bag.number); }
kernel void bagged_small(constant Small &bag [[buffer(0)]], device uint *b [[buffer(1)]], uint i [[thread_position_in_grid]]) { b[i] = uint(bag.number); }
[[visible]] uint twice(uint x) { return x * 2; }
[[visible]] uint thrice(uint x) { return x * 3; }
kernel void tabled(device uint *b [[buffer(0)]], visible_function_table<uint(uint)> f [[buffer(1)]], uint i [[thread_position_in_grid]]) { b[i] = f[0](i) + 1; }
struct Corner { float4 at [[attribute(0)]]; };
[[patch(triangle, 3)]] vertex Place patches(patch_control_point<Corner> c [[stage_in]], float3 w [[position_in_patch]]) { Place p; p.at = float4(corner(0) * w.x + corner(1) * w.y + corner(2) * w.z, .5, 1); p.uv = c[0].at.xy; return p; }
[[patch(quad, 4)]] vertex Place quads(patch_control_point<Corner> c [[stage_in]], float2 w [[position_in_patch]]) { Place p; p.at = float4(w * 2 - 1, .5, 1); p.uv = c[0].at.xy; return p; }
struct Load { uint n; };
[[object, max_total_threadgroups_per_mesh_grid(1)]] void sends(object_data Load &l [[payload]], mesh_grid_properties g) { l.n = 1; g.set_threadgroups_per_grid(uint3(1)); }
struct None { uint n [[flat]]; };
[[mesh]] void meshes(mesh<Place, None, 3, 1, topology::triangle> m, const object_data Load &l [[payload]]) { m.set_primitive_count(1); for (uint i = 0; i < 3; i++) { Place p; p.at = float4(corner(i), .5, 1); p.uv = 0; m.set_vertex(i, p); m.set_index(i, i); } m.set_primitive(0, {l.n}); }
struct Tile { float4 c [[color(0)]]; };
kernel void tiled(imageblock<Tile, imageblock_layout_implicit> block, ushort2 at [[thread_position_in_threadgroup]]) { Tile t = block.read(at); t.c.r = 1; block.write(t, at); }
fragment float4 tilefree(Place p [[stage_in]], float4 c [[color(0)]]) { return c + .25; }
