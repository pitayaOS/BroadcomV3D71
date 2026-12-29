#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# kc.sh <name> [bundle id...]: builds the kext and build/kc/<name>.development, a kernel collection with it, by ../Shared/kc.sh, which is not in this repository.
set -euo pipefail; cd "$(dirname "$0")/.."; name="$1"; shift
tools/build-kext.sh
../Shared/kc.sh "build/kc/$name" --kext build/BroadcomV3D71.kext "$@"
