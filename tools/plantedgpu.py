#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""plantedgpu.py [<name>...]: the kernel tests as they are, and then with one mistake each in what the kext does with the GPU's caches, barriers and resets; at least one test has to find it. On 28 December
2026 the tests said that all is well with the first five. Needs no Pi. About a minute; four processes at a time. planted.py does the same for the copy unit."""
import concurrent.futures, os, re, subprocess, sys, time
os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
OUT = "build/plantedgpu"; os.makedirs(OUT, exist_ok=True)
FLAGS = "-std=gnu++20 -O1 -fsanitize=undefined -fno-sanitize-recover=all -w -DV3D_HOST_TESTS=1 -IBroadcomV3D71 -Itests".split()
UNITS = [f"BroadcomV3D71/V3D{n}.cpp" for n in "AddressSpace Copy Flush GPU Identity Jobs LineNotes Measure Memory MemoryUnit Tables Power Programs Scene Scenes SelfTest Start Statistics Tiles".split()]
UNITS += [f"tests/{n}" for n in sorted(os.listdir("tests")) if n.endswith(".cpp")]
SLICES = "    _c.core.write(kSliceCaches, kSliceCachesClear);\n"
M = [("the table's words stay", "V3DFlush.cpp", "forget(hub, kWords, deadline) && ", "", 0),
     ("the translations first, then the words", "V3DFlush.cpp", "forget(hub, kWords, deadline) && forget(hub, kTranslations, deadline)", "forget(hub, kTranslations, deadline) && forget(hub, kWords, deadline)", 0),
     ("the slices' caches stay before a job", "V3DGPU.cpp", SLICES, "", 1),
     ("the write combiner is not told", "V3DGPU.cpp", "    _c.core.write(kL2TControl, kTMUWriteCombinerFlush);\n", "", 0),
     ("no barrier before a job", "V3DGPU.cpp", "    __atomic_store_n(&_coreEvents, 0, __ATOMIC_RELAXED);\n    v3dMemoryBarrier();\n\n    _askedSorting", "    __atomic_store_n(&_coreEvents, 0, __ATOMIC_RELAXED);\n\n    _askedSorting", 0),
     ("the slices' caches stay before the renderer", "V3DGPU.cpp", SLICES, "", 0),
     ("the words are gone, but nobody waits", "V3DFlush.cpp", "    return waitForRest(hub, memory, deadline, value);\n}\n\n} // namespace", "    return true;\n}\n\n} // namespace", 0),
     ("v3drest masks nothing", "V3DGPU.cpp", "    if (_c.rest != 0 && answers) {\n        silence();\n", "    if (_c.rest != 0 && answers) {\n", 0),
     ("v3drest clears nothing of the hub", "V3DGPU.cpp", "        _c.hub.write(kIntClear, ~0u);\n        (void)_c.core.read(kIntStatus);\n        (void)_c.hub.read(kIntStatus);\n        v3dDelay", "        (void)_c.core.read(kIntStatus);\n        (void)_c.hub.read(kIntStatus);\n        v3dDelay", 0),
     ("reads a GPU that is still in its reset", "V3DGPU.cpp", "const bool answers = last.number == 0 || last.ended;", "const bool answers = true;", 0)]


def compiled(unit, obj):
    r = subprocess.run(["nice", "-n", "10", "xcrun", "clang++", *FLAGS, "-c", unit, "-o", obj], capture_output=True, text=True)
    return "" if r.returncode == 0 else r.stderr.split("\n")[0]


def run(program, name, limit):
    """Its seconds, and whether it failed"""
    began = time.monotonic()
    try:
        failed = subprocess.run(["nice", "-n", "10", program, name], capture_output=True, timeout=limit).returncode != 0
    except subprocess.TimeoutExpired:
        failed = True
    return time.monotonic() - began, failed


def main():
    names = sorted(set(re.findall(r"TEST\(([A-Za-z0-9]+)\)", open("tests/Tests.cpp").read())) - {"name"})
    bad = []
    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        plain = {u: f"{OUT}/{os.path.basename(u)[:-4]}.o" for u in UNITS}
        for u, why in zip(UNITS, pool.map(lambda u: compiled(u, plain[u]), UNITS)):
            if why: sys.exit(f"plantedgpu: FAILED: {u}: {why}")

        def linked(objects):
            subprocess.run(["xcrun", "clang++", "-fsanitize=undefined", "-o", f"{OUT}/tests", *objects], check=True)
            return f"{OUT}/tests"
        program = linked(plain.values())
        took = dict(zip(names, pool.map(lambda n: run(program, n, 600), names)))  # (some wait for other threads all the time, and take minutes on a Mac with other work)
        failed = [n for n in names if took[n][1]]
        print(f"plantedgpu: as it is: {len(names) - len(failed)} of {len(names)} tests right {failed or ''}", flush=True)
        if failed: return 1
        quick = sorted((n for n in names if took[n][0] < 3), key=lambda n: took[n][0])
        print(f"plantedgpu: {len(quick)} of them take less than 3 s, and look for the mistakes", flush=True)
        for label, file, old, new, which in M:
            if len(sys.argv) > 1 and not any(w in label for w in sys.argv[1:]): continue
            text = open(f"BroadcomV3D71/{file}").read(); at = -1
            for _ in range(which + 1): at = text.find(old, at + 1)
            if at < 0: sys.exit(f"plantedgpu: FAILED: a mistake has lost its place: {label}")
            path = f"BroadcomV3D71/planted-{file}"  # (beside the others, for its includes; taken away again below)
            open(path, "w").write(text[:at] + new + text[at + len(old):])
            try: why = compiled(path, f"{OUT}/planted.o")
            finally: os.unlink(path)
            if why: sys.exit(f"plantedgpu: FAILED: {label}: {why}")
            program, found = linked([o for u, o in plain.items() if u != f"BroadcomV3D71/{file}"] + [f"{OUT}/planted.o"]), None
            for at in range(0, len(quick), 8):  # until one finds it
                found = next((n for n, (_, bad_) in zip(quick[at:at + 8], pool.map(lambda n: run(program, n, 30), quick[at:at + 8])) if bad_), None)
                if found: break
            print(f"plantedgpu: {label}: {'found by ' + found if found else 'NOT FOUND'}", flush=True)
            if not found: bad.append(label)
    print("plantedgpu: ok" if not bad else f"plantedgpu: FAILED: {len(bad)} not found")
    return 1 if bad else 0


sys.exit(main())
