// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* triangle.c: prints, as C++, all the GPU needs to draw one triangle: the programs, compiled by Mesa, and the command lists, packed
 * with Mesa's own packers. The order and the values of the packets follow Mesa's v3dx_draw.c, v3dx_emit.c and v3dx_rcl.c for V3D 7.1.
 *
 * Every address is fixed, so nothing is left for the driver to fill in. A scene's memory, from `base`:
 *   commands, programs, uniforms, vertices   16 KiB, ready made
 *   tile state, then tile lists              the binner's */
#include "common.h"
#include "broadcom/common/v3d_limits.h"
#include "broadcom/common/v3d_util.h"
#include "util/u_math.h"

#include "../BroadcomV3D71MTLDriver/packets.h" /* put_command() and put_record(), which write with place() */

enum { IMAGE = 0x4000, TILE = 64, READAHEAD = 1024 };

struct scene {
	const char *name, *about;
	uint32_t base, target, width, height, stride;
	uint8_t image[IMAGE];
	uint32_t used;
};

static uint32_t
place_at(struct scene *s, const void *data, uint32_t bytes, uint32_t alignment)
{
	uint32_t at = align(s->used, alignment);
	assert(at + bytes <= IMAGE);
	if (data != NULL)
		memcpy(s->image + at, data, bytes);
	s->used = at + bytes;
	return s->base + at;
}

#define place(s, data, bytes) ((void)place_at(s, data, bytes, 1))
#define here(s) ((s)->base + (s)->used)

static unsigned
slots(const struct glsl_type *type, bool bindless)
{
	return glsl_count_attribute_slots(type, false);
}

/* in: position and colour of a vertex; out: the same */
static nir_shader *
vertex_program(void)
{
	nir_builder b = nir_builder_init_simple_shader(MESA_SHADER_VERTEX, &options, "triangle_vertex");
	nir_variable *position = nir_create_variable_with_location(b.shader, nir_var_shader_in, VERT_ATTRIB_GENERIC0, glsl_vec4_type());
	nir_variable *color = nir_create_variable_with_location(b.shader, nir_var_shader_in, VERT_ATTRIB_GENERIC1, glsl_vec4_type());
	nir_store_var(&b, nir_create_variable_with_location(b.shader, nir_var_shader_out, VARYING_SLOT_POS, glsl_vec4_type()), nir_load_var(&b, position), 0xf);
	nir_store_var(&b, nir_create_variable_with_location(b.shader, nir_var_shader_out, VARYING_SLOT_VAR0, glsl_vec4_type()), nir_load_var(&b, color), 0xf);
	return b.shader;
}

static nir_shader *
fragment_program(void)
{
	nir_builder b = nir_builder_init_simple_shader(MESA_SHADER_FRAGMENT, &options, "triangle_fragment");
	nir_variable *color = nir_create_variable_with_location(b.shader, nir_var_shader_in, VARYING_SLOT_VAR0, glsl_vec4_type());
	color->data.interpolation = INTERP_MODE_SMOOTH;
	nir_store_var(&b, nir_create_variable_with_location(b.shader, nir_var_shader_out, FRAG_RESULT_DATA0, glsl_vec4_type()), nir_load_var(&b, color), 0xf);
	NIR_PASS(_, b.shader, nir_lower_io, nir_var_shader_in | nir_var_shader_out, slots, (nir_lower_io_options)0);
	return b.shader;
}

struct program {
	uint64_t *code;
	uint32_t bytes;
	struct v3d_prog_data *data;
	uint32_t at, uniforms;
};

static struct program
compile(const struct v3d_compiler *compiler, struct v3d_key *key, nir_shader *s)
{
	struct program p = { 0 };
	nir_shader_gather_info(s, nir_shader_get_entrypoint(s));
	nir_validate_shader(s, "before the compiler");
	p.code = v3d_compile(compiler, key, &p.data, s, message, NULL, 0, 0, &p.bytes);
	if (p.code == NULL || p.bytes == 0 || p.data->spill_size != 0) {
		fprintf(stderr, "%s does not compile\n", s->info.name);
		exit(1);
	}
	return p;
}

