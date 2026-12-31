// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  keptnumbers.m
//
//  Programs for known numbers in the folder of kept ones (BroadcomV3D71KeptFor(), BroadcomV3D71KeepNumbers()): what was kept comes back as it was, to the general program that it was made beside and to
//  no other; at most 32 for one, those in use before those that are not; what does not count of a word is not written; and files that are cut, hurt or made up are not used and end nothing. The
//  programs are made up: nothing is compiled, and no GPU is asked. keptnumbers <folder that is empty>
//
#include "BroadcomV3D71Compiler.m"

static int wrong, looked;
static void must(BOOL right, NSString *what)
{
    looked++;
    if (!right && wrong++ < 20) {
        printf("keptnumbers: FAILED: %s\n", what.UTF8String);
    }
}

static uint64_t chance = 88172645463325252ull;
static uint32_t any(void)
{
    chance ^= chance << 13;
    chance ^= chance >> 7;
    chance ^= chance << 17;
    return (uint32_t)(chance >> 16);
}

static void fill(struct v3dc_program *program, uint32_t instructions, uint32_t uniforms)
{
    uint64_t *code = malloc(instructions * sizeof(*code));
    struct v3dc_uniform *all = calloc(uniforms, sizeof(*all));
    for (uint32_t i = 0; i < instructions; i++) {
        code[i] = (uint64_t)any() << 32 | any();
    }
    for (uint32_t i = 0; i < uniforms; i++) {
        all[i].kind = V3DC_CONSTANT;
        all[i].value = any();
    }
    *program = (struct v3dc_program){.code = code, .instructions = instructions, .uniforms = all, .uniform_count = uniforms, .four_threads = true, .single_segment = any() % 2};
}

/// One that BroadcomV3D71SoundPipeline() takes
static struct v3dc_pipeline *general(void)
{
    struct v3dc_pipeline *p = calloc(1, sizeof(*p));
    p->version = V3DC_VERSION;
    p->xy_granularity = 64;
    strcpy(p->vertex_name, "corner");
    strcpy(p->fragment_name, "glass");
    p->render_targets = 1;
    memset(p->vertex_textures.texture_places, 0xff, sizeof(p->vertex_textures.texture_places));
    fill(&p->fragment, 300 + any() % 100, 40);
    fill(&p->vertex, 60, 12);
    fill(&p->bin, 30, 8);
    return p;
}

/// Numbers with a program beside that one
struct Mine {
    struct BroadcomV3D71KeptNumbers one;
    uint32_t masks[kMostNumberWords], held[kMostNumberWords];
};
static struct Mine *numbers(const struct v3dc_pipeline *of)
{
    struct Mine *mine = calloc(1, sizeof(*mine));
    struct v3dc_pipeline *p = malloc(sizeof(*p));
    memcpy(p, of, sizeof(*p));
    fill(&p->fragment, 60 + any() % 40, 20);
    p->fragment_used.words[any() % V3DC_USED_WORDS] = any();
    p->fragment_far = any() & 0xff;
    mine->one = (struct BroadcomV3D71KeptNumbers){.count = 1 + any() % 3, .masks = mine->masks, .held = mine->held, .programs = p};
    uint32_t words = 0;
    for (uint32_t i = 0; i < mine->one.count; i++) {
        mine->one.pieces[i].buffer = i * 3 + any() % 3;
        words += mine->one.pieces[i].words = 1 + any() % 40;
    }
    for (uint32_t i = 0; i < words; i++) {
        mine->masks[i] = any() % 3 == 0 ? 0 : any() % 2 != 0 ? ~0u : any() % 2 != 0 ? 0xffff : 0xffff0000;
        mine->held[i] = any();
    }
    return mine;
}

static uint32_t wordsOf(const struct BroadcomV3D71KeptNumbers *one)
{
    uint32_t words = 0;
    for (uint32_t i = 0; i < one->count; i++) {
        words += one->pieces[i].words;
    }
    return words;
}

