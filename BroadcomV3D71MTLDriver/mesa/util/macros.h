// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  macros.h
//  BroadcomV3D71MTLDriver
//
//  Ours, not Mesa's: the few things of Mesa's util/macros.h that its packers of GPU commands use, so that they compile here without
//  the rest of Mesa. See README.txt.
//

#pragma once

#include <assert.h>
#include <stdint.h>

/* The packers check that a value has room in its field. Mesa's drivers end the program where one has not; here that program may be
 * WindowServer, or any that sets a viewport of nonsense. So the first check that fails is noted, for the thread, and whoever packs looks
 * at the note afterwards (BroadcomV3D71Unpacked): what was packed is not for the GPU then, as the value may have run into other fields. */
extern _Thread_local const char *BroadcomV3D71UnpackedWhat;
#undef assert
#define assert(holds) ((holds) ? (void)0 : (void)(BroadcomV3D71UnpackedWhat = BroadcomV3D71UnpackedWhat ? BroadcomV3D71UnpackedWhat : #holds))

#define ALWAYS_INLINE inline __attribute__((always_inline))
#define UNUSED __attribute__((unused))
#define PACKED __attribute__((packed))
#ifdef NDEBUG
#define ASSERTED UNUSED
#else
#define ASSERTED
#endif
#define BITFIELD64_MASK(bits) ((bits) == 64 ? ~0ull : (1ull << (bits)) - 1)
#define CLAMP(value, low, high) ((value) < (low) ? (low) : ((value) > (high) ? (high) : (value)))
