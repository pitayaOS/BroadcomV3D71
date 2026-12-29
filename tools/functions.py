#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""functions.py: the functions of Metal's standard library one by one, each in a kernel of its own, on this Mac's GPU and on a V3D.

  functions.py make <folder>      functions.metal, safe.metal, linked.metal and functions.txt there: a kernel for each line of the tables below;
                                  links.txt: the functions that a kernel's pipeline is given to link
  functions.py compare <folder>   what the kernels computed: <folder>/reference/<name>.raw (this Mac's) and <folder>/jobs/*.raw (V3D's),
                                  for each function the largest difference, and FAILED for those over what the table allows
  functions.py computed <folder>  the same for those that were computed at all, by build/qpu-run
  functions.py whole <folder>     the same for those that tools/functions.m --soft ran (<folder>/whole): all but LEFT_OUT have to be there
  functions.py own <folder>       the kernels that say one thing in two ways, both computed by build/qpu-run: compared with each other, no Mac's GPU

tools/functions.sh does all of it. x, y, z are float4 between -10 and 10 with some plain numbers among them, p, q, r uint4 of all sizes,
with the ends of the ranges among them. A line of a table: name, how far the results may be apart, and what is computed. A third number: how many of the 1024 may be further apart,
where Metal leaves it open: at the corners of a cube three pixels meet, and a gather gives four."""
import math
import os
import re
import struct
import sys

NEAR = 1e-6   # one or two steps of a 32-bit float
FAST = 2e-3   # functions that the two GPUs work out in their own ways, with Metal's fast mathematics
HALF = 2e-3   # a step or two of a 16-bit float
THREADS = 256

# How far the functions are from what they should be, in steps of a float: each kernel writes two numbers and what it makes of them, and
# compare() works out itself what that should be. Name, steps for the fast function and for the precise one (None: Metal gives the formula
# of the fast one, or an angle that it is for), and the exponents of the numbers, from and to.
STEPS = [("sin", None, 4, -20, 24), ("cos", None, 4, -20, 24), ("tan", None, 6, -20, 24), ("asin", 5, 4, -20, 0), ("acos", 5, 4, -20, 0), ("atan", 5, 5, -20, 20),
         ("sinh", None, 4, -20, 6), ("cosh", None, 4, -20, 6), ("tanh", None, 5, -20, 6), ("asinh", None, 4, -20, 20), ("atanh", None, 5, -20, 0), ("acosh", None, 4, 0, 20),
         ("exp", None, 4, -20, 6), ("exp10", None, 4, -20, 5), ("sinpi", None, 4, -20, 20), ("cospi", None, 4, -20, 20), ("tanpi", None, 6, -20, 20)]
STEPS_OF_TWO = [("atan2", 6, 6, -20, 20), ("fmod", None, 0, -10, 20)]
# precise functions of all that a float holds: angles of many turns, quotients of up to 250 bits, and powers whose results are as large and as
# small as floats get (y is chosen for that; the second row has numbers near 1, whose logarithm is small)
FAR_STEPS = [("sin", 4, 24, 126), ("cos", 4, 24, 126), ("tan", 6, 24, 126)]
FAR_STEPS_OF_TWO = [("far_fmod", "fmod", 0, -124, 126, ""), ("far_pow", "pow", 8, -100, 100, "POWER"), ("near_pow", "pow", 8, -1, 1, "POWER"), ("far_powr", "powr", 8, -100, 100, "POWER")]
POWER = " v.x = abs(v.x); v.y = (float(r.x >> 8) / 8388608 - 1) * 126 / log2(v.x);"
SIZED = "as_type<%s>((%s & 0x807fffffu) | ((%du + (%s >> 23) %% %du) << 23))"


def exact(name, x):
    """what a function of the table above should give, with the digits of a double"""
    try:
        if name.endswith("pi"):  # (exact before the product: math.sin(math.pi * x) is not)
            whole = float(round(x[0] * 2))
            a, turn = math.pi * (x[0] - whole / 2), int(whole) % 4
            s, c = [(math.sin(a), math.cos(a)), (math.cos(a), -math.sin(a)), (-math.sin(a), -math.cos(a)), (-math.cos(a), math.sin(a))][turn]
            return s if name == "sinpi" else c if name == "cospi" else s / c if c else math.inf
        if name == "powr":
            return math.pow(*x)
        return 10.0 ** x[0] if name == "exp10" else getattr(math, name)(*x)
    except (ValueError, OverflowError):
        return None


def steps(got, right):
    """the distance in steps that floats of the size of `right` are apart; the least floats are nought to the GPUs"""
    if right is None or abs(right) >= 3.4e38:
        return 0.0
    if math.isnan(got) or math.isinf(got):
        return math.inf
    if abs(right) < 2.4e-38:
        return 0.0 if abs(got) < 2.4e-38 else math.inf
    return abs(got - right) / 2.0 ** (math.frexp(right)[1] - 24)

# u and w: a and b with some that are not numbers among them; e, which is written, computed as is written there
SAFE = ("float4 e = 0; { _Pragma(\"METAL fp math_mode(safe)\") const uint4 odd = (p >> 8) & 7, even = (q >> 8) & 7; "
        "const float4 u = as_type<float4>(select(as_type<uint4>(x), uint4(0x7fc00000), odd == 0)), w = as_type<float4>(select(select(as_type<uint4>(y), uint4(0x7fc00000), even == 1), as_type<uint4>(u), even == 2)); ")

FLOATS = []
for name, scale, off in (("sin", 1, 0), ("cos", 1, 0), ("tan", .14, 0), ("sinpi", .2, 0), ("cospi", .2, 0), ("tanpi", .04, 0), ("asin", .1, 0), ("acos", .1, 0),
                         ("atan", 1, 0), ("sinh", .5, 0), ("cosh", .5, 0), ("tanh", .5, 0), ("asinh", 1, 0), ("acosh", .5, 6.5), ("atanh", .095, 0),
                         ("exp", .5, 0), ("exp2", 1, 0), ("exp10", .3, 0), ("log", 1, 10.25), ("log2", 1, 10.25), ("log10", 1, 10.25), ("sqrt", 1, 10),
                         ("rsqrt", 1, 10.25)):
    e = "x * %s + %s" % (scale, off)
    FLOATS.append((name, FAST, "%s(%s)" % (name, e)))
    FLOATS.append((name + "_half", 8e-3, "float4(%s(half4(%s)))" % (name, e)))
    FLOATS.append((name + "_precise", FAST if name not in ("sqrt", "rsqrt") else NEAR, "precise::%s(%s)" % (name, e)))
for name in ("abs", "fabs", "ceil", "floor", "fract", "rint", "round", "trunc", "sign", "saturate"):
    FLOATS.append((name, NEAR if name != "fract" else 1e-5, "%s(x)" % name))
    FLOATS.append((name + "_half", HALF, "float4(%s(half4(rint(x * 64) / 64)))" % name))
FLOATS += [
    ("atan2", FAST, "atan2(x, y)"), ("atan2_half", 8e-3, "float4(atan2(half4(x), half4(y)))"), ("copysign", 0, "copysign(x, y)"), ("copysign_half", HALF, "float4(copysign(half4(x), half4(y)))"),
    ("fdim", NEAR, "fdim(x, y)"), ("fmax", 0, "fmax(x, y)"), ("fmin", 0, "fmin(x, y)"), ("max", 0, "max(x, y)"), ("min", 0, "min(x, y)"),
    ("fmod", 1e-4, "fmod(x, y + sign(y) * 0.25f + 0.125f)"), ("pow", FAST, "pow(abs(x) + 0.1f, y * 0.4f)"), ("powr", FAST, "powr(abs(x) + 0.1f, y * 0.4f)"),
    ("pow_square", FAST, "pow(x, 2.0f)"), ("pow_cube", FAST, "pow(x, 3.0f)"), ("pow_nought", FAST, "pow(float4(0, 0, x.x, abs(x.y)), float4(0, 2, 0, 0) + y * 0)"),
    ("pow_negative", FAST, "pow(-abs(x) - 0.1f, rint(y * 0.3f))"), ("pow_clamped", FAST, "pow(saturate(x), rint(abs(y)))"), ("pow_whole", FAST, "pow(x, rint(y * 0.3f))"), ("pow_half", 2e-2, "float4(pow(half4(abs(x) + 0.1f), half4(y * 0.2f)))"),
    ("ldexp", NEAR, "ldexp(x, int4(y))"), ("step", 0, "step(x, y)"), ("nextafter", 0, "nextafter(x, y)"), ("clamp", 0, "clamp(x, min(y, z), max(y, z))"),
    ("fma", 1e-5, "fma(x, y, z)"), ("mix", 1e-5, "mix(x, y, z * 0.1f)"), ("smoothstep", 1e-5, "smoothstep(min(y, z), max(y, z) + 1, x)"),
    ("max3", 0, "max3(x, y, z)"), ("min3", 0, "min3(x, y, z)"), ("median3", 0, "median3(x, y, z)"), ("fmedian3", 0, "fmedian3(x, y, z)"),
    ("divide", NEAR, "divide(x, y + 20)"), ("operator_divide", NEAR, "x / (y + 20)"), ("operator_modulo", 1e-4, "x - (y + 20) * trunc(x / (y + 20))"),
    ("cross", 1e-5, "float4(cross(x.xyz, y.xyz), 0)"), ("distance", 1e-5, "float4(distance(x, y), distance(x.xyz, y.xyz), distance(x.xy, y.xy), 0)"),
    ("distance_squared", 1e-5, "float4(distance_squared(x, y), distance_squared(x.xyz, y.xyz), distance_squared(x.xy, y.xy), 0)"),
    ("dot", 1e-4, "float4(dot(x, y), dot(x.xyz, y.xyz), dot(x.xy, y.xy), 0)"), ("faceforward", 1e-5, "faceforward(x, y, z)"),
    ("length", 1e-5, "float4(length(x), length(x.xyz), length(x.xy), 0)"), ("length_squared", 1e-5, "float4(length_squared(x), length_squared(x.xyz), length_squared(x.xy), 0)"),
    ("normalize", 1e-5, "normalize(x)"), ("reflect", 1e-4, "reflect(x, normalize(y))"), ("refract", 1e-4, "refract(normalize(x), normalize(y), 0.8f)"),
    ("transpose", 1e-5, "transpose(float4x4(x, y, z, x + y)) * z"), ("matrix_vector", 1e-4, "float4x4(x, y, z, x - z) * y"), ("vector_matrix", 1e-4, "y * float4x4(x, y, z, x - z)"),
    ("matrix_matrix", 1e-3, "(float4x4(x, y, z, x) * float4x4(y, z, x, z))[2]"), ("matrix3x2", 1e-4, "float4(float3x2(x.xy, y.xy, z.xy) * x.xyz, 0, 1)"),
    ("matrix_half", 7e-2, "float4(float3(half3x3(half3(x.xyz), half3(y.xyz), half3(z.xyz)) * half3(y.xyz)), 0)"),
    ("determinant", 1e-2, "float4(determinant(float2x2(x.xy, y.xy)), determinant(float3x3(x.xyz, y.xyz, z.xyz)), determinant(float4x4(x, y, z, x.wzyx)) * 0.01f, 0)"),
    ("dfdx_none", 0, "x"), ("select", 0, "select(x, y, z > 0)"), ("isnan", 0, "float4(isnan(x))"), ("isinf", 0, "float4(isinf(x))"), ("isfinite", 0, "float4(isfinite(x))"),
    ("isnormal", 0, "float4(isnormal(x + 11))"), ("signbit", 0, "float4(signbit(x - 0.5f))"), ("isordered", 0, "float4(isordered(x, y))"), ("isunordered", 0, "float4(isunordered(x, y))"),
    ("half_add", HALF, "float4(half4(x) + half4(y))"), ("half_multiply", HALF, "float4(half4(x) * half4(y))"), ("half_divide", HALF, "float4(half4(x) / half4(y + 20))"),
    ("half_of_half", HALF, "float4(as_type<half4>(as_type<ushort4>(half4(x))))"), ("half_dot", 7e-2, "float4(dot(half4(x), half4(y)))"),
    # a whole number that is no float, one that does not fit, what is not a number, and the step after a half
    ("int_float_int", 0, "float4(int4(float4(int4(p))) - int4(p))"), ("uint_float_uint", 0, "float4(uint4(float4(p >> 4)) - (p >> 4))"),
    ("float_int_float", NEAR, "float4(int4(x * 1e9f)) / 1e9f"), ("float_uint_float", NEAR, "float4(uint4(x * 1e9f)) / 1e9f"),
    ("sign_zero", 0, "sign(as_type<float4>(uint4(0x80000000, 0, 0x80000000, 0x3f800000) ^ (p & 0x80000000)))"),
    ("float_int_none", 0, "float4(int4(as_type<float4>((p & 0x80000000) | uint4(0x7fc00000, 0x7f800000, 0x7f000000, 0x4f000000))))"),
    ("nextafter_half", 0, "float4(nextafter(half4(x), half4(y)))"), ("nextafter_half_zero", 0, "float4(nextafter(half4(0, -0.0h, 1, -1), half4(y))) * 16777216"),
    ("copysign_zero", 0, "1 / copysign(float4(0.5f), as_type<float4>(p & 0x80000000))"), ("unpack_snorm10a2", NEAR, "unpack_snorm10a2_to_float(p.x)"),
    # precise functions of numbers that are far out: many turns, where e^x is no float and its inverse is none, endless ones
    ("far_sine", 5e-6, "precise::sin(x * 3e7f)"), ("far_cosine", 5e-6, "precise::cos(x * 3e7f)"),
    ("far_turns", 0, "float4(precise::cospi(floor(x.xy * 1e7f)), precise::sinpi(x.xy * 1e12f))"),
    ("far_tangent", 0, "precise::tanpi(x * 1e12f)"),
    ("far_sinh", NEAR, "precise::sinh(copysign(86.5f + float4(q & 23) / 8, x)) * 1e-36f"), ("far_cosh", FAST, "fast::cosh(copysign(86.5f + float4(q & 17) / 8, x)) * 1e-36f"),
    ("far_angle", NEAR, "precise::atan2(copysign(float4(INFINITY, INFINITY, 1, 0), x), copysign(float4(INFINITY, 1, INFINITY, 0), y))"),
    ("far_none", 0, "as_type<float4>((as_type<uint4>(float4(precise::atan2(as_type<float2>(p.xy | 0x7fc00000), y.xy), precise::tanh(as_type<float2>(p.zw | 0x7fc00000)))) & 0x7f800000) >> 4)"),
    ("half_mix", HALF * 4, "float4(mix(half4(x), half4(y), half4(abs(z) * 0.1f)))"), ("half_clamp", HALF, "float4(clamp(half4(x), half4(-2.0h), half4(3.0h)))"),
]
# a function that also writes through a pointer: what comes before, and what is computed
PARTS = [
    ("frexp", NEAR, "int4 e; float4 f = frexp(x, e);", "f + float4(e)"), ("frexp_e", 0, "int4 e; frexp(x, e);", "float4(e)"),
    ("frexp_half", HALF, "int4 e; half4 f = frexp(half4(x), e);", "float4(f) + float4(e)"), ("frexp_one", 0, "int e; float f = frexp(x.y, e);", "float4(f, e, 0, 0)"),
    ("frexp_edges", 0, "int4 e; float4 f = frexp(as_type<float4>((p & 0x80000000) | uint4(0, 0x7f800000, 0x7f7fffff, 0x00800001)), e);", "float4(f.xzw, isinf(f.y) ? 1 : 0) + float4(e.x, e.z, e.w, 0)"),
    ("modf", 1e-5, "float4 w; float4 f = modf(x, w);", "f"), ("modf_whole", 0, "float4 w; modf(x, w);", "w"),
    ("sincos", FAST, "float4 cosine; float4 sine = sincos(x, cosine);", "sine * 0.75f + cosine"), ("ilogb", 0, "", "float4(ilogb(abs(x) + 0.01f))"),
    ("array_local", 0, "float t[8]; for (uint k = 0; k < 8; k++) t[k] = x[k & 3] * float(k);", "float4(t[p.x & 7], t[p.y & 7], t[p.z & 7], t[p.w & 7])"),
    ("array_constant", 0, "", "float4(kTable[p.x & 7], kTable[p.y & 7], kTable[p.z & 7], kTable[p.w & 7])"),
    ("vector_index", 0, "float4 v = x; v[p.x & 3] = y.x;", "v"), ("loop_break", 1e-4, "float s = 0; for (uint k = 0; k < 40; k++) { if (k == (p.x & 31)) break; if (k & 1) continue; s += x[k & 3]; }", "float4(s)"),
    ("switch", 0, "float s; switch (p.x & 7) { case 0: s = 1; break; case 1: s = x.x; break; case 2: case 3: s = y.x; break; case 6: s = 5; default: s = z.x; }", "float4(s, 0, 0, 1)"),
    ("nested_loops", 1e-4, "float s = 0; for (uint k = 0; k < (p.x & 7); k++) for (uint l = 0; l < (q.x & 3); l++) s += x[l] * float(k);", "float4(s)"),
    ("early_return", 0, "if (p.x & 1) { out[i] = as_type<uint4>(y); return; }", "z"), ("struct_copy", 0, "Thing t = { x, { y.x, y.y } }; Thing u = t; u.b[1] = z.x;", "u.a + float4(u.b[0], u.b[1], 0, 0)"),
    ("matrix_index", 0, "float4x4 m4(x, y, z, x); m4[p.x & 3][p.y & 3] = 1;", "m4[q.x & 3]"), ("packed", 0, "packed_float3 w(x.xyz); w.y = y.x;", "float4(float3(w), 1)"),
    ("long_memory", 0, "ulong t[4]; for (uint k = 0; k < 4; k++) t[k] = as_type<ulong>(p.xy) * (k + 1);", "float4(float2(as_type<uint2>(t[q.x & 3]) >> 8), float2(as_type<uint2>(t[q.y & 3]) >> 8))"),
    ("long_loop", 0, "ulong s = 1; for (ulong k = 0; k < ulong(p.x & 15); k++) s = s * 6364136223846793005ul + 1442695040888963407ul;", "float4(as_type<ushort4>(s))"),
    ("long_float", 1e-6, "", "float4(float(long(p.x) << 20), float(long(int(p.y)) << 20), float(ulong(p.x) * 5), float(long(int(p.x))))"),
    ("float_long", 0, "ulong a1 = ulong(abs(x.x) * 1e12f); long b1 = long(x.y * 1e12f);", "float4(as_type<ushort4>(a1 ^ ulong(b1)))"),
    ("choice_read", 0, "device const float4 *w = (p.x & 1) ? a : b;", "w[i] + w[(i + 1) & 255]"),
    ("choice_branch", 0, "device const float4 *w = a; if (p.x & 1) { w = b + 1; if (p.y & 1) w = c; }", "w[i & 127]"),
    ("choice_loop", 0, "device const float4 *w = (p.x & 1) ? a : b; float4 s = 0; for (uint k = 0; k < (q.x & 7); k++, w++) { if (k == 3) w = c; s += *w; }", "s"),
    ("choice_packed", 0, "device const uchar *w = (p.x & 1) ? (device const uchar *)m : (device const uchar *)n; device const half *h = (p.x & 2) ? (device const half *)m : (device const half *)o;", "float4(w[i], w[i + 1], isnan(h[i]) ? 0 : clamp(h[i], -100.0h, 100.0h), 0)"),
    ("choice_write", 0, "device uint *w = (p.x & 1) ? words : (device uint *)(out + i); w[(p.x & 1) ? i : 0] = 7; words[i] += 1;", "float4(words[i])"),
    ("choice_atomic", 0, "device atomic_uint *w = (p.x & 1) ? (device atomic_uint *)(words + i) : (device atomic_uint *)(out + i); atomic_store_explicit(w, 5, memory_order_relaxed); atomic_fetch_add_explicit(w, 4, memory_order_relaxed);", "float4(atomic_load_explicit(w, memory_order_relaxed))"),
    ("round_large", 0, "float4 big = float4(uint4(0x800001) + (p & 0xff));", "round(big) - big"), ("round_edge", 0, "", "round(as_type<float4>((p & 0x80000000) | (0x3efffffe + (q & 3))))"),
    ("half_chosen", 0, "device const half *h = (device const half *)a;", "float4(h[x.x > 0.5f ? 1 : 0], h[y.x > 0.5f ? 5 : 4], 0, 0)"),
    ("half_in_loop", 1e-3, "uint w = as_type<uint>(half2(x.xy)); float s = 0; for (uint k = 0; k < (p.x & 7) + 1; k++) { half h = as_type<half2>(w).y; if (q[k & 3] & 1) w = w * 5 + r[k & 3] % 77; "
     "s += isfinite(h) ? clamp(float(h), -100.0f, 100.0f) * y[k & 3] : 0; }", "float4(s)"),
    ("bool_vector", 0, "bool4 w = x > y; w = w || (z > 0);", "select(x, y, w) + float4(any(w), all(w), 0, 0)"),
    ("unpack_rgb9e5", 0, "float3 w = float3(((device const rgb9e5<float3> *)m)[i]);", "float4(w, 0)"),
    ("unpack_rg11b10f", 0, "float3 w = float3(((device const rg11b10f<float3> *)m)[i]);", "float4(select(float3(7), w, isfinite(w)), 0)"),
    # INFINITY as programs use it with fast arithmetic: a limit that nothing reaches, no limit at all, and the nearest so far
    ("endless_compared", 0, "", "float4(max(x.x, 0.0f) < INFINITY, abs(x.y) < INFINITY, !(x.z * x.z >= INFINITY), -abs(x.w) > -INFINITY)"),
    ("endless_compared_half", 0, "half4 h = half4(x);", "float4(max(h.x, 0.0h) < half(INFINITY), abs(h.y) < half(INFINITY), !(h.z * h.z >= half(INFINITY)), -abs(h.w) > -half(INFINITY))"),
    ("endless_clamp", 0, "", "float4(clamp(x.x, 0.0f, INFINITY), clamp(x.y, -INFINITY, 0.0f), median3(x.z, 0.0f, INFINITY), float(clamp(half(x.w), 0.0h, half(INFINITY))))"),
    ("endless_least", 0, "float4 v = abs(x);", "float4(min(INFINITY, v.x), min3(v.y, INFINITY, x.y + 1), max3(-v.z, -INFINITY, x.z - 1), max(-INFINITY, -v.w))"),
    ("endless_nearest", 0, "float nearest = INFINITY; int which = -1; for (uint k = 0; k < 8; k++) { float d = (a[k].x - x.x) * (a[k].x - x.x); if (d < nearest && k != (i & 7)) { nearest = d; which = k; } }",
     "float4(which, nearest < INFINITY, 0, 0)"),
    ("endless_saturated", 0, "float whole = float(i & 3), some = y.x > 0 ? 0.0f : INFINITY; half h = y.y > 0 ? 0.0h : half(INFINITY);",
     "float4(saturate(1 / whole), saturate(1 / whole - 1), saturate(some) + saturate(-some), saturate(h) + saturate(-h))"),
    # a product of 32 bits that some threads do not make, and small products after it: these must not get anything of the first
    ("product_in_loop", 0, "uint s = 1; for (uint k = 0; k < (p.x & 3); k++) s *= p.y;", "float4(as_type<ushort2>(s).x, as_type<ushort2>(s).y, (q.x & 7) * 6u, (q.y & 1023) * 100u)"),
    ("product_in_branch", 0, "uint s; if (p.x & 1) s = p.y * p.z; else s = as_type<uint>(a[p.w & 7].x);",
     "float4(as_type<ushort2>(s).x, as_type<ushort2>(s).y, (q.x & 7) * 6u, (q.y & 1023) * 100u)"),
    ("product_in_both", 0, "uint s = 1, t = 0; for (uint k = 0; k < 6; k++) { if (p.x >> k & 1) s *= p.y; else s = as_type<uint>(a[s & 7].y); t += ((q.x + k) & 255) * 7u; }",
     "float4(as_type<ushort2>(s).x, as_type<ushort2>(s).y, t, 0)"),
    # safe arithmetic: not a number is what it is, and sums stay in their order. (This Mac's GPU makes one operation of a product and a sum
    # here too; the V3D gives what the CPU does, to the bit.)
    ("safe_compare", 0, SAFE + "e.x = !(u.x < w.x); e.y = !(u.y >= w.y); e.z = !(u.z > w.z); e.w = !(u.w <= w.w); }", "e"),
    ("safe_equal", 0, SAFE + "e = float4(u == w) + 2 * float4(u != w) + 4 * float4(!(u.xyzw == u)); }", "e"),
    ("safe_ordered", 0, SAFE + "e = float4(isunordered(u, w)) + 2 * float4(isordered(u, w)) + 4 * float4((u < w) || (u > w)); }", "e"),
    ("safe_itself", 0, SAFE + "e = select(float4(1), float4(2), u != u) + select(float4(0), float4(4), u - u == 0); }", "e"),
    ("safe_branch", 0, SAFE + "for (uint k = 0; k < 4; k++) { if (!(u[k] < w[k])) e[k] = 5 + k; else e[k] = u[k] * 0 == 0 ? 2 : 3; } }", "e"),
    ("safe_kahan", 3e-3, SAFE + "float4 s = 0, l = 0; for (uint k = 0; k < 24; k++) { float4 v = a[(i + k) % 256] * 1e-3f - l, n = s + v; l = (n - s) - v; s = n; } e = s * 64 + l * 1e6f; }", "e"),
    ("safe_fma", 0, SAFE + "float4 f = as_type<float4>((p * 0x9e3779b9u + i * 0x7f4a7c15u) >> 9 | 0x3f800000u), g = as_type<float4>((q * 0x85ebca6bu + i * 0xc2b2ae35u) >> 9 | 0x3f800000u); "
     "const float4 h = f * g; e = fma(f, g, -h) * 1e7f; }", "e"),
    # what the rounding of a product, a quotient and a root left out: in fast functions too, where any other fma() is rounded as is shortest. A quotient and a root are not the same on
    # two GPUs, so that each works out with whole numbers what is right for its own
    ("fast_fma_product", 0, "float4 f = as_type<float4>((p * 0x9e3779b9u + i * 0x7f4a7c15u) >> 9 | 0x3f800000u), g = as_type<float4>((q * 0x85ebca6bu + i * 0xc2b2ae35u) >> 9 | 0x3f800000u); "
     "const float4 h = f * g;", "float4(fma(f, g, -h).xy, fma(-g, f, h).zw) * 1e7f"),
    ("fast_fma_rest", 0, "const uint4 F = (p * 0x9e3779b9u + i * 0x7f4a7c15u) >> 9 | 0x800000u, G = (q * 0x85ebca6bu + i * 0xc2b2ae35u) >> 9 | 0x800000u; const float4 f = float4(F) * 0x1p-23f, "
     "g = float4(G) * 0x1p-23f, h = f / g, s = sqrt(f); const uint4 H = as_type<uint4>(h), S = as_type<uint4>(s) & 0xffffff | 0x800000, low = 127 - (H >> 23); "
     "const float4 one = fma(-h, g, f), two = fma(s, -s, f), rest = float4(int4((F << (23 + low)) - (H & 0x7fffff | 0x800000) * G)) * 0x1p-46f, root = float4(int4((F << 23) - S * S)) * 0x1p-46f;",
     "float4(one == select(rest, rest * 0.5f, low == 1)) + 2 * float4(two == root)"),
    ("safe_fma_sizes", 0, SAFE + "float4 f = as_type<float4>((((p * 0x9e3779b9u + i * 0x7f4a7c15u) & 0x007fffffu) | ((96 + (q & 63)) << 23))), g = as_type<float4>((q * 0x85ebca6bu + i * 0xc2b2ae35u) >> 9 | 0x3f800000u), "
     "h = as_type<float4>((((r * 0x27d4eb2fu + i * 0x165667b1u) & 0x807fffffu) | ((96 + ((p >> 3) & 63)) << 23))); e = fma(f, g, h); }", "e"),
    # times a power of two nothing of the product is left out, and one of three numbers that is none has to be seen
    ("safe_fma_twos", 0, SAFE + "float4 f = as_type<float4>((((p * 0x9e3779b9u + i * 0x7f4a7c15u) & 0x807fffffu) | ((96 + (q & 63)) << 23))), "
     "h = as_type<float4>((((r * 0x27d4eb2fu + i * 0x165667b1u) & 0x807fffffu) | ((96 + ((p >> 3) & 63)) << 23))); "
     "const float4 one = fma(f, -0.5f, h), two = fma(0x1p20f, f, h), three = fma(float4(0.25f, -8, 0x1p-20f, 1), f, h), four = fma(f, float4(0.5f, 3, -2, 0x1.000002p0f), h); "
     "e = as_type<float4>(as_type<uint4>(one) ^ as_type<uint4>(two) * 3 ^ as_type<uint4>(three) * 5 ^ as_type<uint4>(four) * 7); }", "e"),
    ("safe_two_sum", 1e-5, SAFE + "float4 s = x + z * 1e-4f, v = s - x; e = ((x - (s - v)) + (z * 1e-4f - v)) * 1e5f; }", "e"),
    # not only in functions that add or multiply themselves: in those of Metal that they call
    ("safe_dot", 0, SAFE + "const float4 f = float4(1e8f, 0, -1e8f, 1) + float4(0, x.x, 0, 0); e = float4(dot(f, float4(1, 1, 1, 0)), dot(f.xyz, float3(1)), isnan(dot(u, float4(1))), 0); }", "e"),
    # 16-bit numbers to the last digit: sums that are infinite on the way, and what is left when digits are lost
    ("safe_half_range", 0, SAFE + "half4 f = half4(65504 - 32 * float4(p & 3)), g = half4(as_type<half4>(ushort4(0x7800 + (q & 0x3ff)))); e = float4(half4(f + g) - f) + float4(half4(f.x * 2.0h) == half4(INFINITY)); "
     "e = select(e, float4(-1), isinf(e)); e = select(e, float4(-2), isnan(e)); }", "e"),
    ("safe_half_digits", 0, SAFE + "half4 f = as_type<half4>(ushort4(0x3c00 + (p & 0x7ff))), g = as_type<half4>(ushort4(0x3c00 + (q & 0xfff))), h = f * g; e = float4(h - f) * 4 + float4((f + g) - g) + float4(h * h); }", "e"),
    ("safe_half_narrow", 0, SAFE + "e = float4(half4(x * 1.0001f) - half4(x)) + float4(half(z.x * 1.001f) - half(z.x)) + float4(half4(int4(p & 0xffff)) == half4(INFINITY)); }", "e"),
    # a function that is not to be optimised rounds, too, although its arithmetic is fast: so MoltenVK rounds to 16 bits
    ("plainly_narrow", 0, "", "narrowed(x * 1.0001f) - narrowed(x) + float4(narrowed(x + z * 1e-4f) == narrowed(x))"),
    ("fast_half_kept", 0, "half4 t[4]; for (uint k = 0; k < 4; k++) t[k] = half4(x * (0.0001f + 5000.0f * k));", "float4(t[p.x & 3])"),
    ("safe_sign", 0, SAFE + "e = sign(u); }", "e"), ("safe_convert", 0, SAFE + "e = float4(int4(u)) + float4(uint4(w)); }", "e"),
    ("safe_order", 1e-6, SAFE + "e = ((x + 1e6f) - 1e6f) * 16 + (y * 3.0f) / 3.0f - y; }", "e"),
    # each thread leaves the loop at a time of its own, and uses afterwards what it had in it
    ("loop_place", 0, "uint j = i, last = j + 40; while (((n[j % 256].w | uint(j == last)) & 1) == 0) j++;", "float4(m[j % 256] >> 9) + float(j)"),
    ("loop_shifted", 0, "uint j = i, last = j + 40; while (((n[j % 256].w | uint(j == last)) & 1) == 0) j++;", "float4(m[j % 256] >> 9)"),
    ("loop_read", 0, "uint j = i, last = j + 40; float4 v; for (;;) { v = a[j % 256]; if (v.y > 7 || j >= last) break; j++; }", "v"),
    ("loop_computed", 1e-5, "uint j = i, last = j + 40; float4 v; for (;;) { v = a[j % 256] * 3 + b[(j + 7) % 256]; if (v.y > 21 || j >= last) break; j += 1 + (j & 1); }", "v * 2 + float(j)"),
    ("loop_inner", 1e-5, "float4 v = 0; for (uint k = 0; k < (p.x & 7) + 1; k++) { uint j = i, last = j + 20; while ((n[(j + k) % 256].w & 3) != 0 && j < last) j++; v += a[j % 256] * float(k + 1); }", "v")
]
# the ends of functions: each of 16 numbers with each, the result and its sign. The fast pow() is right for 1, and for a power of nought.
ENDS = [("ends_pow", "precise::pow(v, w)"), ("ends_powr", "precise::powr(v, w)"), ("ends_fmod", "precise::fmod(v, w)"),
        ("ends_pow_fast", "(i & 15) == 0 || (i >> 4) == 2 || (i >> 4) == 3 || ((i & 15) == 1 && (i >> 4) != 6) ? fast::pow(v, w) : 0"),
        ("ends_sine", "isfinite(v) ? 0 : precise::sin(v)"), ("ends_cosine", "isfinite(v) ? 0 : precise::cos(v)"), ("ends_tangent", "isfinite(v) ? 0 : precise::tan(v)")]
# A half that the program makes of a float in a function for fast arithmetic is the nearest that there is, or an endless one
FLOATS += [("fast_half_narrow", 0, "float4(half4(x * 1.0001f))"), ("fast_half_range", 0, "float4(half4(x * 1e4f))"), ("fast_half_one", 0, "float4(half(x.x * 1e4f), half(y.y * 0.3f), float2(rint(half2(z.zw * 1.001f) * 64)))"),
           ("fast_half_compare", 0, "float4(half4(x * 1e4f) == half4(INFINITY)) + 2 * float4(half4(y * 1.0001f) == half4(rint(y * 64) / 64)) + 4 * float4(half4(z * 1e4f) > 65504.0h)"),
           ("fast_half_whole", 0, "float4(half4(int4(p) >> 14)) + float4(half4(q & 0xffff))"),
           ("fast_half_least", 0, "float4(half4(x * 1e-6f)) * 16777216"), ("fast_half_calculated", HALF, "float4(half4(x * 1e4f) * 0.5h)"),
           ("fast_half_whole_byte", 0, "float4(half4(uchar4(p)))")]
# Pixels in memory: what a type of packed pixels reads, and what it writes. (Of two that are as near Metal takes either: "b" and the bits of a number.)
PIXELS = []
for kind, count, holds in (("r8unorm", 1, 8), ("r8snorm", 1, 8), ("rg8unorm", 2, 8), ("rg8snorm", 2, 8), ("rgba8unorm", 4, 8), ("rgba8snorm", 4, 8), ("r16unorm", 1, 16), ("r16snorm", 1, 16),
                           ("rg16unorm", 2, 16), ("rg16snorm", 2, 16), ("rgba16unorm", 4, 16), ("rgba16snorm", 4, 16), ("rg11b10f", 3, 32), ("rgb9e5", 3, 32)):
    v, part = "float%s" % (count if count > 1 else ""), {1: "x.x * 0.12f", 2: "x.xy * 0.12f", 3: "x.xyz * exp2(trunc(y.xyz * 1.6f))", 4: "x * 0.12f"}[count]
    wide = {1: "float4(w, 0, 0, 0)", 2: "float4(w, 0, 0)", 3: "float4(select(float3(7), w, isfinite(w)), 0)", 4: "w"}[count]
    PIXELS.append(("pixel_read_" + kind, "f %g" % (NEAR if holds < 32 else 0), "const %s w = %s(((device const %s<%s> *)m)[i]);" % (v, v, kind, v), "as_type<uint4>(%s)" % wide))
    PIXELS.append(("pixel_write_" + kind, "b %d" % holds if holds < 32 else "i", "out[i] = 0; *(device %s<%s> *)(out + i) = %s;" % (kind, v, part), "out[i]"))
    if holds != 16:
        h, part = v.replace("float", "half"), part.replace("x.xyz", "rint(x.xyz * 8) / 8").replace("1.6f", "0.9f") # (numbers that a half holds: a Mac's GPU rounds once)
        PIXELS.append(("pixel_half_" + kind, "b %d" % holds if holds < 32 else "i", "out[i] = 0; *(device %s<%s> *)(out + i) = %s(%s); const %s w = %s(((device const %s<%s> *)m)[i]);" % (kind, h, h, part, h, h, kind, h),
                       "uint4(out[i].x, 0, 0, 0)" if holds == 32 else "uint4(out[i].x, uint3(%s * 64))" % ("w" if count == 1 else "w.%s" % "xyyy"[:3] if count == 2 else "w.xyz")))
PIXELS += [("pixel_ends_rg11b10f", "i", "const float ends[8] = { INFINITY, NAN, -INFINITY, 1e30f, 65024, 65279, 1.5f * 0x1p-20f, 0x1p-14f - 0x1p-30f }; out[i] = 0; "
            "*(device rg11b10f<float3> *)(out + i) = float3(ends[i & 7], ends[i >> 3 & 7], ends[i >> 5]);", "out[i]"),
           ("pixel_ties_rg11b10f", "i", "const float3 f = float3((1 + float2(2 * (p.xy & 63) + 1) / 128), 1 + float(2 * (p.z & 31) + 1) / 64) * exp2(float3(q.xyz % 27) - 13); out[i] = 0; "
            "*(device rg11b10f<float3> *)(out + i) = f;", "out[i]"),
           ("pixel_ends_rgb9e5", "i", "const float ends[8] = { INFINITY, 0, -INFINITY, 1e30f, 65408, 65279, 1.5f * 0x1p-24f, 511.5f / 512 }; out[i] = 0; "
            "*(device rgb9e5<float3> *)(out + i) = float3(ends[i & 7], ends[i >> 3 & 7], ends[i >> 5]);", "out[i]")]
# All of them: every number that 8 or 16 bits hold, in every channel, read, and written from itself and from a quarter of a step beside it. Each of the 256
# threads takes 256: how many are wrong, and which came last. (What is read may be two steps of a float away: a V3D multiplies where others divide.)
for kind, count, holds in (("r8", 1, 8), ("rg8", 2, 8), ("rgba8", 4, 8), ("r16", 1, 16), ("rg16", 2, 16), ("rgba16", 4, 16)):
    for sign in (0, 1):
        most, vector = (1 << holds - sign) - 1, "%d" % count if count > 1 else ""
        named, whole = kind + ("snorm" if sign else "unorm"), ("short" if holds == 16 else "char") if sign else ("ushort" if holds == 16 else "uchar")
        lanes = ", ".join("j * %du" % n for n in (1, 3, 5, 7)[:count])
        PIXELS.append(("pixel_all_" + named, "i", "uint wrong = 0, last = 0; for (uint k = 0; k < 256; k++) { const uint j = i * 256 + k; device %(whole)s%(v)s *raw = (device %(whole)s%(v)s *)(out + i); "
                       "const %(whole)s%(v)s bits = %(whole)s%(v)s(uint%(v)s(%(lanes)s)); *raw = bits; const float%(v)s v = float%(v)s(*(device %(named)s<float%(v)s> *)raw), "
                       "is = max(precise::divide(float%(v)s(bits), %(most)d.0f), -1.0f); const bool far = any(abs(as_type<int%(v)s>(v) - as_type<int%(v)s>(is)) > 2); "
                       "bool other = false; for (int d = -1; d < 2; d++) { *(device %(named)s<float%(v)s> *)raw = %(named)s<float%(v)s>(is + float(d) * 0.25f / %(most)d.0f); "
                       "other = other || any(max(int%(v)s(*raw), %(least)d) != max(int%(v)s(bits), %(least)d)); } if (far || other) { wrong++; last = j; } }"
                       % {"whole": whole, "v": vector, "lanes": lanes, "named": named, "most": most, "least": -most if sign else 0}, "uint4(wrong, last, 0, 1)"))
# and the two of floats: every half written in each channel, and every number of 11 and 10 bits read, or as many of three with one exponent
PIXELS += [("pixel_all_write_rg11b10f", "i", "uint sum = 0, all = 0; for (uint k = 0; k < 256; k++) { const ushort j = ushort(i * 256 + k); "
            "*(device rg11b10f<float3> *)(out + i) = float3(as_type<half3>(ushort3(j, j * 3, j * 5))); const uint w = out[i].x; sum = sum * 31 + w; all ^= w; }", "uint4(sum, all, 0, 1)"),
           ("pixel_all_write_rgb9e5", "i", "uint sum = 0, all = 0; for (uint k = 0; k < 256; k++) { const ushort j = ushort(i * 256 + k); const float3 v = float3(as_type<half3>(ushort3(j, j * 3, j * 5))); "
            "*(device rgb9e5<float3> *)(out + i) = select(v, float3(1), isnan(v)); const uint w = out[i].x; sum = sum * 31 + w; all ^= w; }", "uint4(sum, all, 0, 1)")]
for kind, word in (("rg11b10f", "(j & 2047) | (j * 3 & 2047) << 11 | (j * 5 & 1023) << 22"), ("rgb9e5", "j * 0x9e3779b1u")):
    PIXELS.append(("pixel_all_read_" + kind, "i", "uint sum = 0; for (uint k = 0; k < 256; k++) { const uint j = i * 256 + k; out[i].x = %s; const float3 v = float3(*(device %s<float3> *)(out + i)); "
                   "const uint3 w = select(as_type<uint3>(v), uint3(7), (as_type<uint3>(v) & 0x7fffffff) > 0x7f800000); sum = (sum * 31 + w.x) * 31 + w.y * 7 + w.z; }" % (word, kind), "uint4(sum, 0, 0, 1)"))
INTS = []
for t, w in (("int", 32), ("uint", 32), ("short", 16), ("ushort", 16), ("char", 8), ("uchar", 8)):
    v = [t + "4(p)", t + "4(q)", t + "4(r)"]
    def line(name, text, t=t, v=v):
        for k, letter in enumerate("PQR"):
            text = text.replace("$" + letter, v[k])
        INTS.append((name + "_" + t, "uint4(int4(%s))" % text if t[0] != "u" else "uint4(%s)" % text))
    for f in ("abs", "clz", "ctz", "popcount", "reverse_bits"):
        line(f, f + "($P)")
    for f in ("absdiff", "addsat", "subsat", "hadd", "rhadd", "mulhi", "max", "min", "rotate"):
        line(f, f + "($P, $Q)")
    for f in ("max3", "min3", "median3", "madsat", "madhi"):
        line(f, f + "($P, $Q, $R)")
    line("clamp", "clamp($P, min($Q, $R), max($Q, $R))")
    line("add", "%s4($P + $Q)" % t); line("subtract", "%s4($P - $Q)" % t); line("multiply", "%s4($P * $Q)" % t)
    line("divide", "%s4($P / max($Q & 0x7f, 1))" % t); line("modulo", "%s4($P %% max($Q & 0x7f, 1))" % t)
    line("shift_left", "%s4($P << ($Q & %d))" % (t, w - 1)); line("shift_right", "%s4($P >> ($Q & %d))" % (t, w - 1))
    line("compare", "%s4(select($P, $Q, $P < $R))" % t)
    if w >= 8:
        line("extract_bits", "extract_bits($P, q.x %% %du, r.x %% %du)" % (w // 2, w // 2)); line("insert_bits", "insert_bits($P, $Q, q.x %% %du, r.x %% %du)" % (w // 2, w // 2))
for t in ("long", "ulong"):
    v = ["as_type<%s2>(%s)" % (t, letter) for letter in "pqr"]
    def line64(name, text, t=t, v=v):
        for k, letter in enumerate("PQR"):
            text = text.replace("$" + letter, v[k])
        INTS.append((name + "_" + t, "as_type<uint4>(%s2(%s))" % (t, text)))
    for f in ("abs", "clz", "ctz", "popcount", "reverse_bits"):
        line64(f, f + "($P)")
    for f in ("absdiff", "addsat", "subsat", "hadd", "rhadd", "mulhi", "max", "min", "rotate"):
        line64(f, f + "($P, $Q)")
    for f in ("max3", "min3", "median3", "madsat", "madhi"):
        line64(f, f + "($P, $Q, $R)")
    line64("clamp", "clamp($P, min($Q, $R), max($Q, $R))")
    line64("add", "$P + $Q"); line64("subtract", "$P - $Q"); line64("multiply", "$P * $Q"); line64("negate", "-$P")
    line64("divide", "$P / max($Q & 0x7fffffffffff, 1)"); line64("modulo", "$P % max($Q & 0x7fffffffffff, 1)")
    line64("shift_left", "$P << ($Q & 63)"); line64("shift_right", "$P >> ($Q & 63)"); line64("compare", "select($P, $Q, $P < $R)"); line64("equal", "select($P, $Q, $P == $R)")
    line64("extract_bits", "extract_bits($P, q.x % 32u, r.x % 32u)"); line64("insert_bits", "insert_bits($P, $Q, q.x % 32u, r.x % 32u)")
    line64("widen", "%s2(int2(p.xy)) + %s2(q.zw)" % (t, t)); line64("widen_short", "%s2(short2(p.xy)) + %s2(uchar2(q.zw))" % (t, t))
    INTS.append(("narrow_" + t, "uint4(uint2(%s), uint2(short2(%s)))" % (v[0], v[1])))
    # not bool2(long2): this Mac's GPU makes false of 0x0000000180000001, and true of nought
    INTS.append(("truth_" + t, "uint4(uint2(%s == 0), uint2(%s != 0))" % (v[0], v[1])))
INTS += [
    ("signed_range", "uint4(select(uint4(0), uint4(1), extract_bits(int4(p), 0, 16) < 0 && extract_bits(int4(p), 0, 16) >= -16))"),
    ("signed_minimum", "min(uint4(extract_bits(int4(p), 0, 16)), 0xfffffff0u)"), ("signed_char_range", "uint4(select(uint4(0), uint4(1), int4(char4(p)) > -3 && int4(char4(p)) < 0))"),
    ("mul24", "uint4(mul24(int4(p) >> 8, int4(q) >> 8))"), ("mad24", "uint4(mad24(int4(p) >> 8, int4(q) >> 8, int4(r)))"), ("mul24_u", "mul24(p >> 8, q >> 8)"),
    ("to_int", "uint4(int4(x * 1000))"), ("to_uint", "uint4(abs(x) * 1000)"), ("to_int_large", "uint4(int4(x * 1e9f))"), ("to_uint_large", "uint4(x * 1e9f)"),
    ("to_short", "uint4(int4(short4(x * 1000)))"), ("to_uchar", "uint4(uchar4(abs(x) * 20))"),
    ("to_half_bits", "uint4(as_type<ushort4>(half4(x)))"), ("as_type_split", "uint4(uint2(as_type<ushort2>(p.x)), uint2(as_type<ushort2>(q.x)))"), ("as_type_bytes", "uint4(as_type<uchar4>(p.x))"),
    ("as_type_join", "uint4(as_type<uint>(uchar4(p)), as_type<uint>(ushort2(p.xy)), 0, 0)"),
    ("pack_snorm4x8", "uint4(pack_float_to_snorm4x8(x * 0.1f))"), ("pack_unorm4x8", "uint4(pack_float_to_unorm4x8(abs(x) * 0.1f))"),
    ("pack_srgb4x8", "uint4(pack_float_to_srgb_unorm4x8(abs(x) * 0.1f))"), ("pack_snorm2x16", "uint4(pack_float_to_snorm2x16(x.xy * 0.1f))"),
    ("pack_unorm2x16", "uint4(pack_float_to_unorm2x16(abs(x.xy) * 0.1f))"), ("pack_unorm10a2", "uint4(pack_float_to_unorm10a2(abs(x) * 0.1f))"),
    ("packed_snorm10a2", "uint4(pack_float_to_snorm10a2(x * 0.12f + 0.0001f))"),
    ("pack_unorm565", "uint4(pack_float_to_unorm565(abs(x.xyz) * 0.1f))"), ("pack_half_unorm4x8", "uint4(pack_half_to_unorm4x8(half4(abs(x) * 0.1f)))"),
    ("pack_half_snorm4x8", "uint4(pack_half_to_snorm4x8(half4(x * 0.1f)))"), ("pack_half_srgb4x8", "uint4(pack_half_to_srgb_unorm4x8(half4(abs(x) * 0.1f)))"),
    ("long_add", "uint4(as_type<uint2>(long(p.x) + long(int(q.x))), as_type<uint2>(ulong(p.y) + ulong(q.y)))"),
    ("long_multiply", "uint4(as_type<uint2>(ulong(p.x) * ulong(q.x)), as_type<uint2>(long(int(p.y)) * long(int(q.y))))"),
    ("long_shift", "uint4(as_type<uint2>(as_type<ulong>(p.xy) >> (q.x & 63)), as_type<uint2>(as_type<ulong>(p.xy) << (q.x & 63)))"),
    ("long_compare", "uint4(as_type<ulong>(p.xy) < as_type<ulong>(q.xy), as_type<long>(p.xy) < as_type<long>(q.xy), as_type<ulong>(p.xy) == as_type<ulong>(p.xy), 0)"),
    ("long_divide", "uint4(as_type<uint2>(as_type<ulong>(p.xy) / ulong(q.x | 1)), as_type<uint2>(as_type<ulong>(p.xy) % ulong(q.x | 1)))"),
]
UNPACKS = [(n, t, "%s%s" % (e, tail)) for n, t, e, tail in (
    ("unpack_snorm4x8", NEAR, "unpack_snorm4x8_to_float(p.x)", ""), ("unpack_unorm4x8", NEAR, "unpack_unorm4x8_to_float(p.x)", ""),
    ("unpack_srgb4x8", 1e-3, "unpack_unorm4x8_srgb_to_float(p.x)", ""), ("unpack_snorm2x16", NEAR, "float4(unpack_snorm2x16_to_float(p.x), unpack_snorm2x16_to_float(q.x))", ""),
    ("unpack_unorm2x16", NEAR, "float4(unpack_unorm2x16_to_float(p.x), unpack_unorm2x16_to_float(q.x))", ""), ("unpack_unorm10a2", NEAR, "unpack_unorm10a2_to_float(p.x)", ""),
    ("unpack_unorm565", NEAR, "float4(unpack_unorm565_to_float(ushort(p.x)), 1)", ""), ("unpack_half_unorm4x8", HALF, "float4(unpack_unorm4x8_to_half(p.x))", ""),
    ("from_int", NEAR, "float4(int4(p))", ""), ("from_uint", NEAR, "float4(p)", ""), ("from_short", 0, "float4(short4(p))", ""), ("from_uchar", 0, "float4(uchar4(p))", ""),
    ("from_long", NEAR, "float4(float(as_type<long>(p.xy)), float(as_type<ulong>(p.xy)), 0, 0)", ""))]
# atomics, each thread on a word of its own: what it was, and what it is then
ATOMICS = []
for t in ("int", "uint"):
    for f in ("add", "sub", "and", "or", "xor", "min", "max"):
        ATOMICS.append(("atomic_%s_%s" % (f, t), "uint(atomic_fetch_%s_explicit(w, %s(q.x), memory_order_relaxed))" % (f, t), t))
    ATOMICS += [("atomic_exchange_" + t, "uint(atomic_exchange_explicit(w, %s(q.x), memory_order_relaxed))" % t, t), ("atomic_load_" + t, "uint(atomic_load_explicit(w, memory_order_relaxed))", t),
                ("atomic_cas_" + t, "[&] { %s e = %s((q.x & 1) ? p.x : q.x); bool d = atomic_compare_exchange_weak_explicit(w, &e, %s(r.x), memory_order_relaxed, memory_order_relaxed); return uint(e) ^ uint(d); }()" % (t, t, t), t)]
ATOMICS += [("atomic_sub_float", "as_type<uint>(atomic_fetch_sub_explicit(w, 2.5f, memory_order_relaxed))", "float"), ("atomic_add_float", "as_type<uint>(atomic_fetch_add_explicit(w, 2.5f, memory_order_relaxed))", "float"), ("atomic_exchange_float", "as_type<uint>(atomic_exchange_explicit(w, 2.5f, memory_order_relaxed))", "float")]

# textures (tools/functions.m makes them): each shape with each way to read it. u is a place from -0.25 to 1.25 that is never on the border
# of a pixel, l a level between two, f a face or a layer, k whole numbers inside the picture
TEXTURES = []
PARAMETERS = {  # name: type, place in the table, the coordinates of a sample, of a read
    "d1": ("texture1d<$>", 0, "u.x", "k.x % 32"), "d1a": ("texture1d_array<$>", 1, "u.x, f % 5", "k.x % 32, f % 5"),
    "d2": ("texture2d<$>", 2, "u.xy", "uint2(k.x % 16, k.y % 24)"), "d2a": ("texture2d_array<$>", 3, "u.xy, f % 5", "uint2(k.x % 16, k.y % 16), f % 5"),
    "d3": ("texture3d<$>", 4, "u.xyz", "uint3(k.x % 16, k.y % 8, k.z % 6)"), "cube": ("texturecube<$>", 5, "v", "k.xy % 16, f % 6"),
    "cubea": ("texturecube_array<$>", 6, "v, f % 3", "k.xy % 16, f % 6, k.z % 3"),
    "z2": ("depth2d<$>", 7, "u.xy", "uint2(k.x % 16, k.y % 24)"), "z2a": ("depth2d_array<$>", 8, "u.xy, f % 5", "uint2(k.x % 16, k.y % 16), f % 5"),
    "zcube": ("depthcube<$>", 9, "v", "k.xy % 16, f % 6"), "zcubea": ("depthcube_array<$>", 10, "v, f % 3", "k.xy % 16, f % 6, k.z % 3"),
    "u2": ("texture2d<uint>", 11, "u.xy", "uint2(k.x % 16, k.y % 24)"), "i2": ("texture2d<int>", 12, "u.xy", "uint2(k.x % 16, k.y % 24)"),
    "w2": ("texture2d<$>", 13, "u.xy", "uint2(k.x % 16, k.y % 24)"), "us2": ("texture2d<ushort>", 14, "u.xy", "uint2(k.x % 16, k.y % 24)"),
    "u3": ("texture3d<uint>", 15, "u.xyz", "uint3(k.x % 16, k.y % 8, k.z % 6)"), "ms": ("texture2d_ms<float>", 16, "", ""), "zms": ("depth2d_ms<float>", 17, "", ""),
    "z16": ("depth2d<$>", 18, "u.xy", "uint2(k.x % 16, k.y % 24)"),
    "w1": ("texture1d<$>", 32, "u.x", "k.x % 32"), "w1a": ("texture1d_array<$>", 33, "u.x, f % 5", "k.x % 32, f % 5"),
    "w2a": ("texture2d_array<$>", 34, "u.xy, f % 5", "uint2(k.x % 16, k.y % 16), f % 5"), "w3": ("texture3d<$>", 35, "u.xyz", "uint3(k.x % 16, k.y % 8, k.z % 6)"),
    "wcube": ("texturecube<$>", 36, "v", "k.xy % 16, f % 6"), "wcubea": ("texturecube_array<$>", 37, "v, f % 3", "k.xy % 16, f % 6, k.z % 3"),
    "msa": ("texture2d_ms_array<float>", 29, "", ""), "zmsa": ("depth2d_ms_array<float>", 30, "", ""),
}
LINEAR, NEAREST = "constexpr sampler s(filter::linear, mip_filter::linear, address::repeat); ", "constexpr sampler s(filter::nearest, mip_filter::nearest, address::repeat); "


FULL = ("z2", "z2a", "zcube", "zcubea", "w2", "w1", "w1a", "w2a", "w3", "wcube", "wcubea")


def textures():
    near, exact = "f 0.02", "f 2.5e-4"

    def row(name, texture, far, what, before="", element="float"):
        if "cube" in texture and far != "i" and ("level" in name or "gather" in name or "gradient" in name):
            far += " 24"
        TEXTURES.append(("tx_" + texture + "_" + name, far, "%s t [[texture(%d)]]" % (PARAMETERS[texture][0].replace("$", element), PARAMETERS[texture][1]), before,
                         "as_type<uint4>(%s)" % what if far != "i" else what))
    for t, (kind, _, at, pixel) in PARAMETERS.items():
        if t in ("ms", "zms", "msa", "zmsa"):
            row("sizes", t, "i", "uint4(t.get_width(), t.get_height(), t.get_num_samples(), %s)" % ("t.get_array_size()" if t.endswith("a") else "0"))
            continue
        whole, depth, array, cube = t[0] in "ui", t[0] == "z", t.endswith("a"), "cube" in t
        wide = "uint4(%s)" if whole else "float4(%s)"
        # channels of 8 and 16 bits come back as halves; those of 32 as they are, and not filtered: the rows that mix them are made below
        far, exact, mixes = "i" if whole else near, "f 1e-6" if t in FULL else "f 2.5e-4", t not in FULL
        mips = "1" if t[1:] in ("1", "1a") else "3"
        # samples
        row("nearest", t, "i" if whole else exact, wide % ("t.sample(s, %s)" % at), NEAREST)
        if not whole and mixes:
            row("linear", t, far, wide % ("t.sample(s, %s)" % at), LINEAR)
            row("linear_half", t, far, wide % ("t.sample(s, %s)" % at), LINEAR, "half" if not depth else "float")
        if whole:  # nothing to mix: a sampler that would takes the nearest
            row("linear", t, "i", wide % ("t.sample(s, %s)" % at), LINEAR)
        if mips == "3":
            row("level", t, "i" if whole else far, wide % ("t.sample(s, %s, level(l))" % at), LINEAR if mixes and not whole else NEAREST)
            row("level_whole", t, "i" if whole else exact, wide % ("t.sample(s, " + at + ", level(float(q.x % 3)))"), NEAREST)
            if whole:
                row("level_linear", t, "i", wide % ("t.sample(s, " + at + ", level(float(q.x % 3) + (r.x % 2 ? 0.3f : -0.3f)))"), LINEAR)
            if not whole and mixes:
                g = {"d3": "gradient3d(float3(.09f, 0, 0), float3(0, .11f, 0))"}.get(t, "gradientcube(float3(.2f, 0, 0), float3(0, .2f, 0))" if cube else "gradient2d(float2(.11f, 0), float2(0, .07f))")
                row("gradient", t, "f 0.04", wide % ("t.sample(s, %s, %s)" % (at, g)), LINEAR)
                # not min_lod_clamp: this Mac's compiler for its GPU ends on it in a kernel
        if t in ("d2", "d2a", "z2", "z2a", "d3", "u2"):
            step = "int3(2, -3, 0)" if t == "d3" else "int2(3, -5)"
            if t == "d3":
                # not along r: this Mac's GPU takes no notice of it, V3D goes to the slice that Metal means
                for n, only in (("s", "2, 0, 0"), ("t", "0, -3, 0")):
                    row("offset_" + n, t, exact, "t.sample(s, %s, int3(%s))" % (at, only), NEAREST)
            row("offset", t, "i" if whole else exact, wide % ("t.sample(s, %s, level(1), %s)" % (at, step)), NEAREST)
        # gathers
        if t[1:] not in ("1", "1a", "3"):
            for c in ("x",) if depth else ("x", "w") if whole else ("x", "y", "z", "w"):
                step = "" if cube else ", int2(0)"
                row("gather_" + c, t, "i" if whole else exact, wide % ("t.gather(s, %s%s)" % (at, "" if depth else step + ", component::" + c)), NEAREST)
            if not cube:
                row("gather_offset", t, "i" if whole else exact, wide % ("t.gather(s, %s, int2(-2, 3))" % at), NEAREST)
        if depth:
            for f in ("less", "greater_equal"):
                own = "constexpr sampler s(filter::%s, address::repeat, compare_func::" + f + "); "
                row("compare_" + f, t, "f 0", "float4(t.sample_compare(s, %s, 0.4f), t.sample_compare(s, %s, u.z, level(1)), 0, 0)" % (at, at), own % "nearest")
                row("gather_compare_" + f, t, "f 0", "t.gather_compare(s, %s, u.w)" % at, own % "nearest")
            # (of a cube one or two of the 1024 lie at a corner, beside the middles of the last pixels of three faces: there is no fourth pixel to mix, and Metal does not say what takes its
            # place. A V3D in software takes the mean of the three, this Mac's GPU something else: 0.05 apart for the thread 223 of zcube, 0.03 for 116 of zcubea. Everywhere else it is 0.015)
            row("compare_linear", t, near + {"zcube": " 2", "zcubea": " 1"}.get(t, ""), "float4(t.sample_compare(s, %s, 0.4f), t.sample_compare(s, %s, 0.7f, level(1)), 0, 0)" % (at, at), own % "linear")
            if not cube:
                row("compare_offset", t, "f 0", "float4(t.sample_compare(s, %s, 0.4f, int2(2, -1)))" % at, own % "nearest")
                row("gather_compare_offset", t, "f 0", "t.gather_compare(s, %s, 0.4f, int2(2, -1))" % at, own % "nearest")
                row("compare_gradient", t, "f 0", "float4(t.sample_compare(s, %s, 0.4f, gradient2d(float2(.07f, 0), float2(0, .07f))))" % at, own % "nearest")
        # reads and sizes
        row("read", t, "i" if whole else exact, wide % ("t.read(%s)" % pixel))
        if mips == "3":
            row("read_level", t, "i" if whole else exact, wide % ("t.read(%s, q.x %% 3)" % pixel.replace("% 16", "% 4").replace("% 24", "% 6").replace("% 8", "% 2").replace("k.z % 6", "k.z % 1")))
        if t in ("d2", "d2a", "z2", "u2", "w2"):
            row("read_ushort", t, "i" if whole else exact, wide % ("t.read(%s)" % pixel.replace("uint2", "ushort2").replace("uint3", "ushort3")))
        sizes = ["t.get_width()"]
        if t[1:] not in ("1", "1a"):
            sizes = ["t.get_width(q.x % 3)", "t.get_height(q.x % 3)"]
        if t[1:] == "3":
            sizes.append("t.get_depth(q.x % 3)")
        if array:
            sizes.append("t.get_array_size()")
        sizes.append("t.get_num_mip_levels()" if mips == "3" else "7")
        row("sizes", t, "i", "uint4(%s)" % ", ".join((sizes + ["0", "0", "0"])[:4]))
    near, exact = "f 0.02", "f 2.5e-4"
    # what a sampler can say of the places outside, and of counting in pixels
    for name, how in (("edge", "address::clamp_to_edge"), ("zero", "address::clamp_to_zero"), ("mirror", "address::mirrored_repeat"), ("white", "address::clamp_to_border, border_color::opaque_white"),
                      ("black", "address::clamp_to_border, border_color::opaque_black"), ("clear", "address::clamp_to_border, border_color::transparent_black"),
                      ("mixed", "s_address::repeat, t_address::clamp_to_edge, r_address::mirrored_repeat")):
        for t in ("d2", "d2a", "d3", "z2", "w2", "u2"):
            if t == "u2" and name in ("white", "black"):
                continue        # Metal leaves the border of whole numbers open
            wide = "uint4(%s)" if t == "u2" else "float4(%s)"
            row("nearest_" + name, t, "i" if t == "u2" else "f 1e-6" if t in FULL else exact, wide % ("t.sample(s, %s)" % PARAMETERS[t][2]), "constexpr sampler s(filter::nearest, %s); " % how)
            if t != "u2" and t not in FULL:
                row("linear_" + name, t, near, wide % ("t.sample(s, %s)" % PARAMETERS[t][2]), "constexpr sampler s(filter::linear, %s); " % how)
    for name, how in (("edge", "address::clamp_to_edge"), ("zero", "address::clamp_to_zero")):
        row("pixels_" + name, "d2", near, "float4(t.sample(s, u.xy * 20))", "constexpr sampler s(coord::pixel, filter::linear, %s); " % how)
        row("pixels_nearest_" + name, "d2", exact, "float4(t.sample(s, u.xy * 20 + 0.002f))", "constexpr sampler s(coord::pixel, filter::nearest, %s); " % how)
    row("levels_clamped", "d2", near, "t.sample(s, u.xy, level(l * 2 - 1))", "constexpr sampler s(filter::linear, mip_filter::linear, address::repeat, lod_clamp(0.5f, 1.5f)); ")
    row("levels_nearest", "d2", exact, "t.sample(s, u.xy, level(l + 0.03f))", "constexpr sampler s(filter::nearest, mip_filter::nearest, address::repeat); ")
    row("levels_none", "d2", exact, "t.sample(s, u.xy, level(l))", "constexpr sampler s(filter::nearest, address::repeat); ")
    row("layer_outside", "d2a", exact, "t.sample(s, u.xy, f % 9)", NEAREST)
    row("layer_outside", "cubea", exact, "t.sample(s, v, f % 6)", NEAREST)
    row("read_twice", "d2", "f 8e-4", "t.read(k.xy % 16) + t.read(k.zw % 16) * 2")
    # a half made of what a texture gives, held between two numbers: one already where the channels come back in 16 bits, and none where in 32
    for t in ("d2", "w2", "w2a", "w3"):
        row("read_as_half", t, "f 0" if t in FULL else exact, "float4(half4(clamp(t.read(%s), -100.0f, 100.0f)))" % PARAMETERS[t][3])
    row("read_as_half", "z2", "f 0", "float4(half(saturate(t.read(%s))))" % PARAMETERS["z2"][3])


textures()


# 32-bit floats and samplers that mix. V3D's texture unit does not, so the program does (compiler/mixing.c), and is held to what this Mac's GPU
# gives: the same steps of 1/256 between pixels and 1/64 between levels, so nearly the same numbers.
def mixing():
    # This Mac's GPU rounds the product of two weights too, which is 1/65536 for each; and a few places are so near to the middle between two
    # steps of a pixel or a level that they go to either side
    near = "f 5e-5 8"

    def row(name, texture, what, before="", more="", far=near):
        kind, place = PARAMETERS[texture][:2] if texture in PARAMETERS else MIXED[texture]
        TEXTURES.append(("tx_" + texture + "_" + name, far, "%s t [[texture(%d)]]%s" % (kind.replace("$", "float"), place, more), before, "as_type<uint4>(float4(%s))" % what))
    MIXED = {"wn": ("texture2d<float>", 38), "wx": ("texture2d<float>", 39)}
    for t in FULL + ("wn",):
        kind, _, at, _ = PARAMETERS.get(t, ("", 0, "u.xy", ""))
        cube, one = "cube" in t, t in ("w1", "w1a")
        step = "gradientcube(float3(0, .2f, 0), float3(0, 0, .3f))" if cube else "gradient3d(float3(.09f, 0, 0), float3(0, .11f, 0))" if t == "w3" else "gradient2d(float2(.21f, 0), float2(.02f, .17f))"
        row("mixed", t, "t.sample(s, %s)" % at, LINEAR)
        for name, how in (("edge", "address::clamp_to_edge"), ("zero", "address::clamp_to_zero"), ("mirror", "address::mirrored_repeat"), ("white", "address::clamp_to_border, border_color::opaque_white"),
                          ("black", "address::clamp_to_border, border_color::opaque_black"), ("each", "s_address::repeat, t_address::clamp_to_zero, r_address::mirrored_repeat")):
            if not cube:
                row("mixed_" + name, t, "t.sample(s, %s)" % at, "constexpr sampler s(filter::linear, %s); " % how)
        if not one:
            row("mixed_level", t, "t.sample(s, %s, level(l))" % at, LINEAR)
            row("mixed_level_nearest", t, "t.sample(s, %s, level(l))" % at, "constexpr sampler s(filter::linear, mip_filter::nearest, address::repeat); ")
            row("mixed_levels_only", t, "t.sample(s, %s, level(l))" % at, "constexpr sampler s(filter::nearest, mip_filter::linear, address::repeat); ")
            row("mixed_level_clamped", t, "t.sample(s, %s, level(l * 2 - 1))" % at, "constexpr sampler s(filter::linear, mip_filter::linear, address::repeat, lod_clamp(0.5f, 1.5f)); ")
            row("mixed_mag", t, "t.sample(s, %s, level(l - 0.7f))" % at, "constexpr sampler s(mag_filter::linear, min_filter::nearest, mip_filter::nearest, address::repeat); ")
            row("mixed_min", t, "t.sample(s, %s, level(l - 0.7f))" % at, "constexpr sampler s(mag_filter::nearest, min_filter::linear, address::repeat); ")
            # (it finds the level that gradients mean by a table, which is up to two of its steps away)
            row("mixed_gradient", t, "t.sample(s, %s, %s)" % (at, step), LINEAR, far="f 0.012 8")
            if not cube:
                # r: as above. And with address::repeat this Mac's GPU takes no notice of an offset in a level less than 8 high whose size is no
                # power of two; Metal knows of no such exception
                row("mixed_offset", t, "t.sample(s, %s, level(l), %s)" % (at, "int3(3, -5, 0)" if t == "w3" else "int2(3, -5)"), LINEAR if t == "w3" or t.endswith("a") else LINEAR.replace("repeat", "clamp_to_edge"))
            # the encoder's samplers, with limits and a bias of their own
            for k in range(3, 8):
                row("mixed_by_%d" % k, t, "t.sample(s, %s, level(l - 0.5f))" % at, "", ", sampler s [[sampler(%d)]]" % k)
        else:
            row("mixed_by_3", t, "t.sample(s, %s)" % at, "", ", sampler s [[sampler(3)]]")
            row("mixed_by_6", t, "t.sample(s, %s)" % at, "", ", sampler s [[sampler(6)]]")
    for t in ("w2", "wn"):
        row("mixed_pixels", t, "t.sample(s, u.xy * 20)", "constexpr sampler s(coord::pixel, filter::linear, address::clamp_to_edge); ")
        row("mixed_pixels_zero", t, "t.sample(s, u.xy * 20)", "constexpr sampler s(coord::pixel, filter::linear, address::clamp_to_zero); ")
        row("mixed_by_8", t, "t.sample(s, u.xy * 20)", "", ", sampler s [[sampler(8)]]")
        row("mixed_anisotropic", t, "t.sample(s, u.xy, level(0))", "constexpr sampler s(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8)); ")
    # places on the middles of pixels and quarters between: a pixel that does not count may be infinite, and large ones add up to no more than they are
    row("mixed_endless", "wx", "t.sample(s, (float2(k.xy % 40) * 0.25f + 0.5f) / 8)", LINEAR)
    row("mixed_endless_levels", "wx", "t.sample(s, (float2(k.xy % 40) * 0.25f + 0.5f) / 8, level(float(k.z % 9) * 0.25f))", LINEAR)
    # a face's corners and edges, close to them and on them
    for t in ("wcube", "zcubea"):
        row("mixed_corners", t, "t.sample(s, select(v, -v.yzx, (k.x & 1) != 0) * float3(1, select(float2(1), float2(1.24f), (k.yz & 3) != 0))%s)" % (", f % 3" if t == "zcubea" else ""), LINEAR, far="f 5e-5 8")
    # chosen while running, and out of argument buffers
    chosen = ", array<texture2d<float>, 2> many [[texture(38)]], array<sampler, 5> how [[sampler(3)]]"
    row("mixed_chosen", "w2", "(k.x & 1) != 0 ? many[0].sample(how[k.y % 5], u.xy, level(l)) : t.sample(how[k.z % 5], u.xy, level(l))", "", chosen)
    row("mixed_chosen_both", "w2", "many[k.x & 1].sample(how[k.y % 5], (float2(k.xy % 40) + 0.3f) / 11, level(l))", "", chosen)
    held = ", constant MixedHere &e [[buffer(8)]]"
    for name, what in (("args", "e.t[0].sample(e.s[3], u.xy, level(l))"), ("args_own", "e.t[1].sample(own, u.xy, level(l))"), ("args_bias", "e.t[1].sample(e.s[5], u.xy, level(l))"),
                       ("args_deep", "e.deep.sample(e.s[3], u.xyz, level(l))"), ("args_chosen", "e.t[p.y % 3].sample(e.s[3 + p.z % 5], u.xy, level(l))"),
                       ("args_nearest", "e.t[1].sample(e.s[0], u.xy, level(l))")):
        TEXTURES.append(("tx_mixed_" + name, near, held[2:], LINEAR.replace(" s(", " own("), "as_type<uint4>(%s)" % what))


mixing()


# Samplers that the texture unit has nothing for, of textures of any format (compiler/mixing.c). What takes the least or the greatest of the pixels
# this Mac's GPU mixes instead (it has not that, and says so), so what is right is worked out on it by hand: BY_HAND, the kernel r_<name> beside
# t_<name>. The bicubic filter it has.
BY_HAND = {}


# The compiler leaves the rounding to a half out where the number is one already (compiler/pipeline.c, spare_roundings(); tools/halves.sh counts them).
# g and h are halves of every size, and NaN; the rows are those where something that is none comes to them: between two halves, over the largest,
# under the least. What is not a number is written as 7, since the bits of it are each GPU's own. $(0.3f) is a number that is no half: this Mac's compiler
# makes one of it first, cut off and not rounded, and clamps to that; so its own kernel has the number from where it does not see it.
HALVES = "const half4 g = as_type<half4>(ushort4(p >> 7)), h = as_type<half4>(ushort4(q >> 9)); "
for name, before, what in (
        # these are halves
        ("clamped", "", "clamp(float4(h), -8.0f, 8.0f)"), ("saturated", "", "saturate(float4(h))"), ("least", "", "min(float4(g), float4(h))"), ("signs", "", "select(abs(float4(h)), -float4(g), (r & 1) == 0)"),
        ("whole", "", "select(select(floor(float4(h)), ceil(float4(h)), (r & 1) == 0), select(trunc(float4(h)), rint(float4(h)), (r & 1) == 0), (r & 2) == 0)"),
        ("handed_on", "float4 v = float4(h); for (uint k = 0; k < (r.x & 7); k++) v = max(v.yzwx, float4(as_type<half4>(ushort4(n[(i + k) % 256] >> 11))));", "v"),
        # and these not, for what one side brings
        ("bounds", "", "clamp(float4(h), $(-0.1f), $(0.3f))"), ("bound_above", "", "max(abs(float4(h)), $(65521.0f))"), ("bound_below", "", "min(abs(float4(h)), $(3.3e-8f))"),
        ("clamped_float", "", "clamp(x * 1.0001f, -8.0f, 8.0f)"), ("clamped_large", "", "min(abs(x) * 1e4f, $(90000.0f))"), ("clamped_small", "", "max(x * 1e-6f, $(-5e-6f))"),
        ("first", "", "min(x * 1.0001f, float4(h))"), ("second", "", "max(float4(h), x * 1.0001f)"), ("choice", "", "select(float4(h), x * 1.0001f, (r & 1) == 0)"),
        ("other_choice", "", "select(x * 1.0001f, float4(h), (r & 1) == 0)"), ("one_channel", "", "clamp(float4(h.x, x.y * 1.0001f, h.z, h.w), -8.0f, 8.0f)"),
        ("fraction", "", "fract(float4(h))"), ("doubled", "", "float4(h) * 2"), ("halved", "", "float4(h) * 0.5f"), ("sum", "", "clamp(float4(g) + float4(h), $(-1e5f), $(1e5f))"),
        ("in_loop", "float4 v = float4(as_type<half4>(ushort4(q >> 9) & 0xbfff)); for (uint k = 0; k < (r.x & 7); k++) { if (((r.y >> k) & 1) == 0) v = v.yzwx * 1.0003f; else v = -v; }", "v"),
        ("after_loop", "float4 v = float4(h), last = v; for (uint k = 0; k < (r.x & 7); k++) { last = v; v = a[(i + k) % 256] * 1.0001f; }", "last")):
    before, what = "%s%s const half4 w = half4(%s);" % (HALVES, before, what), "select(float4(w), float4(7), (as_type<ushort4>(w) & 0x7fff) > 0x7c00)"
    PARTS.append(("spare_half_" + name, 0, before.replace("$", ""), what))
    if "$" in before:
        BY_HAND["spare_half_" + name] = re.sub(r"\$\(([^\s)]+)\)", r"as_type<float>(as_type<uint>(\1) + (i >> 20))", before) + " out[i] = as_type<uint4>(float4(%s));" % what


def others():
    def row(name, texture, what, before="", more="", far="f 2.5e-4 8", by_hand=None):
        kind, place = PARAMETERS[texture][:2] if texture in PARAMETERS else OTHERS[texture]
        TEXTURES.append(("tx_" + texture + "_" + name, far, "%s t [[texture(%d)]]%s" % (kind.replace("$", "float"), place, more), before, "as_type<uint4>(float4(%s))" % what))
        if by_hand is not None:
            BY_HAND["tx_" + texture + "_" + name] = "as_type<uint4>(%s)" % by_hand
    OTHERS = {"s8": ("texture2d<float>", 40), "h4": ("texture2d<float>", 41)}
    # one side that is to be zero and one of a colour, in one sampler: the GPU has one border
    for t in ("d2", "d3", "w2"):
        row("border_both", t, "t.sample(s, %s)" % PARAMETERS[t][2], "", ", sampler s [[sampler(9)]]")
    for t in ("d2", "d2a", "d3", "z2", "z16", "w2", "w2a", "w3", "s8", "h4"):
        at, flat = PARAMETERS.get(t, ("", 0, "u.xy", ""))[2], t not in ("d3", "w3")
        where = "float3(u.xy, 0.5f), f % 5" if flat else "u.xyz, 0"
        for name, how, greatest in (("least", "reduction::minimum, address::repeat", "false"), ("greatest", "reduction::maximum, address::clamp_to_edge", "true")):
            own = "constexpr sampler s(filter::linear, mip_filter::linear, %s); " % how
            row(name, t, "t.sample(s, %s, level(l))" % at, own, by_hand="reduced(t, %s, l, int3(0), %s, %s)" % (where, "false" if greatest == "true" else "true", greatest))
            row(name + "_offset", t, "t.sample(s, %s, level(l), %s)" % (at, "int2(3, -5)" if flat else "int3(3, -5, 1)"), own,
                by_hand="reduced(t, %s, l, int3(3, -5, %d), %s, %s)" % (where, 0 if flat else 1, "false" if greatest == "true" else "true", greatest))
        row("least_by_10", t, "t.sample(s, %s, level(l - 0.5f))" % at, "", ", sampler s [[sampler(10)]]", by_hand="reduced(t, %s, l - 0.5f, int3(0), true, false)" % where)
        row("greatest_by_11", t, "t.sample(s, %s, level(l))" % at, "", ", sampler s [[sampler(11)]]", by_hand="reduced(t, %s, clamp(l, 0.5f, 1.25f), int3(0), false, true)" % where)
    # of a cube the four pixels that a mix would count are those of a gather. (Where one of them counts for nothing, or three faces meet, it is another.)
    for t, more in (("cube", ""), ("cubea", ", f % 3"), ("wcube", "")):
        for name, takes in (("least", "minimum"), ("greatest", "maximum")):
            by_hand = "float4(%s)" % ", ".join("%s(t.gather(s, v%s, component::%s))" % ("least" if name == "least" else "greatest", more, c) for c in "xyzw")
            row(name, t, "t.sample(s, v%s)" % more, "constexpr sampler s(filter::linear, mip_filter::linear, reduction::%s); " % takes, far="f 2.5e-4 32", by_hand=by_hand)
    # a sampler that says so in vain, since not all its filters are linear; and beside one that takes the least, others that do not
    row("least_and_nearest", "d2", "t.sample(s, u.xy, level(l)) - t.sample(near, u.xy, level(l))", "constexpr sampler s(filter::linear, mip_filter::linear, reduction::minimum, address::repeat); "
        "constexpr sampler near(filter::nearest, mip_filter::nearest, address::repeat, reduction::minimum); ", by_hand="reduced(t, float3(u.xy, 0.5f), 0, l, int3(0), true, false) - t.sample(near, u.xy, level(l))", far="f 5e-4 8")
    # The bicubic filter: of two dimensions, and no 32-bit floats; all others get a linear one
    for t in ("d2", "d2a", "z16", "s8", "h4", "w2", "w2a", "z2", "w1", "w3", "wcube"):
        at, one, cube = PARAMETERS.get(t, ("", 0, "u.xy", ""))[2], t == "w1", "cube" in t
        near = "f 5e-5 8" if t[0] == "w" or t == "z2" else "f 1.5e-3 8" if t == "h4" else "f 6e-4 8" # (of 16-bit floats an M4 gives 16-bit floats)
        for name, how in (("", "address::repeat"), ("_edge", "address::clamp_to_edge"), ("_zero", "address::clamp_to_zero"), ("_mirror", "address::mirrored_repeat"),
                          ("_white", "address::clamp_to_border, border_color::opaque_white")):
            if not (cube and name):
                # (An M4 keeps to the edge where the place is to be mirrored, for this filter alone: by hand, then, what the sampler says)
                least = {"s8": "-1", "h4": "-INFINITY"}.get(t, "0")
                by_hand = "cubic(t, u.xy, f %% 5, %s, %s)" % (least, "INFINITY" if t == "h4" else "1") if name == "_mirror" and t in ("d2", "d2a", "z16", "s8", "h4") else None
                row("cubic" + name, t, "t.sample(s, %s)" % at, "constexpr sampler s(filter::bicubic, %s); " % how, far=near, by_hand=by_hand)
        # (Never of depths by a sampler with levels: of 16 bits that hangs an M4, and with it whatever else is drawn on this Mac.)
        if not one and t[0] != "z":
            row("cubic_by_12", t, "t.sample(s, %s, level(l))" % at, "", ", sampler s [[sampler(12)]]", far=near)
        if not cube and not one:
            row("cubic_offset", t, "t.sample(s, %s, %s)" % (at, "int3(3, -5, 0)" if t == "w3" else "int2(3, -5)"), "constexpr sampler s(filter::bicubic, address::clamp_to_edge); ", far=near)
            row("cubic_by_13", t, "t.sample(s, %s)" % at, "", ", sampler s [[sampler(13)]]", far=near)
        if t in ("d2", "s8", "h4", "z16", "w2"):
            row("cubic_by_14", t, "t.sample(s, u.xy * 20)", "", ", sampler s [[sampler(14)]]", far=near)
    # on the middles of pixels, where one alone counts
    row("cubic_middles", "h4", "t.sample(s, (float2(k.xy % 40) * 0.5f + 0.5f) / float2(16, 24))", "constexpr sampler s(filter::bicubic, address::repeat); ", far="f 1.5e-3 8")
    # out of an argument buffer (its name begins as tools/functions.m knows it)
    TEXTURES.append(("tx_mixed_args_cubic", "f 6e-4 8", "texture2d<float> t [[texture(2)]], constant MixedHere &e [[buffer(8)]]", "",
                     "as_type<uint4>(t.sample(e.s[12], u.xy, level(l)) - e.t[1].sample(e.s[13], u.xy))"))
    row("cubic_chosen", "d2", "many[k.x & 1].sample(how[k.y & 1], u.xy) - t.sample(how[k.z & 1], u.xy)", "",
        ", array<texture2d<float>, 2> many [[texture(40)]], array<sampler, 2> how [[sampler(12)]]", far="f 1.5e-3 8")


others()

# A place where no texture is set (31), of each kind: whether the function hears of it, and does not go the way that reads it
for kind in ("texture1d<float>", "texture2d<float>", "texture2d_array<float>", "texture3d<float>", "texturecube<float>", "texturecube_array<float>", "texture2d_ms<float>",
             "texture2d<uint>", "texture2d<short>", "depth2d<float>", "depth2d_array<float>", "depthcube<float>", "texture2d<float, access::write>"):
    TEXTURES.append(("tx_unset_" + "".join(c if c.isalnum() else "_" for c in kind), "i", "texture2d<float> t [[texture(2)]], " + kind + " no [[texture(31)]]", "",
                     "uint4(is_null_texture(t), is_null_texture(no), !is_null_texture(no), 7)"))
# buffers that nobody has set: a function that reads one finds zeros, and one that writes there does the rest of its work
TEXTURES.append(("tx_unset_buffer", "i", "device const uint4 *no [[buffer(20)]], constant uint4 *neither [[buffer(21)]]", "", "p + no[q.x % 1024] + neither[q.y % 1024]"))
TEXTURES.append(("tx_unset_buffer_structure", "f 0", "constant Mixture &no [[buffer(20)]]", "", "as_type<uint4>(x + no.a + float4(no.b.xyxy) + float(no.c))"))
TEXTURES.append(("tx_unset_buffer_written", "i", "device uint4 *no [[buffer(20)]]", "no[i % 512] = p; ", "p + q"))
TEXTURES.append(("tx_unset_buffer_asked", "i", "device const uint4 *no [[buffer(20)]]", "", "no == nullptr ? p : no[i % 512] + q"))
TEXTURES.append(("tx_unset_other_way", "f 0.001", "texture2d<float> t [[texture(2)]], texture2d<float> no [[texture(31)]]", NEAREST,
                 "as_type<uint4>(is_null_texture(no) ? t.sample(s, u.xy) : no.read(k.xy % 8))"))
TEXTURES.append(("tx_unset_read", "f 0.001", "texture2d<float> t [[texture(2)]], texture2d<float> no [[texture(31)]]", NEAREST,
                 "as_type<uint4>(float4(t.sample(s, u.xy).x, no.sample(s, u.xy).x, no.read(k.xy % 8).x, 0))"))

# Compressed textures: bx_<MTLPixelFormat>_<shape>, for which tools/functions.m makes the texture. Each pixel of its levels read, or filtered
COMPRESSED = []
BLOCK_SHAPES = {"flat": ("texture2d<float>", "u.xy", "k.xy % uint2(w, h)"), "large": ("texture2d<float>", "u.xy", "k.xy % uint2(w, h)"),
                "array": ("texture2d_array<float>", "u.xy, f % 5", "k.xy % uint2(w, h), f % 5"),
                "cube": ("texturecube<float>", "v", "k.xy % uint2(w, h), f % 6"), "deep": ("texture3d<float>", "u.xyz", "uint3(k.xy % uint2(w, h), k.z % t.get_depth(e))")}


def compressed():
    formats = [130, 131, 132, 133, 134, 135, 140, 141, 142, 143, 150, 151, 152, 153, 170, 172, 174, 176, 178, 179, 180, 181, 182, 183]
    formats += list(range(204, 209)) + list(range(210, 219)) + [186, 190, 200]
    for format in formats:
        for shape, (kind, at, pixel) in BLOCK_SHAPES.items():
            if shape not in ("flat", "large") and format not in (130, 135, 140, 150, 152, 180, 204, 208, 218):
                continue
            if shape == "deep" and format in (180,):
                continue
            # V3D works out the colours between a block's two with fewer bits than Apple's GPUs; halves of BC6H are mixed from very far ones here
            far = "f 0.02" if format in (150, 151) else "f 0.015" if format < 204 else "f 0.006"
            texture = kind + " t [[texture(0)]]"
            size = "const uint e = q.x % t.get_num_mip_levels(), w = t.get_width(e), h = t.get_height(e); "
            COMPRESSED.append(("bx_%d_%s_read" % (format, shape), far, texture, size, "as_type<uint4>(t.read(%s, e))" % pixel))
            COMPRESSED.append(("bx_%d_%s_linear" % (format, shape), "f 200" if format in (150, 151) else "f 0.03 24" if shape == "cube" else "f 0.03", texture, LINEAR + size,
                               "as_type<uint4>(t.sample(s, %s, level(float(e))))" % at))


compressed()

# memory, pointers and types: what the kernel takes beside the others' arguments (buffers 8 and 9 are never set), what comes before, and
# what is computed, whole numbers for "i"
TIGHT = "uint4(as_type<uint>(s.f) ^ s.v.x ^ (s.v.w << 3), s.v.y ^ uint(s.s), s.v.z ^ uint(s.l) ^ s.a, uint(s.l >> 32) ^ as_type<uint>(s.h.xy) ^ uint(as_type<ushort>(s.h.z)))"
DONE = "if (i < 100000) return;"        # the kernel has written its results itself
MEMORY = [
    # tables of numbers of the module's own, most of more than 16 KiB (tables() makes them): the V3D reads them in the program's own memory
    ("table_words", "i", "", "", "uint4(kWide[p.x % 5120], kWide[q.x % 5120], kWide[17], kWide[5119])"),
    ("table_vectors", "f 0", "", "", "kSpots[p.x % 1200] + kSpots[q.x % 1200].wzyx + float4(kSpots[1199].xy, kSpots[(i * 7) % 1200].zw)"),
    ("table_bytes", "i", "", "", "uint4(kSmall[p.x % 20001], uint(int(kSmall[q.x % 20001]) - 300), kSmall[20000], kSmall[(i * 3 + 1) % 20001] << 8 | kSmall[i])"),
    ("table_narrow", "i", "", "", "uint4(kNarrow[p.x % 9001], uint(int(short(kNarrow[q.x % 9001]))), kNarrow[9000], kNarrow[i | 1])"),
    ("table_halves", "f 0", "", "", "float4(kHalves[p.x % 2500]) + float4(kHalves[q.x % 2500].x, float3(kHalves[2499].yzw))"),
    ("table_structures", "i", "", "const uint k = p.x % 700;", "uint4(kParts[k].n + kParts[q.x % 700].b[r.x % 3], as_type<uint>(kParts[k].v[r.y & 3]), as_type<uint>(kParts[(k + 1) % 700].v.z), uint(kParts[k].h.y * 16))"),
    ("table_copied", "i", "", "Part20 t = kParts[p.x % 700]; t.b[q.x % 3] = 9; t.v[q.y & 3] = 2;", "uint4(t.n, t.b[r.x % 3], as_type<uint>(t.v[r.y & 3]), uint(t.h[r.z % 3] * 16))"),
    ("table_or_table", "i", "", "constant uint *w = (p.x & 1) ? kWide : kMiddle, *v = (p.y & 1) ? w : kLong;", "uint4(w[q.x & 511], v[q.y & 511], w[3], 0)"),
    ("table_walked", "i", "", "uint j = p.x % 5120, s = 0; for (uint k = 0; k < (q.x & 31); k++) { j = kWide[j] % 5120; s = s * 3 + j; }", "uint4(j, s, 0, 1)"),
    ("table_zeros", "i", "", "", "uint4(kLong[p.x & 15], kLong[p.y & 127], kLong[p.z & 65535], kLong[65535])"),
    # and variables of the function's own of more than 16 KiB
    ("own_large", "i", "", "uint t[5000] = {}; for (uint k = 0; k < 40; k++) t[(p.x + k * 131) % 5000] += q.x + k;", "uint4(t[p.x % 5000], t[(p.x + (r.x % 40) * 131) % 5000], t[r.y % 5000], t[4999])"),
    ("own_large_bytes", "i", "", "uchar t[20000] = {}; float4 f[1100]; for (uint k = 0; k < 40; k++) { t[(p.x + k * 501) % 20000] += uchar(q.x + k); f[(p.y + k * 27) % 1100] = x + float(k); }",
     "uint4(t[p.x % 20000], t[(p.x + (r.x % 40) * 501) % 20000], t[r.y % 20000], as_type<uint>(f[(p.y + (r.z % 40) * 27) % 1100][r.w & 3]))"),
    ("table_middle", "i", "", "", "uint4(kMiddle[p.x & 511], kMiddle[q.x & 511], kMiddle[511], kMiddle[p.y & 7])"),
    ("table_by_function", "i", "", "", "uint4(ofTable(kWide, p.x), ofTable(kMiddle, q.x % 500), ofTable(kWide + 4000, 7), 0)"),
    # a half2x2 in a structure, whose columns Metal's compiler writes as an expression
    ("table_turned", "i", "", "", "uint4(as_type<uint>(kTurned[p.x % 3].m[q.x & 1]), kTurned[p.y % 3].x, as_type<uint>(kTurned[2].m[0]), as_type<uint>(kTurned[p.z % 3].m[1]))"),
    # A kernel's attributes chosen by indices, most of them past the end of their buffers, which are zeros. Of the first not one fits: 4 bytes are left of its
    # buffer, and nothing comes after those (tools/functions.m; build/qpu-run ends at a load from there)
    ("fetched_past_the_end", "i", "Fetched f [[stage_in]]", "", "as_type<uint4>(f.a + float4(f.b, 0, 0))"),
    ("table_number", "i", "", "constant uint *w = (p.x & 1) ? kWide : kWide + 9; const ulong at = ulong(w + q.y % 100);", "uint4(at != 0, *(constant uint *)(at + 4 * (q.x % 5000)), *w, 0)"),
    # text for a log, which goes nowhere: numbers of all kinds, vectors, in a branch and in a function of its own
    ("prints", "i", "", "if (i % 7 == 3) os_log_default.log(\"%d of %f, %s\", i, x.x, \"text\"); os_log_default.log_debug(\"%v4f %hf\", x, half(y.y)); saysMore(x.z, p.x);",
     "p ^ uint4(as_type<uint>(x.x))"),
    # the region of the attributes that the encoder is told, of three numbers and of two of 16 bits
    ("region_of_grid", "i", "uint3 from [[grid_origin]], uint3 size [[grid_size]]", "", "uint4(from + m[i].xyz, 0) ^ (uint4(size, size.z) << 8)"),
    ("region_by_buffer", "i", "uint3 from [[grid_origin]], uint3 size [[grid_size]]", "", "uint4(from + m[i].xyz, 0) ^ (uint4(size, size.z) << 8)"),
    ("region_of_grid_short", "i", "ushort2 from [[grid_origin]], ushort2 size [[grid_size]]", "", "uint4(uint2(from), uint2(size)) + m[i]"),
    ("fill_words", "f 0", "", "float t[16] = {}; for (uint k = 0; k < 4; k++) t[p[k] & 15] += x[k];", "float4(t[q.x & 15], t[q.y & 15], t[p.x & 15], t[0])"),
    ("fill_bytes", "i", "", "uchar t[37] = {}; for (uint k = 0; k < 4; k++) t[p[k] % 37] += uchar(q[k]);", "uint4(t[r.x % 37], t[r.y % 37], t[p.x % 37], t[36])"),
    ("fill_shorts", "i", "", "ushort t[33] = {}; for (uint k = 0; k < 4; k++) t[p[k] % 33] += ushort(q[k]);", "uint4(t[r.x % 33], t[r.y % 33], t[p.x % 33], t[32])"),
    ("fill_ones", "i", "", "int t[24]; for (uint k = 0; k < 24; k++) t[k] = -1; t[p.x % 24] = 5;", "uint4(t[q.x % 24], t[q.y % 24], t[p.x % 24], t[23])"),
    ("copy_shorts", "i", "", "*(device Shorts *)(out + i) = *(device const Shorts *)(m + i); " + DONE, "p"),
    ("copy_bytes", "i", "", "out[i] = q; *(device Bytes *)(out + i) = *(device const Bytes *)(m + i); " + DONE, "p"),
    ("copy_bytes_own", "i", "", "Bytes t[3] = {*(device const Bytes *)(m + i), *(device const Bytes *)(n + i), *(device const Bytes *)(o + i)}; Bytes u = t[p.x % 3]; u.b[q.x % 7] = 9;",
     "uint4(u.b[r.x % 15], u.b[r.y % 15], u.b[r.z % 15], u.b[r.w % 15])"),
    ("copy_large", "i", "", "threadgroup Large t[2]; if ((i & 63) == 0) t[1] = ((device const Large *)m)[(i >> 6) % 3]; threadgroup_barrier(mem_flags::mem_threadgroup);", "t[1].v[i % 80]"),
    ("copy_large_bytes", "i", "", "threadgroup LargeBytes t[2]; if ((i & 63) == 0) t[1] = *(device const LargeBytes *)((device const uchar *)m + 3 + (i >> 6)); "
     "threadgroup_barrier(mem_flags::mem_threadgroup);", "uint4(t[1].b[i], t[1].b[256 + i], t[1].b[512 + i], t[1].b[1029])"),
    ("copy_from_threadgroup", "i", "", "threadgroup Shorts t[64]; Shorts u; for (uint k = 0; k < 5; k++) u.a[k] = ushort(p[k & 3] + k); for (uint k = 0; k < 6; k++) u.b[k] = uchar(q[k & 3] + k); "
     "t[i & 63] = u; threadgroup_barrier(mem_flags::mem_threadgroup); *(device Shorts *)(out + i) = t[(i + 1) & 63]; " + DONE, "p"),
    ("copy_table", "f 0", "", "Thing t = kThings[p.x % 3]; t.b[q.x & 1] = 9;", "t.a + float4(t.b[0], t.b[1], kThings[2].b[1], 0)"),
    # threadgroup memory that a function which stays a call gets by its place: LLVM names the kernel's variable there too
    ("threadgroup_by_function", "i", "", "threadgroup uint t[64]; t[i & 63] = p.x; threadgroup_barrier(mem_flags::mem_threadgroup);", "uint4(sharedOf(t, i + 1), t[i & 63], 0, 0)"),
    ("threadgroup_place", "f 0", "", "threadgroup float4 t[64]; t[i & 63] = x; threadgroup_barrier(mem_flags::mem_threadgroup);", "t[3] + t[62] * 2 + t[(i + 1) & 63].wzyx"),
    # what never gets but one value LLVM keeps as a single bit, in a byte of its own: beside it others that are to stay
    ("threadgroup_truths", "i", "", "threadgroup Truths t; if ((i & 63) == 0) { t.n = p.x; t.a = short(p.y); t.b = true; t.c[1] = 5; t.d = uchar(p.z); } "
     "threadgroup_barrier(mem_flags::mem_threadgroup);", "uint4(t.n, uint(int(t.a)), t.b ? 100 : 0, t.c[1] | uint(t.d) << 8)"),
    ("threadgroup_or_none", "i", "", "threadgroup uint t[64]; t[i & 63] = p.x; threadgroup_barrier(mem_flags::mem_threadgroup); threadgroup uint *own = &t[i & 63], *none = (p.x & 1) ? own : nullptr, "
     "*one = (p.y & 1) ? none : &t[0], *last = nullptr; for (uint k = 0; k < (q.x & 3); k++) { last = last == nullptr ? own : nullptr; }", "uint4(none == nullptr, one == own, last != nullptr, last ? *last : 7)"),
    ("threadgroup_truth_later", "i", "", "threadgroup Truths t; if ((i & 63) == 0) { t.n = 0; t.b = false; t.d = uchar(p.x); t.a = short(p.w); } threadgroup_barrier(mem_flags::mem_threadgroup); "
     "if ((i & 63) == 9 && i > 70) t.n = 44; if ((i & 63) == 3 && i < 128) t.b = true; threadgroup_barrier(mem_flags::mem_threadgroup);", "uint4(t.n, t.b, t.d, uint(int(t.a)))"),
    ("own_truths", "i", "", "bool f[8] = {}; for (uint k = 0; k < 5; k++) f[(p.x + k * k) & 7] = p.y > q.y;", "uint4(f[p.z & 7], f[p.w & 7], f[0], f[q.x & 7])"),
    ("threadgroup_32k", "i", "", "threadgroup uint4 t[2048]; for (uint k = 0; k < 32; k++) t[(i & 63) * 32 + k] = p + k; threadgroup_barrier(mem_flags::mem_threadgroup);",
     "t[2047 - (i & 63)] + t[(i & 63) * 32 + 5] + t[(q.x & 2047)]"),
    ("threadgroup_structure", "i", "", "threadgroup Counts t; if ((i & 63) < 1) { for (uint k = 0; k < 8; k++) atomic_store_explicit(&t.c[k], k, memory_order_relaxed); t.last = 7; } "
     "threadgroup_barrier(mem_flags::mem_threadgroup); atomic_fetch_add_explicit(&t.c[p.x & 7], 1, memory_order_relaxed); atomic_fetch_add_explicit(&t.c[5], 2, memory_order_relaxed); "
     "threadgroup_barrier(mem_flags::mem_threadgroup);", "uint4(atomic_load_explicit(&t.c[5], memory_order_relaxed), atomic_load_explicit(&t.c[q.x & 7], memory_order_relaxed), t.last, 0)"),
    ("long_parts", "i", "", "ulong3 v = ulong3(as_type<ulong>(p.xy), as_type<ulong>(q.xy), ulong(r.x)); ulong s = v[q.z % 3] + v.y;", "uint4(as_type<uint2>(s), 0, 0)"),
    ("long_structure", "i", "", "Longs v = longs(p, q, r.x & 1); v.n[r.y & 1] += 5;", "uint4(as_type<uint2>(v.n[0]), as_type<uint2>(v.n[1] + v.last))"),
    ("pointer_null", "f 0", "device const float4 *none [[buffer(8)]], constant float4 *neither [[buffer(9)]]",
     "float4 s = none == nullptr ? x : none[i]; if (neither) s += neither[0]; if (a != nullptr) s += a[(i + 1) & 255];", "s"),
    ("pointer_same", "f 0", "", "device const float4 *w = (p.x & 1) ? a : b, *v = (q.x & 1) ? b : a;", "w == v ? x : w != a ? y : z"),
    ("pointer_order", "f 0", "", "device const float4 *w = a + (p.x & 255), *v = a + (q.x & 255);", "w < v ? *w : w > v ? *v : z"),
    ("pointer_end", "f 0", "", "float t[8]; for (thread float *k = t; k != t + 8; k++) *k = x[(k - t) & 3] * float(k - t); float s = 0; for (thread float *k = t + (p.x & 7); k != t + 8; k++) s += *k;", "float4(s)"),
    ("pointer_number", "f 0", "", "ulong at = (ulong)(a + (i & 127)); at += 16 * (q.x & 127); device const float4 *w = (device const float4 *)at;", "*w + float4(at & 15)"),
    ("pointer_given", "f 0", "", "device const float4 *w = (q.x & 1) ? given(a, p.x) : given(b, p.y);", "*w + *given(c, q.y)"),
    ("bfloat_bits", "i", "", "", "uint4(as_type<ushort4>(bfloat4(x)))"),
    ("bfloat_ends", "i", "", "float4 e = as_type<float4>(p); e = select(float4(1), e, isnormal(e) || isinf(e));", "uint4(as_type<ushort4>(bfloat4(e)))"),
    ("bfloat_sum", "f 1e-2", "", "", "float4(bfloat4(x) * bfloat4(y)) + 200"), ("bfloat_int", "f 5e-3", "", "", "float4(bfloat4(int4(p))) + float4(bfloat4(uchar4(q)))"),
    ("bfloat_to_int", "i", "", "", "uint4(int4(bfloat4(x)))"),
    ("bfloat_memory", "i", "", "device const bfloat4 *w = (device const bfloat4 *)a; bfloat4 v = w[2 * i + 1]; v.y = 3.0bf; ((device bfloat4 *)(out + i))[0] = select(v, bfloat4(1), isnan(v) || !isnormal(v)); "
     "((device bfloat4 *)(out + i))[1] = bfloat4(x); " + DONE, "p"),
    ("bfloat_table", "f 0", "", "bfloat t[8] = {1, 2, 3.5bf, 4, 5, -6, 7, 8}; t[p.x & 7] = bfloat(q.x & 63);", "float4(t[r.x & 7], t[r.y & 7], t[p.x & 7], kShort[r.z & 3])"),
    ("ten_sums", "f 1e-4", "", "float10 t = 0; for (uint k = 0; k < (p.x & 7) + 1; k++) { float10 v = *(device const float10 *)(a + ((i + k) & 63) * 4) * 0.1f; t += v * v[k]; } float10 w = t; w[7] = 0;",
     "float4(t[0] + t[4] * 2, t[1] + t[5] * 3 + t[8], t[2] + t[6] * 5, t[3] + w[7] * 7 + t[9]) + 100"),
    ("six_shorts", "i", "", "short6 v = *(device const short6 *)(m + i); v[4] = short(q.x); short6 w = v * short6(3) + short6(1);", "uint4(int4(w[0], w[1], w[2], w[3]) + int4(w[4], w[5], w[4], w[5]))"),
    ("shift_pairs", "i", "", "", "(p << (r & 31)) | (q >> (31 - (r & 31)) >> 1)"), ("shift_pairs_right", "i", "", "", "(p << (31 - (r & 31)) << 1) | (q >> (r & 31))"),
    ("shift_pairs_known", "i", "", "ushort4 v = ushort4(p), w = ushort4(q);", "uint4(p.xy << 7 | q.xy >> 25, uint2(ushort2(v.xy << 5 | w.xy >> 11)))"),
    ("coherent", "i", "", "coherent(device) device uint *w = (coherent(device) device uint *)(words + i); *w = p.x; atomic_thread_fence(mem_flags::mem_device, memory_order_seq_cst, thread_scope_device); "
     "uint s = *w; *w = s + 1;", "uint4(*w, s, 0, 0)"),
    ("volatile", "i", "", "volatile device uint *w = words + i; *w = p.x; uint s = *w; *w = s * 3;", "uint4(*w, s, 0, 0)"),
    ("switch_of_two_bits", "i", "", "uint s = 0; switch (ushort(p.x) & 3) { case 0: s = q.x; break; case 1: s = q.y + r.x; break; case 2: s = q.z * r.y; break; case 3: s = 77; }", "uint4(s)"),
    ("tx_chosen", "f 2.5e-4", "texture2d<float> t [[texture(13)]], depth2d<float> d [[texture(7)]], texture2d<float> e [[texture(2)]]",
     "constexpr sampler near(filter::nearest, address::repeat), edge(filter::nearest, address::clamp_to_edge); const float2 u = (float2(m[i].xy % 64u) + 0.37f) / 64 * 1.5f - 0.25f; "
     "texture2d<float> w = (q.x & 1) ? t : e;", "w.sample(near, u) + float4(w.get_width(), w.read(uint2(p.x % 16, p.y % 16), 0).x > 0.5f, w.sample((q.y & 1) ? near : edge, u).y > 0.5f, 0)"),
    # pointers stored as numbers: loaded at a place chosen while running, in parts, over one another, in loops
    ("numbers_chosen", "i", "", "ulong t[4] = {(ulong)(a + i), (ulong)(a + (p.x & 255)), (ulong)(a + 7), (ulong)a}; ulong s = t[q.x & 3] - (ulong)a;",
     "uint4(uint(s), uint(s >> 32), 0, 0)"),
    ("numbers_chosen_read", "i", "", "ulong t[4] = {(ulong)(a + i), (ulong)(b + (p.x & 255)), (ulong)(c + 7), (ulong)a}; device const float4 *w = (device const float4 *)t[q.x & 3];",
     "as_type<uint4>(*w)"),
    ("numbers_over", "i", "", "ulong t[4] = {(ulong)(a + i), (ulong)(a + 5), (ulong)(a + 7), (ulong)a}; t[q.x & 3] = (ulong)(a + 77); "
     "device const float4 *w = (device const float4 *)t[1];", "as_type<uint4>(*w)"),
    ("numbers_late", "i", "", "ulong t[3]; for (uint k = 0; k < 3; k++) t[k] = (ulong)(a + p[k] % 200); float4 s = 0; for (uint k = 0; k < 3; k++) s += *(device const float4 *)t[k];",
     "as_type<uint4>(s)"),
    ("numbers_words", "i", "", "ulong t[2] = {(ulong)(a + i), (ulong)a}; thread uint2 *w = (thread uint2 *)t; uint2 s = w[q.x & 1] - w[1];", "uint4(s, 0, 0)"),
    ("numbers_words_over", "i", "", "ulong t[2] = {(ulong)(a + i), (ulong)(a + 3)}; ((thread uint *)t)[2 * (q.x & 1)] += 16; "
     "device const float4 *w = (device const float4 *)t[1], *v = (device const float4 *)t[0];", "as_type<uint4>(*w + *v)"),
    ("numbers_plain_over", "i", "", "Holder h = {{(ulong)(a + i), (ulong)(b + 5), 0, 0}, 3}; if (p.x & 1) h.at[1] = (ulong)(b + 9); h.at[(q.x & 1) * 2 + 1] = (ulong)(b + 11); "
     "device const float4 *w = (device const float4 *)h.at[1];", "as_type<uint4>(*w)"),
    ("numbers_loop", "i", "", "ulong t[3] = {(ulong)a, (ulong)b, (ulong)c}; float4 s = 0; for (uint k = 0; k < (p.x & 7); k++) { ulong u = t[0]; t[0] = t[1]; t[1] = t[2] + 16; "
     "t[2] = u; s += *(device const float4 *)t[k % 3]; }", "as_type<uint4>(s)"),
    ("numbers_first_late", "i", "", "ulong t[2]; t[1] = (ulong)b; float4 s = 0; for (uint k = 0; k < (p.x & 3) + 1; "
     "k++) { if (k != 0) s += *(device const float4 *)(t[0] + t[1] - (ulong)b); t[0] = (ulong)(a + k * 3); }", "as_type<uint4>(s)"),
    ("numbers_table", "i", "", "Table t[3]; for (uint k = 0; k < 3; k++) t[k].at = 0; t[0].at = (ulong)(a + i); t[1].at = (ulong)(b + 2); for (uint k = 0; k < 18; "
     "k++) t[k / 6].few[k % 6] = p[k & 3] + k; Table u = t[1]; device const float4 *w = (device const float4 *)u.at;", "as_type<uint4>(*w) + t[q.x % 3].few[q.y % 6]"),
    ("numbers_part_copied", "i", "", "ulong t[4] = {(ulong)(a + i), (ulong)a, (ulong)(a + 3), 4}, u[4] = {1, 2, 3, (ulong)(a + 5)}; "
     "__builtin_memcpy((thread uint *)u + 1, (thread uint *)t + 1, 12);", "uint4(uint(u[0]), uint(u[1] - (ulong)a), uint(u[2]), uint(u[3] - (ulong)a))"),
    ("pointer_distance", "i", "", "device const float4 *w = a + (p.x & 255), *v = a + (q.x & 255); long d = w - v;", "uint4(as_type<uint2>(d), uint(int(w - v) / 3), w <= v)"),
    ("pointer_threads", "i", "", "uint t[4] = {p.x, p.y, p.z, p.w}, u[4] = {q.x, q.y, q.z, q.w}; thread uint *k = t + (r.x & 3), *l = t + (r.y & 3);  *k += 5; swapped(k, &u[r.z & 3]);",
     "uint4(t[0] ^ t[3], t[1] + t[2], u[0] ^ u[3], uint(k == l) + uint(k < l) * 2)"),
    ("pointer_larger", "i", "", "uint t[4] = {p.x, p.y, p.z, p.w}; *larger(t + (r.x & 3), t + (r.y & 3)) = 9; *larger(t, t + 1) += 1;", "uint4(t[0], t[1], t[2], t[3])"),
    ("pointer_across", "f 0", "", "device const float4 *w = a, *v = b; for (uint k = 0; k < (p.x & 7); k++) { device const float4 *u = w + 1; w = v; v = u; }",
     "w[q.x & 63] + 2 * v[q.y & 63]"),
    ("pointer_written", "i", "", "device uint *w = (p.x & 1) ? words + i : (device uint *)(out + i); *w = 5; words[i] += 3; *w += 7; out[i].y = 2; uint s = *w;",
     "uint4(s, words[i], 0, 0)"),
    ("move_back", "i", "", "uint t[20]; for (uint k = 0; k < 20; k++) t[k] = p[k & 3] + k; __builtin_memmove(t + 1, t + 4, 60);", "uint4(t[q.x % 20], t[q.y % 20], t[q.z % 20], t[15])"),
    ("move_chosen", "i", "", "uint t[20]; for (uint k = 0; k < 20; k++) t[k] = p[k & 3] + k; __builtin_memmove(t + (r.x & 7), t + (r.y & 7), 36);",
     "uint4(t[q.x % 20], t[q.y % 20], t[q.z % 20], t[15])"),
    # structures whose parts begin where the last one ends: numbers across two words, in every kind of memory
    ("tight_device", "i", "", "device const Tight &w = ((device const Tight *)((device const uchar *)m + 64 + (n[i].x & 7)))[i % 100]; Tight s; s.a = w.a; s.f = w.f; s.v = w.v; s.s = w.s; s.l = w.l; s.h = w.h;", TIGHT),
    ("tight_own", "i", "", "Tight t[3]; for (uint k = 0; k < 3; k++) { t[k].a = uchar(p.x + k); t[k].f = x.x + k; t[k].v = q + k; t[k].s = ushort(r.x); t[k].l = as_type<ulong>(p.zw) + k; t[k].h = half3(int3(p.xyz & 127)); } "
     "t[r.y % 3].v[r.z & 3] = 9; t[r.z % 3].f = 2; Tight s; uint g = r.w % 3; s.a = t[g].a; s.f = t[g].f; s.v = t[g].v; s.s = t[g].s; s.l = t[g].l; s.h = t[g].h;", TIGHT),
    ("tight_threadgroup", "i", "", "threadgroup Tight t[65]; threadgroup Tight &w = t[i & 63]; w.a = uchar(p.x); w.f = x.y; w.v = q; w.s = ushort(r.x); w.l = as_type<ulong>(p.yz); w.h = half3(int3(p.xyz & 127)); "
     "threadgroup_barrier(mem_flags::mem_threadgroup); threadgroup Tight &z1 = t[(i + 1) & 63]; Tight s; s.a = z1.a; s.f = z1.f; s.v = z1.v; s.s = z1.s; s.l = z1.l; s.h = z1.h;", TIGHT),
    ("tight_written", "i", "", "if (i < 100) { device Tight &w = ((device Tight *)((device uchar *)out + 3))[i]; w.a = uchar(p.x); w.f = x.y; w.v = q; w.s = ushort(r.x); w.l = as_type<ulong>(p.yz); w.h = half3(int3(p.xyz & 127)); } " + DONE, "p"),
    ("tight_shorts", "i", "", "device const Halves *w = (device const Halves *)m + i % 180; Halves t[2]; t[0].f = w->f; t[0].v = w->v; t[1].f = as_type<float>(as_type<uint>(w->f) + 1); t[1].v = w->v.zxy; t[0].s = t[1].s = w->s; uint g = p.x & 1;",
     "uint4(as_type<uint>(t[g].f), t[g].v.x, t[g].v.y ^ t[g].s, t[g].v.z)"),
    ("copy_neighbours", "i", "", "if (i < 240) *(device Bytes *)((device uchar *)out + 15 * i) = *(device const Bytes *)((device const uchar *)m + i * 16 + 1); " + DONE, "p"),
    ("copy_packed", "i", "", "Packed t[3]; for (uint k = 0; k < 3; k++) { t[k].a = uchar(p[k]); t[k].f = x.xyz + k; t[k].b = uchar(q[k]); t[k].s = ushort3(r.xyz + k); "
     "t[k].c[0] = 3; t[k].c[1] = uchar(k); } Packed u = t[p.w % 3]; t[q.w % 3] = u; Packed v = t[r.w % 3];",
     "uint4(as_type<uint>(v.f[1]), v.a + v.b * 256 + v.c[1] * 65536, v.s[2] + v.s[0] * 65536, as_type<uint>(v.f[2]))"),
    ("copy_mixed", "i", "", "Mixed t[2] = {}; t[1].v = bfloat3(1.5bf, -2, 3); t[1].h = half2(x.xy); t[0].w = bfloat(int(p.x & 63)); t[p.y & 1].u = uchar3(q.xyz); "
     "t[1].l = as_type<long>(q.xy); t[0].f = p.z & 1; Mixed w = t[r.x & 1];",
     "uint4(as_type<uint>(float(w.v.y)) + as_type<uint>(w.h), uint(int(w.w)) + w.u.z * 256 + (w.f ? 65536 : 0), as_type<uint2>(w.l))"),
    ("five_parts", "f 1e-5", "", "float5 v = {x.x, x.y, x.z, x.w, y.x}; float5 w = v * v[p.x % 5]; w[q.x % 5] = 3; float5 u = v; for (uint k = 0; k < 5; "
     "k++) if (v[k] < w[k]) u[k] = w[k];", "float4(u[0] + u[4], u[1], u[2], u[3])"),
    ("sixteen", "i", "", "uint16_ v; for (uint k = 0; k < 16; k++) v[k] = p[k & 3] * (k + 1); "
     "uint16_ w = __builtin_shufflevector(v, v, 15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0) ^ v; w += w >> 3; uint s = 0; for (uint k = 0; "
     "k < 16; k++) s += w[k] * k;", "uint4(s, w[q.x & 15], w[15], w[7])"),
    ("sixteen_bytes_less", "i", "", "uchar16_ v = as_type<uchar16_>(p), w = as_type<uchar16_>(q); uchar16_ u = v < w ? w : v;", "as_type<uint4>(u)"),
    ("seven_bytes", "i", "", "uchar7 v; for (uint k = 0; k < 7; k++) v[k] = uchar(p[k & 3] >> k); uchar7 w = v; w[q.x % 7] = 200; w = w + v; uint s = 0; for (uint k = 0; k < 7; "
     "k++) s = s * 5 + w[k];", "uint4(s, w[6], w[r.x % 7], v[5])"),
    ("sixteen_phi", "f 1e-5", "", "float16_ v = 1; for (uint k = 0; k < (p.x & 15); "
     "k++) { if (q.x >> k & 1) v = __builtin_shufflevector(v, v, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 0) * 1.5f; else v[k] += x.x; }",
     "float4(v[0], v[15], v[7] + v[8], v[q.y & 15])"),
    ("wide_truths", "i", "", "uint8_ v; for (uint k = 0; k < 8; k++) v[k] = p[k & 3] >> k; uint8_ w = __builtin_shufflevector(v, v, 7, 6, 5, 4, 3, 2, 1, 0); auto t = v > w; "
     "uint s = 0; for (uint k = 0; k < 8; k++) s = s * 2 + (t[k] ? 1 : 0);", "uint4(s)"),
    ("bits", "i", "", "Bits v = {p.x & 31, p.y & 2047, int(p.z << 23) >> 23, p.w & 127}; v.c += 5; v.b *= 3; v.a -= q.x; Bits t[2] = {v, {1, 2, -3, 4}}; "
     "Bits w = t[q.y & 1]; w.d ^= 5;", "uint4(w.a, w.b, uint(w.c), w.d)"),
    ("rotate_known", "i", "", "ushort4 v = ushort4(p); uchar4 u = uchar4(q); ushort4 w = ushort4(v << 3) | ushort4(v >> 13); uchar4 s = uchar4(u << 5) | uchar4(u >> 3); "
     "ulong l = as_type<ulong>(r.xy); l = (l << 13) | (l >> 51);", "uint4(w) + uint4(s) * 65536 + uint4(as_type<uint2>(l), 0, 0)"),
    ("pair_longs", "i", "", "ulong s = as_type<ulong>(p.xy), t = as_type<ulong>(q.xy); uint h = r.x & 63; ulong u = h == 0 ? s : (s << h) | (t >> (64 - h)); "
     "ulong v = (s << 33) | (t >> 31);", "uint4(as_type<uint2>(u), as_type<uint2>(v))"),
    ("switch_signed", "i", "", "uint s = 1; switch (char(p.x)) { case -1: s = q.x; break; case -128: s = q.y; break; case 127: s = 5; break; case 0: s = 6; "
     "} switch (short(q.x)) { case -1: s += 100; break; case -32768: s += 200; } switch (long(as_type<long>(p.xy))) { case -1: s += 1000; break; "
     "case 0x100000001: s += 2000; break; case 1: s += 3000; }", "uint4(s)"),
    ("bfloat_halfway", "i", "", "uint4 e = (p & 0xff7f0000) % 0x7f000000 + 0x00800000 + (q & 1) * 0x8000 + (r & 1) * 0x7fff + ((r >> 1) & 1); "
     "e = select(e, uint4(0x3f808000, 0xbf808000, 0x3f818000, 0x477f7fff), (q & 6) == 0); float4 f = as_type<float4>(e);", "uint4(as_type<ushort4>(bfloat4(f)))"),
    ("bfloat_threads", "f 0", "", "threadgroup bfloat3 t[64]; t[i & 63] = bfloat3(int3(p.xyz & 127)); threadgroup_barrier(mem_flags::mem_threadgroup);",
     "float4(float3(t[(i + 5) & 63]), float(t[3].y))"),
]


def chosen():
    """Textures and samplers chosen while running: out of arrays among the arguments, by a branch, out of memory of the function's own"""
    def row(name, far, arguments, what, before=""):
        TEXTURES.append(("tx_many_" + name, far, arguments, before, "as_type<uint4>(%s)" % what if far != "i" else what))
    four, two = "array<texture2d<float>, 4> t [[texture(19)]]", "array<texture2d_array<float>, 2> t [[texture(25)]]"
    whole, depths = "array<texture2d<uint>, 2> t [[texture(27)]]", "array<depth2d<float>, 2> t [[texture(23)]]"
    at = "uint2(k.x % 16, k.y % 24)"
    row("fixed", "f 6e-4", four, "t[2].read(%s) + t[0].sample(s, u.xy)" % at, NEAREST)
    row("read", "f 6e-4", four, "t[p.x % 4].read(" + at + ")")
    row("read_bound", "f 6e-4", four, "t[(i >> 4) % 4].read(" + at + ")")  # one for all threads that run together
    row("sample", "f 6e-4", four, "t[p.x % 4].sample(s, u.xy, level(f % 3))", NEAREST)
    row("linear", "f 1e-2", four, "t[(p.x & 1) * 2].sample(s, u.xy, level(l))", LINEAR)
    row("sizes", "i", four, "uint4(t[p.x % 4].get_width(), t[p.y % 4].get_height(1), t[p.z % 4].get_num_mip_levels(), is_null_texture(t[p.w % 4]))")
    row("whole", "i", whole, "t[p.x % 2].read(" + at + ")")
    row("depth", "f 1e-4", depths, "float4(t[p.x % 2].read(" + at + "), t[p.y % 2].sample(s, u.xy), t[p.z % 2].sample_compare(g, u.xy, 0.5f), 0)",
        NEAREST + "constexpr sampler g(compare_func::less, address::repeat); ")
    row("layers", "f 6e-4", two, "t[p.x % 2].sample(s, u.xy, f % 5) + t[p.y % 2].read(k.xy % 16, f % 5)", NEAREST)
    row("gather", "f 6e-4", four, "t[(p.x & 1) * 2].gather(s, u.xy)", NEAREST)
    row("samplers", "f 2.5e-4", "texture2d<float> t [[texture(2)]], array<sampler, 3> s [[sampler(0)]]", "t.sample(s[p.x % 3], u.xy * 2, level(1))")
    row("both", "f 6e-4", four + ", array<sampler, 3> s [[sampler(0)]]", "t[p.y % 4].sample(s[p.x % 3], u.xy * 2, level(0))")
    row("sum", "f 8e-4", four, "sum", "float4 sum = 0; for (uint j = 0; j < 4; j++) sum += t[j].read(" + at + ") * float(j + 1); ")
    row("until", "f 8e-4", four, "sum", "float4 sum = 0; for (uint j = p.x % 4; j < 4; j++) sum += t[j].read(" + at + ") * float(j + 1); ")
    row("select", "f 6e-4", four, "w.read(" + at + ")", "texture2d<float> w = (p.x & 1) != 0 ? t[0] : t[3]; ")
    row("none", "f 6e-4", four, "is_null_texture(w) ? float4(0.25f) : w.read(" + at + ")",
        "texture2d<float> w = (p.x & 1) != 0 ? t[1] : texture2d<float>(); ")
    row("branch", "f 6e-4", four, "w.read(" + at + ") + more",
        "texture2d<float> w = t[0]; float4 more = 0; if ((p.x & 1) != 0) { w = t[1]; more = w.read(k.zw % 16); } else if ((p.y & 1) != 0) w = t[2]; ")
    row("follow", "f 8e-4", four, "sum",
        "texture2d<float> w = t[0]; float4 sum = 0; for (uint j = 0; j < 4; j++) { sum += w.read(" + at + "); if (((p.x >> j) & 1) != 0) w = t[j]; } ")
    # memory of the function's own
    row("own", "f 6e-4", four, "own[p.x % 3].read(" + at + ")", "texture2d<float> own[3] = { t[3], t[1], t[2] }; if ((p.y & 1) != 0) own[p.z % 3] = t[0]; ")
    row("own_null", "f 6e-4", four, "is_null_texture(own[p.x % 3]) ? float4(0.75f) : own[p.x % 3].read(" + at + ")",
        "texture2d<float> own[3] = { t[3], texture2d<float>(), t[2] }; ")
    row("own_things", "f 8e-4", four, "own[p.x % 3].t.read(" + at + ") + own[p.y % 3].k",
        "struct Own { float4 k; texture2d<float> t; } own[3]; for (uint j = 0; j < 3; j++) { own[j].k = a[(i + j) % 256]; own[j].t = t[(j + p.w) % 4]; } own[p.z % 3] = own[0]; ")
    row("own_copy", "f 6e-4", four, "own[p.x % 4].read(" + at + ")", "array<texture2d<float>, 4> own = t; own[1] = t[2]; ")
    # pointers there
    row("pointers", "f 1e-6", four, "own[p.x % 3][k.x % 255]", "device const float4 *own[3] = { a, b, c }; if ((p.y & 1) != 0) own[p.z % 3] = b + 1; ")
    row("pointers_compared", "i", four, "uint4(w == a, w == b, w > a + 255, w != nullptr)", "device const float4 *w = (p.x & 1) != 0 ? a : (p.x & 2) != 0 ? b : nullptr; ")


