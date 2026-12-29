// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// patches.m: patches <folder> <seed> <count> [kept]: what the compiler (compiler/air.c) makes of functions that run after tessellation, against this Mac's own
// GPU, without a V3D. For each of so many pipelines made up from the seed (a function of tools/patches.metal, formats, buffers, offsets, strides, steps,
// indices, patches, instances):
//   - this Mac draws patches, and its function writes down for each vertex what it was given and what it gave;
//   - the plug-in's compiler makes its programs of the same function and the same description; they get the same buffers, and for each of those
//     vertices the place and the record of its patch as the attributes that a draw makes (compiler/pipeline.h: V3DC_PATCH_...);
//     (each third pipeline is made for what is in one of its buffers, which takes the compiler another way to the function: by a name that says
//     how it was read, and that has to have all of the description in it);
//   - build/qpu-run runs the program for sorting and the one for drawing, and what they give is compared, number by number.
// "kept": after a run with the same numbers, which left the functions as the compiler had read them in the folder. This one has to take all of them from there.
// tools/patches.sh puts the functions into the folder. What this does not show: that the GPU fetches the two attributes and runs the programs
// as tools/qpu-run.c takes it to.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <dlfcn.h>
#include "../compiler/pipeline.h"

enum { BUFFERS = 28, WHICH = 28, COUNT = 29, SAID = 30, WORDS = 44, MOST = 4096, BYTES = 40960, INDICES = 1024, VERTICES = 96, PRIMITIVE = 0x51000, FAR = 39936 };
struct Said { uint32_t patch, instance, base; float at[3]; uint32_t words[WORDS]; };
enum { CODE = 0x100000, UNIFORMS = 0x200000, IN = 0x300000, OUT = 0x400000, INDEX = 0x500000, ASIDE = 0x600000, BUFFER = 0x10000000, APART = 23 }; // where a job has its things; so many bits of an address are one buffer's

static id<MTLDevice> s_device; static id<MTLLibrary> s_library; static id<MTLCommandQueue> s_queue;
static NSString *s_folder;
static struct v3dc_pipeline *(*s_create)(const void *, size_t, const void *, size_t, const struct v3dc_options *);
static void (*s_free)(struct v3dc_pipeline *);
static uint64_t s_random;
static uint32_t any(uint32_t below) { s_random = s_random * 6364136223846793005ull + 1442695040888963407ull; return (uint32_t)((s_random >> 33) % below); }

// what an attribute of the functions takes: the formats that are floats for them, unsigned integers, or with a sign
static const uint8_t kFloats[] = {7, 8, 9, 10, 11, 12, 19, 20, 21, 22, 23, 24, 28, 29, 30, 31, 40, 41, 42, 47, 48, 51, 52,
    /* whole numbers, which become floats as they are */ 1, 2, 3, 4, 5, 6, 13, 14, 15, 16, 17, 18, 45, 46, 49, 50, /* and wide ones */ 25, 26, 27, 53, 54, 55};
static const uint8_t kUnsigned[] = {1, 2, 3, 13, 14, 15, 36, 37, 38, 39, 45, 49}, kSigned[] = {4, 5, 6, 16, 17, 18, 32, 33, 34, 35, 46, 50};
enum { WHOLE = 16, WIDE = 6, NARROW = 7 }; // so many of kFloats are of 16 bits and packed: infinities among them
static unsigned bytesOf(uint32_t format)
{
    static const uint8_t bytes[56] = {0, 2, 3, 4, 2, 3, 4, 2, 3, 4, 2, 3, 4, 4, 6, 8, 4, 6, 8, 4, 6, 8, 4, 6, 8, 4, 6, 8, 4, 8, 12, 16, 4, 8, 12, 16, 4, 8, 12, 16, 4, 4, 4, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 2, 4, 4};
    return bytes[format];
}

struct Function { const char *name; uint8_t kind, points, attributes; BOOL sums, writes; }; // attributes: 0 none, 1 all, 2 two of a control point
static const struct Function kFunctions[] = {
    {"quadfour", V3DC_PATCH_QUAD, 4, 1, NO, NO}, {"quadsixteen", V3DC_PATCH_QUAD, 16, 1, NO, NO}, {"quadany", V3DC_PATCH_QUAD, 0, 1, NO, NO}, {"trithree", V3DC_PATCH_TRIANGLE, 3, 1, NO, NO},
    {"triany", V3DC_PATCH_TRIANGLE, 0, 1, NO, NO}, {"quadsurface", V3DC_PATCH_QUAD, 9, 1, YES, NO}, {"trisurface", V3DC_PATCH_TRIANGLE, 0, 1, YES, NO}, {"quadwrites", V3DC_PATCH_QUAD, 4, 2, YES, YES},
    {"triplain", V3DC_PATCH_TRIANGLE, 3, 0, YES, NO},
};

