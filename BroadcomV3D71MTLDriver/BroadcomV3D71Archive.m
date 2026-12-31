// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Archive.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71Archive.h"
#import "BroadcomV3D71Arguments.h"
#import "BroadcomV3D71Compiler.h"
#import "BroadcomV3D71Compute.h"
#import "BroadcomV3D71Mesh.h"
#import "BroadcomV3D71States.h"
#import "BroadcomV3D71TileFunctions.h"
#import <CommonCrypto/CommonDigest.h>
#import <fcntl.h>
#import <os/lock.h>
#import <sys/stat.h>
#import <unistd.h>

#pragma mark Looking

static _Thread_local __unsafe_unretained BroadcomV3D71Looking *current;

@implementation BroadcomV3D71Looking
@end

BroadcomV3D71Looking *BroadcomV3D71LookIn(NSArray *archives)
{
    BroadcomV3D71Looking *looking = [BroadcomV3D71Looking new], *before = current;
    looking->before = before;
    looking->archives = before != nil ? before->archives : archives;
    if (before != nil) {
        looking->only = before->only;
        looking->taken = before->taken;
        looking->pipelines = before->pipelines;
    }
    current = looking;
    return looking;
}

void BroadcomV3D71LookedIn(BroadcomV3D71Looking *__strong *looking)
{
    BroadcomV3D71Looking *const before = (*looking)->before;
    if (before != nil) {
        before->missed |= (*looking)->missed;
        before->failed |= (*looking)->failed;
    }
    current = before;
}

BroadcomV3D71Looking *BroadcomV3D71LooksNow(void)
{
    return current;
}

#pragma mark Programs from outside

/// A truth in the file is 0 or 1: the compiler counts on that
#define TRUTH(value) (*(const uint8_t *)&(value) <= 1)

enum {
    kMostSpill = kBroadcomV3D71BufferLimit / (4 * 16), // what memory can be had for: each of 16 processors has four times that
    kMostShared = 1 << 16,
    kMostKeyBytes = 1 << 14,
    kGranularity = 64,
    kMostOfASlot = 1 << 20, // of a mesh's memory: 256 vertices and 1024 primitives with all the members that they can have are less
};

static BOOL soundProgram(const struct v3dc_program *program, uint32_t samplers, BOOL kernel, BOOL patches)
{
    if (program->instructions == 0 || program->table_words >= program->instructions || program->spill_bytes > kMostSpill || !TRUTH(program->four_threads) || !TRUTH(program->single_segment)) {
        return NO;
    }
    for (uint32_t i = 0; i < program->uniform_count; i++) {
        const struct v3dc_uniform u = program->uniforms[i];
        BOOL right = NO;
        switch ((enum v3dc_uniform_kind)u.kind) {
        case V3DC_CONSTANT: case V3DC_SPILL_ADDRESS:
            right = YES;
            break;
        case V3DC_VIEWPORT_X_SCALE: case V3DC_VIEWPORT_Y_SCALE: case V3DC_VIEWPORT_Z_OFFSET: case V3DC_VIEWPORT_Z_SCALE:
            right = !kernel;
            break;
        case V3DC_BLEND_COLOUR:
            right = !kernel && u.buffer < 4;
            break;
        case V3DC_BUFFER_ADDRESS: case V3DC_STORAGE_ADDRESS: case V3DC_OPTIONAL_ADDRESS:
            right = u.buffer < 31;
            break;
        case V3DC_STORAGE_BYTES:
            right = u.buffer < 31;
            break;
        case V3DC_PROGRAM_ADDRESS: // a place in its table, which is the end of the program: counted from the program's start
            right = u.value / 8 >= program->instructions - program->table_words && u.value / 8 < program->instructions;
            break;
        case V3DC_ROWS_ADDRESS: case V3DC_ROWS_BYTES:
            right = kernel && u.buffer < 32;
            break;
        case V3DC_NOWHERE:
            right = kernel;
            break;
        case V3DC_TEXTURE: case V3DC_IMAGE: case V3DC_TEXTURE_WIDTH: case V3DC_TEXTURE_HEIGHT: case V3DC_TEXTURE_DEPTH: case V3DC_TEXTURE_LAYERS:
        case V3DC_TEXTURE_LEVELS: case V3DC_TEXTURE_SAMPLES:
            right = u.buffer < 32;
            break;
        case V3DC_TEXTURE_STEP:
            right = u.buffer < 32 && u.value < 3;
            break;
        case V3DC_HANDED_STEP:
            right = !kernel && u.buffer < 32 && (u.value & 255) < 2 && u.value >> 8 < V3DC_NEAREST;
            break;
        case V3DC_SAMPLER:
            right = u.buffer < samplers;
            break;
        case V3DC_SAMPLER_LEVEL:
            right = u.buffer < V3DC_SAMPLERS && u.value <= V3DC_LEVEL_BIAS;
            break;
        case V3DC_GROUPS: case V3DC_GROUP_FIRST: case V3DC_GROUP_SIZE:
            right = kernel && u.buffer < 3;
            break;
        case V3DC_SHARED_ADDRESS: case V3DC_SHARED_BYTES:
            right = kernel;
            break;
        case V3DC_PARAMETER: // (`patches`: a draw has a patch, or indices of its own, only with such a pipeline; strides every draw has)
            right = kernel ? u.value < 3 || u.value == V3DC_LOG_WORD || (u.value >= V3DC_ORIGIN_WORD && u.value <= V3DC_MESH_VIEWS_WORD)
                : (u.value >= V3DC_LAYER_WORD && u.value <= V3DC_STENCIL_WORD) || u.value == V3DC_ALPHA_WORD
                    || (patches && u.value == V3DC_PATCH_POINTS_WORD) || (u.value >= V3DC_PATCH_STRIDE_WORD && u.value < V3DC_PATCH_STRIDE_WORD + 31);
            break;
        case V3DC_PATCH_INDICES:
            right = patches;
            break;
        case V3DC_MESH_ADDRESS: // (a draw or a dispatch that has no meshes does not run such a program)
            right = u.buffer <= V3DC_MESH_SLOTS;
            break;
        case V3DC_TEXTURE_TABLE: // no program for these is kept yet: the plug-in makes no rows (V3DC_TEXTURE_ROWS)
            break;
        case V3DC_KNOWN_WORD: // the number that belongs there is put in before anybody asks (putIn() in BroadcomV3D71Compiler.m)
            break;
        }
        if (!right) {
            return NO;
        }
    }
    return YES;
}

