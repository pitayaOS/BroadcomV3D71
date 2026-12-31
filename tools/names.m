// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  names.m
//
//  Whatever a program is made for is in the name that it is kept under: each byte of v3dc_options and of v3dc_kernel_options is made another one, one at a time, and what
//  their pointers show too, and each time the name has to be a new one. Else a process would take a program that was made for something else, from its own memory or
//  from a file. Only `version` (which is about how the structures lie in memory) and `print` may change without it. A field that is added to
//  the options is looked at without a word here. And of the contents of buffers a name has the words that count, each of them, and nothing of the others; a field that comes behind the others
//  and is 0 changes no name; and what is kept is only taken by whoever asks for the very thing that it was made from. It needs no GPU and no compiler; tools/test.sh runs it.
//
#include "BroadcomV3D71Compiler.m"

static int wrong;
static NSMutableSet<NSString *> *all;

static void is(const char *what, long at, NSString *name)
{
    if ([all containsObject:name] && wrong++ < 20) {
        printf("names: FAILED: %s", what);
        printf(at >= 0 ? ", byte %ld: the name is one that there was\n" : ": the name is one that there was\n", at);
    }
    [all addObject:name];
}

/// Marks the bytes of what @encode says of one type at `at`, and not the gaps between a structure's fields; and what the encoding goes on with
static const char *mark(const char *type, uint8_t *used, size_t at)
{
    NSUInteger size = 0, alignment = 0;
    const char *next = NSGetSizeAndAlignment(type, &size, &alignment);
    if (*type == '{') {
        size_t to = at;
        for (type = strchr(type, '=') + 1; *type != '}';) {
            NSUInteger bytes, multiple;
            NSGetSizeAndAlignment(type, &bytes, &multiple);
            to = (to + multiple - 1) / multiple * multiple;
            type = mark(type, used, to);
            to += bytes;
        }
    } else if (*type == '[') {
        char *element;
        const size_t count = strtoul(type + 1, &element, 10);
        for (size_t i = 0; i < count; i++) {
            mark(element, used, at + i * size / count);
        }
    } else {
        memset(used + at, 1, size);
    }
    return next;
}

/// Each byte of the options but of what `skips` names, and but of the gaps
static void each(const char *what, const void *options, const uint8_t *used, size_t count, const NSRange *skips, int skipped, NSString *(^name)(const void *options))
{
    NSMutableData *other = [NSMutableData dataWithBytes:options length:count];
    [all addObject:name(options)];
    for (size_t at = 0; at < count; at++) {
        BOOL skip = used[at] == 0;
        for (int i = 0; i < skipped; i++) {
            skip |= NSLocationInRange(at, skips[i]);
        }
        if (!skip) {
            ((uint8_t *)other.mutableBytes)[at] ^= 1;
            is(what, (long)at, name(other.bytes));
            ((uint8_t *)other.mutableBytes)[at] ^= 1;
        }
    }
}

static struct v3dc_made itself;

/// As compile() has it, for programs that go by all words of the contents
static NSString *nameOf(NSData *vertex, NSData *fragment, const struct v3dc_options *options)
{
    struct Wanted wanted = wantedIn(made->making, options->known, options->known_count, options->gpu_patch);
    baseOf(wanted.origin.base, made->making, vertex, fragment, options);
    NSData *contents = nil;
    return nameFor(&wanted, &kAllOfThem, &contents);
}

static NSString *nameOfKernel(NSData *same, const struct v3dc_kernel_options *options)
{
    uint8_t base[CC_SHA256_DIGEST_LENGTH];
    baseOfKernel(base, made->making, same, options);
    return digitsOf(base, YES);
}

static void must(BOOL right, const char *what, long at)
{
    if (!right && wrong++ < 20) {
        printf("names: FAILED: %s, %ld\n", what, at);
    }
}

