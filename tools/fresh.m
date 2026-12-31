// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  fresh.m
//
//  fresh <case> [<program>]: when a program ends, WindowServer is to draw the screen anew once: one of its command buffers ends with an error then (BroadcomV3D71CommandQueue.m, -isFresh:). This program is WindowServer
//  for the plug-in (V3DASWINDOWSERVER=1), draws into a surface with the name that those of a display have, on the V3D in software, and starts another one, which ends. Each case in a program of its own: tools/fresh.sh.
//
//    still     a picture 0.05 s behind the end, which has none yet, and then one every 0.18 s: the first of these has the error, and no other
//    killed    the same with one that is killed
//    film      a picture every 30 ms: it waits for a still moment, but no longer than a second
//    often     five programs that end 1.5 s after each other: five errors, each some tenths of a second behind its end
//    together  three that end within a quarter of a second: one error, behind the last
//    crowded   eight that end every 0.7 s, beside a picture every 30 ms: at most one error a second, and one behind the last end
//    other     buffers that draw into other surfaces do not get it, and the next one into the display's does
//    two       one ends right behind the other: two errors, a second apart or more
//    none      nobody is told: V3DFRESH=0, or this is not WindowServer, or it was a helper without windows (tools/fresh.sh sets that)
//    sleeps    no test: the other program
//
#import "anyv3d.h"
#import <IOSurface/IOSurface.h>
#import <spawn.h>
#import <sys/wait.h>
#import <unistd.h>

extern char **environ;
static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static double gBegan;