/* Where x = -1 to 1, y = -1 to 1 is the whole picture, y down, and z = 0 to 1 the depth */
static void
place_program(struct scene *s, struct program *p)
{
	p->at = place_at(s, p->code, p->bytes, 8);
	place_at(s, NULL, V3D_QPU_PREFETCH_PAD, 1);
	uint32_t words[64];
	assert(p->data->uniforms.count <= ARRAY_SIZE(words));
	for (uint32_t i = 0; i < p->data->uniforms.count; i++) {
		switch (p->data->uniforms.contents[i]) {
		case QUNIFORM_CONSTANT: words[i] = p->data->uniforms.data[i]; break;
		case QUNIFORM_VIEWPORT_X_SCALE: words[i] = fui(s->width / 2.0f * device.clipper_xy_granularity); break;
		case QUNIFORM_VIEWPORT_Y_SCALE: words[i] = fui(s->height / 2.0f * device.clipper_xy_granularity); break;
		case QUNIFORM_VIEWPORT_Z_SCALE: words[i] = fui(1.0f); break;
		case QUNIFORM_VIEWPORT_Z_OFFSET: words[i] = fui(0.0f); break;
		default: fprintf(stderr, "uniform %u of kind %u\n", i, p->data->uniforms.contents[i]); exit(1);
		}
	}
	p->uniforms = place_at(s, words, 4 * p->data->uniforms.count, 4);
}

static void
disassemble(const char *name, const struct program *p)
{
	printf("//\n// %s, %u threads:\n", name, p->data->threads);
	for (uint32_t i = 0; i < p->bytes / 8; i++)
		printf("//   %s\n", v3d_qpu_disasm(&device, p->code[i]));
}

