#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
"""pacering.py <log> [out=<csv>] [others=<csv>] [display=<csv>] [run=<process>.<n>]: whose the time is in each picture of a drag. Reads the lines "v3dpicture pace" (BroadcomV3D71Pace.h), wherever they stand in the log's
own, looks whether all are there, and writes them as a table: microseconds of the kernel's uptime, low 32 bits, an empty field where there was nothing.
  What lies between a picture's jobs is told by its parts too (kPaceRest ... in BroadcomV3D71Pace.h), for each run of the ring, which is a turn if turns were made: all of it, and what lies before the last job.
  Then, for a commit that returns while the GPU still draws: how many of the pictures could have done so, and the first reason why not of the others (which surface is the display's goes by name and size alone);
  how many command buffers go into one page before the next is drawn into; memory that went back to the kext while a picture was prepared; and the command buffers that are no picture, others=: all of them.
  A log without the parts, or without these, is read as far as it goes.
  display=: the display's record of the same seconds (begun,swap,shown,wanted,make_ms,shown_ms,next_ms,surface). Each swap gets the picture whose commit returned last before it, and is in the table then.
  A kernel's log (v3dperf=2) goes through tools/kernel-lines.py first."""
import collections
import re
import sys

FIELDS = "made committed first_job last_job ran returned first_call before_us since_us sorting_us drawing_us jobs passes draws surface".split()
# The first is 0 on the main thread. The second says 0: the commit could return early, or the first reason why not, as if a surface of that name and the largest size were the display's (REASONS)
EARLY = "thread not_early_by_name_and_size asking_us given_back given_back_us given_back_longest_us".split()
OTHERS = "committed returned thread not_early_by_name_and_size touches_display jobs".split()
# By the numbers of enum BroadcomV3D71NotEarly in BroadcomV3D71CommandQueue.h
REASONS = ["it could", "several buffers are handed over at once", "a job is no pass that only draws", "something of a pass is made late, when it runs", "draws into what is neither the display's nor the driver's own memory",
           "draws into no surface of the display's", "a buffer has a surface's memory", "samples something in place, without a copy", "samples another surface whose old copy notes missing tiles",
           "waits for an event, or signals one", "has a residency set", "takes a time"]
# What the committing thread does between the jobs, in the order of kPaceRest ... in BroadcomV3D71Pace.h; then what the calls into the kext take, the GPU's own time in them, and some numbers
PARTS = {"rest": "the rest", "chooses": "choosing the next pass", "looks": "where passes look", "joins": "several passes as one job", "tracks": "what copies lack, whether they are stored", "aside": "setting copies aside",
         "copies": "making copies right", "covers": "what is covered, and what that hides", "late": "late draws", "lists": "writing lists", "flushes": "flushes, begin and end of storing", "drew": "what the job drew",
         "written": "a texture was written, its seed", "gives_back": "giving memory back", "others": "waits for events, and other jobs", "measures": "the driver's other measuring (v3dperf=1)"}
SUMS = [f"{p}_us" for p in PARTS] + "calls_us gpu_us lists_made copied copied_bytes taken taken_bytes set_aside set_aside_bytes untimed stretches".split()
SPLIT = "late_passes cached_passes counting_us longest_us".split() + [f"{which}_{s}" for which in ("gap", "last") for s in SUMS]
AFTER = FIELDS[1:6]             # in the log counted from `made`, and `first_call` back from there; -1: there was none
DISPLAY = "begun swap shown wanted".split()
REFRESH, ALARM = 16667, 2083 - 16667  # us: WindowServer's alarm is so long after the time that it wants the picture shown at
WRAP = 1 << 32


