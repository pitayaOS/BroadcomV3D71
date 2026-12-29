// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// scenes.metal: the functions of tools/scenes.m, which draws small scenes with the features of a render pass, once with this
// Mac's GPU for the picture to compare with, once with the plug-in for the jobs that tools/gpu-linux.py runs on a Pi.
// tools/build-plugin.sh makes build/scenes.metallib of it.
#include <metal_stdlib>
using namespace metal;

struct Vertex {
    float3 position [[attribute(0)]];
    float4 colour [[attribute(1)]];
};

struct Varyings {
    float4 position [[position]];
    float4 colour;
};

vertex Varyings scene_vertex(Vertex in [[stage_in]])
{
    Varyings out;
    out.position = float4(in.position, 1);
    out.colour = in.colour;
    return out;
}

// One colour
fragment float4 scene_colour(Varyings in [[stage_in]])
{
    return in.colour;
}

// The same as integers of 8 bits, without a sign and with one
fragment uint4 scene_bits(Varyings in [[stage_in]])
{
    return uint4(round(in.colour * 255));
}

fragment int4 scene_signed_bits(Varyings in [[stage_in]])
{
    return int4(round(in.colour * 255)) - 128;
}

// The colour of one vertex of each primitive
struct Flat {
    float4 position [[position]];
    float4 colour [[flat]];
};

vertex Flat scene_flat_vertex(Vertex in [[stage_in]])
{
    return {float4(in.position, 1), in.colour};
}

fragment float4 scene_flat(Flat in [[stage_in]])
{
    return in.colour;
}

// Two colours, the second with the first turned round
struct Pair {
    float4 first [[color(0)]];
    float4 second [[color(1)]];
};

fragment Pair scene_pair(Varyings in [[stage_in]])
{
    return {in.colour, in.colour.wzyx};
}

// Pointers that are chosen while the program runs: the buffer goes by the vertex, and by the pixel
vertex Varyings scene_chooses_vertex(uint id [[vertex_id]], constant float4 *a [[buffer(1)]], constant float4 *b [[buffer(2)]])
{
    constant float4 *from = (id & 1) != 0 ? a : b;
    Varyings out;
    out.position = float4(from[id].xy, 0.5f, 1);
    out.colour = from[id];
    return out;
}
fragment float4 scene_chooses(Varyings in [[stage_in]], constant float4 *a [[buffer(0)]], constant float4 *b [[buffer(1)]],
                              device const float4 *c [[buffer(2)]], device const float4 *d [[buffer(3)]])
{
    const uint x = (uint)in.position.x, y = (uint)in.position.y;
    constant float4 *from = ((x / 5) & 1) != 0 ? a : b;
    device const float4 *more = ((y / 3) & 1) != 0 ? c + 1 : d;
    return from[(x + y) % 4] * 0.5f + more[(x ^ y) % 3] * 0.25f + in.colour * 0.1f;
}

// One sampler for textures of 8, 16 and 32 bits a channel, and for a depth
fragment float4 scene_one_sampler(Varyings in [[stage_in]], texture2d<float> bytes [[texture(0)]], texture2d<float> floats [[texture(1)]],
                                  depth2d<float> depths [[texture(2)]], texture2d<uint> numbers [[texture(3)]])
{
    constexpr sampler s(filter::nearest, address::repeat);
    const float2 at = in.position.xy / 64;
    return float4(bytes.sample(s, at).x, floats.sample(s, at).y, depths.sample(s, at), float(numbers.sample(s, at).x));
}

// Two colour attachments: the colour, and its channels turned by one
struct Two {
    float4 first [[color(0)]];
    float4 second [[color(1)]];
};

fragment Two scene_two(Varyings in [[stage_in]])
{
    Two out;
    out.first = in.colour;
    out.second = float4(in.colour.g, in.colour.b, in.colour.r, in.colour.a);
    return out;
}

// Four colour attachments, each with one channel of the colour as grey
struct Four {
    float4 a [[color(0)]];
    float4 b [[color(1)]];
    float4 c [[color(2)]];
    float4 d [[color(3)]];
};

fragment Four scene_four(Varyings in [[stage_in]])
{
    Four out;
    out.a = float4(in.colour.rrr, 1);
    out.b = float4(in.colour.ggg, 1);
    out.c = float4(in.colour.bbb, 1);
    out.d = float4(in.colour.aaa, 1);
    return out;
}

// The depth from the colour's alpha, not the position's
struct Deep {
    float4 colour [[color(0)]];
    float depth [[depth(any)]];
};

fragment Deep scene_depth_out(Varyings in [[stage_in]])
{
    Deep out;
    out.colour = in.colour;
    out.depth = in.colour.a;
    return out;
}

// Which way the primitive faces: green to the front, red to the back
fragment float4 scene_facing(Varyings in [[stage_in]], bool front [[front_facing]])
{
    return front ? float4(0, 1, 0, 1) : float4(1, 0, 0, 1);
}

// A texture over the whole picture, at a level that the buffer says: a pixel of the picture is one of level 0
fragment float4 scene_sample(Varyings in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]],
                             constant float &which [[buffer(0)]])
{
    return t.sample(s, in.position.xy / 64.0, level(which));
}

// The same of a depth (tools/scenes.m floatScenes)
fragment float4 scene_sample_depth(Varyings in [[stage_in]], depth2d<float> t [[texture(0)]], sampler s [[sampler(0)]],
                                   constant float &which [[buffer(0)]])
{
    return float4(t.sample(s, in.position.xy / 64.0, level(which)), 0, 0, 1);
}

// 32-bit floats that a sampler mixes (tools/scenes.m mixedScenes). Where a pixel of the picture is in the texture: so far along `right` and `down`
struct MixedPlace {
    float2 right, down, from;
    float number; // a level, a bias, a part of the slopes, or a depth, as the function has it
    uint which;
};
static float2 mixed_at(Varyings in, constant MixedPlace &p)
{
    return in.position.x / 64 * p.right + in.position.y / 64 * p.down + p.from;
}
fragment float4 mixed_level(Varyings in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], constant MixedPlace &p [[buffer(0)]])
{
    return t.sample(s, mixed_at(in, p), level(p.number));
}
fragment float4 mixed_picture(Varyings in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], constant MixedPlace &p [[buffer(0)]])
{
    return t.sample(s, mixed_at(in, p));
}
fragment float4 mixed_bias(Varyings in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], constant MixedPlace &p [[buffer(0)]])
{
    return t.sample(s, mixed_at(in, p), bias(p.number));
}
fragment float4 mixed_slopes(Varyings in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], constant MixedPlace &p [[buffer(0)]])
{
    return t.sample(s, mixed_at(in, p), gradient2d(p.right / 64 * p.number, p.down / 64 * p.number));
}
fragment float4 mixed_least(Varyings in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], constant MixedPlace &p [[buffer(0)]])
{
    return t.sample(s, mixed_at(in, p), min_lod_clamp(p.number));
}
fragment float4 mixed_moved(Varyings in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], constant MixedPlace &p [[buffer(0)]])
{
    return t.sample(s, mixed_at(in, p), level(p.number), int2(3, -2));
}
// By a sampler of the function's own
fragment float4 mixed_own(Varyings in [[stage_in]], texture2d<float> t [[texture(0)]], constant MixedPlace &p [[buffer(0)]])
{
    constexpr sampler s(filter::linear, mip_filter::linear, address::mirrored_repeat);
    return t.sample(s, mixed_at(in, p), level(p.number));
}
// By two samplers, of which the second takes the nearest pixel: that one stays the GPU's own
fragment float4 mixed_both(Varyings in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], sampler near [[sampler(1)]],
                           constant MixedPlace &p [[buffer(0)]])
{
    const float2 at = mixed_at(in, p);
    return float4(t.sample(s, at, level(p.number)).rg, t.sample(near, at, level(p.number)).rg);
}
fragment float4 mixed_layers(Varyings in [[stage_in]], texture2d_array<float> t [[texture(0)]], sampler s [[sampler(0)]], constant MixedPlace &p [[buffer(0)]])
{
    return t.sample(s, mixed_at(in, p), uint(in.position.y / 16));
}
fragment float4 mixed_deep(Varyings in [[stage_in]], texture3d<float> t [[texture(0)]], sampler s [[sampler(0)]], constant MixedPlace &p [[buffer(0)]])
{
    return t.sample(s, float3(mixed_at(in, p), in.position.x / 64 * 1.5f - 0.25f), level(p.number));
}
// The least of the pixels that a mix would count, of both levels, by hand and by no sampler: what such a sampler is to give, on a GPU that has not that
// and mixes them (an M4). The place repeats.
fragment float4 mixed_least_by_hand(Varyings in [[stage_in]], texture2d<float> t [[texture(0)]], constant MixedPlace &p [[buffer(0)]])
{
    float4 least = INFINITY;
    for (uint e = uint(p.number); e <= uint(ceil(p.number)); e++) {
        const int2 size = int2(t.get_width(e), t.get_height(e));
        const float2 at = rint(mixed_at(in, p) * float2(size) * 256) / 256 - 0.5f;
        for (uint n = 0; n < 4; n++) {
            const int2 one = int2(n & 1, n >> 1);
            if (!any(one != 0 && fract(at) == 0)) {
                least = min(least, t.read(uint2(((int2(floor(at)) + one) % size + size) % size), e));
            }
        }
    }
    return least;
}
// Over a face of a cube and past all its sides and corners; the first without a level
fragment float4 mixed_cube(Varyings in [[stage_in]], texturecube<float> t [[texture(0)]], sampler s [[sampler(0)]], constant MixedPlace &p [[buffer(0)]])
{
    const float2 at = mixed_at(in, p);
    return t.sample(s, p.which == 0 ? float3(at, 1) : p.which == 1 ? float3(-1, at) : float3(at.x, 1, at.y));
}
fragment float4 mixed_cube_level(Varyings in [[stage_in]], texturecube<float> t [[texture(0)]], sampler s [[sampler(0)]], constant MixedPlace &p [[buffer(0)]])
{
    const float2 at = mixed_at(in, p);
    return t.sample(s, p.which == 0 ? float3(at, 1) : p.which == 1 ? float3(-1, at) : float3(at.x, 1, at.y), level(p.number));
}
fragment float4 mixed_depth(Varyings in [[stage_in]], depth2d<float> t [[texture(0)]], sampler s [[sampler(0)]], constant MixedPlace &p [[buffer(0)]])
{
    return float4(t.sample(s, mixed_at(in, p)), 0, 0, 1);
}
// Texture and sampler chosen while it runs, for each 16 pixels; the second sampler takes the nearest pixel
fragment float4 mixed_chosen(Varyings in [[stage_in]], array<texture2d<float>, 4> t [[texture(0)]], array<sampler, 2> s [[sampler(0)]], constant MixedPlace &p [[buffer(0)]])
{
    const uint2 at = uint2(in.position.xy) / 16;
    return t[(at.x + p.which) % 4].sample(s[at.y % 2], mixed_at(in, p), level(p.number));
}
struct MixedLook {
    texture2d<float> one;
    sampler s;
    array<texture2d<float>, 3> many;
};
fragment float4 mixed_arguments(Varyings in [[stage_in]], constant MixedPlace &p [[buffer(0)]], constant MixedLook &look [[buffer(1)]])
{
    const float2 at = mixed_at(in, p);
    return look.one.sample(look.s, at, level(p.number)) * 0.5f + look.many[(uint(in.position.x) / 16 + p.which) % 3].sample(look.s, at.yx, level(p.number)) * 0.5f;
}
// In a vertex function: the colour's red and green are the place
vertex Varyings mixed_vertex(Vertex in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], constant MixedPlace &p [[buffer(1)]])
{
    return {float4(in.position, 1), t.sample(s, in.colour.xy, level(p.number))};
}

// The same for a texture of any size, over the whole picture: the corners have its places in red and blue
fragment float4 scene_sample_all(Varyings in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]])
{
    return t.sample(s, in.colour.xz);
}

// A step of a texture of three dimensions
fragment float4 scene_sample3d(Varyings in [[stage_in]], texture3d<float> t [[texture(0)]], sampler s [[sampler(0)]],
                               constant float &z [[buffer(0)]])
{
    return t.sample(s, float3(in.position.xy / 64.0, z), level(0));
}

// The second slice of a 2D array
fragment float4 scene_array(Varyings in [[stage_in]], texture2d_array<float> t [[texture(0)]], sampler s [[sampler(0)]])
{
    return t.sample(s, in.position.xy / 64.0, 1);
}

// A cube, looked at along +x, -y and +z in three bands
fragment float4 scene_cube(Varyings in [[stage_in]], texturecube<float> t [[texture(0)]], sampler s [[sampler(0)]])
{
    float2 p = in.position.xy / 32.0 - 1.0;
    float3 d = in.position.x < 21 ? float3(1, p.y, p.x) : in.position.x < 42 ? float3(p.x, -1, p.y) : float3(p.x, p.y, 1);
    return t.sample(s, d);
}

// A depth compared with a reference that grows across the picture
fragment float4 scene_compare(Varyings in [[stage_in]], depth2d<float> t [[texture(0)]], sampler s [[sampler(0)]])
{
    return float4(t.sample_compare(s, in.position.xy / 64.0, in.position.x / 64.0), 0, 0, 1);
}

// 32-bit floats, read as they are
fragment float4 scene_float32(Varyings in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]])
{
    return t.sample(s, in.position.xy / 64.0) * 0.5;
}

// Unsigned integers, 8 bits each, shown as they are over 255
fragment float4 scene_uint(Varyings in [[stage_in]], texture2d<uint> t [[texture(0)]])
{
    return float4(t.read(uint2(in.position.xy))) / 255.0;
}

// The texture's sizes as colours
fragment float4 scene_sizes(Varyings in [[stage_in]], texture2d<float> t [[texture(0)]])
{
    return float4(t.get_width() / 255.0, t.get_height(1) / 255.0, t.get_num_mip_levels() / 255.0, 1);
}

// Four texels at once: the green of each
fragment float4 scene_gather(Varyings in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]])
{
    return t.gather(s, in.position.xy / 64.0, int2(0), component::y);
}

// Kernels: arithmetic on buffers, threadgroup memory with a barrier, atomics
kernel void scene_add(device float *out [[buffer(0)]], const device float *a [[buffer(1)]], constant float &k [[buffer(2)]],
                      uint id [[thread_position_in_grid]])
{
    out[id] = a[id] * k + float(id);
}

kernel void scene_shared(device uint *out [[buffer(0)]], uint2 place [[thread_position_in_grid]], uint lid [[thread_index_in_threadgroup]],
                         uint2 group [[threadgroup_position_in_grid]], uint2 groups [[threadgroups_per_grid]])
{
    threadgroup uint local[64];
    local[lid] = place.x * 7 + place.y * 13;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    out[place.y * 64 + place.x] = local[63 - lid] + group.x * 1000 + groups.y * 100000;
}

kernel void scene_atomic(device atomic_uint *counter [[buffer(0)]], device atomic_int *most [[buffer(1)]], uint id [[thread_position_in_grid]])
{
    atomic_fetch_add_explicit(counter, id, memory_order_relaxed);
    atomic_fetch_max_explicit(most, int(id * 37 % 1001), memory_order_relaxed);
}

kernel void scene_grid(device uint *out [[buffer(0)]], uint2 place [[thread_position_in_grid]], uint2 grid [[threads_per_grid]])
{
    out[place.y * 100 + place.x] = place.x * 3 + place.y * 5 + 1;
}

// A kernel that reads one texture and writes another
kernel void scene_image(texture2d<float, access::read> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                        uint2 place [[thread_position_in_grid]])
{
    float4 c = in.read(place);
    out.write(float4(c.b, c.r * 0.5, c.g, 1), place);
}

// Kernels that write through views which give the channels in another order, and one that reads what is in the textures then
kernel void scene_orders_write(array<texture2d<float, access::write>, 6> views [[texture(0)]], array<texture2d<float, access::read_write>, 3> both [[texture(6)]],
                               uint2 place [[thread_position_in_grid]])
{
    const float4 c = (float4(16, 32, 48, 64) + place.x + 8 * place.y) / 255;
    for (int k = 0; k < 6; k++) {
        views[k].write(c + float(k) / 255, place);
    }
    for (int k = 0; k < 3; k++) {
        both[k].write(both[k].read(place) / 5 + c, place);
    }
}
kernel void scene_orders_read(array<texture2d<float, access::read>, 9> textures [[texture(0)]], device float4 *out [[buffer(0)]],
                              uint2 place [[thread_position_in_grid]])
{
    for (int k = 0; k < 9; k++) {
        out[k * 64 + place.y * 8 + place.x] = textures[k].read(place);
    }
}

// Textures and samplers of an argument buffer chosen by one index, by one and the next after it, and by two
struct Paired {
    array<texture2d<float>, 4> textures;
    float between;
    array<sampler, 4> samplers;
};
kernel void scene_paired(constant Paired &p [[buffer(0)]], device float4 *out [[buffer(1)]], device const uint *which [[buffer(2)]],
                         uint i [[thread_position_in_grid]])
{
    const uint a = which[i] & 3, b = which[i] >> 2 & 3;
    const float2 at = float2(float(i % 16) - 5.5f, float(i / 16) - 3.5f) / 4;
    out[4 * i] = p.textures[a].sample(p.samplers[a], at, level(0));
    out[4 * i + 1] = p.textures[a + (a < 3 ? 1 : 0)].sample(p.samplers[a], at, level(0));
    out[4 * i + 2] = p.textures[a].sample(p.samplers[b], at, level(0));
    float4 sum = 0;
    for (uint k = 0; k <= b; k++) {
        sum += p.textures[(k + a) & 3].sample(p.samplers[(k + a) & 3], at, level(0));
    }
    out[4 * i + 3] = sum;
}

// A function defined elsewhere (tools/linked.metal), which the pipeline links
[[visible]] float4 scene_tint(float4 colour, float amount);

fragment float4 scene_linked(Varyings in [[stage_in]])
{
    return scene_tint(in.colour, 0.5);
}

// A texture sampled from -0.5 to 1.5 across the picture: what is outside it is the sampler's address mode
fragment float4 scene_outside(Varyings in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]])
{
    return t.sample(s, in.position.xy / 32.0 - 0.5);
}

