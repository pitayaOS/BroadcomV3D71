#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""made.py: which making of programs a compiler library is. Kept programs have it in their names (struct v3dc_made in compiler/pipeline.h), so another making's are never taken for its own.
  made.py sources                         a digest of the sources that decide what the compiler makes: compiler/, Mesa's compiler as it lies in build/mesa/src, and LLVM's version. Not of comments
                                          left out, nor of folders, the machine or the profile: none of these changes a program
  made.py write <to.c> [<profile>]        the library's word on itself, as a source for tools/compiler.sh. The making is that of compiler/made.txt for these sources; sources that are not
                                          listed there are a making of their own, called by their digest
  made.py like <library> <to.c>           the same source for a library that is to say what that one says: a test's, which stands before the real one
  made.py read <library>...               making, sources and profile of each, and the makings before it that it knows
  made.py set <library> <word>=<value>... in a library that is there, for tests: making=<32 digits>, sources=<32 digits>, profile=<name>, before=<32 digits>:<rule>, sizes=<number>. To be signed after
  made.py list <making> [<making>:<rule>] adds a line for the sources as they are to compiler/made.txt. tools/made.sh does that, after it has compared
  made.py differ <folder> <folder>        two folders of kept programs, made by two compilers under the same names: how many programs, how many other files, how many differ, how many are the same but say
                                          something that the first had no word for (fields that have come at the ends of structures), and which differ
  made.py lengths <folder> <folder> <names>    of these programs, which both folders have: how many instructions for fragments each has in the one and in the other
  made.py rule <name>                     its number"""
import hashlib
import os
import re
import struct
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
LIST = os.environ.get("MADE") or os.path.join(ROOT, "compiler/made.txt")
MAGIC, BEFORE = b"V3Dmade\0", 4
FORM = "<8s16s16s24sII" + "16sII" * BEFORE     # struct v3dc_made
RULES = {"drops": 1}                            # enum v3dc_rule: what may be otherwise than in a making before


def sources():
    names = []
    for name in sorted(os.listdir(os.path.join(ROOT, "compiler"))):
        if name.endswith((".c", ".h")) and name != "airc.c":
            names.append(("compiler/" + name, os.path.join(ROOT, "compiler", name)))
    mesa = os.path.join(ROOT, "build/mesa/src/src")
    if not os.path.isdir(mesa):
        sys.exit("made.py: no Mesa in build/mesa/src: tools/shaders.sh")
    for part in ("broadcom/cle", "broadcom/common", "broadcom/compiler", "broadcom/qpu", "compiler", "util"):
        for folder, folders, files in os.walk(os.path.join(mesa, part)):
            folders.sort()
            for name in files:
                if name.endswith((".c", ".h", ".cpp", ".hpp", ".py", ".xml", ".inc", ".l", ".y", ".ll", ".yy")):
                    path = os.path.join(folder, name)
                    names.append(("mesa/" + os.path.relpath(path, mesa), path))
    whole = hashlib.sha256()
    for name, path in sorted(names):
        with open(path, "rb") as file:
            whole.update(name.encode() + b"\0" + hashlib.sha256(file.read()).digest())
    with open(os.path.join(ROOT, "tools/llvm.sh")) as file:
        whole.update(re.search(r"\bversion=([0-9.]+)", file.read()).group(1).encode())
    return whole.hexdigest()[:32]


def listed(of):
    """the making of these sources, those before it: [(making, rule)], and whether they are in the list"""
    try:
        with open(LIST) as file:
            for line in file:
                words = line.split("#")[0].split()
                if words and words[0] == of:
                    return words[1], [(w.split(":")[0], RULES[w.split(":")[1]]) for w in words[2:]], True
    except FileNotFoundError:
        pass
    return of, [], False


def packed(making, of, profile, before, sizes=0):
    if len(before) > BEFORE or len(profile) > 23:
        sys.exit("made.py: more makings, or a longer name, than there is room for")
    rows = []
    for one, rule in before + [("0" * 32, 0)] * (BEFORE - len(before)):
        rows += [bytes.fromhex(one), rule, 0]
    return struct.pack(FORM, MAGIC, bytes.fromhex(making), bytes.fromhex(of), profile.encode(), len(before), sizes, *rows)


def written(making, of, profile, before, path):
    """the same as the compiler's own source, as only that knows how long its structures are"""
    packed(making, of, profile, before)
    digits = lambda one: "{ %s }" % ", ".join("0x" + one[k:k + 2] for k in range(0, 32, 2))
    with open(path, "w") as file:
        file.write('/* tools/made.py wrote this */\n#include "pipeline.h"\n'
                   '__attribute__((used, visibility("hidden"), section("__TEXT,__v3dmade"), aligned(8))) static const struct v3dc_made made = {\n'
                   '\t.magic = V3DC_MADE_MAGIC, .making = %s,\n\t.sources = %s,\n\t.profile = "%s", .before_count = %d, .sizes = V3DC_SIZES,\n\t.before = { %s },\n};\n'
                   % (digits(making), digits(of), profile, len(before), ", ".join("{ .making = %s, .rule = %d }" % (digits(one), rule) for one, rule in before) or "{ .rule = 0 }"))


