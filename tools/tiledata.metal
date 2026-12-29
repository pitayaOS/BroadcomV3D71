// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// tiledata.metal: functions with data of their own in the tile, and functions of tiles, for tools/tiledata.py
#include <metal_stdlib>
using namespace metal;

vertex float4 whole(uint i [[vertex_id]]) { return float4(float2(i & 1, i >> 1) * 4 - 1, 0.5, 1); }

// (Metal wants a raster order group for each member)
#define G [[raster_order_group(0)]]
struct Block { rgba8unorm<half4> albedo G; float depth G; half2 way G; ushort count G; short sign G; float3 light [[raster_order_group(1)]]; };
struct Laid { half4 colour [[color(0)]]; Block b [[imageblock_data]]; };

// The first of a pass: what the tile held is not asked
struct Begun { Block b [[imageblock_data]]; };
fragment Begun begin(float4 at [[position]]) { Block b; b.albedo = half4(0, 0.2h, 0.4h, 1); b.depth = at.x; b.way = half2(at.xy); b.count = 7; b.sign = -7; b.light = float3(at.xy, 1); return { b }; }

// A layer over what is there: every member, and a colour that is blended by the function
fragment Laid layer(float4 at [[position]], half4 was [[color(0)]], Block b [[imageblock_data]], constant float4 &k [[buffer(0)]])
{
	Laid o; o.b = b;
	o.b.albedo = half4(b.albedo) * 0.5h + half4(k) * 0.5h;
	o.b.depth = max(b.depth, at.x * k.x);
	o.b.way = b.way * 0.5h + half2(k.xy);
	o.b.count = b.count + 1; o.b.sign = b.sign - 3; o.b.light = b.light + float3(at.xy, 1);
	o.colour = was * 0.5h + half4(k) * 0.5h;
	return o;
}

// Two members of a structure that is another function's, out of three others and with the rest kept
struct Whole { rgba8unorm<half4> albedo [[user(albedo), raster_order_group(0)]]; float depth [[user(depth), raster_order_group(0)]]; half2 way [[user(way), raster_order_group(0)]]; ushort count [[user(count), raster_order_group(0)]]; short sign [[user(sign), raster_order_group(0)]]; float3 light [[user(light), raster_order_group(0)]]; };
struct Seen { ushort count [[user(count), raster_order_group(0)]]; float3 light [[user(light), raster_order_group(0)]]; };
struct Changed { ushort count [[user(count), raster_order_group(0)]]; float depth [[user(depth), raster_order_group(0)]]; };
struct Part { Changed b [[imageblock_data(Whole)]]; };
fragment Part part(Seen in [[imageblock_data(Whole)]]) { Part o; o.b.count = in.count * 2; o.b.depth = in.light.z; return o; }
// The same two members handed out by a function that takes none: the rest of their sixteen bytes has to stay (part() reads some of them anyhow)
fragment Part only(float4 at [[position]]) { Part o; o.b.count = ushort(at.x) + 9; o.b.depth = at.y * 3; return o; }

// An array in the structure, at a place chosen while running, and a pixel given up
struct Stack { uint n G; float a G [7]; };
struct Pushed { Stack s [[imageblock_data]]; };
fragment Pushed push(float4 at [[position]], Stack s [[imageblock_data]])
{
	if (uint(at.x) % 5 == 4) discard_fragment();
	Pushed o; o.s = s; if (s.n < 7) { o.s.a[s.n] = at.y; o.s.n = s.n + 1; } return o;
}

