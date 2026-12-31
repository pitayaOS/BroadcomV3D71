// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  found.m
//
//  Programs that are made for the contents of buffers, in the process's memory and in the folder that V3DCACHE names: each contents gets the program that is its own, and one that is there is found,
//  whatever lies in the words that do not count. For tools/found.sh, with the random functions of tools/counts.py. Without a kext (V3DPRETEND), and nothing is drawn.
//    found <plug-in bundle> <metallib> <functions> <seed> make <lines>              one pipeline for each pair of functions, and contents of which one word after the other is changed. For each a line:
//                                                                                   which words count, and a digest of the programs
//    found <plug-in bundle> <metallib> <functions> <seed> alone <lines>             a pipeline of its own for each contents: the same programs as these lines say
//    found <plug-in bundle> <metallib> <functions> <seed> find <lines> <leftovers>  the same contents, but for other numbers in the words that do not count. PART=<k>/<n>: a part of the contents
//    found <plug-in bundle> <metallib> <functions> <seed> moves <way> <first>:<count>   one word of the contents is another number each time. fragment_moving (tools/found.sh) takes
//                                                                                   it for a number (way 0), for flags (1), or compares it (2); 3 is way 0 with numbers that have a program of their own
//  TIMES=1: how long that took, without what a process waits for at its end
//  The last line says how many contents there were and how many programs were made anew. Exit 1: a program is another one.
//
#import <CommonCrypto/CommonDigest.h>
#import <Metal/Metal.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "BroadcomV3D71Interface.h"
#import "pipeline.h"

@interface NSObject (WhatMetalCalls)
- (id)initWithInfo:(const struct BroadcomV3D71Info *)info;
- (void)_setAcceleratorService:(id)service;
- (void)initLimits;
- (void)initFeatureQueries;
- (void)initWorkarounds;
- (const struct v3dc_keys *)keys;
- (const struct v3dc_pipeline *const *)drawingForContents:(NSData *)contents wide:(uint64_t)wide;
@end

static id<MTLDevice> deviceOf(const char *bundle)
{
    if (![[NSBundle bundleWithPath:@(bundle)] load]) {
        return nil;
    }
    const struct BroadcomV3D71Info info = {.interfaceVersion = kBroadcomV3D71InterfaceVersion, .patch = getenv("V3DPATCH") != NULL ? (uint32_t)atoi(getenv("V3DPATCH")) : 10, .cores = 1, .slices = 4,
                                           .qpus = 16, .virtualAddressBits = 36, .physicalAddressBits = 36, .vertexBytes = 65536};
    id<MTLDevice> device = [[NSClassFromString(@"BroadcomV3D71Device") alloc] initWithInfo:&info];
    [(id)device _setAcceleratorService:nil];
    [(id)device initLimits];
    [(id)device initFeatureQueries];
    [(id)device initWorkarounds];
    return device;
}

static uint64_t chance;
static uint32_t any(void)
{
    chance ^= chance << 13;
    chance ^= chance >> 7;
    chance ^= chance << 17;
    return (uint32_t)(chance >> 16);
}

static uint32_t number(void)
{
    static const uint32_t plain[] = {0, 1, 2, 3, 4, 5, 6, 7, 8, 255, 0x8000, 0x01010101, 0x80000000, 0xffffffff, 0x3f800000, 0xbf800000, 0x40800000, 0x3f000000};
    return any() % 3 != 0 ? plain[any() % (sizeof(plain) / 4)] : any() % 2 != 0 ? any() % 12 : any();
}

/// Of a pair of functions the contents number `round`: 0 the first ones, and then these with one word changed
static NSMutableData *contentsOf(uint64_t seed, int function, uint32_t round, uint32_t words)
{
    chance = (seed * 7919 + (uint64_t)function) * 0x9e3779b97f4a7c15ull | 1;
    NSMutableData *contents = [NSMutableData dataWithLength:4 * words];
    uint32_t *to = contents.mutableBytes;
    for (uint32_t w = 0; w < words; w++) {
        to[w] = number();
    }
    if (round != 0) {
        chance = (chance ^ round * 0x5851f42d4c957f2dull) | 1;
        const uint32_t w = (round - 1) % words, was = to[w];
        for (int i = 0; i < 8 && to[w] == was; i++) {
            to[w] = number();
        }
    }
    return contents;
}

