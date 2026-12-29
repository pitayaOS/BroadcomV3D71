#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
"""held-planted.py [part of a name]: puts one mistake after the other into a copy of the kext's sources and runs the test that should find it. Started by tools/held.sh planted.
Ends with 1 if a mistake was not found, or if a test fails without one."""
import concurrent.futures
import os
import pathlib
import platform
import re
import shutil
import subprocess
import sys

HELD, STREET, HOLDS, WINDOWS = "whatIsHeldIsWhatWasWritten", "programsOnThreadsKeepWhatIsTheirs", "aHoldThatFailsHalfWayLeavesNothing", "aWindowsPicturesAreNobodyElses"
# name, test, file, what is there, what is put there, and perhaps more such pairs
MISTAKES = [
    ("memory goes though the GPU did not forget it", HELD, "V3DMemory.h", "if (!done) {", "if (false) {"),
    ("memory goes though the GPU does not come back", HELD, "V3DMemory.h", "takeWaiting(answers)", "takeWaiting(true)"),
    ("memory that was mapped while a job ran counts as mapped after it", HELD, "V3DMemory.cpp", "_runs ? _jobs - 1 : _jobs", "_jobs"),
    ("entries stay in the table", HELD, "V3DMemory.h", "_tables.unmap(m->space, m->address, m->bytes);", ""),
    ("the GPU is not made to forget", HELD, "V3DJobs.cpp", "[this] { return _gpu->forgetTranslations(); }", "[] { return true; }"),
    ("a binner finds what another left", HELD, "V3DMemory.cpp", "if (soiled) {", "if (false) {"),
    ("a program that ended has its binner's memory still", HELD, "V3DMemory.cpp", "borrower = nullptr;", ";"),
    ("the caches are not emptied before a job", HELD, "V3DGPU.cpp", "    _c.core.write(kL2TControl, kL2TFlush);\n    _c.core.write(kSliceCaches, kSliceCachesClear);\n    // A job before",
     "    // A job before"),
    ("a table keeps entries of the program before", HELD, "V3DTables.cpp", "table.words.write(4 * (part * kPart + i), from != nullptr ? from[i] : 0);",
     "if (from != nullptr) { table.words.write(4 * (part * kPart + i), from[i]); }"),
    ("a program that ends leaves its entries in the table", HELD, "V3DTables.cpp", "table->words.write(4 * (part * kPart + i), 0);", ";"),
    ("a new entry is no change of the table", HELD, "V3DTables.cpp", "    changed(space);\n    const uint64_t from", "    const uint64_t from"),
    ("a GPU that did not forget is the next job's fault", HELD, "V3DJobs.cpp", "return (_gpu->followTables() && !_gpu->hasFaulted()) || reset(V3DRecovery::kTriesAtOnce) ? kIOReturnSuccess : kIOReturnOffline;",
     "return kIOReturnSuccess;"),
    ("a fault that is told while the GPU forgets is the next job's", "aFaultThatIsToldWhileTheTablesAreFollowedIsNotTheNextJobs", "V3DJobs.cpp", "(_gpu->followTables() && !_gpu->hasFaulted())", "_gpu->followTables()"),
    ("a fault that is told while the table is changed is the next program's", "aFaultThatIsToldWhileTheTablesAreFollowedIsNotTheNextJobs", "V3DJobs.cpp", "(!_gpu->useTable(table) || _gpu->hasFaulted())", "(!_gpu->useTable(table))"),
    ("memory that comes while the GPU forgets counts as seen", "memoryThatComesDuringAFlushNeedsAnother", "V3DGPU.cpp", "    _seenChanges = changes;\n    return true;", "    _seenChanges = changesNow();\n    return true;"),
    ("what a job wrote is not brought to memory", HELD, "V3DGPU.cpp", "if (queue != kBinner && !cleanCaches()) {", "if (false) {"),
    ("the table of another program is taken for loaded after a change that failed", HELD, "V3DJobs.cpp", "    _active = 0;\n    const uint64_t table = _memory->tables().load(space);", "    const uint64_t table = _memory->tables().load(space);"),
    ("translations stay when a binner is lent memory", HELD, "V3DGPU.cpp", "    if (!flushTranslations()) {\n        _c.core.write(kIntMaskSet, kCoreOutOfMemory);", "    if (false) {\n        _c.core.write(kIntMaskSet, kCoreOutOfMemory);"),
    ("a bad address of a sorting job is told to nobody", "aBadAddressIsToldWhenThereIsNothingToDraw", "V3DGPU.cpp", "return cleanCaches() ? tellLateFault() : kIOReturnNotResponding;",
     "return cleanCaches() ? kIOReturnSuccess : kIOReturnNotResponding;"),
    ("a fault found late is the next job's", HELD, "V3DJobs.cpp", "    if (_gpu->hasFaulted()) {\n        // The job that did it", "    if (false) {\n        // The job that did it",
     "(!_gpu->useTable(table) || _gpu->hasFaulted())", "(!_gpu->useTable(table))", "(_gpu->followTables() && !_gpu->hasFaulted())", "_gpu->followTables()"), # activate() would find it too
    ("the page for bad addresses keeps what was written there", HELD, "V3DGPU.cpp", "        _c.spare.write(at, 0);\n", ""),
    ("a memory unit that was not started is asked to forget", "aGPUThatHasNotStartedIsAskedNothing", "V3DGPU.cpp", "return !_translates || (", "return ("),
    ("a line that is off is asked no more", HELD, "V3DGPU.h", "            if (looksItself()) {\n                look();\n            }\n", ""),
    ("a program gets its memory back while its job runs", STREET, "V3DJobs.cpp", "while (own != nullptr && client != nullptr", "while (false && client != nullptr"),
    ("memory goes back while a job runs", STREET, "V3DJobs.cpp", "    if (!_held) {\n        return forget();", "    if (true) {\n        return forget();"),
    ("a connection that closes does not wait for its memory", STREET, "V3DMemory.cpp", "const bool ends = space->mappings == 0;", "const bool ends = true;"),
    ("a connection that is closed still takes memory", STREET, "V3DHandles.h", "        if (_closed) {\n            added = kClosed;\n        }\n", ""),
    ("two who free the same memory both get it", STREET, "V3DHandles.h", "            _held[handle - 1] = nullptr; // the", "            // the"),
    ("the table has no hold on what is in it", STREET, "V3DHandles.h", "                held->retain();\n                _held[i]", "                _held[i]"),
    ("a piece whose pages are not counted stays held", HOLDS, "V3DHolding.h", "                _kernel.complete(piece);\n                *result", "                *result"),
    ("the pieces before one that fails stay held", HOLDS, "V3DHolding.h", "            if (memory == nullptr) {\n                letGo(pieces[i]);\n            } else", "            if (memory == nullptr) {\n            } else"),
    ("a piece that fails stays at the gate", HOLDS, "V3DHolding.h", "            _wirings.leave(_program, _windowServer, pages);\n        }\n        if", "            if (*result == kIOReturnSuccess) { _wirings.leave(_program, _windowServer, pages); }\n        }\n        if"),
    ("pages are let go of before they are uncounted", HOLDS, "V3DHolding.h", "        _wirings.uncount(bytes, _kernel.at(memory));\n", ""),
    ("a program gets what the one before it left", WINDOWS, "V3DWindows.h", " && !window->left[i]", ""),
    ("a program that makes another device loses what is in its own window", "aWindowBelongsToOneProgram", "V3DWindows.h", "left = window->maker == nullptr;", "left = true;"),
    ("a connection that is closed still takes a window", "aConnectionThatClosesKeepsNoWindow", "V3DHandles.h", "const bool good = !_closed && what();", "const bool good = what();"),
    ("a picture that another takes the place of is kept", WINDOWS, "V3DWindows.h", "*old = window->pictures[place];", "*old = nullptr;"),
    ("a picture is handed out without a hold on it", WINDOWS, "V3DWindows.h", "        picture = window->pictures[place];\n        hold(picture);\n    }\n    _lock.unlock();\n    return picture;\n}\n\ninline void", "        picture = window->pictures[place];\n    }\n    _lock.unlock();\n    return picture;\n}\n\ninline void"),
]

