#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# slot.sh <command>...: a heavy command. If there is a ../Shared/queued.sh (not in this repository), which lets one heavy command run after the other, the command
# waits there for its turn, which may take long: put no time limit around it. Else it just runs.
queue="$(cd "$(dirname "$0")/../.." && pwd)/Shared/queued.sh"
[ -x "$queue" ] || exec "$@"
exec "$queue" build "$@"