static void
draw(struct scene *s, struct program vertex_bin, struct program vertex, struct program fragment)
{
	const struct v3d_vs_prog_data *cs = (void *)vertex_bin.data, *vs = (void *)vertex.data;
	const struct v3d_fs_prog_data *fs = (void *)fragment.data;
	const uint32_t tiles_x = DIV_ROUND_UP(s->width, TILE), tiles_y = DIV_ROUND_UP(s->height, TILE);
	uint32_t lists_bytes, state_bytes;
	v3d_tile_alloc_sizes(1, tiles_x, tiles_y, 1, 4096, &lists_bytes, &state_bytes);
	const uint32_t state = s->base + IMAGE, lists = align(state + state_bytes, 4096);

	place_program(s, &vertex_bin);
	place_program(s, &vertex);
	place_program(s, &fragment);
	static const float corners[3][8] = {    /* x y z w, r g b a */
		{  0.00f, -0.75f, 0.5f, 1.0f,  1.0f, 0.0f, 0.0f, 1.0f },
		{  0.75f,  0.75f, 0.5f, 1.0f,  0.0f, 1.0f, 0.0f, 1.0f },
		{ -0.75f,  0.75f, 0.5f, 1.0f,  0.0f, 0.0f, 1.0f, 1.0f },
	};
	const uint32_t vertices = place_at(s, corners, sizeof(corners), 16);

	/* The shader record, and its two attributes right after */
	struct vpm_config vpm_bin, vpm;
	if (!v3d_compute_vpm_config(&device, (void *)cs, (void *)vs, NULL, NULL, &vpm_bin, &vpm))
		exit(1);
	place_at(s, NULL, 0, 32);
	const uint32_t record = here(s);
#define RECORD_FIELDS \
	    .enable_clipping = true, \
	    .fragment_shader_does_z_writes = fs->writes_z, \
	    .turn_off_early_z_test = fs->disable_ez, \
	    .fragment_shader_uses_real_pixel_centre_w_in_addition_to_centroid_w2 = fs->uses_center_w, \
	    .any_shader_reads_hardware_written_primitive_id = fs->uses_pid, \
	    .insert_primitive_id_as_first_varying_to_fragment_shader = fs->uses_pid, \
	    .do_scoreboard_wait_on_first_thread_switch = fs->lock_scoreboard_on_first_thrsw, \
	    .disable_implicit_point_line_varyings = !fs->uses_implicit_point_line_varyings, \
	    .number_of_varyings_in_fragment_shader = fs->num_inputs, \
	    .coordinate_shader_code_address = vertex_bin.at, .vertex_shader_code_address = vertex.at, .fragment_shader_code_address = fragment.at, \
	    .coordinate_shader_uniforms_address = vertex_bin.uniforms, .vertex_shader_uniforms_address = vertex.uniforms, \
	    .fragment_shader_uniforms_address = fragment.uniforms, \
	    .coordinate_shader_input_vpm_segment_size = cs->vpm_input_size, .vertex_shader_input_vpm_segment_size = vs->vpm_input_size, \
	    .coordinate_shader_output_vpm_segment_size = cs->vpm_output_size, .vertex_shader_output_vpm_segment_size = vs->vpm_output_size, \
	    .min_coord_shader_input_segments_required_in_play = vpm_bin.As, .min_vertex_shader_input_segments_required_in_play = vpm.As, \
	    .min_coord_shader_output_segments_required_in_play_in_addition_to_vcm_cache_size = vpm_bin.Ve, \
	    .min_vertex_shader_output_segments_required_in_play_in_addition_to_vcm_cache_size = vpm.Ve, \
	    .coordinate_shader_4_way_threadable = cs->base.threads == 4, .vertex_shader_4_way_threadable = vs->base.threads == 4, \
	    .fragment_shader_4_way_threadable = fs->base.threads == 4, \
	    .coordinate_shader_start_in_final_thread_section = cs->base.single_seg, .vertex_shader_start_in_final_thread_section = vs->base.single_seg, \
	    .fragment_shader_start_in_final_thread_section = fs->base.single_seg
	put_record(s, GL_SHADER_STATE_RECORD, RECORD_FIELDS);
	/* The GPU of later Pi 5s and of the CM5 (V3D 7.1.10) has the same record with its fields in other places. As v3dvx_pipeline.c asks for it: from revision 10 on */
	struct V3D71_GL_SHADER_STATE_RECORD_DRAW_INDEX later_ = { RECORD_FIELDS };
	uint32_t later[V3D71_GL_SHADER_STATE_RECORD_DRAW_INDEX_length / 4];
	assert(sizeof(later) == V3D71_GL_SHADER_STATE_RECORD_length && sizeof(later) == 32);
	V3D71_GL_SHADER_STATE_RECORD_DRAW_INDEX_pack(NULL, (uint8_t *)later, &later_);
#undef RECORD_FIELDS
	assert(cs->vattr_sizes[0] != 0);        /* GFXH-930: the binner must read an attribute */
	for (int i = 0; i < 2; i++)
		put_record(s, GL_SHADER_STATE_ATTRIBUTE_RECORD, .address = vertices + 16 * i, .type = ATTRIBUTE_FLOAT, .vec_size = 0 /* 4 */,
		    .number_of_values_read_by_coordinate_shader = cs->vattr_sizes[i], .number_of_values_read_by_vertex_shader = vs->vattr_sizes[i],
		    .stride = sizeof(corners[0]), .maximum_index = 0xffffff);

	/* The binner's list: which triangles touch which tile */
	place_at(s, NULL, 0, 32);
	const uint32_t bin = here(s);
	put_command(s, NUMBER_OF_LAYERS, .number_of_layers = 1);
	put_command(s, TILE_BINNING_MODE_CFG, .width_in_pixels = s->width, .height_in_pixels = s->height,
	    .log2_tile_width = TILE_WIDTH_64_PIXELS, .log2_tile_height = TILE_HEIGHT_64_PIXELS,
	    .tile_allocation_initial_block_size = V3D_TILE_ALLOC_INITIAL_BLOCK_SIZE_ENUM,
	    .tile_allocation_block_size = V3D_TILE_ALLOC_OVERFLOW_BLOCK_SIZE_ENUM);
	put_command(s, FLUSH_VCD_CACHE);
	put_command(s, OCCLUSION_QUERY_COUNTER);
	put_command(s, START_TILE_BINNING);
	put_command(s, CLIP_WINDOW, .clip_window_width_in_pixels = s->width, .clip_window_height_in_pixels = s->height);
	put_command(s, CFG_BITS, .enable_forward_facing_primitive = true, .enable_reverse_facing_primitive = true,
	    .depth_test_function = V3D_COMPARE_FUNC_ALWAYS, .line_rasterization = V3D_LINE_RASTERIZATION_DIAMOND_EXIT,
	    .z_clipping_mode = V3D_Z_CLIP_MODE_ZERO_TO_ONE);
	put_command(s, POINT_SIZE, .point_size = 1.0f);
	put_command(s, LINE_WIDTH, .line_width = 1.0f);
	put_command(s, CLIPPER_XY_SCALING, .viewport_half_width_in_1_64th_of_pixel = s->width / 2.0f * 64.0f,
	    .viewport_half_height_in_1_64th_of_pixel = s->height / 2.0f * 64.0f);
	put_command(s, CLIPPER_Z_SCALE_AND_OFFSET, .viewport_z_scale_zc_to_zs = 1.0f, .viewport_z_offset_zc_to_zs = 0.0f);
	put_command(s, CLIPPER_Z_MIN_MAX_CLIPPING_PLANES, .minimum_zw = 0.0f, .maximum_zw = 1.0f);
	put_command(s, VIEWPORT_OFFSET, .fine_x = s->width / 2.0f, .fine_y = s->height / 2.0f);
	put_command(s, BLEND_ENABLES, .mask = 0);
	put_command(s, COLOR_WRITE_MASKS, .mask = 0);   /* ones would keep a channel from being written */
	put_command(s, BLEND_CONSTANT_COLOR);
	put_command(s, ZERO_ALL_FLAT_SHADE_FLAGS);
	put_command(s, ZERO_ALL_NON_PERSPECTIVE_FLAGS);
	put_command(s, ZERO_ALL_CENTROID_FLAGS);
	put_command(s, TRANSFORM_FEEDBACK_SPECS, .enable = false);
	put_command(s, OCCLUSION_QUERY_COUNTER);
	put_command(s, SAMPLE_STATE, .coverage = 1.0f, .mask = 0xf);
	put_command(s, VCM_CACHE_SIZE, .number_of_16_vertex_batches_for_binning = vpm_bin.Vc, .number_of_16_vertex_batches_for_rendering = vpm.Vc);
	put_command(s, GL_SHADER_STATE, .address = record, .number_of_attribute_arrays = 2);
	put_command(s, VERTEX_ARRAY_PRIMS, .mode = V3D_PRIM_TRIANGLES, .length = 3, .index_of_first_vertex = 0);
	put_command(s, FLUSH);
	const uint32_t bin_end = here(s);

	/* What is done for each tile; the renderer's list has only pointers to it */
	place_at(s, NULL, 0, 32);
	const uint32_t tile = here(s);
	put_command(s, TILE_COORDINATES_IMPLICIT);
	put_command(s, END_OF_LOADS);
	put_command(s, PRIM_LIST_FORMAT, .primitive_type = LIST_TRIANGLES);
	put_command(s, SET_INSTANCEID, .instance_id = 0);
	put_command(s, BRANCH_TO_IMPLICIT_TILE_LIST);
	put_command(s, STORE_TILE_BUFFER_GENERAL, .buffer_to_store = RENDER_TARGET_0, .address = s->target, .output_image_format = V3D_OUTPUT_IMAGE_FORMAT_RGBA8,
	    .r_b_swap = true, .memory_format = V3D_MEMORY_FORMAT_RASTER, .height_in_ub_or_stride = s->stride,
	    .decimate_mode = V3D_DECIMATE_MODE_SAMPLE_0);
	put_command(s, CLEAR_RENDER_TARGETS);
	put_command(s, END_OF_TILE_MARKER);
	put_command(s, RETURN_FROM_SUB_LIST);
	const uint32_t tile_end = here(s);

	/* The renderer's list */
	place_at(s, NULL, 0, 32);
	const uint32_t render = here(s);
	put_command(s, TILE_RENDERING_MODE_CFG_COMMON, .image_width_pixels = s->width, .image_height_pixels = s->height, .number_of_render_targets = 1,
	    .early_z_disable = true, .log2_tile_width = TILE_WIDTH_64_PIXELS, .log2_tile_height = TILE_HEIGHT_64_PIXELS);
	put_command(s, TILE_RENDERING_MODE_CFG_RENDER_TARGET_PART1, .clear_color_low_bits = 0xff403020 /* A B G R */, .internal_bpp = V3D_INTERNAL_BPP_32,
	    .internal_type_and_clamping = V3D_RENDER_TARGET_TYPE_CLAMP_8, .stride = v3d_compute_rt_row_row_stride_128_bits(TILE, 1));
	put_command(s, TILE_RENDERING_MODE_CFG_ZS_CLEAR_VALUES, .z_clear_value = 1.0f);
	put_command(s, TILE_LIST_INITIAL_BLOCK_SIZE, .use_auto_chained_tile_lists = true,
	    .size_of_first_block_in_chained_tile_lists = V3D_TILE_ALLOC_INITIAL_BLOCK_SIZE_ENUM);
	put_command(s, MULTICORE_RENDERING_TILE_LIST_SET_BASE, .address = lists);
	uint32_t w = 1, h = 1, across, down;
	for (;;) {
		across = DIV_ROUND_UP(tiles_x, w);
		down = DIV_ROUND_UP(tiles_y, h);
		if (across < V3D_MAX_SUPERTILES && down < V3D_MAX_SUPERTILES && across * down <= V3D_MAX_SUPERTILES)
			break;
		if (w < h)
			w++;
		else
			h++;
	}
	put_command(s, MULTICORE_RENDERING_SUPERTILE_CFG, .number_of_bin_tile_lists = 1, .total_frame_width_in_tiles = tiles_x,
	    .total_frame_height_in_tiles = tiles_y, .supertile_width_in_tiles = w, .supertile_height_in_tiles = h,
	    .total_frame_width_in_supertiles = across, .total_frame_height_in_supertiles = down);
	for (int i = 0; i < 2; i++) {           /* GFXH-1742: two stores that store nothing, and the first clear */
		put_command(s, TILE_COORDINATES);
		put_command(s, END_OF_LOADS);
		put_command(s, STORE_TILE_BUFFER_GENERAL, .buffer_to_store = NONE);
		if (i == 0)
			put_command(s, CLEAR_RENDER_TARGETS);
		put_command(s, END_OF_TILE_MARKER);
	}
	put_command(s, FLUSH_VCD_CACHE);
	put_command(s, START_ADDRESS_OF_GENERIC_TILE_LIST, .start = tile, .end = tile_end);
	for (uint32_t y = 0; y < down; y++)
		for (uint32_t x = 0; x < across; x++)
			put_command(s, SUPERTILE_COORDINATES, .column_number_in_supertiles = x, .row_number_in_supertiles = y);
	put_command(s, END_OF_RENDERING);
	const uint32_t render_end = here(s);
	place_at(s, NULL, READAHEAD, 4);           /* the list reader is ahead by that much */

	printf("\n// %s\nstatic const uint32_t %sImage[] = {", s->about, s->name);
	const uint32_t *words = (const uint32_t *)s->image;
	const uint32_t count = (render_end - s->base + 3) / 4;
	for (uint32_t i = 0; i < count; i++)
		printf("%s0x%08x,", i % 8 == 0 ? "\n    " : " ", words[i]);
	printf("\n};\nconst V3DScene %s = {\n    .base = %#010x,\n    .target = %#010x,\n    .width = %u,\n    .height = %u,\n    .stride = %u,\n",
	    s->name, s->base, s->target, s->width, s->height, s->stride);
	printf("    .tileState = %#010x,\n    .tileLists = %#010x,\n    .end = %#010x,\n    .binStart = %#010x,\n    .binEnd = %#010x,\n"
	    "    .renderStart = %#010x,\n    .renderEnd = %#010x,\n    .image = %sImage,\n    .imageWords = %u,\n    .record = %#010x,\n    .laterRecord = {",
	    state, lists, lists + lists_bytes, bin, bin_end, render, render_end, s->name, count, record);
	for (uint32_t i = 0; i < sizeof(later) / 4; i++)
		printf("%s%#010x", i == 0 ? " " : ", ", later[i]);
	printf(" },\n};\n");
}

