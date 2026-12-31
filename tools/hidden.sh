#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# hidden.sh <soft.dylib> [<seed, 11> [<how many, 40>]]: draws that a later one covers (BroadcomV3D71Hidden.h). First the planning alone, against pictures (tools/hiddenplan.c). Then command buffers (tools/hidden.m) by the
# plug-in on the V3D in software, as a 7.1.10 and as a 7.1.7: with all draws and each pass for itself (V3DHIDDEN=0 V3DCOPIED=0 V3DJOINED=0), and with draws left out or drawn around what covers them: the passes for
# themselves, together wherever it can be, and as it is without any variable. Every picture that somebody can read, and all that functions write, has to be the same, bit for bit; and each case says how many
# draws may be left out. At last jobs that have no memory for the tiles' lists the first time: the lists of a job are written again then, or its passes are drawn one after the other.
# The cases film-...: a texture that only draws sample which are left out gets no copy for sampling, whoever samples it later has what is in it then, and how many these are is what is said there.
# V3DHIDDEN=2: a draw goes through windows whatever that costs. V3DSTALE=5a: memory that is used again is full of that. V3DCOVERED=2: small passes too look at what they cover (and the cases beyond-... with
# 1 as well: with as many vertices as usual, more than which they have). V3DSOFTSKIPS=1: the kext's own
# choice of tiles. PATCHES="10": as that V3D alone. QUICK=1: less of all this, for the planted mistakes.
#   hidden.sh planted <soft.dylib> [<words of a name>]    the plug-in with one mistake each, which this has to find (about a minute for each). PARTS=6 PART=0 to 5: a sixth of them each, side by side
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"
if [ "${1:-}" = planted ]; then
    soft="${2:?the V3D in software}"; only="${3:-}"; work="$(mktemp -d "${TMPDIR:-/tmp}/planted.XXXXXX")"; trap 'rm -rf "$work"' EXIT; missed=0; turn=0; mkdir "$work/programs"
    # First without a mistake: if that fails, each of them would count as seen
    V3DCACHE="$work/programs" PATCHES=10 QUICK=1 bash tools/hidden.sh "$soft" 11 6 > "$work/said.txt" 2>&1 || { echo "planted: FAILED: something is wrong without a mistake too: $(grep 'WRONG\|UNEXPECTED\|FAILED' "$work/said.txt" | head -2 | cut -c1-300)"; exit 1; }
    plant() { # <name> <what is there> <what is there instead>
        case "$1" in *"$only"*) ;; *) return 0;; esac; turn=$((turn + 1)); [ $((turn % ${PARTS:-1})) = "${PART:-0}" ] || return 0
        rm -rf "$work/source" "$work/v.bundle"; cp -R BroadcomV3D71MTLDriver "$work/source"; cp -R build/BroadcomV3D71MTLDriver.bundle "$work/v.bundle"
        python3 -I - "$work/source" "$2" "$3" <<'EOF' || { echo "$1: FAILED: there is no such place any more"; missed=1; return; }
