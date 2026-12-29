#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""tessellation.py: the patches that tools/tessellation.c divides, one a line:

    <name> q|t <partition> <largest factor> <scale, 0: none> <winding, 1: counterclockwise> <six factors, a triangle's are the first four>

Partitions are Metal's: 0 powers of two, 1 whole numbers, 2 fractional odd, 3 fractional even. An Apple M4 Max was given just these patches when it
was looked at how it divides them, so neither they nor their order may change: tools/tessellation.c knows them by a digest."""
import random

MODES = ["pow2", "int", "odd", "even"]
WHOLE = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 24, 31, 32, 33, 48, 63, 64]
BETWEEN = [1.0009765625, 1.1, 1.25, 1.5, 1.75, 1.99, 2.001, 2.2, 2.5, 2.9, 2.999, 3.001, 3.1, 3.5, 4.2, 4.5, 5.3, 5.75, 6.5, 7.01, 7.99, 9.4, 12.6, 15.03, 16.5, 23.3,
           30.7, 31.5, 33.25, 47.9, 62.5, 62.97, 63.03, 63.5, 63.97]
BEYOND = [0.001, 0.25, 0.5, 0.75, 0.999, 65, 100, 1000, 65504, "inf"]
NOT_DRAWN = [0, -0.0, -1, -0.5, "nan", "-inf"]


def patch(name, kind, mode, factors, largest=64, scale=0, winding=0):
    print(name, kind, mode, largest, scale, winding, *factors, *[0] * (6 - len(factors)))


def by_rule():
    """Each kind of factor alone, edges against the inside, one factor unlike the others, limits, scales, the other winding"""
    random.seed(71)
    for kind, count, edges in (("q", 6, 4), ("t", 4, 3)):
        for mode in range(4):
            name = f"{kind}.{MODES[mode]}."
            for f in WHOLE + BETWEEN + BEYOND + NOT_DRAWN:
                patch(f"{name}all.{f}", kind, mode, [f] * count)
            for a in (1, 2, 3, 4, 5, 7, 8, 16, 31, 32, 63, 64, 1.5, 2.5, 3.3, 6.7, 17.2):
                for b in (1, 2, 3, 4, 5, 8, 15, 16, 33, 64, 1.5, 2.5, 3.3, 9.6):
                    patch(f"{name}edge{a}.in{b}", kind, mode, [a] * edges + [b] * (count - edges))
            for k in range(count):
                for a, b in ((1, 2), (2, 1), (1, 4), (4, 1), (5, 3), (3, 8), (7.3, 4.4), (1, 1.5)):
                    patch(f"{name}one{k}.{a}in{b}", kind, mode, [a if i == k else b for i in range(count)])
            for k in range(count):
                for f in NOT_DRAWN + BEYOND:
                    patch(f"{name}spoilt{k}.{f}", kind, mode, [f if i == k else 3.5 for i in range(count)])
            for i in range(120):
                top = random.choice([4, 8, 20, 64])
                patch(f"{name}any{i}", kind, mode, [round(random.uniform(0.6, top), random.choice([0, 1, 3])) or 1 for _ in range(count)])
            for largest in ([1, 2, 4, 8, 16, 32], [1, 2, 3, 5, 7, 8, 15, 16, 31, 33, 63], [2, 4, 6, 8, 16, 18, 30, 32, 62], [2, 4, 6, 8, 16, 18, 30, 32, 62])[mode]:
                for f in (1, 2, 3.4, 5, 6.5, 8.5, 20, 64, 1000):
                    patch(f"{name}max{largest}.{f}", kind, mode, [f] * count, largest)
                patch(f"{name}max{largest}.mixed", kind, mode, [50, 3] + [50] * (count - 2), largest)
            for scale in (0.5, 0.3, 2, 1, 1.7, 16, 100, -1, "nan", "inf", 1e-9):
                for f in (1, 3, 5.5, 40):
                    patch(f"{name}scale{scale}.{f}", kind, mode, [f] * count, 64, scale)
                patch(f"{name}scale{scale}.zero", kind, mode, [0] * count, 64, scale)
                patch(f"{name}scale{scale}.max8", kind, mode, [6] * count, 8, scale)
            for f in (1, 2, 3, 4.5, 9):
                patch(f"{name}ccw.{f}", kind, mode, [f] * count, 64, 0, 1)
            patch(f"{name}ccw.mixed", kind, mode, [2.5, 3.5, 5, 7.2, 4, 6.1][:count], 64, 0, 1)


def by_chance(seed):
    random.seed(seed)
    for kind, count in (("q", 6), ("t", 4)):
        for mode in range(4):
            name = f"{kind}.{MODES[mode]}."
            for k in range(300):
                top = random.choice([1.2, 2.2, 3, 6, 12, 30, 70])
                factors = [random.uniform(random.choice([0.5, 1, 1]), top) for _ in range(count)]
                largest = random.choice([64, 64, 2, 8, 16, 32] if mode == 0 else [64, 64, 2, 6, 10, 24, 30, 48])
                patch(f"{name}new{k}", kind, mode, factors, largest, 0, random.randint(0, 1))
            for k in range(200):
                # all three are made, whichever is chosen
                scale = random.choice([random.uniform(0.01, 4), 2 ** random.randint(-14, 5), random.uniform(0.001, 0.1), 1 / 3, 0.7])
                patch(f"{name}scaled{k}", kind, mode, [random.uniform(0.01, random.choice([3, 10, 60])) for _ in range(count)], 64, scale)
            for k in range(40):
                patch(f"{name}tiny{k}", kind, mode, [2.0 ** -(k % 2 + random.randint(0, 14))] * count, 64, 2.0 ** -(k // 2 + 8))
            for k in range(60):
                factors = [1.0] * count
                # (the place is chosen after the factor: a statement's right side comes first)
                factors[random.randrange(count)] = random.choice([1.0009765625, 1.001953125, 1.5, 2, 3, 0.5, 33])
                factors[random.randrange(count)] = random.choice([1, 1.0009765625, 2.0, 2.001953125, 63.96875, 64])
                patch(f"{name}ones{k}", kind, mode, factors)


def narrow():
    """Quads whose inside is a strip: where the cells' diagonals turn"""
    for name, mode, edges, inside in (
            ("v3x5", 1, (5, 3), (3, 5)), ("v3x9", 1, (9, 3), (3, 9)), ("v3x8", 1, (8, 3), (3, 8)), ("v3x6", 1, (6, 3), (3, 6)), ("v3x4", 1, (4, 3), (3, 4)),
            ("v3x17", 1, (4, 3), (3, 17)), ("h9x3", 1, (3, 9), (9, 3)), ("h8x3", 1, (3, 8), (8, 3)), ("h6x3", 1, (3, 8), (6, 3)), ("h4x3", 1, (3, 8), (4, 3)),
            ("h3x3", 1, (3, 3), (3, 3)), ("v5x11", 1, (3, 3), (5, 11)), ("h11x5", 1, (3, 3), (11, 5)), ("v1x4", 1, (1, 1), (1, 4)), ("v1x4o", 2, (1, 1), (1, 4)),
            ("v1x9o", 2, (1, 1), (1, 9)), ("v1x9p", 2, (1, 1), (1.5, 9)), ("v9x1p", 2, (1, 1), (9, 1.5))):
        patch(name, "q", mode, [*edges, *edges, *inside])


