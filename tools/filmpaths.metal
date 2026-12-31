// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// filmpaths.metal: who else may write a film's numbers, for tools/filmpaths.m
#include "films.metal"

struct Address {
    device float *to;
};

struct Pointed {
    constant Film *film;
};

kernel void copies(device float *to [[buffer(0)]], constant float *from [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    to[i] = from[i];
}

/// By an address that a buffer has
kernel void copies_far(constant Address &a [[buffer(0)]], constant float *from [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    a.to[i] = from[i];
}

kernel void copies_image(texture2d<float, access::write> to [[texture(0)]], constant float4 *from [[buffer(1)]], uint2 i [[thread_position_in_grid]])
{
    to.write(from[i.y * to.get_width() + i.x], i);
}

/// The same by drawing: a pixel is four numbers
vertex float4 whole(uint i [[vertex_id]])
{
    return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1);
}

fragment float4 paints(float4 at [[position]], constant float4 *from [[buffer(1)]], constant uint &wide [[buffer(2)]])
{
    return from[uint(at.y) * wide + uint(at.x)];
}

/// Without a pixel, before the film's draw in its pass
vertex float4 hands_first(uint i [[vertex_id]], device float *to [[buffer(1)]], constant float *from [[buffer(2)]])
{
    for (uint k = 0; k < sizeof(Film) / 4; k++) {
        to[k] = from[k];
    }
    return float4(-3, -3, 0, 1);
}

vertex float4 hands_far(uint i [[vertex_id]], constant Address &a [[buffer(1)]], constant float *from [[buffer(2)]])
{
    for (uint k = 0; k < sizeof(Film) / 4; k++) {
        a.to[k] = from[k];
    }
    return float4(-3, -3, 0, 1);
}

/// What lies over a film (COVER)
fragment float4 covers() { return float4(0.125, 0.75, 0.5, 1); }
fragment float4 nothing()
{
    return 0;
}

/// A film whose numbers are behind an address in a buffer: that stays the same when they change
fragment half4 film_pointed(Out in [[stage_in]], constant Pointed &p [[buffer(1)]], constant Matrix &tint [[buffer(2)]], texture2d<half> brightness [[texture(0)]],
                            texture2d<half> colour [[texture(1)]], sampler s [[sampler(0)]])
{
    constant Film &f = *p.film;
    const float3 x = saturate(mixed(planes(in, brightness, colour, s), f.yuv));
    return half4(half3(mixed(curved(mixed(curved(x, f.toLight), f.screen), f.toScreen), tint)), 1);
}

/// Reads two of its pass's colours, the second only if a number says so
struct Two {
    half4 first [[color(0)]];
    half4 spare [[color(1)]];
};
fragment half4 film_spare(Out in [[stage_in]], constant Film &f [[buffer(1)]], constant int &reads [[buffer(2)]], Two was, texture2d<half> brightness [[texture(0)]],
                          texture2d<half> colour [[texture(1)]], sampler s [[sampler(0)]])
{
    float3 x = saturate(mixed(planes(in, brightness, colour, s), f.yuv)) + float3(was.first.xyz) * 0.25f;
    if (reads != 0) {
        x += float3(was.spare.xyz) * 0.5f;
    }
    return half4(half3(curved(mixed(curved(saturate(x), f.toLight), f.screen), f.toScreen)), 1);
}
