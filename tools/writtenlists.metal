// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// Lists of draws and of dispatches that functions write: tools/writtenlists.m runs them, and compares with the same draws encoded by the program.
// Compiled twice: a function for macOS 13 cannot set the sides, the winding and the tests, which its commands have from the encoder, and names a
// buffer by a call without a stride (air.set_vertex_buffer_render_command with 4 arguments, not 5)
#include <metal_stdlib>
#include <metal_command_buffer>
using namespace metal;
#define OLD (__METAL_VERSION__ < 310)

struct Vertex { float4 at [[position]]; float4 colour; };
struct Place { float2 at; float2 size; float4 colour; };

vertex Vertex plain(uint v [[vertex_id]], uint i [[instance_id]], const device Place *places [[buffer(0)]], const device float2 *moves [[buffer(1)]])
{
    const float2 corner = float2(v & 1, v >> 1 & 1);
    return { float4(places[i].at + moves[0] + corner * places[i].size, 0.5 - 0.1 * places[i].colour.a, 1), places[i].colour };
}
fragment float4 shows(Vertex in [[stage_in]], const device float4 *tint [[buffer(0)]]) { return in.colour * tint[0]; }
fragment float4 stripes(Vertex in [[stage_in]], const device float4 *tint [[buffer(0)]]) { return uint(in.at.x) / 2 % 2 ? in.colour : tint[0]; }

struct Draws {
    command_buffer list;
    command_buffer other;
    array<render_pipeline_state, 2> pipelines;
#if OLD
    ulong tests;                /* the same places for the rest */
#else
    depth_stencil_state tests;
#endif
    const device Place *places;
    const device float2 *moves;
    const device float4 *tints;
    const device ushort *shorts;
    const device uint *words;
};

// Command i as the program's own method encodes draw i: -draws:... in tools/writtenlists.m
static void encode(render_command c, constant Draws &d, uint i)
{
    if (i % 7 == 3) { c.reset(); return; }
    c.set_render_pipeline_state(d.pipelines[i & 1]);
    c.set_vertex_buffer(d.places + i, 0);
    c.set_vertex_buffer(d.moves + i % 3, 1);
    c.set_fragment_buffer(d.tints + i % 5, 0);
#if !OLD
    c.set_cull_mode(i % 4 == 0 ? cull_mode::back : cull_mode::none);
    c.set_front_facing_winding(winding::clockwise);
    c.set_depth_stencil_state(d.tests);
#endif
    switch (i % 3) {
    case 0: c.draw_primitives(primitive_type::triangle_strip, 0, 4, 1 + i % 2, 0); break;
    case 1: c.draw_indexed_primitives(primitive_type::triangle, 6, d.shorts + 6 * (i % 2), 1, 0, 0); break;
    default: c.draw_indexed_primitives(primitive_type::triangle, 6, d.words, 1, 0, 0); break;
    }
}

kernel void writes_draws(constant Draws &d [[buffer(0)]], uint i [[thread_position_in_grid]]) { encode(render_command(d.list, i), d, i); }

// Into the other list, and from there, backwards twice
kernel void writes_beside(constant Draws &d [[buffer(0)]], uint i [[thread_position_in_grid]]) { encode(render_command(d.other, d.other.size() - 1 - i), d, i); }
kernel void copies_draws(constant Draws &d [[buffer(0)]], uint i [[thread_position_in_grid]])
{
    render_command(d.list, i).copy_command(render_command(d.other, d.other.size() - 1 - i));
}
// Every second one goes, and what is written past the end reaches nothing
kernel void thins(constant Draws &d [[buffer(0)]], uint i [[thread_position_in_grid]])
{
    if (i & 1) { render_command(d.list, i).reset(); }
    encode(render_command(d.list, d.list.size() + i), d, i);
}
// The encoder's pipeline and buffers: only what is drawn
kernel void writes_counts(constant Draws &d [[buffer(0)]], uint i [[thread_position_in_grid]])
{
    render_command(d.list, i).draw_primitives(primitive_type::triangle_strip, 0, 4, 1, i);
}
kernel void wrong_buffer(constant Draws &d [[buffer(0)]], uint i [[thread_position_in_grid]])
{
    encode(render_command(d.list, i), d, i);
    if (i == 1) { render_command(d.list, i).set_vertex_buffer(d.moves + (1 << 24), 1); }
}
kernel void no_pipeline(constant Draws &d [[buffer(0)]], uint i [[thread_position_in_grid]])
{
    render_command c(d.list, i);
    if (i == 1) { c.reset(); c.draw_primitives(primitive_type::triangle, 0, 3, 1, 0); } else { encode(c, d, i); }
}

// A pipeline whose attribute has the distance from one vertex to the next that comes with the buffer: with none all vertices have the first. (The buffer is
// not at place 0: a function that takes the place for the distance would be right there.)
struct Coloured { float4 colour [[attribute(0)]]; };
vertex Vertex strided(Coloured in [[stage_in]], uint v [[vertex_id]], uint i [[instance_id]])
{
    return { float4(float2(v & 1, v >> 1 & 1) * 0.8 - float2(i, 0.5), 0.5, 1), in.colour };
}
kernel void writes_strides(constant Draws &d [[buffer(0)]], uint i [[thread_position_in_grid]])
{
    render_command c(d.list, i);
    const device float4 *colours = &d.places[1].colour;
    c.set_render_pipeline_state(d.pipelines[0]);
    c.set_fragment_buffer(d.tints, 0);
#if !OLD
    if (i == 1) { c.set_vertex_buffer(colours, sizeof(Place), 2); } else
#endif
    c.set_vertex_buffer(colours, 2);
    c.draw_primitives(primitive_type::triangle_strip, 0, 4, 1, i);
}

// A vertex function that writes the list, in the pass that runs it
vertex float4 writes_in_pass(uint i [[vertex_id]], constant Draws &d [[buffer(0)]]) { encode(render_command(d.list, i), d, i); return float4(-2, -2, 0, 1); }
fragment float4 nothing() { return 0; }

struct Works { command_buffer list; array<compute_pipeline_state, 2> pipelines; device uint *results; const device uint *numbers; };
kernel void adds(device uint *to [[buffer(0)]], const device uint *numbers [[buffer(1)]], uint i [[thread_position_in_grid]], uint n [[threads_per_threadgroup]])
{
    to[i] += numbers[i] + 100 * n;
}
kernel void sums(device uint *to [[buffer(0)]], const device uint *numbers [[buffer(1)]], threadgroup uint *t [[threadgroup(0)]], uint i [[thread_position_in_grid]],
                 uint l [[thread_position_in_threadgroup]])
{
    t[l] = numbers[i];
    threadgroup_barrier(mem_flags::mem_threadgroup);
    to[i] = 3 * to[i] + t[l ^ 1];
}
kernel void writes_dispatches(constant Works &w [[buffer(0)]], uint i [[thread_position_in_grid]])
{
    compute_command c(w.list, i);
    if (i % 5 == 4) { c.reset(); return; }
    c.set_compute_pipeline_state(w.pipelines[i & 1]);
    c.set_kernel_buffer(w.results + 64 * (i / 2), 0);
    c.set_kernel_buffer(w.numbers + i, 1);
    if (i & 1) { c.set_threadgroup_memory_length(64, 0); }
    if (i & 1) { c.set_barrier(); c.concurrent_dispatch_threadgroups(uint3(4, 1, 1), uint3(16, 1, 1)); }
    else { c.concurrent_dispatch_threads(uint3(50 + i, 1, 1), uint3(8, 1, 1)); }
}
