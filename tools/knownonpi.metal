// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// knownonpi.metal: for tools/knownonpi.m, beside the functions of tools/films.metal
#include "films.metal"

/// 1/x as the GPU has it: of powers of two the compiler works it out beforehand, for programs for known numbers
kernel void reciprocals(constant uint *x [[buffer(0)]], device uint *out [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    out[i] = as_type<uint>(1.0f / as_type<float>(x[i]));
}

/// The light on a pane's edge as film_rim has it, but each pixel that is not given up is opaque: so a picture that was clear before shows which these were
fragment half4 rim_marked(Out in [[stage_in]], constant Glass &g [[buffer(1)]], texture2d<half> shape [[texture(0)]], sampler s [[sampler(0)]])
{
    const half line = lineOf(in.uv, float(shape.sample(s, in.uv).r), g);
    if (line <= half(0)) {
        discard_fragment();
    }
    return half4(lightOf(half3(half2(in.uv), line), line, g) * line, 1);
}

/// A pixel of a picture that lies one to one, by whatever sampler
fragment float4 as_it_is(Out in [[stage_in]], texture2d<float> picture [[texture(0)]], sampler s [[sampler(0)]])
{
    return picture.sample(s, in.uv);
}