struct Trial {
    const struct Function *function;
    struct v3dc_patch patch;
    uint32_t strides[31]; BOOL later[31];          // of a buffer, and whether it comes with the buffer
    uint32_t offsets[31];                          // where in its buffer a buffer starts, and the indices
    uint32_t indexOffset, points, first, count, instances, base;
    BOOL far, listed;                              // far: indices of 16 bits from 32768 on, or a patch and an instance beyond 16 bits; listed: there is a list of patches
    __unsafe_unretained id<MTLBuffer> buffers[31]; __unsafe_unretained id<MTLBuffer> indices, list;
};

static void makeUp(struct Trial *t)
{
    static const struct { uint8_t location, kind; BOOL ofPoint; } attributes[] = {{0, 0, YES}, {1, 0, YES}, {2, 0, YES}, {3, 1, YES}, {4, 2, YES}, {9, 1, YES}, {17, 2, YES}, {5, 0, NO}, {30, 0, NO}, {6, 1, NO}, {21, 2, NO}, {22, 0, NO}};
    t->function = &kFunctions[any(sizeof(kFunctions) / sizeof(kFunctions[0]))];
    t->patch.kind = t->function->kind; t->patch.points = t->function->points;
    t->patch.index_bytes = any(2) == 0 ? 0 : any(2) == 0 ? 2 : 4;
    if (t->function->attributes == 0) t->patch.index_bytes = 0;
    t->points = any(4) == 0 ? 1 + any(32) : t->function->points != 0 ? t->function->points : 3 + any(14);
    if (t->function->sums && t->points < 3) t->points = 3;
    t->first = any(3); t->count = 1 + any(4); t->base = any(3) == 0 ? 0 : any(6); t->instances = 1 + any(4);
    // six buffers: two of control points, and one of each other step
    uint32_t numbers[6], steps[6] = {4, 4, 3, 2, 0, 2 + any(2)}, rates[6] = {0, 0, 0, 1 + any(3), 0, 0}, ends[6] = {0};
    if (steps[5] == 2) rates[5] = 1;
    if (any(6) == 0) steps[1] = any(2) == 0 ? 0 : 2;       // control points that are all one, or one for each instance: Metal takes them
    if (steps[1] == 2) rates[1] = 1;
    for (int k = 0; k < 6; k++) { again: numbers[k] = any(BUFFERS - 1); for (int j = 0; j < k; j++) if (numbers[j] == numbers[k]) goto again; }
    const BOOL odd = any(5) == 0; // offsets and strides that are no multiples of 4
    const BOOL beside = t->function->attributes != 0 && any(4) == 0; // and buffers that start at none, for which there are programs of their own
    for (size_t a = 0; a < sizeof(attributes) / sizeof(attributes[0]); a++) {
        if (t->function->attributes == 0 || (t->function->attributes == 2 && attributes[a].location > 1)) continue;
        const uint32_t floats = sizeof(kFloats) - (t->function->sums ? WHOLE + WIDE : 0); // (large ones would hide in a sum what is wrong with small ones)
        uint32_t format = attributes[a].kind == 0 ? kFloats[any(floats)] : attributes[a].kind == 1 ? kUnsigned[any(sizeof(kUnsigned))] : kSigned[any(sizeof(kSigned))];
        // (a half out of 16 bits with a sign, -1 to 1, ends this Mac's own compiler; a float takes them)
        if ((attributes[a].location == 2 || attributes[a].location == 22) && ((format >= 22 && format <= 24) || format == 52)) format -= format == 52 ? 1 : 3;
        const int k = attributes[a].ofPoint ? (int)any(2) : 2 + (int)any(4);
        const uint32_t offset = ends[k] + (odd ? any(3) : 4 * any(2)), end = offset + bytesOf(format);
        ends[k] = odd ? end : (end + 3) & ~3u;
        t->patch.fetches[attributes[a].location] = (struct v3dc_fetch){.format = format, .buffer = numbers[k], .offset = offset, .step = steps[k], .rate = steps[k] == 2 ? rates[k] : 0};
    }
    for (int k = 0; k < 6; k++) {
        const uint32_t n = numbers[k];
        t->strides[n] = ends[k] + (odd ? any(3) : 4 * any(3)); if (t->strides[n] == 0) t->strides[n] = 4;
        t->later[n] = any(4) == 0;
        // (where no stride comes with the buffer and is used, this Mac's functions round the place of a word down to a multiple of 4: of that nothing is to be learnt)
        t->offsets[n] = beside && t->later[n] && steps[k] != 0 ? any(32) : 4 * any(8);
        t->patch.any_start |= (t->offsets[n] & 3) != 0;
    }
    t->indexOffset = t->patch.index_bytes * any(4);
    t->listed = any(2) != 0;
    t->far = t->function->attributes == 0 ? any(2) == 0 : t->patch.index_bytes == 2 && any(4) == 0;
    if (t->far && t->function->attributes == 0) { t->base += 1 << 16; if (!t->listed) t->first += 1 << 16; }
    for (int i = 0; i < 31; i++) {
        struct v3dc_fetch *f = &t->patch.fetches[i];
        if (f->format != 0) f->stride = t->later[f->buffer] ? V3DC_STRIDE_LATER : t->strides[f->buffer];
    }
}

