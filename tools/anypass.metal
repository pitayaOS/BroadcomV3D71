// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// For tools/anypass.m: one fragment function that reads and gives any of five colours, as its constants say
#include <metal_stdlib>
using namespace metal;

constant bool r0 [[function_constant(0)]], r1 [[function_constant(1)]], r2 [[function_constant(2)]], r3 [[function_constant(3)]], r4 [[function_constant(4)]];
constant bool g0 [[function_constant(5)]], g1 [[function_constant(6)]], g2 [[function_constant(7)]], g3 [[function_constant(8)]], g4 [[function_constant(9)]];
constant bool late [[function_constant(10)]], leaves [[function_constant(11)]]; // the buffer says when the job runs what is read; some pixels are given up

struct Out { float4 place [[position]]; float2 at; };
struct All {
    float4 c0 [[color(0), function_constant(g0)]]; float4 c1 [[color(1), function_constant(g1)]]; float4 c2 [[color(2), function_constant(g2)]];
    float4 c3 [[color(3), function_constant(g3)]]; float4 c4 [[color(4), function_constant(g4)]];
};

vertex Out corner(uint i [[vertex_id]], constant float4 &box [[buffer(0)]]) // left, bottom, right, top
{
    const float2 at = float2(i & 1, i >> 1);
    return {float4(mix(box.xy, box.zw, at), 0.5, 1), at};
}

static float4 with(float4 sum, float4 one) { return clamp(fract(sum.wxyz * 1.25f + clamp(one.yzwx, 0.0f, 1.0f) * 0.75f + 0.0625f), 0.03f, 0.97f); }

fragment All any(Out in [[stage_in]], constant float4 &colour [[buffer(0)]], constant uint &way [[buffer(1)]],
                 float4 v0 [[color(0), function_constant(r0)]], float4 v1 [[color(1), function_constant(r1)]], float4 v2 [[color(2), function_constant(r2)]],
                 float4 v3 [[color(3), function_constant(r3)]], float4 v4 [[color(4), function_constant(r4)]])
{
    const uint takes = late ? way : 0xffffffffu;
    float4 sum = float4(in.at, 0.25, 0.9) * colour;
    if (leaves && fract(in.at.x * 5) < 0.3f) discard_fragment();
    if (r0 && (takes & 1) != 0) sum = with(sum, v0);
    if (r1 && (takes & 2) != 0) sum = with(sum, v1);
    if (r2 && (takes & 4) != 0) sum = with(sum, v2);
    if (r3 && (takes & 8) != 0) sum = with(sum, v3);
    if (r4 && (takes & 16) != 0) sum = with(sum, v4);
    All all;
    if (g0) all.c0 = sum;
    if (g1) all.c1 = with(sum, sum);
    if (g2) all.c2 = sum.yxwz;
    if (g3) all.c3 = sum.zwxy;
    if (g4) all.c4 = sum.ywxz;
    return all;
}
