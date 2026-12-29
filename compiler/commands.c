// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* commands.c: functions that write lists of commands (command_buffer in an argument buffer; render_command and compute_command).
 *
 * V3D has no commands that name a pipeline or a buffer. So a command is a record of numbers in memory (commands.h), and the plug-in makes the draws and
 * dispatches of the records when the job that runs the list begins. What stands for a pipeline or for depth and stencil tests is the number that an
 * argument buffer has for it; a buffer is its address. Each call of the function's is some stores into its command's record.
 *
 * A command past the list's end, and a buffer at a place that the list was not made with, go into a record behind the last one that nobody reads:
 * Metal leaves open what they do, and here they must not reach other memory. */
#include "air_inside.h"
#include "commands.h"

static nir_def *
number(struct translator *t, LLVMValueRef v)
{
	struct value *value = get(t, v);
	if (value->kind != PLAIN) {
		fail(t, "a structure or a pointer where a number has to be");
		return nir_undef(&t->b, 1, 32);
	}
	return value->def;
}

static nir_def *
header(struct translator *t, nir_def *list, unsigned at)
{
	return nir_load_global(&t->b, 1, 32, nir_iadd_imm(&t->b, list, at), .align_mul = 16, .align_offset = at % 16, .access = ACCESS_CAN_REORDER | ACCESS_NON_WRITEABLE);
}

/* `place` is a multiple of 16: with that Mesa puts stores together that do not go over one, which is as far as the memory unit takes them */
static void
put(struct translator *t, nir_def *place, unsigned at, nir_def *value)
{
	nir_builder *b = &t->b;
	for (unsigned k = 0; k < value->num_components; k++)
		nir_store_global(b, nir_channel(b, value, k), nir_iadd_imm(b, place, at + 4 * k), .align_mul = 16, .align_offset = (at + 4 * k) % 16, .write_mask = 1);
}

static nir_def *
place_after_all(struct translator *t, nir_def *list)
{
	nir_builder *b = &t->b;
	return nir_iadd(b, nir_iadd_imm(b, list, LIST_HEADER), nir_imul(b, header(t, list, LIST_COUNT), header(t, list, LIST_STRIDE)));
}

/* What stands for a pointer or for a pipeline: 0 for none */
static nir_def *
word_of(struct translator *t, LLVMValueRef v)
{
	nir_def *word = t->failed ? NULL : number_of(t, get(t, v));
	if (word == NULL && !t->failed)
		fail(t, "a pointer to the function's own memory in a list of commands");
	return word;
}

static nir_def *
command_at(struct translator *t, nir_def *list, nir_def *index)
{
	nir_builder *b = &t->b;
	nir_def *kept = nir_umin(b, index, header(t, list, LIST_COUNT));
	return nir_iadd(b, nir_iadd_imm(b, list, LIST_HEADER), nir_imul(b, kept, header(t, list, LIST_STRIDE)));
}

/* A whole record of noughts, or of what is at `from`, 16 bytes after the other: how many there are only the list says */
static void
fill(struct translator *t, nir_def *list, nir_def *to, nir_def *from)
{
	nir_builder *b = &t->b;
	nir_def *stride = header(t, list, LIST_STRIDE);
	nir_variable *at = nir_local_variable_create(b->impl, glsl_uint_type(), "at");
	nir_store_var(b, at, nir_imm_int(b, 0), 1);
	nir_block *head = new_block(t), *some = new_block(t), *after = new_block(t);
	nir_goto(b, head);
	b->cursor = nir_after_block(head);
	nir_goto_if(b, some, nir_ult(b, nir_load_var(b, at), stride), after);
	b->cursor = nir_after_block(some);
	nir_def *here = nir_load_var(b, at);
	put(t, nir_iadd(b, to, here), 0, from == NULL ? nir_imm_ivec4(b, 0, 0, 0, 0)
	    : nir_load_global(b, 4, 32, nir_iadd(b, from, here), .align_mul = 16, .align_offset = 0, .access = 0));
	nir_store_var(b, at, nir_iadd_imm(b, here, 16), 1);
	nir_goto(b, head);
	b->cursor = nir_after_block(after);
}

/* Whether a function of the module's writes into a list */
bool
writes_commands(const char *name)
{
	return strncmp(name, "air.", 4) == 0 && (strstr(name, "_render_command") != NULL || strstr(name, "_compute_command") != NULL);
}