static BOOL soundTextures(const struct v3dc_textures *named)
{
    for (uint32_t i = 0; i < 32 + V3DC_SAMPLERS; i++) {
        const struct v3dc_place *place = i < 32 ? &named->texture_places[i] : &named->sampler_places[i - 32];
        if (place->buffer >= 31 && place->buffer != 0xff) {
            return NO;
        }
    }
    return TRUTH(named->elsewhere) && named->own_sampler_count <= V3DC_OWN_SAMPLERS;
}

static BOOL soundReach(const struct v3dc_reach *reach)
{
    if (reach->count > V3DC_FOUND || !TRUTH(reach->all)) {
        return NO;
    }
    for (uint32_t i = 0; i < reach->count; i++) {
        if (reach->at[i].buffer >= 31) {
            return NO;
        }
    }
    return YES;
}

/// Steps are made of steps before them, and lookups of steps that there are
static BOOL soundRegions(const struct v3dc_regions *r)
{
    if (!TRUTH(r->told) || r->step_count > V3DC_STEPS || r->lookup_count > V3DC_LOOKUPS) {
        return NO;
    }
    for (uint32_t i = 0; i < 32; i++) {
        if (r->textures[i] > V3DC_REGION_UNKNOWN) {
            return NO;
        }
    }
    for (uint32_t i = 0; i < r->step_count; i++) {
        const struct v3dc_step *s = &r->steps[i];
        // (the first kinds are made of none: `a` is a number from the vertices, of 64 at most, or a direction)
        if (s->kind > V3DC_STEP_UNSIGNED || (s->kind < V3DC_STEP_MORE ? s->a >= 64 || s->b != 0 || s->buffer >= V3DC_PLACES : s->a >= i || s->b >= i)) {
            return NO;
        }
    }
    for (uint32_t i = 0; i < r->lookup_count; i++) {
        const struct v3dc_lookup *l = &r->lookups[i];
        if (l->texture >= 32 || l->place[0] >= r->step_count || l->place[1] >= r->step_count || (l->by[0] >= r->step_count && l->by[0] != 0xff)
            || (l->by[1] >= r->step_count && l->by[1] != 0xff)) {
            return NO;
        }
    }
    return YES;
}

static BOOL soundStage(const struct v3dc_stage *stage)
{
    return TRUTH(stage->reads_vertex_id) && TRUTH(stage->reads_instance_id) && TRUTH(stage->reads_base_instance);
}

static uint32_t samplersOf(const struct v3dc_textures *named)
{
    return named->mixed != 0 ? V3DC_ALL_SAMPLER_RECORDS : V3DC_SAMPLER_RECORDS;
}

