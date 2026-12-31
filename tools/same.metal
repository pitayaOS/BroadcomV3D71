// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// same.metal: functions for tools/same.sh, which compiles them for several versions of macOS, and with one of these words changed at a time
#include <metal_stdlib>
using namespace metal;
#ifndef TABLE
#define TABLE 26, 5     // the numbers of an SDK's version, which is the very same constant in the module then
#endif
#ifndef COUNT
#define COUNT 2
#endif
#ifndef KIND
#define KIND packed_uint3 // has three numbers of 32 bits in it, as the version of an SDK with three parts
#endif
#ifndef SCALE
#define SCALE 1.5f
#endif
#ifndef MIX
#define MIX(a, b) ((a) - (b))
#endif
#ifndef PLACE
#define PLACE 1
#endif
#ifndef FILTER
#define FILTER filter::linear
#endif
#ifndef MOST
#define MOST 64
#endif
#ifndef CASE
#define CASE 9
#endif
#ifndef SPACE
#define SPACE device
#endif
#ifndef SMALL
#define SMALL half
#endif
#ifndef SETTING
#define SETTING 3
#endif
#ifndef ALIGNED
#define ALIGNED 4
#endif
#ifndef BEFORE
#define BEFORE
#endif

constant uint numbers[COUNT] = {TABLE};
constant uint setting [[function_constant(SETTING)]];
struct alignas(ALIGNED) Row { uint of[COUNT]; };

[[gnu::noinline]] float called(float a, SPACE const float *b, uint i) { return MIX(a * SCALE, b[i]); }

[[max_total_threads_per_threadgroup(MOST)]]
kernel void same_kernel(device KIND *to [[buffer(0)]], SPACE const float *from [[buffer(PLACE)]], device Row *rows [[buffer(2)]], uint i [[thread_position_in_grid]])
{
    float a = called(from[i], from, i + setting);
    for (uint k = 0; k < rows[i].of[1]; k++) {
        switch (rows[k].of[0]) {
        case 1: a += 2; break;
        case CASE: a = called(a, from, k); break;
        case 77: a = sin(a); break;
        case 91: a = -a; break;
        default: a *= from[k];
        }
    }
    Row r = rows[i];
    r.of[0] = numbers[i % COUNT];
    rows[i + 1] = r;
    to[i][numbers[i % COUNT] % 2] = uint(a);
}

struct Between { float4 place [[position]]; float2 at; vec<SMALL, 4> colour; };

vertex Between same_vertex(uint i [[vertex_id]], constant float4 *places [[buffer(0)]])
{
    return {places[i], places[i].xy * SCALE, vec<SMALL, 4>(places[i].zwxy)};
}

BEFORE fragment float4 same_fragment(Between in [[stage_in]], texture2d<float> picture [[texture(0)]])
{
    constexpr sampler how(FILTER, address::clamp_to_edge);
    return MIX(picture.sample(how, in.at), float4(in.colour)) * float(numbers[uint(in.place.x) % COUNT]);
}

// (its setting is put in while a program runs)
fragment float4 same_set(Between in [[stage_in]])
{
    return setting > 4 ? in.at.xyxy * SCALE : float4(in.colour) / float(setting);
}
