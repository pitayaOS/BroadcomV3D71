// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// vectors [<threads>]: whether a V3D reads and writes vectors that begin at any word, beyond 16 bytes, beyond 64 and beyond a page, as they lie in memory, and what it saves.
// Each kernel of tools/vectors.metal in three processes: vectors cut into words as by default, reads whole (V3DC_READS_ON), reads and writes whole (V3DC_WRITES_ON too),
// the last two with V3DC_ON_ANY_CHIP: a chip that has not shown it is asked too. Where many vectors take as long whole as in words, nothing was switched on, and it says so.
// The processor checks every word, also those that nobody may write. vectors.metallib has to lie beside the program. On another GPU all three are the same.
//   xcrun metal -mmacosx-version-min=26.0 -o vectors.metallib tools/vectors.metal; xcrun clang -fobjc-arc -framework Metal -framework Foundation -o vectors tools/vectors.m
#import <Metal/Metal.h>
#include <spawn.h>
#include <sys/wait.h>

enum { kFrom = 3, kModes = 3, kTimes = 5 };
static const char *const kAllowed[kModes] = {"631", "526967", "531063"}, *const kNames[kModes] = {"words", "reads whole", "writes too"};
static uint32_t threads = 0x20000;

static uint32_t number(size_t word) { return (uint32_t)word * 2654435761u ^ 0x5a5a1234; }

/// What a kernel must leave in word `w` of the buffer that it writes
static uint32_t wanted(NSString *name, size_t w, uint32_t before)
{
    const size_t p = w / 4, k = w % 4;
    if ([name hasPrefix:@"read"]) {
        const size_t words = (size_t)([name characterAtIndex:4] - '0');
        return p >= threads ? before : k < words ? number(kFrom + 5 * p + k) : (uint32_t)p;
    }
    if ([name isEqual:@"shared4"]) {
        return p >= threads ? before : number(p / 64 * 64 + (p % 64 + 17) % 64) + (uint32_t)k;
    }
    const size_t words = (size_t)([name characterAtIndex:5] - '0'), t = (w - kFrom) / 5, n = (w - kFrom) % 5;
    return w < kFrom || t >= threads || n >= words ? before : number(t) + (uint32_t)n;
}

