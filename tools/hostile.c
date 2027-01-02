// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

/* hostile.c: functions that somebody has damaged, through all that the plug-in asks of the compiler (pipeline.h): it has to give a program or an error, and never end, read beyond its memory or go on for ever.
 * hostile <seconds> <seed> <folder for what is found> <file.bc>...: a process of its own does the work, in turns of some hundred cases; one that it dies of is written down with its bitcode, and the next goes on.
 * hostile one <file.bc>: this one alone, as it is (for what was found). MOST=<s, 30>: a case that takes longer is found, too. WAYS=<bits>: these ways to damage alone.
 *
 * A module that is changed within (4 to 8) is mostly one that LLVM calls valid, as all are that come out of Metal's compiler, whatever somebody has written: what is found with one of these may be found by a web page.
 * The ways: 0 bytes and words changed, 1 cut off, 2 pieces moved or doubled, 3 two files joined (these mostly end in LLVM's reader); and within a module that stays readable (most of what comes through): 4 constants,
 * 5 operands taken from elsewhere, 6 what the metadata says: indices, sizes, places, 7 where branches go, 8 several of these at once. And 9: nothing. */
#include <errno.h>
#include <fcntl.h>
#include <setjmp.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include <llvm-c/Analysis.h>
#include <llvm-c/BitReader.h>
#include <llvm-c/BitWriter.h>
#include <llvm-c/Core.h>
#include "pipeline.h"

struct file { const char *name; uint8_t *bytes; size_t count; };
struct shared { volatile uint64_t at, done, programs, errors, unread, slowest_case; volatile uint32_t way, slowest_ms, valid; volatile size_t bytes; char name[200]; uint8_t bitcode[16 << 20]; };
static struct shared *s;
static struct file *files;
static int file_count;
static uint64_t state;

static uint64_t next(void) { state += 0x9e3779b97f4a7c15; uint64_t z = state; z = (z ^ z >> 30) * 0xbf58476d1ce4e5b9; z = (z ^ z >> 27) * 0x94d049bb133111eb; return z ^ z >> 31; }
static uint32_t below(uint32_t n) { return n == 0 ? 0 : (uint32_t)(next() % n); }
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (double)t.tv_sec + 1e-9 * (double)t.tv_nsec; }

/* numbers at which something may turn over */
static uint64_t
extreme(void)
{
	static const uint64_t of[] = { 0, 1, 2, 3, 4, 7, 8, 15, 16, 30, 31, 32, 33, 63, 64, 65, 127, 128, 129, 255, 256, 257, 1023, 1024, 4095, 4096, 65535, 65536, 0x7fffffff, 0x80000000, 0x80000001, 0xfffffff0,
		0xffffffff, 0x100000000, 0x7fffffffffffffff, 0x8000000000000000, 0xffffffffffffffff, 0x3fffffff, 0x40000000, 0x10000000, 0xfffffffe };
	return below(4) == 0 ? next() : of[below(sizeof(of) / sizeof(of[0]))];
}

static void
quiet(LLVMDiagnosticInfoRef info, void *data)
{
}

static LLVMValueRef
changed_constant(LLVMValueRef c)
{
	LLVMTypeRef type = LLVMTypeOf(c);
	switch (LLVMGetTypeKind(type)) {
	case LLVMIntegerTypeKind: return LLVMConstInt(type, extreme(), 0);
	case LLVMHalfTypeKind: case LLVMFloatTypeKind: case LLVMDoubleTypeKind: {
		static const double of[] = { 0, -0.0, 1, -1, 1e38, 1e-45, 65504, 1e300 };
		const uint32_t k = below(10);
		return k == 9 ? LLVMGetUndef(type) : LLVMConstReal(type, k == 8 ? __builtin_nan("") : of[k]);
	}
	case LLVMPointerTypeKind: return below(2) ? LLVMConstNull(type) : LLVMGetUndef(type);
	default: return below(3) ? LLVMConstNull(type) : LLVMGetUndef(type);
	}
}

