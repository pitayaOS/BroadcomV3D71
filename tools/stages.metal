// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// stages.metal: more functions of tools/scenes.m, for its group "stages": what the functions of a render pass give the GPU and take
// from it beside colours and depths, and kernels that take attributes. In build/scenes.metallib with those of tools/scenes.metal.
#include <metal_stdlib>
using namespace metal;

struct StageVertex {
    float3 position [[attribute(0)]];
    float4 colour [[attribute(1)]];
};

struct StageVaryings {
    float4 position [[position]];
    float4 colour;
};

// ---- the samples of a pixel ----

struct Masked {
    float4 colour [[color(0)]];
    uint mask [[sample_mask]];
};

// Which samples are drawn, by the place: 0 to 15 in squares of 8 pixels
fragment Masked stage_mask(StageVaryings in [[stage_in]])
{
    const uint2 at = uint2(in.position.xy) / 8;
    return {in.colour, (at.x + at.y * 3) & 15};
}

// The samples that the triangle covers, each as a part of a colour
fragment float4 stage_mask_in(StageVaryings in [[stage_in]], uint mask [[sample_mask]])
{
    return float4(mask & 1 ? 0.5f : 0.0f, mask & 2 ? 0.5f : 0.0f, mask & 4 ? 0.5f : 0.0f, mask & 8 ? 1.0f : 0.5f);
}

// The same, and one sample less: what is given back is what is left of what is covered
fragment Masked stage_mask_both(StageVaryings in [[stage_in]], uint mask [[sample_mask]])
{
    return {float4(popcount(mask) * 0.25f, 0.5f, 0, 1), mask & (uint(in.position.x) & 8 ? 13u : 7u)};
}

// A sample's number
fragment float4 stage_sample_id(StageVaryings in [[stage_in]], uint sample [[sample_id]])
{
    const uint2 at = uint2(in.position.xy) / 16;
    return ((at.x + at.y * 4) & 3) == sample ? in.colour : float4(0.25f * sample, 0, 0, 1);
}

// How many samples there are, and where this one lies
fragment float4 stage_sample_place(StageVaryings in [[stage_in]], uint sample [[sample_id]])
{
    const uint2 at = uint2(in.position.xy) / 16;
    return ((at.x + at.y * 4) & 3) == sample ? float4(get_sample_position(sample), get_num_samples() * 0.25f, 1) : float4(0, 0, 0.25f, 1);
}

// Whether a sample's own bit is among those that are covered: it always is
fragment float4 stage_sample_own(StageVaryings in [[stage_in]], uint sample [[sample_id]], uint mask [[sample_mask]])
{
    return (mask & (1u << sample)) != 0 && (mask >> sample & 1) != 0 ? in.colour : float4(1, 0, 1, 1);
}

// What each sample has already, squared: not the same as the square of what they are together
fragment float4 stage_fetch(StageVaryings in [[stage_in]], float4 under [[color(0)]])
{
    return under * under + 0.1f * in.colour;
}

struct Taken {
    float4 position [[position]];
    float2 middle;
    float2 centroid [[centroid_perspective]];
    float2 flatly [[centroid_no_perspective]];
};
struct TakenEach {
    float4 position [[position]];
    float2 middle;
    float2 each [[sample_perspective]];
    float2 flatly [[sample_no_perspective]];
};

// Places in the picture as varyings, so that what is taken elsewhere than in the pixel's middle shows: the corners are not at one
// distance (w), and the numbers are ones of the place on the screen
vertex Taken stage_taken_vertex(StageVertex in [[stage_in]])
{
    Taken out;
    const float w = in.colour.a;
    out.position = float4(in.position.xy * w, in.position.z * w, w);
    out.middle = in.colour.xy;
    out.centroid = in.colour.xy;
    out.flatly = in.colour.xy;
    return out;
}
vertex TakenEach stage_each_vertex(StageVertex in [[stage_in]])
{
    TakenEach out;
    const float w = in.colour.a;
    out.position = float4(in.position.xy * w, in.position.z * w, w);
    out.middle = in.colour.xy;
    out.each = in.colour.xy;
    out.flatly = in.colour.xy;
    return out;
}
fragment float4 stage_centroid(Taken in [[stage_in]])
{
    return float4(in.centroid, in.flatly);
}
fragment float4 stage_middle(Taken in [[stage_in]])
{
    return float4(in.middle, in.middle);
}
fragment float4 stage_each(TakenEach in [[stage_in]])
{
    return float4(in.each, in.flatly);
}
// In a function that runs for each sample: the inputs of the pixel's middle, and its place
fragment float4 stage_each_middle(TakenEach in [[stage_in]])
{
    return float4(in.middle + (in.each - in.each), fract(in.position.xy));
}

// The same where the function chooses the place itself: as above, and at an offset from the pixel's upper left corner
struct Pulled {
    float4 position [[position]];
    interpolant<float2, interpolation::perspective> middle;
    interpolant<float2, interpolation::perspective> centroid;
    interpolant<float2, interpolation::no_perspective> flatly;
};
fragment float4 stage_pulled_middle(Pulled in [[stage_in]])
{
    return float4(in.middle.interpolate_at_center(), in.flatly.interpolate_at_center());
}
fragment float4 stage_pulled_centroid(Pulled in [[stage_in]])
{
    return float4(in.centroid.interpolate_at_centroid(), in.flatly.interpolate_at_centroid());
}
fragment float4 stage_pulled_offset(Pulled in [[stage_in]])
{
    const float2 at = fract(floor(in.position.xy) * float2(0.375, 0.3125));
    return float4(in.middle.interpolate_at_offset(at), in.flatly.interpolate_at_offset(float2(1.5, -0.25)));
}
fragment float4 stage_pulled_sample(Pulled in [[stage_in]])
{
    const uint which = uint(in.position.x) & 3;
    return float4(in.middle.interpolate_at_sample(which), in.flatly.interpolate_at_sample(2));
}
fragment float4 stage_pulled_each(Pulled in [[stage_in]], uint own [[sample_id]])
{
    return float4(in.middle.interpolate_at_sample(own), half2(in.flatly.interpolate_at_center()).x, in.centroid.interpolate_at_offset(0.25).y);
}

