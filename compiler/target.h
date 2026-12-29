// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0 AND MIT

/* target.h: the GPU that the compiler compiles for, and how Mesa's NIR is to look for it. The two tables are those of Mesa's v3d_device_info.c and v3d_screen.c, under the MIT licence: see CREDITS.md. */
#pragma once
#include "broadcom/common/v3d_device_info.h"
#include "compiler/nir/nir.h"

/* A Pi 5's GPU, as Mesa's v3d_get_device_info() describes it there: V3D 7.1.7, 4 slices of 4 QPUs, 64 KiB
 * for vertices on their way (the kext reads the same from the GPU: V3DIdentity.cpp) */
static const struct v3d_device_info air_device = {
	.ver = 71, .rev = 7, .compat_rev = 0, .vpm_size = 65536, .qpu_count = 16, .has_accumulators = false,
	.clipper_xy_granularity = 64.0f, .cle_readahead = 1024, .page_size = 4096, .max_render_targets = 8,
};

/* What Mesa's own driver for this GPU asks of NIR (v3d_screen.c, for V3D 7.1) */
static const nir_shader_compiler_options air_options = {
	.compact_arrays = true, .lower_uadd_sat = true, .lower_usub_sat = true, .lower_iadd_sat = true, .lower_extract_byte = true,
	.lower_extract_word = true, .lower_insert_byte = true, .lower_insert_word = true, .lower_bitfield_insert = true,
	.lower_bitfield_extract = true, .lower_bitfield_extract16 = true, .lower_bitfield_extract8 = true, .lower_bitfield_reverse = true,
	.lower_bit_count = true, .lower_cs_local_id_to_index = true, .lower_ffract = true, .lower_fmod = true, .lower_pack_unorm_2x16 = true,
	.lower_pack_snorm_2x16 = true, .lower_pack_unorm_4x8 = true, .lower_pack_snorm_4x8 = true, .lower_unpack_unorm_4x8 = true,
	.lower_unpack_snorm_4x8 = true, .lower_unpack_unorm_2x16 = true, .lower_unpack_snorm_2x16 = true, .lower_pack_half_2x16 = true, .lower_unpack_half_2x16 = true, .lower_pack_32_2x16 = true,
	.lower_pack_32_2x16_split = true, .lower_unpack_32_2x16_split = true, .lower_fdiv = true, .lower_find_lsb = true, .lower_flrp32 = true,
	.lower_fpow = true, .lower_fsqrt = true, .lower_ifind_msb = true, .lower_isign = true, .lower_hadd = true, .lower_fisnormal = true,
	.lower_mul_high = true, .lower_wpos_pntc = true, .lower_to_scalar = true, .lower_interpolate_at = true, .lower_fquantize2f16 = true,
	.lower_ufind_msb = true, .lower_uadd_carry = true, .lower_usub_borrow = true, .has_fsub = true, .has_isub = true, .has_uclz = true,
	.has_imul24 = true, .has_umul24 = true, .divergence_analysis_options = nir_divergence_multiple_workgroup_per_compute_subgroup,
	.max_unroll_iterations = 16, .max_samples = 4, .force_indirect_unrolling_sampler = true, .scalarize_ddx = true,
	.max_varying_expression_cost = 4,
	.lower_int64_options = nir_lower_bcsel64 | nir_lower_bit_count64 | nir_lower_conv64 | nir_lower_divmod64 | nir_lower_iabs64
		| nir_lower_iadd64 | nir_lower_icmp64 | nir_lower_imul_2x32_64 | nir_lower_imul64 | nir_lower_ineg64 | nir_lower_logic64
		| nir_lower_minmax64 | nir_lower_shift64 | nir_lower_ufind_msb64 | nir_lower_imul_high64 | nir_lower_isign64
		| nir_lower_extract64 | nir_lower_find_lsb64 | nir_lower_bitfield_reverse64 | nir_lower_bitfield_extract64,
};