def nearly():
    """Factors that are a whole number only when the scale's product is rounded to 65536ths, or miss one by a little more than that: in the first group
    what lies above 1 is 1, and no inside is made there, or a second piece"""
    for whole, factor, scale in (
            (1, 1.064453125, 0.939453125), (1, 1.1142578125, 0.8974609375), (1, 0.7705078125, 1.2978515625),  # above by less than a half of 1/65536
            (1, 0.998046875, 1.001953125), (1, 0.87744140625, 1.1396484375), (1, 0.95703125, 1.044921875),
            (2, 1.0009765625, 1.998046875), (2, 0.8896484375, 2.248046875), (2, 1.2978515625, 1.541015625), (2, 1.119140625, 1.787109375),
            (3, 1.6650390625, 1.8017578125), (3, 1.87890625, 1.5966796875), (3, 1.392578125, 2.154296875),
            (5, 1.4970703125, 3.33984375), (5, 2.767578125, 1.806640625), (8, 7.1796875, 1.1142578125), (9, 6.00390625, 1.4990234375)):
        for kind, count, edges in (("q", 6, 4), ("t", 4, 3)):
            for mode in range(4):
                name = f"{kind}.{MODES[mode]}.nearly{whole}by{factor}."
                others = [2, 8.5, 1, 3.3, 5, 1.7]
                patch(f"{name}all", kind, mode, [factor] * count, 64, scale)
                patch(f"{name}inside", kind, mode, [8] * edges + [factor] * (count - edges), 64, scale)
                patch(f"{name}edges", kind, mode, [factor] * edges + [8] * (count - edges), 64, scale)
                for k in (0, *range(edges, count)):
                    patch(f"{name}only{k}", kind, mode, [factor if i == k else others[i] for i in range(count)], 64, scale)
                patch(f"{name}ccw", kind, mode, [factor, 8, factor, 8, 1, factor][6 - count:], 64, scale, 1)


by_rule()
by_chance(5)
by_chance(77)
narrow()
nearly()