// What a function takes at its own sample, and the same taken at the place that this sample is said to have: grey everywhere
struct PulledOwn {
    float4 position [[position]];
    float2 middle [[sample_perspective]];
    interpolant<float2, interpolation::perspective> centroid;
    float2 flatly [[sample_no_perspective]];
};
fragment float4 stage_pulled_own(PulledOwn in [[stage_in]], uint own [[sample_id]])
{
    const float2 apart = in.middle - in.centroid.interpolate_at_offset(get_sample_position(own)), beside = in.middle - in.centroid.interpolate_at_sample(own);
    return float4(0.5 + 16 * apart, 0.5 + 16 * (abs(beside.x) + abs(beside.y)) + 0 * in.flatly.x, 1);
}

// Rows of the same shape, one for each instance; the primitive's number
vertex StageVaryings stage_rows(StageVertex in [[stage_in]], uint instance [[instance_id]], constant float &row [[buffer(1)]])
{
    StageVaryings out;
    out.position = float4(in.position.x, in.position.y * 0.5f + 0.78125f - 0.375f * (row + float(instance)), 0.5f, 1);
    out.colour = in.colour;
    return out;
}
fragment float4 stage_primitive(StageVaryings in [[stage_in]], uint number [[primitive_id]])
{
    return float4((number & 7) / 7.0f, (number >> 3 & 7) / 7.0f, 0.5f, 1);
}

// The same rows, each triangle in the colour of its first corner
struct StageFlat {
    float4 position [[position]];
    float4 colour [[flat]];
};
vertex StageFlat stage_rows_flat(StageVertex in [[stage_in]], uint vertex_id [[vertex_id]], uint instance [[instance_id]], constant float &row [[buffer(1)]])
{
    return {float4(in.position.x, in.position.y * 0.5f + 0.78125f - 0.375f * (row + float(instance)), 0.5f, 1),
            float4((vertex_id & 7) / 7.0f, (vertex_id >> 3 & 7) / 7.0f, 0.5f, 1)};
}
fragment float4 stage_flat(StageFlat in [[stage_in]])
{
    return in.colour;
}

struct TruthVertex {
    float3 position [[attribute(0)]];
    bool truth [[attribute(2)]];
    bool2 two [[attribute(3)]];
};

// Attributes that are true or not: of a whole number the lowest bit counts
vertex StageFlat stage_truth_vertex(TruthVertex in [[stage_in]])
{
    return {float4(in.position, 1), float4(in.truth, in.two.x, in.two.y, 1)};
}

// ---- planes ----

struct Clipped {
    float4 position [[position]];
    float4 colour;
    float clip [[clip_distance]] [2];
};
struct ClippedOnce {
    float4 position [[position]];
    float4 colour;
    float clip [[clip_distance]];
};
// Planes that pass between the samples' places, not close by one
vertex Clipped stage_clipped(StageVertex in [[stage_in]])
{
    Clipped out;
    const float w = in.colour.a + 0.5f;
    out.position = float4(in.position * w, w);
    out.colour = in.colour;
    out.clip[0] = (in.position.x + 348.5f / 1024 + 0.25f * in.position.y) * w;
    out.clip[1] = (860.5f / 2048 - in.position.x + 0.375f * in.position.y) * w;
    return out;
}
vertex ClippedOnce stage_clipped_once(StageVertex in [[stage_in]])
{
    ClippedOnce out;
    out.position = float4(in.position, 1);
    out.colour = in.colour;
    out.clip = in.position.y + 66.5f / 512 - 0.5f * in.position.x;
    return out;
}

// The tests of depth come before the function: nobody can tell, as it gives nothing but a colour
[[early_fragment_tests]] fragment float4 stage_early(StageVaryings in [[stage_in]])
{
    return in.colour;
}

// ---- more names than the GPU has places of four numbers: those of one to three numbers share ----

