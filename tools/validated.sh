#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# validated.sh <folder>...: recorded kernels and pipelines (V3DASKED=1 V3DCACHE=<folder>, with tools/beside.sh, tools/functions.sh and others) compiled by the build that has Mesa's
# assertions and checks each program's own consistency after each step. The plug-in's has neither: a value whose use is not noted once went unseen through all other tests.
# ALLOW, V3DPATCH, KNOWN: as for tools/shows.c. JOBS=<n>: 5. What gives no program is counted by itself: a file of another version is a failure, a question (which functions, which
# buffers) is none
set -euo pipefail; cd "$(dirname "$0")/.."
[ $# -ge 1 ] || { sed -n '5,7p' "$0"; exit 2; }
llvm="${LLVM:-/opt/homebrew/opt/llvm@23}"
cc -O1 -Wno-everything -Icompiler -c tools/shows.c -o build/shows.o
objects=(); for o in build/compiler/*.o; do [ "${o##*/}" = airc.o ] || objects+=("$o"); done
libs=(broadcom/compiler/libbroadcom_compiler broadcom/qpu/libbroadcom_qpu broadcom/libbroadcom_v3d compiler/nir/libnir compiler/libcompiler util/libmesa_util util/libmesa_util_simd util/blake3/libblake3 c11/impl/libmesa_util_c11)
archives=(); for l in "${libs[@]}"; do archives+=("build/mesa/out/src/$l.a"); done
for o in "${objects[@]}"; do [ "$o" -nt "compiler/$(basename "${o%.o}").c" ] || { echo "validated: FAILED: $o is older than its source: tools/compiler.sh first"; exit 1; }; done
c++ build/shows.o "${objects[@]}" "${archives[@]}" -L"$llvm/lib" $("$llvm/bin/llvm-config" --libs bitreader core) -Wl,-rpath,"$llvm/lib" -lz -o "build/shows.$$"
mv "build/shows.$$" build/shows # (whole at once: another of these may be running)
said="$(mktemp -d "${TMPDIR:-/tmp}/validated.XXXXXX")"; trap 'rm -rf "$said"' EXIT
find "$@" -name '*.v3dca' -print0 | xargs -0 -P "${JOBS:-5}" -n 1 bash -c 'o="$('"$PWD"'/build/shows "$1" 2>&1)" || { f="$(basename "$1")"; { echo "$1"; grep -m 3 -E "validation|ssertion|error:" <<< "$o" | cut -c1-200; } > "$0/$f.bad"; }; case "$o" in *UNREAD*) printf "%s\nof another version: convert it\n" "$1" > "$0/$(basename "$1").bad";; *" instructions"*) echo >> "$0/$$.made";; esac; case "$o" in *" known: "*" instructions"*) echo >> "$0/$$.known";; esac; echo >> "$0/$$.count"' "$said" || true
count="$(cat "$said"/*.count 2>/dev/null | wc -l | tr -d ' ')"; bad="$(find "$said" -name '*.bad' | wc -l | tr -d ' ')"
find "$said" -name '*.bad' -exec sed -n '2p' {} \; | sort | uniq -c | sort -rn | head -12
find "$said" -name '*.bad' -exec sed -n '1p' {} \; | head -6
[ "$count" -gt 0 ] || { echo "validated: FAILED: nothing recorded there"; exit 1; }
made="$(cat "$said"/*.made 2>/dev/null | wc -l | tr -d ' ' || true)"; known="$(cat "$said"/*.known 2>/dev/null | wc -l | tr -d ' ' || true)"
echo "validated: $count requests, $made compiled with every check, $known of them for known arguments too, $bad FAILED"; [ "$bad" = 0 ]
