#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""learned.py [-v] [--known <list>] <folder of the processor's results> <folder of ours> <case>...: compares what tools/soft/learned.m wrote, asked of the processor and of our GPU.

A case is right if both have the same results, with as many numbers, none of them apart by more than a part of the biggest of that result (see TOLERANCE), and all of its distances
together no more than that part of all its numbers: most numbers of a network are small beside the biggest one, and would be right for the first rule if they were lost. "nan" in what was drawn (GUESSED) is a
number that nobody knows without a GPU, and is not compared. A network of the processor may give nan and infinity, and then ours has to give the same.

learned.py --itself: wrong results that this has to find, and right ones that it must not. tools/soft.sh asks for it each time.

Both folders have a log.txt, with a line "picture <case>" before what was said of each. From ours come the jobs that the GPU in software did for it, and what the driver left out. A case with
fewer jobs than LEAST was calculated by the processor whatever its numbers are, and is NOT TRIED, which is as bad as a wrong one: that is how a comparison of the processor with itself is
found out. So is one in whose reference a GPU had more to do than PICTURES, or did not do it, and one that this Mac's own GPU may have calculated. A case whose processor found nothing says nothing, and FAILED.
A network that this macOS does not have is told and counts for nothing, but not if that is all there is.

A line "<case> <how many numbers, any, or refused> <why>" in the list of known differences is told and counts for nothing, as with the other lists."""
import argparse
import math
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from compare import SAID  # what our driver and the GPU in software say of work that was not done

# How far a number may be from the processor's, as a part of the biggest of its result. The GPU calculates networks in halves, whose steps are 1 in 2,048 (1 in 1,000 between two powers of two), and the
# processor takes 32 bits or whole numbers of 8 bits for some of the same layers; what two dozen layers make of that was 4 in 1,000 at most when this was written (U2Head).
TOLERANCE = {"ml": 0.01, "vn": 0.01, "fx": 0.02}
# The fewest jobs that a case must have had. Pictures are made smaller for a network by one to three jobs, so a few jobs alone do not say that the network ran there.
LEAST = {"ml": 20, "vn": 40, "fx": 6}
# The most that a reference may have had: Vision's pictures are brought to the size of its networks by a GPU, whatever its networks run on, and so does Core ML with a picture that it is given (MonzaV4_1)
PICTURES = {"ml": 0, "vn": 3, "fx": 0}
# From how many numbers on their distances are added up, too
MANY = 20
# Whose numbers are not the processor's, but what was drawn: "nan" is "not known" there
GUESSED = ("fx:", "vn:text", "vn:contours")
# What is otherwise. Vision has no way for the network that reads text on a GPU of this kind, and finds shapes without one: there the GPU makes the picture that they get, and the results have to be what
# was drawn. Vision puts the box of a line of text a few pixels beside the letters.
# "of": another share for the results with such a name.
#   The marks of a face hang on its box: with the box that the GPU found the processor's own marks move by 38 in 1,000, more than the GPU's are apart.
#   The last layers of the large network of whole pictures multiply what halves lose: 24 in 1,000 at 4 of 4,624 places of the map of objects, 15 in 1,000 at the names of what is seen.
#   MetalFX gives light above 1 back only nearly, always a little too small: 3 comes out as 2.96, and 2.93 at the rim.
# "least" of U2Head: 62 jobs the first time that it is asked, 52 the second time.
# "few": so many numbers may be anything. The picture of a person has only 0 and 1 in it, and at its edge half a step decides (2 of 49,152 pixels).
ONE = {"vn:text": {"least": 2, "share": 0.05}, "vn:textfast": {"least": 2, "share": 0.05}, "vn:contours": {"least": 2}, "ml:U2Head": {"least": 100}, "ml:MonzaV4_1": {"pictures": 1}, "vn:face": {"pictures": 4, "of": {":marks": 0.05}}, "vn:person": {"few": 10},
       "vn:scene": {"of": {"VNGenerateObjectnessBased": 0.03, "VNClassifyImage:classes": 0.02}}, "fx:hdr": {"share": 0.04}}


def results(path):
    """By the name of a result its numbers; None if there is no file, "NOT THERE" if there is no such network"""
    if not os.path.exists(path):
        return None
    found = {}
    for line in open(path, errors="replace"):
        if line.startswith("NOT THERE"):
            return "NOT THERE"
        words = line.split()
        found[words[0]] = [float(w) for w in words[2:]]
    return found


def said(path):
    """By case: how many jobs, what was not done (each kind once), what it ended with; and whether this Mac's own GPU was there"""
    jobs, wrong, ends, now, own = {}, {}, {}, "", False
    for line in open(path, errors="replace") if os.path.exists(path) else ():
        line = line.rstrip("\n")
        if m := re.match(r"picture (\S+?)(?:: (NOT made|made).*)?$", line):
            now = m[1]
            if m[2]:
                ends[now] = m[2]
        elif m := re.match(r"(\S+): (took too long|ended the program)$", line):
            ends[m[1]] = m[2]
        elif line.startswith("learned: this Mac's own GPU"):
            own = True
        else:
            jobs[now] = jobs.get(now, 0) + line.startswith("soft: job ")
            if SAID.search(line) or line.startswith("learned: Error"):
                wrong.setdefault(now, {}).setdefault(re.sub(r"soft: job \d+, |BroadcomV3D71Device: ", "", re.sub(r"0x[0-9a-f]{6,}", "<address>", line))[:300], None)
    return jobs, wrong, ends, own


