#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# plants.sh [<script, as "once">...]: whether every planted mistake of the tests has its place in the sources as they are. Nothing is built, and it takes a second.
# A planted mistake is a text of ours that a test puts wrong, to see that somebody notices. When the source moves on, the text is gone or stands there twice, and then the mistake proves nothing, however many others
# were found: so each of them is named here with "HAS NO PLACE", and the exit is 1. A script that has planted mistakes in a form that nobody
# understands here is an error too: teach it the form, or give it a line in `without` that says why it needs none.
exec python3 -I - "$(cd "$(dirname "$0")/.." && pwd)" "$@" <<'END'
import ast, glob, os, re, subprocess, sys, tempfile

root, given = sys.argv[1], [p if os.path.exists(p) else os.path.join(sys.argv[1], "tools", p + ("" if "." in p else ".sh")) for p in sys.argv[2:]]
without = {"moves.sh": "its mistakes are numbers of the GPU in software", "copywords.sh": "it plants with sed, and ends if a file is as it was",
           "held.sh": "they are those of held-planted.py", "readers.sh": "they are those of once.sh", "late.sh": "its mistakes are made by the program that it runs",
           "patchscenes.sh": "its mistakes are made by the program that it runs", "plants.sh": "this one", "series.sh": "it only calls the others"}
sources = {}
for folder in ("BroadcomV3D71MTLDriver", "compiler", "BroadcomV3D71", "tools/soft", "tools", "tests"):
    for path in glob.glob(f"{root}/{folder}/*"):
        if path.endswith((".m", ".c", ".h", ".cpp", ".mm", ".metal")):
            sources[os.path.relpath(path, root)] = open(path, errors="replace").read()

def places(old, file, among):
    """The files in which a text stands once, and what else there is to say of it"""
    names = [p for p in sources if (os.path.basename(p) in (file, "BroadcomV3D71" + file) if file else not p.startswith(("tools", "tests")) and (not among or os.path.basename(p) in among))]
    once = [p for p in names if sources[p].count(old) == 1]
    return once, ", ".join(f"{sources[p].count(old)} times in {os.path.basename(p)}" for p in names if old in sources[p]) or (f"there is no file {file}" if file and not names else "it is nowhere")

def layout(text):
    """What a function plant() takes, by the comment behind it or above it: the words of "<name> <file> <what is there> <what is there instead>", and from where on they come again"""
    fixed, again, inside = [], [], False
    for word in re.findall(r"\[|\]|<[^<>]*(?:<[^<>]*>[^<>]*)*>", text):
        if word == "[": inside = True
        elif word != "]": (again if inside else fixed).append("file" if re.match(r"<file\b", word) else "old" if re.match(r"<what is there(?! instead)", word) else "new" if "instead" in word or "mistake>" in word else "other")
    return fixed, again

def calls(text, name):
    """What each call of a script's plant() is given: bash reads them, with one that only writes it down"""
    m = re.search(rf"^( *){name}\(\) \{{(.*)\n(?:.*\n)*?\1\}}\n", text, re.M)
    if not m: return None
    above = "".join(re.findall(r"(?:^ *#.*\n)+(?=\Z)", text[:m.start()], re.M)[-1:])
    says = m[2] if "<" in m[2] else max(re.findall(r"(?:\[?<[^<>]+>\]?(?:\.\.\.)? ?)+", above) or [""], key=len)
    rest = text[m.end():]; end = re.search(rf"^{m[1][:-4]}(?:fi|\}}|exit\b.*)$" if m[1] else r"\Z", rest, re.M)
    with tempfile.TemporaryDirectory() as folder:
        body = f'{name}() {{ printf "%s\\0" "$@" > "$(/usr/bin/mktemp "{folder}/XXXXXX")"; }}\nwait() {{ :; }}; exit() {{ :; }}; local() {{ eval "$@"; }}; only=""; BESIDE=1 JOBS=1; missed=0 failed=0\n' + rest[:end.start() if end else None]
        # (it is a piece of somebody's script: no other program can be started by it)
        subprocess.run(["/bin/bash", "-c", body], capture_output=True, text=True, cwd=folder, timeout=60, env={"PATH": "/nowhere"})
        return layout(says), [open(p).read().split("\0")[:-1] for p in glob.glob(folder + "/*")]

