#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
"""same.py: what tools/same.sh makes for BroadcomV3D71Same.h and what has to come out.

  same.py words <same.ll> <to>    that module with one word changed at a time: <to>/same-*.ll must have the name of <to>/base.ll, <to>/other-*.ll another one each,
                                  <to>/bytes-*.ll are to be taken by their bytes
  same.py bits <to>               modules written bit by bit that a reader could hang at, run out of memory or read too far: <to>/*.bc
  same.py judge <names> [<module whose text counts>...]    <names>: what `same names` printed. Two functions have one name exactly if their text by llvm-dis is
                                  one but for what BroadcomV3D71Same.h leaves out; and same-, other- and bytes- are kept
  same.py turned <base.bc> <folder>   modules with bits turned whose name has stayed: their text has, too, or LLVM reads them no more
"""
import collections, glob, os, re, struct, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

DIS = os.environ.get("LLVM", "/opt/homebrew/opt/llvm") + "/bin/llvm-dis"

# The version alone: the same function
SAME = {
    "system": ("macosx26.5.0", "macosx26.7.5"),
    "system-27": ("macosx26.5.0", "macosx27.0.0"),
    "sdk": ("[2 x i32] [i32 26, i32 5]}", "[3 x i32] [i32 26, i32 7, i32 4]}"),
    "sdk-one": ("[2 x i32] [i32 26, i32 5]}", "[1 x i32] [i32 27]}"),
    "sdk-numbers": ("[2 x i32] [i32 26, i32 5]}", "[2 x i32] [i32 27, i32 300]}"),
    "compiler": ("32023.884 (metalfe-32023.884)", "32023.886 (metalfe-32023.886.1)"),
    "place": ("/a/place/of/same.metal", "/Another/place/much/further/away/with/a/longer/name/of/same.metal"),
    "digest": ('"00112233', '"DEADBEEF'),
    "digest-stitched": ('"FF112233', '"0EADBEEF'),
}
# Anything else: another function, also where it seems to say nothing
OTHER = {
    "arch": ("air64_v28", "air64_v29"), "no-system": ("macosx26.5.0", "macosx"), "phone": ("macosx26.5.0", "ios26.5.0"), "word": ("macosx26.5.0", "macosx26.5.0-simulator"), "word-other": ("macosx26.5.0", "macosx26.5.0-simulated"),
    "layout": ("n8:16:32", "n8:16:32:64"), "source": ('source_filename = "same"', 'source_filename = "some"'), "name": ("@same", "@some"),
    "table": ("[2 x i32] [i32 26, i32 5], align 4", "[2 x i32] [i32 26, i32 7], align 4"), "table-aligned": ("i32 5], align 4", "i32 5], align 8"),
    "table-visible": ("@table = internal", "@table = dso_local"), "global-constant": ("%struct.Row { [2 x i32] zeroinitializer,", "%struct.Row { [2 x i32] undef,"),
    "global-number": ("5.000000e-01", "2.500000e-01"), "struct": ("type { [2 x i32], float }", "type <{ [2 x i32], float }>", "Row { [2 x i32] [i32 1, i32 2], float 5.000000e-01 }", "Row <{ [2 x i32] [i32 1, i32 2], float 5.000000e-01 }>",
                                              "Row { [2 x i32] zeroinitializer, float 2.000000e+00 }", "Row <{ [2 x i32] zeroinitializer, float 2.000000e+00 }>"), "struct-name": ("%struct.Row", "%struct.Raw"),
    "attribute": ('"air-buffer-no-alias"', '"air-buffer-alias"'), "argument": ("noundef writeonly", "noundef"), "fast-attribute": ('"no-nans-fp-math"="true"', '"no-nans-fp-math"="false"'),
    "aligned": ("%at, align 4", "%at, align 2"), "volatile": ("%a = load float", "%a = load volatile float"), "stored": ("store float", "store volatile float"),
    "fast": ("fmul fast float", "fmul nnan float"), "not-fast": ("fmul fast float", "fmul float"), "fast-call": ("call fast float", "call float"), "tail": ("tail call", "call"),
    "number": ("1.500000e+00", "1.750000e+00"), "minus": ("fsub float %c, %a", "fsub float %a, %c"), "wraps": ("add nsw", "add"), "one": ("and i32 %n, 1", "and i32 %n, 3"),
    "less": ("icmp ult i32 %i, 7", "icmp slt i32 %i, 7"), "seven": ("icmp ult i32 %i, 7", "icmp ult i32 %i, 6"), "way": ("label %less, label %more", "label %more, label %less"),
    "cases": ("i32 1, label %more\n    i32 5, label %end", "i32 5, label %more\n    i32 1, label %end"), "case": ("i32 5, label %end", "i32 6, label %end"), "case-way": ("i32 1, label %more", "i32 1, label %end"), "inbounds": ("%tp = getelementptr inbounds", "%tp = getelementptr"),
    "member": ("i64 %kw, i32 1", "i64 %kw, i32 0, i32 1"), "cast": ("uitofp", "sitofp"), "chosen": ("float %tf, float %r", "float %r, float %tf"),
    "from-what": ("[ %c, %entry ], [ %d, %less ]", "[ %a, %entry ], [ %d, %less ]"), "from-where": ("[ %c, %entry ], [ %d, %less ]", "[ %d, %entry ], [ %c, %less ]"), "order": ("<2 x i32> zeroinitializer", "<2 x i32> <i32 1, i32 1>"),
    "place-in": ("float %e, i32 0", "float %e, i32 1"), "place-out": ("%v, i32 1", "%v, i32 0"), "place-wide": ("%v, i32 1", "%v, i64 1"), "zeros": ("store i8 0, ptr addrspace(1) %to, align 1\n  store i16 0,", "store i16 0, ptr addrspace(1) %to, align 1\n  store i8 0,"),
    "flag": ('!"wchar_size", i32 4', '!"wchar_size", i32 2'), "flag-way": ('i32 2, !"SDK Version"', 'i32 1, !"SDK Version"'), "flag-name": ("SDK Version", "SDK version"),
    "sdk-kind": ("[2 x i32] [i32 26, i32 5]}", "[2 x i16] [i16 26, i16 5]}"), "sdk-long": ("[2 x i32] [i32 26, i32 5]}", "[5 x i32] [i32 26, i32 5, i32 1, i32 1, i32 1]}"),
    "sdk-twice": ("!llvm.module.flags = !{!0,", '!24 = !{i32 1, !"SDK Version", [2 x i32] [i32 1, i32 2]}\n!llvm.module.flags = !{!0, !24,'),
    "ident": ("Apple metal version", "Our metal version"), "ident-where": ("!llvm.ident", "!llvm.idents"), "air": ("i32 2, i32 8, i32 0", "i32 2, i32 9, i32 0"),
    "language": ('"Metal", i32 4', '"Metal", i32 3'), "option": ("fast_math_enable", "fast_math_disable"), "place-kind": ('"/a/place', '"a/place'),
    "binding": ('i32 1, i32 1, !"air.read"', 'i32 2, i32 1, !"air.read"'), "kernel": ("!air.kernel", "!air.kernal"), "access": ('"air.read"', '"air.read_write"'),
    "setting": ('i32 3, !"uint", i32 3', 'i32 4, !"uint", i32 3'), "digest-short": ("DDEEFF\"}\n!18", "DDEEF\"}\n!18"), "digest-name": ('!17 = !{!"air.module_signature"', '!17 = !{!"air.module_signed"'),
    "letters": ('!"from"}', '!"form"}'), "tree": ('!"omnipotent char"', '!"omnipotens char"'), "note": ("%at, align 4, !tbaa !20", "%at, align 4"),
}
# What is left out counts as soon as anything else in the module names it. Each of these with the first version and with another: two names
NAMED = {
    "kernel-names-compiler": ("!10 = !{!11, !12, !13}", "!10 = !{!11, !12, !13, !3}", "compiler"), "kernel-names-text": ('!9 = !{}', '!9 = !{!"Apple metal version 32023.884 (metalfe-32023.884)"}', "compiler"),
    "kernel-names-digest": ("!10 = !{!11, !12, !13}", "!10 = !{!11, !12, !13, !17}", "digest"), "kernel-names-digests": ("!10 = !{!11, !12, !13}", "!10 = !{!11, !12, !13, !16}", "digest-stitched"),
    "kernel-names-sdk": ("!10 = !{!11, !12, !13}", "!10 = !{!11, !12, !13, !0}", "sdk"), "load-names-compiler": ("%at, align 4, !tbaa !20", "%at, align 4, !air.thing !3", "compiler"),
    "list-names-sdk": ("!air.compile_options = !{!6}", "!air.compile_options = !{!6, !0}", "sdk"), "list-names-compiler": ("!air.compile_options = !{!6}", "!air.compile_options = !{!6, !3}", "compiler"),
    "digest-elsewhere": ("!15 = !{!\"air.linked_constants_signature\"", "!15 = !{!\"air.linked_constants\"", "digest"),
}
# What it does not know
BYTES = {
    "alias": ("\ndefine void", "\n@other = alias [2 x i32], ptr addrspace(2) @table\n\ndefine void"), "asm": ("\n%struct.Row = type", "\nmodule asm \"nothing\"\n%struct.Row = type"),
    "atomic": ("ret void", "fence seq_cst\n  ret void"), "comdat": ("\ndefine void", "\n$same = comdat any\n\ndefine void", "local_unnamed_addr #0 {", "local_unnamed_addr #0 comdat {"),
    "debug": ("!air.kernel = !{!8}", "!air.kernel = !{!8}\n!24 = !DIFile(filename: \"same.metal\", directory: \"/a/place\")\n!25 = !{i32 2, !\"Debug Info Version\", i32 3}\n!llvm.dbg.other = !{!24}",
              "!llvm.module.flags = !{", "!llvm.module.flags = !{!25, "),
}