/* Changes one thing in a function's code, or nothing if it finds none. way: 4, 5 or 7 */
static void
change_code(LLVMModuleRef module, int way)
{
	uint32_t count = 0;
	LLVMValueRef chosen = NULL;
	for (LLVMValueRef f = LLVMGetFirstFunction(module); f != NULL; f = LLVMGetNextFunction(f))
		for (LLVMBasicBlockRef b = LLVMGetFirstBasicBlock(f); b != NULL; b = LLVMGetNextBasicBlock(b))
			for (LLVMValueRef i = LLVMGetFirstInstruction(b); i != NULL; i = LLVMGetNextInstruction(i)) {
				if (way == 7 ? LLVMIsATerminatorInst(i) == NULL || LLVMGetNumSuccessors(i) == 0 : LLVMGetNumOperands(i) == 0)
					continue;
				if (below(++count) == 0)
					chosen = i;
			}
	if (chosen == NULL)
		return;
	LLVMValueRef function = LLVMGetBasicBlockParent(LLVMGetInstructionParent(chosen));
	if (way == 7) { /* a branch goes to a block before or behind it: loops without end, blocks that nobody reaches, two ways in */
		const uint32_t blocks = LLVMCountBasicBlocks(function);
		LLVMBasicBlockRef *all = malloc(blocks * sizeof(*all));
		LLVMGetBasicBlocks(function, all);
		if (blocks > 1)
			LLVMSetSuccessor(chosen, below(LLVMGetNumSuccessors(chosen)), all[1 + below(blocks - 1)]);
		free(all);
		return;
	}
	const uint32_t at = below((uint32_t)LLVMGetNumOperands(chosen));
	LLVMValueRef old = LLVMGetOperand(chosen, at);
	if (old == NULL || LLVMValueIsBasicBlock(old) || LLVMIsAFunction(old) != NULL || LLVMGetTypeKind(LLVMTypeOf(old)) == LLVMMetadataTypeKind || LLVMGetInstructionOpcode(chosen) == LLVMSwitch)
		return;
	if (way == 4) {
		LLVMSetOperand(chosen, at, changed_constant(old));
		return;
	}
	/* another value of that type: of an instruction before this one in its block, or an argument */
	LLVMValueRef other = NULL;
	count = 0;
	for (LLVMValueRef p = LLVMGetFirstParam(function); p != NULL; p = LLVMGetNextParam(p))
		if (LLVMTypeOf(p) == LLVMTypeOf(old) && below(++count) == 0)
			other = p;
	for (LLVMValueRef i = LLVMGetPreviousInstruction(chosen); i != NULL; i = LLVMGetPreviousInstruction(i))
		if (LLVMTypeOf(i) == LLVMTypeOf(old) && below(++count) == 0)
			other = i;
	if (other != NULL)
		LLVMSetOperand(chosen, at, other);
}

/* A copy of a node in which one number is another, or one part is missing, doubled or in another's place */
static LLVMMetadataRef
changed_node(LLVMContextRef context, LLVMValueRef node, int deep)
{
	LLVMMetadataRef md = LLVMValueAsMetadata(node);
	if (LLVMIsAMDString(node) != NULL) {
		static const char *const words[] = { "", "air.buffer", "air.texture", "air.sampler", "air.location_index", "air.position", "air.read_write", "air.arg_type_size", "air.indirect_buffer", "air.stage_in", "air.render_target",
			"air.threadgroup", "air.imageblock", "air.struct_type_info", "air.address_space", "air.vertex_input", "air.fragment_input", "air.depth", "air.sample_mask" };
		const char *w = words[below(sizeof(words) / sizeof(words[0]))];
		return LLVMMDStringInContext2(context, w, strlen(w));
	}
	const unsigned count = LLVMIsAMDNode(node) != NULL ? LLVMGetMDNodeNumOperands(node) : 0;
	if (count == 0) {
		LLVMValueRef got[1] = { NULL };
		if (LLVMIsAMDNode(node) == NULL && LLVMIsAConstantInt(node) != NULL)
			return LLVMValueAsMetadata(LLVMConstInt(LLVMTypeOf(node), extreme(), 0));
		return got[0] == NULL ? md : md;
	}
	LLVMValueRef *parts = malloc(count * sizeof(*parts));
	LLVMMetadataRef *to = malloc((count + 1) * sizeof(*to));
	LLVMGetMDNodeOperands(node, parts);
	for (unsigned i = 0; i < count; i++)
		to[i] = parts[i] != NULL ? LLVMValueAsMetadata(parts[i]) : NULL;
	unsigned n = count;
	const unsigned k = below(count);
	switch (deep > 0 ? below(8) : 7) {
	case 0: n--; memmove(&to[k], &to[k + 1], (count - k - 1) * sizeof(*to)); break;
	case 1: to[n++] = to[k]; break;
	case 2: to[k] = to[below(count)]; break;
	default:
		if (parts[k] != NULL && deep < 12)
			to[k] = LLVMIsAConstantInt(parts[k]) != NULL ? LLVMValueAsMetadata(LLVMConstInt(LLVMTypeOf(parts[k]), extreme(), 0))
				: LLVMIsAMDNode(parts[k]) != NULL || LLVMIsAMDString(parts[k]) != NULL ? changed_node(context, parts[k], deep + 1) : to[k];
	}
	md = LLVMMDNodeInContext2(context, to, n);
	free(parts);
	free(to);
	return md;
}

