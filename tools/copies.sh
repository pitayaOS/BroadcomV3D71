#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# copies.sh <soft.dylib> [<seed, 5> [<groups, 20>]]: random passes, kernels, blits and writes of the processor's into textures of all kinds, by the plug-in on the V3D in software, with what each pixel has to be written
# down beside them (tools/copies.m), sixteen ways: copies for sampling given back at once (V3DGIVEBACKAT=3), after each job or command buffer, or only where a step says so; passes joined and waiting or not; rows that are
# owed wherever they can be, and full of nonsense until then; four threads with work of their own, each of which gives back the copies of all; another thread that looks at the same textures; jobs that fail; copies made by the GPU's unit for that. V3DSTALE=5a: memory that is used again is full of that.
#   copies.sh planted <soft.dylib> [<words of a name>]    the plug-in with one mistake each, which this has to find (some 20 s for each)
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"
planted=""; [ "${1:-}" != planted ] || { planted=yes; shift; }
soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"
work="${KEEP:-$(mktemp -d "${TMPDIR:-/tmp}/copies.XXXXXX")}"; [ -n "${KEEP:-}" ] || trap 'rm -rf "$work"' EXIT; mkdir -p "$work/programs"
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -g -fobjc-arc -fmodules -Wall -Wextra -Wno-unused-parameter -Wno-format -framework Foundation -framework Metal -framework IOSurface tools/copies.m -o "$work/copies"
export V3DSTALE=5a V3DCOVERED=2 V3DSOFTSKIPS=1 V3DCACHE="${V3DCACHE:-$work/programs}"
one() { # <name> <seed> <first group> <groups> <setting>... (perl is the system's, which loses DYLD_INSERT_LIBRARIES: so it is set in there)
    local name="$1" seed="$2" first="$3" many="$4" code=0; shift 4
    env V3DBUNDLE="${V3DBUNDLE:-$root/build/BroadcomV3D71MTLDriver.bundle}" "$@" perl -e '$ENV{DYLD_INSERT_LIBRARIES} = shift; alarm 500; exec @ARGV' "$soft" "$work/copies" random "$seed" "$first" "$many" \
        > "$work/$name.txt" 2> "$work/$name.log" || code=$?
    [ -n "$planted" ] || { { grep -A12 WRONG "$work/$name.txt" || true; } | cut -c1-300 | head -40; echo "$name: exit $code: $(tail -1 "$work/$name.txt")"; }
    [ $code = 0 ] || touch "$work/bad"
}
forced="V3DCOPIED=2 V3DJOINED=1 V3DWAITS=3 COPIESWAITS=1" owed="V3DROWS=2 V3DSTRAIGHT=2"
if [ -n "$planted" ]; then
    only="${2:-}"; missed=0
    plant() { # <name> <what is there> <what is there instead> [<the kinds of textures that show it, else all>]
        export COPIESONLY="${4:-}"; [ -n "$COPIESONLY" ] || unset COPIESONLY
        case "$1" in *"$only"*) ;; *) return;; esac
        rm -rf "$work/source" "$work/v.bundle"; cp -R BroadcomV3D71MTLDriver "$work/source"; cp -R build/BroadcomV3D71MTLDriver.bundle "$work/v.bundle"
        python3 -I - "$work/source" "$2" "$3" <<'P' || { echo "$1: FAILED: there is no such place any more"; missed=1; return; }
import sys
folder, old, new = sys.argv[1:]; paths = [f"{folder}/BroadcomV3D71{name}" for name in ("Together.m", "RenderPass.m", "Texture.m", "Copy.m", "Heap.m", "Blit.m", "Compute.m")]
for old, new in zip(old.split("\n=====\n"), new.split("\n=====\n"), strict=True): # (several places at once)
    found = [path for path in paths if open(path).read().count(old) == 1]
    if len(found) != 1: sys.exit(1)
    text = open(found[0]).read(); open(found[0], "w").write(text.replace(old, new))
