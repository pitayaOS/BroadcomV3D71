// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// batches.metal: for tools/batches.m. A convolution of 3 x 3, 32 channels to 32, halves: 36 rounds, nine places by four times eight channels. In
// each round the 128 threads of a threadgroup fetch a table of 32 x 8 weights together, two a thread, wait, calculate, and wait again. A thread has one output channel of two pixels.
// What is waited for, and when, is what the kernels differ in:
//   twice      fetch, wait, calculate, wait
//   turns      two tables, each round takes the other one: fetch, wait, calculate; no thread writes what another one may still read
//   ahead      the same, and the next round's table is fetched before this round's is calculated with: fetch the first; then fetch the next, wait, calculate
//   batch<n>   n tables are fetched, then one wait, then n rounds are calculated, then one wait
#include <metal_stdlib>
using namespace metal;
constant uint kWide = 130, kChannels = 32, kTaps = 9, kRounds = 36; // a margin of one pixel on each side

struct where_ { // of a thread
    uint member, pixel, out, x, y;
};

static where_
place(uint2 group, uint member)
{
    // 8 channels by 4 pixels by 4 groups of channels: 128 threads, each with two lines
    where_ w;
    w.member = member; w.pixel = (member >> 3) & 3; w.out = (member & 7) + (member >> 5) * 8; 
    w.x = group.x * 4 + w.pixel; w.y = group.y * 2;
    return w;
}

static void
fetch(device const half *weights, threadgroup half *table, uint member, uint round)
{
    // the weights lie in the order in which they are fetched: so each way has the same lookups, and what differs is the waiting
    const uint at = (round * 8 + (member >> 5)) * kChannels + (member & 31);
    threadgroup half *to = table + (member & 31) * 8 + (member >> 5);
    to[0] = weights[at];
    to[4] = weights[at + 4 * kChannels];
}

static void
calculate(device const half *in, threadgroup const half *table, where_ w, uint round, thread float2 &sum)
{
    const uint tap = round % kTaps, channel = round / kTaps * 8, at = ((w.y + tap / 3) * kWide + w.x + tap % 3) * kChannels + channel;
    threadgroup const half *row = table + w.out * 8;
    #pragma clang loop unroll(full)
    for (uint c = 0; c < 8; c++) {
        sum += float2(in[at + c], in[at + c + kWide * kChannels]) * float(row[c]);
    }
}

static void
finish(device half *out, where_ w, float2 sum)
{
    device half *to = out + (w.y * (kWide - 2) + w.x) * kChannels + w.out;
    to[0] = half(sum.x);
    to[(kWide - 2) * kChannels] = half(sum.y);
}

#define ARGUMENTS device const half *in [[buffer(0)]], device const half *weights [[buffer(1)]], device half *out [[buffer(2)]], threadgroup half *table [[threadgroup(0)]], \
    uint2 group [[threadgroup_position_in_grid]], uint member [[thread_index_in_threadgroup]]
#define EACH(I, STEP) _Pragma("clang loop unroll(disable)") for (uint I = 0; I < kRounds; I += STEP)
#define WAIT threadgroup_barrier(mem_flags::mem_threadgroup)

kernel void twice(ARGUMENTS)
{
    const where_ w = place(group, member);
    float2 sum = 0;
    EACH(round, 1) {
        fetch(weights, table, member, round);
        WAIT;
        calculate(in, table, w, round, sum);
        WAIT;
    }
    finish(out, w, sum);
}

kernel void turns(ARGUMENTS)
{
    const where_ w = place(group, member);
    float2 sum = 0;
    EACH(round, 1) {
        threadgroup half *mine = table + (round & 1) * 256;
        fetch(weights, mine, member, round);
        WAIT;
        calculate(in, mine, w, round, sum);
    }
    finish(out, w, sum);
}

kernel void ahead(ARGUMENTS)
{
    const where_ w = place(group, member);
    float2 sum = 0;
    fetch(weights, table, member, 0);
    EACH(round, 1) {
        WAIT;
        if (round + 1 < kRounds) {
            fetch(weights, table + ((round + 1) & 1) * 256, member, round + 1);
        }
        calculate(in, table + (round & 1) * 256, w, round, sum);
    }
    finish(out, w, sum);
}

#define BATCH(N) kernel void batch##N(ARGUMENTS) \
{ \
    const where_ w = place(group, member); \
    float2 sum = 0; \
    EACH(first, N) { \
        _Pragma("clang loop unroll(full)") for (uint k = 0; k < N; k++) { fetch(weights, table + k * 256, member, first + k); } \
        WAIT; \
        _Pragma("clang loop unroll(full)") for (uint k = 0; k < N; k++) { calculate(in, table + k * 256, w, first + k, sum); } \
        WAIT; \
    } \
    finish(out, w, sum); \
}
BATCH(2) BATCH(4)
