// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* airc.c: airc [--print] <vertex.bc> <fragment.bc>: a pipeline's two functions, as Metal hands them to a device, through what the
 * plug-in calls (pipeline.h), on this Mac. Says how large the three programs are (a vertex function is compiled twice: for sorting
 * triangles by tile, and for drawing), and what each wants in its stream of uniforms; with --print the NIR and the programs too.
 *
 * A vertex function for patches (tessellation) is compiled for what it says of them itself, see describe_patch().
 *
 * airc --try <file.bc>...: each function alone through the translator only; one line each, and a count of what is not written. With PRINTS in
 * the environment each has a number that stands for its NIR: two translators that should do the same are compared by it.
 *
 * ALLOW=<bits> in the environment, for all of these: what the plug-in would say that it can go on with (pipeline.h: V3DC_FOLDS and so on). */
#include <pthread.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "broadcom/compiler/v3d_compiler.h"
#include "compiler/nir/nir_builder.h"
#include "air.h"
#include "pipeline.h"
#include "target.h"

static uint32_t
allowed(void)
{
	return getenv("ALLOW") != NULL ? (uint32_t)strtoul(getenv("ALLOW"), NULL, 0) : 0;
}

static void *
read_file(const char *path, size_t *bytes)
{
	FILE *file = fopen(path, "rb");
	if (file == NULL) {
		fprintf(stderr, "airc: no file %s\n", path);
		exit(2);
	}
	fseek(file, 0, SEEK_END);
	*bytes = ftell(file);
	rewind(file);
	void *data = malloc(*bytes);
	if (fread(data, 1, *bytes, file) != *bytes)
		exit(2);
	fclose(file);
	return data;
}

/* WIDE=<textures>, a bit for each: those are of 32-bit floats. MIXES=<filters>, four bits for each sampler from the lowest on, as v3dc_filters() has them
 * (0xb: linear in all three): the program mixes their pixels for these samplers, and is larger for it. PLACES=<textures>: of these the texture unit mixes them, from places that the
 * program puts to the nearest 1/256 of a pixel; the function's own samplers say themselves what they are, others MIXES does */
static uint32_t
wide_and_mixed(struct v3dc_mixing *mixing)
{
	const uint32_t wide = getenv("WIDE") != NULL ? (uint32_t)strtoul(getenv("WIDE"), NULL, 0) : 0;
	if (getenv("MIXES") != NULL)
		*mixing = (struct v3dc_mixing){ .textures = wide, .filters = { (uint32_t)strtoul(getenv("MIXES"), NULL, 0) } };
	if (getenv("PLACES") != NULL) {
		mixing->unit = (uint32_t)strtoul(getenv("PLACES"), NULL, 0) & ~wide;
		mixing->textures |= mixing->unit;
	}
	return wide;
}

/* A number for the text of a function's NIR and for its tables, which the text leaves out (FNV-1a) */
static uint64_t
print_of(nir_shader *nir)
{
	char *text = NULL;
	size_t length = 0;
	FILE *to = open_memstream(&text, &length);
	nir_print_shader(nir, to);
	fclose(to);
	uint64_t print = 0xcbf29ce484222325;
	for (size_t i = 0; i < length; i++)
		print = (print ^ (uint8_t)text[i]) * 0x100000001b3;
	const uint8_t *tables = nir->constant_data;
	for (uint32_t i = 0; i < nir->constant_data_size; i++)
		print = (print ^ tables[i]) * 0x100000001b3;
	free(text);
	return print;
}

static void
translate(const char *path, const struct air_link *link, struct air_function *function)
{
	size_t bytes;
	void *bitcode = read_file(path, &bytes);
	/* STANDIN in the environment: functions that a pipeline would link do nothing, to see what else is in the way */
	static const struct air_linked none = { .stand_in = true };
	const struct air_linked *linked = getenv("STANDIN") != NULL ? &none : NULL;
	air_to_nir_linked(bitcode, bytes, &air_options, link, linked, NULL, allowed() << AIR_ALLOWED
		| (v3dc_asks_corners(bitcode, bytes) ? AIR_CORNERS : 0), NULL, NULL, function);
	if (function->nir == NULL && strstr(function->error, "without one function for vertices or for fragments") != NULL) {
		/* a kernel: for threadgroups of 64, with 4 KiB of threadgroup memory at each of the first four indices */
		struct air_kernel kernel = { .size = { 64, 1, 1 }, .block = { 16, 16 }, .linked = linked, .allowed = allowed() };
		for (int i = 0; i < 32; i++)
			kernel.image_formats[i] = 70; /* RGBA8Unorm, for what a kernel writes */
		for (int i = 0; i < 4; i++)
			kernel.threadgroup_lengths[i] = 4096;
		/* and attributes of four numbers, each in the buffer after the last */
		for (unsigned i = 0; i < 31; i++)
			kernel.fetches[i] = (struct air_fetch){ .format = AIR_ANY_FORMAT, .buffer = i, .stride = 16, .step = 5, .rate = 1 };
		air_kernel_to_nir(bitcode, bytes, &air_options, &kernel, function);
	}
	free(bitcode);
}

