#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# make.sh [<scene>...]: makes the jobs for a visit to a Raspberry Pi 5 under Linux into build/visit/pi: the scenes of tools/visit/plan.txt, each job with all that it
# reads and with the right bytes after it, from the V3D in software (tools/soft). It uses no Pi. Then it runs them all once more from their files alone, as the Pi will (visit-linux.py
# --pretend): a job that does not give its right bytes there has something missing, and ends this with 1.
#   V3DPATCH=<n>    for a V3D 7.1.<n> (10 unless said; on the Pi "python3 gpu-linux.py patch" says which it has)
#   V3DSOFTBASE=<hex>   where the jobs' memory begins (4000000 unless said). Linux says itself where a buffer lies, behind what others have there: the visit's is so large that it holds all
#                   jobs if it begins at that place or before it
#   V3DBUNDLE=...   another plug-in than build/BroadcomV3D71MTLDriver.bundle: a V3D shows only what the plug-in here can do
# On the Pi: copy build/visit/pi there and run "timeout -k 5 300 python3 visit-linux.py ." in it, once. Its last line says how it went, and
# <scene> lines what each decides. Then tools/visit/again.py judges the results as often as one likes, without the Pi, by the V3D in software and the rules (compare.py) of that day.
# The jobs hold programs made from Apple's functions: they stay in build/, which git ignores.
set -euo pipefail; cd "$(dirname "$0")/../.."
V="$PWD/build/visit" out="$PWD/build/soft" bundle="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}"; export V3DPATCH="${V3DPATCH:-10}" V3DSOFTBASE="${V3DSOFTBASE:-4000000}"
mkdir -p "$V/right" "$V/jobs"
python3 -B tools/visit/noticed.py # (whether a byte that is really wrong is noticed)
[ -e "$out/softgpu.o" ] && [ -z "$(find tools/soft tools/graph.m tools/nets.m tools/qpu-run.c tools/programs/pretend.m -newer "$out/nets" \( -name '*.[mch]' -o -name '*.sh' \))" ] || bash tools/soft/build.sh
xcrun clang -O1 -g -fobjc-arc -fmodules -Wall tools/visit/scenes.m "$out/soft.dylib" -o "$V/scenes"
xcrun clang -O1 -g -fobjc-arc -fmodules -Wall tools/meshes.m "$out/soft.dylib" -o "$V/meshes"
xcrun -sdk macosx metal -std=metal3.2 -mmacosx-version-min=26.0 -o "$V/meshes.metallib" tools/meshes.metal
xcrun clang -arch arm64 -O1 -fobjc-arc -fmodules -Wall -Wno-deprecated-declarations -framework Foundation -framework Metal tools/tiles.m "$out/soft.dylib" -o "$V/tiles-run"
xcrun clang -arch arm64 -O1 -fobjc-arc -fmodules -Wall -framework Foundation -framework Metal tools/borders.m "$out/soft.dylib" -o "$V/borders"
xcrun clang -arch arm64 -O1 -fobjc-arc -fmodules -Wall -framework Foundation -framework Metal tools/fours.m "$out/soft.dylib" -o "$V/fours"
printf '#!/bin/bash\nexec "%s" tools/tiles.metal "$@"\n' "$V/tiles-run" > "$V/tiles"; chmod +x "$V/tiles"
xcrun clang -O2 -Wall -IBroadcomV3D71 -c tools/visit/job.c -o "$V/job.o"
u=build/mesa/out/src
xcrun clang "$V/job.o" "$out/softgpu.o" "$out/blocks.o" "$out/tiling.o" $u/broadcom/qpu/libbroadcom_qpu.a $u/util/libmesa_util.a $u/util/libmesa_util_simd.a $u/c11/impl/libmesa_util_c11.a -framework Foundation -lz -o "$V/job"

# ---- a compiler that hands the texture unit every word by the register tmuc: Mesa's vir_WRTMUC() alone is another one here. The shipped one does it for textures chosen while running
S=build/mesa/src/src/broadcom/compiler/v3d_tex.c; T="$V/tmuc"; mkdir -p "$T"
python3 - "$S" "$T/v3d_tex.c" <<'P'
import re, sys
text = open(sys.argv[1]).read()
text, n = re.subn(r"(\nvir_WRTMUC\(struct v3d_compile \*c, enum quniform_contents contents, uint32_t data\)\n\{\n).*?\n\}\n",
                  r"\1        vir_MOV_dest(c, vir_reg(QFILE_MAGIC, V3D_QPU_WADDR_TMUC), vir_uniform(c, contents, data));\n}\n", text, count=1, flags=re.S)
