#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# found.sh [<functions, 50> [<seed, 1>]]: a program that is kept is found, and it is the right one (tools/found.m, with the random functions of tools/counts.py). A process makes programs for contents of
#   buffers; the next one has the same contents, but other numbers in all words that do not count, as each process of macOS has them: it makes none, and each that it finds is made once more
#   and compared, word for word (V3DFRESH=1). Several processes at once; a slow disk, for which nobody who draws waits; a folder that takes nothing; and files that are cut, hurt, exchanged, of
#   another GPU, of another rule or of a later version, each with a check sum that is right: none of these is used, and none ends a process. Needs no GPU; needs what tools/build-plugin.sh leaves
#   BEFORE=<bundle>: a plug-in from before, for how many programs its second process makes anew. LIBRARY of V3DBUNDLE=<bundle>
# found.sh planted: the plug-in with a mistake in it, each of which has to be noticed
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"; ulimit -f 4000000
bundle="${V3DBUNDLE:-$root/build/BroadcomV3D71MTLDriver.bundle}"; quick=""; planted=""; [ "${1:-}" != planted ] || { planted=1; shift; }
functions="${1:-50}" seed="${2:-1}" bad=0
work="${WORK:-$(mktemp -d "${TMPDIR:-/tmp}/found.XXXXXX")}"; [ -n "${WORK:-}" ] || trap 'chmod -R u+w "$work"; rm -rf "$work"' EXIT
fail() { echo "found: FAILED: $*"; bad=1; }
if [ ! -f "$work/found" ]; then
    xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -g -fobjc-arc -fmodules -Wall -Wextra -Werror -Wno-objc-protocol-method-implementation -framework Foundation -framework Metal -IBroadcomV3D71 -Icompiler \
        -o "$work/found" tools/found.m
    python3 -I tools/counts.py "$seed" "$functions" > "$work/functions.metal"
    cat >> "$work/functions.metal" <<'M'
// A word that is flags on one way and a number on another, as in SwiftUI's functions
struct Flow { uint way; float number; float4 colour; };
vertex Between vertex_moving(uint id [[vertex_id]])
{
    Between out;
    out.position = float4(id & 1, id >> 1, 0.5, 1); out.colour = out.position; out.place = out.position.xy; out.depth = 0.25 * id;
    return out;
}
fragment float4 fragment_moving(Between in [[stage_in]], constant Flow &k [[buffer(0)]])
{
    float4 x = in.colour;
    if (k.way == 1) { // (loops that ask the word itself: a word by which something is only chosen is no reason to know it)
        for (uint i = 0; i < (as_type<uint>(k.number) & 7); i++) x = x.yzwx * 1.5 + in.place.xyxy;
        return x;
    }
    if (k.way == 2) {
        for (float at = 8.31; at < k.number; at += 0.05) x = x.yzwx * 1.5 + in.place.xyxy;
        return x;
    }
    return float4(saturate(in.place.x - k.number), max(in.place.y, -k.number), in.depth * k.number, 1) + k.colour;
}
M
    xcrun metal -w -mmacosx-version-min=26.0 -o "$work/functions.metallib" "$work/functions.metal"
fi
ask() { # <bundle> <folder> <mode and its words>...: what it says; the setting before it, by env
    local with="$1" folder="$2"; shift 2
    V3DCACHE="$folder" "$work/found" "$with" "$work/functions.metallib" "$functions" "$seed" "$@" 2> "$work/log"
}
last() { tail -1 <<< "$1"; }
anew() { sed -n 's/.* contents, \([0-9]*\) made anew.*/\1/p' <<< "$1"; }
right() { grep -q ", 0 wrong, 0 without a program" <<< "$1"; }