P
        xcrun clang -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -w -bundle -framework Foundation -framework Metal -framework IOKit -framework IOSurface \
            -IBroadcomV3D71 -I"$work/source/mesa" -Icompiler -o "$work/v.bundle/Contents/MacOS/BroadcomV3D71MTLDriver" "$work"/source/*.m "$work"/source/*.c
        codesign -f -s - "$work/v.bundle" 2> /dev/null
        export V3DBUNDLE="$work/v.bundle"; rm -f "$work/bad"
        one a 5 0 25 V3DGIVEBACKAT=3 $forced & one b 6 0 25 $owed & one c 7 0 25 V3DGIVEBACKAT=1 V3DEARLY=1 & wait
        [ -e "$work/bad" ] && echo "$1: seen: $(cat "$work"/[abc].txt | sed -n 's/^copies: .* steps, \([0-9]*\) wrong.*/\1/p' | tr '\n' ' ')of 25 groups each" || { echo "$1: FAILED: nobody saw it"; missed=1; }
    }
    plant "a copy that was given back is made of zeros" "&& atomic_load_explicit(&own->_writer, memory_order_relaxed) == kBroadcomV3D71Nobody " ""
    plant "a new memory counts as made" "    _number++;
    _made = UINT64_MAX;" "    _number++;"
    plant "a copy is given back with rows that it owes" "if (_used <= then && !atomic_load(&_owes)) {" "if (_used <= then) {"
    plant "a job's copy is lost when it is given back" "        _dropped = memory ?: _dropped;" ""
    plant "a record keeps the place of a copy that is gone" "before->_memory != nil && before->_number == _sampledNumber" "before->_memory != nil"
    plant "a stencil's copy is not old" "            atomic_fetch_add(&root->_stencils->_changes, 1);" "" "stencil"
    plant "a pass draws over rows that are owed" "    if (BroadcomV3D71AnyOwes()) {
        NSArray<BroadcomV3D71Texture *> *const targets" "    if (NO) {
        NSArray<BroadcomV3D71Texture *> *const targets"
    plant "a blit into rows that are owed" "            [from bringRows];
            [to bringRows];" "            [from bringRows];" "own private"
    plant "what another texture of the heap owes is not brought" "        [root->_heap bringRowsBeside:root->_copy covered:covered];" "" "heap heaparray"
    plant "a heap's texture takes along what it owes" "? laterRows(self) : nil" "? nil : nil" "heap heaparray"
    plant "a texture that nobody wrote is empty, though it is beside another" " && !atomic_load(&own->_beside);" ";" "heap heaparray"
    # The number for what a texture holds
    stored="        atomic_fetch_add(&copy->_stored, 1);" ends="        BroadcomV3D71Job *job = [self jobDrawing:&_pass written:_written];"
    plant "number: a pass that stores the copy too leaves it as it was" "$stored" "        ;"
    plant "number: a pass renews it when it is encoded, and not when it has run" "$stored
=====
$ends" "        ;
=====
$ends for (BroadcomV3D71Texture *one in _written) { atomic_fetch_add(&one.copyForSampling->_stored, 1); }"
    plant "number: there is one while passes wait that draw into the texture" "    _waits = texture;
    [texture waits:YES];" "    ;"
    plant "number: a job leaves its mark behind" "    [self marks:NO];" "    _marked = NO;"
    plant "number: a kernel leaves its mark behind" "        for (BroadcomV3D71Texture *texture in marked) {
            [texture writes:NO];
        }" "" "own private filled array levels"
    plant "number: other programs' writes into a surface do not renew it" "    now.writes = BroadcomV3D71WritesOf(root->_surface);" "    now.writes = (struct BroadcomV3D71Writes){.begun = atomic_load(&gIntoSurfaces) + 1, .ended = 0}; now.writes.ended = now.writes.begun - 1;" "surface shared"
    plant "number: a surface that is open has one" " || (root->_surface != NULL && !BroadcomV3D71IsAtRest(now.writes)) ? 0" " ? 0" "surface"
    plant "number: two textures have the same" "        _given = atomic_fetch_add(&numbers, 1) + 1;" "        (void)numbers; _given++;"
    plant "number: a buffer that lay over the texture leaves it" "    _renewals++; // what the program writes by its address nobody is told" "" "heap heaparray"
    plant "number: there is one below a buffer" "        known = NSIntersectionRange(_buffers[k].bytes, own->bytes).length == 0;" "        known = YES;" "heap heaparray"
    plant "number: what was thrown away has its own still" "    atomic_fetch_add(&_stored, 1); // what comes now is something else" ""
    plant "a level that a pass drew counts for all" "        if (other != l) {
            const struct BroadcomV3D71Written all" "        if (NO) {
            const struct BroadcomV3D71Written all" "levels"
    plant "a kernel that wrote one slice owes none" "[own owesRows:range of:root];
    os_unfair_lock_unlock(&own->_lock);
    const uint64_t began" "copy != nil;
    os_unfair_lock_unlock(&own->_lock);
    const uint64_t began"
    exit $missed
fi
s="${2:-5}" n="${3:-20}"
one plain "$s" 0 "$n" X=1 & one back "$s" "$n" "$n" V3DGIVEBACKAT=3 & one back-forced "$s" $((2 * n)) "$n" V3DGIVEBACKAT=3 $forced & one owed "$s" $((3 * n)) "$n" $owed & wait
one back-owed "$s" $((4 * n)) "$n" V3DGIVEBACKAT=3 $owed & one jobs-all "$s" $((5 * n)) "$n" V3DGIVEBACKAT=2 V3DCACHED=2 $forced $owed & one buffers-early "$s" $((6 * n)) "$n" V3DGIVEBACKAT=1 V3DEARLY=1 V3DINROWS=0 &
one off "$s" $((7 * n)) "$n" V3DROWS=0 V3DSTRAIGHT=0 V3DCOPIED=0 V3DJOINED=0 V3DWAITS=0 & wait
one threads-back "$s" $((8 * n)) "$n" COPIESTHREADS=4 V3DGIVEBACKAT=3 & one threads "$s" $((9 * n)) "$n" COPIESTHREADS=4 V3DGIVEBACKAT=2 $forced & wait
one beside "$s" $((10 * n)) "$n" COPIESBESIDE=1 & one beside-back "$s" $((11 * n)) "$n" COPIESBESIDE=1 V3DGIVEBACKAT=3 $owed & one beside-jobs "$s" $((12 * n)) "$n" COPIESBESIDE=1 V3DGIVEBACKAT=2 $forced & wait
one fails "$s" $((13 * n)) "$n" COPIESFAILS=1 & one moves "$s" $((15 * n)) "$n" V3DSOFTMOVES=1 V3DMOVES=256 & one fails-back "$s" $((14 * n)) "$n" COPIESFAILS=1 V3DGIVEBACKAT=3 $forced $owed & wait
[ ! -e "$work/bad" ] && echo "copies: ok, sixteen ways" || { echo "copies: FAILED"; exit 1; }
