// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// linked.metal: a visible function for tools/scenes.metal's scene_linked, in a module of its own
#include <metal_stdlib>
using namespace metal;

// It calls Metal's own operations as well, which its module declares as it declares the function it is linked to
[[visible]] float4 scene_tint(float4 colour, float amount)
{
    return float4(colour.b, saturate(colour.g * amount), sqrt(colour.r), 1);
}
