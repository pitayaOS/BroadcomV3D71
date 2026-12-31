#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# once.sh <soft.dylib> [<seed, 11> [<how many, 160>]]: command buffers with several passes into one picture (tools/once.m), by the plug-in on the V3D in software: each pass for itself (V3DCOPIED=0 V3DJOINED=0), drawn
# together wherever it can be, and as it is without any variable: every picture that somebody can read has to be the same, bit for bit. Then jobs that fail (V3DSOFTFAIL): what has no memory for the tiles' lists,
# early or not, nobody may notice; what is lost is told of the right encoders. ANYFAILS=1, for a plug-in that has other jobs than the one that is shipped (tools/fillall.sh): in the place of these jobs, whose numbers are
# known, each one in turn: the first picture that is another has to be one of which the program was told. ANYFAILS=only: nothing but that.
# V3DSTALE=5a: memory that is used again is full of that. V3DCOVERED=2: small passes too look at what they cover. V3DSOFTSKIPS=1: the kext's own choice of tiles. V3DPAYS=2: what a pass covers is what was found of it
# when it was asked whether it pays to draw some early.
#   once.sh planted <soft.dylib> [<words of a name>]    the plug-in with one mistake each, which this or the cases of tools/readers.m have to find (some three minutes for each; NOREADERS=1: by this alone, one minute)
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"
build() { # <folder> <soft.dylib>
    xcrun metal -mmacosx-version-min=26.0 -o "$1/once.metallib" tools/once.metal
    xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -g -fobjc-arc -fmodules -Wall -Wextra -Wno-unused-parameter -framework Foundation -framework Metal -framework IOSurface tools/once.m "$2" -o "$1/once" 2>&1 \
        | { grep -v "built for newer" || true; }
}
export V3DSTALE=5a V3DCOVERED=2 V3DSOFTSKIPS=1 V3DPAYS=2
once() { # (Where jobs fail by their numbers the processor copies the surfaces. By itself the GPU copies these of 680 KB, and that is one job more. Not with ANYFAILS, where any job fails)
    local how=(); [ -z "${V3DSOFTFAIL:-}" ] || [ -n "${ANYFAILS:-}" ] || how=(V3DFILL=0)
    env ${how[@]+"${how[@]}"} perl -e 'alarm 560; exec @ARGV' "$work/once" "$work/once.metallib" "$@"
}
if [ "${1:-}" = planted ]; then
    soft="$(cd "$(dirname "${2:?the V3D in software}")" && pwd)/$(basename "$2")"; only="${3:-}"; work="$(mktemp -d "${TMPDIR:-/tmp}/planted.XXXXXX")"; trap 'rm -rf "$work"' EXIT; missed=0
    build "$work" "$soft"; export V3DCACHE="$work/programs"; mkdir -p "$work/programs"
    V3DBUNDLE="$root/build/BroadcomV3D71MTLDriver.bundle" V3DCOPIED=0 V3DJOINED=0 once "$work/cases" cases > /dev/null 2>&1
    V3DBUNDLE="$root/build/BroadcomV3D71MTLDriver.bundle" V3DCOPIED=0 V3DJOINED=0 once "$work/random" random 11 80 > /dev/null 2>&1
    V3DBUNDLE="$root/build/BroadcomV3D71MTLDriver.bundle" V3DCLEARS=0 V3DCOPIED=2 V3DWAITS=3 V3DSOFTFAIL=3:full,4:full,5:full ONCEPICTURES=1 once "$work/lost" cases clearfails > /dev/null 2>&1 || true
    V3DBUNDLE="$root/build/BroadcomV3D71MTLDriver.bundle" V3DCOPIED=0 V3DJOINED=0 once "$work/later" cases stripafter > /dev/null 2>&1
    xcrun metal -mmacosx-version-min=26.0 -o "$work/readers.metallib" tools/readers.metal
    xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -w -framework Foundation -framework Metal -framework IOSurface tools/readers.m "$soft" -o "$work/readers"
    readers() { # <what comes out>
        [ -z "${NOREADERS:-}" ] || { : > "$1"; return; }
        perl -e 'alarm 560; exec @ARGV' "$work/readers" "$work/readers.metallib" "$1" cases
        READERSSIZE=1100x1040 READERSROUNDS=2 perl -e 'alarm 560; exec @ARGV' "$work/readers" "$work/readers.metallib" "$1.large" cases thread storedcorners; sed 's/^/large-/' "$1.large" >> "$1"
    }
    V3DBUNDLE="$root/build/BroadcomV3D71MTLDriver.bundle" V3DCOPIED=0 V3DJOINED=0 readers "$work/read" > /dev/null 2>&1
    plant() { # <name> <what is there> <what is there instead>
        case "$1" in *"$only"*) ;; *) return;; esac
        rm -rf "$work/source" "$work/v.bundle"; cp -R BroadcomV3D71MTLDriver "$work/source"; cp -R build/BroadcomV3D71MTLDriver.bundle "$work/v.bundle"
        python3 -I - "$work/source" "$2" "$3" <<'EOF' || { echo "$1: FAILED: there is no such place any more"; missed=1; return; }