chosen()


# The same as a row of the tables says, in a way that asks nothing new of the translator: the kernel s_<name>, for OWN=1 of tools/functions.sh. (This Mac's GPU runs the row
# itself; of what it cannot run there is BY_HAND, which serves for this too.)
APART = {}


def arguments():
    """What is in an argument buffer: `e` was written by an encoder of Metal's, `h` by hand, with addresses and resources' numbers"""
    def row(name, far, what, before="", more=""):
        taken = "constant Arguments &e [[buffer(8)]], constant Arguments &h [[buffer(9)]]" + more
        TEXTURES.append(("tx_args_" + name, far, taken, before, "as_type<uint4>(%s)" % what if far != "i" else what))
    at = "uint2(k.x % 16, k.y % 24)"
    for one, other in ("eh", "he"):
        def both(name, far, what, before="", more=""):
            row(name + "_" + one, far, what.replace("$", one).replace("#", other), before.replace("$", one).replace("#", other), more)
        both("numbers", "f 1e-6", "$.k + $.odd.xyxy + float4($.parts[1].k, $.parts[2].k.z) + float($.h) * float4($.m[1], 1) + #.k.wzyx")
        both("numbers_chosen", "f 1e-6", "float4($.parts[p.x % 3].k, $.floats[p.y % 3]) + $.m[p.z & 1][p.w % 3]")
        both("pointers", "f 1e-6", "$.p[i] + $.pointers[1][k.x % 255] + float4($.q[k.y % 256] % 1000u)")
        both("pointers_chosen", "f 1e-6", "$.pointers[p.x % 3][k.x % 255]")
        both("pointers_null", "i", "uint4($.nowhere == nullptr, $.p != nullptr, $.p == a, $.nowhere != nullptr ? $.nowhere[i].x : 7)")
        both("next", "f 1e-6", "$.next->k + $.next->p[k.x % 256] + $.next->next->k * 2 + $.next->next->next->p[p.x % 4]")
        both("next_chosen", "f 1e-6", "sum", "device const More *w = $.next; float4 sum = 0; for (uint j = 0; j < 1 + p.x % 5; j++) { sum += w->k; w = w->next; } ")
        both("texture", "f 6e-4", "$.t.read(" + at + ") + #.many[3].read(k.zw % 16)")
        both("sampler", "f 6e-4", "$.t.sample($.s, u.xy * 2, level(f % 3)) + $.t.sample(#.samplers[2], u.zw * 2)")
        both("many", "f 6e-4", "$.many[p.x % 4].read(" + at + ")")
        both("many_sampled", "f 6e-4", "$.many[p.x % 4].sample($.samplers[p.y % 3], u.xy * 2, level(0))")
        both("parts", "f 6e-4", "$.parts[p.x % 3].t.read(" + at + ") + float4($.parts[p.x % 3].k, 1)")
        both("null", "i", "uint4(is_null_texture($.none), is_null_texture($.t), $.none.get_width(), $.none.read(k.xy % 4).x == 0)")
        both("sizes", "i", "uint4($.t.get_width(), $.many[p.x % 4].get_height(), $.parts[1].t.get_num_mip_levels(), #.many[2].get_height(1))")
        both("depth", "f 1e-4", "float4($.d.read(" + at + "), $.d.sample(#.s, u.xy, level(0)), $.d.sample_compare(g, u.xy, 0.5f), 0)",
             "constexpr sampler g(compare_func::less, address::repeat); ")
        # (A texture of such a copy reads as zeros on this Mac's GPU (macOS 27.2), and as itself on V3D.)
        both("copied", "f 1e-6", "own.k + own.pointers[p.y % 3][k.x % 255] + own.next->k", "Arguments own = $; ")
        both("table", "f 6e-4", "(p.x & 1 ? $.t : t).read(" + at + ")", more=", texture2d<float> t [[texture(22)]]")

    # One of several places in one or in two of them, chosen as what is there and by reference. `ways`: each way's condition and what `W` is then. (Both buffers name the same
    # textures at the same places, so that the ways lead to different places)
    def chosen(name, far, before, what, ways, more=""):
        row("chosen_" + name, far, what.replace("W", "w"), before, more)
        apart = "%s got; %s" % ("uint4" if far == "i" else "float4", " else ".join("%s got = %s;" % ("if (%s)" % when if when else "", what.replace("W", it)) for when, it in ways))
        APART["tx_args_chosen_" + name] = (apart, "got" if far == "i" else "as_type<uint4>(got)")
    odd, third = "(p.x & 1) != 0", "p.x % 3 == 0"
    chosen("value", "f 6e-4", "texture2d<float> w = %s ? e.t : h.many[2]; " % odd, "W.read(" + at + ") + float(W.get_height())", [(odd, "e.t"), ("", "h.many[2]")])
    chosen("reference", "f 6e-4", "constant texture2d<float> &w = %s ? e.many[1] : e.parts[0].t; " % odd, "W.read(" + at + ") + float(W.get_height())", [(odd, "e.many[1]"), ("", "e.parts[0].t")])
    chosen("sizes", "i", "constant texture2d<float> &w = %s ? e.none : p.x %% 3 == 1 ? h.many[3] : e.parts[0].t; " % third,
           "uint4(W.get_width(), W.get_height(), W.get_num_mip_levels(), is_null_texture(W))", [(third, "e.none"), ("p.x % 3 == 1", "h.many[3]"), ("", "e.parts[0].t")])
    chosen("sampler", "f 6e-4", "constant sampler &w = %s ? e.samplers[1] : h.samplers[2]; " % odd, "e.t.sample(W, u.xy * 2, level(1)) + h.t.sample(W, u.zw * 3, level(0)) * 2",
           [(odd, "e.samplers[1]"), ("", "h.samplers[2]")])
    # a structure of them, with a step in an array before the choice, and one after it
    chosen("part", "f 6e-4", "constant Part &w = %s ? e.parts[p.y %% 3] : h.parts[1]; " % odd, "W.t.read(" + at + ") + float4(W.k, W.t.get_height())", [(odd, "e.parts[p.y % 3]"), ("", "h.parts[1]")])
    chosen("whole", "f 6e-4", "device const Arguments &w = %s ? d1 : d2; " % odd, "W.t.read(" + at + ") + W.many[p.y % 3].read(k.zw % 16) * 2 + W.t.sample(W.samplers[p.z % 3], u.xy * 2, level(0)) + W.k",
           [(odd, "d1"), ("", "d2")], ", device const Arguments &d1 [[buffer(10)]], device const Arguments &d2 [[buffer(11)]]")
    # after a branch, and in a loop that chooses anew in each round
    ways = [(odd, "h.many[1]"), ("(p.y & 1) != 0", "e.parts[0].t"), ("", "e.t")]
    chosen("branch", "f 6e-4", "constant texture2d<float> *w0 = &e.t; if (%s) { words[i] = p.z; w0 = &h.many[1]; } else if ((p.y & 1) != 0) { words[i ^ 1] = p.w; w0 = &e.parts[0].t; } constant texture2d<float> &w = *w0; " % odd,
           "W.read(" + at + ") + float(W.get_height())", ways)
    row("chosen_rounds", "f 6e-4", "sum", "float4 sum = 0; for (uint j = 0; j < 4; j++) { constant texture2d<float> &w = ((p.x >> j) & 1) != 0 ? e.t : h.parts[0].t; sum += w.read(k.xy % 16 + j) * float(j + 1); } ")
    APART["tx_args_chosen_rounds"] = ("float4 sum = 0; for (uint j = 0; j < 4; j++) { if (((p.x >> j) & 1) != 0) sum += e.t.read(k.xy % 16 + j) * float(j + 1); else sum += h.parts[0].t.read(k.xy % 16 + j) * float(j + 1); } ",
                                      "as_type<uint4>(sum)")