/// The words that count, and the others
static void checkCounting(NSData *vertex, NSData *fragment, struct v3dc_options o)
{
    enum { kFirst = 1040, kSecond = 24, kWords = (kFirst + kSecond) / 4 }; // (the first has more words than there are bits: those behind the last count always)
    static uint8_t contents[2][kFirst];
    for (size_t i = 0; i < sizeof(contents); i++) {
        ((uint8_t *)contents)[i] = (uint8_t)(i * 7 % 255 + 1);
    }
    o.known[0] = (struct v3dc_known){.fragment = true, .buffer = 1, .bytes = contents[0], .count = kFirst};
    o.known[1] = (struct v3dc_known){.buffer = 2, .offset = 8, .bytes = contents[1], .count = kSecond};
    o.known_count = 2;
    struct Wanted wanted = wantedIn(made->making, o.known, o.known_count, o.gpu_patch);
    baseOf(wanted.origin.base, made->making, vertex, fragment, &o);
    struct BroadcomV3D71Used used = {0};
    for (uint32_t bit = 0; bit < 32 * V3DC_USED_WORDS; bit += 3) {
        used.fragment.words[bit / 32] |= 1u << bit % 32;
    }
    used.vertex.words[0] = 5;
    NSData *held = nil;
    NSString *const name = nameFor(&wanted, &used, &held), *const kinds = nameOfKinds(&wanted);
    must(![name isEqual:kinds], "a list of kinds has the name of a program", 0);
    long counting = 0;
    for (uint32_t word = 0; word < kWords; word++) {
        const BOOL first = word < kFirst / 4;
        const uint32_t bit = first ? word : word - kFirst / 4;
        const BOOL counts = first ? bit >= 32 * V3DC_USED_WORDS || bit % 3 == 0 : (5 >> bit & 1) != 0;
        counting += counts;
        for (int byte = 0; byte < 4; byte++) {
            uint8_t *const at = &contents[!first][4 * bit + (uint32_t)byte];
            *at ^= 0x10;
            NSData *other = nil;
            must([nameFor(&wanted, &used, &other) isEqual:name] == !counts, counts ? "a word that counts is not in the name" : "a word that does not count is in the name", word);
            must([other isEqual:held] == !counts, "nor right in what is written beside the programs", word);
            *at ^= 0x10;
        }
        uint32_t written = 0;
        memcpy(&written, (const uint8_t *)held.bytes + 4 * word, 4);
        must(counts == (written != 0), "a word that does not count is written, or one that counts is not", word);
    }
    must(counting > 60 && counting < kWords / 2, "hardly any word was looked at, or too many count", counting);
    for (uint32_t bit = 0; bit < 2 * 32 * V3DC_USED_WORDS; bit++) { // which words count is in the name too: a 0 that counts is no 0 that does not
        struct BroadcomV3D71Used another = used;
        ((uint32_t *)&another)[bit / 32] ^= 1u << bit % 32;
        NSData *other = nil;
        is("which words count", (long)bit, nameFor(&wanted, &another, &other));
    }
    // Numbers that move: whichever is there, the name is the same. But a word that is no such number has a name of its own, however many are said to move: 1, 2 and 3 are kinds, and flags are flags
    struct BroadcomV3D71Used open = used;
    memset(&open.moves, 0xff, sizeof(open.moves));
    for (uint32_t bit = 0; bit < 32 * V3DC_USED_WORDS; bit += 3) {
        static const uint32_t numbers[] = {0x41055c29, 0xc1055c29, 0x3f9e3779, 0x37800001, 0x477fffff}, others[] = {0, 1, 2, 3, 0x40000000, 0x41080000, 0x7fc00001, 0x00ff0101, 0x20010001, 0x47800001};
        uint32_t was;
        memcpy(&was, contents[0] + 4 * bit, 4);
        NSString *one = nil;
        NSData *other = nil;
        for (size_t k = 0; k < sizeof(numbers) / sizeof(numbers[0]); k++) {
            memcpy(contents[0] + 4 * bit, &numbers[k], 4);
            NSString *const its = nameFor(&wanted, &open, &other);
            must(one == nil || [its isEqual:one], "another number that moves has another name", bit);
            must(![its isEqual:nameFor(&wanted, &used, &other)], "a program for any number has the name of one for this", bit);
            one = its;
        }
        for (size_t k = 0; k < sizeof(others) / sizeof(others[0]); k++) {
            memcpy(contents[0] + 4 * bit, &others[k], 4);
            must(!v3dc_moves(others[k]), "is no number that moves", (long)others[k]);
            must(![nameFor(&wanted, &open, &other) isEqual:one], "a word that is no number that moves has the name of one that is", bit);
            is("a word that is no number that moves", (long)(bit * 100 + k), nameFor(&wanted, &open, &other));
        }
        memcpy(contents[0] + 4 * bit, &was, 4);
    }

    // What is kept is for whoever asks for the very thing, and for nobody else
    const uint32_t head[8] = {kMagic, V3DC_VERSION, 32, 0, 1, 2, 3, 4};
    NSData *const kept = withOrigin([NSData dataWithBytes:head length:sizeof(head)], &wanted, held);
    must(isWanted(kept, &wanted, held), "what was made for something is not taken for it", 0);
    struct Wanted another = wanted;
    another.origin.sources[3] ^= 1;
    must(isWanted(kept, &another, held), "what other sources of the same making made is not taken", 0);
#define NOT(what, ...) do { struct Wanted w = wanted; NSData *c = held; __VA_ARGS__; must(!isWanted(kept, &w, c), "taken for another " what, 0); } while (0)
    NOT("function or option", w.origin.base[31] ^= 1);
    NOT("GPU", w.origin.chip = 6);
    NOT("making", w.origin.making[0] ^= 1);
    NOT("rule of names", w.origin.rule++);
    NOT("content", { NSMutableData *m = [held mutableCopy]; ((uint8_t *)m.mutableBytes)[0] ^= 1; c = m; });
    NOT("length of contents", c = [held subdataWithRange:NSMakeRange(0, held.length - 4)]; w.origin.contents -= 4);
    NOT("kind, without contents", c = nil; w.origin.contents = 0);
    for (NSUInteger length = 0; length < kept.length; length += length < 40 ? 1 : 97) {
        must(!isWanted([kept subdataWithRange:NSMakeRange(0, length)], &wanted, held), "taken though it is cut", (long)length);
    }
    NSMutableData *longer = [kept mutableCopy];
    [longer increaseLengthBy:4];
    must(!isWanted(longer, &wanted, held), "taken though it is longer", 0);
}