static NSString *described(const struct Trial *t)
{
    NSMutableString *s = [NSMutableString stringWithFormat:@"%s, %u points a patch, indices of %u bytes, %u patches from %u, %u instances from %u;", t->function->name, t->points, t->patch.index_bytes, t->count, t->first, t->instances, t->base];
    if (t->far) [s appendString:@" far;"];
    for (int i = 0; i < 31; i++) {
        const struct v3dc_fetch *f = &t->patch.fetches[i];
        if (f->format != 0) [s appendFormat:@" %d: format %u buffer %u + %u stride %u%s step %u/%u from %u;", i, f->format, f->buffer, f->offset, t->strides[f->buffer], t->later[f->buffer] ? " later" : "", f->step, f->rate, t->offsets[f->buffer]];
    }
    return s;
}

// This Mac's GPU: how many vertices it wrote down. -1: Metal does not make the pipeline
static int draw(struct Trial *t, struct Said *said)
{ @autoreleasepool {
    NSError *error = nil;
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [s_library newFunctionWithName:[@(t->function->name) stringByAppendingString:@"_said"]];
    d.rasterizationEnabled = NO; d.maxTessellationFactor = 16; d.tessellationPartitionMode = MTLTessellationPartitionModeInteger;
    d.tessellationControlPointIndexType = t->patch.index_bytes == 0 ? MTLTessellationControlPointIndexTypeNone : t->patch.index_bytes == 2 ? MTLTessellationControlPointIndexTypeUInt16 : MTLTessellationControlPointIndexTypeUInt32;
    MTLVertexDescriptor *v = [MTLVertexDescriptor new];
    for (int i = 0; i < 31; i++) {
        const struct v3dc_fetch *f = &t->patch.fetches[i];
        if (f->format == 0) continue;
        v.attributes[i].format = (MTLVertexFormat)f->format; v.attributes[i].bufferIndex = f->buffer; v.attributes[i].offset = f->offset;
        v.layouts[f->buffer].stride = t->later[f->buffer] ? MTLBufferLayoutStrideDynamic : f->stride;
        v.layouts[f->buffer].stepFunction = (MTLVertexStepFunction)f->step; v.layouts[f->buffer].stepRate = f->step == 0 ? 0 : MAX(f->rate, 1u);
    }
    if (t->function->attributes != 0) d.vertexDescriptor = v;
    id<MTLRenderPipelineState> pipeline = [s_device newRenderPipelineStateWithDescriptor:d error:&error];
    if (pipeline == nil) { printf("this Mac makes no pipeline: %s: %s\n", described(t).UTF8String, error.localizedDescription.UTF8String); return -1; }
    static const __fp16 factors[6] = {3, 2, 4, 3, 3, 2};
    id<MTLBuffer> factor = [s_device newBufferWithBytes:factors length:sizeof(factors) options:0], count = [s_device newBufferWithLength:16 options:0], out = [s_device newBufferWithLength:MOST * sizeof(*said) options:0];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor new]; pass.renderTargetWidth = pass.renderTargetHeight = 16; pass.defaultRasterSampleCount = 1;
    id<MTLCommandBuffer> commands = [s_queue commandBuffer]; id<MTLRenderCommandEncoder> e = [commands renderCommandEncoderWithDescriptor:pass];
    [e setRenderPipelineState:pipeline];
    for (NSUInteger i = 0; i < 29; i++) {
        if (t->buffers[i] == nil) continue;
        if (t->later[i]) [e setVertexBuffer:t->buffers[i] offset:t->offsets[i] attributeStride:t->strides[i] atIndex:i];
        else [e setVertexBuffer:t->buffers[i] offset:t->offsets[i] atIndex:i];
    }
    [e setVertexBuffer:count offset:0 atIndex:COUNT]; [e setVertexBuffer:out offset:0 atIndex:SAID];
    [e setTessellationFactorBuffer:factor offset:0 instanceStride:0];
    if (t->patch.index_bytes == 0) [e drawPatches:t->points patchStart:t->first patchCount:t->count patchIndexBuffer:t->list patchIndexBufferOffset:0 instanceCount:t->instances baseInstance:t->base];
    else [e drawIndexedPatches:t->points patchStart:t->first patchCount:t->count patchIndexBuffer:t->list patchIndexBufferOffset:0 controlPointIndexBuffer:t->indices
        controlPointIndexBufferOffset:t->indexOffset instanceCount:t->instances baseInstance:t->base];
    [e endEncoding]; [commands commit]; [commands waitUntilCompleted];
    if (commands.error != nil) { printf("this Mac does not draw: %s: %s\n", described(t).UTF8String, commands.error.localizedDescription.UTF8String); return -1; }
    const uint32_t made = MIN(*(const uint32_t *)count.contents, (uint32_t)MOST);
    memcpy(said, out.contents, made * sizeof(*said));
    return (int)made;
} }

