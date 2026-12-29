#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# ownfolder.sh: where a program keeps what it compiled (folderOfKept() in BroadcomV3D71Compiler.m): in the folder for all of the user's programs, or, where its sandbox lets it write only into the
# one with its bundle's name, there. An app of our own (tools/given.m), in a sandbox like that of a browser's GPU process; its folders are taken away again. Needs no GPU.
set -euo pipefail; cd "$(dirname "$0")/.."
bundle="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" functions="$PWD/build/scenes.metallib" name="broadcomv3d71.test.ownfolder.$$" caches="$(cd "$(getconf DARWIN_USER_CACHE_DIR)" && pwd -P)"; own="$caches/$name"
work="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/ownfolder.XXXXXX")" && pwd -P)"; trap 'rm -rf "$work" "$own"' EXIT; bad=0
tool="$work/T.app/Contents/MacOS/T"; mkdir -p "${tool%/*}"; cp build/given "$tool"
plutil -create xml1 "$work/T.app/Contents/Info.plist"; plutil -insert CFBundleIdentifier -string "$name" "$work/T.app/Contents/Info.plist"; plutil -insert CFBundleExecutable -string T "$work/T.app/Contents/Info.plist"
codesign --force --sign - "$work/T.app" 2> /dev/null
printf '(version 1)\n(allow default)\n(deny file-write*)\n(deny file-read* (subpath "%s"))\n' "$caches" > "$work/none.sb"
{ cat "$work/none.sb"; printf '(allow file-read* file-write* (subpath "%s"))\n' "$own"; } > "$work/own.sb"
ask() { env -u V3DCACHE -u V3DASKED V3DKEYED=1 sandbox-exec -f "$work/$1.sb" "$tool" "$bundle" ask "$functions" 2>&1; }
check() { if [ "$1" = 0 ]; then echo "ownfolder: $2"; else echo "ownfolder: FAILED: $2: ${3:-}"; bad=1; fi; }
said="$(ask none)"; grep -q "14, the compiler was loaded" <<< "$said" && [ ! -e "$own" ] && r=0 || r=1; check $r "a program that may write nowhere compiles, and leaves nothing" "$said"
said="$(ask own)"; grep -q "14, the compiler was loaded" <<< "$said" && r=0 || r=1; check $r "one that may write into its own folder compiles the first time" "$said"
count="$({ find "$own/BroadcomV3D71" -name '*.v3dc*' 2> /dev/null || true; } | wc -l | tr -d ' ')"; [ "$count" -gt 20 ] && r=0 || r=1; check $r "and keeps $count files there"
said="$(ask own)"; grep -q "14, the compiler was not loaded" <<< "$said" && r=0 || r=1; check $r "the second time it compiles nothing" "$said"
[ "$bad" = 0 ] && echo "ownfolder: ok" || { echo "ownfolder: FAILED"; exit 1; }
