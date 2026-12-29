#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""stitched.py <functions> <results> [<how many, taken by lot>]: which of the functions that are made for stitching ([[stitchable]]: Core Image's, MPSGraph's, ShaderGraph's) translate.

<functions> is the folder of that name that tools/refusals.sh made: it keeps them as <library>/<name>.other.bc and does not try them, as a function alone is no program. So each gets a kernel here
that calls it, out of the function's own types: numbers come out of a buffer, textures, samplers and buffers are the kernel's own, and the result goes into a buffer. Then build/airc translates the
kernel as any other. What this cannot make a kernel for is counted by itself. The functions are Apple's and stay out of git: <results> belongs into build/.

LLVM's library is called from this one process (LLVM=<libLLVM.dylib>), as thousands of small programs are what costs a Mac most."""
import collections
import ctypes
import os
import random
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
lib = ctypes.CDLL(os.environ.get("LLVM", "/opt/homebrew/opt/llvm/lib/libLLVM.dylib"))
P = ctypes.c_void_p
for name, gives in (("LLVMContextCreate", P), ("LLVMCreateMemoryBufferWithMemoryRangeCopy", P), ("LLVMPrintModuleToString", P), ("LLVMContextDispose", None), ("LLVMDisposeMessage", None),
                    ("LLVMContextSetDiagnosticHandler", None)):
    getattr(lib, name).restype = gives
QUIET = ctypes.CFUNCTYPE(None, P, P)(lambda what, context: None)


def module(context, data):
    """The module of bitcode or text, or why not"""
    buffer, m, why = P(lib.LLVMCreateMemoryBufferWithMemoryRangeCopy(data, ctypes.c_size_t(len(data)), b"module")), P(), P()
    if lib.LLVMParseIRInContext(context, buffer, ctypes.byref(m), ctypes.byref(why)):
        return None, ctypes.string_at(why).decode(errors="replace")
    return m, ""


def split(text):
    """What a list in LLVM's text holds: the commas that are in no bracket"""
    parts, depth, quoted, now = [], 0, False, ""
    for c in text:
        quoted ^= c == '"'
        if not quoted:
            depth += c in "([{<"
            depth -= c in ")]}>"
            if c == "," and depth == 0:
                parts.append(now.strip())
                now = ""
                continue
        now += c
    return parts + ([now.strip()] if now.strip() else [])


