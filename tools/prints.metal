// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// Kernels that print (os_log), for tools/prints.m. Each is run by 256 threads, "part" by 53 of threadgroups of 32
#include <metal_stdlib>
#include <metal_logging>
using namespace metal;
constant os_log mine("some.program", "numbers");

kernel void simple(device uint *o [[buffer(0)]], uint i [[thread_position_in_grid]])
{
    os_log_default.log("thread %u", i);
    o[i] = i;
}

// each kind of number, alone in its place and after a smaller one
kernel void kinds(device float4 *o [[buffer(0)]], constant float4 *x [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    const float4 v = x[i];
    os_log_default.log("%u: %f, %v4hlf|%v3hlf|%v2hlf, %.3e %g", i, v.x, v, v.xyz * 3, v.zw, v.y * 1e30f, v.z * 1e-30f);
    os_log_default.log("%u: %hhd %v4hhu %hd %v3hd %v2hld %ld %lx %c%%", i, char(i), uchar4(uint4(i) * uint4(1, 3, 5, 7)), short(i * 777), short3(ushort3(i * 11, i * 13, i * 17)),
                       int2(i, -int(i)), long(i) * -123456789012l, ulong(i) << 33 | i, char('a' + i % 26));
    os_log_default.log("%u: %f %v3hf %f", i, half(v.w), half3(v.xyz), i % 3 == 0 ? INFINITY : i % 3 == 1 ? -0.0f : 1.5f);
    o[i] = v;
}

kernel void levels(device uint *o [[buffer(0)]], uint i [[thread_position_in_grid]])
{
    if (i % 7 == 0) mine.log_error("error %u", i);
    if (i % 7 == 1) mine.log_debug("debug %u", i);
    if (i % 7 == 2) mine.log_info("info %u", i);
    if (i % 7 == 3) mine.log("notice %u", i);
    if (i % 7 == 4) mine.log_fault("fault %u", i);
    if (i % 7 == 5) mine.log_with_type(log_type_error, "of a type %u", i);
    if (i % 7 == 6) os_log_disabled.log("nobody hears %u", i);
    for (uint k = 0; k < i % 5; k++) mine.log("%u, time %u", i, k);
    o[i] = i;
}

kernel void bare(device uint *o [[buffer(0)]], uint i [[thread_position_in_grid]])
{
    if ((i & 15) == 5) os_log_default.log("no number at all");
    o[i] = i;
}

// a grid whose last threadgroup is cut, and a barrier, to which the threads come that are not there
kernel void part(device uint *o [[buffer(0)]], threadgroup uint *w [[threadgroup(0)]], uint i [[thread_position_in_grid]], uint l [[thread_index_in_threadgroup]])
{
    w[l] = i;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    os_log_default.log("%u was there, beside %u", i, w[l & ~1u]);
    o[i] = w[l];
}

// SIMD groups, a log handed to a function, more kinds of number, a loop with a barrier in it
kernel void grouped(device uint *o [[buffer(0)]], uint i [[thread_position_in_grid]], uint n [[threads_per_simdgroup]], uint lane [[thread_index_in_simdgroup]])
{
    const uint all = simd_sum(1u), last = simd_shuffle_xor(i, 1u);
    if (all == n && last == (i ^ 1)) os_log_default.log("thread %u stands beside %u", i, last);
    o[i] = lane;
}
static void say(constant os_log &log, uint k) { log.log("passed on %u", k); }
kernel void passed(device uint *o [[buffer(0)]], uint i [[thread_position_in_grid]])
{
    if (i & 1) say(mine, i); else say(os_log_default, i);
    os_log_default.log("%d %hhx %v2lu %v4hhd %hu %x", i > 9, uchar(i), ulong2(i, i + 1) * 0x100000001ul, char4(i, -int(i), 3, 4), ushort(i * 257), i * 0x1010101);
    o[i] = i;
}
kernel void waits(device uint *o [[buffer(0)]], threadgroup uint *w [[threadgroup(0)]], uint i [[thread_position_in_grid]], uint l [[thread_index_in_threadgroup]])
{
    w[l] = i;
    for (uint k = 0; k < 3; k++) {
        threadgroup_barrier(mem_flags::mem_threadgroup);
        const uint seen = w[(l + 1) & 31];
        if (((i + k) & 3) == 0) os_log_default.log("turn %u: %u sees %u", k, i, seen);
        threadgroup_barrier(mem_flags::mem_threadgroup);
        w[l] += 100;
    }
    o[i] = w[l];
}

// Logs and kinds that are chosen while the kernel runs. This Mac's GPU forgets the names of a log that is chosen among more than two, or with Metal's own among
// them; so each line says which it has to have: 0 none, 1 "numbers", 2 "others", 3 "one"
constant os_log other("some.program", "others"), third("some.program", "one");
kernel void chosen(device uint *o [[buffer(0)]], uint i [[thread_position_in_grid]])
{
    (i & 1 ? mine : other).log("one of two %u named %u", i, i & 1 ? 1 : 2);
    (i % 3 == 0 ? mine : i % 3 == 1 ? other : third).log_error("one of three %u named %u", i, i % 3 + 1);
    (i & 1 ? os_log_disabled : mine).log("chosen %u, silent %u named 1", i, i & 1);
    (i & 1 ? mine : os_log_default).log("mixed %u named %u", i, i & 1);
    o[i] = i;
}
kernel void ofkinds(device uint *o [[buffer(0)]], uint i [[thread_position_in_grid]])
{
    const log_type t[5] = {log_type_default, log_type_info, log_type_debug, log_type_error, log_type_fault};
    mine.log_with_type(i & 1 ? log_type_error : log_type_debug, "kind of two %u", i);
    (i & 2 ? mine : other).log_with_type(t[i % 5], "kind of five %u", i);
    o[i] = i;
}
kernel void turns(device uint *o [[buffer(0)]], constant uint *w [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    constant os_log *l = i & 4 ? &mine : &third;
    for (uint k = 0; k < (w[4 * i] >> 23) % 5; k++) {
        l->log("%u turn %u named %u", i, k, k == 0 ? (i & 4 ? 1 : 3) : (k & 1) == ((i & 4) != 0) ? 2 : 1);
        l = l == &mine ? &other : &mine;
    }
    o[i] = i;
}
// for tools/prints.m with WHOLEWAY, on the plug-in's whole way: a number of the dispatch's own, a loop that never stops talking, and one that fails
kernel void counted(device uint *o [[buffer(0)]], constant uint &from [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    os_log_default.log("thread %u", from + i);
    o[i] = i;
}
kernel void talks(device uint *o [[buffer(0)]], constant uint &times [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    for (uint k = 0; k < times; k++) os_log_default.log("thread %u", k * 64 + i);
    o[i] = i;
}
kernel void fails(device uint *o [[buffer(0)]], constant uint &from [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    os_log_default.log("thread %u", from + i);
    o[0x30000000u + i] = i;
}
// for WHOLEWAY too: what several files of compiler/ do to one kernel. SIMD groups of 32 (fold.c), a sum of bytes that shows halves (exact.c), one of two
// buffers of which one may be unset, behind the zeros that there are (unset.c), and a line of each SIMD group (printing.c)
kernel void together(texture2d<float> t [[texture(0)]], device float *o [[buffer(0)]], device const float *a [[buffer(2)]], device const float *b [[buffer(3)]],
                     uint i [[thread_index_in_threadgroup]], uint lane [[thread_index_in_simdgroup]], uint group [[simdgroup_index_in_threadgroup]])
{
    device const float *from = a;
    if (i % 3 == 0) from = b;
    const float sum = simd_sum(t.read(uint2(i % 16, i / 16)).g * 255);
    o[i] = sum + from[40000 + i];
    if (lane == 31) os_log_default.log("group %u sum %u", group, uint(sum * 16 + 0.5f));
}
