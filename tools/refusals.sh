#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# tools/refusals.sh <list of .metallib files, or folder with a macOS> <results> [airc]: every vertex, fragment and kernel function of
# those libraries as Metal hands it to the plug-in (tools/library.m), through the translator, six at a time, and the reasons why some
# are refused, the most frequent first, with one function as an example. The functions are Apple's and stay out of git.
# CORES: another number than six. <results>/functions keeps the bitcode: a second run with the same folder only translates again, to compare two compilers.
set -uo pipefail
export ALLOW="${ALLOW:-1055351}" # what the plug-in lets the compiler make: BroadcomV3D71Allowed()
here="$(cd "$(dirname "$0")/.." && pwd)"
if [ "${1:-}" = finish ]; then
    name="$(sed -E 's#.*/([A-Za-z0-9_-]+)\.(framework|bundle|appex|app|plugin)/.*#\1#; s#[/ ]#_#g' <<< "$3" | tail -c 40)"
    folder="$2/functions/$name-$(basename "$3" .metallib | tr ' ' '_')-$(md5 -q -s "$3" | cut -c1-4)"
    mkdir -p "$folder"
    "$here/build/library" "$here/build/BroadcomV3D71MTLDriver.bundle" "$3" "$folder" 2> /dev/null | tail -1
    exit
fi
if [ "${1:-}" = try ]; then
    shift
    exec python3 -I "$here/tools/try-functions.py" "$@"
fi
[ $# -ge 2 ] || { sed -n 5,8p "$0"; exit 2; }
airc="${3:-$here/build/airc}"; [ -x "$airc" ] || { echo "refusals.sh: $airc is no program" >&2; exit 1; }
mkdir -p "$2"
results="$(cd "$2" && pwd)"
if [ ! -d "$results/functions" ]; then
    if [ -d "$1" ]; then
        find "$1" -name '*.metallib' -size +0 2> /dev/null | grep -vE 'AGXMetal|MetalTools|GPUCompiler|MTLReplayer' > "$results/libraries"
    else
        cp "$1" "$results/libraries"
    fi
    tr '\n' '\0' < "$results/libraries" | "$here/tools/slot.sh" xargs -0 -P "${CORES:-6}" -n 1 bash "$0" finish "$results" > "$results/finished"
fi
find "$results/functions/" -name '*.bc' ! -name '*.other.bc' -print0 | "$here/tools/slot.sh" xargs -0 -P "${CORES:-6}" -n 64 bash "$0" try "$airc" | sort > "$results/list"
# Those that only miss a function which a pipeline links: once more with functions in their place that do nothing. It says whether the rest of
# each translates, and nothing of what it calculates.
{ grep 'not among the functions linked' "$results/list" || true; } | awk -v f="$results/functions" '{ printf "%s/%s/%s.bc%c", f, $2, $3, 0 }' \
    | STANDIN=1 "$here/tools/slot.sh" xargs -0 -P "${CORES:-6}" -n 64 bash "$0" try "$airc" | sort > "$results/linked"
python3 -I - "$results/list" "$results/linked" <<'PYEND'
import collections, re, sys
count, libraries, example, translated = collections.Counter(), collections.defaultdict(set), {}, 0
linked = {tuple(line.split(" ", 3)[1:3]): line for line in open(sys.argv[2], errors="replace")}
waiting = 0
for line in open(sys.argv[1], errors="replace"):
    status, library, name, said = line.rstrip("\n").split(" ", 3)
    if (library, name) in linked:
        status, library, name, said = linked[library, name].rstrip("\n").split(" ", 3)
        if said.strip() == "translated":
            waiting += 1
            continue
    if said.strip() == "translated":
        translated += 1
        continue
    said = re.sub(r", at: .*", "", said)
    said = re.sub(r"%[0-9]+", "%N", said)
    said = re.sub(r"@?air\.([a-z_]+(?:_[0-9a-z]+)*)[a-zA-Z0-9_.]*", r"air.\1", said)
    said = re.sub(r"\b[0-9]+\b", "N", said)[:120] if status == "0" else "ended with status " + status
    count[said] += 1
    libraries[said].add(library.split("-")[0])
    example.setdefault(said, library + "/" + name)
if translated + waiting + sum(count.values()) == 0:
    sys.exit("refusals.sh: no function was there to translate")
print("refusals: %d functions: %d translated, %d once the functions are linked that they call, %d refused"
      % (translated + waiting + sum(count.values()), translated, waiting, sum(count.values())))
for said, n in count.most_common():
    print("%5d in %2d libraries: %s [%s]" % (n, len(libraries[said]), said, example[said]))
PYEND
