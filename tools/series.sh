#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# series.sh [<logs, build/logs/series>]: the checks of the plug-in and the compiler that need no Pi and are run after each change (tools/ has more), three at a time; a line for each step as it ends, its log beside. Exit 1 if one failed.
# Needs what build-plugin.sh and compiler.sh leave. V3DSTRAIGHT=2 V3DROWS=2: with all pictures' copies past their rows, wherever it can be, and rows filled with nonsense while they are owed.
# Each step may take ONEGB (12) in one process and ALLGB (24) altogether, or it is ended (tools/bounded.c): without a limit such checks can use up all of a Mac's memory.
# calls has a device that only pretends, and looks at the copies of textures itself: V3DFILL=0, as the processor makes them there. (tools/fill.sh has those that the GPU makes)
# ONLY="calls past": these steps alone. (V3DLIMIT: SceneKit's light table takes the V3D in software 70 s on a Mac that has other work.)
cd "$(dirname "$0")/.." || exit 1; logs="${1:-$PWD/build/logs/series}"; mkdir -p "$logs/tmp"; logs="$(cd "$logs" && pwd)"; export TMPDIR="$logs/tmp" V3DPATCH="${V3DPATCH:-10}"
xcrun clang -O2 -o build/bounded tools/bounded.c && bash tools/soft/build.sh > "$logs/soft-build.txt" 2>&1 || { echo "soft-build: FAILED: $(tail -1 "$logs/soft-build.txt")"; exit 1; }
# the V3D's instructions one by one: twenty steps ask it, and without it some of them compare nothing
if [ ! -x build/qpu-run ] || [ tools/qpu-run.c -nt build/qpu-run ]; then
    bash tools/qpu-run.sh > "$logs/qpu-run.txt" 2>&1 || { echo "qpu-run: FAILED: $(tail -1 "$logs/qpu-run.txt")"; exit 1; }
fi
soft=build/soft/soft.dylib; : > "$logs/failed"; : > "$logs/ran"
# what is tested is the plug-in and the compiler that lie in build/: not older than their sources, or the series would say nothing of these (OLD=1: all the same)
b=build/BroadcomV3D71MTLDriver.bundle/Contents; newer="$(find BroadcomV3D71MTLDriver BroadcomV3D71/BroadcomV3D71Interface.h -type f \( -name '*.m' -o -name '*.h' -o -name '*.c' \) -newer $b/MacOS/BroadcomV3D71MTLDriver 2>&1 | head -3; find compiler -type f \( -name '*.c' -o -name '*.cpp' -o -name '*.h' -o -name '*.patch' \) -newer $b/Frameworks/libBroadcomV3D71Compiler.dylib 2>&1 | head -3)"
[ -z "$newer" ] || [ -n "${OLD:-}" ] || { echo "series: FAILED: the plug-in in build/ is older than $(echo $newer): tools/compiler.sh, tools/build-plugin.sh"; exit 1; }
only="${ONLY:-}"; unset ONLY # (tools/lasting.m has a word of that name for itself)
step() {
    local name="$1"; shift; [ -z "$only" ] || [[ " $only " == *" $name "* ]] || return 0
    echo "$name" >> "$logs/ran"
    nice -n 15 build/bounded "${ONEGB:-12}" "${ALLGB:-24}" "$@" > "$logs/$name.txt" 2>&1; local code=$?
    [ $code = 0 ] || echo "$name" >> "$logs/failed"
    echo "$name: exit $code: $(tail -1 "$logs/$name.txt" | cut -c1-150)"
}
each() { local name; for name in "$@"; do step "$name" bash "tools/$name.sh" $soft; done; }
( step plants bash tools/plants.sh; step functions env SIM=1 SOFT=1 bash tools/functions.sh "$logs/functions"; step opencl bash tools/opencl.sh; each knowns stripes films filmpaths halves middles loops shared-reads crowds aside holes filters lasting; step folds bash tools/folds.sh ) &
( each past beside arrays tiles moves; step patches bash tools/patches.sh; step pixels bash tools/pixels.sh; step coversrandom bash tools/coversrandom.sh $soft 11 300; step unseen bash tools/unseen.sh $soft cases; step browser env WAYS="steps-plain random-plain random-together" bash tools/browser.sh $soft 11 25; step coverswritten env ODD=255 bash tools/coversrandom.sh $soft written; step coverswider env WIDER=1 WITHOUT=floats,bits,nans ODD=255 bash tools/coversrandom.sh $soft 21 300; step filmrules bash tools/filmrules.sh; step filmlife bash tools/filmlife.sh $soft; step calls env V3DFILL=0 build/calls build/BroadcomV3D71MTLDriver.bundle; step protocols env REAL=no bash tools/protocols.sh $soft "$logs/protocols"; step textures build/textures build/BroadcomV3D71MTLDriver.bundle; step early build/early build/BroadcomV3D71MTLDriver.bundle; step inuse build/inuse build/BroadcomV3D71MTLDriver.bundle;
  for t in encoders space unchanged; do step $t build/$t build/BroadcomV3D71MTLDriver.bundle build/scenes.metallib; done; each again idle between columns ownparts roots keeps rounds zeros narrow divides tables meshes writtenlists libraries turns inrows products borders fours anypass frame once readers recorded hidden givenback dropped layouts copies itself aliased places short nextto named behind looksat midway nolist fill reuse ownfolder perfway pacering notearly holds lends toldjobs; step regions env PLANTED=no bash tools/regions.sh $soft
  step fillformats bash tools/fillformats.sh $soft; step widerows bash tools/widerows.sh; step whocopies bash tools/whocopies.sh $soft; step uploads bash tools/uploads.sh $soft; step shared bash tools/shared.sh; step ahead bash tools/build-ahead.sh test; step extremes bash tools/extremes.sh; step same bash tools/same.sh; step counts bash tools/counts.sh; step found bash tools/found.sh; step keptnumbers bash tools/keptnumbers.sh; step programs bash tools/programs.sh; step opengl bash tools/opengl.sh; step opengl-pictures bash tools/opengl-pictures.sh $soft; step soft env V3DLIMIT="${V3DLIMIT:-240}" bash tools/soft.sh ci own scn graph nets mps loads coreml vision fx ) &
# formats, dispatches in parts, printing, mesh functions, patches, OpenGL ES, whole draws, and the scenes of tools/scenes.m by software
( step formats bash tools/formats.sh; for t in parts prints meshjobs tessellation patchscenes gles; do step $t bash tools/$t.sh; done; step gles-pictures bash tools/gles-pictures.sh $soft; step drawjobs bash tools/drawjobs.sh; step scenes bash tools/softscenes.sh all; step taken bash tools/taken.sh ) &
wait; ran=$(wc -l < "$logs/ran" | tr -d ' ')
for name in $only; do grep -qx "$name" "$logs/ran" || echo "$name (there is no such step)" >> "$logs/failed"; done
[ "$ran" != 0 ] || echo "(no step ran)" >> "$logs/failed"
[ ! -s "$logs/failed" ] && echo "series: all steps passed, $ran of them" || { echo "series: FAILED: $(tr '\n' ' ' < "$logs/failed")"; exit 1; }
