#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# corners.sh <folder> [<steps>]: tools/corners.m with the V3D in software; K: the clone whose plug-in draws
here="$(cd "$(dirname "$0")/.." && pwd)"; K="${K:-$here}"
export V3DBUNDLE="${V3DBUNDLE:-$K/build/BroadcomV3D71MTLDriver.bundle}" V3DASWINDOWSERVER=1 V3DCACHE="${V3DCACHE:-$here/build/corners/programs}"
mkdir -p "$V3DCACHE"
DYLD_INSERT_LIBRARIES="$K/build/soft/soft.dylib" exec "$here/build/corners/${CORNERSRUN:-corners}" "$@"
