#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# mends-make.sh <folder>: tools/mends.sh and the programs that it runs, into a new folder that can be taken to a Pi
set -euo pipefail; [ ! -e "${1:?a new folder}" ] || { echo "$1 is there already"; exit 1; }
mkdir -p "$1"; to="$(cd "$1" && pwd)"; cd "$(dirname "$0")/.."
for t in places aliased itself named behind nextto deep midway copies; do
    xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -Wall -framework Foundation -framework Metal -framework IOSurface -o "$to/$t" "tools/$t.m"
done
cp tools/mends.sh "$to/"; echo "$to: $(ls "$to" | wc -l | tr -d ' ') files"
