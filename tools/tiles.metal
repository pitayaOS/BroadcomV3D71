// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// tiles.metal: functions of tiles, data of functions' own in the tile and threadgroup memory of a pass, for tools/tiles.m
#include <metal_stdlib>
using namespace metal;

struct V { float4 at [[position]]; float4 colour [[flat]]; };
struct Rect { float2 from, to; float depth, w; float4 colour; }; // in pixels
vertex V rects(uint id [[vertex_id]], uint n [[instance_id]], constant Rect *r [[buffer(0)]], constant float2 &size [[buffer(1)]], constant uint &layer [[buffer(2)]])
{
	const float2 p = float2(id & 1 ? r[n].to.x : r[n].from.x, id >> 1 ? r[n].to.y : r[n].from.y);
	return { float4(p.x / size.x * 2 - 1, 1 - p.y / size.y * 2, r[n].depth, 1), r[n].colour };
}
struct Layered { float4 at [[position]]; float4 colour [[flat]]; uint layer [[render_target_array_index]]; };
vertex Layered layered(uint id [[vertex_id]], uint n [[instance_id]], constant Rect *r [[buffer(0)]], constant float2 &size [[buffer(1)]])
{
	const float2 p = float2(id & 1 ? r[n].to.x : r[n].from.x, id >> 1 ? r[n].to.y : r[n].from.y);
	return { float4(p.x / size.x * 2 - 1, 1 - p.y / size.y * 2, r[n].depth, 1), r[n].colour, n & 1 };
}
fragment float4 plain(V v [[stage_in]]) { return v.colour; }

// ---- data of their own in the tile
#define G [[raster_order_group(0)]]
struct Kept { rgba8unorm<half4> albedo G; float depth G; float2 way G; uint count G; float3 light [[raster_order_group(1)]]; };
struct KeptOut { Kept k [[imageblock_data]]; };
fragment KeptOut first(V v [[stage_in]]) { Kept k; k.albedo = half4(v.colour); k.depth = v.at.x / 512; k.way = v.at.xy / 256; k.count = 1; k.light = 0; return { k }; }
// over what is there, draw after draw
fragment KeptOut lamp(V v [[stage_in]], Kept k [[imageblock_data]])
{
	k.light = k.light * 0.75 + v.colour.rgb * (0.25 + k.way.x * 0.25);
	k.count += 1;
	return { k };
}
struct Shown { float4 c [[color(0)]]; };
fragment Shown show(V v [[stage_in]], Kept k [[imageblock_data]]) { return { float4(float3(half4(k.albedo).rgb) * k.light + float3(0, 0, k.count / 16.0), 1) }; }
// a function of tiles for fragments, and one of threads; both leave the colour's alpha
struct Both { float4 c [[color(0)]]; Kept k [[imageblock_data]]; };
fragment Both lit(float4 at [[position]], float4 was [[color(0)]], Kept k [[imageblock_data]], constant float4 &tone [[buffer(3)]])
{
	Both o; o.c = float4((float3(half4(k.albedo).rgb) * k.light + was.rgb * 0.25) * tone.rgb, was.a); k.count = 5; k.light = k.light.bgr; o.k = k; return o;
}
struct Colour { float4 c [[color(0)]]; };
kernel void litkernel(imageblock<Kept> b, imageblock<Colour, imageblock_layout_implicit> c, ushort2 at [[thread_position_in_threadgroup]], constant float4 &tone [[buffer(3)]])
{
	threadgroup_imageblock Kept *k = b.data(at);
	Colour was = c.read(at);
	was.c = float4((float3(half4(k->albedo).rgb) * k->light + was.c.rgb * 0.25) * tone.rgb, was.c.a);
	k->count = 5; k->light = k->light.bgr;
	c.write(was, at);
}