BOOL BroadcomV3D71SoundPipeline(const struct v3dc_pipeline *p, BOOL patches)
{
    for (uint32_t i = 0; i < p->attribute_count; i++) { // (how many, and their places, programsOf() has looked at)
        const struct v3dc_attribute *a = &p->attributes[i];
        if (a->bin_values > 4 || a->values > 4 || a->floats > 1) {
            return NO;
        }
    }
    return soundProgram(&p->fragment, samplersOf(&p->fragment_textures), NO, patches) && soundProgram(&p->vertex, samplersOf(&p->vertex_textures), NO, patches)
        && soundProgram(&p->bin, samplersOf(&p->vertex_textures), NO, patches) && soundTextures(&p->vertex_textures) && soundTextures(&p->fragment_textures)
        && soundReach(&p->vertex_finds) && soundReach(&p->vertex_puts) && soundReach(&p->fragment_puts) && soundReach(&p->vertex_takes)
        && soundReach(&p->fragment_takes) && soundRegions(&p->fragment_regions) && soundStage(&p->bin_stage) && soundStage(&p->vertex_stage) && p->xy_granularity == kGranularity
        && ((p->vertex_far | p->fragment_far) & V3DC_ELSEWHERE) == 0 && p->stencil <= V3DC_STENCIL_EACH
        && p->render_targets <= 0xff && p->varyings <= V3DC_FLAG_WORDS * 24 && TRUTH(p->vertex_counts)
        && TRUTH(p->writes_z) && TRUTH(p->disable_early_z) && TRUTH(p->uses_center_w) && TRUTH(p->uses_primitive_id) && TRUTH(p->locks_scoreboard_on_first_switch)
        && TRUTH(p->uses_implicit_point_line_varyings) && TRUTH(p->each_sample) && TRUTH(p->writes_point_size) && TRUTH(p->sizes_points)
        && TRUTH(p->writes_layer) && TRUTH(p->writes_viewport) && TRUTH(p->chooses_viewport) && TRUTH(p->asks_base_instance) && TRUTH(p->prints)
        && TRUTH(p->reads_targets) && p->tile_bytes <= kMostData;
}

/// What a mesh function makes, by which the memory for it is asked for and its primitives are drawn
static BOOL soundMesh(const struct v3dc_mesh *mesh)
{
    return mesh->bytes <= kMostOfASlot && mesh->bytes % 16 == 0 && mesh->vertices <= 256 && mesh->primitives <= 1024 && mesh->corners <= 3
        && (mesh->bytes == 0 || (mesh->corners != 0 && mesh->bytes >= 16 + mesh->primitives * mesh->corners)) && mesh->payload <= 16384;
}

BOOL BroadcomV3D71SoundKernel(const struct v3dc_kernel *k, const uint16_t size[3])
{
    return soundProgram(&k->program, samplersOf(&k->textures), YES, NO) && soundTextures(&k->textures) && k->shared_bytes <= kMostShared && k->second_bytes <= k->shared_bytes
        && ((k->far_buffers | k->optional_buffers) & V3DC_ELSEWHERE) == 0 // (there are 31 buffers, and the last bit is for none in these)
        && k->size[0] == size[0] && k->size[1] == size[1] && k->size[2] == size[2] && (k->threads == 1 || k->threads == 2 || k->threads == 4)
        && soundReach(&k->puts) && k->block_bytes <= kMostShared && k->hardware >= 1 && k->hardware <= 256 && (k->width == 16 || k->width == 32)
        && k->hardware <= (uint64_t)size[0] * size[1] * size[2] // (fewer threads of the GPU's do the work of several each, never more: fold.c)
        && TRUTH(k->barrier) && TRUTH(k->supergroups) && TRUTH(k->prints) && TRUTH(k->prints_nowhere) && soundMesh(&k->mesh);
}

BOOL BroadcomV3D71SoundKeys(const struct v3dc_keys *keys)
{
    uint32_t bytes = 0;
    if (keys->count > V3DC_KEYS || !TRUTH(keys->writes_stencil) || !TRUTH(keys->writes_images)) {
        return NO;
    }
    for (uint32_t i = 0; i < keys->count; i++) {
        const struct v3dc_key *key = &keys->keys[i];
        if (!TRUTH(key->vertex) || key->bytes == 0 || key->bytes % 4 != 0 || key->bytes > kMostKeyBytes - bytes || key->offset > UINT32_MAX / 2) {
            return NO;
        }
        bytes += key->bytes;
    }
    return YES;
}

#pragma mark The file

// A head, a table of what there is by name, and the bytes of each, one after the other in the table's order. The numbers are a Pi's and a Mac's, the
// lowest byte first. A program's file on a disk is input like any other: it may be cut, changed or made up. So a file is read once, as a whole, into
// memory that nobody else writes, and nothing of it is used before its digest is right and each piece is exactly where the table has to have it.

struct ArchiveHead {
    char magic[8];
    uint32_t form;                 // kForm
    uint32_t version;              // V3DC_VERSION
    uint8_t compiler[16];          // which making of programs these are (struct v3dc_made)
    uint32_t count;                // of the table
    uint32_t nothing;              // 0
    uint64_t bytes;                // of the whole file
    uint8_t digest[CC_SHA256_DIGEST_LENGTH]; // of the head before this and of all bytes after it
};