arguments()


def places():
    """Places beyond the 32 numbers of a function's textures, and places without a texture"""
    def row(name, far, arguments, what, before=""):
        TEXTURES.append(("tx_place_" + name, far, arguments, before, "as_type<uint4>(%s)" % what if far != "i" else what))
    at = "uint2(k.x % 16, k.y % 24)"
    row("far", "f 6e-4", "texture2d<float> t [[texture(60)]], texture2d<float> last [[texture(127)]], texture2d<float> f0 [[texture(2)]]",
        "t.read(" + at + ") + last.read(" + at + ") * 2 + f0.read(" + at + ")")
    row("far_many", "f 6e-4", "array<texture2d<float>, 4> t [[texture(60)]]", "t[p.x % 4].read(" + at + ")")
    row("unset", "f 0", "texture2d<float> t [[texture(100)]], texture2d<float> last [[texture(31)]]",
        "t.read(k.xy % 4) + float4(is_null_texture(t), is_null_texture(last), t.get_width(), last.get_height())")


places()


def lines():
    """Buffers' elements as textures, and atomic operations on textures. What is written is read again after a fence, or by others after a barrier"""
    def row(name, far, arguments, what, before=""):
        TEXTURES.append(("tx_line_" + name, far, arguments, before, "as_type<uint4>(%s)" % what if far != "i" else what))
    row("unorm", "f 6e-4", "texture_buffer<float> t [[texture(40)]]", "t.read(m[i].x % 1024)")
    row("float", "f 0", "texture_buffer<float> t [[texture(41)]]", "t.read(k.x % 1024) + t.read(ushort(i))")
    row("float4", "f 6e-4", "texture_buffer<float> t [[texture(42)]], texture_buffer<float> w [[texture(40)]]", "t.read(k.x % 256) + w.read(i)")
    row("ushort", "i", "texture_buffer<ushort> t [[texture(43)]]", "uint4(t.read(k.x % 1000))")
    row("snorm", "f 6e-4", "texture_buffer<half> t [[texture(44)]]", "float4(t.read(k.x % 1024))")
    row("long", "i", "texture_buffer<uint> t [[texture(45)]]", "t.read(k.x % 40000) + t.read(39999 - i) * 256 + t.read(16384 + i) * 65536")
    row("sizes", "i", "texture_buffer<uint> t [[texture(45)]], texture_buffer<float> w [[texture(42)]], texture_buffer<float> none [[texture(99)]]",
        "uint4(t.get_width(), w.get_width(), is_null_texture(none), is_null_texture(t))")
    row("many", "f 1e-4", "array<texture_buffer<float>, 3> t [[texture(40)]]", "t[p.x % 3].read(k.x % 256)")
    both = "texture_buffer<uint, access::read_write> t [[texture(46)]]"
    row("written", "i", both, "t.read(i)", "t.write(p, i); t.fence(); ")
    row("written_others", "i", both, "t.read(i ^ 21)", "t.write(p, i); threadgroup_barrier(mem_flags::mem_texture); ")
    row("written_half", "f 1e-3", "texture_buffer<half, access::read_write> t [[texture(47)]]", "float4(t.read(ushort(i)))", "t.write(half4(u), ushort(i)); t.fence(); ")
    operations = [("add", "t.atomic_fetch_add($, p)"), ("sub", "t.atomic_fetch_sub($, p)"), ("and", "t.atomic_fetch_and($, p)"), ("or", "t.atomic_fetch_or($, p)"),
                  ("xor", "t.atomic_fetch_xor($, p)"), ("max", "t.atomic_fetch_max($, p)"), ("min", "t.atomic_fetch_min($, p)"), ("exchange", "t.atomic_exchange($, p)")]
    kinds = [("2d", "texture2d<%s, access::read_write> t [[texture(48)]]", "uint2(i % 16, i / 16)"), ("array", "texture2d_array<%s, access::read_write> t [[texture(49)]]", "uint2(i % 8, i / 8 % 8), i / 64"),
             ("3d", "texture3d<%s, access::read_write> t [[texture(50)]]", "uint3(i % 8, i / 8 % 8, i / 64)"), ("1d", "texture1d<%s, access::read_write> t [[texture(51)]]", "i"),
             ("buffer", "texture_buffer<%s, access::read_write> t [[texture(52)]]", "i")]
    for number, (shape, texture, at) in enumerate(kinds):
        whole = "int" if shape == "array" else "uint"
        for name, call in operations if shape in ("2d", "array") else operations[number:number + 2]:
            row("atomic_%s_%s" % (name, shape), "i", texture % whole, "uint4(was) * 3 + uint4(t.atomic_load(%s))" % at,
                "t.atomic_store(%s4(q), %s); %s4 was = %s; " % (whole, at, whole, call.replace("$", at).replace("p)", "%s4(p))" % whole)))
        row("atomic_swap_" + shape, "i", texture % whole, "uint4(t.atomic_load(%s)) + uint4(done) * 1000 + uint4(want) * 7" % at,
            "t.atomic_store(%s4(q % 3), %s); %s4 want = %s4(p % 3); bool done = false; for (uint j = 0; j < 8 && !done && want.x == %s(p.x % 3); j++) done = t.atomic_compare_exchange_weak(%s, &want, %s4(77)); "
            .replace("%s", "$").replace("%", "%%").replace("$", "%s") % (whole, at, whole, whole, whole, at, whole))
    # all threads of a threadgroup at one pixel, and what is there after them
    row("atomic_sum", "i", kinds[0][1] % "uint", "t.atomic_load(uint2(i / 64, 3))", "t.atomic_fetch_add(uint2(i / 64, 3), p); threadgroup_barrier(mem_flags::mem_texture); ")
    row("atomic_most", "i", kinds[1][1] % "int", "uint4(t.atomic_load(uint2(3, 3), i / 64))", "t.atomic_fetch_max(uint2(3, 3), i / 64, int4(p)); threadgroup_barrier(mem_flags::mem_texture); ")
    row("atomic_many", "i", "array<texture2d<uint, access::read_write>, 2> t [[texture(53)]]", "t[p.x % 2].atomic_load(uint2(i % 16, i / 16))",
        "t[p.x % 2].atomic_fetch_add(uint2(i % 16, i / 16), q); ")