import sys
folder, old, new = sys.argv[1:]; paths = [f"{folder}/BroadcomV3D71{name}" for name in ("RenderPass.m", "Together.m", "Hidden.c", "Covered.c")]; found = [path for path in paths if open(path).read().count(old) == 1]
if len(found) != 1: sys.exit(1)
text = open(found[0]).read(); open(found[0], "w").write(text.replace(old, new))
EOF
        xcrun clang -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -w -bundle -framework Foundation -framework Metal -framework IOKit -framework IOSurface \
            -IBroadcomV3D71 -I"$work/source/mesa" -Icompiler -o "$work/v.bundle/Contents/MacOS/BroadcomV3D71MTLDriver" "$work"/source/*.m "$work"/source/*.c
        codesign -f -s - "$work/v.bundle" 2> /dev/null
        if V3DBUNDLE="$work/v.bundle" V3DCACHE="$work/programs" PATCHES=10 QUICK=1 HIDDENC="$work/source/BroadcomV3D71Hidden.c" bash tools/hidden.sh "$soft" 11 6 > "$work/said.txt" 2>&1; then echo "$1: FAILED: nobody saw it"; missed=1
        else echo "$1: seen: $(grep 'WRONG\|UNEXPECTED\|FAILED' "$work/said.txt" | head -3 | cut -c1-170 | tr '\n' ';')"; fi
    }
    # Which draws
    plant "a job that writes textures is asked too" "loadsAll || _layers != nil || _stored.count != 0 || _imaged.count != 0 || self.vertexWrites" "loadsAll || _layers != nil"
    plant "a draw that gives a second colour is left out" " || (i != 0 && (drawing->programs->render_targets >> i & 1) != 0 && drawing->targets[i].unwritten != 0xf)" ""
    plant "what covers the second colour covers the first" "if ((reach[k].covers & 1) != 0 && " "if (reach[k].covers != 0 && "
    plant "what a draw may reach counts as covered" "if ((reach[k].covers & 1) != 0 && " "if ("
    plant "a draw that writes depths is left out" "tests->depthFunction != V3D_COMPARE_FUNC_ALWAYS || tests->depthWrites || tests->stencils)) {" "tests->depthFunction != V3D_COMPARE_FUNC_ALWAYS || tests->stencils)) {"
    plant "a draw that writes the stencil is left out" "|| tests->depthWrites || tests->stencils)) {" "|| tests->depthWrites)) {"
    plant "a draw whose pixels are counted is left out" " || self->_visibilityAddress != 0 || pass->samples4" " || pass->samples4"
    plant "a draw of four samples is left out" "_visibilityAddress != 0 || pass->samples4 || pass->samples2 || pass->dataBytes != 0" "_visibilityAddress != 0 || pass->dataBytes != 0"
    plant "who reads the tile is not asked" "k < boxes && layer->reads; k++" "k < 0; k++"
    plant "a draw that is not looked at and reads the tile is not told" "            before->unknown |= reads;" ""
    plant "a pass whose draws nobody noted is not told" "        if (part.puts == nil && puts.length != 0) {" "        if (NO) {"
    plant "two boxes with a gap between them are one" "b->bottom == box.bottom && b->left <= box.right && box.left <= b->right;" "b->bottom == box.bottom;"
    plant "the box that is covered is a pixel wider" "            covers(&under, reach[k]);" "            { Box b = reach[k]; b.right++; b.left -= b.left != 0; covers(&under, b); }"
    plant "windows end within a square of four" "shows(under, around, true, pieces);" "shows(under, around, false, pieces);"
    plant "what is beside who reads the tile is not asked" "squares = squaresOf(read), *const box" "squares = *read, *const box"
    plant "what asks for its group goes through windows" "put->whole = drawing->asksItsGroup || " "put->whole = "
    plant "what stays of a cover beside who reads is a pixel wider" "                under->boxes[under->count++] = left[k];" "                Box b = left[k]; b.right++, b.bottom++, b.left -= b.left != 0, b.top -= b.top != 0; under->boxes[under->count++] = b;"
    plant "with fewer covers one is a pixel wider than it is" "        some.boxes[some.count++] = under->boxes[most];" "        some.boxes[some.count] = under->boxes[most]; some.boxes[some.count].right += 2; some.count++;"
    plant "a layer that shows in too many places is drawn whole" "|| !goesAroundSome(under, reach, count, &around, what, &still)) {" "|| true) {"
    plant "a rectangle ends a pixel early" "return (int32_t)((edge + 4 - (samples4 ? 8 : 32)) >> 6) + 1;" "return (int32_t)((edge + 4 - (samples4 ? 8 : 32)) >> 6);"
    plant "a pixel whose middle is on the edge is not told" "const int64_t at = edge - 4 - (samples4 ? 56 : 32);
    return" "const int64_t at = edge + 4 - (samples4 ? 56 : 32);
    return"
    plant "the first of four samples is taken for one in the middle" "return (int32_t)((edge + 4 - (samples4 ? 8 : 32)) >> 6) + 1;" "return (int32_t)((edge + 4 - 32) >> 6) + 1;"
    plant "lines end where the rectangle does" "                        upright = !draw->lines;" "                        upright = true;"
    plant "what covers after a reader spares it the load" "            loads.boxes[f->own[i].from + b].covers = 0;" ""
    plant "who reads the tile is not looked at beyond the usual" "(k == 0 ? puts[i].reads : " "(k == 0 ? NO : "
    plant "beyond the usual not those with the fewest vertices first" "kAtMost[] = {UINT32_MAX, 6, 24, UINT32_MAX};" "kAtMost[] = {UINT32_MAX, UINT32_MAX, UINT32_MAX, UINT32_MAX};"
    # How they are left out
    plant "the windows of a draw have pixels in common" "{.left = box->left, .top = in.top, .right = in.left, .bottom = in.bottom}" "{.left = box->left, .top = box->top, .right = in.left, .bottom = box->bottom}"
    plant "a side of the frame is not drawn" "        what->at[what->windows++] = pieces[k];" "        if (k == 3) { continue; } what->at[what->windows++] = pieces[k];"
    plant "the window stays the last side's" "            putClip(&l, hid->window);" ""
    plant "windows go on past the frame" "MIN((uint32_t)layers[i].window.right, _inFrame.width)" "layers[i].window.right"
    plant "the first vertex stays for the next draw" "        if (put->vertices != NULL) {
            memcpy(put->vertices, nothing, sizeof(hid->vertices));" "        if (NO) {
            memcpy(put->vertices, nothing, sizeof(hid->vertices));"
    plant "each side but the first has no first vertex" "                if (put->vertices != NULL) { // (which" "                if (k == 0 && put->vertices != NULL) { // (which"
    plant "the programs go with a draw whose next has the same" "            names->keepsNames = YES;" ""
    plant "that a draw behind those that are noted has the same is not told" "            before->unknown |= reads;
            before->needed |= self->_namesAt == NULL;" "            before->unknown |= reads;"
    # (what the job had is somebody else's then: here nonsense)
    plant "the way leads into lists that are gone" "    _memory = memory;
    _listsLength = bytes;
    return [self writeLists];" "    memset(_memory.contents, 0x5a, _memory.length); _memory = memory; _listsLength = bytes;
    NSMutableData *own = _hidden; _hidden = nil; const BOOL fits = [self writeLists]; _hidden = own; return fits;"
    plant "the draws are not put back" "        [self putsAllBack];" "        _hidden = nil; if (error != nil) { memset(_memory.contents, 0x5a, kListsBytes); }"
    # The copies for sampling of what only such draws sample
    plant "no copy for a draw that is seen" "        if (!hidden[all[i].draw]) {" "        if (NO) {"
    plant "a copy that was not made counts as made" "                [still addObject:texture];" "                [still addObject:texture]; BroadcomV3D71Copy *const its = texture.copyForSampling; its->_made = atomic_load(&its->_changes); its->_writes = BroadcomV3D71WritesOf(texture.iosurface);"
    plant "who draws into a texture does not wait for its copy" "                        [part getsCopyOf:one->texture];" "                        "
    plant "who samples the same texture sets its old copy aside" "                    if (!writes) {
                        continue; // (nobody has written it since that one's turn came: both want the same copy)
                    }
                    if (now) {" "                    if (now && writes) {"
    plant "what is drawn early has no copy" "            [part getsAllCopies];" "            (void)part;"
    plant "the draws of the third pass are taken for the first's when a copy is left out" "unseen + (first != NULL ? first[i] : 0)" "unseen"
    plant "a copy is left out though not all draws are noted" "_putCount == _drawsPut && !_samplesLack ? _putSamples : nil" "_putSamples"
    exit $missed
fi
soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"; seed="${2:-11}"; count="${3:-40}"
work="${KEEP:-$(mktemp -d "${TMPDIR:-/tmp}/hidden.XXXXXX")}"; [ -n "${KEEP:-}" ] || trap 'rm -rf "$work"' EXIT; mkdir -p "$work/programs"; failed=0
xcrun clang -O2 -Wall -Wextra -IBroadcomV3D71MTLDriver -o "$work/plan" tools/hiddenplan.c "${HIDDENC:-BroadcomV3D71MTLDriver/BroadcomV3D71Hidden.c}"
"$work/plan" 20000 "$seed" || failed=1
xcrun metal -mmacosx-version-min=26.0 -o "$work/hidden.metallib" tools/hidden.metal
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -g -fobjc-arc -fmodules -Wall -Wextra -Wno-unused-parameter -framework Foundation -framework Metal -framework IOSurface tools/hidden.m "$soft" -o "$work/hidden" 2>&1 \
    | { grep -v "built for newer" || true; }
export V3DCACHE="${V3DCACHE:-$work/programs}" V3DBUNDLE="${V3DBUNDLE:-$root/build/BroadcomV3D71MTLDriver.bundle}" V3DSTALE=5a V3DCOVERED=2 V3DSOFTSKIPS=1 V3DPAYS=2
run() { # <name> <what hidden is to do>...
    local name="$1"; shift
    perl -e 'alarm 560; exec @ARGV' "$work/hidden" "$work/hidden.metallib" "$work/$name" "$@" > "$work/$name.txt" 2>&1 || { echo "hidden: $name: FAILED: $(grep -c 'UNEXPECTED\|FAILED' "$work/$name.txt") times, first $(grep 'UNEXPECTED\|FAILED' "$work/$name.txt" | head -3 | tr '\n' ' ')$(tail -1 "$work/$name.txt")"; failed=1; }
    # (pictures in which nothing was drawn are the same as others in which nothing was drawn)
    ! grep -q ' FAILED;' "$work/$name" || { echo "hidden: $name: FAILED: $(grep -c ' FAILED;' "$work/$name") of $(grep -c . "$work/$name") command buffers were not drawn: $(grep -m 1 'FAILED:' "$work/$name.txt" | cut -c1-200)"; failed=1; }
}
same() { cmp -s "$work/$1" "$work/$2" || { echo "hidden: $2: WRONG: other pictures than with all draws, the first: $(diff "$work/$1" "$work/$2" | sed -n 's/^> *\([^:]*\):.*/\1/p' | head -4 | tr '\n' ' ')"; failed=1; }; }
for patch in ${PATCHES:-10 7}; do
    export V3DPATCH="$patch"
    for what in cases "random $seed $count"; do
        n="$patch-${what%% *}"; read -r -a words <<< "$what"
        V3DHIDDEN=0 V3DCOPIED=0 V3DJOINED=0 run "$n-all" "${words[@]}"
        V3DHIDDEN=2 V3DCOPIED=0 V3DJOINED=0 HIDDENSPARED=1 run "$n-apart" "${words[@]}"; same "$n-all" "$n-apart"
        V3DHIDDEN=2 V3DCOPIED=2 V3DWAITS=3 HIDDENEXPECT=1 run "$n-together" "${words[@]}"; same "$n-all" "$n-together"
        [ -n "${QUICK:-}" ] || { run "$n-plain" "${words[@]}"; same "$n-all" "$n-plain"; }
    done
    [ -z "${QUICK:-}" ] || continue
    echo "as a V3D 7.1.$patch, together: $(grep '^hidden: .* command buffers;' "$work/$n-together.txt" | cut -c9-); plain: $(grep '^hidden: .* command buffers;' "$work/$n-plain.txt" | cut -c9-)"
    ! grep -q ' 0 textures not copied' "$work/$n-together.txt" || { echo "hidden: FAILED: all textures were copied"; failed=1; }
    grep -q ' 0 draws left out' "$work/$n-plain.txt" && { echo "hidden: FAILED: nothing is left out"; failed=1; }