// (lines of noughts are left out: that is what a span is without them)
static void bytesTo(FILE *f, uint32_t at, const void *bytes, size_t count)
{
    static const char digits[] = "0123456789abcdef";
    fprintf(f, "span %x %zx\n", at, count);
    for (size_t i = 0; i < count; i += 32) {
        static const uint8_t noughts[32];
        if (memcmp((const uint8_t *)bytes + i, noughts, MIN((size_t)32, count - i)) == 0) continue;
        char line[80]; int n = snprintf(line, sizeof(line), "@%zx ", at + i);
        for (size_t k = i; k < MIN(i + 32, count); k++) { line[n++] = digits[((const uint8_t *)bytes)[k] >> 4]; line[n++] = digits[((const uint8_t *)bytes)[k] & 15]; }
        line[n++] = '\n'; fwrite(line, 1, (size_t)n, f);
    }
}

static uint32_t bits(float f) { uint32_t w; memcpy(&w, &f, 4); return w; }
static float number(uint32_t w) { float f; memcpy(&f, &w, 4); return f; }
static const float kScale[4] = {512, -512, 0.5f, 0.5f};

// The job of one of the pipeline's two vertex programs. NULL: written; else what it wants that nobody has
static NSString *writeJob(const char *path, const struct Trial *t, const struct v3dc_pipeline *p, BOOL sorting, const struct Said *said, uint32_t vertices, uint32_t *outWords)
{
    const struct v3dc_program *program = sorting ? &p->bin : &p->vertex;
    const struct v3dc_stage *stage = sorting ? &p->bin_stage : &p->vertex_stage;
    if (stage->reads_vertex_id || stage->reads_instance_id || stage->reads_base_instance) return @"it asks for the GPU's own count of vertices or instances";
    uint32_t inWords = 0;
    static uint32_t in[VERTICES * 8];
    for (uint32_t n = 0; n < vertices; n++) {
        const uint32_t position[4] = {bits(said[n].at[0]), bits(said[n].at[1])};
        const uint32_t record[4] = {[V3DC_RECORD_PATCH] = said[n].patch, [V3DC_RECORD_PRIMITIVE] = PRIMITIVE + n, [V3DC_RECORD_INSTANCE] = said[n].instance, [V3DC_RECORD_STEP] = said[n].instance - said[n].base};
        uint32_t w = 0;
        for (uint32_t a = 0; a < p->attribute_count; a++) {
            const uint8_t location = p->attributes[a].location, values = sorting ? p->attributes[a].bin_values : p->attributes[a].values;
            if (location > V3DC_PATCH_RECORD || values > (location == V3DC_PATCH_POSITION ? 2 : 4)) return [NSString stringWithFormat:@"it wants %u numbers of attribute %u", values, location];
            for (uint32_t k = 0; k < values; k++) in[n * inWords + w++] = location == V3DC_PATCH_POSITION ? position[k] : record[k];
        }
        if (n == 0 && (inWords = w) == 0) inWords = 1;
    }
    if ((stage->vpm_input_size != 0 ? stage->vpm_input_size : stage->vpm_output_size) * 8 < inWords) return @"it has less room for what comes in than its attributes take";
    *outWords = stage->vpm_output_size * 8;
    FILE *f = fopen(path, "w");
    if (f == NULL) return @"no file for the job";
    fprintf(f, "vertices %u %x %x %x %x %x %x %x\n", vertices, CODE, UNIFORMS, program->single_segment, IN, inWords, OUT, *outWords);
    bytesTo(f, CODE, program->code, 8 * (size_t)program->instructions);
    bytesTo(f, IN, in, 4 * (size_t)vertices * inWords);
    // (what the program never gives shows as this)
    uint32_t *nothing = malloc(4 * (size_t)vertices * *outWords); for (uint32_t w = 0; w < vertices * *outWords; w++) nothing[w] = 0x7fc0dead;
    bytesTo(f, OUT, nothing, 4 * (size_t)vertices * *outWords); free(nothing);
    uint32_t used = 0; BOOL indices = NO, aside = NO; NSString *wrong = nil;
    uint32_t *words = calloc(program->uniform_count + 1, 4);
    for (uint32_t i = 0; i < program->uniform_count && wrong == nil; i++) {
        const struct v3dc_uniform u = program->uniforms[i];
        switch (u.kind) {
        case V3DC_CONSTANT: words[i] = u.value; break;
        case V3DC_PROGRAM_ADDRESS: words[i] = CODE + u.value; break;
        case V3DC_VIEWPORT_X_SCALE: words[i] = bits(kScale[0]); break;
        case V3DC_VIEWPORT_Y_SCALE: words[i] = bits(kScale[1]); break;
        case V3DC_VIEWPORT_Z_SCALE: words[i] = bits(kScale[2]); break;
        case V3DC_VIEWPORT_Z_OFFSET: words[i] = bits(kScale[3]); break;
        case V3DC_BUFFER_ADDRESS: case V3DC_STORAGE_ADDRESS:
            if (u.buffer >= 29 || t->buffers[u.buffer] == nil) { wrong = [NSString stringWithFormat:@"it reads buffer %u, which the function has not", u.buffer]; break; }
            if (((p->vertex_buffers | p->vertex_written) >> u.buffer & 1) == 0 || (!sorting && (p->vertex_drawn >> u.buffer & 1) == 0)) wrong = [NSString stringWithFormat:@"it reads buffer %u and does not say so", u.buffer];
            used |= 1u << u.buffer; words[i] = BUFFER + (u.buffer << APART) + t->offsets[u.buffer] + u.value; break;
        case V3DC_SPILL_ADDRESS: aside = YES; words[i] = ASIDE; break;
        case V3DC_PATCH_INDICES:
            if (t->patch.index_bytes == 0 || u.buffer != 0) wrong = @"it wants indices of control points, and there are none";
            indices = YES; words[i] = INDEX + t->indexOffset + u.value; break;
        case V3DC_PARAMETER:
            if (u.value == V3DC_PATCH_POINTS_WORD) { words[i] = t->points; break; }
            if (u.value >= V3DC_PATCH_STRIDE_WORD && u.value < V3DC_PATCH_STRIDE_WORD + 31 && t->later[u.value - V3DC_PATCH_STRIDE_WORD]) { words[i] = t->strides[u.value - V3DC_PATCH_STRIDE_WORD]; break; }
            wrong = [NSString stringWithFormat:@"it wants word %u of the draw", u.value]; break;
        default: wrong = [NSString stringWithFormat:@"it wants a uniform of the kind %u", u.kind]; break;
        }
    }
    bytesTo(f, UNIFORMS, words, 4 * ((size_t)program->uniform_count + 1)); free(words);
    for (uint32_t b = 0; b < 29; b++) if (used >> b & 1) bytesTo(f, BUFFER + (b << APART), t->buffers[b].contents, t->buffers[b].length);
    if (aside) fprintf(f, "span %x %x\n", ASIDE, 4 * 16 * program->spill_bytes); // of a V3D's 16 processors
    if (indices) bytesTo(f, INDEX, t->indices.contents, t->indices.length);
    fprintf(f, "stored out %x %x\n", OUT, 4 * vertices * *outWords);
    if (fclose(f) != 0) wrong = @"the job cannot be written";
    return wrong;
}

