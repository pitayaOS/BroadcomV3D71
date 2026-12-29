#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""coversrandom.py make <folder> <seed> <count> | written <folder> | compare <folder> <run> <run>: random fragment functions that draw over noise (tools/coversrandom.sh, tools/coversrandom.m).
A function has one to four targets of any kind, numbers in a buffer (nothing at all, NaN, infinities, -0 and denormals among them), conditions on its last additions and multiplications, and
now and then a pixel or a sample that it leaves out: by discarding, by its mask, by the alpha, by a depth, by a target that it writes in some ways only or not at all.
Its pass may have a colour more that has no memory, which it touches not at all, reads or gives; and its draws may end before the pass does.
In the environment, for make: ODDNUMBERS=<part of the numbers that are odd, 0.08 if not said>; TAME=1: only functions that ordinary numbers keep ordinary. WIDER=1:
besides, targets that the program blends itself, with all of Metal's factors, a second colour now and then, half floats, functions of another file, function constants, whole numbers that are divided, moved and packed, a texture of 32-bit floats with odd ones among
them, and more kinds of NaN; WITHOUT=<words, by commas>: none of `divisions` (of whole numbers by known ones), `nans`, `blends`, `halves`, `bits` (floats taken as whole numbers), `floats` (targets
of floats and of whole numbers, for which there are no programs for known numbers)."""
import os, random, struct, sys

# name, type in Metal, blends, resolves
FORMATS = [("BGRA8Unorm", "float4", 1), ("BGRA8Unorm", "half4", 1), ("RGBA8Unorm", "half4", 1), ("BGRA8Unorm_sRGB", "float4", 1), ("RGB10A2Unorm", "float4", 1), ("RGBA16Float", "half4", 1), ("RGBA16Float", "float4", 1),
           ("RG11B10Float", "float4", 1), ("R8Unorm", "float", 1), ("RG8Unorm", "float2", 1), ("R16Float", "half", 1), ("RG16Float", "float2", 1), ("R32Float", "float", 0), ("RG32Float", "float2", 0),
           ("RGBA32Float", "float4", 0), ("R8Uint", "uint", 0), ("RGBA8Uint", "uint4", 0), ("RGBA16Uint", "uint4", 0), ("R32Uint", "uint", 0), ("RGBA32Uint", "uint4", 0), ("RG16Sint", "int2", 0), ("RGBA16Unorm", "float4", 0)]
BYTES = {"BGRA8Unorm": 4, "RGBA8Unorm": 4, "BGRA8Unorm_sRGB": 4, "RGB10A2Unorm": 4, "RGBA16Float": 8, "RG11B10Float": 4, "R8Unorm": 1, "RG8Unorm": 2, "R16Float": 2, "RG16Float": 4, "R32Float": 4, "RG32Float": 8,
         "RGBA32Float": 16, "R8Uint": 1, "RGBA8Uint": 4, "RGBA16Uint": 8, "R32Uint": 4, "RGBA32Uint": 16, "RG16Sint": 4, "RGBA16Unorm": 8,
         "BGR10_XR": 4, "BGR10_XR_sRGB": 4, "BGRA10_XR": 8, "BGRA10_XR_sRGB": 8, "RGBA8Snorm": 4, "R8Unorm_sRGB": 1, "RGB9E5Float": 4, "RG16Unorm": 4}
TAME = os.environ.get("TAME", "0") != "0"
WIDER, WITHOUT = os.environ.get("WIDER", "0") != "0", os.environ.get("WITHOUT", "").split(",")
MORE = [("BGR10_XR", "float4", 1), ("BGR10_XR_sRGB", "half4", 1), ("BGRA10_XR", "float4", 1), ("BGRA10_XR_sRGB", "float4", 1), ("RGBA8Snorm", "float4", 1), ("RG16Unorm", "float2", 1), ("RGBA16Unorm", "float4", 1),
        ("R8Unorm_sRGB", "float", 1), ("RGB9E5Float", "float4", 1), ("R32Float", "float", 1), ("RGBA32Float", "float4", 1), ("RGBA16Float", "float4", 1), ("RGB10A2Unorm", "half4", 1)]
ODD = ["0x00000000", "0x80000000", "0x7f800000", "0xff800000", "0x7fc00000", "0x00000001", "0x007fffff", "0x80400000", "0x3f800000", "0xbf800000", "0x00800000", "0x7f7fffff"]
if WIDER and "nans" not in WITHOUT:
    ODD += ["0xffc00000", "0x7fc12345", "0x7f800001"]
if "nans" in WITHOUT:
    ODD = [o for o in ODD if int(o, 16) & 0x7fffffff < 0x7f800000]
if "floats" in WITHOUT:
    FORMATS, MORE = [[f for f in all if not f[0].endswith(("Float", "Uint", "Sint"))] for all in (FORMATS, MORE)]
OUTSIDE = 6  # visible functions of another file that the fragment functions are linked to
WHOLE = ["0", "1", "2", "3", "-1", "-2147483648", "2147483647", "31", "32", "7", "255", "65536", "-7"]


class Function:
    def __init__(self, r):
        self.r, self.inside = r, True

    def number(self):
        return "k[%d]" % self.r.randrange(24)

    def f(self, d=0):
        r, k = self.r, self.r.random()
        if not self.inside and (d > 3 or k < .22):
            return r.choice(["a", "b", "a", "b", self.number(), self.number(), "%.3f" % r.uniform(-2, 2)])
        if d > 3 or k < .22:
            return r.choice(["x.x", "x.y", "x.z", "in.uv.x", "in.uv.y", "t.r", "t.g", self.number(), self.number(), self.number(), "%.3f" % r.uniform(-2, 2)])
        if WIDER and self.inside and r.random() < .22:
            return self.wider(d)
        a, b = self.f(d + 1), self.f(d + 1)
        if k < .62: return "(%s %s %s)" % (a, r.choice("+-**+"), b)
        if k < .74: return "(%s ? %s : %s)" % (self.c(d + 1), a, b)
        if TAME: # nothing that makes a NaN or an infinity of ordinary numbers, and no steps
            return "%s(%s, %s)" % (r.choice(["min", "max"]), a, b) if k < .90 else "%s(%s)" % (r.choice(["saturate", "abs"]), a) if k < .96 else "powr(saturate(%s) + 0.01, 2.2)" % a
        if k < .90: return "%s(%s, %s)" % (r.choice("min max min max step fmod".split()), a, b)
        if k < .96: return "%s(%s)" % (r.choice("saturate abs floor fract sqrt exp2 rint sign".split()), a)
        return "powr(abs(%s), %s)" % (a, b)

    def wider(self, d):
        r, a, b = self.r, self.f(d + 1), self.f(d + 1)
        kinds = ["clamp(%s, %s, %s)" % (a, self.number(), self.number()), "mix(%s, %s, %s)" % (a, b, self.number()), "(%s / %s)" % (a, self.number()), "smoothstep(%s, %s, %s)" % (self.number(), self.number(), a),
                 "fma(%s, %s, %s)" % (a, self.number(), b), "float(%s)" % self.i(d + 1), "sqrt(abs(%s))" % self.number(), "log2(abs(%s))" % a, "precise::max(%s, %s)" % (a, self.number()), "wide.%s" % r.choice("xyzw"),
                 "(%s * %s + %s * %s)" % (a, self.number(), a, self.number()), "((%s * %s) * %s)" % (a, self.number(), self.number()), "((%s + %s) - %s)" % (a, self.number(), self.number()), "ceil(%s)" % a,
                 "outside%d(%s, %s, k, n)" % (r.randrange(OUTSIDE), a, b), "(%s * by)" % a, "(times > 2 ? %s : %s)" % (a, self.number()), "min(max(%s, %s), %s)" % (a, self.number(), self.number()), "powr(abs(%s), %s)" % (self.number(), a), "copysign(%s, %s)" % (a, self.number())]
        if "halves" not in WITHOUT:
            kinds += ["float(half(%s) * half(%s))" % (a, self.number()), "float(half(%s) + half(%s))" % (self.number(), b), "float(half(%s))" % self.number(), "float(min(half(%s), half(%s)))" % (a, self.number())]
        if "bits" not in WITHOUT:
            kinds += ["as_type<float>(as_type<int>(%s) %s %s)" % (a, r.choice("&|^"), self.i(d + 1)), "float(as_type<uint>(%s) >> 20)" % a]
        return r.choice(kinds)

    def i(self, d=0):
        """A whole number"""
        r = self.r
        if d > 4 or r.random() < .35:
            return r.choice(["n[0]", "n[1]", "n[2]", "n[3]", "int(in.at.x)", "int(%s)" % self.number(), "%d" % r.randrange(-3, 40), "int(clamp(%s, -9.0, 99.0))" % self.f(d + 1)])
        a, b = self.i(d + 1), self.i(d + 1)
        kinds = ["(%s + %s)", "(%s - %s)", "(%s * %s)", "min(%s, %s)", "(%s & %s)", "(%s << %s)", "(%s >> %s)", "int(uint(%s) >> uint(%s))", "mulhi(%s, %s)", "addsat(%s, %s)", "subsat(%s, %s)", "int(short(%s) * short(%s))",
                 "int(uchar(%s) + char(%s))", "int(abs(%s) + clz(%s))", "int(popcount(%s) - ctz(%s))", "(%s < %s ? 5 : 9)", "int(absdiff(%s, %s))", "int(rotate(%s, %s))"]
        if "divisions" not in WITHOUT:
            kinds += ["(%s / %s)", "(%s %% %s)", "int(uint(%s) / uint(%s))", "int(uint(%s) %% uint(%s))"]
        return r.choice(kinds) % (a, b)

    def c(self, d=0):
        r, k = self.r, self.r.random()
        if k < .75: return "(%s %s %s)" % (self.f(d + 1), r.choice("< > <= >=".split()), self.f(d + 1))
        if k < .85: return "(n[%d] %s %d)" % (r.randrange(4), r.choice(["==", "!=", "<"]), r.randrange(4))
        return "(%s %s %s)" % (self.c(d + 1), r.choice(["&&", "||"]), self.c(d + 1)) if d < 3 else "(x.x < x.y)" if self.inside else "(a < b)"

    def body(self, targets, extra):
        r, out = self.r, []
        for _ in range(r.randrange(2, 6)):
            k = r.random()
            if k < .5: out.append("x.%s = %s;" % (r.choice("xyz"), self.f()))
            elif k < .7: out.append("if %s { x.%s = %s; } else { x.%s = %s; }" % (self.c(), r.choice("xyz"), self.f(), r.choice("xyz"), self.f()))
            elif k < .8: out.append("for (int i = 0; i < 3; i++) { x[i] = x[i] %s %s ? x[i] * %s : x[i] + %s; }" % (r.choice("<>"), self.number(), self.number(), self.number()))
            elif k < .9: out.append("x = %s ? x.zxy : x * float3(%s, %s, %s);" % (self.c(), self.number(), self.number(), self.number()))
            else: out.append("x = x.x * float3(k[0], k[1], k[2]) + x.y * float3(k[3], k[4], k[5]) + x.z * float3(k[6], k[7], k[8]) + float3(k[9], k[10], k[11]);")
        drops = "%s && %s" % (self.c(), r.choice(["in.uv.x > 0.4", "in.uv.y < 0.7", "(int(in.at.x) & 7) == 3", "n[1] == 1"]))
        if extra == "drops": out.insert(r.randrange(len(out) + 1), "if (%s) { discard_fragment(); }" % drops)
        if extra == "drops-returns": out.insert(r.randrange(len(out) + 1), "if (%s) { discard_fragment(); return o; }" % drops)
        if extra == "returns": out.insert(r.randrange(len(out) + 1), "if (%s) { return o; }" % drops)
        for i, (format, type_, _) in enumerate(targets):
            n = int(type_[-1]) if type_[-1].isdigit() else 1
            whole = type_.rstrip("1234") in ("uint", "int")
            parts = []
            for c in range(n):
                e = r.choice(["x.%s" % "xyz"[c % 3], self.f(2), "x.%s + (%s ? %s : 0)" % ("xyz"[c % 3], self.c(2), self.number()), "(%s ? x.%s : -x.%s)" % (self.c(2), "xyz"[c % 3], "xyz"[c % 3]),
                              "%s ? x.%s * %s : x.%s + %s" % (self.c(2), "xyz"[c % 3], self.number(), "xyz"[c % 3], self.number())])
                e = "clamp(%s, -100.0f, 100.0f)" % e if whole else e
                parts.append("%s(%s)" % (type_.rstrip("1234") if n > 1 else type_, "int(%s)" % e if whole else e))
            out.append("o.c%d = %s;" % (i, "%s(%s)" % (type_, ", ".join(parts)) if n > 1 else parts[0]))
        if extra == "mask": out.append("o.mask = %s ? %d : 15;" % (drops, r.choice([0, 0, 1, 7])))
        if extra == "depth": out.append("o.depth = %s ? 0.75 : 0.25;" % drops)
        return out


def make(folder, seed, count):
    r, more = random.Random(seed), random.Random(seed + 1000000)
    text = ["#include <metal_stdlib>", "using namespace metal;", "struct V { float4 at [[position]]; float2 uv; };",
            "vertex V corners(uint i [[vertex_id]], constant float4 *p [[buffer(0)]]) { return {float4(p[i].xy, 0.5, 1), p[i].zw}; }"]
    if WIDER:
        text += ["constant float by [[function_constant(0)]];", "constant int times [[function_constant(1)]];"] + ["[[visible]] float outside%d(float a, float b, constant float *k, constant int *n);" % i for i in range(OUTSIDE)]
        linked = ["#include <metal_stdlib>", "using namespace metal;"]
        for i in range(OUTSIDE):
            e = Function(r)
            e.inside = False
            linked.append("[[visible]] float outside%d(float a, float b, constant float *k, constant int *n) { return %s; }" % (i, e.f(1)))
        open(folder + "/linked.metal", "w").write("\n".join(linked) + "\n")
    cases = []
    for i in range(count):
        n = r.choice([1, 1, 1, 1, 2, 2, 3, 4])
        targets = []
        while len(targets) < n:
            t = r.choice(MORE if WIDER and r.random() < .5 else FORMATS)
            if sum(BYTES[u[0]] for u in targets + [t]) <= 32: targets.append(t)
            elif len(targets) >= 1: break
        extra = r.choice(["none"] * 7 + ["drops", "drops-returns", "returns", "mask", "depth", "reads", "alpha"])
        four = r.random() < .2 and all(t[2] for t in targets) or extra == "alpha" and all(t[2] for t in targets)
        if extra == "alpha" and (not four or not targets[0][1].endswith("4")): extra = "none"
        state = {"samples": 4 if four else 1, "extra": extra, "blend": int(targets[0][2] and r.random() < .08), "mask": r.choice([15] * 12 + [7, 1, 0]), "which": r.randrange(len(targets)),
                 "test": r.choice([0] * 8 + [1, 2]) if extra != "depth" else 1, "shape": r.choice([0, 0, 0, 1, 2, 3]), "draws": r.choice([1, 1, 2])}
        idle = more.choice(["none", "none", "idle", "idle", "read", "given"]) if sum(BYTES[t[0]] for t in targets) <= 28 else "none"
        ends = int(more.random() < .4)
        factors = ""
        second = False
        if WIDER and "blends" not in WITHOUT and targets[0][2] and r.random() < .5:
            state["blend"] = 1
            second = len(targets) == 1 and extra == "none" and targets[0][1].endswith("4") and r.random() < .2 and idle == "none"
            pick = lambda: r.choice([0, 1, 1, 2, 3, 4, 4, 5, 5, 5, 6, 7, 8, 9, 10] + ([15, 16, 17, 18] if second else []))
            factors = ",".join(str(k) for k in [r.choice([0, 0, 0, 1, 2, 3, 4]), pick(), pick(), r.choice([0, 0, 0, 1, 2, 3, 4]), pick(), pick()])
        elif WIDER:
            state["blend"] = 0
        body = Function(r).body(targets, extra)
        if idle == "read": body.insert(0, "x += idle.xyz;")
        if idle == "given": body.insert(0, "o.idle = float4(in.uv, 0, 1);")
        name = "f%d_%d" % (seed, i)
        text.append("struct O%s { %s%s%s };" % (name, " ".join("%s c%d [[color(%d)%s]];" % (t[1], k, k, ", index(0)" if second else "") for k, t in enumerate(targets)) + (" %s d0 [[color(0), index(1)]];" % targets[0][1] if second else ""), " uint mask [[sample_mask]];" if extra == "mask" else "", (" float depth [[depth(any)]];" if extra == "depth" else "") + (" float4 idle [[color(%d)]];" % len(targets) if idle == "given" else "")))
        reads = (", %s was [[color(0)]]" % targets[0][1] if extra == "reads" else "") + (", float4 idle [[color(%d)]]" % len(targets) if idle == "read" else "")
        if second:
            body.append("o.d0 = %s(%s);" % (targets[0][1], ", ".join(Function(r).f(2) for _ in range(4))))
        # (a target that no way writes has what `o` starts with: noughts, or what was there)
        text.append("fragment O%s %s(V in [[stage_in]], constant float *k [[buffer(1)]], constant int *n [[buffer(2)]], texture2d<float> tex [[texture(0)]],%s sampler s [[sampler(0)]]%s) {\n    O%s o = {};%s\n    const float4 t = tex.sample(s, in.uv);%s\n"
                    "    float3 x = float3(t.r, t.g, in.uv.x);\n    %s\n    %sreturn o;\n}" % (name, name, " texture2d<float> tall [[texture(1)]]," if WIDER else "", reads, name, " o.mask = 15;" if extra == "mask" else " o.depth = 0.25;" if extra == "depth" else "", " const float4 wide = tall.read(uint2(in.at.xy) & 31);" if WIDER else "", "\n    ".join(body),
                    "if (in.uv.x > 0.5) { o.c0 = was; }\n    " if extra == "reads" else ""))
        numbers = []
        for _ in range(24):
            k = r.random()
            numbers.append(r.choice(ODD) if k < float(os.environ.get("ODDNUMBERS", ".08")) else "0x00000000" if k < .25 else "0x3f800000" if k < .35 else hex(struct.unpack("<I", struct.pack("<f", r.uniform(-2, 2)))[0]))
        cases.append(" ".join([name, str(state["samples"]), extra, str(state["blend"]), str(state["mask"]), str(state["which"]), str(state["test"]), str(state["shape"]), str(state["draws"]),
                               ",".join(t[0] for t in targets), ",".join(numbers), ",".join(r.choice(WHOLE) if WIDER else str(r.randrange(4)) for _ in range(4)), idle, str(ends), factors or "-"]))
    open(folder + "/covers.metal", "w").write("\n".join(text) + "\n")
    open(folder + "/cases.txt", "w").write("\n".join(cases) + "\n")


# Functions written by hand, each with one thing that a number put in beforehand may change. (`tall` has every seventh number infinite, none, a zero with a sign or subnormal.)
INFINITE, LESS, NONE, MINUS = "0x7f800000", "0xff800000", "0x7fc00000", "0x80000000"
WRITTEN = [
    # what must come out the same and be shorter: matrices, curves, choices
    ("matrix", "y = float3x3(float3(k[12], k[13], k[14]), float3(k[15], k[16], k[17]), float3(k[18], k[19], k[20])) * x;", [1.0, 1.0, 1.0, 0.0, -.1873, 1.8556, 1.5748, -.4681, 0.0], 0),
    ("curve", "y = select(powr((x + k[12]) / k[13], float3(k[14])), x / k[15], x <= k[16]);", [.055, 1.055, 2.4, 12.92, .04045], 0),
    ("quantizer", "y = powr(max(powr(abs(x), float3(1 / k[12])) - k[13], 0) / (k[14] - k[15] * powr(abs(x), float3(1 / k[12]))), float3(1 / k[16]));", [78.84375, .8359375, 18.8515625, 18.6875, .1593017578125], 0),
    ("halves", "y = float3(half3(half3(x) * half3(k[12], k[13], k[14])) + half3(k[15], k[16], k[17]));", [.5, 1.0, 3.05e-5, 0.0, .1, 1e-7], 0),
    ("limits", "y = 1 / clamp(-fract(x) * 0.0, k[12], k[13]) + clamp(x, k[12], k[13]);", [0.0, 1.0], 0),
    # blending that the program does (10 bits of an extended range, 32-bit floats): what is added behind the function, with a known opacity
    ("opacity", "y = x * k[12] * k[13];", [.37, .7], 1),
    # a known 0 in a dot product, where the picture is infinite
    ("dot", "y = float3(dot(float2(k[12], k[13]), wide.xy), dot(float3(k[14], k[15], k[16]), wide.xyz), dot(float4(k[14], k[15], k[16], k[17]), wide)) + x;", [1.0, 0.0, 1.0, 0.0, 1.5748, .1], 0),
    ("dotnought", "y = float3(dot(float2(k[12], k[13]), wide.xy)) + x;", [0.0, 0.0], 0),
    # an infinite number that is known: min(c + a, c + b) is no c + min(a, b)
    ("leastsum", "const float3 a = k[12] + x, b = k[12] + log2(floor(x * 0.5)); y = min(a, b);", [INFINITE], 0),
    ("greatestsum", "const float3 a = k[12] + x, b = k[12] - log2(floor(x * 0.5)); y = max(a, b);", [LESS], 0),
    # an operation on bits that a rule makes one of floats: it says nothing of infinities, and a known 0 to divide by gives one
    ("magnitude", "y = min(copysign(k[12] / k[13], k[14]), x);", [-.327, 0.0, 0.0], 0),
    # a known colour, which the compiler makes halves of by itself: another processor's rounding shows with ODD=32
    ("evencolour", "y = float3(k[12], k[13], powr(abs(x.z), k[14]) + exp2(x.x * k[14]) + powr(abs(x.y), k[15]));", [.1, .3, 2.2, 1.7], 0),
    # whole numbers by a known 0, and the least one by -1
    ("division", "y = float3(int3(in.at.x, in.at.y, 7) / int3(n[0], n[0], n[2])) * 0.01;", [], 0),
    ("remainder", "y = float3(uint3(in.at.x, in.at.y, 7) % uint3(n[0], n[3], n[3])) * 0.01;", [], 0),
    ("leastdivided", "y = float3(n[1] / n[2], n[1] % n[2], n[3]) * 1e-10 + x;", [], 0),
    # comparisons of zeros and of subnormal numbers
    ("zeros", "y = x + (k[12] < k[13] ? 0.2 : 0.0) + (k[12] == k[13] ? 0.4 : 0.0);", [MINUS, 0.0], 0),
    ("small", "y = x + (k[12] > 0 ? 0.2 : 0.0) + (k[12] * k[13] > 0 ? 0.4 : 0.0);", ["0x00000100", 0.25], 0),
    # the sign and the digits of what is no number: seen in targets of floats alone
    ("nonesign", "y = sqrt(x - 2) * float3(k[12], k[13], k[14]);", [-1.0, -1.0, -1.0], 0),
    ("nonesigns", "y = (sqrt(x - 2) * k[12]) * float3(k[13], k[14], x.z);", [-1.0, .5, 1.7], 0),
    ("nonebits", "y = select(abs(x), float3(k[12]), x > 0.3) + float3(k[13]) + float3(0, 0, k[12] * k[14]);", ["0x7fc12345", 0.0, -1.0], 0)]


def written(folder):
    """These, for four kinds of targets, without blending, blended by the colour's alpha, and with a colour that has its alpha in it already"""
    text = ["#include <metal_stdlib>", "using namespace metal;", "struct V { float4 at [[position]]; float2 uv; };",
            "vertex V corners(uint i [[vertex_id]], constant float4 *p [[buffer(0)]]) { return {float4(p[i].xy, 0.5, 1), p[i].zw}; }",
            "static float3 mixed(float3 x, constant float *k) { return x.x * float3(k[0], k[1], k[2]) + x.y * float3(k[3], k[4], k[5]) + x.z * float3(k[6], k[7], k[8]) + float3(k[9], k[10], k[11]); }"]
    cases = []
    for format in "BGRA8Unorm", "BGR10_XR", "RGBA16Float", "RGBA32Float":
        for factors in "-", "0,4,5,0,4,5", "0,1,5,0,1,5":
            for what, code, own, opaque in WRITTEN:
                name = f"{what}_{len(cases)}"
                text.append(f"fragment float4 {name}(V in [[stage_in]], constant float *k [[buffer(1)]], constant int *n [[buffer(2)]], texture2d<float> tex [[texture(0)]], texture2d<float> tall [[texture(1)]], "
                            f"sampler s [[sampler(0)]]) {{ const float4 t = tex.sample(s, in.uv), wide = tall.read(uint2(in.at.xy) & 31); float3 x = mixed(mixed(float3(t.r, t.g, in.uv.x), k), k + 1), y; "
                            f"{code} return float4(y, {'k[13]' if opaque else 'x.y'}); }}")
                k = ([1.0, 1.0, 1.0, 0.0, -.187, 1.8556, 1.5748, -.468, 0.0, .013, .021, .017] + own + [.31] * 12)[:24]
                k = [x if isinstance(x, str) else hex(struct.unpack("<I", struct.pack("<f", x))[0]) for x in k]
                cases.append(f"{name} 1 none {int(factors != '-')} 15 0 0 0 1 {format} {','.join(k)} 0,-2147483648,-1,3 none 0 {factors}")
    open(folder + "/covers.metal", "w").write("\n".join(text) + "\n")
    open(folder + "/cases.txt", "w").write("\n".join(cases) + "\n")


