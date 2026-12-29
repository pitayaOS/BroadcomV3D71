// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// fetch.metal: fragment functions that read the colour which is in the frame, for caprobe --fetch. tools/build-plugin.sh makes
// build/fetch.metallib of it with Metal's compiler.
#include <metal_stdlib>
using namespace metal;

struct In {
    float2 position [[attribute(0)]];
};

struct Out {
    float4 position [[position]];
};

vertex Out fetch_vertex(In in [[stage_in]])
{
    Out out;
    out.position = float4(in.position, 0, 1);
    return out;
}

// The channels turned by one: any mix-up of them shows
fragment float4 fetch_turn(float4 was [[color(0)]])
{
    return float4(was.g, was.b, was.r, was.a);
}

// Added to: what an earlier draw of the same pass wrote has to be what is read
fragment float4 fetch_add(float4 was [[color(0)]])
{
    return float4(was.r + 0.25, was.g, was.b - 0.25, was.a);
}

// A texture's pixel at the place of the pixel that is drawn: a picture drawn so into a target of its size is the picture
fragment float4 read_texture(Out in [[stage_in]], texture2d<float> picture [[texture(0)]])
{
    return picture.read(uint2(in.position.xy));
}