// A texture by coordinates that the vertices carry (in the colour's red and green)
fragment float4 scene_carried(Varyings in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]])
{
    return t.sample(s, in.colour.rg);
}

// A texture drawn smaller than it is, so that its level is chosen by the picture's size, moved by a bias from the buffer
fragment float4 scene_biased(Varyings in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]],
                             constant float &b [[buffer(0)]])
{
    return t.sample(s, in.position.xy / 64.0 * 3.0, bias(b));
}

// What is in the picture already, read and changed
fragment float4 scene_fetch(Varyings in [[stage_in]], float4 under [[color(0)]])
{
    return float4(under.g, under.b * 0.5 + 0.25, under.r, under.a);
}

fragment half4 scene_fetch_half(Varyings in [[stage_in]], half4 under [[color(0)]])
{
    return half4(under.g * 0.75h, under.b, under.r * 0.5h + 0.5h, 1.0h);
}

// A structure with halves at both places of a word, bytes at all four, and vectors of halves. tools/scenes.m fills it by these places
struct Fields {
    uchar m, n, o, r;  // 0, 1, 2, 3
    half h, s;         // 4, 6
    half4 e;           // 8
    half2 k;           // 16
    float b;           // 20
    half i, l;         // 24, 26
    float c;           // 28
    float4 a;          // 32
    half3 q;           // 48
    half p, j;         // 56, 58
    float d;           // 60
    half4 f;           // 64
    float g, t;        // 72, 76
};

fragment float4 scene_fields(Varyings in [[stage_in]], constant Fields &u [[buffer(0)]])
{
    switch (int(in.position.x) / 4) {
    case 0: return u.a;
    case 1: return float4(u.b, u.c, u.d, 1);
    case 2: return float4(u.e);
    case 3: return float4(u.f);
    case 4: return float4(u.g, u.h, u.i, u.j);
    case 5: return float4(float2(u.k), u.l, 1);
    case 6: return float4(u.m, u.n, u.o, 255) / 255.0;
    case 7: return float4(u.p, float3(u.q));
    case 8: return float4(u.r / 255.0, u.s, u.t, 1);
    case 9: return float4(u.h * u.k.y, u.p + u.l, u.j - u.s, u.m > 100 ? 1.0 : 0.0);
    default: return float4(0, 0, 0, 1);
    }
}

// Points of one pixel, as for the pixels of a path's edge
struct PointVaryings {
    float4 position [[position]];
    float size [[point_size]];
    float4 colour;
};

vertex PointVaryings scene_vertex_points(Vertex in [[stage_in]])
{
    PointVaryings out;
    out.position = float4(in.position, 1);
    out.size = 1;
    out.colour = in.colour;
    return out;
}

fragment float4 scene_point_colour(PointVaryings in [[stage_in]])
{
    return in.colour;
}

// A fragment function that draws no colour and writes textures instead: a colour of its own place, and a 565 packing of it, in two bytes of a texture of unsigned bytes
fragment void scene_writes(Varyings in [[stage_in]], texture2d<half, access::write> colours [[texture(0)]],
                           texture2d<ushort, access::write> packed [[texture(1)]])
{
    const uint2 at = uint2(in.position.xy);
    const half3 v = half3(in.position.x / 64.0, in.position.y / 64.0, 0.3h + 0.01h * half(at.x % 7));
    colours.write(half4(v, 1), at);
    const ushort p = pack_half_to_unorm565(v);
    packed.write(ushort4(p & 0xff, p >> 8, 7, 255), at);
}

// Colours for attachments of every kind of number: integers of 32 and 16 bits with and without a sign, and -1 to 1
fragment uint4 scene_uint4(Varyings in [[stage_in]])
{
    return uint4(uint2(in.position.xy) * 3 + 1, 200, 5);
}

fragment uint4 scene_uint_small(Varyings in [[stage_in]])
{
    return uint4(uint2(in.position.xy) * 16 + 3, 1001, 2);
}

fragment int4 scene_int4(Varyings in [[stage_in]])
{
    return int4(int2(in.position.xy) * 3 - 90, -100, 77);
}

fragment ushort2 scene_ushort2(Varyings in [[stage_in]])
{
    return ushort2(uint2(in.position.xy) * 300 + 7);
}

fragment short2 scene_short2(Varyings in [[stage_in]])
{
    return short2(int2(in.position.xy) * 300 - 9000);
}

fragment ushort4 scene_ushort4(Varyings in [[stage_in]])
{
    return ushort4(uint4(uint2(in.position.xy), 200, 255));
}

fragment short4 scene_short4(Varyings in [[stage_in]])
{
    return short4(int4(int2(in.position.xy) - 40, -128, 127));
}

fragment float4 scene_signed(Varyings in [[stage_in]])
{
    return in.colour * 2.0 - 1.0;
}

// Two colours for the blending of one attachment: the second says how much of what is there stays, for each channel
struct Dual {
    float4 first [[color(0), index(0)]];
    float4 second [[color(0), index(1)]];
};

fragment Dual scene_dual(Varyings in [[stage_in]])
{
    return Dual{in.colour * 0.5, float4(in.colour.gbr, 0.5)};
}

// Colours that are more than 1: an attachment of numbers from 0 to 1 takes them as 1, also for the blending of the next draw
fragment float4 scene_double(Varyings in [[stage_in]])
{
    return in.colour * 2.0;
}

// The numbers of an attachment that an earlier pass drew
fragment float4 scene_places(Varyings in [[stage_in]], texture2d<ushort> t [[texture(0)]])
{
    const uint2 there = uint2(t.read(uint2(63) - uint2(in.position.xy)).xy);
    return float4(float2(there & 0xff) / 255.0, float2(there >> 8) / 255.0);
}

// Where in a point the pixel is: right and down from its upper left corner
fragment float4 scene_point_place(PointVaryings in [[stage_in]], float2 place [[point_coord]])
{
    return float4(place, in.colour.b, 1);
}

// The first attachment gets what is in the second one, which is in no memory, turned by a channel
fragment float4 scene_from_second(Varyings in [[stage_in]], float4 kept [[color(1)]])
{
    return float4(kept.gbr, 1);
}

// Points as wide as their colour's blue says
vertex PointVaryings scene_vertex_big_points(Vertex in [[stage_in]])
{
    PointVaryings out;
    out.position = float4(in.position, 1);
    out.size = in.colour.b * 32;
    out.colour = in.colour;
    return out;
}

// Functions that a pipeline is compiled for each content of its buffers with (V3DKEYED): the first eight bytes of buffer 1 decide
// their way, and both have their own buffer 1
struct Keyed {
    uint kind;
    uint turns;
    float2 at;
    float4 tint;
};

vertex Varyings scene_vertex_keyed(uint id [[vertex_id]], constant Keyed &k [[buffer(1)]])
{
    float2 corner = float2(id & 1, id >> 1);
    for (uint i = 0; i < k.turns; i++) {
        corner = float2(1 - corner.y, corner.x) * 0.9 + 0.05;
    }
    Varyings out;
    out.colour = k.tint;
    switch (k.kind & 3) {
    case 0:
        break;
    case 1:
        out.colour = k.tint.gbra;
        break;
    case 2:
        corner.x *= 0.5;
        break;
    default:
        out.colour.rgb = 1 - k.tint.rgb;
        corner.y = corner.y * 0.5 + 0.5;
        break;
    }
    out.position = float4(k.at + corner * 0.25, 0.5, 1);
    return out;
}

fragment float4 scene_keyed(Varyings in [[stage_in]], constant Keyed &k [[buffer(1)]])
{
    float4 colour = in.colour;
    for (uint i = 0; i < k.turns; i++) {
        colour.rgb = colour.gbr * 0.75 + k.tint.rgb * 0.25;
    }
    switch (k.kind & 3) {
    case 0:
        return colour;
    case 1:
        return float4(colour.rrr, 1);
    case 2:
        return (uint(in.position.x) & 1) != 0 ? colour : k.tint;
    default:
        return float4(1 - colour.rgb, 1);
    }
}

// Arithmetic whose results have to be this Mac's to the bit: conversions beyond a type's limits, powers of negative numbers,
// remainders, packing, integers of several widths. `in` has numbers that the compiler cannot know.
kernel void scene_numbers(device uint *out [[buffer(0)]], constant float *in [[buffer(1)]], constant uint *whole [[buffer(2)]],
                          uint id [[thread_position_in_grid]])
{
    const float x = in[id], y = in[(id + 5) & 31];
    const uint a = whole[id], b = whole[(id + 7) & 31], c = whole[(id + 11) & 31];
    device uint *o = out + id * 32;
    o[0] = uint(uchar(x));
    o[1] = uint(ushort(x));
    o[2] = uint(int(char(x)));
    o[3] = uint(int(short(x * 100)));
    o[4] = as_type<uint>(half2(half(x), half(y)));
    o[5] = uint(int(rint(precise::pow(clamp(x, -8.0f, 8.0f), float(int(id & 3))) * 4))); // of large numbers it is right to a millionth
    o[6] = uint(int(rint(precise::pow(x, 3.0f))));
    o[7] = uint(precise::pow(x, 0.0f) * 16);
    o[8] = uint(int(rint(precise::fmod(float(a & 0xffff), float((b & 0xff) + 1)))));
    o[9] = uint(int(rint(precise::fmod(-float(a & 0xffff), float((b & 0xff) + 1)))));
    o[10] = reverse_bits(a);
    o[11] = insert_bits(a, b, 5, 9);
    o[12] = absdiff(int(a), int(b));
    o[13] = absdiff(a, b);
    o[14] = uint(hadd(int(a), int(b)));
    o[15] = rhadd(a, b);
    o[16] = max3(a, b, c);
    o[17] = uint(median3(int(a), int(b), int(c)));
    o[18] = madsat(int(a), int(b), int(c));
    o[19] = madhi(a, b, c);
    o[20] = madsat(ushort(a), ushort(b), ushort(c));
    o[21] = madsat(a & 0xffff, b & 0xffff, c);
    o[22] = pack_float_to_unorm10a2(float4(fract(fabs(x)), fract(fabs(y)), 0.25, 1));
    o[23] = uint(rint(unpack_unorm10a2_to_float(a).y * 1023));
    o[24] = uint(rint(unpack_unorm2x16_to_float(a).y * 65535));
    o[25] = uint(rint((unpack_snorm2x16_to_float(a).x + 1) * 32767));
    o[26] = pack_float_to_srgb_unorm4x8(float4(fract(fabs(x)), fract(fabs(y)), 0.5, 0.5));
    o[27] = uint(rint(unpack_unorm4x8_srgb_to_float(a).x * 255));
    o[28] = as_type<uint>(ldexp(x, int(id) - 16));
    o[29] = uint(as_type<ushort2>(a).yx.x) | uint(as_type<uchar4>(a).wzyx.y) << 16;
    o[30] = mad24(int(a & 0xfffff) - 0x80000, int(b & 0x7ff) - 0x400, int(c));
    o[31] = uint(int(copysign(3.0f, x)));
}