static void
change_metadata(LLVMContextRef context, LLVMModuleRef module)
{
	static const char *const names[] = { "air.vertex", "air.fragment", "air.kernel", "air.mesh", "air.object", "air.tile", "air.sampler_states", "air.compile_options", "air.function_groups" };
	for (int tries = 0; tries < 20; tries++) {
		const char *name = names[below(sizeof(names) / sizeof(names[0]))];
		const unsigned count = LLVMGetNamedMetadataNumOperands(module, name);
		if (count == 0)
			continue;
		LLVMValueRef *all = malloc(count * sizeof(*all));
		LLVMGetNamedMetadataOperands(module, name, all);
		LLVMValueRef node = all[below(count)];
		const unsigned parts = LLVMIsAMDNode(node) != NULL ? LLVMGetMDNodeNumOperands(node) : 0;
		if (parts != 0) {
			LLVMValueRef *of = malloc(parts * sizeof(*of));
			LLVMGetMDNodeOperands(node, of);
			const unsigned k = below(parts);
			if (of[k] != NULL && LLVMIsAFunction(of[k]) == NULL)
				LLVMReplaceMDNodeOperandWith(node, k, changed_node(context, of[k], 1));
			free(of);
		}
		free(all);
		return;
	}
}

static void
damage(int way, const struct file *f)
{
	size_t n = f->count < sizeof(s->bitcode) / 2 ? f->count : sizeof(s->bitcode) / 2;
	memcpy(s->bitcode, f->bytes, n);
	if (way == 0) {
		for (uint32_t k = 1 + below(below(2) ? 3 : 40); k > 0 && n >= 8; k--) {
			const size_t at = (size_t)(next() % (n - 7));
			if (below(2)) s->bitcode[at] ^= (uint8_t)(1u << below(8));
			else { const uint32_t w = (uint32_t)extreme(); memcpy(&s->bitcode[at & ~(size_t)3], &w, 4); }
		}
	} else if (way == 1) {
		n = (size_t)(next() % (n + 1));
	} else if (way == 2 && n > 64) {
		const size_t many = 4 * (1 + below(64)), a = next() % (n - many + 1), b = next() % (n - many + 1);
		if (many < n) memmove(&s->bitcode[a], &s->bitcode[b], many);
	} else if (way == 3) {
		const struct file *g = &files[below((uint32_t)file_count)];
		const size_t at = next() % (n + 1), from = next() % (g->count + 1);
		size_t more = g->count - from;
		more = more < sizeof(s->bitcode) - at ? more : sizeof(s->bitcode) - at;
		memcpy(&s->bitcode[at], &g->bytes[from], more);
		n = at + more;
	} else if (way < 9) {
		for (int tries = below(8) == 0 ? 1 : 30; tries > 0 && !s->valid; tries--) {
			LLVMContextRef context = LLVMContextCreate();
			LLVMContextSetDiagnosticHandler(context, quiet, NULL);
			LLVMMemoryBufferRef from = LLVMCreateMemoryBufferWithMemoryRangeCopy((const char *)f->bytes, f->count, "f");
			LLVMModuleRef module;
			if (LLVMParseBitcodeInContext2(context, from, &module) == 0) {
				for (uint32_t k = way == 8 ? 2 + below(12) : 1; k > 0; k--) {
					const int one = way == 8 ? 4 + (int)below(4) : way;
					if (one == 6) change_metadata(context, module);
					else change_code(module, one);
				}
				char *why = NULL;
				s->valid = LLVMVerifyModule(module, LLVMReturnStatusAction, &why) == 0;
				LLVMDisposeMessage(why);
				if (s->valid || tries == 1) {
					LLVMMemoryBufferRef to = LLVMWriteBitcodeToMemoryBuffer(module);
					n = LLVMGetBufferSize(to) < sizeof(s->bitcode) ? LLVMGetBufferSize(to) : sizeof(s->bitcode);
					memcpy(s->bitcode, LLVMGetBufferStart(to), n);
					LLVMDisposeMemoryBuffer(to);
				}
				LLVMDisposeModule(module);
			}
			LLVMDisposeMemoryBuffer(from);
			LLVMContextDispose(context);
		}
	}
	s->bytes = n;
}