lines()


# what the rows tx_block_... have for each pixel of their image blocks, and what one thread does with a member of it
BY_HAND["fetched_past_the_end"] = "const uint e = i * 7 % 5; out[i] = as_type<uint4>(e < 3 ? float4(float(e) + 1, float(-int(e)), 0, 0) : float4(0));"

BLOCKS = """struct Blocked { uchar tag; half4 a; float one; float4 b; ushort3 c; uint4 w; int4 s; ushort4 h; int i[3]; half g; };
struct BlockedPacked { uchar tag; rgba8unorm<half4> rgba8; uchar odd; rgba8snorm<half4> rgba8s; srgba8unorm<half4> srgba8; rgb10a2<half4> rgb10; rg11b10f<half3> rg11; rgb9e5<half3> rgb9;
    r8unorm<half> r8; r8snorm<half> r8s; r16unorm<float> r16; r16snorm<float> r16s; rg8unorm<half2> rg8; rg8snorm<half2> rg8s; rg16unorm<float2> rg16; rg16snorm<float2> rg16s;
    rgba16unorm<float4> rgba16; rgba16snorm<float4> rgba16s; };
struct BlockedSigned { uchar tag; short4 n; };
template <typename B, typename T, typename E> static auto sliced(B block, T t, const threadgroup_imageblock E &member, uint2 to, ushort2 l, uint at) {
    threadgroup_barrier(mem_flags::mem_threadgroup_imageblock); if (at == 0) { t.write(block.slice(member), to); } threadgroup_barrier(mem_flags::mem_texture); return t.read(to + uint2(l)); }
"""