// A sum over each threadgroup, behind a barrier, of a grid that is no multiple of the threadgroup; what the group says of itself
kernel void scene_edges(device uint *out [[buffer(0)]], const device uint *in [[buffer(1)]], device atomic_uint *all [[buffer(2)]],
                        threadgroup atomic_uint &sum [[threadgroup(0)]], uint2 place [[thread_position_in_grid]], uint2 grid [[threads_per_grid]],
                        uint2 size [[threads_per_threadgroup]], uint lid [[thread_index_in_threadgroup]], uint2 group [[threadgroup_position_in_grid]])
{
    if (lid == 0) {
        atomic_store_explicit(&sum, 0, memory_order_relaxed);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    atomic_fetch_add_explicit(&sum, in[place.y * grid.x + place.x], memory_order_relaxed);
    const uint before = atomic_fetch_add_explicit(all, 1, memory_order_relaxed);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    device uint *o = out + (place.y * grid.x + place.x) * 4;
    o[0] = atomic_load_explicit(&sum, memory_order_relaxed);
    o[1] = lid | size.x << 8 | size.y << 16;
    o[2] = grid.x | grid.y << 8 | group.x << 16 | group.y << 24;
    o[3] = before < grid.x * grid.y;
}
// What such a grid's threads copy into buffers, piece by piece and in a loop, and write through chosen pointers and numbers
struct Odd {
    uchar b[13];
};
struct Many {
    uint w[260];
};
kernel void scene_edges_copies(device uchar *out [[buffer(0)]], const device uchar *in [[buffer(1)]], device uint *words [[buffer(2)]],
                               device Many *many [[buffer(3)]], uint2 place [[thread_position_in_grid]], uint2 grid [[threads_per_grid]],
                               uint lid [[thread_index_in_threadgroup]])
{
    threadgroup Odd odd[64];
    const uint at = place.y * grid.x + place.x, count = grid.x * grid.y;
    odd[lid] = *(const device Odd *)(in + at * 3);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    *(device Odd *)(out + at * 13) = odd[lid];
    many[at] = *(const device Many *)(in + (at & 7) * 4);
    device uint *chosen = (place.x & 1) != 0 ? words + at : words + count + at;
    *chosen = at + 1;
    threadgroup_barrier(mem_flags::mem_device);
    const ulong number = (ulong)words + 8 * count + 4 * at;
    *(device uint *)number += at + 3;
}

// A number that threads raise by compare and exchange
kernel void scene_exchange(device atomic_uint *most [[buffer(0)]], device atomic_uint *count [[buffer(1)]], uint id [[thread_position_in_grid]])
{
    uint now = atomic_load_explicit(count, memory_order_relaxed);
    while (!atomic_compare_exchange_weak_explicit(count, &now, now + (id & 3), memory_order_relaxed, memory_order_relaxed)) {
    }
    atomic_fetch_max_explicit(most, id * 3, memory_order_relaxed);
}

// Sizes of an array, and of a level
kernel void scene_layers(device uint *out [[buffer(0)]], texture2d_array<float> t [[texture(0)]], texture2d<float, access::write> w [[texture(1)]],
                         uint id [[thread_position_in_grid]])
{
    out[0] = t.get_array_size();
    out[1] = t.get_width(1);
    out[2] = t.get_height(2);
    out[3] = t.get_num_mip_levels();
    out[4] = w.get_width();
    out[5] = is_null_texture(t);
    out[6] = id;
}

// Instances that begin at a base: the instance's number has it, an attribute per instance too
vertex Varyings scene_vertex_instances(uint id [[vertex_id]], uint instance [[instance_id]], uint base [[base_instance]])
{
    Varyings out;
    const float2 corner = float2(id & 1, id >> 1) * 0.25;
    out.position = float4(float2(instance % 8, instance / 8) * 0.25 - 1 + corner, 0.5, 1);
    out.colour = float4(float(instance) / 64, float(base) / 64, 1 - float(instance) / 64, 1);
    return out;
}

// Textures that a program may leave out, and says so by setting none: the function has a colour of its own for that
fragment float4 scene_optional(Varyings in [[stage_in]], texture2d<float> set [[texture(0)]], texture2d<float> none [[texture(5)]],
                               depth2d<float> nothing [[texture(6)]])
{
    const uint2 p = uint2(in.position.xy) % 8;
    const float4 one = is_null_texture(none) ? in.colour : none.read(p), other = is_null_texture(set) ? float4(1) : set.read(p);
    return float4(one.rg, other.b, is_null_texture(nothing) ? 0.75 : 0.25);
}

fragment float4 scene_unorm_srgb_write(Varyings in [[stage_in]], texture2d<float, access::write> out [[texture(0)]])
{
    out.write(float4(in.colour.rgb, 0.5), uint2(in.position.xy));
    return in.colour;
}

// A fragment function that draws a colour and leaves a mark in a texture: also where the depth test refuses the pixel, unless it says
// that the tests come first
static float4 marked(Varyings in, texture2d<float, access::write> marks)
{
    marks.write(float4(in.colour.rgb, 1), uint2(in.position.xy));
    return in.colour;
}
fragment float4 scene_marks(Varyings in [[stage_in]], texture2d<float, access::write> marks [[texture(0)]])
{
    return marked(in, marks);
}
[[early_fragment_tests]] fragment float4 scene_marks_early(Varyings in [[stage_in]], texture2d<float, access::write> marks [[texture(0)]])
{
    return marked(in, marks);
}

// Every other pixel in a pattern of 2 x 2 is given up
fragment float4 scene_gives_up(Varyings in [[stage_in]])
{
    if ((uint(in.position.x) ^ uint(in.position.y)) & 1) {
        discard_fragment();
    }
    return in.colour;
}

/// What a gather gives from the faces of cubes, of colour and of depth; the places are well inside the faces
kernel void scene_gathers(device float4 *out [[buffer(0)]], texturecube<float> c [[texture(0)]], depthcube<float> d [[texture(1)]],
                          depthcube_array<float> da [[texture(2)]], uint id [[thread_position_in_grid]])
{
    constexpr sampler s(filter::linear), less(filter::linear, compare_func::less);
    const float a = (float)(id % 4) * 0.2f - 0.29f, b = (float)(id / 6) * 0.17f - 0.23f;
    const float3 places[6] = {float3(1, a, b), float3(-1, a, b), float3(a, 1, b), float3(a, -1, b), float3(a, b, 1), float3(a, b, -1)};
    const float3 at = places[id % 6];
    out[5 * id] = c.gather(s, at);
    out[5 * id + 1] = c.gather(s, at, component::y);
    out[5 * id + 2] = d.gather(s, at);
    out[5 * id + 3] = d.gather_compare(less, at, 0.5f);
    out[5 * id + 4] = da.gather(s, at, id & 1);
}

/// Depths compared by samplers that the function describes itself, with each of the comparisons, one pixel and four
kernel void scene_compares(device float4 *out [[buffer(0)]], depth2d<float> d [[texture(0)]], uint id [[thread_position_in_grid]])
{
    const float2 at = (float2(id % 8, id / 8) + 0.7f) / 8;
    device float4 *to = out + 8 * id;
    {
        constexpr sampler s(filter::nearest, compare_func::never);
        to[0] = d.gather_compare(s, at, 0.5f) + 2 * d.sample_compare(s, at, 0.5f, level(0));
    }
    {
        constexpr sampler s(filter::nearest, compare_func::less);
        to[1] = d.gather_compare(s, at, 0.5f) + 2 * d.sample_compare(s, at, 0.5f, level(0));
    }
    {
        constexpr sampler s(filter::nearest, compare_func::less_equal);
        to[2] = d.gather_compare(s, at, 0.5f) + 2 * d.sample_compare(s, at, 0.5f, level(0));
    }
    {
        constexpr sampler s(filter::nearest, compare_func::greater);
        to[3] = d.gather_compare(s, at, 0.5f) + 2 * d.sample_compare(s, at, 0.5f, level(0));
    }
    {
        constexpr sampler s(filter::nearest, compare_func::greater_equal);
        to[4] = d.gather_compare(s, at, 0.5f) + 2 * d.sample_compare(s, at, 0.5f, level(0));
    }
    {
        constexpr sampler s(filter::nearest, compare_func::equal);
        to[5] = d.gather_compare(s, at, 0.5f) + 2 * d.sample_compare(s, at, 0.5f, level(0));
    }
    {
        constexpr sampler s(filter::nearest, compare_func::not_equal);
        to[6] = d.gather_compare(s, at, 0.5f) + 2 * d.sample_compare(s, at, 0.5f, level(0));
    }
    {
        constexpr sampler s(filter::nearest, compare_func::always);
        to[7] = d.gather_compare(s, at, 0.5f) + 2 * d.sample_compare(s, at, 0.5f, level(0));
    }
}

/// Levels moved by a sampler: one that the function describes, and one that the program sets
fragment float4 scene_moved(Varyings in [[stage_in]], texture2d<float> t [[texture(0)]], sampler set [[sampler(0)]])
{
    constexpr sampler own(filter::linear, mip_filter::linear, bias(1.75f)), sharper(filter::linear, mip_filter::linear, bias(-0.75f));
    const uint2 p = uint2(in.position.xy);
    const float2 at = in.position.xy / 32;
    const float4 all[8] = {t.sample(own, at), t.sample(sharper, at * 3), t.sample(set, at), t.sample(set, at, level(1)), t.sample(own, at, level(1.25f)),
                           t.sample(own, at, bias(0.5f)), t.sample(sharper, at, level(2)), t.sample(set, at, gradient2d(float2(0.06f, 0), float2(0, 0.06f)))};
    return all[p.x / 16 + p.y / 32 * 4];
}

/// Textures kept in structures in memory: copied, and put there by a function of its own
struct HeldLayer { texture2d<float> t; float4 w; };
[[clang::noinline]] static void hold(thread HeldLayer &l, texture2d<float> t, float x)
{
    l.t = t;
    l.w[int(x) & 3] = x;
}
kernel void scene_held(device float *out [[buffer(0)]], texture2d<float> a [[texture(0)]], texture2d<float> b [[texture(1)]], uint id [[thread_position_in_grid]])
{
    HeldLayer l[2] = {{a, float4(1)}, {b, float4(2)}};
    l[0] = l[1];
    HeldLayer m = {a, float4(1)};
    if (id & 1) {
        m.w.y = 3;
    }
    hold(m, b, 1);
    const uint2 at(id & 7, 1);
    out[id] = l[0].t.read(at).x * l[id & 1].w.x + 10 * m.t.read(at).x * m.w[id & 3];
}

/// What cannot be known when it is compiled has to be refused: a texture that a loop changes after it was read, and one that
/// a branch puts there in a function of its own
kernel void scene_held_loop(device float *out [[buffer(0)]], texture2d<float> a [[texture(0)]], texture2d<float> b [[texture(1)]], uint id [[thread_position_in_grid]])
{
    HeldLayer l[2] = {{a, float4(1)}, {b, float4(1)}};
    float c = 0;
    for (uint i = 0; i < 2 + (id & 1); i++) {
        c = c * 10 + l[0].t.read(uint2(0)).x * l[(id + i) & 1].w.x;
        const HeldLayer x = l[0];
        l[0] = l[1];
        l[1] = x;
    }
    out[id] = c;
}
kernel void scene_held_branch(device float *out [[buffer(0)]], texture2d<float> a [[texture(0)]], texture2d<float> b [[texture(1)]], uint id [[thread_position_in_grid]])
{
    HeldLayer l = {a, float4(1)};
    if (id & 8) {
        hold(l, a, 1);
    } else {
        hold(l, b, 2);
    }
    out[id] = l.t.read(uint2(0)).x * l.w[id & 3];
}

/// Whole numbers that the texture cannot hold
kernel void scene_saturate(texture2d<uint, access::write> out [[texture(0)]], const device uint *in [[buffer(0)]], uint2 at [[thread_position_in_grid]])
{
    const uint i = at.y * 32 + at.x;
    out.write(uint4(in[i], in[i + 1], in[i + 2], in[i + 3]), at);
}
kernel void scene_saturate_signed(texture2d<int, access::write> out [[texture(0)]], const device int *in [[buffer(0)]], uint2 at [[thread_position_in_grid]])
{
    const uint i = at.y * 32 + at.x;
    out.write(int4(in[i], in[i + 1], in[i + 2], in[i + 3]), at);
}
kernel void scene_saturate_short(texture2d<short, access::write> out [[texture(0)]], const device int *in [[buffer(0)]], uint2 at [[thread_position_in_grid]])
{
    out.write(short4(in[at.y * 32 + at.x]), at);
}

/// A stencil read as integers, the depth beside it read and compared, and what stands in the channels that they do not have
fragment float4 scene_stencils(Varyings in [[stage_in]], texture2d_array<uint> stencil [[texture(0)]], depth2d_array<float> depth [[texture(1)]],
                               texture2d_array<float> plain [[texture(2)]], sampler s [[sampler(0)]])
{
    const uint2 at = uint2(in.position.xy) % 32;
    const uint level = in.position.x < 32 ? 0 : 1, slice = in.position.y < 32 ? 1 : 0;
    const uint4 value = stencil.read(at, slice, level);
    const float2 size = float2(depth.get_width(level), depth.get_height(level));
    const float nearer = depth.sample_compare(s, (float2(at) + 0.5f) / size, slice, 0.5f, ::level(level));
    const float4 colour = plain.read(at, slice, level);
    return float4(value.r / 255.0f, depth.read(at, slice, level), nearer * 0.5f + colour.g * 0.25f,
                  colour.a * 0.5f + float(value.a) * 0.25f + float(value.g + value.b));
}

// Vertex and fragment functions that write buffers. Of a fragment function: how often each pixel was drawn, also where the depth test
// refuses it, unless it says that the tests come first
struct Marks {
    atomic_uint all;            // the pixels
    atomic_uint most, least;    // y * 64 + x of the last and the first
    atomic_uint crossed;        // all of them, one bit after the other turned
    atomic_float sum;           // a quarter for each
    atomic_uint tries;          // the pixels again, by compare and exchange
    uint pad[2];
    atomic_uint pixels[64 * 64];
};
static uint place_of(Varyings in)
{
    return uint(in.position.y) * 64 + uint(in.position.x);
}
fragment float4 scene_counts(Varyings in [[stage_in]], device Marks &marks [[buffer(1)]])
{
    atomic_fetch_add_explicit(&marks.pixels[place_of(in)], 1, memory_order_relaxed);
    return in.colour;
}
// Cut off at a plane: what is beyond it is not drawn, and writes nothing
struct CutOff {
    float4 position [[position]];
    float4 colour;
    float clip [[clip_distance]];
};
vertex CutOff scene_cut_off(Vertex in [[stage_in]])
{
    CutOff out;
    out.position = float4(in.position, 1);
    out.colour = in.colour;
    out.clip = in.position.x + 0.375f * in.position.y + 86.5f / 512;
    return out;
}
[[early_fragment_tests]] fragment float4 scene_counts_early(Varyings in [[stage_in]], device Marks &marks [[buffer(1)]])
{
    atomic_fetch_add_explicit(&marks.pixels[place_of(in)], 1, memory_order_relaxed);
    return in.colour;
}
// The same, and a plain store beside it, by an address that the function finds in memory, as MoltenVK's functions do
struct FoundMarks {
    uint more;
    device Marks *marks;
};
// And vertices that do: what they give back comes from one buffer, what they store goes to another, and each is counted
struct FoundVertices {
    device atomic_uint *count;
    device float4 *to;
    const device float4 *from; // position, colour
    constant float4 *scale;
};
/// Of buffers that are not set, far from their start: zeros
vertex Varyings scene_stores_unset(Vertex in [[stage_in]], uint id [[vertex_id]], device float4 *out [[buffer(1)]], constant float4 *far [[buffer(2)]],
                                   device const float *yet [[buffer(3)]], device uint *none [[buffer(4)]])
{
    none[id * 600011] = id + 1;
    out[id] = in.colour + far[id * 100003 + 5000] + yet[id * 500009 + 20000];
    return {float4(in.position + far[id * 90001 + 5000].xyz, 1), in.colour + yet[(id + 1) * 300007]};
}
fragment float4 scene_reads_unset(Varyings in [[stage_in]], constant float4 *far [[buffer(0)]], device const float *yet [[buffer(1)]], device uint *none [[buffer(2)]])
{
    const uint2 at = uint2(in.position.xy);
    none[at.x * 20011 + at.y] = at.x;
    return in.colour + far[at.x * 8009 + at.y + 5000] + yet[at.y * 30011 + 20000];
}

vertex Varyings scene_stores_found(uint id [[vertex_id]], constant FoundVertices &found [[buffer(1)]])
{
    Varyings v;
    v.position = found.from[2 * id];
    v.colour = found.from[2 * id + 1] * *found.scale;
    found.to[id] = float4(v.colour.rgb, id);
    return v;
}
vertex Varyings scene_counts_by_found(uint id [[vertex_id]], constant FoundVertices &found [[buffer(1)]])
{
    atomic_fetch_add_explicit(&found.count[id % 4], id + 1, memory_order_relaxed);
    found.to[id] += found.from[2 * id + 1];
    Varyings v;
    v.position = found.from[2 * id];
    v.colour = found.from[2 * id + 1];
    return v;
}
// What a vertex gets of its attributes, by its number
vertex Varyings scene_keeps_vertices(Vertex in [[stage_in]], uint id [[vertex_id]], device float4 *to [[buffer(2)]])
{
    to[2 * id] = float4(in.position, id);
    to[2 * id + 1] = in.colour;
    Varyings v;
    v.position = float4(in.position, 1);
    v.colour = in.colour;
    return v;
}
// and of whole numbers that lie at any distance from each other
struct OddVertex {
    float3 position [[attribute(0)]];
    uint4 odd [[attribute(2)]];
};
vertex Varyings scene_keeps_odd(OddVertex in [[stage_in]], uint id [[vertex_id]], device uint4 *to [[buffer(2)]])
{
    to[id] = in.odd;
    Varyings v;
    v.position = float4(in.position, 1);
    v.colour = float4(float3(in.odd.xyz & 255) / 255, 1);
    return v;
}
// and a kernel's thread of the attributes that it fetches by an index
kernel void scene_keeps_fetched(device float4 *to [[buffer(1)]], Vertex in [[stage_in]], uint id [[thread_position_in_grid]])
{
    to[2 * id] = float4(in.position, id);
    to[2 * id + 1] = in.colour;
}
// Vertices that write textures: of floats, of whole numbers, a line of pixels over a buffer, and a layer
vertex Varyings scene_writes_pixels(Vertex in [[stage_in]], uint id [[vertex_id]], texture2d<float, access::write> floats [[texture(0)]],
                                    texture2d<uint, access::write> numbers [[texture(1)]], texture_buffer<float, access::write> line [[texture(2)]],
                                    texture2d_array<half, access::write> layers [[texture(5)]])
{
    floats.write(in.colour * 0.75f + 0.125f, uint2(id * 5 % 16, id / 3));
    numbers.write(uint4(id * 1000 + 7, id, 3, 4), uint2(id, 15 - id));
    line.write(in.colour.zyxw, id * 3);
    layers.write(half4(in.colour.yxzw), uint2(id, 2), id % 3);
    Varyings v;
    v.position = float4(in.position, 1);
    v.colour = in.colour;
    return v;
}
fragment float4 scene_counts_found(Varyings in [[stage_in]], constant FoundMarks &found [[buffer(0)]])
{
    atomic_fetch_add_explicit(&found.marks->pixels[place_of(in)], found.more, memory_order_relaxed);
    found.marks->pad[1] = found.more * 9;
    return in.colour;
}
[[early_fragment_tests]] fragment float4 scene_counts_found_early(Varyings in [[stage_in]], constant FoundMarks &found [[buffer(0)]])
{
    atomic_fetch_add_explicit(&found.marks->pixels[place_of(in)], found.more, memory_order_relaxed);
    return in.colour;
}
// The same number however often a pixel's function runs
fragment float4 scene_marks_pixels(Varyings in [[stage_in]], device Marks &marks [[buffer(1)]])
{
    atomic_fetch_max_explicit(&marks.pixels[place_of(in)], place_of(in) * 9, memory_order_relaxed);
    return in.colour;
}
// All kinds, before pixels are given up and after it: what is given up writes nothing any more
fragment float4 scene_counts_all(Varyings in [[stage_in]], device Marks &marks [[buffer(1)]], device uchar *bytes [[buffer(3)]],
                                 device short4 *shorts [[buffer(4)]])
{
    const uint place = place_of(in);
    atomic_fetch_add_explicit(&marks.all, 1, memory_order_relaxed);
    bytes[place] = uchar(place * 7);
    if (((place ^ (place >> 6)) & 1) != 0) {
        discard_fragment();
    }
    atomic_fetch_add_explicit(&marks.pixels[place], place + 1, memory_order_relaxed);
    atomic_fetch_max_explicit(&marks.most, place, memory_order_relaxed);
    atomic_fetch_min_explicit(&marks.least, place, memory_order_relaxed);
    atomic_fetch_xor_explicit(&marks.crossed, 1u << (place & 31), memory_order_relaxed);
    atomic_fetch_add_explicit(&marks.sum, 0.25f, memory_order_relaxed);
    uint was = atomic_load_explicit(&marks.tries, memory_order_relaxed);
    while (!atomic_compare_exchange_weak_explicit(&marks.tries, &was, was + 1, memory_order_relaxed, memory_order_relaxed)) {
    }
    shorts[place] = short4(place, -int(place), 3, place & 5);
    if ((place & 3) == 0) {
        bytes[place] = 255;
    }
    return in.colour;
}
// A vertex function that writes: each vertex, and how many there were
struct Counted {
    atomic_uint vertices, instances;
    uint pad[2];
};
struct Handed {
    float4 position [[position]];
    float4 colour;
    bool odd [[flat]];
    bool2 sides [[flat]];
};
vertex Handed scene_vertex_writes(Vertex in [[stage_in]], uint id [[vertex_id]], uint instance [[instance_id]], device float4 *out [[buffer(1)]],
                                  device Counted &counted [[buffer(2)]], constant float2 *moved [[buffer(3)]])
{
    Handed v;
    v.position = float4(in.position.xy + moved[instance], in.position.z, 1);
    v.colour = in.colour;
    v.odd = (instance & 1) != 0;
    v.sides = bool2(instance > 1, moved[instance].x > 0);
    out[2 * (instance * 3 + id)] = v.position;
    out[2 * (instance * 3 + id) + 1] = in.colour * 0.5f;
    atomic_fetch_add_explicit(&counted.vertices, 1, memory_order_relaxed);
    if (id == 0) {
        atomic_fetch_add_explicit(&counted.instances, instance + 1, memory_order_relaxed);
    }
    return v;
}
// What the vertex functions of the pass wrote, and a buffer that need not be set
fragment float4 scene_reads_written(Handed in [[stage_in]], device const float4 *written [[buffer(0)]], constant float4 *none [[buffer(1)]],
                                    device const float4 *some [[buffer(2)]])
{
    float4 colour = in.odd ? in.colour : written[2 * (uint(in.position.x) % 3) + 1];
    if (in.sides.x) {
        colour.r = 1 - colour.r;
    }
    if (in.sides.y) {
        colour.g = 0.75f;
    }
    if (none != nullptr) {
        colour = none[0];
    }
    return some != nullptr ? colour * some[0] : colour;
}
vertex void scene_vertex_only_writes(uint id [[vertex_id]], device uint *out [[buffer(1)]], constant uint &add [[buffer(2)]])
{
    out[id] = id * 3 + add;
}
// The first attribute is for the buffer alone and the second for the picture: the program that draws does not read the first
vertex Varyings scene_vertex_stores_attribute(Vertex in [[stage_in]], uint id [[vertex_id]], device float4 *out [[buffer(1)]])
{
    out[id] = float4(in.position.zyx, id);
    Varyings v;
    v.position = float4(in.colour.xy * 2 - 1, 0.5, 1);
    v.colour = float4(in.colour.zw, 0.25, 1);
    return v;
}
vertex void scene_vertex_only_writes_texture(uint id [[vertex_id]], texture2d<uint, access::write> out [[texture(0)]])
{
    out.write(uint4(id * 3 + 1, id, 7, 9), uint2(id % 8, id / 8));
}

// Both functions have far more numbers at a time than the GPU has registers, and not equally many: a V3D runs them side by side, and what one
// puts aside must stay as it is while the other puts its own aside. Any number lost changes all that come after it
template <int N> uint many_at_once(uint seed)
{
    uint n[N];
    for (int i = 0; i < N; i++) {
        seed = seed * 1664525 + 1013904223;
        n[i] = seed ^ seed >> 15;
    }
    for (int i = 0; i < N; i++)
        seed = (seed ^ n[N - 1 - i]) * 16777619 + n[i * 7 % N];
    return seed;
}
struct Aside {
    float4 position [[position]];
    uint number [[flat]];
};
vertex Aside scene_vertex_aside(uint id [[vertex_id]], uint square [[instance_id]])
{
    const uint2 corner = uint2(id == 1 || id == 2 || id == 4, id == 2 || id >= 4 ? 1 : 0), at = uint2(square % 32, square / 32);
    Aside v;
    v.position = float4((float2(at + corner) / 16 - 1) * float2(1, -1), 0.5, 1);
    v.number = many_at_once<90>(square + 1);
    return v;
}
fragment uint4 scene_aside(Aside in [[stage_in]])
{
    const uint2 at = uint2(in.position.xy);
    return uint4(many_at_once<130>(at.x + at.y * 4096), in.number, at);
}

// A pixel beside the triangle's edge runs along for the slopes of its square, and must have the numbers that it put aside in a loop that not all go
// through equally often: also the loop's own counts, without which it has no end
vertex float4 scene_vertex_corners(uint id [[vertex_id]], const device float4 *corners [[buffer(0)]])
{
    return corners[id];
}
fragment float4 scene_edge_aside(float4 position [[position]])
{
    const uint2 at = uint2(position.xy);
    uint n[80], turns[8];
    for (int i = 0; i < 80; i++)
        n[i] = (at.x * (i + 3) + at.y * (i * 5 + 1)) & 0xffff;
    for (int k = 0; k < 8; k++)
        turns[k] = 0;
    for (int k = 0; k < 8; k++) {
        while (turns[k] < 2 + (at.x + at.y * 3 + k) % 5) {
            turns[k]++;
            for (int i = 0; i < 80; i++) {
                if ((n[i] + turns[k]) % 3 != 0)
                    n[i] = (n[i] * 5 + n[(i * 7 + k) % 80] + turns[k]) & 0xffff;
            }
        }
    }
    uint sum = 0;
    for (int i = 0; i < 80; i++)
        sum = (sum * 3 + n[i]) & 0xffff;
    const float value = float(sum);
    return float4(value, dfdx(value), dfdy(value), 1);
}

// The same with numbers that each have a register of their own, or would, were there as many
template <int I, int N> struct each_number {
    static void first(thread uint *n, uint2 at) { n[I] = (at.x * (I + 3) + at.y * (I * 5 + 1)) & 0xffff; each_number<I + 1, N>::first(n, at); }
    static void turn(thread uint *n, uint turns)
    {
        if (((n[I] + turns) & 3) != 0)
            n[I] = (n[I] * 5 + n[(I * 7 + 1) % N] + turns) & 0xffff;
        each_number<I + 1, N>::turn(n, turns);
    }
    static uint sum(thread uint *n, uint so_far) { return each_number<I + 1, N>::sum(n, (so_far * 3 + n[I]) & 0xffff); }
};
template <int N> struct each_number<N, N> {
    static void first(thread uint *, uint2) {}
    static void turn(thread uint *, uint) {}
    static uint sum(thread uint *, uint so_far) { return so_far; }
};
fragment float4 scene_edge_registers(float4 position [[position]])
{
    const uint2 at = uint2(position.xy);
    uint n[72], turns = 0, others = 0;
    each_number<0, 72>::first(n, at);
    while (turns < 2 + (at.x + at.y * 3) % 5) {
        turns++;
        each_number<0, 72>::turn(n, turns);
        while (others < turns * (1 + at.y % 2))
            others += 1 + ((others % 2 != 0 ? n[1] : n[0]) & 1);
    }
    const float value = float(each_number<0, 72>::sum(n, others));
    return float4(value, dfdx(value), dfdy(value), 1);
}

// What a fragment program starts with, asked for after so many numbers that it is put aside first: 1 / w, the same at the middle of what is covered, and
// the depth, from three registers one after the other. The first one's store must leave the others alone (compiler/mesa.patch, 23)
struct Start {
    float4 position [[position]];
    interpolant<float, interpolation::perspective> chosen;
    float covered [[centroid_perspective]];
};
struct Starting {
    float4 position [[position]];
    float chosen, covered;
};
vertex Starting scene_vertex_start(uint id [[vertex_id]], const device float4 *corners [[buffer(0)]])
{
    return {corners[id], 0.625f, 0.625f};
}
template <int N> fragment float4 scene_edge_start(Start in [[stage_in]])
{
    const uint2 at = uint2(in.position.xy);
    uint n[N], turns = 0;
    each_number<0, N>::first(n, at);
    while (turns < 2 + (at.x + at.y * 3) % 5) {
        turns++;
        each_number<0, N>::turn(n, turns);
    }
    const uint sum = each_number<0, N>::sum(n, 0);
    return float4(float(sum), in.chosen.interpolate_at_offset(float2(sum & 1, 0.5f)), in.covered + in.position.z, 1);
}
template [[host_name("scene_edge_start_40")]] fragment float4 scene_edge_start<40>(Start);
template [[host_name("scene_edge_start_43")]] fragment float4 scene_edge_start<43>(Start);
template [[host_name("scene_edge_start_51")]] fragment float4 scene_edge_start<51>(Start);
template [[host_name("scene_edge_start_56")]] fragment float4 scene_edge_start<56>(Start);
template [[host_name("scene_edge_start_65")]] fragment float4 scene_edge_start<65>(Start);
template [[host_name("scene_edge_start_74")]] fragment float4 scene_edge_start<74>(Start);

// Vertices that are run however little can be seen; a number for each pixel from the buffer; slopes of what a buffer holds; pixels given up
// after the early tests
vertex void scene_counts_vertices(uint id [[vertex_id]], uint instance [[instance_id]],
                        device uint *out [[buffer(1)]], device atomic_uint *count [[buffer(2)]])
{
    out[instance * 100 + id] = id * 3 + instance * 1000;
    atomic_fetch_add_explicit(&count[0], 1, memory_order_relaxed);
    if (id % 3 == 1) {
        atomic_fetch_add_explicit(&count[1], id, memory_order_relaxed);
        for (uint k = 0; k < id % 5; k++) {
            atomic_fetch_add_explicit(&count[2 + k], instance + 1, memory_order_relaxed);
        }
    }
}
vertex Varyings scene_writes_numbers(Vertex in [[stage_in]], uint id [[vertex_id]], device uint *out [[buffer(1)]])
{
    Varyings v;
    v.position = float4(in.position, 1);
    v.colour = in.colour;
    out[id] = id + 1;
    return v;
}
fragment float4 scene_tickets(Varyings in [[stage_in]], device atomic_uint *count [[buffer(0)]], device uint *once [[buffer(1)]])
{
    const uint ticket = atomic_fetch_add_explicit(&count[0], 1, memory_order_relaxed);
    once[ticket] = 5;
    atomic_fetch_xor_explicit(&count[1], ticket * 2654435761u, memory_order_relaxed);
    atomic_fetch_add_explicit(&count[2], ticket * ticket, memory_order_relaxed);
    return in.colour;
}
fragment float4 scene_slopes(Varyings in [[stage_in]], device float *heights [[buffer(0)]], device uint *seen [[buffer(1)]])
{
    const uint2 p = uint2(in.position.xy);
    const float h = heights[p.y * 64 + p.x];
    const float2 d = float2(dfdx(h), dfdy(h));
    seen[p.y * 64 + p.x] = uint(abs(d.x) + 100 * abs(d.y));
    return float4(abs(d) / 16, 0, 1);
}
[[early_fragment_tests]] fragment float4 scene_gives_up_late(Varyings in [[stage_in]], device atomic_uint *count [[buffer(0)]], device uint *seen [[buffer(1)]])
{
    const uint2 p = uint2(in.position.xy);
    atomic_fetch_add_explicit(&count[0], 1, memory_order_relaxed);
    if (((p.x / 3 + p.y / 5) & 1) != 0) {
        discard_fragment();
    }
    seen[p.y * 64 + p.x] += 7;
    atomic_fetch_add_explicit(&count[1], 1, memory_order_relaxed);
    return in.colour;
}

// An attachment read with one channel and written with four, which only an index put in later allows
constant int kReadsOneInto [[function_constant(0)]];
struct ReadsOne {
    half4 colour [[color(kReadsOneInto)]];
};
fragment ReadsOne scene_reads_one(Varyings in [[stage_in]], half there [[color(0)]])
{
    return {half4(there * 0.5h, half2(in.colour.gb), 1)};
}

/// The levels that samples ask for, cut to those that there are and not, in four quarters of the picture that go over the textures in
/// steps of different lengths. A quarter of the picture's colour is a level.
fragment float4 scene_levels(Varyings in [[stage_in]], texture2d<float> t [[texture(0)]], texture2d<float> wide [[texture(1)]],
                             texture2d_array<float> layers [[texture(2)]], texturecube<float> cube [[texture(3)]], sampler s [[sampler(0)]],
                             sampler all [[sampler(1)]], constant uint &kind [[buffer(0)]], texture2d<uint> small [[texture(4)]],
                             texture2d<uint> large [[texture(5)]])
{
    const float2 at = in.position.xy, steps = float2(at.x < 32 ? 1.5 : 5.0, at.y < 32 ? 0.75 : 2.5);
    const float2 uv = at * steps / 64.0;
    float4 levels;
    switch (kind) {
    case 0: levels = float4(t.calculate_clamped_lod(s, uv), t.calculate_unclamped_lod(s, uv), t.calculate_clamped_lod(all, uv), t.calculate_unclamped_lod(all, uv)); break;
    case 1: levels = float4(wide.calculate_clamped_lod(s, uv), wide.calculate_unclamped_lod(s, uv), wide.calculate_clamped_lod(all, uv), wide.calculate_unclamped_lod(all, uv * 64)); break;
    case 2: levels = float4(layers.calculate_clamped_lod(s, uv), layers.calculate_unclamped_lod(s, uv), layers.calculate_clamped_lod(all, uv * 64), layers.calculate_unclamped_lod(all, uv)); break;
    case 4: {
        // of whole numbers, one of two out of memory of the function's own, in stripes
        texture2d<uint> own[2] = { small, large };
        const texture2d<uint> one = own[(uint)at.x / 8 % 2];
        levels = float4(one.calculate_clamped_lod(s, uv), one.calculate_unclamped_lod(s, uv), one.calculate_clamped_lod(all, uv), one.calculate_unclamped_lod(all, uv));
        break;
    }
    default: {
        // (within one face, and along its sides: where both of a face's places change at once, Apple's GPU says a higher level than V3D,
        // 1.4 for 0.9)
        const float3 way = float3(1, at.x * steps.x / 80 - (at.x < 32 ? 1 : 3), at.y / 64 - 0.5);
        levels = float4(cube.calculate_clamped_lod(s, way), cube.calculate_unclamped_lod(s, way), cube.calculate_clamped_lod(all, way), cube.calculate_unclamped_lod(all, way * 2));
    }
    }
    return levels / 16.0 + 0.25;
}

// ---- Argument buffers, and arrays of textures ----

// Textures out of an array, another for each pixel of a quad, whose levels come from the picture's slopes
fragment float4 scene_arrayed(Varyings in [[stage_in]], array<texture2d<float>, 4> t [[texture(3)]], sampler s [[sampler(1)]])
{
    const uint x = (uint)in.position.x, y = (uint)in.position.y;
    const float2 at = in.position.xy / 64 * (1 + float(x / 16)); // nearer on the left, farther on the right
    return t[(x + 3 * y) % 4].sample(s, at);
}
// The same by a part of the picture, so that a quad has one, with a bias and with slopes given
fragment float4 scene_array_parts(Varyings in [[stage_in]], array<texture2d<float>, 4> t [[texture(3)]], array<sampler, 2> s [[sampler(0)]])
{
    const uint x = (uint)in.position.x, y = (uint)in.position.y;
    const float2 at = in.position.xy / 64 * 3;
    const uint which = (x / 8 + y / 16) % 4;
    if (y < 32) return t[which].sample(s[(x / 4) % 2], at, bias(float(y / 8)));
    return t[which].sample(s[(x / 4) % 2], at, gradient2d(float2(float(x / 8) * 1.2f / 64, 0), float2(0, float(y / 8 - 4) * 1.2f / 64)));
}

struct SceneLook {
    float4 tint;
    texture2d<float> picture;
    sampler s;
    device const float4 *more;
    array<texture2d<float>, 3> many;
    uint which;
};
struct ScenePlace {
    float2 at, size;
    texture2d<float> bends;
    device const float2 *corners;
};
struct ArgumentVaryings {
    float4 position [[position]];
    float2 uv;
    uint instance [[flat]];
};
vertex ArgumentVaryings scene_arguments_vertex(uint id [[vertex_id]], uint instance [[instance_id]], constant ScenePlace &p [[buffer(2)]])
{
    const float2 corner = p.corners[id];
    ArgumentVaryings out;
    out.position = float4(p.at + p.size * corner + p.bends.read(uint2(id % 4, 0)).xy * 0.0f + float2(p.bends.read(uint2(1, 1)).x > 0.5f ? 0.25f : 0, 0), 0.5f, 1);
    out.uv = corner;
    out.instance = instance;
    return out;
}
fragment float4 scene_arguments(ArgumentVaryings in [[stage_in]], constant SceneLook &look [[buffer(1)]])
{
    const uint x = (uint)in.position.x;
    return look.picture.sample(look.s, in.uv) * look.tint + look.more[x % 4] * 0.25f + look.many[(look.which + x / 4) % 3].read(uint2(in.uv * 8)) * 0.25f;
}
// A fragment function that writes a texture of an argument buffer, and one at a level
struct SceneInto {
    texture2d<float, access::write> into;
    texture2d<float, access::write> levels;
};
fragment float4 scene_writes_arguments(ArgumentVaryings in [[stage_in]], constant SceneInto &w [[buffer(0)]])
{
    const uint2 at = uint2(in.position.xy);
    const float4 c = float4(float(at.x) / 64, float(at.y) / 64, 0.5f, 1);
    w.into.write(c, at);
    const uint level = at.y < 32 ? 0 : at.y < 48 ? 1 : 2;
    if (at.x < (32u >> level) && at.y - (level == 0 ? 0 : level == 1 ? 32 : 48) < (32u >> level)) w.levels.write(c.yxzw, uint2(at.x, at.y & ((32u >> level) - 1)), level);
    return c;
}

// All levels and slices of textures of each kind, whose sizes and count the kernel asks for
static float4 written(uint3 at, uint level, uint slice)
{
    return float4(at.x * 7 % 256, at.y * 5 % 256, (at.z * 40 + slice * 13) % 256, 255 - level * 30) / 255;
}
kernel void scene_writes_levels(texture2d<float, access::write> t [[texture(0)]], device uint4 *sizes [[buffer(0)]], uint3 at [[thread_position_in_grid]])
{
    for (uint level = 0; level < t.get_num_mip_levels(); level++) {
        if (at.x < t.get_width(level) && at.y < t.get_height(level) && at.z == 0) t.write(written(at, level, 0), at.xy, level);
        if (all(at == 0)) sizes[level] = uint4(t.get_width(level), t.get_height(level), t.get_num_mip_levels(), 0);
    }
}
kernel void scene_writes_array(texture2d_array<float, access::write> t [[texture(0)]], device uint4 *sizes [[buffer(0)]], uint3 at [[thread_position_in_grid]])
{
    for (uint level = 0; level < t.get_num_mip_levels(); level++) {
        if (at.x < t.get_width(level) && at.y < t.get_height(level) && at.z < t.get_array_size()) t.write(written(at, level, at.z), at.xy, at.z, level);
        if (all(at == 0)) sizes[level] = uint4(t.get_width(level), t.get_height(level), t.get_num_mip_levels(), t.get_array_size());
    }
}
kernel void scene_writes_cube(texturecube<float, access::write> t [[texture(0)]], device uint4 *sizes [[buffer(0)]], uint3 at [[thread_position_in_grid]])
{
    for (uint level = 0; level < t.get_num_mip_levels(); level++) {
        if (at.x < t.get_width(level) && at.y < t.get_height(level) && at.z < 6) t.write(written(at, level, at.z), at.xy, at.z, level);
        if (all(at == 0)) sizes[level] = uint4(t.get_width(level), t.get_height(level), t.get_num_mip_levels(), 0);
    }
}
kernel void scene_writes_cubes(texturecube_array<float, access::write> t [[texture(0)]], device uint4 *sizes [[buffer(0)]], uint3 at [[thread_position_in_grid]])
{
    for (uint level = 0; level < t.get_num_mip_levels(); level++) {
        if (at.x < t.get_width(level) && at.y < t.get_height(level) && at.z < 6 * t.get_array_size())
            t.write(written(at, level, at.z), at.xy, at.z % 6, at.z / 6, level);
        if (all(at == 0)) sizes[level] = uint4(t.get_width(level), t.get_height(level), t.get_num_mip_levels(), t.get_array_size());
    }
}
kernel void scene_writes_volume(texture3d<float, access::write> t [[texture(0)]], device uint4 *sizes [[buffer(0)]], uint3 at [[thread_position_in_grid]])
{
    for (uint level = 0; level < t.get_num_mip_levels(); level++) {
        if (at.x < t.get_width(level) && at.y < t.get_height(level) && at.z < t.get_depth(level)) t.write(written(at, level, 0), at, level);
        if (all(at == 0)) sizes[level] = uint4(t.get_width(level), t.get_height(level), t.get_num_mip_levels(), t.get_depth(level));
    }
}
kernel void scene_writes_line(texture1d<float, access::write> t [[texture(0)]], texture1d_array<float, access::write> a [[texture(1)]],
                              device uint4 *sizes [[buffer(0)]], uint3 at [[thread_position_in_grid]])
{
    if (at.x < t.get_width() && at.y == 0) t.write(written(at, 0, 0), at.x);
    if (at.x < a.get_width() && at.y < a.get_array_size()) a.write(written(at, 0, at.y), at.x, at.y);
    if (all(at == 0)) sizes[0] = uint4(t.get_width(), a.get_width(), a.get_array_size(), 0);
}
// One of several textures that are written, by the thread, and a level of it that is known; and one read and written
struct SceneMany {
    array<texture2d<float, access::write>, 3> many;
    texture2d<uint, access::read_write> counts;
};
kernel void scene_writes_many(constant SceneMany &a [[buffer(1)]], device uint4 *sizes [[buffer(0)]], uint3 at [[thread_position_in_grid]])
{
    const uint which = (at.x + at.y) % 3;
    a.many[which].write(written(at, 1, which), at.xy / 2, 1);
    a.many[(which + 1) % 3].write(written(at, 0, which), at.xy);
    a.counts.write(a.counts.read(at.xy) * 3 + at.x, at.xy);
    if (all(at == 0)) sizes[0] = uint4(a.many[1].get_width(1), a.many[2].get_num_mip_levels(), a.counts.get_width(), is_null_texture(a.counts));
}
// Pixels of all the formats that a texture may be written in. The numbers lie far enough from a step to the next byte that a rounding of
// one's own does not reach it.
kernel void scene_writes_formats(array<texture2d<float, access::write>, 12> plain [[texture(0)]], array<texture2d<uint, access::write>, 10> whole [[texture(12)]],
                                 array<texture2d<int, access::write>, 9> with_sign [[texture(22)]], uint2 at [[thread_position_in_grid]])
{
    const float4 small = (float4(at.x, at.y, at.x ^ at.y, (at.x + at.y) / 2) * 1024 + 128) / 32768;
    for (uint k = 0; k < 6; k++) plain[k].write(small, at);                             // without a sign
    for (uint k = 6; k < 10; k++) plain[k].write(small * 2 - 1, at);                    // with one
    for (uint k = 10; k < 12; k++) plain[k].write(floor(small * 64) * 0.25f, at);       // floats of few bits
    for (uint k = 0; k < 10; k++) whole[k].write(uint4(at.x, at.y, at.x * at.y, at.x + 1) * (at.y < 16 ? 1 : 70000), at);
    for (uint k = 0; k < 9; k++) with_sign[k].write(int4(at.x, at.y, at.x * at.y, at.x + 1) * (at.y < 16 ? -1 : 70000) * (at.x < 8 ? 1 : -1), at);
}

// A buffer's elements as a texture in both functions, one that the fragment function writes, and how often each pixel was drawn over
vertex ArgumentVaryings scene_lines_vertex(uint id [[vertex_id]], uint instance [[instance_id]], texture_buffer<float> places [[texture(5)]])
{
    ArgumentVaryings out;
    out.position = float4(places.read(id + 6 * instance).xy, 0.5f, 1);
    out.uv = places.read(id + 6 * instance).zw;
    out.instance = instance;
    return out;
}
fragment float4 scene_lines(ArgumentVaryings in [[stage_in]], texture_buffer<half> colours [[texture(0)]], texture_buffer<float, access::write> into [[texture(1)]],
                            texture2d<uint, access::read_write> over [[texture(2)]])
{
    const uint2 at = uint2(in.position.xy);
    const float4 c = float4(colours.read((at.x / 4 + at.y / 4 * 16 + in.instance * 5) % colours.get_width()));
    into.write(c.yzxw, at.y * 64 + at.x + 4096 * in.instance);
    over.atomic_fetch_add(at, 1 + in.instance);
    return c;
}
// A fragment function that writes into all the other shapes; what is not set is not there, and what is written there goes nowhere
fragment float4 scene_writes_shapes(ArgumentVaryings in [[stage_in]], texture3d<float, access::write> deep [[texture(0)]],
                                    texture2d_array<float, access::write> sheets [[texture(1)]], texturecube<float, access::write> cube [[texture(2)]],
                                    texture1d<float, access::write> line [[texture(3)]], texture3d<float, access::write> half_beyond [[texture(4)]],
                                    texture3d<float, access::write> none [[texture(9)]], texture2d_array<float, access::write> none_either [[texture(10)]])
{
    const uint2 at = uint2(in.position.xy);
    const float4 c = float4(float(at.x) / 64, float(at.y) / 64, 0.5f, 1);
    deep.write(c, uint3(at % 16, at.x / 16 + at.y / 16 * 4));
    if (at.x < 32 && at.y < 32) sheets.write(c.zxyw, at / 2, at.x % 2 + at.y % 2 * 2);
    if (at.x < 48 && at.y < 32) cube.write(c.yzxw, at % 16, at.x / 16 + at.y / 16 * 3);
    if (at.y == 5) line.write(c, at.x);
    if (at.x < 32) half_beyond.write(c.wxyz, uint3(at % 16, at.x / 16 + (at.y < 16 ? 0 : at.y / 16 + 3))); // and beyond its end
    if (!is_null_texture(none)) none.write(c, uint3(at, 3));
    if (!is_null_texture(none_either)) none_either.write(c, at, 1);
    return float4(is_null_texture(none), is_null_texture(none_either), is_null_texture(deep), float(deep.get_depth() + sheets.get_array_size() + cube.get_width() + line.get_width()) / 255);
}
// Textures of a heap, out of an argument buffer, one read and one written, and the same texture at two places
struct SceneHeap {
    texture2d<float> from;
    texture2d<float, access::write> to;
    texture2d<float> again;
    device uint4 *sizes;
};
kernel void scene_heap(constant SceneHeap &a [[buffer(1)]], device uint4 *sizes [[buffer(0)]], uint2 at [[thread_position_in_grid]])
{
    a.to.write(a.from.read(at).zyxw * 0.5f + a.again.read(uint2(31 - at.x, at.y)) * 0.5f, at);
    if (all(at == 0)) sizes[0] = uint4(a.from.get_width(), a.to.get_height(), a.again.get_num_mip_levels(), 0);
}

// SIMD groups and quad groups in threadgroups of any size, also cut by the grid's edge. A SIMD group has 32 threads on this Mac and 16 on
// V3D, so the kernel works out itself what must come, and writes a bit for each thing that did: 4095 is all of them
static uint3 threadAt(uint k, uint3 size) { return uint3(k % size.x, k / size.x % size.y, k / (size.x * size.y)); }
static uint placeOf(uint3 at, uint3 grid) { return at.x + grid.x * (at.y + grid.y * at.z); }
kernel void scene_lanes(device uint *out [[buffer(0)]], const device uint *in [[buffer(1)]], uint3 at [[thread_position_in_grid]], uint3 grid [[threads_per_grid]],
                        uint3 local [[thread_position_in_threadgroup]], uint3 size [[threads_per_threadgroup]], uint3 whole [[dispatch_threads_per_threadgroup]],
                        uint3 which [[threadgroup_position_in_grid]], uint index [[thread_index_in_threadgroup]], uint lane [[thread_index_in_simdgroup]],
                        uint group [[simdgroup_index_in_threadgroup]], uint width [[threads_per_simdgroup]], uint groups [[simdgroups_per_threadgroup]],
                        uint corner [[thread_index_in_quadgroup]], uint square [[quadgroup_index_in_threadgroup]], uint squares [[quadgroups_per_threadgroup]],
                        uint wholeGroups [[dispatch_simdgroups_per_threadgroup]], uint wholeSquares [[dispatch_quadgroups_per_threadgroup]])
{
    const uint3 begin = which * whole;
    const uint threads = size.x * size.y * size.z, wanted = whole.x * whole.y * whole.z;
    const uint first = index - lane, last = min(first + min(width, 64u), threads), one = index - corner, end = min(one + 4, threads);
    const uint mine = in[placeOf(at, grid)];
    uint right = 0;
    right |= uint(all(at == begin + local) && all(size == min(whole, grid - begin)) && all(local == threadAt(index, size))) << 0;
    right |= uint(index == group * width + lane && lane < width && groups == (threads + width - 1) / width && wholeGroups == (wanted + width - 1) / width) << 1;
    right |= uint(index == square * 4 + corner && corner < 4 && squares == (threads + 3) / 4 && wholeSquares == (wanted + 3) / 4) << 2;
    uint sum = 0, before = 0, most = 0, odd = 0, there = 0;
    for (uint k = first; k < last; k++) {
        const uint v = in[placeOf(begin + threadAt(k, size), grid)];
        sum += v; before += k < index ? v : 0; most = max(most, v); odd |= (v & 1) << (k - first); there |= 1u << (k - first);
    }
    right |= uint(simd_sum(mine) == sum && simd_max(mine) == most) << 3;
    right |= uint(simd_prefix_exclusive_sum(mine) == before && simd_prefix_inclusive_sum(mine) == before + mine) << 4;
    right |= uint(uint(ulong(simd_vote::vote_t(simd_active_threads_mask()))) == there && uint(ulong(simd_vote::vote_t(simd_ballot((mine & 1) != 0)))) == odd) << 5;
    const bool full = last - first == width;
    right |= uint(simd_all(mine <= most) && simd_any(mine == most) && simd_ballot(true).all() == full && simd_active_threads_mask().any() && !simd_ballot(false).any()) << 6;
    const uint ahead = simd_shuffle_down(mine, 1), behind = simd_shuffle_up(mine, 1);
    right |= uint((index + 1 >= last || ahead == in[placeOf(begin + threadAt(index + 1, size), grid)]) &&
                  (index == first || behind == in[placeOf(begin + threadAt(index - 1, size), grid)])) << 7;
    const uint start = in[placeOf(begin + threadAt(first, size), grid)];
    right |= uint(simd_broadcast_first(mine) == start && simd_broadcast(mine, 0) == start && simd_is_first() == (index == first)) << 8;
    uint four = 0, among = 0, bits = 0;
    for (uint k = one; k < end; k++) {
        const uint v = in[placeOf(begin + threadAt(k, size), grid)];
        four += v; among += k < index ? v : 0; bits |= 1u << (k - one);
    }
    right |= uint(quad_sum(mine) == four && quad_prefix_exclusive_sum(mine) == among) << 9;
    right |= uint(uint(ulong(quad_vote::vote_t(quad_active_threads_mask()))) == bits && quad_ballot(true).all() == (end - one == 4) && quad_all(true)) << 10;
    const uint own = in[placeOf(begin + threadAt(one, size), grid)];
    right |= uint(quad_broadcast(mine, 0) == own && quad_broadcast_first(mine) == own && quad_is_first() == (index == one)) << 11;
    out[placeOf(at, grid)] = right;
}

// The same with barriers of the threadgroup, to which the threads beyond the grid come too, and one that only some SIMD groups come to
kernel void scene_lanes_met(device uint *out [[buffer(0)]], const device uint *in [[buffer(1)]], threadgroup uint *seen [[threadgroup(0)]],
                            uint3 at [[thread_position_in_grid]], uint3 grid [[threads_per_grid]], uint3 size [[threads_per_threadgroup]], uint3 whole [[dispatch_threads_per_threadgroup]],
                            uint3 which [[threadgroup_position_in_grid]], uint index [[thread_index_in_threadgroup]], uint lane [[thread_index_in_simdgroup]],
                            uint group [[simdgroup_index_in_threadgroup]], uint width [[threads_per_simdgroup]], uint corner [[thread_index_in_quadgroup]])
{
    const uint3 begin = which * whole;
    const uint threads = size.x * size.y * size.z;
    const uint first = index - lane, last = min(first + min(width, 64u), threads), one = index - corner, end = min(one + 4, threads);
    const uint mine = in[placeOf(at, grid)];
    seen[index] = mine;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    uint sum = 0, before = 0, there = 0, four = 0, everything = 0;
    for (uint k = 0; k < threads && k < 256; k++) {
        const uint v = seen[k];
        everything += v;
        if (k >= first && k < last) { sum += v; before += k < index ? v : 0; there |= 1u << (k - first); }
        if (k >= one && k < end) { four += v; }
    }
    uint right = uint(simd_sum(mine) == sum) | uint(simd_prefix_exclusive_sum(mine) == before) << 1 | uint(quad_sum(mine) == four) << 2;
    right |= uint(uint(ulong(simd_vote::vote_t(simd_active_threads_mask()))) == there && simd_all(true) && simd_ballot(true).all() == (last - first == width)) << 3;
    right |= uint(simd_min(mine) <= mine && simd_product(1u) == 1 && simd_and(~0u) == ~0u && simd_or(0u) == 0 && simd_broadcast_first(index) == first) << 4;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    seen[index] = mine * 3;
    if ((group & 1) == 0) {
        simdgroup_barrier(mem_flags::mem_threadgroup);
        const uint other = first + (lane ^ 1);
        right |= uint(other >= last || seen[other] == in[placeOf(begin + threadAt(other, size), grid)] * 3) << 5;
    } else {
        right |= 1 << 5;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    // a sum over all: each SIMD group's into its first thread's place, then these
    const uint part = simd_sum(mine);
    seen[index] = simd_is_first() ? part : 0;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    uint total = 0;
    for (uint k = 0; k < threads && k < 256; k++) {
        total += seen[k];
    }
    out[placeOf(at, grid)] = right | uint(total == everything) << 6;
}

// Quad groups in a fragment function: the pixel and the three others of its square, the triangle's own or helpers beside its edge. Red has a
// bit for each thing that came as it must; green the pixels of the square that are the triangle's; blue what comes where only the
// square's second and third go, alpha what comes after some pixels were given up
static uint pixelValue(uint2 at) { return at.x * 5 + at.y * 77 + (at.x ^ at.y) % 3; }
static uint4 squares(uint2 at, uint corner, uint lane, uint width)
{
    const uint2 base = at & ~1u;
    const uint mine = pixelValue(at), a = pixelValue(base), b = pixelValue(base + uint2(1, 0)), c = pixelValue(base + uint2(0, 1)), d = pixelValue(base + 1);
    uint right = uint(corner == (at.x & 1) + (at.y & 1) * 2 && lane < width && lane % 4 == corner);
    right |= uint(quad_sum(mine) == a + b + c + d && quad_max(mine) == max(max(a, b), max(c, d))) << 1;
    right |= uint(uint(ulong(quad_vote::vote_t(quad_active_threads_mask()))) == 15 && quad_all(mine >= a) && quad_any(mine == d)) << 2;
    right |= uint(quad_broadcast(mine, 0) == a && quad_broadcast(mine, 1) == b && quad_broadcast(mine, 2) == c && quad_broadcast(mine, 3) == d) << 3;
    right |= uint(quad_shuffle_xor(mine, 1) == pixelValue(at ^ uint2(1, 0)) && quad_shuffle_xor(mine, 2) == pixelValue(at ^ uint2(0, 1)) && quad_broadcast_first(mine) == a) << 4;
    right |= uint(quad_prefix_exclusive_sum(mine) == (corner > 0 ? a : 0) + (corner > 1 ? b : 0) + (corner > 2 ? c : 0) && quad_is_first() == (corner == 0)) << 5;
    const ulong running = ulong(simd_vote::vote_t(simd_active_threads_mask()));
    right |= uint(simd_sum(1u) == popcount(running) && simd_prefix_exclusive_sum(1u) == popcount(running & ((1ul << lane) - 1)) && simd_broadcast_first(lane) == ctz(running)) << 6;
    right |= uint((running >> (lane - corner) & 15) == 15 && simd_shuffle(mine, ushort(lane ^ 3)) == pixelValue(at ^ 1) && simd_max(mine) >= max(max(a, b), max(c, d))) << 7;
    uint4 out = uint4(right, uint(ulong(quad_vote::vote_t(quad_ballot(!simd_is_helper_thread())))), 0, 0);
    if (((at.x ^ at.y) & 1) != 0) {
        out.z = uint(ulong(quad_vote::vote_t(quad_active_threads_mask()))) | uint(quad_sum(mine) == b + c) << 4 | uint(quad_all(true)) << 5 | uint(quad_is_first()) << 6;
    }
    return out;
}
fragment uint4 scene_squares(Varyings in [[stage_in]], uint corner [[thread_index_in_quadgroup]], uint lane [[thread_index_in_simdgroup]], uint width [[threads_per_simdgroup]])
{
    return squares(uint2(in.position.xy), corner, lane, width);
}
fragment uint4 scene_squares_left(Varyings in [[stage_in]], uint corner [[thread_index_in_quadgroup]], uint lane [[thread_index_in_simdgroup]], uint width [[threads_per_simdgroup]])
{
    const uint2 at = uint2(in.position.xy);
    uint4 out = squares(at, corner, lane, width);
    out.y = 0;      // this Mac's compiler gives pixels up before it asks which are helpers, though the function does it after
    if ((at.x * 3 + at.y) % 5 == 0) {
        discard_fragment();
    }
    const uint all = pixelValue(at & ~1u) + pixelValue((at & ~1u) + uint2(1, 0)) + pixelValue((at & ~1u) + uint2(0, 1)) + pixelValue(at | 1);
    out.w = uint(ulong(quad_vote::vote_t(quad_active_threads_mask()))) | uint(quad_sum(pixelValue(at)) == all) << 4 | uint(ulong(quad_vote::vote_t(quad_ballot(!simd_is_helper_thread())))) << 5;
    return out;
}

// Quad groups after turns and branches of which each pixel takes its own: a helper beside the triangle's edge goes on in a loop when the
// triangle's pixels of its square have left it, and takes branches that none of them takes
static uint pixelTurns(uint2 at)
{
    const uint turns = pixelValue(at) % 23;
    uint v = at.x + 1;
    for (uint k = 0; k < 23; k++) {
        v = v * 1664525 + 1013904223;
        if (k == turns) {
            break;
        }
    }
    return v >> 8;
}
fragment uint4 scene_squares_turns(Varyings in [[stage_in]])
{
    const uint2 at = uint2(in.position.xy), base = at & ~1u;
    const uint mine = pixelTurns(at) & 0xffff;
    uint four[4];
    for (uint k = 0; k < 4; k++) {
        four[k] = pixelTurns(base + uint2(k & 1, k >> 1)) & 0xffff;
    }
    const uint right = uint(quad_sum(mine) == four[0] + four[1] + four[2] + four[3])
        | uint(quad_broadcast(mine, 0) == four[0] && quad_broadcast(mine, 1) == four[1] && quad_broadcast(mine, 2) == four[2] && quad_broadcast(mine, 3) == four[3]) << 1;
    // a branch that is long enough to be jumped over where no pixel of the triangle takes it
    float other = 1;
    if (mine % 5 == 0) {
        other = sin(float(mine)) + cos(float(mine) * 0.5f) + sqrt(float(mine)) + 7;
    }
    uint bits = 0;
    for (uint k = 0; k < 4; k++) {
        bits |= uint((quad_shuffle(other, ushort(k)) != 1) == (four[k] % 5 == 0)) << k;
    }
    return uint4(right, bits, mine, 1);
}

// The same of how such a value changes from pixel to pixel: in this pixel's row or in the other of its square
fragment uint4 scene_slopes_turns(Varyings in [[stage_in]])
{
    const uint2 at = uint2(in.position.xy), base = at & ~1u;
    const float slope = dfdx(float(pixelTurns(at) & 0xffff));
    float four[4];
    for (uint k = 0; k < 4; k++) {
        four[k] = float(pixelTurns(base + uint2(k & 1, k >> 1)) & 0xffff);
    }
    return uint4(slope == four[1] - four[0] || slope == four[3] - four[2], at, 1);
}

// Places in a constant buffer that are one for all pixels that are left, when the first ones of the SIMD group are left out
fragment uint4 scene_places_left(Varyings in [[stage_in]], device const uint *places [[buffer(0)]], constant uint *values [[buffer(1)]], texture2d<uint> table [[texture(0)]])
{
    const uint2 at = uint2(in.position.xy);
    if (((at.x >> 1) + (at.y >> 1) * 3) % 5 < 2) {
        discard_fragment();
    }
    const uint read = values[places[3] & 63], first = simd_broadcast_first(at.x), found = values[first & 63];
    const uint texel = table.read(uint2(2, 1)).x; // a square of pixels that is left out gets none, and it may be the first
    return uint4(read, found == (first & 63) * 7 + 1, values[simd_max(places[5]) & 63], values[texel & 63]);
}

// The first thread of a SIMD group is the first of all that run, a pixel beside the triangle's edge too
fragment uint4 scene_first(Varyings in [[stage_in]], uint lane [[thread_index_in_simdgroup]])
{
    const uint running = uint(ulong(simd_vote::vote_t(simd_active_threads_mask())));
    return uint4(simd_is_first() == (lane == ctz(running)), simd_sum(uint(simd_is_first())), simd_broadcast_first(lane) == ctz(running), 1);
}

// Loops that go on until the threads of a group together have found something. They end for SIMD groups and quad groups of nothing but
// threads beyond the grid too, which come to the barrier. (If they did not, the GPU would hang: here each ends after 100000 turns, and
// tools/linux-gpu.sh looks at the time.)
kernel void scene_lanes_end(device uint *out [[buffer(0)]], threadgroup uint *seen [[threadgroup(0)]], uint at [[thread_position_in_grid]],
                            uint index [[thread_index_in_threadgroup]], uint lane [[thread_index_in_simdgroup]])
{
    seen[index] = at;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    uint right = 0;
#define TURNS(bit, found) { uint k = 0; for (uint v = lane; k < 100000 && !(found); k++) { v++; } right |= uint(k <= 40) << bit; }
    TURNS(0, simd_max(v) >= 40)
    TURNS(1, quad_max(int(v)) >= 40)
    TURNS(2, simd_any(v >= 40))
    TURNS(3, quad_any(v >= 40))
    TURNS(4, simd_all(v >= 40))
    TURNS(5, simd_sum(uint(v >= 40)) != 0)
    TURNS(6, ulong(simd_vote::vote_t(simd_ballot(v >= 40))) != 0)
    TURNS(7, simd_max(float(v)) >= 40)
    out[at] = right;
}

// Colours for formats of a high range: each pixel's own from a buffer, or a triangle's; as floats, which some GPUs round in another way than halves
fragment float4 scene_listed(Varyings in [[stage_in]], constant float4 *colours [[buffer(0)]])
{
    const uint2 at = uint2(in.position.xy);
    return colours[at.y * 64 + at.x];
}

fragment half4 scene_listed_half(Varyings in [[stage_in]], constant float4 *colours [[buffer(0)]])
{
    const uint2 at = uint2(in.position.xy);
    return half4(colours[at.y * 64 + at.x]);
}

// Half of what is there, its channels turned by one, and its alpha, which is 1 where the format has none
fragment float4 scene_turned(Varyings in [[stage_in]], float4 under [[color(0)]])
{
    return float4(under.g * 0.5, under.b * 0.5, under.r * 0.5 * under.a, 0);
}

// A window (tools/scenes.m windowScenes): a texture over the picture, its colour as it comes, with an alpha of 1, or with the alpha kept from 0
// to 1. "whole": the same times a number out of a buffer, which is 1 and which the compiler does not know:
// so the program calculates with 32-bit floats and gives the picture those.
#define WINDOW(name, given)                                                                                                                     \
    fragment float4 scene_window_##name(Varyings in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]],                    \
                                        constant float4 &place [[buffer(0)]])                                                                    \
    {                                                                                                                                           \
        const float4 c = t.sample(s, in.position.xy * place.xy + place.zw);                                                                     \
        return given;                                                                                                                           \
    }                                                                                                                                           \
    fragment float4 scene_window_##name##_whole(Varyings in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]],            \
                                                constant float4 &place [[buffer(0)]], constant float &one [[buffer(1)]])                         \
    {                                                                                                                                           \
        const float4 c = t.sample(s, in.position.xy * place.xy + place.zw) * one;                                                               \
        return given;                                                                                                                           \
    }