struct ManyNames {
    float4 position [[position]];
    float c1 [[centroid_perspective]];
    float l1 [[center_no_perspective]];
    float a5;
    float3 q2;
    float a3;
    float a11;
    half h0;
    float l2 [[center_no_perspective]];
    float c0 [[centroid_perspective]];
    float2 p4;
    float a9;
    float a2;
    float a1;
    uint u1 [[flat]];
    float a10;
    float2 p1;
    uint u4 [[flat]];
    half h3;
    float c3 [[centroid_perspective]];
    half h1;
    float3 q1;
    float c2 [[centroid_perspective]];
    float l0 [[center_no_perspective]];
    uint u3 [[flat]];
    uint u2 [[flat]];
    float2 p0;
    float4 r0;
    float c4 [[centroid_perspective]];
    float a6;
    float a7;
    float l5 [[center_no_perspective]];
    float l4 [[center_no_perspective]];
    float2 p3;
    float a0;
    float a4;
    half h2;
    uint u0 [[flat]];
    float a8;
    float2 p2;
    float3 q0;
    float l3 [[center_no_perspective]];
};
vertex ManyNames stage_many_vertex(StageVertex in [[stage_in]])
{
    ManyNames out;
    const float w = in.colour.a;
    out.position = float4(in.position.xy * w, in.position.z * w, w);
    const float4 c = in.colour;
    out.c1 = c.x * 0.15;
    out.l1 = c.y * 0.17;
    out.a5 = c.z * 0.19;
    out.q2 = c.xyz * 0.21;
    out.a3 = c.y * 0.23;
    out.a11 = c.z * 0.25;
    out.h0 = half(c.x * 0.27);
    out.l2 = c.y * 0.29;
    out.c0 = c.z * 0.31;
    out.p4 = c.xy * 0.33;
    out.a9 = c.y * 0.35;
    out.a2 = c.z * 0.37;
    out.a1 = c.x * 0.39;
    out.u1 = uint(39 + 64 * c.x);
    out.a10 = c.z * 0.43;
    out.p1 = c.xy * 0.45;
    out.u4 = uint(48 + 64 * c.x);
    out.h3 = half(c.z * 0.49);
    out.c3 = c.x * 0.51;
    out.h1 = half(c.y * 0.53);
    out.q1 = c.yxz * 0.55;
    out.c2 = c.x * 0.57;
    out.l0 = c.y * 0.59;
    out.u3 = uint(69 + 64 * c.x);
    out.u2 = uint(72 + 64 * c.x);
    out.p0 = c.zy * 0.65;
    out.r0 = c * 0.67;
    out.c4 = c.x * 0.69;
    out.a6 = c.y * 0.71;
    out.a7 = c.z * 0.73;
    out.l5 = c.x * 0.75;
    out.l4 = c.y * 0.77;
    out.p3 = c.yx * 0.79;
    out.a0 = c.x * 0.81;
    out.a4 = c.y * 0.83;
    out.h2 = half(c.z * 0.85);
    out.u0 = uint(108 + 64 * c.x);
    out.a8 = c.y * 0.89;
    out.p2 = c.yx * 0.91;
    out.q0 = c.xyz * 0.93;
    out.l3 = c.y * 0.95;
    return out;
}
// Each value with a weight of its own, so that two in one another's place are seen
fragment float4 stage_many(ManyNames in [[stage_in]])
{
    float4 sum = 0;
    sum.x += in.c1 * 0.03f;
    sum.y += in.l1 * 0.13f;
    sum.z += in.a5 * 0.23f;
    sum.w += in.q2.x * 0.10f;
    sum.x += in.q2.y * 0.20f;
    sum.y += in.q2.z * 0.07f;
    sum.z += in.a3 * 0.17f;
    sum.w += in.a11 * 0.04f;
    sum.x += float(in.h0) * 0.14f;
    sum.y += in.l2 * 0.24f;
    sum.z += in.c0 * 0.11f;
    sum.w += in.p4.x * 0.21f;
    sum.x += in.p4.y * 0.09f;
    sum.y += in.a9 * 0.18f;
    sum.z += in.a2 * 0.06f;
    sum.w += in.a1 * 0.16f;
    sum.x += float(in.u1) / 192 * 0.03f;
    sum.y += in.a10 * 0.13f;
    sum.z += in.p1.x * 0.23f;
    sum.w += in.p1.y * 0.10f;
    sum.x += float(in.u4) / 192 * 0.20f;
    sum.y += float(in.h3) * 0.07f;
    sum.z += in.c3 * 0.17f;
    sum.w += float(in.h1) * 0.04f;
    sum.x += in.q1.x * 0.14f;
    sum.y += in.q1.y * 0.24f;
    sum.z += in.q1.z * 0.11f;
    sum.w += in.c2 * 0.21f;
    sum.x += in.l0 * 0.09f;
    sum.y += float(in.u3) / 192 * 0.18f;
    sum.z += float(in.u2) / 192 * 0.06f;
    sum.w += in.p0.x * 0.16f;
    sum.x += in.p0.y * 0.03f;
    sum.y += in.r0.x * 0.13f;
    sum.z += in.r0.y * 0.23f;
    sum.w += in.r0.z * 0.10f;
    sum.x += in.r0.w * 0.20f;
    sum.y += in.c4 * 0.07f;
    sum.z += in.a6 * 0.17f;
    sum.w += in.a7 * 0.04f;
    sum.x += in.l5 * 0.14f;
    sum.y += in.l4 * 0.24f;
    sum.z += in.p3.x * 0.11f;
    sum.w += in.p3.y * 0.21f;
    sum.x += in.a0 * 0.09f;
    sum.y += in.a4 * 0.18f;
    sum.z += float(in.h2) * 0.06f;
    sum.w += float(in.u0) / 192 * 0.16f;
    sum.x += in.a8 * 0.03f;
    sum.y += in.p2.x * 0.13f;
    sum.z += in.p2.y * 0.23f;
    sum.w += in.q0.x * 0.10f;
    sum.x += in.q0.y * 0.20f;
    sum.y += in.q0.z * 0.07f;
    sum.z += in.l3 * 0.17f;
    return sum;
}

