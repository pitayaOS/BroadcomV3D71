/* Copyright 2026 Alex Garcia
 * SPDX-License-Identifier: Apache-2.0 */

/* Why it is done as it is: SOURCES.md. */

#include "own_words.h"

void
own_words_fill(nir_builder *b, nir_variable *words, const uint8_t *bytes, uint32_t count)
{
   const nir_cursor start = nir_before_impl(b->impl);
   const bool at_start = nir_cursors_equal(b->cursor, start);
   nir_builder first = nir_builder_at(start);
   for (uint32_t at = 0; at < count; at += 4) {
      uint32_t word = 0;
      for (uint32_t i = at; i < MIN2(at + 4, count); i++)
         word |= (uint32_t)bytes[i] << (8 * (i - at));
      nir_store_array_var_imm(&first, words, at / 4, nir_imm_int(&first, word), 1);
   }
   /* Who builds at the very start goes on behind the stores, or would read before them. */
   if (at_start)
      b->cursor = first.cursor;
}

void
own_words_store(nir_builder *b, nir_variable *words, nir_def *at, nir_def *value, unsigned bits)
{
   const uint32_t part = BITFIELD_MASK(bits);
   const nir_scalar place = nir_scalar_resolved(at, 0);
   unsigned byte;
   nir_def *index, *others, *moved;

   assert(bits == 8 || bits == 16);
   index = nir_scalar_is_const(place) ? nir_imm_int(b, nir_scalar_as_uint(place) / 4) : nir_ushr_imm(b, at, 2);
   if (nir_scalar_is_const(place))
      byte = nir_scalar_as_uint(place) % 4;
   else if (!nir_mod_analysis(place, nir_type_uint, 4, &byte))
      byte = 4;

   if (byte < 4) {
      /* Which part of its word it is is known. */
      others = nir_imm_int(b, ~(part << (8 * byte)));
      moved = 8 * byte + bits == 32 ? value : nir_iand_imm(b, value, part);
      moved = nir_ishl_imm(b, moved, 8 * byte);
   } else {
      nir_def *shift = nir_ishl_imm(b, at, 3); /* of a shift's count only the low five bits matter */
      others = nir_inot(b, nir_ishl(b, nir_imm_int(b, part), shift));
      moved = nir_ishl(b, nir_iand_imm(b, value, part), shift);
   }
   nir_deref_instr *word = nir_build_deref_array(b, nir_build_deref_var(b, words), index);
   nir_store_deref(b, word, nir_ior(b, nir_iand(b, nir_load_deref(b, word), others), moved), 1);
}