# ---- files that somebody else wrote: <folder> <how>. The check sum is right in all but the first two. Says how many there are
change() {
    /usr/bin/python3 -I - "$1" "$2" <<'P'
import hashlib, os, struct, sys
folder, how = sys.argv[1:]
MAGIC, TAIL = b"V3Dkept\0", 80                  # struct FileHead's, and sizeof(struct Origin)
names = sorted(n for n in os.listdir(folder) if n.endswith(".v3dcu" if how.startswith("list") else ".v3dc"))
def payload(name): return bytearray(open(os.path.join(folder, name), "rb").read()[40:])
def write(name, body):
    stem = name.split(".")[0].encode()
    open(os.path.join(folder, name), "wb").write(MAGIC + hashlib.sha256(stem + bytes(body)).digest() + bytes(body))
all = {n: payload(n) for n in names}
for k, n in enumerate(names):
    body = all[n]
    if how == "cut":
        open(os.path.join(folder, n), "r+b").truncate(40 + len(body) * (k % 7) // 7)
    elif how == "bits":
        with open(os.path.join(folder, n), "r+b") as f:
            at = 40 + k * 7919 % len(body); f.seek(at); old = f.read(1); f.seek(at); f.write(bytes([old[0] ^ 1 << k % 8]))
    elif how == "later":                        # a version of the interface that is still to come: head.version and pipeline.version
        version, = struct.unpack_from("<I", body, 4); struct.pack_into("<I", body, 4, version + 1); struct.pack_into("<I", body, 16, version + 1); write(n, body)
    elif how == "longer":                       # and one whose structure is longer than ours
        size, = struct.unpack_from("<I", body, 12); struct.pack_into("<I", body, 12, size + 8); write(n, body)
    elif how == "chip":
        struct.pack_into("<I", body, len(body) - TAIL + 8, 6); write(n, body)
    elif how == "rule":
        struct.pack_into("<I", body, len(body) - TAIL + 4, 2); write(n, body)
    elif how == "making":
        body[len(body) - TAIL + 16] ^= 1; write(n, body)
    elif how == "exchanged":                    # another program, sound in itself, under this name
        write(n, all[names[(k + 1) % len(names)]])
    elif how == "contents":                     # made for other contents, by its own words
        length, = struct.unpack_from("<I", body, len(body) - TAIL + 12)
        at = len(body) - TAIL - length
        for w in range(0, length, 4):
            word, = struct.unpack_from("<I", body, at + w)
            if word: struct.pack_into("<I", body, at + w, word ^ 2); break
        else: struct.pack_into("<I", body, at, 1)
        write(n, body)
    elif how == "list-long":
        struct.pack_into("<I", body, 4, 4096); write(n, body)
    elif how == "list-empty":
        write(n, struct.pack("<4I", struct.unpack_from("<I", body, 0)[0], 0, struct.unpack_from("<I", body, 8)[0], 0))
    elif how == "list-other":                   # kinds that no program has
        for at in range(16, len(body), struct.unpack_from("<I", body, 8)[0]): body[at] ^= 0x55
        write(n, body)
    elif how == "list-later":                   # of a version that says more of each kind
        count, each = struct.unpack_from("<2I", body, 4)
        write(n, struct.pack("<4I", struct.unpack_from("<I", body, 0)[0], count, each + 32, 0) + b"".join(bytes(body[16 + k * each:16 + (k + 1) * each]) + b"\1" * 32 for k in range(count)))
print(len(names))
P
}
kinds() { # <folder>: how many kinds its lists have
    /usr/bin/python3 -I -c 'import os, struct, sys; print(sum(struct.unpack_from("<I", open(os.path.join(sys.argv[1], n), "rb").read(), 44)[0] for n in os.listdir(sys.argv[1]) if n.endswith(".v3dcu")))' "$1"
}
# (a plug-in opens no numbers as long as kOpensNumbers is NO in its source: then each has a program of its own, and an open one that is there from before is not used)
opens="$(grep -c '^static const BOOL kOpensNumbers = YES;' BroadcomV3D71MTLDriver/BroadcomV3D71Compiler.m || true)"
numbers() { # one word of the contents is another number each time
    local said way count
    rm -rf "$work/numbers"; mkdir "$work/numbers"
    if [ "$opens" = 0 ]; then
        said="$(V3DKNOWNNOW=1 V3DFRESH=1 ask "$bundle" "$work/numbers" moves 0 0:40 || true)"; right "$said" && [ "$(anew "$said")" = 40 ] || fail "40 numbers, and none is opened: $(last "$said")"
        said="$(V3DKNOWNNOW=1 V3DFRESH=1 ask "$bundle" "$work/numbers" moves 0 0:60 || true)"; count="$(grep -c 'found programs are those that are made' "$work/log" || true)"
        right "$said" && [ "$(anew "$said")" = 20 ] && [ "$count" = 40 ] || fail "these and 20 more in the next process: $(last "$said"), $count compared $(grep WRONG "$work/log" | head -1)"
        [ -n "$planted" ] || echo "found: each of 60 numbers has a program of its own, as numbers are not opened"; return
    fi
    said="$(V3DKNOWNNOW=1 V3DFRESH=1 ask "$bundle" "$work/numbers" moves 0 0:40 || true)"; count="$(grep -c 'found programs are those that are made' "$work/log" || true)"
    right "$said" && [ "$(anew "$said")" = 2 ] && [ "$count" = 38 ] || { fail "40 numbers one after the other: $(last "$said"), $count compared $(grep WRONG "$work/log" | head -1)"; return; }
    said="$(V3DKNOWNNOW=1 V3DFRESH=1 ask "$bundle" "$work/numbers" moves 0 100:60 || true)"; count="$(grep -c 'found programs are those that are made' "$work/log" || true)"
    right "$said" && [ "$(anew "$said")" = 0 ] && [ "$count" = 60 ] || fail "60 other numbers in the next process: $(last "$said"), $count compared $(grep WRONG "$work/log" | head -1)"
    said="$(V3DKNOWNNOW=1 V3DFRESH=1 ask "$bundle" "$work/numbers" moves 3 0:12 || true)"
    right "$said" && [ "$(anew "$said")" = 12 ] || fail "numbers for which the GPU's instructions have shorter ways get programs of their own: $(last "$said") $(grep WRONG "$work/log" | head -1)"
    for way in 1 2; do # the word decides something: a program for each
        said="$(V3DKNOWNNOW=1 V3DFRESH=1 ask "$bundle" "$work/numbers" moves $way 0:20 || true)"
        right "$said" && [ "$(anew "$said")" = 20 ] || fail "a word that decides something, way $way: $(last "$said") $(grep WRONG "$work/log" | head -1)"
        said="$(V3DKNOWNNOW=1 V3DFRESH=1 ask "$bundle" "$work/numbers" moves $way 0:20 || true)"
        right "$said" && [ "$(anew "$said")" = 0 ] || fail "a word that decides something, way $way, in the next process: $(last "$said") $(grep WRONG "$work/log" | head -1)"
    done
    [ -n "$planted" ] || echo "found: a number that moves: 2 of 40 programs are made, none of 60 in the next process, and each is the one that is made for its number; where the word decides something each has its own"
}

check_all() { # of $bundle; what is not as it has to be is said by fail()
    local said many count how i
    rm -rf "$work/kept"; mkdir "$work/kept"
    said="$(ask "$bundle" "$work/kept" make "$work/lines" || true)"; many="$(anew "$said")"
    right "$said" && [ "${many:-0}" -gt $((functions * 5)) ] || { fail "a process that makes programs: $said $(tail -1 "$work/log")"; return; }
    [ -n "$planted" ] || echo "found: $(sed 's/^found: //; s/ made anew.*//' <<< "$(last "$said")") programs are made for them, $(du -sk "$work/kept" | cut -f1) KB"
    [ "$(find "$work/kept" -name '*.v3dc' | wc -l | tr -d ' ')" = "$many" ] || fail "not each program has a file of its own"
    said="$(V3DFRESH=1 ask "$bundle" "" alone "$work/lines" || true)"
    right "$said" && [ "$(grep -c 'found programs are those that are made' "$work/log")" -gt 0 ] && [ -n "$planted" ] || right "$said" || fail "with a pipeline of its own for each contents: $said $(grep WRONG "$work/log" | head -1)"
    for i in 7 8; do
        said="$(V3DFRESH=1 ask "$bundle" "$work/kept" find "$work/lines" "$i" || true)"; count="$(grep -c 'found programs are those that are made' "$work/log" || true)"
        if right "$said" && [ "$(anew "$said")" = 0 ] && [ "$count" -ge "$many" ]; then [ -n "$planted" ] || echo "found: a process with other numbers in the words that do not count makes none, and the $count that it finds are those that are made"
        else fail "with other numbers in the words that do not count: $(last "$said"), $count compared $(grep WRONG "$work/log" | head -1)"; fi
    done
    [ "$(find "$work/kept" -name '*.v3dc' | wc -l | tr -d ' ')" = "$many" ] || fail "the second process has written programs of its own"
    # another kind of the GPU that gets the same programs
    said="$(V3DPATCH=7 ask "$bundle" "$work/kept" find "$work/lines" 9 || true)"; right "$said" && [ "$(anew "$said")" = 0 ] || fail "a V3D 7.1.7 does not find them: $(last "$said")"
    rm -rf "$work/other"; cp -R "$work/kept" "$work/other"
    said="$(V3DPATCH=6 ask "$bundle" "$work/other" find "$work/lines" 9 || true)"; [ "$(anew "$said")" = "$many" ] || fail "a V3D 7.1.6 takes programs of a 7.1.10: $(last "$said")"
    # files of others
    for how in cut bits later longer chip rule making exchanged contents list-long list-empty list-other list-later; do
        rm -rf "$work/hurt"; cp -R "$work/kept" "$work/hurt"; find "$work/hurt" -name '*.v3dcf' -delete; count="$(change "$work/hurt" "$how")"
        said="$(V3DFRESH=1 ask "$bundle" "$work/hurt" find "$work/lines" 3 || true)"
        # (without its list no program is found; but the first one of each kind that is made again puts that into the list, and then all others of it are found)
        case "$how" in list-*) count="$(kinds "$work/kept")"; [ "$count" -lt "$many" ] || fail "each program is a kind of its own";; esac
        right "$said" && [ "$(anew "$said")" = "$count" ] || fail "files that are of others, $how: $(last "$said"), not $count $(grep WRONG "$work/log" | head -1)"
        said="$(ask "$bundle" "$work/hurt" find "$work/lines" 4 || true)"; right "$said" && [ "$(anew "$said")" = 0 ] || fail "after files of others, $how, the next process does not find what this one made: $(last "$said")"
    done
    [ -n "$planted" ] || echo "found: files that are cut, hurt, exchanged, of another GPU, making, rule or content, or of a later version are not used: their programs are made anew, and found by the next process"
}