def near(low, to):
    """The time with these low 32 bits that is nearest to another: they begin again every 71.6 minutes"""
    return to + (low - to + WRAP // 2) % WRAP - WRAP // 2


def fnv(text):
    value = 2166136261
    for c in text.encode():
        value = (value ^ c) * 16777619 % WRAP
    return value


def runs(text):
    """[name, lines by number] of each run in the log. A line may be there twice, from two logs; the same name with other lines is a later start of the machine"""
    found, last = [], {}
    for m in re.finditer(r"v3dpicture pace (\d+\.\d+) (\d+) ([^\n\0]*)", text):
        name, number, rest = m[1], int(m[2]), m[3].strip()
        lines = last.get(name)
        if lines is None or lines.get(number, rest) != rest:
            lines = last[name] = {}
            found.append((name, lines))
        lines[number] = rest
    return found


def pictures(name, lines):
    """[the pictures], how many there were, how many were not through, milliseconds, [the other command buffers] and how many there were (None in a log without them), what v3dperf was and the nanoseconds of a
    part that does nothing (both None in a log from before there were parts)"""
    end = max(lines)
    m = re.fullmatch(r"END (\d+) pictures of (\d+), (\d+) not through,(?: (\d+) other commits of (\d+),)? in (\d+) ms,(?: v3dperf=(\d), (\d+) ns a part,)? check ([0-9a-f]{8})", lines[end])
    missing = sorted(set(range(end)) - set(lines))
    if m is None or missing:
        raise ValueError(f"{name}: " + ("the END line is not there" if m is None else "") + (f" lines missing: {', '.join(map(str, missing))}" if missing else ""))
    all_ = [t for n in range(end) for t in lines[n].split()]
    texts, rest = [t for t in all_ if t[0] != "c"], [t[1:] for t in all_ if t[0] == "c"]
    if len(texts) != int(m[1]) or len(rest) != int(m[4] or 0) or fnv("".join(t + " " for t in all_)) != int(m[9], 16):
        raise ValueError(f"{name}: the checksum is another, or not {m[1]} pictures but {len(texts)}, or not {m[4] or 0} other commits but {len(rest)}: a line is spoiled")
    out, before = [], None
    for t in texts:
        cells = [int(c) for c in t.split(",")]
        kinds = {len(names): names for names in (FIELDS, FIELDS + SPLIT, FIELDS + EARLY, FIELDS + EARLY + SPLIT)}
        if len(cells) not in kinds:
            raise ValueError(f"{name}: a picture of {len(cells)} numbers, not of {' or '.join(map(str, sorted(kinds)))}")
        p = dict.fromkeys(EARLY + SPLIT) | dict(zip(kinds[len(cells)], cells))
        for f in EARLY[3:]:
            p[f] = None if p[f] == -1 else p[f]
        p["made"] = before = p["made"] if before is None else near(p["made"], before)
        for f in AFTER:
            p[f] = None if p[f] < 0 else p["made"] + p[f]
        p["first_call"] = None if p["first_call"] < 0 else p["made"] - p["first_call"]
        p["since_us"] = None if p["since_us"] < 0 else p["since_us"]
        p["over"] = p["ran"] if p["returned"] is None else max(p["ran"], p["returned"])      # when the program may go on: run by another thread, it can have the commit back before
        if p["gap_calls_us"] is not None:
            # each part began where the one before it ended, so all of them are the time from the first job's start to the last one's end; a microsecond each is cut off
            all_, last = (sum(p[f"{which}_{part}_us"] for part in PARTS) + p[f"{which}_calls_us"] for which in ("gap", "last"))
            whole = p["last_job"] - p["first_job"] if p["jobs"] else 0
            if abs(all_ - whole) > len(PARTS) + 3 or last > whole + 1 or p["gap_gpu_us"] != p["sorting_us"] + p["drawing_us"]:
                raise ValueError(f"{name}: picture {len(out) + 1}: its parts are {all_} us together, and before the last job {last}, but its jobs took {whole} from the first to the last")
        out.append(p)
    others, before = [], out[0]["made"] if out else None
    for t in rest:
        o = dict(zip(OTHERS, (int(c) for c in t.split(",")), strict=True))
        o["committed"] = before = o["committed"] if before is None else near(o["committed"], before)
        o["returned"] = None if o["returned"] < 0 else o["committed"] + o["returned"]
        others.append(o)
    return out, int(m[2]), int(m[3]), int(m[6]), others, m[5] and int(m[5]), m[7] and int(m[7]), m[8] and int(m[8])


def swaps(path, to):
    rows, names, before = [], None, to
    for line in open(path):
        if line.startswith("#") or not line.strip():
            continue
        cells = line.strip().split(",")
        if names is None:
            names = cells
            continue
        r = dict(zip(names, cells))
        if any(not r.get(f) for f in DISPLAY):
            continue
        r = {f: int(r[f]) for f in DISPLAY} | {"surface": r.get("surface", "")}
        r["begun"] = before = near(r["begun"], before)
        for f in DISPLAY[1:]:
            r[f] = near(r[f], r["begun"])
        rows.append(r)
    return sorted(rows, key=lambda r: r["swap"])


def join(ours, rows):
    """Puts the swap into each picture that has one. By time alone: the last return before the swap, after the swap before it, after WindowServer began that one's picture and no more than a refresh ago"""
    order, k = sorted(ours, key=lambda p: p["over"]), 0
    for r in rows:
        best = None
        while k < len(order) and order[k]["over"] <= r["swap"]:
            best, k = order[k], k + 1
        if best is not None and best["over"] >= r["begun"] and r["swap"] - best["over"] <= REFRESH:
            best["swap"] = r
    # The display counts surfaces in its own way. Each of its numbers has to be one of ours: a pair that says otherwise is none
    pairs = collections.Counter((p["swap"]["surface"], p["surface"]) for p in ours if "swap" in p)
    of = {}
    for (theirs, own), _ in pairs.most_common():
        of.setdefault(theirs, own)
    wrong = [p for p in ours if "swap" in p and p["swap"]["surface"] != "" and of[p["swap"]["surface"]] != p["surface"]]
    for p in wrong:
        del p["swap"]
    return len(wrong), {t: o for t, o in of.items() if t != ""}


def clocks(ours, rows):
    """Whether the two records can have the same clock. A swap comes after its picture's commit and WindowServer's begin before its buffer: if one clock runs ahead, join() finds no picture for the swap, or one
    whose buffer is older than the begin. [how much later the commit came back, for each such swap], how many such buffers"""
    taken = {id(p["swap"]) for p in ours if "swap" in p}
    alone, late, k = sorted((p for p in ours if "swap" not in p), key=lambda p: p["over"]), [], 0
    for r in rows:
        while k < len(alone) and alone[k]["over"] <= r["swap"]:
            k += 1
        if id(r) not in taken and k < len(alone) and alone[k]["made"] < r["swap"] and alone[k]["over"] - r["swap"] <= REFRESH:
            late.append(alone[k]["over"] - r["swap"])
            k += 1
    return sorted(late), sorted(p["swap"]["begun"] - p["made"] for p in ours if "swap" in p and p["made"] < p["swap"]["begun"])


def say(name, values):
    v = sorted(x for x in values if x is not None)
    print(f"  {name:<58}" + (" ".join(f"{v[min(len(v) - 1, int(len(v) * q))] / 1000:8.2f}" for q in (0.1, 0.5, 0.9)) + (f"   (of {len(v)})" if len(v) < len(values) else "") if v else "    none"))


def report(ours, joined):
    gap = lambda a, b: [None if p[a] is None or p[b] is None else p[b] - p[a] for p in joined]
    print(f"  {'ms, a tenth, half and nine tenths of them are shorter':<58}{'10 %':>8} {'50 %':>8} {'90 %':>8}")
    if joined and "swap" in joined[0]:
        s = lambda f: [f(p, p["swap"]) for p in joined]
        say("the alarm to WindowServer's begin", s(lambda p, r: r["begun"] - r["wanted"] - ALARM))
        say("its begin to our command buffer", s(lambda p, r: p["made"] - r["begun"]))
    say("the command buffer to its commit", gap("made", "committed"))
    say("  of it our calls of weight", [p["since_us"] for p in joined])
    say("the commit to the first job", gap("committed", "first_job"))
    say("the GPU busy", [p["sorting_us"] + p["drawing_us"] if p["jobs"] else None for p in joined])
    say("  of it sorting", [p["sorting_us"] if p["jobs"] else None for p in joined])
    say("between the jobs, with the way into the kernel", [p["last_job"] - p["first_job"] - p["sorting_us"] - p["drawing_us"] if p["jobs"] else None for p in joined])
    say("the last job to the commit's return", gap("last_job", "over"))
    say("  of it to the end of the run", gap("last_job", "ran"))
    if joined and "swap" in joined[0]:
        say("the return to the swap", s(lambda p, r: r["swap"] - p["over"]))
        say("together, the alarm to the swap (there are 16.67)", s(lambda p, r: r["swap"] - r["wanted"] - ALARM))
    say("our calls between the picture before and this one's buffer", [p["before_us"] for p in joined])
    if joined and "swap" in joined[0]:
        # Only their sum is known and when the first began. After `begun` there can be no more of them than the time up to the buffer
        least = lambda p, r: 0 if p["first_call"] is None else max(0, p["before_us"] - max(0, p["made"] - max(r["begun"], p["first_call"])))
        most = lambda p, r: 0 if p["first_call"] is None else min(p["before_us"], max(0, r["begun"] - p["first_call"]))
        say("  of it before WindowServer's begin, at least", s(least))
        say("  and at most", s(most))
    middle = lambda f: sorted(p[f] for p in joined)[len(joined) // 2] if joined else 0
    print(f"  the middle picture: {middle('passes')} passes, {middle('draws')} draws, {middle('jobs')} jobs of the GPU")


def shares(name, ours, perf, part):
    """The parts of what lies between the jobs: in the middle picture and in the mean, and the same of what lies before the last job alone"""
    ours = [p for p in ours if p["gap_calls_us"] is not None and p["jobs"]]
    if not ours:
        return
    middle, mean = lambda v: sorted(v)[len(v) // 2], lambda v: sum(v) / len(v)
    def row(text, of, form="9.3f", by=1000):
        cells = [f([of(p, which) / by for p in ours]) for which in ("gap", "last") for f in (middle, mean)]
        print(f"  {text:<48}" + "".join(f"{c:{form}}" for c in cells[:2]) + "   " + "".join(f"{c:{form}}" for c in cells[2:]))
    print(f"{name}: between the jobs, by parts, of {len(ours)} pictures; ms a picture" + (f"; v3dperf={perf}: the driver's other measuring is in all of it" if perf in (1, 2) else ""))
    print(f"  {'':<48}{'all of it':>18}   {'before the last job':>20}\n  {'':<48}{'50 %':>9}{'mean':>9}   {'50 %':>9}{'mean':>9}")
    order = sorted((p for p in PARTS if p != "rest"), key=lambda part: -mean([p[f"gap_{part}_us"] for p in ours]))
    beyond = lambda p, w: p[f"{w}_calls_us"] - p[f"{w}_gpu_us"]
    row("the calls beyond the GPU's own time", beyond)
    for which in order + ["rest"]:
        row(PARTS[which], lambda p, w: p[f"{w}_{which}_us"])
    row("together", lambda p, w: sum(p[f"{w}_{part}_us"] for part in PARTS) + p[f"{w}_calls_us"] - p[f"{w}_gpu_us"])
    for text, f, by in (("times that lists were written", "lists_made", 1), ("copies the processor made of a texture's rows", "copied", 1), ("  KB of them", "copied_bytes", 1024),
                        ("times it brought rows back out of a copy", "taken", 1), ("  KB of them", "taken_bytes", 1024), ("copies set aside", "set_aside", 1), ("  KB of them", "set_aside_bytes", 1024),
                        ("times that a part began (two looks at the clock)", "stretches", 1)):
        row(text, lambda p, w: p[f"{w}_{f}"], "9.1f", by)
    if part is not None:
        row(f"  that is of the times above, by {part} ns a part", lambda p, w: p[f"{w}_stretches"] * part / 1000)
    one = lambda text, f, form="9.1f", by=1: print(f"  {text:<48}{middle([p[f] for p in ours]) / by:{form}}{mean([p[f] for p in ours]) / by:{form}}")
    one("passes that were not final at the commit", "late_passes")
    one("passes with memory of the program's own", "cached_passes")
    one("  ms to count these two, before the first job", "counting_us", "9.3f", 1000)
    # What the calls have beside the kext's own work
    print("  In the calls is also the wait while another program's job runs, and all of the GPU's work of which the kext told no time: a job that failed, or whose end no interrupt told, or a pass with nothing to draw")
    one("the longest of a picture's calls, beyond the GPU", "longest_us", "9.3f", 1000)
    timed = [p for p in ours if p["gap_untimed"] == 0]
    print(f"  pictures with a job without its time: {len(ours) - len(timed)} of {len(ours)}")
    if len(ours) != len(timed) != 0:
        ours = timed # (which row() goes by)
        row(f"the calls in the other {len(timed)}", beyond)


def returns_early(name, ours, others, count):
    """Whether these commits could return while the GPU still draws, and what would come between"""
    ours = [p for p in ours if p["thread"] is not None]
    if count is None or not ours + others:
        return
    why = lambda all_: collections.Counter(p["not_early_by_name_and_size"] for p in all_)
    thread = lambda n: "the main thread" if n == 0 else f"thread {n}"
    if ours:
        print(f"{name}: whether the commit could return while the GPU still draws (which surface is the display's: by its name and size), of {len(ours)} pictures")
        for reason, n in sorted(why(ours).items()):
            print(f"  {REASONS[reason] if reason == 0 else 'not: ' + REASONS[reason]:<78}{n:6}{100 * n / len(ours):7.1f} %")
        say("to find that out, between the commit and the first job", [p["asking_us"] for p in ours])
        print("  committed by: " + ", ".join(f"{thread(t)} {n}" for t, n in collections.Counter(p["thread"] for p in ours).most_common()))
        # Of the first page and the last one nobody knows how many there were
        pages = [1]
        for a, b in zip(ours, ours[1:]):
            pages[-1] += a["surface"] == b["surface"]
            pages += [1] * (a["surface"] != b["surface"])
        print("  command buffers into one page before another is drawn into: " + (", ".join(f"{n} in {times} pages" for n, times in sorted(collections.Counter(pages[1:-1]).items())) or "too few pages"))
        gave = [p for p in ours if p["given_back"]]
        print(f"  memory went back to the kext while a picture was prepared, on its thread: {sum(p['given_back'] for p in gave)} times, in {len(gave)} pictures"
              + (f"; {sum(p['given_back_us'] for p in gave) / 1000:.2f} ms together, in one picture {max(p['given_back_us'] for p in gave) / 1000:.2f} at most, one time {max(p['given_back_longest_us'] for p in gave) / 1000:.2f}" if gave else ""))
    known = [p for p in ours if count == len(others) or p["committed"] >= others[0]["committed"]] # (before that they are overwritten)
    between = sum(any(a["over"] <= o["committed"] <= b["committed"] for o in others) for a, b in zip(known, known[1:]))
    within = sum(any(p["committed"] < o["committed"] < p["over"] for o in others) for p in known)
    print(f"{name}: {count} other commits" + (f", {len(others)} of them here" if count != len(others) else "") + f"; {sum(o['touches_display'] for o in others)} work with a surface named like the display's."
          + f" Pictures with one of them since the picture before: {between}; while their own commit ran: {within}, of {len(known)}")
    for t, n in collections.Counter(o["thread"] for o in others).most_common():
        print(f"  {thread(t)}: {n}; " + ", ".join(f"{k} x {REASONS[r]}" for r, k in sorted(why([o for o in others if o["thread"] == t]).items())))
    if others:
        say("how long such a commit takes", [None if o["returned"] is None else o["returned"] - o["committed"] for o in others])


def main():
    options = dict(a.split("=", 1) for a in sys.argv[2:])
    if len(sys.argv) < 2 or set(options) - {"out", "others", "display", "run"}:
        sys.exit(__doc__)
    found, good, bad = runs(open(sys.argv[1], errors="replace").read()), [], 0
    for name, lines in found:
        if options.get("run", name) != name:
            continue
        try:
            ours, count, unfinished, took, others, all_others, *how = pictures(name, lines)
        except ValueError as why:
            print(f"pacering: WRONG: {why}")
            bad += 1
            continue
        print(f"{name}: {count} pictures in {took / 1000:.1f} s, {len(ours)} of them here" + (f", {count - len(ours) - unfinished} overwritten" if count > len(ours) + unfinished else "") + (f", {unfinished} not through at the end" if unfinished else ""))
        good += [(name, ours, others, all_others, how)] if ours or others else []
    if not found:
        sys.exit("pacering: no line of \"v3dpicture pace\" in the log")
    if bad:
        sys.exit(1)
    if any(ours for _, ours, *_ in good): # (each program that draws has commits)
        good = [run for run in good if run[1]]
    if len(good) > 1 and set(options) - {"run"}:
        sys.exit("pacering: several have pictures: say run=<process>.<n>")
    for name, ours, others, all_others, how in good:
        joined = ours
        if "display" in options and ours:
            rows = swaps(options["display"], ours[len(ours) // 2]["made"])
            if not rows:
                sys.exit("pacering: no swap in the display's table")
            wrong, of = join(ours, rows)
            joined = [p for p in ours if "swap" in p]
            first, last = min(r["begun"] for r in rows), rows[-1]["swap"]
            alone = [p for p in ours if "swap" not in p]
            inside = sum(first <= p["over"] <= last for p in alone)
            taken = {p["swap"]["swap"] for p in joined}
            left = [r for r in rows if r["swap"] not in taken]
            here = sum(ours[0]["made"] <= r["swap"] <= ours[-1]["over"] + REFRESH for r in left)
            print(f"  joined: {len(joined)} pictures. Without a swap: {inside} while the display's record ran ({wrong} of them stood beside another surface's), {len(alone) - inside} outside of it."
                  f" Swaps without a picture: {here} while the ring ran, {len(left) - here} outside of it")
            print("  surfaces, the display's and ours: " + (", ".join(f"{t} = {o}" for t, o in sorted(of.items())) or "none"))
            late, early = clocks(ours, rows)
            print(f"  the two clocks: {len(late)} swaps before their commit was back" + (f" (the middle one by {late[len(late) // 2] / 1000:.2f} ms)" if late else "")
                  + f", {len(early)} buffers older than WindowServer's begin" + (f" (the middle one by {early[len(early) // 2] / 1000:.2f} ms)" if early else ""))
            if 4 * (len(late) + len(early)) > len(joined) + len(late):
                print("pacering: WRONG: neither can be, but for a few: the clocks are apart by that much at least, and the times between the two records say nothing")
                bad += 1
        if ours:
            report(ours, joined)
        shares(name, joined, *how)
        returns_early(name, ours, others, all_others)
    if "out" in options and good:
        with open(options["out"], "w") as out:
            print("# microseconds of the kernel's uptime, low 32 bits, but for *_us, which are lengths, and the numbers behind them; empty: there was none, or it is not known. The last four are the display's", file=out)
            split = (EARLY if good[0][3] is not None else []) + (SPLIT if any(p["gap_calls_us"] is not None for p in good[0][1]) else [])
            print(",".join(FIELDS + split + DISPLAY), file=out)
            for p in good[0][1]:
                times = {f: None if p[f] is None else p[f] % WRAP for f in ["made", *AFTER, "first_call"]}
                cells = [(p | times)[f] for f in FIELDS + split] + [p["swap"][f] % WRAP if "swap" in p else None for f in DISPLAY]
                print(",".join("" if c is None else str(c) for c in cells), file=out)
    if "others" in options and good:
        with open(options["others"], "w") as out:
            print("# microseconds of the kernel's uptime, low 32 bits; thread 0: the program's main thread; empty: it was not seen", file=out)
            print(",".join(OTHERS), file=out)
            for o in good[0][2]:
                print(",".join("" if o[f] is None else str(o[f] % WRAP if f in OTHERS[:2] else o[f]) for f in OTHERS), file=out)
    if bad:
        sys.exit(1)


main()