/// All that is kept for one, in the order in which it comes: as what keep() makes of the program, behind the numbers
static NSArray<NSData *> *keptOf(const struct v3dc_pipeline *of)
{
    NSMutableArray<NSData *> *all = [NSMutableArray array];
    struct v3dc_pipeline *asked = programsOf(keep(of)); // what is asked with is the caller's, and gone when the answers come
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    BroadcomV3D71KeptFor(nil, asked, ^(const struct BroadcomV3D71KeptNumbers *one) {
        if (one == NULL) {
            dispatch_semaphore_signal(done);
            return;
        }
        const uint32_t words = wordsOf(one);
        NSMutableData *data = [NSMutableData dataWithBytes:one->pieces length:one->count * sizeof(one->pieces[0])];
        [data appendBytes:one->masks length:4 * words];
        [data appendBytes:one->held length:4 * words];
        [data appendData:keep(one->programs)];
        [all addObject:data];
        BroadcomV3D71FreePrograms(one->programs);
    });
    memset(asked, 0xa5, sizeof(*asked));
    free(asked);
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    return all;
}

/// The same of what is to be kept: with noughts where a bit counts for nothing
static NSData *asKept(const struct Mine *mine)
{
    const uint32_t words = wordsOf(&mine->one);
    NSMutableData *data = [NSMutableData dataWithBytes:mine->one.pieces length:mine->one.count * sizeof(mine->one.pieces[0])];
    [data appendBytes:mine->masks length:4 * words];
    for (uint32_t i = 0; i < words; i++) {
        const uint32_t word = mine->held[i] & mine->masks[i];
        [data appendBytes:&word length:4];
    }
    [data appendData:keep(mine->one.programs)];
    return data;
}

/// How many a file has. (That more than 32 are not read is another matter)
static int inFile(NSString *file)
{
    BroadcomV3D71AllIsWritten();
    NSData *const all = [NSData dataWithContentsOfFile:file];
    NSData *const entries = [all subdataWithRange:NSMakeRange(sizeof(struct FileHead), all.length - sizeof(struct FileHead))];
    struct NumbersHead head;
    int count = 0;
    for (size_t at = 0; nextNumbers(entries, &at, &head);) {
        count++;
    }
    return count;
}

/// A file with one entry, changed in one way, with a check sum that is right: nothing comes of it, and nobody reads beyond it
static void madeUp(NSString *file, const struct v3dc_pipeline *of, NSString *what, void (^change)(struct NumbersHead *head, struct v3dc_pipeline *program))
{
    NSData *const good = [NSData dataWithContentsOfFile:file];
    const size_t length = good.length - sizeof(struct FileHead);
    uint8_t *bytes = malloc(length); // (of the very length: the sanitizer sees whoever goes on)
    memcpy(bytes, (const uint8_t *)good.bytes + sizeof(struct FileHead), length);
    struct NumbersHead *const head = (struct NumbersHead *)(void *)bytes;
    struct v3dc_pipeline *const program = malloc(sizeof(*program));
    uint8_t *const at = bytes + sizeof(*head) + 8 * (size_t)head->words;
    memcpy(program, at, sizeof(*program));
    change(head, program);
    memcpy(at, program, sizeof(*program));
    NSData *const entry = [NSData dataWithBytesNoCopy:bytes length:length freeWhenDone:YES];
    const struct FileHead sum = headOf(file.lastPathComponent.stringByDeletingPathExtension, entry.bytes, entry.length);
    NSMutableData *all = [NSMutableData dataWithBytes:&sum length:sizeof(sum)];
    [all appendData:entry];
    [all writeToFile:file atomically:NO];
    must(keptOf(of).count == 0, [@"used though it is made up: " stringByAppendingString:what]);
    struct NumbersHead first; // and by the bytes themselves, which are followed by nothing
    size_t next = 0;
    if (nextNumbers(entry, &next, &first)) {
        struct v3dc_pipeline *const made_ = programOfNumbers(entry.bytes, &first, of);
        must(made_ == NULL, [@"a program comes of it: " stringByAppendingString:what]);
        free(made_);
    }
    [good writeToFile:file atomically:NO];
    free(program);
}