several() { # processes at once in one folder, each with a part of the contents
    local said i count many; many="$(find "$work/kept" -name '*.v3dc' | wc -l | tr -d ' ')"
    rm -rf "$work/shared"; mkdir "$work/shared"
    for i in 0 1 2 3 4 5; do PART="$i/6" V3DCACHE="$work/shared" "$work/found" "$bundle" "$work/functions.metallib" "$functions" "$seed" find "$work/lines" "1$i" > "$work/part$i" 2> /dev/null & done; wait
    for i in 0 1 2 3 4 5; do right "$(cat "$work/part$i")" || fail "one of six processes at once: $(tail -1 "$work/part$i")"; done
    said="$(ask "$bundle" "$work/shared" find "$work/lines" 20 || true)"; count="$(anew "$said")"; right "$said" || fail "after six at once: $(last "$said")"
    said="$(ask "$bundle" "$work/shared" find "$work/lines" 21 || true)"
    right "$said" && [ "$(anew "$said")" = 0 ] && [ "$count" -le $((many / 10)) ] && echo "found: six processes at once in one folder: the next one makes $count of $many programs anew, the one after it none" \
        || fail "six processes at once: the next one makes $count of $many anew, the one after it: $(last "$said")"
}
slow() { # a disk that takes 0.2 s for each new file: whoever draws does not wait for it
    local said took plain
    cat > "$work/slow.c" <<'C'
#include <fcntl.h>
#include <stdarg.h>
#include <string.h>
#include <unistd.h>
static int slow(const char *path, int flags, ...)
{
	va_list list;
	va_start(list, flags);
	const int mode = (flags & O_CREAT) != 0 ? va_arg(list, int) : 0;
	va_end(list);
	if ((flags & O_CREAT) != 0 && strstr(path, ".new") != NULL) usleep(200000);
	return open(path, flags, mode);
}
__attribute__((used, section("__DATA,__interpose"))) static const struct { const void *new, *old; } all[] = { { (const void *)slow, (const void *)open } };
C
    xcrun clang -arch arm64 -dynamiclib -o "$work/slow.dylib" "$work/slow.c"
    # (the last line comes before the process waits for the disk, as a tool does: TIMES says how long the drawing itself took)
    for how in "" "$work/slow.dylib"; do
        rm -rf "$work/late"; mkdir "$work/late"
        said="$(V3DCACHE="$work/late" PART=0/20 DYLD_INSERT_LIBRARIES="$how" TIMES=1 "$work/found" "$bundle" "$work/functions.metallib" "$functions" "$seed" find "$work/lines" 5 2> /dev/null | tail -2 || true)"
        took="$(sed -n 's/^found: \([0-9]*\) ms$/\1/p' <<< "$said")"; right "$said" || fail "with a slow disk: $said"
        [ -n "$how" ] || plain="$took"
    done
    count="$(anew "$said")"
    if [ "$count" -ge 10 ] && [ "$took" -lt $((plain + count * 200 / 4)) ]; then echo "found: $count programs with a disk that takes 200 ms for each: $took ms until all are there, $plain with a fast one"
    else fail "$count programs with a disk that takes 200 ms for each take $took ms, $plain with a fast one"; fi
}
nowhere() {
    local said; rm -rf "$work/closed"; mkdir "$work/closed"; chmod 500 "$work/closed"
    said="$(ask "$bundle" "$work/closed" find "$work/lines" 6 || true)"; chmod 700 "$work/closed"
    right "$said" && [ -z "$(ls "$work/closed")" ] && echo "found: with a folder that takes nothing all programs are there, and nothing is left" || fail "with a folder that takes nothing: $(last "$said")"
}