WINDOW(plain, c)
WINDOW(opaque, float4(c.rgb, 1))
WINDOW(clamped, float4(c.rgb, saturate(c.a)))

// Green where two pictures are the same to the bit, red elsewhere
fragment float4 scene_window_same(Varyings in [[stage_in]], texture2d<float> a [[texture(0)]], texture2d<float> b [[texture(1)]])
{
    const uint2 at = uint2(in.position.xy);
    return all(a.read(at) == b.read(at)) ? float4(0, 1, 0, 1) : float4(1, 0, 0, 1);
}

// What the GPU makes of 16-bit floats when it stores them in 10 bits a channel (tools/scenes.m floatScenes): green where it is the nearest number,
// red where it is not. In the middle between two: green and blue if it is the upper one, green and half of blue if the lower.
fragment float4 scene_tens(Varyings in [[stage_in]], texture2d<float> given [[texture(0)]], texture2d<float> stored [[texture(1)]])
{
    const uint2 at = uint2(in.position.xy);
    const float4 most(1023, 1023, 1023, 3), exact = given.read(at) * most, is = rint(stored.read(at) * most);
    const bool4 middle = fract(exact) == 0.5f, nearest = abs(is - exact) < 0.5f || (middle && abs(is - exact) == 0.5f);
    return all(nearest) ? float4(0, 1, any(middle && is > exact) ? 1.0f : any(middle) ? 0.5f : 0.0f, 1) : float4(1, 0, 0, 1);
}

