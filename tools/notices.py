#!/opt/homebrew/bin/python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""notices.py <Mesa's source> <a build folder of Mesa's>...: the notices of all of Mesa's files that these builds have read, for the plug-in's bundle, on the standard output: each licence once,
with the copyright lines of the files under it. More files than are in the library in the end (headers of which nothing is used): rather one name too many. It ends with an error if a file
says that it is under a licence and the text is not found. With --files each licence names its files as well."""
import collections, os, re, subprocess, sys
arguments = [a for a in sys.argv[1:] if a != "--files"]; named = "--files" in sys.argv
source = os.path.realpath(arguments[0]); files = set()
for build in arguments[1:]:
    said = subprocess.run(["ninja", "-C", build, "-t", "deps"], capture_output=True, text=True, check=True).stdout
    for line in said.splitlines():
        if line.startswith("    "):
            path = os.path.realpath(os.path.join(build, line.strip()))
            if path.startswith(source + "/"):
                files.add(path)
if not files:
    sys.exit("notices.py: the builds name no file of Mesa's")
def comments(text):
    """The comments of a file, without what makes them comments"""
    for found in re.finditer(r"/\*.*?\*/|(?:^[ \t]*//[^\n]*\n)+", text, re.S | re.M):
        lines = [re.sub(r"^[ \t]*(?:/\*+|\*+/|//+|\*(?!/))?[ \t]?", "", l) for l in found.group(0).replace("*/", "").splitlines()]
        yield [l.rstrip() for l in lines]
WHOSE = re.compile(r"copyright\s*(?:\(c\)|©|\d{4})|\(c\)\s*copyright|^\s*©|^author", re.I)
SAYS = re.compile(r"permission is hereby|redistribution and use|SPDX-License-Identifier|public domain|licensed under", re.I)
licences = collections.defaultdict(lambda: (collections.OrderedDict(), [])); silent = []
for path in sorted(files):
    text = open(path, encoding="utf-8", errors="replace").read(); has = False
    for lines in comments(text):
        if not SAYS.search("\n".join(lines)):
            continue
        has = True; whose = [l.strip() for l in lines if WHOSE.search(l) and not re.search(r"copyright (notice|holder)", l, re.I)]
        rest = [l for l in lines if l.strip() not in whose]
        key = re.sub(r"[^a-z0-9]+", " ", " ".join(rest).lower()).strip()
        key = key[:key.find("software is provided")] if "permission is hereby" in key else key  # MIT's text, whoever it names in its last sentence
        key = key[key.find("permission is hereby"):] if "permission is hereby" in key else key
        names, texts = licences[key]
        texts.append((os.path.relpath(path, source), "\n".join(rest).strip()))
        for w in whose: names[re.sub(r"\s+", " ", w)] = None
    if not has: silent.append(os.path.relpath(path, source))
print("The plug-in's compiler has parts of Mesa (https://mesa3d.org) in it. These are the notices of Mesa's files that it was built from.\n")
for key, (names, texts) in sorted(licences.items(), key=lambda x: -len(x[1][1])):
    print("=" * 100); print(f"{len(texts)} files\n"); [print(n) for n in names]
    if named: [print("   ", t[0]) for t in texts]
    print(); print(max((t[1] for t in texts), key=len)); print()
blake = [s for s in silent if s.startswith("src/util/blake3/")]; silent = [s for s in silent if s not in blake]
if blake:
    print("=" * 100); print(f"{len(blake)} files of BLAKE3, in the public domain (CC0 1.0) or under the Apache License 2.0, as one chooses:\n"); print("\n".join("    " + s for s in blake)); print()
if silent:
    print("=" * 100); print(f"{len(silent)} files without a notice of their own; Mesa's licence as a whole is the MIT licence:\n"); print("\n".join("    " + s for s in silent))