def judged(name, want, got, jobs, reference, ends, own):
    """(the verdict, what is to be said, how many numbers are apart)"""
    kind = name.split(":")[0]
    own_rule = ONE.get(name, {})
    share, least = own_rule.get("share", TOLERANCE[kind]), own_rule.get("least", LEAST[kind])
    if want is None:
        return "FAILED", "the processor has no result", math.inf
    if want == "NOT THERE" and got == want:
        return "not there", "this macOS has no such network", 0
    if own:
        return "NOT TRIED", "this Mac's own GPU had its driver in the program", math.inf
    if reference > own_rule.get("pictures", PICTURES[kind]):
        return "NOT TRIED", f"the processor's half had {reference} jobs of a GPU", math.inf
    if got is None or got == "NOT THERE":
        return "FAILED", f"no result of ours, {ends or 'without a word'}, {jobs} jobs", math.inf
    if jobs < least:
        return "NOT TRIED", f"{jobs} jobs of the GPU in software, and at least {least} belong to it: the processor calculated this", math.inf
    if set(want) - set(got):
        return "WRONG", f"no result {sorted(set(want) - set(got))[0]}" + (f", but {sorted(set(got) - set(want))[0]}" if set(got) - set(want) else ""), math.inf
    if set(got) - set(want):
        return "WRONG", f"a result too many: {sorted(set(got) - set(want))[0]}", math.inf
    far, compared, worst, of, together = 0, 0, 0, "", 0
    many = []
    for key, a in want.items():
        b = got[key]
        if len(a) != len(b):
            return "WRONG", f"{key}: {len(b)} numbers, not {len(a)}", math.inf
        known = [(x, y) for x, y in zip(a, b) if x == x or not name.startswith(GUESSED)]
        may = next((s for part, s in own_rule.get("of", {}).items() if part in key), share)
        most = max((abs(x) for x, _ in known if math.isfinite(x)), default=0)
        for x, y in known:
            apart = 0 if x == y or x != x and y != y else abs(x - y) / (most or 1) if math.isfinite(x) and math.isfinite(y) else math.inf
            far += apart > may
            if apart > worst:
                worst, of = apart, f"{key}, {y:g}, not {x:g}"
        compared += len(known)
        # (one or two numbers are judged by the rule above; what is not finite as well)
        both = [(x, y) for x, y in known if math.isfinite(x) and math.isfinite(y)]
        lost = sum(abs(x - y) for x, y in both) / (sum(abs(x) for x, _ in both) or 1)
        if len(both) >= MANY:
            together = max(together, lost)
            if lost > may:
                many.append(f"{key}: all distances together are {1000 * lost:.1f} in 1,000 of the numbers")
    if compared == 0 or not any(x for key, a in want.items() if not key.endswith((":sure", ":found")) for x in a if x == x):
        return "FAILED", "the processor found nothing, which proves nothing", math.inf
    if far <= own_rule.get("few", 0):
        far = 0
    text = f"{compared} numbers, {jobs} jobs, at most {1000 * worst:.1f} in 1,000 apart" + (f" ({of})" if worst else "") + f", together {1000 * together:.1f}"
    if many:
        return "WRONG", f"{many[0]}; {far} of {text}", math.inf
    return ("WRONG", f"{far} of " + text, far) if far else ("right", text, 0)


