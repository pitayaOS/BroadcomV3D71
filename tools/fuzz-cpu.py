#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""fuzz-cpu.py <folder> [kernel...]: a third judge for tools/fuzz.sh: the kernels of <folder>/fuzz.metal as C++ on this Mac's CPU, each thread of a
threadgroup a thread. Says of each kernel (without names: of each whose two GPUs differ) which of the two wrote what the CPU writes."""
import os, re, struct, subprocess, sys

HEAD = r'''
#include <algorithm>
#include <atomic>
#include <barrier>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <thread>
#include <vector>
typedef unsigned int uint; typedef unsigned short ushort; typedef unsigned char uchar; typedef unsigned long ulong; typedef _Float16 half;
#define V(T) typedef T T##2 __attribute__((ext_vector_type(2))); typedef T T##3 __attribute__((ext_vector_type(3))); typedef T T##4 __attribute__((ext_vector_type(4)));
V(uint) V(ushort) V(uchar) V(short)
#undef V
template <class T, int N> using vec = T __attribute__((ext_vector_type(N)));
template <class X> struct parts { static constexpr int n = 1; };
template <class X> requires requires (X x) { x.xy; } struct parts<X> { static constexpr int n = sizeof(X) / sizeof(X{}[0]) ; };
template <class V, class X> void put(V &v, int &at, X x) { if constexpr (std::is_arithmetic_v<X>) v[at++] = x; else for (int k = 0; k < parts<X>::n; k++) v[at++] = x[k]; }
template <class T, int N, class... X> vec<T, N> mk(X... x)
{
    vec<T, N> v = 0; int at = 0; (put(v, at, x), ...);
    if (at == 1) for (int k = 1; k < N; k++) v[k] = v[0];
    return v;
}
template <class T, class F> T as_type(F f) { static_assert(sizeof(T) == sizeof(F)); T t; memcpy(&t, &f, sizeof t); return t; }
template <class T> T min(T a, T b) { return b < a ? b : a; }
template <class T> T max(T a, T b) { return a < b ? b : a; }
template <class T> T clip(long v) { constexpr bool s = std::is_signed_v<T>; constexpr int w = 8 * sizeof(T); long lo = s ? -(1l << (w - 1)) : 0, hi = s ? (1l << (w - 1)) - 1 : (1l << w) - 1; return T(v < lo ? lo : v > hi ? hi : v); }
template <class T> T mulhi(T a, T b) { return T((long(a) * long(b)) >> (8 * sizeof(T))); }
template <> uint mulhi(uint a, uint b) { return uint(ulong(a) * ulong(b) >> 32); }
template <class T> T addsat(T a, T b) { return clip<T>(long(a) + long(b)); }
template <class T> T subsat(T a, T b) { return clip<T>(long(a) - long(b)); }
uint absdiff(uint a, uint b) { return a > b ? a - b : b - a; }
uint hadd(uint a, uint b) { return uint((ulong(a) + b) >> 1); }
uint rhadd(uint a, uint b) { return uint((ulong(a) + b + 1) >> 1); }
uint rotate(uint a, uint n) { n &= 31; return n ? a << n | a >> (32 - n) : a; }
uint clz(uint a) { return a ? __builtin_clz(a) : 32; }
uint ctz(uint a) { return a ? __builtin_ctz(a) : 32; }
uint popcount(uint a) { return __builtin_popcount(a); }
uint reverse_bits(uint a) { return __builtin_bitreverse32(a); }
uint extract_bits(uint a, uint at, uint n) { return n == 0 ? 0 : a >> at & (n >= 32 ? ~0u : (1u << n) - 1); }
half abs(half a) { return a < 0 ? half(-a) : a; }
half floor(half a) { return half(__builtin_floorf(float(a))); }
template <class V> bool any(V v) { bool r = false; for (int k = 0; k < parts<V>::n; k++) r |= v[k] != 0; return r; }
template <class V> bool all(V v) { bool r = true; for (int k = 0; k < parts<V>::n; k++) r &= v[k] != 0; return r; }
template <class V, class C> V select(V a, V b, C c) { for (int k = 0; k < parts<V>::n; k++) if (c[k]) a[k] = b[k]; return a; }
struct atomic_uint { std::atomic<uint> v; };
enum { memory_order_relaxed }; struct mem_flags { enum { mem_threadgroup }; };
inline void atomic_fetch_add_explicit(atomic_uint *a, uint v, int) { a->v += v; } inline void atomic_fetch_xor_explicit(atomic_uint *a, uint v, int) { a->v ^= v; }
inline void atomic_fetch_or_explicit(atomic_uint *a, uint v, int) { a->v |= v; }
inline void atomic_fetch_max_explicit(atomic_uint *a, uint v, int) { uint was = a->v; while (was < v && !a->v.compare_exchange_weak(was, v)) {} }
static thread_local std::barrier<> *meeting;
inline void threadgroup_barrier(int) { if (meeting) meeting->arrive_and_wait(); }
#define kernel
#define device
#define thread
#define threadgroup
#define constant const
'''
TAIL = r'''
#undef thread
typedef void Kernel(const uint *, uint4 *, const uint *, atomic_uint *, uint *, uint3, uint3, uint3, uint);
static uint in[256];
static void run(const char *folder, const char *name, Kernel *k, bool meets, uint3 grid, uint3 size)
{
    const size_t all = size_t(grid.x) * grid.y * grid.z;
    std::vector<uint> room(all * 8 + 4); uint4 *out = (uint4 *)((uintptr_t(room.data()) + 15) & ~uintptr_t(15));
    static atomic_uint sum[64]; memset((void *)sum, 0, sizeof sum);
    for (uint gz = 0; gz < grid.z; gz += size.z) for (uint gy = 0; gy < grid.y; gy += size.y) for (uint gx = 0; gx < grid.x; gx += size.x) {
        uint3 has; has.x = min(size.x, grid.x - gx); has.y = min(size.y, grid.y - gy); has.z = min(size.z, grid.z - gz); // the last ones are smaller
        uint shared[256] = {0}; const uint count = has.x * has.y * has.z;
        std::barrier<> together(count);
        auto one = [&](uint i) {
            meeting = meets ? &together : nullptr;
            uint3 at; at.x = gx + i % has.x; at.y = gy + i / has.x % has.y; at.z = gz + i / has.x / has.y;
            k(in, out, in, sum, shared, at, grid, has, i);
        };
        if (!meets) { for (uint i = 0; i < count; i++) one(i); continue; }
        std::vector<std::thread> threads; for (uint i = 0; i < count; i++) threads.emplace_back(one, i);
        for (auto &t : threads) t.join();
    }
    for (int b = 1; b <= 3; b += 2) {
        FILE *f = fopen((std::string(folder) + "/cpu/" + name + "." + char('0' + b) + ".raw").c_str(), "wb");
        if (!f || fwrite(b == 1 ? (void *)out : (void *)sum, 1, b == 1 ? all * 32 : 256, f) != (b == 1 ? all * 32 : 256)) { puts("cannot write"); exit(1); }
        fclose(f);
    }
}
'''

def words(path):
    if not os.path.exists(path): return None
    data = open(path, "rb").read(); return struct.unpack("<%dI" % (len(data) // 4), data)

def main(folder, names):
    listed = {l.split()[0]: l.split()[1:] for l in open(folder + "/fuzz.txt")}
    jobs = {l.split()[2]: int(l.split()[1]) for l in open(folder + "/jobs.txt") if l.startswith("job ")} if os.path.exists(folder + "/jobs.txt") else {}
    def both(name, b):
        v3d = words("%s/jobs/compute-%03d.txt.buffer%d.raw" % (folder, jobs[name], b)) if name in jobs else None
        return words("%s/reference/%s.%d.raw" % (folder, name, b)), v3d
    def unlike(a, b): return None if a is None or b is None else sum(x != y for x, y in zip(a, b))
    if not names: names = [n for n in listed if any(unlike(*both(n, b)) for b in (1, 3))]
    if not names: print("fuzz-cpu: the two GPUs agree in every kernel"); return
    text = open(folder + "/fuzz.metal").read().replace("#include <metal_stdlib>\nusing namespace metal;\n", "")
    keep = [p for p in re.split(r"(?m)^(?=\[\[gnu::noinline\]\]|kernel void )", text) if re.match(r"(?s).*?\b(k\d+_\d+)(_f\d+)?\(", p) and re.match(r"(?s).*?\b(k\d+_\d+)(_f\d+)?\(", p).group(1) in names]
    text = "".join(keep); text = re.sub(r"\b(uint|ushort|uchar|short)([234])\(", r"mk<\1, \2>(", text); text = re.sub(r"\b(\d+\.\d+)h\b", r"half(\1)", text)
    text = re.sub(r" \[\[(?!fallthrough)[^\]]*\]\]", "", text).replace("[[gnu::noinline]] ", "")
    os.makedirs(folder + "/cpu", exist_ok=True)
    calls = "".join('    { uint3 g, s; g.x = %s; g.y = %s; g.z = %s; s.x = %s; s.y = %s; s.z = %s; run(folder, "%s", %s, %s, g, s); }\n'
                    % (*listed[n], n, n, "true" if re.search(r"(?s)kernel void %s\(.*?\n\}" % n, text).group(0).count("threadgroup_barrier") else "false") for n in names)
    source = HEAD + text + TAIL + 'int main(int, char **argv)\n{\n    const char *folder = argv[1]; FILE *f = fopen((std::string(folder) + "/in.raw").c_str(), "rb");\n' \
        '    if (!f || fread(in, 1, sizeof in, f) != sizeof in) return 1;\n' + calls + "    return 0;\n}\n"
    open(folder + "/cpu/fuzz.cpp", "w").write(source)
    subprocess.run(["clang++", "-std=c++20", "-O1", "-fwrapv", "-fno-strict-aliasing", "-w", "-o", folder + "/cpu/fuzz", folder + "/cpu/fuzz.cpp"], check=True)
    subprocess.run([folder + "/cpu/fuzz", folder], check=True)
    wrong = [0, 0]; judged = 0
    for n in names:
        said = [[unlike(gpu, words("%s/cpu/%s.%d.raw" % (folder, n, b))) for gpu in both(n, b)] for b in (1, 3)]
        mac, v3d = (sum(x or 0 for x in side) for side in zip(*said)); judged += 1; wrong[0] += mac != 0; wrong[1] += v3d != 0
        if mac or v3d: print("%s %s: words unlike the CPU's: this Mac's GPU %d, the V3D %s" % (n, " ".join(listed[n]), mac, v3d if n in jobs else "has none"))
    print("fuzz-cpu: %d kernels judged: this Mac's GPU wrong in %d, the V3D in %d" % (judged, *wrong))

if __name__ == "__main__":
    if len(sys.argv) < 2: sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2:])