/* A plain vertex and a plain fragment function, for the other half of a pipeline: the first files of their kind that compile */
static const struct file *plain_vertex, *plain_fragment;
enum { ALLOWED = V3DC_FOLDS | V3DC_MESHES | V3DC_TILE_DATA | V3DC_COMMANDS | V3DC_FUNCTION_TABLES | V3DC_PRINTS | V3DC_TRAPS | V3DC_KERNELS_AHEAD | V3DC_READS_ON | V3DC_WRITES_ON | V3DC_STREAMS };

static uint32_t
checksum(const void *bytes, size_t count)
{
	uint32_t sum = 0; /* (reads all of it: what is not its own shows) */
	for (size_t i = 0; i < count; i++)
		sum = sum * 31 + ((const uint8_t *)bytes)[i];
	return sum;
}

static volatile uint32_t sink;
static bool says; /* what came of each */

static bool
whole(const struct v3dc_program *p)
{
	if (p->code != NULL) sink += checksum(p->code, 8 * (size_t)p->instructions);
	if (p->uniforms != NULL) sink += checksum(p->uniforms, sizeof(*p->uniforms) * (size_t)p->uniform_count);
	return p->instructions != 0;
}

/* All that the plug-in asks. What it gives is read whole. 2: a program, 1: an error */
static int
ask(const void *given, size_t count, uint64_t draw)
{
	uint8_t *const bitcode = malloc(count != 0 ? count : 1); /* of just that length, so that a read beyond it shows */
	memcpy(bitcode, given, count);
	struct v3dc_keys keys;
	char error[256] = "";
	size_t length = 0;
	uint32_t points = 0, groups = 0;
	struct v3dc_mesh mesh;
	int got = 1;
	void *made;
	const uint32_t allowed = (draw & 1) != 0 ? ALLOWED : V3DC_SOON(ALLOWED);
	const bool keyed = v3dc_function_keys(bitcode, count, ALLOWED, &keys);
	if (!keyed && memchr(keys.error, 0, sizeof(keys.error)) == NULL) abort();
	sink += v3dc_most_threads(bitcode, count) + v3dc_patches(bitcode, count, &points) + (uint32_t)v3dc_mesh_says(bitcode, count, &mesh, &groups) + (uint32_t)v3dc_asks_corners(bitcode, count);
	if ((made = v3dc_description(bitcode, count, &length)) != NULL) { sink += checksum(made, length); free(made); }
	if ((made = v3dc_stitching(bitcode, count, &length)) != NULL) { sink += checksum(made, length); free(made); }
	struct v3dc_kernel_options k = { .version = V3DC_VERSION, .gpu_patch = 10, .allowed = allowed, .size = { 8, 8, 1 }, .block = { 16, 16 } };
	if ((draw & 6) == 6) { k.size[0] = 1024; k.size[1] = 1; }
	k.bounded = (draw & 8) != 0 ? V3DC_CUT_ALL : 0;
	for (int i = 0; i < 31; i++) {
		k.threadgroup_lengths[i] = i < 4 ? 1024 : 0;
		k.fetches[i] = (struct v3dc_fetch){ .format = 30, .buffer = (uint32_t)i, .stride = 16, .step = 5, .rate = 1 };
	}
	for (int i = 0; i < 32; i++) k.image_formats[i] = 70;
	sink += v3dc_kernel_width(bitcode, count, &k);
	if (v3dc_kernel_check(bitcode, count, &k, error)) {
		struct v3dc_kernel *kernel = v3dc_kernel_create(bitcode, count, &k);
		if (kernel != NULL && kernel->error[0] == 0 && whole(&kernel->program)) {
			const uint32_t all[3] = { 7, 3, 2 };
			uint32_t cfg[7];
			sink += v3dc_kernel_dispatch(kernel, 10, all, 0x10000, cfg);
			got = 2;
		}
		v3dc_kernel_free(kernel);
	}
	if (says) printf("hostile: as a kernel: %s\n", got == 2 ? "a program" : error[0] != 0 ? error : "an error");
	if (memchr(error, 0, sizeof(error)) == NULL) abort();
	/* as the one half of a pipeline, and as the other: one of the two it is not, which has to be an error as well */
	for (int half = 0; half < 2; half++) {
		const struct file *other = half == 0 ? plain_fragment : plain_vertex;
		if (other == NULL)
			continue;
		struct v3dc_options o = { .version = V3DC_VERSION, .gpu_patch = 10, .allowed = ALLOWED, .render_targets = (draw & 16) != 0 ? 0xff : 1, .samples = (draw & 32) != 0 ? 4 : 1 };
		for (int i = 0; i < 32; i++) o.vertex_image_formats[i] = o.fragment_image_formats[i] = 70;
		if (half == 1 && v3dc_asks_corners(bitcode, count)) {
			o.corners = 3;
			for (uint32_t i = 0; i < V3DC_PLACES; i++) o.patch.fetches[i] = (struct v3dc_fetch){ .format = 30, .buffer = i, .stride = 16 };
		}
		struct v3dc_pipeline *p = half == 0 ? v3dc_pipeline_create(bitcode, count, other->bytes, other->count, &o) : v3dc_pipeline_create(other->bytes, other->count, bitcode, count, &o);
		if (p != NULL && p->error[0] == 0 && whole(&p->fragment) && whole(&p->vertex) && whole(&p->bin)) got = 2;
		if (p != NULL && memchr(p->error, 0, sizeof(p->error)) == NULL) abort();
		if (says && p != NULL) printf("hostile: as the %s: %s\n", half == 0 ? "vertex function" : "fragment function", p->error[0] != 0 ? p->error : "a program");
		v3dc_pipeline_free(p);
	}
	free(bitcode);
	return got;
}

