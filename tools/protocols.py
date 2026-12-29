#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
"""protocols.py list <api.json> <Headers> <out.inc>: what `clang -extract-api` found in Metal's public headers, as tables in C for tools/protocols.m:
each method and property of each protocol, and each value of each enumeration.
protocols.py report <ours.txt> <this Mac's.txt> <known>: what tools/protocols.m said of the driver's device beside what it said of this Mac's. Whatever is refused, not there or answered
otherwise needs a line in the file of what is known: a pattern for `<name> | <answer>`, its kind (KINDS below) and the reason, with tabs between. See tools/protocols.sh"""
import collections, json, os, re, sys


def listed(api, headers, out):
    data = json.load(open(api))
    symbols = {s["identifier"]["precise"]: s for s in data["symbols"]}
    members, parents = collections.defaultdict(list), collections.defaultdict(list)
    for r in data["relationships"]:
        if r["kind"] == "memberOf": members[r["target"]].append(r["source"])
        if r["kind"] == "conformsTo": parents[r["source"]].append(r["target"].split("(pl)")[-1].split("@")[-1])
    texts = {}

    def optional(symbol):  # the graph does not tell: the last @optional or @required above it in its header, within the protocol
        path = os.path.join(headers, symbol["location"]["uri"].split("/")[-1])
        lines = texts.setdefault(path, open(path).read().split("\n"))
        for k in range(symbol["location"]["position"]["line"], -1, -1):
            word = lines[k].strip()
            if word.startswith("@optional"): return 1
            if word.startswith(("@required", "@protocol")): return 0
        return 0

    def since(symbol):  # of macOS, times 10 (26.4 is 264), and whether it is given up
        for a in symbol.get("availability", []):
            if a["domain"] == "macos":
                i = a.get("introduced", {})
                return i.get("major", 0) * 10 + i.get("minor", 0) if i.get("major", 0) > 10 else 100, int("deprecated" in a or a.get("isUnconditionallyDeprecated", False)), int(a.get("isUnconditionallyUnavailable", False))
        return 100, 0, 0

    text = lambda parts: "".join(p["spelling"] for p in parts)
    quoted = lambda s: '"%s"' % s.replace("\\", "\\\\").replace('"', '\\"')
    with open(out, "w") as f:
        f.write("// made by tools/protocols.py from the headers of the SDK\n")
        rows, protocols = [], []
        for key, s in symbols.items():
            if s["kind"]["identifier"] != "objective-c.protocol": continue
            name = s["names"]["title"]; protocols.append((name, parents[key]))
            for m in members[key]:
                m = symbols[m]; title = m["names"]["title"]; when, old, gone = since(m)
                if gone: continue
                when = max(when, since(s)[0])
                if "property" in m["kind"]["identifier"]:
                    said = text(m["declarationFragments"]); getter = re.search(r"getter\s*=\s*(\w+)", said); setter = re.search(r"setter\s*=\s*(\w+:)", said)
                    kind = said.split(")", 1)[-1] if "(" in said.split(title)[0] and said.startswith("@property (") else said[len("@property"):]
                    kind = re.sub(r"\s*\b%s\b.*" % re.escape(title), "", kind.strip()).strip()
                    rows.append((name, getter.group(1) if getter else title, kind, "", optional(m), when, old, 1))
                    if "readonly" not in said: rows.append((name, setter.group(1) if setter else "set%s%s:" % (title[0].upper(), title[1:]), "void", kind + "|" + title, optional(m), when, old, 2))
                else:
                    sign = m["functionSignature"]; args = []
                    for p in sign.get("parameters", []):
                        said = text(p["declarationFragments"]); cut = said.rfind(")")
                        args.append(said[1:cut].strip() + "|" + p["name"])
                    rows.append((name, title, text(sign["returns"]), ";".join(args), optional(m), when, old, 0))
        rows.sort(key=lambda r: r[0])
        f.write("static const struct Member { const char *protocol, *selector, *gives, *takes; int optional, since, old, property; } kMembers[] = {\n")
        for r in rows: f.write("    {%s, %s, %s, %s, %d, %d, %d, %d},\n" % (*map(quoted, r[:4]), *r[4:]))
        f.write("};\nstatic const struct { const char *name, *parents; } kProtocols[] = {\n")
        for name, up in sorted(protocols): f.write("    {%s, %s},\n" % (quoted(name), quoted(" ".join(up))))
        f.write("};\nstatic const struct Value { const char *of, *name; long long value; int since, old; } kValues[] = {\n")
        for key, s in symbols.items():
            if s["kind"]["identifier"] != "objective-c.enum": continue
            for m in members[key]:
                m = symbols[m]; when, old, gone = since(m); title = m["names"]["title"]
                if not gone and not m.get("availability", [{}])[0].get("isUnconditionallyUnavailable", False): f.write("    {%s, %s, (long long)%s, %d, %d},\n" % (quoted(s["names"]["title"]), quoted(title), title, max(when, since(s)[0]), old))
        f.write("};\n")
    print("%d methods and properties of %d protocols" % (len(rows), len(protocols)))


