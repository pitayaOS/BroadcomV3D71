// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  filmrules.m
//
//  filmrules <case>: how many programs for known numbers BroadcomV3D71KnownDraws.h has made, when, and which draws had one, for programs that run for days: its file as it is, with a clock
//  and a compiler of its own, for which a day is over at once. And how soon numbers that stay have theirs: after a slider, after one setting for another. No GPU and no driver.
//  tools/filmrules.sh builds it, and says what has to hold.
//
#import <Foundation/Foundation.h>
#include <time.h>

static uint64_t gNow = 1000000000; // nanoseconds
static uint64_t told(clockid_t clock) { return clock == CLOCK_UPTIME_RAW ? gNow : 0; }
#define clock_gettime_nsec_np told
#import "BroadcomV3D71Again.m"
#import "BroadcomV3D71KnownDraws.m"
#undef clock_gettime_nsec_np

enum { kInstructions = 81, kKnown = 43, kNumbers = 256, kHalf = 13 /* a word of which the lower half counts */, kIdle = 14 /* one that counts for nothing */ };

@implementation BroadcomV3D71Device
- (void)note:(NSString *)text {}
@end

BOOL BroadcomV3D71KnowsArguments(void) { return YES; }
BOOL BroadcomV3D71KnowsAtOnce(void) { return NO; }
uint8_t BroadcomV3D71PixelsOf(const uint64_t *code, uint32_t instructions) { return 0; }
uint8_t BroadcomV3D71Touches(const struct v3dc_pipeline *programs) { return 1; }
static NSMutableArray<dispatch_block_t> *gWork; // what waits for the thread that makes programs
void BroadcomV3D71MakesBeside(dispatch_block_t work) { [gWork addObject:work]; }

// What a process has kept for the next one (case "login"): masks and words of numbers, one after the other
static NSMutableArray<NSData *> *gKept;
void BroadcomV3D71FreePrograms(const struct v3dc_pipeline *programs) { free((void *)programs); }
void BroadcomV3D71KeepNumbers(BroadcomV3D71Device *device, const struct v3dc_pipeline *general, const struct BroadcomV3D71KeptNumbers *one)
{
    NSMutableData *all = [NSMutableData dataWithBytes:one length:sizeof(*one)];
    uint32_t words = 0;
    for (uint32_t i = 0; i < one->count; i++) {
        words += one->pieces[i].words;
    }
    [all appendBytes:one->masks length:4 * words];
    [all appendBytes:one->held length:4 * words];
    if (![gKept containsObject:all]) { // (their pointers are those of one process: the same again is not told here)
        [gKept addObject:all];
    }
}

static struct v3dc_pipeline *keptPrograms(void);
void BroadcomV3D71KeptFor(BroadcomV3D71Device *device, const struct v3dc_pipeline *general, void (^each)(const struct BroadcomV3D71KeptNumbers *one))
{
    for (NSData *all in gKept) {
        struct BroadcomV3D71KeptNumbers one;
        memcpy(&one, all.bytes, sizeof(one));
        const uint32_t words = (uint32_t)((all.length - sizeof(one)) / 8);
        one.masks = (const uint32_t *)((const uint8_t *)all.bytes + sizeof(one));
        one.held = one.masks + words;
        one.programs = keptPrograms();
        each(&one);
    }
    each(NULL);
}

static uint64_t gTakes = 200000000; // nanoseconds for a program: about what the Pi takes for a film's
static uint64_t gMade, gSpent;      // of the case
static BOOL gBusy;                  // that thread has no time
static uint32_t gFails;             // so many of the next compiles give nothing
static BOOL gRefused;               // what is made without numbers is another program than the general one
static uint64_t gPicture;           // command buffers so far
static uint32_t gRubbish;           // for what nobody has written: another in each draw
static uint64_t gUseless;           // numbers from which on up to twice that no program is better than the general one
static uint32_t gWorse;             // so many of the next programs are no better than the general one

@interface Pipeline : NSObject {
@public
    BroadcomV3D71KnownDraws *draws;
}
@end
@implementation Pipeline
@end

@interface Holder : NSObject {
@public
    struct v3dc_pipeline programs;
    struct BroadcomV3D71Drawing drawing;
}
@end
@implementation Holder
@end