/// Numbers that a later version has more, and that are 0, change no name
static void checkMore(void)
{
    const uint32_t numbers[6] = {3, 0, 7, 0, 0, 0}, other[6] = {3, 0, 7, 0, 0, 1};
    NSString *names[4];
    const size_t lengths[4] = {3, 5, 6, 6};
    for (int i = 0; i < 4; i++) {
        CC_SHA256_CTX sum;
        beginName(&sum, "test", made->making);
        sumSome(&sum, i == 3 ? other : numbers, 4 * lengths[i]);
        sumSome(&sum, numbers, 4);
        names[i] = digestOf(&sum, YES);
    }
    must([names[0] isEqual:names[1]] && [names[1] isEqual:names[2]], "an option more that is not used changes the name", 0);
    must(![names[2] isEqual:names[3]], "an option more that is used does not", 0);
    CC_SHA256_CTX one, two; // and nothing slips from one list into the next
    beginName(&one, "test", NULL), beginName(&two, "test", NULL);
    sumSome(&one, (const uint32_t[]){1, 2}, 8), sumSome(&one, (const uint32_t[]){3}, 4);
    sumSome(&two, (const uint32_t[]){1}, 4), sumSome(&two, (const uint32_t[]){2, 3}, 8);
    must(![digestOf(&one, YES) isEqual:digestOf(&two, YES)], "numbers of two lists are told apart by nothing", 0);
}