def wrapped(text):
    """(the module's text with a kernel that calls its function, "") or (None, why not)"""
    visible = re.search(r"^!air\.visible = !\{!(\d+)\}$", text, re.M)
    node = visible and re.search(rf"^!{visible[1]} = !\{{ptr @(\"[^\"]*\"|[^,]*), (![0-9]+), (![0-9]+)", text, re.M)
    if not node:
        return None, "no visible function, or several"
    name = node[1]
    head = re.search(rf"^define (.*?)@{re.escape(name)}\((.*)\) (?:local_unnamed_addr|unnamed_addr|#|section|align|{{)", text, re.M)
    if not head:
        return None, "no function of that name"
    gives = head[1].strip()
    while (m := re.match(r"(internal|hidden|linkonce_odr|weak_odr|noundef|nofpclass\([^)]*\)|range\([^)]*\)|zeroext|signext|fastcc|dso_local) ", gives + " ")):
        gives = gives[m.end():].strip()
    nodes = {int(m[1]): m[2] for m in re.finditer(r"^!(\d+) = (?:distinct )?!\{(.*)\}$", text, re.M)}
    inputs = {}
    for entry in split(nodes.get(int(node[3][1:]), "")):
        if m := re.match(r'i32 (\d+), .*?!"air\.arg_type_name", !"([^"]*)"', nodes.get(int(entry[1:]), "") if entry[1:].isdigit() else ""):
            inputs[int(m[1])] = m[2]
    takes, body, after, call = ["ptr addrspace(1) %in", "ptr addrspace(1) %out", "i32 %at"], [], [], []
    own = [f'!{{i32 0, !"air.buffer", !"air.location_index", i32 29, i32 1, !"air.read_write", !"air.address_space", i32 1, !"air.arg_type_size", i32 4, !"air.arg_type_align_size", i32 4, '
           '!"air.arg_type_name", !"float", !"air.arg_name", !"in"}',
           f'!{{i32 1, !"air.buffer", !"air.location_index", i32 30, i32 1, !"air.read_write", !"air.address_space", i32 1, !"air.arg_type_size", i32 4, !"air.arg_type_align_size", i32 4, '
           '!"air.arg_type_name", !"float", !"air.arg_name", !"out"}', '!{i32 2, !"air.thread_position_in_grid", !"air.arg_type_name", !"uint", !"air.arg_name", !"at"}']
    buffers = textures = samplers = groups = 0
    for k, argument in enumerate(split(head[2])):
        kind, what, held = re.split(r" %\d+$", argument)[0], inputs.get(k, ""), None
        what = "sampler" if what == "__metal_sampler_t" else re.sub(r"^__metal_(\w+?)_(\dd|cube|buffer)(.*)_t$", r"\1\2\3<float, sample>", what).replace("_1d<", "1d<")
        if m := re.match(r'(%"?struct\.metal::(?:texture|depth|sampler)\S*)', kind):  # a texture that comes as Metal's class for it: one address
            held = re.search(rf"^{re.escape(m[1])} = type \{{ (ptr addrspace\(\d+\)) \}}$", text, re.M)
            kind = held[1] if held else kind
        by = re.search(r"(?:byval|sret)\((.*?)\) align", kind)
        space = re.match(r"ptr(?: addrspace\((\d+)\))?", kind)
        if space is None:
            kind = re.match(r"(<[^>]*>|\{.*\}|\[[^\]]*\]|%\S+|\w+)", kind)[1]
            body.append(f"  %p{k} = getelementptr i8, ptr addrspace(1) %in, i64 {64 * k}")
            if kind == "i1":
                body += [f"  %b{k} = load i8, ptr addrspace(1) %p{k}, align 1", f"  %v{k} = icmp ne i8 %b{k}, 0"]
            else:
                body.append(f"  %v{k} = load {kind}, ptr addrspace(1) %p{k}, align 4")
            call.append(f"{kind} %v{k}")
            continue
        space = int(space[1] or 0)
        if space == 0:
            if not by: # (a structure by an address: as many bytes as any of them has)
                body += [f"  %v{k} = alloca [256 x i8], align 16", f"  %p{k} = getelementptr i8, ptr addrspace(1) %in, i64 {64 * k}", f"  %w{k} = load [64 x i32], ptr addrspace(1) %p{k}, align 4",
                         f"  store [64 x i32] %w{k}, ptr %v{k}, align 16"]
                after.append(f"  %x{k} = load [64 x i32], ptr %v{k}, align 16")
                after += [f"  %q{k} = getelementptr i8, ptr addrspace(1) %out, i64 {512 + 256 * k}", f"  store [64 x i32] %x{k}, ptr addrspace(1) %q{k}, align 4"]
                call.append(f"ptr %v{k}")
                continue
            body += [f"  %v{k} = alloca {by[1]}, align 16", f"  %p{k} = getelementptr i8, ptr addrspace(1) %in, i64 {64 * k}", f"  %w{k} = load {by[1]}, ptr addrspace(1) %p{k}, align 4",
                     f"  store {by[1]} %w{k}, ptr %v{k}, align 16"]
            call.append(f"ptr {'sret' if 'sret(' in kind else 'byval'}({by[1]}) align 16 %v{k}")
            continue
        place = len(takes)
        takes.append(f"ptr addrspace({space}) %v{k}")
        if held:
            body.append(f"  %h{k} = insertvalue {m[1]} undef, ptr addrspace({space}) %v{k}, 0")
        call.append(f"{m[1]} %h{k}" if held else f"ptr addrspace({space}) %v{k}")
        if re.match(r"(array<)?(texture|depth)", what):
            if what.startswith("array"):
                return None, "an array of textures"
            how = "read_write" if "read_write" in what else "write" if "write" in what else "read" if ", read" in what else "sample"
            own.append(f'!{{i32 {place}, !"air.texture", !"air.location_index", i32 {textures}, i32 1, !"air.{how}", !"air.arg_type_name", !"{what}", !"air.arg_name", !"t{k}"}}')
            textures += 1
        elif what == "sampler":
            own.append(f'!{{i32 {place}, !"air.sampler", !"air.location_index", i32 {samplers}, i32 1, !"air.arg_type_name", !"sampler", !"air.arg_name", !"s{k}"}}')
            samplers += 1
        elif space in (1, 2, 3):
            number = groups if space == 3 else buffers
            groups, buffers = groups + (space == 3), buffers + (space != 3)
            own.append(f'!{{i32 {place}, !"air.buffer", !"air.location_index", i32 {number}, i32 1, !"air.{"read" if space == 2 else "read_write"}", !"air.address_space", i32 {space}, '
                       f'!"air.arg_type_size", i32 16, !"air.arg_type_align_size", i32 16, !"air.arg_type_name", !"{what or "float4"}", !"air.arg_name", !"b{k}"}}')
        else:
            return None, f"an argument in memory of kind {space} ({what or 'no type'})"
    if gives == "void":
        body.append(f"  call void @{name}({', '.join(call)})")
    else:
        body.append(f"  %r = call {gives} @{name}({', '.join(call)})")
        structure = re.search(rf"^{re.escape(gives)} = type (.*)$", text, re.M) if gives.startswith("%") else None
        inner = (structure[1] if structure else gives).strip()
        fields = split(re.sub(r"^<?\{(.*)\}>?$", r"\1", inner)) if re.match(r"<?\{", inner) else None
        for n, field in enumerate(fields if fields is not None else [gives]):
            value = "%r"
            if fields is not None:
                value = f"%f{n}"
                body.append(f"  {value} = extractvalue {gives} %r, {n}")
            if field == "i1":
                body.append(f"  %z{n} = zext i1 {value} to i32")
                field, value = "i32", f"%z{n}"
            body += [f"  %o{n} = getelementptr i8, ptr addrspace(1) %out, i64 {64 * n}", f"  store {field} {value}, ptr addrspace(1) %o{n}, align 4"]
    first = max(nodes, default=0) + 1
    lines = [f"!{first + 3 + i} = {line}" for i, line in enumerate(own)]
    text = re.sub(r"^!air\.visible = .*\n", "", text, flags=re.M)
    return (text + f"\ndefine void @the_kernel({', '.join(takes)}) {{\n" + "\n".join(body + after) + "\n  ret void\n}\n" + f"!air.kernel = !{{!{first}}}\n!{first} = !{{ptr @the_kernel, !{first + 1}, !{first + 2}}}\n"
            f"!{first + 1} = !{{}}\n!{first + 2} = !{{{', '.join(f'!{first + 3 + i}' for i in range(len(own)))}}}\n" + "\n".join(lines) + "\n"), ""


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    functions, results = sys.argv[1], sys.argv[2]
    files = [os.path.join(folder, f) for folder, _, names in os.walk(functions) for f in names if f.endswith(".other.bc")]
    files.sort()
    if len(sys.argv) > 3:
        files = sorted(random.Random(1).sample(files, min(int(sys.argv[3]), len(files))))
    counts, reasons, example, ready, others = collections.Counter(), collections.defaultdict(collections.Counter), {}, [], 0

    def refused(kind, why, file):
        why = re.sub(r"%[0-9]+", "%N", re.sub(r"@?air\.([a-z_]+(?:_[0-9a-z]+)*)[a-zA-Z0-9_.]*", r"air.\1", re.sub(r"(, at: | \(at ).*", "", why)))
        why = re.sub(r"\b[0-9]+\b", "N", why)[:140]
        counts[kind] += 1
        reasons[kind][why] += 1
        example.setdefault((kind, why), "/".join(file.split("/")[-2:]))

    for number, file in enumerate(files):
        context = P(lib.LLVMContextCreate())
        lib.LLVMContextSetDiagnosticHandler(context, QUIET, None)
        m, why = module(context, open(file, "rb").read())
        if m is not None:
            whole = P(lib.LLVMPrintModuleToString(m))
            text = ctypes.string_at(whole).decode()
            lib.LLVMDisposeMessage(whole)
            if '"air.stitching_info"' not in text:
                others += 1
                lib.LLVMContextDispose(context)
                continue
            text, why = wrapped(text)
            if text is not None:
                kept = os.path.join(results, "functions", os.path.basename(os.path.dirname(file)))
                os.makedirs(kept, exist_ok=True)
                kept = os.path.join(kept, f"{number}-{os.path.basename(file).removesuffix('.other.bc')[:120]}.bc")
                m, why = module(context, text.encode())
                if m is not None and lib.LLVMWriteBitcodeToFile(m, kept.encode()) == 0:
                    ready.append(kept)
                else:
                    text = None
                    open(kept[:-3] + ".ll", "w").write(why)
        if m is None or text is None:
            refused("without a kernel of ours", why.split("\n")[0], file)
        lib.LLVMContextDispose(context)
    airc, waits = os.environ.get("AIRC", os.path.join(HERE, "build/airc")), []

    def tried(files, **more):
        for k in range(0, len(files), 64):
            said = subprocess.run([sys.executable, "-I", os.path.join(HERE, "tools/try-functions.py"), airc, *files[k:k + 64]], stdout=subprocess.PIPE, text=True, errors="replace",
                                  env={**os.environ, **more}).stdout
            for line, file in zip(said.splitlines(), files[k:k + 64], strict=True):
                status, _, _, what = line.split(" ", 3)
                yield file, what.strip() if status == "0" else f"ended with status {status}: {what}", line

    with open(os.path.join(results, "list"), "w") as out:
        for file, what, line in tried(ready):
            print(line, file=out)
            if what == "translated":
                counts["translated"] += 1
            elif "not among the functions linked" in what:
                waits.append(file)
            else:
                refused("refused", what, file)
        # those that call functions which a pipeline links: once more, with functions in their place that do nothing
        for file, what, line in tried(waits, STANDIN="1"):
            print(line, "(with functions that do nothing)", file=out)
            if what == "translated":
                counts["waits"] += 1
            else:
                refused("refused", what, file)
    for kind in ("refused", "without a kernel of ours"):
        for why, n in reasons[kind].most_common():
            print(f"{n:6} {kind}: {why}\n         as {example[kind, why]}")
    all_ = sum(counts.values())
    print(f"stitched: {all_} functions made for stitching ({others} others left out): {counts['translated']} translated, {counts['waits']} once the functions are linked that they call, {counts['refused']} refused, {counts['without a kernel of ours']} without a kernel")
    sys.exit(all_ == 0)


main()
