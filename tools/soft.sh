#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# soft.sh: everything that can be compared without a V3D, one command: what macOS's own frameworks and the tests draw and calculate with this Mac's GPU, and with our plug-in on the V3D in
# software (tools/soft/soft.m). It says plainly what differs.
#
#   tools/soft.sh                 the parts, and what is in them; each takes about a minute on a Mac that has nothing else to do
#   tools/soft.sh <part>...       those parts: ci-3, scn-1, mps-rgba8-2, graph-4, nets, coreml, networks, loads... A name without its number means all of that name: ci, scn, mps-rgba8, mps, graph
#   tools/soft.sh all             all of them, one after the other
#   tools/soft.sh <one>...        one picture or operation, by its name in the lists: ci:CIColorMap, scn:fog, mps:median3:r8, graph:softmax, nets:rays, vn:text
#                                 (slow: three filters of Core Image with networks in them, five minutes)
#   -v                            a line for what is alike, too
#
# What our run said is in build/soft/out/ours/<part>/log.txt, the pictures as this Mac's, ours and their distance, side by side, in the .png files beside it.
#
# coreml, vision and fx (tools/soft/learned.m) need nothing of this Mac's GPU: the networks are asked of the processor as well, and MetalFX's pictures are such that one knows them beforehand.
# What the processor calculated in our half, too, is NOT TRIED and an error: V3DHOW=cpu shows that, and V3DSOFTBREAK=3 and 4 that wrong numbers are found. The large networks are a part of
# their own, networks: 40 minutes, for a change of what networks are made of.
#
# It builds what it needs in build/soft, but not the plug-in: tools/build-plugin.sh does. V3DBUNDLE=<another plug-in>. This Mac's half is kept and made again only when the program is newer.
# An Apple GPU cuts what is too fine for a half float when it stores a pixel, where a V3D takes the nearest one. Both are right, but several filters of Core Image multiply such a difference or
# count by it. So the V3D in software cuts here, too: V3DSOFTCUT=0 is the V3D's own way. Every new buffer and texture of ours is filled with 0x5a (V3DSTALE), so that what nobody wrote is
# seen. Known differences are in tools/soft/known.txt, each with its reason; any other ends this with 1.
#
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/build/soft"; to="$out/out"; bundle="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}"; verbose=(); asked=()
for word in "$@"; do if [ "$word" = -v ]; then verbose=(-v); else asked+=("$word"); fi; done

