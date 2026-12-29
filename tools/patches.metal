// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// patches.metal: functions that run after tessellation, for tools/patches.m. Each is there twice, made of one body: as a program writes it, for the
// driver's compiler; and as one that writes down what it was given and what it gave, for this Mac's own GPU.
#include <metal_stdlib>
using namespace metal;

// what all of them give: every number of 32 bits, so that each shows alone
struct Given {
    float4 at [[position]]; float4 f4; float3 f3; float4 h4; uint4 u4 [[flat]]; int4 i4 [[flat]]; uint2 us2 [[flat]]; int3 s3 [[flat]];
    float4 pf4; float2 pf2; uint3 pu3 [[flat]]; int2 ps2 [[flat]]; float ph; uint4 ids [[flat]];
};
struct Said { uint patch, instance, base; float at[3]; uint words[44]; };

template <typename T> static void put(thread uint *&to, T v, int n) { for (int k = 0; k < n; k++) *to++ = as_type<uint>(v[k]); }
static void say(Given g, uint patch, uint instance, uint base, float3 place, device atomic_uint *count, device Said *said)
{
    const uint n = atomic_fetch_add_explicit(count, 1, memory_order_relaxed);
    if (n >= 4096) return;
    Said s = {patch, instance, base, {place.x, place.y, place.z}, {}}; thread uint *to = s.words;
    put(to, g.at, 4); put(to, g.f4, 4); put(to, g.f3, 3); put(to, g.h4, 4); put(to, g.u4, 4); put(to, g.i4, 4); put(to, g.us2, 2); put(to, g.s3, 3);
    put(to, g.pf4, 4); put(to, g.pf2, 2); put(to, g.pu3, 3); put(to, g.ps2, 2); *to++ = as_type<uint>(g.ph); put(to, g.ids, 4);
    said[n] = s;
}

// a pixel that depends on every one of them
fragment float4 everyone(Given g [[stage_in]], uint primitive [[primitive_id]])
{
    return g.f4 + float4(g.f3, 1) * 2 + g.h4 * 3 + float4(g.u4) * 5 + float4(g.i4) * 7 + float4(float2(g.us2), 0, 0) * 11 + float4(float3(g.s3), 0) * 13 + g.pf4 * 17
        + float4(g.pf2, 0, 0) * 19 + float4(float3(g.pu3), 0) * 23 + float4(float2(g.ps2), 0, 0) * 29 + g.ph * 31 + float4(g.ids) * 37 + float(primitive);
}

// Constants, 1 and on: which place the compiler gives each number
[[patch(quad)]] vertex Given places(uint patch [[patch_id]])
{
    const uint k = patch & 0;
    return {float4(k) + float4(1, 2, 3, 4), float4(k) + float4(5, 6, 7, 8), float3(k) + float3(9, 10, 11), float4(k) + float4(12, 13, 14, 15), k + uint4(16, 17, 18, 19),
        int4(k) + int4(20, 21, 22, 23), k + uint2(24, 25), int3(k) + int3(26, 27, 28), float4(k) + float4(29, 30, 31, 32), float2(k) + float2(33, 34), k + uint3(35, 36, 37),
        int2(k) + int2(38, 39), float(k) + 40, k + uint4(41, 42, 43, 44)};
}

// one that is not for patches, with the same fragment function
vertex Given ordinary(uint n [[vertex_id]]) { Given g = {}; g.at = float4(n & 1, n >> 1, 0, 1); g.ids = n; return g; }

struct Point {
    float4 f4 [[attribute(0)]]; float3 f3 [[attribute(1)]]; half4 h4 [[attribute(2)]]; uint4 u4 [[attribute(3)]]; int4 i4 [[attribute(4)]];
    ushort2 us2 [[attribute(9)]]; short3 s3 [[attribute(17)]];
};
struct In { patch_control_point<Point> points; float4 f4 [[attribute(5)]]; float2 f2 [[attribute(30)]]; uint3 u3 [[attribute(6)]]; short2 s2 [[attribute(21)]]; half h [[attribute(22)]]; };

// everything as it comes, of a control point that is chosen while running, and all numbers of the patch
static Given everything(In in, float3 place, uint patch, uint instance, uint base, constant uint *which)
{
    const Point p = in.points[which[patch % 64]];
    return {float4(place, 1), p.f4, p.f3, float4(p.h4), p.u4, p.i4, uint2(p.us2), int3(p.s3), in.f4, in.f2, in.u3, int2(in.s2), float(in.h), uint4(patch, instance, base, in.points.size())};
}
// a surface: all control points, in a loop to a number that the draw says, and some of them twice
static Given surface(In in, float3 place, uint patch, uint instance, uint base, constant uint *which)
{
    Given g = {}; const uint n = min(uint(in.points.size()), 9u);
    for (uint k = 0; k < n; k++) {
        const Point p = in.points[k]; const float w = (k & 1) ? place.x : 1 - place.y;
        g.f4 += w * p.f4; g.f3 = max(g.f3, p.f3); g.u4 ^= p.u4 + k; if (p.i4.x > 0) g.i4 += p.i4;
        if ((patch & 1) != 0) g.h4 = min(g.h4, float4(in.points[(k + 1) % n].h4));
    }
    g.at = float4(place + g.f3, 2) + in.f4; g.us2 = uint2(in.points[0].us2) + which[1]; g.s3 = int3(in.points[2].s3) * int(instance - base); g.pf2 = in.f2 * place.xy; g.ids = uint4(n, patch, 0, 0);
    return g;
}