// 52 bytes, nearly all of the 64 that Metal's tiles have for a pixel with its colours: a stack of numbers whose place is chosen while running, some pixels given up, then two members of it by another function that knows no more of them
struct Stack { uint n [[user(n), raster_order_group(0)]]; float at [[user(at), raster_order_group(0)]] [12]; };
struct Pushed { Stack s [[imageblock_data]]; };
fragment Pushed none(V v [[stage_in]]) { Stack s; s.n = 0; for (uint i = 0; i < 12; i++) s.at[i] = i / 32.0; return { s }; }
fragment Pushed push(V v [[stage_in]], Stack s [[imageblock_data]])
{
	if ((uint(v.at.x) + uint(v.at.y)) % 5 == 4) discard_fragment();
	if (s.n < 12) { s.at[s.n] = v.colour.r + v.at.x / 1024; s.n += 1; }
	return { s };
}
struct Number { uint n [[user(n), raster_order_group(0)]]; };
struct NumberOut { Number s [[imageblock_data(Stack)]]; };
fragment NumberOut more(V v [[stage_in]], Number s [[imageblock_data(Stack)]]) { s.n = min(s.n + 1, 12u); return { s }; }
fragment Shown sum(V v [[stage_in]], Stack s [[imageblock_data]]) { float a = 0; for (uint i = 0; i < s.n; i++) a += s.at[i] * (i & 1 ? 0.25 : 0.5); return { float4(a, s.n / 12.0, s.at[11], 1) }; }

// ---- several colours, by an image block without a layout of its own
struct Three { float4 a [[color(0)]], b [[color(1)]], out [[color(3)]]; };
fragment Three three(V v [[stage_in]]) { return { v.colour, float4(v.at.xy / 512, v.colour.r, 1), float4(0.25) }; }
struct Mixed { half4 a [[color(0)]]; float4 b [[color(1)]]; float4 out [[color(3)]]; };
kernel void mixes(imageblock<Mixed, imageblock_layout_implicit> c, ushort2 at [[thread_position_in_threadgroup]])
{
	Mixed m = c.read(at);
	m.out = float4(m.a) * 0.5 + m.b * 0.5;
	m.b = m.b.yxzw;
	c.write(m, at);
}
// only one of them, the rest stays
struct Last { float4 out [[color(3)]]; };
kernel void halves(imageblock<Last, imageblock_layout_implicit> c, ushort2 at [[thread_position_in_threadgroup]]) { Last l = c.read(at); l.out *= 0.5; c.write(l, at); }

// ---- where a thread is, and a fragment
struct Numbers { uint4 n [[color(0)]]; };
kernel void places(imageblock<Numbers, imageblock_layout_implicit> c, uint2 in [[thread_position_in_threadgroup]], uint2 grid [[thread_position_in_grid]], uint2 tile [[threadgroup_position_in_grid]],
		uint2 size [[threads_per_threadgroup]], uint2 tiles [[threadgroups_per_grid]], uint2 all [[threads_per_grid]], uint layer [[render_target_array_index]])
{
	c.write({ uint4(in.x | in.y << 8 | tile.x << 16 | tile.y << 24, grid.x | grid.y << 16, size.x | size.y << 8 | tiles.x << 16 | tiles.y << 24, all.x | all.y << 12 | layer << 24 | c.get_width() << 26) }, ushort2(in));
}
fragment uint4 asked(V v [[stage_in]], ushort2 in [[pixel_position_in_tile]], ushort2 size [[pixels_per_tile]], ushort tile [[tile_index]])
{
	return uint4(in.x | uint(in.y) << 8, size.x | uint(size.y) << 8, tile, 7);
}

