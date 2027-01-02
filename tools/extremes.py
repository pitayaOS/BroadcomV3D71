#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
"""extremes.py <airc> [<kind>...]: shaders that are written rightly and are as large, as deep or as odd as somebody can make them who sends them with a web page, each kind in growing sizes, through a build of airc.
It has to give a program or an error, and its time may grow with the size of what it is given, not with the square of that. A line for each kind: size, seconds, instructions or the error; "MEMORY" where it takes more than 3 GB; "NO PROGRAM" where there has to be one (HAS_TO); with STEEP=1 "STEEP" where eight times the size
takes more than forty times as long and more than 3 s, "DIED" where the compiler ended. MOST=<s, 60>: so long a size may take; a kind stops at the first that takes longer, which is no mistake by itself. SIZES="<n> ...": these. Exit 1 if one died or is steep."""
import ctypes, os, re, subprocess, sys, tempfile, time

HEAD = "#include <metal_stdlib>\nusing namespace metal;\n"
def kernel(body, args="device uint *to [[buffer(0)]], const device uint *from [[buffer(1)]], constant uint &n [[buffer(2)]], uint i [[thread_position_in_grid]]", before="", size=""):
    return HEAD + before + f"{size}kernel void k({args}) {{\n{body}\n}}\n"
def nest(n, line, end, inner): return "".join(line.replace("@", str(k)) + "\n" for k in range(n)) + inner + "\n" + end * n
K = {
    # as the browsers' translations write them: every index clamped, every loop with a counter that ends it
    "ifs, one in the other": lambda n: kernel("uint v = from[i];\n" + nest(n, "if (from[min(v + @u, n - 1)] > @u) { v += @u;", "}", "v ^= 1;") + "to[i] = v;"),
    "loops, one in the other": lambda n: kernel("uint v = from[i];\n" + nest(n, "for (uint a@ = 0; a@ < min(from[@], 4u); a@++) { v += a@;", "}", "v ^= 1;") + "to[i] = v;"),
    "ifs behind each other": lambda n: kernel("uint v = from[i];\n" + "".join(f"if ((v & {k + 1}u) != 0) v += from[min(v, n - 1)] * {k}u; else v ^= {k * 7}u;\n" for k in range(n)) + "to[i] = v;"),
    "loops behind each other": lambda n: kernel("uint v = from[i];\n" + "".join(f"for (uint a = 0; a < (v & 15u); a++) v = v * {2 * k + 3}u + a;\n" for k in range(n)) + "to[i] = v;"),
    "a switch of many cases": lambda n: kernel("uint v = from[i];\nswitch (v) {\n" + "".join(f"case {k * 3}: v = from[{k}] * {k}u; break;\n" for k in range(n)) + "default: v = 0; }\nto[i] = v;"),
    "a switch whose cases fall through": lambda n: kernel("uint v = from[i];\nswitch (v) {\n" + "".join(f"case {k}: v += from[{k}] * {k}u; [[fallthrough]];\n" for k in range(n)) + "default: v ^= 5; }\nto[i] = v;"),
    "one long sum": lambda n: kernel("float v = as_type<float>(from[i]);\n" + "".join(f"v = fma(v, {k}.5f, sin(v + {k}.25f));\n" for k in range(n)) + "to[i] = as_type<uint>(v);"),
    "values that all live at once": lambda n: kernel("".join(f"uint v{k} = from[(i * {k + 1}u) % n];\n" for k in range(n)) + "uint s = 0;\n" + "".join(f"s = s * 31u + (v{k} ^ v{(k * 7 + 3) % n});\n" for k in range(n)) + "to[i] = s;"),
    "an array of its own, by index": lambda n: kernel(f"uint a[{n * 4}];\nfor (uint k = 0; k < {n * 4}; k++) a[k] = from[k] + i;\nfor (uint k = 0; k < 64; k++) a[a[k] % {n * 4}] += k;\nto[i] = a[n % {n * 4}];"),
    "a large constant table": lambda n: kernel(f"to[i] = t[from[i] % {n * 16}];", before=f"constant uint t[{n * 16}] = {{" + ",".join(str(k * 2654435761 % 2**32) + "u" for k in range(n * 16)) + "};\n"),
    "a table copied into an array": lambda n: kernel(f"uint a[{n * 2}] = {{" + ",".join(f"{k}u" for k in range(n * 2)) + f"}};\na[i % {n * 2}] = n;\nto[i] = a[from[i] % {n * 2}];"),
    "functions that call each other": lambda n: kernel(f"to[i] = f{n - 1}(from[i]);", before="static uint f0(uint a) { return a * 3u; }\n" + "".join(f"static uint f{k}(uint a) {{ return f{k - 1}(a + {k}u) ^ {k}u; }}\n" for k in range(1, n))),
    "calls that double each time": lambda n: kernel(f"to[i] = f{min(n // 2, 40)}(from[i], from);", before="static uint f0(uint a, const device uint *p) { return p[a & 255u]; }\n" + "".join(f"static uint f{k}(uint a, const device uint *p) {{ return f{k - 1}(a + {k}u, p) ^ f{k - 1}(a * 3u, p); }}\n" for k in range(1, min(n // 2, 40) + 1))),
    "a loop of very many known rounds": lambda n: kernel(f"uint v = from[i];\nfor (uint k = 0; k < {n * 1000}u; k++) v = v * 1664525u + k;\nto[i] = v;"),
    "known loops, one in the other": lambda n: kernel("uint v = from[i];\n" + nest(min(max(n // 8, 1), 12), "for (uint a@ = 0; a@ < 16u; a@++) {", "}", "v = v * 5u + " + " + ".join(f"a{k}" for k in range(min(max(n // 8, 1), 12))) + ";") + "to[i] = v;"),
    "atomics behind each other": lambda n: kernel("uint v = 0;\n" + "".join(f"v += atomic_fetch_add_explicit(&to[(i + {k}u) % n], v, memory_order_relaxed);\n" for k in range(n)), args="device atomic_uint *to [[buffer(0)]], constant uint &n [[buffer(2)]], uint i [[thread_position_in_grid]]"),
    "barriers in a loop": lambda n: kernel("uint v = from[i];\nfor (uint r = 0; r < 4; r++) {\n" + "".join(f"s[l] = v; threadgroup_barrier(mem_flags::mem_threadgroup); v += s[(l + {k + 1}u) % 64u];\nthreadgroup_barrier(mem_flags::mem_threadgroup);\n" for k in range(n)) + "}\nto[i] = v;",
        args="device uint *to [[buffer(0)]], const device uint *from [[buffer(1)]], uint i [[thread_position_in_grid]], uint l [[thread_index_in_threadgroup]], threadgroup uint *s [[threadgroup(0)]]"),
    "textures read behind each other": lambda n: kernel("float4 v = 0;\n" + "".join(f"v += t{k % 8}.sample(s, v.xy + {k}.5f);\n" for k in range(n)) + "to[i] = as_type<uint>(v.x + v.y + v.z + v.w);",
        args="device uint *to [[buffer(0)]], " + "".join(f"texture2d<float> t{k} [[texture({k})]], " for k in range(8)) + "uint i [[thread_position_in_grid]]", before="constexpr sampler s(filter::linear);\n"),
    "matrices times matrices": lambda n: kernel("float4x4 m = float4x4(float4(from[i]), float4(from[i + 1]), float4(from[i + 2]), float4(from[i + 3]));\n" + "".join(f"m = m * m + float4x4({k}.5f);\n" for k in range(n)) + "to[i] = as_type<uint>(m[0][0] + m[1][1] + m[2][3]);"),
    "ways back into a loop": lambda n: kernel("uint v = from[i];\nfor (uint k = 0; k < n; k++) {\n" + "".join(f"if (v == {k}u) continue;\nif (v == {k + 9000}u) break;\nv = v * {2 * k + 3}u + from[min(v, n - 1)];\n" for k in range(n)) + "}\nto[i] = v;"),
    "a large array of its own": lambda n: kernel(f"float a[{n * 64}];\nfor (uint k = 0; k < {n * 64}; k++) a[k] = float(from[k % n]);\nfor (uint k = 0; k < 9; k++) a[from[k] % {n * 64}] += a[from[k + 9] % {n * 64}];\nto[i] = uint(a[from[i] % {n * 64}]);"),
    "arrays of arrays": lambda n: kernel(f"uint a[{min(n, 64)}][{min(n, 64)}][4];\nfor (uint x = 0; x < {min(n, 64)}; x++) for (uint y = 0; y < {min(n, 64)}; y++) a[x][y][(x + y) % 4] = from[x * y];\nto[i] = a[from[i] % {min(n, 64)}][from[i + 1] % {min(n, 64)}][i % 4];"),
    "many arrays": lambda n: kernel("".join(f"uint a{k}[16]; for (uint q = 0; q < 16; q++) a{k}[q] = from[q + {k}];\n" for k in range(n)) + "uint v = 0;\n" + "".join(f"a{k}[v % 16] += v; v ^= a{k}[(v + {k}u) % 16];\n" for k in range(n)) + "to[i] = v;"),
    "memory of the threadgroup": lambda n: kernel(f"threadgroup uint s[{min(n * 8, 8000)}];\ns[l % {min(n * 8, 8000)}] = from[i];\nthreadgroup_barrier(mem_flags::mem_threadgroup);\nto[i] = s[(l * 7) % {min(n * 8, 8000)}];", args="device uint *to [[buffer(0)]], const device uint *from [[buffer(1)]], uint i [[thread_position_in_grid]], uint l [[thread_index_in_threadgroup]]"),
    "choices of choices": lambda n: kernel("float a = float(from[i]), b = float(from[i + 1]);\n" + "".join(f"{{ float c = a < b ? a + {k}.0f : b * {k}.5f; b = b > c ? c - a : b + c; a = c; }}\n" for k in range(n)) + "to[i] = uint(a + b);"),
    "sums that read both of the last two": lambda n: kernel("uint a = from[i], b = from[i + 1];\n" + "".join(f"{{ uint c = a * b + {k}u; a = b ^ (c >> 3); b = c + a * a; }}\n" for k in range(n)) + "to[i] = a ^ b;"),
    "loops whose rounds hang together": lambda n: kernel("".join(f"uint v{k} = from[i + {k}];\n" for k in range(min(n, 200))) + "for (uint r = 0; r < n; r++) {\n" + "".join(f"v{k} = v{(k + 1) % min(n, 200)} * 3u + r;\n" for k in range(min(n, 200))) + "}\nto[i] = " + " ^ ".join(f"v{k}" for k in range(min(n, 200))) + ";"),
    "a switch in a loop, as machines of states are": lambda n: kernel("uint s = from[i], v = 0;\nfor (uint r = 0; r < 1000; r++) {\nswitch (s) {\n" + "".join(f"case {k}: v += {k}u; s = (v & 1) ? {(k * 5 + 1) % n} : {(k + 1) % n}; break;\n" for k in range(n)) + "default: r = 1000; }\n}\nto[i] = v;"),
    "numbers of 64 bits": lambda n: kernel("ulong v = from[i];\n" + "".join(f"v = v * {2 * k + 3}ul + (v >> {k % 60 + 1}) / (v | {k + 1}ul);\n" for k in range(n)) + "to[i] = uint(v ^ (v >> 32));"),
    "divisions": lambda n: kernel("uint v = from[i];\n" + "".join(f"v = v / (from[(i + {k}u) % n] | 1u) + v % {k + 3}u;\n" for k in range(n)) + "to[i] = v;"),
    "sines and powers": lambda n: kernel("float v = float(from[i]);\n" + "".join(f"v = precise::pow(precise::sin(v), {k}.3f) + precise::atan2(v, {k}.7f);\n" for k in range(n)) + "to[i] = as_type<uint>(v);"),
    "pictures written": lambda n: kernel("".join(f"t.write(float4(from[i + {k}]), uint2(i, {k}));\n" for k in range(n)), args="texture2d<float, access::write> t [[texture(0)]], const device uint *from [[buffer(1)]], uint i [[thread_position_in_grid]]"),
}
LIBPROC = ctypes.CDLL("/usr/lib/libproc.dylib")
SIZES = [int(n) for n in os.environ.get("SIZES", "1 4 16 64 256 1024 4096").split()]
# what has to come out as a program, and not as an error: the largest of each that is no nonsense
HAS_TO = {"ifs behind each other": 1024, "loops behind each other": 1024, "a switch of many cases": 1024, "one long sum": 4096, "a large constant table": 4096, "barriers in a loop": 1024, "textures read behind each other": 1024, "matrices times matrices": 256,
          "choices of choices": 1024, "sums that read both of the last two": 4096, "numbers of 64 bits": 16, "sines and powers": 64, "divisions": 256, "many arrays": 64, "a large array of its own": 64, "a switch in a loop": 256, "pictures written": 1024}

def memory_of(pid):
    """MB that a process has now, or 0 where nobody may ask (a sandbox): then only what it had at most is known, once it has ended"""
    told = (ctypes.c_uint64 * 64)()
    return told[9] >> 20 if LIBPROC.proc_pid_rusage(pid, 0, told) == 0 else 0

def main():
    airc, kinds = sys.argv[1], sys.argv[2:]; most = float(os.environ.get("MOST", 60)); bad = 0
    with tempfile.TemporaryDirectory() as work:
        for name, make in K.items():
            if kinds and not any(k in name for k in kinds): continue
            said, times = [], {}
            for n in SIZES:
                open(f"{work}/k.metal", "w").write(make(n)); made = subprocess.run(["xcrun", "metal", "-w", "-mmacosx-version-min=26.0", "-o", f"{work}/k.metallib", f"{work}/k.metal"], capture_output=True, text=True)
                if made.returncode: said.append(f"{n}: Metal's own compiler: {(re.search(r'error: (.*)', made.stderr) or [0, 'no'])[1][:50]}"); break
                b = open(f"{work}/k.metallib", "rb").read(); at = b.index(b"\xde\xc0\x17\x0b"); off, size = int.from_bytes(b[at + 8:at + 12], "little"), int.from_bytes(b[at + 12:at + 16], "little"); open(f"{work}/k.bc", "wb").write(b[at:at + off + size])
                began = time.time()
                # (with the stack that macOS gives a thread which is not the first one)
                run = subprocess.Popen(["/bin/bash", "-c", 'ulimit -s 512; exec "$0" "$@"', airc, "--kernel", f"{work}/k.bc", "64", "1", "1"], env=dict(os.environ, ALLOW=os.environ.get("ALLOW", "0xffff")), stdout=open(f"{work}/out", "w"), stderr=open(f"{work}/err", "w"))
                memory, ended = 0, ""
                while True:
                    pid, status, used = os.wait4(run.pid, os.WNOHANG)
                    if pid: run.returncode = os.waitstatus_to_exitcode(status); memory = max(memory, used.ru_maxrss >> 20); ended = "MORE THAN 3 GB OF MEMORY" if memory > 3000 else ""; break
                    time.sleep(0.005 if time.time() - began < 1 else 0.1); memory = max(memory, memory_of(run.pid))
                    if memory > 3000 or time.time() - began > most: ended = f"MORE THAN {most:.0f} s" if memory <= 3000 else "MORE THAN 3 GB OF MEMORY"; run.kill(); run.wait(); break
                run.stdout, run.stderr = open(f"{work}/out", errors="replace").read(), open(f"{work}/err", errors="replace").read()
                if ended: said.append(f"{n}: {ended}"); times[n] = most; bad += "MEMORY" in ended; break
                times[n] = time.time() - began; m = re.search(r"(\d+) instructions", run.stdout); why = re.search(r"FAILED: (.*)", run.stdout)
                if not m and any(name.startswith(k) and n <= v for k, v in HAS_TO.items()): said.append(f"{n}: NO PROGRAM: {(why[1] if why else 'nothing')[:90]}"); bad += 1; break
                if run.returncode not in (0, 1): said.append(f"{n}: DIED ({run.returncode}) {run.stderr.strip()[-80:]}"); bad += 1; break
                said.append(f"{n}: {times[n]:.2f} s{f' {memory} MB' if memory > 300 else ''}, {m[1] if m else (why[1] if why else 'nothing')[:60]}")
            steep = [n for n in times if n >= 64 and times.get(n // 16, 9e9) < 9e8 and times[n] > 3 and times[n] > 160 * max(times[n // 16], 0.02)]
            steep = steep if os.environ.get("STEEP") else []; bad += bool(steep); print(f"{name}: {'STEEP: ' if steep else ''}{' | '.join(said)}", flush=True)
    print("extremes: " + ("ok" if not bad else f"{bad} TO LOOK AT")); return bad != 0
sys.exit(main())