// Stencil values out of the function: a texture's, as OpenGL's copies of a stencil have it
struct StencilOnly {
    uint stencil [[stencil]];
};

fragment StencilOnly scene_stencil_copy(Varyings in [[stage_in]], texture2d<uint> from [[texture(0)]])
{
    return {from.read(uint2(in.position.xy)).x};
}

// With a colour and a depth of its own, and with pixels that it gives up. (A short: its upper bits are not the stencil's.)
struct StencilDepth {
    float4 colour [[color(0)]];
    float depth [[depth(any)]];
    ushort stencil [[stencil]];
};

fragment StencilDepth scene_stencil_depth(Varyings in [[stage_in]], texture2d<uint> from [[texture(0)]])
{
    const uint4 value = from.read(uint2(in.position.xy));
    if (value.x % 5 == 0) {
        discard_fragment();
    }
    return {in.colour, float(value.x ^ 0x55) / 256 * in.colour.w, ushort(value.x + 0x100)};
}

// A colour beside it: which of several primitives was the last
struct StencilColour {
    float4 colour [[color(0)]];
    uint stencil [[stencil]];
};

fragment StencilColour scene_stencil_colour(Varyings in [[stage_in]])
{
    return {in.colour, uint(round(in.colour.x * 255))};
}

// Another for each sample
fragment StencilColour scene_stencil_samples(Varyings in [[stage_in]], texture2d<uint> from [[texture(0)]], uint sample [[sample_id]])
{
    return {in.colour, from.read(uint2(in.position.xy)).x + sample * 77};
}

