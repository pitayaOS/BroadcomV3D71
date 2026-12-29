// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// commandjobs.c: commandjobs <folder>: functions that write lists of commands, call by tables, write text to a log, end at a trap or have more textures than
// there are numbers for, without a GPU. The kernels of
// tools/commandjobs.metal, compiled by the driver's compiler, run in build/qpu-run on memory laid out as the plug-in would have it, and every word that
// they leave is compared with what the same calls leave when they are worked out here. tools/commandjobs.sh starts it.
#include <dlfcn.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "../compiler/pipeline.h"

enum { CODE = 0x100000, UNIFORMS = 0x200000, SHARED = 0x600000, BUFFER = 0x10000000, APART = 23 };
// A list as it is in memory, written down again and not taken from compiler/commands.h, so that a change on one side alone shows
struct bound { uint64_t address; uint32_t stride, unused; };
struct command { uint32_t kind, waits; uint64_t pipeline, tests; uint32_t primitive, count, instances, first, base_instance; int32_t base_vertex; uint64_t indices; uint32_t index_type;
    uint32_t cull, winding, clip, fill; float bias, slope, clamp; uint32_t grid[3], group[3], origin[3], size[3], block[2], why[4]; };
_Static_assert(sizeof(struct command) == 160, "a command");
struct list { uint32_t count, stride, buffers, fragment_buffers, lengths, unused[11]; };

static const char *s_folder; static int s_wrong, s_compared;
static struct { uint8_t bytes[65536]; uint32_t length; } s_buffers[31], s_expected[31]; static uint32_t s_from[31], s_to[31], s_log; // (what is there is anybody's)
static __typeof__(v3dc_kernel_create) *s_kernel; static __typeof__(v3dc_kernel_dispatch) *s_dispatch;

static uint32_t address(uint32_t buffer) { return BUFFER + (buffer << APART); }
static void *file(const char *name, size_t *bytes)
{
    char path[1024]; snprintf(path, sizeof(path), "%s/%s", s_folder, name); FILE *f = fopen(path, "rb");
    if (f == NULL) { perror(path); exit(1); }
    void *data = malloc(1 << 20); *bytes = fread(data, 1, 1 << 20, f); fclose(f); return data;
}

static void put(FILE *f, uint32_t at, const void *bytes, size_t count)
{
    fprintf(f, "span %x %zx\n", at, count + 64);
    for (size_t i = 0; i < count; i++) {
        if (i % 32 == 0) fprintf(f, "%s@%zx ", i == 0 ? "" : "\n", at + i);
        fprintf(f, "%02x", ((const uint8_t *)bytes)[i]);
    }
    fprintf(f, "\n");
}

// Whether the kernel is refused, and with these words
static void refused(const char *name, uint32_t allowed, const char *words, uint32_t linked_count, const char *const *linked)
{
    size_t bytes, linked_bytes[8]; void *linked_code[8]; char text[1200];
    for (uint32_t k = 0; k < linked_count; k++) { snprintf(text, sizeof(text), "%s.bc", linked[k]); linked_code[k] = file(text, &linked_bytes[k]); }
    snprintf(text, sizeof(text), "%s.bc", name); void *code = file(text, &bytes);
    struct v3dc_kernel_options o = {.version = V3DC_VERSION, .gpu_patch = 10, .allowed = allowed, .size = {16, 1, 1}, .block = {1, 1},
        .linked = {.count = linked_count, .names = linked, .bitcode = (const void *const *)linked_code, .bytes = linked_bytes}};
    struct v3dc_kernel *k = s_kernel(code, bytes, &o);
    if (k == NULL || k->error[0] == 0 || strstr(k->error, words) == NULL) { printf("WRONG %s, with %u: not refused, or with other words than \"%s\": %s\n", name, allowed, words, k != NULL ? k->error : "no memory"); s_wrong++; }
    free(k); free(code); for (uint32_t j = 0; j < linked_count; j++) free(linked_code[j]);
}