KINDS = {"missing": "V3D can do it, the driver does not", "cannot": "V3D cannot do it", "other": "another answer that is right too", "forbidden": "Metal does not allow it, and it is refused here as it has to be",
         "soft": "only the V3D in software lacks it", "untried": "this program has nothing to give to the call, or gives something wrong"}


def reported(ours, mac, known):
    def load(path):
        rows = collections.OrderedDict()
        for line in open(path, errors="replace"):
            part = (line.rstrip("\n").split("\t") + ["", "", ""])[:4]; rows[part[0]] = part[1:]
        return rows
    a, b, marks = load(ours), load(mac), []
    for line in open(known):
        if line.strip() and not line.startswith("#"):
            pattern, kind, why = line.rstrip("\n").split("\t"); assert kind in KINDS, line; marks.append([re.compile(pattern), kind, why, 0])
    loud = re.compile(r"ENDS THE|WITHOUT AN|FAILED|EXCEPTION|NOT KEPT|HANDLER IS|NOTHING|PIXELS DRAWN|io status|not called|WRONG|OF NO LENGTH|nil pipeline|only \d|limit")
    empty = re.compile(r"(nil|NO|no|0|NULL|\{0(, 0)*\}|0 of them)\b")
    whose, found, worse, silent = collections.Counter(), collections.OrderedDict(), [], []
    for name, (who, said, told) in a.items():
        his, macs, _ = b.get(name, ["", "", ""]); new = "(after macOS 26.5)" in name
        if who:
            whose["with nobody" if who == "nobody" else "no such object" if who == "no object" else "it ends the program" if "ENDS" in said else "ours" + (", with nothing in it" if "empty" in who else "") if who.startswith(("ours", "? Broadcom")) else "Metal's own" + (", with nothing in it" if "empty" in who else "")] += 1
        if "ENDS THE" in said and "ENDS THE" not in macs and not new: worse.append(name)
        asked = b and macs and "not called" not in macs and "ENDS THE" not in macs and "not on this" not in macs
        short = re.sub(r"protocols-\d+-", "", said); differs = asked and short != re.sub(r"protocols-\d+-", "", macs)
        if said == "" and who in ("nobody", "no object"): short = who if who == "nobody" else "no object: " + told; bad = True
        elif "SOURCE IS WRONG" in said: bad = True
        elif "ENDS THE" in macs and empty.match(said): bad = False # what ends the program on this Mac's GPU, and is nil here
        else: bad = bool(loud.search(said)) and said != macs or differs or "not written" in told or (bool(b) and "empty" in who and said == "done" and "empty" not in his)
        if not bad: continue
        if re.match(r"nil($|[^,\w])", said) and "error:" not in said and not told and not macs.startswith("nil"): silent.append(name)
        key = "%s | %s | %s" % (name, short, told)
        for m in marks:
            if m[0].search(key):
                if m[1] == "forbidden" and name in worse: worse.remove(name)
                m[3] += 1; found.setdefault((m[1], m[2]), []).append((name, short, macs)); break
        else: found.setdefault(("NOT KNOWN", ""), []).append((name, "%s | %s | %s" % (who, short, told[:160]), macs))
    print("%d questions. Methods and properties: %s" % (len(a), ", ".join("%d %s" % (n, w) for w, n in whose.most_common())))
    for kind in list(KINDS) + ["NOT KNOWN"]:
        groups = [(why, rows) for (k, why), rows in found.items() if k == kind]
        if not groups: continue
        print("\n== %s: %d\n" % (KINDS.get(kind, "NOT KNOWN, look at them"), sum(len(r) for _, r in groups)))
        for why, rows in groups:
            if kind == "NOT KNOWN":
                for name, short, macs in rows: print("%s | %s | THIS MAC: %s" % (name, short[:330], macs[:110]))
            else:
                print("- %s (%d)" % (why, len(rows)))
                for name, short, macs in rows[:400]: print("      %s: %s" % (name, short[:160]))
    broken = [(name, said) for name, (who, said, told) in a.items() if re.match(r"[^:]*\b(Apple[1-3]|Mac2)\b[^:]* promises:", name) and not said.startswith("yes")]
    if broken: print("\n== families that hear YES (Apple1 to Apple3, Mac2) promise it, and it is not there: %d\n" % len(broken)); print("\n".join("%s: %s" % (n, s[:200]) for n, s in broken))
    if silent: print("\n== nil, and nothing says why: %d\n" % len(silent)); print("\n".join(silent))
    for m in marks:
        if m[3] == 0 and b and len(a) > 4000 and not m[2].endswith("GPU only)"): print("\nnothing is as this line says any more: %s" % m[0].pattern)
    unknown = sum(len(r) for (k, _), r in found.items() if k == "NOT KNOWN")
    if worse: print("\n== ends the program here, not on this Mac's GPU: " + ", ".join(worse))
    print("\nprotocols: %d questions, %d not known, %d that end the program here alone; %s" % (len(a), unknown, len(worse), ", ".join("%s %d" % (k, sum(len(r) for (x, _), r in found.items() if x == k)) for k in KINDS)))
    return 1 if unknown or worse else 0


if sys.argv[1] == "report": sys.exit(reported(*sys.argv[2:5]))
if sys.argv[1] == "list": listed(*sys.argv[2:5])
