# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""products.py: kernels that multiply matrices the way apps' libraries do, in many forms, for tools/products.sh. Prints Metal.

A threadgroup of 32 x 4 threads copies blocks of 32 x 32 numbers of A and B into its memory and multiplies them; each thread works out eight numbers of a row. What differs:
  real   half or float
  zero   what is beyond the matrix: zero first, `else`, or zeros and a barrier first
  a, b   how the two tables lie: rows or columns first; with the row's length a constant (c) or a number of the kernel's arguments (m)
  who    how a thread finds its row and columns from its place
  bound  the inner loop's rounds: 32, what is left of the matrix, or an argument
  cond   an `if` around what a round does
  words  eight numbers of their own, or two vectors of four
"""
import itertools

HEAD = '#include <metal_stdlib>\nusing namespace metal;\nstruct P { uint M, N, K, lda, ldb, ldc, bs, w; };'
WHO = {
    'in': ('in.x', 'in.y * 8'), 'inw': ('in.x', 'in.y * p.w'), 'div': ('t % 32', 't / 32 * 8'), 'divw': ('t % 32', 't / 32 * p.w'), 'quad': ('t / 4', 't % 4 * 8'),
}
FILL = {  # which numbers of a block a thread copies in its eight rounds
    'quads': 'const uint r = t / 4, c = (t & 3) * 8 + e;', 'rows': 'const uint r = t / 32 * 8 + e, c = t % 32;',
    'columns': 'const uint r = t % 32, c = t / 32 * 8 + e;', 'along': 'const uint n = t * 8 + e, r = n / 32, c = n % 32;', 'apart': 'const uint n = t + e * 128, r = n / 32, c = n % 32;',
}
BOUND = {'all': '32', 'left': 'min(32u, p.K - k)', 'given': 'p.bs'}
COND = {'none': '', 'row': 'if (group.y * 32 + row < p.M)', 'column': 'if (group.x * 32 + col < p.N)', 'round': 'if (k + z < p.K)', 'both': 'if (group.y * 32 + row < p.M && group.x * 32 + col < p.N)'}


def kernel(name, real, zero, tables, size, who, fill, bound, cond, words):
    row, col = WHO[who]
    bs = '32' if size == 'c' else 'p.bs'
    A = (lambda r, z: f'a[({r}) * {bs} + ({z})]') if tables[0] == 'r' else (lambda r, z: f'a[({z}) * {bs} + ({r})]')
    B = (lambda z, c: f'b[({z}) * {bs} + ({c})]') if tables[1] == 'r' else (lambda z, c: f'b[({c}) * {bs} + ({z})]')
    ca, cb = 'group.y * 32 + r < p.M && k + c < p.K', 'k + r < p.K && group.x * 32 + c < p.N'
    sa, sb = f"{A('r', 'c')} = A[(group.y * 32 + r) * p.lda + k + c];", f"{B('r', 'c')} = B[(k + r) * p.ldb + group.x * 32 + c];"
    za, zb = f"{A('r', 'c')} = 0;", f"{B('r', 'c')} = 0;"
    each = f'for (uint e = 0; e < 8; e++) {{ {FILL[fill]}'
    if zero == 'first':
        load = f'{each} {za} {zb} if ({ca}) {sa} if ({cb}) {sb} }}'
    elif zero == 'else':
        load = f'{each} if ({ca}) {{ {sa} }} else {{ {za} }} if ({cb}) {{ {sb} }} else {{ {zb} }} }}'
    else:
        load = f'{each} {za} {zb} }} threadgroup_barrier(mem_flags::mem_threadgroup); {each} if ({ca}) {sa} if ({cb}) {sb} }}'
    if words == '8':
        decl, get = f'{real} s[8] = {{}};', 's[x]'
        body = f"for (uint x = 0; x < 8; x++) s[x] += v * {B('z', 'col + x')};"
    else:
        decl, get = f'{real}4 s[2] = {{0, 0}};', 's[x / 4][x & 3]'
        body = f"for (uint x = 0; x < 2; x++) s[x] += v * {real}4({', '.join(B('z', f'col + x * 4 + {i}') for i in range(4))});"
    return f'''kernel void {name}(device const {real} *A [[buffer(0)]], device const {real} *B [[buffer(1)]], device {real} *C [[buffer(2)]], constant P &p [[buffer(3)]],
 uint2 group [[threadgroup_position_in_grid]], uint2 in [[thread_position_in_threadgroup]], uint t [[thread_index_in_threadgroup]]) {{
 threadgroup {real} a[1024], b[1024]; {decl} const uint row = {row}, col = {col};
 for (uint k = 0; k < p.K; k += 32) {{ {load} threadgroup_barrier(mem_flags::mem_threadgroup);
  for (uint z = 0; z < {BOUND[bound]}; z++) {{ {COND[cond]} {{ const {real} v = {A('row', 'z')}; {body} }} }} threadgroup_barrier(mem_flags::mem_threadgroup); }}
 for (uint x = 0; x < 8; x++) {{ const uint i = group.y * 32 + row, q = group.x * 32 + col + x; if (i < p.M && q < p.N) C[i * p.ldc + q] = {get}; }} }}'''


def forms():
    # (the fields that a family does not go through stay at these)
    for real, zero, tables, fill, who, words in itertools.product(('half', 'float'), ('first', 'else', 'two'), ('rr', 'rc', 'cr', 'cc'), FILL, ('in', 'div'), ('8', '4x2')):
        yield real, zero, tables, 'c', who, fill, 'all', 'none', words
    for tables, size, who, bound, cond, words in itertools.product(('rr', 'rc', 'cc'), 'cm', WHO, BOUND, COND, ('8', '4x2')):
        yield 'float', 'first', tables, size, who, 'quads', bound, cond, words


if __name__ == '__main__':
    print(HEAD)
    seen = set()
    for real, zero, tables, size, who, fill, bound, cond, words in forms():
        name = f'p_{real}_{zero}_{tables}{size}_{who}_{fill}_{bound}_{cond}_{words}'
        if name not in seen:
            seen.add(name)
            print(kernel(name, real, zero, tables, size, who, fill, bound, cond, words))
