// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// meshes.metal: the functions of tools/meshes.m. Corners lie on whole pixels, and an edge that is not along an axis goes over an even number of pixels one way and an odd number the
// other way: so it meets the middle of no pixel, and two GPUs have the same pixels on each side of it.
#include <metal_stdlib>
using namespace metal;

constant float2 kSize = float2(160, 120);
static float4 put(float2 pixel, float depth = 0.5f) { return float4(pixel.x / kSize.x * 2 - 1, 1 - pixel.y / kSize.y * 2, depth, 1); }
static uint next(thread uint &seed) { seed = seed * 1664525 + 1013904223; return seed >> 11; }
static float3 tone(uint n) { return float3((n * 37 + 40) % 200, (n * 91 + 90) % 210, (n * 53 + 10) % 230) / 255; }

struct Corner { float4 position [[position]]; float2 uv; };
struct Lone { float4 position [[position]]; };
struct Side { float3 tint [[flat]]; uint number [[flat]]; };
struct Seen { float4 position [[position]]; float2 uv; float3 tint [[flat]]; uint number [[flat]]; };

// ---- a sheet of cells: each object threadgroup has a row, and asks for as many meshes as it likes
struct Row { float2 at; uint seed, count; };
struct Asked { uint rows, most, kind; float height; };

[[object, max_total_threadgroups_per_mesh_grid(32)]]
void o_rows(object_data Row &row [[payload]], mesh_grid_properties grid, uint3 g [[threadgroup_position_in_grid]], constant Asked &asked [[buffer(0)]], const device uint *counts [[buffer(1)]])
{
    row.at = float2(2, 2 + g.x * asked.height);
    row.seed = 77 * g.x + 5;
    row.count = counts[g.x];
    grid.set_threadgroups_per_grid(uint3(counts[g.x], 1, 1));
}
/// The counts behind two addresses, so that only the function can tell where they are
struct Inner { const device uint *counts; };
struct Outer { const device Inner *inner; };
[[object, max_total_threadgroups_per_mesh_grid(32)]]
void o_far(object_data Row &row [[payload]], mesh_grid_properties grid, uint3 g [[threadgroup_position_in_grid]], constant Asked &asked [[buffer(0)]], constant Outer &outer [[buffer(1)]])
{
    row.at = float2(2, 2 + g.x * asked.height);
    row.seed = 77 * g.x + 5;
    row.count = outer.inner->counts[g.x];
    grid.set_threadgroups_per_grid(uint3(row.count, 1, 1));
}
using Fan = metal::mesh<Corner, Side, 16, 12, topology::triangle>;
/// Cells of 14 x 9 beside each other, each cut in two along a slope
static void cells(Fan m, uint i, float2 at, uint count, uint number)
{
    if (i < 2 * count + 2) {
        m.set_vertex(i, {put(at + float2(i / 2 * 14, (i & 1) * 9)), float2(i / 2 * 14, (i & 1) * 9) / 64});
    }
    if (i < 2 * count) {
        const uint first = i & ~1u;
        m.set_index(3 * i, first + ((i & 1) != 0 ? 1 : 0));
        m.set_index(3 * i + 1, first + ((i & 1) != 0 ? 3 : 2));
        m.set_index(3 * i + 2, first + ((i & 1) != 0 ? 2 : 1));
        m.set_primitive(i, {tone(number + i), number + i});
    }
    if (i == 0) {
        m.set_primitive_count(2 * count);
    }
}
[[mesh]] void m_cells(Fan m, const object_data Row &row [[payload]], uint i [[thread_index_in_threadgroup]], uint3 g [[threadgroup_position_in_grid]])
{
    cells(m, i, row.at + float2(g.x * 30, 0), 1 + (g.x + row.seed) % 2, row.seed + 10 * g.x);
}
fragment float4 f_seen(Seen in [[stage_in]]) { return float4(in.tint * 0.75f + float3(in.uv, 0) * 0.25f, 1); }
fragment float4 f_half(Seen in [[stage_in]]) { return float4(in.tint * 0.5f, 0.5f); }
fragment float4 f_number(Seen in [[stage_in]], uint number [[primitive_id]]) { return float4(in.number % 200, 100, 50, 255) / 255; }

