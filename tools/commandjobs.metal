// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// The functions of tools/commandjobs.c: some that write lists of commands, and some that call by tables of functions
#include <metal_stdlib>
#include <metal_logging>
using namespace metal;

struct Lists { command_buffer draws [[id(0)]]; device float4 *more [[id(1)]]; };
kernel void trial_draws(device Lists &lists [[buffer(0)]], device float4 *v [[buffer(1)]], constant uint2 *sizes [[buffer(2)]], device ushort *indices [[buffer(3)]],
                        uint i [[thread_position_in_grid]])
{
    render_command c(lists.draws, i); // (there are fewer commands than threads: what is too much must reach nothing)
    if (sizes[i].x == 0) {
        c.reset();
        return;
    }
    c.set_vertex_buffer(v + 4 * i, 0);
    c.set_fragment_buffer(lists.more + i, 2);
    c.set_fragment_buffer(lists.more, 3 + i); // no such place
    if (sizes[i].y == 0) {
        c.draw_primitives(primitive_type::triangle, 1u, sizes[i].x, 2u, i);
    } else {
        c.draw_indexed_primitives(primitive_type::triangle_strip, sizes[i].x, indices + 3, 1u, -2, i);
    }
}

// lists out of an array, chosen while running, by a function of its own; a second draw in the place of the first; a copy within one list
struct Several { array<command_buffer, 2> lists; };
static __attribute__((noinline)) void one(render_command c, device float4 *v, uint i)
{
    c.reset();
    c.draw_indexed_primitives(primitive_type::line, 6u, (device uint *)v, 1u, 0, 0u);
    c.set_vertex_buffer(v, i & 1);
    c.draw_primitives(primitive_type::point, i, 7u, 3u, 2u);
}
kernel void trial_several(constant Several &s [[buffer(0)]], device float4 *v [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    render_command c(s.lists[i & 1], i / 2);
    one(c, v + i, i);
    render_command(s.lists[i & 1], i / 2 + 20).copy_command(c);
}

struct States { command_buffer draws; render_pipeline_state pipeline; depth_stencil_state tests; command_buffer others; };
kernel void trial_states(constant States &s [[buffer(0)]], device float4 *v [[buffer(1)]], constant uint *indices [[buffer(2)]], uint i [[thread_position_in_grid]])
{
    render_command c(s.draws, i);
    c.reset();
    c.set_render_pipeline_state(s.pipeline);
    c.set_depth_stencil_state(s.tests);
    c.set_vertex_buffer(v + i, 32, 1);
    c.set_barrier();
    if (i & 1) {
        c.clear_barrier();
    }
    c.set_cull_mode(cull_mode::back);
    c.set_front_facing_winding(winding::counterclockwise);
    c.set_triangle_fill_mode(triangle_fill_mode::lines);
    c.set_depth_clip_mode(depth_clip_mode::clamp);
    c.set_depth_bias(1.5f, float(i), 3.5f);
    c.draw_indexed_primitives(primitive_type::line, i + 5, indices, 1u, 7, 9);
    render_command(s.others, s.others.size() - 1 - i).copy_command(c);
}

struct Dispatches { command_buffer list; compute_pipeline_state pipeline; };
kernel void trial_dispatches(device Dispatches &d [[buffer(0)]], device uint *a [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    compute_command c(d.list, i);
    c.reset();
    c.set_compute_pipeline_state(d.pipeline);
    c.set_kernel_buffer(a + i, 1);
    c.set_threadgroup_memory_length(64 + 16 * i, 1);
    c.set_threadgroup_memory_length(1, 2 + i); // no such place
    c.set_imageblock_size(ushort2(4, 8));
    c.set_stage_in_region(uint3(1, 2, 3), uint3(4, 5, i));
    c.set_barrier();
    if (i % 3 == 0) {
        c.concurrent_dispatch_threadgroups(uint3(1, 2, i), uint3(4, 5, 6));
    } else {
        c.concurrent_dispatch_threads(uint3(i, 70, 1), uint3(8, 1, 1));
    }
}

using F = float(float, device float *);
struct Pair { float3 a; uint b; };
using G = Pair(uint);

using H = void(uint, device uint *);
[[visible]] float twice(float x, device float *o) { return 2 * x; }
[[visible]] float square(float x, device float *o) { o[64 + uint(x)] = x; return x * x; }
[[visible]] float loops(float x, device float *o) { float s = 0; for (uint k = 0; k < uint(x); k++) { s += o[128 + k]; } return s; }
[[visible]] Pair pair_a(uint x) { return {float3(x, x + 1, x + 2), x}; }
[[visible]] Pair pair_b(uint x) { return {float3(0.5f), x * 3}; }
[[visible]] void writes(uint i, device uint *o) { o[i] = 1000 + i; }
// a function that calls itself by a table: translated in the place of each call it would never end
struct Self;
using R = float(float, constant Self &);
struct Self { visible_function_table<R> t; };
[[visible]] float again(float x, constant Self &self) { return x < 2 ? 1 : x * self.t[0](x - 1, self); }
kernel void trial_again(device float *a [[buffer(0)]], constant Self &self [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    a[i] = self.t[0](a[i], self);
}
// 22 places that call, and three functions for each
#define CALL(k) x += t[which[k]](x, a);
#define CALLS(k) CALL(k) CALL(k + 1) CALL(k + 2) CALL(k + 3) CALL(k + 4) CALL(k + 5) CALL(k + 6)
kernel void trial_many(device float *a [[buffer(0)]], visible_function_table<F> t [[buffer(1)]], constant uint *which [[buffer(5)]], uint i [[thread_position_in_grid]])
{
    float x = a[i];
    CALLS(0) CALLS(7) CALLS(14) CALL(21)
    a[i] = x;
}
struct Tables { visible_function_table<F> t; visible_function_table<G> none; };
kernel void trial_tables(device float *a [[buffer(0)]], visible_function_table<F> t [[buffer(1)]], constant Tables &inside [[buffer(2)]],
                         visible_function_table<G> g [[buffer(3)]], visible_function_table<H> h [[buffer(4)]], constant uint *which [[buffer(5)]], device uint *o [[buffer(6)]],
                         uint i [[thread_position_in_grid]])
{
    a[i] = t[which[i]](float(i), a);
    F *f = inside.t[which[i]]; // the other way round, with a place of nothing and one past the end
    a[i + 256] = f != nullptr ? f(float(i), a) : -1;
    const Pair p = g[i & 1](i);
    a[i + 320] = p.a.x + p.a.y + p.a.z;
    o[i + 64] = p.b;
    h[0](i, o);
    o[i + 128] = t.size() * 16 + is_null_visible_function_table(inside.t) * 2 + is_null_visible_function_table(inside.none);
}

// a thread that comes to the trap ends there; where others wait for it later it is refused
kernel void trial_trap(device uint *a [[buffer(0)]], uint i [[thread_position_in_grid]])
{
    a[i] = i + 1;
    if (a[i] % 5 == 3) __builtin_trap();
    a[i + 64] = 2 * i;
}
kernel void trial_trap_waits(device uint *a [[buffer(0)]], threadgroup uint *w [[threadgroup(0)]], uint i [[thread_position_in_grid]], uint l [[thread_index_in_threadgroup]])
{
    w[l] = i;
    if (a[i] % 5 == 3) __builtin_trap();
    threadgroup_barrier(mem_flags::mem_threadgroup);
    a[i] = w[l ^ 1];
}

// (the log has room for fewer lines, and nobody asked for the text of a "debug")
kernel void trial_says(device uint *a [[buffer(0)]], uint i [[thread_position_in_grid]])
{
    if (i % 3 == 0) os_log_default.log("%u: %f, %hd", i, 1.5f * i, short(i));
    else if (i % 3 == 1) os_log_default.log_error("wrong %u: %f, %hd", i, 1.5f * i, short(i));
    else os_log_default.log_debug("%u", i);
    a[i] = i;
}

// more textures than there are numbers for; and not beside one that has the last number
kernel void trial_rows(device uint4 *a [[buffer(0)]], array<texture2d<float>, 40> t [[texture(5)]], uint i [[thread_position_in_grid]])
{
    a[i] = uint4(t[i].get_width(), t[i].get_height(), t[i].get_num_mip_levels(), is_null_texture(t[i]));
}
kernel void trial_rows_beside(device uint4 *a [[buffer(0)]], texture2d<float> last [[texture(31)]], array<texture2d<float>, 40> t [[texture(40)]], uint i [[thread_position_in_grid]])
{
    a[i] = uint4(t[i].get_width(), last.get_width(), 0, 0);
}