/* air.<what>_render_command[.<types>](list, index, ...), air.<what>_compute_command[...], and air.get_size_command_buffer(list) */
bool
command_call(struct translator *t, LLVMValueRef i, const char *name, unsigned n)
{
	nir_builder *b = &t->b;
	const bool size = strcmp(name, "air.get_size_command_buffer") == 0;
	if ((t->allowed & V3DC_COMMANDS) == 0 || (!size && !writes_commands(name)))
		return false;
	struct value *of = get(t, LLVMGetOperand(i, 0));
	nir_def *list = t->failed ? NULL : of->kind == POINTER ? number_of(t, of) : NULL;
	if (list == NULL || n < (size ? 1 : 2)) {
		fail(t, "a list of commands that is not out of an argument buffer");
		return true;
	}
	if (size) {
		set(t, i, plain(t, header(t, list, LIST_COUNT)));
		return true;
	}
	char what[64];
	const bool draws = strstr(name, "_render_command") != NULL;
	snprintf(what, sizeof(what), "%.*s", (int)(strstr(name, draws ? "_render_command" : "_compute_command") - name - 4), name + 4);
#define IS(word) (strcmp(what, word) == 0)
#define ARGUMENT(k) number(t, LLVMGetOperand(i, k))
	nir_def *place = command_at(t, list, ARGUMENT(1)), *nought = nir_imm_int(b, 0);
	static const struct { const char *what; unsigned at, arguments; } plain_ones[] = {
		{ "set_cull_mode", COMMAND_CULL, 1 }, { "set_front_facing_winding", COMMAND_WINDING, 1 }, { "set_triangle_fill_mode", COMMAND_FILL, 1 },
		{ "set_depth_clip_mode", COMMAND_DEPTH_CLIP, 1 }, { "set_depth_bias", COMMAND_BIAS, 3 }, { "set_imageblock_size", COMMAND_BLOCK, 1 },
	};
	for (unsigned k = 0; k < ARRAY_SIZE(plain_ones); k++) {
		if (!IS(plain_ones[k].what) || n != 2 + plain_ones[k].arguments)
			continue;
		write_begins(t);
		for (unsigned j = 0; j < plain_ones[k].arguments; j++)
			put(t, place, plain_ones[k].at + 4 * j, ARGUMENT(2 + j));
		write_ends(t);
		return true;
	}
	if (IS("reset") || (IS("copy") && n == 4)) {
		nir_def *from = NULL;
		if (n == 4) {
			struct value *other = get(t, LLVMGetOperand(i, 2));
			nir_def *second = other->kind == POINTER ? number_of(t, other) : NULL;
			if (second == NULL) {
				fail(t, "a list of commands that is not out of an argument buffer");
				return true;
			}
			from = command_at(t, second, ARGUMENT(3));
		}
		write_begins(t);
		fill(t, list, place, from);
		write_ends(t);
		return true;
	}
	if (IS("set_barrier") || IS("clear_barrier")) {
		write_begins(t);
		put(t, place, COMMAND_WAITS, nir_imm_int(b, what[0] == 's'));
		write_ends(t);
		return true;
	}
	if ((IS("set_pipeline_state") || IS("set_depth_stencil_state")) && n == 3) {
		nir_def *word = word_of(t, LLVMGetOperand(i, 2));
		if (word == NULL)
			return true;
		write_begins(t);
		put(t, place, what[4] == 'p' ? COMMAND_PIPELINE : COMMAND_DEPTH_STENCIL, nir_vec2(b, word, nought));
		write_ends(t);
		return true;
	}
	const bool fragment = IS("set_fragment_buffer");
	/* (a function for macOS 14 or later hands over a stride before the index; one for macOS 13 has no such argument) */
	if ((fragment && n == 4) || ((IS("set_vertex_buffer") || IS("set_kernel_buffer")) && (n == 4 || n == 5))) {
		nir_def *address = word_of(t, LLVMGetOperand(i, 2)), *index = ARGUMENT(n - 1), *stride = nought;
		if (address == NULL)
			return true;
		if (n == 5) {
			/* all ones: the function set none */
			nir_def *said = nir_u2u32(b, ARGUMENT(3));
			stride = nir_bcsel(b, nir_ieq_imm(b, said, 0xffffffff), nought, said);
		}
		nir_def *first = nir_iadd(b, place, nir_imul_imm(b, fragment ? nir_iadd(b, index, header(t, list, LIST_BUFFERS)) : index, COMMAND_BUFFER_BYTES));
		nir_def *is_there = nir_ult(b, index, header(t, list, fragment ? LIST_FRAGMENT_BUFFERS : LIST_BUFFERS));
		nir_def *at = nir_bcsel(b, is_there, nir_iadd_imm(b, first, COMMAND_BYTES), place_after_all(t, list));
		write_begins(t);
		put(t, at, 0, nir_vec4(b, address, nought, stride, nought));
		write_ends(t);
		return true;
	}
	if (IS("set_threadgroup_memory_length") && n == 4) {
		nir_def *length = ARGUMENT(2), *index = ARGUMENT(3);
		nir_def *first = nir_iadd(b, place, nir_iadd(b, nir_imul_imm(b, header(t, list, LIST_BUFFERS), COMMAND_BUFFER_BYTES), nir_imul_imm(b, index, 4)));
		nir_def *at = nir_bcsel(b, nir_ult(b, index, header(t, list, LIST_LENGTHS)), nir_iadd_imm(b, first, COMMAND_BYTES), place_after_all(t, list));
		write_begins(t);
		nir_store_global(b, length, at, .align_mul = 4, .align_offset = 0, .write_mask = 1);
		write_ends(t);
		return true;
	}
	if (IS("set_stage_in_region") && n == 4) {
		nir_def *origin = ARGUMENT(2), *region = ARGUMENT(3);
		write_begins(t);
		put(t, place, COMMAND_ORIGIN, origin);
		put(t, place, COMMAND_SIZE, region);
		write_ends(t);
		return true;
	}
	if ((IS("concurrent_dispatch_threadgroups") || IS("concurrent_dispatch_threads")) && n == 4) {
		nir_def *grid = ARGUMENT(2), *group = ARGUMENT(3);
		write_begins(t);
		put(t, place, COMMAND_KIND, nir_imm_int(b, strcmp(what, "concurrent_dispatch_threads") == 0 ? COMMAND_THREADS : COMMAND_GROUPS));
		put(t, place, COMMAND_GRID, grid);
		put(t, place, COMMAND_GROUP, group);
		write_ends(t);
		return true;
	}
	if (IS("draw_primitives") && n == 7) {
		nir_def *type = ARGUMENT(2), *first = ARGUMENT(3), *count = ARGUMENT(4), *instances = ARGUMENT(5), *base = ARGUMENT(6);
		write_begins(t);
		put(t, place, COMMAND_KIND, nir_imm_int(b, COMMAND_VERTICES));
		put(t, place, COMMAND_PRIMITIVE, nir_vec2(b, type, count));
		put(t, place, COMMAND_INSTANCES, nir_vec4(b, instances, first, base, nought));
		write_ends(t);
		return true;
	}
	if (IS("draw_indexed_primitives") && n == 8) {
		nir_def *type = ARGUMENT(2), *count = ARGUMENT(3), *indices = word_of(t, LLVMGetOperand(i, 4));
		nir_def *instances = ARGUMENT(5), *vertex = ARGUMENT(6), *base = ARGUMENT(7);
		const char *end = strrchr(name, 'i');       /* ".p1i16", ".p2i32" */
		if (indices == NULL || (strcmp(end, "i16") != 0 && strcmp(end, "i32") != 0)) {
			fail(t, "a call of %s", name);
			return true;
		}
		write_begins(t);
		put(t, place, COMMAND_KIND, nir_imm_int(b, COMMAND_INDEXED));
		put(t, place, COMMAND_PRIMITIVE, nir_vec2(b, type, count));
		put(t, place, COMMAND_INSTANCES, nir_vec4(b, instances, nought, base, vertex));
		put(t, place, COMMAND_INDICES, nir_vec3(b, indices, nought, nir_imm_int(b, strcmp(end, "i32") == 0)));
		write_ends(t);
		return true;
	}
	fail(t, strstr(what, "patches") != NULL ? "a function that writes draws of patches into a list of commands, which is not written: %s"
	     : strstr(what, "mesh") != NULL || strstr(what, "object") != NULL ? "a function that writes draws of mesh functions into a list of commands, which is not written: %s"
	     : "a call of %s", name);
	return true;
}