# ---- what there is to build
new=no
for file in tools/soft/*.m tools/soft/*.c tools/soft/*.h tools/soft/*.metal tools/soft/build.sh tools/programs/pretend.m tools/qpu-run.c tools/graph.m tools/nets.m BroadcomV3D71MTLDriver/BroadcomV3D71Tiling.[mh] BroadcomV3D71/BroadcomV3D71Interface.h; do
    if [ ! -e "$out/nets" ] || [ "$file" -nt "$out/nets" ]; then new=yes; fi
done
if [ $new = yes ]; then echo "building the GPU in software"; bash tools/soft/build.sh; fi
[ -e "$bundle/Contents/MacOS/BroadcomV3D71MTLDriver" ] || { echo "soft.sh: no plug-in at $bundle: tools/build-plugin.sh makes it" >&2; exit 2; }
for file in BroadcomV3D71MTLDriver/*.[mch]; do
    if [ "$file" -nt "$bundle/Contents/MacOS/BroadcomV3D71MTLDriver" ]; then echo "NOTE: $file is newer than the plug-in that is tried here"; break; fi
done

# ---- the parts: a line for each, its name and what is in it
part() { # <name> <how many in one> <picture>...
    local name="$1" size="$2" number=1 total; shift 2
    total=$((($# + size - 1) / size))
    while [ $# -gt 0 ]; do
        local n=$size; [ $# -ge "$n" ] || n=$#
        if [ $total = 1 ]; then echo "$name ${*:1:$n}"; else echo "$name-$number ${*:1:$n}"; fi
        shift "$n"; number=$((number + 1))
    done
}
[ -e "$out/parts.txt" ] && [ "$out/parts.txt" -nt "$out/nets" ] && [ "$out/parts.txt" -nt tools/soft.sh ] || {
    list=(); while read -r name; do list+=("$name"); done < <("$out/pictures" --list)
    of() { local name; for name in "${list[@]}"; do case "$name" in $1) echo "$name";; esac; done; }
    # (none of the names has a space in it)
    slow=(ci:CIDepthBlurEffect ci:CIDocumentEnhancer ci:CIPersonSegmentation) # with networks in them, the first one takes four minutes: a part of their own
    long=(ml:SNVGGishEmbeddingModel ml:action_repetition_counter vn:face vn:person vn:human vn:scene vn:aesthetics) # one to ten minutes each
    { part ci 20 $(of 'ci:*' | grep -vxF "$(printf '%s\n' "${slow[@]}")"); part slow 3 "${slow[@]}"; part own 10 $(of 'own:*') $(of 'cik:*') $(of 'hdr:*') $(of 'mfx:*'); part scn 6 $(of 'scn:*'); part sk 11 $(of 'sk:*')
      for format in rgba8 bgra8 r8 rgba16f r32f rgb10a2; do part mps-$format 21 $(of "mps:*:$format"); done
      part graph 30 $("$out/graph" --list | sort | sed 's/^/graph:/'); part nets 10 $("$out/nets" --list | sed 's/^/nets:/')
      part coreml 20 $("$out/learned" --list ml: | grep -vxF "$(printf '%s\n' "${long[@]}")"); part vision 20 $("$out/learned" --list vn: | grep -vxF "$(printf '%s\n' "${long[@]}")"); part fx 20 $("$out/learned" --list fx:)
      part networks 20 "${long[@]}"
      echo "ends tools/soft.sh"; echo "loads tools/loads.sh"; echo "tiles tools/tiles.sh"; echo "regions tools/regions.sh"; echo "frame tools/frame.sh"; echo "films tools/films.sh"; echo "filmpaths tools/filmpaths.sh"; echo "filmlife tools/filmlife.sh"
      echo "filmrules tools/filmrules.sh"; } > "$out/parts.new"
    mv "$out/parts.new" "$out/parts.txt"
}
if [ ${#asked[@]} = 0 ]; then
    sed -n '6,31p' "$0" | sed 's/^# \{0,1\}//'
    while read -r name what; do set -- $what; echo "$name: $#: $(echo "$what" | cut -c1-150)"; done < "$out/parts.txt"
    exit 0
fi

# ---- a part
ends() { # who hears of a network whose numbers are wrong: every way of running one, with a GPU that fails at the first dispatch on purpose (V3DSOFTBREAK=3)
    local folder="$1" how graph break program op want got wrong=0
    try() { # <V3DHOW> <V3DGRAPH, or - for none> <V3DSOFTBREAK> <program> <operation>
        : > "$folder/$1.txt"
        local said=(V3DGRAPH="$2"); [ "$2" != - ] || said=(-u V3DGRAPH)
        env "${said[@]}" V3DHOW="$1" V3DSOFTBREAK="$3" V3DCACHE="${V3DCACHE:-}" V3DBUNDLE="$bundle" "$out/$4" "$folder/$1.txt" "$5" > /dev/null 2> "$folder/log.txt" || true
        got="$(sed -E 's/^([A-Za-z_0-9]+):.*/\1 numbers/; s/ ERROR .*THROWN The results of this MPSGraph.*/ error, exception/; s/ ERROR .*/ error/; s/ THROWN The results of this MPSGraph.*/ exception/' "$folder/$1.txt")"
        if grep -q "^BroadcomV3D71Device: The results of this MPSGraph are not right: " "$folder/log.txt"; then got="$got, line"; fi
    }
    # and what is left out: one of the operations that have no program of ours yet
    local left=""
    for op in cumulativeSum sort0 wholerandom inverse normbygamma; do try heard 0 0 graph $op; if [ "${got%%,*}" = "$op error" ]; then left=$op; break; fi; done
    [ -n "$left" ] || echo "ends: no operation is left out any more, so that case is not tried"
    while read -r how graph break program op want; do
        if [ "$op" = left ]; then op=$left; [ -n "$op" ] || continue; fi
        try "$how" "$graph" "$break" "$program" "$op"
        if [ "$got" = "$op $want" ]; then echo "$op, $how, V3DGRAPH=$graph, broken $break: $want"
        else echo "$op, $how, V3DGRAPH=$graph, broken $break: FAILED: \"$got\", not \"$op $want\""; wrong=1; fi
    done <<'END'