static int child(const char *program)
{
    NSError *error = nil;
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    NSURL *const beside = [[[NSURL fileURLWithPath:@(program)] URLByDeletingLastPathComponent] URLByAppendingPathComponent:@"vectors.metallib"];
    id<MTLLibrary> library = [device newLibraryWithURL:beside error:&error];
    id<MTLCommandQueue> queue = [device newCommandQueue];
    const size_t words = 5 * (size_t)MAX(threads, 0x20000u) + 64;
    id<MTLBuffer> in = [device newBufferWithLength:4 * words options:MTLResourceStorageModeShared], out = [device newBufferWithLength:4 * words options:MTLResourceStorageModeShared];
    if (library == nil || in == nil || out == nil) {
        fprintf(stderr, "vectors: %s\n", error.localizedDescription.UTF8String ?: "no buffers");
        return 1;
    }
    for (size_t w = 0; w < words; w++) {
        ((uint32_t *)in.contents)[w] = number(w);
    }
    int bad = 0;
    for (NSString *name in @[@"read4", @"read3", @"read2", @"write4", @"write3", @"write2", @"shared4", @"many4", @"many3", @"lay4"]) {
        id<MTLComputePipelineState> state = [device newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:&error];
        const bool timed = [name hasPrefix:@"many"] || [name hasPrefix:@"lay"];
        size_t wrong = 0, first = 0;
        double best = 1e9;
        for (int turn = 0; turn < (timed ? kTimes : 1) && state != nil; turn++) {
            const uint32_t before = 0xdeadbeef, from = kFrom;
            memset_pattern4(out.contents, &before, out.length);
            id<MTLCommandBuffer> commands = [queue commandBuffer];
            id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
            [encoder setComputePipelineState:state];
            [encoder setBuffer:in offset:0 atIndex:0];
            [encoder setBuffer:out offset:0 atIndex:1];
            [encoder setBytes:&from length:4 atIndex:2];
            if ([name isEqual:@"shared4"]) {
                [encoder setThreadgroupMemoryLength:16 * 81 atIndex:0];
            }
            [encoder dispatchThreadgroups:MTLSizeMake(threads / 64, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
            [encoder endEncoding];
            [commands commit];
            [commands waitUntilCompleted];
            if (commands.error != nil) {
                fprintf(stderr, "vectors: %s: %s\n", name.UTF8String, commands.error.localizedDescription.UTF8String);
                return 1;
            }
            best = MIN(best, (commands.GPUEndTime - commands.GPUStartTime) * 1e3);
            for (size_t w = 0; w < words && !timed; w++) {
                if (((const uint32_t *)out.contents)[w] != wanted(name, w, before)) {
                    first = wrong++ == 0 ? w : first;
                }
            }
        }
        printf("%s %zu %zu %.3f\n", name.UTF8String, state == nil ? words : wrong, first, best);
        bad |= state == nil;
    }
    return bad;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        const bool one = argc > 2 && strcmp(argv[2], "child") == 0;
        threads = argc > 1 ? MAX(64u, (uint32_t)strtoul(argv[1], NULL, 0) / 64 * 64) : threads;
        if (one) {
            return child(argv[0]);
        }
        NSString *const beside = [[@(argv[0]) stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"vectors.metallib"];
        if (access(beside.fileSystemRepresentation, R_OK) != 0) {
            printf("vectors: FAILED: %s is not here; it has to lie beside the program\n", beside.UTF8String);
            return 2;
        }
        double many[kModes] = {0};
        extern char **environ;
        bool failed = false, right[kModes] = {true, true, true};
        printf("on %s, %u threads\n", MTLCreateSystemDefaultDevice().name.UTF8String, threads);
        for (int mode = 0; mode < kModes; mode++) {
            setenv("V3DALLOW", kAllowed[mode], 1);
            int ends[2];
            pipe(ends);
            posix_spawn_file_actions_t actions;
            posix_spawn_file_actions_init(&actions);
            posix_spawn_file_actions_adddup2(&actions, ends[1], 1);
            posix_spawn_file_actions_addclose(&actions, ends[0]);
            char count[16];
            snprintf(count, sizeof(count), "%u", threads);
            pid_t process = 0;
            const bool runs = posix_spawn(&process, argv[0], &actions, NULL, (char *[]){argv[0], count, "child", NULL}, environ) == 0;
            close(ends[1]);
            FILE *said = fdopen(ends[0], "r");
            char name[32];
            size_t wrong, first;
            double time;
            printf("%-12s", kNames[mode]);
            while (runs && fscanf(said, "%31s %zu %zu %lf", name, &wrong, &first, &time) == 4) {
                if (strncmp(name, "many", 4) == 0 || strncmp(name, "lay", 3) == 0) {
                    printf(" %s %.2f ms", name, time);
                    many[mode] = strcmp(name, "many4") == 0 ? time : many[mode];
                } else if (wrong == 0) {
                    printf(" %s right", name);
                } else {
                    printf(" %s WRONG (%zu words, the first %zu)", name, wrong, first);
                    right[mode] = false;
                }
            }
            printf("\n");
            fclose(said);
            int status = 1;
            failed |= !runs || waitpid(process, &status, 0) != process || status != 0;
        }
        // On a 7.1.10: 6.21 ms in words, 2.86 ms whole
        const bool tried = many[1] > 0 && many[1] < 0.8 * many[0];
        printf("vectors: %s\n", failed ? "FAILED: a process ended early" : right[0] && right[1] && right[2] && !tried ? "NOT TRIED: whole vectors take as long as words, so nothing was switched on"
                                    : !right[0] ? "FAILED: words are wrong by default" : !right[1] ? "a vector does NOT read on"
                                    : !right[2] ? "a vector reads on and does NOT write on" : "ok: a vector reads and writes on");
        return failed || !right[0] || !tried;
    }
}
