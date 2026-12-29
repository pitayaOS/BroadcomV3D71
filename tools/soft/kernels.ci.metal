// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// Core Image functions of a program's own, for tools/soft/pictures.m: a colour, a place, any place
#include <CoreImage/CoreImage.h>
using namespace metal;

[[stitchable]] float4 tinted(coreimage::sample_t s, float by) { return float4(s.b * by, s.r, s.g, s.a); }

[[stitchable]] float2 waved(float by, coreimage::destination d) { return d.coord() + float2(by * sin(d.coord().y / 9), 0); }

[[stitchable]] float4 spread(coreimage::sampler s, float by, coreimage::destination d)
{
    return (s.sample(s.transform(d.coord() + float2(by, 0))) + s.sample(s.transform(d.coord() - float2(0, by)))) / 2;
}