// Functions of a tile, a thread for each pixel: what the draws left becomes the colour, and the count goes back to 0
struct Colours { half4 c [[color(0)]]; };
kernel void lit(imageblock<Block> b, imageblock<Colours, imageblock_layout_implicit> c, ushort2 at [[thread_position_in_threadgroup]], uint2 all [[thread_position_in_grid]],
		uint2 tile [[threadgroup_position_in_grid]], uint index [[thread_index_in_threadgroup]], constant float4 &k [[buffer(0)]])
{
	threadgroup_imageblock Block *p = b.data(at);
	Colours was = c.read(at);
	was.c = half4(half3(p->light / 64) * half4(p->albedo).rgb + was.c.rgb * half3(k.xyz), (all.x & 1) != 0 ? 1.0h : was.c.a);
	p->count = ushort(tile.x * 1000 + tile.y * 100 + index);
	c.write(was, at);
}
// What a function of a tile and a fragment function are told of the tiles, and what they have in the memory that the pass keeps for each: `asks` counts into it and
// leaves a number for each pixel, and `answers` reads what `asks` left, its own pixel's and its tile's count
struct Told { uint2 in G; uint2 size G; uint tile G; uint3 rest G; };
struct Tolds { Told t [[imageblock_data]]; };
struct Lent { atomic_uint count; uint each[32]; };
fragment Tolds asks(ushort2 in [[pixel_position_in_tile]], ushort2 size [[pixels_per_tile]], ushort tile [[tile_index]], float4 at [[position]], threadgroup Lent &lent [[threadgroup(1)]])
{
	atomic_fetch_add_explicit(&lent.count, 1 + in.x, memory_order_relaxed);
	lent.each[in.y * size.x + in.x] = uint(at.x) * 100 + uint(at.y);
	Tolds o; o.t.in = uint2(in); o.t.size = uint2(size); o.t.tile = tile; o.t.rest = 0; return o;
}
kernel void answers(imageblock<Told> b, uint2 at [[thread_position_in_threadgroup]], uint2 grid [[threads_per_grid]], uint2 groups [[threadgroups_per_grid]], uint layer [[render_target_array_index]],
		uint2 size [[threads_per_threadgroup]], threadgroup Lent &lent [[threadgroup(1)]], threadgroup uint *mine [[threadgroup(3)]])
{
	threadgroup_imageblock Told *t = b.data(ushort2(at));
	const uint i = at.y * size.x + at.x;
	t->rest = uint3(lent.each[i], atomic_load_explicit(&lent.count, memory_order_relaxed), grid.x * 1000000 + grid.y * 10000 + groups.x * 100 + groups.y * 10 + layer);
	mine[i] = i + b.get_width() * 100 + b.get_height() * 10000;
}
// and what is refused: a neighbour, and threads that wait for each other
kernel void neighbour(imageblock<Colours, imageblock_layout_implicit> c, ushort2 at [[thread_position_in_threadgroup]]) { c.write(c.read(ushort2(at.x ^ 1, at.y)), at); }
kernel void together(imageblock<Colours, imageblock_layout_implicit> c, ushort2 at [[thread_position_in_threadgroup]], threadgroup uint *n [[threadgroup(0)]])
{ if (at.x == 0) *n = 1; threadgroup_barrier(mem_flags::mem_threadgroup); c.write({ half4(*n) }, at); }
kernel void own(imageblock<Colours, imageblock_layout_implicit> c, ushort2 at [[thread_position_in_threadgroup]]) { threadgroup atomic_uint n; atomic_fetch_add_explicit(&n, 1, memory_order_relaxed); c.write({ half4(1) }, at); }

// All 64 bytes that there may be, and colours beside them: four hidden targets
struct Full { float4 a G, b G, c G, d G; };
struct Fulls { Full m [[imageblock_data]]; half4 colour [[color(0)]]; };
fragment Fulls full(float4 at [[position]], Full m [[imageblock_data]], half4 was [[color(0)]])
{
	Fulls o; o.m.a = m.a + float4(at.xy, 1, 2); o.m.b = m.b + m.a; o.m.c = m.c + m.b + 0.5; o.m.d = m.d + m.c * 2; o.colour = was; return o;
}
// Data that lie over the colours: refused until they do so here too
struct Over { rgba8unorm<half4> a G; };
struct Overs { Over m [[imageblock_data, alias_implicit_imageblock]]; };
fragment Overs over(float4 at [[position]]) { Overs o; o.m.a = half4(at) / 64; return o; }