def blocks():
    """Image blocks whose layout the function gives. The first two numbers of a name are the block's size (tools/functions.m sets it), 64 threads have it, and
    each of the four threadgroups writes to a corner of a texture of its own"""
    def row(size, name, far, texture, what, before="", kind="Blocked", by_hand=None):
        width, height = (int(n) for n in size.split("x"))
        whole = "tx_block_%s_%s" % (size, name)
        TEXTURES.append((whole, far, "imageblock<%s, imageblock_layout_explicit> block, uint at [[thread_index_in_threadgroup]], threadgroup uint *lent [[threadgroup(0)]]%s"
                         % (kind, ", " + texture if texture else ""),
                         "const uint2 to = uint2(i / 64 %% 2, i / 128) * uint2(%d, %d); const ushort2 here = ushort2(at %% %d, at / %d %% %d); (void)to; (void)lent; %s" % (width, height, width, width, height, before),
                         "as_type<uint4>(%s)" % what if far != "i" else what))
        if by_hand:
            BY_HAND[whole] = "as_type<uint4>(%s)" % by_hand
    def rw(kind, place, shape="2d"):
        return "texture%s<%s, access::read_write> t [[texture(%d)]]" % (shape, kind, place)
    mine = "threadgroup_imageblock Blocked *mine = block.data(here); "
    late = "threadgroup_barrier(mem_flags::mem_threadgroup_imageblock); "
    seen = "threadgroup_barrier(mem_flags::mem_texture); "
    # memory of the threadgroup's, at a pixel's place: a thread's own, others', all of a pixel at once
    row("8x8", "sizes", "i", "", "uint4(block.get_width(), block.get_height(), sizeof(Blocked), 0)")
    row("5x9", "sizes", "i", "", "uint4(block.get_width(), block.get_height(), sizeof(Blocked), 0)")
    row("8x8", "others", "f 1e-3", "", "float4(block.data(ushort2(7 - here.x, here.y ^ 3))->a) + block.data(ushort2(here.y, here.x))->b", mine + "mine->a = half4(u); mine->b = x; " + late)
    row("8x8", "small", "i", "", "uint4(uint3(other->c), other->tag) + uint4(other->i[p.x % 3])",
        mine + "mine->c = ushort3(p.xyz); mine->tag = uchar(p.w); mine->i[0] = q.x; mine->i[1] = q.y; mine->i[2] = q.z; " + late
        + "threadgroup_imageblock Blocked *other = block.data(ushort2(here.x ^ 1, 7 - here.y)); ")
    row("8x8", "whole", "f 1e-3", "", "got.b + float4(got.a) + float(got.one) + float(got.i[2])",
        mine + "Blocked made = {}; made.a = half4(u); made.b = y; made.one = 3; made.i[2] = int(at); *mine = made; " + late + "Blocked got = *block.data(ushort2(here.y, 7 - here.x)); ")
    row("8x8", "chosen", "f 1e-3", "", "*way + ((p.w & 1) != 0 ? block.data(ushort2(3, here.y))->one : 0)",
        mine + "mine->b = x; mine->one = float(here.y); " + late
        + "const threadgroup_imageblock float4 *way = &mine->b; for (uint j = 0; j < p.x % 4; j++) { way = &block.data(ushort2((here.x + j) % 8, (here.y + p.y) % 8))->b; } ")
    # more pixels than threads: each has two, beside a threadgroup buffer and a variable of the function's
    row("16x8", "beside", "i", "", "uint4(two[0]->w.x, two[1]->w.w, lent[63 - at], own[at ^ 5])",
        "threadgroup uint own[64]; for (ushort j = 0; j < 2; j++) { block.data(ushort2(at % 8 + j * 8, at / 8))->w = p + j; } lent[at] = p.y; own[at] = q.x; "
        "threadgroup_barrier(mem_flags::mem_threadgroup | mem_flags::mem_threadgroup_imageblock); "
        "threadgroup_imageblock Blocked *two[2] = { block.data(ushort2(7 - at % 8, at / 8)), block.data(ushort2(15 - at % 8, at / 8)) }; ")
    # a slice of each kind that such a texture holds, whole
    row("8x8", "slice_half4", "f 0", rw("half", 41), "float4(sliced(block, t, block.data(ushort2(0))->a, to, here, at))", mine + "mine->a = half4(u); ")
    row("8x8", "slice_float4", "f 0", rw("float", 42), "sliced(block, t, block.data(ushort2(0))->b, to, here, at)", mine + "mine->b = x; ")
    row("8x8", "slice_float", "f 0", rw("float", 43), "sliced(block, t, block.data(ushort2(0))->one, to, here, at)", mine + "mine->one = x.x; ")
    row("8x8", "slice_half", "f 0", rw("half", 43), "float4(sliced(block, t, block.data(ushort2(0))->g, to, here, at))", mine + "mine->g = half(u.x); ")
    row("8x8", "slice_uint4", "i", rw("uint", 44), "sliced(block, t, block.data(ushort2(0))->w, to, here, at)", mine + "mine->w = p; ")
    row("8x8", "slice_int4", "i", rw("int", 45), "uint4(sliced(block, t, block.data(ushort2(0))->s, to, here, at))", mine + "mine->s = int4(q); ")
    row("8x8", "slice_ushort4", "i", rw("ushort", 44), "uint4(sliced(block, t, block.data(ushort2(0))->h, to, here, at))", mine + "mine->h = ushort4(p); ")
    row("8x8", "slice_int", "i", rw("int", 46), "uint4(sliced(block, t, block.data(ushort2(0))->i[1], to, here, at))", mine + "mine->i[1] = int(p.x); ")
    row("8x8", "slice_unorm", "f 6e-4", rw("half", 40), "float4(sliced(block, t, block.data(ushort2(0))->a, to, here, at))", mine + "mine->a = half4(u); ")
    row("8x8", "slice_packed", "f 6e-4", rw("half", 40), "float4(sliced(block, t, block.data(ushort2(0))->rgba8, to, here, at))",
        "block.data(here)->tag = 3; block.data(here)->rgba8 = half4(float4(p % 256u) / 255); block.data(here)->odd = 9; ", "BlockedPacked")
    # of other shapes: sides that are no powers of two, which they are made (the documentation is silent about it), a narrow one, and from a pixel that is not
    # the first (the slice begins with that all the same)
    row("5x7", "slice", "f 0", rw("float", 42), "t.read(uint2(i / 64 % 2, i / 128) * 8 + uint2(at % 8, at / 8))",
        "block.data(ushort2(at % 8, at / 8))->b = x; " + late + "if (at == 0) { t.write(block.slice(block.data(ushort2(0))->b), uint2(i / 64 % 2, i / 128) * 8); } " + seen)
    row("2x8", "slice", "f 0", rw("float", 42), "t.read(to + uint2(here))", "if (at < 16) { block.data(here)->b = x; } " + late + "if (at == 0) { t.write(block.slice(block.data(ushort2(0))->b), to); } " + seen)
    row("16x4", "slice_member", "f 0", rw("float", 42), "sliced(block, t, block.data(ushort2(3, 2))->b, uint2(0, to.y * 2 + to.x / 4), here, at)", mine + "mine->b = x; ")
    row("8x8", "slice_member_any", "f 0", rw("float", 42), "sliced(block, t, block.data(ushort2(m[0].x % 8, m[1].x % 8))->b, to, here, at)", mine + "mine->b = x; ")
    row("8x8", "slice_packed_any", "f 6e-4", rw("half", 40), "float4(sliced(block, t, block.data(ushort2(m[0].x % 8, m[1].x % 8))->rgba8, to, here, at))", "block.data(here)->rgba8 = half4(float4(p % 256u) / 255); ", "BlockedPacked")
    # and a region of it: the other pixels stay as they were
    row("8x8", "slice_region", "f 0", rw("float", 42), "t.read(to + uint2(here))",
        mine + "mine->b = x; t.write(y, to + uint2(here)); threadgroup_barrier(mem_flags::mem_threadgroup_imageblock | mem_flags::mem_texture); "
        "if (at == 0) { t.write(block.slice(mine->b, ushort2(5, 3)), to); } " + seen)
    row("8x8", "slice_regions", "f 0", rw("float", 42), "t.read(to + uint2(here))",
        mine + "mine->b = x; t.write(y, to + uint2(here)); threadgroup_barrier(mem_flags::mem_threadgroup_imageblock | mem_flags::mem_texture); "
        "if (at == 0) { t.write(block.slice(mine->b, ushort2(1 + m[i / 64].x % 8, 1 + m[i / 64].y % 8)), to); } " + seen)
    # a side of 0 is the block's whole side
    for name, region in (("across", "0, 3"), ("down", "3, 0"), ("all", "0, 0"), ("any", "i / 64 % 2 * 3, i / 128 * 5")):
        row("8x8", "slice_region_" + name, "f 0", rw("float", 42), "t.read(to + uint2(here))",
            mine + "mine->b = x; t.write(y, to + uint2(here)); threadgroup_barrier(mem_flags::mem_threadgroup_imageblock | mem_flags::mem_texture); "
            "if (at == 0) { t.write(block.slice(mine->b, ushort2(%s)), to); } " % region + seen)
    # into a layer, a level and one of several textures, two members one after the other
    row("8x8", "slice_layer", "f 0", rw("float", 47, "2d_array"), "t.read(uint2(here), i / 64)", mine + "mine->b = x; " + late + "if (at == 0) { t.write(block.slice(mine->b), uint2(0), i / 64); } " + seen)
    row("8x8", "slice_level", "f 0", rw("float", 48), "t.read(to + uint2(here), 1)",
        mine + "mine->b = x; " + late + "if (at == 0) { t.write(block.slice(mine->b), to, 1); } " + seen)
    row("8x8", "slice_two", "f 0", "array<texture2d<float, access::read_write>, 2> t [[texture(50)]]", "t[0].read(to + uint2(here)) + t[1].read(to + uint2(here)) * 2",
        mine + "mine->b = x; mine->a = half4(u); " + late + "if (at == 0) { t[i / 64 % 2].write(block.slice(mine->b), to); } if (at == 5) { t[1 - i / 64 % 2].write(block.slice(block.data(ushort2(0))->b), to); } " + seen)
    # into one that is chosen out of the function's own memory, of integers with a sign, beside a texture of others
    for name, kind, put, struct in (("int4", "int", "s = int4(q)", "Blocked"), ("short4", "short", "n = short4(q)", "BlockedSigned")):
        row("8x8", "slice_chosen_" + name, "i", "array<texture2d<%s, access::read_write>, 2> t [[texture(45)]], texture2d<uint, access::read_write> beside [[texture(44)]]" % kind,
            "uint4(int4(t[0].read(to + uint2(here)))) + uint4(int4(t[1].read(to + uint2(here)))) * 2",
            mine.replace("Blocked", struct) + "mine->%s; " % put + late + "if (at == 1) { beside.write(uint4(9), to); } if (at == 0) { array<texture2d<%s, access::read_write>, 2> own = t; "
            "own[m[i / 64].x & 1].write(block.slice(mine->%s), to); } " % (kind, put[0]) + seen, struct)
    row("8x8", "slice_unset", "f 0", "texture2d<float, access::write> t [[texture(100)]]", "block.data(ushort2(here.y, here.x))->b",
        mine + "mine->b = x; " + late + "if (at == 0 && !is_null_texture(t)) { t.write(block.slice(mine->b), to); } " + late)
    # Pixels as a format has them, of formats that a function cannot read again from the texture that it writes: here they go into one of floats, which Metal
    # leaves undefined, so this Mac's GPU is asked for the member alone
    unorm, snorm = "(float4(p %% %du) / %d)", "((float4(p %% %du) - %d) / %d)"
    for name, kind, number, far in [("rgba8s", "half4", snorm % (255, 127, 127), "2e-3"), ("srgba8", "half4", unorm % (256, 255), "1e-2"), ("rgb10", "half4", unorm % (1024, 1023), "1e-3"),
                                    ("rg11", "half3", "u", "2e-3"), ("rgb9", "half3", "u", "2e-3"), ("r8", "half", unorm % (256, 255), "2e-3"), ("r8s", "half", snorm % (255, 127, 127), "2e-3"),
                                    ("r16", "float", unorm % (65536, 65535), "1e-5"), ("r16s", "float", snorm % (65535, 32767, 32767), "2e-5"), ("rg8", "half2", unorm % (256, 255), "2e-3"),
                                    ("rg8s", "half2", snorm % (255, 127, 127), "2e-3"), ("rg16", "float2", unorm % (65536, 65535), "1e-5"), ("rg16s", "float2", snorm % (65535, 32767, 32767), "2e-5"),
                                    ("rgba16", "float4", unorm % (65536, 65535), "1e-5"), ("rgba16s", "float4", snorm % (65535, 32767, 32767), "2e-5")]:
        count = int(kind[-1]) if kind[-1].isdigit() else 1
        mask = "float4(%s)" % ", ".join("1" if c < count else "0" for c in range(4))
        plain = "float4(float%s(%s(block.data(here)->%s))%s)" % (count if count > 1 else "", kind, name, ", 0" * (4 - count))
        row("8x8", "pixels_" + name, "f " + far, "texture2d<%s, access::read_write> t [[texture(42)]]" % ("half" if kind[0] == "h" else "float"),
            "float4(sliced(block, t, block.data(ushort2(0))->%s, to, here, at)) * %s" % (name, mask), "block.data(here)->%s = %s(%s.%s); " % (name, kind, number, "xyzw"[:count]), "BlockedPacked", by_hand=plain)


blocks()


def choices():
    """More ways for a texture, a sampler or a pointer into memory of the function's own and out of it: found there after a choice, of
    several kinds in one function, at a level, copied with its structure"""
    def row(name, far, arguments, what, before=""):
        TEXTURES.append(("tx_" + name, far, arguments, before, "as_type<uint4>(%s)" % what if far != "i" else what))
    at = "uint2(k.x % 16, k.y % 24)"
    four, whole = "array<texture2d<float>, 4> t [[texture(19)]]", "array<texture2d<uint>, 2> t [[texture(27)]]"
    # one that the function comes to only after the first of two choices, in a loop
    row("args_late", "f 2e-3", "device const Arguments &e [[buffer(8)]], constant Arguments &h [[buffer(9)]], texture2d<float> f0 [[texture(22)]]", "sum",
        "texture2d<float> own[2] = { f0, f0 }; float4 sum = 0; for (uint j = 0; j < 3; j++) { sum += own[(p.x >> j) & 1].read(" + at + "); words[i] = j; "
        "own[(p.y >> j) & 1] = e.t; sum += own[(p.z >> j) & 1].read(k.zw % 16) * 2; } ")
    row("many_late", "f 1e-2", "texture2d<float> t [[texture(2)]], sampler s0 [[sampler(0)]]", "sum",
        "constexpr sampler sl(filter::linear, address::clamp_to_edge); sampler own[2] = { s0, s0 }; float4 sum = 0; for (uint j = 0; j < 3; j++) { "
        "sum += t.sample(own[(p.x >> j) & 1], u.xy * 2, level(0)); own[(p.y >> j) & 1] = sl; sum += t.sample(own[(p.z >> j) & 1], u.zw * 2, level(0)) * 2; } ")
    # sizes and reads of textures of whole numbers and of written ones, beside others of floats
    own = "texture2d<uint> own[3] = { t[0], t[1], t[0] }; if ((p.y & 1) != 0) own[p.z % 3] = t[1]; "
    row("many_sizes_own", "i", whole + ", texture2d<float> f0 [[texture(2)]]",
        "uint4(own[p.x % 3].get_width(), own[p.x % 3].get_num_mip_levels(), is_null_texture(own[p.w % 3]), uint(f0.read(uint2(0)).x * 255))", own)
    row("many_whole_own", "i", whole + ", texture2d<float> f0 [[texture(2)]]", "own[p.x % 3].read(" + at + ") + uint(f0.read(uint2(0)).x * 255)", own)
    row("line_own", "i", "array<texture2d<uint, access::read_write>, 2> t [[texture(53)]], texture2d<uint> f0 [[texture(27)]]",
        "own[p.x % 3].read(uint2(i % 16, i / 16)) + own[p.x % 3].get_width() * 1000 + f0.read(uint2(0)).x",
        "texture2d<uint, access::read_write> own[3] = { t[0], t[1], t[0] }; if ((p.y & 1) != 0) own[p.z % 3] = t[1]; own[p.x % 3].write(q, uint2(i % 16, i / 16)); own[p.x % 3].fence(); ")
    # levels of written textures out of memory of the function's own: known now, chosen by the thread, and those of a read
    levels = "array<texture2d<uint, access::read_write>, 2> t [[texture(55)]], texture2d<uint> f0 [[texture(27)]]"
    row("line_level", "i", levels, "t[0].read(at0, 1) + t[1].read(at0, 1) * 7 + t[0].read(at0) * 5 + t[1].read(at0) * 11 + f0.read(uint2(0)).x",
        "texture2d<uint, access::read_write> own[3] = { t[0], t[1], t[0] }; if ((p.y & 1) != 0) own[p.z % 3] = t[1]; const uint2 at0 = uint2(i % 16, i / 16); "
        "own[p.x % 3].write(q, at0, 1); threadgroup_barrier(mem_flags::mem_texture); ")
    row("line_levels", "i", levels, "own[p.x % 3].read(at0, w) + t[0].read(at0, 2) * 3 + t[1].read(at0, 1) * 7 + t[0].read(at0) * 5 + t[1].read(at0, 2) * 11",
        "texture2d<uint, access::read_write> own[3] = { t[0], t[1], t[0] }; if ((p.y & 1) != 0) own[p.z % 3] = t[1]; const uint2 at0 = uint2(i % 16, i / 16) / 2; const uint w = 1 + (i / 64 & 1); "
        "if (i % 2 == 0 && i / 16 % 2 == 0) own[p.x % 3].write(q, at0, w); threadgroup_barrier(mem_flags::mem_texture); ")
    # in structures, which are copied as numbers, and changed and chosen in functions of their own
    row("many_struct", "f 8e-4", four + ", array<sampler, 3> s [[sampler(0)]]", "lookAt(w, u.xy) + lookAt(w2, u.zw)",
        "Look w = { t[p.x % 4], s[p.y % 3], x }; Look w2 = (p.z & 1) != 0 ? w : Look{ t[1], s[2], y }; changeLook(w, p.w, t[0]); ")
    row("many_called", "f 6e-4", four, "pickOne(p.x % 4, t[0], t[1], t[2], t[3]).read(" + at + ")")
    # threadgroup memory: its first place is not nothing
    row("many_shared", "i", four, "uint4(own[p.x % 2] == nullptr, own[p.x % 2] != &tg1[0], own[p.z % 2] != nullptr ? *own[p.z % 2] : 5, own[0] == &tg0[0])",
        "threadgroup uint tg0[4]; threadgroup uint tg1[4]; tg0[i % 4] = 3; tg1[i % 4] = 4; threadgroup_barrier(mem_flags::mem_threadgroup); "
        "threadgroup uint *own[2] = { &tg0[0], &tg1[0] }; if ((p.w & 1) != 0) own[p.y % 2] = &tg1[0]; ")
    # backwards through an argument buffer's structures
    row("args_back", "f 6e-4", "constant Arguments &e [[buffer(8)]], constant Arguments &h [[buffer(9)]]",
        "h.parts[2 - p.x % 3].t.read(" + at + ") + (&e.parts[2])[-int(p.y % 3)].t.read(k.zw % 16)")
    # beyond the edges: nothing is there, and nothing is written over
    row("line_beyond", "i", "texture_buffer<uint, access::read_write> t [[texture(46)]]", "t.read(i) + t.read(256 + p.x % 1000)",
        "t.write(p, i); t.write(uint4(9), 256 + i * 3); threadgroup_barrier(mem_flags::mem_texture); ")
    row("line_beyond_read", "i", "texture_buffer<uint> t [[texture(45)]]", "t.read(40000 + i) + t.read(40000 + p.x % 100000) + t.read(k.x % 40000) * 256")
    row("line_beyond_2d", "i", "texture2d<uint, access::read_write> t [[texture(48)]]", "t.read(uint2(i % 16, i / 16)) + t.read(uint2(16 + p.x % 60, i / 16)) + t.read(uint2(i % 16, 16 + p.y % 90))",
        "t.write(p, uint2(i % 16, i / 16)); t.write(uint4(9), uint2(16 + i % 40, i / 16)); t.write(uint4(9), uint2(i % 16, 16 + i / 3)); threadgroup_barrier(mem_flags::mem_texture); ")


choices()


def kept():
    """What memory of the function's own has for a load, when a branch, a loop or a chosen place stood between: textures, samplers, pointers"""
    def row(name, far, arguments, what, before=""):
        TEXTURES.append((("tx_args_kept_" if name == "ids" else "tx_kept_") + name, far, arguments, before, "as_type<uint4>(%s)" % what if far != "i" else what))
    at = "uint2(k.x % 16, k.y % 24)"
    four = "array<texture2d<float>, 4> t [[texture(19)]]"
    # nulls that a loop put there, and one that a branch put over them
    row("null", "f 6e-4", four, "readOrNone(own + 2, k) + readOrNone(own + p.x % 4, k) * 2", "texture2d<float> own[4]; if ((p.y & 1) != 0) own[2] = t[1]; ")
    row("null_swapped", "f 6e-4", four, "readOrNone(own, k) + readOrNone(own + 1, k) * 2 + readOrNone(own + 2, k) * 4",
        "texture2d<float> own[3]; if ((p.y & 1) != 0) own[1] = t[1]; swapTextures(own[2], own[1]); ")
    # a chosen place, and then a known one in a branch
    row("chosen_branch", "f 1e-6", four, "firstOf(own + 2) + own[p.z % 4][1]", "device const float4 *own[4] = { a, b, c, a + 1 }; own[p.x & 3] = b + (p.w & 7); if ((p.y & 1) != 0) own[2] = c + 3; ")
    # in loops: what the first turn put there, what each turn changes, and copies
    row("loop_first", "f 2e-3", four, "sum", "device const float4 *own[3] = { a, b, c }; float4 sum = 0; for (uint j = 0; j < 8; j++) { device const float4 *w = a + (p.y % 200 + j * 3); "
        "if (j == 0) own[2] = w; sum += *w + firstOf(own + 2) * 2 + own[p.x % 3][0]; } ")
    row("loop_swapped", "f 2e-3", four, "sum", "texture2d<float> own[2] = { t[0], t[2] }; float4 sum = 0; for (uint j = 0; j < 4; j++) { if (((p.x >> j) & 1) != 0) swapTextures(own[0], own[1]); "
        "sum += readOrNone(own, k) * float(j + 1); } ")
    row("loop_pointers", "f 2e-3", four, "sum", "device const float4 *own[2] = { a, b }; float4 sum = 0; for (uint j = 0; j < 4; j++) { if (((p.x >> j) & 1) != 0) swapPointers(own[0], own[1]); "
        "sum += firstOf(own) * float(j + 1); } ")
    row("loop_copied", "f 2e-3", four, "sum", "texture2d<float> own[3] = { t[0], t[1], t[2] }; float4 sum = 0; for (uint j = 0; j < 3; j++) { sum += own[p.x % 3].read(" + at + "); "
        "own[(p.y + j) % 3] = own[2]; } ")
    row("loop_samplers", "f 2e-3", "texture2d<float> t [[texture(2)]], array<sampler, 3> s [[sampler(0)]]", "sum",
        "sampler own[3] = { s[0], s[1], s[2] }; float4 sum = 0; for (uint j = 0; j < 3; j++) { sum += t.sample(own[p.x % 3], u.xy * 2, level(1)); own[(p.y + j) % 3] = own[2]; } ")
    # one step back, in a function of its own
    row("back", "f 1e-6", four, "own[2][3] + own[p.x & 3][3]", "device const float4 *own[4] = { a, a, a + 1, a }; putBefore(&own[3], b + (p.y & 7)); ")
    # numbers out of buffers in a union, whose type does not say that it holds no texture, beside textures (RealityKit's lit material)
    row("union", "f 6e-4", four, "rowOf(w, q.x) + readOrNone(own + p.x % 4, k)", "ThreeRows w; w.of.by.x = x.xyz; w.of.by.y = y.xyz; w.of.by.z = z.xyz; w.rest = b[p.y & 63]; "
        "texture2d<float> own[4] = { t[0], t[1], t[2], t[3] }; if ((p.w & 1) != 0) swapTextures(own[0], own[2]); ")
    # numbers made of pointers into two variables, and of the same
    row("numbers", "i", four, "uint4(min(one, other) == max(one, other), one == 0, (one ^ other) == 0, uint(one & 3) + uint(next - one)) + (few[p.z & 3] ^ more[p.w & 3])",
        "uint few[4] = { p.x, p.y, p.z, p.w }, more[4] = { q.x, q.y, q.z, q.w }; const ulong one = ulong(few + (p.x & 3)), next = ulong(few + (p.x & 3) + 1), other = ulong(more + (p.y & 3)); ")
    # ids of textures from one argument buffer, by structures, to where they are used
    row("ids", "f 6e-4", "constant Arguments &e [[buffer(8)]], constant Arguments &h [[buffer(9)]]", "readOrNone(own, k) + readOrNone(own + p.x % 3, k) * 2",
        "texture2d<float> own[3] = { e.t, h.many[1], e.many[2] }; if ((p.y & 1) != 0) own[0] = h.many[p.z % 4]; if ((p.w & 1) != 0) swapTextures(own[0], own[2]); ")


kept()


# SIMD groups and quad groups. This Mac's have 32 threads and V3D's 16, so each kernel works out itself what must come, from the buffers
# that all threads read, and writes 1, 0, 0, 0 where it did: name, the kernel's further arguments, what comes before, what is written.
# (Apple's compiler moves simd_is_first() out of a branch, so that this Mac has another first thread there.)
GROUPED = [
    # by one pointer from a table of the module's own or from a buffer
    ("constant_or_table", "uint lane [[thread_index_in_threadgroup]]", "constant uint *w = (m[i].x & 1) ? kWide : (constant uint *)o; constant uint *v = (m[i].y & 1) ? w + 4 : kWide + 1000;",
     "uint4(w[n[i].x % 1000], v[n[i].y % 1000], w[3], lane & 0)"),]


