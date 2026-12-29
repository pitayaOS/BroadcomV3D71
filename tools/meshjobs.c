// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// meshjobs.c: meshjobs <folder>: a mesh pipeline without a GPU. The functions of tools/meshjobs.metal, compiled by the driver's compiler
// (compiler/mesh.c), run in build/qpu-run as the driver would have them: the object function's threadgroups, then what the CPU does with what they
// ask for, then the mesh function's threadgroups, then the vertex program that fetches for each draw. All that they give is compared with the same
// numbers worked out here. tools/meshjobs.sh starts it.
#include <dlfcn.h>
#include <math.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "../compiler/pipeline.h"

enum { OBJECTS = 3, THREADS = 8, NV = 8, NP = 6, MOST = 4096 };
// the numbers of the parts of V3DC_MESH_ADDRESS among the buffers here, whose own are below
enum { GRIDS = 27, RECORDS = GRIDS + V3DC_MESH_RECORDS, PAYLOADS = GRIDS + V3DC_MESH_PAYLOADS, SLOTS = GRIDS + V3DC_MESH_SLOTS };
enum { CODE = 0x100000, UNIFORMS = 0x200000, IN = 0x300000, OUT = 0x400000, SHARED = 0x600000, BUFFER = 0x10000000, APART = 23 };
// the shape of the mesh's memory, as compiler/mesh.c says it has it: written down again here, so that a change on one side alone shows
enum { VERTEX = 64, PRIMITIVE = 48, VERTICES_AT = 16 + 32, PRIMITIVES_AT = VERTICES_AT + NV * VERTEX, SLOT = PRIMITIVES_AT + NP * PRIMITIVE, PAYLOAD = 112 }; // (of the object function's type; the mesh function's has 80)

static const char *s_folder; static int s_wrong;
static struct { uint8_t bytes[65536]; uint32_t length; } s_buffers[31];
static __typeof__(v3dc_kernel_create) *s_kernel; static __typeof__(v3dc_kernel_dispatch) *s_dispatch; static __typeof__(v3dc_pipeline_create) *s_pipeline;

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

static void uniforms(FILE *f, const struct v3dc_program *p, const uint32_t groups[3], const uint16_t *size, uint32_t shared)
{
    static uint32_t words[4096]; uint32_t used = 0; memset(words, 0, sizeof(words));
    static const float scale[4] = {512, -512, 0.5f, 0.5f};
    for (uint32_t i = 0; i < p->uniform_count; i++) {
        const struct v3dc_uniform u = p->uniforms[i];
        switch (u.kind) {
        case V3DC_CONSTANT: words[i] = u.value; break;
        case V3DC_VIEWPORT_X_SCALE: memcpy(&words[i], &scale[0], 4); break;
        case V3DC_VIEWPORT_Y_SCALE: memcpy(&words[i], &scale[1], 4); break;
        case V3DC_VIEWPORT_Z_SCALE: memcpy(&words[i], &scale[2], 4); break;
        case V3DC_VIEWPORT_Z_OFFSET: memcpy(&words[i], &scale[3], 4); break;
        case V3DC_BUFFER_ADDRESS: case V3DC_STORAGE_ADDRESS: used |= 1u << u.buffer; words[i] = BUFFER + ((uint32_t)u.buffer << APART) + u.value; break;
        case V3DC_MESH_ADDRESS: used |= 1u << (GRIDS + u.buffer); words[i] = BUFFER + ((uint32_t)(GRIDS + u.buffer) << APART); break;
        case V3DC_PARAMETER: words[i] = u.value == V3DC_LAYER_WORD || u.value == V3DC_MESH_VIEW_WORD ? 1 : u.value == V3DC_LAYERS_WORD ? 2 : u.value == V3DC_MESH_VIEWS_WORD ? 3 : 0; if (words[i] == 0) { printf("it asks for word %u of the draw\n", u.value); exit(1); } break;
        case V3DC_GROUPS: words[i] = groups[u.buffer]; break;
        case V3DC_GROUP_FIRST: break;
        case V3DC_GROUP_SIZE: words[i] = size[u.buffer]; break;
        case V3DC_SHARED_ADDRESS: words[i] = SHARED; break;
        case V3DC_SHARED_BYTES: words[i] = shared; break;
        default: printf("a uniform of the kind %u, value %u\n", u.kind, u.value); exit(1);
        }
    }
    put(f, UNIFORMS, words, 4 * (p->uniform_count + 1));
    put(f, CODE, p->code, 8 * (size_t)p->instructions);
    for (uint32_t k = 0; k < 31; k++) if (used >> k & 1) put(f, BUFFER + (k << APART), s_buffers[k].bytes, s_buffers[k].length);
}