def source(data, path):
    with open(path, "w") as file:
        file.write("/* tools/made.py wrote this: struct v3dc_made of compiler/pipeline.h */\n"
                   '__attribute__((used, visibility("hidden"), section("__TEXT,__v3dmade"), aligned(8))) static const unsigned char made[] = { %s };\n' % ", ".join("0x%02x" % b for b in data))


def places(data):
    """where the section __TEXT,__v3dmade is in each part of a library"""
    fat = struct.unpack_from(">I", data)[0] == 0xCAFEBABE
    for start in [struct.unpack_from(">5I", data, 8 + 20 * k)[2] for k in range(struct.unpack_from(">I", data, 4)[0])] if fat else [0]:
        magic, _, _, _, commands = struct.unpack_from("<5I", data, start)
        at, found = start + 32, None
        for _ in range(commands if magic == 0xFEEDFACF else 0):
            command, size = struct.unpack_from("<2I", data, at)
            for k in range(struct.unpack_from("<I", data, at + 64)[0] if command == 0x19 else 0):
                section = at + 72 + 80 * k
                if data[section:section + 16].rstrip(b"\0") == b"__v3dmade":
                    found = start + struct.unpack_from("<I", data, section + 48)[0]
            at += size
        yield found


def read(path):
    with open(path, "rb") as file:
        data = file.read()
    all = []
    for at in places(data):
        words = struct.unpack_from(FORM, data, at) if at is not None else None
        if words is None or words[0] != MAGIC:
            return None
        all.append(words)
    return all[0] if all and all.count(all[0]) == len(all) else None


def apart(body):
    """a kept program: its kind, its structure without the version, and all that is behind that. (struct Kept and struct KeptKernel in BroadcomV3D71Compiler.m)"""
    magic, _, _, size = struct.unpack_from("<4I", body)
    return magic, bytes(body[20:16 + size]), bytes(body[16 + size:])


def compared(one, other):
    """0: the same; 1: the same, but the longer structure says something in what the other has not; 2: another"""
    if one is None or other is None or type(one) is not type(other):
        return 2
    if isinstance(one, bytes):
        return 0 if one == other else 2
    length = min(len(one[1]), len(other[1]))
    if one[0] != other[0] or one[2] != other[2] or one[1][:length] != other[1][:length]:
        return 2
    return 1 if any(one[1][length:]) or any(other[1][length:]) else 0


def kept(folder):
    """what is kept in a folder by name, but for what says who made it: which sources, and with these the check sum (struct Origin and keysIn() in BroadcomV3D71Compiler.m)"""
    found = {}
    for name in os.listdir(folder):
        kind = name.rpartition(".v3dc")[2] if ".v3dc" in name else None
        if kind is None or kind in ("a", "f") or name.endswith(".new"):
            continue
        with open(os.path.join(folder, name), "rb") as file:
            body = bytearray(file.read()[40:])
        if kind == "":
            body[-48:-32] = bytes(16)
            found[name] = apart(body)
            continue
        elif kind == "k":
            del body[-16:]
        elif kind == "c" and len(body) > 16:
            del body[1:17]
        found[name] = bytes(body)
    return found