static BOOL runs(NSArray<NSString *> *jobs)
{
    NSTask *task = [NSTask new]; task.launchPath = @"build/qpu-run"; task.arguments = [@[@""] arrayByAddingObjectsFromArray:jobs];
    task.environment = @{@"QPURUN_STRICT": @"1"}; NSPipe *said = [NSPipe pipe]; task.standardOutput = task.standardError = said;
    [task launch]; NSData *text = [said.fileHandleForReading readDataToEndOfFile]; [task waitUntilExit];
    if (task.terminationStatus != 0) printf("%.*s", (int)MIN(text.length, 600), (const char *)text.bytes);
    return task.terminationStatus == 0;
}

// Two floats of which one was worked out here and one there: the same, or as near as two orders of a few sums bring them
static BOOL alike(uint32_t a, uint32_t b, BOOL sums)
{
    const float x = number(a), y = number(b), tiny = 1.17549435e-38f;
    if (a == b || (isnan(x) && isnan(y)) || (fabsf(x) < tiny && fabsf(y) < tiny)) return YES;
    return fabsf(x - y) <= (sums ? 4e-6f * MAX(MAX(fabsf(x), fabsf(y)), 4.0f) : 2.4e-7f * MAX(fabsf(x), fabsf(y)));
}

static const uint8_t kInteger[WORDS] = {0,0,0,0, 0,0,0,0, 0,0,0, 0,0,0,0, 1,1,1,1, 1,1,1,1, 1,1, 1,1,1, 0,0,0,0, 0,0, 1,1,1, 1,1, 0, 1,1,1,1};
static BOOL ofHalf(int w) { return (w >= 11 && w < 15) || w == 39; } // those that were halves: the driver's compiler keeps the digits of 32 bits
static int s_places[WORDS + 1]; // of each word of what a function gives among what the program for drawing gives; the last: the primitive's number