// 32 names of a number each, and the pixel's place: with those there are more inputs than Mesa counts in eight bits
struct FullNames {
    float4 position [[position]];
    float n0;
    float n1;
    float n2;
    float n3;
    float n4;
    float n5;
    float n6;
    float n7;
    float n8;
    float n9;
    float n10;
    float n11;
    float n12;
    float n13;
    float n14;
    float n15;
    float n16;
    float n17;
    float n18;
    float n19;
    float n20;
    float n21;
    float n22;
    float n23;
    float n24;
    float n25;
    float n26;
    float n27;
    float n28;
    float n29;
    float n30;
    float n31;
};
vertex FullNames stage_full_vertex(StageVertex in [[stage_in]])
{
    FullNames out;
    out.position = float4(in.position, 1);
    out.n0 = in.colour.x * 0.20;
    out.n1 = in.colour.y * 0.23;
    out.n2 = in.colour.z * 0.25;
    out.n3 = in.colour.x * 0.28;
    out.n4 = in.colour.y * 0.30;
    out.n5 = in.colour.z * 0.33;
    out.n6 = in.colour.x * 0.35;
    out.n7 = in.colour.y * 0.38;
    out.n8 = in.colour.z * 0.40;
    out.n9 = in.colour.x * 0.43;
    out.n10 = in.colour.y * 0.45;
    out.n11 = in.colour.z * 0.48;
    out.n12 = in.colour.x * 0.50;
    out.n13 = in.colour.y * 0.53;
    out.n14 = in.colour.z * 0.55;
    out.n15 = in.colour.x * 0.57;
    out.n16 = in.colour.y * 0.60;
    out.n17 = in.colour.z * 0.62;
    out.n18 = in.colour.x * 0.65;
    out.n19 = in.colour.y * 0.68;
    out.n20 = in.colour.z * 0.70;
    out.n21 = in.colour.x * 0.73;
    out.n22 = in.colour.y * 0.75;
    out.n23 = in.colour.z * 0.78;
    out.n24 = in.colour.x * 0.80;
    out.n25 = in.colour.y * 0.82;
    out.n26 = in.colour.z * 0.85;
    out.n27 = in.colour.x * 0.88;
    out.n28 = in.colour.y * 0.90;
    out.n29 = in.colour.z * 0.93;
    out.n30 = in.colour.x * 0.95;
    out.n31 = in.colour.y * 0.98;
    return out;
}
fragment float4 stage_full(FullNames in [[stage_in]])
{
    float4 sum = float4(in.position.xy / 256, 0, 0);
    sum.x += in.n0 * 0.05f;
    sum.y += in.n1 * 0.20f;
    sum.z += in.n2 * 0.11f;
    sum.w += in.n3 * 0.26f;
    sum.x += in.n4 * 0.17f;
    sum.y += in.n5 * 0.08f;
    sum.z += in.n6 * 0.23f;
    sum.w += in.n7 * 0.14f;
    sum.x += in.n8 * 0.05f;
    sum.y += in.n9 * 0.20f;
    sum.z += in.n10 * 0.11f;
    sum.w += in.n11 * 0.26f;
    sum.x += in.n12 * 0.17f;
    sum.y += in.n13 * 0.08f;
    sum.z += in.n14 * 0.23f;
    sum.w += in.n15 * 0.14f;
    sum.x += in.n16 * 0.05f;
    sum.y += in.n17 * 0.20f;
    sum.z += in.n18 * 0.11f;
    sum.w += in.n19 * 0.26f;
    sum.x += in.n20 * 0.17f;
    sum.y += in.n21 * 0.08f;
    sum.z += in.n22 * 0.23f;
    sum.w += in.n23 * 0.14f;
    sum.x += in.n24 * 0.05f;
    sum.y += in.n25 * 0.20f;
    sum.z += in.n26 * 0.11f;
    sum.w += in.n27 * 0.26f;
    sum.x += in.n28 * 0.17f;
    sum.y += in.n29 * 0.08f;
    sum.z += in.n30 * 0.23f;
    sum.w += in.n31 * 0.14f;
    return sum;
}

// ---- layers and viewports ----

struct StageChoice {
    uint layerStep, layerFirst, viewportStep, viewportFirst;
};
struct Chosen {
    float4 position [[position]];
    float4 colour;
    uint layer [[render_target_array_index]];
    ushort viewport [[viewport_array_index]];
};
struct ChosenPoint {
    float4 position [[position]];
    float4 colour;
    float size [[point_size]];
    ushort layer [[render_target_array_index]];
    uint viewport [[viewport_array_index]];
};
struct ChosenIn {
    float4 position [[position]];
    float4 colour;
    uint layer [[render_target_array_index]];
    uint viewport [[viewport_array_index]];
};

