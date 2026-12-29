#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# test.sh: the hardware code, which has nothing of IOKit but its error numbers, against the model in tests/, on this Mac. Twice, as the
# programs that share the GPU are threads: with AddressSanitizer, and with ThreadSanitizer, which does not go together with it. And before that the names of kept
# programs (tools/names.m).
set -euo pipefail; cd "$(dirname "$0")/.."; mkdir -p build
build() {
    xcrun clang++ -std=gnu++20 -g -O1 "$@" -fno-sanitize-recover=all -Wall -Wextra -Wshorten-64-to-32 -Wno-missing-field-initializers \
        -DV3D_HOST_TESTS=1 -IBroadcomV3D71 -Itests \
        BroadcomV3D71/V3D{AddressSpace,Copy,Flush,GPU,Identity,Jobs,LineNotes,Measure,Memory,MemoryUnit,Tables,Power,Programs,Scene,Scenes,SelfTest,Start,Statistics,Tiles}.cpp tests/*.cpp
}
build -fsanitize=address,undefined -o build/tests & build -fsanitize=thread -o build/tests-threads; wait $!
rest=(); for f in BroadcomV3D71MTLDriver/*.[mc]; do [ "$f" = BroadcomV3D71MTLDriver/BroadcomV3D71Compiler.m ] || rest+=("$f"); done
xcrun clang -mmacosx-version-min=26.5 -fobjc-arc -fmodules -Wall -Wextra -Werror -Wno-unused-parameter -framework Foundation -framework Metal -framework IOKit -framework IOSurface \
    -IBroadcomV3D71 -IBroadcomV3D71MTLDriver -IBroadcomV3D71MTLDriver/mesa -Icompiler -o build/names tools/names.m "${rest[@]}"
build/names
build/tests > build/tests.txt 2>&1 & first=$!; build/tests-threads > build/tests-threads.txt 2>&1 & second=$!
code=0; wait $first || code=$?; wait $second || code=$?
cat build/tests.txt; echo "with ThreadSanitizer:"; cat build/tests-threads.txt; exit $code
