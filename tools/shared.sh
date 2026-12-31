#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# shared.sh: the folder of programs that root has compiled (struct Shared in BroadcomV3D71Compiler.m): what a process of root's compiles another user's finds; and what somebody else could have
# written is not taken. The user who runs this stands in for root (V3DSHARED=<folder>:<user's number>). Needs no GPU: tools/given.m asks for pipelines and kernels of tools/scenes.metal
# shared.sh planted: the plug-in with a mistake in it, each of which has to be noticed
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"; ulimit -f 4000000
work="$(mktemp -d "${TMPDIR:-/tmp}/shared.XXXXXX")"; trap 'chmod -R u+w "$work"; rm -rf "$work"' EXIT; me="$(id -u)" tool=build/given
try() ( # <plug-in> <folder to work in>: a line for each case; exit 1 if one is wrong
    plugin="$1" t="$2" bad=0; mkdir -p "$t"; umask 022
    # ask <own folder> [<variable>=<value>...]: "loaded" if the process needed the compiler
    ask() { local own="$1"; shift; mkdir -p "$t/$own"; env -u V3DASKED V3DKEYED=1 V3DCACHE="$t/$own" V3DSHARED="$t/library/ours:$me" "$@" "$tool" "$plugin" ask build/scenes.metallib > "$t/said" 2>&1 || true
        if grep -q "of 14, the compiler was not loaded" "$t/said"; then echo not; elif grep -q "of 14, the compiler was loaded" "$t/said"; then echo loaded; else echo "FAILED: $(tail -1 "$t/said")"; fi; }
    is() { if [ "$1" = "$2" ]; then echo "shared: $3"; else echo "shared: FAILED: $3: $1, not $2"; bad=1; fi; }
    files() { find "$1" -type f -name '*.v3dc*' 2>/dev/null | wc -l | tr -d ' '; }
    again() { rm -rf "$t"/new "$t/library"; mkdir "$t/library"; cp -Rp "$t/filled" "$t/library/ours"; }
    mkdir "$t/library"
    is "$(umask 077; ask root)" loaded "root's process compiles"
    is "$(stat -f %Lp "$t/library/ours") $(find "$t/library/ours" -type f ! -perm 644 | wc -l | tr -d ' ')" "755 0" "the folder and its files are for all to read and for root to write, whatever root's umask is"
    is "$(files "$t/library/ours")" "$(files "$t/root")" "and has what root's own folder has"
    is "$(find "$t/root" -type f -perm +077 | wc -l | tr -d ' ')" 0 "which stays root's alone"
    is "$(ask new)" not "a new user compiles nothing"
    is "$(files "$t/new")" 0 "and writes nothing"
    cp -Rp "$t/library/ours" "$t/filled"
    rm -rf "$t/library/ours"; is "$(ask root) $(files "$t/library/ours")" "not $(files "$t/filled")" "what root had before there was the folder goes there, too"
    again; is "$(ask new V3DASWINDOWSERVER=1)" loaded "WindowServer does without"
    again; rm -rf "$t/library/ours"; is "$(ask new V3DASWINDOWSERVER=1) $(files "$t/library/ours")" "loaded 0" "and writes nothing there"
    again; is "$(ask new V3DSHARED="$t/library/ours:$((me + 1))")" loaded "a folder of another user's is not taken"
    again; rm -rf "$t/library/ours"; is "$(ask new V3DSHARED="$t/library/ours:$((me + 1))") $([ -e "$t/library/ours" ] && echo there)" "loaded " "who is not root writes nothing, and makes no folder"
    for mode in 775 757; do again; chmod $mode "$t/library/ours"; is "$(ask new)" loaded "a folder that others may write ($mode) is not taken"; done
    for mode in 664 646; do again; chmod $mode "$t"/library/ours/*; is "$(ask new)" loaded "files that others may write ($mode) are not taken"; done
    for mode in 775 1777; do again; chmod $mode "$t/library"; is "$(ask new)" loaded "nor any where others may put another folder in its place ($mode)"; chmod 755 "$t/library"; done
    again; mv "$t/library/ours" "$t/library/theirs"; ln -s theirs "$t/library/ours"; is "$(ask new)" loaded "a link is no such folder"
    again; mkdir "$t/library/theirs"; for f in "$t"/library/ours/*; do mv "$f" "$t/library/theirs/"; ln -s "../theirs/${f##*/}" "$f"; done; is "$(ask new)" loaded "nor are links such files"
    again; for f in "$t"/library/ours/*; do printf '\377' | dd of="$f" bs=1 seek=100 conv=notrunc 2>/dev/null; done; is "$(ask new)" loaded "damaged files are not taken"
    again; for f in "$t"/library/ours/*; do printf '\377' | dd of="$f" bs=1 seek=100 conv=notrunc 2>/dev/null; done; is "$(ask root) $(ask new)" "not not" "but root puts its own good ones there again"
    again; chmod 646 "$t"/library/ours/*; is "$(ask root) $(ask new)" "not not" "and in the place of those that others may write"
    again; rm "$t"/library/ours/*.v3dcu; is "$(ask new)" loaded "(without the list of contents some are compiled)"
    rm -rf "$t/library/ours" "$t/new" "$t/root2"; is "$(ask root2) $(files "$t/library/ours")" "loaded $(files "$t/filled")" "another process of root's begins the folder anew"
    is "$(cd "$t/library/ours" && cat ./*.v3dcu | shasum)" "$(cd "$t/filled" && cat ./*.v3dcu | shasum)" "with the same list of contents"
    exit $bad
)
if [ "${1:-}" != planted ]; then
    try "$root/build/BroadcomV3D71MTLDriver.bundle" "$work/t" && echo "shared: all through" || { echo "shared: FAILED"; exit 1; }; exit 0
fi
source=BroadcomV3D71MTLDriver/BroadcomV3D71Compiler.m; mkdir "$work/objects"
lipo -thin arm64 -output "$work/given" build/given; codesign -f -s - "$work/given" 2> /dev/null; tool="$work/given" # (the plug-ins below are for arm64 alone)
flags=(-isysroot "$(xcrun --sdk macosx --show-sdk-path)" -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -w -I"$root/BroadcomV3D71" -I"$root/BroadcomV3D71MTLDriver/mesa" -I"$root/compiler" -I"$root/BroadcomV3D71MTLDriver")
for f in BroadcomV3D71MTLDriver/*.[mc]; do [ "$f" = "$source" ] || printf '%s\0' "$f"; done | xargs -0 -P 4 -I{} sh -c 'f="$1"; shift; exec xcrun clang "$@" -c "$f" -o "$0/$(basename "$f").o"' "$work/objects" {} "${flags[@]}"
mistakes=("who owns a file is not looked at|s/return is->st_uid == owner \&\& /return /" "who may write a file is not looked at|s/ \&\& (is->st_mode \& (S_IWGRP | S_IWOTH)) == 0;/;/"
          "links are followed to files|s/ | (owner != NULL ? O_NOFOLLOW : 0)//" "a link is taken for the folder|s/lstat(place.folder.fileSystemRepresentation, \&is)/stat(place.folder.fileSystemRepresentation, \&is)/"
          "where the folder lies is not looked at|s/ \&\& onlyFor(\&above, place.owner)//" "the files are not looked at at all|s/where == kShared ? \&root : NULL/NULL/"
          "WindowServer takes them|s/if (BroadcomV3D71IsWindowServer()) {/if (0) {/" "whoever it is writes there|s/if (geteuid() != place.owner || !liesWell(place) || /if (/"
          "the umask counts for files|s/if (mode != 0600 \&\& fchmod(to, mode) != 0)/if (0)/" "the umask counts for the folder|s/^            fchmod(made, 0755);//" "what is damaged there stays|s/if (readFile(\[sharedPlace().folder stringByAppendingPathComponent:file\], name, NO, \&root) == nil) {/if (access([sharedPlace().folder stringByAppendingPathComponent:file].fileSystemRepresentation, F_OK) != 0) {/"
          "what root had before stays with root|s/ \&\& geteuid() == root) {/ \&\& 0) {/" "the list of contents is not read there|s/joinedKinds(readFrom(kOwn, name, \"u\"), readFrom(kShared, name, \"u\"))/readFrom(kOwn, name, \"u\")/")
one() { # <number>; none: the plug-in built in the same way without a mistake, which has to be right, or nothing that is noticed means anything
    local m w="$work/$1" code=0; if [ "$1" = none ]; then m="nothing|s/^//"; else m="${mistakes[$1]}"; fi; mkdir "$w"; sed "${m#*|}" "$source" > "$w/${source##*/}"
    [ "$1" = none ] || ! cmp -s "$source" "$w/${source##*/}" || { echo "shared: FAILED: the mistake is not in it: ${m%%|*}"; return; }
    cp -R build/BroadcomV3D71MTLDriver.bundle "$w/v.bundle"
    xcrun clang "${flags[@]}" -bundle -framework Foundation -framework Metal -framework IOKit -framework IOSurface -o "$w/v.bundle/Contents/MacOS/BroadcomV3D71MTLDriver" "$w/${source##*/}" "$work"/objects/*.o 2> "$w/notes" \
        || { echo "shared: FAILED: does not compile: ${m%%|*}: $(grep -m 1 error "$w/notes")"; return; }
    codesign -f -s - "$w/v.bundle" 2> /dev/null; try "$w/v.bundle" "$w/t" > "$w/said" 2>&1 || code=$?
    if [ "$1" = none ]; then [ $code = 0 ] && echo "the plug-in built in this way is right" || echo "shared: FAILED: built in this way it is wrong without a mistake: $(grep -m 1 "FAILED: " "$w/said")"
    elif [ $code = 0 ]; then echo "shared: FAILED: not noticed: ${m%%|*}"; else echo "noticed: ${m%%|*}: $(grep -m 1 "FAILED: " "$w/said" | sed 's/^shared: FAILED: //' | cut -c1-140)"; fi
}
{ one none; for ((i = 0; i < ${#mistakes[@]}; i += 4)); do for ((k = i; k < i + 4 && k < ${#mistakes[@]}; k++)); do one $k & done; wait; done; } | tee "$work/all"
! grep -q FAILED "$work/all" && echo "shared: all ${#mistakes[@]} mistakes are noticed"