def groups():
    arguments = "ushort lane [[thread_index_in_simdgroup]], ushort width [[threads_per_simdgroup]]"
    # of thread j: (type, its value, the value for a product, one of its numbers as 32 bits)
    values = {"float": ("trunc(a[%s].x * 4)", "float((m[%s].x & 1) != 0 ? -1 : 1)", "as_type<uint>(%s)"),
              "float3": ("trunc(a[%s].xyz * 4)", "float3(select(float3(1), float3(2, -1, .5f), (m[%s].xyz & 1) != 0))", "as_type<uint>(%s.y)"),
              "half2": ("half2(trunc(b[%s].xy * 2))", "half2(select(float2(1), float2(-1), (m[%s].xy & 1) != 0))", "as_type<uint>(float(%s.y))"),
              "half": ("half(trunc(b[%s].x * 2))", "half((m[%s].x & 1) != 0 ? -1 : 1)", "as_type<uint>(float(%s))"),
              "int": ("int(m[%s].x)", None, "uint(%s)"), "uint": ("m[%s].x", None, "%s"), "uint4": ("m[%s]", None, "%s.z"), "int2": ("int2(m[%s].xy)", None, "uint(%s.y)"),
              "short": ("short(m[%s].x)", None, "uint(ushort(%s))"), "ushort3": ("ushort3(m[%s].xyz)", None, "uint(%s.z)"),
              "char3": ("char3(m[%s].xyz)", None, "uint(uchar(%s.z))"), "uchar": ("uchar(m[%s].y)", None, "uint(%s)")}
    # which threads take the way with the call in it
    ways = {"": "true", "_if": "((n[%s].w & 1) != 0)", "_few": "(n[%s].z % 7 == 0)"}
    wrong = "(good ? uint4(1, 0, 0, 0) : uint4(0, lane, %s, %s))"

    def on(way, j):
        return ways[way].replace("%s", j)

    for group, first, size, place in (("simd", "(i - lane)", "width", "lane"), ("quad", "(i - lane % 4)", "4", "(lane % 4)")):
        def row(name, before, what, more=""):
            GROUPED.append((group + "_" + name, arguments + more, "const uint s = %s; const uint w = %s; const uint me = %s; (void)s; (void)w; (void)me; " % (first, size, place) + before, what))

        operations = (("sum", "want + %s", "0"), ("product", "want * %s", "1"), ("min", "min(want, %s)", None), ("max", "max(want, %s)", None),
                      ("and", "want & %s", None), ("or", "want | %s", None), ("xor", "want ^ %s", "0"),
                      ("prefix_inclusive_sum", "want + %s", "0"), ("prefix_exclusive_sum", "want + %s", "0"),
                      ("prefix_inclusive_product", "want * %s", "1"), ("prefix_exclusive_product", "want * %s", "1"))
        for operation, step, start in operations:
            for t, (value, factor, bits) in values.items():
                floats = t.startswith(("float", "half"))
                if floats and operation in ("and", "or", "xor"):
                    continue
                if t not in ("float", "int", "uint4", "char3", "half2") and operation not in ("sum", "min", "prefix_exclusive_sum"):
                    continue
                for way in ways:
                    if way != "" and t != ("char3" if way == "_if" else "float") and (operation != "sum" or t not in ("half2", "uint4")):
                        continue
                    v = factor if "product" in operation and factor is not None else value
                    v = v if "product" not in operation or factor is not None else v.replace("m[%s]", "(m[%s] | 1)")
                    which = " && j <= i" if "inclusive" in operation else " && j < i" if "exclusive" in operation else ""
                    begin = "%s(%s)" % (t, start) if start is not None else v % "i"
                    # (a sum of a type of 8 or 16 bits is one of 32 in the language: cut again)
                    before = "%s got = %s(0), want = got; if (%s) { got = %s_%s(%s); want = %s; for (uint j = s; j < s + w; j++) if (%s%s) want = %s(%s); } bool good = all(got == want);" % (
                        t, t, on(way, "i"), group, operation, v % "i", begin, on(way, "j"), which, t, step % (v % "j"))
                    row("%s_%s%s" % (operation, t, way), before, wrong % (bits % "got", bits % "want"))
        # a loop that each thread leaves at a time of its own
        for t in ("float", "uint"):
            value, _, bits = values[t]
            row("sum_loop_" + t, "%s got = 0, want = 0; for (uint k = 0; k < n[i].y %% 5; k++) { got += %s_sum(%s); for (uint j = s; j < s + w; j++) if (n[j].y %% 5 > k) want += %s; } bool good = got == want;"
                % (t, group, value % "i", value % "j"), wrong % (bits % "got", bits % "want"))
            # after the loop all are together again
            row("sum_after_" + t, "%s got = 0, want = 0; float o_ = 0; for (uint k = 0; k < n[i].y %% 50; k++) { if (a[(i + k) %% 256].y > 9) break; o_ += a[k].x; } got = %s_sum(%s); for (uint j = s; j < s + w; j++) want += %s; bool good = got == want && o_ < 1e9f;"
                % (t, group, value % "i", value % "j"), wrong % (bits % "got", bits % "want"))
        # one thread's value for others
        for t, (value, factor, bits) in values.items():
            def pair(name, call, want, when="true", way=""):
                before = "%s got = %s(0), want = got; if (%s && %s) { got = %s_%s; want = %s; } bool good = all(got == want);" % (
                    t, t, on(way, "i"), "true", group, call % (value % "i"), want)
                if when != "true":      # the others get what the language leaves open
                    before = "%s got = %s_%s, want = got; if (%s) want = %s; bool good = all(got == want);" % (t, group, call % (value % "i"), when, want)
                row("%s_%s%s" % (name, t, way), before, wrong % (bits % "got", bits % "want"))

            pair("broadcast", "broadcast(%s, 3)", value % "(s + 3)")
            pair("shuffle", "shuffle(%s, ushort((me * 3 + 1) %% w))".replace("%%", "%%"), value % "(s + (me * 3 + 1) % w)")
            pair("shuffle_up", "shuffle_up(%s, 3)", value % "(i - 3)", "me >= 3")
            pair("shuffle_down", "shuffle_down(%s, 1)", value % "(i + 1)", "me + 1 < w")
            if t in ("float", "half2", "uint4", "char3"):
                pair("broadcast_any", "broadcast(%s, ushort(n[300 % 256].x % w))".replace("%", "%%").replace("%%s", "%s"), value % "(s + n[300 % 256].x % w)")
                pair("broadcast_first", "broadcast_first(%s)", value % "s")
                pair("shuffle_xor", "shuffle_xor(%s, 3)", value % "(s + (me ^ 3))")
                pair("rotate_up", "shuffle_rotate_up(%s, 3)", value % "(s + (me + w - 3) % w)")
                pair("rotate_down", "shuffle_rotate_down(%s, 1)", value % "(s + (me + 1) % w)")
                row("broadcast_first_if_" + t, "%s got = %s(0), want = got; if (%s) { got = %s_broadcast_first(%s); uint j = s; while (!(%s | (j == i))) j++; want = %s; } bool good = all(got == want);"
                    % (t, t, on("_if", "i"), group, value % "i", on("_if", "j"), value % "j"), wrong % (bits % "got", bits % "want"))
                if t == "half2":        # this Mac's compiler for its GPU ends on it with a second value to fill in
                    continue
                other = value.replace("a[", "c[").replace("b[", "c[").replace("m[", "o[")
                pair("fill_up", "shuffle_and_fill_up(%s, OTHER, 3)".replace("OTHER", (other % "i").replace("%", "%%")), "me >= 3 ? %s : %s" % (value % "(i - 3)", other % "(i + w - 3)"))
                pair("fill_down", "shuffle_and_fill_down(%s, OTHER, 1)".replace("OTHER", (other % "i").replace("%", "%%")), "me + 1 < w ? %s : %s" % (value % "(i + 1)", other % "(i + 1 - w)"))
                part = "8" if group == "simd" else "2"
                pair("fill_up_part", ("shuffle_and_fill_up(%s, OTHER, 1, " + part + ")").replace("OTHER", (other % "i").replace("%", "%%")),
                     "me %% %s >= 1 ? %s : %s" % (part, value % "(i - 1)", other % ("(i + %s - 1)" % part)))
                pair("fill_down_part", ("shuffle_and_fill_down(%s, OTHER, 1, " + part + ")").replace("OTHER", (other % "i").replace("%", "%%")),
                     "me %% %s + 1 < %s ? %s : %s" % (part, part, value % "(i + 1)", other % ("(i + 1 - %s)" % part)))
        # votes
        vote = "simd_vote::vote_t" if group == "simd" else "quad_vote::vote_t"
        for way in ways:
            for name, call, want in (("active", "uint(ulong(%s(%s_active_threads_mask())))" % (vote, group), "true"),
                                     ("ballot", "uint(ulong(%s(%s_ballot((m[i].x & 1) != 0))))" % (vote, group), "(m[j].x & 1) != 0")):
                row(name + way, "uint got = 0, want = 0; if (%s) { got = %s; for (uint j = s; j < s + w; j++) if (%s && (%s)) want |= 1u << (j - s); } bool good = got == want;"
                    % (on(way, "i"), call, on(way, "j"), want), wrong % ("got", "want"))
            row("all_any" + way, "uint got = 0, want = 0; if (%s) { got = uint(%s_all((m[i].x & 1) != 0)) | uint(%s_any((m[i].x & 1) != 0)) << 1 | uint(%s_all(m[s].y == m[i - me].y)) << 2 | uint(%s_any(m[i].y != m[i].y)) << 3; want = 5; "
                "for (uint j = s; j < s + w; j++) if (%s) want = (m[j].x & 1) != 0 ? want | 2 : want & ~1u; } bool good = got == want;" % (on(way, "i"), group, group, group, group, on(way, "j")), wrong % ("got", "want"))
            row("is_first" + way, "uint got = 0, want = 0; if (%s) { got = uint(%s_is_first()); uint j = s; while (!(%s | (j == i))) j++; want = uint(i == j); } bool good = got == want;" % (on(way, "i"), group, on(way, "j")),
                wrong % ("got", "want"))
            row("vote" + way, "uint got = 0, want = 0; if (%s) { %s_vote v = %s_ballot((m[i].x & 3) != 0), all = %s_ballot(true), none = %s_ballot(false); got = uint(v.all()) | uint(v.any()) << 1 | uint(all.all()) << 2 | uint(all.any()) << 3 | uint(none.all()) << 4 | uint(none.any()) << 5; "
                "want = 13; for (uint j = s; j < s + w; j++) { const bool there = %s; if (there && (m[j].x & 3) != 0) want |= 2; else want &= ~1u; if (!there) want &= ~4u; } } bool good = got == want;" % (on(way, "i"), group, group, group, group, on(way, "j")),
                wrong % ("got", "want"))
    more = ", ushort group [[simdgroup_index_in_threadgroup]], ushort groups [[simdgroups_per_threadgroup]], ushort squares [[quadgroups_per_threadgroup]], ushort square [[quadgroup_index_in_threadgroup]], " \
           "ushort corner [[thread_index_in_quadgroup]], uint index [[thread_index_in_threadgroup]]"
    row = lambda name, what, before="", more="": GROUPED.append(("groups_" + name, arguments + more, before, what))
    row("places", "uint4(index == group * uint(width) + lane && groups == 64 / width, index == square * 4u + corner && corner == lane % 4 && squares == 16, i % 64 == index, simd_sum(1u) == width && quad_sum(1u) == 4)", "", more)
    row("dispatch", "uint4(sizes, groups * width, squares, more)", "", ", ushort sizes [[dispatch_threads_per_threadgroup]], ushort groups [[dispatch_simdgroups_per_threadgroup]], ushort squares [[dispatch_quadgroups_per_threadgroup]], ushort more [[threads_per_threadgroup]]")
    row("uniform", "uint4(m[k], 0, 0, 0)".replace("m[k]", "m[k].x"), "uniform<uint> k = make_uniform(n[7].x % 256);")
    row("helpers", "uint4(simd_is_helper_thread(), quad_is_helper_thread(), 1, 2)")
    # what one thread of a SIMD group writes the others see after its barrier, though only one of the SIMD groups comes to one
    row("barrier", "good ? uint4(1, 0, 0, 0) : uint4(0, i, got, 0)",
        "threadgroup uint own[64]; bool good = true; uint got = 0; const uint at = i % 64; own[at] = m[i].x; words[i] = m[i].y; if (group == 1) { simdgroup_barrier(mem_flags::mem_threadgroup | mem_flags::mem_device); "
        "got = own[at ^ 5]; good = got == m[i ^ 5].x && words[i ^ 5] == m[i ^ 5].y; } threadgroup_barrier(mem_flags::mem_threadgroup); good = good && own[63 - at] == m[(i & ~63u) + 63 - at].x;",
        ", ushort group [[simdgroup_index_in_threadgroup]]")
    # a place in a buffer that is a number of 64 bits from either of two branches, in one of them of a vote
    row("votes_place", "good ? uint4(1, 0, 0, 0) : uint4(0, got, want, 0)", "const uint first = n[i & 255].w; uint at = i, other = m[i].y, same = 0; if ((first & 1) != 0) other = uint(ulong(simd_vote::vote_t(simd_active_threads_mask()))); "
        "else at = uint(ulong(simd_vote::vote_t(simd_active_threads_mask()))); const uint got = n[at & 255].x + other; for (uint j = i - lane; j < i - lane + width; j++) same |= uint((n[j].w & 1) == (n[i].w & 1)) << (j - (i - lane)); "
        "const uint want = (first & 1) != 0 ? n[i].x + same : n[same & 255].x + m[i].y; const bool good = got == want;")
    # A place in a constant buffer that is one for all threads that run, while the group's first thread does not: found by the group, or
    # read from memory. (These have m, n and o as constant buffers.)
    first = "uint j = i - lane; while ((n[j].w & 1) == 0) j++; "
    for name, place, want in (("first", "simd_broadcast_first(m[i].x) & 255", first + "want = o[m[j].x & 255].y;"),
                              ("ballot", "uint(ulong(simd_vote::vote_t(simd_ballot((m[i].x & 1) != 0)))) & 255", "uint bits = 0; for (uint j = i - lane; j < i - lane + width; j++) bits |= uint((n[j].w & 1) != 0 && (m[j].x & 1) != 0) << (j - (i - lane)); want = o[bits & 255].y;"),
                              ("sum", "simd_sum(m[i].x & 255) & 255", "uint sum = 0; for (uint j = i - lane; j < i - lane + width; j++) sum += (n[j].w & 1) != 0 ? m[j].x & 255 : 0; want = o[sum & 255].y;"),
                              ("shuffled", "simd_shuffle(m[i].x, ushort(ctz(uint(ulong(simd_vote::vote_t(simd_active_threads_mask())))))) & 255", first + "want = o[m[j].x & 255].y;"),
                              ("read", "as_type<uint>(a[77].w) >> 4 & 255", "for (uint j = 0; j < 256; j++) if (j == (as_type<uint>(a[77].w) >> 4 & 255)) want = o[j].y;"),
                              ("shared", "own[words[0] + 5] >> 3 & 255", "want = o[m[(i & ~63u) + 5].x >> 3 & 255].y;")):
        GROUPED.append(("constant_" + name, arguments, "threadgroup uint own[64]; own[i % 64] = m[i].x; threadgroup_barrier(mem_flags::mem_threadgroup); uint got = 0, want = 0; if ((n[i].w & 1) != 0) { got = o[" + place + "].y; " + want + " } bool good = got == want;",
                        wrong % ("got", "want")))


groups()


# Kernels that count on SIMD groups of 32 threads and do not ask how many they have, each in a way of its own. With 16 they give wrong numbers, so
# the translator refuses them (compiler/lanes32.c). A build that does not is told here how many of its numbers are wrong.
MADE_FOR_32 = []
# And kernels with the same numbers in them that are right with 16 threads: they multiply by 32, go on by 32, or have work for 16 threads alone.
# (What is asked for with simd_sum(1u) is not seen by the translator as a question.)
LIKE_FOR_32 = []


def made_for_32():
    arguments = "uint lane [[thread_index_in_simdgroup]], uint group [[simdgroup_index_in_threadgroup]]"
    shared = "threadgroup uint own[128]; "
    barrier = "threadgroup_barrier(mem_flags::mem_threadgroup | mem_flags::mem_device); "
    rows = "sum = simd_sum(sum); if (lane == 0) own[group] = sum; " + barrier
    keep = "_Pragma(\"clang loop unroll(disable)\") "      # (else the compiler writes the threads' numbers out, which are found as such)
    row = "uint4(own[i % 64 / 32], 0, 0, 0)"
    for name, before, what in (
            # a row of a matrix for each SIMD group, every 32nd column for each thread; the threads as eight times four; the same in a function
            ("columns", shared + "uint sum = 0; for (uint k = lane; k < 256; k += 32) sum += m[k].x * n[(i / 64 * 2 + group) % 256].y; " + rows, row),
            ("blocks", shared + "uint sum = 0; for (uint k = lane * 4; k < 256; k += 128) for (uint j = 0; j < 4; j++) sum += m[k + j].x * n[(i / 64 * 2 + group) % 256].y; " + rows, row),
            ("squares", shared + "uint sum = 0; for (uint k = lane / 4 * 4; k < 256; k += 32) sum += m[k + lane % 4].x * n[(i / 64 * 2 + group) % 256].y; " + rows, row),
            ("called", shared + "uint sum = columnsOf(m, lane) * n[(i / 64 * 2 + group) % 256].y; " + rows, row),
            # sums over distances from 16 on, a value of each of 32 threads, and the threads in the other order
            ("distances", "uint sum = m[i].x; " + keep + "for (ushort d = 16; d > 0; d >>= 1) sum += simd_shuffle_down(sum, d);", "uint4(simd_broadcast_first(sum), 0, 0, 0)"),
            ("each", "uint sum = 0; " + keep + "for (ushort k = 0; k < 32; k++) sum += simd_broadcast(m[i].x, k) * (k + 1);", "uint4(sum, 0, 0, 0)"),
            ("turned", "", "uint4(simd_shuffle(m[i].x, ushort(31 - lane)), 0, 0, 0)"),
            # the thread's number in its threadgroup, and which SIMD group's part of a buffer is its own
            ("place", shared + "own[group * 32 + lane] = m[i].x; " + barrier, "uint4(own[63 - i % 64], 0, 0, 0)"),
            # the last thread has the sum of all; the threads from 16 on have work of their own
            ("last", "const uint all = simd_prefix_inclusive_sum(m[i].x); if (lane == 31) words[i / 32] = all; " + barrier, "uint4(words[i / 32], 0, 0, 0)"),
            ("halves", shared + "own[i % 64] = 0; " + barrier + "if (lane < 16) own[group * 2] = simd_sum(m[i].x); else own[group * 2 + 1] = simd_sum(n[i].x); " + barrier, "uint4(own[i % 64 / 16], 0, 0, 0)")):
        MADE_FOR_32.append("for32_" + name)
        GROUPED.append(("for32_" + name, arguments, before + " (void)lane; (void)group;", what))
    # and a SIMD group's sum for the whole of a threadgroup of 32 threads (tools/functions.m takes the number from the name), then of 16
    arguments += ", uint whole [[threadgroup_position_in_grid]]"
    total = "const uint sum = simd_sum(m[i].x); if (lane == 0) words[whole] = sum; " + barrier
    MADE_FOR_32.append("for32_total_of32")
    GROUPED.append(("for32_total_of32", arguments, total + "(void)group;", "uint4(words[whole], 0, 0, 0)"))
    # the same written by the threadgroup's first thread, and by the first of the first group: one writer, whose sum is half of it all the same
    for name, first in (("first", "i % 32 == 0"), ("alone", "lane == 0 && group == 0")):
        MADE_FOR_32.append("for32_%s_of32" % name)
        GROUPED.append(("for32_%s_of32" % name, arguments, total.replace("lane == 0", first) + "(void)group;", "uint4(words[whole], 0, 0, 0)"))
    good = "(good ? uint4(1, 0, 0, 0) : uint4(0, lane, got, want))"
    # but right with one SIMD group and with several, as it asks how many there are; and where the groups' sums meet in the threadgroup's memory
    LIKE_FOR_32.append("like32_counts_of32")
    GROUPED.append(("like32_counts_of32", arguments + ", uint groups [[simdgroups_per_threadgroup]]", shared + "const uint sum = simd_sum(m[i].x); if (groups == 1) { if (lane == 0) words[whole] = sum; } "
                    "else { if (lane == 0) own[group] = sum; " + barrier + "if (i % 32 == 0) words[whole] = own[0] + own[1]; } " + barrier
                    + "const uint got = words[whole]; uint want = 0; for (uint k = 0; k < 32; k++) want += m[whole * 32 + k].x; const bool good = got == want;", good))
    width = "const uint w = simd_sum(1u), s = i - lane; "
    for name, before in (
            ("total_of16", total + "const uint got = words[whole]; uint want = 0; for (uint k = 0; k < 16; k++) want += m[whole * 16 + k].x;"),
            ("times", width + "const uint got = simd_sum(lane * 32), want = w * (w - 1) * 16;"),
            ("steps", width + "uint got = 0, want = 0; for (uint k = i & 31; k < 256; k += 32) got += m[k].x; for (uint k = 0; k < 8; k++) want += m[(i & 31) + k * 32].x; got += simd_min(i); want += s;"),
            ("eighths", width + "uint got = 0, want = 0; for (uint k = lane & 7; k < 256; k += 8) got += m[k].x; got = simd_sum(got); for (uint k = 0; k < 256; k++) want += m[k].x * (w / 8);"),
            ("sixteen", width + "const uint got = simd_sum(lane < 16 ? m[i].x : 0u); uint want = 0; for (uint k = 0; k < 16; k++) want += m[s + k].x;"),
            ("waits", shared + width + "if (lane < 16) own[group * 16 + lane] = m[i].x; " + barrier + "const uint got = own[group * 16 + (lane & 15)], want = m[s + (lane & 15)].x;"),
            ("next", width + "const uint next = simd_shuffle(m[i].x, ushort(lane + 1)), got = lane + 1 < w ? next : 0, want = lane + 1 < w ? m[i + 1].x : 0;"),
            ("distances", width + "uint got = m[i].x, want = 0; " + keep + "for (ushort d = 8; d > 0; d >>= 1) got += simd_shuffle_xor(got, d); for (uint k = 0; k < 16; k++) want += m[(i & ~15u) + k].x; (void)s; (void)w;"),
            ("place", width + "threadgroup uint2 own[64]; own[i & 63] = uint2(m[i].x, group * 32); " + barrier + "const uint got = own[63 - (i & 63)].x, want = m[(i & ~63u) + 63 - (i & 63)].x; (void)s; (void)w;")):
        LIKE_FOR_32.append("like32_" + name)
        GROUPED.append(("like32_" + name, arguments, before + " const bool good = got == want; (void)group;", good))


made_for_32()

# More threads than the GPU runs at once (compiler/fold.c): SIMD groups of 32, matrices that they hold together, and threadgroups of more than 256
# threads. The size of the threadgroups is at the end of the name. All numbers are whole ones, so that both GPUs' are the same to the bit.
def folded():
    arguments = "uint lane [[thread_index_in_simdgroup]], uint group [[simdgroup_index_in_threadgroup]], uint at [[thread_index_in_threadgroup]], uint which [[threadgroup_position_in_grid]]"
    none = "(void)lane; (void)group; (void)at; (void)which; "
    both = "threadgroup_barrier(mem_flags::mem_threadgroup | mem_flags::mem_device); "
    def row(name, before, what):
        GROUPED.append(("fold_" + name, arguments, none + before, what))
    # two matrices of small whole numbers, 8 numbers of each row, out of a buffer or the threadgroup's memory
    numbers = "threadgroup float own[256]; for (uint k = lane; k < 256; k += 32) own[k] = float(m[k].x & 15) - 7; " + both + "simdgroup_float8x8 x, y, z; "
    show = "uint4(as_type<uint2>(float2(z.thread_elements()[0], z.thread_elements()[1])), 0, 0)"
    row("matrix_load_of32", numbers + "simdgroup_load(z, own, 16, ulong2(3, 5)); ", show)
    row("matrix_turned_of32", numbers + "simdgroup_load(z, own, 16, ulong2(3, 5), true); ", show)
    row("matrix_product_of32", numbers + "simdgroup_load(x, own, 16); simdgroup_load(y, own, 16, ulong2(8, 8)); z = x * y; ", show)
    row("matrix_sum_of32", numbers + "simdgroup_load(x, own, 16); z = make_filled_simdgroup_matrix<float, 8, 8>(float(which)); for (uint k = 0; k < 4 + (m[0].y & 1); k++) { "
        "simdgroup_load(y, own, 16, ulong2(8 - k, k)); simdgroup_multiply_accumulate(z, x, y, z); } ", show)
    row("matrix_diagonal_of32", "simdgroup_float8x8 z = simdgroup_float8x8(3.0f); (void)m; ", show)
    row("matrix_elements_of64", numbers + "x.thread_elements()[0] = float(m[i].x & 7); x.thread_elements()[1] = float(m[i].y & 7); simdgroup_load(y, own, 16); z = y * x; ", show)
    row("matrix_store_of32", numbers + "simdgroup_load(x, own, 16); simdgroup_store(x, own, 16, ulong2(8, 2), true); " + both, "uint4(as_type<uint4>(float4(own[at], own[at + 32], own[at + 64], own[at + 96])))")
    row("matrix_halves_of32", "threadgroup half own[256]; for (uint k = lane; k < 256; k += 32) own[k] = half(m[k].x & 7); " + both
        + "simdgroup_half8x8 x; simdgroup_float8x8 y, z; simdgroup_load(x, own, 16); y = simdgroup_float8x8(2.0f); simdgroup_multiply(z, y, x); ", show)
    # what a SIMD group does together where some of its threads are not there, and where they leave a loop one after the other
    keep = "_Pragma(\"clang loop unroll(disable)\") "
    row("some_of64", "uint got = 7; if ((m[i].x & 3) != 0) { got = simd_sum(m[i].y); if ((m[i].z & 1) != 0) got += simd_max(n[i].x) ^ uint(ulong(simd_vote::vote_t(simd_active_threads_mask()))); else words[i] = got; } ",
        "uint4(got, simd_prefix_exclusive_sum(m[i].x), simd_prefix_inclusive_sum(m[i].y), 0)")
    row("rounds_of64", "uint got = 0, k = 0; const uint most = m[i].x & 7; " + keep + "while (true) { got = got * 3 + simd_sum(got + k + lane); if (k >= most) break; k++; if ((n[i].x + k) % 5 == 0) continue; got ^= simd_sum(m[i].y); "
        "words[i] = got; } ", "uint4(got, k, words[i], simd_sum(k))")
    row("loop_of32", "uint got = m[i].x, k = 0; " + keep + "while (true) { got = got * 5 + n[(k * 7) & 255].x; k++; if ((got & 15) < k) break; } ", "uint4(got, k, simd_sum(got), 0)")
    row("nested_of64", "uint got = 0; " + keep + "for (uint j = 0; j < (m[i].x & 3); j++) { " + keep + "for (uint k = 0; k < (n[i].y & 3) + j; k++) { if (simd_any(((m[i].z >> k) & 3) == 3)) got += simd_sum(1u); else break; } got = got * 5 + 1; } ",
        "uint4(got, simd_min(got), 0, 0)")
    row("others_of32", "", "uint4(simd_shuffle_xor(m[i].x, 16), simd_shuffle(m[i].y, ushort(m[i].z & 31)), simd_broadcast(m[i].w, 21), simd_shuffle_rotate_down(m[i].x, 11))")
    row("first_of32", "uint got = 0; if (lane > 18 && (m[i].x & 1) != 0) got = simd_broadcast_first(m[i].y); ", "uint4(got, simd_product(m[i].x | 1), simd_xor(m[i].y), simd_shuffle_down(m[i].z, 1) * uint(lane < 31))")
    row("own_memory_of32", "uint own[8]; for (uint k = 0; k < 8; k++) own[k] = m[(i + k) & 255].x; own[m[i].y & 7] = simd_sum(m[i].z); ", "uint4(own[n[i].x & 7], own[0], simd_max(own[7]), 0)")
    # each thread waits for the one after it, and for the one before it: gone through one part after the other this never ends (the 300 rounds are for that)
    for name, begin, mine, then, over in ("down", 32, "lane + 1", "lane", "<= lane"), ("up", 0, "lane", "lane + 1", "> lane"):
        load = "atomic_load_explicit(&turn, memory_order_relaxed)"
        row("waits_%s_of32" % name, "threadgroup atomic_uint turn; if (lane == 0) atomic_store_explicit(&turn, %d, memory_order_relaxed); " % begin + both + "uint k = 0; " + keep
            + "for (; k < 300; k++) { if (%s == %s) atomic_store_explicit(&turn, %s, memory_order_relaxed); if (%s %s) break; } " % (load, mine, then, load, over), "uint4(k < 300, simd_sum(uint(k < 300)), 0, 0)")
    row("few_of40", "", "uint4(simd_sum(1u), group, lane, at)")
    # threadgroups of more threads than V3D has
    for size in (512, 300, 1024):
        of = "_of%d" % size
        shared = "threadgroup uint own[%d]; " % size
        row("turned" + of, shared + "own[at] = m[i & 255].x + at; " + both, "uint4(own[%d - at], own[(at * 7 + 3) %% %d], at, i)" % (size - 1, size))
        row("steps" + of, shared + "uint sum = 0; own[at] = m[i & 255].x; " + both + keep + "for (uint d = 1; d < 512; d *= 2) { sum = own[at] + own[(at + d) %% %d]; " % size + both + "own[at] = sum; " + both + "} ",
            "uint4(own[at], sum, 0, 0)")
        row("differ" + of, shared + "own[at] = at; uint got = 0; " + both + "if ((m[i & 255].x & 1) != 0) { for (uint k = 0; k < (m[i & 255].y & 15); k++) got += own[(at + k * 37) %% %d]; } else { got = n[i & 255].x; } " % size + both + "own[at] = got; " + both,
            "uint4(own[(at + 256) %% %d], got, 0, 0)" % size)
        row("simd" + of, shared + "own[at] = simd_sum(m[i & 255].x) + group; " + both, "uint4(own[%d - at], group, lane, simd_prefix_exclusive_sum(1u))" % (size - 1))
    for size in (64, 300):     # a grid that ends within a threadgroup: tools/functions.m sends 37 threads fewer
        of = "_of%d" % size
        row("cut_simd" + of, "", "uint4(simd_sum(m[i & 255].x), group, lane, simd_prefix_exclusive_sum(1u))")
        row("cut_shared" + of, "threadgroup uint own[%d]; own[at] = m[i & 255].x; " % size + both, "uint4(own[at / 2], own[at], at, i)")
    row("counted_of512", "threadgroup atomic_uint all[4]; if (at < 4) atomic_store_explicit(&all[at], 0, memory_order_relaxed); " + both
        + "atomic_fetch_add_explicit(&all[m[i & 255].x & 3], at, memory_order_relaxed); " + both, "uint4(atomic_load_explicit(&all[at & 3], memory_order_relaxed), 0, 0, 0)")
    # who only asks how many there are is told 32 as well, and its threads are not folded
    GROUPED.append(("fold_asks_of64", "uint wide [[threads_per_simdgroup]], uint at [[thread_index_in_threadgroup]]",
                    "threadgroup uint own[64]; own[at] = m[i].x; " + both, "uint4(wide, at / wide, own[at ^ (wide / 2)], own[(at + wide) % 64])"))
    GROUPED.append(("fold_plain_of512", "uint in [[thread_position_in_threadgroup]], uint size [[threads_per_threadgroup]]", "", "uint4(in, size, i, 0) + m[i & 255]"))


FOLDS = (int(os.environ.get("V3DALLOW", "1"), 0) & 1) != 0  # V3DC_FOLDS (compiler/pipeline.h), which the plug-in has on: without it there is no folding
if FOLDS:
    folded()

# Arguments that stand outside of the functions (in the language from macOS 15 on), which some kernels have beside their own and others alone; and a
# thread's places likewise. Name, how far apart, arguments, what comes before, what is computed
OUTSIDE_HEAD = """
struct Bound { uint4 k; uint few[4]; };
constant uint4 *constant gM [[buffer(3)]];
device const uint4 *constant gN [[buffer(4)]];
constant Bound *constant gBound [[buffer(5)]];
device uint4 *constant gOut [[buffer(6)]];
device atomic_uint *constant gWords [[buffer(7)]];
threadgroup uint *constant gShared [[threadgroup(0)]];
constant texture2d<float> gT [[texture(2)]];
constant depth2d<float> gD [[texture(7)]];
constant array<texture2d<float>, 3> gMany [[texture(19)]];
constant sampler gS [[sampler(0)]];
constant array<sampler, 2> gSamplers [[sampler(1)]];
thread uint3 gAt [[thread_position_in_grid]];
thread uint3 gIn [[thread_position_in_threadgroup]];
thread ushort2 gGroup [[threadgroup_position_in_grid]];
thread uint gIndex [[thread_index_in_threadgroup]];
thread uint3 gSize [[threads_per_threadgroup]];
thread uint3 gWhole [[dispatch_threads_per_threadgroup]];
thread uint3 gGroups [[threadgroups_per_grid]];
thread uint3 gGrid [[threads_per_grid]];
thread uint gLane [[thread_index_in_simdgroup]];
thread ushort gCorner [[thread_index_in_quadgroup]];
thread uint gLanes [[simdgroup_index_in_threadgroup]];
thread uint gCorners [[quadgroup_index_in_threadgroup]];
thread ushort gLaneGroups [[simdgroups_per_threadgroup]];
thread uint gCornerGroups [[quadgroups_per_threadgroup]];
thread uint gAllLaneGroups [[dispatch_simdgroups_per_threadgroup]];
thread uint gAllCornerGroups [[dispatch_quadgroups_per_threadgroup]];
thread uint gWidth [[threads_per_simdgroup]];
thread uint3 gFrom [[grid_origin]];
thread ushort3 gRegion [[grid_size]];
__attribute__((noinline)) static uint laneSum(uint k) { return simd_sum(k) * 100 + gLane; }
__attribute__((noinline)) static uint4 orEnds(uint k) { if (k % 5 == 3) __builtin_trap(); return uint4(k, k * 2, k * 3, 7); }
__attribute__((noinline)) static uint4 boundAt(uint k) { return gM[k & 255] ^ gBound[k & 63].k; }
"""
OUTSIDE = [
    ("outside_buffers", "i", "uint i [[thread_position_in_grid]]", "", "gM[i] ^ gN[gM[i].x & 255] ^ uint4(gBound[i & 63].few[gM[i].y & 3])"),
    ("outside_function", "i", "uint i [[thread_position_in_grid]]", "", "boundAt(i) + boundAt(gN[i].z)"),
    ("outside_beside", "i", "uint i [[thread_position_in_grid]], device const uint4 *m [[buffer(0)]]", "", "m[i] + gM[i]"),
    ("outside_chosen", "i", "uint i [[thread_position_in_grid]]", "device const uint4 *w = gN; constant uint4 *v = (gM[i].x & 1) ? gM : (constant uint4 *)gBound; if (gM[i].y & 1) w += 7; "
     "for (uint k = 0; k < (gM[i].z & 3); k++) v = (v == gM) ? (constant uint4 *)gBound : gM;", "w[i & 127] ^ v[i & 127]"),
    ("outside_counted", "i", "uint i [[thread_position_in_grid]]", "atomic_store_explicit(gWords + i, gM[i].x, memory_order_relaxed); const uint was = atomic_fetch_add_explicit(gWords + i, 5, memory_order_relaxed);",
     "uint4(was, atomic_load_explicit(gWords + i, memory_order_relaxed), 0, 0)"),
    ("outside_shared", "i", "uint i [[thread_position_in_grid]], uint lane [[thread_index_in_threadgroup]]", "gShared[lane] = gM[i].x; threadgroup_barrier(mem_flags::mem_threadgroup);", "uint4(gShared[(lane + 1) % 64], gShared[0], 0, 0)"),
    ("tx_outside_texture", "f 0.02", "uint i [[thread_position_in_grid]]", "", "as_type<uint4>(gT.sample(gS, float2(gM[i].xy % 64) / 64, level(0)))"),
    ("tx_outside_depth", "f 5e-4", "uint i [[thread_position_in_grid]]", "", "as_type<uint4>(float4(gD.read(gM[i].xy % 16), gT.read(gN[i].xy % 16, 0).xyz))"),
    ("tx_outside_many", "f 0.02", "uint i [[thread_position_in_grid]]", "", "as_type<uint4>(gMany[gM[i].x % 3].sample(gSamplers[gM[i].y & 1], float2(gN[i].xy % 64) / 64, level(0)) + gMany[2].read(gN[i].xy % 16))"),
    ("outside_places", "i", "", "", "uint4(gAt.x + (gAt.y << 16), gIn.x + (gIn.z << 16), gGroup.x + (gGroup.y << 16), gIndex)"),
    ("outside_sizes", "i", "", "if (gAt.x & 1)", "uint4(gSize.x + (gSize.y << 16), gWhole.x + (gWhole.z << 16), gGroups.x + (gGroups.y << 16), gGrid.x + (gGrid.z << 16)) + gM[gAt.x]"),
    ("outside_lanes", "i", "", "", "uint4(gLane + (gCorner << 16), gLanes + (gCorners << 16), gLaneGroups + (gCornerGroups << 16), gAllLaneGroups + (gAllCornerGroups << 16)) + gWidth * 1000 + gIndex"),
    ("outside_lanes_together", "i", "", "", "uint4(simd_sum(gM[gAt.x].x & 0xffff), laneSum(gAt.x), simd_shuffle(gIndex, (gLane + 1) % gWidth), quad_max(gAt.x) + gCorner)"),
    # (this Mac's GPU never gets it)
    ("trap_ends", "i", "", "", "orEnds(gM[gAt.x].x)"),
    # (this Mac's own compiler dies of it: what tools/functions.m sets)
    ("region_outside", "i", "", "", "uint4(gFrom.x + gM[gAt.x].x, gFrom.y + gFrom.z * 256, gRegion.x + (uint(gRegion.y) << 16), gRegion.z)"),
]
BY_HAND["trap_ends"] = "gM[gAt.x].x % 5 == 3 ? gOut[gAt.x] : uint4(gM[gAt.x].x) * uint4(1, 2, 3, 0) + uint4(0, 0, 0, 7)"
BY_HAND["region_outside"] = "uint4(3 + gM[gAt.x].x, 70001 + 5 * 256, 70 + (11 << 16), 70013 & 0xffff)"