// One value for all
fragment StencilColour scene_stencil_same(Varyings in [[stage_in]])
{
    return {in.colour, 0x35};
}

// Every pixel is counted once, and leaves its value
fragment StencilColour scene_stencil_stores(Varyings in [[stage_in]], device atomic_uint &count [[buffer(0)]], device uint *seen [[buffer(1)]])
{
    const uint2 at = uint2(in.position.xy);
    const uint value = (at.x * 7 + at.y * 3) & 255;
    atomic_fetch_add_explicit(&count, 1, memory_order_relaxed);
    seen[at.y * 64 + at.x] = value;
    return {in.colour, value};
}

// ---- patches (tools/scenes.m, tessellationScenes): a surface over control points, once by Metal's tessellation and once as the driver is to draw it: as an ordinary
// vertex function that is handed a point of a divided patch and the patch's record, and fetches everything else itself. Both have the same body.
struct PatchView {
    float4x4 look;        // for the terrain
    float2 offset;        // of all patches, in the picture's own numbers
    float hills;          // how high the terrain is
    uint layers, viewports; // not 0: every second instance goes to the second
};

struct PatchOut {
    float4 position [[position]];
    float4 colour;
    uint4 ids [[flat]];       // [[patch_id]], [[instance_id]], [[base_instance]], and how many control points a patch has
    uint primitive [[flat]];  // the stand-in's [[primitive_id]]
};

struct PatchLayersOut {
    float4 position [[position]];
    float4 colour;
    uint layer [[render_target_array_index]];
    uint viewport [[viewport_array_index]];
};

struct PatchPoint {
    float3 at;
    float4 colour;
    float2 lean;
};

// Nothing at whole numbers, 1 between them. Made of products alone: the sine of one GPU is not that of another
static float hill(float x)
{
    const float f = fract(x), g = f * (1 - f);
    return 16 * g * g;
}

static float power(float x, uint n)
{
    float all = 1;
    for (uint i = 0; i < n; i++) {
        all *= x;
    }
    return all;
}

// How much control point `i` of `n` counts at a place in the patch: corners alone, of 3 and 4 (and what is beyond them does not count), or Bezier's of the third degree
// in rows, of 10 and 16
static float weight(uint i, uint n, bool quad, float3 w)
{
    if (n < 10) {
        return quad ? (i == 0 ? (1 - w.x) * (1 - w.y) : i == 1 ? w.x * (1 - w.y) : i == 2 ? w.x * w.y : i == 3 ? (1 - w.x) * w.y : 0) : i < 3 ? w[i] : 0;
    }
    const float ways[4] = {1, 3, 3, 1};
    if (quad) {
        const uint a = i % 4, b = i / 4;
        return ways[a] * power(w.x, a) * power(1 - w.x, 3 - a) * ways[b] * power(w.y, b) * power(1 - w.y, 3 - b);
    }
    // rows of 4, 3, 2 and 1
    const uint row = i < 4 ? 0 : i < 7 ? 1 : i < 9 ? 2 : 3, a = i - (row == 0 ? 0 : row == 1 ? 4 : row == 2 ? 7 : 9), b = 3 - row - a;
    const float factorial[4] = {1, 1, 2, 6};
    return 6 / (factorial[a] * factorial[b] * factorial[row]) * power(w.y, a) * power(w.x, b) * power(w.z, row);
}

// The colour and the depth go up and down between the corners, so that a picture shows where the patch is cut: nothing of it is seen at the border of two triangles, where
// GPUs may differ on a pixel. A fifth control point, which no corner of the patch needs, only colours it
static PatchOut patch_surface(thread const PatchPoint *p, uint n, bool quad, float3 w, float4 tint, float4 shift, uint4 ids, constant PatchView &view)
{
    float3 at = 0;
    float4 colour = 0;
    float2 lean = 0;
    for (uint i = 0; i < n; i++) {
        const float much = weight(i, n, quad, w);
        at += much * p[i].at;
        colour += much * p[i].colour;
        lean += much * p[i].lean;
    }
    if (n == 5) {
        colour = mix(colour, p[4].colour, 0.5f);
    }
    const float up = hill(2 * w.x + 0.3f * w.y), across = hill(3 * w.y + 0.1f);
    PatchOut out;
    out.position = float4(at.xy + shift.xy + view.offset, at.z + shift.z + 0.005f * up + 0.005f * across * lean.x, 1);
    out.colour = float4(colour.rgb * tint.rgb * (0.6f + 0.15f * up + 0.15f * across + 0.1f * lean.y * up), 1);
    out.ids = ids;
    out.primitive = 0;
    return out;
}

static PatchLayersOut patch_choose(PatchOut in, constant PatchView &view)
{
    return {in.position, in.colour, view.layers != 0 ? in.ids.y & 1 : 0, view.viewports != 0 ? in.ids.y & 1 : 0};
}

struct PatchPointIn {
    float3 at [[attribute(0)]];
    float4 colour [[attribute(1)]];
    float2 lean [[attribute(2)]];
};

struct PatchIn {
    patch_control_point<PatchPointIn> points;
    float4 tint [[attribute(5)]];
    float4 shift [[attribute(6)]];
};

static PatchOut patch_given(PatchIn in, uint n, bool quad, float3 w, uint4 ids, constant PatchView &view)
{
    PatchPoint p[16];
    for (uint i = 0; i < n; i++) {
        p[i] = {in.points[i].at, in.points[i].colour, in.points[i].lean};
    }
    return patch_surface(p, n, quad, w, in.tint, in.shift, ids, view);
}

// As it is mostly written: everything comes by [[stage_in]]
[[patch(quad, 4)]] vertex PatchOut patch_quad(PatchIn in [[stage_in]], float2 at [[position_in_patch]], constant PatchView &view [[buffer(1)]])
{
    return patch_given(in, 4, true, float3(at, 0), 0, view);
}

[[patch(triangle, 3)]] vertex PatchOut patch_tri(PatchIn in [[stage_in]], float3 at [[position_in_patch]], constant PatchView &view [[buffer(1)]])
{
    return patch_given(in, 3, false, at, 0, view);
}

[[patch(quad, 16)]] vertex PatchOut patch_quad_curved(PatchIn in [[stage_in]], float2 at [[position_in_patch]], constant PatchView &view [[buffer(1)]])
{
    return patch_given(in, 16, true, float3(at, 0), 0, view);
}

[[patch(triangle, 10)]] vertex PatchOut patch_tri_curved(PatchIn in [[stage_in]], float3 at [[position_in_patch]], constant PatchView &view [[buffer(1)]])
{
    return patch_given(in, 10, false, at, 0, view);
}

// With all numbers that there are. (Metal's own compiler ends itself over an [[instance_id]] of 16 bits that is handed on like this.)
[[patch(quad, 4)]] vertex PatchOut patch_quad_numbers(PatchIn in [[stage_in]], float2 at [[position_in_patch]], constant PatchView &view [[buffer(1)]], uint patch [[patch_id]],
                                                      uint instance [[instance_id]], uint base [[base_instance]])
{
    return patch_given(in, 4, true, float3(at, 0), uint4(patch, instance, base, in.points.size()), view);
}

[[patch(triangle, 3)]] vertex PatchOut patch_tri_numbers(PatchIn in [[stage_in]], float3 at [[position_in_patch]], constant PatchView &view [[buffer(1)]], ushort patch [[patch_id]],
                                                         uint instance [[instance_id]], uint base [[base_instance]])
{
    return patch_given(in, 3, false, at, uint4(patch, instance, base, in.points.size()), view);
}

// How many control points the draw says that a patch has. In the function itself Metal's compiler puts in the number that stands there, in one that it calls it does not
[[gnu::noinline]] static uint patch_said(PatchIn in)
{
    return in.points.size();
}

[[patch(quad, 4)]] vertex PatchOut patch_quad_said(PatchIn in [[stage_in]], float2 at [[position_in_patch]], constant PatchView &view [[buffer(1)]])
{
    return patch_given(in, min(patch_said(in), 5u), true, float3(at, 0), 0, view);
}

[[patch(triangle, 3)]] vertex PatchOut patch_tri_said(PatchIn in [[stage_in]], float3 at [[position_in_patch]], constant PatchView &view [[buffer(1)]])
{
    return patch_given(in, min(patch_said(in), 5u), false, at, 0, view);
}

// For any number of control points
[[patch(quad)]] vertex PatchOut patch_quad_any(PatchIn in [[stage_in]], float2 at [[position_in_patch]], constant PatchView &view [[buffer(1)]])
{
    return patch_given(in, min(uint(in.points.size()), 5u), true, float3(at, 0), 0, view);
}

[[patch(triangle)]] vertex PatchOut patch_tri_any(PatchIn in [[stage_in]], float3 at [[position_in_patch]], constant PatchView &view [[buffer(1)]])
{
    return patch_given(in, min(uint(in.points.size()), 5u), false, at, 0, view);
}

[[patch(quad, 4)]] vertex PatchLayersOut patch_quad_layers(PatchIn in [[stage_in]], float2 at [[position_in_patch]], constant PatchView &view [[buffer(1)]], uint instance [[instance_id]])
{
    return patch_choose(patch_given(in, 4, true, float3(at, 0), uint4(0, instance, 0, 0), view), view);
}

[[patch(triangle, 3)]] vertex PatchLayersOut patch_tri_layers(PatchIn in [[stage_in]], float3 at [[position_in_patch]], constant PatchView &view [[buffer(1)]],
                                                              uint instance [[instance_id]])
{
    return patch_choose(patch_given(in, 3, false, at, uint4(0, instance, 0, 0), view), view);
}

// Without [[stage_in]]: the function reads the buffers itself, by the numbers of the patch and of the instance
struct PatchBytes { // as tools/scenes.m writes them
    packed_float3 at;
    uint colour;
    uint lean;
};

static PatchPoint patch_read(const device uchar *from)
{
    const PatchBytes bytes = *(const device PatchBytes *)from;
    return {float3(bytes.at), unpack_unorm4x8_to_float(bytes.colour), unpack_snorm2x16_to_float(bytes.lean)};
}

static PatchOut patch_memory(const device uchar *points, const device float4 *tints, const device float4 *shifts, uint n, float3 w, uint patch, uint instance, constant PatchView &view)
{
    PatchPoint p[16];
    for (uint i = 0; i < n; i++) {
        p[i] = patch_read(points + 20 * (n * patch + i));
    }
    return patch_surface(p, n, n == 4, w, tints[patch], shifts[instance], 0, view);
}

[[patch(quad, 4)]] vertex PatchOut patch_quad_memory(const device uchar *points [[buffer(0)]], constant PatchView &view [[buffer(1)]], const device float4 *tints [[buffer(2)]],
                                                     const device float4 *shifts [[buffer(3)]], float2 at [[position_in_patch]], uint patch [[patch_id]], uint instance [[instance_id]])
{
    return patch_memory(points, tints, shifts, 4, float3(at, 0), patch, instance, view);
}

