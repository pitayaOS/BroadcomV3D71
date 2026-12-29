#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# tools/corpus.sh <airc> <folder of folders of .bc> <results>: every function of the corpus compiled alone by that build of
# build/airc, six at a time, and a line for each in <results>/list: its name, vertex, fragment or kernel, a digest of all that airc
# prints (NIR and the program) and why it failed. Two builds of the compiler compared: diff the two lists. The functions are
# Apple's, extracted on this Mac, and stay out of git. Two have to be there by name, quartzcore/std_vert0_lph.bc and quartzcore/attachment_clear_frag_lph.bc.
set -uo pipefail
if [ "${1:-}" = one ]; then
    airc=$2 corpus=$3 results=$4 file=$5
    name="$(basename "$(dirname "$file")")_$(basename "$file" .bc)"
    how=fragment
    out=$(V3DC_ALONE=1 "$airc" --print "$corpus/quartzcore/std_vert0_lph.bc" "$file" 2> "$results/$name.err")
    if grep -aq "FAILED.*is not one for fragments" <<< "$out"; then
        how=vertex
        out=$(V3DC_ALONE=1 "$airc" --print "$file" "$corpus/quartzcore/attachment_clear_frag_lph.bc" 2> "$results/$name.err")
    fi
    if grep -aq "FAILED.*without one function" <<< "$out"; then
        how=kernel
        out=$("$airc" --kernel "$file" 8 8 1 --print 2> "$results/$name.err")
    fi
    echo "$name $how $(md5 <<< "$out") $(grep -a FAILED <<< "$out" | cut -c1-200)"
    exit
fi
[ -x "$1" ] || { echo "corpus.sh: $1 is no program" >&2; exit 1; }   # or every function would count as compiled, to nothing
mkdir -p "$3"
find "$2" -name '*.bc' -print0 | sort -z | "$(dirname "$0")/slot.sh" xargs -0 -P 6 -n 1 bash "$0" one "$1" "$2" "$3" | sort > "$3/list"
echo "corpus: $(wc -l < "$3/list" | tr -d ' ') functions, $(grep -c FAILED "$3/list") of them refused"