os.chdir(pathlib.Path(__file__).resolve().parent.parent)
PARTS = "AddressSpace Copy Flush GPU Identity Jobs LineNotes Measure Memory MemoryUnit Tables Power Programs Scene Scenes SelfTest Start Statistics Tiles".split()
LINUX = platform.system() == "Linux"
COMPILER = ["clang++"] if LINUX else ["xcrun", "clang++"]
FLAGS = ["-std=gnu++20", "-O1", "-g", "-w", "-DV3D_HOST_TESTS=1"] + (["-Itests/linux", "-include", "string.h", "-D__builtin_arm_yield=__builtin_ia32_pause", "-Wno-c++11-narrowing", "-pthread"] if LINUX else [])
TOP = pathlib.Path("build/held/planted")
JOBS = int(os.environ.get("JOBS", "4"))


def build(at, only=None):
    """All of it, or what depends on the file `only`; the rest is linked from the first build."""
    sources = [f"{at}/kext/V3D{part}.cpp" for part in PARTS] + sorted(str(p) for p in pathlib.Path("tests").glob("*.cpp"))
    objects, commands = [], []
    for source in sources:
        name = pathlib.Path(source).stem
        first = TOP / "right" / f"{name}.o"
        if only is not None and only not in (TOP / "right" / f"{name}.d").read_text():
            objects.append(str(first))
            continue
        objects.append(f"{at}/{name}.o")
        commands.append(COMPILER + FLAGS + [f"-I{at}/kext", "-Itests", "-MMD", "-c", source, "-o", objects[-1]])
    with concurrent.futures.ThreadPoolExecutor(JOBS if only is None else 1) as pool:
        for done in pool.map(lambda c: subprocess.run(c, capture_output=True, text=True), commands):
            if done.returncode != 0:
                sys.exit("held-planted.py: it does not compile:\n" + done.stderr[-3000:])
    subprocess.run(COMPILER + ["-pthread", "-o", f"{at}/tests"] + objects, check=True)