static void simulate(const char *job)
{
    char command[2200]; snprintf(command, sizeof(command), "QPURUN_STRICT=%s build/qpu-run '' '%s/%s'", "1", s_folder, job);
    if (system(command) != 0) printf("(the simulator found something in %s)\n", job);
}

// The threadgroups of one compute job; what it wrote goes back into the buffers
static void compute(const char *name, const uint32_t groups[3], bool after_objects, uint32_t written)
{
    size_t bytes; char path[1024], file_name[128]; snprintf(file_name, sizeof(file_name), "%s.bc", name); void *code = file(file_name, &bytes);
    struct v3dc_kernel_options o = {.version = V3DC_VERSION, .gpu_patch = 10, .size = {name[6] == 'o' ? 4 : THREADS, 1, 1}, .block = {1, 1}, .allowed = V3DC_MESHES, .after_objects = after_objects, .payload_bytes = PAYLOAD};
    struct v3dc_kernel *k = s_kernel(code, bytes, &o); free(code);
    if (k == NULL || k->error[0] != 0) { printf("%s: %s\n", name, k != NULL ? k->error : "no memory"); exit(1); }
    printf("%s: %u instructions, %u uniforms, %u threads\n", k->name, k->program.instructions, k->program.uniform_count, k->threads);
    const struct v3dc_mesh m = k->mesh; // what the plug-in goes by
    if (name[6] == 'm' && (m.bytes != SLOT || m.vertices != NV || m.primitives != NP || m.corners != 3)) { printf("WRONG: a mesh of %u bytes, %u vertices, %u primitives of %u corners\n", m.bytes, m.vertices, m.primitives, m.corners); s_wrong++; }
    if (name[6] != 'm' && m.bytes != 0) { printf("WRONG: a mesh of %u bytes where there is none\n", m.bytes); s_wrong++; }
    // what it writes of the program's own: the parts of the job's memory are none of that
    const uint32_t puts = name[6] == 'n' ? 2 : 0;
    if (k->puts.all || k->puts.count != 0 || (uint32_t)__builtin_popcount(k->device_buffers) != puts) { printf("WRONG: %s writes %x and by %u addresses that it finds%s\n", name, k->device_buffers, k->puts.count, k->puts.all ? ", and anywhere" : ""); s_wrong++; }
    uint32_t cfg[7]; s_dispatch(k, 10, groups, CODE, cfg); cfg[6] = UNIFORMS;
    snprintf(file_name, sizeof(file_name), "%s.job", name); snprintf(path, sizeof(path), "%s/%s", s_folder, file_name);
    FILE *f = fopen(path, "w"); fprintf(f, "compute %x %x %x %x %x %x %x\n", cfg[0], cfg[1], cfg[2], cfg[3], cfg[4], cfg[5], cfg[6]);
    fprintf(f, "span %x %x\n", SHARED, 65536); uniforms(f, &k->program, groups, k->size, k->shared_bytes);
    for (uint32_t b = 0; b < 31; b++) if (written >> b & 1) fprintf(f, "stored b%u %x %x\n", b, BUFFER + (b << APART), s_buffers[b].length);
    fclose(f); simulate(file_name);
    for (uint32_t b = 0; b < 31; b++) if (written >> b & 1) {
        char raw[256]; snprintf(raw, sizeof(raw), "%s.b%u.raw", file_name, b); size_t got; void *data = file(raw, &got);
        memcpy(s_buffers[b].bytes, data, got < s_buffers[b].length ? got : s_buffers[b].length); free(data);
    }
    free(k);
}

static uint32_t at_word(uint32_t buffer, uint32_t at) { uint32_t w; memcpy(&w, s_buffers[buffer].bytes + at, 4); return w; }
static uint32_t as_bits(float f) { uint32_t w; memcpy(&w, &f, 4); return w; }
static int s_compared;
static void same(const char *what, uint32_t a, uint32_t b) { s_compared++; if (a != b && s_wrong++ < 20) printf("WRONG %s: %08x and not %08x\n", what, a, b); }