static Holder *programsOf(uint32_t instructions)
{
    Holder *h = [Holder new];
    h->programs.fragment.instructions = instructions;
    h->programs.fragment_buffers = 1 << 1;
    h->programs.render_targets = 1;
    h->drawing.touches = 1;
    h->drawing.programs = &h->programs;
    return h;
}

static struct v3dc_pipeline *keptPrograms(void)
{
    struct v3dc_pipeline *p = malloc(sizeof(*p));
    *p = programsOf(kKnown)->programs;
    return p;
}

static Pipeline *pipeline(void)
{
    static Holder *general;
    static BroadcomV3D71Device *device; // (never let go of: it is none)
    general = general ?: programsOf(kInstructions);
    device = device ?: [BroadcomV3D71Device alloc];
    Pipeline *p = [Pipeline new];
    p->draws = [BroadcomV3D71KnownDraws of:&general->drawing device:device maker:^id(const struct v3dc_known *known, uint32_t count, const struct BroadcomV3D71Drawing **drawing) {
        gNow += gTakes / (count == 0 ? 2 : 1);
        gSpent += gTakes / (count == 0 ? 2 : 1);
        if (count == 0) {
            return gRefused ? NSNull.null : general;
        }
        gMade++;
        if (gFails != 0) {
            gFails--;
            return nil;
        }
        uint64_t first;
        memcpy(&first, known[0].bytes, sizeof(first));
        const uint64_t numbers = first * 0xf1de83e19937733dull; // (the inverse: which numbers these are)
        Holder *h = programsOf(gWorse != 0 || (gUseless != 0 && numbers >= gUseless && numbers < 2 * gUseless) ? kInstructions : kKnown);
        gWorse -= gWorse != 0;
        for (uint32_t bit = 0; bit < kNumbers / 4; bit++) {
            h->programs.fragment_used.words[bit / 32] |= bit != kIdle ? 1u << bit % 32 : 0;
            h->programs.fragment_lower[bit / 32] |= bit != kIdle ? 1u << bit % 32 : 0;
            h->programs.fragment_upper[bit / 32] |= bit != kIdle && bit != kHalf ? 1u << bit % 32 : 0;
        }
        *drawing = &h->drawing;
        return h;
    } taker:^id(const struct v3dc_pipeline *programs, const struct BroadcomV3D71Drawing **drawing) {
        Holder *h = programsOf(programs->fragment.instructions);
        BroadcomV3D71FreePrograms(programs);
        *drawing = &h->drawing;
        return h;
    }];
    return p;
}

/// A draw of `pixels` with numbers named by one. Whether it has a program for them
static BOOL drawIn(Pipeline *p, uint64_t numbers, uint64_t pixels)
{
    uint64_t bytes[kNumbers / 8];
    for (int i = 0; i < kNumbers / 8; i++) {
        bytes[i] = numbers * 0x9e3779b97f4a7c15ull + (uint64_t)i;
    }
    ((uint16_t *)bytes)[2 * kHalf + 1] = (uint16_t)++gRubbish;
    ((uint32_t *)bytes)[kIdle] = gRubbish * 0x9e3779b9u;
    struct BroadcomV3D71Piece pieces[31] = {{0}};
    pieces[1] = (struct BroadcomV3D71Piece){1, kNumbers, (const uint8_t *)bytes};
    BroadcomV3D71KnownNumbers *found = [p->draws numbersOf:pieces pixels:pixels picture:gPicture];
    const BOOL has = found != nil;
    if (has && ![found hold:pieces]) {
        printf("filmrules: FAILED: a draw got the program of other numbers\n");
        exit(1);
    }
    if (has) { // one other number that counts, and it is not theirs
        ((uint16_t *)bytes)[2 * (gRubbish % (kNumbers / 4) == kIdle ? 0 : gRubbish % (kNumbers / 4))] ^= 1u << gRubbish % 16;
        if ([found hold:pieces]) {
            printf("filmrules: FAILED: numbers of which one is another are taken for the same\n");
            exit(1);
        }
    }
    return has;
}

/// The command buffer is over, and then `after` nanoseconds go by
static void ends(uint64_t after)
{
    gPicture++;
    gNow += after;
    // (programs are made while pictures are drawn: one of the waiting ones for each)
    if (gWork.count != 0 && !gBusy) {
        dispatch_block_t work = gWork[0];
        [gWork removeObjectAtIndex:0];
        work();
    }
}