// ---- the memory of a tile
struct Lent { atomic_uint count, most; uint each[1024]; };
fragment float4 counts(V v [[stage_in]], ushort2 in [[pixel_position_in_tile]], threadgroup Lent &lent [[threadgroup(1)]])
{
	atomic_fetch_add_explicit(&lent.count, 1, memory_order_relaxed);
	atomic_fetch_max_explicit(&lent.most, uint(v.colour.r * 255), memory_order_relaxed);
	lent.each[in.y * 32 + in.x] = uint(v.at.x) + uint(v.at.y) * 1000;
	return v.colour;
}
kernel void clears(ushort2 at [[thread_position_in_threadgroup]], threadgroup Lent &lent [[threadgroup(1)]])
{
	lent.each[at.y * 32 + at.x] = 0;
	if (at.x + at.y == 0) { atomic_store_explicit(&lent.count, 0, memory_order_relaxed); atomic_store_explicit(&lent.most, 0, memory_order_relaxed); }
}
kernel void tells(imageblock<Colour, imageblock_layout_implicit> c, ushort2 at [[thread_position_in_threadgroup]], threadgroup Lent &lent [[threadgroup(1)]])
{
	const uint n = atomic_load_explicit(&lent.count, memory_order_relaxed), most = atomic_load_explicit(&lent.most, memory_order_relaxed), own = lent.each[at.y * 32 + at.x];
	Colour was = c.read(at);
	was.c = float4(n / 2048.0, most / 255.0, (own % 1000) / 1023.0, was.c.b);
	c.write(was, at);
}
// (the same with data in the tile: Metal wants one layout for all of a pass's functions)
kernel void tellskept(imageblock<Kept> b, imageblock<Colour, imageblock_layout_implicit> c, ushort2 at [[thread_position_in_threadgroup]], threadgroup Lent &lent [[threadgroup(1)]])
{
	const uint n = atomic_load_explicit(&lent.count, memory_order_relaxed), most = atomic_load_explicit(&lent.most, memory_order_relaxed), own = lent.each[at.y * 32 + at.x];
	Colour was = c.read(at);
	was.c = float4(n / 2048.0, most / 255.0, (own % 1000) / 1023.0, was.c.b);
	b.data(at)->count += n & 3;
	c.write(was, at);
}
fragment float4 shares(V v [[stage_in]], ushort2 in [[pixel_position_in_tile]], threadgroup Lent &lent [[threadgroup(1)]]) { return float4(lent.each[in.y * 32 + in.x] / 1000 / 255.0, atomic_load_explicit(&lent.most, memory_order_relaxed) / 255.0, 0, 1); }

// ---- buffers and textures
kernel void leaves(imageblock<Colour, imageblock_layout_implicit> c, uint2 at [[thread_position_in_threadgroup]], uint2 grid [[thread_position_in_grid]], device float4 *to [[buffer(4)]], constant uint &wide [[buffer(5)]])
{ to[grid.y * wide + grid.x] = c.read(ushort2(at)).c.brga; }
fragment float4 takes(V v [[stage_in]], device const float4 *from [[buffer(4)]], constant uint &wide [[buffer(5)]]) { const uint2 p = uint2(v.at.xy); return from[p.y * wide + p.x]; }
kernel void paints(imageblock<Colour, imageblock_layout_implicit> c, uint2 at [[thread_position_in_threadgroup]], uint2 grid [[thread_position_in_grid]], texture2d<float> t [[texture(2)]], sampler s [[sampler(1)]],
		texture2d<float, access::write> to [[texture(5)]])
{
	const float4 was = c.read(ushort2(at)).c, of = t.sample(s, (float2(grid) + 0.5) / 64, level(0));
	to.write(was * 0.5 + of * 0.5, grid);
	c.write({ was * of }, ushort2(at));
}
fragment float4 sees(V v [[stage_in]], texture2d<float> t [[texture(5)]]) { return t.read(uint2(v.at.xy)); }

// ---- what is refused
struct Large { float4 a G, b G, c G, d G, e G; };
struct LargeOut { Large l [[imageblock_data]]; };
fragment LargeOut large(V v [[stage_in]]) { Large l; l.a = l.b = l.c = l.d = l.e = v.colour; return { l }; }
fragment float4 inorder(V v [[stage_in]], device float4 *to [[buffer(4), raster_order_group(0)]]) { to[uint(v.at.x)] = to[uint(v.at.x)] * 0.5 + v.colour; return v.colour; }
fragment float4 lentinorder(V v [[stage_in]], ushort2 in [[pixel_position_in_tile]], threadgroup float4 *to [[threadgroup(1), raster_order_group(0)]]) { to[in.x] = to[in.x] * 0.5 + v.colour; return v.colour; }
kernel void neighbour(imageblock<Colour, imageblock_layout_implicit> c, ushort2 at [[thread_position_in_threadgroup]]) { c.write(c.read(ushort2(at.x ^ 1, at.y)), at); }
kernel void waits(imageblock<Colour, imageblock_layout_implicit> c, ushort2 at [[thread_position_in_threadgroup]], threadgroup uint *n [[threadgroup(0)]])
{ if (at.x == 0 && at.y == 0) *n = 1; threadgroup_barrier(mem_flags::mem_threadgroup); c.write({ float4(*n) }, at); }