struct ArchiveEntry {
    uint8_t name[CC_SHA256_DIGEST_LENGTH]; // each greater than the one before
    uint64_t at, bytes;                    // `at` a multiple of 8; between two there are zeros
};

static const char kMagic[8] = "V3Darch";
enum { kForm = 1, kMostArchiveBytes = 256 << 20 };

static void digestOf(const uint8_t *file, size_t bytes, uint8_t digest[CC_SHA256_DIGEST_LENGTH])
{
    CC_SHA256_CTX sum;
    CC_SHA256_Init(&sum);
    CC_SHA256_Update(&sum, file, offsetof(struct ArchiveHead, digest));
    CC_SHA256_Update(&sum, file + sizeof(struct ArchiveHead), (CC_LONG)(bytes - sizeof(struct ArchiveHead)));
    CC_SHA256_Final(digest, &sum);
}

/// A name's 32 bytes. NO: it is no name.
static BOOL bytesOfName(NSString *name, uint8_t bytes[CC_SHA256_DIGEST_LENGTH])
{
    char digits[2 * CC_SHA256_DIGEST_LENGTH + 1];
    if (![name getCString:digits maxLength:sizeof(digits) encoding:NSASCIIStringEncoding] || strspn(digits, "0123456789abcdef") != sizeof(digits) - 1) {
        return NO;
    }
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        const char high = digits[2 * i], low = digits[2 * i + 1];
        bytes[i] = (uint8_t)((high <= '9' ? high - '0' : high - 'a' + 10) << 4 | (low <= '9' ? low - '0' : low - 'a' + 10));
    }
    return YES;
}

static NSString *nameOfBytes(const uint8_t bytes[CC_SHA256_DIGEST_LENGTH])
{
    char digits[2 * CC_SHA256_DIGEST_LENGTH];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        digits[2 * i] = "0123456789abcdef"[bytes[i] >> 4];
        digits[2 * i + 1] = "0123456789abcdef"[bytes[i] & 15];
    }
    return [[NSString alloc] initWithBytes:digits length:sizeof(digits) encoding:NSASCIIStringEncoding];
}

/// What writeOf() made, taken apart. Nil: these bytes are not that. `ofOthers`: they are, but by a compiler that makes other programs, and hold nothing for this one.
static NSMutableDictionary<NSString *, NSData *> *programsIn(NSData *file, BOOL *ofOthers)
{
    struct ArchiveHead head;
    const uint8_t *all = file.bytes;
    if (file.length < sizeof(head) || file.length > kMostArchiveBytes) {
        return nil;
    }
    memcpy(&head, all, sizeof(head));
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    digestOf(all, file.length, digest);
    if (memcmp(head.magic, kMagic, sizeof(kMagic)) != 0 || head.form != kForm || head.nothing != 0 || head.bytes != file.length
        || memcmp(head.digest, digest, sizeof(digest)) != 0 || head.count > (file.length - sizeof(head)) / sizeof(struct ArchiveEntry)) {
        return nil;
    }
    NSMutableDictionary<NSString *, NSData *> *programs = [NSMutableDictionary dictionary];
    *ofOthers = !BroadcomV3D71ReadsMaking(head.version, head.compiler);
    size_t next = sizeof(head) + head.count * sizeof(struct ArchiveEntry);
    uint8_t last[CC_SHA256_DIGEST_LENGTH];
    for (uint32_t i = 0; i < head.count; i++) {
        struct ArchiveEntry entry;
        memcpy(&entry, all + sizeof(head) + i * sizeof(entry), sizeof(entry));
        // (what is left of the file bounds the length before anything is added to it)
        if (entry.at != next || entry.bytes == 0 || entry.bytes > file.length - next || (i != 0 && memcmp(entry.name, last, sizeof(last)) <= 0)) {
            return nil;
        }
        memcpy(last, entry.name, sizeof(last));
        if (!*ofOthers) {
            programs[nameOfBytes(entry.name)] = [file subdataWithRange:NSMakeRange((NSUInteger)entry.at, (NSUInteger)entry.bytes)];
        }
        next += entry.bytes;
        for (; next % 8 != 0; next++) {
            if (next >= file.length || all[next] != 0) {
                return nil;
            }
        }
    }
    return next == file.length ? programs : nil;
}