static double now(void)
{
    return (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9 - gBegan;
}

static id<MTLTexture> surfaceNamed(NSString *name)
{
    IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @640, (id)kIOSurfaceHeight: @360, (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfaceBytesPerRow: @2560,
                                                                       (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA'), (id)kIOSurfaceName: name});
    MTLTextureDescriptor *const how = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:640 height:360 mipmapped:NO];
    how.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    return [gDevice newTextureWithDescriptor:how iosurface:surface plane:0];
}

/// One picture. Whether its command buffer ended with an error
static BOOL draws(id<MTLTexture> into)
{
    MTLRenderPassDescriptor *const pass = [MTLRenderPassDescriptor new];
    pass.colorAttachments[0].texture = into;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> const buffer = [gQueue commandBuffer];
    [[buffer renderCommandEncoderWithDescriptor:pass] endEncoding];
    [buffer commit];
    [buffer waitUntilCompleted];
    return buffer.error != nil;
}

static pid_t starts(const char *program, const char *seconds)
{
    pid_t made = 0;
    char *const with[] = {(char *)program, "sleeps", (char *)seconds, NULL};
    return posix_spawn(&made, program, NULL, NULL, with, environ) == 0 ? made : 0;
}

/// Pictures until then, one every so often. When those with an error came
static NSArray<NSNumber *> *pictures(id<MTLTexture> into, double until, double every)
{
    NSMutableArray *const errors = [NSMutableArray array];
    for (double next = now(); next < until; next += every) {
        usleep((useconds_t)(MAX(next - now(), 0) * 1e6));
        if (draws(into)) {
            [errors addObject:@(now())];
        }
    }
    return errors;
}

/// Several programs that end one after the other
static BOOL several(const char *itself, NSString *what)
{
    const BOOL often = [what isEqualToString:@"often"], crowded = [what isEqualToString:@"crowded"];
    const int many = often ? 5 : crowded ? 8 : 3;
    const double between = often ? 1.5 : crowded ? 0.7 : 0.12, every = crowded ? 0.03 : 0.18;
    double ends[8] = {0};
    pid_t others[8] = {0};
    NSMutableArray<NSString *> *const names = [NSMutableArray array];
    for (int i = 0; i < many; i++) {
        others[i] = starts(itself, [NSString stringWithFormat:@"%.2f", 1.5 + i * between].UTF8String);
        [names addObject:[NSString stringWithFormat:@"%d", others[i]]];
    }
    setenv("V3DENDS", [names componentsJoinedByString:@","].UTF8String, 1);
    gDevice = anyV3D();
    gQueue = [gDevice newCommandQueue];
    id<MTLTexture> const display = surfaceNamed(@"CA Framebuffer");
    NSMutableArray<NSNumber *> *const errors = [NSMutableArray array];
    for (double next = now(), until = 1e9; next < until; next += every) {
        while (now() < next) {
            usleep(1000);
            for (int i = 0, status = 0; i < many; i++) {
                ends[i] = ends[i] == 0 && waitpid(others[i], &status, WNOHANG) == others[i] ? now() : ends[i];
            }
        }
        until = ends[many - 1] != 0 ? ends[many - 1] + 2.5 : now() < 20 ? 1e9 : 0;
        if (draws(display)) {
            [errors addObject:@(now())];
        }
    }
    double least = 1e9, latest = 0; // between two errors; and from an end to the first one behind it
    for (NSUInteger i = 1; i < errors.count; i++) {
        least = MIN(least, errors[i].doubleValue - errors[i - 1].doubleValue);
    }
    for (int i = 0; i < many; i++) {
        double behind = 1e9;
        for (NSNumber *error in errors) {
            behind = error.doubleValue >= ends[i] + 0.09 ? MIN(behind, error.doubleValue - ends[i]) : behind;
        }
        latest = MAX(latest, behind);
    }
    printf("fresh: %s: %d ends, %lu errors, %.2f s between two at least, and %.2f s at most from an end to the next error behind it\n", what.UTF8String, many, (unsigned long)errors.count, least == 1e9 ? 0 : least, latest);
    return often ? errors.count == 5 && latest <= 0.7 : crowded ? errors.count >= 4 && errors.count <= 7 && least >= 0.99 && latest <= 2.2 : errors.count == 1 && latest <= 1;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        NSString *const what = argc > 1 ? @(argv[1]) : @"";
        if ([what isEqualToString:@"sleeps"]) {
            usleep((useconds_t)(atof(argv[2]) * 1e6));
            exit(0);
        }
        gBegan = (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9;
        if ([what isEqualToString:@"often"] || [what isEqualToString:@"together"] || [what isEqualToString:@"crowded"]) {
            const BOOL right = several(argv[0], what);
            printf("fresh: %s: %s\n", what.UTF8String, right ? "ok" : "FAILED");
            return !right;
        }
        const char *const program = argc > 2 ? argv[2] : argv[0];
        const BOOL killed = [what isEqualToString:@"killed"], film = [what isEqualToString:@"film"], none = [what isEqualToString:@"none"];
        const pid_t other = starts(program, killed ? "30" : "1.5");
        setenv("V3DENDS", [NSString stringWithFormat:@"%s%d", getenv("ASKS") ?: "", other].UTF8String, 1);
        gDevice = anyV3D();
        gQueue = [gDevice newCommandQueue];
        id<MTLTexture> const display = surfaceNamed(@"CA Framebuffer"), elsewhere = surfaceNamed(@"CA Whatever");
        if (other == 0 || gQueue == nil || display == nil) {
            printf("fresh: %s: FAILED: no V3D in software, or no other program\n", what.UTF8String);
            return 1;
        }
        NSArray<NSNumber *> *const before = pictures(display, 1.2, film ? 0.03 : 0.2);
        if (killed) {
            kill(other, SIGKILL);
        }
        while (!killed && !film && now() < 5) { // until it has ended, to the millisecond
            int status = 0;
            if (waitpid(other, &status, WNOHANG) == other) {
                break;
            }
            usleep(500);
        }
        const double ends = film ? 1.5 : now(); // (in a film some hundredths later)
        BOOL right = other != 0 && before.count == 0;
        if ([what isEqualToString:@"other"]) {
            const NSUInteger wrong = pictures(elsewhere, ends + 1.5, 0.18).count;
            const BOOL then = draws(display), again = draws(display);
            printf("fresh: other: %lu errors of buffers that draw elsewhere (0), then %s in one for the display (one), and %s in the next (none)\n", (unsigned long)wrong, then ? "one" : "none", again ? "one" : "none");
            right &= wrong == 0 && then && !again;
        } else {
            if (!film) {
                usleep(50000);
            }
            NSArray<NSNumber *> *const errors = pictures(display, ends + 3.5, film ? 0.03 : 0.18);
            const double first = errors.firstObject.doubleValue - ends;
            printf("fresh: %s: %lu errors before the end, %lu behind it, the first %.2f s\n", what.UTF8String, (unsigned long)before.count, (unsigned long)errors.count, errors.count != 0 ? first : 0);
            right &= none ? errors.count == 0 : errors.count == 1 && first >= (film ? 0.95 : 0.15) && first <= (film ? 1.3 : 0.6);
        }
        printf("fresh: %s: %s\n", what.UTF8String, right ? "ok" : "FAILED");
        return !right;
    }
}
