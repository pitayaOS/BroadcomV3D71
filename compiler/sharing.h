// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* sharing.h: lookups in which several lanes would get the same thing, made one for several of them */
#pragma once
#include "compiler/nir/nir.h"

/* What 16 lanes write to threadgroup memory and read back themselves, handed from lane to lane; `most`: words that a lane may keep for it, UINT_MAX: all. Before
 * join_lookups(). How many words tables have that went altogether; 0: it changed nothing */
unsigned keep_own(nir_shader *s, unsigned most);

/* Reads of threadgroup memory and of buffers side by side become one, where a lookup brings them all */
bool join_lookups(nir_shader *s);

/* For a kernel whose short loops are written out, after join_lookups(). True: it changed something */
/* `leave`: not those at places that all lanes have alike, which may come in a stream of uniforms instead (item 44 of Mesa's patch); `streams`: or NULL: there are at least four words of
 * them, and something was shared; `filters`: rows and taps too; `joined`: some were; `masks`: something was shared and some bits of a number with bits of the lanes' and in common were
 * looked into for it */
bool share_lookups(nir_shader *s, bool leave, bool filters, bool *joined, bool *masks, bool *streams);

/* Two writes to threadgroup memory of a number for each lane, one lane beside the other, are one. After share_lookups() */
bool pack_stores(nir_shader *s);

/* What a loop works out from the number of its round alone, for 16 rounds at once, a lane for each. After share_lookups() */
bool count_rounds_ahead(nir_shader *s);

/* Tables in threadgroup memory with rows and columns exchanged, where neighbours then use neighbours. Before join_lookups() */
bool turn_tables(nir_shader *s);
bool halve_tables(nir_shader *s);

/* Divisions of numbers below 2^24 without the long way for all of 32 bits. `size`: of a threadgroup; `offsets`: air_function's; `places`: or NULL; true: the program counts on
 * V3DC_MOST_PLACES, with what `offsets` adds */
bool divide_small(nir_shader *s, const uint16_t size[3], unsigned offsets, bool *places);
