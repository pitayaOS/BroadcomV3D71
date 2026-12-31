#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""counts.py <seed> <functions>: random pairs of functions whose way goes by what their buffers hold, as Metal's source, for tools/counts.sh: branches, switches and loops by words of the buffer,
words that say which other word is read, vectors of which some parts are taken, values that are set on some ways only, bytes and halves within words, and all of that under conditions that only
the pixel decides. What Core Animation's and SwiftUI's general functions do, on a small scale. (Places are masked: with any contents a function stays within its buffer.)"""
import random
import sys

HEAD = """// counts.py %d %d
#include <metal_stdlib>
using namespace metal;
struct Kinds {
    uint u[12];
    float f[8];
    float4 v[4];
    uint4 w[3];
    ushort s[8];
    uchar4 b[4];
};
struct Item { uint kind; float weight; float2 place; };
struct Items { uint count; uint way; Item items[4]; };
struct Between { float4 position [[position]]; float4 colour; float2 place; float depth; };
"""


class Function:
    def __init__(self, r, vertex):
        self.r, self.vertex, self.names, self.loops = r, vertex, 0, 0

    def u(self, d=0):
        """a whole number"""
        r, k = self.r, self.r.random()
        i = r.randrange(12)
        if d > 2 or k < .22: return "k.u[%d]" % i
        if k < .35: return "k.w[%d].%s" % (r.randrange(3), r.choice("xyzw"))
        if k < .45: return "(k.u[%d] & %du)" % (i, r.choice([1, 2, 3, 4, 7, 15, 255, 0x8000]))
        if k < .52: return "(k.u[%d] >> %d)" % (i, r.choice([1, 4, 8, 16, 31]))
        if k < .58: return "uint(k.s[%d])" % r.randrange(8)
        if k < .64: return "uint(k.b[%d].%s)" % (r.randrange(4), r.choice("xyzw"))
        if k < .70: return "k.u[(%s & 3u) + %du]" % (self.u(d + 1), r.randrange(9))
        if k < .75: return "m.items[%s & 3u].kind" % self.u(d + 1)
        if k < .79: return "uint(clamp(k.f[%d], 0.0, 9.0))" % r.randrange(8)
        if k < .83 and self.loops: return "i%d" % r.randrange(self.loops)
        return "(%s %s %s)" % (self.u(d + 1), r.choice(["+", "^", "|", "&", "*"]), self.u(d + 1))

    def c(self, d=0):
        """a condition: most by the contents alone, some by the pixel"""
        r, k = self.r, self.r.random()
        if k < .22: return "%s == %du" % (self.u(d + 1), r.randrange(6))
        if k < .30: return "%s(k.w[%d].%s == uint2(%d, %d))" % (r.choice(["any", "all"]), r.randrange(3), r.choice(["xy", "zw", "wy", "xz"]), r.randrange(4), r.randrange(4))
        if k < .45: return "(k.u[%d] & %du) != 0" % (r.randrange(12), 1 << r.randrange(8))
        if k < .52: return "k.f[%d] %s %.2f" % (r.randrange(8), r.choice(["<", ">", "==", "!="]), r.choice([0, 1, -1, .5, 4]))
        if k < .58: return "k.v[%d].%s > 0" % (r.randrange(4), r.choice("xyzw"))
        if k < .64: return "%s < m.count" % self.u(d + 1)
        if k < .80 and d < 2: return "(%s) %s (%s)" % (self.c(d + 1), r.choice(["&&", "||"]), self.c(d + 1))
        return "%s %s %s" % (self.f(d + 1), r.choice("<>"), self.f(d + 1))

    def f(self, d=0):
        """a number with a fraction"""
        r, k = self.r, self.r.random()
        if d > 3 or k < .20: return r.choice(["x.x", "x.y", "x.z", "x.w", "in.place.x", "in.place.y", "in.depth"])
        if k < .34: return "k.f[%d]" % r.randrange(8)
        if k < .44: return "k.v[%d].%s" % (r.randrange(4), r.choice("xyzw"))
        if k < .48: return "float(%s & 255u)" % self.u(d + 1)
        if k < .52: return "float(as_type<half2>(k.u[%d]).%s)" % (r.randrange(12), r.choice("xy"))
        if k < .56: return "m.items[%s & 3u].%s" % (self.u(d + 1), r.choice(["weight", "place.x", "place.y"]))
        if k < .60: return "dot(k.v[%d].%s, float2(%s, 1))" % (r.randrange(4), r.choice(["xy", "zw", "yx"]), self.f(d + 1))
        if k < .66: return "(%s ? %s : %s)" % (self.c(d + 2), self.f(d + 1), self.f(d + 1))
        if k < .72: return "%s(%s)" % (r.choice(["abs", "saturate", "floor", "sqrt", "exp2"]), self.f(d + 1))
        return "(%s %s %s)" % (self.f(d + 1), r.choice("+-**"), self.f(d + 1))

    def body(self, d):
        r, all = self.r, []
        for _ in range(r.randrange(1, 4 if d else 6)):
            k = r.random()
            if d > 3 or k < .28:
                all.append("x%s = %s;" % (r.choice([".x", ".y", ".z", ".w", ""]), self.f()))
            elif k < .34:
                all.append("x = x.%s * k.v[%d] + %s;" % (r.choice(["yzwx", "xyzw", "xxww"]), r.randrange(4), self.f()))
            elif k < .60:
                other = " else {\n%s\n}" % self.body(d + 1) if r.random() < .6 else ""
                all.append("if (%s) {\n%s\n}%s" % (self.c(), self.body(d + 1), other))
            elif k < .70:
                cases = "".join("case %d: {\n%s\n%s}\n" % (n, self.body(d + 1), "break;" if r.random() < .85 else "") for n in r.sample(range(8), r.randrange(2, 5)))
                all.append("switch (%s & 7u) {\n%sdefault: break;\n}" % (self.u(), cases))
            elif k < .78 and self.loops < 2:
                i = self.loops
                self.loops += 1
                inside = self.body(d + 1)
                self.loops -= 1
                all.append("for (uint i%d = 0; i%d < (%s & 3u); i%d++) {\n%s\nx.%s += m.items[i%d].weight * k.f[i%d];\n}" % (i, i, r.choice(["m.count", self.u(1)]), i, inside, r.choice("xyzw"), i, i))
            elif k < .90: # what is set on some ways only
                n = self.names
                self.names += 1
                all.append("float z%d;\nif (%s) z%d = %s;\n%sif (%s) x.%s += z%d;" % (n, self.c(), n, self.f(), "else z%d = %s;\n" % (n, self.f()) if r.random() < .5 else "", self.c(), r.choice("xyzw"), n))
            elif not self.vertex and k < .94:
                all.append("if (%s) discard_fragment();" % self.c())
            else:
                all.append("if (%s) %s" % (self.c(), "{ out.position = float4(x.xy, 0.5, 1); out.colour = x; out.place = x.zw; out.depth = 0; return out; }" if self.vertex else "return x;"))
        return "\n".join(all)


def main():
    seed, count = int(sys.argv[1]), int(sys.argv[2])
    print(HEAD % (seed, count))
    for n in range(count):
        r = random.Random(seed * 1000 + n)
        v, f = Function(r, True), Function(r, False)
        print("vertex Between vertex_%d(uint id [[vertex_id]], constant Kinds &k [[buffer(0)]], constant Items &m [[buffer(1)]])\n{\n"
              "Between in, out;\nin.place = float2(id & 1, id >> 1); in.depth = 0.25 * id;\nfloat4 x = float4(in.place, 0.5, 1);\n%s\n"
              "out.position = x; out.colour = x * %s; out.place = in.place; out.depth = %s;\nreturn out;\n}" % (n, v.body(0), v.f(), v.f()))
        print("fragment float4 fragment_%d(Between in [[stage_in]], constant Kinds &k [[buffer(0)]], constant Items &m [[buffer(1)]])\n{\nfloat4 x = in.colour;\n%s\nreturn x;\n}" % (n, f.body(0)))


main()