// Functions as the compiler has read them, by name, as the plug-in keeps them in files: here in the folder
static int s_found, s_kept;
static NSString *keptAs(const uint64_t name[2]) { return [s_folder stringByAppendingFormat:@"/%016llx%016llx.v3dcf", name[0], name[1]]; }
static void *findFunction(const uint64_t name[2], size_t *bytes)
{ @autoreleasepool {
    NSData *data = [NSData dataWithContentsOfFile:keptAs(name)];
    void *copy = data != nil ? malloc(data.length) : NULL;
    if (copy != NULL) { memcpy(copy, data.bytes, *bytes = data.length); s_found++; }
    return copy;
} }
static void keepFunction(const uint64_t name[2], const void *data, size_t bytes) { @autoreleasepool { s_kept++; [[NSData dataWithBytes:data length:bytes] writeToFile:keptAs(name) atomically:YES]; } }

static BOOL s_refuses; // it is asked for what it has to refuse
// `known`: a buffer of the vertex function whose first 256 bytes the programs are made for, or NULL
static struct v3dc_pipeline *compiled(const char *name, const struct v3dc_patch *patch, id<MTLBuffer> known)
{
    NSData *vertex = [NSData dataWithContentsOfFile:[s_folder stringByAppendingFormat:@"/%s.bc", name]], *fragment = [NSData dataWithContentsOfFile:[s_folder stringByAppendingString:@"/everyone.bc"]];
    struct v3dc_options options = {.version = V3DC_VERSION, .gpu_patch = 10, .render_targets = 1, .float32_targets = 1, .samples = 1, .patch = *patch};
    if (known != nil) { options.known_count = 1; options.known[0].buffer = WHICH; options.known[0].bytes = known.contents; options.known[0].count = 256; }
    struct v3dc_pipeline *p = s_create(vertex.bytes, vertex.length, fragment.bytes, fragment.length, &options);
    if (p == NULL || p->error[0] != 0) { if (!s_refuses) printf("no programs for %s: %s\n", name, p != NULL ? p->error : "no memory"); if (p != NULL) s_free(p); return NULL; }
    return p;
}

// Which place the program for drawing gives each number: a function that gives 1 and on says it
static BOOL findPlaces(void)
{
    struct Trial t = {.function = &kFunctions[0], .patch.kind = V3DC_PATCH_QUAD};
    struct v3dc_pipeline *p = compiled("places", &t.patch, nil);
    if (p == NULL) return NO;
    struct Said one = {.patch = 7}; uint32_t words;
    NSString *job = [s_folder stringByAppendingString:@"/places.txt"], *wrong = writeJob(job.UTF8String, &t, p, NO, &one, 1, &words);
    if (wrong != nil || p->uses_primitive_id || p->varyings != WORDS - 4 + 1 || !runs(@[job])) { printf("the places are not found: %s\n", wrong.UTF8String ?: "its programs"); return NO; }
    s_free(p);
    NSData *out = [NSData dataWithContentsOfFile:[job stringByAppendingString:@".out.raw"]]; const uint32_t *o = out.bytes;
    for (int w = 4; w <= WORDS; w++) {
        const uint32_t wanted = w == WORDS ? PRIMITIVE : kInteger[w] ? (uint32_t)w + 1 : bits((float)w + 1);
        s_places[w] = -1;
        for (uint32_t k = 4; k < words; k++) if (o[k] == wanted) s_places[w] = (int)k;
        if (s_places[w] < 0) { printf("nothing gives number %d\n", w + 1); return NO; }
    }
    return YES;
}

// The same fragment function with patches and without, whose [[primitive_id]] comes from the vertex function or from the GPU, one after the other in
// one process; and pipelines for something else than their function is for
static BOOL othersRight(void)
{
    static const uint32_t zeros[64]; id<MTLBuffer> known = [s_device newBufferWithBytes:zeros length:sizeof(zeros) options:0];
    const struct v3dc_patch none = {0}, quad = {.kind = V3DC_PATCH_QUAD}, triangle = {.kind = V3DC_PATCH_TRIANGLE}, four = {.kind = V3DC_PATCH_QUAD, .points = 4};
    for (int k = 0; k < 8; k++) {
        const BOOL patches = (k ^ k >> 2) & 1;
        struct v3dc_pipeline *p = patches ? compiled("places", &quad, k & 2 ? known : nil) : compiled("ordinary", &none, k & 2 ? known : nil);
        if (p == NULL) return NO;
        const BOOL right = p->uses_primitive_id == !patches && p->varyings == WORDS - 4 + patches; s_free(p);
        if (!right) { printf("the number of a primitive comes from the wrong side %s patches\n", patches ? "with" : "without"); return NO; }
    }
    const struct { const char *name; const struct v3dc_patch *patch; } wrong[] = {{"places", &none}, {"places", &triangle}, {"places", &four}, {"ordinary", &quad}};
    for (int k = 0; k < 8; k++) {
        s_refuses = YES; struct v3dc_pipeline *p = compiled(wrong[k & 3].name, wrong[k & 3].patch, k & 4 ? known : nil); s_refuses = NO;
        if (p != NULL) { printf("%s is compiled for something that it is not for\n", wrong[k & 3].name); s_free(p); return NO; }
    }
    return YES;
}