if [ -n "$planted" ]; then
    sdk="$(xcrun --sdk macosx --show-sdk-path)"; source=BroadcomV3D71MTLDriver/BroadcomV3D71Compiler.m; notes="$work/notes"; mkdir "$work/objects"
    flags=(-isysroot "$sdk" -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -w -I"$root/BroadcomV3D71" -I"$root/BroadcomV3D71MTLDriver" -I"$root/BroadcomV3D71MTLDriver/mesa" -I"$root/compiler")
    for f in BroadcomV3D71MTLDriver/*.[mc]; do [ "$f" = "$source" ] || printf '%s\0' "$f"; done | xargs -0 -P 6 -I{} sh -c 'f="$1"; shift; o="$0/$(basename "$f").o"; exec xcrun clang "$@" -c "$f" -o "$o"' "$work/objects" {} "${flags[@]}"
    good="$bundle"
    mistakes=("nothing|s/^\$//"
              "a word that counts is left out of names|s/if (\\*bit < 32 \\* V3DC_USED_WORDS \\&\\& (of->words\\[\\*bit \\/ 32\\] \\& 1u << \\*bit % 32) == 0)/if (at == 0 || (of->words[*bit \\/ 32] \\& 1u << *bit % 32) == 0)/"
              "every word goes into names|s/if (\\*bit < 32 \\* V3DC_USED_WORDS \\&\\& (of->words\\[\\*bit \\/ 32\\] \\& 1u << \\*bit % 32) == 0)/if (0)/"
              "the words of the other function|s/known\\[i\\]\\.fragment ? \\&used->fragment : \\&used->vertex/known[i].fragment ? \\&used->vertex : \\&used->fragment/"
              "what a program was made from is not looked at|s/isWanted(bytes, wanted, contents) ? programsOf(bytes) : NULL/programsOf(bytes)/"
              "a later version is taken|s/head.version < kReadsFrom || head.version > V3DC_VERSION || head.pipelineBytes > sizeof(struct v3dc_pipeline)/head.pipelineBytes > sizeof(struct v3dc_pipeline)/"
              "no list is written|s/if (!\\[all isEqual:there\\])/if (NO)/"
              "the kind of the GPU is in no name|s/const uint32_t numbers\\[\\] = {v3dc_chip(options->gpu_patch), options->allowed, options->render_targets/const uint32_t numbers[] = {0, options->allowed, options->render_targets/; s/\\.chip = v3dc_chip(gpuPatch)/.chip = 0/"
              "a program that leaves a number open is kept though it is another one|s/const BOOL same = put != NULL \\&\\& was != NULL \\&\\& \\[keep(put) isEqual:keep(was)\\];/const BOOL same = put != NULL;/"
              "a number that moves is not put in|s/ || !putIn(programs, wanted->known, wanted->count)))/))/"
              "a number that moves stays in the name|s/word = v3dc_moves(word) ? kOpenWord : word;/;/"
              "nobody sees that a number moves|s/moved = numbers \\&\\& others != 0;/moved = NO;/"
              "lists are only read once|s/findWanted(\\&wanted, kindsOf(kinds, YES), known, inFiles/findWanted(\\&wanted, kindsOf(kinds, NO), known, inFiles/")
    for m in "${mistakes[@]}"; do
        what="${m%%|*}"; [ "$opens" != 0 ] || [[ "$what" != *"number"* ]] || { echo "not asked, as numbers are not opened: $what"; continue; }
        sed "${m#*|}" "$source" > "$work/objects/Compiler.m"
        [ "$what" = nothing ] || ! cmp -s "$source" "$work/objects/Compiler.m" || { fail "the mistake is not in it: $what"; continue; }
        rm -rf "$work/wrong.bundle"; cp -R "$good" "$work/wrong.bundle"
        xcrun clang "${flags[@]}" -bundle -framework Foundation -framework Metal -framework IOKit -framework IOSurface -o "$work/wrong.bundle/Contents/MacOS/BroadcomV3D71MTLDriver" "$work"/objects/*.o "$work/objects/Compiler.m" \
            2> "$notes" || { fail "does not compile: $what: $(grep error "$notes" | head -1)"; continue; }
        codesign --force --sign - "$work/wrong.bundle" 2> /dev/null
        bundle="$work/wrong.bundle"; before=$bad; bad=0; { check_all; several; numbers; } > "$notes" 2>&1 || true; noticed=$bad; bad=$before
        noticed="$(grep -c 'found: FAILED' "$notes" || true)"
        if [ "$what" = nothing ]; then [ "$noticed" = 0 ] && echo "found: right without a mistake" || fail "without a mistake: $(grep -m 1 FAILED "$notes")"
        elif [ "$noticed" != 0 ]; then echo "noticed: $what: $(grep -m 1 FAILED "$notes" | cut -c16-190)"; else fail "not noticed: $what"; fi
    done
    [ $bad = 0 ] && echo "found: all $((${#mistakes[@]} - 1)) mistakes are noticed"; exit $bad
fi

check_all; several; slow; nowhere; numbers
if [ -n "${BEFORE:-}" ]; then
    rm -rf "$work/old"; mkdir "$work/old"; said="$(ask "$BEFORE" "$work/old" make "$work/old-lines" || true)"
    cut -d' ' -f1-3 "$work/lines" | cmp -s - <(cut -d' ' -f1-3 "$work/old-lines") && echo "found: the same programs as with the plug-in from before" || echo "found: the plug-in from before makes other programs, or has another interface"
    echo "found: before: the first process: $(last "$said"); the second, with other leftovers: $(last "$(ask "$BEFORE" "$work/old" find "$work/old-lines" 7 || true)")"
fi
[ $bad = 0 ] && echo "found: ok" || echo "found: FAILED"; exit $bad
