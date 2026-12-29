// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* arguments.h: a kernel for known arguments (v3dc_kernel_options.known) that leaves the very bits which the general one leaves */
#pragma once
#include "compiler/nir/nir.h"
#include "pipeline.h"

/* Numbers that a program gets as uniforms which the compiler does not see through: load_uniform of word ARGUMENTS_WORD + i */
enum { ARGUMENTS_WORD = 0x10000, ARGUMENTS_HELD = 64 };
struct held {
	uint32_t count, words[ARGUMENTS_HELD];
	bool full;                      /* there were more: the program is not to be used */
};

/* For both programs, before the arguments are known */
void arguments_loops(nir_shader *nir);
void arguments_ways(nir_shader *nir, struct held *held);

/* Puts the known contents in. True: the program depends on some of them */
bool arguments_known(nir_shader *nir, const struct v3dc_options *options, struct held *held);

/* Before each nir_opt_constant_folding of the second program from then on: what this processor would work out otherwise than the GPU does is left to the GPU */
void arguments_hold(nir_shader *nir, struct held *held);