/// An archive's file. Nil: it would be larger than one that is opened again.
static NSData *writeOf(NSDictionary<NSString *, NSData *> *programs)
{
    NSArray<NSString *> *names = [programs.allKeys sortedArrayUsingSelector:@selector(compare:)]; // (digits before letters: the order of the bytes)
    size_t bytes = sizeof(struct ArchiveHead) + names.count * sizeof(struct ArchiveEntry);
    for (NSString *name in names) {
        bytes += (programs[name].length + 7) & ~(size_t)7;
        if (bytes > kMostArchiveBytes) {
            return nil;
        }
    }
    NSMutableData *file = [NSMutableData dataWithLength:bytes];
    uint8_t *all = file.mutableBytes;
    struct ArchiveHead head = {.form = kForm, .version = V3DC_VERSION, .count = (uint32_t)names.count, .bytes = bytes};
    memcpy(head.magic, kMagic, sizeof(kMagic));
    NSData *compiler = BroadcomV3D71Making();
    memcpy(head.compiler, compiler.bytes, MIN(compiler.length, sizeof(head.compiler)));
    size_t next = sizeof(head) + names.count * sizeof(struct ArchiveEntry), i = 0;
    for (NSString *name in names) {
        NSData *program = programs[name];
        struct ArchiveEntry entry = {.at = next, .bytes = program.length};
        if (!bytesOfName(name, entry.name)) {
            return nil;
        }
        memcpy(all + sizeof(head) + i++ * sizeof(entry), &entry, sizeof(entry));
        memcpy(all + next, program.bytes, program.length);
        next += (program.length + 7) & ~(size_t)7;
    }
    memcpy(all, &head, sizeof(head));
    digestOf(all, bytes, head.digest);
    memcpy(all, &head, sizeof(head));
    return file;
}

/// A plain file whole, if it begins as ours do. Nil and `ours`: it begins so, and is too large or could not be read. `is`: the file, all zeros if there is none.
static NSData *fileAt(NSURL *url, BOOL *ours, struct stat *is)
{
    *ours = NO;
    memset(is, 0, sizeof(*is));
    // (not to wait for what is no plain file)
    const int from = url.isFileURL ? open(url.fileSystemRepresentation, O_RDONLY | O_NONBLOCK | O_CLOEXEC) : -1;
    if (from < 0) {
        return nil;
    }
    NSMutableData *bytes = nil;
    char magic[sizeof(kMagic)];
    if (fstat(from, is) == 0 && S_ISREG(is->st_mode) && pread(from, magic, sizeof(magic), 0) == (ssize_t)sizeof(magic)
        && memcmp(magic, kMagic, sizeof(magic)) == 0) {
        *ours = YES;
        const size_t count = is->st_size <= kMostArchiveBytes ? (size_t)is->st_size : 0;
        bytes = count != 0 ? [NSMutableData dataWithLength:count] : nil;
        size_t done = 0;
        for (ssize_t got = 1; bytes != nil && done < count && got > 0; done += got > 0 ? (size_t)got : 0) {
            got = read(from, (uint8_t *)bytes.mutableBytes + done, count - done);
        }
        bytes = done == count ? bytes : nil;
    }
    close(from);
    return bytes;
}

#pragma mark The archive

/// The makers of the device's that say why there is no pipeline
@interface BroadcomV3D71Device (Makers)
- (id<MTLRenderPipelineState>)meshPipelineWithDescriptor:(MTLMeshRenderPipelineDescriptor *)descriptor options:(MTLPipelineOption)options
                                              reflection:(MTLAutoreleasedRenderPipelineReflection *)reflection told:(BOOL)told
                                                   error:(NSError **)error __attribute__((ns_returns_retained));
- (id<MTLRenderPipelineState>)renderPipelineWithDescriptor:(MTLRenderPipelineDescriptor *)descriptor meshes:(BroadcomV3D71MeshPipeline *)meshes
                                                   options:(MTLPipelineOption)options
                                                reflection:(MTLAutoreleasedRenderPipelineReflection *)reflection told:(BOOL)told
                                                     error:(NSError **)error __attribute__((ns_returns_retained));
- (id<MTLComputePipelineState>)computePipelineWithDescriptor:(MTLComputePipelineDescriptor *)descriptor options:(MTLPipelineOption)options
                                                  reflection:(MTLAutoreleasedComputePipelineReflection *)reflection told:(BOOL)told
                                                       error:(NSError **)error __attribute__((ns_returns_retained));
@end

static BOOL refuse(NSError **error, MTLBinaryArchiveError code, NSString *why)
{
    if (error != NULL) {
        *error = [NSError errorWithDomain:MTLBinaryArchiveDomain code:(NSInteger)code userInfo:@{NSLocalizedDescriptionKey : why}];
    }
    return NO;
}

@implementation BroadcomV3D71ArchivedPrograms

- (instancetype)initWithPrograms:(NSMutableDictionary<NSString *, NSData *> *)programs
{
    self = [super init];
    if (self != nil) {
        lock = OS_UNFAIR_LOCK_INIT;
        byName = programs;
    }
    return self;
}

- (NSData *)bytesOf:(NSString *)name
{
    os_unfair_lock_lock(&lock);
    NSData *bytes = byName[name];
    os_unfair_lock_unlock(&lock);
    return bytes;
}

@end