// The vertex program for drawing, made of the mesh function's metadata, for all groups in the order in which they are drawn
static void draw(uint32_t groups, uint32_t records[][2], const uint32_t *counts, bool layers, float in[][4], float scale)
{
    size_t bytes[2]; void *mesh = file("trial_mesh.bc", &bytes[0]), *fragment = file("trial_fragment.bc", &bytes[1]);
    struct v3dc_options o = {.version = V3DC_VERSION, .gpu_patch = 10, .allowed = V3DC_MESHES, .render_targets = 1, .float32_targets = 1, .samples = 1, .layers = layers};
    struct v3dc_pipeline *p = s_pipeline(mesh, bytes[0], fragment, bytes[1], &o); free(mesh); free(fragment);
    if (p == NULL || p->error[0] != 0) { printf("WRONG: no pipeline: %s\n", p != NULL ? p->error : "no memory"); s_wrong++; return; }
    printf("%s and %s: %u instructions for a vertex, %u for sorting, %u for a fragment, %u numbers handed on\n", p->vertex_name, p->fragment_name, p->vertex.instructions, p->bin.instructions, p->fragment.instructions, p->varyings);
    same("(what the pipeline says of itself)", p->writes_layer && !p->writes_viewport && !p->uses_primitive_id && p->attribute_count == 0, 1);
    uint32_t flat = 0; for (uint32_t k = 0; k < V3DC_FLAG_WORDS; k++) flat += (uint32_t)__builtin_popcount(p->flat[k]);
    same("the numbers that are flat: all that belong to a primitive, whatever the fragment function says", flat, 1 + 3 + 1 + 1); // id, tint, its own number and its layer
    static uint32_t input[MOST * 3], expected[MOST][16], place[MOST][2]; uint32_t vertices = 0, w = 0;
    for (uint32_t g = 0; g < groups; g++) for (uint32_t v = 0; v < 3 * counts[g]; v++, vertices++) {
        // (as Mesa's compiler has them: the instance, the first instance, the vertex)
        if (p->vertex_stage.reads_instance_id) input[w++] = 0;
        if (p->vertex_stage.reads_base_instance) input[w++] = g;
        if (p->vertex_stage.reads_vertex_id) input[w++] = v;
        const uint32_t object = records[g][0], x = records[g][1] % object, y = records[g][1] / object, seed = 100 * object + 7, t = v / 3, i = (t + v % 3 * (y + 1)) & 7;
        const uint32_t e[14] = {as_bits((float)i + 0.5f), as_bits((float)(seed + 10 * x + y)), as_bits((float)i + 0.125f), as_bits((float)object + 0.125f), as_bits(2.125f), as_bits((float)(x * THREADS + i) + 0.125f),
            as_bits((float)i + 0.75f), as_bits(-(float)i - 0.75f), 1000 * seed + t, as_bits((float)t + 0.3125f), as_bits((float)(2 * t) + 0.3125f), as_bits((float)(3 * t) + 0.3125f), 500000 + 10 * seed + t + 100 * x, y};
        memcpy(expected[vertices], e, sizeof(e));
        const bool away = t == 2 || (layers && y != 1);
        place[vertices][0] = (uint32_t)(int32_t)lrintf((away ? 1024 : (in[4 * object + (i & 3)][0] * scale + (float)x) / (2 * scale)) * 512);
        place[vertices][1] = (uint32_t)(int32_t)lrintf((away ? 1024 : (in[4 * object + (i & 3)][1] * scale + (float)y) / (2 * scale)) * -512);
    }
    const uint32_t out = p->vertex_stage.vpm_output_size * 8, each = w / vertices;
    char path[1024]; snprintf(path, sizeof(path), "%s/draw%d.job", s_folder, layers); FILE *f = fopen(path, "w");
    fprintf(f, "vertices %u %x %x %x %x %x %x %x\n", vertices, CODE, UNIFORMS, p->vertex.single_segment, IN, each, OUT, out);
    put(f, IN, input, 4 * w); fprintf(f, "span %x %x\n", OUT, 4 * vertices * out);
    uniforms(f, &p->vertex, NULL, NULL, 0); fprintf(f, "stored out %x %x\n", OUT, 4 * vertices * out); fclose(f);
    char name[64]; snprintf(name, sizeof(name), "draw%d.job", layers); simulate(name);
    snprintf(name, sizeof(name), "draw%d.job.out.raw", layers); size_t got; uint32_t *given = file(name, &got);
    for (uint32_t v = 0; v < vertices; v++) for (uint32_t k = 0; k < 2; k++) { const int32_t d = (int32_t)(given[v * out + k] - place[v][k]); same("place on the screen", d >= -1 && d <= 1, 1); }
    // every number handed on has a place of its own among what comes out, right for every vertex
    for (uint32_t e = 0; e < 14; e++) {
        uint32_t best = 0, at = 0;
        for (uint32_t k = 4; k < out; k++) { uint32_t right = 0; for (uint32_t v = 0; v < vertices; v++) right += given[v * out + k] == expected[v][e]; if (right > best) { best = right; at = k; } }
        s_compared += (int)vertices;
        if (best != vertices) { printf("WRONG: number %u handed on is right for %u of %u vertices (at %u)\n", e, best, vertices, at); s_wrong++; }
    }
    free(given); free(p);
}

