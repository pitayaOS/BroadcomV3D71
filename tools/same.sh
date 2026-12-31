#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# same.sh [<how many modules with bits turned, 3000> [<seed, 1>]]: the names of functions (BroadcomV3D71Same.h), by which programs are kept and found again: the same function for two versions of macOS has
# one name, and no two others have. With functions of our own (tools/same.metal, tools/same.ll), compiled by this Mac's Metal; nothing runs on a GPU. LLVM's text of each module is the judge (tools/same.py):
#   - for macOS 26.5 and 26.7, also with settings that Metal puts in while a program runs; and with a word of the source changed
#   - a module with one word changed at a time, all that is left out and what is not
#   - modules that a reader could hang at or read too far, and with bits turned, with the checks for addresses and for what C does not define
#   - a pipeline and a kernel compiled for one version are found for the other, without the compiler; needs what tools/build-plugin.sh and tools/compiler.sh leave
#   same.sh planted    the reader with a mistake in it, each of which has to be noticed
# LLVM (/opt/homebrew/opt/llvm): where llvm-dis is
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"
work="$(mktemp -d "${TMPDIR:-/tmp}/same.XXXXXX")"; trap 'rm -rf "$work"' EXIT
bad=0; fail() { echo "same: FAILED: $*"; bad=1; }
reader=BroadcomV3D71MTLDriver/BroadcomV3D71Same.c
tool() { # <to> <the reader> <more flags>...
    local to="$1" from="$2"; shift 2
    xcrun clang -mmacosx-version-min=26.5 -arch arm64 -g -fobjc-arc -fmodules -Wall -Wextra -Wno-objc-protocol-method-implementation "$@" -framework Foundation -framework Metal \
        -IBroadcomV3D71 -IBroadcomV3D71MTLDriver tools/same.m "$from" -o "$to"
}
# compiled <folder> <macOS> <SDK> [<more>...]: tools/same.metal's functions, each as a file
compiled() {
    local to="$1" system="$2" sdk="$3"; shift 3; mkdir -p "$to"
    xcrun metal -std=metal3.0 -mmacosx-version-min="$system" -Xclang -target-sdk-version="$sdk" "$@" -o "$to/all.metallib" tools/same.metal && python3 tools/metallib.py "$to/all.metallib" "$to" > /dev/null
}
changes=("-DTABLE=26,7" "-DTABLE=26,5,7 -DCOUNT=3" "-DKIND=uint3" "-DSCALE=1.25f" "-DMIX(a,b)=((a)+(b))" "-DMIX(a,b)=((b)-(a))" "-DPLACE=3" "-DFILTER=filter::nearest" "-DMOST=32" "-DCASE=10"
         "-DSPACE=constant" "-DSMALL=float" "-DSETTING=3,required" "-DALIGNED=16" "-DBEFORE=[[early_fragment_tests]]" "-fno-fast-math" "-std=metal3.1" "-Os")