static NSArray<NSString *> *filesIn(NSString *folder)
{
    BroadcomV3D71AllIsWritten();
    return [[NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF ENDSWITH '.v3dcn'"]];
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        NSString *const folder = argc > 1 ? @(argv[1]) : nil;
        if (folder == nil) {
            fprintf(stderr, "keptnumbers <folder>\n");
            return 2;
        }
        setenv("V3DCACHE", argv[1], 1);
        static struct v3dc_made itself = {.magic = V3DC_MADE_MAGIC, .making = {1}, .sources = {2}};
        made = &itself;
        struct v3dc_pipeline *const glass = general(), *const other = general();
        must(keptOf(glass).count == 0, @"something is kept before anything was");

        // forty, one after the other: the last 32 of them, the newest first
        struct Mine *all[40];
        for (int k = 0; k < 40; k++) {
            all[k] = numbers(glass);
            BroadcomV3D71KeepNumbers(nil, glass, &all[k]->one);
        }
        must(filesIn(folder).count == 1, @"one general program has not one file");
        must(inFile([folder stringByAppendingPathComponent:filesIn(folder).firstObject]) == 32, @"more than 32 are in the file");
        NSArray<NSData *> *kept = keptOf(glass);
        BOOL right = kept.count == 32;
        for (NSUInteger k = 0; right && k < 32; k++) {
            right = [kept[k] isEqual:asKept(all[39 - k])];
        }
        must(right, [NSString stringWithFormat:@"of forty the last 32 do not come back as they were, the newest first (%lu)", (unsigned long)kept.count]);
        must(keptOf(other).count == 0, @"another general program gets them");
        struct v3dc_pipeline *nearly = malloc(sizeof(*nearly)); // each word of the general one says which it is
        const struct { NSString *what; void (^change)(struct v3dc_pipeline *); } changes[] = {
            {@"one instruction", ^(struct v3dc_pipeline *p) { uint64_t *c = malloc(p->fragment.instructions * 8); memcpy(c, p->fragment.code, p->fragment.instructions * 8); c[7] ^= 1; p->fragment.code = c; }},
            {@"one uniform", ^(struct v3dc_pipeline *p) { struct v3dc_uniform *u = malloc(p->fragment.uniform_count * sizeof(*u)); memcpy(u, p->fragment.uniforms, p->fragment.uniform_count * sizeof(*u)); u[3].value ^= 1; p->fragment.uniforms = u; }},
            {@"the threads", ^(struct v3dc_pipeline *p) { p->fragment.four_threads = false; }}, {@"the memory put aside", ^(struct v3dc_pipeline *p) { p->fragment.spill_bytes = 64; }},
            {@"a program for the vertices", ^(struct v3dc_pipeline *p) { p->vertex = p->bin; }}, {@"the targets", ^(struct v3dc_pipeline *p) { p->render_targets = 3; }}};
        for (size_t i = 0; i < sizeof(changes) / sizeof(changes[0]); i++) {
            memcpy(nearly, glass, sizeof(*nearly));
            changes[i].change(nearly);
            must(keptOf(nearly).count == 0, [@"a general program gets them that differs in " stringByAppendingString:changes[i].what]);
        }

        // In use again: one from the second half comes to the front, one from the first half writes nothing
        NSString *const file = [folder stringByAppendingPathComponent:filesIn(folder).firstObject];
        NSData *before = [NSData dataWithContentsOfFile:file];
        BroadcomV3D71KeepNumbers(nil, glass, &all[35]->one);
        BroadcomV3D71AllIsWritten();
        must([[NSData dataWithContentsOfFile:file] isEqual:before], @"one that is in the first half is written again");
        BroadcomV3D71KeepNumbers(nil, glass, &all[10]->one);
        BroadcomV3D71AllIsWritten();
        kept = keptOf(glass);
        must(kept.count == 32 && [kept[0] isEqual:asKept(all[10])] && [kept[1] isEqual:asKept(all[39])], @"one of the second half does not come to the front when it is used");
        must(![before isEqual:[NSData dataWithContentsOfFile:file]], @"the file is as it was");
        for (int k = 0; k < 8; k++) {
            struct Mine *const more = numbers(glass);
            BroadcomV3D71KeepNumbers(nil, glass, &more->one);
        }
        BroadcomV3D71AllIsWritten();
        kept = keptOf(glass);
        must(kept.count == 32 && [kept containsObject:asKept(all[10])] && ![kept containsObject:asKept(all[8])] && ![kept containsObject:asKept(all[15])], @"those unused for the longest are not the ones that go");

        // What does not count of a word is nowhere in the file
        struct Mine *const secret = numbers(other);
        for (uint32_t i = 0; i < wordsOf(&secret->one); i++) {
            secret->masks[i] = i % 2 != 0 ? 0xffff : 0;
            secret->held[i] = 0x5ec2e700 | (i & 0xff);
        }
        BroadcomV3D71KeepNumbers(nil, other, &secret->one);
        must(filesIn(folder).count == 2, @"the second general program has no file of its own");
        for (NSString *name in filesIn(folder)) {
            NSData *const data = [NSData dataWithContentsOfFile:[folder stringByAppendingPathComponent:name]];
            NSData *const entries = [data subdataWithRange:NSMakeRange(sizeof(struct FileHead), data.length - sizeof(struct FileHead))];
            struct NumbersHead head;
            for (size_t at = 0, from = 0; nextNumbers(entries, &at, &head); from = at) {
                for (uint32_t i = 0; i < head.words; i++) {
                    uint32_t mask, word;
                    memcpy(&mask, (const uint8_t *)entries.bytes + from + sizeof(head) + 4 * i, 4);
                    memcpy(&word, (const uint8_t *)entries.bytes + from + sizeof(head) + 4 * (head.words + i), 4);
                    must((word & ~mask) == 0, @"a part of a word that does not count is on the disk");
                }
            }
            struct stat is;
            must(stat([folder stringByAppendingPathComponent:name].fileSystemRepresentation, &is) == 0 && (is.st_mode & 0777) == 0600, @"others may read the file");
        }

        // Made up: each number of an entry that says how long something is
        for (NSString *name in filesIn(folder)) {
            NSString *const one = [folder stringByAppendingPathComponent:name];
            if (inFile(one) != 1) {
                continue;
            }
            typedef struct NumbersHead *H;
            typedef struct v3dc_pipeline *P;
            madeUp(one, other, @"more instructions than there are", ^(H h, P p) { p->fragment.instructions += 4000; });
            madeUp(one, other, @"far more", ^(H h, P p) { p->fragment.instructions = 0x7fffffff; });
            madeUp(one, other, @"fewer", ^(H h, P p) { p->fragment.instructions -= 10; });
            madeUp(one, other, @"more uniforms", ^(H h, P p) { p->fragment.uniform_count += 5000; });
            madeUp(one, other, @"more words than the pieces have", ^(H h, P p) { h->words += 8; });
            madeUp(one, other, @"a piece with more words than there are", ^(H h, P p) { h->pieces[0].words += 200; });
            madeUp(one, other, @"more words in all than there may be", ^(H h, P p) { h->words = 0x20000001; });
            madeUp(one, other, @"more pieces", ^(H h, P p) { h->count = 4000; });
            madeUp(one, other, @"no piece", ^(H h, P p) { h->count = 0; });
            madeUp(one, other, @"longer than the file", ^(H h, P p) { h->bytes += 8; });
            madeUp(one, other, @"shorter than itself", ^(H h, P p) { h->bytes = sizeof(*h) & ~7u; });
            madeUp(one, other, @"of a later version", ^(H h, P p) { h->version++; });
            madeUp(one, other, @"a structure of another length", ^(H h, P p) { h->pipelineBytes -= 8; });
            madeUp(one, other, @"a buffer that there is not", ^(H h, P p) { h->pieces[0].buffer = 31; });
            madeUp(one, other, @"a kind of uniform that there is not", ^(H h, P p) { p->fragment.table_words = p->fragment.instructions; });
            madeUp(one, other, @"an error", ^(H h, P p) { p->error[0] = 'x'; });
            must(keptOf(other).count == 1, @"the good file does not come back after all that");
        }

        // What is none, or no program beside this one, is not kept
        struct Mine *const bad = numbers(other);
        const NSUInteger had = keptOf(other).count;
        struct v3dc_pipeline *const theirs = (struct v3dc_pipeline *)bad->one.programs;
        const struct v3dc_program was = theirs->vertex;
        theirs->vertex = glass->vertex;
        BroadcomV3D71KeepNumbers(nil, other, &bad->one);
        theirs->vertex = was;
        bad->one.pieces[0].buffer = 31;
        BroadcomV3D71KeepNumbers(nil, other, &bad->one);
        bad->one.pieces[0].buffer = 0;
        bad->one.pieces[0].words = kMostNumberWords + 1;
        BroadcomV3D71KeepNumbers(nil, other, &bad->one);
        bad->one.count = 0;
        BroadcomV3D71KeepNumbers(nil, other, &bad->one);
        BroadcomV3D71AllIsWritten();
        must(had == 1 && keptOf(other).count == 1, @"numbers are kept that are none, or whose vertices have other programs");

        // Files that somebody hurt, and files that somebody made up, with a check sum that is right
        NSData *const good = [NSData dataWithContentsOfFile:file];
        NSString *const name = file.lastPathComponent.stringByDeletingPathExtension;
        NSArray<NSData *> *const whole = keptOf(glass);
        int hurt = 0, came = 0;
        for (int k = 0; k < 600; k++) {
            @autoreleasepool {
                NSMutableData *bytes = [good mutableCopy];
                const BOOL sums = k >= 200;
                if (k < 100) {
                    bytes.length = any() % bytes.length;
                } else {
                    for (uint32_t n = 1 + any() % 3; n != 0; n--) {
                        // (most of them where the numbers of an entry stand, which say how long all is)
                        const NSUInteger at = sizeof(struct FileHead) + (any() % 3 != 0 ? any() % 160 : any() % (uint32_t)(bytes.length - sizeof(struct FileHead)));
                        ((uint8_t *)bytes.mutableBytes)[at] ^= any() % 4 == 0 ? 0xff : 1u << any() % 8;
                    }
                }
                if (sums) {
                    const struct FileHead sum = headOf(name, (const uint8_t *)bytes.bytes + sizeof(sum), bytes.length - sizeof(sum));
                    memcpy(bytes.mutableBytes, &sum, sizeof(sum));
                }
                [bytes writeToFile:file atomically:NO];
                NSArray<NSData *> *const now = keptOf(glass);
                must(sums || now.count == 0, @"something of a file that is hurt is used");
                hurt++;
                came += now.count != 0;
                must(now.count <= 32, @"more come than there may be");
            }
        }
        must(came > 50, @"no file that was made up has been read at all: the check of these tries nothing");
        [good writeToFile:file atomically:NO];
        must([keptOf(glass) isEqual:whole], @"the good file does not come back");

        // Another compiler, or the same with a library that has been exchanged: nothing; and no folder: nothing
        itself.sources[5] = 9;
        must(keptOf(glass).count == 0, @"another compiler's programs are used");
        itself.sources[5] = 0;
        atomic_store(&otherSources, YES);
        must(keptOf(glass).count == 0, @"programs are used though another library is loaded");
        const NSUInteger files = filesIn(folder).count;
        BroadcomV3D71KeepNumbers(nil, other, &all[0]->one);
        must(filesIn(folder).count == files, @"or written");
        atomic_store(&otherSources, NO);

        // Several at once, for the same general program and for others
        struct v3dc_pipeline *several[6];
        for (int i = 0; i < 6; i++) {
            several[i] = general();
        }
        struct v3dc_pipeline *const *const of = several;
        struct Mine *(*const mine)[20] = malloc(6 * sizeof(*mine));
        for (int i = 0; i < 6; i++) {
            for (int k = 0; k < 20; k++) {
                mine[i][k] = numbers(several[i]);
            }
        }
        dispatch_apply(120, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t i) {
            BroadcomV3D71KeepNumbers(nil, of[i % 6], &mine[i % 6][i / 6]->one);
            if (i % 7 == 0) {
                keptOf(of[i % 6]);
            }
        });
        BroadcomV3D71AllIsWritten();
        BOOL each = YES;
        for (int i = 0; i < 6; i++) {
            NSSet<NSData *> *const now = [NSSet setWithArray:keptOf(several[i])];
            each = each && now.count == 20;
            for (int k = 0; k < 20; k++) {
                each = each && [now containsObject:asKept(mine[i][k])];
            }
        }
        must(each, @"threads that keep at once lose some, or mix them");
        printf("keptnumbers: %s: %d checks, %d files hurt or made up, 32 programs in %lu KB\n", wrong == 0 ? "ok" : "FAILED", looked, hurt, (unsigned long)(good.length / 1024));
    }
    return wrong != 0;
}
