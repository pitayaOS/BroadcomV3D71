#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""knowns-random.py <seed> <count>: kernels by chance for tools/knowns.m (same_<n>): sums, products, functions, branches and loops over what comes with setBytes and what is read.
The general program and the second one have to leave the same bits."""
import random, sys
r = random.Random(int(sys.argv[1])); count = int(sys.argv[2])
print('''#include <metal_stdlib>
using namespace metal;
struct shape { int width, height, radius, mode; float a, b, c, d; };''')

def whole(d, names):
    if d <= 0 or r.random() < .3: return r.choice(names + ['s.width', 's.height', 's.radius', 's.mode', '1', '2', '3', '7', 'int(p)'])
    a, b = whole(d - 1, names), whole(d - 1, names)
    return r.choice([f'({a} + {b})', f'({a} - {b})', f'({a} * {b})', f'min({a}, {b})', f'max({a}, {b})', f'({a} >> 1)', f'({a} & {b})', f'({a} / max(1, abs({b})))', f'({a} % max(1, abs({b})))',
                     f'({choice(d - 1, names, [])} ? {a} : {b})'])

def choice(d, whole_names, float_names):
    k = r.randrange(5)
    if k == 0: return f'({number(d - 1, whole_names, float_names)} < {number(0, whole_names, float_names)})' if float_names else '(s.a > 0.5f)'
    if k == 1: return f's.{r.choice("abcd")} {r.choice(["<", ">", "==", ">="])} {r.choice(["0.0f", "1.0f", "2.0f", "0.3f"])}'
    if k == 2: return f's.mode == {r.randrange(4)}'
    if k == 3: return f's.radius > {r.randrange(9)}'
    return f'({whole(1, whole_names)} {r.choice(["<", ">", "=="])} {whole(1, whole_names)})'

def number(d, w, f):
    if d <= 0 or r.random() < .15:
        k = r.randrange(6)
        if k == 0: return r.choice(['0.3f', '0.5f', '2.0f', '1.0f', '0.7f', '3.1f'])
        if k == 1: return f'float({whole(1, w)})'
        if k <= 3: return 's.' + r.choice('abcd')
        return r.choice(f) if f else 'in[p]'
    a, b = number(d - 1, w, f), number(d - 1, w, f)
    return r.choice([f'({a} + {b})', f'({a} * {b})', f'({a} - {b})', f'({a} + {b})', f'({a} * {b})', f'({a} * {b} + {number(d - 2, w, f)})', f'min({a}, {b})', f'max({a}, {b})', f'({a} / {b})', f'sqrt(abs({a}))',
                     f'exp(-abs({a}))', f'fract({a})', f'floor({a})', f'mix({a}, {b}, {number(0, w, f)})', f'({choice(d - 1, w, f)} ? {a} : {b})', f'clamp({a}, 0.0f, 1.0f)', f'sin({a})', f'rsqrt(abs({a}) + 0.1f)',
                     f'float(half({a}))', f'abs({a})', f'(-({a}))'])

def lines(d, w, f, indent, changes):
    out = []
    for _ in range(r.randrange(2, 5)):
        k = r.randrange(7)
        if k == 0 and d > 0:
            v = f'i{len(w)}'; low = r.choice(['0', '0', '-s.radius', '1']); out.append(f'{indent}for (int {v} = {low}; {v} {r.choice(["<", "<="])} {r.choice(["s.radius", "s.radius", "4", "s.mode + 1"])}; {v}++) {{')
            out += lines(d - 1, w + [v], f, indent + '    ', changes) + [indent + '}']
        elif k == 1 and d > 0:
            out.append(f'{indent}if ({choice(1, w, f)}) {{'); out += lines(d - 1, w, f, indent + '    ', changes)
            if r.random() < .5: out.append(indent + '} else {'); out += lines(d - 1, w, f, indent + '    ', changes)
            out.append(indent + '}')
        elif k == 2:
            v = f't{r.randrange(10**6)}'; out.append(f'{indent}const float {v} = in[({whole(2, w)}) & 1023];'); f = f + [v]
        elif k == 3:
            v = f't{r.randrange(10**6)}'; out.append(f'{indent}const float {v} = {number(2, w, f)};'); f = f + [v]
        else:
            v = r.choice(changes); out.append(f'{indent}{v} {r.choice(["+=", "+=", "+=", "=", "*="])} {number(3, w, f)};')
    return out

for n in range(count):
    print(f'kernel void same_r{n}(device float *out [[buffer(0)]], constant shape &s [[buffer(1)]], device const float *in [[buffer(2)]], uint p [[thread_position_in_grid]])\n{{\n    float x = in[p], y = in[p + 256], z = 0;')
    print('\n'.join(lines(2, [], ['x', 'y', 'z'], '    ', ['x', 'y', 'z'])))
    print('    out[p] = x + y * z;\n}')
