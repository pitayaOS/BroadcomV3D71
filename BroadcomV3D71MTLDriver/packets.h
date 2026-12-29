// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  packets.h
//
//  One line writes one command, or one record, for the V3D 7.1:
//
//      put_command(list, FLUSH);
//      put_command(list, CLIP_WINDOW, .clip_window_width_in_pixels = width, .clip_window_height_in_pixels = height);
//      put_record(list, TEXTURE_SHADER_STATE, .image_width = 64, .image_height = 64, .texture_base_pointer = address);
//
//  The names of commands, records and fields are those of Mesa's cle/v3d_packet_v71_pack.h, without the V3D71_ in front. A field that is
//  not named has the first value that this header gives it, or 0. A command starts with its number, a record has none; the wrong one of
//  the two words does not compile, since the GPU would run a record's bytes as commands.
//
//  To know when using it:
//  - place(list, bytes, count) has to be declared where a form is used.
//  - `list` and each value are evaluated once. In which order, C leaves open: no value should count on what another one does.
//  - Write each value with its field's name. C puts a value without a name into the field after the last one, and says nothing.
//  - The compiler warns of a field named twice, and also of naming .opcode, .sub_id, .id or .id0: these say which command it is.
//  - A value too large for its field is noted by the assert() of util/macros.h, as with the header alone. The bytes are placed all the same.
//  - GPU addresses are plain numbers of 32 bits. Where bits of a flag share the address's lowest byte, the address has to have zeros there.
//  - putFields is the name of a variable inside; a value cannot use a variable of that name of its own.
//  - Include this file in place of the generated header, which is then there too.
//

#pragma once

#include <math.h>
#include <stdint.h>

#ifdef V3D71_PACK_H
#error "Include packets.h in place of cle/v3d_packet_v71_pack.h, not after it"
#endif

// What the generated header asks of whoever includes it: the type of an address, and how to make a number of it.
#define __gen_user_data void
#define __gen_address_type uint32_t
#define __gen_address_offset(address) (*(address))
#define __gen_emit_reloc(data, address) ((void)(data), (void)(address))

// The generated header rounds fixed-point fields with llroundf(), which clang leaves for run time even where it knows the number. roundf()
// rounds the same way, halves away from zero, and clang does that one while compiling. Numbers that it does not know take llroundf().
static inline __attribute__((always_inline)) long long putRounded(float value)
{
    if (__builtin_constant_p(value) && value > -0x1p31f && value < 0x1p31f)
        return (long long)roundf(value);
    return llroundf(value);
}
#define llroundf putRounded

// Its packing functions all have a parameter `data`, which only those with an address use.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunused-parameter"
#include "cle/v3d_packet_v71_pack.h"
#pragma clang diagnostic pop
#undef llroundf

/// Writes a command: put_command(list, NAME, .field = value, ...);
#define put_command(list, NAME, ...)                                                                                       \
    do {                                                                                                                   \
        _Static_assert(PUT_IS_NUMBER(V3D71_##NAME##_opcode), #NAME " is not a command: a record goes with put_record");    \
        PUT_PACKED(list, V3D71_##NAME, V3D71_##NAME##_header, V3D71_##NAME##_length, V3D71_##NAME##_pack, __VA_ARGS__);    \
    } while (0)

/// Writes a record that a command or a shader points to: put_record(list, NAME, .field = value, ...);
#define put_record(list, NAME, ...)                                                                                        \
    do {                                                                                                                   \
        _Static_assert(!PUT_IS_NUMBER(V3D71_##NAME##_opcode), #NAME " is not a record: a command goes with put_command");  \
        PUT_PACKED(list, V3D71_##NAME, V3D71_##NAME##_header, V3D71_##NAME##_length, V3D71_##NAME##_pack, __VA_ARGS__);    \
    } while (0)

// From here on: only for the two above.

// The packing function is inlined at each use, as clang by itself calls the larger ones and then packs known numbers at run time. The fields
// have a statement of their own, so that this does not hold for functions which the values call.
#define PUT_PACKED(list, type, first, length, pack, ...)                                                                   \
    const struct type putFields = {PUT_WITH_COMMA(first) __VA_ARGS__};                                                     \
    uint8_t putPacked[length];                                                                                             \
    [[clang::always_inline]] pack((void *)0, putPacked, &putFields);                                                       \
    place(list, putPacked, length)

// Most records have no first values, and a comma after nothing would not compile.
#define PUT_WITH_COMMA(...) __VA_OPT__(__VA_ARGS__, )

// V3D71_..._opcode is a number of at most three digits where the header defines it; elsewhere it stays the long name that it is.
#define PUT_IS_NUMBER(opcode) (sizeof(PUT_TEXT(opcode)) <= sizeof("255"))
#define PUT_TEXT(...) #__VA_ARGS__