int main(int argc, char **argv)
{
    void *library = argc == 2 ? dlopen("build/BroadcomV3D71MTLDriver.bundle/Contents/Frameworks/libBroadcomV3D71Compiler.dylib", RTLD_NOW) : NULL;
    if (library == NULL) { fprintf(stderr, "meshjobs <folder>: see tools/meshjobs.sh %s\n", dlerror()); return 2; }
    s_folder = argv[1]; s_kernel = (__typeof__(s_kernel))dlsym(library, "v3dc_kernel_create"); s_dispatch = (__typeof__(s_dispatch))dlsym(library, "v3dc_kernel_dispatch");
    s_pipeline = (__typeof__(s_pipeline))dlsym(library, "v3dc_pipeline_create");
    const float scale = 0.5f; float in[4 * OBJECTS][4];
    for (int i = 0; i < 4 * OBJECTS; i++) for (int k = 0; k < 4; k++) in[i][k] = k == 3 ? 2 : (float)(i * 4 + k) / 32;
    memcpy(s_buffers[0].bytes, in, s_buffers[0].length = sizeof(in)); memcpy(s_buffers[1].bytes, &scale, s_buffers[1].length = 4);

    // Without the word that its user can go on with them they are refused, as the functions of no kind that a kernel or a vertex function is
    static const char *const kinds[] = {"trial_object", "trial_mesh"};
    for (int k = 0; k < 2; k++) {
        char name[64]; snprintf(name, sizeof(name), "%s.bc", kinds[k]); size_t bytes; void *code = file(name, &bytes);
        struct v3dc_kernel_options o = {.version = V3DC_VERSION, .gpu_patch = 10, .size = {8, 1, 1}, .block = {1, 1}}; struct v3dc_kernel *kernel = s_kernel(code, bytes, &o);
        same("refused unless it is asked for", kernel != NULL && kernel->error[0] != 0, 1); free(kernel); free(code);
    }
    // 1. the object function's threadgroups. What they do not write shows
    s_buffers[PAYLOADS].length = OBJECTS * PAYLOAD; memset(s_buffers[PAYLOADS].bytes, 0xaa, OBJECTS * PAYLOAD);
    s_buffers[GRIDS].length = OBJECTS * 16;
    compute("trial_object", (uint32_t[3]){OBJECTS, 1, 1}, false, 1u << PAYLOADS | 1u << GRIDS);

    // 2. what the CPU does between: a record for each mesh threadgroup
    uint32_t groups = 0, records[64][2];
    for (uint32_t o = 0; o < OBJECTS; o++) {
        const uint32_t x = at_word(GRIDS, 16 * o), y = at_word(GRIDS, 16 * o + 4), z = at_word(GRIDS, 16 * o + 8);
        same("grid x", x, o); same("grid y", y, 2); same("grid z", z, 1); same("seed", at_word(PAYLOADS, PAYLOAD * o + 64), 100 * o + 7);
        for (uint32_t k = 0; k < 16; k++) same("payload", at_word(PAYLOADS, PAYLOAD * o + 4 * k), as_bits(in[4 * o + k / 4][k % 4]));
        for (uint32_t k = 0; k < x * y * z && groups < 64; k++, groups++) { records[groups][0] = o; records[groups][1] = k; }
    }
    if (groups != 6) { printf("WRONG: %u mesh threadgroups and not 6\n", groups); return 1; }
    memcpy(s_buffers[RECORDS].bytes, records, s_buffers[RECORDS].length = groups * 8);

    // 3. the mesh function's threadgroups
    s_buffers[SLOTS].length = groups * SLOT; memset(s_buffers[SLOTS].bytes, 0, groups * SLOT);
    compute("trial_mesh", (uint32_t[3]){groups, 1, 1}, true, 1u << SLOTS);
    uint32_t counts[64];
    for (uint32_t g = 0; g < groups; g++) {
        const uint32_t o = records[g][0], x = records[g][1] % o, y = records[g][1] / o, seed = 100 * o + 7, slot = g * SLOT;
        same("count", counts[g] = at_word(SLOTS, slot), 3 + x + y);
        for (uint32_t i = 0; i < NV; i++) {
            const uint32_t v = slot + VERTICES_AT + i * VERTEX;
            for (uint32_t k = 0; k < 4; k++) same("position", at_word(SLOTS, v + 4 * k), as_bits(in[4 * o + (i & 3)][k] * scale + (float)(k == 0 ? x : k == 1 ? y : 0)));
            const float rest[8] = {(float)i + 0.5f, (float)(seed + 10 * x + y), (float)i + 0.125f, (float)o + 0.125f, 2.125f, (float)(x * THREADS + i) + 0.125f, (float)i + 0.75f, -(float)i - 0.75f};
            same("uv", at_word(SLOTS, v + 16), as_bits(rest[0])); same("uv", at_word(SLOTS, v + 20), as_bits(rest[1]));
            for (uint32_t k = 0; k < 4; k++) same("colour", at_word(SLOTS, v + 32 + 4 * k), as_bits(rest[2 + k]));
            same("clip", at_word(SLOTS, v + 48), as_bits(rest[6])); same("clip", at_word(SLOTS, v + 52), as_bits(rest[7]));
        }
        for (uint32_t i = 0; i < NP; i++) {
            // id, then tint at 16 (three numbers begin at a multiple of 16), and in what is left the rest in its order
            const uint32_t p = slot + PRIMITIVES_AT + i * PRIMITIVE;
            same("id", at_word(SLOTS, p), 1000 * seed + i);
            for (uint32_t k = 0; k < 3; k++) same("tint", at_word(SLOTS, p + 16 + 4 * k), as_bits((float)(i * (k + 1)) + 0.3125f));
            same("culled", at_word(SLOTS, p + 28), i == 2); same("number", at_word(SLOTS, p + 32), 500000 + 10 * seed + i + 100 * x); same("layer", at_word(SLOTS, p + 36), y);
            for (uint32_t k = 0; k < 3; k++) same("index", s_buffers[SLOTS].bytes[slot + 16 + 3 * i + k], (i + k * (y + 1)) & 7);
        }
    }
    // and one without a mesh, which only writes into buffers
    s_buffers[2].length = 64 * 4; memset(s_buffers[2].bytes, 0, 256); s_buffers[3].length = 4; memset(s_buffers[3].bytes, 0, 4);
    compute("trial_none", (uint32_t[3]){groups, 1, 1}, true, 1u << 2 | 1u << 3);
    uint32_t none[64] = {0};
    for (uint32_t g = 0; g < groups; g++) { const uint32_t o = records[g][0], x = records[g][1] % o, y = records[g][1] / o; none[2 * o + x + 8 * y] = 100 * o + 7 + x + 1000 * 1 + 10000 * 3; // (view 1 of 3)
    }
    for (uint32_t k = 0; k < 64; k++) same("without a mesh", at_word(2, 4 * k), none[k]);
    same("the sum without a mesh", at_word(3, 0), groups * (THREADS * (THREADS + 1) / 2));
    { // an address out of the payload, or else out of a buffer: anywhere, and not only by the one in the buffer
        size_t bytes; void *code = file("trial_points.bc", &bytes);
        struct v3dc_kernel_options with = {.version = V3DC_VERSION, .gpu_patch = 10, .size = {THREADS, 1, 1}, .block = {1, 1}, .allowed = V3DC_MESHES, .after_objects = true, .payload_bytes = 16};
        struct v3dc_kernel *k = s_kernel(code, bytes, &with);
        if (k == NULL || k->error[0] != 0 || !k->puts.all) { printf("WRONG: a mesh function that writes by an address in the payload: %s\n", k == NULL ? "no memory" : k->error[0] != 0 ? k->error : "it says that it does not"); s_wrong++; }
        free(k); free(code);
    }
    printf("the object and the mesh functions: %d numbers compared, %d wrong\n", s_compared, s_wrong);
    if (s_wrong != 0) return 1;

    // 4. the draws: a vertex for each corner of the primitives that each group says it has, without layers and for the second of two
    for (int layers = 0; layers < 2 && s_wrong == 0; layers++) draw(groups, records, counts, layers, in, scale);
    printf("with the vertex program: %d numbers compared, %d wrong\n", s_compared, s_wrong);
    return s_wrong != 0;
}