[[patch(triangle, 3)]] vertex PatchOut patch_tri_memory(const device uchar *points [[buffer(0)]], constant PatchView &view [[buffer(1)]], const device float4 *tints [[buffer(2)]],
                                                        const device float4 *shifts [[buffer(3)]], float3 at [[position_in_patch]], uint patch [[patch_id]], uint instance [[instance_id]])
{
    return patch_memory(points, tints, shifts, 3, at, patch, instance, view);
}

// Colours of every kind of format, of which each patch shows another one; the stand-in has them as four bytes
struct PatchFormatsPoint {
    float3 at [[attribute(0)]];
    half4 bgra [[attribute(1)]];
    float2 lean [[attribute(2)]];
    half3 halves [[attribute(3)]];
    float4 tens [[attribute(4)]];
    ushort4 bytes [[attribute(7)]];
    int3 shorts [[attribute(8)]];
    uint words [[attribute(9)]];
    float3 small [[attribute(10)]];
    float3 shared [[attribute(11)]];
    float one [[attribute(12)]];
};

struct PatchFormatsIn {
    patch_control_point<PatchFormatsPoint> points;
    float4 tint [[attribute(5)]];
    float4 shift [[attribute(6)]];
};

static PatchOut patch_formats(PatchFormatsIn in, uint n, bool quad, float3 w, uint patch, constant PatchView &view)
{
    PatchPoint p[16];
    for (uint i = 0; i < n; i++) {
        const PatchFormatsPoint from = in.points[i];
        const uint kind = patch % 8;
        const float3 colour = kind == 0 ? float3(from.bgra.rgb) : kind == 1 ? float3(from.halves) : kind == 2 ? from.tens.rgb : kind == 3 ? float3(from.bytes.xyz) / 4
            : kind == 4 ? float3(from.shorts) / -4 : kind == 5 ? float3(uint3(from.words, from.words >> 8, from.words >> 16) & 255) / 4 : kind == 6 ? from.small : from.shared;
        p[i] = {from.at, float4(colour, 1) * from.one, from.lean};
    }
    return patch_surface(p, n, quad, w, in.tint, in.shift, 0, view);
}

[[patch(quad, 4)]] vertex PatchOut patch_quad_formats(PatchFormatsIn in [[stage_in]], float2 at [[position_in_patch]], constant PatchView &view [[buffer(1)]], uint patch [[patch_id]])
{
    return patch_formats(in, 4, true, float3(at, 0), patch, view);
}

[[patch(triangle, 3)]] vertex PatchOut patch_tri_formats(PatchFormatsIn in [[stage_in]], float3 at [[position_in_patch]], constant PatchView &view [[buffer(1)]], uint patch [[patch_id]])
{
    return patch_formats(in, 3, false, at, patch, view);
}

// A landscape of noise in several sizes, seen from above: a control point is one place, and all else is worked out
static float noise_at(int2 at)
{
    uint n = uint(at.x) * 0x9e3779b1u ^ uint(at.y) * 0x85ebca77u;
    n = (n ^ n >> 15) * 0xc2b2ae3du;
    return float((n ^ n >> 13) & 1023) / 1023;
}

static float terrain_height(float2 at)
{
    float height = 0, much = 0.5f;
    for (uint octave = 0; octave < 4; octave++) {
        const float2 whole = floor(at), f = at - whole, s = f * f * (3 - 2 * f);
        const int2 cell = int2(whole);
        height += much * mix(mix(noise_at(cell), noise_at(cell + int2(1, 0)), s.x), mix(noise_at(cell + int2(0, 1)), noise_at(cell + int2(1, 1)), s.x), s.y);
        at = at * 2 + 17;
        much /= 2;
    }
    return height;
}

static PatchOut terrain_surface(float3 at, constant PatchView &view)
{
    const float2 wide = at.xz * 0.6f;
    const float height = terrain_height(wide), slope = terrain_height(wide + float2(0.25f, 0)) - height;
    PatchOut out;
    out.position = view.look * float4(at.x, at.y + view.hills * height, at.z, 1);
    out.colour = float4(0.2f + 0.5f * height, 0.3f + 0.5f * slope, 0.8f - 0.5f * height, 1);
    out.ids = 0;
    out.primitive = 0;
    return out;
}

struct TerrainPoint {
    float4 at [[attribute(0)]];
};

[[patch(quad, 4)]] vertex PatchOut patch_quad_terrain(patch_control_point<TerrainPoint> p [[stage_in]], float2 at [[position_in_patch]], constant PatchView &view [[buffer(1)]])
{
    return terrain_surface(mix(mix(p[0].at, p[1].at, at.x), mix(p[3].at, p[2].at, at.x), at.y).xyz, view);
}

[[patch(triangle, 3)]] vertex PatchOut patch_tri_terrain(patch_control_point<TerrainPoint> p [[stage_in]], float3 at [[position_in_patch]], constant PatchView &view [[buffer(1)]])
{
    return terrain_surface((p[0].at * at.x + p[1].at * at.y + p[2].at * at.z).xyz, view);
}

fragment float4 patch_colour(PatchOut in [[stage_in]])
{
    return in.colour;
}

static float4 patch_painted(uint4 ids, uint primitive)
{
    return float4(ids.x * 14, ids.y * 30 + ids.z * 7, primitive * 14, 55 + ids.w * 40) / 255;
}

fragment float4 patch_numbers(PatchOut in [[stage_in]], uint primitive [[primitive_id]])
{
    return patch_painted(in.ids, primitive);
}

// ---- the stand-in
struct DividedIn {
    float2 at [[attribute(0)]];
    uint4 record [[attribute(1)]]; // struct BroadcomV3D71PatchRecord
};

struct DividedFetches { // what the driver's compiler knows of a pipeline and a draw, as numbers
    uint points, eachPatch, said;   // how many control points are read, how many lie between two patches, and how many the function hears of
    uint indexBytes;
    uint pointStride, tintStride, shiftStride;
    uint tintStep, shiftRate;       // 0: one for all
};

static uint divided_index(constant DividedFetches &how, const device uchar *indices, uint element)
{
    return how.indexBytes == 2 ? ((const device ushort *)indices)[element] : how.indexBytes == 4 ? ((const device uint *)indices)[element] : element;
}

static PatchOut divided(DividedIn in, bool quad, constant PatchView &view, constant DividedFetches &how, const device uchar *points, const device uchar *tints,
                        const device uchar *shifts, const device uchar *indices)
{
    PatchPoint p[16];
    for (uint i = 0; i < how.points; i++) {
        p[i] = patch_read(points + how.pointStride * divided_index(how, indices, in.record.x * how.eachPatch + i));
    }
    const uint base = in.record.z - in.record.w;
    const float4 tint = *(const device float4 *)(tints + how.tintStride * in.record.x * how.tintStep);
    const float4 shift = *(const device float4 *)(shifts + how.shiftStride * (base + in.record.w / how.shiftRate));
    PatchOut out = patch_surface(p, how.points, quad, float3(in.at, quad ? 0 : 1 - in.at.x - in.at.y), tint, shift, uint4(in.record.x, in.record.z, base, how.said), view);
    out.primitive = in.record.y;
    return out;
}

vertex PatchOut divided_quad(DividedIn in [[stage_in]], constant PatchView &view [[buffer(1)]], constant DividedFetches &how [[buffer(4)]], const device uchar *points [[buffer(0)]],
                             const device uchar *tints [[buffer(2)]], const device uchar *shifts [[buffer(3)]], const device uchar *indices [[buffer(5)]])
{
    return divided(in, true, view, how, points, tints, shifts, indices);
}

vertex PatchOut divided_tri(DividedIn in [[stage_in]], constant PatchView &view [[buffer(1)]], constant DividedFetches &how [[buffer(4)]], const device uchar *points [[buffer(0)]],
                            const device uchar *tints [[buffer(2)]], const device uchar *shifts [[buffer(3)]], const device uchar *indices [[buffer(5)]])
{
    return divided(in, false, view, how, points, tints, shifts, indices);
}

vertex PatchLayersOut divided_quad_layers(DividedIn in [[stage_in]], constant PatchView &view [[buffer(1)]], constant DividedFetches &how [[buffer(4)]],
                                          const device uchar *points [[buffer(0)]], const device uchar *tints [[buffer(2)]], const device uchar *shifts [[buffer(3)]],
                                          const device uchar *indices [[buffer(5)]])
{
    return patch_choose(divided(in, true, view, how, points, tints, shifts, indices), view);
}

vertex PatchLayersOut divided_tri_layers(DividedIn in [[stage_in]], constant PatchView &view [[buffer(1)]], constant DividedFetches &how [[buffer(4)]],
                                         const device uchar *points [[buffer(0)]], const device uchar *tints [[buffer(2)]], const device uchar *shifts [[buffer(3)]],
                                         const device uchar *indices [[buffer(5)]])
{
    return patch_choose(divided(in, false, view, how, points, tints, shifts, indices), view);
}

vertex PatchOut divided_quad_terrain(DividedIn in [[stage_in]], constant PatchView &view [[buffer(1)]], const device float4 *points [[buffer(0)]])
{
    const device float4 *p = points + 4 * in.record.x;
    return terrain_surface(mix(mix(p[0], p[1], in.at.x), mix(p[3], p[2], in.at.x), in.at.y).xyz, view);
}

vertex PatchOut divided_tri_terrain(DividedIn in [[stage_in]], constant PatchView &view [[buffer(1)]], const device float4 *points [[buffer(0)]])
{
    const device float4 *p = points + 3 * in.record.x;
    return terrain_surface((p[0] * in.at.x + p[1] * in.at.y + p[2] * (1 - in.at.x - in.at.y)).xyz, view);
}

fragment float4 divided_numbers(PatchOut in [[stage_in]])
{
    return patch_painted(in.ids, in.primitive);
}

// What the functions above leave out: numbers together with layers, viewports, views and planes; attributes that function constants take away; numbers put aside
struct PlacedOut {
    float4 position [[position]];
    float4 colour;
    uint4 ids [[flat]];
    float clip [[clip_distance]] [2];
    uint layer [[render_target_array_index]];
    uint viewport [[viewport_array_index]];
};
struct PlacedPlain {
    float4 position [[position]];
    float4 colour;
    uint4 ids [[flat]];
    uint layer [[render_target_array_index]];
    uint viewport [[viewport_array_index]];
};
constant bool placed_has_tint [[function_constant(50)]];
constant bool placed_has_lean [[function_constant(51)]];
constant bool placed_no_lean = !placed_has_lean;
constant uint placed_shift [[function_constant(52)]];
struct PlacedPointIn {
    float3 at [[attribute(0)]];
    float4 colour [[attribute(1)]];
    float2 lean [[attribute(2), function_constant(placed_has_lean)]];
    float2 other [[attribute(9), function_constant(placed_no_lean)]];
};
struct PlacedIn {
    patch_control_point<PlacedPointIn> points;
    float4 tint [[attribute(5), function_constant(placed_has_tint)]];
    float4 shift [[attribute(6)]];
};
static PatchOut placed_given(PatchIn in, uint n, bool quad, float3 w, uint patch, uint instance, uint base, constant PatchView &view)
{
    return patch_given(in, n, quad, w, uint4(patch, instance, base, 0), view);
}
#define PLACED(NAME, PATCH, PLACE, N, QUAD, WIDE) \
[[patch PATCH]] vertex PlacedPlain patch_##NAME##_places(PatchIn in [[stage_in]], PLACE at [[position_in_patch]], constant PatchView &view [[buffer(1)]], uint patch [[patch_id]], uint instance [[instance_id]], uint base [[base_instance]]) \
{ const PatchOut o = placed_given(in, N, QUAD, WIDE, patch, instance, base, view); return {o.position, o.colour, o.ids, patch & 1, instance & 1}; } \
[[patch PATCH]] vertex PlacedOut patch_##NAME##_clips(PatchIn in [[stage_in]], PLACE at [[position_in_patch]], constant PatchView &view [[buffer(1)]], uint patch [[patch_id]], uint instance [[instance_id]], uint base [[base_instance]]) \
{ const PatchOut o = placed_given(in, N, QUAD, WIDE, patch, instance, base, view); return {o.position, o.colour, o.ids, {at.x - 0.23f, 0.81f - at.y}, patch & 1, instance & 1}; } \
[[patch PATCH]] vertex PlacedPlain patch_##NAME##_views(PatchIn in [[stage_in]], PLACE at [[position_in_patch]], constant PatchView &view [[buffer(1)]], uint patch [[patch_id]], uint instance [[instance_id]], uint base [[base_instance]], ushort which [[amplification_id]]) \
{ PatchOut o = placed_given(in, N, QUAD, WIDE, patch, instance, base, view); o.position.x += 0.03f * which; o.ids.z = which * 3; return {o.position, o.colour, o.ids, 0, 0}; } \
[[patch PATCH]] vertex PatchOut patch_##NAME##_constants(PlacedIn in [[stage_in]], PLACE at [[position_in_patch]], constant PatchView &view [[buffer(1)]], uint patch [[patch_id]], uint instance [[instance_id]]) \
{ PatchPoint p[16]; for (uint i = 0; i < N; i++) { p[i] = {in.points[(i + placed_shift) % N].at, in.points[i].colour, placed_has_lean ? in.points[i].lean : in.points[i].other}; } \
  return patch_surface(p, N, QUAD, WIDE, placed_has_tint ? in.tint : float4(1), in.shift, uint4(patch, instance, 0, 0), view); }
#define SPILL(NAME, PATCH, PLACE, N, QUAD, WIDE) \
[[patch PATCH]] vertex PatchOut patch_##NAME##_spill(PatchIn in [[stage_in]], PLACE at [[position_in_patch]], constant PatchView &view [[buffer(1)]], uint patch [[patch_id]], uint instance [[instance_id]]) \
{ float4 v[48]; for (uint k = 0; k < 48; k++) { v[k] = in.points[(k + patch) % N].colour * (0.5f + 0.01f * ((k * 13 + instance) % 48)); } \
  float4 sum = 0; uint at_ = patch; for (uint k = 0; k < 48; k++) { at_ = (at_ * 5 + 7 + k) % 48; sum += v[at_]; v[(at_ + 3) % 48] = sum * 0.02f; } \
  PatchOut o = patch_given(in, N, QUAD, WIDE, uint4(patch, instance, 0, 0), view); o.colour = float4(fract(sum.rgb * 0.05f), 1); return o; }
SPILL(quad, (quad, 4), float2, 4, true, float3(at, 0))
SPILL(tri, (triangle, 3), float3, 3, false, at)
PLACED(quad, (quad, 4), float2, 4, true, float3(at, 0))
PLACED(tri, (triangle, 3), float3, 3, false, at)
struct PlacedSeen { uint4 ids [[flat]]; };
fragment float4 placed_numbers(PlacedSeen in [[stage_in]], uint primitive [[primitive_id]]) { return patch_painted(in.ids, primitive); }
fragment float4 placed_only(uint primitive [[primitive_id]]) { return float4(primitive * 14, 0, 0, 255) / 255; }
fragment float4 placed_places(uint primitive [[primitive_id]], uint layer [[render_target_array_index]], uint viewport [[viewport_array_index]]) { return float4(primitive * 14, layer * 100, viewport * 100, 255) / 255; }
struct PlacedColour { float4 colour; };
fragment float4 placed_colour(PlacedColour in [[stage_in]]) { return in.colour; }

// Whole numbers in the buffers that the functions take as floats, as they are: 200 is 200.0. The same with the GPU's own attributes, without patches
struct WholesIn {
    float3 at [[attribute(0)]];
    float4 bytes [[attribute(1)]];
    half2 shorts [[attribute(2)]];
};
struct WholesPatch {
    patch_control_point<WholesIn> points;
    float4 tint [[attribute(5)]];
    float4 shift [[attribute(6)]];
};
static float4 wholes_colour(WholesIn in) { return float4(in.bytes.rgb / 255 * (0.75f + 0.25f * float2(in.shorts) / 4096).xyx, 1); }
static PatchOut wholes_given(WholesPatch in, uint n, bool quad, float3 w, constant PatchView &view)
{
    PatchPoint p[4];
    for (uint i = 0; i < n; i++) {
        p[i] = {in.points[i].at, wholes_colour(in.points[i]), 0};
    }
    return patch_surface(p, n, quad, w, in.tint, in.shift, 0, view);
}
[[patch(quad, 4)]] vertex PatchOut patch_quad_wholes(WholesPatch in [[stage_in]], float2 at [[position_in_patch]], constant PatchView &view [[buffer(1)]])
{
    return wholes_given(in, 4, true, float3(at, 0), view);
}
[[patch(triangle, 3)]] vertex PatchOut patch_tri_wholes(WholesPatch in [[stage_in]], float3 at [[position_in_patch]], constant PatchView &view [[buffer(1)]])
{
    return wholes_given(in, 3, false, at, view);
}
struct WholesOut {
    float4 position [[position]];
    float4 colour;
};
struct WholesVertex {
    float2 at [[attribute(0)]];       // pixels, in bytes
    float4 unsigned4 [[attribute(1)]];
    float3 signed3 [[attribute(2)]];
    half2 shorts [[attribute(3)]];
    float one [[attribute(4)]];
    uint2 whole [[attribute(5)]];     // and some that stay what they are
};
vertex WholesOut wholes_vertex(WholesVertex in [[stage_in]])
{
    const float4 colour = float4(in.unsigned4.xyz / 255 + in.signed3 / 512, 1);
    return {float4(in.at.x / 64 - 1, 1 - in.at.y / 64, 0.5f, 1), float4(colour.r, colour.g + in.shorts.x / 4096, colour.b + in.one / 65535 + (float(in.shorts.y) + in.whole.x - in.whole.y) / 4096, in.unsigned4.w / 200)};
}