/* triangle [offset]: the scenes that much higher in the GPU's memory; without it, where the kext has them */
int
main(int argc, char **argv)
{
	const uint32_t moved = argc > 1 ? strtoul(argv[1], NULL, 0) : 0;
	glsl_type_singleton_init_or_ref();
	const struct v3d_compiler *compiler = v3d_compiler_init(&device, 0);

	/* as v3d_program.c sets the keys: the fragment program says what the vertex program must put out, and the binner needs only the position */
	struct v3d_fs_key fs_key = { .logicop_func = PIPE_LOGICOP_COPY, .ignore_sample_mask = true, .cbufs = 1 };
	struct program fragment = compile(compiler, &fs_key.base, fragment_program());
	const struct v3d_fs_prog_data *fs = (void *)fragment.data;
	struct v3d_vs_key vs_key = { .base.is_last_geometry_stage = true, .num_used_outputs = fs->num_inputs };
	memcpy(vs_key.used_outputs, fs->input_slots, sizeof(vs_key.used_outputs));
	struct program vertex = compile(compiler, &vs_key.base, vertex_program());
	struct v3d_vs_key bin_key = { .base.is_last_geometry_stage = true, .is_coord = true };
	struct program vertex_bin = compile(compiler, &bin_key.base, vertex_program());

	printf("// Copyright 2026 Alex Garcia\n// SPDX-License-Identifier: Apache-2.0\n\n// Made by tools/shaders.sh with the V3D compiler and packers of Mesa %s. Do not edit.\n", MESA_VERSION_TEXT);
	disassemble("The vertex program for the binner", &vertex_bin);
	disassemble("The vertex program", &vertex);
	disassemble("The fragment program", &fragment);
	printf("#include \"V3DScene.h\"\n");
	static struct scene memory = { .name = "v3dSmallScene", .about = "In memory, for the self-test to check.", .base = 0x00200000, .target = 0x00280000,
		.width = 256, .height = 256, .stride = 256 * 4 };
	static struct scene screen = { .name = "v3dScreenScene", .about = "On the firmware's 1920x1080 screen.", .base = 0x00300000, .target = 0x01000000,
		.width = 1920, .height = 1080, .stride = 1920 * 4 };
	memory.base += moved, memory.target += moved, screen.base += moved, screen.target += moved;
	draw(&memory, vertex_bin, vertex, fragment);
	draw(&screen, vertex_bin, vertex, fragment);
	return 0;
}
