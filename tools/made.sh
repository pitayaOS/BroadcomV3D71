#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# made.sh <bundle> [<folder>...]: does the compiler in build/ make the same programs as that of the bundle, the last one that others have? Then their kept programs are good for this version too, and
#   compiler/made.txt gets a line that says so, and the libraries in build/ the making of the last one. If not, this is a making of its own, and the script says how many programs differ.
#   Compared are the programs of random functions (tools/counts.py) and of some of our own, and whatever the folders have (*.v3dca: what processes of macOS asked for, tools/given.sh collect).
#   To be run after each change of the compiler that goes out to others, and before tools/given.sh make. A change that mends a WRONG program must not be listed, even if no program here shows it
#   RULE=drops: the makings differ, but only in programs that the rule names (enum v3dc_rule in compiler/pipeline.h). That is tried: whatever would be taken over is made anew and compared
#   MORE=keep: the programs are the same, but this compiler says something of them that the last one had no word for (new fields at the ends of structures). What others have kept stays in use without that.
#   Without MORE=keep that is a making of its own, and they are made anew
#   TOOL=<file>: build/given of the last one, if this one's does not get on with its plug-in
#   ASK=1: only says what comes out otherwise, and how much longer or shorter it is; writes nothing down and changes no library. What both have made stays in build/made-asked
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"; ulimit -f 4000000
last="${1:?the bundle that others have}"; shift; new="$root/build/BroadcomV3D71MTLDriver.bundle"; library=Contents/Frameworks/libBroadcomV3D71Compiler.dylib; tool="$root/build/given"
fail() { echo "made: FAILED: $*" >&2; exit 1; }
[ -x "$tool" ] && [ -f "$new/$library" ] || fail "nothing is built: tools/compiler.sh, tools/build-plugin.sh"
of() { /usr/bin/python3 -I tools/made.py read "$1" | awk -v n="$2" '{print $n}'; }
sources="$(/usr/bin/python3 -I tools/made.py sources)"; [ "$(of "$new/$library" 4)" = "$sources" ] || fail "the library in build/ is not of the sources as they are: tools/compiler.sh, tools/build-plugin.sh"
making="$(of "$last/$library" 2)"; [ ${#making} = 32 ] || fail "$last does not say which making it is"
work="$(mktemp -d "$root/build/made.XXXXXX")"; trap 'rm -rf "$work"' EXIT
sign() { codesign --force --sign - "$1/$library" "$1" 2> /dev/null; }
# Each compiler with the plug-in that it came with: that knows how long its structures are. Of one making both, so what they make gets the same names, as long as both plug-ins make names by one rule
cp -R "$last" "$work/last.bundle"; cp -R "$new" "$work/new.bundle"; rm -rf "$work"/*.bundle/Contents/Resources/Programs
/usr/bin/python3 -I tools/made.py set "$work/new.bundle/$library" making="$making" before=; sign "$work/last.bundle"; sign "$work/new.bundle"
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -w -framework Foundation -framework Metal -IBroadcomV3D71 -Icompiler -o "$work/found" tools/found.m
python3 -I tools/counts.py 69 60 > "$work/own.metal"; xcrun metal -w -mmacosx-version-min=26.0 -o "$work/own.metallib" "$work/own.metal"
: > "$work/list"; [ $# = 0 ] || find "$@" -type f -name '*.v3dca' -print0 | LC_ALL=C sort -z > "$work/list"
# programs <bundle> <folder> [<setting>...]: all of them, into that folder or out of it
programs() {
    local with="$1" into="$2" log="$2.log" tool="$tool"; [ "$2" != "$work/last" ] || tool="${TOOL:-$tool}"; shift 2; mkdir -p "$into"
    set -- V3DKNOWNNOW=1 "$@" # (what is made beside comes in one order)
    env -u V3DASKED -u V3DFAILED V3DCACHE="$into" V3DLOG=1 "$@" "$work/found" "$with" "$work/own.metallib" 60 5 make "$into.lines" > "$log" 2>&1 || return 1
    env -u V3DASKED -u V3DFAILED V3DCACHE="$into" V3DLOG=1 V3DKEYED=1 "$@" "$tool" "$with" ask build/scenes.metallib >> "$log" 2>&1 || return 1
    [ ! -s "$work/list" ] || env -u V3DASKED -u V3DFAILED V3DCACHE="$into" V3DLOG=1 "$@" nice -n 10 xargs -0 -n 500 "$tool" "$with" make 10 < "$work/list" >> "$log" 2>&1 || return 1
}
for which in last new; do programs "$work/$which.bundle" "$work/$which" || fail "the $which one: $(grep -m 1 "FAILED\|WRONG" "$work/$which.log" || tail -1 "$work/$which.log")"; done
find "$work/last" "$work/new" -name '*.v3dcf' -delete # (functions as read are of their sources)
/usr/bin/python3 -I tools/made.py differ "$work/last" "$work/new" > "$work/said"
read -r count answers differ more <<< "$(head -1 "$work/said")"; [ "$count" -gt 500 ] || fail "only $count programs were made"
echo "made: $count programs and $answers other files of the making $making: $differ come out otherwise with the compiler of build/, and of $more others it says more than was asked before"
only="$(comm -3 <(cd "$work/last" && ls | sort) <(cd "$work/new" && ls | sort) | wc -l | tr -d ' ')"
[ "$only" = 0 ] || echo "made: $only of the names only one of the two has: other words count there, and these are among those that come out otherwise"
if [ -n "${ASK:-}" ]; then
    sed -n '2,$p' "$work/said" > "$work/names"; /usr/bin/python3 -I tools/made.py lengths "$work/last" "$work/new" "$work/names"
    rm -rf build/made-asked; mkdir build/made-asked; mv "$work/last" "$work/new" "$work/said" build/made-asked/; exit 0
fi
[ "$(comm -12 <(cd "$work/last" && ls | sort) <(cd "$work/new" && ls | sort) | wc -l)" -gt 500 ] || fail "the two plug-ins make names by different rules: nothing that is kept is found, whatever the compiler makes"
if [ "$more" != 0 ] && [ "${MORE:-}" != keep ]; then echo "made: this is a making of its own, for what it says more: what others have kept is made anew. (MORE=keep: they keep it, without that)"; exit 1; fi
if [ "$differ" = 0 ]; then line=("$making"); say="the same making"
elif [ -n "${RULE:-}" ]; then
    # The new one takes over from the last one what the rule lets it, makes each of these anew all the same, and ends at the first that is another program (V3DFRESH)
    rule="$(/usr/bin/python3 -I tools/made.py rule "$RULE")"
    cp -R "$work/new.bundle" "$work/after.bundle"; /usr/bin/python3 -I tools/made.py set "$work/after.bundle/$library" making="$sources" before="$making:$rule"; sign "$work/after.bundle"
    cp -R "$work/last" "$work/taken"; programs "$work/after.bundle" "$work/taken" V3DFRESH=1 || fail "the rule $RULE does not hold: $(grep -m 1 "WRONG\|FAILED" "$work/taken.log")"
    anew="$(grep -c "are not kept yet" "$work/taken.log" || true)"
    echo "made: by the rule $RULE $anew of the $count programs are made anew, $differ of them because they differ; all others are taken over, and each of these is the one that is made"
    line=("$sources" "$making:$RULE"); say="a making of its own, after $making"
else
    echo "made: this is a making of its own: what others have kept is made anew. (RULE=<rule>, if one names all that differ.) The first that differ:"; sed -n '2,9p' "$work/said"; exit 1
fi
if grep -q "^$sources " compiler/made.txt; then echo "made: these sources are listed already"; else /usr/bin/python3 -I tools/made.py list "${line[@]}"; fi
words=(making="${line[0]}" before=); [ "$differ" = 0 ] || words+=(before="$making:$rule")
/usr/bin/python3 -I tools/made.py set build/compiler/libBroadcomV3D71Compiler.dylib "${words[@]}"
for bundle in "$new" build/pi/BroadcomV3D71MTLDriver.bundle; do /usr/bin/python3 -I tools/made.py set "$bundle/$library" "${words[@]}"; sign "$bundle"; done
echo "made: ok, $say: $(/usr/bin/python3 -I tools/made.py read "$new/$library")"
