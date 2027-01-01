# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

# profile-flags.sh: for `. tools/profile-flags.sh` in the project's folder. How Mesa, LLVM and our compiler are built, as tools/profile.sh has said:
#   PROFILE=make in the environment: counting what they run, beside the libraries in use (counted=-counted in the names of folders)
#   PROFILE=none: without any
#   build/profile/use has the name of a profile in build/profile: with that one. Its name is made of its content, so another profile is another flag, and all is built again
#   none of these: with the one that comes with the project, compiler/profile/<name>.profdata, if this clang can read it. If not, without: the programs are the same, and take somewhat longer to make
counted=""; profile=(); which=""
if [ "${PROFILE:-}" = make ]; then
    counted=-counted; profile=(-fprofile-instr-generate)
elif [ "${PROFILE:-}" = none ]; then
    :
elif [ -s build/profile/use ]; then
    which="$PWD/build/profile/$(cat build/profile/use)"
    [ -f "$which" ] || { echo "the profile $(cat build/profile/use) is not in build/profile: tools/profile.sh use" >&2; exit 1; }
else
    for which in "$PWD"/compiler/profile/*.profdata; do :; done
    if [ ! -f "$which" ]; then which=""
    elif ! xcrun clang "-fprofile-instr-use=$which" -x c -c /dev/null -o /dev/null 2> /dev/null; then
        echo "note: this clang cannot read ${which#"$PWD"/}: the compiler is built without it, and is somewhat slower" >&2; which=""
    fi
fi
# What was changed since the profile was made is built without: no reason for a warning
[ -z "$which" ] || profile=("-fprofile-instr-use=$which" -Wno-profile-instr-out-of-date -Wno-profile-instr-unprofiled -Wno-backend-plugin)