// ---- without an object function, with bytes, a buffer, a texture and a sampler, and threads that share memory
[[mesh]] void m_alone(Fan m, uint i [[thread_index_in_threadgroup]], uint3 g [[threadgroup_position_in_grid]], uint3 groups [[threadgroups_per_grid]], uint3 p [[thread_position_in_grid]],
                      constant float4 &at [[buffer(0)]], const device float2 *moves [[buffer(3)]], texture2d<float> map [[texture(1)]], sampler look [[sampler(2)]])
{
    threadgroup uint seen[16];
    seen[i] = p.x + 100 * p.y;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    const float4 texel = map.sample(look, (float2(g.xy) + 0.5f) / float2(groups.xy), level(0));
    const uint count = uint(texel.x * 255 + 0.5f) % 6;
    cells(m, i, at.xy + float2(g.xy) * at.zw + moves[g.x + g.y * groups.x], count, seen[(i + 1) % 16] % 7);
}

// ---- points and lines
struct Dot { float4 position [[position]]; float size [[point_size]]; float3 colour; };
struct Stroke { float4 position [[position]]; float3 colour; };
struct Drawn { float4 position [[position]]; float3 colour; };
[[mesh]] void m_points(metal::mesh<Dot, void, 20, 20, topology::point> m, uint i [[thread_index_in_threadgroup]], uint3 g [[threadgroup_position_in_grid]], constant uint &least [[buffer(0)]])
{
    m.set_vertex(i, {put(float2(5 + 7 * i, 6 + 12 * g.x + (i & 3))), float(1 + 2 * (i % 4)), tone(i + 20 * g.x)});
    m.set_index(i, 19 - i);
    if (i == 0) { m.set_primitive_count(least + 3 * g.x); }
}
[[mesh]] void m_lines(metal::mesh<Stroke, Side, 12, 6, topology::line> m, uint i [[thread_index_in_threadgroup]], uint3 g [[threadgroup_position_in_grid]])
{
    m.set_vertex(i, {put(float2(6.5f + 100 * (i & 1), 5.5f + 9 * (i / 2) + 55 * g.x)), tone(i / 2 + 6 * g.x)});
    m.set_index(i, i);
    if (i < 6) { m.set_primitive(i, {tone(i + 3), i}); }
    if (i == 0) { m.set_primitive_count(6 - g.x); }
}
fragment float4 f_drawn(Drawn in [[stage_in]]) { return float4(in.colour, 1); }

// ---- culled primitives, windings, layers and viewports
struct Told { float3 tint [[flat]]; bool gone [[primitive_culled]]; uint layer [[render_target_array_index]]; uint port [[viewport_array_index]]; uint number [[primitive_id]]; };
[[mesh]] void m_told(metal::mesh<Lone, Told, 24, 16, topology::triangle> m, uint i [[thread_index_in_threadgroup]], uint3 g [[threadgroup_position_in_grid]], constant uint4 &how [[buffer(0)]])
{
    if (i < 24) {
        const uint n = i / 3, c = i % 3;
        const float2 at = float2(4 + 38 * (n % 4), 6 + 55 * (n / 4)), corners[3] = {{0, 0}, {30, 0}, {0, 45}};
        m.set_vertex(i, {put(at + corners[(n & 1) != 0 && c != 0 ? 3 - c : c] + 2 * float2(g.x, g.x), 0.25f + 0.0625f * g.x)});
        m.set_index(i, i);
    }
    if (i < 8) {
        m.set_primitive(i, {tone(i + 8 * g.x), (how.x >> i & 1) != 0, (i + g.x) % how.y, (i / 2 + g.x) % how.z, 1000 + i + 8 * g.x});
    }
    if (i == 0) { m.set_primitive_count(8); }
}
struct Known { float4 position [[position]]; float3 tint [[flat]]; };
fragment float4 f_known(Known in [[stage_in]], uint number [[primitive_id]], uint layer [[render_target_array_index]], uint port [[viewport_array_index]], bool front [[front_facing]])
{
    return float4(in.tint.xy, (float((number * 11) % 100) + 50 * layer + 25 * port + (front ? 5 : 0)) / 255, 1);
}
fragment float4 f_corners(Corner in [[stage_in]], float3 at [[barycentric_coord]]) { return float4(at, 1); }