/// A picture with one draw
static BOOL draw(Pipeline *p, uint64_t numbers, uint64_t pixels, uint64_t after)
{
    const BOOL has = drawIn(p, numbers, pixels);
    ends(after);
    return has;
}

enum { k4K = 3840 * 2160, kHD = 1920 * 1080, kSmall = 480 * 270 };
static const uint64_t kPicture = 1000000000 / 30, kDay = 86400ull * 30, kHour = 3600ull * 30; // nanoseconds; pictures

static uint64_t gDrawn, gWith; // draws of the film at the end of a case, and those with a program

static void film(Pipeline *p, uint64_t numbers, uint64_t pixels, uint64_t pictures)
{
    gDrawn = gWith = 0;
    for (uint64_t n = 0; n < pictures; n++) @autoreleasepool {
        gDrawn++;
        gWith += draw(p, numbers, pixels, kPicture);
    }
}

/// Glass that is drawn 60 times a second: how many pictures go by, and how long it takes, until these numbers have their program. Most: 3600
static void rests(const char *name, const char *what, Pipeline *p, uint64_t numbers, uint64_t pixels)
{
    const uint64_t began = gNow, madeBefore = gMade;
    uint32_t pictures = 0;
    while (pictures < 3600 && !draw(p, numbers, pixels, kPicture / 2)) {
        pictures++;
    }
    printf("%s: %s: %u pictures without, %.2f s, %llu made\n", name, what, pictures, (double)(gNow - began) / 1e9, gMade - madeBefore);
}

static void say(const char *name, uint64_t from)
{
    printf("%s: %llu programs in %.1f hours, %.3f %% of the time; then a film of %llu pictures, %llu with a program\n", name, gMade, (double)(gNow - from) / 3.6e12, 100.0 * (double)gSpent / (double)(gNow - from), gDrawn, gWith);
}