def pictures(path):
    found, data, at = {}, open(path, "rb").read(), 0
    while at + 68 <= len(data):
        name, length = data[at:at + 64].rstrip(b"\0").decode(), int.from_bytes(data[at + 64:at + 68], "little")
        found[name] = data[at + 68:at + 68 + length]
        at += 68 + length
    return found


def compare(folder, one, other):
    cases = {line.split()[0]: line.split() for line in open(folder + "/cases.txt")}
    a, b = pictures(f"{folder}/{one}.pictures"), pictures(f"{folder}/{other}.pictures")
    wrong = 0
    if a.keys() != b.keys() or not a:
        print(f"FAILED: {len(a)} and {len(b)} pictures")
        wrong = 1
    for name in a:
        if name in b and a[name] != b[name]:
            wrong += 1
            f, k = name.split("/")
            format = cases[f][9].split(",")[int(k)]
            bytes_ = BYTES[format]
            bad = [i for i in range(0, len(a[name]), bytes_) if a[name][i:i + bytes_] != b[name][i:i + bytes_]]
            most = max((abs(p - q) for p, q in zip(a[name], b[name])), default=0)
            if wrong <= int(os.environ.get("SHOWN", "12")):
                print(f"{name}: {len(bad)} pixels differ, first {a[name][bad[0]:bad[0] + bytes_].hex()} and {b[name][bad[0]:bad[0] + bytes_].hex()}; most in a byte {most}; {format}, {' '.join(cases[f][1:9])}")
    print(f"{one} and {other}: {len(a)} pictures of {len(cases)} functions, {wrong} differ")
    return wrong != 0


if __name__ == "__main__":
    if sys.argv[1] == "make":
        make(sys.argv[2], int(sys.argv[3]), int(sys.argv[4]))
    elif sys.argv[1] == "written":
        written(sys.argv[2])
    else:
        sys.exit(compare(*sys.argv[2:5]))