// The group "attributes": a vertex function may name its attributes by any number to 30 and use all of them, and the GPU fetches 16. Each triangle shows
// one, whose number is in a15.
struct ManyOut {
    float4 position [[position]];
    float4 colour;
};
struct ManyAttributes {
    float2 a0 [[attribute(0)]];
    float3 a1 [[attribute(1)]];
    float4 a2 [[attribute(2)]];
    float4 a3 [[attribute(3)]];
    float4 a4 [[attribute(4)]];
    half4 a5 [[attribute(5)]];
    half2 a6 [[attribute(6)]];
    float a7 [[attribute(7)]];
    uint4 a8 [[attribute(8)]];
    float2 a9 [[attribute(9)]];
    float4 a10 [[attribute(10)]];
    float4 a11 [[attribute(11)]];
    float4 a12 [[attribute(12)]];
    float3 a13 [[attribute(13)]];
    float3 a14 [[attribute(14)]];
    uint2 a15 [[attribute(15)]];
    float4 a16 [[attribute(16)]];
    float4 a17 [[attribute(17)]];
    float4 a18 [[attribute(18)]];
    float3 a19 [[attribute(19)]];
    float4 a20 [[attribute(20)]];
    float4 a21 [[attribute(21)]];
    int2 a22 [[attribute(22)]];
    half4 a23 [[attribute(23)]];
    float4 a24 [[attribute(24)]];
    float4 a25 [[attribute(25)]];
    float4 a26 [[attribute(26)]];
    float3 a27 [[attribute(27)]];
    float3 a28 [[attribute(28)]];
    half3 a29 [[attribute(29)]];
    uint a30 [[attribute(30)]];
};
static float4 many_shown(ManyAttributes in)
{
    switch (in.a15.x) {
    case 0: return float4(float2(in.a0), 0, 1);
    case 1: return float4(float3(in.a1), 1);
    case 2: return float4(in.a2);
    case 3: return float4(in.a3);
    case 4: return float4(in.a4) / 2 + 0.5f;
    case 5: return float4(in.a5);
    case 6: return float4(float2(in.a6), 0, 1);
    case 7: return float4(float(in.a7), 0, 0, 1);
    case 8: return float4(in.a8) / 255;
    case 9: return float4(float2(in.a9) / 2 + 0.5f, 0, 1);
    case 10: return float4(in.a10);
    case 11: return float4(in.a11);
    case 12: return float4(in.a12);
    case 13: return float4(float3(in.a13), 1);
    case 14: return float4(float3(in.a14), 1);
    case 15: return float4(float2(in.a15) / 255, 0, 1);
    case 16: return float4(in.a16);
    case 17: return float4(in.a17);
    case 18: return float4(in.a18);
    case 19: return float4(float3(in.a19), 1);
    case 20: return float4(in.a20);
    case 21: return float4(in.a21);
    case 22: return float4(float2(in.a22) / 512 + 0.5f, 0, 1);
    case 23: return float4(in.a23);
    case 24: return float4(in.a24);
    case 25: return float4(in.a25);
    case 26: return float4(in.a26);
    case 27: return float4(float3(in.a27), 1);
    case 28: return float4(float3(in.a28) / 256 + 0.5f, 1);
    case 29: return float4(float3(in.a29), 1);
    default: return float4(float(in.a30) / 255, 0, 0, 1);
    }
}
vertex ManyOut attributes_all(ManyAttributes in [[stage_in]], uint n [[instance_id]], uint first [[base_instance]])
{
    // (a quarter of a pixel beside the pixels' middles, so that no GPU's rounding decides what is drawn)
    // the place takes of those that the GPU fetches last and of those that it does not: the program that sorts the triangles needs them too
    const float2 at = in.a0 + float2(floor(in.a24.x * 3), (n - first) * 42 + floor(in.a21.y * 3)) + 0.25f;
    return {float4(at.x / 64 - 1, 1 - at.y / 64, 0.25f + float(in.a29.x) / 16 + in.a16.y / 16, 1), many_shown(in)};
}
// Sixteen of them, and none that the GPU cannot fetch: all that is to be done is to count them anew
struct SomeAttributes {
    float2 a0 [[attribute(0)]];
    float4 a3 [[attribute(3)]], a12 [[attribute(12)]];
    uint2 a15 [[attribute(15)]];
    float4 a16 [[attribute(16)]], a17 [[attribute(17)]], a18 [[attribute(18)]];
    float3 a19 [[attribute(19)]];
    float4 a20 [[attribute(20)]], a21 [[attribute(21)]];
    int2 a22 [[attribute(22)]];
    float4 a24 [[attribute(24)]];
    float3 a27 [[attribute(27)]], a28 [[attribute(28)]];
    half3 a29 [[attribute(29)]];
    uint a30 [[attribute(30)]];
};
vertex ManyOut attributes_some(SomeAttributes in [[stage_in]], uint n [[instance_id]], uint first [[base_instance]])
{
    const float2 at = in.a0 + float2(floor(in.a24.x * 3), (n - first) * 42 + floor(in.a21.y * 3)) + 0.25f;
    float4 colour;
    switch (in.a15.x) {
    case 0: colour = float4(float2(in.a0), 0, 1); break;
    case 3: colour = float4(in.a3); break;
    case 12: colour = float4(in.a12); break;
    case 15: colour = float4(float2(in.a15) / 255, 0, 1); break;
    case 16: colour = float4(in.a16); break;
    case 17: colour = float4(in.a17); break;
    case 18: colour = float4(in.a18); break;
    case 19: colour = float4(float3(in.a19), 1); break;
    case 20: colour = float4(in.a20); break;
    case 21: colour = float4(in.a21); break;
    case 22: colour = float4(float2(in.a22) / 512 + 0.5f, 0, 1); break;
    case 24: colour = float4(in.a24); break;
    case 27: colour = float4(float3(in.a27), 1); break;
    case 28: colour = float4(float3(in.a28) / 256 + 0.5f, 1); break;
    case 29: colour = float4(float3(in.a29), 1); break;
    default: colour = float4(float(in.a30) / 255, 0, 0, 1); break;
    }
    return {float4(at.x / 64 - 1, 1 - at.y / 64, 0.25f + float(in.a29.x) / 16 + in.a16.y / 16, 1), colour};
}

// The group "barycentric": fragment functions that ask where in their triangle they are, with the perspective and without it
struct CornerAttributes {
    float2 at [[attribute(0)]];
    float w [[attribute(1)]];
    float4 colour [[attribute(2)]];
    float2 moved [[attribute(3)]]; // by instance
};
static ManyOut corner_placed(CornerAttributes in, uint v, uint base)
{
    const float2 at = in.at + in.moved;
    return {float4(at.x / 64 - 1, 1 - at.y / 64, 0.25f + float(v % 5) / 16, 1) * in.w, float4(in.colour.xy, float((v - base) % 4) / 3, in.colour.w)};
}
vertex ManyOut corner_vertex(CornerAttributes in [[stage_in]], uint v [[vertex_id]], uint base [[base_vertex]])
{
    return corner_placed(in, v, base);
}
// (a branch by what is in a buffer: the driver may have a program for each)
vertex ManyOut corner_chosen(CornerAttributes in [[stage_in]], uint v [[vertex_id]], uint base [[base_vertex]], constant uint &which [[buffer(3)]])
{
    ManyOut out = corner_placed(in, v, base);
    if (which == 7) {
        out.colour = out.colour.wzyx;
        out.position.y -= 0.5f * in.w;
    }
    return out;
}
struct CornerPorts {
    ManyOut out;
    uint port [[viewport_array_index]];
};
vertex CornerPorts corner_ports(CornerAttributes in [[stage_in]], uint v [[vertex_id]], uint base [[base_vertex]])
{
    return {corner_placed(in, v, base), v / 3 % 2};
}
struct CornerPoints {
    ManyOut out;
    float size [[point_size]];
};
vertex CornerPoints corner_sized(CornerAttributes in [[stage_in]], uint v [[vertex_id]], uint base [[base_vertex]])
{
    return {corner_placed(in, v, base), 1};
}
struct CornerIn {
    float4 colour;
};
// (Each of those with the perspective takes something else that has it, too. An M4 Max does not divide by 1/w for a function that asks for nothing but the
// place: it is told the place without the perspective, over w. This driver does.)
fragment float4 corner_colour(CornerIn in [[stage_in]], float3 place [[barycentric_coord]])
{
    return float4(place, in.colour.x);
}
fragment float4 corner_linear(float3 place [[barycentric_coord, center_no_perspective]])
{
    return float4(place, 1);
}
fragment float4 corner_first(CornerIn in [[stage_in]], float place [[barycentric_coord]])
{
    return float4(place, in.colour.x, 1, 1);
}
fragment float4 corner_both(CornerIn in [[stage_in]], float2 place [[barycentric_coord]], float3 linear [[barycentric_coord, center_no_perspective]])
{
    return float4(place.x, linear.y, in.colour.z, in.colour.x / 2 + linear.z / 2);
}

// The group "centre": where a fragment is said to be, which is the middle of its pixel for each sample, and its depth is that of the middle
struct CentreVaryings { float4 position [[position]]; float2 middle [[center_no_perspective]]; };
fragment float4 scene_centre_plain(CentreVaryings in [[stage_in]], uint covered [[sample_mask]], device float4 *to [[buffer(1)]])
{
    to[uint(in.position.y) * 64 + uint(in.position.x)] = float4(in.position.xyz, covered);
    return 1;
}
fragment float4 scene_centre_samples(CentreVaryings in [[stage_in]], uint sample [[sample_id]], device float4 *to [[buffer(1)]])
{
    to[(uint(in.position.y) * 64 + uint(in.position.x)) * 4 + sample] = in.position;
    return 1;
}
fragment float4 scene_centre_place(CentreVaryings in [[stage_in]], uint sample [[sample_id]], device float4 *to [[buffer(1)]])
{
    const float2 own = in.position.xy + get_sample_position(sample) - 0.5; // as programs from SPIR-V work it out
    to[(uint(own.y) * 64 + uint(own.x)) * 4 + sample] = float4(own, in.position.z, in.position.w);
    return 1;
}
vertex CentreVaryings scene_centre(uint i [[vertex_id]], constant float4 *places [[buffer(0)]])
{
    return {places[i], places[i].xy};
}

// The group "shifts": how far beside its place a texture is sampled, by a number that is known only when the function runs
static int3 shifts_of(float4 position) { const int2 p = int2(position.xy); return {p.x % 16 - 8, p.y % 16 - 8, p.x / 16 + p.y / 16 * 4 - 8}; }
fragment float4 scene_shifts_deep(Varyings in [[stage_in]], texture3d<float> t [[texture(0)]], sampler s [[sampler(0)]], constant float4 &at [[buffer(0)]])
{
    return t.sample(s, at.xyz, level(at.w), shifts_of(in.position));
}
fragment float4 scene_shifts_deep_known(Varyings in [[stage_in]], texture3d<float> t [[texture(0)]], sampler s [[sampler(0)]], constant float4 &at [[buffer(0)]])
{
    const int3 by = shifts_of(in.position);
    return by.y & 1 ? t.sample(s, at.xyz + float3(by.xyz) / 16, level(at.w), int3(-8, 7, 3)) : t.sample(s, at.xyz + float3(by.xyz) / 16, level(at.w), int3(5, -6, -7));
}
fragment float4 scene_shifts_flat(Varyings in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], constant float4 &at [[buffer(0)]])
{
    const int3 by = shifts_of(in.position);
    return by.z & 1 ? t.sample(s, at.xy + float(by.z) / 16, level(at.w), by.xy) : t.gather(s, at.xy + float(by.z) / 16, by.xy);
}
fragment float4 scene_shifts_layers(Varyings in [[stage_in]], texture2d_array<float> t [[texture(0)]], sampler s [[sampler(0)]], constant float4 &at [[buffer(0)]])
{
    const int3 by = shifts_of(in.position);
    return t.sample(s, at.xy, uint(by.z + 8) / 4, level(at.w), by.xy);
}

// A point of a size that the buffer says, one in each place of 8 x 8; where in the point a fragment is tells how large the point is
struct SizedPoint { float4 position [[position]]; float size [[point_size]]; };
vertex SizedPoint scene_sized(uint i [[vertex_id]], constant float *sizes [[buffer(0)]])
{
    return {float4(0, 0, 0.5f, 1), sizes[i]};
}
fragment float4 scene_sized_place(SizedPoint in [[stage_in]], float2 at [[point_coord]])
{
    return float4(at, length(fwidth(at)), 1);
}

// What an attachment with its alpha apart holds, read and given back in part (tools/scenes.m, planeScenes), and one beside another
fragment float4 scene_planes_fetch(Varyings in [[stage_in]], float4 under [[color(0)]], constant float4 *colours [[buffer(0)]])
{
    const float4 own = colours[uint(in.position.y) * 64 + uint(in.position.x)];
    return float4(under.b, own.g > 0.5 ? under.g : own.g, under.r * under.a, 1 - under.a);
}

struct PlanesBeside {
    float4 first [[color(0)]], second [[color(1)]];
};

fragment PlanesBeside scene_planes_beside(Varyings in [[stage_in]], constant float4 *colours [[buffer(0)]])
{
    const float4 own = colours[uint(in.position.y) * 64 + uint(in.position.x)];
    return {own.bgra, own};
}

// A table of 20,480 bytes: more than a function's start fills, so that a V3D's program has it in its own memory
#define TABLED_1(k) (((k) * 2654435761u) >> 12)
#define TABLED_4(k) TABLED_1(k), TABLED_1((k) + 1), TABLED_1((k) + 2), TABLED_1((k) + 3)
#define TABLED_16(k) TABLED_4(k), TABLED_4((k) + 4), TABLED_4((k) + 8), TABLED_4((k) + 12)
#define TABLED_64(k) TABLED_16(k), TABLED_16((k) + 16), TABLED_16((k) + 32), TABLED_16((k) + 48)
#define TABLED_256(k) TABLED_64(k), TABLED_64((k) + 64), TABLED_64((k) + 128), TABLED_64((k) + 192)
#define TABLED_1024(k) TABLED_256(k), TABLED_256((k) + 256), TABLED_256((k) + 512), TABLED_256((k) + 768)
constant uint kTabled[5120] = {TABLED_1024(0u), TABLED_1024(1024u), TABLED_1024(2048u), TABLED_1024(3072u), TABLED_1024(4096u)};

vertex Varyings tabled_vertex(Vertex in [[stage_in]], uint id [[vertex_id]])
{
    Varyings out;
    out.position = float4(in.position, 1);
    out.colour = float4(kTabled[id * 13 % 5120], kTabled[5119 - id], kTabled[(id + 2500) % 5120], 1048576) / 1048576;
    return out;
}

// `which` decides a way and is a place in the table: a program for one content of the buffer has the number itself
fragment float4 tabled_fragment(Varyings in [[stage_in]], constant uint &which [[buffer(0)]])
{
    const uint at = uint(in.position.y) * 64 + uint(in.position.x);
    float4 v = float4(kTabled[at], kTabled[(at * 7 + which) % 5120], 0, 1);
    if (which < 4) {
        v.z = kTabled[which * 1000];
    } else if (kTabled[which] & 1) {
        v.z = kTabled[5119 - at % 16];
    }
    return v;
}

// Arguments that stand outside of the functions, which both have: the vertex function's buffer 1 and the fragment function's
constant float4 *constant gBoundList [[buffer(1)]];
constant uint *constant gBoundStep [[buffer(2)]];

vertex Varyings bound_vertex(Vertex in [[stage_in]], uint id [[vertex_id]])
{
    Varyings out;
    out.position = float4(in.position, 1);
    out.colour = float4(gBoundList[id * *gBoundStep % 64].xyz, 1);
    return out;
}

fragment float4 bound_fragment(Varyings in [[stage_in]])
{
    const uint2 at = uint2(in.position.xy);
    return gBoundList[(at.x + at.y * *gBoundStep) % 64] + float4(0, 0, at.x, 0);
}

// Draws and dispatches of lists of commands (tools/scenes.m, listScenes, listedKernelScenes)
struct ListedVertex {
    packed_float3 position;
    packed_float4 colour;
};

vertex Varyings scene_commanded(uint i [[vertex_id]], uint n [[instance_id]], const device ListedVertex *in [[buffer(0)]], constant float2 &step [[buffer(1)]])
{
    Varyings out;
    out.position = float4(float3(in[i].position) + float3(step * float(n), 0), 1);
    out.colour = float4(in[i].colour);
    return out;
}

kernel void scene_commanded_kernel(device uint *out [[buffer(0)]], const device uint *in [[buffer(1)]], threadgroup uint *space [[threadgroup(0)]],
                                uint2 at [[thread_position_in_grid]], uint2 grid [[threads_per_grid]], uint2 group [[threadgroup_position_in_grid]],
                                uint inside [[thread_index_in_threadgroup]], uint2 wide [[threads_per_threadgroup]])
{
    const uint i = at.y * grid.x + at.x, all = wide.x * wide.y;
    space[inside] = in[i & 63] * 3 + i;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    out[i & 255] = space[(inside + 1) % all] + group.x * 1000 + group.y * 100000;
}

kernel void scene_commanded_other(device uint *out [[buffer(0)]], const device uint *in [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    out[i & 255] = in[(i * 5) & 63] ^ (i << 8);
}

struct CommandedPixel {
    uint number;
    half4 colour;
};

/// The size of the image block shows in the numbers, and a wrong one also in what the threads read of each other
kernel void scene_commanded_block(imageblock<CommandedPixel, imageblock_layout_explicit> block, device uint *out [[buffer(0)]], const device uint *in [[buffer(1)]],
                                  ushort2 at [[thread_position_in_threadgroup]], ushort2 wide [[threads_per_threadgroup]], uint2 group [[threadgroup_position_in_grid]],
                                  uint inside [[thread_index_in_threadgroup]])
{
    const uint i = (group.y * 2 + group.x) * wide.x * wide.y + inside;
    block.data(at)->number = in[(i * 3) & 63] + i;
    block.data(at)->colour = half4(half(inside));
    threadgroup_barrier(mem_flags::mem_threadgroup_imageblock);
    const threadgroup_imageblock CommandedPixel *other = block.data(ushort2(wide.x - 1 - at.x, wide.y - 1 - at.y));
    out[i & 255] = other->number * 7 + uint(other->colour.w) + block.get_width() * 1000 + block.get_height() * 100000;
}