# Tables of 20,480, 19,200, 20,001, 18,002, 20,000, 22,400, 262,144 (nearly all of it zeros) and 2,048 bytes
def places_of_own():
    """Pointers that lead now to one, now to another place that is not a buffer: compiler/onememory.c"""
    def row(name, before, what="uint4(s, 0, 0, 0)", more=""):
        MEMORY.append(("ones_" + name, "i", more, before, what))
    two = "uint t[8], u[4]; for (uint k = 0; k < 8; k++) t[k] = p[k & 3] + k; for (uint k = 0; k < 4; k++) u[k] = q[k] * 3; "
    sums = " uint s = 0; for (uint k = 0; k < 8; k++) s = s * 31 + t[k]; for (uint k = 0; k < 4; k++) s = s * 31 + u[k];"
    row("chosen", two + "thread uint *w = (r.x & 1) ? t + 2 : u; w[r.y & 3] += 77; uint g = w[r.z & 3];" + sums, "uint4(s, g, 0, 0)")
    row("branch", two + "thread uint *w = u + 1; if (r.x & 1) { t[r.y & 7] = 5; w = t + (r.z & 3); } *w ^= r.w; w[2] = 9;" + sums)
    row("of_four", two + "uint v[5] = {1, 2, 3, 4, p.x}, e = q.y; thread uint *w = (r.x & 3) == 0 ? t : (r.x & 3) == 1 ? u : (r.x & 3) == 2 ? v : &e; *w += 9; "
        "thread uint *w2 = (r.y & 1) ? v + 1 : u + 1; w2[r.z & 1] = *w;" + sums, "uint4(s, v[r.w % 5], e, v[1])")
    row("swapped", two + "uint u2[8] = {}; thread uint *w = t, *v = u2; for (uint n = 0; n < (r.x & 7); n++) { for (uint k = 0; k < 8; k++) v[k] = w[(k + 1) & 7] + w[k] * n; "
        "thread uint *h = w; w = v; v = h; } uint s = 0; for (uint k = 0; k < 8; k++) s = s * 31 + w[k]; for (uint k = 0; k < 8; k++) s = s * 31 + v[k];")
    row("null", two + "thread uint *w = (r.x & 1) ? t + (r.y & 7) : nullptr; if (w) *w = 3; bool none = w == nullptr;" + sums, "uint4(s, none, 0, 0)")
    row("null_late", two + "thread uint *w = nullptr; for (uint k = 0; k < 8; k++) if ((t[k] & 3) == 1) { if (w) *w += 5; w = &t[k]; } uint g = w ? *w : 12345;" + sums, "uint4(s, g, w == nullptr, 0)")
    row("null_of_two", two + "thread uint *w = nullptr; for (uint k = 0; k < 4; k++) { if ((r.x >> k & 3) == 1) w = &t[k]; if ((r.y >> k & 3) == 1) w = &u[k]; if ((r.z >> k & 3) == 1) w = nullptr; if (w) *w += k + 1; }" + sums,
        "uint4(s, w == nullptr, 0, 0)")
    row("number", "uint t[4], u[8]; t[0] = u[0] = p.x; thread uint *w = (r.x & 1) ? t + 1 : (r.x & 2) ? u + 1 : nullptr; ulong at = (ulong)w; uint g = w ? *(w - 1) : 7;",
        "uint4(at == 0, uint(at) & 3, g, (ulong)&t[0] != (ulong)&u[0])")
    row("mixed_types", "Thing t; t.a = x; t.b[0] = y.x; t.b[1] = y.y; float4 u[2] = {y, z}; thread float4 *w = (r.x & 1) ? &t.a : u + (r.y & 1); w->yz = 2; (*w)[r.z & 3] = 5;",
        "as_type<uint4>(t.a + u[0] * 2 + u[1] * 4 + t.b[1])")
    row("small_parts", "uchar t[7]; uchar u[9]; for (uint k = 0; k < 9; k++) { if (k < 7) t[k] = uchar(p[k & 3] >> k); u[k] = uchar(q[k & 3] >> k); } thread uchar *w = (r.x & 1) ? t + (r.y & 3) : u + (r.y & 7); "
        "w[0] = 77; w[1] ^= 9; uint s = 0; for (uint k = 0; k < 9; k++) s = s * 7 + u[k] + (k < 7 ? t[k] : 0);")
    row("by_function", two + "thread uint *w = larger(t + (r.x & 7), u + (r.y & 3)); *w += 1; swapped(larger(t, u), larger(t + 1, u + 1));" + sums)
    row("holding", "device const float4 *t[2] = {a + i, b + (p.x & 255)}, *u[3] = {c, a + 1, b + 2}; thread device const float4 **w = (r.x & 1) ? t : u; float4 s = *w[r.y & 1]; w[0] = c + (r.z & 255);",
        "as_type<uint4>(s) + as_type<uint4>(*t[0]) * 5 + as_type<uint4>(*u[0]) * 3")
    row("tables", "constant float *w = (r.x & 1) ? kTable : kOther; float s = w[r.y & 7];", "uint4(as_type<uint>(s), as_type<uint>(kTable[r.z & 7]), 0, 0)")
    row("threadgroups", "threadgroup uint t[64], u[64]; t[i & 63] = p.x; u[i & 63] = q.x; threadgroup_barrier(mem_flags::mem_threadgroup); threadgroup uint *w = (r.x & 1) ? t : u + 1; uint s = w[r.y % 63]; "
        "threadgroup uint *v = t; for (uint k = 0; k < (r.z & 3); k++) v = v == t ? u : t;", "uint4(s, v[r.w & 63], v == t, 0)")
    GROUPED.append(("constant_small_table", "uint lane [[thread_index_in_simdgroup]]", "constant uint4 *w = (o[i].x & 1) ? kFours : m + (o[i].w & 127); uint4 s = w[o[i].y & 3]; (void)lane;", "s + kFours[o[i].z & 3]"))



places_of_own()


# What Metal's compiler makes of ordinary programs only now and then, or of private words of the language, as LLVM's text in a module of its own that is linked
# to the others: numbers of odd widths, and memory that the processor sees too. This Mac runs the kernel r_<name> instead, which says the same in plain Metal.
ODD_HEAD = """target datalayout = "e-p:64:64:64-i1:8:8-i8:8:8-i16:16:16-i32:32:32-i64:64:64-f32:32:32-f64:64:64-v16:16:16-v24:32:32-v32:32:32-v48:64:64-v64:64:64-v96:128:128-v128:128:128-v192:256:256-v256:256:256-v512:512:512-v1024:1024:1024-n8:16:32"
target triple = "air64_v28-apple-macosx26.0.0"
!llvm.module.flags = !{!0, !1, !2, !3, !4, !5}
!air.version = !{!6}
!air.language_version = !{!7}
!0 = !{i32 7, !"air.max_device_buffers", i32 31}
!1 = !{i32 7, !"air.max_constant_buffers", i32 31}
!2 = !{i32 7, !"air.max_threadgroup_buffers", i32 31}
!3 = !{i32 7, !"air.max_textures", i32 128}
!4 = !{i32 7, !"air.max_read_write_textures", i32 8}
!5 = !{i32 7, !"air.max_samplers", i32 16}
!6 = !{i32 2, i32 8, i32 0}
!7 = !{!"Metal", i32 4, i32 0, i32 0}
declare i32 @air.load.system_coherent.volatile.i32.p1i32(i32 addrspace(1)*)
declare void @air.store.system_coherent.volatile.i32.p1i32(i32, i32 addrspace(1)*)
define void @_Z10odd_systemPU9MTLdeviceVjj(i32 addrspace(1)* %w, i32 %v) {
  %a = call i32 @air.load.system_coherent.volatile.i32.p1i32(i32 addrspace(1)* %w)
  %b = add i32 %a, %v
  call void @air.store.system_coherent.volatile.i32.p1i32(i32 %b, i32 addrspace(1)* %w)
  ret void
}
"""
ODD = """ulong4 odd_40(ulong x, ulong y);
ulong4 odd_57(ulong x, ulong y);
ulong4 odd_100(ulong x, ulong y);
ulong4 odd_128(ulong x, ulong y);
ulong odd_way(ulong x, ulong y, uint n);
uint4 odd_pair(uint4 x, uint4 y, uint k);
ulong2 odd_pair_long(ulong2 x, ulong2 y, uint k);
void odd_memory(device uchar *to, device const uchar *from);
void odd_system(volatile device uint *w, uint v);
"""