def itself():
    """Results made up here, each with the verdict that belongs to it. The names of those that got another"""
    nan, inf = math.nan, math.inf
    steps = [1.0] + [0.005] * 500  # one big number, and 500 that are less than a hundredth of it
    text = {"T:found": [1], "T:0:\"boats\"": [0.1, nan, 0.7, nan]}
    tries = [
        ("the same", "right", "ml:x", {"a": [1, 2]}, {"a": [1, 2]}, 50, 0),
        ("near enough", "right", "ml:x", {"a": [1, 2]}, {"a": [1.01, 2]}, 50, 0),
        ("too far", "WRONG", "ml:x", {"a": [1, 2]}, {"a": [1.03, 2]}, 50, 0),
        ("ours is nan", "WRONG", "ml:x", {"a": [1, 2]}, {"a": [nan, 2]}, 50, 0),
        ("nan is a number of the network's, too", "WRONG", "ml:x", {"a": [nan, 2]}, {"a": [7, 2]}, 50, 0),
        ("nan and infinity in both", "right", "ml:x", {"a": [nan, inf, -inf, 2]}, {"a": [nan, inf, -inf, 2]}, 50, 0),
        ("infinite beside numbers that are lost", "WRONG", "ml:x", {"a": [inf, 1, 2]}, {"a": [inf, 0, 0]}, 50, 0),
        ("the other infinity", "WRONG", "ml:x", {"a": [inf, 1]}, {"a": [-inf, 1]}, 50, 0),
        ("many small ones lost", "WRONG", "ml:x", {"a": steps}, {"a": [1.0] + [0.0] * 500}, 50, 0),
        ("a result missing", "WRONG", "ml:x", {"a": [1], "b": [1]}, {"a": [1]}, 50, 0),
        ("a result too many", "WRONG", "ml:x", {"a": [1]}, {"a": [1], "b": [1]}, 50, 0),
        ("a number too many", "WRONG", "ml:x", {"a": [1]}, {"a": [1, 1]}, 50, 0),
        ("the text that was written", "right", "vn:text", text, {"T:found": [1], "T:0:\"boats\"": [0.1, 0.3, 0.7, 0.2]}, 2, 0),
        ("another text", "WRONG", "vn:text", text, {"T:found": [1], "T:0:\"goats\"": [0.1, 0.3, 0.7, 0.2]}, 2, 0),
        ("a line too many", "WRONG", "vn:text", text, {"T:found": [2], "T:0:\"boats\"": [0.1, 0.3, 0.7, 0.2], "T:1:\"x\"": [0, 0, 1, 1]}, 2, 0),
        ("the processor's nothing", "FAILED", "ml:x", {"a": [0, 0]}, {"a": [0, 0]}, 50, 0),
        ("no result of ours", "FAILED", "ml:x", {"a": [1]}, None, 50, 0),
        ("calculated by the processor", "NOT TRIED", "ml:x", {"a": [1]}, {"a": [1]}, 3, 0),
        ("the reference by a GPU", "NOT TRIED", "ml:x", {"a": [1]}, {"a": [1]}, 50, 30),
    ]
    wrong = [f"{what}: {got}, not {verdict}" for what, verdict, name, want, ours, jobs, reference in tries if (got := judged(name, want, ours, jobs, reference, None, False)[0]) != verdict]
    if judged("ml:x", {"a": [1]}, {"a": [1]}, 50, 0, None, True)[0] != "NOT TRIED":
        wrong.append("this Mac's own GPU: is not seen")
    return wrong


def main():
    if sys.argv[1:] == ["--itself"]:
        wrong = itself()
        print("\n".join(["learned.py does NOT judge as it should:"] + wrong) if wrong else "learned.py: judges as it should")
        sys.exit(bool(wrong))
    p = argparse.ArgumentParser(usage=__doc__)
    p.add_argument("-v", action="store_true")
    p.add_argument("--known", default="")
    p.add_argument("processor"), p.add_argument("ours"), p.add_argument("names", nargs="+")
    args = p.parse_args()
    known = {n: (math.inf if most == "any" else -1 if most == "refused" else int(most), why.strip()) for n, most, why in (line.split(None, 2) for line in open(args.known) if line.strip() and not line.startswith("#"))} if args.known else {}
    reference, bad, _, first = said(os.path.join(args.processor, "log.txt"))
    jobs, wrong, ends, second = said(os.path.join(args.ours, "log.txt"))
    count = {}
    for name in args.names:
        file = ("ml-" + os.path.splitext(os.path.basename(name))[0] if name.startswith("ml:/") else name.replace(":", "-")) + ".txt"
        verdict, text, far = judged(name, results(os.path.join(args.processor, file)), results(os.path.join(args.ours, file)), jobs.get(name, 0), reference.get(name, 0), ends.get(name), first or second)
        if name in bad:
            verdict, text, far = "NOT TRIED", f"the processor's half was not done as it should be: {next(iter(bad[name]))}", math.inf
        if verdict == "right" and name in wrong:
            verdict, far = "WRONG", math.inf
        most, why = known.get(name, (None, ""))
        if most is not None and verdict in ("WRONG", "FAILED") and (far <= most or most == -1 and verdict == "FAILED"):
            verdict = "known"
        count[verdict] = count.get(verdict, 0) + 1
        if verdict != "right" or args.v:
            print(f"{name}: {verdict}: {text}")
        for line in list(wrong.get(name, ()))[:6]:
            print(f"    {line}")
        if why:
            print(f"    {why}" if verdict != "right" else f"{name}: is right now: take it out of {args.known}")
    print(f"learned: {count.get('right', 0)} of {len(args.names)} right" + "".join(f", {n} {what}" for what, n in count.items() if what != "right"))
    sys.exit(any(count.get(v) for v in ("WRONG", "FAILED", "NOT TRIED")) or not count.get("right", 0) + count.get("known", 0))


if __name__ == "__main__":
    main()