int main(void)
{
    @autoreleasepool {
        made = &itself;
        all = [NSMutableSet set];
        NSData *vertex = [@"the vertex function" dataUsingEncoding:NSUTF8StringEncoding], *fragment = [@"and another" dataUsingEncoding:NSUTF8StringEncoding];
        NSData *(^code)(const char *) = ^(const char *text) { return [NSData dataWithBytes:text length:strlen(text)]; };
        static const uint8_t content[64] = {1, 2, 3}, another[64] = {1, 2, 4};
        const char *const names[] = {"a", "b", "c"}, *const otherNames[] = {"a", "x", "c"};
        const void *const codes[] = {"AAAA", "BBBB", "CCCC"}, *const otherCodes[] = {"AAAA", "BXBB", "CCCC"};
        const size_t bytes[] = {4, 4, 4}, otherBytes[] = {4, 3, 4};
        const struct v3dc_linked linked = {.count = 2, .names = names, .bitcode = codes, .bytes = bytes};
        const struct v3dc_linked others[] = {{.count = 1, .names = names, .bitcode = codes, .bytes = bytes}, {.count = 3, .names = names, .bitcode = codes, .bytes = bytes},
                                             {.count = 2, .names = otherNames, .bitcode = codes, .bytes = bytes}, {.count = 2, .names = names, .bitcode = otherCodes, .bytes = bytes},
                                             {.count = 2, .names = names, .bitcode = codes, .bytes = otherBytes}};
        const int ways = sizeof(others) / sizeof(others[0]);

        struct v3dc_options o;
        static uint8_t used[sizeof(o)];
        memset(&o, 0, sizeof(o));
        o.version = V3DC_VERSION;
        o.known[0] = (struct v3dc_known){.fragment = true, .buffer = 1, .offset = 16, .bytes = content, .count = 32};
        o.known[1] = (struct v3dc_known){.buffer = 2, .bytes = content, .count = 16};
        o.known_count = 2;
        o.vertex_linked = o.fragment_linked = linked;
        mark(@encode(struct v3dc_options), used, 0);
#define OF(type, field) NSMakeRange(offsetof(struct type, field), sizeof(((struct type *)0)->field))
        // (what is behind the pointers comes after)
        const NSRange apart[] = {OF(v3dc_options, version), OF(v3dc_options, print), OF(v3dc_options, vertex_linked), OF(v3dc_options, fragment_linked), OF(v3dc_options, known),
                                 OF(v3dc_options, known_count), OF(v3dc_options, fragment_moves)}; // (which words move is in the kind of the contents: checkCounting())
        each("a pipeline's options", &o, used, sizeof(o), apart, 7, ^(const void *options) { return nameOf(vertex, fragment, options); });
        const NSUInteger pipelines = all.count;
#define TRY(what, ...) do { struct v3dc_options c = o; __VA_ARGS__; is(what, -1, nameOf(vertex, fragment, &c)); } while (0)
        TRY("the stage of what is known", c.known[0].fragment = false);
        TRY("the buffer of what is known", c.known[0].buffer = 3);
        TRY("the place of what is known", c.known[0].offset = 20);
        TRY("how much is known", c.known[0].count = 28);
        TRY("what is known", c.known[0].bytes = another);
        TRY("what is known second", c.known[1].bytes = another);
        TRY("one piece known", c.known_count = 1);
        TRY("nothing known", c.known_count = 0);
        for (int i = 0; i < ways; i++) {
            TRY("a vertex function's linked ones", c.vertex_linked = others[i]);
            TRY("a fragment function's linked ones", c.fragment_linked = others[i]);
        }
        is("another vertex function", -1, nameOf(code("the vertex functioN"), fragment, &o));
        is("another fragment function", -1, nameOf(vertex, code("and anotheR"), &o));
        is("the same bytes, cut elsewhere", -1, nameOf(code("the vertex functiona"), code("nd another"), &o));
        is("no fragment function", -1, nameOf(vertex, NSData.data, &o));

        const NSUInteger before = all.count;
        struct v3dc_kernel_options k;
        static uint8_t usedToo[sizeof(k)];
        memset(&k, 0, sizeof(k));
        k.version = V3DC_VERSION;
        k.linked = linked;
        mark(@encode(struct v3dc_kernel_options), usedToo, 0);
        const NSRange apartToo[] = {OF(v3dc_kernel_options, version), OF(v3dc_kernel_options, print), OF(v3dc_kernel_options, linked), OF(v3dc_kernel_options, known),
                                    OF(v3dc_kernel_options, known_count), OF(v3dc_kernel_options, known_plain),
                                    OF(v3dc_kernel_options, known_apart), OF(v3dc_kernel_options, known_rounds)}; // (the last three only count with known arguments: below)
        each("a kernel's options", &k, usedToo, sizeof(k), apartToo, sizeof(apartToo) / sizeof(apartToo[0]), ^(const void *options) { return nameOfKernel(vertex, options); });
        for (int i = 0; i < ways; i++) {
            struct v3dc_kernel_options c = k;
            c.linked = others[i];
            is("a kernel's linked functions", -1, nameOfKernel(vertex, &c));
        }
        // known arguments: each byte of them, where they belong, how many there are
        uint8_t given[2][24];
        memset(given, 5, sizeof(given));
        struct v3dc_known pieces[2] = {{.buffer = 1, .bytes = given[0], .count = 24}, {.buffer = 2, .bytes = given[1], .count = 20}};
        struct v3dc_kernel_options with = k;
        with.known = pieces;
        for (with.known_count = 1; with.known_count <= 2; with.known_count++) {
            is("a kernel with known arguments", with.known_count, nameOfKernel(vertex, &with));
            with.known_plain = true;
            is("with known arguments, compiled as it is written", with.known_count, nameOfKernel(vertex, &with));
            with.known_plain = false, with.known_apart = true;
            is("with known arguments, one part after the other", with.known_count, nameOfKernel(vertex, &with));
            with.known_apart = false, with.known_rounds = 4;
            is("with known arguments, long loops in groups", with.known_count, nameOfKernel(vertex, &with));
            with.known_rounds = 0;
        }
        with.known_count = 2;
        for (int i = 0; i < 2; i++) {
            for (uint32_t at = 0; at < pieces[i].count; at++) {
                given[i][at] ^= 1;
                is(i == 0 ? "a kernel's first known argument" : "a kernel's second known argument", at, nameOfKernel(vertex, &with));
                given[i][at] ^= 1;
            }
            pieces[i].buffer += 4;
            is("the buffer of a kernel's known argument", i, nameOfKernel(vertex, &with));
            pieces[i].buffer -= 4;
            pieces[i].offset = 4;
            is("the place of a kernel's known argument", i, nameOfKernel(vertex, &with));
            pieces[i].offset = 0;
            pieces[i].count -= 4;
            is("the length of a kernel's known argument", i, nameOfKernel(vertex, &with));
            pieces[i].count += 4;
        }
        is("another kernel", -1, nameOfKernel(fragment, &k));
        checkCounting(vertex, fragment, o);
        checkMore();
        NSString *(^ofGPU)(uint32_t) = ^(uint32_t patch) { struct v3dc_options c = {.gpu_patch = patch}; return nameOf(vertex, fragment, &c); };
        must([ofGPU(7) isEqual:ofGPU(10)] && ![ofGPU(6) isEqual:ofGPU(10)], "V3D 7.1.7 and 7.1.10 do not share their programs, or an earlier one does", 0);
        itself.sources[2] = 9;
        must([all containsObject:nameOf(vertex, fragment, &o)] && [all containsObject:nameOfKernel(vertex, &k)], "other sources of the same making have other names", 0);
        itself.making[7] = 1;
        is("a pipeline of another making", -1, nameOf(vertex, fragment, &o));
        is("a kernel of another making", -1, nameOfKernel(vertex, &k));
        printf("names: %lu and %lu names for as many ways to make a pipeline's programs and a kernel's%s\n", (unsigned long)before, (unsigned long)(all.count - before),
               wrong != 0 ? "" : ", each its own");
        if (pipelines < 100 || all.count - before < 100) {
            printf("names: FAILED: hardly anything was looked at\n");
            wrong++;
        }
    }
    return wrong != 0;
}
