# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

# pi.sh, read by the scripts that run jobs on a Raspberry Pi 5 under Linux (". tools/pi.sh"), and only when they do: PI=<user@address> has to be set. They use ssh and scp,
# which must get in there by a key, without a question. On the Pi they need python3 and a user who may open /dev/dri, and they write into ~/broadcomv3d71 alone.
[ -n "${PI:-}" ] || { echo "pi.sh: set PI=<user@address>, a Raspberry Pi 5 under Linux: nothing was run" >&2; exit 2; }
export PI # for the scripts that these start
# What else has to hold before a job goes to your Pi, if anything: a file of your own
[ ! -f tools/pi-own.sh ] || . tools/pi-own.sh