def of_script(path):
    """[(name, file or "", text)], or None: not understood"""
    text, found = open(path).read(), []
    if path.endswith(".py"):
        known = {}
        for node in ast.parse(text).body:
            if isinstance(node, ast.Assign) and not (isinstance(node.value, ast.List) and any(isinstance(e, ast.Tuple) for e in node.value.elts)):
                try: exec(compile(ast.Module([node], []), path, "exec"), {"__builtins__": {}, "os": None}, known)
                except Exception: pass
        for node in ast.walk(ast.parse(text)):
            if isinstance(node, ast.Tuple) and len(node.elts) > 3 and isinstance(node.elts[0], ast.Constant) and isinstance(node.elts[0].value, str):
                try: words = [eval(compile(ast.Expression(e), path, "eval"), {"__builtins__": {}}, known) for e in node.elts]
                except Exception: continue
                at = next((i for i in (1, 2) if isinstance(words[i], str) and re.fullmatch(r"\w+\.(cpp|[hmc])", words[i])), None)
                if at is None: continue
                several = words[at + 1] if isinstance(words[at + 1], list) else [(words[at + 1], None, words[-1] if isinstance(words[-1], int) else 0)] # (one mistake at some places)
                found += [(words[0], words[at], old, nth) for old, _, nth in several]
        return found or None
    edits = re.search(r"^ *(mistakes|marks)=\(((?:.*\n)*?.*)\)$", text, re.M)
    if edits: # <name>|<a sed script>, or <name>|<a pattern of sed>|<what comes there>, of a source that the script names or of compiler/<what stands behind "changed">.c; or <name>@<what is there>@<what comes there>
        said = subprocess.run(["bash", "-c", f"mistakes=({edits[2]})\nprintf '%s\\0' \"${{mistakes[@]}}\""], capture_output=True, text=True).stdout.split("\0")[:-1]
        if len(said) % 2 == 0 and not any("|" in w or "@" in w for w in said[::2]): said = [f"{a}|{b}" for a, b in zip(said[::2], said[1::2])] # (of tessellation.sh: a name, then a sed script)
        named = [p for p in re.findall(r"(?:BroadcomV3D71MTLDriver|compiler)/\w+\.[mch]", text) + [f"compiler/{w}.c" for w in re.findall(r"\bchanged (\w+) ", text)] if p in sources]
        for one in said:
            parts = re.split(r"(?<!\\)\|", one)
            if len(parts) == 1 and one.count("@") > 1:
                old = one.split("@")[1]; its = [p for p in dict.fromkeys(named) if old in sources[p]]
                found.append((one.split("@")[0], os.path.basename(its[0]) if len(its) == 1 else "", old, None)); continue
            what, _, edit = one.partition("|")
            if what == "nothing": continue
            if len(parts) == 3 and not re.match(r"s\W|/|\d", parts[1]): edit = "s\2" + parts[1] + "\2" + parts[2] + "\2"
            changes = any(subprocess.run(["sed", edit], input=sources[p], capture_output=True, text=True).stdout != sources[p] for p in dict.fromkeys(named))
            found.append((what, "", None if changes else "", None))
        return found or None
    listed = re.search(r"^planted=\(\n((?:.*\n)*?)\)$", text, re.M)
    if listed:
        said = subprocess.run(["bash", "-c", f"planted=(\n{listed[1]})\nprintf '%s\\0' \"${{planted[@]}}\""], capture_output=True, text=True).stdout.split("\0")[:-1]
        return [(w[0], w[1], w[2], None) for w in (one.split("@") for one in said)]
    for name in ("plant", "planted"):
        got = calls(text, name)
        if got is None: continue
        (fixed, again), all_of_them = got
        for words in all_of_them:
            kinds = list(fixed)
            while again and len(kinds) < len(words): kinds += again
            file, any_text = "", False
            for kind, word in zip(kinds, words):
                if kind == "file": file = word.split()[0] if word.split() else ""
                if kind == "old":
                    any_text = True
                    found += [(words[0], file, part, None) for part in word.split("\n=====\n")]
            if not any_text and len(words) > 1 and not words[0].startswith("none"): return None # (with a name alone, or "none": without a mistake)
        return found or None
    return None

wrong = 0
for path in [os.path.abspath(p) for p in given] or sorted(glob.glob(f"{root}/tools/*.sh") + glob.glob(f"{root}/tools/*.py")):
    script = os.path.basename(path)
    if script in without or not (re.search(r"\bplant(ed)?\b|^ *mistakes=\(", open(path).read(), re.M) or script.startswith("plant")): continue
    mistakes = of_script(path)
    if mistakes is None:
        print(f"{script}: NOT UNDERSTOOD: it has planted mistakes, and nobody here knows how it writes them"); wrong += 1
        continue
    listed = re.search(r'for name in \(([^)]*)\)|names = \(([^)]*)\)', open(path).read())
    among = [n if n.startswith("BroadcomV3D71") else "BroadcomV3D71" + n for n in re.findall(r'"([\w.]+)"', (listed[1] or listed[2]) if listed else "")]
    bad = {}
    beyond = set()
    for name, file, old, nth in mistakes:
        if old is None or old == "": # (sed has been asked)
            if old == "": bad[name] = "sed changes nothing"
            continue
        if file and not any(os.path.basename(p) in (file, "BroadcomV3D71" + file) for p in sources): # Mesa's, or LLVM's
            theirs = glob.glob(f"{root}/build/mesa/src/src/broadcom/compiler/{file}")
            if not theirs: beyond.add(name); continue
            if open(theirs[0], errors="replace").read().count(old) != 1: bad[name] = f"it is not once in {file}"
            continue
        once, said = places(old, file, among)
        if nth is not None: # (these say which of several places they mean)
            once = [p for p in sources if os.path.basename(p) == file and sources[p].count(old) > nth]
        if len(once) != 1: bad[name] = said
    for name, said in sorted(bad.items()): print(f"{script}: {name}: HAS NO PLACE: {said}")
    count = len({m[0] for m in mistakes})
    print(f"{script}: {count} planted mistakes, " + (f"{len(bad)} HAVE NO PLACE, so no more than {count - len(bad)} can prove anything" if bad else "each has its place")
          + (f"; {len(beyond)} not looked at, as Mesa's sources are not in build/mesa here" if beyond else ""))
    wrong += len(bad)
print("plants: ok" if wrong == 0 else f"plants: FAILED: {wrong}")
sys.exit(wrong != 0)
END