import sys
folder, old, new = sys.argv[1:]; paths = [f"{folder}/BroadcomV3D71{name}" for name in ("Together.m", "RenderPass.m", "Texture.m", "Copy.m")]
for old, new in zip(old.split("\n=====\n"), new.split("\n=====\n"), strict=True): # (several places at once)
    found = [path for path in paths if open(path).read().count(old) == 1]
    if len(found) != 1: sys.exit(1)
    text = open(found[0]).read(); open(found[0], "w").write(text.replace(old, new))
EOF
        xcrun clang -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -w -bundle -framework Foundation -framework Metal -framework IOKit -framework IOSurface \
            -IBroadcomV3D71 -I"$work/source/mesa" -Icompiler -o "$work/v.bundle/Contents/MacOS/BroadcomV3D71MTLDriver" "$work"/source/*.m "$work"/source/*.c
        codesign -f -s - "$work/v.bundle" 2> /dev/null
        export V3DBUNDLE="$work/v.bundle" V3DCOPIED=2 V3DWAITS=3
        once "$work/cases.planted" cases > "$work/said.txt" 2>&1 || true
        once "$work/random.planted" random 11 80 >> "$work/said.txt" 2>&1 || true
        readers "$work/read.planted" >> "$work/said.txt" 2>&1 || true
        V3DSOFTFAIL=6:late ONCESTATES=1 once "$work/failed" cases again > /dev/null 2>&1 || true
        V3DSOFTFAIL=2:full,3:full,4:full ONCEPICTURES=1 once "$work/lost.planted" cases clearfails > /dev/null 2>&1 || true
        V3DSOFTFAIL=4:late once "$work/later.planted" cases stripafter > /dev/null 2>&1 || true
        cases="$({ diff "$work/cases" "$work/cases.planted" || true; } | sed -n 's/^> *\([a-z0-9-]*\)\..*/\1/p' | sort -u | tr '\n' ' ')"; buffers="$({ diff "$work/random" "$work/random.planted" || true; } | grep -c '^>' || true)"
        read="$({ diff "$work/read" "$work/read.planted" || true; } | sed -n 's/^> *\([a-z0-9-]*\)\..*/\1/p' | sort -u | tr '\n' ' ')"
        told=""; grep -q '^again.0: FAILED; 1 4 1 4 1 4$' <(sed 's/ [0-9a-f]\{16\}//g' "$work/failed") || told=" a failure is told of others"
        cmp -s "$work/lost" "$work/lost.planted" || told="$told a colour is lost by a failure"
        [ "$(grep '^stripafter\.[12]' "$work/later")" = "$(grep '^stripafter\.[12]' "$work/later.planted")" ] || told="$told the pictures after a failure are others"
        if [ -n "$cases$told$read" ] || [ "$buffers" != 0 ]; then echo "$1: seen: $buffers random buffers;$told ${cases:0:100}; readers: ${read:0:100}"; else echo "$1: FAILED: nobody saw it"; missed=1; fi
    }
    # The copy for sampling
    plant "what is not stored is not noted" "        BroadcomV3D71JoinCells(&l->lacks, cells);" ""
    plant "less is made right than is read" "        BroadcomV3D71MeetCells(&get, cells);
        BroadcomV3D71MeetCells(&missed, cells);" "        BroadcomV3D71MeetCells(&get, cells); for (int y = 1; y < kBroadcomV3D71MostCells; y += 2) { get.rows[y][0] = 0; }
        BroadcomV3D71MeetCells(&missed, cells);"
    plant "what the processor wrote is not noted" "            BroadcomV3D71AddCells(&old, part->x, part->y, (uint32_t)part->x + part->width, (uint32_t)part->y + part->height);" ""
    plant "the GPU makes less than it says" "    job->_only = [NSData dataWithBytes:cells length:sizeof(*cells)]; //" "    struct BroadcomV3D71Cells less = *cells; less.rows[0][0] = less.rows[1][0] = 0; job->_only = [NSData dataWithBytes:&less length:sizeof(less)]; //"
    # Passes as one
    begins="        self->_draws = YES;
        self->_stateChanged = kToldEverything"
    plant "the blend colour is not told anew" "$begins;" "$begins & ~kToldBlendColour;"
    plant "the viewport is not told anew" "$begins;" "$begins & ~kToldViewport;"
    plant "what is written of a colour is not told anew" "$begins;" "$begins & ~kToldColours;"
    plant "which side is drawn is not told anew" "$begins;" "$begins & ~kToldTests;"
    plant "a colour is cleared that the tiles have still" "both.colours[i].target != c->target || self.attachments.colorAttachments[i].loadAction == MTLLoadActionClear" "both.colours[i].target != c->target"
    plant "the tiles are as large as the first pass had them" "    BroadcomV3D71TileSize(MAX(bytes, 4u), NO, &both.tileWidth, &both.tileHeight);" ""
    plant "a pass that counts is a part" "self.cleared.count == 0 && self.byHand" "self.byHand"
    # Passes that wait
    plant "nothing is drawn early" "NSError *not = some != nil ? _run(some) : nil;" "NSError *not = nil;"
    plant "what is read is a cell short" "        for (uint32_t i = 0; i < count; i++) {
            BroadcomV3D71AddCells(&asks->cells, boxes[i].left, boxes[i].top, boxes[i].right, boxes[i].bottom);" "        for (uint32_t i = 0; i < count; i++) {
            BroadcomV3D71AddCells(&asks->cells, boxes[i].left, boxes[i].top, boxes[i].right > boxes[i].left + 64 ? boxes[i].right - 64 : boxes[i].right, boxes[i].bottom);"
    plant "a target that is written again has its old memory" "(now && ![part setsAside:one->texture])" "NO"
    plant "a reader by a buffer is not seen" "        [self marksWhatIsRead];" ""
    plant "a draw from before the first that is noted is forgotten" "        before |= one && i < self.sampledBefore;" ""
    plant "rows that are owed are not brought first" "    if (BroadcomV3D71AnyOwes()) {
        NSArray<BroadcomV3D71Texture *> *const targets" "    if (NO) {
        NSArray<BroadcomV3D71Texture *> *const targets"
    plant "what a pass writes into a buffer is asked before it" "NSUInteger plainly = plain ? next : 0;" "NSUInteger plainly = next;"
    plant "whoever draws into the memory by another texture is not seen" "writes ? !BroadcomV3D71PlacesMeet(one, its) : one->copy != its->copy" "one->copy != its->copy"
    plant "the GPU makes whole groups over what was drawn early" "const BOOL byGroups = BroadcomV3D71NoCells(&l->ahead) && own->_runningCount == 0;" "const BOOL byGroups = YES;"
    plant "a tile keeps an alpha that the memory has not" "    if (!BroadcomV3D71KeepsAll(c->target)) {" "    if (!BroadcomV3D71KeepsBits(c->target)) {"
    plant "the windows stay as they were for what is early" "            BroadcomV3D71PutClip(clips[i].at, clips[i]);" ""
    plant "the picture is stored early" "        pass->colours[0].stores = NO;" ""
    # Where the draws go, found out when it is asked whether it pays, and kept
    plant "boxes: a draw is taken to go where the one before it goes" "draw < _foundCount ? &_found[draw] : NULL;" "draw < _foundCount ? &_found[draw != 0 ? draw - 1 : 0] : NULL;"
    plant "boxes: the draws of the second pass are taken to go where the first's do" "        draw -= count;
    }
    return _foundIn" "        draw = 0;
    }
    return _foundIn"
    # A clear that goes into the pass after it
    plant "clear: a colour that somebody samples is not stored" "[job makesWhatIsLate] != nil || metBy([job samples], &place) != NULL) {" "[job makesWhatIsLate] != nil) {"
    plant "clear: the next pass has another colour" "    memcpy(own->clear, its->clear, sizeof(own->clear));" ""
    plant "clear: a pass of another size begins with the colour" "        || _pass.width != clear->_pass.width || _pass.height != clear->_pass.height || memcmp" "        || memcmp"
    plant "clear: a tile that holds more than the memory begins with it" "        || c->mixes || !BroadcomV3D71KeepsAll(c->target)) {" "        || c->mixes) {"
    plant "clear: something else than a pass comes between" "        if (!_rows[i].pass || [job makesWhatIsLate]" "        if (!_rows[i].pass) { continue; } if ([job makesWhatIsLate]"
    plant "clear: the colour is gone when the pass after it fails" "        (void)_run(pair[0]);" ""
    # A copy that stays as it is while something else is drawn over its texture
    plant "strip: nobody hears that the copy is wanted" "    [texture keepsCopy:YES];" ""
    plant "strip: a copy that is left alone counts as made" "    if (atomic_load(&own->_wanted) != 0) { // -keepsCopy:" "    if (atomic_load(&own->_wanted) != 0) { own->_made = atomic_load(&own->_changes);"
    plant "strip: a copy is wanted for good" "            [_wanted[i] keepsCopy:NO];" ""
    plant "strip: it is wanted still when the earlier pass has its own" "            [self letsGoOf:its->copy];" ""
    plant "strip: it is wanted still when the passes that waited have failed" "    if (*error != nil) {
        _fault(parts);
        return next;
    }
    NSError *own = [self finishes:parts early:early before:next];" "    if (*error != nil) {
        _fault(parts);
        return next;
    }
    NSError *own = [self finishes:parts early:early before:next]; if (own != nil) { _wanted = nil; }"
    plant "strip: who draws over the texture is not told from who draws into it" " && writes && one->copy != its->copy && gOn.keeps" " && writes && gOn.keeps"
    plant "nobody is told what the GPU did not draw" "            if (error != nil) {
                _fault(parts);" "            if (error != nil) {"
    exit $missed
fi
soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"; seed="${2:-11}"; count="${3:-160}"
work="${KEEP:-$(mktemp -d "${TMPDIR:-/tmp}/once.XXXXXX")}"; [ -n "${KEEP:-}" ] || trap 'rm -rf "$work"' EXIT; mkdir -p "$work/programs"
build "$work" "$soft"; export V3DCACHE="${V3DCACHE:-$work/programs}" V3DBUNDLE="${V3DBUNDLE:-$root/build/BroadcomV3D71MTLDriver.bundle}"; failed=0
same() { cmp -s "$work/$1" "$work/$2" || { echo "once: $2: WRONG: other pictures than one after the other, the first: $(diff "$work/$1" "$work/$2" | sed -n 's/^> *\([^:]*\):.*/\1/p' | head -3 | tr '\n' ' ')"; failed=1; }; }
run() { # <name> <what once is to do>...
    local name="$1"; shift
    once "$work/$name" "$@" > "$work/$name.txt" 2>&1 || { echo "once: $name: FAILED: $(grep 'UNEXPECTED\|FAILED' "$work/$name.txt" | head -2 | tr '\n' ' ')$(tail -1 "$work/$name.txt")"; failed=1; }
}
for what in cases "random $seed $count"; do
    [ "${ANYFAILS:-}" != only ] || break
    n="${what%% *}"; read -r -a words <<< "$what"
    V3DCOPIED=0 V3DJOINED=0 run "$n-apart" "${words[@]}"
    V3DCOPIED=2 V3DWAITS=3 ONCEEXPECT=1 run "$n-together" "${words[@]}"; same "$n-apart" "$n-together"
    run "$n-plain" "${words[@]}"; same "$n-apart" "$n-plain"
    for how in "0 1 3 0" "2 0 0 0" "2 1 0 0" "0 0 0 1"; do # each switch for itself
        read -r c j w l <<< "$how"; V3DCOPIED=$c V3DJOINED=$j V3DWAITS=$w V3DCLEARS=$l run "$n-$c$j$w$l" "${words[@]}"; same "$n-apart" "$n-$c$j$w$l"
    done
done
[ "${ANYFAILS:-}" = only ] || grep '^once: .* command buffers;' "$work/random-together.txt" || failed=1
[ "${ANYFAILS:-}" = only ] || ! grep -q ', 0 passes that only clear not run' "$work/random-together.txt" || { echo "once: FAILED: no pass that only clears was left out"; failed=1; }
# Jobs that fail. In "again" the second and the fourth are what is drawn early, the third and the fifth what stands between, and the sixth is all passes as one
export V3DCOPIED=2 V3DWAITS=3; V3DCOPIED=0 V3DJOINED=0 run fails-apart cases again
if [ -n "${ANYFAILS:-}" ]; then
    lost=0 tried=0
    for ((n = 1; n <= 16; n++)); do for how in "$n:full,$((n + 1)):full,$((n + 2)):full" "$n:late" "$n:none"; do
        V3DSOFTFAIL="$how" once "$work/fails" cases again > "$work/fails.txt" 2>&1 || true
        first="$(awk 'NR == FNR { right[FNR] = $0; next } $0 != right[FNR] { print; exit }' "$work/fails-apart" "$work/fails")"; tried=$((tried + 1))
        [ "$(wc -l < "$work/fails")" -eq "$(wc -l < "$work/fails-apart")" ] || { echo "once: with $how: WRONG: it ended before all pictures: $(tail -1 "$work/fails.txt" | cut -c1-200)"; failed=1; }
        case "$first" in "") ;; *" FAILED;"*) lost=$((lost + 1));; *) echo "once: with $how: WRONG: another picture, and the program is not told: ${first%%:*}"; failed=1;; esac
    done; done
    echo "once: $tried times other jobs failed: $lost times the program was told of the first picture that was another, else all were right"
