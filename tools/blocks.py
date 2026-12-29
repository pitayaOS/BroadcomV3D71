# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""blocks.py: products of matrices by blocks of 32 x 32 in OpenCL, for tools/blocks.c: how a kernel gets the row and the column of its block, and how long a row is."""
import itertools

for T, places, limit in itertools.product(("int", "size_t"), ("size", "linear", "plain"), ("whole", "min")):
    row = "W" if places == "size" else "32"
    ids = {"size": f"const {T} lx = get_local_id(0), ly = get_local_id(1), W = get_local_size(0), gx = get_group_id(0) * W, gy = get_group_id(1) * W;",
           "linear": f"const {T} me = get_local_id(1) * get_local_size(0) + get_local_id(0), lx = me % 32, ly = me / 32, gx = get_group_id(0) * 32, gy = get_group_id(1) * 32;",
           "plain": f"const {T} lx = get_local_id(0), ly = get_local_id(1), gx = get_group_id(0) * 32, gy = get_group_id(1) * 32;"}[places]
    end = row if limit == "whole" else "n"
    each = f"for ({T} i = 0; i < 8; i++)"
    print(f"""__kernel void {T}_{places}_{limit}(__global const float *restrict A, __global const float *restrict B, __global const float *restrict bias, __global float *restrict D,
    const int M, const int N, const int K)
{{
    __local float a[1024]; __local float b[1024]; {ids} float s[8]; {each} s[i] = bias[gx + lx];
    for ({T} k = 0; k < K; k += {row}) {{
        const {T} n = min(({T}){row}, ({T})(K - k));
        {each} {{ const {T} r = ly * 8 + i; a[r * {row} + lx] = A[(gy + r) * K + k + lx]; b[r * {row} + lx] = B[(k + r) * N + gx + lx]; }}
        barrier(CLK_LOCAL_MEM_FENCE);
        for ({T} z = 0; z < {end}; z++) {{ const float v = b[z * {row} + lx]; {each} s[i] += a[(ly * 8 + i) * {row} + z] * v; }}
        barrier(CLK_LOCAL_MEM_FENCE);
    }}
    {each} D[(gy + ly * 8 + i) * N + gx + lx] = s[i];
}}""")