sys.exit("make.sh: FAILED: vir_WRTMUC() is not as it was" if n != 1 else open(sys.argv[2], "w").write(text) == 0)
P
flags=(); while IFS= read -r f; do flags+=("$f"); done < build/mesa/plugin/flags
(cd build/mesa/plugin-arm64e && xcrun clang -arch arm64 -mmacosx-version-min=26.5 -O2 "${flags[@]}" -I"$PWD/../src/src/broadcom/compiler" -Wno-everything -c "$T/v3d_tex.c" -o "$T/v3d_tex.o")
shown=(); for f in build/compiler/plugin/*.o; do case "$f" in */airc.o) ;; *) shown+=("$f");; esac; done
llvm=(); for lib in BitReader Core BitstreamReader Remarks BinaryFormat TargetParser Support Demangle; do llvm+=("build/llvm/out/lib/libLLVM$lib.a"); done
rm -rf "$T/tmuc.bundle"; cp -R "$bundle" "$T/tmuc.bundle"
library=Contents/Frameworks/libBroadcomV3D71Compiler.dylib
xcrun clang++ -arch arm64 -mmacosx-version-min=26.5 -dynamiclib -Wl,-dead_strip -Wl,-exported_symbols_list,build/compiler/plugin/exports -install_name "@loader_path/../Frameworks/$(basename $library)" \
    "$T/v3d_tex.o" "${shown[@]}" build/mesa/plugin/*.a "${llvm[@]}" -o "$T/tmuc.bundle/$library" 2>&1 | { grep -v "^ld: warning" || true; }

# ---- the scenes
[ -e "$out/photo.heic" ] || V3DREAL=1 perl -e 'alarm 60; exec @ARGV' "$out/pictures" "$V/right" hdr:photo > /dev/null 2>&1 || true # (this Mac's GPU makes the photograph that both read)
[ -e "$out/formats.numbers" ] && [ -e "$out/formats" ] || bash tools/formats.sh none > /dev/null 2>&1 || true
wanted=("$@"); most=0; : > "$V/plan.new"; bad=()
while read -r name kind times decides; do
    case "$name" in ''|'#'*) continue;; esac
    if [ ${#wanted[@]} != 0 ]; then found=no; for w in "${wanted[@]}"; do [ "$w" != "$name" ] || found=yes; done; [ $found = yes ] || continue; fi
    if [ "$kind" = here ]; then echo "$name $times $decides" >> "$V/plan.new"; continue; fi
    to="$V/jobs/$name"; rm -rf "$to"; mkdir -p "$to"; use="$bundle"; program="$out/pictures"; what="$kind"; before=(); allow=()
    case "$kind" in
    own) program="$V/scenes"; what="$name";;
    tables) program="$V/scenes"; what="$name"; allow=(V3DALLOW="${V3DALLOW:-117}");; # (with these switches alone: V3DC_FUNCTION_TABLES among them)
    tmuc) program="$V/scenes"; what="$name"; use="$T/tmuc.bundle";;
    graph:*|nets:*) program="$out/${kind%%:*}"; what="${kind#*:}";;
    meshes:*) program="$V/meshes"; what="${kind#*:}"; before=("$V/meshes.metallib"); allow=(V3DALLOW="${V3DALLOW:-35}");; # (with these switches alone: V3DC_MESHES among them)
    tiles:*) program="$V/tiles"; what="${kind#*:}";;
    borders:*) program="$V/borders"; what="${kind#*:}";;
    fours:*) program="$V/fours"; what="${kind#*:}"; allow=(V3DWIDEFOUR=1);; # (without it there is none of more than 4096 pixels a side)
    formats:*) program="$out/formats"; what="${kind#*:}";; # (against this Mac's numbers, which formats.sh has asked for)
    esac
    into="$V/right"; case "$kind" in graph:*|nets:*) into="$V/right/$name.txt"; : > "$into";; formats:*) into="$out/formats.numbers";; esac
    lists="$V/lists/$name"; rm -rf "$lists"; mkdir -p "$lists" # the plug-in's own file of each job: what it knows of the job's memory
    if ! env V3DCACHE= V3DBUNDLE="$use" V3DSOFTJOBS="$to" V3DLISTS="$lists" V3DSOFTLOG=1 ${allow[@]+"${allow[@]}"} "$program" ${before[@]+"${before[@]}"} "$into" "$what" > "$to/said.txt" 2>&1 || grep -q "soft: job .*: [^d]\|NOT made\| ERROR \|THROWN" "$to/said.txt" "$V/right/$name.txt" 2> /dev/null; then
        case "$decides" in *"needs SIMD groups of 32"*) if grep -q "SIMD groups of 32" "$to/said.txt"; then echo "$name: left out: this plug-in refuses it, as it has no SIMD groups of 32 threads"; rm -rf "$to"; continue; fi;; esac
        echo "$name: FAILED: $(grep -h "soft: job .*: [^d]\|NOT made\|no program\|ERROR" "$to/said.txt" "$V/right/$name.txt" 2> /dev/null | head -1 | cut -c1-200)"; bad+=("$name"); rm -rf "$to"; continue
    fi
    n=0; for f in "$to"/job-*.txt; do [ -e "$f" ] || continue; n=$((n + 1)); done
    [ $n != 0 ] || { echo "$name: FAILED: it gave the GPU no job"; bad+=("$name"); continue; }
    python3 tools/visit/meaning.py "$to"/job-*.txt --lists "$lists" || { bad+=("$name"); rm -rf "$lists"; continue; }
    rm -rf "$lists"
    # "RIGHT" at the end only says that the jobs give in software what they gave before. Whether that is what the scene means says this Mac's GPU
    case "$kind" in tables)
        mkdir -p "$V/mac"
        V3DREAL=1 perl -e 'alarm 30; exec @ARGV' "$V/scenes" "$V/mac" "$name" > "$V/mac/$name.log" 2>&1 && cmp -s "$V/mac/$name.raw" "$V/right/$name.raw" \
            || { echo "$name: FAILED: this Mac's GPU gives something else"; bad+=("$name"); continue; };;
    esac
    end="$(python3 -c '
import sys
print(max(int(w[1], 16) + int(w[2], 16) for f in sys.argv[1:] for w in (l[:60].split() for l in open(f)) if w and w[0] in ("span", "own")))' "$to"/job-*.txt)"
    [ "$end" -le $most ] || most=$end
    gzip -f "$to"/job-*.txt
    echo "$name $times $decides" >> "$V/plan.new"; echo "$name: $n jobs"
done < tools/visit/plan.txt
if [ ${#bad[@]} != 0 ]; then echo "make.sh: FAILED: ${bad[*]}"; fi

# ---- the folder for the Pi, and one run of it here
rm -rf "$V/pi"; mkdir -p "$V/pi/jobs"
[ $most -ge $((1 << 26)) ] || most=$((1 << 26)) # (the copy unit's large picture has to fit)
{ echo "seconds 270"; printf 'bytes %x\n' $(((most + 0xfffff) & ~0xfffff)); echo "gpu 7.1.$V3DPATCH"; echo "from $V3DSOFTBASE"; cat "$V/plan.new"; } > "$V/pi/plan.txt"
while read -r name _; do if [ -d "$V/jobs/$name" ]; then mkdir "$V/pi/jobs/$name"; cp "$V/jobs/$name"/job-*.txt.gz "$V/pi/jobs/$name/"; fi; done < "$V/plan.new"
cp tools/visit/visit-linux.py tools/visit/compare.py tools/gpu-linux.py "$V/pi/"
rm -rf "$V/tried"; cp -R "$V/pi" "$V/tried"; sed -i '' 's/^seconds .*/seconds 3600/' "$V/tried/plan.txt"
python3 -B tools/visit/visit-linux.py "$V/tried" --pretend "$V/job" > "$V/tried.txt" || { grep -v ": RIGHT: " "$V/tried.txt"; echo "make.sh: FAILED: from their files alone some jobs give other bytes ($V/tried.txt)"; exit 1; }
tail -1 "$V/tried.txt"
echo "make.sh: $(find "$V/pi/jobs" -name 'job-*' | wc -l | tr -d ' ') jobs of $(ls "$V/pi/jobs" | wc -l | tr -d ' ') scenes, $(du -sh "$V/pi" | cut -f1 | tr -d ' ') in $V/pi"
[ ${#bad[@]} = 0 ]