// Each instance a little further to the right and nearer, in a layer and a viewport of its own
vertex Chosen stage_layers(StageVertex in [[stage_in]], uint instance [[instance_id]], constant StageChoice &choice [[buffer(1)]])
{
    Chosen out;
    out.position = float4(in.position.x + 0.0625f * instance, in.position.y, in.position.z - 0.015625f * instance, 1);
    out.colour = in.colour * (1 - 0.125f * instance);
    out.layer = instance * choice.layerStep + choice.layerFirst;
    out.viewport = ushort(instance * choice.viewportStep + choice.viewportFirst);
    return out;
}
vertex ChosenPoint stage_layers_points(StageVertex in [[stage_in]], uint instance [[instance_id]], constant StageChoice &choice [[buffer(1)]])
{
    ChosenPoint out;
    out.position = float4(in.position.x * 0.5f, in.position.y * 0.5f, 0.5f, 1);
    out.colour = in.colour * (1 - 0.125f * instance);
    out.size = 5;
    out.layer = ushort(instance * choice.layerStep + choice.layerFirst);
    out.viewport = instance * choice.viewportStep + choice.viewportFirst;
    return out;
}
// Triangles over each other in viewports over each other: each in a colour of its own, and in the viewport that its number, or its instance's, says
struct Overlapping {
    float4 position [[position]];
    float4 colour;
    uint viewport [[viewport_array_index]];
};
struct StageOverlap {
    uint viewports, each; // each: so many vertices are for one viewport; 0: an instance is
};
vertex Overlapping stage_overlaps(uint n [[vertex_id]], uint instance [[instance_id]], constant StageOverlap &o [[buffer(1)]])
{
    const uint triangle = o.each != 0 ? n / o.each : n % 2, number = triangle + 5 * instance;
    const float2 corner = float2(n % 3 == 1 ? 1.5f : -0.95f, n % 3 == 2 ? 1.5f : -0.95f);
    Overlapping out;
    out.position = float4(o.each != 0 ? corner * (1 - 0.0625f * (number % 7)) : float2((n / 2) * 0.375f - 0.8f + 0.1f * instance, n % 2 ? 0.8f : -0.7f), 0.9f - 0.03125f * (number * 5 % 16), 1);
    out.colour = float4((number % 4) / 3.0f, (number / 4 % 4) / 3.0f, (number / 16 % 4) / 3.0f, 1);
    out.viewport = (o.each != 0 ? number * 3 + number / 5 : instance) % o.viewports;
    return out;
}
struct OverlappingViews {
    float4 position [[position]];
    float4 colour;
};
vertex OverlappingViews stage_overlaps_views(uint n [[vertex_id]], uint view [[amplification_id]])
{
    OverlappingViews out;
    out.position = float4(n % 3 == 1 ? 1.5f : -0.95f, n % 3 == 2 ? 1.5f - 0.25f * (n / 3 % 4) : -0.95f, 0.5f, 1);
    out.colour = float4((n / 3 % 4) / 3.0f, view, 0, 1);
    return out;
}
fragment float4 stage_layers_colour(ChosenIn in [[stage_in]])
{
    return float4(in.colour.r * 0.5f, in.colour.g * 0.5f + in.layer * 0.0625f, in.colour.b * 0.5f + in.viewport * 0.0625f, 1);
}

// ---- attributes: of kernels, and of formats that the vertex program unpacks ----

struct EightFloats { float4 a [[attribute(0)]], b [[attribute(1)]], c [[attribute(2)]], d [[attribute(3)]], e [[attribute(4)]], f [[attribute(5)]], g [[attribute(6)]], h [[attribute(7)]]; };
struct EightWords { uint4 a [[attribute(0)]], b [[attribute(1)]], c [[attribute(2)]], d [[attribute(3)]], e [[attribute(4)]], f [[attribute(5)]], g [[attribute(6)]], h [[attribute(7)]]; };
struct EightInts { int4 a [[attribute(0)]], b [[attribute(1)]], c [[attribute(2)]], d [[attribute(3)]], e [[attribute(4)]], f [[attribute(5)]], g [[attribute(6)]], h [[attribute(7)]]; };

kernel void stage_fetch_floats(device float4 *out [[buffer(0)]], EightFloats in [[stage_in]], uint i [[thread_position_in_grid]])
{
    const float4 all[8] = {in.a, in.b, in.c, in.d, in.e, in.f, in.g, in.h};
    for (uint k = 0; k < 8; k++) {
        out[i * 8 + k] = all[k];
    }
}
kernel void stage_fetch_words(device uint4 *out [[buffer(0)]], EightWords in [[stage_in]], uint i [[thread_position_in_grid]])
{
    const uint4 all[8] = {in.a, in.b, in.c, in.d, in.e, in.f, in.g, in.h};
    for (uint k = 0; k < 8; k++) {
        out[i * 8 + k] = all[k];
    }
}
kernel void stage_fetch_ints(device int4 *out [[buffer(0)]], EightInts in [[stage_in]], uint i [[thread_position_in_grid]])
{
    const int4 all[8] = {in.a, in.b, in.c, in.d, in.e, in.f, in.g, in.h};
    for (uint k = 0; k < 8; k++) {
        out[i * 8 + k] = all[k];
    }
}

// Narrow types, and elements chosen in every way; the grid is no multiple of the threadgroup
struct Several {
    ushort2 byX [[attribute(0)]];
    uchar byY [[attribute(1)]];
    short3 constant_ [[attribute(2)]];
    half2 slow [[attribute(3)]];
    uint indexed [[attribute(5)]];
    float2 late [[attribute(7)]];
};
kernel void stage_fetch_steps(device uint4 *out [[buffer(0)]], Several in [[stage_in]], uint2 p [[thread_position_in_grid]],
                              uint2 grid [[threads_per_grid]])
{
    const uint at = (p.y * grid.x + p.x) * 3;
    out[at] = uint4(uint2(in.byX), uint(in.byY), uint(int(in.constant_.x)));
    out[at + 1] = uint4(uint2(int2(in.constant_.yz)), as_type<uint2>(float2(in.slow)));
    out[at + 2] = uint4(in.indexed, as_type<uint2>(in.late), 7);
}
// and the attribute's own buffer written, as a kernel that moves points in their place does
struct Point {
    float3 point [[attribute(0)]];
};
kernel void stage_fetch_place(Point in [[stage_in]], device packed_float3 *out [[buffer(0)]], uint i [[thread_position_in_grid]])
{
    out[i] = packed_float3(in.point.zxy * 2 + 1);
}