#define TWICE(NAME, PATCH, PLACE, WIDE, BODY) \
    [[patch PATCH]] vertex Given NAME(In in [[stage_in]], PLACE place [[position_in_patch]], uint patch [[patch_id]], uint instance [[instance_id]], uint base [[base_instance]], \
        constant uint *which [[buffer(28)]]) { return BODY(in, WIDE, patch, instance, base, which); } \
    [[patch PATCH]] vertex void NAME##_said(In in [[stage_in]], PLACE place [[position_in_patch]], uint patch [[patch_id]], uint instance [[instance_id]], uint base [[base_instance]], \
        constant uint *which [[buffer(28)]], device atomic_uint *count [[buffer(29)]], device Said *said [[buffer(30)]]) \
    { say(BODY(in, WIDE, patch, instance, base, which), patch, instance, base, WIDE, count, said); }
TWICE(quadfour, (quad, 4), float2, float3(place, 0), everything)
TWICE(quadsixteen, (quad, 16), float2, float3(place, 0), everything)
TWICE(quadany, (quad), float2, float3(place, 0), everything)
TWICE(trithree, (triangle, 3), float3, place, everything)
TWICE(triany, (triangle, 0), float3, place, everything)
TWICE(quadsurface, (quad, 9), float2, float3(place, 0), surface)
TWICE(trisurface, (triangle), float3, place, surface)

// It writes a buffer, so that it reads all others another way; and only some of the attributes, the others being nobody's
struct Less { float3 f3 [[attribute(1)]]; float4 f4 [[attribute(0)]]; };
static Given little(patch_control_point<Less> points, float3 place, uint patch, uint instance, uint base, device uint *noted)
{
    Given g = {}; g.f3 = points[1].f3 + points[2].f3; g.at = float4(place, points[0].f3.x); g.ids = uint4(patch, instance, base, 0); noted[patch % 64] = patch; return g;
}
[[patch(quad, 4)]] vertex Given quadwrites(patch_control_point<Less> points [[stage_in]], float2 place [[position_in_patch]], uint patch [[patch_id]], uint instance [[instance_id]],
    uint base [[base_instance]], device uint *noted [[buffer(27)]]) { return little(points, float3(place, 0), patch, instance, base, noted); }
[[patch(quad, 4)]] vertex void quadwrites_said(patch_control_point<Less> points [[stage_in]], float2 place [[position_in_patch]], uint patch [[patch_id]], uint instance [[instance_id]],
    uint base [[base_instance]], device uint *noted [[buffer(27)]], device atomic_uint *count [[buffer(29)]], device Said *said [[buffer(30)]])
{ say(little(points, float3(place, 0), patch, instance, base, noted), patch, instance, base, float3(place, 0), count, said); }

// Nothing by [[stage_in]]: the control points out of a buffer, as AvatarKit has it; and the patch's and the instance's number in 16 bits, but
// not for this Mac, whose own compiler ends with that here
static Given plain(const device packed_float4 *from, float3 place, uint patch, uint instance)
{
    Given g = {}; const device packed_float4 *p = from + 3 * patch; g.at = place.x * float4(p[0]) + place.y * float4(p[1]) + place.z * float4(p[2]); g.ids = uint4(patch, instance, 0, 0); return g;
}
// Numbers of 16 bits: what is above them is cut off. (Metal's own compiler ends itself over them in the function that says what it had, so there they are cut by hand.)
[[patch(triangle, 3)]] vertex Given triplain(const device packed_float4 *from [[buffer(0)]], float3 place [[position_in_patch]], ushort patch [[patch_id]], ushort instance [[instance_id]])
{ return plain(from, place, patch, instance); }
[[patch(triangle, 3)]] vertex void triplain_said(const device packed_float4 *from [[buffer(0)]], float3 place [[position_in_patch]], uint patch [[patch_id]], uint instance [[instance_id]],
    uint base [[base_instance]], device atomic_uint *count [[buffer(29)]], device Said *said [[buffer(30)]]) { say(plain(from, place, patch & 0xffff, instance & 0xffff), patch, instance, base, place, count, said); }
