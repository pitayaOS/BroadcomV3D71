#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# quick.sh <soft.dylib>: a kernel that takes long to compile gets a first program at once (BroadcomV3D71CompileKernelSoon()), behind it a full one that takes its place and leaves the same bits
#   (-makeFullOf:options:), and the best one for the next process (-makeBestWith:): the right numbers with each and across the exchange, the best one kept alone, and a process that ends meanwhile ends soon and well. By the V3D in software, with the kernels of tools/quick.metal
# quick.sh planted <soft.dylib>: the plug-in with a mistake in it, each of which has to be noticed. FROM=<8>: from that one on
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"; ulimit -f 4000000
planted=""; [ "${1:-}" != planted ] || { planted=yes; shift; }
soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"
work="$(mktemp -d "${TMPDIR:-/tmp}/quick.XXXXXX")"; trap 'rm -rf "$work"' EXIT
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -Wall -Wextra -framework Foundation -framework Metal -framework MetalPerformanceShaders -o "$work/quick" tools/quick.m
xcrun metal -w -mmacosx-version-min=26.0 -o "$work/quick.metallib" tools/quick.metal
try() ( # <plug-in> <folder to work in>: a line for each case; exit 1 if one is wrong
    plugin="$1" t="$2" bad=0; mkdir -p "$t"
    # run <folder of kept programs> <setting> <what the program is to do>...: its last line into $said, all that the driver said into $t/log, its exit into $code, and from its last line to its end in ms into $end
    run() { local kept="$t/$1" with="$2"; shift 2; mkdir -p "$kept"; code=0
        env V3DLOG=1 V3DBUNDLE="$plugin" V3DCACHE="$kept" V3DNOWAIT=1 "$with" perl -MTime::HiRes=time -e '$ENV{DYLD_INSERT_LIBRARIES} = shift; my $o = shift; my $wait = shift;
            my $pid = open(my $from, "-|") // die; if (!$pid) { open(STDERR, ">", $o); alarm 200; exec @ARGV; } my ($last, $at) = ("", time); while (<$from>) { $last = $_; $at = time; }
            close($from); my $code = $? & 127 ? 128 + ($? & 127) : $? >> 8; printf "%d %d %s", $code, (time - $at) * 1000 - $wait, $last || "nothing\n"' "$soft" "$t/log" "${wait:-0}" "$work/quick" "$work/quick.metallib" "$@" > "$t/said" || true
        read -r code end said < "$t/said"; }
    is() { if eval "$1"; then echo "quick: $2"; else echo "quick: FAILED: $2 ($said; exit $code, end after $end ms; $(grep -c "takes long to compile" "$t/log" || true) first ones)"; bad=1; [ -z "$planted" ] || exit 1; fi; }
    first() { grep -q "takes long to compile: first one of" "$t/log"; }
    compiled() { grep -q "instructions, [0-9]* ms" "$t/log"; }
    kept() { find "$t/$1" -name '*.v3dc' | wc -l | tr -d ' '; }
    has() { [[ "$said" =~ ([0-9]+)\ dispatches,\ 0\ wrong,\ ([0-9]+)\ before\ the\ full\ program,\ which\ did\ ([0-9]+) ]] && [ "${BASH_REMATCH[2]}" -ge "$1" ] && [ "${BASH_REMATCH[3]}" -ge "$2" ]; }
    run a A=1 swap quick_long
    is '[ $code = 0 ] && first && has 1 10' "a long kernel has its first program at once, and then the full one: all numbers are right"
    is '[ "$(kept a)" = 1 ]' "one program is kept"
    is '[ "$(grep -c "goes on with its full program" "$t/log")" = 1 ]' "and the log says once that the full one has taken over"
    run a A=1 swap quick_long
    is '[ $code = 0 ] && ! first && ! compiled' "which the next process takes, and compiles nothing"
    run b V3DQUICK=0 swap quick_long
    is '[ $code = 0 ] && ! first && compiled' "with V3DQUICK=0 there is no first one"
    is 'diff -r "$t/a" "$t/b" > /dev/null' "and the program that is kept is the same, byte for byte"
    run c A=1 two quick_long
    is '[ $code = 0 ] && first && has 1 20 && [ "$(kept c)" = 1 ]' "two pipelines of one kernel have it, too"
    run r A=1 pictures quick_long 40
    is '[ $code = 0 ] && first && [[ "$said" == *" 0 wrong, "*" 0;"* ]] && [ "$(kept r)" = 1 ] && [ "$(grep -c "as it is written: " "$t/log")" = 1 ] && [ "$(grep -c "quick_long for .* x 1: [0-9]* instructions" "$t/log")" = 1 ]' \
        "forty pipelines of it, one for each dispatch: one full program is made and one best one"
    run t V3DNOTBEHIND=full pictures quick_long 40
    is '[ $code = 0 ] && first && [[ "$said" == *" 0 wrong, "*" to come 0;"* ]] && [ "$(grep -c "has no full program for now" "$t/log")" = 1 ] && [ "$(kept t)" = 1 ]' "without memory for the full one that is tried once, and the best one comes"
    run u V3DNOTBEHIND=best pictures quick_long 40
    is '[ $code = 0 ] && first && [[ "$said" == *" 0 wrong, "*" to come 0;"* ]] && [ "$(grep -c "no program for the kernel quick_long: no memory" "$t/log")" = 1 ]' "nor is the best one by each pipeline"
    run v V3DNOTBEHIND=best swap quick_long
    is '[ $code = 0 ] && has 1 10 && [ "$(kept v)" = 1 ]' "and the full one is kept then"
    run v A=1 pictures quick_long 1
    is '[ $code = 0 ] && grep -q "begins with its full program, which was kept" "$t/log" && ! first && ! grep -q "as it is written" "$t/log" && [ "$(kept v)" = 1 ]' "with which the next process begins, and has the best one made"
    run d A=1 swap quick_short
    is '[ $code = 0 ] && ! first && compiled' "a short kernel has its best program at once"
    run e V3DQUICK=2 swap quick_short
    is '[ $code = 0 ] && first && has 1 10' "or a first one, if that is asked for"
    run f A=1 archive quick_long "$t/archive"
    is '[ $code = 0 ] && first' "an archive is written of a kernel that has its first program only"
    run g A=1 from quick_long "$t/archive"
    is '[ $code = 0 ] && ! first && ! compiled' "and gives its best one: it has waited for that"
    # others draw: then it rests most of the time while a better program is made, and not for a clock that goes on, nor if somebody waits for it. The best program of MPS' convolution takes seconds
    rested() { awk '/ms while a better program was made/ {for (i = 2; i < NF; i++) if ($i == "ms" && $(i - 2) == "rested") sum += $(i - 1)} END {print sum + 0}' "$t/log"; } # (it is careful for the first second and a half)
    run l V3DSOFTOTHERS=500 once conv 9000
    is '[ $code = 0 ] && first && [ "$(rested)" -gt 3000 ] && ! grep -q "the kext does not say" "$t/log"' "while others draw a better program rests most of the time that it is made in"
    run m V3DSOFTOTHERS=none once conv 9000
    is '[ $code = 0 ] && first && [ "$(rested)" -gt 3000 ] && grep -q "as the kext does not say whether others draw" "$t/log"' "and where nobody says whether they do"
    run n V3DSOFTOTHERS=5 once conv 6000
    is '[ $code = 0 ] && first && [ "$(rested)" -lt 2500 ]' "but not for five jobs a second"
    run w V3DSOFTOTHERS=0 busy conv 9000
    is '[ $code = 0 ] && first && [ "$(rested)" -lt 2500 ]' "nor for the hundreds of jobs a second of the program itself"
    run x V3DSOFTOTHERS=500 busy conv 9000
    is '[ $code = 0 ] && first && [ "$(rested)" -gt 3000 ]' "beside which those of others are noticed"
    run o V3DSOFTOTHERS=500 archive quick_long "$t/archive2"
    is '[ $code = 0 ] && first && [ "$(rested)" -lt 300 ]' "nor while somebody waits for it"
    run q V3DSOFTOTHERS=500 swap quick_long
    is '[ $code = 0 ] && first && has 1 10' "and it comes all the same"
    # a process that ends does not wait for it
    run i A=1 swap conv
    is '[ $code = 0 ] && first && has 1 10' "MetalPerformanceShaders' convolution, too: all numbers are right"
    run p A=1 same conv
    is '[ $code = 0 ] && first && has 1 10' "and of any floats every dispatch leaves the same bits, whichever program it has"
    run s V3DQUICK=2 same quick_floats
    is '[ $code = 0 ] && first && has 1 10' "of roots, divisions and powers, too"
    # a program for known arguments costs as much as the best one: not for a kernel that the GPU is done with soon, and all the same for one that runs for long
    V3DQUICK=0 run j V3DSOFTMICROS=20000 many quick_told 12
    is '[ $code = 0 ] && ! grep -q "quick_told.* with known arguments" "$t/log"' "a kernel that takes long to compile gets no program for known arguments after a quarter of a second of the GPU's"
    V3DQUICK=0 run k V3DSOFTMICROS=3000000 many quick_told 12
    is '[ $code = 0 ] && grep -q "quick_told.* with known arguments" "$t/log"' "but after half a minute of it"
    for wait in 0 40 150 400 1000; do
        rm -rf "$t/h"; run h A=1 once conv "$wait"
        is '[ $code = 0 ] && first && [ "$end" -lt 1200 ] && [ "$(kept h)" -le 3 ]' "a process ends $wait ms after its first dispatch, while the best one is made: soon and well"
        [ "$wait" != 1000 ] || { had="$(grep -c "as it is written: " "$t/log")"; first() { grep -q "begins with its f[a-z]* program, which was kept" "$t/log" && [ "$(grep -c "begins with its full program" "$t/log")" -ge "$((had > 0))" ]; }; run h A=1 once conv "$wait"
            is '[ $code = 0 ] && first && ! grep -q "takes long to compile" "$t/log"' "the next process begins with those that were kept, full ones where there are some, and compiles no first one"
            V3DQUICK=0 run h A=1 once conv 0; is '[ $code = 0 ] && ! first && compiled' "and who wants the best one alone takes none of them for it"; continue; }
        [ "$wait" -lt 150 ] || is 'grep -q "is given up after [0-9]* ms, as the process ends" "$t/log"' "and the log says that it was given up"
    done
    exit $bad
)
# the V3D in software says what the kext says, by the same names: else a test with it proves nothing
grep -q 'OSSymbol::withCString("PerformanceStatistics")\|withCStringNoCopy("PerformanceStatistics")\|gIOPerformanceStatisticsKey' BroadcomV3D71/*.cpp BroadcomV3D71/*.h && grep -q '{ "V3DJobs", numbers.jobs }' BroadcomV3D71/BroadcomV3D71Accelerator.cpp \
    || { echo "quick: FAILED: the kext does not say V3DJobs in PerformanceStatistics any more"; exit 1; }
if [ -z "$planted" ]; then try "$root/build/BroadcomV3D71MTLDriver.bundle" "$work/t" && echo "quick: ok" || { echo "quick: FAILED"; exit 1; }; exit 0; fi
flags=(-isysroot "$(xcrun --sdk macosx --show-sdk-path)" -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -w -I"$root/BroadcomV3D71" -I"$root/BroadcomV3D71MTLDriver/mesa" -I"$root/compiler" -I"$root/BroadcomV3D71MTLDriver")
mkdir "$work/objects"; for f in BroadcomV3D71MTLDriver/*.[mc]; do printf '%s\0' "$f"; done | xargs -0 -P 2 -I{} sh -c 'f="$1"; shift; exec xcrun clang "$@" -c "$f" -o "$0/$(basename "$f").o"' "$work/objects" {} "${flags[@]}"
mistakes=("the first program stays when the best one is there|s/^            unlink(file.fileSystemRepresentation);$//" "the first program is not kept|s/^                writeWanted(device, firstName, bytes, nil, nil);$//" "it never rests|s/kRestMs = 40,/kRestMs = 0, /" "it rests for nothing|s/othersDraw(now) ? kRestMs : 0/kRestMs/" "the kext is asked by a name that it does not have|s/CFSTR(\"PerformanceStatistics\")/CFSTR(\"V3DJobs\")/" "our own jobs are taken for those of others|s/^                const uint64_t ours = own - resting.ownBefore;/                const uint64_t ours = 0;/" "those of others are taken for our own|s/^                const uint64_t ours = own - resting.ownBefore;/                const uint64_t ours = UINT64_MAX \/ 2;/" "it rests while somebody waits|s/ \&\& atomic_load_explicit(\&waits, memory_order_relaxed) == 0//" "nobody asks who does not hear|s/^            resting.drawnUntil = now + kStays;$//" "programs for known arguments are cheap|s/_aside ? kMuchAside : kMuchMore/kMuchMore/" "and never made|s/kMuchAside = 5000,/kMuchAside = 500000000,/" "the first program is kept|s/^                \*soon = kBroadcomV3D71IsFirst;/                *soon = kBroadcomV3D71IsFirst; writeWanted(device, name, bytes, nil, nil);/" "the switch is not looked at|s/makes = said != NULL ? atoi(said) : /makes = said != NULL ? MAX(atoi(said), 1) : /"
          "an archive does not wait|s/^    if (waits) {/    if (0) {/" "no kernel is long|s/isLong = kernel != NULL \&\& strcmp(kernel->error, V3DC_IS_LONG) == 0;/isLong = NO;/"
          "the best program is made as the first one is|s/= compileKernel(device, function, given, never, NULL, \&name);/= compileKernel(device, function, given, never, \&(BOOL){NO}, \&name);/" "nobody tells the compiler that the process ends|s/^            stops = true;//"
          "the full program never takes the place|s/^        atomic_store_explicit(\&program->isFull, YES, memory_order_release);//" "the full program is not in the GPU's memory|s/ \&\& \[self intoMemory:program->full\]//"
          "the full program is made for other threadgroups|s/BroadcomV3D71CompileKernelAlike(_device, _descriptor.computeFunction, \&options);/(options.size[0] = 8, BroadcomV3D71CompileKernelAlike(_device, _descriptor.computeFunction, \&options));/"
          "the first program goes another way than the full one|s/^            options.known_plain = true;$//" "each pipeline has a best one made|s/^    const BOOL first = !\[bestAsked containsObject:name\] \&\& mayBeTried(name);/    const BOOL first = YES;/" "what failed is tried by each pipeline|s/^    return notBefore\[name\] == nil || .*/    return YES;/" "no full program is looked for before one is made|s/^    NSData \*bytes = elsewhere(name, \&from, ^BOOL(NSData \*found) { \/\/ another/    NSData *bytes = elsewhere(@\"\", \&from, ^BOOL(NSData *found) { \/\/ another/"
          "the full program that was kept is not found|s/for (int full = 1; asks/for (int full = 0; asks/" "the best one takes the place itself|s/BroadcomV3D71CompileKernelAlike(_device, _descriptor.computeFunction, \&options);/BroadcomV3D71CompileKernel(_device, _descriptor.computeFunction, \&options, NULL);/"
          "nobody waits for what a full program asks for|s/} while (atomic_load(\&behind.asked) > 0 \&\& !atomic_load(\&ends));/} while (0);/")
one() { # <number>; none: the plug-in built in the same way without a mistake
    local m w="$work/$1" code=0 file; if [ "$1" = none ]; then m="nothing|s/^//"; else m="${mistakes[$1]}"; fi; mkdir "$w"
    for file in BroadcomV3D71MTLDriver/BroadcomV3D71Compiler.m BroadcomV3D71MTLDriver/BroadcomV3D71Known.m BroadcomV3D71MTLDriver/BroadcomV3D71Compute.m; do
        file="${file##*/}"; sed "${m#*|}" "BroadcomV3D71MTLDriver/$file" > "$w/$file"; cmp -s "BroadcomV3D71MTLDriver/$file" "$w/$file" || break; done
    [ "$1" = none ] || ! cmp -s "BroadcomV3D71MTLDriver/$file" "$w/$file" || { echo "quick: FAILED: the mistake is not in it: ${m%%|*}"; return; }
    cp -R build/BroadcomV3D71MTLDriver.bundle "$w/v.bundle"; cp -R "$work/objects" "$w/objects"; rm "$w/objects/$file.o"
    xcrun clang "${flags[@]}" -bundle -framework Foundation -framework Metal -framework IOKit -framework IOSurface -o "$w/v.bundle/Contents/MacOS/BroadcomV3D71MTLDriver" "$w/$file" "$w"/objects/*.o 2> "$w/notes" \
        || { echo "quick: FAILED: does not compile: ${m%%|*}: $(grep -m 1 error "$w/notes")"; return; }
    codesign -f -s - "$w/v.bundle" 2> /dev/null; try "$w/v.bundle" "$w/t" > "$w/said" 2>&1 || code=$?
    if [ "$1" = none ]; then [ $code = 0 ] && echo "the plug-in built in this way is right" || echo "quick: FAILED: built in this way it is wrong without a mistake: $(grep -m 1 "FAILED: " "$w/said")"
    elif [ $code = 0 ]; then echo "quick: FAILED: not noticed: ${m%%|*}"; else echo "noticed: ${m%%|*}: $(grep -m 1 "FAILED: " "$w/said" | sed 's/^quick: FAILED: //' | cut -c1-170)"; fi
}
{ one none; for ((i = ${FROM:-0}; i < ${#mistakes[@]}; i += 2)); do for ((k = i; k < i + 2 && k < ${#mistakes[@]}; k++)); do one $k & done; wait; done; } | tee "$work/all"
! grep -q FAILED "$work/all" && echo "quick: all ${#mistakes[@]} mistakes are noticed"