done
export V3DHIDDEN=2 V3DCOPIED=2 V3DWAITS=3; V3DHIDDEN=0 V3DCOPIED=0 V3DJOINED=0 run fails-all cases fills passes six
beyond=(beyond-reader beyond-order); V3DHIDDEN=0 V3DCOPIED=0 V3DJOINED=0 run usual-all cases "${beyond[@]}"; V3DCOVERED=1 HIDDENEXPECT=1 run usual cases "${beyond[@]}"; same usual-all usual
# (their jobs: 1 and 2 are "six", 3 and 4 "passes", each two passes as one; of "fills" 5 and 7 are drawn early, 6 and 8 stand between, 9 is all passes as one)
fails=(3:full 3:full,4:full,5:full 9:full); [ -n "${QUICK:-}" ] || fails+=(1:full 9:full,10:full,11:full 14:full)
for how in "${fails[@]}"; do V3DSOFTFAIL=$how run "fails-$how" cases fills passes six; same fails-all "fails-$how"; done
# textures whose copies are not made: all the same with V3DUNSEENCOPIES=1; and drawn together at first, and one pass after the other when there was no memory for that
films=(film film-first film-passes film-both film-both-passes film-again film-twice film-partly film-bent film-many film-written film-written-under film-between film-between-under film-early)
V3DHIDDEN=0 V3DCOPIED=0 V3DJOINED=0 run films-all cases "${films[@]}"; V3DUNSEENCOPIES=1 HIDDENSPARED=0 run films-made cases "${films[@]}"; same films-all films-made
V3DHIDDEN=0 V3DCOPIED=0 V3DJOINED=0 run film-fails-all cases film-passes; V3DSOFTFAIL=1:full,2:full,3:full run film-fails cases film-passes; same film-fails-all film-fails
V3DSOFTCACHES=1 V3DSOFTAGAIN=1 run films-caches cases "${films[@]}"; V3DSOFTCACHES=1 V3DSOFTAGAIN=1 V3DHIDDEN=0 V3DCOPIED=0 V3DJOINED=0 run films-caches-all cases "${films[@]}"; same films-caches-all films-caches
# the processor's caches and addresses as on a Pi
V3DSOFTCACHES=1 V3DSOFTAGAIN=1 run caches cases fills passes six after-frame-0 after-whole-1; V3DHIDDEN=0 V3DCOPIED=0 V3DJOINED=0 run caches-all cases fills passes six after-frame-0 after-whole-1; same caches-all caches
[ $failed = 0 ] && echo "hidden: ok: with draws left out, or drawn around what covers them, the same pictures" || exit 1