static void fill(id<MTLBuffer> buffer, size_t from, size_t to, BOOL tame)
{
    uint32_t *w = buffer.contents;
    for (size_t i = from / 4; i < to / 4; i++) w[i] = tame ? bits((float)any(1 << 22) / (1 << 20) - 2) ^ any(256) : any(1 << 16) << 16 | any(1 << 16);
}

int main(int argc, char **argv)
{ @autoreleasepool {
    const BOOL again = argc == 5 && strcmp(argv[4], "kept") == 0;
    if (argc != 4 && !again) { fprintf(stderr, "patches <folder> <seed> <count>: see tools/patches.sh\n"); return 2; }
    s_folder = @(argv[1]); s_device = MTLCreateSystemDefaultDevice(); s_queue = [s_device newCommandQueue];
    NSError *error = nil; s_library = [s_device newLibraryWithURL:[NSURL fileURLWithPath:[s_folder stringByAppendingString:@"/patches.metallib"]] error:&error];
    NSString *bundle = NSProcessInfo.processInfo.environment[@"V3DBUNDLE"] ?: @"build/BroadcomV3D71MTLDriver.bundle";
    void *compiler = dlopen([bundle stringByAppendingString:@"/Contents/Frameworks/libBroadcomV3D71Compiler.dylib"].fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
    if (compiler != NULL) { s_create = dlsym(compiler, "v3dc_pipeline_create"); s_free = dlsym(compiler, "v3dc_pipeline_free"); }
    void (*keep)(v3dc_find_function *, v3dc_keep_function *) = compiler != NULL ? dlsym(compiler, "v3dc_keep_functions") : NULL;
    if (keep != NULL) keep(findFunction, keepFunction);
    setenv("V3DWORTH", "0", 1); // functions of a few instructions are kept too: these here
    if (s_library == nil || s_create == NULL || s_free == NULL) { printf("patches: no functions or no compiler: %s\n", dlerror() ?: error.localizedDescription.UTF8String); return 1; }
    if (!findPlaces() || !othersRight()) return 1;
    const uint64_t seed = strtoull(argv[2], NULL, 0); const int trials = atoi(argv[3]);
    static struct Said said[MOST], chosen[VERTICES];
    int wrong = 0, refused = 0, compared = 0; uint64_t vertices = 0, numbers = 0; NSCountedSet *functions = [NSCountedSet new], *formats = [NSCountedSet new];
    for (int n = 0; n < trials; n++) { @autoreleasepool {
        s_random = (seed + (uint64_t)n) * 0x9e3779b97f4a7c15ull; any(2);
        struct Trial t = {0}; makeUp(&t);
        NSMutableArray *held = [NSMutableArray new];
        for (int i = 0; i < 29; i++) {
            if (i < BUFFERS - 1 && t.strides[i] == 0 && !(i == 0 && t.function->attributes == 0)) continue;
            // (far: the first bytes and those that the indices name are filled, the others are noughts)
            const size_t from = FAR * (size_t)t.strides[i] & ~(size_t)3; const BOOL far = t.far && t.function->attributes != 0 && i < BUFFERS - 1 && from > BYTES;
            id<MTLBuffer> b = [s_device newBufferWithLength:i >= BUFFERS - 1 ? 1024 : far ? from + 449 * t.strides[i] + 256 & ~(size_t)3 : BYTES options:0]; [held addObject:b]; t.buffers[i] = b;
            if (b.length > 1 << APART) { printf("a buffer is larger than its place\n"); return 1; }
            fill(b, 0, far ? BYTES : b.length, t.function->sums);
            if (far) fill(b, from, b.length, t.function->sums);
            if (i == WHICH) for (int k = 0; k < 64; k++) ((uint32_t *)b.contents)[k] = any(5);
            if (i >= BUFFERS - 1) t.offsets[i] = 0;
        }
        id<MTLBuffer> indices = [s_device newBufferWithLength:4 * INDICES options:0], list = !t.listed ? nil : [s_device newBufferWithLength:64 options:0];
        for (uint32_t k = 0; k < INDICES; k++) { if (t.patch.index_bytes == 2) ((uint16_t *)indices.contents)[k] = (uint16_t)((t.far ? FAR : 0) + any(448)); else ((uint32_t *)indices.contents)[k] = any(448); }
        for (uint32_t k = 0; k < 16 && list != nil; k++) ((uint32_t *)list.contents)[k] = any(13) + (t.far && t.function->attributes == 0 ? 1 << 16 : 0);
        t.indices = indices; t.list = list;
        const int made = draw(&t, said);
        if (made <= 0) { refused++; continue; }
        const uint32_t count = MIN((uint32_t)made, (uint32_t)VERTICES);
        for (uint32_t k = 0; k < count; k++) chosen[k] = said[(uint64_t)k * (uint32_t)made / count];
        struct v3dc_pipeline *p = compiled(t.function->name, &t.patch, (seed + (uint64_t)n) % 3 == 0 ? t.buffers[WHICH] : nil);
        if (p == NULL) { printf("    %s\n", described(&t).UTF8String); wrong++; continue; }
        NSString *base = [s_folder stringByAppendingFormat:@"/job-%llu", seed + (uint64_t)n], *sort = [base stringByAppendingString:@"-sort.txt"], *drawing = [base stringByAppendingString:@"-draw.txt"];
        uint32_t sortWords = 0, words = 0;
        NSString *why = writeJob(sort.UTF8String, &t, p, YES, chosen, count, &sortWords) ?: writeJob(drawing.UTF8String, &t, p, NO, chosen, count, &words);
        if (why == nil && (p->uses_primitive_id || (p->vertex_written != 0) != t.function->writes)) why = @"it says something else of its functions than they are";
        s_free(p);
        if (why == nil && !runs(@[sort, drawing])) why = @"qpu-run finds something";
        NSData *sorted = [NSData dataWithContentsOfFile:[sort stringByAppendingString:@".out.raw"]], *drawn = [NSData dataWithContentsOfFile:[drawing stringByAppendingString:@".out.raw"]];
        for (uint32_t k = 0; k < count && why == nil; k++) {
            const uint32_t *s = (const uint32_t *)sorted.bytes + (size_t)k * sortWords, *d = (const uint32_t *)drawn.bytes + (size_t)k * words, *real = chosen[k].words;
            for (int w = 0; w <= WORDS && why == nil; w++) {
                const uint32_t gives = w < 4 ? s[w] : d[s_places[w]], ours = ofHalf(w) ? bits((float)(__fp16)number(gives)) : gives, theirs = w == WORDS ? PRIMITIVE + k : real[w];
                if (w == WORDS || kInteger[w] ? ours == theirs : alike(ours, theirs, t.function->sums)) { numbers++; continue; }
                why = [NSString stringWithFormat:@"vertex %u (patch %u, instance %u, place %g %g), number %d: %08x (%g) here, %08x (%g) on this Mac", k, chosen[k].patch, chosen[k].instance, chosen[k].at[0], chosen[k].at[1], w, ours, number(ours), theirs, number(theirs)];
            }
            // and where on the target it is, from the program for drawing too: 64ths of a pixel, and a depth
            const float x = number(real[0]), y = number(real[1]), z = number(real[2]), over = number(real[3]);
            if (why == nil && isfinite(x + y + z) && fabsf(over) > 0.01f && fabsf(x / over) < 100 && fabsf(y / over) < 100
                && (abs((int32_t)d[0] - (int32_t)rintf(x / over * kScale[0])) > 1 || abs((int32_t)d[1] - (int32_t)rintf(y / over * kScale[1])) > 1 || d[0] != s[4] || d[1] != s[5] || fabsf(number(d[2]) - (z / over * kScale[2] + kScale[3])) > 1e-5f * (1 + fabsf(z / over))))
                why = [NSString stringWithFormat:@"vertex %u is at %d %d %g on the target", k, (int32_t)d[0], (int32_t)d[1], number(d[2])];
        }
        compared++; vertices += count; [functions addObject:@(t.function->name)];
        for (int i = 0; i < 31; i++) if (t.patch.fetches[i].format != 0) [formats addObject:@(t.patch.fetches[i].format)];
        if (why == nil) { for (NSString *path in @[sort, drawing]) { unlink(path.UTF8String); unlink([path stringByAppendingString:@".out.raw"].UTF8String); } }
        else { printf("WRONG %llu: %s\n    %s\n", seed + (uint64_t)n, why.UTF8String, described(&t).UTF8String); wrong++; }
    } }
    NSMutableString *each = [NSMutableString new]; for (NSString *f in [functions.allObjects sortedArrayUsingSelector:@selector(compare:)]) [each appendFormat:@" %@ %lu", f, [functions countForObject:f]];
    printf("patches: %d pipelines, %llu vertices, %llu numbers alike, %lu formats; %d wrong, %d that this Mac does not make, %d functions out of files;%s\n", compared, vertices, numbers, formats.count, wrong, refused, s_found, each.UTF8String);
    if (again && (s_found == 0 || s_kept != 0)) { printf("patches: %d functions are not taken out of their files\n", s_kept); return 1; }
    if (!again && s_kept == 0) { printf("patches: no function is kept in a file\n"); return 1; }
    return wrong != 0 || compared == 0;
} }
