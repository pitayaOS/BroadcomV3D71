// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// meshjobs.metal: an object function, a mesh function and a fragment function for tools/meshjobs.c, which works the same numbers out in C
#include <metal_stdlib>
using namespace metal;
struct Payload { float4 where[4]; uint seed; };
struct Longer { float4 where[4]; uint seed; float4 more[2]; };   // what the object function writes: the mesh function names only the beginning of it
struct Corner { float4 position [[position]]; float2 uv; float4 colour; float clip [[clip_distance]] [2]; };
struct Whole { uint id [[flat]]; float3 tint; bool culled [[primitive_culled]]; uint number [[primitive_id]]; uint layer [[render_target_array_index]]; };
using Mesh = metal::mesh<Corner, Whole, 8, 6, topology::triangle>;

[[object, max_total_threadgroups_per_mesh_grid(4)]]
void trial_object(object_data Longer &p [[payload]], mesh_grid_properties grid, uint i [[thread_index_in_threadgroup]], uint o [[threadgroup_position_in_grid]], constant float4 *in [[buffer(0)]])
{
    p.where[i & 3] = in[(i & 3) + 4 * o];
    p.more[i & 1] = float4(i & 1, o, 0.25f, -1);
    if (i == 0) { p.seed = 100 * o + 7; grid.set_threadgroups_per_grid(uint3(o, 2, 1)); }
}

[[mesh]]
void trial_mesh(Mesh m, const object_data Payload &p [[payload]], uint i [[thread_index_in_threadgroup]], uint3 group [[threadgroup_position_in_grid]],
                uint3 groups [[threadgroups_per_grid]], uint3 thread_ [[thread_position_in_grid]], constant float &scale [[buffer(1)]])
{
    Corner v;
    v.position = p.where[i & 3] * scale + float4(group.x, group.y, 0, 0);
    v.uv = float2(i + 0.5f, p.seed + 10 * group.x + group.y);
    v.colour = float4(i, groups.x, groups.y, thread_.x) + 0.125f;
    v.clip[0] = i + 0.75f; v.clip[1] = -(i + 0.75f);
    m.set_vertex(i, v);
    if (i < 6) {
        Whole w; w.id = 1000 * p.seed + i; w.tint = float3(i, 2 * i, 3 * i) + 0.3125f; w.culled = i == 2; w.number = 500000 + 10 * p.seed + i + 100 * group.x; w.layer = group.y;
        m.set_primitive(i, w);
        const uchar step = group.y + 1;
        if (i == 0) m.set_indices(0, uchar4(0, step, 2 * step, 1));
        else if (i == 1) m.set_indices(4, uchar2(1 + step, 1 + 2 * step));
        else for (uint k = 0; k < 3; k++) m.set_index(3 * i + k, (i + k * step) & 7);
    }
    if (i == 7) m.set_primitive_count(3 + group.x + group.y);
}

struct In { float2 uv; float4 colour; uint id [[flat]]; float3 tint; };
fragment float4 trial_fragment(In in [[stage_in]], uint number [[primitive_id]], uint layer [[render_target_array_index]])
{
    return in.colour + float4(in.tint, in.id) + float4(in.uv, number, layer);
}

// a mesh function without a mesh: nothing is drawn, and what it writes into buffers counts (Metal's specification, 5.1.8)
[[mesh]]
void trial_none(const object_data Payload &p [[payload]], uint i [[thread_index_in_threadgroup]], uint3 group [[threadgroup_position_in_grid]], device uint *out [[buffer(2)]], device atomic_uint &sum [[buffer(3)]],
                uint view [[amplification_id]], uint views [[amplification_count]])
{
    if (i == 0) out[2 * (p.seed / 100) + group.x + 8 * group.y] = p.seed + group.x + 1000 * view + 10000 * views;
    atomic_fetch_add_explicit(&sum, i + 1, memory_order_relaxed);
}

// an address that comes with the payload: the plug-in cannot know where this writes, and has to be told so (nothing is run)
struct Pointing { device uint *to; };
[[mesh]]
void trial_points(const object_data Pointing &p [[payload]], constant Pointing &named [[buffer(0)]], uint i [[thread_index_in_threadgroup]], uint3 group [[threadgroup_position_in_grid]])
{
    device uint *to = group.x == 1 ? p.to : named.to;
    to[i] = i;
}