struct Packed {
    float3 position [[attribute(0)]];
    float4 bgra [[attribute(1)]];
    float3 small [[attribute(2)]];
    float4 shared [[attribute(3)]];
};
struct Coloured {
    float4 position [[position]];
    float4 colour;
};
vertex Coloured stage_packed(Packed in [[stage_in]])
{
    Coloured out;
    out.position = float4(in.position, 1);
    out.colour = float4(in.bgra.rg, in.small.b, 1) * 0.5f + float4(in.shared.rgb, 1) * 0.25f + float4(in.small.r, in.shared.g, in.bgra.ba) * 0.125f;
    return out;
}
// What a draw adds to its numbers, in the colour
vertex Coloured stage_bases(StageVertex in [[stage_in]], uint base [[base_vertex]], uint vertexNumber [[vertex_id]], uint baseInstance [[base_instance]])
{
    Coloured out;
    out.position = float4(in.position, 1);
    out.colour = float4(base / 16.0f, (vertexNumber - base) / 4.0f, baseInstance / 8.0f, 1);
    return out;
}
fragment float4 stage_plain(Coloured in [[stage_in]])
{
    return in.colour;
}
vertex void stage_nothing(StageVertex in [[stage_in]])
{
}

/// Which of its quad's four a fragment is
fragment float4 stage_quad_index(StageVaryings in [[stage_in]], uint index [[thread_index_in_quadgroup]])
{
    return float4(index * 0.25f, in.position.x / 64, in.colour.b, 1);
}

/// Truths that a vertex function hands on
struct Truths {
    float4 position [[position]];
    bool first [[flat]];
    bool3 more [[flat]];
};
vertex Truths stage_truths_vertex(StageVertex in [[stage_in]], uint number [[vertex_id]])
{
    return {float4(in.position, 1), number < 3, bool3(number > 2, in.position.x < 2, in.position.y > 7)};
}
fragment float4 stage_truths(Truths in [[stage_in]])
{
    return in.first && in.more.y ? float4(in.more.x, 0.5f, float2(in.more.yz) * 0.25f + 0.5f) : float4(0.25f, float3(in.more) * 0.5f);
}

// ---- several of these at once, and the corners of each (the group "corners") ----

// A sample's number beside the samples that are covered
fragment float4 corner_sample_mask(StageVaryings in [[stage_in]], uint sample [[sample_id]], uint mask [[sample_mask]])
{
    return float4(popcount(mask) * 0.25f, mask >> sample & 1 ? 1.0f : 0.25f, 0.25f * sample, 1);
}

// Pixels thrown away, and of others some samples
fragment Masked corner_discard(StageVaryings in [[stage_in]], uint mask [[sample_mask]])
{
    const uint2 at = uint2(in.position.xy);
    if ((at.x / 4 + at.y / 4) % 3 == 0) {
        discard_fragment();
    }
    return {float4(in.colour.rgb, popcount(mask) * 0.25f), mask & (at.x & 1 ? 9u : 15u)};
}

// A depth for each sample, and with it fewer samples
struct DeepMasked {
    float4 colour [[color(0)]];
    float depth [[depth(any)]];
    uint mask [[sample_mask]];
};
fragment DeepMasked corner_sample_depth(StageVaryings in [[stage_in]], uint sample [[sample_id]])
{
    return {in.colour, 0.3f + 0.1f * sample + in.position.x / 512, uint(in.position.y) & 8 ? 11u : 15u};
}

// Tests before the function: it writes the depth where it then draws no sample
[[early_fragment_tests]] fragment Masked corner_early(StageVaryings in [[stage_in]])
{
    const uint2 at = uint2(in.position.xy) / 8;
    return {in.colour, (at.x + at.y * 3) & 15};
}
// (for one sample a pixel: with these tests an Apple M4 draws it for any sample that is given, not for the first alone)
[[early_fragment_tests]] fragment Masked corner_early_one(StageVaryings in [[stage_in]])
{
    const uint2 at = uint2(in.position.xy) / 8;
    return {in.colour, (at.x + at.y) % 3 == 0 ? 0u : 5u};
}

[[early_fragment_tests]] fragment float4 corner_early_discard(StageVaryings in [[stage_in]])
{
    const uint2 at = uint2(in.position.xy) / 8;
    if ((at.x + at.y) % 3 == 0) {
        discard_fragment();
    }
    return in.colour;
}

struct OnlyMasked {
    uint mask [[sample_mask]];
};
fragment OnlyMasked corner_only_mask(StageVaryings in [[stage_in]])
{
    const uint2 at = uint2(in.position.xy) / 8;
    return {(at.x + at.y * 3) & 15};
}

// What is there already, and the samples that are covered
fragment Masked corner_fetch(StageVaryings in [[stage_in]], float4 under [[color(0)]], uint mask [[sample_mask]])
{
    return {under * 0.5f + in.colour * 0.5f, mask & 6u};
}

