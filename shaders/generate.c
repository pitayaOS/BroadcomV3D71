// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* generate.c: compiles the driver's own GPU programs with Mesa's V3D compiler and prints them as C++. tools/shaders.sh
 * builds and runs it. The uniforms of a program are a list of words the driver must supply, in the order the program reads them. */
#include "common.h"

/* buffer[i] = i * 0x01000193 ^ 0x5a5a5a5a, for every invocation i: each word depends on its place. */
static nir_shader *
store_pattern(void)
{
	nir_builder b = nir_builder_init_simple_shader(MESA_SHADER_COMPUTE, &options, "store_pattern");
	b.shader->info.workgroup_size[0] = 16;
	b.shader->info.workgroup_size[1] = 1;
	b.shader->info.workgroup_size[2] = 1;
	b.shader->info.num_ssbos = 1;
	nir_def *i = nir_channel(&b, nir_load_global_invocation_id(&b, 32), 0);
	nir_def *value = nir_ixor(&b, nir_imul(&b, i, nir_imm_int(&b, 0x01000193)), nir_imm_int(&b, 0x5a5a5a5a));
	nir_store_ssbo(&b, value, nir_imm_int(&b, 0), nir_ishl_imm(&b, i, 2), .write_mask = 1, .align_mul = 4);
	return b.shader;
}

/* buffer[i] = buffer[i + 0x07f00000 / 4]: reads far away from where it writes, for V3DMeasure */
static nir_shader *
copy_words(void)
{
	nir_builder b = nir_builder_init_simple_shader(MESA_SHADER_COMPUTE, &options, "copy_words");
	b.shader->info.workgroup_size[0] = 16;
	b.shader->info.workgroup_size[1] = 1;
	b.shader->info.workgroup_size[2] = 1;
	b.shader->info.num_ssbos = 1;
	nir_def *at = nir_ishl_imm(&b, nir_channel(&b, nir_load_global_invocation_id(&b, 32), 0), 2);
	nir_def *value = nir_load_ssbo(&b, 1, 32, nir_imm_int(&b, 0), nir_iadd_imm(&b, at, 0x07f00000), .align_mul = 4);
	nir_store_ssbo(&b, value, nir_imm_int(&b, 0), at, .write_mask = 1, .align_mul = 4);
	return b.shader;
}

/* Reads buffer[0x400] again and again until it is not 0, which it never is: a job that hangs, for V3DMeasure. It writes nothing. */
static nir_shader *
wait_for_ever(void)
{
	nir_builder b = nir_builder_init_simple_shader(MESA_SHADER_COMPUTE, &options, "wait_for_ever");
	b.shader->info.workgroup_size[0] = 16;
	b.shader->info.workgroup_size[1] = 1;
	b.shader->info.workgroup_size[2] = 1;
	b.shader->info.num_ssbos = 1;
	nir_push_loop(&b);
	{
		nir_def *word = nir_load_ssbo(&b, 1, 32, nir_imm_int(&b, 0), nir_imm_int(&b, 0x1000), .align_mul = 4, .access = ACCESS_VOLATILE);
		nir_break_if(&b, nir_ine_imm(&b, word, 0));
	}
	nir_pop_loop(&b, NULL);
	return b.shader;
}

static int
emit(const struct v3d_compiler *compiler, const char *name, const char *about, nir_shader *s)
{
	NIR_PASS(_, s, nir_lower_compute_system_values, NULL);
	nir_shader_gather_info(s, nir_shader_get_entrypoint(s));
	nir_validate_shader(s, name);
	struct v3d_key key = { 0 };
	struct v3d_prog_data *data = NULL;
	uint32_t bytes = 0;
	uint64_t *code = v3d_compile(compiler, &key, &data, s, message, NULL, 0, 0, &bytes);
	if (code == NULL || bytes == 0) {
		fprintf(stderr, "%s does not compile\n", name);
		return 1;
	}
	if (data->spill_size != 0 || ((struct v3d_compute_prog_data *)data)->shared_size != 0) {
		fprintf(stderr, "%s needs more than the driver supports\n", name);
		return 1;
	}
	printf("\n// %s\nstatic const uint64_t %sCode[] = {\n", about, name);
	for (uint32_t i = 0; i < bytes / 8; i++) {
		const char *text = v3d_qpu_disasm(&device, code[i]);
		printf("    0x%016llx, // %s\n", (unsigned long long)code[i], text);
	}
	printf("};\nstatic const V3DUniform %sUniforms[] = {\n", name);
	for (uint32_t i = 0; i < data->uniforms.count; i++) {
		uint32_t word = data->uniforms.data[i];
		switch (data->uniforms.contents[i]) {
		case QUNIFORM_CONSTANT: printf("    { V3DUniform::kConstant, 0x%08x },\n", word); break;
		case QUNIFORM_WORK_GROUP_BASE: printf("    { V3DUniform::kConstant, 0 }, // the first group is number 0: the driver has no other\n"); break;
		case QUNIFORM_SSBO_OFFSET: 
			if (v3d_unit_data_get_unit(word) != 0) {
				fprintf(stderr, "%s uses more than one buffer\n", name);
				return 1;
			}
			printf("    { V3DUniform::kBufferAddress, %u },\n", v3d_unit_data_get_offset(word));
			break;
		default: fprintf(stderr, "%s: uniform %u of kind %u\n", name, i, data->uniforms.contents[i]); return 1;
		}
	}
	printf("};\nconst V3DProgram %s = {\n    %u, %s, %sCode, %u, %sUniforms, %u,\n};\n", name, data->threads, data->single_seg ? "true" : "false",
	    name, bytes / 8, name, data->uniforms.count);
	return 0;
}

int
main(void)
{
	glsl_type_singleton_init_or_ref();
	const struct v3d_compiler *compiler = v3d_compiler_init(&device, 0);
	printf("// Copyright 2026 Alex Garcia\n// SPDX-License-Identifier: Apache-2.0\n\n// Made by tools/shaders.sh with the V3D compiler of Mesa %s. Do not edit.\n#include \"V3DProgram.h\"\n", MESA_VERSION_TEXT);
	return emit(compiler, "v3dStorePattern", "buffer[i] = i * 0x01000193 ^ 0x5a5a5a5a for every invocation i, 16 in a group.", store_pattern())
		|| emit(compiler, "v3dCopyWords", "buffer[i] = buffer[i + 0x07f00000 / 4] for every invocation i, 16 in a group.", copy_words())
		|| emit(compiler, "v3dWaitForEver", "Until buffer[0x400] is not 0, 16 in a group.", wait_for_ever());
}
