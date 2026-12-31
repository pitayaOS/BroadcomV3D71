// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  browser.m
//
//  browser [steps | random <seed> <how many>]: a browser's window under a film, as a window server draws it: one colour over all, the 20 tiles of the window (1024 x 512, 2 MB each, surfaces that another program
//  has drawn), and the film over them. Tiles that nobody sees are not copied for sampling (BroadcomV3D71RenderPass.m, -getsCopiesThatAreSeen), and in the picture in which the film is somewhere else or gone they
//  show what was drawn into them last. What has to be on the screen is worked out here, from what was written into the surfaces, and every pixel is compared: with no other run of the driver.
//
//    steps   3840 x 2160 (BROWSERSIZE=<width>x<height>); in one pass, in two and in four. How many textures got no copy, how many copies the GPU made, and how many jobs there were is said for each picture and has
//            to be what is written here
//    random  surfaces of 1 MiB and more at random places, over each other, in up to six passes, large films over them; somebody reads the screen between two passes, or draws into a surface that was sampled. No
//            surface that is seen may lack its copy, and none may get one that a film surely covers
//
//  BROWSERLOOSE=1: copies are given back at any time (V3DGIVEBACKAT), so one that was made may be made again, for each draw; and still none for what a film surely covers.
//  BROWSERWAY=together: passes are drawn as one wherever they can be, and what they cover is looked at whatever it costs (V3DHIDDEN=2 V3DCOVERED=2 V3DCOPIED=2 V3DWAITS=3); apart: each for itself (V3DCOPIED=0
//  V3DJOINED=0). Without it: as it comes. With the V3D in software: tools/browser.sh. On a Raspberry Pi, as it is and beside nothing else:
//  xcrun clang -mmacosx-version-min=26.5 -arch arm64e -arch arm64 -O2 -fobjc-arc -fmodules -framework Foundation -framework Metal -framework IOSurface tools/browser.m -o build/browser
//  There the pixels count, and how many draws, copies and textures there were is judged for one pass alone: several are not drawn as one if that would take the GPU too long. With v3dperf the copies are not
//  judged either, as it sets their number back whenever it has told it.
//
#import "anyv3d.h"
#import <IOSurface/IOSurface.h>
#import <mach-o/dyld.h>
#import <sys/sysctl.h>

static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;
static id<MTLRenderPipelineState> gShows, gPaints;
static id<MTLTexture> gScreen, gLooks[2];
static int gWide, gHigh;
static enum { kPlain, kTogether, kApart } gWay;
static unsigned gWrong, gPictures;
static uint32_t gSerial;
static uint64_t gChance;

static const char *const kSource = "#include <metal_stdlib>\nusing namespace metal;\n"
                                   "struct Out { float4 position [[position]]; float2 from; };\n"
                                   "struct Corner { float2 at, from; };\n"
                                   "vertex Out corners(uint i [[vertex_id]], const device Corner *c [[buffer(0)]], constant float2 &size [[buffer(1)]]) {\n"
                                   "    Out o; o.position = float4(c[i].at.x * size.x - 1.0, 1.0 - c[i].at.y * size.y, 0.0, 1.0); o.from = c[i].from; return o; }\n"
                                   "fragment float4 shows(Out i [[stage_in]], texture2d<float> t [[texture(0)]]) {\n"
                                   "    constexpr sampler s(filter::nearest, address::clamp_to_edge); return t.sample(s, i.from); }\n"
                                   "fragment float4 paints(Out i [[stage_in]], constant float4 &colour [[buffer(0)]]) { return colour; }\n";

static uint32_t oneOf(uint32_t count)
{
    gChance = gChance * 6364136223846793005u + 1442695040888963407u;
    return (uint32_t)(gChance >> 33) % count;
}
static BOOL in(uint32_t many) { return oneOf(many) == 0; }

static void wrong(NSString *what)
{
    if (gWrong++ < 30) {
        printf("browser: WRONG: %s\n", what.UTF8String);
        fflush(stdout);
    }
}

#pragma mark What the driver says

struct Counted {
    uint64_t hidden[3];   // draws left out, draws through windows, pixels
    uint64_t unseen[2];   // textures that got no copy, and their bytes
    uint64_t filled[10];  // surfaces that the GPU copied whole, and why it did not others
    unsigned limits[5];   // as many as softLimits gives. The first two: passes without a draw, each of which makes a copy (the V3D in software alone knows)
    unsigned jobs;
};
static BOOL gSoft;

/// Whether v3dperf runs, by the environment or the machine's start arguments
static BOOL tellsPerf(void)
{
    char arguments[4096] = "";
    size_t length = sizeof(arguments) - 1;
    return getenv("V3DPERF") != NULL || (sysctlbyname("kern.bootargs", arguments, &length, NULL, 0) == 0 && strstr(arguments, "v3dperf=") != NULL);
}

