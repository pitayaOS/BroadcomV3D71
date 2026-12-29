#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""fuzz.py make <folder> <seed> <count> | compare <folder>: random kernels, each once on this Mac's GPU and once on a V3D (tools/fuzz.sh).
Integers of every width, vectors, arrays and pointers of the function's own, called functions, threadgroup memory with barriers, atomics and
stores in branches, under random control flow. GROUPED=1 in the environment, for make: kernels named g<seed>_<n> with what SIMD groups do together as well, under
the same control flow, for up to 1,024 threads in a threadgroup (compiler/fold.c). Nothing in them is left open by Metal: shifts and places are masked, nothing is divided by 0,
floats hold whole numbers that they have exactly, every loop has an end that no other number can move. So the GPUs must agree in each bit."""
import re, os, random, struct, sys

INTS = {"uint": 32, "int": 32, "ushort": 16, "short": 16, "uchar": 8, "char": 8, "ulong": 64, "long": 64}
CONSTANTS = [0, 1, 2, 3, 5, 7, 10, 31, 100, 255, 256, 1000, 0x7fff, 0x8000, 0xffff, 0x10001, 0xffffff, 0x1000000, 0x7fffffff, 0x80000000, 0xffffffff]
SHAPES = [((64, 1, 1), (64, 1, 1)), ((20, 1, 1), (20, 1, 1)), ((40, 1, 1), (5, 1, 1)), ((24, 16, 1), (8, 8, 1)), ((28, 10, 1), (7, 5, 1)), ((10, 8, 6), (5, 4, 3)),
          ((96, 4, 1), (16, 4, 1)), ((256, 1, 1), (256, 1, 1)), ((66, 2, 1), (33, 2, 1)), ((9, 3, 1), (1, 1, 1)), ((17, 1, 1), (17, 1, 1)), ((32, 16, 1), (16, 16, 1)), ((62, 1, 1), (31, 1, 1))]
LOOSE = [((21, 1, 1), (64, 1, 1)), ((13, 9, 7), (5, 4, 3)), ((100, 7, 1), (16, 4, 1)), ((300, 1, 1), (256, 1, 1)), ((5, 5, 5), (6, 6, 6))]    # without barriers only

class Kernel:
    def __init__(self, r, name, barriers):
        self.r, self.name, self.barriers = r, name, barriers
        self.functions, self.depth, self.budget, self.count, self.inside = [], 0, r.randrange(14, 34), 0, False
    def new(self):
        self.count += 1
        return self.count
    # an expression of 32 bits without a sign; everything else is made of it and becomes it again
    def u(self, d=0):
        r, k = self.r, self.r.random()
        if d > 3 or k < .3:
            leaf = r.choice(["v%d" % r.randrange(4)] * 5 + ["%#xu" % r.choice(CONSTANTS + [r.getrandbits(32)])] * 2 + ["index", "place", "w.%s" % r.choice("xyzw"), "uint(h)", "uint(b)", "own"])
            return leaf if leaf != "own" else "own[%s & 7u]" % (self.u(d + 2) if d < 3 else "v%d" % r.randrange(4))
        if k < .38: return "in[%s & 255u]" % self.u(d + 1)
        if k < .43: return "co[%s & 255u]" % self.u(d + 1)
        if k < .70: return "(%s %s %s)" % (self.u(d + 1), r.choice("+ + - * * & | ^".split()), self.u(d + 1))
        if k < .75: return "(%s %s (%s & 31u))" % (self.u(d + 1), r.choice(["<<", ">>"]), self.u(d + 1))
        if k < .79: return "(%s %s ((%s & %#xu) + 1u))" % (self.u(d + 1), r.choice("/%"), self.u(d + 1), r.choice([7, 255, 0xffff, 0x7fffffff]))
        if k < .84: return "%s(%s, %s)" % (r.choice("min max mulhi absdiff addsat subsat hadd rhadd rotate".split()), self.u(d + 1), self.u(d + 1))
        if k < .87: return "%s(%s)" % (r.choice("clz ctz popcount reverse_bits".split()), self.u(d + 1))
        if k < .90: return "(%s ? %s : %s)" % (self.c(d + 1), self.u(d + 1), self.u(d + 1))
        if k < .97: return self.other(d + 1)
        return "%s(%s, %du, %du)" % ("extract_bits", self.u(d + 1), r.randrange(0, 17), r.randrange(1, 16))
    def other(self, d):     # by way of another type
        r = self.r; k = r.random()
        if k < .55:
            t = r.choice(list(INTS)); w = INTS[t]; sign = t in ("int", "short", "char", "long")
            a = "%s(%s)" % (t, self.u(d)); b = "%s(%s)" % (t, self.u(d))
            if w == 64: a = "((%s << 32) ^ %s)" % (("ulong(%s)" % self.u(d)) if not sign else "long(ulong(%s) << 1)" % self.u(d), a) if r.random() < .5 and not sign else a
            op = r.choice(["+", "-", "*", "&", "^", ">>", "<", "min", "max", "/"] + (["mulhi", "addsat", "subsat"] if w < 64 else []))
            if op in ("min", "max", "mulhi", "addsat", "subsat"): e = "%s(%s, %s)" % (op, a, b)
            elif op == ">>": e = "(%s >> %d)" % (a, r.randrange(w))
            elif op == "/": e = "(%s / %s((%s & 63u) + 1u))" % (a, t, self.u(d))
            elif op == "<": e = "(%s < %s)" % (a, b)
            elif sign and w >= 32: e = "(as_type<%s>(%s(%s) %s %s(%s)))" % (t, "u" + t, a, op, "u" + t, b)
            else: e = "%s(%s %s %s)" % (t, a, op, b)
            return "uint(ulong(%s) >> 32)" % e if w == 64 and op != "<" and r.random() < .5 else "uint(%s)" % e
        if k < .75:         # floats that are whole numbers
            f = r.choice(["float(%s & 0xfffu)", "float(int(%s & 0x7ffu) - 900)", "half(%s & 31u)"]); half = f[0] == "h"
            g = "half(%s & 15u)" if half else "float(%s & 0x3ffu)"
            e = "(%s %s %s)" % (f % self.u(d), r.choice("+-*"), g % self.u(d))
            e = r.choice(["%s", "abs(%s)", "floor(%s)", "max(%%s, %s)" % ("3.0h" if half else "3.0f"), "min(%%s, %s)" % ("64.0h" if half else "4000.0f")]) % e
            return "uint(int(%s))" % e
        if k < .9:
            n = r.choice([2, 3, 4]); t = r.choice(["uint", "ushort", "uchar"]); e = "%s%d(%s, %s)" % (t, n, ", ".join("%s(%s)" % (t, self.u(d + 1)) for _ in range(n - 1)), "%s(%s)" % (t, self.u(d + 1)))
            return "uint((%s %s %s%d(%s(%s))).%s)" % (e, r.choice("+*^"), t, n, t, self.u(d + 1), "xyzw"[r.randrange(n)])
        t, n = r.choice([("ushort2", 2), ("uchar4", 4), ("short2", 2)])
        return "uint(as_type<%s>(%s)[%s & %du])" % (t, self.u(d), self.u(d + 1), n - 1)
    def c(self, d=0):
        r, k = self.r, self.r.random()
        if k < .5: return "((%s & %du) %s %du)" % (self.u(d + 1), r.choice([1, 3, 7, 15]), r.choice(["<", ">=", "==", "!="]), r.choice([0, 1, 2, 4]))
        if k < .65: return "(%s %s %s)" % (self.u(d + 1), r.choice(["<", ">=", "==", "!="]), self.u(d + 1))
        if k < .75: return "(int(%s) %s int(%s))" % (self.u(d + 1), r.choice(["<", ">="]), self.u(d + 1))
        if k < .8: return "b"
        if k < .85: return "%s(w %s %s)" % (r.choice(["any", "all"]), r.choice(["==", "<", ">"]), "uint4(%s)" % self.u(d + 1))
        if d > 2: return "(index & 1u) == 0u"
        return "(%s %s %s)" % (self.c(d + 1), r.choice(["&&", "||"]), self.c(d + 1))
    def simple(self):
        r, k = self.r, self.r.random()
        if k < .5: return ["v%d %s= %s;" % (r.randrange(4), r.choice(["", "", "", "+", "*", "^", "-"]), self.u())]
        if k < .58: return ["w = %s;" % r.choice(["w.wzyx * %s" % self.u(1), "uint4(%s, %s, w.xy)" % (self.u(1), self.u(1)), "w ^ (w.yzwx >> 3u)", "select(w, w + %s, w > %s)" % (self.u(1), self.u(2))])]
        if k < .63: return ["w[%s & 3u] = %s;" % (self.u(1), self.u(1))]
        if k < .68: return ["h = ushort(%s);" % self.u(1)]
        if k < .72: return ["b = %s;" % self.c(1)]
        if k < .84: return ["own[%s & 7u] %s= %s;" % (self.u(1), r.choice(["", "", "+", "^"]), self.u(1))]
        if k < .88: return ["*(%s ? &v%d : &own[%s & 7u]) = %s;" % (self.c(1), r.randrange(4), self.u(2), self.u(1))]
        if self.inside: return ["v%d ^= %s;" % (r.randrange(4), self.u())]
        if k < .95: return ["out[place * 2 + 1][%s & 3u] = %s;" % (self.u(1), self.u(1))]
        return ["atomic_fetch_%s_explicit(&sum[%d + (%s & 7u)], %s, memory_order_relaxed);" % ((lambda n: (["add", "xor", "max", "or"][n], 8 * n))(r.randrange(4)) + (self.u(1), self.u(1)))]
    def block(self, n):
        out = []
        for _ in range(n): out += self.statement()
        return ["    " + l for l in out]
    def statement(self):
        r = self.r; self.budget -= 1; k = r.random()
        if self.budget < 0 or self.depth > 3 or k < .45: return self.simple()
        self.depth += 1
        try:
            if k < .66:
                out = ["if (%s) {" % self.c()] + self.block(r.randrange(1, 4))
                if r.random() < .5: out += ["} else {"] + self.block(r.randrange(1, 4))
                return out + ["}"]
            if k < .82:
                n, turns = self.new(), r.randrange(2, 9)
                b = self.block(r.randrange(1, 4))
                for _ in range(r.randrange(0, 3)): b.insert(len(b) if r.random() < .3 else 0, "    if (%s) { %s %s; }" % (self.c(1), " ".join(self.simple()) if r.random() < .5 else "", r.choice(["break", "break", "continue"])))
                kind = r.random()
                if kind < .7: return ["for (uint k%d = 0; k%d < %du%s; k%d++) {" % (n, n, turns, " && %s" % self.c(1) if r.random() < .5 else "", n)] + b + ["    v%d += k%d;" % (r.randrange(4), n), "}"]
                return ["{ uint k%d = 0;" % n, "do {"] + b + ["} while (++k%d < %du && %s); v%d ^= k%d; }" % (n, turns, self.c(1), r.randrange(4), n)]
            if k < .9:
                out = ["switch (%s & 3u) {" % self.u(1)]
                for n in range(3): out += ["case %d: {" % n] + self.block(r.randrange(1, 3)) + ["}" + (" break;" if n == 2 or r.random() < .6 else " [[fallthrough]];")]
                out += ["default: {"] + self.block(1) + ["} break;", "}"]
                return out
            if not self.inside:
                self.inside = True
                n = len(self.functions); self.functions.append(None)
                b = self.block(r.randrange(1, 4)) + ["    if (%s) return v%d;" % (self.c(1), r.randrange(4))] + self.block(r.randrange(1, 3))
                self.functions[n] = b; self.inside = False
                return ["v%d = %s_f%d(in, co, index, place, own, v%d, %s, %s);" % (r.randrange(4), self.name, n, r.randrange(4), self.u(1), self.u(1))]
            return self.simple()
        finally:
            self.depth -= 1
    def text(self):
        r = self.r; body = []
        for _ in range(r.randrange(4, 9)):
            body += self.statement()
            if self.barriers and r.random() < .5:
                body.append("shared[index] = v%d; threadgroup_barrier(mem_flags::mem_threadgroup); v%d ^= shared[(index * %du + %du) %% count]; threadgroup_barrier(mem_flags::mem_threadgroup);"
                            % (r.randrange(4), r.randrange(4), r.randrange(1, 8), r.randrange(64)))
        out = []
        for n, b in enumerate(self.functions):
            out += ["[[gnu::noinline]] static uint %s_f%d(device const uint *in, constant uint *co, uint index, uint place, thread uint *own, thread uint &v0, uint v1, uint v2)" % (self.name, n),
                    "{", "    uint v3 = v0 ^ v1; uint4 w = uint4(v0, v1, v2, place); ushort h = ushort(v1); bool b = v2 & 1; (void)w; (void)h; (void)b; (void)in; (void)co;"] + b + ["    return v0 ^ v1 * 3u ^ v2 << 7 ^ v3 ^ w.x ^ h ^ uint(b);", "}"]
        out += ["kernel void %s(device const uint *in [[buffer(0)]], device uint4 *out [[buffer(1)]], constant uint *co [[buffer(2)]], device atomic_uint *sum [[buffer(3)]], threadgroup uint *shared [[threadgroup(0)]]," % self.name,
                "    uint3 at [[thread_position_in_grid]], uint3 grid [[threads_per_grid]], uint3 size [[threads_per_threadgroup]], uint index [[thread_index_in_threadgroup]])", "{",
                "    const uint place = at.x + grid.x * (at.y + grid.y * at.z), count = size.x * size.y * size.z; (void)count; (void)shared; (void)sum;",
                "    uint v0 = in[place & 255], v1 = in[(place + 64) & 255], v2 = place, v3 = 1, own[8]; uint4 w = uint4(v0, v1, 7, place); ushort h = ushort(v0 >> 5); bool b = v1 & 1;",
                "    for (uint k = 0; k < 8; k++) own[k] = v0 * k + v1;"]
        out += ["    " + l for l in body]
        return "\n".join(out + ["    out[place * 2] = uint4(v0, v1, v2, v3) ^ w;", "    out[place * 2 + 1].x += own[place & 7] ^ own[(v0 + 3) & 7] ^ h ^ uint(b) << 20;", "}"]) + "\n"

# with barriers only where each threadgroup is whole
GROUPS = [((64, 1, 1), (64, 1, 1)), ((128, 1, 1), (32, 1, 1)), ((96, 1, 1), (48, 1, 1)), ((40, 1, 1), (20, 1, 1)), ((256, 1, 1), (256, 1, 1)), ((66, 1, 1), (33, 1, 1)), ((512, 1, 1), (512, 1, 1)),
          ((1024, 1, 1), (1024, 1, 1)), ((600, 1, 1), (300, 1, 1)), ((64, 8, 1), (32, 16, 1)), ((16, 16, 2), (16, 16, 2)), ((21, 1, 1), (64, 1, 1)), ((700, 1, 1), (512, 1, 1)), ((130, 1, 1), (100, 1, 1)),
          ((8, 8, 1), (8, 8, 1)), ((17, 1, 1), (17, 1, 1))]

class Grouped(Kernel):
    """Of what a SIMD group does, that which says something of the threads that are there now stands anywhere; what names another thread stands where all are there.
    simd_is_first() is left out, which an M4 Max gives once for a whole loop, and so are division, which it does wrong for 0xffffffff,
    and the counts of bits, for which it forgets the upper half of a short that became a uint."""
    def together(self):
        r = self.r; a, c = self.u(1), self.c(1)
        return r.choice(["simd_%s(%s)" % (r.choice("sum min max xor or and prefix_exclusive_sum prefix_inclusive_sum broadcast_first".split()), a), "simd_%s(%s | 1u)" % (r.choice(["product", "prefix_inclusive_product"]), a),
                         "uint(simd_%s(%s))" % (r.choice(["all", "any"]), c), "uint(ulong(simd_vote::vote_t(simd_ballot(%s))))" % c, "uint(ulong(simd_vote::vote_t(simd_active_threads_mask())))",
                         "simd_sum(uint3(%s, v1, v2)).%s" % (a, r.choice("xyz")), "uint(simd_max(int(%s)))" % a, "uint(simd_min(ushort(%s)))" % a])
    def simple(self):
        return ["v%d %s= %s;" % (self.r.randrange(4), self.r.choice(["", "^", "+"]), self.together())] if self.r.random() < .22 else super().simple()
    def statement(self):
        out = super().statement(); r = self.r
        if self.depth == 0 and not self.inside:     # all threads are there
            k, x, y = r.random(), r.randrange(4), r.randrange(4)
            if k < .3: out.append("v%d ^= simd_shuffle(v%d, ushort((lane + %du) %% there));" % (x, y, r.randrange(32)))
            elif k < .4: out.append("v%d += (lane ^ 1u) < there ? simd_shuffle_xor(v%d, 1) : 0u;" % (x, y))
            elif k < .5: out.append("v%d ^= lane * 77u + group * 1001u + groups * 13u + width;" % x)
            elif k < .6: out.append("v%d ^= simd_broadcast(v%d, 0);" % (x, y))
        return out
    def text(self):
        text = super().text().replace("kernel void", "[[max_total_threads_per_threadgroup(1024)]] kernel void").replace(", threadgroup uint *shared [[threadgroup(0)]],", ",") \
            .replace("uint index [[thread_index_in_threadgroup]])\n{", "uint index [[thread_index_in_threadgroup]],\n    uint lane [[thread_index_in_simdgroup]], uint group [[simdgroup_index_in_threadgroup]], "
                     "uint groups [[simdgroups_per_threadgroup]], uint width [[threads_per_simdgroup]])\n{\n    threadgroup uint shared[1024]; const uint there = simd_sum(1u); (void)there;")
        return re.sub(r"\b(popcount|clz|ctz)\(", "reverse_bits(", text.replace(" / ", " ^ ").replace(" % ((", " ^ (("))

def make(folder, seed, count):
    r = random.Random(seed); os.makedirs(folder, exist_ok=True); grouped = bool(os.environ.get("GROUPED"))
    data = [r.choice([r.getrandbits(32), r.getrandbits(32), r.getrandbits(8), r.getrandbits(2), 0, 1, 0xffffffff]) for _ in range(256)]
    open(folder + "/in.raw", "wb").write(struct.pack("<256I", *data))
    with open(folder + "/fuzz.metal", "w") as f, open(folder + "/fuzz.txt", "w") as names:
        f.write("#include <metal_stdlib>\nusing namespace metal;\n")
        for n in range(count):
            q = random.Random(seed * 100003 + n); barriers = q.random() < .4
            grid, size = q.choice(GROUPS if grouped else SHAPES if barriers else SHAPES + LOOSE); name = "%s%d_%d" % ("g" if grouped else "k", seed, n)
            if grouped: barriers = barriers and all(g % s == 0 for g, s in zip(grid, size))
            f.write((Grouped if grouped else Kernel)(q, name, barriers).text()); names.write("%s %d %d %d %d %d %d\n" % ((name,) + grid + size))

def compare(folder):
    jobs = {}; said = []; bad = right = 0
    for line in open(folder + "/jobs.txt"):
        w = line.split(None, 2)
        if w and w[0] == "job": jobs[w[2].strip()] = int(w[1])
        elif w and w[0] == "refused": said.append(line.strip()[:220])
    for line in open(folder + "/fuzz.txt"):
        name = line.split()[0]
        if name not in jobs: continue
        for b in (1, 3):
            want = "%s/reference/%s.%d.raw" % (folder, name, b); got = "%s/jobs/compute-%03d.txt.buffer%d.raw" % (folder, jobs[name], b)
            if not os.path.exists(want): said.append("%s: this Mac has no result" % name); break
            if not os.path.exists(got):
                if b == 3: continue          # it writes no atomics
                said.append("%s FAILED: the V3D has no result" % name); bad += 1; break
            x, y = open(want, "rb").read(), open(got, "rb").read(); x, y = (struct.unpack("<%dI" % (len(z) // 4), z) for z in (x, y[:len(x)]))
            wrong = [i for i in range(len(x)) if i >= len(y) or x[i] != y[i]]
            if wrong:
                i = wrong[0]; bad += 1
                said.append("%s %s FAILED: buffer %d, %d of %d words, first %d.%d: %08x, not %08x" % (name, " ".join(line.split()[1:]), b, len(wrong), len(x), i // 4, i % 4, y[i] if i < len(y) else 0, x[i])); break
        else: right += 1
    print("\n".join(said + ["fuzz: %d kernels alike, %d FAILED, %d refused" % (right, bad, sum(s.startswith("refused") for s in said))])); return bad

def names(folder):
    """What build/qpu-run said, by the kernels' names, once for each"""
    of = {int(l.split()[1]): l.split()[2] for l in open(folder + "/jobs.txt") if l.startswith("job ")}; seen = set()
    for line in sys.stdin:
        m = re.search(r"compute-(\d+)\.txt: (.*)", line)
        if m and int(m[1]) not in seen: seen.add(int(m[1])); print("%s UNDEFINED or not run: %s" % (of[int(m[1])], m[2][:150]))
    print("fuzz: %d kernels give something undefined, or do not run" % len(seen))

if __name__ == "__main__":
    if len(sys.argv) == 5 and sys.argv[1] == "make": make(sys.argv[2], int(sys.argv[3]), int(sys.argv[4]))
    elif len(sys.argv) == 3 and sys.argv[1] == "compare": sys.exit(compare(sys.argv[2]) != 0)
    elif len(sys.argv) == 3 and sys.argv[1] == "names": names(sys.argv[2])
    else: sys.exit(__doc__)