else
for how in 2:full,3:full,4:full 6:full 6:full,7:full,8:full; do V3DSOFTFAIL=$how run "fails-$how" cases again; same fails-apart "fails-$how"; done
# A clear that is not run, as the pass after it begins with its colour, and one between them fails, or that one itself, after it has drawn or for want of memory: the picture is what it is where the clear has run. (There
# each job has a number more)
lost() { # <how> <what fails where the clear has run> <where it has not> [<the case> <what turns that off>]
    export "${5:-V3DCLEARS}=0"; V3DSOFTFAIL="$2" ONCESTATES=1 ONCEPICTURES=1 run "lost-$1-run" cases "${4:-clearfails}"; unset "${5:-V3DCLEARS}"
    V3DSOFTFAIL="$3" ONCESTATES=1 ONCEPICTURES=1 run "lost-$1" cases "${4:-clearfails}"; same "lost-$1-run" "lost-$1"
    grep -q FAILED "$work/lost-$1" || { echo "once: lost-$1: FAILED: no job has failed there"; failed=1; }
}
lost between 2:late 1:late; lost after 3:late 2:late; lost memory 3:full,4:full,5:full 2:full,3:full,4:full
# The same where a copy stays as it is for a pass that waits, and who draws over its texture fails. And with too little memory for the passes that waited they are drawn one by one, and nobody notices
lost over 3:late 2:late stripfails V3DKEEPS
run waited-right cases stripfails; V3DSOFTFAIL=3:full,4:full run waited cases stripfails; same waited-right waited
# And in the next picture, all of which is drawn anew, nothing is left behind of it: the 3rd job draws over the texture, the 4th is the passes that waited
later() { grep '^stripafter\.[12]' "$work/$1"; }
run later-right cases stripafter
for job in 3 4; do
    V3DSOFTFAIL=$job:late ONCESTATES=1 run "later-$job" cases stripafter; grep -q FAILED "$work/later-$job" || { echo "once: later-$job: FAILED: no job has failed there"; failed=1; }
    [ "$(later "later-$job" | grep -v FAILED)" = "$(later later-right)" ] || { echo "once: later-$job: WRONG: the pictures after the one that failed are others"; failed=1; }
done
for how in "2:late 1 4 3 3 3 3" "4:late 1 4 1 4 3 3" "3:late 1 1 4 3 3 3" "5:late 1 1 1 1 4 3" "6:late 1 4 1 4 1 4"; do
    V3DSOFTFAIL="${how%% *}" ONCESTATES=1 run fails cases again
    told="$(sed -n 's/ [0-9a-f]\{16\}//g; s/^again.0: FAILED; //p' "$work/fails")"; [ "$told" = "${how#* }" ] || { echo "once: with $how the encoders are said to be: $told"; failed=1; }
done
fi
[ $failed = 0 ] && echo "once: ok: passes as one, in part before that, or one after the other: the same pictures" || exit 1