/* airc --together <n> <vertex.bc> <fragment.bc> [<vertex.bc> <fragment.bc>]...: every pair compiled alone, then n times each, all
 * at once on threads of their own, and each result compared with the one made alone */
struct job {
	void *vertex, *fragment;
	size_t vertex_bytes, fragment_bytes;
	struct v3dc_pipeline *alone, *result;
};

static void *
compile_one(void *data)
{
	struct job *j = data;
	const struct v3dc_options options = { .version = V3DC_VERSION, .gpu_patch = air_device.rev, .render_targets = 1 };
	j->result = v3dc_pipeline_create(j->vertex, j->vertex_bytes, j->fragment, j->fragment_bytes, &options);
	return NULL;
}

static bool
same_program(const struct v3dc_program *a, const struct v3dc_program *b)
{
	return a->instructions == b->instructions && a->uniform_count == b->uniform_count && a->spill_bytes == b->spill_bytes
		&& memcmp(a->code, b->code, 8 * (size_t)a->instructions) == 0
		&& memcmp(a->uniforms, b->uniforms, sizeof(*a->uniforms) * (size_t)a->uniform_count) == 0;
}

/* Whether all programs that put values aside find a thread's part of that memory by one size: the number that comes with the address */
static bool
aside_alike(const struct v3dc_pipeline *p)
{
	const struct v3dc_program *const programs[] = { &p->fragment, &p->vertex, &p->bin };
	uint32_t bytes = 0;
	for (int k = 0; k < 3; k++) {
		const struct v3dc_program *program = programs[k];
		if (program->spill_bytes == 0)
			continue;
		bytes = bytes == 0 ? program->spill_bytes : bytes;
		bool said = false, address = false;
		for (uint32_t i = 0; i < program->uniform_count && !address; i++) {
			address = program->uniforms[i].kind == V3DC_SPILL_ADDRESS;
			said |= program->uniforms[i].kind == V3DC_CONSTANT && program->uniforms[i].value == bytes;
		}
		if (program->spill_bytes != bytes || !address || !said)
			return false;
	}
	return true;
}

static int
together(int n, int count, char **paths)
{
	enum { MOST = 256 };
	static struct job jobs[MOST];
	static pthread_t threads[MOST];
	int made = 0, wrong = 0;
	for (int pair = 0; pair + 1 < count; pair += 2) {
		struct job first = { 0 };
		first.vertex = read_file(paths[pair], &first.vertex_bytes);
		first.fragment = read_file(paths[pair + 1], &first.fragment_bytes);
		if (first.vertex == NULL || first.fragment == NULL)
			return 2;
		compile_one(&first);
		first.alone = first.result;
		if (first.alone == NULL || first.alone->error[0] != 0) {
			printf("airc: FAILED: %s\n", first.alone != NULL ? first.alone->error : "no memory");
			return 1;
		}
		for (int k = 0; k < n && made < MOST; k++)
			jobs[made++] = first;
	}
	for (int i = 0; i < made; i++)
		pthread_create(&threads[i], NULL, compile_one, &jobs[i]);
	for (int i = 0; i < made; i++) {
		pthread_join(threads[i], NULL);
		const struct v3dc_pipeline *a = jobs[i].alone, *b = jobs[i].result;
		if (b == NULL || b->error[0] != 0 || !same_program(&a->fragment, &b->fragment) || !same_program(&a->vertex, &b->vertex)
		    || !same_program(&a->bin, &b->bin)) {
			printf("airc: %s and %s compiled beside others: %s\n", a->vertex_name, a->fragment_name,
			       b == NULL ? "no memory" : b->error[0] != 0 ? b->error : "not the programs that it gives alone");
			wrong++;
		}
	}
	printf("airc: %d pipelines compiled at once, %d not as alone\n", made, wrong);
	return wrong != 0;
}

