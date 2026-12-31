#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# counts.sh [<functions, 60> [<rounds, 10> [<seed, 1>]]]: programs that are made for the contents of buffers are kept and found by the words that count, as the compiler says them (v3dc_used). Do the others
#   not count? Random functions (tools/counts.py), each with contents at random; and in another process, that has seen nothing of these, with other numbers in every word that does not count: the same programs,
#   word for word, or it is wrong (tools/counts.c). Nothing runs on a GPU. LIBRARY=<another compiler library>
#   And numbers that move (v3dc_options.fragment_moves): where a program that is made without a number is, with it, the one that is made for it, it has to be that for all other numbers
# counts.sh planted        the compiler with a mistake in it: a word that counts is forgotten. With the contents walked once, as it was, each is noticed; walked twice (once_more() in compiler/known.c) each is
#   harmless, as the program is made of nothing but the words that are told. And mistakes in that second walk, too. Needs what tools/compiler.sh leaves for build/airc, Homebrew's LLVM with it
# counts.sh moves [<functions> [<rounds> [<seed>]]]    all of it, and numbers that move even while the plug-in opens none
# counts.sh asked <rounds> <folder>...    the same with what processes asked for (*.v3dca, tools/given.sh collect): macOS's functions, with numbers that others of these files have there, and with any
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"; ulimit -f 4000000
work="$(mktemp -d "${TMPDIR:-/tmp}/counts.XXXXXX")"; trap 'rm -rf "$work"' EXIT; bad=0
library="${LIBRARY:-$root/build/BroadcomV3D71MTLDriver.bundle/Contents/Frameworks/libBroadcomV3D71Compiler.dylib}" # (the signed one: macOS ends every program that loads the one of build/compiler)
fail() { echo "counts: FAILED: $*"; bad=1; }
xcrun clang -O1 -g -Wall -Wextra -Werror -Icompiler -o "$work/counts" tools/counts.c