// ---- writing into memory, with a mesh and without one
struct Handed { uint row; uint many[255]; };
[[object, max_total_threadgroups_per_mesh_grid(8)]]
void o_writes(object_data Handed &h [[payload]], mesh_grid_properties grid, uint i [[thread_index_in_threadgroup]], uint3 p [[thread_position_in_grid]], uint3 g [[threadgroup_position_in_grid]],
              uint3 per [[threads_per_threadgroup]], uint3 all [[threads_per_grid]], device atomic_uint *sums [[buffer(4)]], device uint *seen [[buffer(5)]], threadgroup atomic_uint &shared [[threadgroup(1)]])
{
    if (i == 0) { atomic_store_explicit(&shared, 0, memory_order_relaxed); h.row = g.x + 10 * g.y; }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    atomic_fetch_add_explicit(&shared, i + 1, memory_order_relaxed);
    h.many[i] = 1000 * g.x + i;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    atomic_fetch_add_explicit(&sums[0], 1, memory_order_relaxed);
    seen[p.x + p.y * all.x] = i + 100 * atomic_load_explicit(&shared, memory_order_relaxed) + 1000000 * per.x;
    if (i == 0) { grid.set_threadgroups_per_grid(uint3(1 + g.x % 3, 2, 1)); }
}
[[mesh]] void m_writes(const object_data Handed &h [[payload]], uint i [[thread_index_in_threadgroup]], uint3 g [[threadgroup_position_in_grid]], uint3 groups [[threadgroups_per_grid]],
                       device atomic_uint *sums [[buffer(4)]], device uint *seen [[buffer(6)]])
{
    atomic_fetch_add_explicit(&sums[1], h.many[i], memory_order_relaxed);
    if (i == 0) { seen[(h.row % 10) * 8 + g.x * 2 + g.y + 64 * (h.row / 10)] = h.row + 100 * groups.x + 1000 * groups.y; }
}
[[mesh]] void m_both(Fan m, uint i [[thread_index_in_threadgroup]], uint3 g [[threadgroup_position_in_grid]], device atomic_uint *sums [[buffer(4)]], texture2d<float, access::write> into [[texture(0)]])
{
    cells(m, i, float2(4 + 30 * g.x, 60), 2, 5 * g.x);
    atomic_fetch_add_explicit(&sums[g.x], i, memory_order_relaxed);
    if (i < 16) { into.write(float4(tone(i + 16 * g.x), 1), uint2(i, g.x)); }
}

// ---- 16384 bytes handed over
struct Heavy { float4 all[1024]; };
[[object, max_total_threadgroups_per_mesh_grid(4)]]
void o_heavy(object_data Heavy &h [[payload]], mesh_grid_properties grid, uint i [[thread_index_in_threadgroup]], uint3 g [[threadgroup_position_in_grid]])
{
    for (uint k = 0; k < 16; k++) { h.all[16 * i + k] = float4(i, k, g.x, 1); }
    if (i == 0) { grid.set_threadgroups_per_grid(uint3(4, 1, 1)); }
}
[[mesh]] void m_heavy(Fan m, const object_data Heavy &h [[payload]], uint i [[thread_index_in_threadgroup]], uint3 g [[threadgroup_position_in_grid]])
{
    float4 sum = 0;
    for (uint k = g.x; k < 1024; k += 41) { sum += h.all[k]; }
    cells(m, i, float2(4 + 36 * g.x, 10 + 30 * h.all[0].z), 2, uint(sum.x + sum.y) + uint(sum.w));
}

// ---- threadgroups of more threads than the GPU has at once
struct Wide { uint sum; uint all[700]; };
[[object, max_total_threadgroups_per_mesh_grid(2), max_total_threads_per_threadgroup(700)]]
void o_wide(object_data Wide &w [[payload]], mesh_grid_properties grid, uint i [[thread_index_in_threadgroup]], uint3 g [[threadgroup_position_in_grid]], threadgroup atomic_uint &sum [[threadgroup(0)]])
{
    if (i == 0) { atomic_store_explicit(&sum, 0, memory_order_relaxed); }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    atomic_fetch_add_explicit(&sum, i, memory_order_relaxed);
    w.all[i] = i * 3 + g.x;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (i == 699) { w.sum = atomic_load_explicit(&sum, memory_order_relaxed); grid.set_threadgroups_per_grid(uint3(2, 1, 1)); }
}
[[mesh, max_total_threads_per_threadgroup(512)]]
void m_wide(metal::mesh<Corner, Side, 256, 254, topology::triangle> m, const object_data Wide &w [[payload]], uint i [[thread_index_in_threadgroup]], uint3 g [[threadgroup_position_in_grid]],
            device atomic_uint *sums [[buffer(4)]])
{
    atomic_fetch_add_explicit(&sums[g.x], w.all[i] + w.sum % 1000, memory_order_relaxed);
    if (i >= 256) {
        const uint k = i - 256;
        if (k < 254) {
            m.set_index(3 * k, k); m.set_index(3 * k + 1, (k & 1) != 0 ? k + 2 : k + 1); m.set_index(3 * k + 2, (k & 1) != 0 ? k + 1 : k + 2);
            m.set_primitive(k, {tone(w.all[k] + 40 * g.x), k});
        }
        if (k == 0) { m.set_primitive_count((w.all[1] % 3 + 1) * 70); }
        return;
    }
    m.set_vertex(i, {put(float2(3 + i / 2, 4 + 55 * g.x + 40 * (i & 1))), float2(i, 2) / 256});
}