static struct Counted counted(void)
{
    static void (*tell[3])(uint64_t *);
    static const char *const names[3] = {"BroadcomV3D71HiddenCounts", "BroadcomV3D71UnseenCopies", "BroadcomV3D71FillCounts"};
    for (uint32_t i = 0; tell[0] == NULL && i < _dyld_image_count(); i++) {
        if (strstr(_dyld_get_image_name(i), "BroadcomV3D71MTLDriver") != NULL) {
            void *const image = dlopen(_dyld_get_image_name(i), RTLD_NOLOAD | RTLD_LAZY);
            for (int k = 0; k < 3; k++) {
                tell[k] = (void (*)(uint64_t *))dlsym(image, names[k]);
                if (tell[k] == NULL) {
                    printf("browser: FAILED: the driver has no %s\n", names[k]);
                    exit(1);
                }
            }
        }
    }
    struct Counted now = {0};
    tell[0](now.hidden);
    tell[1](now.unseen);
    tell[2](now.filled);
    unsigned (*const jobs)(void) = (unsigned (*)(void))dlsym(RTLD_DEFAULT, "softJobs");
    void (*const limits)(unsigned *) = (void (*)(unsigned *))dlsym(RTLD_DEFAULT, "softLimits");
    gSoft = jobs != NULL && limits != NULL;
    if (gSoft) {
        now.jobs = jobs();
        limits(now.limits);
    }
    return now;
}

#pragma mark What another program draws

@interface Sheet : NSObject {
@public
    int width, height;
    IOSurfaceRef surface;
    id<MTLTexture> texture;
    NSData *now;          // its pixels. Another object whenever they change
    enum { kOld, kCurrent, kUnknown } copy; // its copy for sampling, as far as this program can know
    BOOL drawnInto;       // by a pass of this program, once: then only the parts of the copy that are read are made
}
@end
@implementation Sheet

- (instancetype)initWithWidth:(int)w height:(int)h
{
    self = [super init];
    width = w;
    height = h;
    surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth : @(w), (id)kIOSurfaceHeight : @(h), (id)kIOSurfaceBytesPerElement : @4, (id)kIOSurfaceBytesPerRow : @((w * 4 + 63) / 64 * 64),
        (id)kIOSurfacePixelFormat : @((uint32_t)'BGRA')});
    [self takesTexture];
    if (surface == NULL || texture == nil) {
        printf("browser: FAILED: no surface of %d x %d\n", w, h);
        exit(1);
    }
    return self;
}

- (void)dealloc
{
    CFRelease(surface);
}

- (void)takesTexture
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:(NSUInteger)width height:(NSUInteger)height mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    d.storageMode = MTLStorageModeShared;
    texture = [gDevice newTextureWithDescriptor:d iosurface:surface plane:0];
}

/// All of it, as no surface ever was
- (void)paints
{
    NSMutableData *const pixels = [NSMutableData dataWithLength:(NSUInteger)width * (NSUInteger)height * 4];
    const uint32_t picture = ++gSerial;
    IOSurfaceLock(surface, 0, NULL);
    for (int y = 0; y < height; y++) {
        uint32_t *const to = (uint32_t *)pixels.mutableBytes + (size_t)y * (size_t)width, start = (uint32_t)y * 0x85ebca77u + picture * 0xc2b2ae3du;
        for (int x = 0; x < width; x++) {
            uint32_t v = (uint32_t)x * 0x9e3779b1u ^ start;
            v = (v ^ v >> 15) * 0x2c1b3c6du;
            to[x] = v ^ v >> 13;
        }
        memcpy((uint8_t *)IOSurfaceGetBaseAddress(surface) + (size_t)y * IOSurfaceGetBytesPerRow(surface), to, (size_t)width * 4);
    }
    IOSurfaceUnlock(surface, 0, NULL);
    now = pixels;
    copy = kOld;
}

@end

#pragma mark A picture

/// A draw: a surface, or one colour, at a place on the screen, each of its pixels as `by` x `by`
@interface Item : NSObject {
@public
    Sheet *sheet;         // nil: `colour`
    int x, y, wide, high, by, pass;
    uint32_t colour;
    NSData *pixels;       // the surface's when it is drawn
    BOOL film;
}
@end
@implementation Item
@end

@interface Picture : NSObject {
@public
    NSMutableArray<Item *> *items;
    int passes;
    int readsAfter[2], readsAt[2][2]; // somebody reads the screen after that pass, there; -1: nobody
    int drawsAfter;                   // a pass draws into a surface after that one; -1: none
    Sheet *drawn;
    int box[4];                       // where
    uint32_t colour;
}
@end
@implementation Picture

- (instancetype)init
{
    self = [super init];
    items = [NSMutableArray array];
    readsAfter[0] = readsAfter[1] = drawsAfter = -1;
    return self;
}