@implementation BroadcomV3D71BinaryArchive {
    BroadcomV3D71Device *_ours;
    os_unfair_lock _lock; // of _pipelines
    // Those added, whose programs are taken when the archive is written, and the programs of the archives that each was added with, but for this one's: a draw
    // or a dispatch may have found its own there, and then nothing else keeps them. (Not the archives: two that are added to with both named would hold each
    // other for ever.)
    NSMutableDictionary<NSString *, NSArray<BroadcomV3D71ArchivedPrograms *> *> *_pipelines;
    BroadcomV3D71ArchivedPrograms *_programs;
    dev_t _othersDisk;                    // the file that the archive was opened from, if it holds programs of other GPUs, which are not kept
    ino_t _othersFile;
}

/// A file of ours is read here. Any other is Metal's to judge, which has an error for what is no archive. One of another GPU's is an archive that has nothing
/// for this one, as Metal's own rules have it: a program ships one file for all the GPUs that it knows.
- (instancetype)initWithDevice:(id<MTLDevice>)device descriptor:(MTLBinaryArchiveDescriptor *)descriptor error:(NSError **)error
{
    BroadcomV3D71Device *const ours = (BroadcomV3D71Device *)device;
    NSMutableDictionary<NSString *, NSData *> *programs = [NSMutableDictionary dictionary];
    BOOL own = NO, ofOthers = NO;
    struct stat is = {0};
    NSURL *const url = descriptor.url;
    if (url != nil) {
        NSData *file = fileAt(url, &own, &is);
        if (own) {
            BroadcomV3D71LoadCompiler(ours);
            programs = file != nil ? programsIn(file, &ofOthers) : nil;
            descriptor = [MTLBinaryArchiveDescriptor new];
        }
    }
    self = [super initWithDevice:device descriptor:descriptor error:error];
    if (self == nil) {
        return nil;
    }
    if (programs == nil) {
        [ours say:[NSString stringWithFormat:@"the archive %@ is damaged, and is not opened", url.path]];
        refuse(error, MTLBinaryArchiveErrorInvalidFile, [NSString stringWithFormat:@"The file %@ is damaged: it is not as an archive was written.", url]);
        return nil;
    }
    if (ofOthers) {
        [ours note:[NSString stringWithFormat:@"the archive %@ is of another version of the driver's compiler, and has nothing for this one", url.path]];
    } else if (own) {
        [ours note:[NSString stringWithFormat:@"the archive %@ has %lu programs and answers", url.path, (unsigned long)programs.count]];
    }
    _ours = ours;
    _lock = OS_UNFAIR_LOCK_INIT;
    _programs = [[BroadcomV3D71ArchivedPrograms alloc] initWithPrograms:programs];
    _pipelines = [NSMutableDictionary dictionary];
    if (url != nil && !own) {
        _othersDisk = is.st_dev;
        _othersFile = is.st_ino;
    }
    return self;
}

- (NSData *)bytesOf:(NSString *)name
{
    return [_programs bytesOf:name];
}

/// Under the programs' lock. Of a list of kinds what both have: the archive's own may name kinds that this process has never met
static void addPrograms(NSMutableDictionary<NSString *, NSData *> *to, NSDictionary<NSString *, NSData *> *more)
{
    for (NSString *name in more) {
        NSData *const there = to[name], *const one = more[name];
        to[name] = there != nil && BroadcomV3D71IsKinds(there) && BroadcomV3D71IsKinds(one) ? BroadcomV3D71JoinedKinds(one, there) : one;
    }
}

/// Takes what a pipeline was made with, and what was compiled for its draws before
- (void)take:(BroadcomV3D71Looking *)looking
{
    NSMutableDictionary<NSString *, NSData *> *all = [looking->taken mutableCopy];
    for (NSString *pipeline in looking->pipelines) {
        addPrograms(all, BroadcomV3D71ProgramsOf(pipeline, looking->archives));
    }
    NSMutableArray<BroadcomV3D71ArchivedPrograms *> *others = [NSMutableArray array];
    for (id archive in looking->archives) {
        if (archive != self && [archive isKindOfClass:[BroadcomV3D71BinaryArchive class]]) {
            [others addObject:((BroadcomV3D71BinaryArchive *)archive)->_programs];
        }
    }
    os_unfair_lock_lock(&_programs->lock);
    addPrograms(_programs->byName, all);
    os_unfair_lock_unlock(&_programs->lock);
    os_unfair_lock_lock(&_lock);
    for (NSString *pipeline in looking->pipelines) {
        NSMutableArray<BroadcomV3D71ArchivedPrograms *> *joined = [NSMutableArray arrayWithArray:_pipelines[pipeline] ?: @[]];
        for (BroadcomV3D71ArchivedPrograms *programs in others) {
            if ([joined indexOfObjectIdenticalTo:programs] == NSNotFound) {
                [joined addObject:programs];
            }
        }
        _pipelines[pipeline] = joined;
    }
    os_unfair_lock_unlock(&_lock);
}

