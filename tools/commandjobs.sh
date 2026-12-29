#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# commandjobs.sh: lists of commands that functions write, calls by tables of functions, text in a log and traps, without a GPU (tools/commandjobs.c says what).
# Needs the plug-in in build (tools/build-plugin.sh): its copy of the compiler is signed
set -euo pipefail; cd "$(dirname "$0")/.."
work=build/commandjobs/run; mkdir -p "$work"
[ -x build/qpu-run ] || bash tools/qpu-run.sh
xcrun -sdk macosx metal -std=metal4.0 -mmacosx-version-min=26.0 -fmetal-enable-logging -o "$work/commandjobs.metallib" tools/commandjobs.metal
python3 tools/metallib.py "$work/commandjobs.metallib" "$work"
rm -f build/commandjobs/commandjobs; xcrun clang -O1 -g -Wall -Wextra -Werror -mmacosx-version-min=26.0 tools/commandjobs.c -o build/commandjobs/commandjobs
build/commandjobs/commandjobs "$work"