/* What a pipeline would say of a vertex function for patches, if it is one: what the function says itself, and its attributes as four numbers of
 * 32 bits, each in the buffer of its own number, one element for each control point or patch. Those given with --fetch stay as they are. */
static void
describe_patch(const void *bitcode, size_t bytes, struct v3dc_patch *patch)
{
	struct air_function function;
	air_to_nir(bitcode, bytes, &air_options, NULL, &function);
	if (function.nir == NULL)
		return;         /* the pipeline's error says why */
	ralloc_free(function.nir);
	patch->kind = function.patch;
	patch->points = function.patch_points;
	for (uint32_t i = 0; i < 31 && patch->kind != V3DC_PATCH_NONE; i++)
		if (patch->fetches[i].format == 0)
			patch->fetches[i] = (struct v3dc_fetch){ .format = AIR_ANY_FORMAT, .buffer = i, .stride = 16 };
	if (patch->kind == V3DC_PATCH_NONE)
		memset(patch, 0, sizeof(*patch));
}

/* The textures and samplers that are not at the place of the stage's table that their number says */
static void
print_places(const struct v3dc_textures *x)
{
	for (uint32_t i = 0; i < 32 + V3DC_SAMPLERS; i++) {
		const bool sampler = i >= 32;
		const uint32_t k = sampler ? i - 32 : i;
		const struct v3dc_place *place = sampler ? &x->sampler_places[k] : &x->texture_places[k];
		if (((sampler ? x->samplers : x->textures) >> k & 1) == 0 || (place->buffer == 0xff && place->index == k && place->level == 0))
			continue;
		printf("airc: %s %u is ", sampler ? "sampler" : "texture", k);
		if (place->buffer == 0xff)
			printf("%u of the table", place->index);
		else
			printf("at byte %u of buffer %u", place->offset, place->buffer);
		if (place->level != 0)
			printf(", level %u", place->level);
		printf("\n");
	}
}

extern void v3d_process_debug_variable(void);