/// `make` makes the pipeline that is added, which says why if it cannot be
- (BOOL)addWithArchives:(NSArray *)archives make:(id (^)(NSError **error))make error:(NSError **)error
{
    BROADCOMV3D71_LOOKING(looking, archives);
    looking->taken = [NSMutableDictionary dictionary];
    looking->pipelines = [NSMutableSet set];
    NSError *why = nil;
    const id made = make(&why);
    if (made == nil || looking->failed) {
        if (error != NULL) {
            *error = why;
        }
        return why != nil ? NO : refuse(error, MTLBinaryArchiveErrorCompilationFailure, @"The driver has no program for the pipeline: its log says why.");
    }
    [self take:looking];
    return YES;
}

- (BOOL)addRenderPipelineFunctionsWithDescriptor:(MTLRenderPipelineDescriptor *)descriptor error:(NSError **)error
{
    return [self addRenderPipelineFunctionsWithDescriptor:descriptor options:MTLPipelineOptionNone error:error];
}

- (BOOL)addRenderPipelineFunctionsWithDescriptor:(MTLRenderPipelineDescriptor *)descriptor options:(NSUInteger)options error:(NSError **)error
{
    descriptor = [descriptor copy];
    BroadcomV3D71Device *const ours = _ours;
    return [self addWithArchives:descriptor.binaryArchives make:^id(NSError **why) {
        return [ours renderPipelineWithDescriptor:descriptor meshes:nil options:options & MTLPipelineOptionFailOnBinaryArchiveMiss reflection:NULL told:YES error:why];
    } error:error];
}

/// A kernel's program is for one size of threadgroups. Where the descriptor says which, and the program goes by nothing else that only a dispatch
/// knows, it is made now. The others are taken from what has been dispatched.
static void makeNow(BroadcomV3D71ComputePipelineState *state, MTLSize size, NSArray<id<MTLBinding>> *(^bindings)(void))
{
    if (state == nil || size.width * size.height * size.depth == 0) {
        return;
    }
    for (id<MTLBinding> binding in bindings()) {
        if (binding.type != MTLBindingTypeBuffer && binding.type != MTLBindingTypeSampler && binding.type != MTLBindingTypeObjectPayload) {
            return; // (textures count by their formats)
        }
    }
    const uint32_t none[31] = {0};
    [state programForSize:size lengths:none bounded:0 wide:0];
}

- (BOOL)addComputePipelineFunctionsWithDescriptor:(MTLComputePipelineDescriptor *)descriptor error:(NSError **)error
{
    return [self addComputePipelineFunctionsWithDescriptor:descriptor options:MTLPipelineOptionNone error:error];
}

- (BOOL)addComputePipelineFunctionsWithDescriptor:(MTLComputePipelineDescriptor *)descriptor options:(NSUInteger)options error:(NSError **)error
{
    descriptor = [descriptor copy];
    BroadcomV3D71Device *const ours = _ours;
    return [self addWithArchives:descriptor.binaryArchives make:^id(NSError **why) {
        BroadcomV3D71ComputePipelineState *state = (BroadcomV3D71ComputePipelineState *)
            [ours computePipelineWithDescriptor:descriptor options:options & MTLPipelineOptionFailOnBinaryArchiveMiss reflection:NULL told:YES error:why];
        makeNow(state, descriptor.requiredThreadsPerThreadgroup, ^{ return BroadcomV3D71ReflectionOfKernel(ours, descriptor, MTLPipelineOptionBindingInfo).bindings; });
        return state;
    } error:error];
}

- (BOOL)addMeshRenderPipelineFunctionsWithDescriptor:(MTLMeshRenderPipelineDescriptor *)descriptor error:(NSError **)error
{
    return [self addMeshRenderPipelineFunctionsWithDescriptor:descriptor options:MTLPipelineOptionNone error:error];
}

- (BOOL)addMeshRenderPipelineFunctionsWithDescriptor:(MTLMeshRenderPipelineDescriptor *)descriptor options:(NSUInteger)options error:(NSError **)error
{
    descriptor = [descriptor copy];
    BroadcomV3D71Device *const ours = _ours;
    return [self addWithArchives:descriptor.binaryArchives make:^id(NSError **why) {
        BroadcomV3D71RenderPipelineState *state = (BroadcomV3D71RenderPipelineState *)
            [ours meshPipelineWithDescriptor:descriptor options:options & MTLPipelineOptionFailOnBinaryArchiveMiss reflection:NULL told:YES error:why];
        makeNow(state.meshes.object, descriptor.requiredThreadsPerObjectThreadgroup,
                ^{ return BroadcomV3D71ReflectionOfMeshes(ours, descriptor, MTLPipelineOptionBindingInfo).objectBindings; });
        makeNow(state.meshes.mesh, descriptor.requiredThreadsPerMeshThreadgroup,
                ^{ return BroadcomV3D71ReflectionOfMeshes(ours, descriptor, MTLPipelineOptionBindingInfo).meshBindings; });
        return state;
    } error:error];
}