// The log of trial_says after 48 threads, in buffer 10, with room for 30 lines of the 32: in any order, a line for each thread at most
static void look_at_log(const char *name, const struct v3dc_program *p)
{
    char path[1200]; snprintf(path, sizeof(path), "%s.job.b10.raw", name); size_t got; uint32_t *log = file(path, &got); uint64_t seen = 0; const int before = s_wrong;
    s_wrong += log[0] < 16 + 30 * 24 || log[3] != 2;
    for (uint32_t k = 0; k < 30 && s_wrong == before; k++) {
        const uint32_t *line = log + 4 + 6 * k, i = line[1]; s_compared += 6; // the address, i, 1.5 * i as 64 bits, and i again, which the call makes an int
        const double number = 1.5 * (double)i; uint32_t twice[2]; memcpy(twice, &number, 8);
        s_wrong += i >= 48 || i % 3 == 2 || (seen >> i & 1) != 0 || line[2] != 0 || line[3] != twice[0] || line[4] != twice[1] || line[5] != i; if (s_wrong != before) break;
        seen |= 1ull << i;
        const char *said = i % 3 == 0 ? "%u: %f, %hd" : "wrong %u: %f, %hd"; const size_t at = line[0] - CODE; struct v3dc_print what;
        if (line[0] < CODE || at + sizeof(what) + strlen(said) + 1 > 8 * (size_t)p->instructions) { s_wrong++; break; }
        memcpy(&what, (const uint8_t *)p->code + at, sizeof(what));
        s_wrong += what.mark != V3DC_PRINT_MARK || what.kind != (i % 3 == 0 ? 0 : 16) || what.bytes != 20 || what.texts != 1 || what.text_bytes != strlen(said) + 1
            || strcmp((const char *)p->code + at + sizeof(what), said) != 0;
    }
    if (s_wrong != before) printf("WRONG %s: its log: %u bytes used, %u lines left out, first %x %x %x %x %x %x\n", name, log[0], log[3], log[4], log[5], log[6], log[7], log[8], log[9]);
    free(log);
}

