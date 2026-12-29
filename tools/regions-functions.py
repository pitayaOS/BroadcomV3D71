#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""regions-functions.py <seed> <how many>: functions for tools/regions.m that nobody thought of: the place where one looks in a texture is made by chance out of numbers from the vertices, uniforms and
constants, in up to four steps of all kinds that a function may have, whole numbers among them; and so are the numbers that the vertex functions "v_any" hand on. They begin with what
tools/regions.metal has before its own."""
import os, random, sys

seed, count = int(sys.argv[1]), int(sys.argv[2])
by = random.Random(seed)
given = ["v.uv"]                # what a function has from its vertices, or a vertex function from its buffer

# {} is a float2 again, made in the same way, and [] an int2
FLOATS = ["({} + {})", "({} - {})", "({} * {})", "({} + {})", "({} * {})", "min({}, {})", "max({}, {})", "({} / (abs({}) + 0.5))", "({} / {})", "clamp({}, c.low, c.high)", "saturate({})",
          "fract({})", "floor({} * 9) / 9", "ceil({} * 7) / 7", "trunc({} * 5) / 5", "abs({})", "mix({}, {}, c.high)", "select({}, {}, {} > 0.3)", "(-{})", "float2(half2({}))",
          "float2(half2({}) * half2({}))", "float2(half2({}) + half2({}))", "({}).yx", "float2(dot({}, {}))", "fma({}, {}, {})", "(c.which > 1 ? {} : {})", "float2([]) * 0.01", "float2([]) * 0.1",
          "float2([]) * 1e-9"]
WHOLES = ["([] + [])", "([] - [])", "([] * [])", "min([], [])", "max([], [])", "abs([])", "(-[])", "([] >> 3)", "([] << 5)", "([] & [])", "([] & 31)", "clamp([], 0, 63)", "int2(uint2([]) >> 3)",
          "int2(short2([]))", "int2(ushort2([]))", "select([], [], [] > 3)", "int2(min(uint2([]), uint2([])))", "int2(max(uint2([]), uint2([])))", "int2(-uint2([]))", "int2({} * 50)"]


def least(whole):
    if whole:
        return by.choice(["c.pixels", "c.pixels.yx", "int2(c.count, c.which)", f"int2({by.randrange(-20, 40)}, {by.randrange(-20, 40)})", f"int2({least(False)} * 30)"])
    return by.choice(given * 3 + ["c.scale", "c.offset", "c.low", "c.high", f"c.taps[{by.randrange(4)}]", f"float2({by.uniform(-1, 1.5):g}, {by.uniform(-1, 1.5):g})",
                                  f"float2({by.choice([0, 1, 0.5, 2, 3, -1, 1000, 1e-3]):g})"])


def made(steps, whole=False):
    if steps <= 0 or by.random() < 0.13:
        return least(whole)
    text = by.choice(WHOLES if whole else FLOATS)
    while "{}" in text or "[]" in text:
        sort = "[]" if "[]" in text else "{}"
        at = text.index(sort)
        text = text[:at] + made(steps - 1, sort == "[]") + text[at + 2:]
    return text


here = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "regions.metal")).read()
print(here[:here.index("LOOKS(known_plain)")])
given = ["float2(b[n].uv)", "float2(b[n].uv)", "float2(b[n].other)", "float2(n)"]
for k in range(count // 5):
    print(f"vertex V v_any{k}(uint n [[vertex_id]], uint i [[instance_id]], const device Vertex *b [[buffer(0)]], constant Args &c [[buffer(1)]]) "
          f"{{ return put(float4(b[n].at) + float4(c.offset * float(i), 0, 0), {made(by.randrange(4))}, {made(by.randrange(3))}); }}")
given = ["v.uv", "v.uv", "v.uv", "v.other", "v.at.xy * 0.01"]
for k in range(count):
    steps, way = by.randrange(1, 5), by.randrange(8)
    looks = [lambda: f"t.read(uint2({made(steps, True)}))", lambda: f"t.read(uint2(clamp({made(steps, True)}, 0, 63)))",
             lambda: f"t.sample(s, {made(steps)}, int2({by.randrange(-8, 8)}, {by.randrange(-8, 8)}))", lambda: f"t.sample(s, {made(steps)}, level(0)) + u.sample(s, {made(steps - 1)})",
             lambda: f"t.gather(s, {made(steps)})"]
    print(f"LOOKS(any{k}) {{ return {looks[way]() if way < len(looks) else f't.sample(s, {made(steps)})'}; }}")
