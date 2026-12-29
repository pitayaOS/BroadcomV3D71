#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# build-kext.sh [release]: the kext as Xcode builds it for Release, into build/BroadcomV3D71.kext. The project's last build phase searches it for
# instructions the Pi's kernel cannot run, with ../Shared/check_kext.py, and this script once more. That file is not in this repository: without it both only say that they did not.
# release: into build/release/ instead, and only errors and two basic lines are in it, if ../Shared/log is there (BroadcomV3D71Log.h; else all lines stay). Nothing builds that by itself.
set -euo pipefail; cd "$(dirname "$0")/.."; mkdir -p build; to=build/BroadcomV3D71.kext derived=build/DerivedData more=() quiet=()
case "${1:-}" in
"") ;;
release) mkdir -p build/release; to=build/release/BroadcomV3D71.kext derived=build/release/DerivedData more=('GCC_PREPROCESSOR_DEFINITIONS=$(inherited) PI_LOG_MAX=1') quiet=(--quiet);;
*) sed -n '5,7p' "$0"; exit 2;;
esac
tools/slot.sh xcodebuild -project BroadcomV3D71.xcodeproj -scheme BroadcomV3D71 -configuration Release -derivedDataPath "$derived" \
    CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= ${more[@]+"${more[@]}"} build > build/xcodebuild.log 2>&1 && failed= || failed=1
grep -E '(error|warning): ' build/xcodebuild.log | grep -v 'libkmod.a' | sort -u || true
[ -z "$failed" ] || { echo "see build/xcodebuild.log"; exit 1; }
rm -rf "${to:?}"; ditto "$derived/Build/Products/Release/BroadcomV3D71.kext" "$to"
# Xcode skips its phase when nothing has changed, so the check runs here once more, on the copy.
if [ -f ../Shared/check_kext.py ]; then python3 ../Shared/check_kext.py "$to/Contents/MacOS/BroadcomV3D71"
else echo "build-kext.sh: no ../Shared/check_kext.py, so the check for instructions that the Pi's kernel cannot run was left out"; fi
[ ! -f ../Shared/log/check.py ] || python3 -B ../Shared/log/check.py ${quiet[@]+"${quiet[@]}"} "$to"
