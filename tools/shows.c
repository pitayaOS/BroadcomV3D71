// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* shows <file.v3dca>...: recorded kernels and pipelines (V3DASKED=1) compiled as asked for. SHOW=1 prints NIR and program, ALLOW another v3dc_options.allowed, V3DPATCH another V3D 7.1.
 * KNOWN=<number>: kernels once more, for known arguments (v3dc_kernel_options.known): 64 bytes for each buffer that they read as uniform, small numbers by that number */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdbool.h>
#include "pipeline.h"
struct head { char magic[8]; uint8_t digest[32]; };
struct asked { uint32_t version, kind, functions, option_bytes; char process[32]; };
#define PIECE(q) memcpy(&len, p + at, 4); void *q = p + at + 4; at += 4 + len;
static size_t linked(uint8_t *p, size_t at, struct v3dc_linked *l)
{
	uint32_t len; const char **names = calloc(l->count + 1, sizeof(*names)); const void **codes = calloc(l->count + 1, sizeof(*codes)); size_t *lens = calloc(l->count + 1, sizeof(*lens));
	for (uint32_t i = 0; i < l->count; i++) { PIECE(nm); names[i] = nm; PIECE(bc); codes[i] = bc; lens[i] = len; }
	l->names = (void *)names; l->bitcode = (void *)codes; l->bytes = (void *)lens;
	return at;
}
static uint32_t patch_of(uint32_t was) { return getenv("V3DPATCH") != NULL ? (uint32_t)atoi(getenv("V3DPATCH")) : was; }
static void pipeline(uint8_t *p, size_t at, const struct asked *a)
{
	struct v3dc_options o; memcpy(&o, p + at, sizeof(o)); at += sizeof(o);
	const void *code[2] = { NULL }; size_t bytes[2] = { 0 }; const char *names[2] = { "", "" }; int lengths[2] = { 0 }; uint32_t len;
	for (uint32_t i = 0; i < a->functions && i < 2; i++) { PIECE(name); names[i] = name; lengths[i] = (int)len; PIECE(type); (void)type; PIECE(bc); code[i] = bc; bytes[i] = len; }
	at = linked(p, at, &o.vertex_linked); at = linked(p, at, &o.fragment_linked);
	for (uint32_t i = 0; i < o.known_count; i++) { PIECE(known); o.known[i].bytes = known; }
	o.version = V3DC_VERSION; o.print = getenv("SHOW") != NULL; o.gpu_patch = patch_of(o.gpu_patch); if (getenv("ALLOW")) o.allowed = strtoul(getenv("ALLOW"), NULL, 0);
	struct v3dc_pipeline *k = o.covers != 0 ? v3dc_pipeline_create(NULL, 0, code[0], bytes[0], &o) : v3dc_pipeline_create(code[0], bytes[0], code[1], bytes[1], &o);
	if (k->error[0]) printf("FAILED %s\n", k->error);
	else printf("%.*s, %.*s: %u and %u instructions, %u and %u threads, %u aside\n", lengths[0], names[0], lengths[1], names[1], k->vertex.instructions, k->fragment.instructions, k->vertex.four_threads ? 4 : 2, k->fragment.four_threads ? 4 : 2,
		    k->vertex.spill_bytes + k->fragment.spill_bytes);
	v3dc_pipeline_free(k);
}
void v3d_process_debug_variable(void); /* Mesa's V3D_DEBUG: nir,vir,vs,... */
int main(int argc, char **argv) {
	if (getenv("V3D_DEBUG") != NULL) v3d_process_debug_variable();
	for (int f = 1; f < argc; f++) {
		FILE *file = fopen(argv[f], "rb"); if (!file) return 2;
		fseek(file, 0, SEEK_END); size_t n = ftell(file); rewind(file); uint8_t *p = malloc(n); fread(p, 1, n, file); fclose(file);
		struct asked a; memcpy(&a, p + sizeof(struct head), sizeof(a)); size_t at = sizeof(struct head) + sizeof(a);
		if (a.kind == 1 && a.option_bytes == sizeof(struct v3dc_options)) { pipeline(p, at, &a); continue; }
		if (a.kind != 2 || a.option_bytes != sizeof(struct v3dc_kernel_options)) { printf("%s: kind %u, %u bytes%s\n", argv[f], a.kind, a.option_bytes, a.kind == 2 ? ": UNREAD, of another version" : ""); continue; }
		struct v3dc_kernel_options o; memcpy(&o, p + at, sizeof(o)); at += sizeof(o);
		uint32_t len; 
		PIECE(name); (void)name; PIECE(type); (void)type; PIECE(code); size_t bytes = len;
		uint32_t count = o.linked.count; struct v3dc_linked l = o.linked;
		const char **names = calloc(count + 1, sizeof(*names)); const void **codes = calloc(count + 1, sizeof(*codes)); size_t *lens = calloc(count + 1, sizeof(*lens));
		for (uint32_t i = 0; i < count; i++) { PIECE(nm); names[i] = nm; PIECE(bc); codes[i] = bc; lens[i] = len; }
		l.names = (void *)names; l.bitcode = (void *)codes; l.bytes = (void *)lens; o.linked = l;
		o.version = V3DC_VERSION; o.gpu_patch = patch_of(o.gpu_patch); o.print = getenv("SHOW") != NULL; if (getenv("ALLOW")) o.allowed = strtoul(getenv("ALLOW"), NULL, 0);
		struct v3dc_kernel *k = v3dc_kernel_create(code, bytes, &o);
		if (k->error[0]) printf("FAILED %s\n", k->error);
		else printf("%s %ux%ux%u: %u instructions, %u threads, %u aside, %u uniforms, shared %u, %.0f clocks\n", k->name, o.size[0], o.size[1], o.size[2], k->program.instructions, k->threads, k->program.spill_bytes, k->program.uniform_count, k->shared_bytes, k->clocks);
		if (getenv("LOOKUPS") != NULL && k->error[0] == 0) { /* once and in loops: reads, writes, counts, own reads, own writes, own counts, texels, pixels */
			printf("lookups");
			for (int i = 0; i < V3DC_LOOKUP_KINDS; i++) printf(" %u+%u", k->lookups.of[0][i], k->lookups.of[1][i]);
			printf("\n");
		}
		if (getenv("KNOWN") != NULL && !k->error[0] && (k->buffers & 0x7fffffff) != 0) {
			static const uint32_t numbers[8] = { 0, 1, 2, 3, 4, 16, 0x3f800000, 0x40000000 };
			uint32_t words[V3DC_KNOWN][16], seed = (uint32_t)atoi(getenv("KNOWN")) * 7919 + 1; struct v3dc_known known[V3DC_KNOWN] = { 0 };
			for (uint32_t b = 0; b < 31 && o.known_count < V3DC_KNOWN; b++) {
				if (!(k->buffers & 1u << b)) continue;
				for (int w = 0; w < 16; w++) words[o.known_count][w] = numbers[(seed = seed * 1664525 + 1013904223) >> 20 & 7];
				const char *given = getenv("WORDS"); /* those instead: "100,77,0x3f800000" */
				for (int w = 0; given != NULL && w < 16; w++) { words[o.known_count][w] = (uint32_t)strtoul(given, NULL, 0); given = strchr(given, ','); if (given != NULL) given++; }
				known[o.known_count] = (struct v3dc_known){ .buffer = (uint8_t)b, .bytes = words[o.known_count], .count = 64 }; o.known_count++;
			}
			o.known = known; o.known_plain = k->plain; o.known_apart = k->apart; o.known_rounds = k->rounds;
			struct v3dc_kernel *with = v3dc_kernel_create(code, bytes, &o);
			if (with->error[0]) printf("with %u known FAILED %s\n", o.known_count, with->error);
			else printf("with %u known%s: %u instructions, %u threads, %u aside\n", o.known_count, with->known_used ? "" : ", none used", with->program.instructions, with->program.four_threads ? 4 : 2, with->program.spill_bytes);
			v3dc_kernel_free(with);
		}
		v3dc_kernel_free(k);
	}
}