// ---- as many vertices and primitives as there can be: a disc of 254 slivers
[[mesh]] void m_most(metal::mesh<Corner, Side, 256, 512, topology::triangle> m, uint i [[thread_index_in_threadgroup]], uint3 g [[threadgroup_position_in_grid]])
{
    for (uint k = i; k < 256; k += 32) { m.set_vertex(k, {put(float2(k / 2 % 32 * 4 + 6 + 2 * g.x, 5 + 11 * (k / 64) * 2 + (k & 1) * 11)), float2(k, g.x) / 256}); }
    for (uint k = i; k < 512; k += 32) {
        const uint cell = k / 2 % 124, row = cell / 31, at = 64 * row + 2 * (cell % 31);
        m.set_index(3 * k, at + (k & 1));
        m.set_index(3 * k + 1, at + ((k & 1) != 0 ? 3 : 2));
        m.set_index(3 * k + 2, at + ((k & 1) != 0 ? 2 : 1));
        m.set_primitive(k, {tone(k + 3 * g.x), k});
    }
    if (i == 0) { m.set_primitive_count(512); }
}

// ---- at random: a number says it all
struct Lots { uint seed, meshes; float2 at[24]; };
[[object, max_total_threadgroups_per_mesh_grid(64)]]
void o_random(object_data Lots &lots [[payload]], mesh_grid_properties grid, uint i [[thread_index_in_threadgroup]], uint3 g [[threadgroup_position_in_grid]], constant uint &seed [[buffer(0)]])
{
    uint s = seed + 7919 * (g.x + 16 * g.y) + 104729 * i;
    next(s);
    for (uint k = i; k < 24; k += 4) { lots.at[k] = float2(next(s) % 130, next(s) % 100); }
    if (i == 0) {
        uint n = seed * 31 + 1009 * (g.x + 16 * g.y);
        next(n);
        lots.seed = next(n);
        lots.meshes = next(n) % 7;
        grid.set_threadgroups_per_grid(uint3(lots.meshes, 1 + next(n) % 4, 1));
    }
}
[[mesh]] void m_random(metal::mesh<Corner, Side, 40, 38, topology::triangle> m, const object_data Lots &lots [[payload]], uint i [[thread_index_in_threadgroup]], uint3 g [[threadgroup_position_in_grid]])
{
    uint n = lots.seed + 6007 * (g.x + 8 * g.y);
    next(n);
    const uint along = next(n) % 5, down = next(n) % 3, count = 2 * along * down;
    const float2 at = lots.at[(g.x + 7 * g.y) % 24], step = float2(2 * (1 + next(n) % 6), 1 + 2 * (next(n) % 6));
    const float depth = float(next(n) % 1000) / 1000;
    for (uint k = i; k < (along + 1) * (down + 1); k += 10) {
        const float2 cell = float2(k % (along + 1), k / (along + 1));
        m.set_vertex(k, {put(at + cell * step, depth), cell / 8});
    }
    for (uint k = i; k < count; k += 10) {
        const uint cell = k / 2, a = cell / max(along, 1u) * (along + 1) + cell % max(along, 1u), b = a + along + 1;
        m.set_index(3 * k, (k & 1) != 0 ? b : a);
        m.set_index(3 * k + 1, (k & 1) != 0 ? b + 1 : a + 1);
        m.set_index(3 * k + 2, (k & 1) != 0 ? a + 1 : b);
        m.set_primitive(k, {tone(n / 3 % 997 + k), k});
    }
    if (i == 0) { m.set_primitive_count(count); }
}

