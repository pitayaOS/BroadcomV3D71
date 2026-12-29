# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

# profile-flags.sh: for `. tools/profile-flags.sh` in the project's folder. How Mesa, LLVM and our compiler are built, as tools/profile.sh has said:
#   PROFILE=make in the environment: counting what they run, beside the libraries in use (counted=-counted in the names of folders)
#   build/profile/use has the name of a profile: with it. Its name is made of its content, so another profile is another flag, and all is built again
#   neither: as always
counted=""; profile=()
if [ "${PROFILE:-}" = make ]; then
    counted=-counted; profile=(-fprofile-instr-generate)
elif [ -s build/profile/use ]; then
    [ -f "$PWD/build/profile/$(cat build/profile/use)" ] || { echo "the profile $(cat build/profile/use) is not in build/profile: tools/profile.sh use" >&2; exit 1; }
    # What was changed since the profile was made is built without: no reason for a warning
    profile=("-fprofile-instr-use=$PWD/build/profile/$(cat build/profile/use)" -Wno-profile-instr-out-of-date -Wno-profile-instr-unprofiled -Wno-backend-plugin)
fi
