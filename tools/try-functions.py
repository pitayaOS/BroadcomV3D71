#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""try-functions.py <airc> <file.bc>...: what `refusals.sh try` prints: for each function its status, library, name, and "translated" or why not.

All files go through one airc. Starting processes is what costs a loaded Mac most: with several small ones for each function, a count of all functions of macOS started some
400,000. If that one airc dies, hangs or has something to say beside its lines, then its files that have no line yet, or all of them, are tried each in a process of its own,
with 15 seconds, so that one bad function costs no other its answer."""
import os, re, signal, subprocess, sys

ALONE, TOGETHER = 15, 60  # seconds


def say(status, file, said):
    said = re.sub(r"^[^ ]+ +", "", said.replace("\n", " ").replace("\t", " "))[:300]
    name = os.path.basename(file)
    print(status, os.path.basename(os.path.dirname(file)), name.removesuffix(".bc"), said or "no message")


def run(airc, files, seconds):
    """(status as a shell has it, lines, whether there was anything on the error output)"""
    p = subprocess.Popen([airc, "--try", *files], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    try:
        out, err = p.communicate(timeout=seconds)
    except subprocess.TimeoutExpired:
        p.send_signal(signal.SIGALRM)
        out, err = p.communicate()
    status = p.returncode if p.returncode >= 0 else 128 - p.returncode
    return status, out.decode(errors="replace"), err.decode(errors="replace")


def together(airc, files):
    """The lines of as many files, from the first on, as are certain"""
    status, out, err = run(airc, files, TOGETHER)
    if err:
        return []
    lines = [line for line in out.split("\n")[:-1] if not line.startswith("airc: ")]
    good = []
    for line, file in zip(lines, files):
        if not line.startswith(os.path.basename(file) + " "):
            return []  # a message of several lines: nobody knows whose
        good.append(line)
    return good if status != 0 or len(lines) == len(files) else []


def main():
    airc, files = sys.argv[1], sys.argv[2:]
    good = together(airc, files) if len(files) > 1 else []
    for line, file in zip(good, files):
        say(0, file, line)
    for file in files[len(good):]:
        status, out, err = run(airc, [file], ALONE)
        say(status, file, "\n".join(line for line in (err + out).rstrip("\n").split("\n") if not line.startswith("airc: ")))


main()