// A number and planes, and much between the vertices
struct ManyClipped {
    float4 position [[position]];
    float4 a;
    float4 b [[flat]];
    float3 c [[center_no_perspective]];
    float clip [[clip_distance]] [3];
    bool odd [[flat]];
};
struct ManyIn {
    float4 position [[position]];
    float4 a;
    float4 b [[flat]];
    float3 c [[center_no_perspective]];
    bool odd [[flat]];
};
vertex ManyClipped corner_many_vertex(StageVertex in [[stage_in]], uint number [[vertex_id]], uint instance [[instance_id]])
{
    ManyClipped out;
    const float w = in.colour.a + 0.5f;
    out.position = float4(in.position.xy * w, in.position.z * w, w);
    out.a = in.colour;
    out.b = float4((number & 3) / 4.0f, instance * 0.5f, 0.25f, 1);
    out.c = in.colour.bgr;
    out.clip[0] = (in.position.x + 348.5f / 1024 + 0.25f * in.position.y) * w;
    out.clip[1] = (860.5f / 2048 - in.position.x + 0.375f * in.position.y) * w;
    out.clip[2] = (instance == 0 ? in.position.y : -in.position.y) * w + 1.0f / 1024;
    out.odd = instance & 1;
    return out;
}
fragment float4 corner_many(ManyIn in [[stage_in]], uint number [[primitive_id]], bool front [[front_facing]])
{
    return float4(in.a.r * 0.5f + in.b.r * 0.5f, in.c.g * 0.5f + number * 0.125f, in.odd ? 1.0f : 0.25f, front ? 1.0f : 0.5f);
}

// A plane that leaves one corner of the stages' triangle: a triangle again, which no GPU has to make of two
vertex ClippedOnce corner_clipped(StageVertex in [[stage_in]])
{
    ClippedOnce out;
    const float w = in.colour.a + 0.5f;
    out.position = float4(in.position * w, w);
    out.colour = in.colour;
    out.clip = (in.position.x + 33.5f / 1024 + 0.125f * in.position.y) * w;
    return out;
}

// Points and lines with a plane
struct PointClipped {
    float4 position [[position]];
    float4 colour;
    float size [[point_size]];
    float clip [[clip_distance]];
};
vertex PointClipped corner_points(StageVertex in [[stage_in]])
{
    return {float4(in.position, 1), in.colour, 6, in.position.x + 0.03125f};
}

// The packed formats, taken as fewer channels than they have and as halves
struct PackedLess {
    float3 position [[attribute(0)]];
    half3 bgra [[attribute(1)]];
    float2 small [[attribute(2)]];
    half shared [[attribute(3)]];
};
vertex Coloured corner_packed(PackedLess in [[stage_in]], uint instance [[instance_id]])
{
    return {float4(in.position.xy + float2(0.0625f * instance), in.position.z, 1), float4(in.bgra.r, in.small.g * 0.5f, in.bgra.b * 0.5f + in.shared * 0.25f, 1)};
}

// The function hears of planes that it gave itself
struct ClipIn {
    float4 position [[position]];
    float4 colour;
    float clip [[clip_distance]];
};
fragment float4 corner_clip_in(ClipIn in [[stage_in]])
{
    return float4(in.colour.rgb, 0.5f + in.clip * 0.25f);
}

// The layer and the viewport as numbers of 16 bits
struct NarrowIn {
    float4 position [[position]];
    float4 colour;
    ushort layer [[render_target_array_index]];
    ushort viewport [[viewport_array_index]];
};
struct Two {
    float4 one [[color(0)]];
    float4 other [[color(1)]];
};
fragment Two corner_narrow(NarrowIn in [[stage_in]], uint number [[primitive_id]])
{
    return {float4(in.colour.rgb * 0.5f, 0.5f), float4(in.layer * 0.125f, in.viewport * 0.125f, number * 0.25f, 1)};
}

// Pictures of four samples in which every sample has numbers of its own (tools/scenes.m, sampleScenes), and what reads them one by one
static uint4 numbers_of(uint2 at, uint sample, uint layer)
{
    const uint n = at.x * 7 + at.y * 13 + sample * 61 + layer * 29;
    return uint4(n, n * 3 + 1, n * 5 + 2, n * 7 + 3) & 255;
}

struct Drawn {
    uint layer;
    float scale; // 1/255 for colours up to 1; 1 for others, so that all of them are whole numbers
};

fragment float4 samples_colour(float4 at [[position]], uint sample [[sample_id]], constant Drawn &drawn [[buffer(0)]])
{
    return float4(numbers_of(uint2(at.xy), sample, drawn.layer)) * drawn.scale;
}

fragment uint4 samples_numbers(float4 at [[position]], uint sample [[sample_id]], constant Drawn &drawn [[buffer(0)]])
{
    return numbers_of(uint2(at.xy), sample, drawn.layer);
}

struct SampleDepth {
    float depth [[depth(any)]];
};

fragment SampleDepth samples_depth(float4 at [[position]], uint sample [[sample_id]], constant Drawn &drawn [[buffer(0)]])
{
    return { float(numbers_of(uint2(at.xy), sample, drawn.layer).x) / 256 };
}

struct SampleMask {
    uint mask [[sample_mask]];
};

// `layer` is the samples that are drawn
fragment SampleMask samples_mask(constant Drawn &drawn [[buffer(0)]])
{
    return { drawn.layer };
}

// Into a picture twice as wide and high: samples 0 and 1 of a pixel side by side, 2 and 3 below them. Of another number of samples than
// four it would be another picture.
#define WHICH(t) const uint2 at = uint2(position.xy); const uint sample = ((at.x & 1) + 2 * (at.y & 1)) * t.get_num_samples() / 4;

// What a function is told in a pass of two samples a pixel (twoScenes): its own sample, and how many there are
fragment float4 two_told(uint sample [[sample_id]])
{
    return float4(sample == 0 ? 0.2 : sample == 1 ? 0.8 : 0, float(get_num_samples()) / 8, 1, 1);
}

struct TwoCovered {
    float4 colour [[color(0)]];
    uint mask [[sample_mask]];
};