static uint8_t *
read_all(const char *path, size_t *count)
{
	FILE *in = fopen(path, "rb");
	if (in == NULL) { perror(path); exit(2); }
	fseek(in, 0, SEEK_END);
	*count = (size_t)ftell(in);
	rewind(in);
	uint8_t *bytes = malloc(*count + 1);
	if (fread(bytes, 1, *count, in) != *count) exit(2);
	fclose(in);
	return bytes;
}

static int
looks(const struct file *f, const char *word)
{
	return memmem(f->bytes, f->count, word, strlen(word)) != NULL;
}

int
main(int argc, char **argv)
{
	s = mmap(NULL, sizeof(*s), PROT_READ | PROT_WRITE, MAP_ANON | MAP_SHARED, -1, 0);
	const bool one = argc >= 3 && strcmp(argv[1], "one") == 0;
	if (!one && argc < 5) { fprintf(stderr, "hostile <seconds> <seed> <folder> <file.bc>..., or hostile one <file.bc>\n"); return 2; }
	const int first = one ? 2 : 4;
	files = calloc((size_t)(argc - first), sizeof(*files));
	for (int i = first; i < argc; i++) { files[file_count].name = argv[i]; files[file_count].bytes = read_all(argv[i], &files[file_count].count); file_count++; }
	static struct file halves[2];
	for (int h = 0; h < 2; h++) {
		const char *path = getenv(h == 0 ? "PLAINVERTEX" : "PLAINFRAGMENT");
		if (path != NULL) { halves[h].name = path; halves[h].bytes = read_all(path, &halves[h].count); *(h == 0 ? &plain_vertex : &plain_fragment) = &halves[h]; }
	}
	if (one) {
		says = true;
		for (uint64_t draw = getenv("DRAW") != NULL ? strtoull(getenv("DRAW"), NULL, 0) : 1, k = 0; k < 1; k++)
			printf("hostile: %s\n", ask(files[0].bytes, files[0].count, draw) == 2 ? "a program" : "an error");
		return 0;
	}
	const double end = now() + atof(argv[1]);
	const uint64_t seed = strtoull(argv[2], NULL, 0);
	const int most = getenv("MOST") != NULL ? atoi(getenv("MOST")) : 30;
	const uint32_t ways = getenv("WAYS") != NULL ? (uint32_t)strtoul(getenv("WAYS"), NULL, 0) : 0x3ff;
	uint64_t found = 0;
	while (now() < end) {
		const uint64_t begin = s->at;
		fflush(stdout);
		const pid_t child = fork();
		if (child == 0) {
			char log[1200];
			snprintf(log, sizeof(log), "%s/last-%s.txt", argv[3], argv[2]);
			const int to = open(log, O_WRONLY | O_CREAT | O_TRUNC, 0600);
			dup2(to, 1); dup2(to, 2);
			for (uint64_t c = begin; c < begin + 300 && now() < end; c++) {
				state = seed * 0x100000001b3 ^ c * 0x9e3779b97f4a7c15;
				uint32_t way;
				do way = below(10); while ((ways >> way & 1) == 0);
				const struct file *f = &files[below((uint32_t)file_count)];
				s->way = way;
				snprintf(s->name, sizeof(s->name), "%s", f->name);
				alarm(60); /* (to make the damage) */
				s->bytes = 0;
				s->valid = 0;
				damage((int)way, f);
				const uint64_t draw = next();
				s->at = c + 1;
				alarm((unsigned)most);
				const double t = now();
				const int got = ask(s->bitcode, s->bytes, draw);
				const uint32_t ms = (uint32_t)(1000 * (now() - t));
				alarm(0);
				if (ms > s->slowest_ms) { s->slowest_ms = ms; s->slowest_case = c; }
				s->done++;
				if (got == 2) s->programs++; else s->errors++;
			}
			_exit(0);
		}
		int status = 0;
		while (waitpid(child, &status, 0) < 0 && errno == EINTR) { }
		if (WIFEXITED(status) && WEXITSTATUS(status) == 0)
			continue;
		const uint64_t c = s->at != begin ? s->at - 1 : begin;
		char path[1300], from[1200], why[300] = "";
		snprintf(from, sizeof(from), "%s/last-%s.txt", argv[3], argv[2]);
		if (s->bytes == 0) { s->at = c + 1; continue; } /* it was the damage itself that failed: nothing of ours */
		found++;
		snprintf(path, sizeof(path), "%s/%s-%llu.bc", argv[3], argv[2], (unsigned long long)c);
		FILE *out = fopen(path, "wb");
		if (out != NULL) { fwrite(s->bitcode, 1, s->bytes, out); fclose(out); }
		snprintf(path, sizeof(path), "%s/%s-%llu.txt", argv[3], argv[2], (unsigned long long)c);
		rename(from, path);
		FILE *in = fopen(path, "r");
		char line[600];
		while (in != NULL && fgets(line, sizeof(line), in) != NULL)
			if (strstr(line, "SUMMARY") != NULL || strstr(line, "LLVM ERROR") != NULL || strstr(line, "Assertion") != NULL) { line[strcspn(line, "\n")] = 0; snprintf(why, sizeof(why), "%s", line); }
		if (in != NULL) fclose(in);
		if ((in = fopen(path, "a")) != NULL) { fprintf(in, "\nWAY %u %s\n", s->way, s->valid ? "VALID" : "not valid"); fclose(in); }
		printf("case %llu, way %u%s, %s: %s %d: %s\n", (unsigned long long)c, s->way, s->valid ? " VALID" : "", strrchr(s->name, '/') != NULL ? strrchr(s->name, '/') + 1 : s->name,
		       WIFSIGNALED(status) ? WTERMSIG(status) == SIGALRM ? "TOO LONG, signal" : "signal" : "exit", WIFSIGNALED(status) ? WTERMSIG(status) : WEXITSTATUS(status), why);
	}
	printf("hostile: seed %s: %llu cases, %llu with a program, %llu with an error, %llu FOUND; the slowest %u ms (case %llu)\n", argv[2], (unsigned long long)s->done, (unsigned long long)s->programs,
	       (unsigned long long)s->errors, (unsigned long long)found, s->slowest_ms, (unsigned long long)s->slowest_case);
	return found != 0;
}