def odd():
    """The text of the module, and the kernels that call its functions"""
    def row(name, before, by_hand, what="p", more=""):
        X = lambda text: re.sub(r"(?<![.\w])([xy])\b", lambda m: m.group(1).upper(), text)      # (x and y are taken: TAKE)
        MEMORY.append(("odd_" + name, "i", more, X(before), what))
        BY_HAND["odd_" + name] = X(by_hand)
    text = ODD_HEAD
    for n in (40, 57):
        text += """define <4 x i64> @_Z6odd_%dmm(i64 %%x, i64 %%y) {
  %%a = trunc i64 %%x to i%d
  %%b = trunc i64 %%y to i%d
  %%sum = add i%d %%a, %%b
  %%less = sub i%d %%sum, 77
  %%times = mul i%d %%less, %%b
  %%right = lshr i%d %%times, 9
  %%sign = ashr i%d %%times, 35
  %%left = shl i%d %%a, 33
  %%mixed = xor i%d %%right, %%left
  %%some = and i%d %%mixed, 987654321012
  %%all = or i%d %%some, %%sign
  %%ult = icmp ult i%d %%a, %%b
  %%slt = icmp slt i%d %%a, %%b
  %%one = select i1 %%ult, i%d %%all, i%d %%times
  %%r0 = zext i%d %%one to i64
  %%r1 = sext i%d %%times to i64
  %%t2 = zext i1 %%slt to i64
  %%narrow = trunc i%d %%sign to i32
  %%wide = zext i32 %%narrow to i64
  %%s2 = shl i64 %%wide, 1
  %%r2 = or i64 %%t2, %%s2
  %%back = zext i32 %%narrow to i%d
  %%same = icmp eq i%d %%back, %%sign
  %%r3 = zext i1 %%same to i64
  %%v0 = insertelement <4 x i64> undef, i64 %%r0, i64 0
  %%v1 = insertelement <4 x i64> %%v0, i64 %%r1, i64 1
  %%v2 = insertelement <4 x i64> %%v1, i64 %%r2, i64 2
  %%v3 = insertelement <4 x i64> %%v2, i64 %%r3, i64 3
  ret <4 x i64> %%v3
}
""" % ((n,) * 21)
        row(str(n), "ulong4 v = odd_%d(as_type<ulong>(p.xy), as_type<ulong>(q.xy)); if (r.x & 1) v = odd_%d(as_type<ulong>(p.zy), as_type<ulong>(p.zy ^ uint2(r.y & 1, 0)));" % (n, n),
            "ulong x = as_type<ulong>(p.xy), y = as_type<ulong>(q.xy); if (r.x & 1) { x = as_type<ulong>(p.zy); y = as_type<ulong>(p.zy ^ uint2(r.y & 1, 0)); } const ulong most = (1ul << %d) - 1; x &= most; y &= most; "
            "ulong times = ((x + y - 77) * y) & most; long sign = long(times << %d) >> %d; ulong high = ulong(sign >> 35) & most, all = (((times >> 9) ^ (x << 33)) & 987654321012ul & most) | high; "
            "bool less = long(x << %d) < long(y << %d); uint narrow = uint(high); ulong4 v = ulong4(x < y ? all : times, ulong(sign), ulong(less) | ulong(narrow) << 1, ulong(narrow) == high); " % (n, 64 - n, 64 - n, 64 - n, 64 - n)
            + "out[i] = uint4(as_type<uint2>(v.x) ^ as_type<uint2>(v.z), as_type<uint2>(v.y) ^ as_type<uint2>(v.w));", "uint4(as_type<uint2>(v.x) ^ as_type<uint2>(v.z), as_type<uint2>(v.y) ^ as_type<uint2>(v.w))")
    text += """define <4 x i64> @_Z7odd_100mm(i64 %x, i64 %y) {
  %a = zext i64 %x to i100
  %b = zext i64 %y to i100
  %times = mul i100 %a, %b
  %down = lshr i100 %times, 37
  %r0 = trunc i100 %down to i64
  %c = sext i64 %x to i100
  %d = sext i64 %y to i100
  %less = sub i100 %c, %d
  %neg = icmp slt i100 %less, 0
  %r1 = zext i1 %neg to i64
  %e = ashr i100 %less, 1
  %r2 = trunc i100 %e to i64
  %big = icmp ugt i100 %times, 1099511627776000000000000
  %r3 = zext i1 %big to i64
  %v0 = insertelement <4 x i64> undef, i64 %r0, i64 0
  %v1 = insertelement <4 x i64> %v0, i64 %r1, i64 1
  %v2 = insertelement <4 x i64> %v1, i64 %r2, i64 2
  %v3 = insertelement <4 x i64> %v2, i64 %r3, i64 3
  ret <4 x i64> %v3
}
define <4 x i64> @_Z7odd_128mm(i64 %x, i64 %y) {
  %a = zext i64 %x to i128
  %b = zext i64 %y to i128
  %times = mul i128 %a, %b
  %more = add i128 %times, -36893488147419103233
  %r0 = trunc i128 %more to i64
  %up = lshr i128 %more, 64
  %r1 = trunc i128 %up to i64
  %left = shl i128 %b, 47
  %l = lshr i128 %left, 64
  %r2 = trunc i128 %l to i64
  %r3 = trunc i128 %left to i64
  %v0 = insertelement <4 x i64> undef, i64 %r0, i64 0
  %v1 = insertelement <4 x i64> %v0, i64 %r1, i64 1
  %v2 = insertelement <4 x i64> %v1, i64 %r2, i64 2
  %v3 = insertelement <4 x i64> %v2, i64 %r3, i64 3
  ret <4 x i64> %v3
}
define i64 @_Z7odd_waymmj(i64 %x, i64 %y, i32 %n) {
  %a = zext i64 %x to i65
  %b = zext i64 %y to i65
  %none = icmp eq i32 %n, 0
  br i1 %none, label %end, label %loop
loop:
  %s = phi i65 [ %a, %0 ], [ %next, %loop ]
  %k = phi i32 [ 0, %0 ], [ %more, %loop ]
  %sum = add i65 %s, %b
  %next = lshr i65 %sum, 1
  %more = add i32 %k, 1
  %done = icmp eq i32 %more, %n
  br i1 %done, label %end, label %loop
end:
  %r = phi i65 [ -1, %0 ], [ %next, %loop ]
  %all = trunc i65 %r to i64
  ret i64 %all
}
define void @_Z10odd_memoryPU9MTLdevicehPU9MTLdeviceKh(i8 addrspace(1)* %to, i8 addrspace(1)* %from) {
"""
    at = 0
    for n, (bits, align) in enumerate(((24, 1), (40, 1), (48, 2), (56, 1), (24, 1), (96, 4), (96, 1), (128, 1))):
        at += -at % align
        text += "".join("""  %%%s%d = getelementptr inbounds i8, i8 addrspace(1)* %%%s, i64 %d
  %%%sp%d = bitcast i8 addrspace(1)* %%%s%d to i%d addrspace(1)*
""" % (k, n, k, at, k, n, k, n, bits) for k in ("to", "from")) + """  %%v%d = load i%d, i%d addrspace(1)* %%fromp%d, align %d
  store i%d %%v%d, i%d addrspace(1)* %%top%d, align %d
""" % (n, bits, bits, n, align, bits, n, bits, n, align)
        at += bits // 8
    text += "  ret void\n}\n"
    # vectors of 32 parts, as OpenCL's shuffle2() has them, and one made of two such: parts taken out by numbers that are known and by one that is not. The sixth part is nobody's.
    first, second = [None if j == 5 else (j * 7 + 3) % 32 for j in range(32)], [(j * 5 + 1) % 32 for j in range(32)]
    both, some, few = [j * 11 % 32 if j % 2 == 0 else 32 + j * 3 % 32 for j in range(32)], (31, 0, 17, 14), (3, 10, 28, 29)
    mask = lambda numbers: "<%d x i32> <%s>" % (len(numbers), ", ".join("i32 undef" if n is None else "i32 %d" % n for n in numbers))
    text += """define <4 x i32> @_Z8odd_pairDv4_jS_j(<4 x i32> %%x, <4 x i32> %%y, i32 %%k) {
  %%a = shufflevector <4 x i32> %%x, <4 x i32> %%y, %s
  %%h = mul <16 x i32> %%a, <%s>
  %%g = xor <16 x i32> %%a, %%h
  %%c = shufflevector <16 x i32> %%h, <16 x i32> %%g, %s
  %%d = shufflevector <16 x i32> %%g, <16 x i32> %%a, %s
  %%w = shufflevector <32 x i32> %%c, <32 x i32> %%d, %s
  %%some = shufflevector <32 x i32> %%c, <32 x i32> undef, %s
  %%few = shufflevector <32 x i32> %%w, <32 x i32> %%c, %s
  %%e = extractelement <32 x i32> %%d, i64 20
  %%n = or i32 %%k, 8
  %%m = and i32 %%n, 31
  %%f = extractelement <32 x i32> %%c, i32 %%m
  %%k5 = lshr i32 %%k, 5
  %%m5 = and i32 %%k5, 31
  %%l = extractelement <32 x i32> %%w, i32 %%m5
  %%s0 = add <4 x i32> %%some, %%few
  %%o0 = insertelement <4 x i32> undef, i32 %%e, i64 0
  %%o1 = insertelement <4 x i32> %%o0, i32 %%f, i64 1
  %%o2 = insertelement <4 x i32> %%o1, i32 %%l, i64 2
  %%o3 = insertelement <4 x i32> %%o2, i32 0, i64 3
  %%s = xor <4 x i32> %%s0, %%o3
  ret <4 x i32> %%s
}
""" % (mask([0, 1, 2, 3, 4, 5, 6, 7, 7, 6, 5, 4, 3, 2, 1, 0]), ", ".join("i32 %d" % (2 * j + 3) for j in range(16)), mask(first), mask(second), mask(both), mask(some), mask(few))
    listed = lambda numbers: "{" + ", ".join("%du" % (n or 0) for n in numbers) + "}"
    row("pair", "", "const uint fc[32] = %s, fd[32] = %s, fw[32] = %s; uint t[48], got[64], w[32]; for (uint j = 0; j < 16; j++) { const uint one = j < 8 ? j : 15 - j, v = one < 4 ? p[one & 3] : q[one & 3]; "
        "t[j] = v * (2 * j + 3); t[16 + j] = v ^ t[j]; t[32 + j] = v; } for (uint j = 0; j < 32; j++) { got[j] = t[fc[j]]; got[32 + j] = t[16 + fd[j]]; } for (uint j = 0; j < 32; j++) w[j] = got[fw[j]]; "
        % (listed(first), listed(second), listed(both))
        + "out[i] = (uint4(%s) + uint4(%s)) ^ uint4(got[52], got[(r.x | 8) & 31], w[r.x >> 5 & 31], 0);" % (", ".join("got[%d]" % n for n in some), ", ".join("w[%d]" % n for n in few)), "odd_pair(p, q, r.x)")
    # the same of 64 bits, with parts side by side that are nobody's: a choice while running goes by them, and must keep the width of the others
    text += """define <2 x i64> @_Z13odd_pair_longDv2_mS_j(<2 x i64> %%x, <2 x i64> %%y, i32 %%k) {
  %%a = shufflevector <2 x i64> %%x, <2 x i64> %%y, %s
  %%b = add <16 x i64> %%a, <%s>
  %%c = shufflevector <16 x i64> %%a, <16 x i64> %%b, %s
  %%n = and i32 %%k, 31
  %%m = or i32 %%n, 2
  %%e = extractelement <32 x i64> %%c, i32 %%m
  %%f = extractelement <32 x i64> %%c, i64 27
  %%o0 = insertelement <2 x i64> undef, i64 %%e, i64 0
  %%o1 = insertelement <2 x i64> %%o0, i64 %%f, i64 1
  ret <2 x i64> %%o1
}
""" % (mask([j % 4 for j in range(16)]), ", ".join("i64 %d" % (j * 0x700000003) for j in range(16)), mask([j if j % 4 > 1 else None for j in range(32)]))
    row("pair_long", "ulong2 x = as_type<ulong2>(p), y = as_type<ulong2>(q), v = odd_pair_long(x, y, r.x);", "ulong2 x = as_type<ulong2>(p), y = as_type<ulong2>(q); const uint one = r.x & 31 | 2; const ulong w[4] = {x.x, x.y, y.x, y.y}; "
        "ulong2 v = ulong2(w[one & 3] + (one < 16 ? 0 : (one - 16) * 0x700000003ul), y.y + 11 * 0x700000003ul); out[i] = as_type<uint4>(v);", "as_type<uint4>(v)")
    halves = "uint4(as_type<uint2>(v.x) ^ as_type<uint2>(v.z), as_type<uint2>(v.y) ^ as_type<uint2>(v.w))"
    xy = "ulong x = as_type<ulong>(p.xy), y = as_type<ulong>(q.xy); "
    row("100", xy + "ulong4 v = odd_100(x, y);", xy + "ulong low = x * y, high = mulhi(x, y) & 0xffffffffful; long2 s = long2(x, y); bool less = s.x < s.y; "
        "ulong4 v = ulong4(low >> 37 | high << 27, less, ((x - y) >> 1) | ulong(less) << 63, high > 59604ul || (high == 59604ul && low > 11894006615885479936ul)); out[i] = %s;" % halves, halves)
    row("128", xy + "ulong4 v = odd_128(x, y);", xy + "ulong low = x * y, high = mulhi(x, y), sum = low - 1; ulong4 v = ulong4(sum, high - 2 - (low == 0), y >> 17, y << 47); out[i] = %s;" % halves, halves)
    # words one after the other at a place that is known only to be a word's, up to the last ones of the buffer: V3DC_READS_ON reads them with one lookup
    for k in (2, 3, 4, 5, 6, 7, 8, 9, 12, 13, 16):
        mixed = " ^ ".join("rotate(w[%d], %du)" % (j, (j * 7 + 1) % 32) for j in range(k))
        MEMORY.append(("words_on_%d" % k, "i", "", "device const uint *w = (device const uint *)a + (i < 8 ? %du - i : p.x %% %du);" % (1024 - k, 1025 - k), "uint4(%s, w[%d], w[0], w[%d])" % (mixed, k - 1, k // 2)))
        MEMORY.append(("words_after_%d" % k, "i", "", "device const uint *w = (device const uint *)a + p.x % 900; uint s = 0; for (uint k = 0; k < (q.x & 7); k++) { s = rotate(s, 5u) + (" + mixed + "); w += 1 + (p.y & 3); }", "uint4(s, 0, 0, 1)"))
    MEMORY.append(("words_packed", "i", "", "device const packed_float3 *w = (device const packed_float3 *)((device const uint *)a + (q.y & 3)); const uint3 v = as_type<uint3>(float3(w[p.x % 340])), u = as_type<uint3>(float3(w[q.x % 340]));", "uint4(v ^ u.zxy, v.x)"))
    MEMORY.append(("words_matrix", "i", "", "struct M { packed_float3 c[3]; }; device const M *w = (device const M *)((device const uint *)a + (q.y & 3)); const M v = w[p.x % 113];", "uint4(as_type<uint3>(float3(v.c[0])) ^ as_type<uint3>(float3(v.c[1])).yzx ^ as_type<uint3>(float3(v.c[2])).zxy, as_type<uint>(v.c[1][1]))"))
    MEMORY.append(("words_written", "i", "", "device uint *to = words + i; device const uint *w = (device const uint *)a + p.x % 1000; const uint w0 = w[0], w1 = w[1]; *to = w0 ^ w1; const uint w2 = w[2], w3 = w[3], w4 = w[4];", "uint4(w0 ^ w2, w1 ^ w3, w4, *to)"))
    # (an array at null: this Mac's GPU gets what there is without it)
    MEMORY.append(("array_at_null", "i", "", "threadgroup atomic_uint *none = nullptr; uint k = p.x; if (p.y & 1) k += atomic_fetch_add_explicit(&none[256], 5u, memory_order_relaxed);", "uint4(k, p.yzw)"))
    BY_HAND["array_at_null"] = "out[i] = p;"
    MEMORY.append(("long_vector_after_loop", "i", "", "ulong4 v = ulong4(p) * 3; if (r.x & 1) { for (uint k = 0; k < (r.y & 7); k++) v += v.wxyz * ulong(m[k].z); }", halves))
    row("way", xy + "ulong v = odd_way(x, y, r.x & 7);", xy + "ulong v = x; for (uint k = 0; k < (r.x & 7); k++) v = (v & y) + ((v ^ y) >> 1); if ((r.x & 7) == 0) v = ~0ul; out[i] = uint4(as_type<uint2>(v), 0, 0);",
        "uint4(as_type<uint2>(v), 0, 0)")
    row("memory", "if (i < 50) odd_memory((device uchar *)(out + i * 5) + (i & 3) * 4, (device const uchar *)(m + i * 4) + (i & 1) * 4); " + DONE,
        "if (i < 50) { device uchar *to = (device uchar *)(out + i * 5) + (i & 3) * 4; device const uchar *from = (device const uchar *)(m + i * 4) + (i & 1) * 4; for (uint k = 0; k < %d; k++) { " % at
        + "to[k] = from[k]; } } " + DONE)
    row("system", "words[i] = q.x; odd_system(words + i, p.x);", "words[i] = p.x + q.x; out[i] = uint4(words[i]);", "uint4(words[i])")
    # and what it does make of loops that add up
    for name, kind, count in (("uint", "uint", "p.x"), ("ulong", "ulong", "as_type<ulong>(p.xy) >> (q.x & 63)")):
        for k, term in enumerate(("k", "k * k", "k * k * k", "3 * k * k + k - 7")):
            MEMORY.append(("sums_%s_%d" % (name, k), "i", "", "%s most = (%s) %% 77777, s = 0; for (%s k = 0; k < most; k++) s += %s; %s w = 0; for (%s k = r.x & 127; k < 1000; k++) w += %s;"
                           % (kind, count, kind, term, kind, kind, term), "uint4(as_type<uint2>(ulong(s)), as_type<uint2>(ulong(w)))"))
            # this Mac's own compiler dies of numbers of 65 bits, so there the loops are gone through
            by_hand = MEMORY[-1][3].replace("s += %s;" % term, "s = (s + %s) ^ nothing;" % term).replace("w += %s;" % term, "w = (w + %s) ^ nothing;" % term)
            BY_HAND["sums_%s_%d" % (name, k)] = "const %s nothing = i >> 20; %s out[i] = %s;" % (kind, by_hand, MEMORY[-1][4])
    return text


ODD_TEXT = odd()



def tables():
    mixed = lambda k: ((k + 1) * 0x9e3779b1 ^ (k * k * 0x85ebca77) >> 7) & 0xffffffff
    many = lambda n, what: "{ " + ", ".join(what(k) for k in range(n)) + " };\n"
    return "constant uint kWide[5120] = " + many(5120, lambda k: "%du" % mixed(k)) \
        + "constant float4 kSpots[1200] = " + many(1200, lambda k: "float4(%d, %d.5, %d, %d)" % tuple(mixed(4 * k + c) % 4001 - 2000 for c in range(4))) \
        + "constant uchar kSmall[20001] = " + many(20001, lambda k: "%d" % (mixed(k) >> 9 & 255)) \
        + "constant ushort kNarrow[9001] = " + many(9001, lambda k: "%d" % (mixed(k) >> 9 & 65535)) \
        + "constant half4 kHalves[2500] = " + many(2500, lambda k: "half4(%d, %d.25, %d, %d)" % tuple(mixed(4 * k + c) % 401 - 200 for c in range(4))) \
        + "struct Part20 { uint n; uchar b[3]; half3 h; float4 v; };\nconstant Part20 kParts[700] = " \
        + many(700, lambda k: "{ %du, { %d, %d, %d }, half3(%d.5, %d, %d.25), float4(%d, %d, %d, %d) }" % ((mixed(k),) + tuple(mixed(9 * k + c) >> 5 & 127 for c in range(10)))) \
        + "constant uint kLong[65536] = " + many(100, lambda k: "%du" % mixed(k + 9)) + "constant uint kMiddle[512] = " + many(512, lambda k: "%du" % mixed(k + 5)) \
        + "__attribute__((noinline)) static uint ofTable(constant uint *w, uint k) { uint s = 0; for (uint j = 0; j < (k & 7); j++) s += w[(k + j) % 512]; return s; }\n"


HEAD = """#include <metal_stdlib>
#include <metal_logging>
using namespace metal;
constant float kTable[8] = { 1, -2, 3.5, 0, 7, 11, -0.25, 100 };
constant float kOther[9] = { 9, 8.5, -7, 6, 0.125, 4, 3, -2, 1 };
constant uint4 kFours[4] = { uint4(1, 2, 3, 4), uint4(9, 8, 7, 6), uint4(5), uint4(0, 77, 1, 0x80000000) };
struct Thing { float4 a; float b[2]; };
struct Turned { half2x2 m; uint x; };
constant Turned kTurned[3] = { { half2x2(1, 2, 3, 4), 5 }, { half2x2(-1, 0.5h, 0, 7), 6 }, { half2x2(100, -8, 0.25h, 9), 7 } };
struct Fetched { float4 a [[attribute(0)]]; float2 b [[attribute(1)]]; };
constant Thing kThings[3] = { { float4(1, 2, 3, 4), { 5, 6 } }, { float4(-1, 0, 7, 8), { 9, 10 } }, { float4(0.5f), { 11, 12 } } };
constant bfloat kShort[4] = { 1.5bf, -2, 100, 0.125bf };
struct Shorts { ushort a[5]; uchar b[6]; };
typedef float float10 __attribute__((ext_vector_type(10)));
typedef short short6 __attribute__((ext_vector_type(6)));
struct Bytes { uchar b[15]; };
struct Large { uint4 v[80]; };
struct LargeBytes { uchar b[1030]; };
struct Truths { uint n; short a; bool b; char c[3]; uchar d; };
struct Counts { atomic_uint c[8]; uint last; };
struct Longs { ulong n[2]; ulong last; };
__attribute__((noinline)) static Longs longs(uint4 p, uint4 q, bool turned)
{
    Longs v;
    if (turned) { v.n[0] = as_type<ulong>(q.xy); v.n[1] = 7; v.last = q.z; return v; }
    v.n[0] = as_type<ulong>(p.xy); v.n[1] = as_type<ulong>(p.zw); v.last = p.x;
    return v;
}
struct Holder { ulong at[4]; uint n; };
struct Table { ulong at; uint few[6]; };
struct __attribute__((packed)) Tight { uchar a; float f; uint4 v; ushort s; ulong l; half3 h; };
struct __attribute__((packed, aligned(2))) Halves { ushort s; float f; uint3 v; };
struct Packed { uchar a; packed_float3 f; uchar b; packed_ushort3 s; uchar c[2]; };
struct Mixed { bfloat3 v; half2 h; bfloat w; uchar3 u; long l; bool f; };
struct Bits { uint a : 5; uint b : 11; int c : 9; uint d : 7; };
typedef float float5 __attribute__((ext_vector_type(5)));
typedef float float16_ __attribute__((ext_vector_type(16)));
typedef uint uint8_ __attribute__((ext_vector_type(8)));
typedef uint uint16_ __attribute__((ext_vector_type(16)));
typedef uchar uchar16_ __attribute__((ext_vector_type(16)));
typedef uchar uchar7 __attribute__((ext_vector_type(7)));
__attribute__((noinline)) static void swapped(thread uint *a, thread uint *b) { uint t = *a; *a = *b; *b = t; }
__attribute__((noinline)) static thread uint *larger(thread uint *a, thread uint *b) { return *a > *b ? a : b; }
__attribute__((noinline)) static device const float4 *given(device const float4 *from, uint k) { return from + (k & 255); }
struct More { float4 k; device const float4 *p; device const More *next; };
struct Part { float3 k; texture2d<float> t; };
struct MixedHere { array<texture2d<float>, 3> t; texture3d<float> deep; array<sampler, 15> s; };
struct Arguments {
    float4 k;
    device const float4 *p;
    constant uint4 *q;
    texture2d<float> t;
    sampler s;
    array<texture2d<float>, 4> many;
    float2 odd;
    texture2d<float> none;
    depth2d<float> d;
    array<sampler, 3> samplers;
    array<device const float4 *, 3> pointers;
    Part parts[3];
    device const float4 *nowhere;
    device const More *next;
    half h;
    float3x3 m;
    float floats[3];
};
struct Mixture { float4 a; packed_float2 b; int c; };
struct Look { texture2d<float> t; sampler s; float4 k; };
__attribute__((noinline)) texture2d<float> pickOne(uint n, texture2d<float> a, texture2d<float> b, texture2d<float> c, texture2d<float> d)
{
    if (n == 0) return a;
    if (n == 3) return d;
    return n == 1 ? b : c;
}
__attribute__((noinline)) uint columnsOf(device const uint4 *m, uint lane) { uint sum = 0; for (uint k = lane; k < 256; k += 32) sum += m[k].x; return sum; }
__attribute__((noinline)) static uint sharedOf(threadgroup uint *w, uint k) { uint s = 0; for (uint j = 0; j < 3; j++) s = s * 5 + w[(k + j) & 63]; return s; }
__attribute__((noinline)) float4 lookAt(Look w, float2 at) { return w.t.sample(w.s, at, level(0)) + w.k; }
__attribute__((noinline)) void changeLook(thread Look &w, uint n, texture2d<float> other) { if ((n & 1) != 0) w.t = other; if ((n & 2) != 0) w.k = float4(n % 5); }
__attribute__((noinline)) float4 readOrNone(thread const texture2d<float> *w, uint4 k) { return is_null_texture(*w) ? float4(0.75f) : w->read(uint2(k.x % 16, k.y % 24)); }
__attribute__((noinline)) void swapTextures(thread texture2d<float> &a, thread texture2d<float> &b) { texture2d<float> t = a; a = b; b = t; }
__attribute__((noinline)) void swapPointers(thread device const float4 *&a, thread device const float4 *&b) { device const float4 *t = a; a = b; b = t; }
[[clang::optnone]] float4 narrowed(float4 v) { half4 h = half4(v); return float4(h); }
__attribute__((noinline)) void saysMore(float x, uint k) { if (k & 1) os_log_default.log_error("%f %u", max(x, 1.0f) * 2, k); }
struct ThreeRows { union { struct { float3 x, y, z; } by; float3 rows[3]; } of; float4 rest; };
__attribute__((noinline)) float4 rowOf(thread const ThreeRows &f, uint k) { return float4(f.of.rows[k % 3], f.rest.x); }
__attribute__((noinline)) float4 firstOf(thread device const float4 *const *w) { return **w; }
__attribute__((noinline)) void putBefore(thread device const float4 **w, device const float4 *p) { w[-1] = p; }
float least(float4 v) { return min(min(v.x, v.y), min(v.z, v.w)); }
float greatest(float4 v) { return max(max(v.x, v.y), max(v.z, v.w)); }
float4 pixelAt(texture2d<float> t, uint3 at, uint, uint e) { return t.read(at.xy, e); }
float4 pixelAt(texture2d_array<float> t, uint3 at, uint slice, uint e) { return t.read(at.xy, slice, e); }
float4 pixelAt(texture3d<float> t, uint3 at, uint, uint e) { return t.read(at, e); }
float4 pixelAt(depth2d<float> t, uint3 at, uint, uint e) { return t.read(at.xy, e); }
uint deepOf(texture3d<float> t, uint e) { return t.get_depth(e); }
template <typename T> uint deepOf(T, uint) { return 1; }
// The least or the greatest of the pixels that a mix of all three filters would count, repeated past the sides or kept to them. (`u.z`: 0.5 for two dimensions)
template <typename T> float4 reduced(T t, float3 u, uint slice, float l, int3 step, bool repeats, bool most)
{
    l = floor(clamp(l, 0.0f, float(t.get_num_mip_levels() - 1)) * 64) / 64;
    float4 sum = most ? -INFINITY : INFINITY;
    for (uint e = uint(l); e <= uint(ceil(l)); e++) {
        const int3 size = int3(t.get_width(e), t.get_height(e), deepOf(t, e));
        const float3 at = rint(u * float3(size) * 256) / 256 - 0.5f;
        for (uint n = 0; n < 8; n++) {
            const int3 one = int3(n & 1, n >> 1 & 1, n >> 2);
            if (any(one != 0 && fract(at) == 0)) continue;
            const int3 p = int3(floor(at)) + one + step;
            const float4 v = pixelAt(t, uint3(repeats ? (p % size + size) % size : clamp(p, 0, size - 1)), slice, e);
            sum = most ? max(sum, v) : min(sum, v);
        }
    }
    return sum;
}
// Catmull and Rom's curve through 4 by 4 pixels of level 0, mirrored past the sides
template <typename T> float4 cubic(T t, float2 u, uint slice, float low, float high)
{
    const int2 size = int2(t.get_width(0), t.get_height(0));
    const float2 at = rint(u * float2(size) * 256) / 256 - 0.5f;
    float4 sum = 0;
    for (int n = 0; n < 16; n++) {
        const int2 one = int2(n % 4, n / 4) - 1, p = (int2(floor(at)) + one) % (2 * size) + 2 * size, q = p % (2 * size);
        const float2 d = abs(fract(at) - float2(one));
        const float2 w = select(((-0.5f * d + 2.5f) * d - 4) * d + 2, (1.5f * d - 2.5f) * d * d + 1, d < 1);
        sum += pixelAt(t, uint3(uint2(select(q, 2 * size - 1 - q, q >= size)), 0), slice, 0) * w.x * w.y;
    }
    return clamp(sum, low, high);
}
#define HEAD(name) kernel void name(device const float4 *a [[buffer(0)]], device const float4 *b [[buffer(1)]], device const float4 *c [[buffer(2)]], \\
    device const uint4 *m [[buffer(3)]], device const uint4 *n [[buffer(4)]], device const uint4 *o [[buffer(5)]], device uint4 *out [[buffer(6)]], \\
    device uint *words [[buffer(7)]], uint i [[thread_position_in_grid]])
#define HEADOF(name, ...) kernel void name(device const float4 *a [[buffer(0)]], device const float4 *b [[buffer(1)]], device const float4 *c [[buffer(2)]], \\
    device const uint4 *m [[buffer(3)]], device const uint4 *n [[buffer(4)]], device const uint4 *o [[buffer(5)]], device uint4 *out [[buffer(6)]], \\
    device uint *words [[buffer(7)]], uint i [[thread_position_in_grid]], __VA_ARGS__)
#define HEADIN(name, ...) kernel void name(device const float4 *a [[buffer(0)]], device const float4 *b [[buffer(1)]], device const float4 *c [[buffer(2)]], \\
    device const uint4 *m [[buffer(3)]], device const uint4 *n [[buffer(4)]], device const uint4 *o [[buffer(5)]], device uint4 *out [[buffer(6)]], \\
    volatile device uint *words [[buffer(7)]], uint i [[thread_position_in_grid]], __VA_ARGS__)
#define HEADLN(name) kernel void name(device const float4 *a [[buffer(0)]], device const float4 *b [[buffer(1)]], device const float4 *c [[buffer(2)]], \\
    constant uint4 *m [[buffer(3)]], constant uint4 *n [[buffer(4)]], constant uint4 *o [[buffer(5)]], device uint4 *out [[buffer(6)]], \\
    device uint *words [[buffer(7)]], uint i [[thread_position_in_grid]])
#define HEADCO(name, ...) kernel void name(device const float4 *a [[buffer(0)]], device const float4 *b [[buffer(1)]], device const float4 *c [[buffer(2)]], \\
    constant uint4 *m [[buffer(3)]], constant uint4 *n [[buffer(4)]], constant uint4 *o [[buffer(5)]], device uint4 *out [[buffer(6)]], \\
    volatile device uint *words [[buffer(7)]], uint i [[thread_position_in_grid]], __VA_ARGS__)
#define PLACES const float4 u = (float4(m[i] % 64u) + 0.37f) / 64 * 1.5f - 0.25f; const uint4 k = o[i]; const float l = float(q.y % 9) * 0.25f + 0.1f; const uint f = q.z >> 1; \\
    const float3 v = float3((q.w & 1) != 0 ? 1 : -1, u.x * 1.6f - 0.8f, u.y * 1.63f - 0.81f); (void)u; (void)k; (void)l; (void)f; (void)v;
#define TAKE float4 x = a[i], y = b[i], z = c[i]; uint4 p = m[i], q = n[i], r = o[i]; (void)x; (void)y; (void)z; (void)p; (void)q; (void)r;
"""


GROUPED.append(("constant_tight", "uint lane [[thread_index_in_simdgroup]]", "constant Tight &w = ((constant Tight *)((constant uchar *)m + 4 * (n[i].x & 7)))[i % 100]; Tight s; s.a = w.a; s.f = w.f; "
                "s.v = w.v; s.s = w.s; s.l = w.l; s.h = w.h; (void)lane;", TIGHT))


def table():
    """name, "f" and the distance or "i", what comes before, what is written"""
    for name, far, what in FLOATS + UNPACKS:
        yield name, "f %g" % far, "", "as_type<uint4>(float4(%s))" % what
    for name, far, before, what in PARTS:
        yield name, "f %g" % far, before, "as_type<uint4>(float4(%s))" % what
    for name, fast, close, least, most in STEPS:
        for way, far in (("fast", fast), ("precise", close)):
            if far is not None:
                yield "steps_%s_%s" % (name, way), "u %g %s" % (far, name), "float2 v = " + SIZED % ("float2", "p.xy", 127 + least, "q.xy", most - least) \
                    + ("; v = abs(v)" if name == "acosh" else "") + ";", "as_type<uint4>(float4(v.x, v.y, %s::%s(v)))" % (way, name)
    for name, fast, close, least, most in STEPS_OF_TWO:
        for way, far in (("fast", fast), ("precise", close)):
            if far is not None:
                yield "steps_%s_%s" % (name, way), "v %g %s" % (far, name), "float2 v = " + SIZED % ("float2", "p.xy", 127 + least, "q.xy", most - least) + ";", \
                    "as_type<uint4>(float4(v.x, v.y, %s::%s(v.x, v.y), 0))" % (way, name)
    # e^x written out in safe arithmetic, and that of -x, as a sigmoid has it. exp2(r) with r = x * log2(e) is not enough: log2(e) is rounded, and so is the product. fma() says what
    # both have lost, `lost`, and 2^lost is nearly 1 + lost * ln(2). The compiler knows this form (power_of_e() in compiler/air.c) and does with fewer instructions than three fma() take
    log2e = struct.unpack("f", struct.pack("f", math.log2(math.e)))[0]
    numbers = tuple("%.9gf" % n for n in (log2e, log2e, math.log2(math.e) - log2e, math.log(2)))
    for name, sign in (("steps_exp_written", ""), ("steps_exp_turned", "-")):
        yield name, "u 4 exp", "float2 v = " + SIZED % ("float2", "p.xy", 107, "q.xy", 26) + "; float2 w; { _Pragma(\"METAL fp math_mode(safe)\") const float2 x = " + sign + "v, r = x * %s, power = exp2(r), " \
            "product = fma(x, %s, -r), lost = fma(x, %s, product); w = fma(power, lost * %s, power); }" % numbers, "as_type<uint4>(float4(%sv, w))" % sign
    for name, close, least, most in FAR_STEPS:
        yield "far_steps_" + name, "u %g %s" % (close, name), "float2 v = " + SIZED % ("float2", "p.xy", 127 + least, "q.xy", most - least) + ";", \
            "as_type<uint4>(float4(v.x, v.y, precise::%s(v)))" % name
    for name, function, close, least, most, more in FAR_STEPS_OF_TWO:
        yield "steps_" + name, "v %g %s" % (close, function), "float2 v = " + SIZED % ("float2", "p.xy", 127 + least, "q.xy", most - least) + ";" + (POWER if more else ""), \
            "as_type<uint4>(float4(v.x, v.y, precise::%s(v.x, v.y), 0))" % function
    for name, what in ENDS:
        yield name, "f 1e-6", "const uint ends[16] = { 0x3f800000, 0xbf800000, 0, 0x80000000, 0x7f800000, 0xff800000, 0x7fc00000, 0x3f000000, 0xbf000000, 0x40000000, 0xc0000000, 0x40400000, 0xc0400000, " \
            "0x40200000, 0x7149f2ca, 0xf149f2ca }; const float v = as_type<float>(ends[i & 15]), w = as_type<float>(ends[i >> 4]), f = %s; const uint u = as_type<uint>(f);" % what, \
            "as_type<uint4>(float4(f, (u & 0x7fffffff) > 0x7f800000 ? 2 : u >> 31, 0, 0))"
    for name, how, before, what in PIXELS:
        yield name, how, before, what
    for name, what in INTS:
        fields = "8" if "4x8" in name else "16" if "2x16" in name else None
        yield name, "b " + fields if name.startswith("pack_") and fields else "i", "", what
    for name, what, kind in ATOMICS:
        before = "device atomic_%s *w = (device atomic_%s *)(words + i); atomic_store_explicit(w, %s, memory_order_relaxed); uint was = %s; " \
                 "uint now = %s;" % (kind, kind, "x.x" if kind == "float" else kind + "(p.x)", what,
                                     "as_type<uint>(atomic_load_explicit(w, memory_order_relaxed))" if kind == "float" else "uint(atomic_load_explicit(w, memory_order_relaxed))")
        yield name, "f 1e-6" if kind == "float" else "i", before, "uint4(was, now, 0, 0)"


# Functions that a kernel calls by reference and its pipeline is given (MTLLinkedFunctions), as Metal Performance Shaders do it: a structure of
# pointers of the kernel's own, a buffer of constants, a place, and a value. They are declared in functions.metal and written in linked.metal.
LINKED_HEAD = """
struct LinkedPlaces { device const float4 *from; device uint4 *to; constant uint4 *table; uint step; };
struct LinkedPair { float re, im; };
struct LinkedPicture { texture2d<float> t; sampler s; float scale; };
[[visible]] float ln_scale(float x, float y);
[[visible]] float ln_prefix(thread LinkedPlaces &w, constant uint4 &m, int4 at, uint i);
[[visible]] void ln_postfix(thread LinkedPlaces &w, constant uint4 &m, int4 at, uint i, float4 v);
[[visible]] LinkedPair ln_pair(thread LinkedPlaces &w, constant uint4 &m, int4 at, uint i);
[[visible]] ulong ln_long(thread LinkedPlaces &w, constant uint4 &m, int4 at, uint i);
[[visible]] uchar ln_byte(thread LinkedPlaces &w, constant uint4 &m, int4 at, uint i);
[[visible]] float4 ln_outer(float4 v, uint4 p);
[[visible]] float ln_renamed(float x, float y);
[[visible]] float ln_loop(float4 v, uint n);
[[visible]] void ln_change(thread LinkedPlaces &w, thread float4 &v);
[[visible]] float4 ln_picture(thread LinkedPicture &w, float2 at);
[[visible]] uint ln_sum(uint v);
[[visible]] uint ln_shared(threadgroup uint *w, uint at);
""" + "".join("[[visible]] uint ln_k%d(uint x);\n" % k for k in range(20))
LINKED_BODIES = """
[[visible]] float ln_scale(float x, float y) { return x * y + 1; }
[[visible]] float ln_prefix(thread LinkedPlaces &w, constant uint4 &m, int4 at, uint i) { return w.from[(i * w.step + uint(at.x)) % 256][m.y & 3] * float(at.w); }
[[visible]] void ln_postfix(thread LinkedPlaces &w, constant uint4 &m, int4 at, uint i, float4 v) { w.to[i] = as_type<uint4>(v) ^ uint4(at) ^ m; }
[[visible]] LinkedPair ln_pair(thread LinkedPlaces &w, constant uint4 &m, int4 at, uint i) { const float4 v = w.from[(i + m.x % 7) % 256]; return { v.x + v.y, v.z * float(at.y) }; }
[[visible]] ulong ln_long(thread LinkedPlaces &w, constant uint4 &m, int4 at, uint i) { return as_type<ulong>(w.table[(i + uint(at.z)) % 256].xy) * 3 + m.w; }
[[visible]] uchar ln_byte(thread LinkedPlaces &w, constant uint4 &m, int4 at, uint i) { return uchar(w.table[i % 256].x + m.z + uint(at.x)); }
[[visible]] float4 ln_outer(float4 v, uint4 p) { float4 s = v; if (p.x & 1) return s * 2; s.x = ln_scale(v.x, v.y); return s; }
[[visible]] float ln_loop(float4 v, uint n) { float s = 0; for (uint k = 0; k < (n & 15); k++) { if (k == 9) return s; if (k & 1) continue; s += v[k & 3]; } return s + 1; }
[[visible]] void ln_change(thread LinkedPlaces &w, thread float4 &v) { v = w.from[w.step % 256] + v.wzyx; w.step += 3; }
[[visible]] float4 ln_picture(thread LinkedPicture &w, float2 at) { return w.t.sample(w.s, at, level(0)) * w.scale; }
[[visible]] uint ln_sum(uint v) { return simd_sum(v) * 64 / simd_sum(1u); } // (32 threads at once on this Mac's GPU, 16 on the V3D)
[[visible]] uint ln_shared(threadgroup uint *w, uint at) { w[at] = at * at; threadgroup_barrier(mem_flags::mem_threadgroup); return w[(at + 17) % 64]; }
""" + "".join("[[visible]] uint ln_k%d(uint x) { return x * %du + %du; }\n" % (k, 2 * k + 3, k * k) for k in range(20))
PLACED = "LinkedPlaces w = { b, out, n, q.x & 31 }; const int4 at = int4(p & 63) + int4(0, 1, 0, 1); "
# name, how far apart, what is linked, more arguments, what comes before, what is computed. What is linked: "a,-b,c=d,*e" for a, b as a private
# function, c under the name d (specializedName), e as a binary one
LINKED = [
    ("ln_one", "f 1e-5", "ln_scale", "", "", "float4(ln_scale(x.x, y.x), ln_scale(x.y, y.y), x.z, x.w)"),
    ("ln_private", "f 1e-5", "-ln_scale", "", "", "float4(ln_scale(x.x, y.x), x.yzw)"),
    ("ln_prefixed", "f 1e-5", "ln_prefix", "", PLACED, "float4(ln_prefix(w, o[i & 63], at, i), ln_prefix(w, o[3], at + 1, i + 1), 0, 1)"),
    ("ln_postfixed", "i", "ln_postfix", "", PLACED + "ln_postfix(w, o[i & 63], at, i, x);", "out[i] + 1u"),
    ("ln_both", "i", "ln_prefix,ln_postfix", "", PLACED + "ln_postfix(w, o[i & 63], at, i, float4(ln_prefix(w, o[i & 63], at, i) > 0));", "out[i]"),
    ("ln_pairs", "f 1e-5", "ln_pair", "", PLACED + "const LinkedPair v = ln_pair(w, o[i & 31], at, i);", "float4(v.re, v.im, 0, 1)"),
    ("ln_longs", "i", "ln_long", "", PLACED, "uint4(as_type<uint2>(ln_long(w, o[i & 31], at, i)), 0, 0)"),
    ("ln_bytes", "i", "ln_byte", "", PLACED, "uint4(ln_byte(w, o[i & 31], at, i), ln_byte(w, o[5], at, i + 9), 0, 0)"),
    ("ln_nested", "f 1e-5", "ln_outer,ln_scale", "", "", "ln_outer(x, p)"),
    ("ln_under_name", "f 1e-5", "ln_scale=ln_renamed", "", "", "float4(ln_renamed(x.x, y.x), 0, 0, 1)"),
    ("ln_names_crossed", "f 1e-5", "ln_scale=ln_renamed,ln_other=ln_scale", "", "", "float4(ln_renamed(x.x, y.x), ln_scale(x.x, y.x), 0, 1)"),
    ("ln_loops", "f 1e-5", "ln_loop", "", "", "float4(ln_loop(x, p.x), ln_loop(y, p.y), 0, 1)"),
    ("ln_changed", "f 1e-5", "ln_change", "", PLACED + "float4 v = x; ln_change(w, v); ln_change(w, v);", "v + float(w.step)"),
    ("tx_ln_picture", "f 0.02", "ln_picture", "texture2d<float> t [[texture(2)]]", "constexpr sampler s(filter::linear, address::clamp_to_edge); LinkedPicture w = { t, s, 0.5f };", "ln_picture(w, abs(u.xy))"),
    ("ln_sums", "i", "ln_sum", "", "", "uint4(ln_sum(i & 3), 0, 0, 0)"),
    ("ln_waits", "i", "ln_shared", "threadgroup uint *g [[threadgroup(0)]], uint at [[thread_index_in_threadgroup]]", "", "uint4(ln_shared(g, at), 0, 0, 0)"),
    ("ln_twenty", "i", ",".join("ln_k%d" % k for k in range(20)), "", "uint s = p.x; " + "".join("s = ln_k%d(s); " % k for k in range(20)), "uint4(s, 0, 0, 1)"),
]


def private(name):
    """Kernels that sample with a setting which Metal's headers do not have: one such setting hangs an M4, and with it the screen of whoever works there.
    They are made only with V3DPRIVATE=1: on a Mac that nobody works at, or with that Mac's numbers (REFERENCE, tools/functions.sh)."""
    return "cubic" in name and not os.environ.get("V3DPRIVATE")


def make(folder):
    with open(os.path.join(folder, "functions.metal"), "w") as source, open(os.path.join(folder, "functions.txt"), "w") as names, \
            open(os.path.join(folder, "links.txt"), "w") as links, open(os.path.join(folder, "linked.metal"), "w") as linked, \
            open(os.path.join(folder, "safe.metal"), "w") as safe:      # (compiled for safe arithmetic as a whole)
        linked.write("#include <metal_stdlib>\nusing namespace metal;\n" + LINKED_HEAD + "[[visible]] float ln_other(float x, float y);\n" + LINKED_BODIES
                     + "[[visible]] float ln_other(float x, float y) { return x - 2 * y; }\n")
        source.write(HEAD[:HEAD.index("#define HEAD(name)")] + tables() + HEAD[HEAD.index("#define HEAD(name)"):] + BLOCKS)
        source.write(ODD)
        has_odd = (os.environ.get("MACOS") or "26").split(".")[0] == "26"       # (a module says itself which version it is for)
        with open(os.path.join(folder, "odd.ll"), "w") as text:
            text.write(ODD_TEXT if has_odd else "")
        safe.write("#include <metal_stdlib>\nusing namespace metal;\n" + HEAD[HEAD.index("#define HEAD(name)"):])
        seen = set()
        for name, how, before, what in table():
            assert name not in seen, name
            seen.add(name)
            (safe if name.startswith("safe_") else source).write("HEAD(t_%s) { TAKE %s out[i] = %s; }\n" % (name, before, what))
            if name in BY_HAND:
                source.write("HEAD(r_%s) { TAKE %s }\n" % (name, BY_HAND[name]))
            names.write("%s %s\n" % (name, how))
        for name, how, texture, before, what in TEXTURES + COMPRESSED:
            if private(name):
                continue
            assert name not in seen, name
            seen.add(name)
            source.write("HEADOF(t_%s, %s) { TAKE PLACES %s out[i] = %s; }\n" % (name, texture, before, what))
            if name in BY_HAND:
                source.write("HEADOF(r_%s, %s) { TAKE PLACES %s out[i] = %s; }\n" % (name, texture, before, BY_HAND[name]))
            if name in APART and os.environ.get("OWN"):
                source.write("HEADOF(s_%s, %s) { TAKE PLACES %s out[i] = %s; }\n" % ((name, texture) + APART[name]))
            names.write("%s %s\n" % (name, how))
        for name, how, more, before, what in MEMORY:
            if private(name) or (name.startswith("odd_") and not has_odd):
                continue
            assert name not in seen, name
            seen.add(name)
            source.write("%s { TAKE %s out[i] = %s; }\n" % ("HEADOF(t_%s, %s)" % (name, more) if more else "HEAD(t_%s)" % name, before, "as_type<uint4>(float4(%s))" % what if how[0] == "f" else what))
            if name in BY_HAND:
                source.write("HEAD(r_%s) { TAKE %s }\n" % (name, BY_HAND[name]))
            names.write("%s %s\n" % (name, how))
        for name, more, before, what in GROUPED:
            assert name not in seen, name
            seen.add(name)
            source.write("%s(t_%s, %s) { %s out[i] = %s; }\n" % ("HEADCO" if name.startswith("constant_") else "HEADIN", name, more, before, what))
            names.write("%s %s\n" % (name, "s" if what.startswith("(good") else "n" if name in MADE_FOR_32 and not FOLDS else "i"))
        has_outside = int((os.environ.get("MACOS") or "26").split(".")[0]) >= 15
        source.write(OUTSIDE_HEAD if has_outside else "")
        for name, how, more, before, what in OUTSIDE if has_outside else []:
            assert name not in seen, name
            seen.add(name)
            if name in BY_HAND:
                source.write("kernel void r_%s() { gOut[gAt.x] = %s; }\n" % (name, BY_HAND[name]))
            source.write("kernel void t_%s(%s) { %s gOut[%s] = %s; }\n" % (name, more, before, "i" if more else "gAt.x", what))
            names.write("%s %s\n" % (name, how))
        source.write(LINKED_HEAD)
        for name, how, given, more, before, what in LINKED:
            assert name not in seen, name
            seen.add(name)
            source.write("%s { TAKE %s %s out[i] = %s; }\n" % ("HEADOF(t_%s, %s)" % (name, more) if more else "HEADLN(t_%s)" % name, "PLACES" if name.startswith("tx_") else "",
                                                             before, "as_type<uint4>(float4(%s))" % what if how[0] == "f" else what))
            names.write("%s %s\n" % (name, how))
            links.write("%s %s\n" % (name, given))
    print("functions: %d kernels, %d of them of textures, %d of SIMD groups" % (len(seen), len(TEXTURES + COMPRESSED), len(GROUPED)))


# What even the whole V3D in software (tools/soft) does not calculate: a pattern of names, and why. Everything else has to be there: a row that is new here, or no longer is, fails tools/functions.sh
LEFT_OUT = []


def not_calculated(folder, names):
    """Says how many rows build/qpu-run did not calculate, and what it said of them (<folder>/sim.txt)"""
    why, of = {}, {}
    for line in open(os.path.join(folder, "sim.txt")):
        found = re.match(r"qpu-run: \S*compute-(\d+)\.txt: (.*)", line)
        if found:
            of.setdefault(int(found.group(1)), re.sub(r"[0-9a-f]{8}|\b\d+\b", "..", found.group(2)))
    for name, job in names:
        why.setdefault(of.get(job, "it said nothing"), []).append(name)
    print("functions: %d rows were NOT calculated, as build/qpu-run does not know what they ask for:" % len(names))
    for reason, them in sorted(why.items(), key=lambda pair: -len(pair[1])):
        print("functions:   %d: %s: %s%s" % (len(them), reason, " ".join(them[:4]), " ..." if len(them) > 4 else ""))


def compare(folder, how="compare"):  # computed: by build/qpu-run, which does not know everything; whole: by tools/functions.m --soft, which has to know all but LEFT_OUT
    failed = refused = 0
    computed, whole, without = how == "computed", how == "whole", []
    jobs = {}
    for32 = {line.split()[0] for line in open(os.path.join(folder, "functions.txt")) if line.split()[1] == "n"}
    told = set()
    for line in open(os.path.join(folder, "whole.txt" if whole else "jobs.txt")):  # tools/functions.m: "job <number> <name>", or "refused <name>: <why>"
        words = line.split(None, 2)
        if words and words[0] == "job":
            jobs[words[2].strip()] = int(words[1])
        elif words and words[0] == "refused" and words[1].rstrip(":") in for32 and ("SIMD groups of 32 threads" in line or ("_of32" in words[1] and "has no program" in line)):
            told.add(words[1].rstrip(":"))
        elif words and words[0] == "refused":
            print("%-24s REFUSED: %s" % (words[1].rstrip(":"), words[2].strip()[:170] if len(words) > 2 else ""))
            refused += 1
    count = 0
    for line in open(os.path.join(folder, "functions.txt")):
        name, how = line.split(None, 1)
        listed = [why for pattern, why in LEFT_OUT if re.fullmatch(pattern, name)]
        if whole and listed and name in jobs:
            print("%-24s FAILED: it is calculated, and on the list of those that are not (LEFT_OUT)" % name); failed += 1
        if whole and name not in jobs and name not in told:
            without.append(name)
            if not listed:
                print("%-24s FAILED: not calculated, and not on the list of those that are not (LEFT_OUT)" % name); failed += 1
        if name not in jobs:
            continue
        count += 1
        raw = os.path.join(folder, "whole", name + ".raw") if whole else os.path.join(folder, "jobs", "compute-%03d.txt.buffer6.raw" % jobs[name])
        expected = open(os.path.join(folder, "reference", name + ".raw"), "rb").read()
        got = open(raw, "rb").read()[:len(expected)] if os.path.exists(raw) else b""
        if computed and got == b"":
            count -= 1; without.append((name, jobs[name])); continue
        if len(got) != len(expected):
            print("%-24s FAILED: not computed" % name); failed += 1; continue
        kind = how.split()
        form = "<%d%s" % (len(expected) // 4, "f" if kind[0] in "fuv" else "I")
        e, g = struct.unpack(form, expected), struct.unpack(form, got)
        most, wrong, first = 0.0, 0, None
        if kind[0] in "uv":
            right = [None] * len(e)
            for k in range(0, len(g), 4):
                right[k + 2] = exact(kind[2], g[k:k + 1] if kind[0] == "u" else g[k:k + 2])
                right[k + 3] = exact(kind[2], g[k + 1:k + 2]) if kind[0] == "u" else None
            far, theirs = [steps(v, r) for v, r in zip(g, right)], max(steps(v, r) for v, r in zip(e, right))
            worst = max(range(len(g)), key=lambda k: far[k])
            at = g[worst // 4 * 4:][:2] if kind[0] == "v" else (g[worst // 4 * 4 + worst % 2],)
            if not whole or far[worst] > float(kind[1]):   # (the same line was there before)
                print("%-24s %s%.1f steps of a float at most (%s allowed, this Mac's GPU %.1f), of %s: %.9g, not %.9g" % (
                    name, "FAILED: " if far[worst] > float(kind[1]) else "", far[worst], kind[1], theirs, " and ".join("%.9g" % v for v in at), g[worst], right[worst] or 0))
            failed += far[worst] > float(kind[1])
            continue
        for k in range(len(e)):
            if kind[0] in "in":
                bad, d = e[k] != g[k], 0
            elif kind[0] == "s":  # the kernel says itself whether it is right: 1, 0, 0, 0
                bad, d = g[k] != (k % 4 == 0), 0
            elif kind[0] == "b":  # packed numbers: the nearest step, and Metal leaves open which of two that are as near
                width = int(kind[1])
                bad, d = any(abs((e[k] >> f & (1 << width) - 1) - (g[k] >> f & (1 << width) - 1)) > 1 for f in range(0, 32, width)), 0
            elif math.isnan(e[k]) or math.isinf(e[k]) or math.isnan(g[k]) or math.isinf(g[k]):
                bad, d = not (e[k] == g[k] or (math.isnan(e[k]) and math.isnan(g[k]))), 0
            else:
                d = abs(e[k] - g[k]) / max(1.0, abs(e[k]))
                bad = d > float(kind[1])
            most = max(most, d)
            if bad:
                wrong += 1
                first = k if first is None else first
        if kind[0] == "s" and wrong == 0 and not whole and any(e[k] != (k % 4 == 0) for k in range(len(e))):
            print("%-24s right, where this Mac's GPU is not" % name)
        if kind[0] == "n":
            print("%-24s FAILED: made for SIMD groups of 32 threads and not refused; %d of %d numbers are wrong" % (name, wrong, len(e) // 4))
            failed += 1
            continue
        if wrong > (int(kind[2]) if len(kind) > 2 else 0):
            show = (lambda v: "%08x" % v) if kind[0] != "f" else (lambda v: "%.7g" % v)
            print("%-24s FAILED: %d of %d differ%s; first %d: %s, not %s" % (name, wrong, len(e), "" if kind[0] != "f" else ", by up to %.2g (%s allowed)" % (most, kind[1]),
                                                                           first, show(g[first]), show(e[first])))
            failed += 1
    if for32:
        print("functions: %d of %d kernels made for SIMD groups of 32 threads are refused, and say why" % (len(told), len(for32)))  # (*_of32 in the log)
    if computed and without:
        not_calculated(folder, without)
    for pattern, why in LEFT_OUT if whole else []:
        them = [name for name in without if re.fullmatch(pattern, name)]
        print("functions: %d rows were NOT calculated: %s: %s" % (len(them), why, " ".join(them[:4])))
    print("functions: %d compared%s, %d FAILED, %d refused" % (count, " with the whole V3D in software" if whole else "", failed, refused))
    if not count:
        print("functions: FAILED: nothing was compared")
    return failed + refused != 0 or not count


def own(folder):
    """Each kernel beside the one that says the same in another way. What build/qpu-run does not compute (a cube's seams, very long loops) is named, but for the
    rows that are there for this comparison"""
    jobs, wrong, count, without = {}, 0, 0, []
    for line in open(os.path.join(folder, "jobs.txt")):
        words = line.split(None, 2)
        if words and words[0] == "job":
            jobs[words[2].strip()] = os.path.join(folder, "jobs", "compute-%03d.txt.buffer6.raw" % int(words[1]))
        elif words and words[0] == "refused":
            print("%-24s REFUSED: %s" % (words[1].rstrip(":"), words[2].strip()[:170])); wrong += 1
    for name in jobs:
        if name.startswith("="):
            continue
        count += 1
        both = [open(path, "rb").read()[:16 * THREADS] if os.path.exists(path) else b"" for path in (jobs[name], jobs.get("=" + name, ""))]
        if len(both[0]) != 16 * THREADS or len(both[1]) != 16 * THREADS:
            if name in APART or name.startswith("odd_pair"):
                print("%-24s FAILED: not computed" % name); wrong += 1
            else:
                without.append(name)
            continue
        a, b = (struct.unpack("<%dI" % (4 * THREADS), one) for one in both)
        far = [k for k in range(4 * THREADS) if a[k] != b[k]]
        if far or (name in APART and len(set(b)) < 4):   # (all alike: nothing was read)
            print("%-24s FAILED: %d of %d differ, of %d different numbers" % (name, len(far), len(a), len(set(b)))); wrong += 1
    print("functions: %d said in two ways, %d FAILED, %d not computed: %s" % (count, wrong, len(without), " ".join(without)))
    return wrong != 0 or not count


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "own":
        sys.exit(own(sys.argv[2]))
    if len(sys.argv) != 3 or sys.argv[1] not in ("make", "compare", "computed", "whole"):
        sys.exit(__doc__)
    sys.exit(make(sys.argv[2]) if sys.argv[1] == "make" else compare(sys.argv[2], sys.argv[1]))