// Which of them the primitive covers, for the whole pixel; and by columns none, the first, the second or both given back
fragment TwoCovered two_covered(float4 at [[position]], uint covered [[sample_mask]])
{
    return { float4(float(covered) / 4, float(popcount(covered)) / 4, 1, 1), uint(at.x) & 3 };
}

// Only its own sample given back, or nothing
fragment TwoCovered two_own(float4 at [[position]], uint sample [[sample_id]], uint covered [[sample_mask]])
{
    return { float4(1, sample == 0 ? 0.25 : 0.75, 0, 1), ((uint(at.x) >> sample) & 1) != 0 ? covered & (1u << sample) : 0 };
}

fragment float4 samples_read(float4 position [[position]], texture2d_ms<float> t [[texture(0)]])
{
    WHICH(t)
    return t.read(at >> 1, sample);
}

fragment uint4 samples_read_numbers(float4 position [[position]], texture2d_ms<uint> t [[texture(0)]])
{
    WHICH(t)
    return t.read(at >> 1, sample);
}

fragment float4 samples_read_depth(float4 position [[position]], depth2d_ms<float> t [[texture(0)]])
{
    WHICH(t)
    return float4(t.read(at >> 1, sample), 0, 0, 1);
}

fragment float4 samples_read_layer(float4 position [[position]], texture2d_ms_array<float> t [[texture(0)]], constant uint &layer [[buffer(0)]])
{
    WHICH(t)
    return t.read(at >> 1, layer, sample) * (t.get_array_size() == 3);
}

fragment float4 samples_read_depth_layer(float4 position [[position]], depth2d_ms_array<float> t [[texture(0)]], constant uint &layer [[buffer(0)]])
{
    WHICH(t)
    return float4(t.read(at >> 1, layer, sample), t.get_array_size(), 0, 1);
}

// The same by kernels: what the texture says of itself, then each sample in a word
kernel void samples_words(device uint *out [[buffer(0)]], texture2d_ms<float> t [[texture(0)]], constant float &scale [[buffer(1)]], uint2 at [[thread_position_in_grid]])
{
    const uint width = t.get_width(), pixel = at.y * width + at.x;
    if (pixel == 0) {
        out[0] = width, out[1] = t.get_height(), out[2] = t.get_num_samples();
    }
    for (uint k = 0; k < 4; k++) {
        const uint4 numbers = uint4(rint(t.read(at, k) * scale));
        out[4 + 4 * pixel + k] = numbers.x | numbers.y << 8 | numbers.z << 16 | numbers.w << 24;
    }
}

kernel void samples_words_numbers(device uint *out [[buffer(0)]], texture2d_ms<uint> t [[texture(0)]], uint2 at [[thread_position_in_grid]])
{
    for (uint k = 0; k < 4; k++) {
        const uint4 numbers = t.read(at, k);
        out[4 * (at.y * t.get_width() + at.x) + k] = numbers.x | numbers.y << 8 | numbers.z << 16 | numbers.w << 24;
    }
}

kernel void samples_words_depth(device uint *out [[buffer(0)]], depth2d_ms<float> t [[texture(0)]], uint2 at [[thread_position_in_grid]])
{
    for (uint k = 0; k < 4; k++) {
        out[4 * (at.y * t.get_width() + at.x) + k] = uint(rint(t.read(at, k) * 256));
    }
}

// Two views of what is drawn (vertex amplification): each vertex runs for both, and the viewport and the layer that it names are of the first
struct ViewVaryings {
    float4 position [[position]];
    float4 colour;
    uint layer [[render_target_array_index]];
    uint viewport [[viewport_array_index]];
};

vertex ViewVaryings stage_views(StageVertex in [[stage_in]], ushort view [[amplification_id]], ushort views [[amplification_count]], uint instance [[instance_id]])
{
    const float2 at = in.position.xy * 0.5f + float2(view != 0 ? 0.25f : -0.25f, instance == 0 ? 0.25f : -0.25f);
    return {float4(at, in.position.z, 1), float4(in.colour.rg, float(view) * 0.5f, float(views) * 0.25f), instance, 0};
}

fragment float4 stage_views_colour(ViewVaryings in [[stage_in]], ushort view [[amplification_id]])
{
    return float4(in.colour.r, in.colour.g + float(in.layer) * 0.25f, in.colour.b + float(in.viewport) * 0.25f, view == 0 ? 1 : 0.5f);
}

// ---- runs of patches: instances of a small pattern of points, each with a record of its own (tools/scenes.m, patchScenes) ----

struct RunPoint {
    float2 at [[attribute(0)]];
    uint2 record [[attribute(1)]]; // steps by instance: the cell of the picture that the pattern fills, its colour in 16ths
};

struct RunPointAlone {
    float2 at [[attribute(0)]];
};

/// A pattern in one of 4 x 4 cells of 16 pixels, with 2 pixels left free around it
static Coloured inCell(float2 at, uint2 record)
{
    const float2 cell = float2(record.x % 4, record.x / 4);
    return {float4((cell * 16 + 2 + at * 12) / 32 - 1, 0.5f, 1), float4(record.y / 16.0f, 0.25f + at.x * 0.5f, 0.25f + at.y * 0.5f, 1)};
}

vertex Coloured runs_attribute(RunPoint in [[stage_in]])
{
    return inCell(in.at, in.record);
}

/// The same with the record read from memory by the instance's number, which begins at the base instance
vertex Coloured runs_memory(RunPointAlone in [[stage_in]], const device uint4 *records [[buffer(1)]], uint instance [[instance_id]])
{
    return inCell(in.at, records[instance].xy);
}