- (Item *)draws:(Sheet *)sheet x:(int)x y:(int)y wide:(int)wide high:(int)high by:(int)by
{
    Item *const item = [Item new];
    item->sheet = sheet;
    item->x = x, item->y = y, item->wide = wide, item->high = high, item->by = by;
    item->pass = passes;
    [items addObject:item];
    return item;
}

- (void)fills:(uint32_t)bgra
{
    [self draws:nil x:0 y:0 wide:gWide high:gHigh by:1]->colour = bgra;
}

@end

static void sets(id<MTLRenderCommandEncoder> e, float x, float y, float wide, float high, float right, float bottom, float left, float top, float across, float down)
{
    const struct { float at[2], from[2]; } corners[4] = {{{x, y}, {left, top}}, {{x + wide, y}, {right, top}}, {{x, y + high}, {left, bottom}}, {{x + wide, y + high}, {right, bottom}}};
    const float size[2] = {2 / across, 2 / down};
    [e setVertexBytes:corners length:sizeof(corners) atIndex:0];
    [e setVertexBytes:size length:sizeof(size) atIndex:1];
    [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
}

static void colours(id<MTLRenderCommandEncoder> e, uint32_t bgra)
{
    const float rgba[4] = {(float)(bgra >> 16 & 0xff) / 255, (float)(bgra >> 8 & 0xff) / 255, (float)(bgra & 0xff) / 255, (float)(bgra >> 24) / 255};
    [e setRenderPipelineState:gPaints];
    [e setFragmentBytes:rgba length:sizeof(rgba) atIndex:0];
}

static id<MTLRenderCommandEncoder> passInto(id<MTLCommandBuffer> b, id<MTLTexture> into, MTLLoadAction load)
{
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = into;
    p.colorAttachments[0].loadAction = load;
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    return [b renderCommandEncoderWithDescriptor:p];
}

/// A row of what is on the screen after the first `count` of the draws, and whose each pixel is
static void composes(NSArray<Item *> *items, NSUInteger count, int y, uint32_t *to, uint8_t *whose)
{
    for (NSUInteger i = 0; i < count; i++) {
        __unsafe_unretained Item *const item = items[i];
        const int from = MAX(item->x, 0), end = MIN(item->x + item->wide, gWide);
        if (y < item->y || y >= item->y + item->high || from >= end) {
            continue;
        }
        if (item->sheet == nil) {
            for (int x = from; x < end; x++) {
                to[x] = item->colour;
            }
        } else {
            const uint32_t *const row = (const uint32_t *)item->pixels.bytes + (size_t)((y - item->y) / item->by) * (size_t)item->sheet->width;
            if (item->by == 1) {
                memcpy(to + from, row + (from - item->x), (size_t)(end - from) * 4);
            } else {
                for (int x = from; x < end; x++) {
                    to[x] = row[(x - item->x) / item->by];
                }
            }
        }
        if (whose != NULL) {
            memset(whose + from, (int)i, (size_t)(end - from));
        }
    }
}

enum { kLook = 512 };

/// Draws it, compares all that somebody sees of it, and says how the driver did it. `seen`: which of the draws show a pixel at the end, or to who read the screen between them
static struct Counted draws(Picture *picture, NSString *name, NSMutableIndexSet *seen)
{
    const struct Counted before = counted();
    NSUInteger drawnThen[2] = {0, 0}; // draws before each reader
    id<MTLCommandBuffer> const b = [gQueue commandBuffer];
    for (int pass = 0; pass <= picture->passes; pass++) {
        id<MTLRenderCommandEncoder> e = passInto(b, gScreen, MTLLoadActionLoad);
        NSUInteger until = 0;
        for (Item *item in picture->items) {
            until += item->pass <= pass;
            if (item->pass != pass) {
                continue;
            }
            float right = 1, bottom = 1;
            if (item->sheet != nil) {
                item->pixels = item->sheet->now;
                [e setRenderPipelineState:gShows];
                [e setFragmentTexture:item->sheet->texture atIndex:0];
                right = (float)item->wide / (float)(item->by * item->sheet->width);
                bottom = (float)item->high / (float)(item->by * item->sheet->height);
            } else {
                colours(e, item->colour);
            }
            sets(e, (float)item->x, (float)item->y, (float)item->wide, (float)item->high, right, bottom, 0, 0, (float)gWide, (float)gHigh);
        }
        [e endEncoding];
        for (int k = 0; k < 2; k++) {
            if (picture->readsAfter[k] != pass) {
                continue;
            }
            drawnThen[k] = until;
            const float left = (float)picture->readsAt[k][0], top = (float)picture->readsAt[k][1];
            e = passInto(b, gLooks[k], MTLLoadActionDontCare);
            [e setRenderPipelineState:gShows];
            [e setFragmentTexture:gScreen atIndex:0];
            sets(e, 0, 0, kLook, kLook, (left + kLook) / (float)gWide, (top + kLook) / (float)gHigh, left / (float)gWide, top / (float)gHigh, kLook, kLook);
            [e endEncoding];
        }
        if (picture->drawsAfter == pass) {
            Sheet *const into = picture->drawn;
            const int *const at = picture->box;
            e = passInto(b, into->texture, MTLLoadActionLoad);
            colours(e, picture->colour);
            sets(e, (float)at[0], (float)at[1], (float)at[2], (float)at[3], 1, 1, 0, 0, (float)into->width, (float)into->height);
            [e endEncoding];
            NSMutableData *const pixels = [into->now mutableCopy];
            for (int y = at[1]; y < at[1] + at[3]; y++) {
                for (int x = at[0]; x < at[0] + at[2]; x++) {
                    ((uint32_t *)pixels.mutableBytes)[y * into->width + x] = picture->colour;
                }
            }
            into->now = pixels;
        }
    }
    [b commit];
    [b waitUntilCompleted];
    const struct Counted after = counted();
    gPictures++;
    if (b.status != MTLCommandBufferStatusCompleted) {
        wrong([NSString stringWithFormat:@"%@: the command buffer failed: %@", name, b.error.localizedDescription]);
    }
    // The screen, and what the readers have
    uint32_t *const row = malloc((size_t)gWide * 4);
    uint8_t *const whose = malloc((size_t)gWide);
    for (int k = -1; k < 2; k++) {
        if (k >= 0 && picture->readsAfter[k] < 0) {
            continue;
        }
        const int left = k < 0 ? 0 : picture->readsAt[k][0], top = k < 0 ? 0 : picture->readsAt[k][1], wide = k < 0 ? gWide : kLook, high = k < 0 ? gHigh : kLook;
        NSMutableData *const look = k < 0 ? nil : [NSMutableData dataWithLength:kLook * kLook * 4];
        if (k < 0) {
            IOSurfaceLock(gScreen.iosurface, kIOSurfaceLockReadOnly, NULL);
        } else {
            [gLooks[k] getBytes:look.mutableBytes bytesPerRow:kLook * 4 fromRegion:MTLRegionMake2D(0, 0, kLook, kLook) mipmapLevel:0];
        }
        uint64_t others = 0;
        int firstX = 0, firstY = 0;
        NSUInteger firstOf = 0;
        for (int y = 0; y < high; y++) {
            const uint32_t *const got = k < 0 ? (const uint32_t *)(const void *)((const uint8_t *)IOSurfaceGetBaseAddress(gScreen.iosurface) + (size_t)y * IOSurfaceGetBytesPerRow(gScreen.iosurface))
                                              : (const uint32_t *)look.bytes + y * kLook;
            composes(picture->items, k < 0 ? picture->items.count : drawnThen[k], top + y, row, whose);
            for (int x = 0; x < wide;) { // (runs of one draw)
                const uint8_t one = whose[left + x];
                [seen addIndex:one];
                do {
                    x++;
                } while (x < wide && whose[left + x] == one);
            }
            if (memcmp(got, row + left, (size_t)wide * 4) == 0) {
                continue;
            }
            for (int x = 0; x < wide; x++) {
                if (got[x] != row[left + x]) {
                    firstX = others == 0 ? x : firstX;
                    firstY = others == 0 ? y : firstY;
                    firstOf = others == 0 ? whose[left + x] : firstOf;
                    others++;
                }
            }
        }
        if (k < 0) {
            IOSurfaceUnlock(gScreen.iosurface, kIOSurfaceLockReadOnly, NULL);
        }
        if (others != 0) {
            wrong([NSString stringWithFormat:@"%@: %@: %llu of %d pixels are others, the first at %d, %d, of draw %lu", name, k < 0 ? @"the screen" : @"who read it between two passes", others, wide * high, firstX, firstY,
                                             (unsigned long)firstOf]);
        }
    }
    free(row);
    free(whose);
    struct Counted did;
    for (int k = 0; k < 3; k++) {
        did.hidden[k] = after.hidden[k] - before.hidden[k];
    }
    for (int k = 0; k < 2; k++) {
        did.unseen[k] = after.unseen[k] - before.unseen[k];
    }
    for (int k = 0; k < 10; k++) {
        did.filled[k] = after.filled[k] - before.filled[k];
    }
    for (int k = 0; k < 5; k++) {
        did.limits[k] = after.limits[k] - before.limits[k];
    }
    did.jobs = after.jobs - before.jobs;
    return did;
}

#pragma mark Step by step

enum { kTileWidth = 1024, kTileHeight = 512 };

static void steps(void)
{
    const int across = (gWide + kTileWidth - 1) / kTileWidth, down = (gHigh + kTileHeight - 1) / kTileHeight, tiles = across * down;
    // Over all, twice as large as it is; in a window, as it is; over the left half of the tiles, and a little more, as an edge reaches a pixel or two past what it covers
    const int half = across / 2 * kTileWidth + 16;
    static const char *const ways[] = {"one pass", "two passes", "four passes"};
    for (int split = 0; split < 3; split++) {
        NSMutableArray<Sheet *> *const window = [NSMutableArray array];
        for (int i = 0; i < tiles; i++) {
            [window addObject:[[Sheet alloc] initWithWidth:kTileWidth height:kTileHeight]];
        }
        Sheet *const film = [[Sheet alloc] initWithWidth:(gWide + 1) / 2 height:(gHigh + 1) / 2];
        enum Where { kNowhere, kOver, kWindow, kHalf };
        static const struct { const char *name; enum Where film; BOOL tilesPainted, filmPainted; } all[] = {
            {"the window alone", kNowhere, YES, YES},
            {"a film over all of it", kOver, YES, YES},
            {"the next picture of it", kOver, YES, YES},
            {"the film moves", kWindow, YES, YES},
            {"over all again", kOver, YES, YES},
            {"the film has moved, and the tiles are as they were drawn under it", kWindow, NO, YES},
            {"over all, with new tiles", kOver, YES, YES},
            {"the film ends, and the tiles are as they were drawn under it", kNowhere, NO, NO},
            {"over half of the tiles", kHalf, YES, YES},
            {"over all, with no new tiles", kOver, NO, YES},
            {"the film ends", kNowhere, NO, NO},
            {"nothing is new", kNowhere, NO, NO},
        };
        for (size_t s = 0; s < sizeof(all) / sizeof(all[0]); s++) {
            @autoreleasepool {
                for (Sheet *tile in all[s].tilesPainted ? window : nil) {
                    [tile paints];
                }
                if (all[s].filmPainted) {
                    [film paints];
                }
                Picture *const picture = [Picture new];
                [picture fills:0xff000000 | (uint32_t)(s * 0x123456)];
                picture->passes += split == 2;
                for (int i = 0; i < tiles; i++) {
                    picture->passes += split == 2 && i == tiles / 2;
                    [picture draws:window[(NSUInteger)i] x:i % across * kTileWidth y:i / across * kTileHeight wide:kTileWidth high:kTileHeight by:1];
                }
                picture->passes += split != 0 && all[s].film != kNowhere; // (a pass with nothing in it would be a job of its own)
                int box[4] = {0, 0, gWide, gHigh}, by = 2;
                if (all[s].film == kWindow) {
                    box[0] = gWide / 4 + 40, box[1] = gHigh / 4 - 40, box[2] = film->width, box[3] = film->height, by = 1;
                } else if (all[s].film == kHalf) {
                    box[2] = MIN(half, gWide);
                }
                if (all[s].film != kNowhere) {
                    [picture draws:film x:box[0] y:box[1] wide:box[2] high:box[3] by:by]->film = YES;
                }
                // Hidden is a tile that the film covers with two pixels around it, where the screen has any. It gets no copy, if what covers it is known in time
                const BOOL known = split == 0 || gWay != kApart;
                unsigned hidden = 0, spared = 0, made = 0;
                for (int i = 0; i < tiles; i++) {
                    const int x = i % across * kTileWidth, y = i / across * kTileHeight;
                    const BOOL under = all[s].film != kNowhere && known && MAX(x - 2, 0) >= box[0] && MAX(y - 2, 0) >= box[1] && MIN(x + kTileWidth + 2, gWide) <= box[0] + box[2] && MIN(y + kTileHeight + 2, gHigh) <= box[1] + box[3];
                    hidden += under;
                    spared += under && window[(NSUInteger)i]->copy == kOld;
                    made += !under && window[(NSUInteger)i]->copy == kOld;
                    window[(NSUInteger)i]->copy = under ? window[(NSUInteger)i]->copy : kCurrent;
                }
                if (all[s].film != kNowhere) {
                    made += film->copy == kOld;
                    film->copy = kCurrent;
                }
                NSString *const name = [NSString stringWithFormat:@"%s, %s", ways[split], all[s].name];
                const struct Counted did = draws(picture, name, [NSMutableIndexSet indexSet]);
                const unsigned brought = gSoft ? did.limits[0] + did.limits[1] : (unsigned)did.filled[0], drawn = known && split != 0 ? 1 : (unsigned)picture->passes + 1;
                const BOOL told = !tellsPerf(), copies = gSoft || told;
                printf("browser: %s: %llu of %lu draws left out; %llu textures not copied, %.1f MB%s%s\n", name.UTF8String, did.hidden[0], (unsigned long)picture->items.count, did.unseen[0], (double)did.unseen[1] / 1e6,
                       copies ? [NSString stringWithFormat:@"; %u copies by the GPU", brought].UTF8String : "", gSoft ? [NSString stringWithFormat:@"; %u jobs in all", did.jobs].UTF8String : "");
                if (!gSoft && split != 0) {
                    fflush(stdout);
                    continue;
                }
                if (did.hidden[0] < hidden) {
                    wrong([NSString stringWithFormat:@"%@: %llu draws left out, and the film covers %u tiles", name, did.hidden[0], hidden]);
                }
                if (did.unseen[0] != spared || did.unseen[1] < (uint64_t)spared * kTileWidth * kTileHeight * 4) {
                    wrong([NSString stringWithFormat:@"%@: %llu textures not copied, and that was to be %u", name, did.unseen[0], spared]);
                }
                if (copies && (brought != made || (told && did.filled[0] != made))) {
                    wrong([NSString stringWithFormat:@"%@: %u copies by the GPU (%llu of whole surfaces), and that was to be %u", name, brought, did.filled[0], made]);
                }
                if (gSoft && did.jobs != made + drawn) {
                    wrong([NSString stringWithFormat:@"%@: %u jobs, and that was to be %u: a job for each copy, and %u that draw", name, did.jobs, made + drawn, drawn]);
                }
                fflush(stdout);
            }
        }
    }
}

#pragma mark At random

/// BROWSERONE=<n>: what that picture is made of
static void tells(Picture *picture, NSArray<Sheet *> *sheets, NSArray<Sheet *> *films)
{
    for (Item *item in picture->items) {
        const NSUInteger k = item->sheet != nil ? [sheets indexOfObjectIdenticalTo:item->sheet] : NSNotFound;
        printf("  pass %d: %s, at %d, %d, %d x %d, by %d; its copy was %s%s\n", item->pass, item->sheet == nil ? "a colour" : item->film ? [NSString stringWithFormat:@"film %lu", (unsigned long)[films indexOfObjectIdenticalTo:item->sheet]].UTF8String
               : [NSString stringWithFormat:@"surface %lu", (unsigned long)k].UTF8String, item->x, item->y, item->wide, item->high, item->by, item->sheet == nil ? "none" : (const char *[]){"old", "current", "not known"}[item->sheet->copy],
               item->sheet != nil && item->sheet->drawnInto ? ", and passes have drawn into it" : "");
    }
    for (int k = 0; k < 2; k++) {
        if (picture->readsAfter[k] >= 0) {
            printf("  the screen is read after pass %d, at %d, %d\n", picture->readsAfter[k], picture->readsAt[k][0], picture->readsAt[k][1]);
        }
    }
    if (picture->drawsAfter >= 0) {
        printf("  surface %lu is drawn into after pass %d\n", (unsigned long)[sheets indexOfObjectIdenticalTo:picture->drawn], picture->drawsAfter);
    }
}

static void random_(uint64_t seed, int many)
{
    enum { kSheets = 12 };
    NSMutableArray<Sheet *> *const sheets = [NSMutableArray array], *const films = [NSMutableArray array];
    uint64_t spared = 0, bytes = 0, hidden = 0, brought = 0, readers = 0, writers = 0;
    unsigned sparing = 0;
    for (int n = 0; n < many; n++) {
        @autoreleasepool {
            gChance = seed * 1000003 + (uint64_t)n * 7919 + 17;
            oneOf(2), oneOf(2), oneOf(2);
            if (n % 40 == 0) { // others: from 1 MiB to 5 MB
                [sheets removeAllObjects];
                [films removeAllObjects];
                for (int k = 0; k < kSheets; k++) {
                    const int wide = in(3) ? kTileWidth : 512 + 32 * (int)oneOf(25) + (in(4) ? (int)oneOf(32) : 0), least = ((1 << 18) + wide - 1) / wide;
                    [sheets addObject:[[Sheet alloc] initWithWidth:wide height:in(3) ? MAX(kTileHeight, least) : least + (int)oneOf(600)]];
                }
                for (int k = 0; k < 2; k++) {
                    [films addObject:[[Sheet alloc] initWithWidth:(gWide + 1) / 2 height:(gHigh + 1) / 2]];
                }
                for (Sheet *sheet in [sheets arrayByAddingObjectsFromArray:films]) {
                    [sheet paints];
                }
            }
            for (Sheet *sheet in [sheets arrayByAddingObjectsFromArray:films]) {
                if (in(2)) {
                    [sheet paints];
                }
                if (in(6)) { // as Core Animation makes one for each picture of a window
                    [sheet takesTexture];
                    sheet->copy = sheet->copy == kCurrent ? kUnknown : sheet->copy;
                }
            }
            Picture *const picture = [Picture new];
            [picture fills:0xff000000 | oneOf(1 << 24)];
            const int under = 2 + (int)oneOf(12), over = in(2) ? 0 : (int)oneOf(4), covers = in(4) ? 0 : 1 + in(4);
            for (int i = 0; i < under + covers + over; i++) {
                picture->passes += picture->passes < 5 && in(5);
                if (i >= under && i < under + covers) { // a film: over all, over most of it, or in a window
                    Sheet *const film = films[oneOf(2)];
                    const int how = (int)oneOf(5);
                    Item *const item = how < 2 ? [picture draws:film x:0 y:0 wide:gWide high:gHigh by:2]
                        : how < 4 ? [picture draws:film x:(int)oneOf(200) y:(int)oneOf(200) wide:gWide - 200 - (int)oneOf(200) high:gHigh - 200 - (int)oneOf(200) by:2]
                                  : [picture draws:film x:(int)oneOf((uint32_t)gWide / 2) y:(int)oneOf((uint32_t)gHigh / 2) wide:film->width high:film->height by:1];
                    item->film = YES;
                    continue;
                }
                Sheet *const sheet = sheets[oneOf(kSheets)];
                const int part = in(5), wide = part ? 64 + (int)oneOf((uint32_t)sheet->width - 64) : sheet->width, high = part ? 64 + (int)oneOf((uint32_t)sheet->height - 64) : sheet->height;
                const BOOL grid = in(3);
                [picture draws:sheet x:grid ? (int)oneOf((uint32_t)gWide / 512) * 512 : (int)oneOf((uint32_t)gWide) - 100 y:grid ? (int)oneOf((uint32_t)gHigh / 512) * 512 : (int)oneOf((uint32_t)gHigh) - 100 wide:wide high:high
                            by:in(8) ? 2 : 1];
            }
            for (Item *item in picture->items) { // (twice as large: no more of it than there is)
                item->wide = item->sheet != nil ? MIN(item->wide, item->sheet->width * item->by) : item->wide;
                item->high = item->sheet != nil ? MIN(item->high, item->sheet->height * item->by) : item->high;
            }
            for (int k = 0; k < 2; k++) {
                if (picture->passes > 0 && in(5)) {
                    picture->readsAfter[k] = (int)oneOf((uint32_t)picture->passes);
                    picture->readsAt[k][0] = (int)oneOf((uint32_t)(gWide - kLook)), picture->readsAt[k][1] = (int)oneOf((uint32_t)(gHigh - kLook));
                    readers++;
                }
            }
            if (picture->passes > 0 && in(5)) {
                picture->drawn = in(2) ? picture->items[1 + oneOf((uint32_t)picture->items.count - 1)]->sheet : sheets[oneOf(kSheets)];
                picture->drawsAfter = (int)oneOf((uint32_t)picture->passes);
                picture->box[0] = (int)oneOf((uint32_t)picture->drawn->width / 2), picture->box[1] = (int)oneOf((uint32_t)picture->drawn->height / 2);
                picture->box[2] = 1 + (int)oneOf((uint32_t)(picture->drawn->width - picture->box[0])), picture->box[3] = 1 + (int)oneOf((uint32_t)(picture->drawn->height - picture->box[1]));
                picture->colour = 0xff000000 | oneOf(1 << 24);
                picture->drawn->drawnInto = YES;
                writers++;
            }
            const BOOL read = picture->readsAfter[0] >= 0 || picture->readsAfter[1] >= 0;
            if (getenv("BROWSERONE") != NULL && atoi(getenv("BROWSERONE")) == n) {
                tells(picture, sheets, films);
            }
            NSMutableIndexSet *const seen = [NSMutableIndexSet indexSet];
            const struct Counted did = draws(picture, [NSString stringWithFormat:@"random %d", n], seen);
            // A copy for each surface that is seen and has none that is current; and none for one whose draws are all covered by one film with something to spare, that is drawn together with them
            // (Who reads the screen needs a copy of that; and a pass that draws into a surface stores into its copy as well, which has to be right beside what is drawn)
            unsigned least = 0, most = (picture->readsAfter[0] >= 0) + (picture->readsAfter[1] >= 0) + (picture->drawsAfter >= 0), surely = 0;
            NSMutableSet<Sheet *> *const asked = [NSMutableSet set];
            for (Item *first in picture->items) {
                Sheet *const sheet = first->sheet;
                if (sheet == nil || [asked containsObject:sheet]) {
                    continue;
                }
                [asked addObject:sheet];
                BOOL shows = NO, covered = gWay != kPlain;
                unsigned uses = 0;
                for (NSUInteger i = 0; i < picture->items.count; i++) {
                    Item *const item = picture->items[i];
                    if (item->sheet != sheet) {
                        continue;
                    }
                    uses++;
                    shows |= [seen containsIndex:i];
                    BOOL one = NO;
                    for (NSUInteger k = i + 1; k < picture->items.count; k++) {
                        Item *const film = picture->items[k];
                        const BOOL together = film->pass == item->pass || (gWay == kTogether && picture->drawsAfter < 0);
                        one |= film->film && together && !(read && gWay == kTogether) && MAX(item->x - 8, 0) >= film->x && MAX(item->y - 8, 0) >= film->y && MIN(item->x + item->wide + 8, gWide) <= film->x + film->wide
                            && MIN(item->y + item->high + 8, gHigh) <= film->y + film->high;
                    }
                    const BOOL beside = item->x >= gWide || item->y >= gHigh || item->x + item->wide <= 0 || item->y + item->high <= 0; // it is not on the screen at all
                    covered &= one && !beside;
                }
                const BOOL old = sheet->copy == kOld, may = sheet->copy != kCurrent;
                if (getenv("BROWSERLOOSE") != NULL) {
                    most += covered ? 0 : uses + sheet->drawnInto;
                } else if (sheet->drawnInto) { // (only what is read of its copy is made, by the GPU or by the processor, and for each of its passes)
                    most += uses + 1;
                } else {
                    least += shows && old;
                    most += may && !covered;
                }
                surely += covered && old && !sheet->drawnInto;
                sheet->copy = shows && !sheet->drawnInto ? kCurrent : covered || !may ? sheet->copy : kUnknown;
            }
            const unsigned copies = did.limits[0] + did.limits[1];
            if (gSoft && (copies < least || copies > most)) {
                wrong([NSString stringWithFormat:@"random %d: %u copies by the GPU, and %u to %u were to be made", n, copies, least, most]);
            }
            if (did.unseen[0] < surely) {
                wrong([NSString stringWithFormat:@"random %d: %llu textures not copied, and a film covers %u with old copies", n, did.unseen[0], surely]);
            }
            spared += did.unseen[0];
            bytes += did.unseen[1];
            sparing += did.unseen[0] != 0;
            hidden += did.hidden[0];
            brought += copies;
        }
    }
    printf("browser: random: %d pictures, %d x %d; %llu draws left out; in %u pictures %llu textures not copied, %.0f MB; %llu copies by the GPU; the screen read %llu times between passes, a surface drawn into %llu times\n", many,
           gWide, gHigh, hidden, sparing, spared, (double)bytes / 1e6, brought, readers, writers);
    if (spared == 0) {
        wrong(@"random: every texture was copied");
    }
}

#pragma mark -

static id<MTLRenderPipelineState> pipeline(id<MTLLibrary> library, NSString *fragment)
{
    MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
    p.vertexFunction = [library newFunctionWithName:@"corners"];
    p.fragmentFunction = [library newFunctionWithName:fragment];
    p.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    NSError *error = nil;
    id<MTLRenderPipelineState> const state = [gDevice newRenderPipelineStateWithDescriptor:p error:&error];
    if (state == nil) {
        printf("browser: FAILED: %s: %s\n", fragment.UTF8String, error.localizedDescription.UTF8String);
        exit(1);
    }
    return state;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        const BOOL chance = argc == 4 && strcmp(argv[1], "random") == 0;
        if (!chance && !(argc == 1 || (argc == 2 && strcmp(argv[1], "steps") == 0))) {
            printf("browser: FAILED: browser [steps | random <seed> <how many>]\n");
            return 2;
        }
        gDevice = anyV3D();
        gQueue = [gDevice newCommandQueue];
        if (gQueue == nil) {
            printf("browser: FAILED: no V3D\n");
            return 1;
        }
        const char *const way = getenv("BROWSERWAY"), *const size = getenv("BROWSERSIZE");
        gWay = way != NULL && strcmp(way, "together") == 0 ? kTogether : way != NULL && strcmp(way, "apart") == 0 ? kApart : kPlain;
        gWide = chance ? 2048 : 3840, gHigh = chance ? 1536 : 2160;
        if (size != NULL && sscanf(size, "%dx%d", &gWide, &gHigh) != 2) {
            return 2;
        }
        NSError *error = nil;
        id<MTLLibrary> const library = [gDevice newLibraryWithSource:@(kSource) options:nil error:&error];
        gShows = pipeline(library, @"shows");
        gPaints = pipeline(library, @"paints");
        gScreen = [[Sheet alloc] initWithWidth:gWide height:gHigh]->texture;
        for (int k = 0; k < 2; k++) {
            gLooks[k] = [[Sheet alloc] initWithWidth:kLook height:kLook]->texture;
        }
        const uint64_t began = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW); // (the other goes slowly with V3DSOFTCLOCK)
        chance ? random_(strtoull(argv[2], NULL, 0), atoi(argv[3])) : steps();
        printf("browser: %s: %u pictures, every pixel compared, %.0f s\n", gWrong == 0 ? "ok" : [NSString stringWithFormat:@"FAILED, %u things are wrong", gWrong].UTF8String, gPictures,
               (double)(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - began) / 1e9);
        return gWrong != 0;
    }
}
