// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0 AND MIT

/* common.h: what the programs that run Mesa's compiler here share: the GPU, and how NIR is to look. */
#pragma once
#include <stdio.h>
#include "broadcom/common/v3d_device_info.h"
#include "broadcom/compiler/v3d_compiler.h"
#include "broadcom/qpu/qpu_disasm.h"
#include "compiler/nir/nir.h"
#include "compiler/nir/nir_builder.h"

/* A Pi 5's GPU, as v3d_get_device_info() describes it there: 7.1.7, 4 slices of 4 QPUs. With this size of the VPM our draws are right on it. */
static struct v3d_device_info device = {
	.ver = 71, .rev = 7, .compat_rev = 0, .vpm_size = 16384, .qpu_count = 16, .has_accumulators = false,
	.clipper_xy_granularity = 64.0f, .cle_readahead = 1024, .page_size = 4096, .max_render_targets = 8,
};

/* The part of the options in Mesa's v3d_screen.c (MIT, see CREDITS.md) that bears on the few operations used here. */
static const nir_shader_compiler_options options = {
	.compact_arrays = true, .lower_cs_local_id_to_index = true, .lower_to_scalar = true, .has_fsub = true, .has_isub = true,
	.has_imul24 = true, .has_umul24 = true, .has_uclz = true, .lower_mul_high = true, .lower_fdiv = true,
	.divergence_analysis_options = nir_divergence_multiple_workgroup_per_compute_subgroup,
};

static void
message(const char *text, void *data)
{
	fprintf(stderr, "%s\n", text);
}