/// The words that count through all pieces: v3dc_used
static BOOL counts(const struct v3dc_keys *keys, const uint32_t used[2][V3DC_USED_WORDS], uint32_t word)
{
    uint32_t bits[2] = {0, 0}, at = 0;
    for (uint32_t i = 0; i < keys->count; i++) {
        const uint32_t words = keys->keys[i].bytes / 4, stage = keys->keys[i].vertex;
        if (word < at + words) {
            const uint32_t bit = bits[stage] + word - at;
            return bit >= 32 * V3DC_USED_WORDS || (used[stage][bit / 32] >> bit % 32 & 1) != 0;
        }
        at += words;
        bits[stage] += words;
    }
    return YES;
}

static NSString *digestOf(const struct v3dc_pipeline *programs)
{
    CC_SHA256_CTX sum;
    CC_SHA256_Init(&sum);
    const struct v3dc_program *all[3] = {&programs->fragment, &programs->vertex, &programs->bin};
    for (int k = 0; k < 3; k++) {
        CC_SHA256_Update(&sum, all[k]->code, all[k]->instructions * 8);
        for (uint32_t i = 0; i < all[k]->uniform_count; i++) {
            const uint32_t u[3] = {all[k]->uniforms[i].kind, all[k]->uniforms[i].buffer, all[k]->uniforms[i].value};
            CC_SHA256_Update(&sum, u, sizeof(u));
        }
    }
    struct v3dc_pipeline *plain = malloc(sizeof(*plain));
    memcpy(plain, programs, sizeof(*plain));
    plain->fragment.code = plain->vertex.code = plain->bin.code = NULL;
    plain->fragment.uniforms = plain->vertex.uniforms = plain->bin.uniforms = NULL;
    memset(&plain->fragment_used, 0, sizeof(plain->fragment_used)); // (for the same program other words may be told: tools/counts.c)
    memset(&plain->vertex_used, 0, sizeof(plain->vertex_used));
    CC_SHA256_Update(&sum, plain, sizeof(*plain));
    free(plain);
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &sum);
    char digits[33];
    for (int i = 0; i < 16; i++) {
        snprintf(digits + 2 * i, 3, "%02x", digest[i]);
    }
    return @(digits);
}

