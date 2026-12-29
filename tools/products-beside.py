# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""products-beside.py <before> <after> [so many]: two files that tools/products.sh wrote with KEEP, kernel by kernel, from the best to the worst."""
import sys

before, after = ({l.split()[0]: [int(x) for x in l.split()[1:]] for l in open(f)} for f in sys.argv[1:3])
some = int(sys.argv[3]) if len(sys.argv) > 3 else 5
both = sorted((after[n][0] / before[n][0] - 1, n) for n in before if n in after)
line = lambda x: "%+6.1f%%  %s  clocks %d -> %d, instructions %d -> %d, lookups %d -> %d, lines %d -> %d, switches %d -> %d" % (
    100 * x[0], x[1], *(v for pair in zip(before[x[1]], after[x[1]]) for v in pair))
print("\n".join(map(line, both[:some])), "\n...\n" + "\n".join(map(line, both[-some:])))
less = sum(x[0] < -0.005 for x in both)
more = sum(x[0] > 0.005 for x in both)
waits = [sum(f[n][4] for _, n in both) for f in (before, after)]
print("mean %+.1f%%, %d quicker, %d slower of %d; switches %+.1f%%" % (100 * sum(x[0] for x in both) / len(both), less, more, len(both), 100 * (waits[1] / waits[0] - 1)))