// ---- what is cut off by the function's own planes, addresses in memory, linked functions, and a picture that a pass before drew
struct Clipped { float4 position [[position]]; float2 uv; float planes [[clip_distance]] [2]; };
[[mesh]] void m_clips(metal::mesh<Clipped, Side, 4, 2, topology::triangle> m, uint i [[thread_index_in_threadgroup]], uint3 g [[threadgroup_position_in_grid]])
{
    const float2 at = float2((i & 1) * 40, (i >> 1) * 31);
    m.set_vertex(i, {put(at + float2(6 + 45 * g.x, 8 + 6 * g.x)), at / 64, {at.x - 9 - 4 * g.x, 27 - at.y}});
    if (i < 2) { m.set_index(3 * i, i); m.set_index(3 * i + 1, 2); m.set_index(3 * i + 2, 1 + 2 * i); m.set_primitive(i, {tone(i + 5 * g.x), i}); }
    if (i == 0) { m.set_primitive_count(2); }
}
struct Named { const device float4 *places; device uint *into; texture2d<float> picture; };
[[visible]] float2 linked_move(float2 at, uint n);
struct Told2 { float2 at; uint seed; const device float4 *places; };
[[object, max_total_threadgroups_per_mesh_grid(4)]]
void o_named(object_data Told2 &t [[payload]], mesh_grid_properties grid, uint3 g [[threadgroup_position_in_grid]], constant Named &named [[buffer(2)]])
{
    t.at = linked_move(named.places[g.x].xy, g.x);
    t.seed = named.picture.read(uint2(4 * g.x, 2)).x * 255;
    t.places = named.places;
    named.into[g.x] = 100 + t.seed;
    grid.set_threadgroups_per_grid(uint3(2, 1, 1));
}
[[mesh]] void m_named(Fan m, const object_data Told2 &t [[payload]], uint i [[thread_index_in_threadgroup]], uint3 g [[threadgroup_position_in_grid]], constant Named &named [[buffer(2)]],
                      texture2d<float> drawn [[texture(4)]])
{
    const uint red = drawn.read(uint2(5 + g.x * 80, 60)).x * 255;
    cells(m, i, linked_move(t.at + t.places[4].xy * g.x, 1), 1 + g.x, t.seed + red);
    if (i == 0) { named.into[8 + 4 * g.x + t.seed % 4] = red; }
}

// ---- what is refused, or ends with an error (ours alone; no GPU is asked)
struct Little { uint n; };
[[object, max_total_threadgroups_per_mesh_grid(4)]]
void o_asks(object_data Little &t [[payload]], mesh_grid_properties grid, constant uint3 &groups [[buffer(0)]]) { t.n = groups.x; grid.set_threadgroups_per_grid(groups); }
[[mesh]] void m_asked(Fan m, const object_data Little &t [[payload]], uint i [[thread_index_in_threadgroup]]) { cells(m, i, float2(4, 4), 2, t.n); }
struct Marked { float4 colour [[color(0)]]; uint stencil [[stencil]]; };
fragment Marked f_marks(Seen in [[stage_in]]) { return {float4(in.tint, 1), in.number}; }

// ---- the rest of a pass
struct Plain { float4 position [[position]]; float3 colour; };
vertex Plain v_rect(uint id [[vertex_id]], constant float4 &r [[buffer(0)]], constant float4 &c [[buffer(1)]])
{
    return {put(float2((id & 1) != 0 ? r.z : r.x, (id & 2) != 0 ? r.w : r.y), c.w), c.xyz};
}
fragment float4 f_plain(Plain in [[stage_in]]) { return float4(in.colour, 1); }
fragment float4 f_counts(Plain in [[stage_in]], device uint *counts [[buffer(0)]])
{
    if (all(uint2(in.position.xy) == uint2(3, 3))) { counts[0] = 3; counts[1] = 1; counts[2] = 5; }
    return float4(in.colour, 1);
}
kernel void k_counts(device uint *counts [[buffer(0)]], uint i [[thread_position_in_grid]]) { counts[i] = i == 1 ? 4 : i % 4; }
kernel void k_grid(device uint *grid [[buffer(0)]]) { grid[0] = 6; grid[1] = 1; grid[2] = 1; }