// The kernel, of `groups` threadgroups of 16; what it left is in the buffers after it. All of them are compared with s_expected
static void run(const char *name, uint32_t groups, uint32_t linked_count, const char *const *linked)
{
    size_t bytes, linked_bytes[8]; void *linked_code[8]; char text[1200];
    for (uint32_t k = 0; k < linked_count; k++) { snprintf(text, sizeof(text), "%s.bc", linked[k]); linked_code[k] = file(text, &linked_bytes[k]); }
    snprintf(text, sizeof(text), "%s.bc", name); void *code = file(text, &bytes);
    struct v3dc_kernel_options o = {.version = V3DC_VERSION, .gpu_patch = 10, .allowed = V3DC_COMMANDS | V3DC_FUNCTION_TABLES | V3DC_PRINTS | V3DC_TRAPS | V3DC_TEXTURE_ROWS, .size = {16, 1, 1}, .block = {1, 1},
        .linked = {.count = linked_count, .names = linked, .bitcode = (const void *const *)linked_code, .bytes = linked_bytes}};
    struct v3dc_kernel *k = s_kernel(code, bytes, &o);
    if (k == NULL || k->error[0] != 0) { printf("WRONG %s: %s\n", name, k != NULL ? k->error : "no memory"); s_wrong++; return; }
    printf("%s: %u instructions, %u uniforms, %u threads\n", k->name, k->program.instructions, k->program.uniform_count, k->threads);
    const uint32_t size[3] = {groups, 1, 1}; uint32_t cfg[7]; s_dispatch(k, 10, size, CODE, cfg);
    static uint32_t words[4096]; memset(words, 0, sizeof(words));
    for (uint32_t i = 0; i < k->program.uniform_count; i++) {
        const struct v3dc_uniform u = k->program.uniforms[i];
        if (u.kind == V3DC_CONSTANT) words[i] = u.value;
        else if (u.kind == V3DC_BUFFER_ADDRESS || u.kind == V3DC_STORAGE_ADDRESS) words[i] = address(u.buffer) + u.value;
        else if (u.kind == V3DC_GROUPS) words[i] = size[u.buffer];
        else if (u.kind == V3DC_GROUP_SIZE) words[i] = k->size[u.buffer];
        else if (u.kind == V3DC_SHARED_ADDRESS) words[i] = SHARED;
        else if (u.kind == V3DC_SHARED_BYTES) words[i] = k->shared_bytes;
        else if (u.kind == V3DC_PARAMETER && u.value == V3DC_LOG_WORD) words[i] = s_log;
        else if (u.kind == V3DC_TEXTURE_TABLE) words[i] = address(11);
        else if (u.kind == V3DC_PROGRAM_ADDRESS) words[i] = CODE + u.value;
        else if (u.kind != V3DC_GROUP_FIRST) { printf("WRONG %s: a uniform of the kind %u\n", name, u.kind); s_wrong++; return; }
    }
    snprintf(text, sizeof(text), "%s/%s.job", s_folder, name); FILE *f = fopen(text, "w");
    fprintf(f, "compute %x %x %x %x %x %x %x\nspan %x %x\n", cfg[0], cfg[1], cfg[2], cfg[3], cfg[4], cfg[5], UNIFORMS, SHARED, 65536);
    put(f, UNIFORMS, words, 4 * (k->program.uniform_count + 1)); put(f, CODE, k->program.code, 8 * (size_t)k->program.instructions);
    for (uint32_t b = 0; b < 31; b++) if (s_buffers[b].length != 0) { put(f, address(b), s_buffers[b].bytes, s_buffers[b].length); fprintf(f, "stored b%u %x %x\n", b, address(b), s_buffers[b].length); }
    fclose(f);
    snprintf(text, sizeof(text), "QPURUN_STRICT=1 build/qpu-run '' '%s/%s.job'", s_folder, name);
    if (system(text) != 0) { printf("WRONG: the simulator found something in %s\n", name); s_wrong++; return; }
    const int before = s_wrong;
    for (uint32_t b = 0; b < 31; b++) {
        if (s_buffers[b].length == 0) continue;
        snprintf(text, sizeof(text), "%s.job.b%u.raw", name, b); size_t got; uint32_t *is = file(text, &got), *should = (uint32_t *)(void *)s_expected[b].bytes;
        if (got != s_buffers[b].length) { printf("WRONG: %zu bytes of buffer %u and not %u\n", got, b, s_buffers[b].length); s_wrong++; }
        for (uint32_t w = 0; w < s_buffers[b].length / 4; w++) {
            if (4 * w >= s_from[b] && 4 * w < s_to[b]) continue;
            s_compared++;
            if (is[w] != should[w] && s_wrong++ - before < 6) printf("WRONG %s, buffer %u, byte %u: %08x and not %08x\n", name, b, 4 * w, is[w], should[w]);
        }
        free(is);
    }
    if (s_log != 0) look_at_log(name, &k->program);
    if (s_wrong != before) printf("WRONG %s: %d in all\n", name, s_wrong - before);
    free(k); free(code);
}

static void begin(void) { memset(s_buffers, 0, sizeof(s_buffers)); memset(s_from, 0, sizeof(s_from)); memset(s_to, 0, sizeof(s_to)); }
static void expect_the_same(void) { memcpy(s_expected, s_buffers, sizeof(s_buffers)); }
static void set(uint32_t b, const void *bytes, uint32_t length) { memcpy(s_buffers[b].bytes, bytes, length); s_buffers[b].length = length; }