# both <library> <seed> <rounds> <list of functions, with a 0 after each>: 0 if all is as it has to be
both() {
    local one="$1" seed="$2" rounds="$3" list="$4" k others
    xargs -0 -n 100000 "$work/counts" "$one" make "$seed" "$rounds" < "$list" > "$work/made.txt" 2> "$work/made.log" || { echo "it does not get through: $(tail -1 "$work/made.txt" | cut -c1-200) $(tail -1 "$work/made.log")"; return 1; }
    for k in 1 2; do # two other fillings
        xargs -0 -n 100000 "$work/counts" "$one" fill "$seed" "$rounds" "$work/made.txt" "$k" < "$list" > "$work/filled.txt" 2> "$work/filled.log" \
            || { echo "it does not get through with other numbers: $(tail -1 "$work/filled.txt" | cut -c1-200) $(tail -1 "$work/filled.log")"; return 1; }
        cmp -s <(cut -d' ' -f1-3 "$work/made.txt") <(cut -d' ' -f1-3 "$work/filled.txt") \
            || { echo "$(diff <(cut -d' ' -f1-3 "$work/made.txt") <(cut -d' ' -f1-3 "$work/filled.txt") | grep -c '^<') of $(wc -l < "$work/made.txt" | tr -d ' ') programs are others with other numbers in what does not count"; return 1; }
        others="$(diff "$work/made.txt" "$work/filled.txt" | grep -c '^<' || true)"
        [ "$others" = 0 ] || echo "($others of $(wc -l < "$work/made.txt" | tr -d ' ') are the same programs, told by other words)"
    done
    tail -1 "$work/filled.log"
}
# moves <library> <seed> <rounds> <numbers for each> <list> <how many have to stay open at least, of a hundred>
# (nobody opens numbers as long as kOpensNumbers is NO in BroadcomV3D71Compiler.m: then this is only asked with counts.sh moves)
opens="$(grep -c '^static const BOOL kOpensNumbers = YES;' BroadcomV3D71MTLDriver/BroadcomV3D71Compiler.m || true)"; [ "${1:-}" != moves ] || { opens=1; shift; }
moves() {
    local all stay
    [ "$opens" != 0 ] || { echo "numbers that move: not asked, as nobody opens them"; return 0; }
    xargs -0 -n 100000 "${counts:-$work/counts}" "$1" moves "$2" "$3" "$4" < "$5" > "$work/moves.txt" 2> "$work/moves.log" || { echo "$(tail -1 "$work/moves.txt" | cut -c1-250) $(tail -1 "$work/moves.log" | cut -c1-250)"; return 1; }
    read -r all stay <<< "$(sed -n 's/^counts: \([0-9]*\) times .* functions: \([0-9]*\) times .*/\1 \2/p' "$work/moves.txt")"
    [ "${stay:-0}" -gt 0 ] && [ $((stay * 100)) -ge $((all * $6)) ] || { echo "only ${stay:-0} of ${all:-0} numbers stay open"; return 1; }
    sed 's/^counts: //' "$work/moves.txt"
}
# gives_up <library>: which pixels a function gives up hangs on a number that is left open: v3dc_pipeline.fragment_still must not say that nothing that moves does. (Whoever draws leaves out the others then)
gives_up() {
    mkdir -p "$work/edge"
    [ -f "$work/edge/fragment_edge.bc" ] || { cat > "$work/edge.metal" <<'M'
#include <metal_stdlib>
using namespace metal;
struct Edge { uint way; float number; };
struct Between { float4 position [[position]]; float4 colour; float2 place; };
vertex Between vertex_edge(uint id [[vertex_id]])
{
    Between out;
    out.position = float4(id & 1, id >> 1, 0.5, 1); out.colour = out.position; out.place = out.position.xy;
    return out;
}
fragment float4 fragment_edge(Between in [[stage_in]], constant Edge &k [[buffer(0)]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]])
{
    if (k.way == 1) { // (the word decides a way too, or it would not be among the contents)
        float4 x = in.colour;
        for (uint i = 0; i < (as_type<uint>(k.number) & 7); i++) x = x.yzwx + t.sample(s, x.xy);
        return x;
    }
    if (t.sample(s, in.place).x < k.number) discard_fragment();
    return in.colour;
}
fragment float4 fragment_coloured(Between in [[stage_in]], constant Edge &k [[buffer(0)]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]])
{
    if (k.way == 1) { // (the word decides a way too, or it would not be among the contents)
        float4 x = in.colour;
        for (uint i = 0; i < (as_type<uint>(k.number) & 7); i++) x = x.yzwx + t.sample(s, x.xy);
        return x;
    }
    if (t.sample(s, in.place).x < 0.3) discard_fragment();
    return in.colour * k.number;
}
M
        xcrun metal -w -mmacosx-version-min=26.0 -o "$work/edge.metallib" "$work/edge.metal" && python3 -I tools/metallib.py "$work/edge.metallib" "$work/edge" > /dev/null; }
    local said; said="$("$work/counts" "$1" still "$work/edge/vertex_edge.bc+$work/edge/fragment_edge.bc" "$work/edge/vertex_edge.bc+$work/edge/fragment_coloured.bc" 2>&1 | tr '\n' ',')"
    # the program for the number says it of both; the one that leaves it open of the second alone, which is the same program then
    [ "$said" = "1 0 0,1 1 1," ] || { echo "$said"; return 1; }
}
# whichever <library>: two functions that are alike but for the sampler written in them. What each gets must not go by which of them a process has made first
whichever() {
    mkdir -p "$work/two"
    [ -f "$work/two/fragment_nearest.bc" ] || { { sed 's/^    //' <<'M'
    #include <metal_stdlib>
    using namespace metal;
    struct Kind { uint way; };
    struct Between { float4 position [[position]]; float4 colour; float2 place; };
    vertex Between vertex_two(uint id [[vertex_id]])
    {
        Between out;
        out.position = float4(id & 1, id >> 1, 0.5, 1); out.colour = out.position; out.place = out.position.xy;
        return out;
    }
M
            for how in linear nearest; do echo "fragment float4 fragment_$how(Between in [[stage_in]], constant Kind &k [[buffer(0)]], texture2d<float> t [[texture(0)]])
{
    constexpr sampler s(filter::$how);
    float4 x = in.colour;
    for (uint i = 0; i < (k.way & 7); i++) x = x.yzwx * 1.5;
    return x * t.sample(s, in.place);
}"; done; } > "$work/two.metal"
        xcrun metal -w -mmacosx-version-min=26.0 -o "$work/two.metallib" "$work/two.metal" && python3 -I tools/metallib.py "$work/two.metallib" "$work/two" > /dev/null; }
    local one="$work/two/vertex_two.bc+$work/two/fragment_linear.bc" other="$work/two/vertex_two.bc+$work/two/fragment_nearest.bc" first second
    first="$("$work/counts" "$1" make 1 1 "$one" "$other" | cut -d' ' -f3 | tr '\n' ' ')"; second="$("$work/counts" "$1" make 1 1 "$other" "$one" | cut -d' ' -f3 | tail -r | tr '\n' ' ')"
    [ "$(wc -w <<< "$first" | tr -d ' ')" = 2 ] && [ "$first" = "$second" ] || { echo "one after the other $first, and the other way round $second"; return 1; }
}
own() { # <functions> <seed>
    mkdir -p "$work/own"; python3 -I tools/counts.py "$2" "$1" > "$work/own.metal"
    xcrun metal -w -mmacosx-version-min=26.0 -o "$work/own.metallib" "$work/own.metal" && python3 -I tools/metallib.py "$work/own.metallib" "$work/own" > /dev/null
    for ((n = 0; n < $1; n++)); do printf '%s\0' "$work/own/vertex_$n.bc+$work/own/fragment_$n.bc"; done > "$work/list"
}

if [ "${1:-}" = asked ]; then
    rounds="${2:?how many rounds}"; shift 2; find "$@" -name '*.v3dca' -print0 | LC_ALL=C sort -z > "$work/list"
    if said="$(both "$library" "${SEED:-1}" "$rounds" "$work/list")"; then echo "counts: $said: the same programs"; else fail "$said"; fi
    if said="$(moves "$library" "${SEED:-1}" 1 4 "$work/list" 1)"; then echo "counts: $said"; else fail "numbers that move: $said"; fi
    [ -z "${ONE:-}" ] || { xargs -0 -n 100000 "$work/counts" "$library" make 9 1 < "$work/list" > "$work/made.txt"; xargs -0 -n 100000 "$work/counts" "$library" one 9 1 "$work/made.txt" < "$work/list"; }
    [ $bad = 0 ] && echo "counts: ok"; exit $bad
fi

if [ "${1:-}" = planted ]; then
    # the compiler as a library with Mesa's assertions, of the objects of build/airc and one source that is another one
    llvm="${LLVM:-/opt/homebrew/opt/llvm}"; flags=(); while IFS= read -r f; do flags+=("$f"); done < build/mesa/flags
    archives=(); for lib in broadcom/compiler/libbroadcom_compiler broadcom/qpu/libbroadcom_qpu broadcom/libbroadcom_v3d compiler/nir/libnir compiler/libcompiler util/libmesa_util util/libmesa_util_simd util/blake3/libblake3 \
        c11/impl/libmesa_util_c11; do archives+=("build/mesa/out/src/$lib.a"); done
    llvm_libs=(); read -r -a llvm_libs <<< "$("$llvm/bin/llvm-config" --libs bitreader core)"
    built() { # <to> <known|pipeline>: with $work/<that>.c in the place of the compiler's
        local objects=() o
        (cd build/mesa/out && cc "${flags[@]}" -I"$llvm/include" -I"$root/compiler" -w -c "$work/$2.c" -o "$work/$2.o") || return 1
        for o in build/compiler/*.o; do case "$o" in */airc.o|*/"$2".o) ;; *) objects+=("$o");; esac; done
        c++ -dynamiclib "${objects[@]}" "$work/$2.o" "${archives[@]}" -L"$("$llvm/bin/llvm-config" --libdir)" "${llvm_libs[@]}" -Wl,-rpath,"$("$llvm/bin/llvm-config" --libdir)" -lz -o "$1"
    }
    changed() { # <known|pipeline> <what> <from> <into>, a sed command each: the source with that in it
        sed "$3" "$root/compiler/$1.c" | sed 's,#include "\.\./,#include "'"$root"'/,' > "$work/$1.c"
        cmp -s <(sed 's,#include "\.\./,#include "'"$root"'/,' "$root/compiler/$1.c") "$work/$1.c" && { fail "the mistake is not in it: $2"; return 1; }
        return 0
    }
    own 60 1
    once='s/^	c->counted = counted;$/	c->counted = NULL;/' # the second walk knows all words, too: as it was with one
    changed known "nothing but one walk" "$once" && built "$work/try.dylib" known && { said="$(both "$work/try.dylib" 1 10 "$work/list")" && echo "right: with one walk and no mistake: $said" || fail "with one walk and no mistake: $said"; }
    # (`needed` is what the copy itself takes: without that there is none. Only what a number was worked out from is forgotten)
    marks=("the second of an instruction's numbers|/^ask_inputs(/,/^}/s/i < info->num_inputs/i < (needed ? info->num_inputs : 1)/"
           "what decided a branch|s/^			ask(c, branch->condition.ssa, 1, known == NULL);\$/			if (known == NULL) ask(c, branch->condition.ssa, 1, true);/"
           "the parts of a vector behind its first|s/piece != NULL \&\& k < load->def.num_components/piece != NULL \&\& k < 1/"
           "the word that says which other word is read|s/^			ask(c, load->src\[1\].ssa, 1, false);\$//"
           "which part of a vector is taken|/^ask_inputs(/,/^}/s/taken |= 1u << alu->src\[i\].swizzle\[k\]/taken |= 1u << (needed ? alu->src[i].swizzle[k] : 0)/"
           "what lies behind a choice that is made|s/^		if (f->same == NULL)\$/		if (f->same == NULL || !needed)/"
           "the word itself, and its neighbour in its place|/^known_word(/,/^}/s/used->words\[k \/ 32\] |= 1u << k % 32/used->words[(k ^ 1) \/ 32] |= 1u << (k ^ 1) % 32/")
    for m in "${marks[@]}"; do
        what="${m%%|*}"; edit="${m#*|}"
        changed known "$what" "$edit" || continue
        built "$work/twice.dylib" known || { fail "does not compile: $what"; continue; }
        sed -i '' "$once" "$work/known.c"; built "$work/once.dylib" known || { fail "does not compile: $what"; continue; }
        if said="$(both "$work/once.dylib" 1 10 "$work/list")"; then fail "not noticed: $what is forgotten: $said"; else echo "noticed: $what is forgotten, with one walk: $said"; fi
        if [[ "$what" = "the word itself"* ]]; then continue; fi # (that is where the words are told: nothing is behind it)
        if said="$(both "$work/twice.dylib" 1 10 "$work/list")"; then echo "harmless: the same with two"; else fail "$what is forgotten, and with two walks: $said"; fi
    done
    # what is known only in part is taken for known, where a word has been forgotten
    both_of=("half a number is taken for a whole one|s/^				sure \&= info->input_sizes\[i\] != 0 ? 0 : ~(1u << k);\$/				;/; s/^		c->failed |= ((f.needed | f.asked) \& ~f.sure) != 0;\$//; s/piece != NULL \&\& k < load->def.num_components/piece != NULL \&\& k < 1/")
    for m in "${both_of[@]}"; do
        what="${m%%|*}"; changed known "$what" "${m#*|}" || continue
        built "$work/try.dylib" known || { fail "does not compile: $what"; continue; }
        if said="$(both "$work/try.dylib" 1 10 "$work/list")"; then fail "not noticed: $what: $said"; else echo "noticed: $what: $said"; fi
    done
    changed pipeline "a word that is put in later is not told" 's/known_word(known, bit, at + 4 \* c, \&k->used)/known_word(known, bit, at + 4 * c, \&(struct v3dc_used){ 0 })/' && {
        built "$work/try.dylib" pipeline || fail "does not compile: pipeline.c"
        if said="$(both "$work/try.dylib" 1 10 "$work/list")"; then fail "not noticed: a word that is put in later is not told: $said"; else echo "noticed: a word that is put in later is not told: $said"; fi
    }
    [ "$opens" != 0 ] || { [ $bad = 0 ] && echo "counts: every mistake is noticed, or harmless (those about numbers that move are not asked, as nobody opens them)" || echo "counts: FAILED"; exit $bad; }
    # numbers that move: a compiler that goes by the number, and a user who puts one in that is not for it
    changed known "numbers that move, without a mistake" 's/^		if (moves)$/		if (moves  )/' && built "$work/try.dylib" known \
        && { said="$(moves "$work/try.dylib" 1 3 6 "$work/list" 1)" && echo "right: numbers that move, without a mistake: $said" || fail "numbers that move, without a mistake: $said"; }
    marks=("known|what the number decides is decided|s/^		if (moves)\$/		if (false)/"
           "pipeline|the number is in the program that says it is open|s/parts\[c\] = moves \& 1u << c ? moving_word(b, (unsigned)word) : /parts[c] = /"
           "moving|the negative of a number is the number|s/^		parts\[c\] = load_word(b, (words\[c\] + WORDS) % (2 \* WORDS));\$/		parts[c] = load_word(b, words[c]);/"
           "moving|a use that is worked out beforehand|/^is_plain_use(/,/^}/s/^	return false;\$/	return true;/; /^is_plain_use(/,/^}/s/^		return false;\$/		return true;/")
    for m in "${marks[@]}"; do
        file="${m%%|*}"; m="${m#*|}"; what="${m%%|*}"; changed "$file" "$what" "${m#*|}" || continue
        built "$work/try.dylib" "$file" || { fail "does not compile: $what"; continue; }
        if said="$(moves "$work/try.dylib" 1 3 6 "$work/list" 1)"; then
            # (the program is still right for each number: it is only seldom the same one, or as often)
            case "$file" in moving) echo "harmless: $what: $said";; *) fail "not noticed: $what: $said";; esac
        else echo "noticed: $what: $said"; fi
    done
    said="$(gives_up "$library")" || fail "pixels that are given up by a number that is left open: $said"
    changed still "a number that is left open is taken for one that stays" 's/^		case nir_intrinsic_ddx: case nir_intrinsic_ddy: /		case nir_intrinsic_load_uniform: still = true; break;\
&/' && { built "$work/try.dylib" still || fail "does not compile: still.c"
        if said="$(gives_up "$work/try.dylib")"; then fail "not noticed: a number that is left open is taken for one that stays"; else echo "noticed: a number that is left open is taken for one that stays: $said"; fi; }
    rules=("numbers for which instructions have shorter ways|s/ \&\& (word \& 0xfff) != 0;/;/"
           "a number that the program has already|s/uniforms\[i\]\.kind == V3DC_CONSTANT \&\& ((uniforms\[i\]\.value ^ word) \& 0x7fffffff) == 0/false/")
    for m in "${rules[@]}"; do
        what="${m%%|*}"; mkdir -p "$work/header"; sed "${m#*|}" compiler/pipeline.h > "$work/header/pipeline.h"
        cmp -s compiler/pipeline.h "$work/header/pipeline.h" && { fail "the mistake is not in it: $what"; continue; }
        xcrun clang -O1 -w -I"$work/header" -Icompiler -o "$work/counts-other" tools/counts.c
        if said="$(counts="$work/counts-other" moves "$library" 1 6 24 "$work/list" 1)"; then fail "not noticed: $what is put in: $said"; else echo "noticed: $what is put in: $said"; fi
    done
    [ $bad = 0 ] && echo "counts: every mistake is noticed, or harmless" || echo "counts: FAILED"; exit $bad
fi

own "${1:-60}" "${3:-1}"
if said="$(both "$library" "${3:-1}" "${2:-10}" "$work/list")"; then echo "counts: $said: the same programs"; else fail "$said"; fi
# Do those that are told count for something? Else each number that nobody looks at would make another name. (Four tries do not find it for each: some 60 of 100 are found; with every word told as counting it would be 30)
xargs -0 -n 100000 "$work/counts" "$library" make 7 2 < "$work/list" > "$work/made.txt"; said="$(xargs -0 -n 100000 "$work/counts" "$library" one 7 2 "$work/made.txt" < "$work/list")"; echo "$said"
awk '{exit !($3 > 100 && $7 >= 0.45 * $3)}' <<< "$said" || fail "too many words are told as counting that do not"
if said="$(moves "$library" "${3:-1}" 4 4 "$work/list" 1)"; then echo "counts: $said"; else fail "numbers that move: $said"; fi
said="$(gives_up "$library")" || fail "pixels that are given up by a number that is left open: $said"
said="$(whichever "$library")" || fail "what a function gets goes by what was made before it: $said"
[ $bad = 0 ] && echo "counts: ok" || echo "counts: FAILED"; exit $bad