run 1 3 graph one_absolute exception, line
own 1 3 graph one_absolute error
handler 1 3 graph one_absolute error, exception, line
heard 1 3 graph one_absolute error
run 0 3 graph one_absolute numbers, line
handler 1 0 graph one_absolute numbers
run 1 0 graph one_absolute numbers
own 1 0 graph one_absolute numbers
goeson 1 0 graph one_absolute numbers
goeson 1 3 graph one_absolute error
run 1 0 graph left exception, line
own 1 0 graph left exception, line
goeson 1 0 graph left exception, line
own 0 0 graph left error, line
beside 1 0 graph left numbers, line
run - 0 graph left exception, line
run 1 3 nets matrix error
END
    # a program of the user's stays one if it was started by the other way to its place, which begins like those of the system
    if [ -n "$left" ] && [ -e "/System/Volumes/Data$out/graph" ]; then
        local place="$out"; out="/System/Volumes/Data$out"; try run - 0 graph "$left"; out="$place"
        if [ "$got" = "$left exception, line" ]; then echo "$left, run, by way of /System/Volumes/Data: exception, line"; else echo "$left, run, by way of /System/Volumes/Data: FAILED: \"$got\""; wrong=1; fi
    fi
    return $wrong
}
ours() { # <log> <command>...
    local log="$1"; shift
    V3DLOG=1 V3DCACHE="${V3DCACHE:-}" V3DSOFTCUT="${V3DSOFTCUT:-1}" V3DSTALE="${V3DSTALE:-5a}" V3DBUNDLE="$bundle" "$@" > /dev/null 2> "$log" || true
}
run() { # <name> <picture>...
    local name="$1" kind="${2%%:*}" here="$to/mac" folder="$to/ours/$1" missing=() one names=() failed=0 began=$SECONDS; shift
    mkdir -p "$here" "$folder"; echo "== $name"
    case "$name" in networks) local -x V3DLIMIT="${V3DLIMIT:-1800}";; slow) local -x V3DLIMIT="${V3DLIMIT:-600}";; esac
    case "$kind" in
    tools/soft.sh) ends "$folder" || failed=1;;
    tools/loads.sh) bash tools/loads.sh "$out/soft.dylib" || failed=1;;
    tools/frame.sh) V3DBUNDLE="$bundle" bash tools/frame.sh "$out/soft.dylib" || failed=1;;
    tools/films.sh|tools/filmpaths.sh|tools/filmlife.sh) V3DBUNDLE="$bundle" bash "$kind" "$out/soft.dylib" || failed=1;;
    tools/filmrules.sh) bash tools/filmrules.sh || failed=1;;
    tools/tiles.sh) V3DBUNDLE="$bundle" bash tools/tiles.sh "$out/soft.dylib" || failed=1;;
    tools/regions.sh) V3DBUNDLE="$bundle" bash tools/regions.sh "$out/soft.dylib" || failed=1;;
    graph|nets)
        # (this Mac's half in a file of its own: it takes seconds)
        for one in "$@"; do names+=("${one#*:}"); done
        : > "$folder/mac.txt"; : > "$folder/ours.txt"
        V3DREAL=1 "$out/$kind" "$folder/mac.txt" "${names[@]}" > /dev/null 2> "$folder/mac.log" || true
        ours "$folder/log.txt" "$out/$kind" "$folder/ours.txt" "${names[@]}"
        grep -q " on .*V3D" "$folder/log.txt" || { echo "$name: did NOT run on our device"; return 1; }
        python3 tools/graph-compare.py --known tools/soft/known.txt --of "$kind:" --log "$folder/log.txt" "$folder/mac.txt" "$folder/ours.txt" "${names[@]}" || failed=1;;
    ml|vn|fx)
        # (no Apple GPU to be like here, so halves are rounded as a V3D rounds them. A mistake on purpose stays out of the processor's half, whose pictures a GPU makes smaller)
        python3 tools/soft/learned.py --itself || failed=1
        mkdir -p "$folder/processor"
        V3DSOFTBREAK=0 V3DHOW=cpu V3DLOG=1 V3DSOFTLOG=1 V3DBUNDLE="$bundle" "$out/learned" "$folder/processor" "$@" > /dev/null 2> "$folder/processor/log.txt" || true
        V3DSOFTCUT="${V3DSOFTCUT:-0}" V3DHOW="${V3DHOW:-gpu}" V3DSOFTLOG=1 ours "$folder/log.txt" "$out/learned" "$folder" "$@"
        python3 tools/soft/learned.py ${verbose[@]+"${verbose[@]}"} --known tools/soft/known.txt "$folder/processor" "$folder" "$@" || failed=1;;
    *)
        for one in "$@"; do
            local file="$here/$(echo "$one" | tr : -)"
            [ "$file.raw" -nt "$out/pictures" ] || [ "$file.numbers" -nt "$out/pictures" ] || [ "$file.none" -nt "$out/pictures" ] || missing+=("$one")
        done
        if [ ${#missing[@]} != 0 ]; then
            V3DREAL=1 "$out/pictures" "$here" "${missing[@]}" > /dev/null 2> "$here/log.txt" || true
            for one in "${missing[@]}"; do
                local file="$here/$(echo "$one" | tr : -)"
                [ -e "$file.raw" ] || [ -e "$file.numbers" ] || touch "$file.none"
            done
        fi
        ours "$folder/log.txt" "$out/pictures" "$folder" "$@"
        grep -q "^pictures: .*V3D" "$folder/log.txt" || { echo "$name: did NOT run on our device"; return 1; }
        python3 tools/soft/compare.py ${verbose[@]+"${verbose[@]}"} --png --known tools/soft/known.txt "$here" "$folder" "$@" || failed=1;;
    esac
    echo "$name: $((SECONDS - began)) s"
    return $failed
}
failed=() found=0
while read -r name what; do
    for word in "${asked[@]}"; do
        case "$name" in
        "$word"|"$word"-*) hit=yes;;
        *) hit=no; [ "$word" != all ] || hit=yes;;
        esac
        if [ $hit = yes ]; then found=$((found + 1)); run "$name" $what < /dev/null || failed+=("$name"); break; fi
    done
done < "$out/parts.txt"
singles=()
for word in "${asked[@]}"; do case "$word" in *:*) singles+=("$word");; esac; done
if [ ${#singles[@]} != 0 ]; then
    for kind in graph nets learned pictures; do
        these=()
        for word in "${singles[@]}"; do case "$word" in graph:*) k=graph;; nets:*) k=nets;; ml:*|vn:*|fx:*) k=learned;; *) k=pictures;; esac; [ $k != $kind ] || these+=("$word"); done
        if [ ${#these[@]} != 0 ]; then found=$((found + 1)); run "asked-$kind" "${these[@]}" || failed+=("asked-$kind"); fi
    done
fi
[ $found != 0 ] || { echo "soft.sh: no part and no picture of that name; without a word it says what there is" >&2; exit 2; }
if [ ${#failed[@]} != 0 ]; then echo "soft: FAILED: ${failed[*]}"; exit 1; fi
echo "soft: all $found parts are as they should be"