int main(int argc, const char *argv[])
{
    if (argc != 2) { // (what is counted for a process begins with it: one case for each)
        return 2;
    }
    static const char *const cases[] = {"each", "seventh", "hundredth", "turns", "nine", "many", "again", "fade", "clips", "paid", "failed", "asleep", "worst", "night", "month", "failing", "refused", "filled", "burst",
                                        "slider", "sliders", "settings", "ten", "useless", "apart", "crowd", "slide", "login", "better"};
    for (size_t c = 0; c < sizeof(cases) / sizeof(cases[0]); c++) @autoreleasepool {
        const char *name = cases[c];
        if (strcmp(argv[1], name) != 0) {
            continue;
        }
        gWork = [NSMutableArray array];
        Pipeline *p = pipeline();
        const uint64_t from = gNow;
        const char *is = name;
#define IS(one) (strcmp(is, one) == 0)
        if (IS("each") || IS("seventh") || IS("hundredth")) { // numbers that change for three days, and then a film
            const uint64_t stays = IS("each") ? 1 : IS("seventh") ? 7 : 100;
            for (uint64_t n = 0; n < 3 * kDay; n++) @autoreleasepool {
                draw(p, 1000 + n / stays, k4K, kPicture);
            }
        } else if (IS("turns") || IS("nine")) { // films side by side, each with numbers of its own
            const uint64_t films = IS("turns") ? 2 : 9;
            uint64_t with = 0;
            for (uint64_t n = 0; n < kDay; n++) @autoreleasepool {
                with += draw(p, 1000 + n % films, kHD, kPicture / films);
            }
            printf("%s: %.1f %% of the draws of %llu films side by side have a program\n", name, 100.0 * (double)with / (double)kDay, films);
        } else if (IS("many")) { // 500 pipelines, whose numbers change after ten seconds
            NSMutableArray<Pipeline *> *all = [NSMutableArray array];
            for (int k = 0; k < 500; k++) {
                [all addObject:pipeline()];
            }
            for (uint64_t n = 0; n < kDay * 2; n++) @autoreleasepool {
                draw(all[n % 500], 1000 + n / 500 / 300, kHD, kPicture / 500);
            }
        } else if (IS("again")) { // a pipeline that is made anew for each of a day's 17,280 films of five seconds
            for (uint64_t n = 0; n < 17280; n++) @autoreleasepool {
                p = pipeline();
                film(p, 5, k4K, 150);
            }
        } else if (IS("fade")) { // a film, that then fades for ten seconds: one number is another in each of 60 pictures a second; and later one with other numbers
            film(p, 7, k4K, 600);
            for (uint64_t n = 0; n < 600; n++) @autoreleasepool {
                draw(p, 1000 + n, k4K, kPicture / 2);
            }
        } else if (IS("clips")) { // twelve short films in a page, each with numbers of its own and none for long
            for (uint64_t n = 0; n < 12; n++) {
                film(p, 100 + n, kHD, 30 * 60);
                film(p, 200 + n, kSmall, 30 * 300);
            }
        } else if (IS("paid")) { // a hundred films of an hour in two weeks, which all pay
            for (uint64_t n = 0; n < 100; n++) {
                film(p, 100 + n, k4K, 30 * 3600);
            }
        } else if (IS("failed")) { // no memory for the first program
            gFails = 1;
            film(p, 5, k4K, 300);
        } else if (IS("worst") || IS("night") || IS("month")) { // numbers that stay for just as long as a program takes to be worth its while, for three days, or thirty; and a night without any
            for (uint64_t n = 0; n < (IS("month") ? 30 : 3) * kDay; n++) @autoreleasepool {
                draw(p, 1000 + n / 270, k4K, kPicture);
            }
            gNow += IS("night") ? 8 * 3600 * 1000000000ull : 0;
        } else if (IS("failing")) { // never memory for one, for three days
            gFails = UINT32_MAX;
            film(p, 5, k4K, 3 * kDay);
            gFails = 0;
        } else if (IS("refused")) { // one for which there may be none: that is asked once
            gRefused = YES;
            film(p, 5, k4K, kDay);
        } else if (IS("better")) { // the first numbers make no shorter program, and the same ten minutes later do
            gWorse = 1;
            film(p, 7, k4K, 30 * 595);
            printf("better: %llu of %llu pictures have a program before ten minutes are over", gWith, gDrawn);
            film(p, 7, k4K, 30 * 60);
            printf(", and in the minute after that %llu of %llu; %llu made\n", gWith, gDrawn, gMade);
        } else if (IS("filled")) { // so many films in a week, each with a pipeline of its own that stays, that there are as many programs as a process may have; and then a day without any
            static NSMutableArray<Pipeline *> *all;
            all = [NSMutableArray array];
            for (int k = 0; k < 300; k++) {
                [all addObject:pipeline()];
                film(all[(NSUInteger)k], 5, k4K, kHour / 2);
            }
            gNow += 86400ull * 1000000000;
        } else if (IS("burst")) { // a game with 400 pipelines, of which each has numbers of its own that stay: they all have drawn enough in the same second, long before the first program is made
            NSMutableArray<Pipeline *> *all = [NSMutableArray array];
            for (int k = 0; k < 400; k++) {
                [all addObject:pipeline()];
            }
            gBusy = YES;
            for (uint64_t n = 0; n < 60; n++) @autoreleasepool {
                for (NSUInteger k = 0; k < 400; k++) {
                    drawIn(all[k], k, kHD);
                }
                ends(kPicture);
            }
            gBusy = NO;
            const uint64_t began = gNow;
            while (gWork.count != 0) @autoreleasepool {
                dispatch_block_t work = gWork[0];
                [gWork removeObjectAtIndex:0];
                work();
            }
            printf("burst: %llu programs one after the other, for %.0f s\n", gMade, (double)(gNow - began) / 1e9);
        } else if (IS("slider") || IS("sliders")) { // the numbers of a piece of glass are others in each of 60 pictures a second for six seconds, and then stay; and that for the fifth, or the hundredth time today
            for (uint64_t times = IS("slider") ? 5 : 100, k = 0; k < times; k++) {
                rests(name, k == 0 ? "at first" : "before the slider", p, 100 + k, k4K / 7);
                const uint64_t before = gMade;
                for (uint64_t n = 0; n < 360; n++) @autoreleasepool {
                    draw(p, 1000 + 1000 * k + n, k4K / 7, kPicture / 2);
                }
                printf("%s: while it moved: %llu made\n", name, gMade - before);
                rests(name, "after the slider", p, 100000 + k, k4K / 7);
            }
        } else if (IS("settings")) { // light, dark, more contrast, less transparency, for five seconds each, and then light again: that has its program still
            for (uint64_t n = 0; n < 5; n++) {
                rests(name, n < 4 ? "another setting" : "back", p, 10 + n % 4, k4K / 7);
                film(p, 10 + n % 4, k4K / 7, 150);
            }
        } else if (IS("ten")) { // ten pieces of glass in each picture, of three kinds; and one whose numbers are others in each
            uint32_t with = 0;
            for (uint32_t n = 0; n < 600; n++) @autoreleasepool {
                for (uint32_t k = 0; k < 10; k++) {
                    with += drawIn(p, 10 + k % 3, k4K / 40);
                    drawIn(p, 100000 + 10 * n + k, k4K / 40);
                }
                ends(kPicture / 2);
            }
            printf("ten: %.1f %% of the draws of ten pieces of glass in 600 pictures have a program, %llu made\n", with / 60.0, gMade);
        } else if (IS("useless")) { // for the first numbers no program is better; that says nothing of others
            gUseless = 6;
            rests(name, "one that is no better, and then", p, 7, k4K / 7);
            rests(name, "one of other numbers", p, 50, k4K / 7);
        } else if (IS("apart")) { // two displays, each with command buffers of its own and glass of its own numbers
            uint32_t with = 0;
            for (uint32_t n = 0; n < 1200; n++) @autoreleasepool {
                with += draw(p, 10 + n % 2, k4K / 7, kPicture / 4);
            }
            printf("apart: %.1f %% of the draws of two displays have a program, %llu made\n", with / 12.0, gMade);
        } else if (IS("slide")) { // the Dock hides and shows ten times: a pane in three parts, with the same numbers in each of 12 pictures, others for the way back; a program takes half a second
            gTakes = 500000000;
            for (uint32_t k = 0; k < 20; k++) {
                uint32_t with = 0;
                for (uint32_t n = 0; n < 12; n++) @autoreleasepool {
                    for (uint32_t part = 0; part < 3; part++) {
                        with += drawIn(p, 10 + part + 3 * (k % 2), k4K / 14);
                    }
                    ends(kPicture);
                }
                printf("%s%.0f%s", k == 0 ? "slide: % of the draws with a program, slide by slide: " : " ", with / .36, k == 19 ? "\n" : "");
                gNow += 2000000000;
                for (int left = 9; gWork.count != 0 && left > 0; left--) { // (what waits is made in the pause)
                    dispatch_block_t work = gWork[0];
                    [gWork removeObjectAtIndex:0];
                    work();
                }
            }
        } else if (IS("login")) { // two settings that are used, and one that a slider only stopped at; and then the next process
            gKept = [NSMutableArray array];
            for (uint64_t k = 0; k < 2; k++) {
                film(p, 10 + k, k4K / 7, 60 * 30);
            }
            film(p, 12, k4K / 7, 20);
            printf("login: %lu kept\n", (unsigned long)gKept.count);
            NSMutableArray *const kept = gKept;
            gKept = [kept mutableCopy];
            p = pipeline();
            for (uint64_t k = 0; k < 3; k++) {
                rests(name, k < 2 ? "one that was used" : "one that was not", p, 10 + k, k4K / 7);
            }
        } else if (IS("crowd")) { // three hundred layers in each picture, all with numbers of their own: more than there are places. Those that have one keep it
            uint64_t with = 0;
            for (uint32_t n = 0; n < 1800; n++) @autoreleasepool {
                for (uint32_t k = 0; k < 300; k++) {
                    with += drawIn(p, 10 + k, k4K / 40);
                }
                ends(kPicture / 2);
            }
            printf("crowd: %.1f draws of 300 in a picture have a program, %llu made\n", (double)with / 1800, gMade);
        } else if (IS("asleep")) { // the clock stands and then jumps ahead by a month, in the middle of a film and of a compile
            film(p, 5, k4K, 20);
            gNow += 30ull * 86400 * 1000000000;
            film(p, 5, k4K, 20);
        }
        film(p, 5, k4K, IS("worst") || IS("month") || IS("failing") ? 2 * kHour : 30 * 600); // (a try that was used up may take ten minutes to come back)
        say(name, from);
    }
    return 0;
}