def copy(at):
    shutil.rmtree(at, ignore_errors=True)
    (at / "kext").mkdir(parents=True)
    for source in list(pathlib.Path("BroadcomV3D71").glob("V3D*")) + [pathlib.Path("BroadcomV3D71/BroadcomV3D71Interface.h")]:
        shutil.copy(source, at / "kext")
    text = (pathlib.Path("tests/Tiles.cpp")).read_text()
    assert "../BroadcomV3D71MTLDriver/" in text


def run(at, test, orders):
    """How it ended: '' or the first line that says what was wrong"""
    try:
        done = subprocess.run([f"{at}/tests", test], capture_output=True, text=True, timeout=300, env=dict(os.environ, HELDSEED="1", HELDROUNDS=str(orders)))
    except subprocess.TimeoutExpired:
        return "it does not end"
    if done.returncode == 0:
        return ""
    lines = [line for line in done.stdout.splitlines() if "not so" in line or "should end" in line or " is 0x" in line]
    return (lines[0].strip() if lines else f"it ended with {done.returncode}: {done.stderr[-200:]}")[:200]


def plant(mistake):
    name, test, file, *pairs = mistake
    at = TOP / re.sub(r"\W+", "-", name)[:60]
    copy(at)
    path = at / "kext" / file
    text = path.read_text()
    for old, new in zip(pairs[::2], pairs[1::2]):
        if text.count(old) != 1:
            return f"BAD     {name}: its place is there {text.count(old)} times"
        text = text.replace(old, new)
    path.write_text(text)
    build(at, file)
    found = run(at, test, 12)
    return f"{'found  ' if found else 'MISSED '} {name}: {found}"


wanted = [m for m in MISTAKES if re.search(sys.argv[1] if len(sys.argv) > 1 else "", m[0])]
copy(TOP / "right")
build(TOP / "right")
failed = False
for test in sorted({m[1] for m in wanted}):
    wrong = run(TOP / "right", test, 3)
    print(f"{'WRONG  ' if wrong else 'ok     '} without a mistake, {test}: {wrong}", flush=True)
    failed |= wrong != ""
with concurrent.futures.ThreadPoolExecutor(JOBS) as pool:
    for line in pool.map(plant, wanted):
        print(line, flush=True)
        failed |= not line.startswith("found")
sys.exit(1 if failed else 0)