def said(words):
    before = [(words[6 + 3 * k].hex(), words[7 + 3 * k]) for k in range(words[4])]
    return words[1].hex(), words[2].hex(), words[3].rstrip(b"\0").decode(), before


def main():
    what, more = sys.argv[1] if len(sys.argv) > 1 else "", sys.argv[2:]
    if what == "sources":
        print(sources())
    elif what == "write" and 1 <= len(more) <= 2:
        of = sources()
        making, before, known = listed(of)
        written(making, of, more[1] if len(more) > 1 else "", before, more[0])
        print(making + ("" if known else ", one of its own: these sources are not in compiler/made.txt (tools/made.sh)"))
    elif what == "like" and len(more) == 2:
        words = read(more[0])
        if words is None:
            sys.exit(f"made.py: {more[0]} does not say which making it is")
        source(struct.pack(FORM, *words), more[1])
    elif what == "read" and more:
        for path in more:
            words = read(path)
            if words is None:
                sys.exit(f"made.py: {path} does not say which making it is, or its parts differ")
            making, of, profile, before = said(words)
            print("making", making, "sources", of, "profile", profile or "none", *["after %s:%u" % b for b in before])
    elif what == "set" and len(more) > 1:
        words = read(more[0])
        if words is None:
            sys.exit(f"made.py: {more[0]} does not say which making it is")
        now, sizes = dict(zip(("making", "sources", "profile", "before"), said(words))), words[5]
        for word in more[1:]:
            key, value = word.split("=", 1)
            if key == "before":
                now[key] = now[key] + [(value.split(":")[0], int(value.split(":")[1]))] if value else []
            elif key == "sizes":
                sizes = int(value)
            elif key in now:
                now[key] = value
            else:
                sys.exit("made.py: there is no word " + key)
        data = bytearray(open(more[0], "rb").read())
        new = packed(now["making"], now["sources"], now["profile"], now["before"], sizes)
        for at in places(data):
            data[at:at + len(new)] = new
        with open(more[0], "r+b") as file:
            file.write(data)
    elif what == "rule" and len(more) == 1:
        print(RULES[more[0]] if more[0] in RULES else sys.exit("made.py: there is no rule " + more[0]))
    elif what == "differ" and len(more) == 2:
        one, other = kept(more[0]), kept(more[1])
        programs = sum(name.endswith(".v3dc") for name in one)
        how = {name: compared(one.get(name), other.get(name)) for name in one.keys() | other.keys()}
        differ = sorted(name for name in how if how[name] == 2)
        print(programs, len(one) - programs, len(differ), sum(k == 1 for k in how.values()))
        print("\n".join(differ), end="\n" if differ else "")
    elif what == "lengths" and len(more) == 3:
        one, other = kept(more[0]), kept(more[1])
        rows = []
        for name in open(more[2]).read().split():
            both = [f[name] for f in (one, other) if isinstance(f.get(name), tuple)]
            if len(both) == 2:
                # struct v3dc_pipeline: the version (apart() leaves it out), the error, two names, and at a multiple of 8 `fragment`: a pointer, then its instructions
                rows.append([struct.unpack_from("<I", b[1], (4 + 256 + 2 * 96 + 7) // 8 * 8 + 8 - 4)[0] for b in both] + [name])
        shorter, longer = sum(b < a for a, b, _ in rows), sum(b > a for a, b, _ in rows)
        print(f"made: of {len(rows)} that both have {shorter} are shorter now, {longer} longer, {len(rows) - shorter - longer} as long;", " ".join(f"{a}>{b}" for a, b, _ in sorted(rows)[:24]))
    elif what == "list" and more:
        with open(LIST, "a") as file:
            file.write(" ".join([sources()] + more) + "\n")
    else:
        sys.exit(__doc__)


main()
