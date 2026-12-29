/* Copyright 2026 Alex Garcia
 * SPDX-License-Identifier: Apache-2.0 */

/* The bytes of LLVM's constants. */

#include "own_memory.h"

#include <string.h>

/* Bits of a scalar in memory; 0: not a scalar that is supported */
static unsigned
scalar_bits(const struct own_layout *layout, LLVMTypeRef type)
{
   switch (LLVMGetTypeKind(type)) {
   case LLVMIntegerTypeKind: {
      const unsigned bits = LLVMGetIntTypeWidth(type);
      return bits <= 64 ? bits : 0;
   }
   case LLVMHalfTypeKind:
   case LLVMBFloatTypeKind:
      return 16;
   case LLVMFloatTypeKind:
      return 32;
   case LLVMDoubleTypeKind:
      return 64;
   case LLVMPointerTypeKind: {
      const uint64_t bytes = layout->size_of(layout->context, type);
      return bytes <= 8 ? bytes * 8 : 0;
   }
   default:
      return 0;
   }
}

/* The bits of a scalar that is not null. A float is asked for as an integer: as a double it could lose what a NaN carries. */
static bool
scalar_value(LLVMValueRef constant, unsigned bits, uint64_t *value)
{
   if (LLVMIsAConstantFP(constant)) {
      LLVMContextRef context = LLVMGetTypeContext(LLVMTypeOf(constant));
      constant = LLVMConstBitCast(constant, LLVMIntTypeInContext(context, bits));
   }
   if (!LLVMIsAConstantInt(constant))
      return false;
   *value = LLVMConstIntGetZExtValue(constant);
   return true;
}

static void
put_bits(uint8_t *out, uint64_t at, uint64_t value, unsigned bits)
{
   for (unsigned done = 0; done < bits;) {
      const unsigned shift = (at + done) % 8, now = MIN2(8 - shift, bits - done);
      out[(at + done) / 8] |= ((value >> done) & ((1u << now) - 1)) << shift;
      done += now;
   }
}

/* `out` is all zero before, and has room for the type. */
static bool
put(const struct own_layout *layout, LLVMValueRef constant, uint8_t *out)
{
   LLVMTypeRef type = LLVMTypeOf(constant);
   const LLVMTypeKind kind = LLVMGetTypeKind(type);
   const unsigned bits = scalar_bits(layout, type);

   if (kind != LLVMStructTypeKind && kind != LLVMArrayTypeKind && kind != LLVMVectorTypeKind && bits == 0)
      return false;

   /* A cast changes no bit. Elements that are not whole bytes would have to be put together anew: LLVM does that itself where it can. */
   if (LLVMIsAConstantExpr(constant)) {
      if (LLVMGetConstOpcode(constant) != LLVMBitCast)
         return false;
      LLVMValueRef from = LLVMGetOperand(constant, 0);
      LLVMTypeRef types[2] = { type, LLVMTypeOf(from) };
      for (unsigned i = 0; i < 2; i++) {
         LLVMTypeRef one = LLVMGetTypeKind(types[i]) == LLVMVectorTypeKind ? LLVMGetElementType(types[i]) : types[i];
         if (scalar_bits(layout, one) == 0 || scalar_bits(layout, one) % 8 != 0)
            return false;
      }
      return put(layout, from, out);
   }

   if (kind == LLVMStructTypeKind) {
      const unsigned count = LLVMCountStructElementTypes(type);
      for (unsigned i = 0; i < count; i++) {
         LLVMValueRef field = LLVMGetAggregateElement(constant, i);
         if (!field || !put(layout, field, out + layout->offset_in(layout->context, type, i)))
            return false;
      }
      return true;
   }

   if (kind == LLVMArrayTypeKind || kind == LLVMVectorTypeKind) {
      const bool is_array = kind == LLVMArrayTypeKind;
      LLVMTypeRef element = LLVMGetElementType(type);
      const uint64_t count = is_array ? LLVMGetArrayLength2(type) : LLVMGetVectorSize(type);
      const unsigned element_bits = scalar_bits(layout, element);
      const uint64_t stride = is_array ? layout->size_of(layout->context, element) : 0;
      if (count == 0)
         return true;
      if (is_array ? stride == 0 : element_bits == 0)
         return false;

      /* Plain numbers in one piece: LLVM has them as they are, in this machine's order, which is little end first as well. */
      if (UTIL_ARCH_LITTLE_ENDIAN && LLVMIsAConstantDataSequential(constant) && element_bits % 8 == 0 && (!is_array || stride * 8 == element_bits)) {
         size_t length = 0;
         const char *raw = LLVMGetRawDataValues(constant, &length);
         if (length == count * element_bits / 8) {
            memcpy(out, raw, length);
            return true;
         }
      }
      for (uint64_t i = 0; i < count; i++) {
         LLVMValueRef one = LLVMGetAggregateElement(constant, i);
         uint64_t value = 0;
         if (!one)
            return false;
         if (is_array) {
            if (!put(layout, one, out + i * stride))
               return false;
         } else if (element_bits % 8 == 0) {
            if (!put(layout, one, out + i * element_bits / 8))
               return false;
         } else if (!LLVMIsUndef(one)) {
            /* A vector's elements lie side by side without a gap, bit by bit. */
            if (!scalar_value(one, element_bits, &value))
               return false;
            put_bits(out, i * element_bits, value, element_bits);
         }
      }
      return true;
   }

   uint64_t value = 0;
   if (!LLVMIsUndef(constant) && !LLVMIsNull(constant) && !scalar_value(constant, bits, &value))
      return false;
   put_bits(out, 0, value, bits);
   return true;
}

bool
own_bytes_of(const struct own_layout *layout, LLVMValueRef constant, uint8_t *out, uint64_t room)
{
   if (!LLVMIsConstant(constant))
      return false;
   const uint64_t size = layout->size_of(layout->context, LLVMTypeOf(constant));
   if (size > room)
      return false;
   memset(out, 0, size);
   return put(layout, constant, out);
}