/// One pipeline, and contents of which a word is a number that moves. How many programs are not there
static int moving(id<MTLDevice> device, id<MTLLibrary> library, int way, int first, int count)
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [library newFunctionWithName:@"vertex_moving"];
    d.fragmentFunction = [library newFunctionWithName:@"fragment_moving"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    id state = [device newRenderPipelineStateWithDescriptor:d error:nil];
    const struct v3dc_keys *keys = [state keys];
    int none = keys == NULL ? count : 0;
    for (int i = first; i < first + count && keys != NULL; i++) {
        @autoreleasepool {
            // (struct Flow in tools/found.sh: the way, the number, and a colour)
            struct { uint32_t way; float number; float nothing[2], colour[4]; } flow = {.way = way == 3 ? 0 : (uint32_t)way, .number = (i % 5 == 4 ? -1 : 1) * (8.3f + 0.0137f * (float)i), .colour = {0.1f, 0.2f, 0.3f, 1}};
            if (way == 3) {
                flow.number = 0.5f * (float)(i + 1);
            }
            NSMutableData *contents = [NSMutableData data];
            for (uint32_t k = 0; k < keys->count; k++) {
                NSMutableData *piece = [NSMutableData dataWithLength:keys->keys[k].bytes];
                if (keys->keys[k].offset < sizeof(flow)) {
                    memcpy(piece.mutableBytes, (const uint8_t *)&flow + keys->keys[k].offset, MIN(piece.length, sizeof(flow) - keys->keys[k].offset));
                }
                [contents appendData:piece];
            }
            const struct v3dc_pipeline *const *drawing = [state drawingForContents:contents wide:0];
            none += drawing == NULL || *drawing == NULL;
        }
    }
    return none;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        const int mode = argc < 7 ? 0 : strcmp(argv[5], "make") == 0 ? 1 : strcmp(argv[5], "alone") == 0 ? 2 : strcmp(argv[5], "find") == 0 && argc == 8 ? 3 : strcmp(argv[5], "moves") == 0 && argc == 8 ? 4 : 0;
        if (mode == 0) {
            fprintf(stderr, "found <plug-in bundle> <metallib> <functions> <seed> make|alone|find|moves <lines> [<leftovers>]\n");
            return 2;
        }
        setenv("V3DPRETEND", "1", 1);
        setenv("V3DKEYED", "1", 1); // small functions too
        id<MTLDevice> device = deviceOf(argv[1]);
        id<MTLLibrary> library = [device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[2])] error:nil];
        if (library == nil) {
            printf("found: FAILED: no device from %s, or no functions in %s\n", argv[1], argv[2]);
            return 1;
        }
        static _Atomic int anew;
        Method note = class_getInstanceMethod([device class], NSSelectorFromString(@"note:"));
        __block IMP before;
        before = method_setImplementation(note, imp_implementationWithBlock(^(id d, NSString *text) {
            anew += [text containsString:@"are not kept yet"];
            ((void (*)(id, SEL, NSString *))before)(d, NSSelectorFromString(@"note:"), text);
        }));
        if (mode == 4) {
            int first = 0, count = 0;
            sscanf(argv[7], "%d:%d", &first, &count);
            const int none = moving(device, library, atoi(argv[6]), first, count);
            printf("found: %d contents, %d made anew, 0 wrong, %d without a program\n", count, anew, none);
            return none != 0;
        }
        const uint64_t seed = strtoull(argv[4], NULL, 0);
        FILE *lines = fopen(argv[6], mode == 1 ? "w" : "r");
        if (lines == NULL) {
            printf("found: FAILED: %s cannot be opened\n", argv[6]);
            return 1;
        }
        const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        int part = 0, parts = 1, contentsCount = 0, wrong = 0, none = 0;
        sscanf(getenv("PART") ?: "0/1", "%d/%d", &part, &parts);
        for (int f = 0; f < atoi(argv[3]); f++) {
            @autoreleasepool {
                MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
                d.vertexFunction = [library newFunctionWithName:[NSString stringWithFormat:@"vertex_%d", f]];
                d.fragmentFunction = [library newFunctionWithName:[NSString stringWithFormat:@"fragment_%d", f]];
                d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
                id state = [device newRenderPipelineStateWithDescriptor:d error:nil];
                const struct v3dc_keys *keys = [state keys];
                uint32_t words = 0;
                for (uint32_t i = 0; keys != NULL && i < keys->count; i++) {
                    words += keys->keys[i].bytes / 4;
                }
                for (uint32_t round = 0; words != 0 && round <= words; round++) {
                    @autoreleasepool {
                        NSMutableData *contents = contentsOf(seed, f, round, words);
                        uint32_t used[2][V3DC_USED_WORDS] = {0};
                        char said[33] = "";
                        if (mode != 1) {
                            unsigned function, number;
                            BOOL right = fscanf(lines, "%u %u %32s", &function, &number, said) == 3 && function == (unsigned)f && number == round;
                            for (int w = 0; w < 2 * V3DC_USED_WORDS; w++) {
                                right = fscanf(lines, "%x", &used[w / V3DC_USED_WORDS][w % V3DC_USED_WORDS]) == 1 && right;
                            }
                            if (!right) {
                                printf("found: FAILED: the lines are of other functions\n");
                                return 1;
                            }
                            if (contentsCount % parts != part) {
                                contentsCount++;
                                continue;
                            }
                        }
                        state = mode == 2 ? [device newRenderPipelineStateWithDescriptor:d error:nil] : state;
                        if (mode == 3) {
                            uint32_t *to = contents.mutableBytes;
                            chance = (strtoull(argv[7], NULL, 0) * 104729 + (uint64_t)f * 1009 + round) * 0x9e3779b97f4a7c15ull | 1;
                            for (uint32_t w = 0; w < words; w++) {
                                const uint32_t other = any();
                                to[w] = counts(keys, (const uint32_t (*)[V3DC_USED_WORDS])used, w) ? to[w] : other;
                            }
                        }
                        const struct v3dc_pipeline *const *drawing = [state drawingForContents:contents wide:0], *programs = drawing != NULL ? *drawing : NULL;
                        contentsCount++;
                        if (programs == NULL) {
                            none++;
                            continue;
                        }
                        NSString *digest = digestOf(programs);
                        if (mode == 1) {
                            fprintf(lines, "%d %u %s", f, round, digest.UTF8String);
                            for (int w = 0; w < 2 * V3DC_USED_WORDS; w++) {
                                fprintf(lines, " %x", (w < V3DC_USED_WORDS ? &programs->fragment_used : &programs->vertex_used)->words[w % V3DC_USED_WORDS]);
                            }
                            fprintf(lines, "\n");
                        } else if (strcmp(digest.UTF8String, said) != 0 && wrong++ < 5) {
                            printf("found: WRONG: functions %d, contents %u: another program than its own\n", f, round);
                        }
                    }
                }
            }
        }
        fclose(lines);
        if (getenv("TIMES") != NULL) {
            printf("found: %llu ms\n", (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1000000);
        }
        printf("found: %d contents, %d made anew, %d wrong, %d without a program\n", contentsCount, anew, wrong, none);
        return wrong != 0 || none != 0 || contentsCount == 0;
    }
}