def words(source, to):
    text = open(source).read()

    def put(name, *changes, of=text):
        for old, new in zip(changes[::2], changes[1::2]):
            if old not in of:
                sys.exit(f"same: FAILED: {source} has no {old!r}")
            of = of.replace(old, new)
        open(f"{to}/{name}.ll", "w").write(of)
        return of

    open(f"{to}/base.ll", "w").write(text)
    for name, change in SAME.items():
        put("same-" + name, *change)
    whole = text
    for name in ("system", "sdk", "compiler", "place", "digest", "digest-stitched"):
        whole = whole.replace(*SAME[name])
    open(f"{to}/same-all.ll", "w").write(whole)
    for name, change in OTHER.items():
        put("other-" + name, *change)
    for name, (old, new, version) in NAMED.items():
        first = put(f"other-{name}-1", old, new)
        put(f"other-{name}-2", *SAME[version], of=first)
    for name, change in BYTES.items():
        put("bytes-" + name, *change)


class Bits:
    """A module bit by bit, without an abbreviation of its own"""
    def __init__(self):
        self.bits, self.at = [], []

    def fixed(self, value, width):
        self.bits += [value >> i & 1 for i in range(width)]

    def variable(self, value, width):
        while value >> (width - 1):
            self.fixed(value & ((1 << (width - 1)) - 1) | 1 << (width - 1), width)
            value >>= width - 1
        self.fixed(value, width)

    def align(self):
        self.bits += [0] * (-len(self.bits) % 32)

    def begin(self, block, outer):
        self.fixed(1, outer), self.variable(block, 8), self.variable(4, 4), self.align()
        self.at.append(len(self.bits))
        self.fixed(0, 32)

    def end(self):
        self.fixed(0, 4), self.align()
        at = self.at.pop()
        self.bits[at:at + 32] = [(len(self.bits) - at - 32) // 32 >> i & 1 for i in range(32)]

    def record(self, code, *numbers):
        self.fixed(3, 4)
        for n in (code, len(numbers), *numbers):
            self.variable(n, 6)

    def bytes(self):
        self.align()
        return b"BC\xc0\xde" + bytes(sum(b << i for i, b in enumerate(self.bits[k:k + 8])) for k in range(0, len(self.bits), 8))


def bits(to):
    def module(name, types=(), constants=None, tail=lambda b: None, strings=True):
        b = Bits()
        b.begin(13, 2), b.record(1, *b"ours"), b.record(2, 0), b.end()
        b.begin(8, 2), b.record(1, 2)
        b.begin(17, 4), b.record(1, len(types))
        for t in types:
            b.record(*t)
        b.end()
        if constants is not None:
            b.begin(11, 4)
            for c in constants:
                b.record(*c)
            b.end()
        tail(b)
        b.end()
        if strings:
            b.begin(23, 2), b.fixed(2, 4), b.variable(2, 5), b.fixed(1, 1), b.variable(1, 8), b.fixed(0, 1), b.fixed(5, 3), b.fixed(4, 4), b.variable(0, 6), b.align(), b.end()
        open(f"{to}/{name}.bc", "wb").write(b.bytes())

    number = (7, 32)
    module("same-little", [number], [(1, 0), (4, 14)])
    module("deep-types", [number] + [(11, 2, i) for i in range(4000)])                                     # an array of arrays of arrays
    module("deep-types-backwards", [(11, 2, i + 1) for i in range(4000)] + [number])
    module("deep-circle", [(11, 2, 1), (11, 2, 0)])                                                        # each in the other
    module("deep-constants", [number, (18, 0, 0)], [(1, 1)] + [(7, i + 1) for i in range(4000)] + [(2,)])
    module("deep-constants-circle", [number, (18, 0, 0)], [(1, 1), (7, 1), (7, 0)])
    module("beyond-type", [(11, 2, 7)])
    module("beyond-value", [number, (18, 0, 0)], [(1, 1), (7, 1 << 40)])
    module("many-rows", [number], [(1, 0)] + [(2,)] * 300000)
    module("many-uses", [number, (18, 0) + (0,) * 5000], [(1, 1)] + [(7,) + (5000,) * 5000] * 40)          # each names the last a great many times

    def long_record(b):
        b.fixed(3, 4), b.variable(2, 6), b.variable((1 << 32) - 1, 6)

    def long_block(b):
        b.fixed(1, 4), b.variable(15, 8), b.variable(4, 4), b.align(), b.fixed((1 << 32) - 1, 32)

    def nested(b):  # a block in a block in a block
        for _ in range(5000):
            b.fixed(1, 4), b.variable(12, 8), b.variable(4, 4), b.align(), b.fixed(1000, 32)

    def empty_array(b):  # an abbreviation whose numbers have no bits, and a record of 2^32 of these
        b.fixed(2, 4), b.variable(3, 5), b.fixed(1, 1), b.variable(2, 8), b.fixed(0, 1), b.fixed(3, 3), b.fixed(0, 1), b.fixed(1, 3), b.variable(0, 5)
        b.fixed(4, 4), b.variable((1 << 32) - 1, 6)

    def literal_array(b):
        b.fixed(2, 4), b.variable(3, 5), b.fixed(1, 1), b.variable(2, 8), b.fixed(0, 1), b.fixed(3, 3), b.fixed(1, 1), b.variable(0, 8)
        b.fixed(4, 4), b.variable((1 << 32) - 1, 6)

    def many_abbreviations(b):
        for _ in range(30000):
            b.fixed(2, 4), b.variable(1, 5), b.fixed(1, 1), b.variable(2, 8)

    for tail in long_record, long_block, nested, empty_array, literal_array, many_abbreviations:
        module(tail.__name__, [number], tail=tail)
    module("no-strings", [number], strings=False)
    open(f"{to}/nothing.bc", "wb").write(b"")
    open(f"{to}/magic.bc", "wb").write(b"BC\xc0\xde")
    open(f"{to}/wrapped-nothing.bc", "wb").write(struct.pack("<5I", 0x0B17C0DE, 0, 20, 0, 0xFFFFFFFF))
    open(f"{to}/wrapped-beyond.bc", "wb").write(struct.pack("<5I", 0x0B17C0DE, 0, 20, 1 << 31, 0xFFFFFFFF) + b"BC\xc0\xde" * 4)
    open(f"{to}/wrapped-before.bc", "wb").write(struct.pack("<5I", 0x0B17C0DE, 0, 0xFFFFFFF0, 32, 0xFFFFFFFF) + b"BC\xc0\xde" * 8)


def text_of(file):
    """What LLVM reads of a module, without what the header names. None: it reads nothing"""
    done = subprocess.run([DIS, "-o", "-", "-"], stdin=open(file, "rb"), capture_output=True)
    if done.returncode != 0:
        return None
    text = done.stdout.decode("latin1")
    text = re.sub(r'^(target triple = "[^"-]*-[^"-]*-macosx)\d[\d.]*(?=["-])', r"\1V", text, flags=re.M)
    lines = dict(re.findall(r"^(!\d+) = (.*)$", text, re.M))
    lists = dict(re.findall(r"^!([\w.]+) = !\{(.*)\}$", text, re.M))
    uses = lambda what: len(re.findall(re.escape(what) + r"(?![\w.])", text))
    left = {}
    flags = [n for n in lists.get("llvm.module.flags", "").split(", ") if '!"SDK Version", [' in lines.get(n, "")]
    if len(flags) == 1 and uses(flags[0]) == 2:  # its own line, and the list
        left[flags[0]] = re.sub(r"\[[1-4] x i32\] \[[^]]*\]\}$", "V}", lines[flags[0]])
    for name, begins in ("llvm.ident", "Apple metal version "), ("air.source_file_name", "/"):
        for n in lists.get(name, "").split(", "):
            found = re.fullmatch(r'!\{(!"' + re.escape(begins) + r'[^"]+")\}', lines.get(n, ""))
            if found and uses(n) == 1 + lists[name].split(", ").count(n) and text.count(found[1]) == 1:
                left[n] = "!{V}"
    stitched = [m[1] for m in re.finditer(r'^!\d+ = !\{!"air.stitching_modules_signature", !\d+, (!\d+)\}$', text, re.M)]
    allowed = [line for line in lines.values() if line.startswith('!{!"air.linked_constants_signature", ')] + [lines[n] for n in stitched if uses(n) == 2]
    for n, line in lines.items():
        found = re.fullmatch(r'!\{!"air.module_signature", (!"[0-9A-F]{64}")\}', line)
        if found and text.count(found[1]) == 1 and uses(n) == 1 + sum(len(re.findall(re.escape(n) + r"(?!\d)", a)) for a in allowed):
            left[n] = '!{!"air.module_signature", V}'
    for n, line in left.items():
        text = text.replace(f"\n{n} = {lines[n]}\n", f"\n{n} = {line}\n")
    return text


def judge(names):
    rows = [line.split() for line in open(names)]
    with ThreadPoolExecutor(4) as pool:
        texts = dict(zip([r[3] for r in rows], pool.map(text_of, [r[3] for r in rows])))
    bad, of = 0, collections.defaultdict(list)
    def wrong(what):
        nonlocal bad
        bad += 1
        if bad < 12:
            print("same: FAILED:", what)
    base = {os.path.dirname(f): n for n, _, _, f in rows if os.path.basename(f) == "base.bc"}
    counts = collections.Counter()
    for name, read, _, file in rows:
        short, folder = os.path.basename(file), os.path.dirname(file)
        kind = short.split("-")[0] if folder in base else "file"
        counts[kind] += 1
        if texts[file] is None:
            wrong(f"{file} is no module")
        if (read == "0") != (kind == "bytes"):
            wrong(f"{file} is {'read' if read == '1' else 'taken by its bytes'}")
        if kind == "same" and name != base[folder]:
            wrong(f"{file} has another name")
        if kind in ("other", "bytes") and name == base[folder]:
            wrong(f"{file} has the same name")
        if kind != "bytes":
            of[name].append(file)
    by_text = collections.defaultdict(set)
    for name, files in of.items():
        if len({texts[f] for f in files}) > 1:
            wrong(f"one name for several functions: {' '.join(files[:4])}")
        for f in files:
            by_text[texts[f]].add(name)
    for text, found in by_text.items():
        if len(found) > 1:
            wrong(f"several names for one function: {' '.join(of[n][0] for n in list(found)[:4])}")
    print(f"same: {len(rows)} modules, {len(by_text)} functions, {len(of)} names; with a word changed: {counts['same']} the same, {counts['other']} others, {counts['bytes']} by their bytes"
          + (f"; {bad} FAILED" if bad else ""))
    return bad != 0


def turned(base, folder):
    files = sorted(glob.glob(folder + "/*.bc"))
    was = text_of(base)
    with ThreadPoolExecutor(4) as pool:
        texts = list(pool.map(text_of, files))
    others = [f for f, t in zip(files, texts) if t is not None and t != was]
    for f in others[:4]:
        print(f"same: FAILED: {f} has the name of {base}, and is another function")
    print(f"same: {len(files)} with bits turned that keep their name: {sum(t == was for t in texts)} are the same function, {sum(t is None for t in texts)} are none any more, {len(others)} others")
    return bool(others)


if __name__ == "__main__":
    if len(sys.argv) < 3 or sys.argv[1] not in ("words", "bits", "judge", "turned"):
        sys.exit(__doc__)
    sys.exit({"words": words, "bits": bits, "judge": judge, "turned": turned}[sys.argv[1]](*sys.argv[2:]))