// A list whose commands are full of something, so that it shows what a function leaves alone, and what a reset does not reach
static void make_list(uint32_t b, uint32_t count, uint32_t buffers, uint32_t fragment_buffers, uint32_t lengths)
{
    const struct list l = {.count = count, .stride = (160 + 16 * (buffers + fragment_buffers) + 4 * lengths + 15) / 16 * 16, .buffers = buffers, .fragment_buffers = fragment_buffers, .lengths = lengths};
    s_to[b] = 64 + (count + 1) * l.stride; s_from[b] = s_to[b] - l.stride; // the one behind the last
    memset(s_buffers[b].bytes, 0xaa, s_buffers[b].length = 64 + (count + 12) * l.stride); memcpy(s_buffers[b].bytes, &l, sizeof(l)); // (behind the last there is more, which has to stay as it is)
}
static struct command *command_of(uint32_t b, uint32_t i) { return (struct command *)(void *)(s_expected[b].bytes + 64 + i * ((struct list *)(void *)s_expected[b].bytes)->stride); }
static struct bound *bounds_of(uint32_t b, uint32_t i) { return (struct bound *)(command_of(b, i) + 1); }
static uint32_t stride_of(uint32_t b) { return ((struct list *)(void *)s_expected[b].bytes)->stride; }

