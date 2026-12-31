#!/opt/homebrew/bin/python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""planted.py <clone>: the copy unit's tests as they are, then with each planted mistake, which one of them has to find. Only what a mistake touches is compiled again; four at a time (JOBS).
Needs no Pi, nor macOS: it runs under Linux with clang, too."""
import os, re, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
clone = os.path.abspath(sys.argv[1]); out = f"{clone}/build/planted"; os.makedirs(out, exist_ok=True)
T = "aCopyIsWhereTheTexturesLookForIt aCopyThatReachesPastItsMemoryIsRefused aCopyOverAHoleIsRefused memoryStaysUntilItsCopyIsOver aCopyUnitThatHangsIsUsedNoMore aCopyUnitThatNobodyAllowedStaysOff theEndOfACopyIsItsOwn aCopyUnitThatGoesOnAfterAResetEndsAll aCopyUnitThatRestsAfterAResetEndsNothing aGPUThatIsMeasuredSaysWhatItDoes aResetEmptiesThePageForBadAddresses measuringEndsAtTheFirstAnswerThatIsNotAsExpected aGPUThatDoesNotComeBackFromBeingMeasuredIsTold".split()
UNITS = [f"BroadcomV3D71/V3D{n}.cpp" for n in "AddressSpace Copy Flush GPU Identity Jobs LineNotes Measure Memory MemoryUnit Tables Power Programs Scene Scenes SelfTest Start Statistics Tiles".split()]
UNITS += [f"tests/{n}" for n in sorted(os.listdir(f"{clone}/tests")) if n.endswith(".cpp")]
FLAGS = "-std=gnu++20 -O1 -fsanitize=undefined -fno-sanitize-recover=all -w -DV3D_HOST_TESTS=1 -IBroadcomV3D71 -Itests".split()
LINUX, COMPILER = sys.platform == "linux", ["clang++"] if sys.platform == "linux" else ["xcrun", "clang++"]
FLAGS += ["-Itests/linux", "-include", "string.h", "-D__builtin_arm_yield=__builtin_ia32_pause", "-Wno-c++11-narrowing", "-pthread"] if LINUX else []  # (as tools/held.sh)
clear = "        _c.hub.write(kIntClear, kHubCopyDone);\n        __atomic_store_n(&_copies"
M = [("rowsInBytes","V3DCopy.cpp",".iis = move.rowBytes / cpp",".iis = move.rowBytes"),
 ("noPadding","V3DCopy.cpp","move.paddedHeight / down << kStrideShift","(move.height + down - 1) / down << kStrideShift"),
 ("otherOrder","V3DCopy.cpp",".ioc = move.layout << kToShift",".ioc = (move.layout ^ 1u) << kToShift"),
 ("withoutLastRow","V3DCopy.cpp","* cpp;\n    to = move.to;","* 0;\n    to = move.to;"),
 ("turnedShort","V3DCopy.cpp","paddedHeight / down % 32 != 0","paddedHeight / down % 1 != 0"),
 ("halfLot","V3DCopy.cpp","paddedHeight / down % 32 != 0","paddedHeight / down % 16 != 0"),
 ("overlap","V3DCopy.cpp"," || (from < to + toBytes && to < from + fromBytes)",""),
 ("notWritable","V3DJobs.cpp","copy.toBytes, true)","copy.toBytes, false)"),
 ("notHeld","V3DJobs.cpp","        _limit = V3DCopy::kLimit;","        _limit = V3DCopy::kLimit; _client = nullptr;"),
 ("goesOn","V3DJobs.cpp","__atomic_store_n(&_copyFailed, true, __ATOMIC_RELAXED);",""),
 ("anySource","V3DJobs.cpp","!_memory->tables().reaches(client, copy.from, copy.fromBytes, false) || ",""),
 ("firstByte","V3DJobs.cpp","copy.from, copy.fromBytes, false","copy.from, 1, false"),
 ("booked","V3DJobs.cpp","    _used = 0; // of a job that is refused before prepare(), too\n",""),
 ("onlyEnds","V3DTables.cpp","            has &= part[i % kPart];","            has &= i == at || i + 1 == end ? part[i % kPart] : has;"),
 ("noLimit","V3DCopy.h","kLimit = 2000000","kLimit = 4000000000u"), ("shortLimit","V3DCopy.h","kLimit = 2000000","kLimit = 185000"),
 ("onlyHidden","V3DJobs.h","_copiesAllowed && ",""),
 ("startsFirst","V3DGPU.cpp","        _c.hub.write(kCopyIIA, words.iia);","        _c.hub.write(kCopyICFG, words.icfg); _c.hub.write(kCopyIIA, words.iia);"),
 ("oldEnd","V3DGPU.cpp",clear,"        __atomic_store_n(&_copies"),
 ("staysOpen","V3DGPU.cpp","    _c.hub.write(kIntMaskSet, kHubCopyDone);\n",""),
 ("noCoefficients","V3DGPU.cpp","            _c.hub.write(kCopyCoefficients + 4 * i, 0);",""),
 ("notWatched","V3DJobs.cpp","            _copyIsUnsure = true;\n",""),
 ("oneLook","V3DJobs.cpp","kLooks = 10","kLooks = 1"),
 ("itsOwnTable","V3DJobs.cpp","            _gpu->willUseTable(table);\n",""),
 ("oldTable","V3DJobs.cpp","            _active = 0; // whoever comes next loads his own\n",""),
 ("triesAgain","V3DJobs.cpp","                _recovery.giveUp();\n","                _recovery.failed(now);\n"),
 ("zeroIsRest","V3DGPU.cpp","*status == _copyAtRest","*status == 0"),
 ("anyStatus","V3DGPU.cpp","*status == _copyAtRest && ",""),
 ("lateEndUnseen","V3DGPU.cpp","(kHubCopyDone | kHubMMUFault)) == 0","kHubMMUFault) == 0"),
 ("notSaid","V3DGPU.cpp","        _failure.coreStatus |= kCopyDone;",""),
 ("mayWrite","V3DMeasure.cpp","(c.writes ? kValid : 0)","(c.writes ? kValid | 1u << 29 : 0)"),
 ("validEntry","V3DMeasure.cpp","(c.writes ? kValid : 0)","kValid"),
 ("goesOnAnyway","V3DMeasure.cpp","        if (!good || !all) {","        if (!all) {"),
 ("entryStays","V3DMeasure.cpp","    m.entry.write(0, 0);\n    v3dMemoryBarrier();\n    *reset = gpu.recover();\n    if (*reset != kIOReturnSuccess) {\n        return false;\n    }\n    const uint32_t kind","    v3dMemoryBarrier();\n    *reset = gpu.recover();\n    if (*reset != kIOReturnSuccess) {\n        return false;\n    }\n    const uint32_t kind"),
 ("neverBusy","V3DMeasure.cpp","            busy(context, true);\n",""), ("staysBusy","V3DMeasure.cpp","            busy(context, false);\n",""),
 ("offForGood","V3DMeasure.cpp","    v3dMemoryBarrier();\n    *reset = gpu.recover();\n    if (*reset != kIOReturnSuccess) {\n        return false;\n    }\n    const uint32_t kind","    const uint32_t kind"),
 ("onAfterReset","V3DMeasure.cpp"," || (notes.unit.control & 1) != 0",""),
 ("neverForgets","V3DMeasure.cpp","                forgot = gpu.forgetTranslations();\n            }\n            const uint32_t flush","            }\n            const uint32_t flush"),
 ("alwaysForgets","V3DMeasure.cpp","i < part.times && forgot; i++","i < (part.changes && part.times == 0 ? 1 : part.times) && forgot; i++"),
 ("fullSpare","V3DGPU.cpp","        _c.spare.write(at, 0);\n",""), ("halfSpare","V3DGPU.cpp","_c.spare.isValid() && at < 4096","_c.spare.isValid() && at < 2048"),
 ("handlersIn","V3DGPU.cpp","    *notes = {};\n    __atomic_store_n(&_inReset, true, __ATOMIC_SEQ_CST);","    *notes = {};")]
def build(where, unit, obj):
    r = subprocess.run(["nice", "-n", "10", *COMPILER, *FLAGS, "-c", unit, "-o", obj], cwd=where, capture_output=True, text=True)
    return "" if r.returncode == 0 else r.stderr.split("\n")[0]
def includes(unit, header, seen):
    p = next((q for q in (f"{clone}/{os.path.dirname(unit)}/{os.path.basename(unit)}", f"{clone}/BroadcomV3D71/{unit}", f"{clone}/tests/{unit}") if os.path.exists(q)), None)
    if p is None or p in seen: return False
    seen.add(p); names = re.findall(r'#include "([^"]+)"', open(p).read())
    return any(os.path.basename(n) == header or includes(os.path.basename(n), header, seen) for n in names)
def test(name, objs):
    exe = f"{out}/{name}.t"; r = subprocess.run([*COMPILER, "-pthread", "-fsanitize=undefined", *objs, "-o", exe], capture_output=True, text=True)
    if r.returncode: return None, r.stderr[:200]
    bad = []
    for t in T:
        try: r = subprocess.run([exe, t], capture_output=True, text=True, timeout=60); code, text = r.returncode, r.stdout + r.stderr
        except subprocess.TimeoutExpired: code, text = 1, "60 s"
        if code: bad.append(f"{t}: {text.strip().splitlines()[0][:110] if text.strip() else code}")
    return bad, ""
base = {u: f"{out}/{os.path.basename(u)}.o" for u in UNITS}
pool = ThreadPoolExecutor(int(os.environ.get("JOBS", 4)))
errors = [e for e in pool.map(lambda u: build(clone, u, base[u]), UNITS) if e]
if errors: sys.exit("\n".join(errors))
bad, why = test("plain", list(base.values())); failed = 0
print("as it is:", "all hold" if bad == [] else f"FAILED {bad} {why}"); failed += bad != []
def planted(m):
    name, file, a, b = m; d = f"{out}/{name}"; os.makedirs(d, exist_ok=True)
    shutil.copytree(f"{clone}/BroadcomV3D71", f"{d}/BroadcomV3D71", dirs_exist_ok=True); shutil.copytree(f"{clone}/tests", f"{d}/tests", dirs_exist_ok=True)
    if not os.path.lexists(f"{d}/BroadcomV3D71MTLDriver"): os.symlink(f"{clone}/BroadcomV3D71MTLDriver", f"{d}/BroadcomV3D71MTLDriver")
    p = f"{d}/BroadcomV3D71/{file}"; s = open(p).read()
    if s.count(a) != 1: return f"{name}: FAILED: not planted ({s.count(a)} places)"
    open(p, "w").write(s.replace(a, b)); objs = []
    for u in UNITS:
        if u.endswith("/" + file) or (file.endswith(".h") and includes(u, file, set())):
            o = f"{d}/{os.path.basename(u)}.o"; e = build(d, u, o)
            if e: return f"{name}: FAILED: does not build: {e}"
            objs.append(o)
        else: objs.append(base[u])
    bad, why = test(name, objs)
    return f"{name}: FAILED: {why}" if bad is None else f"{name}: found by {bad[0]}" if bad else f"{name}: FAILED: no test finds it"
for line in pool.map(planted, M): print(line, flush=True); failed += ": FAILED" in line
print("planted:", "ok" if not failed else "FAILED", len(M), "mistakes"); sys.exit(failed != 0)