- (BOOL)addTileRenderPipelineFunctionsWithDescriptor:(MTLTileRenderPipelineDescriptor *)descriptor error:(NSError **)error
{
    return [self addTileRenderPipelineFunctionsWithDescriptor:descriptor options:MTLPipelineOptionNone error:error];
}

- (BOOL)addTileRenderPipelineFunctionsWithDescriptor:(MTLTileRenderPipelineDescriptor *)descriptor options:(NSUInteger)options error:(NSError **)error
{
    descriptor = [descriptor copy];
    BroadcomV3D71Device *const ours = _ours;
    return [self addWithArchives:descriptor.binaryArchives make:^id(NSError **why) {
        return [ours tilePipelineWithDescriptor:descriptor options:options & MTLPipelineOptionFailOnBinaryArchiveMiss reflection:NULL told:YES error:why];
    } error:error];
}

- (BOOL)serializeToURL:(NSURL *)url error:(NSError **)error
{
    os_unfair_lock_lock(&_lock);
    NSDictionary<NSString *, NSArray<BroadcomV3D71ArchivedPrograms *> *> *pipelines = [_pipelines copy];
    os_unfair_lock_unlock(&_lock);
    NSMutableDictionary<NSString *, NSData *> *more = [NSMutableDictionary dictionary];
    for (NSString *pipeline in pipelines) { // what their draws and dispatches had compiled since they were added
        addPrograms(more, BroadcomV3D71ProgramsOf(pipeline, pipelines[pipeline]));
    }
    os_unfair_lock_lock(&_programs->lock);
    addPrograms(_programs->byName, more);
    NSDictionary<NSString *, NSData *> *all = [_programs->byName copy];
    os_unfair_lock_unlock(&_programs->lock);
    if (!url.isFileURL) {
        return refuse(error, MTLBinaryArchiveErrorInvalidFile, @"An archive is written into a file, and the URL names none.");
    }
    if (all.count == 0) {
        return refuse(error, MTLBinaryArchiveErrorCompilationFailure, @"There is nothing in the archive to write.");
    }
    if (BroadcomV3D71Making() == nil) {
        return refuse(error, MTLBinaryArchiveErrorInternalError, @"The driver's compiler does not say which it is, by which its programs would be found again.");
    }
    struct stat is;
    if (_othersFile != 0 && stat(url.fileSystemRepresentation, &is) == 0 && is.st_dev == _othersDisk && is.st_ino == _othersFile) {
        return refuse(error, MTLBinaryArchiveErrorInvalidFile,
                      @"The archive was opened from that file, which holds programs for other GPUs: writing it would lose them. Another file can be written.");
    }
    NSData *file = writeOf(all);
    if (file == nil) {
        return refuse(error, MTLBinaryArchiveErrorInternalError, @"The archive is larger than one that can be opened again.");
    }
    return [file writeToURL:url options:NSDataWritingAtomic error:error];
}

// What the driver does not make has no place in an archive either

- (BOOL)addFunctionWithDescriptor:(MTLFunctionDescriptor *)descriptor library:(id<MTLLibrary>)library error:(NSError **)error
{
    BroadcomV3D71Lacks(_ours, @"functions compiled apart", error);
    return NO;
}

/// A stitched library is put together again from its description, and its functions are compiled with the pipelines that call them
- (BOOL)addLibraryWithDescriptor:(MTLStitchedLibraryDescriptor *)descriptor error:(NSError **)error
{
    BroadcomV3D71Lacks(_ours, @"libraries compiled apart", error);
    return NO;
}

@end

@implementation BroadcomV3D71DynamicLibrary

/// The functions as Metal keeps them: a compiled library as any other, which every GPU's driver can open
- (BOOL)serializeToURL:(NSURL *)url options:(NSUInteger)options error:(NSError **)error
{
    NSData *const file = (NSData *)self.airData;
    NSString *const why = !url.isFileURL ? @"A library is written into a file, and the URL names none." : file.length == 0 ? @"The library was opened from a file without its functions as AIR." : nil;
    if (why != nil) {
        if (error != NULL) {
            *error = [NSError errorWithDomain:MTLDynamicLibraryDomain code:MTLDynamicLibraryErrorInvalidFile userInfo:@{NSLocalizedDescriptionKey : why}];
        }
        return NO;
    }
    return [file writeToURL:url options:NSDataWritingAtomic error:error];
}

- (BOOL)serializeToURL:(NSURL *)url error:(NSError **)error
{
    return [self serializeToURL:url options:0 error:error];
}

@end