int main(int argc, char **argv)
{
    void *library = argc == 2 ? dlopen("build/BroadcomV3D71MTLDriver.bundle/Contents/Frameworks/libBroadcomV3D71Compiler.dylib", RTLD_NOW) : NULL;
    if (library == NULL) { fprintf(stderr, "commandjobs <folder>: see tools/commandjobs.sh %s\n", dlerror()); return 2; }
    s_folder = argv[1]; s_kernel = (__typeof__(s_kernel))dlsym(library, "v3dc_kernel_create"); s_dispatch = (__typeof__(s_dispatch))dlsym(library, "v3dc_kernel_dispatch");

    // 1. draws, of 40 commands by 48 threads
    begin(); make_list(8, 40, 2, 3, 0);
    uint32_t sizes[48][2]; for (uint32_t i = 0; i < 48; i++) { sizes[i][0] = i % 5 == 4 ? 0 : 3 * i + 3; sizes[i][1] = i % 3 == 0; }
    const uint64_t lists[2] = {address(8), address(9)};
    set(0, lists, sizeof(lists)); s_buffers[1].length = 4096; set(2, sizes, sizeof(sizes)); s_buffers[3].length = 64; s_buffers[9].length = 1024;
    expect_the_same();
    for (uint32_t i = 0; i < 40; i++) {
        struct command *c = command_of(8, i); struct bound *b = bounds_of(8, i);
        if (sizes[i][0] == 0) { memset(c, 0, stride_of(8)); continue; }
        b[0] = (struct bound){.address = address(1) + 64 * i}; b[2 + 2] = (struct bound){.address = address(9) + 16 * i};
        c->count = sizes[i][0]; c->base_instance = i;
        if (sizes[i][1] == 0) { c->kind = 1; c->primitive = 3; c->first = 1; c->instances = 2; c->base_vertex = 0; }
        else { c->kind = 2; c->primitive = 4; c->first = 0; c->instances = 1; c->base_vertex = -2; c->indices = address(3) + 6; c->index_type = 0; }
    }
    run("trial_draws", 3, 0, NULL);

    // 2. all that a draw can be told, and the copy of it into another list, from its end on
    begin(); make_list(8, 32, 2, 1, 0); make_list(10, 40, 2, 1, 0);
    const uint64_t states[4] = {address(8), 0x1234, 0x77, address(10)}; const uint32_t some[16] = {0};
    set(0, states, sizeof(states)); s_buffers[1].length = 1024; set(2, some, sizeof(some));
    expect_the_same();
    for (uint32_t i = 0; i < 32; i++) {
        struct command *c = command_of(8, i); memset(c, 0, stride_of(8));
        *c = (struct command){.kind = 2, .waits = !(i & 1), .pipeline = 0x1234, .tests = 0x77, .primitive = 1, .count = i + 5, .instances = 1, .base_instance = 9, .base_vertex = 7,
            .indices = address(2), .index_type = 1, .cull = 2, .winding = 1, .clip = 1, .fill = 1, .bias = 1.5f, .slope = (float)i, .clamp = 3.5f};
        bounds_of(8, i)[1] = (struct bound){.address = address(1) + 16 * i, .stride = 32};
        memcpy(command_of(10, 39 - i), c, stride_of(8));
    }
    run("trial_states", 2, 0, NULL);

    // 2b. an array of lists, with the last draw of two, which leaves the indices of the first
    begin(); make_list(8, 40, 2, 0, 0); make_list(10, 40, 2, 0, 0);
    const uint64_t several[2] = {address(8), address(10)};
    set(0, several, sizeof(several)); s_buffers[1].length = 1024;
    expect_the_same();
    for (uint32_t i = 0; i < 32; i++) {
        const uint32_t b = i & 1 ? 10 : 8; struct command *c = command_of(b, i / 2); memset(c, 0, stride_of(b));
        *c = (struct command){.kind = 1, .primitive = 0, .count = 7, .instances = 3, .first = i, .base_instance = 2, .indices = address(1) + 16 * i, .index_type = 1};
        bounds_of(b, i / 2)[i & 1] = (struct bound){.address = address(1) + 16 * i};
        memcpy(command_of(b, i / 2 + 20), c, stride_of(b));
    }
    run("trial_several", 2, 0, NULL);

    // 3. dispatches
    begin(); make_list(8, 32, 3, 0, 2);
    const uint64_t dispatches[2] = {address(8), 0xabcd};
    set(0, dispatches, sizeof(dispatches)); s_buffers[1].length = 1024;
    expect_the_same();
    for (uint32_t i = 0; i < 32; i++) {
        struct command *c = command_of(8, i); struct bound *b = bounds_of(8, i); const bool groups = i % 3 == 0; memset(c, 0, stride_of(8));
        *c = (struct command){.kind = groups ? 3 : 4, .waits = 1, .pipeline = 0xabcd, .grid = {groups ? 1 : i, groups ? 2 : 70, groups ? i : 1}, .group = {groups ? 4 : 8, groups ? 5 : 1, groups ? 6 : 1},
            .origin = {1, 2, 3}, .size = {4, 5, i}, .block = {4, 8}};
        b[1] = (struct bound){.address = address(1) + 4 * i}; ((uint32_t *)(void *)(b + 3))[1] = 64 + 16 * i;
    }
    run("trial_dispatches", 2, 0, NULL);

    // 4. calls by tables. The numbers are the functions' places among the linked ones, and one more
    static const char *const linked[6] = {"twice", "pair_a", "square", "writes", "loops", "pair_b"};
    enum { TWICE = 1, PAIR_A, SQUARE, WRITES, LOOPS, PAIR_B };
    begin();
    float a[512]; for (uint32_t i = 0; i < 512; i++) a[i] = i >= 128 && i < 192 ? (float)(i - 128) * 0.5f : 0;
    const uint32_t t[4 + 5 + 1] = {5, 0, 0, 0, SQUARE, TWICE, LOOPS, 0, SQUARE}, u[4 + 3 + 3] = {3, 0, 0, 0, LOOPS, 0, TWICE, 0, SQUARE, SQUARE}, g[4 + 2 + 1] = {2, 0, 0, 0, PAIR_A, PAIR_B}, h[4 + 1 + 1] = {1, 0, 0, 0, WRITES};
    const uint64_t inside[2] = {address(9), 0}; uint32_t which[48];
    for (uint32_t i = 0; i < 48; i++) which[i] = (uint32_t[]){0, 1, 2, 4}[(i * 7 + i / 5) % 4];
    set(0, a, sizeof(a)); set(1, t, sizeof(t)); set(2, inside, sizeof(inside)); set(3, g, sizeof(g)); set(4, h, sizeof(h)); set(5, which, sizeof(which)); s_buffers[6].length = 1024; set(9, u, sizeof(u));
    expect_the_same();
    float *is = (float *)(void *)s_expected[0].bytes; uint32_t *o = (uint32_t *)(void *)s_expected[6].bytes;
    for (uint32_t i = 0; i < 48; i++) {
        const uint32_t numbers[2] = {t[4 + which[i]], which[i] < 3 ? u[4 + which[i]] : 0}; const float x = (float)i;
        for (uint32_t k = 0; k < 2; k++) {
            float sum = 0; for (uint32_t j = 0; j < i; j++) sum += a[128 + j];
            if (numbers[k] == SQUARE) is[64 + i] = x;
            is[k == 0 ? i : 256 + i] = numbers[k] == SQUARE ? x * x : numbers[k] == TWICE ? 2 * x : numbers[k] == LOOPS ? sum : -1;
        }
        is[320 + i] = i & 1 ? 1.5f : 3 * x + 3; o[64 + i] = i & 1 ? 3 * i : i; o[i] = 1000 + i; o[128 + i] = 5 * 16 + 1;
    }
    run("trial_tables", 3, 6, linked);

    // 5. a trap ends its thread; text in a log, and without a log the same but for the text
    begin(); s_buffers[0].length = 1024; expect_the_same(); o = (uint32_t *)(void *)s_expected[0].bytes;
    for (uint32_t i = 0; i < 48; i++) { o[i] = i + 1; o[64 + i] = (i + 1) % 5 == 3 ? 0 : 2 * i; }
    run("trial_trap", 3, 0, NULL);
    for (int with = 0; with < 2; with++) {
        const uint32_t start[4] = {16, 16 + 30 * 24, 3, 0}; // from "notice" on
        begin(); s_buffers[0].length = 1024; set(10, start, sizeof(start)); s_buffers[10].length = 2048; s_log = with ? address(10) : 0; expect_the_same();
        if (with) s_to[10] = 2048;
        o = (uint32_t *)(void *)s_expected[0].bytes; for (uint32_t i = 0; i < 48; i++) o[i] = i;
        run("trial_says", 3, 0, NULL);
    }
    s_log = 0;

    // 6. what 40 textures from number 5 on say of themselves, each found by its row
    begin(); s_buffers[0].length = 1024; uint32_t rows[41][16] = {{0}}; // (the one behind the last is for a number that is too large, if a program took it)
    for (uint32_t k = 0; k < 41; k++) for (uint32_t j = 0; j < 6 && k % 7 != 6; j++) rows[k][8 + j] = 1000 * (j + 1) + k;
    set(11, rows, sizeof(rows)); expect_the_same(); o = (uint32_t *)(void *)s_expected[0].bytes;
    for (uint32_t i = 0; i < 48; i++) { const uint32_t *row = rows[i < 40 ? i : 39]; o[4 * i] = row[8]; o[4 * i + 1] = row[9]; o[4 * i + 2] = row[12]; o[4 * i + 3] = row[12] == 0; }
    run("trial_rows", 3, 0, NULL);

    // 7. one that calls itself, and what nobody has asked for: refused as before there were lists and tables
    static const char *const again[1] = {"again"};
    refused("trial_again", V3DC_FUNCTION_TABLES, "too deep", 1, again);
    refused("trial_many", V3DC_FUNCTION_TABLES, "3 functions at 22 places are more than the program has room for", 6, linked);
    refused("trial_tables", V3DC_FUNCTION_TABLES, "none of that type is linked", 0, NULL);
    refused("trial_tables", V3DC_COMMANDS, "", 6, linked); refused("trial_draws", V3DC_FUNCTION_TABLES, "", 0, NULL);
    refused("trial_rows", V3DC_PRINTS, "an array of textures without numbers one after the other", 0, NULL); refused("trial_rows_beside", V3DC_TEXTURE_ROWS, "an array of 40 textures", 0, NULL);
    refused("trial_trap", V3DC_PRINTS, "llvm.trap", 0, NULL); refused("trial_trap_waits", V3DC_TRAPS, "llvm.trap", 0, NULL);

    printf("%d words compared, %d wrong\n", s_compared, s_wrong);
    return s_wrong != 0;
}