make_all() {
    local v change k=0 f
    for v in "26.5 26.5" "26.7 26.7.4" "27.0 27.0"; do
        local system sdk; read -r system sdk <<< "$v"
        compiled "$work/$system" "$system" "$sdk"
        for k in 1 6; do mkdir -p "$work/$system/set$k"; "$work/same" settings "$work/$system/set$k" "$work/$system/all.metallib" "$k"; done
    done
    k=0
    for change in "${changes[@]}"; do
        local flags; read -r -a flags <<< "$change"; k=$((k + 1))
        [ "$change" != "-DSETTING=3,required" ] || flags=("-DSETTING=4")
        compiled "$work/changed$k" 26.5 26.5 "${flags[@]}" & [ $((k % 4)) != 0 ] || wait
    done; wait
    [ "$(find "$work" -path '*/changed*' -name '*.bc' | wc -l | tr -d ' ')" = $((4 * ${#changes[@]})) ] || fail "not all changed functions were compiled"
    mkdir "$work/words" "$work/bits" "$work/stay"; python3 tools/same.py words tools/same.ll "$work/words"
    for f in "$work"/words/*.ll; do xcrun metal-as -disable-verify -o "${f%.ll}.bc" "$f" 2> "$work/as.txt" || fail "$(head -2 "$work/as.txt")"; done
    python3 tools/same.py bits "$work/bits"
    find "$work" -name '*.bc' ! -path "$work/bits/*" | sort > "$work/files"
}
names() { tr '\n' '\0' < "$work/files" | xargs -0 "$1" names > "$2"; }
# what must be one, by name
pairs() { # <names>
    local f n=0
    for f in same_vertex same_fragment same_kernel same_set set1/same_kernel set1/same_set set6/same_kernel set6/same_set; do
        local a b; a="$(awk -v f="/26.5/$f.bc" 'index($4, f) {print $1, $2}' "$1")"; b="$(awk -v f="/26.7/$f.bc" 'index($4, f) {print $1, $2}' "$1")"
        [ -n "$a" ] && [ "$a" = "$b" ] && [ "${a#* }" = 1 ] || { echo "same: FAILED: $f has two names for macOS 26.5 and 26.7"; return 1; }
        ! cmp -s "$work/26.5/$f.bc" "$work/26.7/$f.bc" || { echo "same: FAILED: $f is of the same bytes for both"; return 1; }
        n=$((n + 1))
    done
    echo "same: $n functions, four of them with settings put in, have one name for macOS 26.5 and 26.7, in other bytes"
}

if [ "${1:-}" = planted ]; then
    tool "$work/same" "$reader" -O1; make_all
    # each: what is changed in the reader, and into what
    mistakes=('the SDK counts|"SDK Version", true|"SDK Wersion", true' 'the digits of the system count|is = is && end > at|is = false \&\& end > at'
        'the compiler counts|"Apple metal version "|"Apple Metal version "' 'a digest counts|"air.module_signature", true|"air.modul_signature", true'
        'stitched digests count|"air.stitching_modules_signature", true)) {|"air.stitching_module_signature", true)) {' 'the place counts|"air.source_file_name", "/"|"air.source_file_name", "\\\\"'
        'who names what is left out|r->elsewhere \|= note|r->elsewhere \|= false \&\& note' 'constants without their type|    tellType(r, c->type, 0);|'
        'an arch does not count|        tellNumbers(r, n, at);|' 'what the system is for|        tellNumbers(r, n + end, count - end);|' 'numbers of an instruction|            tell(r, n\[i++\]);|            i++;'
        'flags of a call|    tellNumbers(r, n, i);|' 'the cases of a switch|            tellValue(r, n\[i\], 0);|' 'the names of types|        tellNumbers(r, r->words + t->name, t->nameCount);|'
        'the names of functions|        tellBytes(r, r->strings + at, length);|' 'attributes|        tellGroup(r, (struct Record \*)r->groups.rows + i);|' 'the ways into a block|            tellValue(r, r->next - (uint32_t)back, 0);|'
        'what a global holds|            tellMaybe(r, n\[i\]);|' 'the letters of notes|            tellBytes(r, r->letters + from, end - from);|' 'the letters of a function'"'"'s own notes|            tellBytes(r, r->blob, r->blobBytes);|' 'what a note names|            tell(r, n\[i\]); // (0: none)|'
        'metadata of instructions|                tellNote(r, n\[i + 1\]);|' 'all digits of an SDK|of\[0\] <= 4|of[0] <= 5'
        'the numbers of types|            tell(r, n\[i\]);|')
    for m in "${mistakes[@]}"; do
        what="${m%%|*}"; rest="${m#*|}"; rest="${rest//\\|/$'\001'}"; from="${rest%%|*}"; into="${rest#*|}"; from="${from//$'\001'/|}"; into="${into//$'\001'/|}"
        sed "s$(printf '\002')$from$(printf '\002')$into$(printf '\002')" "$reader" > "$work/wrong.c"
        ! cmp -s "$reader" "$work/wrong.c" || { fail "the mistake is not in it: $what"; continue; }
        tool "$work/wrong" "$work/wrong.c" -O1 -w || { fail "does not compile: $what"; continue; }
        names "$work/wrong" "$work/wrong.txt"
        if pairs "$work/wrong.txt" > "$work/said.txt" && python3 tools/same.py judge "$work/wrong.txt" >> "$work/said.txt"; then fail "not noticed: $what"
        else echo "noticed: $what: $(grep -m 1 FAILED "$work/said.txt" | sed "s,$work/,,g" | cut -c1-150)"; fi
    done
    [ $bad = 0 ] && echo "same: all ${#mistakes[@]} mistakes are noticed"; exit $bad
fi

tool "$work/same" "$reader" -O1 -Werror -fsanitize=address,undefined -fno-sanitize-recover=all; tool "$work/fast" "$reader" -O2
make_all
names "$work/same" "$work/names.txt"; pairs "$work/names.txt" || bad=1
python3 tools/same.py judge "$work/names.txt" | sed "s,$work/,,g" || bad=1
# those that a reader could hang at
if "$work/same" names "$work"/bits/*.bc > "$work/bits.txt" && "$work/fast" names "$work"/bits/*.bc > "$work/bits-fast.txt"; then
    slow="$(awk '$3 > 200 {print $3, $4}' "$work/bits-fast.txt" | sed "s,$work/,,g")"; [ -z "$slow" ] || fail "takes long: $slow"
    [ "$(awk '{print $1}' "$work/bits.txt" | sort -u | wc -l)" -eq "$(wc -l < "$work/bits.txt")" ] || fail "two of the modules written bit by bit have one name"
    [ "$(awk '/same-little/ {print $2}' "$work/bits.txt")" = 1 ] || fail "the smallest module is not read"
    echo "same: $(wc -l < "$work/bits.txt" | tr -d ' ') modules that a reader could hang at, the slowest took $(sort -k 3 -n "$work/bits-fast.txt" | tail -1 | cut -d' ' -f3) ms"
else fail "a module written bit by bit"; fi
# bits turned
for f in "$work/words/base.bc" "$work/26.5/same_kernel.bc" "$work/26.7/set1/same_set.bc"; do
    rm -rf "$work/stay"; mkdir "$work/stay"; "$work/same" turned "${1:-3000}" "${2:-1}" "$f" "$work/stay" | sed "s,^,same: $(basename "$f" .bc): ," || fail "turned: $f"
    python3 tools/same.py turned "$f" "$work/stay" | sed "s,$work/,,g" || bad=1
done
# the plug-in with them
cp -R build/BroadcomV3D71MTLDriver.bundle "$work/plug.bundle"; rm -rf "$work/plug.bundle/Contents/Resources/Programs"; codesign --force --sign - "$work/plug.bundle" 2> /dev/null
kept() { find "$work/kept" -name '*.v3dc*' | wc -l | tr -d ' '; }
mkdir "$work/kept"
for one in "26.5 1:3:compiles" "26.5 1:0:finds its own again" "26.7 1:0:finds what was compiled for 26.5" "26.7 6:3:compiles for another setting" \
           "26.5 6:0:finds what was compiled for 26.7" "changed4 1:3:compiles another function"; do # (3 files: a pipeline's programs, a kernel's, and that nothing is wrong with it)
    IFS=: read -r who want what <<< "$one"; read -r folder setting <<< "$who"; had="$(kept)"
    said="$(env -u V3DASKED V3DCACHE="$work/kept" "$work/fast" programs "$work/plug.bundle" "$work/$folder/all.metallib" "$setting" 2>&1 | tail -1)"; more=$(($(kept) - had))
    [ "$said" = "both are there" ] && [ "$more" = "$want" ] && echo "same: a program for ${folder/changed4/a changed source} with the setting $setting $what" \
        || fail "with $folder and the setting $setting: $said, $more files more and not $want"
done
[ $bad = 0 ] && echo "same: all through" || echo "same: FAILED"
exit $bad