int
main(int argc, char *argv[])
{
	int first = 1;
	v3d_process_debug_variable(); /* V3D_DEBUG=vir,cs and so on: Mesa's own listings */
	if (argc > 2 && strcmp(argv[1], "--try") == 0) {
		int written = 0;
		for (int i = 2; i < argc; i++) {
			struct air_function function;
			translate(argv[i], NULL, &function);
			const char *name = strrchr(argv[i], '/') != NULL ? strrchr(argv[i], '/') + 1 : argv[i];
			printf("%-40s %s", name, function.nir != NULL ? "translated" : function.error);
			if (function.nir != NULL && getenv("PRINTS") != NULL)
				printf(" %016llx", (unsigned long long)print_of(function.nir));
			printf("\n");
			written += function.nir != NULL;
			if (function.nir != NULL)
				ralloc_free(function.nir);
		}
		printf("airc: %d of %d functions translated\n", written, argc - 2);
		return 0;
	}
	/* airc --kernel <kernel.bc> [x y z] [--print]: a kernel compiled for threadgroups of that size, with 1 KiB of threadgroup
	 * memory at each of the first four indices */
	if (argc > 2 && strcmp(argv[1], "--kernel") == 0) {
		struct v3dc_kernel_options k = { .version = V3DC_VERSION, .gpu_patch = air_device.rev, .allowed = allowed(), .size = { 64, 1, 1 }, .block = { 16, 16 } };
		for (int i = 0; i < 3 && 3 + i < argc && argv[3 + i][0] != '-'; i++)
			k.size[i] = (uint16_t)atoi(argv[3 + i]);
		for (int i = 0; i < 4; i++)
			k.threadgroup_lengths[i] = 1024;
		k.print = strcmp(argv[argc - 1], "--print") == 0;
		k.bounded = getenv("BOUNDED") != NULL ? V3DC_CUT_ALL : 0;
		for (int i = 0; i < 32; i++)
			k.image_formats[i] = 70; /* RGBA8Unorm */
		for (uint32_t i = 0; i < 31; i++) /* as --try has them */
			k.fetches[i] = (struct v3dc_fetch){ .format = AIR_ANY_FORMAT, .buffer = i, .stride = 16, .step = 5, .rate = 1 };
		k.wide = wide_and_mixed(&k.mixing);
		size_t bytes;
		void *bitcode = read_file(argv[2], &bytes);
		/* AIRC_BEFORE=<file.bc>: that one first, on the same thread */
		if (getenv("AIRC_BEFORE") != NULL) {
			size_t before;
			void *other = read_file(getenv("AIRC_BEFORE"), &before);
			struct v3dc_kernel *first = v3dc_kernel_create(other, before, &k);
			printf("airc: before it: %s\n", first == NULL ? "no memory" : first->error[0] != 0 ? first->error : "a program");
			v3dc_kernel_free(first);
			free(other);
		}
		struct v3dc_kernel *kernel = v3dc_kernel_create(bitcode, bytes, &k);
		if (kernel == NULL || kernel->error[0] != 0) {
			printf("airc: FAILED: %s\n", kernel != NULL ? kernel->error : "no memory");
			return 1;
		}
		if (kernel->hardware != k.size[0] * k.size[1] * k.size[2] || kernel->width != 16)
			printf("airc: %u of the GPU's threads for %u of the function's, in SIMD groups of %u\n", kernel->hardware, k.size[0] * k.size[1] * k.size[2], kernel->width);
		printf("airc: the kernel %s compiles: %u instructions, %u threads, %u bytes of threadgroup memory, %u uniforms:", kernel->name,
		       kernel->program.instructions, kernel->threads, kernel->shared_bytes, kernel->program.uniform_count);
		for (uint32_t i = 0; i < kernel->program.uniform_count; i++)
			printf(" %u/%u", kernel->program.uniforms[i].kind, kernel->program.uniforms[i].buffer);
		const uint32_t groups[3] = { 8, 1, 1 };
		uint32_t cfg[7];
		v3dc_kernel_dispatch(kernel, air_device.rev, groups, 0x10000, cfg);
		printf("\nairc: for 8 threadgroups: %08x %08x %08x %08x %08x %08x\n", cfg[0], cfg[1], cfg[2], cfg[3], cfg[4], cfg[5]);
		print_places(&kernel->textures);
		v3dc_kernel_free(kernel);
		return 0;
	}
	struct v3dc_options options = { .version = V3DC_VERSION, .gpu_patch = air_device.rev, .allowed = allowed(), .render_targets = 1 };
	/* airc --keys <fragment.bc>: what of its buffers decides the function's branches */
	if (argc == 3 && strcmp(argv[1], "--keys") == 0) {
		size_t bytes;
		void *bitcode = read_file(argv[2], &bytes);
		struct v3dc_keys keys;
		if (!v3dc_function_keys(bitcode, bytes, options.allowed, &keys)) {
			printf("airc: FAILED: %s\n", keys.error);
			return 1;
		}
		printf("airc: %s is %u instructions of NIR; its branches depend on %u pieces of its buffers\n", keys.name, keys.size, keys.count);
		for (uint32_t i = 0; i < keys.count; i++)
			printf("    buffer %u, bytes %u to %u\n", keys.keys[i].buffer, keys.keys[i].offset, keys.keys[i].offset + keys.keys[i].bytes - 1);
		return 0;
	}
	bool only_keys = false;
	if (argc > 3 && strcmp(argv[1], "--together") == 0)
		return together(atoi(argv[2]), argc - 3, argv + 3);
	for (; first < argc && argv[first][0] == '-'; first++) {
		options.print |= strcmp(argv[first], "--print") == 0;
		/* --only-keys: of the --fb buffers only what airc --keys names is taken as known, as the plug-in does it */
		only_keys |= strcmp(argv[first], "--only-keys") == 0;
		/* of a vertex function for patches: --indexed <2 or 4>: with indices of control points of so many bytes; --fetch <attribute>=<format>,
		 * <buffer>,<offset>,<stride>,<step>,<rate>: an attribute as a pipeline describes it, in Metal's numbers (v3dc_fetch) */
		if (strcmp(argv[first], "--indexed") == 0 && first + 1 < argc) {
			options.patch.index_bytes = (uint32_t)atoi(argv[++first]);
			continue;
		}
		if (strcmp(argv[first], "--any-start") == 0) { /* and the buffers of the attributes may start at any byte */
			options.patch.any_start = 1;
			continue;
		}
		if (strcmp(argv[first], "--fetch") == 0 && first + 1 < argc) {
			struct v3dc_fetch f = { 0 };
			unsigned location;
			if (sscanf(argv[++first], "%u=%u,%u,%u,%u,%u,%u", &location, &f.format, &f.buffer, &f.offset, &f.stride, &f.step, &f.rate) != 7 || location >= 31) {
				fprintf(stderr, "airc: %s is not <attribute>=<format>,<buffer>,<offset>,<stride>,<step>,<rate>\n", argv[first]);
				return 2;
			}
			options.patch.fetches[location] = f;
			continue;
		}
		/* --fb <index>=<file>, --vb <index>=<file>: a buffer of the fragment or the vertex function with known contents */
		const bool fragment = strcmp(argv[first], "--fb") == 0;
		if ((fragment || strcmp(argv[first], "--vb") == 0) && first + 1 < argc && options.known_count < V3DC_KNOWN) {
			const char *equals = strchr(argv[++first], '=');
			size_t count = 0;
			void *bytes = equals != NULL ? read_file(equals + 1, &count) : NULL;
			if (bytes == NULL) {
				fprintf(stderr, "airc: %s is not <index>=<file>, or the file cannot be read\n", argv[first]);
				return 2;
			}
			options.known[options.known_count++] = (struct v3dc_known){ .fragment = fragment, .buffer = (uint8_t)atoi(argv[first]),
										     .bytes = bytes, .count = (uint32_t)count };
		}
	}
	if (argc - first != 2) {
		fprintf(stderr, "airc [--print] [--fb <index>=<file>]... [--vb <index>=<file>]... <vertex.bc> <fragment.bc>, or airc --try <file.bc>...\n");
		return 2;
	}
	size_t vertex_bytes, fragment_bytes;
	void *vertex = read_file(argv[first], &vertex_bytes), *fragment = read_file(argv[first + 1], &fragment_bytes);
	describe_patch(vertex, vertex_bytes, &options.patch);
	if (v3dc_asks_corners(fragment, fragment_bytes) && options.patch.kind == V3DC_PATCH_NONE)
		options.corners = getenv("CORNERS") != NULL ? (uint32_t)atoi(getenv("CORNERS")) : 3; /* for triangles without indices, or as v3dc_options has it */
	for (uint32_t i = 0; i < V3DC_PLACES && (options.corners & V3DC_UNSHARED) != 0; i++)
		options.patch.fetches[i] = (struct v3dc_fetch){ .format = AIR_ANY_FORMAT, .buffer = i, .stride = 16 };
	if (only_keys) {
		struct v3dc_keys keys;
		const struct v3dc_options whole = options;
		v3dc_function_keys(fragment, fragment_bytes, options.allowed, &keys);
		options.known_count = 0;
		for (uint32_t i = 0; i < keys.count; i++) {
			for (uint32_t k = 0; k < whole.known_count; k++) {
				const struct v3dc_known *known = &whole.known[k];
				if (known->fragment && known->buffer == keys.keys[i].buffer && keys.keys[i].offset + keys.keys[i].bytes <= known->count
				    && options.known_count < V3DC_KNOWN)
					options.known[options.known_count++] = (struct v3dc_known){
						.fragment = true, .buffer = known->buffer, .offset = keys.keys[i].offset,
						.bytes = (const uint8_t *)known->bytes + keys.keys[i].offset, .count = keys.keys[i].bytes };
			}
		}
		printf("airc: %u of %u pieces that the branches depend on are known\n", options.known_count, keys.count);
	}
	/* UNORM8=1: for an attachment of 8 bits a channel, as the plug-in says it; UNORM8=0: the same, 32-bit floats in any case; without it one of
	 * 16-bit floats */
	options.float32_targets = getenv("UNORM8") != NULL;
	options.targets.unorm8 = options.float32_targets && strcmp(getenv("UNORM8"), "0") != 0;
	/* PLANES=550 to 555: for an attachment of 10 bits a channel from -0.75 to 1.25, up to 551 with its alpha in a picture of its own; PLANESBLEND=1: blended, one and one less the alpha */
	if (getenv("PLANES") != NULL) {
		options.targets.planes = 1;
		options.targets.formats[0] = (uint16_t)atoi(getenv("PLANES"));
		const int within = options.targets.formats[0] == 552 || options.targets.formats[0] == 553;
		options.targets.unorm16 = (uint8_t)within;
		options.float32_targets = within ? 1u : 1u << V3DC_ALPHA_PLACE;
		options.targets.blended = getenv("PLANESBLEND") != NULL;
		options.targets.blends[0] = (struct v3dc_blend){ 0, 1, 5, 0, 1, 5 };
	}
	/* SAMPLES=4: for a pass of four samples a pixel */
	options.samples = getenv("SAMPLES") != NULL ? (uint8_t)atoi(getenv("SAMPLES")) : options.samples;
	/* TARGETS=<bits>: the attachments that the pass has. TILE=1: the second file is a kernel of tiles; and with COVERS=1 the
	 * first one is not looked at: v3dc_options.covers */
	options.render_targets = getenv("TARGETS") != NULL ? (uint8_t)strtoul(getenv("TARGETS"), NULL, 0) : options.render_targets;
	options.of_tile = getenv("TILE") != NULL;
	options.covers = getenv("COVERS") != NULL;
	options.fragment_wide = wide_and_mixed(&options.fragment_mixing);
	options.vertex_wide = wide_and_mixed(&options.vertex_mixing);
	/* STENCILALONE=1: the program that a function with a stencil value has beside its own */
	options.stencil_alone = getenv("STENCILALONE") != NULL;
	/* LINKED=<file.bc>: a module of functions that the fragment function calls by reference */
	if (getenv("LINKED") != NULL) {
		static const void *linked;
		static size_t linked_bytes;
		linked = read_file(getenv("LINKED"), &linked_bytes);
		options.fragment_linked = (struct v3dc_linked){ .count = 1, .bitcode = &linked, .bytes = &linked_bytes };
	}
	/* AIRC_REPEAT=<n>: the pipeline made n times more first, in one process, for times (V3DC_TIMES) of what a process keeps */
	for (int k = getenv("AIRC_REPEAT") != NULL ? atoi(getenv("AIRC_REPEAT")) : 0; k > 0; k--)
		v3dc_pipeline_free(v3dc_pipeline_create(vertex, vertex_bytes, fragment, fragment_bytes, &options));
	struct v3dc_pipeline *p = v3dc_pipeline_create(vertex, vertex_bytes, fragment, fragment_bytes, &options);
	if (p == NULL || p->error[0] != 0) {
		printf("airc: FAILED: %s\n", p != NULL ? p->error : "no memory");
		return 1;
	}
	printf("%s and %s: vertex buffers 0x%x, fragment buffers 0x%x, colour attachments 0x%x, %u varyings (not in perspective 0x%x, flat 0x%x)\n",
	       p->vertex_name, p->fragment_name, p->vertex_buffers, p->fragment_buffers, p->render_targets, p->varyings, p->no_perspective[0],
	       p->flat[0]);
	if (p->stencil != V3DC_STENCIL_NONE)
		printf(p->stencil == V3DC_STENCIL_KNOWN ? "the function's stencil value is %u\n" : "the function has a stencil value for each pixel\n", p->stencil_value);
	if (options.known_count != 0) {
		const struct { const char *name; const struct v3dc_used *used; } known[] = { { "vertex", &p->vertex_used }, { "fragment", &p->fragment_used } };
		for (int k = 0; k < 2; k++) {
			printf("of what is known the %s function's programs depend on", known[k].name);
			unsigned count = 0;
			for (uint32_t i = 0; i < 32 * V3DC_USED_WORDS; i++) {
				if (known[k].used->words[i / 32] & 1u << i % 32)
					printf(count++ == 0 ? " bytes %u" : ", %u", 4 * i);
			}
			printf(count == 0 ? " nothing\n" : " (four each)\n");
		}
	}
	if (options.patch.kind != V3DC_PATCH_NONE)
		printf("for patches of %u control points (0: as the draw says), %s\n", options.patch.points, options.patch.kind == V3DC_PATCH_QUAD ? "quads" : "triangles");
	for (uint32_t i = 0; i < p->attribute_count; i++)
		printf("attribute %u: %u numbers for sorting, %u for drawing\n", p->attributes[i].location, p->attributes[i].bin_values,
		       p->attributes[i].values);
	const struct { const char *name; const struct v3dc_program *program; } programs[] = {
		{ "fragments", &p->fragment }, { "drawing", &p->vertex }, { "sorting", &p->bin } };
	for (int k = 0; k < 3; k++) {
		const struct v3dc_program *program = programs[k].program;
		/* the uniforms that are not plain numbers, and how many there are of each kind: a large program has thousands */
		unsigned kinds[8] = { 0 };
		printf("for %s: %u instructions, %s, %u bytes to put aside, %u uniforms:", programs[k].name, program->instructions,
		       program->four_threads ? "4 threads" : "1 thread", program->spill_bytes, program->uniform_count);
		for (uint32_t i = 0; i < program->uniform_count; i++) {
			static const char *const names[] = { NULL, "viewport x scale", "viewport y scale", "viewport z offset", "viewport z scale",
							     NULL, NULL, NULL, "spill" };
			const struct v3dc_uniform u = program->uniforms[i];
			if (u.kind < 8)
				kinds[u.kind]++;
			if (program->uniform_count > 64 && (u.kind == V3DC_CONSTANT || u.kind == V3DC_BUFFER_ADDRESS))
				continue;
			if (u.kind == V3DC_BUFFER_ADDRESS)
				printf(" [buffer %u + %u]", u.buffer, u.value);
			else if (u.kind == V3DC_TEXTURE)
				printf(" [texture %u | 0x%x]", u.buffer, u.value);
			else if (u.kind == V3DC_SAMPLER)
				printf(" [sampler %u | 0x%x]", u.buffer, u.value);
			else if (u.kind == V3DC_CONSTANT)
				printf(" [0x%08x]", u.value);
			else if (u.kind == V3DC_PATCH_INDICES)
				printf(" [the indices of control points]");
			else if (u.kind < 9 && names[u.kind] != NULL)
				printf(" [%s]", names[u.kind]);
			else
				printf(" [kind %u of %u, %u]", u.kind, u.buffer, u.value);
		}
		printf("\n");
		if (program->uniform_count > 64)
			printf("    of them %u numbers, %u places in buffers, %u textures, %u samplers\n", kinds[V3DC_CONSTANT], kinds[V3DC_BUFFER_ADDRESS],
			       kinds[V3DC_TEXTURE], kinds[V3DC_SAMPLER]);
	}
	const struct { const char *name; const struct v3dc_textures *textures; } stages[] = {
		{ "vertex", &p->vertex_textures }, { "fragment", &p->fragment_textures } };
	for (int k = 0; k < 2; k++) {
		const struct v3dc_textures *x = stages[k].textures;
		if (x->textures == 0 && x->samplers == 0 && x->own_sampler_count == 0)
			continue;
		printf("the %s function: textures 0x%x (of three dimensions 0x%x, of several samples 0x%x), samplers 0x%x, of its own", stages[k].name, x->textures,
		       x->textures_3d, x->textures_ms, x->samplers);
		for (uint32_t i = 0; i < x->own_sampler_count; i++)
			printf(" 0x%llx", (unsigned long long)x->own_samplers[i]);
		printf("\n");
		print_places(x);
	}
	/* FRAGMENT_TO=<file>: the fragment program and what its uniforms are, for a tool that runs it in build/qpu-run */
	FILE *to = getenv("FRAGMENT_TO") != NULL ? fopen(getenv("FRAGMENT_TO"), "w") : NULL;
	if (to != NULL) {
		fprintf(to, "fragment %d %d %u %u %x\n", p->fragment.single_segment, p->each_sample, p->tile_bytes, p->fragment.spill_bytes, p->render_targets);
		for (uint32_t i = 0; i < p->fragment.instructions; i++)
			fprintf(to, "code %016llx\n", (unsigned long long)p->fragment.code[i]);
		for (uint32_t i = 0; i < p->fragment.uniform_count; i++)
			fprintf(to, "uniform %u %u %u\n", p->fragment.uniforms[i].kind, p->fragment.uniforms[i].buffer, p->fragment.uniforms[i].value);
		fclose(to);
	}
	const bool alike = aside_alike(p);
	v3dc_pipeline_free(p);
	printf(alike ? "airc: the pipeline compiles\n" : "airc: FAILED: the programs do not put values aside in parts of one size\n");
	return !alike;
}
