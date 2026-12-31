// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71RenderPass.m
//  BroadcomV3D71MTLDriver
//
//  The order of the GPU's commands and their values follow Mesa's driver for this GPU, src/gallium/drivers/v3d: v3dx_draw.c for
//  the binner's list, v3dx_rcl.c for the renderer's. Mesa's own packers put them into bytes: see mesa/README.txt.
//

#import "BroadcomV3D71RenderPassInside.h"
#import "BroadcomV3D71Pace.h"
#import "BroadcomV3D71LookingDraw.h"
#import "BroadcomV3D71CommandList.h"
#import "BroadcomV3D71FunctionTables.h"
#import "BroadcomV3D71Together.h"
#import <sys/sysctl.h>
#import <objc/runtime.h>

/// Of the packers' checks the first that did not hold on this thread since beginPacking(), see mesa/util/macros.h
_Thread_local const char *BroadcomV3D71UnpackedWhat;

void BroadcomV3D71BeginPacking(void)
{
    BroadcomV3D71UnpackedWhat = NULL;
}

NSString *BroadcomV3D71Unpacked(void)
{
    return BroadcomV3D71UnpackedWhat == NULL ? nil
        : [NSString stringWithFormat:@"a value that the GPU's commands have no room for (%s)", BroadcomV3D71UnpackedWhat];
}

#pragma mark Formats

// As Mesa's table of formats, v3dx_format_table.c, for V3D 7.1; sRGB is held as 16-bit floats and curved when it is stored.
#define TARGET(name, stored, held, words, swaps, numbers) \
    {MTLPixelFormat##name, V3D_OUTPUT_IMAGE_FORMAT_##stored, V3D_INTERNAL_TYPE_##held, words, swaps, numbers}
static const struct Target kTargets[] = {
    TARGET(R8Unorm, R8, 8, 1, NO, kUnit),
    TARGET(A8Unorm, R8, 8, 1, NO, kAlphaOnly),
    TARGET(RG8Unorm, RG8, 8, 1, NO, kUnit),
    TARGET(R8Unorm_sRGB, R8, 8, 1, NO, kUnitCurved), // the GPU has the curve for four channels alone
    TARGET(RG8Unorm_sRGB, RG8, 8, 1, NO, kUnitCurved),
    TARGET(RGBA8Unorm, RGBA8, 8, 1, NO, kUnit),
    TARGET(BGRA8Unorm, RGBA8, 8, 1, YES, kUnit),
    TARGET(RGBA8Unorm_sRGB, SRGB8_ALPHA8, 16F, 2, NO, kUnit),
    TARGET(BGRA8Unorm_sRGB, SRGB8_ALPHA8, 16F, 2, YES, kUnit),
    TARGET(RGB10A2Unorm, RGB10_A2, 16F, 2, NO, kUnit),
    TARGET(BGR10A2Unorm, RGB10_A2, 16F, 2, YES, kUnit),
    TARGET(B5G6R5Unorm, BGR565, 8, 1, NO, kUnit),
    TARGET(ABGR4Unorm, ABGR4444, 8, 1, NO, kUnit),
    TARGET(A1BGR5Unorm, ABGR1555, 8, 1, NO, kUnit),
    TARGET(BGR5A1Unorm, RGBA5551, 8, 1, YES, kUnit),
    TARGET(RG11B10Float, R11F_G11F_B10F, 16F, 2, NO, kFloats),
    TARGET(R16Float, R16F, 16F, 2, NO, kFloats),
    TARGET(RG16Float, RG16F, 16F, 2, NO, kFloats),
    TARGET(RGBA16Float, RGBA16F, 16F, 2, NO, kFloats),
    TARGET(R32Float, R32F, 32F, 1, NO, kFloats),
    TARGET(RG32Float, RG32F, 32F, 2, NO, kFloats),
    TARGET(RGBA32Float, RGBA32F, 32F, 4, NO, kFloats),
    TARGET(R8Uint, R8UI, 8UI, 1, NO, kUnsigned),
    TARGET(R8Sint, R8I, 8I, 1, NO, kSigned),
    TARGET(RG8Uint, RG8UI, 8UI, 1, NO, kUnsigned),
    TARGET(RG8Sint, RG8I, 8I, 1, NO, kSigned),
    TARGET(RGBA8Uint, RGBA8UI, 8UI, 1, NO, kUnsigned),
    TARGET(RGBA8Sint, RGBA8I, 8I, 1, NO, kSigned),
    TARGET(R16Uint, R16UI, 16UI, 1, NO, kUnsigned),
    TARGET(R16Sint, R16I, 16I, 1, NO, kSigned),
    TARGET(RG16Uint, RG16UI, 16UI, 1, NO, kUnsigned),
    TARGET(RG16Sint, RG16I, 16I, 1, NO, kSigned),
    TARGET(RGBA16Uint, RGBA16UI, 16UI, 2, NO, kUnsigned),
    TARGET(RGBA16Sint, RGBA16I, 16I, 2, NO, kSigned),
    TARGET(R32Uint, R32UI, 32UI, 1, NO, kUnsigned),
    TARGET(R32Sint, R32I, 32I, 1, NO, kSigned),
    TARGET(RG32Uint, RG32UI, 32UI, 2, NO, kUnsigned),
    TARGET(RG32Sint, RG32I, 32I, 2, NO, kSigned),
    TARGET(RGBA32Uint, RGBA32UI, 32UI, 4, NO, kUnsigned),
    TARGET(RGBA32Sint, RGBA32I, 32I, 4, NO, kSigned),
    TARGET(RGB10A2Uint, RGB10_A2UI, 16UI, 2, NO, kUnsigned1010102),
    // normalised numbers of 16 bits, and those with a sign, are integers to the GPU: the fragment program converts
    TARGET(R16Unorm, R16UI, 16UI, 1, NO, kUnitAsInteger),
    TARGET(RG16Unorm, RG16UI, 16UI, 1, NO, kUnitAsInteger),
    TARGET(RGBA16Unorm, RGBA16UI, 16UI, 2, NO, kUnitAsInteger),
    TARGET(R16Snorm, R16I, 16I, 1, NO, kSignedUnitAsInteger),
    TARGET(RG16Snorm, RG16I, 16I, 1, NO, kSignedUnitAsInteger),
    TARGET(RGBA16Snorm, RGBA16I, 16I, 2, NO, kSignedUnitAsInteger),
    TARGET(R8Snorm, R8I, 8I, 1, NO, kSignedUnitAsInteger),
    TARGET(RG8Snorm, RG8I, 8I, 1, NO, kSignedUnitAsInteger),
    TARGET(RGBA8Snorm, RGBA8I, 8I, 1, NO, kSignedUnitAsInteger),
    TARGET(RGB9E5Float, R32UI, 32UI, 1, NO, kSharedExponent),
    // the colour; its alpha is a render target of its own (kAlphaApart), and the program does the rest (v3dc_targets.planes)
    {(MTLPixelFormat)kBroadcomV3D71Planes, V3D_OUTPUT_IMAGE_FORMAT_RGB10_A2, V3D_INTERNAL_TYPE_16F, 2, YES, kUnit},
    {(MTLPixelFormat)kBroadcomV3D71PlanesCurved, V3D_OUTPUT_IMAGE_FORMAT_RGB10_A2, V3D_INTERNAL_TYPE_16F, 2, YES, kUnit},
    // the same without an alpha, and with one in 16 bits like the colours, whose upper ten count: integers, as other normalised numbers of 16 bits
    TARGET(BGR10_XR, RGB10_A2, 16F, 2, YES, kUnit),
    TARGET(BGR10_XR_sRGB, RGB10_A2, 16F, 2, YES, kUnit),
    TARGET(BGRA10_XR, RGBA16UI, 16UI, 2, YES, kUnitAsInteger),
    TARGET(BGRA10_XR_sRGB, RGBA16UI, 16UI, 2, YES, kUnitAsInteger),
};
static const struct Target kAlphaApart = {MTLPixelFormatA8Unorm, V3D_OUTPUT_IMAGE_FORMAT_R8, V3D_INTERNAL_TYPE_8, 1, NO, kAlphaOnly};
#undef TARGET

static const struct Target *targetFor(MTLPixelFormat format)
{
    format = BroadcomV3D71WithAlpha(format);
    for (size_t i = 0; i < sizeof(kTargets) / sizeof(kTargets[0]); i++) {
        if (kTargets[i].format == format) {
            return &kTargets[i];
        }
    }
    return NULL;
}

BOOL BroadcomV3D71DrawsInto(MTLPixelFormat format)
{
    return targetFor(format) != NULL;
}

BOOL BroadcomV3D71FormatKeepsBits(MTLPixelFormat format)
{
    const struct Target *target = targetFor(format);
    return target != NULL && (target->numbers == kFloats || target->numbers == kSharedExponent || target->numbers == kSigned || target->numbers == kUnsigned || target->numbers == kUnsigned1010102);
}

uint32_t BroadcomV3D71BytesInTile(MTLPixelFormat format)
{
    const struct Target *target = targetFor(format);
    return target != NULL ? 4 * target->words : 0;
}

/// As Mesa's v3dX(clamp_for_format_and_type): integers that do not fit become the nearest that does
static uint32_t clampFor(const struct Target *target)
{
    switch (target->held) {
    case V3D_INTERNAL_TYPE_8:
        return V3D_RENDER_TARGET_TYPE_CLAMP_8;
    case V3D_INTERNAL_TYPE_16F:
        // numbers from 0 to 1 are kept to that at each draw, not only when the tile is stored: the next draw blends with them
        return target->numbers == kUnit ? V3D_RENDER_TARGET_TYPE_CLAMP_16F_CLAMP_NORM : V3D_RENDER_TARGET_TYPE_CLAMP_16F;
    case V3D_INTERNAL_TYPE_8I:
        return V3D_RENDER_TARGET_TYPE_CLAMP_8I_CLAMPED;
    case V3D_INTERNAL_TYPE_8UI:
        return V3D_RENDER_TARGET_TYPE_CLAMP_8UI_CLAMPED;
    case V3D_INTERNAL_TYPE_16I:
        // the program's conversion to a normalised number with a sign leaves the bits above the 16 at zero
        return target->numbers == kSignedUnitAsInteger ? V3D_RENDER_TARGET_TYPE_CLAMP_16I : V3D_RENDER_TARGET_TYPE_CLAMP_16I_CLAMPED;
    case V3D_INTERNAL_TYPE_16UI:
        return V3D_RENDER_TARGET_TYPE_CLAMP_16UI_CLAMPED;
    case V3D_INTERNAL_TYPE_32I:
        return V3D_RENDER_TARGET_TYPE_CLAMP_32I_CLAMPED;
    case V3D_INTERNAL_TYPE_32UI:
        return V3D_RENDER_TARGET_TYPE_CLAMP_32UI_CLAMPED;
    default:
        return V3D_RENDER_TARGET_TYPE_CLAMP_32F;
    }
}

/// A clear colour as the GPU holds a pixel of the tile: `words[0]` has the lowest bits. The GPU does not cut a clear colour to
/// what the format can hold, so that is done here. Red first, also for a format that has blue first in memory: red and blue
/// change places when the tile is stored, cleared pixels like drawn ones, as in Mesa's v3dv (get_hw_clear_color). (To
/// swap the two here, as Mesa's v3d_tlb_clear() does it for formats that it swaps in the fragment program, gives a clear colour
/// with red and blue exchanged, as caprobe --fetch shows on a Pi.)
static void clearWords(const struct Target *target, MTLClearColor colour, uint32_t words[4])
{
    double c[4] = {colour.red, colour.green, colour.blue, colour.alpha};
    if (target->numbers == kSharedExponent) {
        memset(words, 0, 4 * sizeof(words[0]));
        // An M4 rounds it in a pass that draws nothing, into some textures; in all others it cuts it off.
        words[0] = BroadcomV3D71SharedExponent(c, NO);
        return;
    }
    if (target->numbers == kAlphaOnly) {
        c[0] = c[3];
    }
    for (int i = 0; i < 3 && target->numbers == kUnitCurved; i++) {
        c[i] = BroadcomV3D71Curved(c[i]);
    }
    if (BroadcomV3D71IsExtended(target->format)) {
        const BOOL four = target->numbers == kUnitAsInteger; // ten bits above six that are 0
        for (int i = 0; i < 3; i++) {
            const uint32_t step = BroadcomV3D71PlaneStep((float)c[i], BroadcomV3D71IsCurved(target->format));
            c[i] = four ? step * 64 / 65535.0 : step / 1023.0;
        }
        // the two bits that are left are nobody's: on an M4 0 where the alpha is apart, and all where there is none
        c[3] = four ? BroadcomV3D71PlaneStep(fmin(fmax((float)c[3], 0), 1), NO) * 64 / 65535.0 : BroadcomV3D71HasPlanes(target->format) ? 0 : 1;
    }
    // the least and the greatest that a channel holds
    const int bits = target->held == V3D_INTERNAL_TYPE_8I || target->held == V3D_INTERNAL_TYPE_8UI ? 8
        : target->held == V3D_INTERNAL_TYPE_16I || target->held == V3D_INTERNAL_TYPE_16UI ? 16 : 32;
    for (int i = 0; i < 4 && target->numbers != kFloats; i++) {
        const double whole = target->numbers == kUnsigned1010102 ? (i < 3 ? 1023 : 3) : ldexp(1, bits) - 1, half = ldexp(1, bits - 1);
        double least = 0, greatest = 1;
        if (target->numbers == kUnsigned || target->numbers == kUnsigned1010102) {
            greatest = whole;
        } else if (target->numbers == kSigned) {
            least = -half;
            greatest = half - 1;
        } else if (target->numbers == kSignedUnitAsInteger) {
            least = -1;
        }
        c[i] = c[i] >= least ? (c[i] <= greatest ? c[i] : greatest) : c[i] < least ? least : 0; // and not a number becomes 0
        if (target->numbers == kUnitAsInteger) {
            c[i] = floor(c[i] * whole + 0.5);
        } else if (target->numbers == kSignedUnitAsInteger) {
            c[i] = round(c[i] * (half - 1));
        }
    }
    memset(words, 0, 4 * sizeof(words[0]));
    switch (target->held) {
    case V3D_INTERNAL_TYPE_8:
        for (int i = 0; i < 4; i++) {
            // in doubles, half up: 0.3 is 77 as on Apple's GPUs, where a float gives 76
            words[0] |= (uint32_t)(c[i] * 255.0 + 0.5) << (8 * i);
        }
        break;
    case V3D_INTERNAL_TYPE_16F:
        for (int i = 0; i < 4; i++) {
            const _Float16 half = (_Float16)(float)c[i];
            uint16_t bits;
            memcpy(&bits, &half, sizeof(bits));
            words[i / 2] |= (uint32_t)bits << (16 * (i % 2));
        }
        break;
    case V3D_INTERNAL_TYPE_8I:
    case V3D_INTERNAL_TYPE_8UI:
        for (int i = 0; i < 4; i++) {
            words[0] |= ((uint32_t)(int64_t)c[i] & 0xff) << (8 * i);
        }
        break;
    case V3D_INTERNAL_TYPE_16I:
    case V3D_INTERNAL_TYPE_16UI:
        for (int i = 0; i < 4; i++) {
            words[i / 2] |= ((uint32_t)(int64_t)c[i] & 0xffff) << (16 * (i % 2));
        }
        break;
    case V3D_INTERNAL_TYPE_32I:
    case V3D_INTERNAL_TYPE_32UI:
        for (int i = 0; i < 4; i++) {
            words[i] = (uint32_t)(int64_t)c[i];
        }
        break;
    default:
        for (int i = 0; i < 4; i++) {
            const float f = (float)c[i];
            memcpy(&words[i], &f, sizeof(f));
        }
        break;
    }
}

/// A clear colour of 10 bits a channel, `halves` being clearWords()'s, as the word that is in memory after the tile was stored. NO: it is not
/// known here what the GPU makes of it when it stores the 16-bit floats. Of 0 and 1 it is, whichever way it rounds the others.
static BOOL clearWord(const struct Target *target, const uint32_t halves[4], uint32_t *word)
{
    *word = 0;
    for (uint32_t i = 0; i < 4; i++) {
        const uint32_t half = halves[i / 2] >> (16 * (i % 2)) & 0xffff, place = i == 3 || !target->swaps ? i : 2 - i;
        if (half != 0 && half != 0x3c00) {
            return NO;
        }
        *word |= (half != 0 ? i < 3 ? 1023u : 3u : 0) << (10 * place);
    }
    return YES;
}

/// The largest tile whose pixels fit the GPU's memory for a tile: 16 KiB for colour and 16 KiB for depth, of which the colour may
/// have the depth's when the depth fits the 8 KiB more that there are for it. As Mesa's v3d_choose_tile_size() for V3D 7.1:
/// `colourBytes` is what a pixel takes of all colour attachments together, and four samples take four times as much.
static void tileSize(uint32_t colourBytes, BOOL samples4, uint32_t *width, uint32_t *height)
{
    static const uint8_t sizes[][2] = {{64, 64}, {64, 32}, {32, 32}, {32, 16}, {16, 16}, {16, 8}, {8, 8}};
    const uint32_t colour = colourBytes * (samples4 ? 4 : 1), depth = 4 * (samples4 ? 4 : 1);
    for (size_t i = 0; i < sizeof(sizes) / sizeof(sizes[0]); i++) {
        const uint32_t pixels = sizes[i][0] * sizes[i][1];
        *width = sizes[i][0];
        *height = sizes[i][1];
        if ((pixels * depth <= 8192 && pixels * colour <= 32768) || (pixels * depth <= 16384 && pixels * colour <= 16384)) {
            return;
        }
    }
}

/// A pixel of 10 bits a channel as one number of 32 bits, in the tile and in memory
static const struct Target kWord = {MTLPixelFormatInvalid, V3D_OUTPUT_IMAGE_FORMAT_R32UI, V3D_INTERNAL_TYPE_32UI, 1, NO, kUnsigned};

/// Pixels of so many bytes as whole numbers without a sign: nothing converts such a number on its way from memory into the tile and back, whatever the bits mean to the picture's own
/// format. (Mesa copies so too: get_compatible_tlb_format() of v3dv_meta_copy.c, choose_tlb_format() of v3dvx_meta_common.c.) NULL: there are no such pixels
static const struct Target *targetOfBytes(NSUInteger bytes)
{
    static const struct Target one = {MTLPixelFormatInvalid, V3D_OUTPUT_IMAGE_FORMAT_R8UI, V3D_INTERNAL_TYPE_8UI, 1, NO, kUnsigned},
        two = {MTLPixelFormatInvalid, V3D_OUTPUT_IMAGE_FORMAT_R16UI, V3D_INTERNAL_TYPE_16UI, 1, NO, kUnsigned},
        eight = {MTLPixelFormatInvalid, V3D_OUTPUT_IMAGE_FORMAT_RGBA16UI, V3D_INTERNAL_TYPE_16UI, 2, NO, kUnsigned},
        sixteen = {MTLPixelFormatInvalid, V3D_OUTPUT_IMAGE_FORMAT_RGBA32UI, V3D_INTERNAL_TYPE_32UI, 4, NO, kUnsigned};
    return bytes == 1 ? &one : bytes == 2 ? &two : bytes == 4 ? &kWord : bytes == 8 ? &eight : bytes == 16 ? &sixteen : NULL;
}

static uint32_t tileSizeCode(uint32_t pixels)
{
    return pixels == 64 ? 3 : pixels == 32 ? 2 : pixels == 16 ? 1 : 0;
}

#pragma mark Lists

_Atomic int BroadcomV3D71Halves = -1;

/// Whether a pass may have its tiles in two halves of the GPU's memory for them. While one tile is stored the GPU draws the next into the other half, where it would wait for the store else: that pays where the
/// memory is slow, as others keep it busy, and there is enough to calculate for a pixel. The tiles are half as large for it, so there are twice as many. (Mesa has it as "double buffer": v3dv_cmd_buffer.c.)
/// OFF, a question to the chip: V3DHALVES=1, the start argument v3dhalves=1, or "pace halves=1" (BroadcomV3D71Told.m). 2, for tools: also passes that load, or
/// store the copy for sampling as well
static int inHalves(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *const said = getenv("V3DHALVES");
        char arguments[1024] = "";
        size_t size = sizeof(arguments) - 1;
        const int on = said != NULL ? atoi(said) : sysctlbyname("kern.bootargs", arguments, &size, NULL, 0) == 0 && strstr(arguments, "v3dhalves=1") != NULL;
        int not = -1;
        atomic_compare_exchange_strong(&BroadcomV3D71Halves, &not, on);
    });
    return atomic_load_explicit(&BroadcomV3D71Halves, memory_order_relaxed);
}

/// For tools, which find it by its name: from the next pass on
__attribute__((visibility("default"))) void BroadcomV3D71HalvesTurn(int how)
{
    inHalves(); // (what the environment says is asked before)
    atomic_store(&BroadcomV3D71Halves, how);
}

/// Since the process began: jobs whose tiles were halved, and those with something to draw whose were not. (Tools find it by its name)
static _Atomic uint64_t gHalved[2];
__attribute__((visibility("default"))) void BroadcomV3D71HalvesCounts(uint64_t *counts)
{
    counts[0] = atomic_load(&gHalved[0]);
    counts[1] = atomic_load(&gHalved[1]);
}

/// The binner's memory for a picture of so many tiles in which nothing much is drawn. As Mesa's v3d_tile_alloc_sizes(): the lists'
/// first pieces, the two pieces of 4 KiB that the binner takes before it can say that it is out of memory, and something to go on.
static void binnerBytes(uint32_t tiles, uint32_t *state, uint32_t *lists)
{
    tiles *= inHalves() ? 2 : 1; // (which is decided when the lists are written)
    const uint32_t first = tiles * kTileListsFirst;
    *state = tiles * kTileStateBytes;
    *lists = (first + 4095) / 4096 * 4096 + 8192 + MIN(first / 2, 512u * 1024);
    *lists = (*lists + 4095) / 4096 * 4096;
}

/// Whether the early depth test can be on in a pass. It cannot with depths loaded into a picture of an odd size, or 16-bit ones of four
/// samples: the GPU may load wrong ones for it (GFXH-1918, as Mesa's v3dv has it). V3DLATEDEPTH in the environment turns it off, to
/// see if it is to blame for something.
static BOOL testsEarly(const struct Pass *pass)
{
    static BOOL never;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        never = getenv("V3DLATEDEPTH") != NULL;
    });
    const struct DepthStencil *zs = &pass->zs;
    const BOOL loadsWrong = zs->loadsDepth && ((pass->width | pass->height) % 2 != 0 || (pass->samples4 && zs->internal == V3D_INTERNAL_TYPE_DEPTH_16));
    return pass->early && !loadsWrong && !never;
}

/// Whether a pass gives each of its tiles something in memory, drawn or not: a clear, or what comes of a picture of four samples. The tiles of all others that no draw reaches stay as they are.
static BOOL givesAllTiles(const struct Pass *pass)
{
    const struct DepthStencil *zs = &pass->zs;
    BOOL all = (zs->storesDepth && !zs->loadsDepth) || (zs->storesStencil && !zs->loadsStencil) || zs->resolvesDepth || zs->resolvesStencil;
    for (uint32_t i = 0; i < pass->targets; i++) {
        const struct Colour *c = &pass->colours[i];
        all |= c->target != NULL && (((c->stores || c->storesCopy) && !c->loads) || c->resolves);
    }
    return all;
}

/// The pass with the frame that both halves of the GPU are told of. The binner takes 0.1 us for each tile of its frame, drawn or not (V3D 7.1.7), and the renderer's groups are the larger the more
/// tiles there are: so a pass that keeps the tiles without a draw has a frame that ends behind the last tile that its draws may reach. (It begins at 0, 0: no packet has another origin.)
/// Nothing else goes by the frame. Its end within the pass is a tile's end; at the pass's own end all is as with the whole of it. A picture has its own stride or height of blocks in the
/// packets that load and store it. Where one is upside down the height stays: what the GPU does then is known of whole passes only.
static struct Pass framed(const struct Pass *pass, BOOL all)
{
    static BOOL never;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        never = !BroadcomV3D71IsOn("V3DFRAME", "v3dframe=0"); // for tests, and to compare
    });
    struct Pass told = *pass;
    if (never || all) {
        return told;
    }
    BOOL flips = NO;
    for (uint32_t i = 0; i < pass->targets; i++) {
        flips |= pass->colours[i].target != NULL && pass->colours[i].flips;
    }
    // one tile at least: the GPU is not asked to draw a picture of none
    told.width = MIN(MAX((pass->right + pass->tileWidth - 1) / pass->tileWidth, 1u) * pass->tileWidth, pass->width);
    told.height = flips ? pass->height : MIN(MAX((pass->bottom + pass->tileHeight - 1) / pass->tileHeight, 1u) * pass->tileHeight, pass->height);
    return told;
}

enum { kStartBytes = 64 }; // more than startBinning() writes

/// The binner's window for what is drawn from here on. "Bottom" is the first line in memory, which is Metal's top
static void putClip(struct List *l, struct Clip clip)
{
    put_command(l, CLIP_WINDOW, .clip_window_left_pixel_coordinate = clip.left, .clip_window_bottom_pixel_coordinate = clip.top,
        .clip_window_width_in_pixels = clip.right - clip.left, .clip_window_height_in_pixels = clip.bottom - clip.top);
}

/// The start of the binner's list of a pass: what comes before anything is drawn
static void startBinning(struct List *l, const struct Pass *pass)
{
    put_command(l, NUMBER_OF_LAYERS, .number_of_layers = 1);
    put_command(l, TILE_BINNING_MODE_CFG, .width_in_pixels = pass->width, .height_in_pixels = pass->height,
        .log2_tile_width = tileSizeCode(pass->tileWidth), .log2_tile_height = tileSizeCode(pass->tileHeight),
        .tile_allocation_initial_block_size = kTileListsFirst >> 7, .tile_allocation_block_size = kTileListsMore >> 7);
    put_command(l, FLUSH_VCD_CACHE);
    put_command(l, OCCLUSION_QUERY_COUNTER);
    put_command(l, START_TILE_BINNING);
}

/// The colour attachments that the pass loads, a bit for each, and whose pixels in all of these groups of tiles are drawn over whatever they were. Such a group need not be loaded: at the
/// start of a tile the GPU's memory for it has what the tile before left there, or the clear colour if that one ended with CLEAR_RENDER_TARGETS (Mesa clears at the end of a tile
/// too, and only if it needs that: v3dvx_cmd_buffer.c, v3dx_rcl.c), and nothing of it is seen if each sample is written before one is read.
/// `width` and `height` are a group's, in pixels. Of a picture that is larger than the pass the GPU stores more than is drawn, up to the tile's edge: those pixels are not covered.
static uint32_t coveredIn(const struct Pass *pass, const struct Covers *covers, uint32_t width, uint32_t height, uint32_t left, uint32_t top, uint32_t right, uint32_t bottom)
{
    uint32_t covered = 0;
    const uint32_t endX = (pass->width + pass->tileWidth - 1) / pass->tileWidth * pass->tileWidth, endY = (pass->height + pass->tileHeight - 1) / pass->tileHeight * pass->tileHeight;
    for (uint32_t i = 0; covers != NULL && i < pass->targets; i++) {
        const struct Colour *c = &pass->colours[i];
        if (c->target != NULL && c->loads) {
            const struct BroadcomV3D71Box pixels = {(uint16_t)(left * width), (uint16_t)(top * height), (uint16_t)MIN(MIN(right * width, endX), c->picture.width),
                                                    (uint16_t)MIN(MIN(bottom * height, endY), c->picture.height), 0, false};
            covered |= BroadcomV3D71Covers(covers->boxes, covers->count, i, pixels) ? 1u << i : 0;
        }
    }
    return covered;
}

/// What is loaded into each tile before it is drawn, as Mesa's v3d_rcl_emit_loads(), but for the attachments `covered`
static void putLoads(struct List *l, const struct Pass *pass, uint32_t covered)
{
    const uint32_t decimate = pass->samples4 ? V3D_DECIMATE_MODE_ALL_SAMPLES : V3D_DECIMATE_MODE_SAMPLE_0;
    for (uint32_t i = 0; i < pass->targets; i++) {
        const struct Colour *c = &pass->colours[i];
        if (c->target != NULL && c->loads && (covered >> i & 1) == 0) {
            put_command(l, LOAD_TILE_BUFFER_GENERAL, .buffer_to_load = RENDER_TARGET_0 + i, PICTURE_FIELDS_TURNED(c->picture, c->flips),
                .input_image_format = c->target->stored, .r_b_swap = c->target->swaps, .decimate_mode = decimate);
        }
    }
    const struct DepthStencil *zs = &pass->zs;
    if (zs->depthFormat == V3D_OUTPUT_IMAGE_FORMAT_D24S8 && (zs->loadsDepth || zs->loadsStencil)) {
        put_command(l, LOAD_TILE_BUFFER_GENERAL, .buffer_to_load = zs->loadsDepth && zs->loadsStencil ? ZSTENCIL : zs->loadsDepth ? Z : STENCIL,
            PICTURE_FIELDS(zs->depth), .input_image_format = V3D_OUTPUT_IMAGE_FORMAT_D24S8, .decimate_mode = decimate);
    } else {
        if (zs->loadsDepth) {
            put_command(l, LOAD_TILE_BUFFER_GENERAL, .buffer_to_load = Z, PICTURE_FIELDS(zs->depth), .input_image_format = zs->depthFormat,
                .decimate_mode = decimate);
        }
        if (zs->loadsStencil) {
            put_command(l, LOAD_TILE_BUFFER_GENERAL, .buffer_to_load = STENCIL, PICTURE_FIELDS(zs->stencil),
                .input_image_format = V3D_OUTPUT_IMAGE_FORMAT_S8, .decimate_mode = decimate);
        }
    }
    put_command(l, END_OF_LOADS);
}

/// A pass in which nothing is drawn, and which clears pixels of 10 bits a channel: into `words` the same pass with each of these pixels as
/// one word. As four 16-bit floats, which they are for blending, they take twice the GPU's memory for a tile, so the tiles are half as large;
/// a screen of 3840 x 2160 takes 5.1 ms on a V3D 7.1, and 2.8 as words. NO: the pass is not like that, or does more than clear.
static BOOL clearsWords(const struct Pass *pass, struct Pass *words)
{
    const struct DepthStencil *zs = &pass->zs;
    if (pass->layers > 1 || pass->samples4 || zs->loadsDepth || zs->storesDepth || zs->loadsStencil || zs->storesStencil) {
        return NO;
    }
    uint32_t bytes = 0;
    BOOL any = NO;
    *words = *pass;
    for (uint32_t i = 0; i < pass->targets; i++) {
        struct Colour *c = &words->colours[i];
        if (c->target == NULL) {
            continue;
        }
        // (a picture larger than the pass: what is stored of it beyond the pass goes by the size of the tiles)
        if (c->loads || c->picture.width != pass->width || c->picture.height != pass->height) {
            return NO;
        }
        uint32_t word;
        if (c->target->stored == V3D_OUTPUT_IMAGE_FORMAT_RGB10_A2 && clearWord(c->target, c->clear, &word)) {
            c->target = &kWord;
            memset(c->clear, 0, sizeof(c->clear));
            c->clear[0] = word;
            any = YES;
        }
        bytes += 4 * c->target->words;
    }
    if (any) {
        tileSize(bytes, NO, &words->tileWidth, &words->tileHeight);
    }
    return any;
}

/// Whether each tile begins with what is loaded, all of it: then what the tile before left there is written over, and nothing has to be cleared
static BOOL loadsAll(const struct Pass *pass)
{
    const struct DepthStencil *zs = &pass->zs;
    BOOL all = (zs->depth.samples == 0 || zs->loadsDepth) && (zs->stencil.samples == 0 || zs->loadsStencil);
    for (uint32_t i = 0; i < pass->targets; i++) {
        all &= pass->colours[i].target == NULL || pass->colours[i].loads;
    }
    return all;
}

/// What is stored of each tile after it is drawn, as Mesa's v3d_rcl_emit_stores(); then the tile is cleared for the next, if that needs it
static void putStores(struct List *l, const struct Pass *pass)
{
    const uint32_t decimate = pass->samples4 ? V3D_DECIMATE_MODE_ALL_SAMPLES : V3D_DECIMATE_MODE_SAMPLE_0;
    BOOL any = NO;
    for (uint32_t i = 0; i < pass->targets; i++) {
        const struct Colour *c = &pass->colours[i];
        if (c->target == NULL) {
            continue;
        }
        if (c->stores) {
            put_command(l, STORE_TILE_BUFFER_GENERAL, .buffer_to_store = RENDER_TARGET_0 + i, PICTURE_FIELDS_TURNED(c->picture, c->flips),
                .output_image_format = c->target->stored, .r_b_swap = c->target->swaps, .decimate_mode = decimate);
            any = YES;
        }
        if (c->storesCopy) {
            put_command(l, STORE_TILE_BUFFER_GENERAL, .buffer_to_store = RENDER_TARGET_0 + i, .address = (uint32_t)c->copyAddress,
                .memory_format = c->copyFormat, .height_in_ub_or_stride = c->copyHeight, .output_image_format = c->target->stored,
                .r_b_swap = c->target->swaps, .decimate_mode = decimate);
            any = YES;
        }
        if (c->resolves) {
            put_command(l, STORE_TILE_BUFFER_GENERAL, .buffer_to_store = RENDER_TARGET_0 + i, PICTURE_FIELDS_TURNED(c->resolved, c->resolvedFlips),
                .output_image_format = c->target->stored, .r_b_swap = c->target->swaps, .decimate_mode = V3D_DECIMATE_MODE_4X);
            any = YES;
        }
    }
    const struct DepthStencil *zs = &pass->zs;
    if (zs->depthFormat == V3D_OUTPUT_IMAGE_FORMAT_D24S8 && (zs->storesDepth || zs->storesStencil)) {
        put_command(l, STORE_TILE_BUFFER_GENERAL, .buffer_to_store = zs->storesDepth && zs->storesStencil ? ZSTENCIL : zs->storesDepth ? Z : STENCIL,
            PICTURE_FIELDS(zs->depth), .output_image_format = V3D_OUTPUT_IMAGE_FORMAT_D24S8, .decimate_mode = decimate);
        any = YES;
    } else {
        if (zs->storesDepth) {
            put_command(l, STORE_TILE_BUFFER_GENERAL, .buffer_to_store = Z, PICTURE_FIELDS(zs->depth), .output_image_format = zs->depthFormat,
                .decimate_mode = decimate);
            any = YES;
        }
        if (zs->storesStencil) {
            put_command(l, STORE_TILE_BUFFER_GENERAL, .buffer_to_store = STENCIL, PICTURE_FIELDS(zs->stencil),
                .output_image_format = V3D_OUTPUT_IMAGE_FORMAT_S8, .decimate_mode = decimate);
            any = YES;
        }
    }
    if (zs->resolvesDepth) {
        put_command(l, STORE_TILE_BUFFER_GENERAL, .buffer_to_store = Z, PICTURE_FIELDS(zs->resolvedDepth), .output_image_format = zs->depthFormat,
            .decimate_mode = V3D_DECIMATE_MODE_SAMPLE_0);
        any = YES;
    }
    if (zs->resolvesStencil) {
        put_command(l, STORE_TILE_BUFFER_GENERAL, .buffer_to_store = STENCIL, PICTURE_FIELDS(zs->resolvedStencil),
            .output_image_format = V3D_OUTPUT_IMAGE_FORMAT_S8, .decimate_mode = V3D_DECIMATE_MODE_SAMPLE_0);
        any = YES;
    }
    if (!any) {
        put_command(l, STORE_TILE_BUFFER_GENERAL, .buffer_to_store = NONE);
    }
    if (!loadsAll(pass)) {
        // On V3D 7.1 this clears the depth and the stencil too (Mesa's GFXH-1461/GFXH-1689 note)
        put_command(l, CLEAR_RENDER_TARGETS);
    }
}

/// The groups' size in tiles. For a whole picture nearly square ones, as Mesa has them. A pass that may turn out to change little loads and stores
/// whole groups: for it the smallest that do, of those the squarest in pixels, and of those the widest. (1920 x 1080: 2 x 1 tiles, not 2 x 2.)
static void groupsOfTiles(uint32_t across, uint32_t down, uint32_t tileWidth, uint32_t tileHeight, BOOL little, uint32_t *width, uint32_t *height)
{
    uint32_t w = 1, h = 1;
#define FITS(W, H) ((across + (W) - 1) / (W) < kMostSupertiles && (down + (H) - 1) / (H) < kMostSupertiles                                          \
                    && ((across + (W) - 1) / (W)) * ((down + (H) - 1) / (H)) <= kMostSupertiles)
    while (!FITS(w, h)) {
        if (w < h) {
            w++;
        } else {
            h++;
        }
    }
    *width = w;
    *height = h;
    if (!little) {
        return;
    }
    uint64_t least = UINT64_MAX;
    for (uint32_t x = 1; x <= 4 * w; x++) {
        const uint32_t groups = (across + x - 1) / x;
        if (groups >= kMostSupertiles) {
            continue;
        }
        const uint32_t rows = MIN(kMostSupertiles / groups, kMostSupertiles - 1u), y = (down + rows - 1) / rows; // the lowest that will do with this width
        const uint64_t size = (uint64_t)(x * y) << 32 | (x * tileWidth + y * tileHeight);
        if (y <= 4 * h && (size < least || (size == least && x > *width))) {
            least = size;
            *width = x;
            *height = y;
        }
    }
#undef FITS
}

/// SUPERTILE_COORDINATES for a group: the packet's number, the column and the row, a byte each
static uint32_t putGroup(uint8_t *groups, uint32_t x, uint32_t y)
{
    _Static_assert(V3D71_SUPERTILE_COORDINATES_length == 3, "a group's packet");
    groups[0] = V3D71_SUPERTILE_COORDINATES_opcode;
    groups[1] = (uint8_t)x;
    groups[2] = (uint8_t)y;
    return V3D71_SUPERTILE_COORDINATES_length;
}

/// The groups of tiles of a pass of which some need not be loaded, each named by the plug-in: the kext, which leaves out those without a draw, can do that for one rectangle and one
/// list of what a tile does only
struct Named {
    uint8_t groupWidth, groupHeight;
    BOOL keeps;               // the groups that are not named are as they were
    uint32_t spares;          // the colour attachments that the covered groups do not load
    uint32_t covered, others; // bytes in `at`: those first, then the ones that load
    uint8_t at[kMostSupertiles * V3D71_SUPERTILE_COORDINATES_length];
};

/// NO: there is nothing to win. `spares`: attachments that no group of the region loads, whatever is done here
static BOOL nameGroups(const struct Pass *pass, const struct Covers *covers, uint32_t spares, BOOL all, uint32_t groupX, uint32_t groupY, uint32_t firstX, uint32_t firstY,
                       uint32_t endX, uint32_t endY, struct Named *named)
{
    uint8_t covered[kMostSupertiles];
    uint32_t count = 0, most = 0;
    if (covers == NULL) {
        return NO;
    }
    for (uint32_t y = firstY; y < endY; y++) {
        for (uint32_t x = firstX; x < endX; x++) {
            covered[count++] = (uint8_t)(coveredIn(pass, covers, groupX, groupY, x, y, x + 1, y + 1) & ~spares);
        }
    }
    // Two lists are enough for what there is: of the groups that are covered for the same attachments those that spare the most loads
    named->spares = 0;
    for (uint32_t i = 0; i < count; i++) {
        uint32_t loads = 0;
        for (uint32_t k = 0; k < count && covered[i] != 0; k++) {
            loads += (covered[k] & covered[i]) == covered[i] ? (uint32_t)__builtin_popcount(covered[i]) : 0;
        }
        if (loads > most) {
            most = loads;
            named->spares = covered[i];
        }
    }
    if (most == 0) {
        return NO;
    }
    named->covered = named->others = 0;
    uint32_t doubts = 0;
    for (uint32_t k = 0; k < 2; k++) {
        for (uint32_t i = 0; i < count; i++) {
            const uint32_t x = firstX + i % (endX - firstX), y = firstY + i / (endX - firstX);
            const BOOL spared = (covered[i] & named->spares) == named->spares;
            if (spared != (k == 0)) {
                continue;
            }
            if (spared) {
                named->covered += putGroup(named->at + named->covered, x, y);
                continue;
            }
            // a group that no draw reaches is not touched; whether one that a draw may reach has something in it only the kext could see, and it is drawn
            BOOL drawn = NO, reached = !covers->all;
            for (uint32_t b = 0; b < covers->count; b++) {
                const struct BroadcomV3D71Box *box = &covers->boxes[b];
                const BOOL in = box->left < (x + 1) * groupX && box->right > x * groupX && box->top < (y + 1) * groupY && box->bottom > y * groupY && box->left < box->right && box->top < box->bottom;
                reached |= in;
                drawn |= in && (box->covers != 0 || box->drawn);
            }
            if (all || reached) {
                doubts += !all && !drawn;
                named->others += putGroup(named->at + named->covered + named->others, x, y);
            }
        }
    }
    return 2 * doubts <= most; // an empty one is loaded and stored for nothing
}

/// Whether the tiles of a pass are halved: none of what it draws into is loaded in any of its tiles (a load waits for the store before it, so nothing would be won), there is something to store, and nothing
/// that goes by a tile's size elsewhere: no depths, no samples, no memory of functions, no copy for sampling stored beside, not some areas alone. And the binner's memory is enough for twice as many
static BOOL mayHalve(const struct Pass *pass, const struct Covers *covers, const struct BroadcomV3D71Cells *only, const struct BroadcomV3D71Draw *draw, uint32_t stateBytes, uint32_t listsBytes)
{
    const int how = inHalves();
    if (how == 0 || only != NULL || draw->binStart == draw->binEnd || pass->samples4 || pass->samples2 || pass->dataBytes != 0 || pass->layers > 1 || pass->zs.depth.address != 0 || pass->zs.stencil.address != 0
        || pass->tileWidth * pass->tileHeight <= 256) {
        return NO;
    }
    BOOL stores = NO;
    for (uint32_t i = 0; i < pass->targets; i++) {
        const struct Colour *const c = &pass->colours[i];
        if (c->target == NULL) {
            continue;
        }
        const struct BroadcomV3D71Box all = {0, 0, (uint16_t)MIN(pass->width, c->picture.width), (uint16_t)MIN(pass->height, c->picture.height), 0, false};
        if ((c->storesCopy && how < 2) || (c->loads && how < 2 && (covers == NULL || !BroadcomV3D71Covers(covers->boxes, covers->count, i, all)))) {
            return NO;
        }
        stores |= c->stores;
    }
    const uint32_t tiles = 2 * ((pass->width + pass->tileWidth - 1) / pass->tileWidth) * ((pass->height + pass->tileHeight - 1) / pass->tileHeight);
    return stores && stateBytes >= tiles * kTileStateBytes && listsBytes >= tiles * kTileListsFirst + 8192;
}

/// Writes the lists of a pass: the renderer's, and the binner's if `draw` has none yet, which is then that of a pass in which
/// nothing is drawn. `head` is where a list that there is begins: its start is written anew, for the frame of `told`. (NULL: it is not known where, and the frame is the whole pass.)
/// `state` and `lists` are the GPU's addresses of the binner's memory. `covers` may be NULL. `only`, unless it is NULL: the groups that touch these cells are drawn, and no others.
/// YES: the groups of tiles are those of `named`, not those that the kext leaves.
static BOOL writeLists(struct List *l, const struct Pass *whole, uint8_t *head, struct Pass *told, const struct Covers *covers, const struct BroadcomV3D71Cells *only, uint32_t state, uint32_t lists, uint32_t listsBytes, struct BroadcomV3D71Draw *draw,
                       struct Named *named, struct TileRows *rows)
{
    // Tiles that no draw can reach are left as they are in memory, unless the pass gives them something else. A copy for sampling has the pixels outside too: the job has it made current
    // before it runs.
    struct Pass halved = *whole;
    if (mayHalve(whole, covers, only, draw, lists - state, listsBytes)) {
        halved.halves = YES;
        *(halved.tileWidth == halved.tileHeight ? &halved.tileHeight : &halved.tileWidth) /= 2; // (64 x 64, 64 x 32, 32 x 32 and so on, as tileSize() has them)
        whole = &halved;
    }
    const BOOL all = only == NULL && givesAllTiles(whole);
    *told = framed(whole, all || (draw->binStart != draw->binEnd && head == NULL));
    const struct Pass *pass = told;
    const uint32_t width = pass->width, height = pass->height, tileWidth = pass->tileWidth, tileHeight = pass->tileHeight;
    const uint32_t across = (width + tileWidth - 1) / tileWidth, down = (height + tileHeight - 1) / tileHeight;

    // The binner's list. If nothing is drawn, every tile's list is empty; the renderer still goes by those lists.
    if (draw->binStart == draw->binEnd) {
        draw->binStart = here(l, 32);
        startBinning(l, pass);
        put_command(l, FLUSH);
        draw->binEnd = here(l, 1);
    } else if (head != NULL) {
        struct List start = {.bytes = head, .limit = kStartBytes}; // its packets are there already, as many bytes
        startBinning(&start, pass);
    }

    // tiles in groups, of which there are no more than the GPU counts
    uint32_t groupWidth, groupHeight;
    groupsOfTiles(across, down, tileWidth, tileHeight, !all, &groupWidth, &groupHeight);
    const uint32_t groupsAcross = (across + groupWidth - 1) / groupWidth, groupsDown = (down + groupHeight - 1) / groupHeight;
    const uint32_t groupX = groupWidth * tileWidth, groupY = groupHeight * tileHeight;
    const uint32_t firstX = all ? 0 : pass->left / groupX, firstY = all ? 0 : pass->top / groupY;
    // one at least: the GPU is not asked to draw a picture of no tiles
    const uint32_t endX = all ? groupsAcross : MAX(MIN((pass->right + groupX - 1) / groupX, groupsAcross), firstX + 1);
    const uint32_t endY = all ? groupsDown : MAX(MIN((pass->bottom + groupY - 1) / groupY, groupsDown), firstY + 1);

    const uint32_t spares = coveredIn(pass, covers, groupX, groupY, firstX, firstY, endX, endY);
    const BOOL twoLists = only == NULL && nameGroups(pass, covers, spares, all, groupX, groupY, firstX, firstY, endX, endY, named);
    // The draws cover every pixel that is loaded of a colour: no tile is empty, and the kext need not look for such ones (0.1 to 0.2 ms of a screen, by estimate). The groups are named here then, or
    // nobody would know which were drawn, and the whole picture would count as changed
    const BOOL full = !twoLists && only == NULL && !all && spares != 0 && draw->binStart != draw->binEnd;
    if (only != NULL) {
        named->groupWidth = (uint8_t)groupWidth;
        named->groupHeight = (uint8_t)groupHeight;
        named->keeps = YES;
        named->spares = named->covered = named->others = 0;
        for (uint32_t y = firstY; y < endY; y++) {
            for (uint32_t x = firstX; x < endX; x++) {
                named->others += BroadcomV3D71InCells(only, x * groupX, y * groupY, MIN((x + 1) * groupX, width), MIN((y + 1) * groupY, height)) ? putGroup(named->at + named->others, x, y) : 0;
            }
        }
    }

    // What is done for each tile: the renderer's list has only pointers to it. The second one is for the tiles that are covered
    uint32_t tile[2], tileEnd[2];
    for (int k = 0; k <= twoLists; k++) {
        tile[k] = here(l, 32);
        put_command(l, TILE_COORDINATES_IMPLICIT);
        putLoads(l, pass, k == 0 ? spares : spares | named->spares);
        put_command(l, PRIM_LIST_FORMAT, .primitive_type = LIST_TRIANGLES);
        put_command(l, SET_INSTANCEID, .instance_id = 0);
        put_command(l, BRANCH_TO_IMPLICIT_TILE_LIST);
        putStores(l, pass);
        put_command(l, END_OF_TILE_MARKER);
        put_command(l, RETURN_FROM_SUB_LIST);
        tileEnd[k] = here(l, 1);
    }

    // The renderer's list: the common part first, the depth's and stencil's clear values last (v3dX(emit_rcl))
    draw->renderStart = here(l, 32);
    put_command(l, TILE_RENDERING_MODE_CFG_COMMON, .image_width_pixels = width, .image_height_pixels = height, .number_of_render_targets = pass->targets,
        .early_z_disable = !testsEarly(whole), .double_buffer_in_non_ms_mode = pass->halves,
        .early_z_test_and_update_direction = pass->way == kFarther ? EARLY_Z_DIRECTION_GT_GE : EARLY_Z_DIRECTION_LT_LE,
        .internal_depth_type = pass->zs.internal, .multisample_mode_4x = pass->samples4,
        .log2_tile_width = tileSizeCode(tileWidth), .log2_tile_height = tileSizeCode(tileHeight));
    uint32_t base = 0; // where a render target starts in the GPU's memory for a tile, in 128 bits
    for (uint32_t i = 0; i < pass->targets; i++) {
        const struct Colour *c = &pass->colours[i];
        if (c->target == NULL) {
            put_command(l, TILE_RENDERING_MODE_CFG_RENDER_TARGET_PART1, .render_target_number = i, .stride = 1); // a stride of 1: unused
            continue;
        }
        const uint32_t stride = tileWidth * c->target->words / 2; // in 128 bits, for two lines
        put_command(l, TILE_RENDERING_MODE_CFG_RENDER_TARGET_PART1, .clear_color_low_bits = c->clear[0], .internal_bpp = c->target->words >> 1,
            .internal_type_and_clamping = clampFor(c->target), .stride = stride, .base_address = base, .render_target_number = i);
        base += tileHeight * stride / 8;
        if (c->target->words >= 2) {
            put_command(l, TILE_RENDERING_MODE_CFG_RENDER_TARGET_PART2, .clear_color_mid_bits = c->clear[1] | (uint64_t)(c->clear[2] & 0xff) << 32,
                .render_target_number = i);
        }
        if (c->target->words >= 4) {
            put_command(l, TILE_RENDERING_MODE_CFG_RENDER_TARGET_PART3, .clear_color_top_bits = c->clear[2] >> 8 | (uint64_t)c->clear[3] << 24,
                .render_target_number = i);
        }
    }
    put_command(l, TILE_RENDERING_MODE_CFG_ZS_CLEAR_VALUES, .z_clear_value = pass->zs.clearDepth, .stencil_clear_value = pass->zs.clearStencil);
    put_command(l, TILE_LIST_INITIAL_BLOCK_SIZE, .use_auto_chained_tile_lists = true, .size_of_first_block_in_chained_tile_lists = kTileListsFirst >> 7);
    put_command(l, MULTICORE_RENDERING_TILE_LIST_SET_BASE, .address = lists);
    put_command(l, MULTICORE_RENDERING_SUPERTILE_CFG, .number_of_bin_tile_lists = 1, .total_frame_width_in_tiles = across,
        .total_frame_height_in_tiles = down, .supertile_width_in_tiles = groupWidth, .supertile_height_in_tiles = groupHeight,
        .total_frame_width_in_supertiles = groupsAcross, .total_frame_height_in_supertiles = groupsDown);
    // The GPU's fault GFXH-1742: before the first tile, two tiles that store nothing, the first of which clears.
    for (int i = 0; i < 2; i++) {
        put_command(l, TILE_COORDINATES);
        put_command(l, END_OF_LOADS);
        put_command(l, STORE_TILE_BUFFER_GENERAL, .buffer_to_store = NONE);
        if (i == 0) {
            put_command(l, CLEAR_RENDER_TARGETS);
        }
        put_command(l, END_OF_TILE_MARKER);
    }
    put_command(l, FLUSH_VCD_CACHE);
    if (twoLists) {
        named->groupWidth = (uint8_t)groupWidth;
        named->groupHeight = (uint8_t)groupHeight;
        named->keeps = !all;
        put_command(l, START_ADDRESS_OF_GENERIC_TILE_LIST, .start = tile[1], .end = tileEnd[1]);
        place(l, named->at, named->covered);
    }
    put_command(l, START_ADDRESS_OF_GENERIC_TILE_LIST, .start = tile[0], .end = tileEnd[0]);
    if (!twoLists && !full && only == NULL && !all && draw->binStart != draw->binEnd && across * down <= kMostTilesOfKext) {
        // and of those that are left only the ones in which something was drawn, which the kext knows when they are sorted. (If it can:
        // -drawPass.) A caret that blinks is two tiles of 510.
        draw->tilesAcross = (uint16_t)across;
        draw->tilesDown = (uint16_t)down;
        draw->tileListBytes = kTileListsFirst;
        draw->groupWidth = (uint8_t)groupWidth;
        draw->groupHeight = (uint8_t)groupHeight;
        draw->left = (uint8_t)firstX;
        draw->top = (uint8_t)firstY;
        draw->right = (uint8_t)endX;
        draw->bottom = (uint8_t)endY;
        draw->coordinates = here(l, 1);
    }
    uint8_t groups[sizeof(named->at)];
    uint32_t bytes = 0;
    for (uint32_t y = firstY; y < endY && !twoLists && only == NULL; y++) {
        for (uint32_t x = firstX; x < endX; x++) {
            bytes += putGroup(groups + bytes, x, y);
        }
    }
    if (full) {
        named->groupWidth = (uint8_t)groupWidth;
        named->groupHeight = (uint8_t)groupHeight;
        named->keeps = YES;
        named->spares = spares;
        named->covered = bytes;
        named->others = 0;
        memcpy(named->at, groups, bytes);
    }
    place(l, twoLists || only != NULL ? named->at + named->covered : groups, twoLists || only != NULL ? named->others : bytes); // all at once
    const uint8_t *const placed = twoLists || only != NULL ? named->at : groups;
    *rows = (struct TileRows){UINT32_MAX, 0};
    for (uint32_t i = 0; i < (twoLists || only != NULL ? named->covered + named->others : bytes); i += V3D71_SUPERTILE_COORDINATES_length) {
        const uint32_t y = placed[i + 2];
        rows->first = MIN(rows->first, y * groupY);
        rows->end = MAX(rows->end, (y + 1) * groupY); // the tiles' end, which may be behind the pass's: a picture that is larger than the pass is stored up to there
    }
    put_command(l, END_OF_RENDERING);
    draw->renderEnd = here(l, 1);
    if (l->limit - l->used < kReadAhead) {
        l->full = YES;
    }
    draw->tileState = state;
    draw->tileLists = lists;
    draw->tileListsBytes = listsBytes;
    return twoLists || full || only != NULL;
}

void BroadcomV3D71StartBinning(struct List *list, const struct Pass *pass)
{
    startBinning(list, pass);
}

uint32_t BroadcomV3D71StartBytes(void)
{
    return V3D71_NUMBER_OF_LAYERS_length + V3D71_TILE_BINNING_MODE_CFG_length + V3D71_FLUSH_VCD_CACHE_length + V3D71_OCCLUSION_QUERY_COUNTER_length + V3D71_START_TILE_BINNING_length;
}

BroadcomV3D71Memory *BroadcomV3D71CopyNow(BroadcomV3D71Texture *texture, struct Colour *c)
{
    BroadcomV3D71Memory *copy = [texture copyPicture:&c->copyAddress format:&c->copyFormat height:&c->copyHeight bytes:&c->copyBytes atLevel:0 slice:0 depthPlane:0];
    c->storesCopy = copy != nil;
    return copy;
}

void BroadcomV3D71TileSize(uint32_t colourBytes, BOOL samples4, uint32_t *width, uint32_t *height)
{
    tileSize(colourBytes, samples4, width, height);
}

void BroadcomV3D71BinnerBytes(uint32_t tiles, uint32_t *state, uint32_t *lists)
{
    binnerBytes(tiles, state, lists);
}

double BroadcomV3D71CellsInGroups(const struct BroadcomV3D71Cells *cells, uint32_t across, uint32_t down, uint32_t tileWidth, uint32_t tileHeight)
{
    uint32_t width, height, tiles = 0;
    groupsOfTiles(across, down, tileWidth, tileHeight, YES, &width, &height);
    for (uint32_t y = 0; y < down; y += height) {
        for (uint32_t x = 0; x < across; x += width) {
            const uint32_t right = MIN(x + width, across), bottom = MIN(y + height, down);
            tiles += BroadcomV3D71InCells(cells, x * tileWidth, y * tileHeight, right * tileWidth, bottom * tileHeight) ? (right - x) * (bottom - y) : 0;
        }
    }
    return (double)tiles * tileWidth * tileHeight / (kBroadcomV3D71Cell * kBroadcomV3D71Cell);
}

void BroadcomV3D71PutClip(uint8_t *at, struct Clip clip)
{
    struct List l = {.bytes = at, .limit = V3D71_CLIP_WINDOW_length};
    putClip(&l, clip);
}

#pragma mark A job

/// The same part, but of these lines alone
static struct BroadcomV3D71Part linesOf(struct BroadcomV3D71Part part, NSUInteger first, NSUInteger count)
{
    if (part.blockRows != 0) {
        part.y += first;
    } else {
        part.bytes += part.rowBytes * first;
    }
    part.height = count;
    return part;
}

/// NO: there was no memory
static BOOL resolveByHand(const struct ByHand *hand)
{
    enum { kLines = 32 };
    const NSUInteger width = hand->samples.width / 2, height = hand->samples.height / 2, bytes = hand->samples.pixelBytes;
    uint8_t *room = malloc(width * kLines * (4 * bytes + bytes + 4 + 1));
    if (room == NULL) {
        return NO;
    }
    // lines of samples, 2 x 2 of them for a pixel, and lines of pixels
    struct BroadcomV3D71Part four = {.bytes = room, .pixelBytes = bytes, .rowBytes = 2 * width * bytes, .width = 2 * width, .depth = 1};
    struct BroadcomV3D71Part one = {.bytes = room + 4 * bytes * width * kLines, .pixelBytes = bytes, .rowBytes = width * bytes, .width = width, .depth = 1};
    struct BroadcomV3D71Part fours = {.bytes = one.bytes + bytes * width * kLines, .pixelBytes = 1, .rowBytes = 2 * width, .width = 2 * width, .depth = 1};
    struct BroadcomV3D71Part ones = {.bytes = fours.bytes + 4 * width * kLines, .pixelBytes = 1, .rowBytes = width, .width = width, .depth = 1};
    for (NSUInteger y = 0; y < height; y += kLines) {
        const NSUInteger lines = MIN(height - y, (NSUInteger)kLines);
        four.height = fours.height = 2 * lines;
        one.height = ones.height = lines;
        const struct BroadcomV3D71Part from = linesOf(hand->samples, 2 * y, 2 * lines);
        BroadcomV3D71CopyPart(&four, &from);
        if (hand->stencils.bytes != NULL) {
            const struct BroadcomV3D71Part stencils = linesOf(hand->stencilSamples, 2 * y, 2 * lines);
            BroadcomV3D71CopyPart(&fours, &stencils);
        }
        // samples 0 and 1 of the pixels in one line, 2 and 3 in the next
#define EACH(type, sum, mixed)                                                                                                          \
    for (NSUInteger line = 0; line < lines; line++) {                                                                                   \
        const type *a = (const type *)(const void *)(four.bytes + four.rowBytes * 2 * line);                                            \
        const type *b = (const type *)(const void *)((const uint8_t *)a + four.rowBytes);                                               \
        type *to = (type *)(void *)(one.bytes + one.rowBytes * line);                                                                   \
        const NSUInteger channels = bytes / sizeof(type);                                                                               \
        for (NSUInteger i = 0; i < width * channels; i++) {                                                                             \
            const NSUInteger at = i / channels * 2 * channels + i % channels;                                                           \
            const sum all = (sum)a[at] + a[at + channels] + b[at] + b[at + channels];                                                   \
            to[i] = (type)(mixed);                                                                                                      \
        }                                                                                                                               \
    }
        switch (hand->how) {
        case kMixesFloats: EACH(float, float, all * 0.25f); break;
        case kMixesUnsigned16: EACH(uint16_t, uint32_t, (all + 2) >> 2); break;
        case kMixesSigned16: EACH(int16_t, int32_t, (all + 2) >> 2); break;
        case kMixesSigned8: EACH(int8_t, int32_t, (all + 2) >> 2); break;
        case kMixesExtended:
            for (NSUInteger line = 0; line < lines; line++) {
                BroadcomV3D71MixExtended(hand->format, one.bytes + one.rowBytes * line, four.bytes + four.rowBytes * 2 * line, four.bytes + four.rowBytes * (2 * line + 1), width);
            }
            break;
        case kMixesCurved:
            for (NSUInteger line = 0; line < lines; line++) {
                BroadcomV3D71MixCurved(one.bytes + one.rowBytes * line, four.bytes + four.rowBytes * 2 * line, four.bytes + four.rowBytes * (2 * line + 1), width, bytes);
            }
            break;
        case kMixesShared:
            for (NSUInteger k = 0; k < width * lines; k++) {
                const NSUInteger at = k / width * 4 * width + k % width * 2, places[4] = {at, at + 1, at + 2 * width, at + 2 * width + 1};
                float mean[3] = {0, 0, 0};
                for (int s = 0; s < 4; s++) {
                    const uint32_t word = ((const uint32_t *)(const void *)four.bytes)[places[s]];
                    const float step = ldexpf(0.25f, (int)(word >> 27) - 24);
                    for (int c = 0; c < 3; c++) {
                        mean[c] += step * (float)(word >> (9 * c) & 511);
                    }
                }
                // through halves and then half a step up, as an Apple M4 has them (but for one in some hundreds of very unlike samples)
                const double halves[3] = {BroadcomV3D71HalfOfMean(mean[0]), BroadcomV3D71HalfOfMean(mean[1]), BroadcomV3D71HalfOfMean(mean[2])};
                ((uint32_t *)(void *)one.bytes)[k] = BroadcomV3D71SharedExponent(halves, YES);
            }
            break;
        case kNearest: case kFarthest:
            for (NSUInteger k = 0; k < width * lines; k++) {
                const NSUInteger at = k / width * 4 * width + k % width * 2, places[4] = {at, at + 1, at + 2 * width, at + 2 * width + 1};
                // of depths that are the same the last sample's stencil, as on an Apple M4
                NSUInteger best = places[0];
                float depth = 0;
                for (int s = 0; s < 4; s++) {
                    const float z = bytes == 2 ? ((const uint16_t *)(const void *)four.bytes)[places[s]] : ((const float *)(const void *)four.bytes)[places[s]];
                    if (s == 0 || (hand->how == kNearest ? z <= depth : z >= depth)) {
                        depth = z;
                        best = places[s];
                    }
                }
                memcpy(one.bytes + k * bytes, four.bytes + best * bytes, bytes);
                ones.bytes[k] = fours.bytes[best];
            }
            break;
        case kMixesNothing: break;
        }
#undef EACH
        if (hand->pixels.bytes != NULL) {
            const struct BroadcomV3D71Part to = linesOf(hand->pixels, y, lines);
            BroadcomV3D71CopyPart(&to, &one);
        }
        if (hand->stencils.bytes != NULL) {
            const struct BroadcomV3D71Part to = linesOf(hand->stencils, y, lines);
            BroadcomV3D71CopyPart(&to, &ones);
        }
    }
    free(room);
    return YES;
}

/// The passes that needed much memory for their tiles' lists, so that the next picture of the same kind has it from the start: the size of
/// what is drawn into and about as long a list of commands
static struct {
    uint32_t width, height, commands, bytes;
} gLongLists[8];
static os_unfair_lock gLongListsLock = OS_UNFAIR_LOCK_INIT;

static uint32_t longLists(const struct Pass *pass, uint32_t commands, uint32_t bytes)
{
    static uint32_t next;
    uint32_t found = 0;
    os_unfair_lock_lock(&gLongListsLock);
    for (uint32_t i = 0; i < 8 && found == 0; i++) {
        const uint32_t about = gLongLists[i].commands;
        if (about != 0 && gLongLists[i].width == pass->width && gLongLists[i].height == pass->height && commands >= about - about / 8
            && commands <= about + about / 8) {
            found = gLongLists[i].bytes = MAX(gLongLists[i].bytes, bytes);
        }
    }
    if (found == 0 && bytes != 0) {
        gLongLists[next].width = pass->width;
        gLongLists[next].height = pass->height;
        gLongLists[next].commands = commands;
        gLongLists[next].bytes = found = bytes;
        next = (next + 1) % 8;
    }
    os_unfair_lock_unlock(&gLongListsLock);
    return found;
}

uint32_t BroadcomV3D71LongLists(const struct Pass *pass, uint32_t listBytes)
{
    return longLists(pass, listBytes, 0);
}

static NSError *failure(MTLCommandBufferError code, NSString *text)
{
    return [NSError errorWithDomain:MTLCommandBufferErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: text}];
}

/// Where the GPU counts samples for an encoder. V3D has places for 16 counters of 32 bits in the first 64 bytes of each 1,024, and what is told
/// it of the bytes beyond is lost. Metal's results are 64 bits each, anywhere in the program's buffer: they are written there from here when the job
/// is done. Here too each has 64 bits, as tools read them: 8 in each 1,024 bytes.
@implementation BroadcomV3D71Counters {
    BroadcomV3D71Device *_device;
    NSMutableDictionary<NSNumber *, NSNumber *> *_places; // by the offset in the program's buffer
    NSMutableArray<BroadcomV3D71Memory *> *_memory;       // of kCountersBytes each
}

enum { kCountersBytes = 1 << 14, kCountersApart = 1024, kCountersTogether = 8 };

- (instancetype)initWithDevice:(BroadcomV3D71Device *)device
{
    self = [super init];
    _device = device;
    _places = [NSMutableDictionary dictionary];
    _memory = [NSMutableArray array];
    return self;
}

/// The place's memory, and where in it it is. Memory for jobs begins at a page.
- (BroadcomV3D71Memory *)memoryOf:(NSUInteger)place at:(NSUInteger *)at
{
    const NSUInteger each = kCountersBytes / kCountersApart * kCountersTogether, within = place % each;
    *at = within / kCountersTogether * kCountersApart + within % kCountersTogether * 8;
    return place / each < _memory.count ? _memory[place / each] : nil;
}

- (uint32_t)addressFor:(NSUInteger)offset
{
    NSNumber *place = _places[@(offset)] ?: @(_places.count);
    NSUInteger at;
    BroadcomV3D71Memory *memory = [self memoryOf:place.unsignedIntegerValue at:&at];
    if (memory == nil) {
        memory = [BroadcomV3D71Memory memoryForJobWithLength:kCountersBytes device:_device];
        if (memory == nil) {
            return 0;
        }
        [_memory addObject:memory];
    }
    _places[@(offset)] = place;
    return (uint32_t)memory.gpuAddress + (uint32_t)at;
}

- (uint64_t *)countFor:(NSUInteger)offset
{
    NSNumber *place = _places[@(offset)];
    if (place == nil) {
        return NULL;
    }
    NSUInteger at;
    BroadcomV3D71Memory *memory = [self memoryOf:place.unsignedIntegerValue at:&at];
    return (uint64_t *)((uint8_t *)memory.contents + at);
}
@end

@implementation BroadcomV3D71Jump

/// Metal's comparisons, of numbers without a sign, as an Apple M4 has them; what is none of these is taken for "equal" there
- (BOOL)holds:(uint32_t)number
{
    switch (comparison) {
    case 1: return number != reference;
    case 2: return number > reference;
    case 3: return number >= reference;
    case 4: return number < reference;
    case 5: return number <= reference;
    default: return number == reference;
    }
}

- (NSUInteger)after:(NSUInteger)next error:(NSError **)error
{
    if (buffer == nil) {
        return target;
    }
    uint32_t number;
    if (offset > buffer.length || buffer.length - offset < sizeof(number)) {
        *error = failure(MTLCommandBufferErrorInvalidResource, @"The buffer of a condition is too short.");
        return next;
    }
    [buffer.memory syncWritten:YES]; // what the jobs before wrote
    memcpy(&number, buffer.bytes + offset, sizeof(number));
    return [self holds:number] != whenNot ? target : next;
}

@end

#pragma mark Draws that nobody sees

_Atomic BOOL BroadcomV3D71HidesNothing;

/// 0: all draws are drawn. 1. 2: also through windows where that costs more
static int hides(void)
{
    static int how;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        how = !BroadcomV3D71IsOn("V3DHIDDEN", "v3dhidden=0") ? 0 : getenv("V3DHIDDEN") != NULL ? MAX(atoi(getenv("V3DHIDDEN")), 1) : 1;
    });
    return atomic_load_explicit(&BroadcomV3D71HidesNothing, memory_order_relaxed) ? 0 : how;
}

enum { kMostAround = 32 }; // draws of a job that go through windows: their commands have room behind the renderer's list

/// What is done with the commands of such a draw, and what they were
struct Hid {
    struct Put put;
    uint32_t windows;               // 0: it is left out
    struct Clip at[kBroadcomV3D71MostWindows], window; // the second is the one that the list has told, for the draws after it
    BOOL taken, keepsNames;
    uint8_t vertices[V3D71_BASE_VERTEX_BASE_INSTANCE_length], primitives[V3D71_INDEXED_INSTANCED_PRIM_LIST_length], names[kNamesBytes];
};
_Static_assert(V3D71_VERTEX_ARRAY_INSTANCED_PRIMS_length <= V3D71_INDEXED_INSTANCED_PRIM_LIST_length && V3D71_VERTEX_ARRAY_PRIMS_length >= V3D71_BRANCH_length && V3D71_INDEXED_PRIM_LIST_length >= V3D71_BRANCH_length,
               "each draw's command has room in struct Hid, and for a branch");

static struct {
    _Atomic uint64_t leftOut, cut, pixels, copies, bytes;
} gHidden;

/// V3DUNSEENCOPIES=1, for tests: the copies for sampling of what only hidden draws sample are made too
static BOOL makesUnseen(void)
{
    static BOOL makes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *said = getenv("V3DUNSEENCOPIES");
        makes = said != NULL && atoi(said) != 0;
    });
    return makes;
}

void BroadcomV3D71UnseenCopies(uint64_t counts[2])
{
    counts[0] = atomic_load(&gHidden.copies);
    counts[1] = atomic_load(&gHidden.bytes);
}

void BroadcomV3D71HiddenCounts(uint64_t counts[3])
{
    counts[0] = atomic_load(&gHidden.leftOut);
    counts[1] = atomic_load(&gHidden.cut);
    counts[2] = atomic_load(&gHidden.pixels);
}

NSString *BroadcomV3D71HiddenText(void)
{
    static uint64_t last[5]; // (one thread at a time says what v3dperf has to say)
    uint64_t now[5];
    BroadcomV3D71HiddenCounts(now);
    BroadcomV3D71UnseenCopies(now + 3);
    const uint64_t leftOut = now[0] - last[0], cut = now[1] - last[1], pixels = now[2] - last[2], copies = now[3] - last[3], bytes = now[4] - last[4];
    memcpy(last, now, sizeof(last));
    return leftOut + cut + copies == 0 ? nil
        : [NSString stringWithFormat:@"v3dperf: %llu draws were left out as later ones cover them, and %llu drawn around what covers them: %.0f areas of 64 x 64 less to colour; %llu textures that no other draw samples"
                                     @" were not copied for sampling, %.1f MB", leftOut, cut, (double)pixels / 4096, copies, (double)bytes / 1e6];
}

/// For v3dperf: what looking for covered tiles beforehand takes of the processor's time
static void noteLooks(BroadcomV3D71Device *device, uint32_t vertices, BOOL covers, uint64_t nanoseconds)
{
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    static uint64_t passes, all, found, took, said;
    os_unfair_lock_lock(&lock);
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    said = said ?: now;
    passes++;
    all += vertices;
    found += covers;
    took += nanoseconds;
    NSString *line = nil;
    if (now - said > 5000000000ull || getenv("V3DLOOKS") != NULL) { // (V3DLOOKS=1: after every pass, for tools)
        line = [NSString stringWithFormat:@"v3dperf: looked beforehand for what %llu passes cover, in %.1f s: %llu vertices followed, %.2f ms in all; %llu of the passes cover some", passes,
                                          (now - said) / 1e9, all, took / 1e6, found];
        passes = all = found = took = 0;
        said = now;
    }
    os_unfair_lock_unlock(&lock);
    if (line != nil) {
        [device note:line];
    }
}

@implementation BroadcomV3D71Job

+ (instancetype)jobWithBlock:(NSError * (^)(void))block
{
    BroadcomV3D71Job *job = [self new];
    job->_block = [block copy];
    job->_preparedFromMemory = YES;
    return job;
}

- (BOOL)preparedFromMemory
{
    return _preparedFromMemory || _encoder != nil || _baseWords != nil; // (the encoder is here for draws that are made late, and for nothing else)
}

/// Nil if there is no memory for it. `binStart` to `binEnd` is the binner's list if the pass wrote one, in memory among `kept`;
/// equal: nothing was drawn.
- (instancetype)initWithDevice:(BroadcomV3D71Device *)device pass:(const struct Pass *)pass keeping:(NSArray *)kept
                      binStart:(uint32_t)binStart binEnd:(uint32_t)binEnd head:(uint8_t *)head
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _device = device;
    _kept = kept;
    _pass = *pass;
    _head = binStart != binEnd ? head : NULL;
    _draw.binStart = binStart;
    _draw.binEnd = binEnd;
    uint32_t state = 0, lists = 0;
    binnerBytes((pass->width + pass->tileWidth - 1) / pass->tileWidth * ((pass->height + pass->tileHeight - 1) / pass->tileHeight), &state, &lists);
    lists += binStart != binEnd ? kTileListsDrawn : 0;
    if (binStart != binEnd) {
        _listBytes = binEnd - binStart;
        lists = MAX(lists, longLists(pass, _listBytes, 0));
    }
    const uint32_t stateAt = kListsBytes, listsAt = (stateAt + state + 4095) / 4096 * 4096;
    _memory = [BroadcomV3D71Memory memoryForJobWithLength:listsAt + lists device:device];
    if (_memory == nil) {
        return nil;
    }
    _ownBinning = binStart == binEnd;
    _stateAt = stateAt;
    _listsAt = listsAt;
    _listsLength = lists;
    if (![self writeLists]) {
        [device say:[@"a pass is not drawn: " stringByAppendingString:BroadcomV3D71Unpacked() ?: @"its lists do not fit their memory"]];
        return nil;
    }
    return self;
}

- (BOOL)writeLists
{
    BROADCOMV3D71_PACE(Lists);
    BroadcomV3D71PaceCounts(kPaceListsMade, 0);
    const uint32_t base = (uint32_t)_memory.gpuAddress;
    struct List list = {.bytes = _memory.contents, .limit = kListsBytes, .address = base};
    _draw.coordinates = 0;
    if (_ownBinning) {
        _draw.binStart = _draw.binEnd = 0;
    }
    BroadcomV3D71BeginPacking();
    struct Named named;
    if (_pass.halves) { // (it is decided anew each time)
        _pass.halves = NO;
        _pass.tileWidth = _tile[0];
        _pass.tileHeight = _tile[1];
    }
    _tile[0] = _pass.tileWidth;
    _tile[1] = _pass.tileHeight;
    _named = writeLists(&list, &_pass, _head, &_inFrame, _covers.bytes, _only.bytes, base + _stateAt, base + _listsAt, _listsLength, &_draw, &named, &_rows) && named.keeps ? [NSData dataWithBytes:&named length:sizeof(named)] : nil;
    _listsUsed = list.used;
    _pass.halves = _inFrame.halves; // (all that asks later which tiles were drawn goes by the pass's)
    _pass.tileWidth = _inFrame.tileWidth;
    _pass.tileHeight = _inFrame.tileHeight;
    [self putsHidden];
    _draw.handle = _draw.coordinates != 0 ? _memory.handle : 0;
    return !list.full && BroadcomV3D71UnpackedWhat == NULL;
}

/// After the GPU had no more memory for the tiles' lists, which it finds out before it draws anything: the same job with more. NO: there is
/// none, or it had the most already, or the vertex programs write into buffers, where they would do that twice.
- (BOOL)takeLongerLists
{
    if (_ownBinning || self.vertexWrites || _listsLength >= kTileListsMost) {
        return NO;
    }
    if (![self takeLists:_listsLength < kTileListsAgain ? kTileListsAgain : kTileListsMost]) {
        return NO;
    }
    longLists(&_pass, _listBytes ?: _draw.binEnd - _draw.binStart, _listsLength);
    return YES;
}

/// So many bytes for the tiles' lists. NO: there is no memory for them, and all is as it was
- (BOOL)takeLists:(uint32_t)bytes
{
    BroadcomV3D71Memory *memory = [BroadcomV3D71Memory memoryForJobWithLength:_listsAt + bytes device:_device];
    if (memory == nil) {
        return NO;
    }
    _memory = memory;
    _listsLength = bytes;
    return [self writeLists];
}

/// For so many triangles of patches, before they are sorted for the first time: if the lists are too short for them the vertex programs run up to
/// three times for sorting, and a pass whose vertex programs write into buffers fails. Eight bytes for each is a guess: how many the GPU
/// takes is not known. If it is too low, or there is no memory for so many, all goes as with any other pass.
- (void)expectTriangles:(uint64_t)triangles
{
    const uint64_t bytes = 8 * triangles;
    if (bytes > kTileListsOfKext && _listsLength < kTileListsMost) {
        const uint32_t wanted = bytes > kTileListsAgain ? kTileListsMost : kTileListsAgain;
        if (_listsLength < wanted) {
            [self takeLists:wanted];
        }
    }
}

/// Makes the job one that draws into this layer of a pass of several. What is drawn is the same, but for the number of the layer that the
/// vertex programs compare theirs with: they throw away what is not of it.
///
/// The GPU can sort primitives by layers in one go (NUMBER_OF_LAYERS), but takes the layer of each from a program for whole primitives, a
/// geometry program, which there is none of here: Mesa's Vulkan driver makes them for its views. A pass for each layer has the same
/// pictures, needs nothing that is not proven already, and costs the vertices again for each layer, whose primitives the binner then
/// refuses before anything is set up for them. Passes of this kind draw into the four or six pictures of a shadow or a cube, mostly.
- (BOOL)turnToLayer:(uint32_t)layer
{
    uint32_t *const *words = _layerWords.bytes;
    for (NSUInteger i = 0; i < _layerWords.length / sizeof(*words); i++) {
        *words[i] = layer;
    }
    _pass = ((const struct Pass *)_layers.bytes)[layer];
    return [self writeLists]; // as long as the first layer's, which fitted
}

const uint8_t *BroadcomV3D71LookedAt(void *who, uint32_t address, uint32_t bytes)
{
    struct Looks *looks = who;
    const uint32_t most = sizeof(looks->last) / sizeof(looks->last[0]);
    for (uint32_t i = 0; i < most; i++) {
        if (address >= looks->last[i].address && address + (uint64_t)bytes <= looks->last[i].address + looks->last[i].length) {
            return looks->last[i].bytes + (address - looks->last[i].address);
        }
    }
    for (id kept in looks->kept) {
        BroadcomV3D71Buffer *buffer = [kept isKindOfClass:[BroadcomV3D71Buffer class]] ? kept : nil;
        if (buffer == nil && ![kept isKindOfClass:[BroadcomV3D71Memory class]]) {
            continue;
        }
        BroadcomV3D71Memory *memory = buffer == nil ? kept : nil;
        const uint64_t start = buffer != nil ? buffer.gpuAddress : memory.gpuAddress, length = buffer != nil ? buffer.length : memory.length;
        const uint8_t *from = address >= start && address + (uint64_t)bytes <= start + length ? (buffer != nil ? buffer.bytes : memory.bytes) : NULL;
        if (from == NULL) {
            continue;
        }
        if (buffer != nil && !CFSetContainsValue(looks->seen, (__bridge const void *)buffer)) {
            CFSetAddValue(looks->seen, (__bridge const void *)buffer);
            BroadcomV3D71Memory *const its = buffer.memory;
            if (its.programs && !its.uncached) { // else it is no call
                BROADCOMV3D71_PACE(Flushes);
                [its syncWritten:YES]; // what the jobs before wrote
            }
        }
        const uint32_t place = looks->looks++ % most;
        looks->last[place].bytes = from;
        looks->last[place].address = start;
        looks->last[place].length = length;
        return from + (address - start);
    }
    return NULL;
}

/// The rectangle around boxes of all kinds. Right 0: there is none
static struct BroadcomV3D71Box aroundAll(const struct BroadcomV3D71Box *boxes, uint32_t count)
{
    struct BroadcomV3D71Box all = {UINT16_MAX, UINT16_MAX, 0, 0, 0, false};
    for (uint32_t i = 0; i < count; i++) {
        if (boxes[i].left < boxes[i].right && boxes[i].top < boxes[i].bottom) {
            all.left = MIN(all.left, boxes[i].left);
            all.top = MIN(all.top, boxes[i].top);
            all.right = MAX(all.right, boxes[i].right);
            all.bottom = MAX(all.bottom, boxes[i].bottom);
        }
    }
    return all;
}

- (void)dealloc
{
    for (NSUInteger i = 0; i < _foundCount; i++) {
        free(_found[i].boxes);
    }
    free(_found);
}

/// Where it is kept what is found of one of `reaches`. NULL: nowhere
- (struct Found *)foundOf:(NSUInteger)draw
{
    for (BroadcomV3D71Job *part in _foundIn) {
        const NSUInteger count = part.reaches.length / sizeof(struct BroadcomV3D71Reach);
        if (draw < count) {
            return [part foundOf:draw];
        }
        draw -= count;
    }
    return _foundIn == nil && draw < _foundCount ? &_found[draw] : NULL;
}

/// BroadcomV3D71Boxes() of `reach`, one of its `reaches`. For passes that are drawn together the answer is kept: from when a pass's turn has come, or it could run as well, until it is drawn no job runs that writes
/// what its vertices read (-onlyDraws)
- (uint32_t)boxesOf:(NSUInteger)draw is:(const struct BroadcomV3D71Reach *)reach looks:(struct Looks *)looks into:(struct BroadcomV3D71Box *)boxes most:(uint32_t)most
{
    struct Found *const found = [self foundOf:draw];
    if (found == NULL) {
        return BroadcomV3D71Boxes(reach, BroadcomV3D71LookedAt, looks, boxes, most);
    }
    if (!found->known) {
        struct BroadcomV3D71Box all[kMostBoxes];
        const uint32_t count = BroadcomV3D71Boxes(reach, BroadcomV3D71LookedAt, looks, all, kMostBoxes);
        if (count != 0 && (found->boxes = malloc(count * sizeof(all[0]))) == NULL) {
            return BroadcomV3D71Boxes(reach, BroadcomV3D71LookedAt, looks, boxes, most);
        }
        if (count != 0) {
            memcpy(found->boxes, all, count * sizeof(all[0]));
        }
        found->count = (uint8_t)count;
        found->known = YES;
    }
    if (found->count > most) { // (as BroadcomV3D71Boxes() has it then)
        boxes[0] = (struct BroadcomV3D71Box){reach->left, reach->top, reach->right, reach->bottom, 0, false};
        return 1;
    }
    if (found->count != 0) {
        memcpy(boxes, found->boxes, found->count * sizeof(*boxes));
    }
    return found->count;
}

- (BOOL)addsReached:(struct BroadcomV3D71Cells *)cells among:(const struct BroadcomV3D71Cells *)others until:(double)enough following:(uint32_t *)vertices
{
    if ([self makesWhatIsLate] != nil) { // (its draws have their programs by now, or get them here)
        return NO;
    }
    const struct BroadcomV3D71Reach *const all = _reaches.bytes;
    const NSUInteger count = _reaches.length / sizeof(*all);
    if (_foundIn == nil && _found == NULL && count != 0 && (_found = calloc(count, sizeof(*_found))) != NULL) {
        _foundCount = count;
    }
    BOOL known = _reachesAll && count != 0;
    struct Looks looks = {.kept = _kept, .seen = CFSetCreateMutable(NULL, 0, NULL)};
    // First those that cover: they are large, mostly, and the job itself looks at them before all others (-seesWhatIsCovered)
    for (NSUInteger n = 0; n < 2 * count; n++) {
        const NSUInteger i = n % count;
        if ((all[i].covers != 0) != (n < count)) {
            continue;
        }
        const struct Found *const found = [self foundOf:i];
        const uint32_t costs = found != NULL && found->known ? 0 : all[i].count;
        // (what may reach all of its window, which is mostly the whole picture, says nothing of what is drawn: a window's shadow has 168 vertices, which nobody follows)
        if (!BroadcomV3D71Follows(&all[i]) || costs > *vertices) {
            known = NO;
            continue;
        }
        *vertices -= costs;
        struct BroadcomV3D71Box boxes[kMostBoxes];
        const uint32_t many = [self boxesOf:i is:&all[i] looks:&looks into:boxes most:kMostBoxes];
        if (many == 1 && !boxes[0].drawn && boxes[0].left == all[i].left && boxes[0].top == all[i].top && boxes[0].right == all[i].right && boxes[0].bottom == all[i].bottom) {
            known = NO;
            continue;
        }
        for (uint32_t b = 0; b < many; b++) {
            BroadcomV3D71AddCells(cells, boxes[b].left, boxes[b].top, boxes[b].right, boxes[b].bottom);
        }
        struct BroadcomV3D71Cells here = *cells;
        if (others != NULL) {
            BroadcomV3D71MeetCells(&here, others);
        }
        if (BroadcomV3D71CountCells(&here) >= enough) {
            known = NO;
            break;
        }
    }
    CFRelease(looks.seen);
    return known;
}

/// What -seesWhatIsCovered has found out of a job's draws
struct Findings {
    __unsafe_unretained BroadcomV3D71Job *job;
    const struct BroadcomV3D71Reach *all;
    struct Covers covers;                 // the boxes of those that were followed, one draw's after the other's
    struct BroadcomV3D71Box *reach;       // of each draw what it may reach together: of one that was not followed its whole window
    struct Own { uint8_t from, count; BOOL looked; } *own; // and which boxes are its
    struct Looks looks;
    uint32_t tileWidth, tileHeight;
    uint32_t worth, vertices;             // so many vertices may be followed, and were
    uint32_t forHidden;                   // and so many more, of draws that may be hidden, or that decide what is
    NSUInteger lastCover;                 // the last draw that covers a tile of the first colour
    BOOL any, spares;                     // one covers a tile; and one that spares it the load
};

static void findsReach(struct Findings *f, NSUInteger i)
{
    const uint32_t before = f->covers.count;
    f->vertices += f->all[i].record != 0 ? f->all[i].count : 0;
    f->covers.count += [f->job boxesOf:i is:&f->all[i] looks:&f->looks into:f->covers.boxes + before most:kMostBoxes - before];
    for (uint32_t b = before; b < f->covers.count; b++) {
        const struct BroadcomV3D71Box *box = &f->covers.boxes[b];
        const uint32_t tiles = box->covers != 0 && box->right > box->left && box->bottom > box->top ? (uint32_t)((box->right - box->left) / f->tileWidth) * (uint32_t)((box->bottom - box->top) / f->tileHeight) : 0;
        f->any |= tiles != 0;
        f->spares |= tiles != 0 && !f->all[i].afterReader;
        f->worth += tiles / kTilesForAVertex;
        if (tiles != 0 && (box->covers & 1) != 0) {
            f->lastCover = MAX(f->lastCover, i);
            f->forHidden = MIN(MAX(f->forHidden, (uint32_t)(box->right - box->left) * (uint32_t)(box->bottom - box->top) / 4096 / kAreasForAVertex), (uint32_t)kMostForHidden);
        }
    }
    f->reach[i] = aroundAll(f->covers.boxes + before, f->covers.count - before);
    f->own[i] = (struct Own){(uint8_t)before, (uint8_t)(f->covers.count - before), YES};
}

/// The boxes for the question which tiles need no load: what a draw covers after one of its pass that reads the tile is not among them, as that one needs what was there
static struct Covers forLoads(const struct Findings *f, NSUInteger count)
{
    struct Covers loads = f->covers;
    for (NSUInteger i = 0; i < count; i++) {
        for (uint32_t b = 0; f->all[i].afterReader && b < f->own[i].count; b++) {
            loads.boxes[f->own[i].from + b].covers = 0;
        }
    }
    return loads;
}

/// Looks at what the draws cover, now that what their vertices are made of is final, and writes the lists anew if that spares them a load. NO: they do not fit
- (BOOL)seesWhatIsCovered
{
    BROADCOMV3D71_PACE(Covers);
    NSData *reaches = _reaches;
    _reaches = nil;
    NSData *const putsKept = self.puts;
    self.puts = nil;
    _unseen = nil;
    // (a program that writes buffers could change what a vertex program reads as the GPU draws; it runs once for sorting and once more for each tile)
    static BOOL loadsAll, looksAtAll;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // As if nothing were known to be covered: V3DLOADS=1 for tests, and the start argument v3dloads=1 to see on a Pi what this costs WindowServer and what it saves
        loadsAll = getenv("V3DLOADS") != NULL || !BroadcomV3D71IsOn("V3DCOVERED", "v3dloads=1");
        const char *said = getenv("V3DCOVERED");
        looksAtAll = said != NULL && atoi(said) > 1; // V3DCOVERED=2, for tests: whatever it costs
    });
    if (reaches == nil || loadsAll || _layers != nil || _stored.count != 0 || _imaged.count != 0 || self.vertexWrites) {
        return YES;
    }
    const struct BroadcomV3D71Reach *all = reaches.bytes;
    const NSUInteger count = reaches.length / sizeof(*all);
    // First those that can cover, as it takes the processor thousands of instructions for a draw: a tile at least, or the others do not matter; and none does if they cover all.
    // To follow a vertex takes a Pi's processor some 6 us, and a tile is loaded in 0.5 (a film of 1920 x 1080: 6.86 ms and 6.59 without), or in 12 while others keep the memory
    // busy. So a pass gets one vertex for so many tiles that its covering draws may reach, and as many again for what they are found to cover. Four vertices for each
    // tile covered, and 96 to begin with, take a fifth of WindowServer's time while a window is dragged.
    struct BroadcomV3D71Box reached = {UINT16_MAX, UINT16_MAX, 0, 0, 0, false};
    for (NSUInteger i = 0; i < count; i++) {
        if (all[i].covers != 0) {
            reached.left = MIN(reached.left, all[i].left);
            reached.top = MIN(reached.top, all[i].top);
            reached.right = MAX(reached.right, all[i].right);
            reached.bottom = MAX(reached.bottom, all[i].bottom);
        }
    }
    const uint32_t wide = MIN(reached.right, _pass.width) > reached.left ? MIN(reached.right, _pass.width) - reached.left : 0;
    const uint32_t high = MIN(reached.bottom, _pass.height) > reached.top ? MIN(reached.bottom, _pass.height) - reached.top : 0;
    // (Passes that are drawn together have more draws than are noted of one)
    struct BroadcomV3D71Box few[kMostReaches], *const reach = count <= kMostReaches ? few : malloc(count * sizeof(*reach));
    struct Own fewOwn[kMostReaches], *const own = count <= kMostReaches ? fewOwn : malloc(count * sizeof(*own));
    if (reach == NULL || own == NULL) {
        free(reach != few ? reach : NULL);
        free(own != fewOwn ? own : NULL);
        return YES;
    }
    for (NSUInteger i = 0; i < count; i++) {
        reach[i] = (struct BroadcomV3D71Box){all[i].left, all[i].top, all[i].right, all[i].bottom, 0, false};
        own[i] = (struct Own){0};
    }
    struct BroadcomV3D71ToldCalls *const told = BroadcomV3D71ToldNow(); // (a picture is told job by job with v3dperf=3 too)
    const BOOL noted = BroadcomV3D71PerfWanted() || getenv("V3DLOOKS") != NULL;
    const uint64_t began = noted || told != NULL ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) : 0;
    struct Findings f = {.job = self, .all = all, .covers = {.all = _reachesAll}, .reach = reach, .own = own, .looks = {.kept = _kept, .seen = CFSetCreateMutable(NULL, 0, NULL)}, .tileWidth = _pass.tileWidth,
                          .tileHeight = _pass.tileHeight, .worth = looksAtAll ? UINT32_MAX / 2 : wide * high / (_pass.tileWidth * _pass.tileHeight) / kTilesForAVertex};
    const struct Put *const puts = putsKept.length / sizeof(*puts) == count ? putsKept.bytes : NULL;
    struct Covers loads;
    BOOL whole = NO, beyond = NO;
    uint32_t vertices = 0; // of all draws until now, those too that are not followed
    for (int k = 0; k < 2 && (k == 0 || (f.any && !whole)); k++) {
        beyond = NO;
        for (NSUInteger i = 0; i < count && !beyond; i++) {
            if ((all[i].covers != 0) != (k == 0)) {
                continue;
            }
            vertices += all[i].record != 0 ? all[i].count : 0;
            beyond = kMostBoxes - f.covers.count < 2 || vertices > f.worth;
            if (!beyond) {
                findsReach(&f, i);
            }
        }
        f.covers.all &= !beyond;
        loads = forLoads(&f, count);
        whole = f.any;
        for (uint32_t i = 0; i < _pass.targets && whole; i++) {
            const struct BroadcomV3D71Box pixels = {0, 0, (uint16_t)_pass.width, (uint16_t)_pass.height, 0, false};
            whole = _pass.colours[i].target == NULL || !_pass.colours[i].loads || BroadcomV3D71Covers(loads.boxes, loads.count, i, pixels);
        }
        f.covers.all &= k == 1 || !whole; // (then the others were not looked at)
    }
    // The vertices of a window's shadow are not followed, but they count, and with them it is too many before the draws come that fill the window: in one of six pictures of a dragged one two fills
    // of 900 areas stayed whole. So some below what covers are looked at beyond that. (Not to count such a shadow would cost the processor the vertices of 50 words of text more.) First who reads the
    // tile: one that nobody followed may read everywhere, and nothing below it is hidden. Then plain colours, those with the fewest vertices first.
    static const uint32_t kAtMost[] = {UINT32_MAX, 6, 24, UINT32_MAX};
    for (int k = 0; beyond && f.any && !whole && puts != NULL && k < 4; k++) {
        for (NSUInteger i = 0; i < f.lastCover && kMostBoxes - f.covers.count >= 2; i++) {
            const BOOL wanted = !own[i].looked && (k == 0 ? puts[i].reads : puts[i].spares && puts[i].plain && !puts[i].whole);
            if (wanted && BroadcomV3D71Follows(&all[i]) && all[i].count <= MIN(f.forHidden, kAtMost[k])) {
                const uint32_t left = f.forHidden - all[i].count;
                findsReach(&f, i);
                f.forHidden = left; // (whatever such a one covers itself)
            }
        }
    }
    CFRelease(f.looks.seen);
    if (began != 0) {
        const uint64_t took = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began;
        BROADCOMV3D71_PACE(Measures);
        if (noted) {
            noteLooks(_device, f.vertices, f.any, took);
        }
        if (told != NULL) {
            told->looked += took;
        }
    }
    const BOOL ends = _reachesAll && [self endsAt:aroundAll(reach, (uint32_t)count)];
    // Which draws nobody sees by that
    struct BroadcomV3D71Layer *layers = NULL;
    if (f.any && puts != NULL && _head != NULL && (layers = malloc(count * sizeof(*layers))) != NULL) {
        for (NSUInteger i = 0; i < count; i++) {
            layers[i] = (struct BroadcomV3D71Layer){.boxes = own[i].looked ? f.covers.boxes + own[i].from : NULL, .count = own[i].count, .window = {all[i].left, all[i].top, all[i].right, all[i].bottom, 0, false},
                                                    .whole = puts[i].whole, .spares = puts[i].spares, .reads = puts[i].reads, .unknown = puts[i].unknown, .instructions = puts[i].instructions};
        }
    }
    loads = forLoads(&f, count);
    free(reach != few ? reach : NULL);
    free(own != fewOwn ? own : NULL);
    if (!f.any && !ends) {
        return YES;
    }
    _covers = f.spares ? [NSData dataWithBytes:&loads length:sizeof(loads)] : nil;
    if ((f.spares || ends) && ![self writeLists]) { // (else they are as they were)
        free(layers);
        return NO;
    }
    // The clip windows are where the binner puts triangles, and none may go on past its frame. No draw loses a pixel by that
    const struct Clip *clips = _clips.bytes;
    for (NSUInteger i = 0; ends && i < _clips.length / sizeof(*clips); i++) {
        const struct Clip *clip = &clips[i];
        const uint32_t right = MIN(clip->right, _inFrame.width), bottom = MIN(clip->bottom, _inFrame.height);
        if (right < clip->right || bottom < clip->bottom) {
            struct List l = {.bytes = clip->at, .limit = V3D71_CLIP_WINDOW_length};
            putClip(&l, right > clip->left && bottom > clip->top ? (struct Clip){NULL, clip->left, clip->top, right, bottom} : (struct Clip){0});
        }
    }
    if (layers != NULL) {
        [self leavesOut:layers of:puts count:(uint32_t)count within:ends];
        free(layers);
    }
    return YES;
}

/// What is done with the draws that nobody sees, or not all of. `within`: the clip windows end with the frame that the GPU is told of
- (void)leavesOut:(const struct BroadcomV3D71Layer *)layers of:(const struct Put *)puts count:(uint32_t)count within:(BOOL)within
{
    struct BroadcomV3D71Hidden few[kMostReaches], *const hidden = count <= kMostReaches ? few : malloc(count * sizeof(*hidden));
    const uint32_t found = hidden != NULL ? BroadcomV3D71Hides(layers, count, hides() > 1, hidden, count, kMostAround) : 0;
    if (found == 0) {
        free(hidden != few ? hidden : NULL);
        return;
    }
    _hidden = [NSMutableData dataWithLength:found * sizeof(struct Hid)];
    struct Hid *const all = _hidden.mutableBytes;
    // In the order in which they are drawn. A draw that is left out takes the names of its programs with it, unless one that is drawn has the same
    struct Hid *names = NULL;
    uint32_t n = 0;
    for (uint32_t i = 0; i < count; i++) {
        struct BroadcomV3D71Hidden *const one = n < found ? &hidden[found - 1 - n] : NULL;
        const BOOL here = one != NULL && one->draw == i, gone = here && one->windows == 0;
        if (names != NULL && puts[i].names == NULL && (!gone || puts[i].needed)) {
            names->keepsNames = YES;
        }
        if (names != NULL && puts[i].names != NULL) {
            names = NULL;
        }
        if (here) {
            struct Hid *const hid = &all[n++];
            hid->put = puts[i];
            hid->keepsNames = !gone || puts[i].names == NULL || puts[i].needed;
            hid->windows = one->windows;
            names = gone && puts[i].names != NULL ? hid : names;
            const uint32_t right = within ? MIN((uint32_t)layers[i].window.right, _inFrame.width) : layers[i].window.right, bottom = within ? MIN((uint32_t)layers[i].window.bottom, _inFrame.height) : layers[i].window.bottom;
            hid->window = (struct Clip){NULL, layers[i].window.left, layers[i].window.top, right, bottom};
            for (uint32_t k = 0; k < one->windows; k++) {
                const struct BroadcomV3D71Box *const b = &one->at[k];
                hid->at[k] = (struct Clip){NULL, MAX(b->left, hid->window.left), MAX(b->top, hid->window.top), MIN(b->right, right), MIN(b->bottom, bottom)};
            }
            if (gone) {
                _unseen = _unseen ?: [NSMutableData dataWithLength:count * sizeof(BOOL)];
                ((BOOL *)_unseen.mutableBytes)[i] = YES;
            }
            _leftOut += gone;
            _cut += !gone;
            _sparedPixels += one->pixels;
        }
        if (puts[i].ends) {
            names = NULL;
        }
    }
    free(hidden != few ? hidden : NULL);
    atomic_fetch_add_explicit(&gHidden.leftOut, _leftOut, memory_order_relaxed);
    atomic_fetch_add_explicit(&gHidden.cut, _cut, memory_order_relaxed);
    atomic_fetch_add_explicit(&gHidden.pixels, _sparedPixels, memory_order_relaxed);
    [self putsHidden];
}

/// Into the binner's list: nothing in the place of what is left out, and a way to where a draw is made once for each of its windows, which is behind the renderer's list. Called again
/// whenever that is written anew
- (void)putsHidden
{
    struct Hid *const all = _hidden.mutableBytes;
    for (NSUInteger i = 0; i < _hidden.length / sizeof(*all); i++) {
        struct Hid *const hid = &all[i];
        const struct Put *const put = &hid->put;
        if (!hid->taken) { // (what is there comes from memory that no cache holds, and is wanted again when the job is done)
            hid->taken = YES;
            memcpy(hid->primitives, put->primitives, put->bytes);
            if (put->vertices != NULL) {
                memcpy(hid->vertices, put->vertices, sizeof(hid->vertices));
            }
            if (!hid->keepsNames) {
                memcpy(hid->names, put->names, sizeof(hid->names));
            }
        }
        uint8_t nothing[sizeof(hid->primitives)];
        memset(nothing, V3D71_NOP_opcode, sizeof(nothing));
        if (hid->windows != 0) {
            uint8_t made[(kBroadcomV3D71MostWindows + 1) * V3D71_CLIP_WINDOW_length + kBroadcomV3D71MostWindows * (sizeof(hid->vertices) + sizeof(hid->primitives)) + V3D71_BRANCH_length];
            struct List l = {.bytes = made, .limit = sizeof(made)};
            for (uint32_t k = 0; k < hid->windows; k++) {
                if (hid->at[k].right <= hid->at[k].left || hid->at[k].bottom <= hid->at[k].top) {
                    continue;
                }
                putClip(&l, hid->at[k]);
                if (put->vertices != NULL) { // (which holds for one draw)
                    place(&l, hid->vertices, sizeof(hid->vertices));
                }
                place(&l, hid->primitives, put->bytes);
            }
            putClip(&l, hid->window);
            put_command(&l, BRANCH, .address = put->after);
            const uint32_t to = (_listsUsed + 31) / 32 * 32;
            if (l.full || to + l.used + kReadAhead > kListsBytes) {
                memcpy(put->primitives, hid->primitives, put->bytes); // no room: all of it is drawn
                if (put->vertices != NULL) {
                    memcpy(put->vertices, hid->vertices, sizeof(hid->vertices));
                }
                continue;
            }
            memcpy((uint8_t *)_memory.contents + to, made, l.used);
            _listsUsed = to + l.used;
            struct List way = {.bytes = nothing, .limit = V3D71_BRANCH_length};
            put_command(&way, BRANCH, .address = (uint32_t)_memory.gpuAddress + to);
        }
        memcpy(put->primitives, nothing, put->bytes);
        memset(nothing, V3D71_NOP_opcode, sizeof(nothing));
        if (put->vertices != NULL) {
            memcpy(put->vertices, nothing, sizeof(hid->vertices));
        }
        if (!hid->keepsNames) {
            memcpy(put->names, nothing, sizeof(hid->names));
        }
    }
}

/// When it has run: all draws are in the list again. It may run once more, after others have changed what the vertices are made of; and passes that were drawn as one are again each its own
- (void)putsAllBack
{
    BROADCOMV3D71_PACE(Covers);
    const struct Hid *const all = _hidden.bytes;
    for (NSUInteger i = 0; i < _hidden.length / sizeof(*all); i++) {
        const struct Put *const put = &all[i].put;
        memcpy(put->primitives, all[i].primitives, put->bytes);
        if (put->vertices != NULL) {
            memcpy(put->vertices, all[i].vertices, sizeof(all[i].vertices));
        }
        if (!all[i].keepsNames) {
            memcpy(put->names, all[i].names, sizeof(all[i].names));
        }
    }
    _hidden = nil;
}

/// What the draws may reach is less than their windows say. NO: it saves the GPU no tile, or it is not known where the windows are in the binner's list
- (BOOL)endsAt:(struct BroadcomV3D71Box)box
{
    struct Pass pass = _pass;
    pass.left = MAX(pass.left, box.left);
    pass.top = MAX(pass.top, box.top);
    pass.right = MIN(pass.right, box.right);
    pass.bottom = MIN(pass.bottom, box.bottom);
    if (pass.left >= pass.right || pass.top >= pass.bottom) {
        pass.left = pass.top = pass.right = pass.bottom = 0;
    }
    if (_clips == nil || _head == NULL) {
        return NO;
    }
    const struct Pass told = framed(&pass, givesAllTiles(&pass));
    if (told.width >= _inFrame.width && told.height >= _inFrame.height) {
        return NO;
    }
    _pass = pass;
    return YES;
}

- (struct Pass)pass
{
    return _pass;
}

- (BOOL)drawsAsIn:(const struct Pass *)pass
{
    NSMutableData *layers = [_layers mutableCopy];
    for (uint32_t k = 0; k < 1 + layers.length / sizeof(struct Pass); k++) {
        struct Pass *own = k == 0 ? &_pass : (struct Pass *)layers.mutableBytes + (k - 1);
        own->left = pass->left;
        own->top = pass->top;
        own->right = pass->right;
        own->bottom = pass->bottom;
        own->early = pass->early;
        own->way = pass->way;
        own->written = pass->written;
        own->draws = pass->draws;
        for (uint32_t i = 0; i < kMostColours; i++) {
            own->colours[i].storesCopy &= pass->colours[i].storesCopy;
        }
    }
    _layers = layers;
    return [self writeLists];
}

- (uint64_t)listsAddress
{
    return _memory.gpuAddress;
}

- (NSData *)lists
{
    return [NSData dataWithBytes:_memory.contents length:_listsUsed];
}

- (uint32_t)draws
{
    return _pass.draws;
}

- (BOOL)makesDrawsLate
{
    return _encoder != nil || _baseWords.length != 0;
}

- (BOOL)keepsCachedMemory
{
    for (id kept in _kept) {
        BroadcomV3D71Memory *const memory = [kept isKindOfClass:[BroadcomV3D71Buffer class]] ? [(BroadcomV3D71Buffer *)kept memory] : nil;
        if (memory.programs && !memory.uncached) {
            return YES;
        }
    }
    return NO;
}

- (NSString *)dumpWithoutPictures
{
    _withoutPictures = YES;
    NSString *text = self.dump;
    _withoutPictures = NO;
    return text;
}

- (NSString *)dump
{
    NSMutableString *text = [NSMutableString stringWithFormat:@"%x %x %x %x\n", _draw.binStart, _draw.binEnd, _draw.renderStart, _draw.renderEnd];
    void (^piece)(uint64_t, const uint8_t *, NSUInteger) = ^(uint64_t address, const uint8_t *bytes, NSUInteger count) {
        [text appendFormat:@"@%llx ", address];
        // not a formatted call for each byte: there are megabytes of them
        char digits[1024];
        for (NSUInteger i = 0; i < count;) {
            NSUInteger n = 0;
            for (; i < count && n < sizeof(digits); i++) {
                digits[n++] = "0123456789abcdef"[bytes[i] >> 4];
                digits[n++] = "0123456789abcdef"[bytes[i] & 15];
            }
            [text appendString:[[NSString alloc] initWithBytes:digits length:n encoding:NSASCIIStringEncoding]];
        }
        [text appendString:@"\n"];
    };
    [text appendString:_notes ?: @""];
    // For tools/gpu-linux.py, which runs the job on a Pi's Linux: the binner's memory, what is drawn into, and all memory that
    // has to be there ("span"), with or without bytes here. With V3DBASE the copies that are sampled are written whole.
    [text appendFormat:@"tiles %x %x %x\n", _draw.tileState, _draw.tileLists, _draw.tileListsBytes];
    // "skips <tiles across> <down> <bytes a tile's list> <group's width> <height> <left> <top> <right> <bottom> <coordinates>": only the
    // tiles with something in them are to be drawn (BroadcomV3D71Draw)
    // (not of a job that writes buffers: the tool runs the renderer twice for this, and the vertex programs write before it)
    if (_draw.coordinates != 0 && _stored.count == 0 && !self.vertexWrites) {
        [text appendFormat:@"skips %x %x %x %x %x %x %x %x %x %x\n", _draw.tilesAcross, _draw.tilesDown, _draw.tileListBytes, _draw.groupWidth,
                           _draw.groupHeight, _draw.left, _draw.top, _draw.right, _draw.bottom, _draw.coordinates];
    }
    // "target <address> <row bytes> <width> <height>": the first colour attachment, for tools that read one picture. Then every
    // picture that is stored: "stored colour<n>|resolved<n>|depth|stencil <address> <row bytes> <width> <height> <block rows>", where one in
    // blocks has all its bytes in the place of a line's
    void (^stored)(NSString *, const struct BroadcomV3D71Picture *) = ^(NSString *name, const struct BroadcomV3D71Picture *p) {
        [text appendFormat:@"stored %@ %llx %lx %lx %lx %x\n", name, p->address, (unsigned long)(p->blockRows != 0 ? p->bytes : p->rowBytes), (unsigned long)p->width,
                           (unsigned long)p->height, p->blockRows];
    };
    for (uint32_t i = 0; i < _pass.targets; i++) {
        const struct Colour *c = &_pass.colours[i];
        if (c->target != NULL && !c->isData) {
            [text appendFormat:@"target %llx %lx %lx %lx\n", c->picture.address, (unsigned long)c->picture.rowBytes,
                               (unsigned long)c->picture.width, (unsigned long)c->picture.height];
            break;
        }
    }
    for (uint32_t i = 0; i < _pass.targets; i++) {
        const struct Colour *c = &_pass.colours[i];
        if (c->target != NULL && c->stores) {
            stored([NSString stringWithFormat:@"colour%u", i], &c->picture);
        }
        if (c->target != NULL && c->resolves) {
            stored([NSString stringWithFormat:@"resolved%u", i], &c->resolved);
        }
    }
    if (_pass.zs.storesDepth) {
        stored(@"depth", &_pass.zs.depth);
    }
    if (_pass.zs.storesStencil) {
        stored(@"stencil", &_pass.zs.stencil);
    }
    if (_pass.zs.resolvesDepth) {
        stored(@"depth-resolved", &_pass.zs.resolvedDepth);
    }
    if (_pass.zs.resolvesStencil) {
        stored(@"stencil-resolved", &_pass.zs.resolvedStencil);
    }
    // the copies for sampling that the job stores into as well: "stored copy<n> <address> <bytes> <bytes> 1 0"
    for (uint32_t i = 0; i < _pass.targets; i++) {
        const struct Colour *c = &_pass.colours[i];
        if (c->target != NULL && c->storesCopy) {
            // (and its memory, or the runner does not know that what jobs before stored there is to stay)
            [text appendFormat:@"stored copy%u %llx %x %x 1 0\nspan %llx %x\n", i, c->copyAddress, c->copyBytes, c->copyBytes, c->copyAddress, c->copyBytes];
        }
    }
    // the textures that the programs write, in their copies for sampling: "stored image<n> <address> <bytes> <bytes> 1 0"
    for (NSUInteger k = 0; k < _imaged.count; k++) {
        BroadcomV3D71Memory *copy = [(BroadcomV3D71Texture *)_imaged[k] sampledMemory];
        if (copy != nil) {
            [text appendFormat:@"stored image%lu %llx %lx %lx 1 0\n", [(NSNumber *)self.imagedSlots[k] unsignedLongValue], copy.gpuAddress, (unsigned long)copy.length,
                               (unsigned long)copy.length];
        }
    }
    // the buffers that the programs write, whole: "stored buffer<n> <address> <bytes> <bytes> 1 0"
    for (NSUInteger k = 0; k < _stored.count; k++) {
        BroadcomV3D71Buffer *b = _stored[k];
        [text appendFormat:@"stored %@ %llx %lx %lx 1 0\n", self.storedNames[k], b.gpuAddress, (unsigned long)b.length, (unsigned long)b.length];
    }
    // and the threadgroup memory of the pass, which the next job of the same pass reads
    if (_passMemory != nil) {
        [text appendFormat:@"stored lent %llx %lx %lx 1 0\n", _passMemory.gpuAddress, (unsigned long)_passMemory.length, (unsigned long)_passMemory.length];
    }
    // the visibility counts: zeros where the job starts them, which a tool that runs the job has to start them at too
    if (_cleared.count == 2) {
        id<MTLBuffer> visibility = _cleared[0];
        [(NSIndexSet *)_cleared[1] enumerateIndexesUsingBlock:^(NSUInteger offset, BOOL *stop) {
            for (BroadcomV3D71Counters *counters in self.counters) {
                if ([counters countFor:offset] != NULL && offset + 8 <= visibility.length) {
                    const uint32_t address = [counters addressFor:offset];
                    [text appendFormat:@"stored visibility%lu %x 8 8 1 0\nspan %x 8\n", (unsigned long)offset, address, address];
                    break; // (a tool sees one of the counters that several encoders of a parallel one have for the same place)
                }
            }
        }];
    }
    [text appendFormat:@"span %llx %lx\n", _memory.gpuAddress, (unsigned long)_memory.length];
    const NSUInteger most = getenv("V3DBASE") != NULL ? NSUIntegerMax : 1u << 20;
    piece(_memory.gpuAddress, _memory.contents, _listsUsed);
    NSMutableSet *seen = [NSMutableSet set];
    for (BroadcomV3D71Texture *texture in _sampled) {
        BroadcomV3D71Memory *copy = texture.sampledMemory;
        if (copy != nil && ![seen containsObject:copy]) {
            [seen addObject:copy];
            [text appendFormat:@"span %llx %lx\n", copy.gpuAddress, (unsigned long)copy.length];
            if (texture.sampledInPlace && texture.sampleCount > 1) {
                continue; // what passes before this one drew: the runner has it, and here there would be the zeros of a GPU that draws nothing
            }
            if ([_remade containsObject:texture]) {
                [text appendString:texture.sampledNote ?: @""];
            }
            if (_withoutPictures) {
                continue;
            }
            piece(copy.gpuAddress, copy.contents, MIN(copy.length, most));
        }
    }
    // a picture that the pass draws over, or of which it leaves a part, as the program left it
    for (uint32_t i = 0; i < _pass.targets && getenv("V3DBASE") != NULL; i++) {
        const struct Colour *c = &_pass.colours[i];
        const BOOL stays = c->loads || c->picture.width > _pass.width || c->picture.height > _pass.height;
        for (id kept in _kept) {
            if (c->target == NULL || !stays || c->picture.blockRows != 0 || ![kept isKindOfClass:[BroadcomV3D71Texture class]]) {
                continue;
            }
            BroadcomV3D71Memory *memory = [(BroadcomV3D71Texture *)kept memory];
            const uint64_t at = c->picture.address - memory.gpuAddress, bytes = c->picture.rowBytes * c->picture.height;
            if (c->picture.address >= memory.gpuAddress && at + bytes < memory.length + c->picture.rowBytes) { // (a surface's last line may be short)
                piece(c->picture.address, memory.bytes + at, MIN(bytes, memory.length - at));
                break;
            }
        }
    }
    // "surface <id> <address> <bytes>": textures over an IOSurface, whose memory another texture of it shares (tools treat the
    // ranges of one id as one memory)
    for (id kept in _kept) {
        struct BroadcomV3D71Picture picture;
        if ([kept isKindOfClass:[BroadcomV3D71Texture class]] && [(BroadcomV3D71Texture *)kept iosurface] != NULL
            && [(BroadcomV3D71Texture *)kept picture:&picture atLevel:0 slice:0 depthPlane:0]) {
            [text appendFormat:@"surface %x %llx %lx\n", IOSurfaceGetID([(BroadcomV3D71Texture *)kept iosurface]), picture.address,
                               (unsigned long)MIN(picture.rowBytes * picture.height, [(BroadcomV3D71Texture *)kept memory].length)];
        }
    }
    for (id kept in _kept) {
        if ([kept isKindOfClass:[BroadcomV3D71Texture class]] || [kept isKindOfClass:[BroadcomV3D71Buffer class]]) {
            BroadcomV3D71Memory *memory = [(BroadcomV3D71Texture *)kept memory];
            if (!memory.mapped) {
                continue; // a surface that is only sampled, which the GPU does not have
            }
            [text appendFormat:@"span %llx %lx\n", memory.gpuAddress, (unsigned long)memory.length];
        }
    }
    for (id kept in _kept) {
        if ([kept isKindOfClass:[BroadcomV3D71Memory class]] && [seen containsObject:kept]) {
            continue; // a copy that is sampled, which is there already
        } else if (_withoutPictures && [kept isKindOfClass:[BroadcomV3D71Memory class]] && [(BroadcomV3D71Memory *)kept hasPicture]) {
            [text appendFormat:@"span %llx %lx\n", [(BroadcomV3D71Memory *)kept gpuAddress], (unsigned long)[(BroadcomV3D71Memory *)kept length]]; // as the copy of what the pass draws into
        } else if ([kept isKindOfClass:[BroadcomV3D71Memory class]]) {
            piece([(BroadcomV3D71Memory *)kept gpuAddress], [(BroadcomV3D71Memory *)kept bytes], [(BroadcomV3D71Memory *)kept length]);
            [text appendString:BroadcomV3D71LostNote(kept)];
        } else if ([kept isKindOfClass:[BroadcomV3D71Buffer class]] && ![seen containsObject:kept] && [(BroadcomV3D71Buffer *)kept length] <= most) {
            // a program's buffer, with vertices, indices or what its functions read: as far as it is not zeros
            [seen addObject:kept];
            const uint8_t *bytes = [(BroadcomV3D71Buffer *)kept bytes]; // a private one's too: `contents` of that is NULL
            NSUInteger count = [(BroadcomV3D71Buffer *)kept length];
            while (count > 0 && bytes[count - 1] == 0) {
                count--;
            }
            piece([(BroadcomV3D71Buffer *)kept gpuAddress], bytes, count);
        }
    }
    return text;
}

- (NSArray *)resources
{
    return _block != nil ? _resources : _kept;
}

- (NSError *)run
{
    if (_block != nil) {
        BROADCOMV3D71_PACE(Others);
        return _block();
    }
    // Counts that go on from what the buffer holds, in 64 bits: the GPU counts in 32, from zero
    NSIndexSet *going = _cleared.count != 2 ? nil : _accumulates ? _cleared[1] : _goesOn;
    BroadcomV3D71Buffer *counts = going.count != 0 ? _cleared[0] : nil;
    NSMutableDictionary<NSNumber *, NSNumber *> *before = nil;
    if (counts != nil) {
        [counts.memory syncWritten:YES];
        before = [NSMutableDictionary dictionary];
        [going enumerateIndexesUsingBlock:^(NSUInteger offset, BOOL *stop) {
            uint64_t count = 0;
            if (offset + sizeof(count) <= counts.length) {
                memcpy(&count, (uint8_t *)[counts bytes] + offset, sizeof(count));
                before[@(offset)] = @(count);
            }
        }];
    }
    _leftOut = _cut = 0;
    _sparedPixels = 0;
    NSError *error = [self drawPass];
    if (_hidden != nil) {
        [self putsAllBack];
    }
    for (NSUInteger i = 0; error == nil && i < _byHand.length / sizeof(struct ByHand); i++) {
        if (!resolveByHand((const struct ByHand *)_byHand.bytes + i)) {
            error = failure(MTLCommandBufferErrorOutOfMemory, @"There was no memory for a resolve.");
        }
    }
    if (counts != nil) {
        [before enumerateKeysAndObjectsUsingBlock:^(NSNumber *offset, NSNumber *old, BOOL *stop) {
            uint64_t count = 0;
            uint8_t *at = (uint8_t *)[counts bytes] + offset.unsignedIntegerValue;
            memcpy(&count, at, sizeof(count));
            count += old.unsignedLongLongValue;
            memcpy(at, &count, sizeof(count));
        }];
        [counts.memory syncWritten:NO];
    }
    // Only now: another program that sees a surface changed reads it at once, and a copy that another thread made of it meanwhile has it
    // half drawn. Into the copies that the job stored into as well it stored the same, if it ended well.
    for (BroadcomV3D71Texture *texture in _written) {
        const BOOL with = error == nil && _copied != nil && [_copied indexOfObjectIdenticalTo:texture] != NSNotFound
            && (_doubted == nil || [_doubted indexOfObjectIdenticalTo:texture] == NSNotFound);
        const NSUInteger afresh = with && _afresh != nil ? [_afresh indexOfObjectIdenticalTo:texture] : NSNotFound;
        BroadcomV3D71Tracked *const tracked = error == nil ? [self trackedOf:texture] : nil;
        if (tracked != nil) {
            struct BroadcomV3D71Cells cells, whole;
            [self drawnCells:&cells whole:&whole];
            [texture drew:&cells whole:&whole by:MAX(_parts, 1u) stored:with asked:tracked->asked];
            [texture writtenWithCopy:YES];
            continue;
        }
        if (afresh != NSNotFound && _afreshAt[afresh] != UINT64_MAX) {
            NSUInteger level = 0; // of a blur's texture, whose levels are drawn one after the other
            for (uint32_t i = 0; i < _pass.targets; i++) {
                level = _attachments.colorAttachments[i].texture == (id)texture ? _attachments.colorAttachments[i].level : level;
            }
            [texture hasCopyOf:_afreshAt[afresh] width:_pass.width height:_pass.height level:level];
        }
        if (with || error != nil || ![self tellsDrawnPartOf:texture]) {
            [texture writtenWithCopy:with];
        }
    }
    [self marks:NO];
    for (void (^edge)(void) in _edges) {
        edge();
    }
    return error;
}

- (void)leavesOutCopy:(uint32_t)colour of:(BroadcomV3D71Texture *)texture
{
    _pass.colours[colour].storesCopy = NO;
    NSMutableArray *others = [_copied mutableCopy];
    [others removeObjectIdenticalTo:texture];
    _copied = others;
    [self writeLists]; // no longer than they were
}

/// For V3DPICTURE: what of its draws nobody would have seen
- (NSString *)hiddenText
{
    return _leftOut + _cut == 0 ? @"" : [NSString stringWithFormat:@", of which %u are left out and %u drawn around what covers them: %.0f areas of 64 x 64 less to colour", _leftOut, _cut, (double)_sparedPixels / 4096];
}

- (NSString *)drawnText
{
    struct BroadcomV3D71Cells cells, whole;
    struct BroadcomV3D71DrawnGroups drawn = {0};
    uint32_t groupWidth = 0, groupHeight = 0;
    [self drawnCells:&cells whole:&whole];
    if (_ownBinning && _only != nil) {
        [_only getBytes:&cells length:sizeof(cells)];
    }
    [self takesDrawnGroups:&drawn width:&groupWidth height:&groupHeight];
    const struct BroadcomV3D71ToldCalls *const calls = _told != nil ? &_told->calls : &(struct BroadcomV3D71ToldCalls){0};
    return [NSString stringWithFormat:@"%u groups of %u x %u tiles of %u x %u, %u areas of 64 x 64, sorted into %u tiles, %u draws%@, %s%s; sorting %.3f and drawing %.3f ms, %.2f in calls",
                                      drawn.count, groupWidth, groupHeight, _pass.tileWidth, _pass.tileHeight, BroadcomV3D71CountCells(&cells),
                                      (_inFrame.width + _pass.tileWidth - 1) / _pass.tileWidth * ((_inFrame.height + _pass.tileHeight - 1) / _pass.tileHeight), _pass.draws, [self hiddenText],
                                      _pass.colours[0].stores ? "stores rows" : "stores no rows", _pass.colours[0].storesCopy ? ", stores the copy" : "", calls->sorting / 1e3, calls->drawing / 1e3,
                                      calls->nanoseconds / 1e6];
}

- (BroadcomV3D71Tracked *)trackedOf:(BroadcomV3D71Texture *)texture
{
    for (BroadcomV3D71Tracked *tracked in _tracked) {
        if (tracked->texture == texture) {
            return tracked;
        }
    }
    return nil;
}

/// The cells of its pictures that the job drew, or may have drawn, and those of them of which it surely drew every pixel. For a pass whose pictures are no larger than itself
- (void)drawnCells:(struct BroadcomV3D71Cells *)cells whole:(struct BroadcomV3D71Cells *)whole
{
    BROADCOMV3D71_PACE(Drew);
    memset(cells, 0, sizeof(*cells));
    memset(whole, 0, sizeof(*whole));
    if (_ownBinning) {
        return; // it loaded and stored some, and they are as they were
    }
    struct BroadcomV3D71DrawnGroups drawn;
    uint32_t groupWidth, groupHeight;
    if (![self takesDrawnGroups:&drawn width:&groupWidth height:&groupHeight]) {
        BroadcomV3D71AddCells(cells, 0, 0, _pass.width, _pass.height);
        if (givesAllTiles(&_pass)) {
            *whole = *cells;
        }
        return;
    }
    const uint32_t x = groupWidth * _pass.tileWidth, y = groupHeight * _pass.tileHeight, cell = kBroadcomV3D71Cell;
    uint8_t at[kMostSupertiles * V3D71_SUPERTILE_COORDINATES_length]; // (all at once: they are in memory that no cache holds)
    memcpy(at, _named != nil ? ((const struct Named *)_named.bytes)->at : (const uint8_t *)_memory.contents + (_draw.coordinates - (uint32_t)_memory.gpuAddress), MIN((size_t)drawn.count * 3, sizeof(at)));
    // A group can go on past the frame that the GPU was told of, which ends behind the last tile that a draw reaches: what lies there is no tile of the job, and is neither drawn nor stored. (Counted as such, a
    // column of tiles of the copy for sampling was said to be right that nobody had written)
    const uint32_t endX = _inFrame.width, endY = _inFrame.height;
    const BOOL endsWithCells = (endX % cell == 0 || endX == _pass.width) && (endY % cell == 0 || endY == _pass.height);
    if (x % cell == 0 && y % cell == 0 && endsWithCells) {
        for (uint32_t k = 0; k < drawn.count; k++) {
            BroadcomV3D71AddCells(cells, at[3 * k + 1] * x, at[3 * k + 2] * y, MIN((at[3 * k + 1] + 1) * x, endX), MIN((at[3 * k + 2] + 1) * y, endY));
        }
        *whole = *cells;
        return;
    }
    // A group may have half a cell, in tiles of 64 x 32, and so may the frame at its end: the pixels are counted
    uint16_t pixels[kBroadcomV3D71MostCells][kBroadcomV3D71MostCells];
    memset(pixels, 0, sizeof(pixels));
    for (uint32_t k = 0; k < drawn.count; k++) {
        const uint32_t left = at[3 * k + 1] * x, top = at[3 * k + 2] * y, right = MIN(left + x, endX), bottom = MIN(top + y, endY);
        BroadcomV3D71AddCells(cells, left, top, right, bottom);
        for (uint32_t row = top / cell; row * cell < bottom && row < kBroadcomV3D71MostCells; row++) {
            for (uint32_t column = left / cell; column * cell < right && column < kBroadcomV3D71MostCells; column++) {
                pixels[row][column] += (uint16_t)((MIN((column + 1) * cell, right) - MAX(column * cell, left)) * (MIN((row + 1) * cell, bottom) - MAX(row * cell, top)));
            }
        }
    }
    for (uint32_t row = 0; row * cell < _pass.height && row < kBroadcomV3D71MostCells; row++) {
        for (uint32_t column = 0; column * cell < _pass.width && column < kBroadcomV3D71MostCells; column++) {
            if (pixels[row][column] == (MIN((column + 1) * cell, _pass.width) - column * cell) * (MIN((row + 1) * cell, _pass.height) - row * cell)) {
                BroadcomV3D71AddCells(whole, column * cell, row * cell, column * cell + 1, row * cell + 1);
            }
        }
    }
}

/// The groups of tiles that the job drew, how large they are and how many there may be, of a pass that kept the others. NO: it is not such a pass, or not known. (The last ones may go on past the frame's end)
- (BOOL)takesDrawnGroups:(struct BroadcomV3D71DrawnGroups *)drawn width:(uint32_t *)width height:(uint32_t *)height
{
    const struct BroadcomV3D71Draw *d = &_draw;
    if (_named != nil) {
        const struct Named *named = _named.bytes;
        *drawn = BroadcomV3D71GroupsDrawn(named->at, (named->covered + named->others) / V3D71_SUPERTILE_COORDINATES_length);
        *width = named->groupWidth;
        *height = named->groupHeight;
        return YES;
    }
    const uint64_t at = (uint64_t)d->coordinates - _memory.gpuAddress;
    const uint32_t most = (uint32_t)(d->right - d->left) * (uint32_t)(d->bottom - d->top);
    if (d->coordinates == 0 || at + 3 * most >= _memory.length) {
        return NO;
    }
    *drawn = BroadcomV3D71GroupsDrawn((const uint8_t *)_memory.contents + at, most);
    *width = d->groupWidth;
    *height = d->groupHeight;
    return YES;
}

/// Of a texture that the job drew into without storing into its copy for sampling (after a barrier, where a draw reads it, for one): only the groups of
/// tiles that were drawn are old in the copy, if the pass kept the rest. NO if that is not known, and then nothing is told. Without this a caret in a glass field has
/// the CPU copy the whole screen for each picture.
- (BOOL)tellsDrawnPartOf:(BroadcomV3D71Texture *)texture
{
    BROADCOMV3D71_PACE(Drew);
    struct BroadcomV3D71DrawnGroups drawn;
    uint32_t groupWidth, groupHeight;
    if (_layers != nil || _pass.samples4 || (_imaged != nil && [_imaged indexOfObjectIdenticalTo:texture] != NSNotFound)
        || ![self takesDrawnGroups:&drawn width:&groupWidth height:&groupHeight]) {
        return NO;
    }
    const NSUInteger across = (NSUInteger)groupWidth * _pass.tileWidth, down = (NSUInteger)groupHeight * _pass.tileHeight;
    BOOL told = NO;
    for (NSUInteger i = 0; i < _pass.targets + 2u; i++) {
        MTLRenderPassAttachmentDescriptor *into = i < _pass.targets ? _attachments.colorAttachments[i]
            : i == _pass.targets ? _attachments.depthAttachment : _attachments.stencilAttachment;
        if (into.texture != (id)texture) {
            continue;
        }
        // whole tiles are stored, also past the pass, but not past the picture
        const NSUInteger width = MAX(texture.width >> into.level, (NSUInteger)1), height = MAX(texture.height >> into.level, (NSUInteger)1);
        const NSUInteger left = MIN(drawn.left * across, width), top = MIN(drawn.top * down, height), lines = MIN(drawn.bottom * down, height) - top;
        const BOOL flips = i < _pass.targets && _pass.colours[i].flips;
        const MTLRegion part = MTLRegionMake3D(left, flips ? height - top - lines : top, into.depthPlane, MIN(drawn.right * across, width) - left, lines, 1);
        [texture contentsChangedIn:part level:into.level slice:into.slice];
        told = YES;
    }
    return told;
}

/// For V3DPERF, after the job
- (void)countCall:(uint64_t)nanoseconds result:(const struct BroadcomV3D71DrawResult *)result
{
    struct BroadcomV3D71PerfPass counted = {.nanoseconds = nanoseconds, .microseconds = result->binMicroseconds + result->renderMicroseconds,
                                            .share = 1, .right = _pass.width, .bottom = _pass.height,
                                            .loads = _pass.colours[0].loads, .sorting = result->binMicroseconds,
                                            .tilePixels = _pass.tileWidth * _pass.tileHeight, .draws = _pass.draws,
                                            .frameTiles = (_inFrame.width + _pass.tileWidth - 1) / _pass.tileWidth * ((_inFrame.height + _pass.tileHeight - 1) / _pass.tileHeight)};
    for (uint32_t i = 0; i < _pass.targets; i++) {
        if (_pass.colours[i].target != NULL) {
            const BOOL without = [(BroadcomV3D71Texture *)_attachments.colorAttachments[i].texture memoryless];
            counted.targets++;
            counted.without += without;
            counted.idle += without && (_pass.written >> (4 * i) & 15) == 0;
        }
    }
    const uint32_t dropped = (uint32_t)__builtin_popcount(_pass.dropped);
    counted.targets += dropped;
    counted.without += dropped;
    counted.idle += dropped;
    counted.dropped = _pass.dropped;
    struct BroadcomV3D71DrawnGroups drawn;
    uint32_t groupWidth, groupHeight;
    if ([self takesDrawnGroups:&drawn width:&groupWidth height:&groupHeight]) {
        const uint32_t width = groupWidth * _pass.tileWidth, height = groupHeight * _pass.tileHeight;
        const uint32_t across = (_pass.width + width - 1) / width, down = (_pass.height + height - 1) / height;
        counted.keeps = YES;
        counted.share = (double)drawn.count / (across * down);
        counted.box = (double)((drawn.right - drawn.left) * (drawn.bottom - drawn.top)) / (across * down);
        counted.spans = (double)drawn.spans / (across * down);
        counted.rows = (double)drawn.rows / down;
        counted.left = drawn.left * width;
        counted.top = drawn.top * height;
        counted.right = MIN(drawn.right * width, _pass.width);
        counted.bottom = MIN(drawn.bottom * height, _pass.height);
    } else if (_draw.binStart == _draw.binEnd && _pass.colours[0].loads) { // nothing was drawn, and all is kept
        counted.keeps = YES;
        counted.share = counted.right = counted.bottom = 0;
    }
    BroadcomV3D71PerfCount(_written.firstObject, &counted);
}

static NSString *boxText(uint32_t left, uint32_t top, uint32_t right, uint32_t bottom)
{
    return [NSString stringWithFormat:@"(%u, %u)-(%u, %u)", left, top, right, bottom];
}

/// The rectangle around a draw's boxes: those that it may reach, or those that it covers. Right 0: there is none
static struct BroadcomV3D71Box aroundOf(const struct BroadcomV3D71Box *boxes, uint32_t count, BOOL covers)
{
    struct BroadcomV3D71Box all = {UINT16_MAX, UINT16_MAX, 0, 0, 0, false};
    for (uint32_t i = 0; i < count; i++) {
        if ((boxes[i].covers != 0) == covers && boxes[i].left < boxes[i].right && boxes[i].top < boxes[i].bottom) {
            all.left = MIN(all.left, boxes[i].left);
            all.top = MIN(all.top, boxes[i].top);
            all.right = MAX(all.right, boxes[i].right);
            all.bottom = MAX(all.bottom, boxes[i].bottom);
        }
    }
    return all;
}

/// Rows of a picture's tiles or groups as hexadecimal numbers, whose lowest bit is the first column: "3:ff0 4:ff0". A row like the one before it is "4:=", and one with nothing is left out
static NSString *rowsText(const uint8_t *has, uint32_t across, uint32_t down)
{
    NSMutableString *text = [NSMutableString string];
    const uint8_t *before = NULL;
    for (uint32_t y = 0; y < down; y++) {
        const uint8_t *row = has + y * across;
        if (memchr(row, 1, across) == NULL) {
            before = NULL;
            continue;
        }
        [text appendFormat:@" %u:", y];
        if (before != NULL && memcmp(before, row, across) == 0) {
            [text appendString:@"="];
        } else {
            BOOL begun = NO;
            for (uint32_t digit = (across + 3) / 4; digit-- > 0;) {
                uint32_t value = 0;
                for (uint32_t k = 0; k < 4 && 4 * digit + k < across; k++) {
                    value |= (uint32_t)row[4 * digit + k] << k;
                }
                begun |= value != 0;
                if (begun) {
                    [text appendFormat:@"%x", value];
                }
            }
        }
        before = row;
    }
    return text;
}

/// The tiles in which the binner has put something. Its list of a tile without anything begins with the command that returns from it. NO: there is no such list
- (BOOL)takesTiles:(uint8_t *)has across:(uint32_t)across down:(uint32_t)down count:(uint32_t *)count box:(struct BroadcomV3D71Box *)box
{
    const NSUInteger at = _listsAt;
    if (_ownBinning || _layers != nil || at + (NSUInteger)across * down * kTileListsFirst > _memory.length) {
        return NO;
    }
    *count = 0;
    *box = (struct BroadcomV3D71Box){UINT16_MAX, UINT16_MAX, 0, 0, 0, false};
    const volatile uint8_t *lists = (const uint8_t *)_memory.contents + at;
    for (uint32_t i = 0; i < across * down; i++) {
        has[i] = lists[i * kTileListsFirst] != V3D71_RETURN_FROM_SUB_LIST_opcode;
        if (has[i]) {
            const uint32_t x = i % across, y = i / across;
            (*count)++;
            box->left = (uint16_t)MIN(box->left, x);
            box->top = (uint16_t)MIN(box->top, y);
            box->right = (uint16_t)MAX(box->right, x + 1);
            box->bottom = (uint16_t)MAX(box->bottom, y + 1);
        }
    }
    return YES;
}

/// Words of 32 bits in hexadecimal digits, one that comes again as "x3"
static NSString *wordsText(NSData *data)
{
    NSMutableString *text = [NSMutableString string];
    const uint8_t *bytes = data.bytes;
    uint32_t word = 0, last = 0;
    NSUInteger same = 0;
    for (NSUInteger at = 0; at + 4 <= data.length + 4; at += 4) {
        const BOOL more = at + 4 <= data.length;
        if (more) {
            memcpy(&word, bytes + at, 4);
        }
        if (same != 0 && more && word == last) {
            same++;
            continue;
        }
        if (same != 0) {
            [text appendFormat:same > 1 ? @" %08xx%lu" : @" %08x", last, (unsigned long)same];
        }
        last = word;
        same = 1;
    }
    return text;
}

- (void)tellsInto:(NSMutableArray<NSString *> *)lines names:(BroadcomV3D71ToldTextures *)names number:(unsigned)number since:(uint64_t)committed encodedSince:(uint64_t)made
{
    const BroadcomV3D71ToldJob *told = _told;
    if (told == nil) {
        [lines addObject:[NSString stringWithFormat:@"J%02u: nothing is known of it", number]];
        return;
    }
    const struct BroadcomV3D71ToldCalls *c = &told->calls;
    const uint64_t called = c->calls != 0 ? c->firstBegan : told->ended;
    NSString *times = [NSString stringWithFormat:@"at %.2f ms, took %.2f: before the GPU %.2f (looking what is covered %.2f, %u copies made anew), %u calls %.2f, of these sorting %.3f and drawing %.3f, after them %.2f%s",
                                                 ((double)told->began - (double)committed) / 1e6, (told->ended - told->began) / 1e6, (called - told->began) / 1e6, c->looked / 1e6, c->remade, c->calls,
                                                 c->nanoseconds / 1e6, c->sorting / 1e3, c->drawing / 1e3, c->calls != 0 ? (told->ended - c->lastEnded) / 1e6 : 0.0, told->failed ? "; FAILED" : ""];
    if (told->draws == nil || _block != nil) {
        NSMutableString *with = [NSMutableString string];
        for (id resource in _resources) {
            if ([resource conformsToProtocol:@protocol(MTLTexture)]) {
                [with appendFormat:@" %@", [names nameOf:resource]];
            }
        }
        [lines addObject:[NSString stringWithFormat:@"J%02u: no pass%s, %@; its textures:%@", number, _jump != nil ? " (a jump)" : _always ? " (an event)" : "", times, with.length != 0 ? with : @" none"]];
        return;
    }
    // What it draws into
    const struct Pass *pass = &_pass;
    NSMutableString *into = [NSMutableString string];
    for (uint32_t i = 0; i < pass->targets; i++) {
        const struct Colour *colour = &pass->colours[i];
        if (colour->target == NULL) {
            continue;
        }
        MTLRenderPassColorAttachmentDescriptor *a = colour->isAlpha || colour->isData ? nil : _attachments.colorAttachments[i];
        [into appendFormat:@"%s%@ level %lu slice %lu (%s%s%s%s)", into.length != 0 ? " and " : "", a != nil ? [names nameOf:a.texture] : @"its own", (unsigned long)a.level, (unsigned long)a.slice,
                           colour->loads ? "loads" : a.loadAction == MTLLoadActionClear ? "clears" : "begins with anything", colour->stores ? ", stores rows" : ", stores nothing",
                           colour->storesCopy ? ", stores the copy" : "", colour->resolves || colour->mixes ? ", resolves" : ""];
    }
    const struct DepthStencil *zs = &pass->zs;
    if (zs->depth.samples != 0 || zs->stencil.samples != 0) {
        [into appendFormat:@" and a depth or stencil (%s%s)", zs->loadsDepth || zs->loadsStencil ? "loads" : "clears", zs->storesDepth || zs->storesStencil ? ", stores" : ""];
    }
    // Its tiles
    // (of the frame that the GPU was told of, by whose width its lists are in rows)
    const uint32_t across = (_inFrame.width + pass->tileWidth - 1) / pass->tileWidth, down = (_inFrame.height + pass->tileHeight - 1) / pass->tileHeight;
    struct BroadcomV3D71DrawnGroups drawn;
    uint32_t groupWidth = 0, groupHeight = 0;
    NSString *tiles, *groups = nil, *single = nil;
    if (_drawnWith) {
        tiles = @"drawn together with others"; // whose tiles are told once for all, behind the jobs: BroadcomV3D71Together.lines
    } else if ([self takesDrawnGroups:&drawn width:&groupWidth height:&groupHeight]) {
        const uint32_t groupsAcross = (across + groupWidth - 1) / groupWidth, groupsDown = (down + groupHeight - 1) / groupHeight, x = groupWidth * pass->tileWidth, y = groupHeight * pass->tileHeight;
        const uint8_t *at = _named != nil ? ((const struct Named *)_named.bytes)->at : (const uint8_t *)_memory.contents + (_draw.coordinates - (uint32_t)_memory.gpuAddress);
        uint8_t has[kMostSupertiles] = {0};
        uint32_t all = 0; // tiles: a group at the edge has fewer
        for (uint32_t k = 0; k < drawn.count; k++) {
            const uint32_t column = at[3 * k + 1], row = at[3 * k + 2];
            if (column < groupsAcross && row < groupsDown) {
                has[row * groupsAcross + column] = 1;
                all += (MIN((column + 1) * groupWidth, across) - column * groupWidth) * (MIN((row + 1) * groupHeight, down) - row * groupHeight);
            }
        }
        // those that need not be loaded, as writeLists() has it
        uint32_t spared = 0;
        if (_named != nil) {
            const struct Named *named = _named.bytes;
            spared = (named->spares & 1) != 0 ? named->covered / V3D71_SUPERTILE_COORDINATES_length : 0;
        } else if ((coveredIn(&_inFrame, _covers.bytes, x, y, _draw.left, _draw.top, _draw.right, _draw.bottom) & 1) != 0) {
            spared = drawn.count;
        }
        tiles = [NSString stringWithFormat:@"groups of %u x %u: %u of %u drawn, %u of them without a load; %u tiles of %u, in %@%s; a frame of %u x %u%@", groupWidth, groupHeight, drawn.count, groupsAcross * groupsDown, spared, all,
                                           across * down, boxText(drawn.left * x, drawn.top * y, MIN(drawn.right * x, pass->width), MIN(drawn.bottom * y, pass->height)),
                                           _named != nil ? "; named by us, so empty ones are drawn too" : "", _inFrame.width, _inFrame.height, _leftOut + _cut != 0 ? [@"; its draws" stringByAppendingString:[self hiddenText]] : @""];
        groups = rowsText(has, groupsAcross, groupsDown);
    } else {
        tiles = [NSString stringWithFormat:@"%@ of its %u tiles", _ownBinning && pass->colours[0].loads ? @"none" : @"all", across * down];
    }
    uint8_t *has = _drawnWith ? NULL : calloc(across * down, 1);
    uint32_t count = 0;
    struct BroadcomV3D71Box box;
    if (has != NULL && [self takesTiles:has across:across down:down count:&count box:&box]) {
        // (the kext marks the lists before the binner runs only where it is to shorten the list of groups: else a tile that no list was written for would count)
        tiles = [tiles stringByAppendingFormat:@"; %u tiles have something in them%s, in %@", count, _draw.coordinates != 0 ? "" : " (or an old list)",
                                               count != 0 ? boxText(box.left * pass->tileWidth, box.top * pass->tileHeight, box.right * pass->tileWidth, box.bottom * pass->tileHeight) : @"none"];
        single = across <= 128 && groups != nil ? rowsText(has, across, down) : nil;
    }
    free(has);
    NSMutableString *sampled = [NSMutableString string];
    for (BroadcomV3D71Texture *texture in _sampled) {
        [sampled appendFormat:@" %@", [names nameOf:(id<MTLTexture>)texture]];
    }
    [lines addObject:[NSString stringWithFormat:@"P%02u: into %@; %u x %u, tiles of %u x %u%s, %u colours without memory left out; %@; %u draws, %lu told, %u made as it runs, where they look is told of %s; samples%@", number, into,
                                                pass->width, pass->height, pass->tileWidth, pass->tileHeight, pass->halves ? " in two halves of its memory" : "", (uint32_t)__builtin_popcount(pass->dropped), tiles, pass->draws, (unsigned long)told->draws.count, told->late, _looksAll ? "all" : "some",
                                                sampled.length != 0 ? sampled : @" nothing"]];
    [lines addObject:[NSString stringWithFormat:@"P%02u: encoded from %.2f to %.2f ms; run %@; buffers written %lu, textures written %lu, counts %s", number,
                                                ((double)told->encoderBegan - (double)made) / 1e6, ((double)told->encoderEnded - (double)made) / 1e6, times, (unsigned long)_stored.count,
                                                (unsigned long)_imaged.count, _cleared.count != 0 ? "yes" : "no"]];
    if (groups != nil) {
        [lines addObject:[NSString stringWithFormat:@"P%02u groups%@", number, groups]];
    }
    if (single != nil) {
        [lines addObject:[NSString stringWithFormat:@"P%02u tiles%@", number, single]];
    }
    // Its draws
    struct Looks looks = {.kept = _kept, .seen = CFSetCreateMutable(NULL, 0, NULL)};
    NSUInteger n = 0;
    for (BroadcomV3D71ToldDraw *draw in told->draws) {
        struct BroadcomV3D71Box boxes[kMostBoxes];
        const uint32_t found = BroadcomV3D71Boxes(&draw->reach, BroadcomV3D71LookedAt, &looks, boxes, kMostBoxes);
        const struct BroadcomV3D71Box reaches = aroundOf(boxes, found, NO), covers = aroundOf(boxes, found, YES);
        // (one box that is the window: nothing is known of its vertices)
        const BOOL unknown = found == 1 && reaches.left == draw->reach.left && reaches.top == draw->reach.top && reaches.right == draw->reach.right && reaches.bottom == draw->reach.bottom;
        NSMutableString *with = [NSMutableString string];
        for (NSUInteger k = 0; k < draw->textures.count; k++) {
            [with appendFormat:@" %@:%@", draw->places[k], [names nameOf:draw->textures[k]]];
        }
        // Which pixels of these it reads. A texture that is bound twice is told once
        NSMutableString *reads = [NSMutableString string];
        NSMutableSet<NSString *> *saidOf = [NSMutableSet set];
        for (id<MTLTexture> texture in draw->textures) {
            NSString *name = [names nameOf:texture], *why = nil;
            if (![(id)texture isKindOfClass:[BroadcomV3D71Texture class]] || [saidOf containsObject:name]) {
                continue;
            }
            [saidOf addObject:name];
            struct BroadcomV3D71Box parts[kBroadcomV3D71MostRegions];
            const uint32_t count = [self tilesOf:(BroadcomV3D71Texture *)texture level:0 slice:0 width:1 height:1 readBy:draw->looking into:parts why:&why];
            [reads appendFormat:@" %@%@", name, count == kBroadcomV3D71Unknown ? [NSString stringWithFormat:@" anywhere (%@);", why] : count == 0 ? @" nowhere;" : @""];
            for (uint32_t k = 0; k < count && count != kBroadcomV3D71Unknown; k++) {
                [reads appendFormat:@" %@%s", boxText(parts[k].left, parts[k].top, parts[k].right, parts[k].bottom), k + 1 == count ? ";" : ""];
            }
        }
        const NSUInteger at = n;
        [lines addObject:[NSString stringWithFormat:@"P%02u d%02lu: \"%@\" %@ / %@%@; %u vertices x %u; %s %@%@ window %@; samples%@%s", number, (unsigned long)n++, draw->label ?: @"",
                                                    draw->vertex, draw->fragment,
                                                    draw->known ? [NSString stringWithFormat:@", %u instructions%@, %u lookups%s%s%s%s", draw->instructions,
                                                                                             draw->general != 0 ? [NSString stringWithFormat:@" for known numbers (%u for any)", draw->general] : @"", draw->lookups, draw->blends ? ", blends" : "",
                                                                                             draw->readsTile ? ", reads the tile" : "", draw->drops ? ", drops pixels" : "",
                                                                                             draw->reach.covers != 0 ? ", opaque" : ""] : @", programs not known yet",
                                                    draw->count, draw->instances, unknown ? "may reach all of" : "reaches",
                                                    reaches.right != 0 ? boxText(reaches.left, reaches.top, reaches.right, reaches.bottom) : @"nothing",
                                                    covers.right != 0 ? [NSString stringWithFormat:@", covers within %@", boxText(covers.left, covers.top, covers.right, covers.bottom)] : @"",
                                                    boxText(draw->reach.left, draw->reach.top, draw->reach.right, draw->reach.bottom), with.length != 0 ? with : @" nothing",
                                                    draw->byNumbers ? " (or others, by numbers in buffers)" : ""]];
        if (reads.length != 0) {
            [lines addObject:[NSString stringWithFormat:@"P%02u d%02lu: looks at%@", number, (unsigned long)at, reads]];
        }
        for (NSUInteger k = 0; k < draw->numbers.count; k++) {
            [lines addObject:[NSString stringWithFormat:@"P%02u d%02lu: numbers of buffer %@, %lu bytes:%@", number, (unsigned long)at, draw->numbersOf[k], (unsigned long)draw->numbers[k].length, wordsText(draw->numbers[k])]];
        }
    }
    CFRelease(looks.seen);
}

/// The folder that V3DLISTS names, or NULL. Asked once: the environment is searched under a lock, and this is for every job
const char *BroadcomV3D71ListsFolder(void)
{
    static const char *folder;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *named = getenv("V3DLISTS");
        folder = named != NULL ? strdup(named) : NULL;
    });
    return folder;
}

/// The counts of visible samples, from where the GPU counted them into the program's buffer
- (void)takeCounts
{
    if (_cleared.count != 2) {
        return;
    }
    BroadcomV3D71Buffer *visibility = _cleared[0];
    uint8_t *bytes = [visibility bytes];
    const BOOL pairs = _pass.samples2;
    [(NSIndexSet *)_cleared[1] enumerateIndexesUsingBlock:^(NSUInteger offset, BOOL *stop) {
        uint64_t sum = 0;
        for (BroadcomV3D71Counters *counters in self.counters) {
            const uint64_t *const count = [counters countFor:offset];
            sum += count != NULL ? *count : 0;
        }
        // Two of the GPU's samples are one of the program's. One alone, at an edge, is something seen: it does not become 0.
        sum = pairs ? sum / 2 + sum % 2 : sum;
        if (offset + sizeof(sum) <= visibility.length) {
            memcpy(bytes + offset, &sum, sizeof(sum));
        }
    }];
    [visibility.memory syncWritten:YES];
    [visibility contentsChanged];
}

- (NSError *)makesWhatIsLate
{
    BROADCOMV3D71_PACE(Late);
    if (_lateFailed != nil) {
        return _lateFailed;
    }
    // The programs for what the buffers hold now: all that was committed before this job has run
    // And the factors of patches are there now as well
    if (_encoder != nil) {
        NSMutableArray *more = [NSMutableArray array];
        uint64_t triangles = 0;
        const BOOL lists = _listed != nil;
        // (what the pass reads and writes by addresses first: all others go by that. Then the draws of lists: some of theirs may be such draws too)
        const BOOL made = (_followed == nil || [_encoder follow:_followed ofJob:self keeping:more])
            && (_listed == nil || [_encoder makeListed:_listed ofJob:self keeping:more]);
        const BOOL renewed = made && (_keyed == nil || [_encoder renew:_keyed ofJob:self keeping:more])
            && (_patches == nil || [_encoder divide:_patches keeping:more triangles:&triangles])
            && (_unshared == nil || [_encoder unshare:_unshared keeping:more]);
        _kept = more.count != 0 ? BroadcomV3D71Joined(_kept, more, nil) : _kept;
        _followed = nil;
        _keyed = nil;
        _patches = nil;
        _unshared = nil;
        _listed = nil;
        _encoder = nil;
        _sampledPlaces = nil;
        [self expectTriangles:triangles];
        if (!renewed) {
            return _lateFailed = failure(MTLCommandBufferErrorOutOfMemory, made || !lists ? @"There was no memory for the programs or the patches of a render pass's draws."
                                                                  : @"There was no memory for the draws of a render pass's lists of commands.");
        }
    }
    // The base vertices that indirect draws have in their buffers, which the passes before this one have written
    const struct BaseWord *const bases = _baseWords.bytes;
    __unsafe_unretained BroadcomV3D71Buffer *seen = nil;
    for (NSUInteger i = 0; i < _baseWords.length / sizeof(*bases); i++) {
        if (bases[i].from != seen) {
            seen = bases[i].from;
            [seen.memory syncWritten:YES];
        }
        if (bases[i].offset + sizeof(uint32_t) <= seen.length) {
            memcpy(bases[i].at, seen.bytes + bases[i].offset, sizeof(uint32_t));
        }
    }
    return nil;
}

/// Whether it draws a whole colour and loads nothing of what was there
- (BOOL)drawsAllOf:(BroadcomV3D71Texture *)texture
{
    for (uint32_t i = 0; i < _pass.targets; i++) {
        const struct Colour *c = &_pass.colours[i];
        if (c->target != NULL && !c->isAlpha && !c->isData && _attachments.colorAttachments[i].texture == (id)texture) {
            return !c->loads && c->stores && _pass.width >= texture.width && _pass.height >= texture.height;
        }
    }
    return NO;
}

/// Whether the job has a texture for its lookups alone, and draws into none of the same memory: `targets`. In doubt NO
- (BOOL)onlyLooksInto:(BroadcomV3D71Texture *)texture of:(NSArray<BroadcomV3D71Texture *> *)targets
{
    if (self.attachments == nil || _sampled == nil || [_sampled indexOfObjectIdenticalTo:texture] == NSNotFound) {
        return NO;
    }
    for (BroadcomV3D71Texture *target in targets) {
        if (target == texture || target.copyForSampling == texture.copyForSampling || target.memory == texture.memory) {
            return NO;
        }
    }
    return YES;
}

/// What is drawn into and resolved, first of all: the rows of what kernels wrote before, and of what the program put past them. What the job only samples is left as it is: its lookups are in the copy, which has these
/// pixels, and where it is to be made anew -updateSampledIn: brings the rows first. (A film of a browser's: 10 ms of the processor for each picture that it uploads, for nobody)
- (void)bringsRows
{
    BROADCOMV3D71_PACE(Copies);
    if (BroadcomV3D71AnyOwes()) {
        NSArray<BroadcomV3D71Texture *> *const targets = _sampled.count != 0 ? self.targets : nil;
        for (id kept in _kept) {
            if ([kept isKindOfClass:[BroadcomV3D71Texture class]] && ![self onlyLooksInto:kept of:targets]) {
                [(BroadcomV3D71Texture *)kept bringRowsAllDrawn:[(BroadcomV3D71Texture *)kept heap] != nil && [self drawsAllOf:kept]]; // (which is asked of a heap's alone, as a pass may have hundreds)
            }
        }
        for (BroadcomV3D71Texture *texture in _written) {
            [texture bringRowsAllDrawn:texture.heap != nil && [self drawsAllOf:texture]];
        }
    }
}

/// What of a copy the job reads. NULL: all of it, or that is not known
- (const struct BroadcomV3D71Cells *)cellsOf:(BroadcomV3D71Copy *)copy
{
    const struct BroadcomV3D71Cells *cells = NULL;
    for (BroadcomV3D71Asks *asks in _asks) {
        cells = asks->copy == copy && asks->how >= 0 ? &asks->cells : cells;
    }
    return cells;
}

/// The copy of a texture that it samples, as the texture is now. YES: it was made anew
- (BOOL)makesCopyOf:(BroadcomV3D71Texture *)texture
{
    BroadcomV3D71Copy *const copy = _asks != nil || _isAhead != nil ? texture.copyForSampling : nil;
    if ((copy != nil && copy == _isAhead) || ![texture updateSampledIn:[self cellsOf:copy]]) {
        return NO;
    }
    [_remade addObject:texture];
    return YES;
}

/// What the job draws into and samples, as it is now: the passes before this one have drawn
- (void)getsPictures
{
    [self bringsRows];
    BROADCOMV3D71_PACE(Copies);
    _remade = [NSMutableSet set];
    _unmade = nil;
    for (BroadcomV3D71Texture *texture in _sampled) {
        [self makesCopyOf:texture];
    }
}

/// Whether a texture is sampled by those of its draws alone that are `hidden`, a BOOL for each. In doubt NO: a draw of which nobody noted what it samples, or that has got other textures since
- (BOOL)samples:(BroadcomV3D71Texture *)texture onlyIn:(const BOOL *)hidden
{
    if (_putSamples == nil || self.renewed || makesUnseen()) {
        return NO;
    }
    const struct PutSample *const all = _putSamples.bytes;
    BOOL any = NO;
    for (NSUInteger i = 0; i < _putSamples.length / sizeof(*all); i++) {
        if (all[i].texture != texture) {
            continue;
        }
        if (!hidden[all[i].draw]) {
            return NO;
        }
        any = YES;
    }
    return any;
}

- (NSError *)getsReady
{
    NSError *error = [self makesWhatIsLate];
    if (error != nil) {
        return error;
    }
    const struct Put *const puts = self.puts.bytes;
    const NSUInteger count = MIN(self.puts.length / sizeof(*puts), (NSUInteger)kMostReaches);
    if (_putSamples == nil || count == 0) {
        [self getsPictures];
    } else {
        // What covers its draws may be in a pass that is drawn with it, which nobody knows yet: the copies of what only draws sample that may be left out wait for that
        [self bringsRows];
        BROADCOMV3D71_PACE(Copies);
        BOOL may[kMostReaches] = {NO};
        for (NSUInteger i = 0; i < count; i++) {
            may[i] = puts[i].spares;
        }
        _remade = [NSMutableSet set];
        _unmade = nil;
        for (BroadcomV3D71Texture *texture in _sampled) {
            if ([self samples:texture onlyIn:may]) {
                _unmade = _unmade ?: [NSMutableArray array];
                [_unmade addObject:texture];
            } else {
                [self makesCopyOf:texture];
            }
        }
    }
    _isReady = YES;
    return nil;
}

- (BOOL)lacksCopyOf:(BroadcomV3D71Texture *)texture
{
    return _unmade != nil && [_unmade indexOfObjectIdenticalTo:texture] != NSNotFound;
}

- (void)getsCopyOf:(BroadcomV3D71Texture *)texture
{
    BROADCOMV3D71_PACE(Copies);
    [self makesCopyOf:texture];
    [_unmade removeObjectIdenticalTo:texture];
}

- (void)getsAllCopies
{
    BROADCOMV3D71_PACE(Copies);
    for (BroadcomV3D71Texture *texture in _unmade) {
        [self makesCopyOf:texture];
    }
    _unmade = nil;
}

/// Now that it is known which draws are left out: the copies that waited for that, its own and those of the passes that it is made of. One that nobody needs stays as it is and counts as old, so
/// whoever samples the texture next gets it anew, as the same passes do if they have to be drawn once more, each for itself
- (void)getsCopiesThatAreSeen
{
    BROADCOMV3D71_PACE(Copies);
    NSArray<BroadcomV3D71Job *> *const parts = _partsUnmade ?: @[self];
    const BOOL *const unseen = _unseen.bytes;
    const uint32_t *const first = _firstPuts.bytes;
    BOOL some = NO;
    for (NSUInteger i = 0; i < parts.count; i++) {
        BroadcomV3D71Job *const part = parts[i];
        NSMutableArray<BroadcomV3D71Texture *> *still = nil;
        for (BroadcomV3D71Texture *texture in part->_unmade) {
            if (unseen != NULL && [part samples:texture onlyIn:unseen + (first != NULL ? first[i] : 0)]) {
                still = still ?: [NSMutableArray array];
                [still addObject:texture];
            } else if ([part makesCopyOf:texture]) {
                [_remade addObject:texture];
            }
        }
        part->_unmade = still;
        some |= still != nil;
    }
    if (!some) {
        return;
    }
    // (counted when all others are made: another draw may sample the same copy by another texture)
    NSMutableSet<BroadcomV3D71Copy *> *counted = [NSMutableSet set];
    uint64_t copies = 0, bytes = 0;
    for (BroadcomV3D71Job *part in parts) {
        for (BroadcomV3D71Texture *texture in part->_unmade) {
            BroadcomV3D71Copy *const copy = texture.copyForSampling;
            if (copy == nil || copy == part->_isAhead || [counted containsObject:copy]) {
                continue;
            }
            [counted addObject:copy];
            const uint64_t old = [texture oldBytesIn:[part cellsOf:copy]];
            copies += old != 0;
            bytes += old;
        }
    }
    atomic_fetch_add_explicit(&gHidden.copies, copies, memory_order_relaxed);
    atomic_fetch_add_explicit(&gHidden.bytes, bytes, memory_order_relaxed);
}

/// What it writes has nothing that anybody knows from here on, or has it again (BroadcomV3D71Texture.h, contentsNumber)
- (void)marks:(BOOL)begins
{
    if (begins != _marked) {
        _marked = begins;
        for (BroadcomV3D71Texture *texture in _written) {
            [texture writes:begins];
        }
        for (BroadcomV3D71Texture *texture in _imaged) {
            [texture writes:begins];
        }
    }
}

/// Adds the lines that the tiles have of a picture, if that is in this memory. NO: which these are is not known
static BOOL addLines(struct Bytes *lines, const struct BroadcomV3D71Picture *picture, BOOL turned, struct TileRows rows, BroadcomV3D71Memory *memory)
{
    if (![memory holds:picture->address]) {
        return YES;
    }
    if (turned || picture->blockRows != 0) {
        return NO;
    }
    const uint64_t end = MIN(rows.end, picture->height);
    if (rows.first < end) {
        lines->first = MIN(lines->first, picture->address + rows.first * picture->rowBytes);
        lines->end = MAX(lines->end, picture->address + end * picture->rowBytes);
    }
    return YES;
}

/// The caches of a texture's memory, before the job and after it: the lines that the tiles of the job's lists have there, by the very pictures that they load and store. All of the memory if one of these is not simply
/// line after line, if none of them is in it, or if the job looks somewhere else in it, too.
- (void)syncs:(BroadcomV3D71Texture *)texture written:(BOOL)written
{
    BroadcomV3D71Memory *const memory = texture.memory;
    if (!memory.programs || memory.uncached) {
        return; // no cache has it
    }
    struct Bytes lines = {UINT64_MAX, 0};
    BOOL known = _pass.layers <= 1 && _rows.first < _rows.end && !(texture.sampledInPlace && _sampled != nil && [_sampled indexOfObjectIdenticalTo:texture] != NSNotFound);
    for (uint32_t i = 0; known && i < _pass.targets; i++) {
        const struct Colour *c = &_pass.colours[i];
        if (c->target != NULL) {
            known &= !(c->loads || c->stores) || addLines(&lines, &c->picture, c->flips, _rows, memory);
            known &= !c->resolves || addLines(&lines, &c->resolved, c->resolvedFlips, _rows, memory);
        }
    }
    const struct DepthStencil *zs = &_pass.zs;
    known &= !(zs->loadsDepth || zs->storesDepth || zs->loadsStencil || zs->storesStencil) || (addLines(&lines, &zs->depth, NO, _rows, memory) && addLines(&lines, &zs->stencil, NO, _rows, memory));
    known &= !(zs->resolvesDepth || zs->resolvesStencil) || (addLines(&lines, &zs->resolvedDepth, NO, _rows, memory) && addLines(&lines, &zs->resolvedStencil, NO, _rows, memory));
    known && lines.first < lines.end ? [memory syncWritten:written from:lines.first to:lines.end] : [memory syncWritten:written];
}

- (NSError *)drawPass
{
    // the visibility results that the draws count in start at zero
    if (_cleared.count == 2) {
        id<MTLBuffer> visibility = _cleared[0];
        uint8_t *bytes = [(BroadcomV3D71Buffer *)visibility bytes];
        [(NSIndexSet *)_cleared[1] enumerateIndexesUsingBlock:^(NSUInteger offset, BOOL *stop) {
            if (offset + 8 <= visibility.length) {
                memset(bytes + offset, 0, 8);
            }
            for (BroadcomV3D71Counters *counters in self.counters) {
                uint64_t *const count = [counters countFor:offset];
                if (count != NULL) {
                    *count = 0;
                }
            }
        }];
        [[(BroadcomV3D71Buffer *)visibility memory] syncWritten:YES];
    }
    NSError *late = [self makesWhatIsLate];
    if (late != nil) {
        return late;
    }
    if (![self seesWhatIsCovered]) {
        return failure(MTLCommandBufferErrorOutOfMemory, @"There was no room for a render pass's lists.");
    }
    if (!_isReady && _unseen == nil) {
        [self getsPictures];
    } else if (!_isReady) {
        [self bringsRows];
        _remade = [NSMutableSet set];
        _unmade = [_sampled mutableCopy];
    }
    if (_unmade != nil || _partsUnmade != nil) {
        [self getsCopiesThatAreSeen];
    }
    _isReady = NO; // (in a loop of the command buffer it runs again)
    // The copies that the job stores into: current, for what the job does not draw (nothing to do if they are), before it
    // But not where the job draws all of it anew: what the copy lacks beside the pass is noted after the job.
    // And of one that is tracked what is old in the copy is only noted.
    for (BroadcomV3D71Texture *texture in _copied) {
        if (_only != nil || [self trackedOf:texture] != nil) {
            continue;
        }
        BROADCOMV3D71_PACE(Copies);
        const NSUInteger afresh = _afresh != nil ? [_afresh indexOfObjectIdenticalTo:texture] : NSNotFound;
        if (afresh != NSNotFound) {
            if ([texture startsAfresh:&_afreshAt[afresh]]) {
                continue;
            }
            _afreshAt[afresh] = UINT64_MAX;
        }
        if ([texture updateSampled]) {
            [_remade addObject:texture];
        }
    }
    if (BroadcomV3D71ToldNow() != NULL) {
        BroadcomV3D71ToldNow()->remade += (uint32_t)_remade.count;
    }
    if (_looking != nil) {
        [self tellsReads];
    }
    const uint32_t layers = _layers != nil ? _pass.layers : 1;
    // For tools/caprobe and tools/lists.py: what each job tells the GPU, a file a job
    const char *folder = BroadcomV3D71ListsFolder();
    if (folder != NULL) {
        static _Atomic unsigned count;
        const unsigned number = atomic_fetch_add(&count, 1);
        for (uint32_t layer = 0; layer < layers; layer++) {
            if (layers > 1) {
                [self turnToLayer:layer];
            }
            // one of a pass of several layers is a file for each: "job-012.txt", "job-012-layer1.txt"
            NSString *which = layer == 0 ? @"" : [NSString stringWithFormat:@"-layer%u", layer];
            [[self.dump stringByAppendingFormat:@"# order %u\n# gpu 7.1.%u\n", BroadcomV3D71NextJobOrder(), _device.info->patch]
                writeToFile:[NSString stringWithFormat:@"%s/job-%03u%@.txt", folder, number, which] atomically:YES
                          encoding:NSUTF8StringEncoding error:NULL];
        }
    }
    if (BroadcomV3D71Pretends(_device)) {
        static _Atomic unsigned jobs;
        const unsigned count = atomic_fetch_add(&jobs, 1) + 1;
        if ((count & (count - 1)) == 0) { // 1, 2, 4, ...
            id<MTLTexture> into = [_kept.firstObject isKindOfClass:[BroadcomV3D71Texture class]] ? _kept.firstObject : nil;
            [_device say:[NSString stringWithFormat:@"v3dpretend: %u jobs so far; this one into %lu x %lu of format %lu%s", count,
                                                    (unsigned long)into.width, (unsigned long)into.height, (unsigned long)into.pixelFormat,
                                                    into.iosurface != NULL ? ", a surface" : ""]];
        }
        [self takeCounts];
        return nil;
    }
    if (_device.connection == IO_OBJECT_NULL) {
        return failure(MTLCommandBufferErrorInternal, @"There is no GPU to draw with.");
    }
    // A program's own memory, a surface's for one: the GPU does not see what the CPU's caches hold of it, nor the CPU what the GPU
    // wrote. All that the job stores into, a second attachment and what is resolved into too, is written back and forgotten by the
    // caches before it, so that nothing of them comes over what the GPU writes, and forgotten once more after it. Of a texture
    // that is only sampled the GPU reads the copy, which no cache holds: there is nothing to do, over megabytes for each window. One that
    // it samples in place it reads as what is drawn over.
    {
        BROADCOMV3D71_PACE(Flushes);
        for (id kept in _kept) {
            if ([kept isKindOfClass:[BroadcomV3D71Buffer class]]) {
                [[(BroadcomV3D71Buffer *)kept memory] syncWritten:NO];
            } else if ([kept isKindOfClass:[BroadcomV3D71Texture class]] && (_written == nil || [_written indexOfObjectIdenticalTo:kept] == NSNotFound)
                       && (_sampled == nil || [_sampled indexOfObjectIdenticalTo:kept] == NSNotFound || [(BroadcomV3D71Texture *)kept sampledInPlace])) {
                [self syncs:kept written:NO]; // drawn over, and not stored
            }
        }
        for (BroadcomV3D71Texture *texture in _written) {
            [self syncs:texture written:YES];
        }
        for (BroadcomV3D71Buffer *buffer in _stored) {
            [buffer.memory syncWritten:YES];
        }
    }
    if (_draw.binStart != _draw.binEnd) {
        atomic_fetch_add_explicit(&gHalved[!_pass.halves], 1, memory_order_relaxed);
    }
    struct BroadcomV3D71DrawResult result = {0};
    const size_t told = (_device.info->works & kBroadcomV3D71SkipsTiles) != 0 ? sizeof(_draw) : kBroadcomV3D71DrawBytes;
    {
        BROADCOMV3D71_PACE(Flushes);
        for (BroadcomV3D71Texture *texture in _imaged) {
            [texture beginWriting];
        }
        for (BroadcomV3D71Texture *texture in _copied) {
            [texture beginStoring];
        }
        // (not before: whoever asked in this job's name what its textures hold has his answer by now)
        [self marks:YES];
    }
    kern_return_t called = KERN_SUCCESS;
    uint32_t sorting = 0, drawing = 0; // microseconds
    // Who brings a copy: others may wait for its lock, so never a low rank. And 200 ms at one place of its list, where the largest takes some 6 in all: the processor can make the copy if there
    // is no end, and a limit below the kext's kLeastLimit does not count against the program, whose other passes would have less time for it (V3DJobs::judge()).
    enum { kMostToBring = 200 };
    _draw.milliseconds = !_brings ? BroadcomV3D71Rank() : kMostToBring | (BroadcomV3D71Rank() == kBroadcomV3D71RankLow ? kBroadcomV3D71RankOrdinary : BroadcomV3D71Rank());
    for (uint32_t layer = 0; layer < layers && called == KERN_SUCCESS && result.failed == kBroadcomV3D71DrawDone; layer++) {
        if (layers > 1 && ![self turnToLayer:layer]) {
            called = kIOReturnBadArgument;
            break;
        }
        const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        called = BroadcomV3D71RunOnGPU(_device, kBroadcomV3D71Draw, &_draw, told, &result);
        if (BroadcomV3D71PerfWanted()) {
            BROADCOMV3D71_PACE(Measures);
            [self countCall:clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began result:&result];
        }
        sorting += result.binMicroseconds;
        drawing += result.renderMicroseconds;
        while (called == KERN_SUCCESS && result.failed == kBroadcomV3D71DrawBinning && result.result == (uint32_t)kIOReturnNoSpace && [self takeLongerLists]) {
            called = BroadcomV3D71RunOnGPU(_device, kBroadcomV3D71Draw, &_draw, told, &result);
            sorting += result.binMicroseconds;
            drawing += result.renderMicroseconds;
        }
    }
    _took = sorting + drawing;
    {
        BROADCOMV3D71_PACE(Flushes);
        for (BroadcomV3D71Texture *texture in _written) {
            [self syncs:texture written:YES]; // never left out, also if nobody has locked the surface: the processor reads ahead by itself while the GPU draws
        }
        _doubted = [NSMutableArray array];
        for (BroadcomV3D71Texture *texture in _copied) {
            if (![texture endStoring]) {
                [_doubted addObject:texture];
            }
        }
        [self takeCounts];
        for (BroadcomV3D71Buffer *buffer in _stored) {
            [buffer.memory syncWritten:YES];
            [buffer contentsChanged];
        }
        // what the programs wrote of textures, into their own pixels
        for (BroadcomV3D71Texture *texture in _imaged) {
            [texture.sampledMemory syncWritten:YES];
            [texture takeSampledBack];
        }
    }
    _undrawn = called == KERN_SUCCESS && result.failed == kBroadcomV3D71DrawBinning && result.result == (uint32_t)kIOReturnNoSpace;
    if (called != KERN_SUCCESS) {
        return failure(called == (kern_return_t)kIOReturnOffline ? MTLCommandBufferErrorDeviceRemoved : MTLCommandBufferErrorInternal, // (the connection has ended)
                       [NSString stringWithFormat:@"The GPU's driver did not take a drawing: 0x%x.", called]);
    }
    if (result.failed == kBroadcomV3D71DrawDone) {
        static BOOL aloud;
        static dispatch_once_t aloudOnce;
        dispatch_once(&aloudOnce, ^{
            aloud = getenv("V3DLOG") != NULL;
        });
        if (aloud) { // for tools
            [_device note:[NSString stringWithFormat:@"a job is done: %u us sorting, %u us drawing%s", sorting, drawing, _draw.binEnd - _draw.binStart > 32 ? "" : " (nothing drawn)"]];
        }
        return nil;
    }
    NSString *half = result.failed == kBroadcomV3D71DrawBinning ? @"sorting triangles by tile" : @"drawing the tiles";
    // For tools: with the boot argument v3dfailed=1, the first jobs that fail, as files for tools/lists.py, in the folder of kept
    // functions that did not compile (BroadcomV3D71KeepFailed)
    BroadcomV3D71KeepFailedJob(^{ return self.dump; }, [NSString stringWithFormat:@"%@: 0x%x, address 0x%llx, core 0x%x, queue 0x%x", half, result.result,
                                                                     result.faultAddress, result.coreStatus, result.queueStatus]);
    switch (result.result) {
    case (uint32_t)kIOReturnVMError:
        return failure(MTLCommandBufferErrorPageFault,
                       [NSString stringWithFormat:@"The GPU read or wrote 0x%llx, where it has no memory, while %@.", result.faultAddress, half]);
    case (uint32_t)kIOReturnNoSpace:
        return failure(MTLCommandBufferErrorOutOfMemory, @"The GPU had no more memory for the tiles' lists.");
    case (uint32_t)kIOReturnNoMemory:
        return failure(MTLCommandBufferErrorOutOfMemory, @"The GPU's driver had no page table for this program.");
    // For now: the kext tries again, and the device's later jobs may run. So it is no MTLCommandBufferErrorDeviceRemoved, by which a program looks for another device or gives up. Metal's own word for what is discarded
    // while a GPU recovers is this one
    case (uint32_t)kIOReturnOffline:
        return failure(MTLCommandBufferErrorInternal, @"The GPU has not come back from a reset yet: this was discarded.");
    case (uint32_t)kIOReturnTimeout:
        return failure(MTLCommandBufferErrorTimeout, [NSString stringWithFormat:@"The GPU did not finish %@: status 0x%x, queue 0x%x.", half,
                                                                                 result.coreStatus, result.queueStatus]);
    default:
        return failure(MTLCommandBufferErrorInternal, [NSString stringWithFormat:@"The GPU failed at %@: 0x%x.", half, result.result]);
    }
}

@end

#pragma mark The encoder

// Metal's base class has part of the protocol, which the compiler cannot know; and most of the rest is answered by
// +resolveInstanceMethod: below until it is written.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wprotocol"
#pragma clang diagnostic ignored "-Wobjc-protocol-property-synthesis"
#pragma clang diagnostic ignored "-Wincomplete-implementation"

static const char *const kEncoderProtocols[] = {"MTLRenderCommandEncoder", "MTLRenderCommandEncoderSPI", "MTLCommandEncoder", "MTLCommandEncoderSPI"};

@implementation BroadcomV3D71KeyedDraw

- (void)dealloc
{
    free(tables);
}

@end

@implementation BroadcomV3D71UnsharedDraw
@end

@implementation BroadcomV3D71PatchDraw
@end

/// The list goes on at `to` instead of naming a draw's programs at `names`
static void leave(uint8_t *names, uint32_t to)
{
    uint8_t bytes[kNamesBytes];
    struct List l = {.bytes = bytes, .limit = sizeof(bytes)};
    put_command(&l, BRANCH, .address = to);
    while (l.used < sizeof(bytes)) {
        put_command(&l, NOP);
    }
    memcpy(names, bytes, sizeof(bytes));
}

/// The buffer that a key means
static const struct Bound *boundOf(const struct v3dc_key *key, const struct Bound *vertexBuffers, const struct Bound *fragmentBuffers)
{
    static const struct Bound none;
    return key->buffer < 31 ? &(key->vertex ? vertexBuffers : fragmentBuffers)[key->buffer] : &none;
}

/// How many of a key's bytes the buffer has
static uint32_t bytesThere(const struct v3dc_key *key, const struct Bound *bound)
{
    return bound->bound && bound->bytes != NULL && bound->length > key->offset ? MIN(key->bytes, bound->length - key->offset) : 0;
}

/// What the buffers hold now at the places that decide a pipeline's programs, one after the other.
///
/// What lies past the end of a buffer, or in one that is not set, is zeros here. The function does not read it for these contents, as Metal
/// asks of a program: of a list with room for four a buffer has as many items as the count beside it says. (If it reads there all the same
/// it does so with any programs, and one that needs a buffer that is not set is still not drawn.)
static void contentsInto(uint8_t *to, const struct v3dc_keys *keys, const struct Bound *vertexBuffers, const struct Bound *fragmentBuffers)
{
    for (uint32_t i = 0; i < keys->count; i++) {
        const struct v3dc_key *key = &keys->keys[i];
        const struct Bound *bound = boundOf(key, vertexBuffers, fragmentBuffers);
        const uint32_t there = bytesThere(key, bound);
        if (there != 0) {
            memcpy(to, bound->bytes + key->offset, there);
        }
        memset(to + there, 0, key->bytes - there);
        to += key->bytes;
    }
}

/// The contents now; the same object as a draw lately had, if they are the same
static NSData *contentsOf(const struct Variant *variants, const struct v3dc_keys *keys, const struct Bound *vertexBuffers, const struct Bound *fragmentBuffers)
{
    uint32_t bytes = 0;
    for (uint32_t i = 0; i < keys->count; i++) {
        bytes += keys->keys[i].bytes;
    }
    uint8_t now[1024];
    if (bytes > sizeof(now)) {
        NSMutableData *contents = [NSMutableData dataWithLength:bytes];
        contentsInto(contents.mutableBytes, keys, vertexBuffers, fragmentBuffers);
        return contents;
    }
    contentsInto(now, keys, vertexBuffers, fragmentBuffers);
    for (int k = 0; k < kVariants; k++) {
        __unsafe_unretained NSData *known = variants[k].contents;
        if (known != nil && known.length == bytes && memcmp(known.bytes, now, bytes) == 0) {
            return known;
        }
    }
    return [NSData dataWithBytes:now length:bytes];
}

/// Whether what decides a pipeline's programs is in one of these buffers, which the pass writes
static BOOL keysMeet(const struct v3dc_keys *keys, const struct Bound *vertexBuffers, const struct Bound *fragmentBuffers,
                     NSArray<BroadcomV3D71Buffer *> *stored)
{
    for (uint32_t i = 0; keys != NULL && stored != nil && i < keys->count; i++) {
        if (meets(boundOf(&keys->keys[i], vertexBuffers, fragmentBuffers), stored)) {
            return YES;
        }
    }
    return NO;
}

/// Whether one of these buffers may be written by an address that is not known yet: any but bytes that the program gave with a call
static BOOL keysMayMove(const struct v3dc_keys *keys, const struct Bound *vertexBuffers, const struct Bound *fragmentBuffers)
{
    for (uint32_t i = 0; keys != NULL && i < keys->count; i++) {
        const struct Bound *bound = boundOf(&keys->keys[i], vertexBuffers, fragmentBuffers);
        if (bound->bound && !bound->ours) {
            return YES;
        }
    }
    return NO;
}

/// The argument buffers of a stage in which a draw finds the numbers of its textures and samplers, a bit for each. The processor reads them before the job runs
static uint32_t numbersIn(const struct v3dc_textures *named)
{
    uint32_t buffers = 0;
    for (uint32_t bits = named->elsewhere ? named->textures : 0; bits != 0; bits &= bits - 1) {
        const struct v3dc_place *place = &named->texture_places[__builtin_ctz(bits)];
        buffers |= place->buffer < 31 ? 1u << place->buffer : 0;
    }
    for (uint32_t bits = named->elsewhere ? named->samplers : 0; bits != 0; bits &= bits - 1) {
        const struct v3dc_place *place = &named->sampler_places[__builtin_ctz(bits)];
        buffers |= place->buffer < 31 ? 1u << place->buffer : 0;
    }
    return buffers;
}
static NSString *const kGoesByStored = @"a large function goes by what a draw of the same pass writes";

/// The buffers, by index, in which a draw's fragment function may find known numbers. Of one that the GPU may write before the draw nothing is known
static void piecesOf(uint32_t buffers, const struct Bound *bound, NSArray<BroadcomV3D71Buffer *> *stored, struct BroadcomV3D71Piece *pieces)
{
    memset(pieces, 0, 31 * sizeof(*pieces));
    for (; buffers != 0; buffers &= buffers - 1) {
        const uint32_t k = (uint32_t)__builtin_ctz(buffers);
        const struct Bound *b = &bound[k];
        if (b->bound && !b->hidden && b->bytes != NULL && (stored == nil || !meets(b, stored))) {
            pieces[k] = (struct BroadcomV3D71Piece){k, b->length, b->bytes};
        }
    }
}

/// Whether the buffers of a draw with programs for known numbers hold these when the job runs, and no draw of it writes there
static BOOL numbersHold(const BroadcomV3D71KeyedDraw *draw, NSArray<BroadcomV3D71Buffer *> *stored)
{
    struct BroadcomV3D71Piece pieces[31];
    struct Bound bound[31] = {{0}};
    memcpy(bound, draw->fragmentBuffers, draw->fragmentCount * sizeof(*bound));
    piecesOf(draw->known.buffers, bound, stored, pieces);
    return [draw->known hold:pieces];
}

/// Whether a draw's buffers hold what its programs were made for
static BOOL holdsStill(const BroadcomV3D71KeyedDraw *draw)
{
    const struct v3dc_keys *keys = draw->pipeline.keys;
    const uint8_t *then = draw->contents.bytes;
    for (uint32_t i = 0; then != NULL && i < keys->count; i++) {
        const struct v3dc_key *key = &keys->keys[i];
        const struct Bound *bound = boundOf(key, draw->vertexBuffers, draw->fragmentBuffers);
        const uint32_t there = bound->ours ? 0 : bytesThere(key, bound);
        if (there != 0 && memcmp(bound->bytes + key->offset, then, there) != 0) {
            return NO;
        }
        then += key->bytes;
    }
    return YES;
}

static void samplerRecord(const struct BroadcomV3D71Sampling *sampling, uint8_t *record);

/// The GPU's record of a texture, as Mesa's v3d_setup_texture_shader_state()
void BroadcomV3D71TextureRecord(const struct BroadcomV3D71Sampled *sampled, BOOL compared, uint8_t *record)
{
    _Static_assert(kBroadcomV3D71TextureRecordBytes == V3D71_TEXTURE_SHADER_STATE_length, "the record's size");
    const struct V3D71_TEXTURE_SHADER_STATE state = {
        .image_width = sampled->width & 0x3fff,
        .image_height = sampled->height & 0x3fff,
        .image_depth = sampled->depth,
        .base_level = sampled->baseLevel,
        .max_level = sampled->maxLevel,
        .texture_base_pointer = sampled->address,
        .array_stride_64_byte_aligned = sampled->arrayStride / 64,
        .chroma_offset_x = 1,
        .chroma_offset_y = 1,
        .texture_base_pointer_cb = sampled->address >> 6,
        .texture_base_pointer_cr = sampled->address >> 6,
        .level_0_is_strictly_uif = sampled->uif,
        .level_0_xor_enable = sampled->xor,
        .level_0_ub_pad = sampled->ubPad,
        .extended = sampled->uif,
        .transfer_func = sampled->sRGB ? TRANSFER_FUNC_SRGB : TRANSFER_FUNC_NONE,
        .swizzle_r = sampled->swizzle[0],
        .swizzle_g = sampled->swizzle[1],
        .swizzle_b = sampled->swizzle[2],
        .swizzle_a = sampled->swizzle[3],
        .texture_type = compared ? sampled->comparedType : sampled->type,
    };
    V3D71_TEXTURE_SHADER_STATE_pack(NULL, record, &state);
}

void BroadcomV3D71SamplerRecord(const struct BroadcomV3D71Sampling *sampling, uint8_t *record)
{
    _Static_assert(kBroadcomV3D71SamplerRecordBytes == V3D71_SAMPLER_STATE_length, "the record's size");
    samplerRecord(sampling, record);
}

/// The GPU's record of a sampler, as Mesa's v3d_upload_sampler_state_variant()
static void samplerRecord(const struct BroadcomV3D71Sampling *sampling, uint8_t *record)
{
    struct V3D71_SAMPLER_STATE state = {
        .wrap_s = sampling->wrap[0],
        .wrap_t = sampling->wrap[1],
        .wrap_r = sampling->wrap[2],
        .border_color_mode = sampling->border,
        .border_color_word_0 = sampling->colour[0],
        .border_color_word_1 = sampling->colour[1],
        .border_color_word_2 = sampling->colour[2],
        .border_color_word_3 = sampling->colour[3],
        .depth_compare_function = sampling->compare,
        .min_filter_nearest = sampling->minNearest,
        .mag_filter_nearest = sampling->magNearest,
        .mip_filter_nearest = sampling->mip != 2,
        .min_level_of_detail = MIN(MAX(sampling->leastLevel, 0), 15),
        .max_level_of_detail = MIN(MAX(MAX(sampling->greatestLevel, sampling->leastLevel), 0), 15), // (a program may say less than 0)
        .fixed_bias = MIN(MAX(sampling->bias, -16), 16),
    };
    // Without a mix between levels only the first is sampled; the level may still be a little over it, by which the GPU chooses
    // between the two filters
    if (sampling->mip == 0) {
        state.min_level_of_detail = MIN(state.min_level_of_detail, 1.0f / 256);
        state.max_level_of_detail = MIN(state.max_level_of_detail, 1.0f / 256);
    }
    if (sampling->anisotropy > 1) {
        state.anisotropy_enable = true;
        state.maximum_anisotropy = sampling->anisotropy > 8 ? 3 : sampling->anisotropy > 4 ? 2 : sampling->anisotropy > 2 ? 1 : 0;
    }
    V3D71_SAMPLER_STATE_pack(NULL, record, &state);
}

@implementation BroadcomV3D71RenderCommandEncoder

+ (void)load
{
    static const char *const names[] = {"MTLRenderCommandEncoderSPI", "MTLCommandEncoderSPI"};
    BroadcomV3D71AddProtocols(self, names, 2);
    BroadcomV3D71AnswerMissing(self);
}

+ (BOOL)resolveInstanceMethod:(SEL)selector
{
    return BroadcomV3D71AnswerNothing(self, selector, kEncoderProtocols, sizeof(kEncoderProtocols) / sizeof(kEncoderProtocols[0]))
        || [super resolveInstanceMethod:selector];
}

/// Whether the samples are there after the pass. (MTLStoreActionCustomSampleDepthStore is a store with the samples' places beside it, and
/// these are always the same here.) What is to be told late counts as such until it is.
static BOOL stores(MTLStoreAction action)
{
    return action == MTLStoreActionStore || action == MTLStoreActionStoreAndMultisampleResolve || action == MTLStoreActionCustomSampleDepthStore;
}

static BOOL resolves(MTLStoreAction action)
{
    return action == MTLStoreActionMultisampleResolve || action == MTLStoreActionStoreAndMultisampleResolve;
}

/// How the CPU mixes the samples of a format that the GPU does not mix. None for integers, whose mix Metal leaves open too.
static enum Mixing mixingOf(MTLPixelFormat format)
{
    switch (BroadcomV3D71WithAlpha(format)) {
    case MTLPixelFormatR32Float: case MTLPixelFormatRG32Float: case MTLPixelFormatRGBA32Float: return kMixesFloats;
    case MTLPixelFormatR16Unorm: case MTLPixelFormatRG16Unorm: case MTLPixelFormatRGBA16Unorm: return kMixesUnsigned16;
    case MTLPixelFormatR16Snorm: case MTLPixelFormatRG16Snorm: case MTLPixelFormatRGBA16Snorm: return kMixesSigned16;
    case MTLPixelFormatR8Snorm: case MTLPixelFormatRG8Snorm: case MTLPixelFormatRGBA8Snorm: return kMixesSigned8;
    case MTLPixelFormatRGB9E5Float: return kMixesShared;
    case MTLPixelFormatR8Unorm_sRGB: case MTLPixelFormatRG8Unorm_sRGB: return kMixesCurved; // as light
    case MTLPixelFormatBGRA10_XR: case MTLPixelFormatBGRA10_XR_sRGB: case MTLPixelFormatBGR10_XR_sRGB: return kMixesExtended; // and the GPU BGR10_XR
    default: return kMixesNothing;
    }
}

/// Has the pass mix a colour attachment's samples into its resolve texture. Nil, or why it cannot.
static NSString *resolveOf(MTLRenderPassColorAttachmentDescriptor *colour, struct Colour *c)
{
    id<MTLTexture> resolve = colour.resolveTexture;
    c->resolves = c->mixes = NO;
    if (c->picture.samples != 4 || ![(id)resolve isKindOfClass:[BroadcomV3D71Texture class]] || resolve.pixelFormat != colour.texture.pixelFormat
        || ![(BroadcomV3D71Texture *)resolve picture:&c->resolved atLevel:colour.resolveLevel slice:colour.resolveSlice
                                          depthPlane:colour.resolveDepthPlane]
        || c->resolved.samples != 1) {
        return @"is to be resolved into a texture that is not one sample of its format";
    }
    // the GPU mixes the samples of these two alone (Mesa's format_supports_tlb_resolve), and of others it takes the first
    if ((c->target->held == V3D_INTERNAL_TYPE_8 || c->target->held == V3D_INTERNAL_TYPE_16F) && mixingOf(resolve.pixelFormat) == kMixesNothing) {
        c->resolves = YES;
        return nil;
    }
    if (mixingOf(resolve.pixelFormat) == kMixesNothing) {
        return @"is to be resolved, and there is no mix of integers";
    }
    if (c->resolvedFlips) {
        return @"is to be resolved upside down, which is not written";
    }
    c->mixes = YES;
    return nil;
}

/// Has the pass store the first sample of each pixel's depth, or of its stencil, into the attachment's resolve texture, or the CPU choose
/// one when the pass is done: that is Metal's
/// filter if a program says nothing. Nil, or why it cannot; the pass is drawn without it then.
static NSString *resolveDepthOf(MTLRenderPassDescriptor *descriptor, BOOL stencil, struct DepthStencil *zs)
{
    MTLRenderPassAttachmentDescriptor *from = stencil ? descriptor.stencilAttachment : descriptor.depthAttachment;
    BroadcomV3D71Texture *to = (BroadcomV3D71Texture *)from.resolveTexture;
    struct BroadcomV3D71Picture unused, *resolved = stencil ? &zs->resolvedStencil : &zs->resolvedDepth;
    // a stencil that goes with the depth chosen is the first one where the depth is
    const BOOL chooses = descriptor.depthAttachment.depthResolveFilter != MTLMultisampleDepthResolveFilterSample0
        && (!stencil || (descriptor.stencilAttachment.stencilResolveFilter == MTLMultisampleStencilResolveFilterDepthResolvedSample
                         && zs->depth.samples == 4));
    if ((stencil ? zs->stencil : zs->depth).samples != 4 || ![(id)to isKindOfClass:[BroadcomV3D71Texture class]] || to.pixelFormat != from.texture.pixelFormat
        || ![to depth:stencil ? &unused : resolved stencil:stencil ? resolved : &unused atLevel:from.resolveLevel slice:from.resolveSlice]
        || resolved->samples != 1) {
        return [NSString stringWithFormat:@"the %s is not resolved into a texture that is not one sample of its format", stencil ? "stencil" : "depth"];
    }
    *(stencil ? chooses ? &zs->choosesStencil : &zs->resolvesStencil : chooses ? &zs->choosesDepth : &zs->resolvesDepth) = YES;
    return nil;
}

/// What the pass does with a colour attachment. Nil, or why it cannot be drawn into.
static NSString *colourOf(MTLRenderPassColorAttachmentDescriptor *colour, struct Colour *c, NSMutableArray *kept, NSMutableArray *written,
                          NSMutableArray *copied)
{
    id<MTLTexture> texture = colour.texture;
    if (![(id)texture isKindOfClass:[BroadcomV3D71Texture class]]) {
        return @"has no texture of this device";
    }
    c->target = targetFor(texture.pixelFormat);
    if (c->target == NULL) {
        return [NSString stringWithFormat:@"has pixel format %lu, which the GPU does not draw into", (unsigned long)texture.pixelFormat];
    }
    if (![(BroadcomV3D71Texture *)texture picture:&c->picture atLevel:colour.level slice:colour.slice depthPlane:colour.depthPlane]) {
        return [NSString stringWithFormat:@"has no level %lu of slice %lu", (unsigned long)colour.level, (unsigned long)colour.slice];
    }
    [kept addObject:texture];
    const BOOL memoryless = [(BroadcomV3D71Texture *)texture memoryless];
    c->loads = colour.loadAction == MTLLoadActionLoad && !memoryless;
    const MTLStoreAction store = colour.storeAction;
    c->stores = (store == MTLStoreActionStore || store == MTLStoreActionStoreAndMultisampleResolve || store == MTLStoreActionUnknown) && !memoryless;
    if (c->stores) {
        [written addObject:texture];
        // a texture that has been sampled, whose copy is kept: the pass stores into the copy as well (a backdrop, a blur's level). Not upside down: the copy is in
        // blocks, and what the GPU does with those then is not known. It is made anew
        BroadcomV3D71Memory *copy = nil;
        for (int tries = c->picture.samples == 1 && !colour.yInvert ? 2 : 0; tries > 0; tries--) { // (twice at most: another thread may give the copy back that was just made)
            copy = [(BroadcomV3D71Texture *)texture copyPicture:&c->copyAddress format:&c->copyFormat height:&c->copyHeight bytes:&c->copyBytes
                                                        atLevel:colour.level slice:colour.slice depthPlane:colour.depthPlane];
            if (copy != nil || c->loads || tries == 1 || ![(BroadcomV3D71Texture *)texture getsCopyEarly]) {
                break;
            }
        }
        if (copy != nil) {
            c->storesCopy = YES;
            [copied addObject:texture];
            [kept addObject:copy];
        }
    }
    c->flips = colour.yInvert;
    if (c->flips && c->picture.samples == 4) {
        return @"has four samples and is upside down, which is not written";
    }
    if (c->flips && c->picture.blockRows != 0) {
        return @"is in blocks and upside down, which is not written"; // (no texture of one sample is so today)
    }
    if (resolves(store)) {
        NSString *why = resolveOf(colour, c);
        if (why != nil) {
            return why;
        }
        [kept addObject:colour.resolveTexture];
        [written addObject:colour.resolveTexture];
    }
    // A pass that does not clear may find anything in its picture: the GPU starts every tile with the clear colour, here black.
    MTLClearColor clear = colour.loadAction == MTLLoadActionClear ? colour.clearColor : MTLClearColorMake(0, 0, 0, 0);
    if (BroadcomV3D71WithAlpha(texture.pixelFormat) != texture.pixelFormat) {
        clear.alpha = 1; // nobody's, and no draw writes it
    }
    clearWords(c->target, clear, c->clear);
    return nil;
}

/// Of a picture that is larger than the pass, and whose copy for sampling the pass stores into: what the GPU stores beyond the pass, up to
/// the edge of a tile, need not be the same in the picture's two orders of pixels. So these strips of the copy are old after the pass, and
/// no more than these: Core Animation's own textures are larger than what it draws into them, for a whole screen by 8 rows, and a copy of
/// all of it for each pass takes most of a core. Adds what is to be called when the job is done.
static void edgesOf(MTLRenderPassColorAttachmentDescriptor *colour, const struct Colour *c, const struct Pass *pass, NSMutableArray *edges)
{
    const NSUInteger right = MIN(((NSUInteger)pass->width + pass->tileWidth - 1) / pass->tileWidth * pass->tileWidth, (NSUInteger)c->picture.width);
    const NSUInteger bottom = MIN(((NSUInteger)pass->height + pass->tileHeight - 1) / pass->tileHeight * pass->tileHeight, (NSUInteger)c->picture.height);
    BroadcomV3D71Texture *texture = (BroadcomV3D71Texture *)colour.texture;
    // the layers of a pass are slices, or the steps of a texture of three dimensions
    const NSUInteger deep = texture.textureType == MTLTextureType3D ? pass->layers : 1, slices = deep > 1 ? 1 : pass->layers;
    const NSUInteger plane = colour.depthPlane, level = colour.level;
    for (NSUInteger slice = colour.slice; slice < colour.slice + slices; slice++) {
        if (right > pass->width) {
            const MTLRegion strip = MTLRegionMake3D(pass->width, 0, plane, right - pass->width, bottom, deep);
            [edges addObject:^{ [texture contentsChangedIn:strip level:level slice:slice]; }];
        }
        if (bottom > pass->height) {
            const MTLRegion strip = MTLRegionMake3D(0, pass->height, plane, MIN(right, (NSUInteger)pass->width), bottom - pass->height, deep);
            [edges addObject:^{ [texture contentsChangedIn:strip level:level slice:slice]; }];
        }
    }
}

/// What the pass does with its depth and its stencil. Nil, or why it cannot.
static NSString *depthStencilOf(MTLRenderPassDescriptor *descriptor, struct DepthStencil *zs, BOOL *hasDepth, BOOL *hasStencil, NSMutableArray *kept)
{
    *zs = (struct DepthStencil){.internal = V3D_INTERNAL_TYPE_DEPTH_32F, .depthFormat = V3D_OUTPUT_IMAGE_FORMAT_D32F,
                                .clearDepth = (float)descriptor.depthAttachment.clearDepth,
                                .clearStencil = descriptor.stencilAttachment.clearStencil & 0xff};
    MTLRenderPassDepthAttachmentDescriptor *depth = descriptor.depthAttachment;
    MTLRenderPassStencilAttachmentDescriptor *stencil = descriptor.stencilAttachment;
    struct BroadcomV3D71Picture unused;
    if (depth.texture != nil) {
        if (![(id)depth.texture isKindOfClass:[BroadcomV3D71Texture class]]) {
            return @"its depth attachment has no texture of this device";
        }
        switch (depth.texture.pixelFormat) {
        case MTLPixelFormatDepth32Float:
        case MTLPixelFormatDepth32Float_Stencil8:
            break;
        case MTLPixelFormatDepth16Unorm:
            zs->internal = V3D_INTERNAL_TYPE_DEPTH_16;
            zs->depthFormat = V3D_OUTPUT_IMAGE_FORMAT_D16;
            break;
        default:
            return [NSString stringWithFormat:@"its depth attachment has pixel format %lu, which the GPU does not draw into",
                                              (unsigned long)depth.texture.pixelFormat];
        }
        if (![(BroadcomV3D71Texture *)depth.texture depth:&zs->depth stencil:&unused atLevel:depth.level slice:depth.slice] || zs->depth.samples == 0) {
            return @"its depth attachment has no such picture";
        }
        if (depth.yInvert) {
            return @"its depth attachment is upside down, which is not written";
        }
        *hasDepth = YES;
        zs->loadsDepth = depth.loadAction == MTLLoadActionLoad;
        zs->storesDepth = stores(depth.storeAction) || depth.storeAction == MTLStoreActionUnknown;
        if ([(BroadcomV3D71Texture *)depth.texture memoryless]) {
            zs->loadsDepth = zs->storesDepth = NO;
        }
        if (depth.loadAction != MTLLoadActionClear) {
            zs->clearDepth = 1.0f;
        }
        [kept addObject:depth.texture];
    }
    if (stencil.texture != nil) {
        if (![(id)stencil.texture isKindOfClass:[BroadcomV3D71Texture class]]) {
            return @"its stencil attachment has no texture of this device";
        }
        if (![(BroadcomV3D71Texture *)stencil.texture depth:&unused stencil:&zs->stencil atLevel:stencil.level slice:stencil.slice]
            || zs->stencil.samples == 0) {
            return [NSString stringWithFormat:@"its stencil attachment has pixel format %lu, which the GPU does not draw into",
                                              (unsigned long)stencil.texture.pixelFormat];
        }
        if (stencil.yInvert) {
            return @"its stencil attachment is upside down, which is not written";
        }
        *hasStencil = YES;
        zs->loadsStencil = stencil.loadAction == MTLLoadActionLoad;
        zs->storesStencil = stores(stencil.storeAction) || stencil.storeAction == MTLStoreActionUnknown;
        if ([(BroadcomV3D71Texture *)stencil.texture memoryless]) {
            zs->loadsStencil = zs->storesStencil = NO;
        }
        if (stencil.loadAction != MTLLoadActionClear) {
            zs->clearStencil = 0;
        }
        [kept addObject:stencil.texture];
    }
    if (*hasDepth && *hasStencil && zs->depth.samples != zs->stencil.samples) {
        return @"its depth and its stencil have different numbers of samples";
    }
    return nil;
}

/// Where a program wants the samples of a pixel: where the GPU has them (as Mesa's v3d_get_sample_position() has these), all in the pixel's middle, or elsewhere
enum Places { kPlacesOwn, kPlacesMiddle, kPlacesOther };

/// (All in the middle is what Apple's OpenGL asks for while GL_MULTISAMPLE is off, also of a pass that only clears.)
static enum Places placesOfSamples(MTLRenderPassDescriptor *descriptor, uint32_t samples)
{
    // two are where the device says, or where Apple's GPUs have them: nobody moved those either
    static const MTLSamplePosition two[2][2] = {{{.25f, .375f}, {.75f, .625f}}, {{.75f, .75f}, {.25f, .25f}}};
    static const MTLSamplePosition four[4] = {{.375f, .125f}, {.875f, .375f}, {.125f, .625f}, {.625f, .875f}};
    MTLSamplePosition wanted[4];
    const NSUInteger count = [descriptor getSamplePositions:NULL count:0];
    if (count == 0) {
        return kPlacesOwn;
    }
    if (count > 4) {
        return kPlacesOther;
    }
    [descriptor getSamplePositions:wanted count:count];
    BOOL middle = YES, own = count == 4;
    for (NSUInteger i = 0; i < count; i++) { // (to half a step of the places that Metal has)
        middle &= fabsf(wanted[i].x - .5f) <= .03125f && fabsf(wanted[i].y - .5f) <= .03125f;
        own &= fabsf(wanted[i].x - four[i].x) <= .03125f && fabsf(wanted[i].y - four[i].y) <= .03125f;
    }
    if (middle) { // (which is the one place of a pass of one sample, however many OpenGL has left there)
        return samples == 1 ? kPlacesOwn : kPlacesMiddle;
    }
    own |= count == 2 && (memcmp(wanted, two[0], sizeof(two[0])) == 0 || memcmp(wanted, two[1], sizeof(two[1])) == 0);
    return own && samples == 4 ? kPlacesOwn : kPlacesOther;
}

/// What the pass draws into when it draws into this layer, from what it does with the first. NO: an attachment has no such layer.
static BOOL passOfLayer(MTLRenderPassDescriptor *descriptor, const struct Pass *first, uint32_t layer, struct Pass *pass)
{
    *pass = *first;
    for (uint32_t i = 0; i < pass->targets; i++) {
        struct Colour *c = &pass->colours[i];
        MTLRenderPassColorAttachmentDescriptor *from = descriptor.colorAttachments[i];
        // the planes of a texture of three dimensions are its layers
        const NSUInteger slices = from.texture.textureType == MTLTextureType3D ? 0 : layer, planes = layer - slices;
        const NSUInteger resolveSlices = from.resolveTexture.textureType == MTLTextureType3D ? 0 : layer, resolvePlanes = layer - resolveSlices;
        if (c->target == NULL) {
            continue;
        }
        if (c->isData) {
            c->picture.address += layer * c->copyStride;
            continue;
        }
        if (c->isAlpha) {
            from = descriptor.colorAttachments[i - V3DC_ALPHA_PLACE];
            if (![(BroadcomV3D71Texture *)from.texture alphaPicture:&c->picture atLevel:from.level slice:from.slice + layer]) {
                return NO;
            }
            continue;
        }
        if (![(BroadcomV3D71Texture *)from.texture picture:&c->picture atLevel:from.level slice:from.slice + slices depthPlane:from.depthPlane + planes]
            || ((c->resolves || c->mixes) && ![(BroadcomV3D71Texture *)from.resolveTexture picture:&c->resolved atLevel:from.resolveLevel
                                                                               slice:from.resolveSlice + resolveSlices
                                                                          depthPlane:from.resolveDepthPlane + resolvePlanes])) {
            return NO;
        }
        c->copyAddress += layer * c->copyStride;
    }
    struct DepthStencil *zs = &pass->zs;
    struct BroadcomV3D71Picture unused;
    MTLRenderPassAttachmentDescriptor *depth = descriptor.depthAttachment, *stencil = descriptor.stencilAttachment;
    return (depth.texture == nil
            || [(BroadcomV3D71Texture *)depth.texture depth:&zs->depth stencil:&unused atLevel:depth.level slice:depth.slice + layer])
        && (stencil.texture == nil
            || [(BroadcomV3D71Texture *)stencil.texture depth:&unused stencil:&zs->stencil atLevel:stencil.level slice:stencil.slice + layer])
        && (!(zs->resolvesDepth || zs->choosesDepth)
            || [(BroadcomV3D71Texture *)depth.resolveTexture depth:&zs->resolvedDepth stencil:&unused atLevel:depth.resolveLevel
                                                             slice:depth.resolveSlice + layer])
        && (!(zs->resolvesStencil || zs->choosesStencil)
            || [(BroadcomV3D71Texture *)stencil.resolveTexture depth:&unused stencil:&zs->resolvedStencil atLevel:stencil.resolveLevel
                                                               slice:stencil.resolveSlice + layer]);
}

/// What moves a texture's pixels into its copy as they are, whatever they mean. NULL: the GPU does not do that, as the processor makes other pixels of the rows (-lacksByCells), or as it is
/// a depth, which is no colour, or larger than a pass can be
static const struct Target *targetBringing(BroadcomV3D71Texture *texture)
{
    const BOOL can = texture.lacksByCells && targetFor(texture.pixelFormat) != NULL && MAX(texture.width, texture.height) <= (NSUInteger)kBroadcomV3D71MostPixels;
    return can ? targetOfBytes(BroadcomV3D71BytesPerPixel(texture.pixelFormat)) : NULL;
}

BOOL BroadcomV3D71CanBring(BroadcomV3D71Texture *texture)
{
    return targetBringing(texture) != NULL;
}

BroadcomV3D71Job *BroadcomV3D71JobBringing(BroadcomV3D71Device *device, BroadcomV3D71Texture *texture, const struct BroadcomV3D71Cells *cells)
{
    MTLRenderPassColorAttachmentDescriptor *colour = [MTLRenderPassColorAttachmentDescriptor new];
    colour.texture = (id<MTLTexture>)texture;
    colour.loadAction = MTLLoadActionLoad;
    colour.storeAction = MTLStoreActionStore;
    const struct BroadcomV3D71Box around = BroadcomV3D71AroundCells(cells);
    struct Pass pass = {.targets = 1, .layers = 1};
    NSMutableArray *kept = [NSMutableArray array], *written = [NSMutableArray array], *copied = [NSMutableArray array];
    struct Colour *const c = &pass.colours[0];
    const struct Target *const target = targetBringing(texture);
    if (target == NULL || colourOf(colour, c, kept, written, copied) != nil || !c->storesCopy) {
        return nil;
    }
    const NSUInteger pixelBytes = BroadcomV3D71BytesPerPixel(texture.pixelFormat);
    if (c->picture.blockRows != 0 || c->picture.address % pixelBytes != 0 || c->picture.rowBytes % pixelBytes != 0) {
        return nil; // (lines that do not begin at a pixel's place: nobody has seen what the GPU makes of these)
    }
    c->target = target;
    memset(c->clear, 0, sizeof(c->clear)); // each tile is loaded whole, and never seen as cleared
    c->stores = NO;
    pass.width = (uint32_t)c->picture.width;
    pass.height = (uint32_t)c->picture.height;
    pass.left = around.left;
    pass.top = around.top;
    pass.right = MIN((uint32_t)around.right, pass.width);
    pass.bottom = MIN((uint32_t)around.bottom, pass.height);
    if (MAX(pass.width, pass.height) > kBroadcomV3D71MostPixels || pass.left >= pass.right || pass.top >= pass.bottom) {
        return nil;
    }
    tileSize(4 * c->target->words, NO, &pass.tileWidth, &pass.tileHeight);
    BroadcomV3D71Job *job = [BroadcomV3D71Job alloc];
    job->_only = [NSData dataWithBytes:cells length:sizeof(*cells)]; // (for the lists that it writes at once)
    job = [job initWithDevice:device pass:&pass keeping:kept binStart:0 binEnd:0 head:NULL];
    job.written = @[]; // and it says nothing of the copy: who has the copy's lock knows. So nothing of the job may ask for that lock
    if (job != nil) {
        job->_isReady = job->_brings = YES;
    }
    return job;
}

/// How many bytes functions may have of their own for each pixel of a tile of this pass: MTLRenderPassDescriptor.imageblockSampleLength says what they need, and the pass's colours
/// are in that number as well (each has its own place in an image block without a layout of its own). So it is no more than what all this GPU's functions may have, and less where
/// colours have the render targets: a pass is not refused for a number that is too large, but a draw is left out whose function has more than is here (tooMuchData).
/// Room for them makes the pass's tiles smaller. Most passes say nothing, and have none.
static uint32_t dataBytesOf(MTLRenderPassDescriptor *descriptor, const struct Pass *pass)
{
    uint32_t bytes = 0;
    const NSUInteger wanted = MIN(descriptor.imageblockSampleLength, (NSUInteger)kMostData);
    for (uint32_t i = kMostColours; bytes < wanted && i > 0 && pass->colours[i - 1].target == NULL; i--) {
        bytes += 16;
    }
    return bytes;
}

- (instancetype)initWithCommandBuffer:(BroadcomV3D71CommandBuffer *)buffer descriptor:(MTLRenderPassDescriptor *)descriptor
{
    BroadcomV3D71Device *device = (BroadcomV3D71Device *)buffer.device;
    struct Pass pass = {.width = UINT32_MAX, .height = UINT32_MAX};
    NSMutableArray *kept = [NSMutableArray array], *written = [NSMutableArray array], *copied = [NSMutableArray array];
    NSString *refused = nil;
    uint32_t colourBytes = 0, samples = 0;
    MTLRenderPassColorAttachmentDescriptorArray *attachments = descriptor.colorAttachments;
    const BOOL looks = [attachments respondsToSelector:@selector(_descriptorAtIndex:)];
    for (uint32_t i = 0; i < kMostColours && refused == nil; i++) {
        // -objectAtIndexedSubscript: makes a descriptor for each place that the program left out
        MTLRenderPassColorAttachmentDescriptor *colour = looks ? [(id<GivenAttachments>)attachments _descriptorAtIndex:i] : attachments[i];
        if (colour.texture == nil) {
            continue;
        }
        NSString *why = colourOf(colour, &pass.colours[i], kept, written, copied);
        if (why != nil) {
            refused = [NSString stringWithFormat:@"colour attachment %u %@", i, why];
            break;
        }
        pass.targets = i + 1;
        pass.samples2 |= colour.texture.sampleCount == 2;
        colourBytes += 4 * pass.colours[i].target->words;
        pass.width = MIN(pass.width, (uint32_t)pass.colours[i].picture.width);
        pass.height = MIN(pass.height, (uint32_t)pass.colours[i].picture.height);
        if (samples != 0 && samples != pass.colours[i].picture.samples) {
            refused = @"its attachments have different numbers of samples";
        }
        samples = pass.colours[i].picture.samples;
    }
    // The alpha of a colour that has it apart: loaded, cleared and stored as the colour is
    for (uint32_t i = 0; i < kMostColours && refused == nil; i++) {
        const struct Colour *colour = &pass.colours[i];
        if (colour->target == NULL || !BroadcomV3D71HasPlanes(colour->target->format)) {
            continue;
        }
        MTLRenderPassColorAttachmentDescriptor *from = attachments[i];
        struct Colour *alpha = &pass.colours[MIN(i + V3DC_ALPHA_PLACE, kMostColours - 1u)];
        if (i >= V3DC_ALPHA_PLACE || alpha->target != NULL) {
            refused = [NSString stringWithFormat:@"colour attachment %u has its alpha apart, for which the GPU has no attachment left", i];
            break;
        }
        *alpha = (struct Colour){.target = &kAlphaApart, .isAlpha = YES, .loads = colour->loads, .stores = colour->stores, .flips = colour->flips};
        if (![(BroadcomV3D71Texture *)from.texture alphaPicture:&alpha->picture atLevel:from.level slice:from.slice]) {
            refused = [NSString stringWithFormat:@"colour attachment %u has no alpha at level %lu", i, (unsigned long)from.level];
        }
        clearWords(alpha->target, from.loadAction == MTLLoadActionClear ? from.clearColor : MTLClearColorMake(0, 0, 0, 0), alpha->clear);
        pass.targets = MAX(pass.targets, i + V3DC_ALPHA_PLACE + 1);
        colourBytes += 4 * alpha->target->words;
    }
    const NSUInteger sides[2] = {descriptor.tileWidth ?: 32, descriptor.tileHeight ?: 32};
    const BOOL tiles = sides[0] <= 32 && sides[1] <= 32 && (sides[0] & (sides[0] - 1)) == 0 && (sides[1] & (sides[1] - 1)) == 0;
    pass.metalWidth = tiles ? (uint32_t)sides[0] : 0;
    pass.metalHeight = tiles ? (uint32_t)sides[1] : 0;
    // What functions keep in the tile has the last places, 16 bytes in each from the last one down, whatever the pipelines are: they need not agree on more
    // (and none in a pass of several samples a pixel, which no such function draws into: the compiler refuses them)
    pass.dataBytes = refused == nil && samples <= 1 && descriptor.depthAttachment.texture.sampleCount <= 1 ? dataBytesOf(descriptor, &pass) : 0;
    for (uint32_t bytes = 0, i = kMostColours; bytes < pass.dataBytes; bytes += 16) {
        pass.colours[--i] = (struct Colour){.target = targetFor(MTLPixelFormatRGBA32Uint), .isData = YES};
        colourBytes += 16;
    }
    BOOL hasDepth = NO, hasStencil = NO;
    if (refused == nil) {
        refused = depthStencilOf(descriptor, &pass.zs, &hasDepth, &hasStencil, kept);
    }
    if (refused == nil && (hasDepth || hasStencil)) {
        const struct BroadcomV3D71Picture *zs = hasDepth ? &pass.zs.depth : &pass.zs.stencil;
        pass.width = MIN(pass.width, (uint32_t)zs->width);
        pass.height = MIN(pass.height, (uint32_t)zs->height);
        if (samples != 0 && samples != zs->samples) {
            refused = @"its colour and its depth or stencil have different numbers of samples";
        }
        samples = zs->samples;
        pass.samples2 |= (hasDepth ? descriptor.depthAttachment : descriptor.stencilAttachment).texture.sampleCount == 2;
    }
    if (refused == nil && pass.targets == 0 && !hasDepth && !hasStencil) {
        // a pass without attachments: its size is given
        pass.width = (uint32_t)MIN(descriptor.renderTargetWidth, (NSUInteger)UINT32_MAX);
        pass.height = (uint32_t)MIN(descriptor.renderTargetHeight, (NSUInteger)UINT32_MAX);
        samples = (uint32_t)MAX(descriptor.defaultRasterSampleCount, (NSUInteger)1);
        pass.samples2 = samples == 2;
        samples = pass.samples2 ? 4 : samples;
        if (samples != 1 && samples != 4) {
            refused = [NSString stringWithFormat:@"it draws %u samples for a pixel, and the GPU 1, 2 or 4", samples];
        }
    } else if (refused == nil) {
        // and one with attachments may be made smaller than they are
        pass.width = descriptor.renderTargetWidth != 0 ? (uint32_t)MIN((NSUInteger)pass.width, descriptor.renderTargetWidth) : pass.width;
        pass.height = descriptor.renderTargetHeight != 0 ? (uint32_t)MIN((NSUInteger)pass.height, descriptor.renderTargetHeight) : pass.height;
    }
    // (whether the lines that such a pass leaves are the picture's first or its last is not known)
    for (uint32_t i = 0; i < pass.targets && refused == nil; i++) {
        if (pass.colours[i].target != NULL && pass.colours[i].flips && pass.colours[i].picture.height != pass.height) {
            refused = [NSString stringWithFormat:@"colour attachment %u is higher than the pass and upside down, which is not written", i];
        }
    }
    pass.targets = pass.dataBytes != 0 ? kMostColours : pass.targets;
    pass.targets = MAX(pass.targets, 1u); // the GPU has one render target at least: unused, if the pass has none
    pass.samples4 = samples == 4;
    const uint32_t most = pass.samples4 ? (uint32_t)BroadcomV3D71MostPixelsOfFour() : kBroadcomV3D71MostPixels;
    if (refused == nil && (pass.width == 0 || pass.height == 0 || pass.width > most || pass.height > most)) {
        refused = [NSString stringWithFormat:@"%u by %u pixels are not what the GPU draws", pass.width, pass.height];
    }
    pass.layers = (uint32_t)MIN(MAX(descriptor.renderTargetArrayLength, (NSUInteger)1), (NSUInteger)UINT32_MAX);
    if (refused == nil && pass.layers > 1) {
        struct Pass last;
        if (pass.layers > kMostLayers || !passOfLayer(descriptor, &pass, pass.layers - 1, &last)) {
            refused = [NSString stringWithFormat:@"it draws into %u layers, which its attachments do not have", pass.layers];
        }
        for (uint32_t i = 0; refused == nil && i < pass.targets; i++) {
            struct Colour *c = &pass.colours[i];
            MTLRenderPassColorAttachmentDescriptor *colour = descriptor.colorAttachments[i];
            const NSUInteger more = pass.layers - 1, deep = colour.texture.textureType == MTLTextureType3D;
            uint64_t address;
            uint8_t format;
            uint32_t height, bytes;
            // the copy for sampling has its layers one like the other, too
            if (c->storesCopy
                && [(BroadcomV3D71Texture *)colour.texture copyPicture:&address format:&format height:&height bytes:&bytes atLevel:colour.level
                                                                 slice:colour.slice + (deep ? 0 : more)
                                                            depthPlane:colour.depthPlane + (deep ? more : 0)] != nil
                && address > c->copyAddress && format == c->copyFormat && height == c->copyHeight) {
                c->copyStride = (address - c->copyAddress) / more;
            } else if (c->storesCopy) {
                c->storesCopy = NO;
                [copied removeObjectIdenticalTo:colour.texture];
            }
        }
    }
    if (refused != nil) {
        [device say:[@"no render pass: " stringByAppendingString:refused]];
        [buffer lacksEncoder:[@"no render pass: " stringByAppendingString:refused]];
        return nil;
    }
    const enum Places places = placesOfSamples(descriptor, samples); // (nothing to a pass that draws nothing: whyNotThere)
    pass.middle = places == kPlacesMiddle;
    pass.elsewhere = places == kPlacesOther;
    tileSize(MAX(colourBytes, 4u), pass.samples4, &pass.tileWidth, &pass.tileHeight);
    NSMutableArray *edges = nil, *afresh = nil;
    for (uint32_t i = 0; i < pass.targets; i++) {
        const struct Colour *c = &pass.colours[i];
        BOOL twice = NO; // two levels of one texture: which of them was drawn would not be known after the job
        for (uint32_t k = 0; k < pass.targets; k++) {
            twice |= k != i && descriptor.colorAttachments[k].texture == descriptor.colorAttachments[i].texture;
        }
        if (c->storesCopy && !c->loads && !twice && pass.layers == 1 && [(BroadcomV3D71Texture *)descriptor.colorAttachments[i].texture isOnePicture]) {
            afresh = afresh ?: [NSMutableArray array];
            [afresh addObject:descriptor.colorAttachments[i].texture];
        }
        if (c->storesCopy && (c->picture.width > pass.width || c->picture.height > pass.height)) {
            edges = edges ?: [NSMutableArray array];
            edgesOf(descriptor.colorAttachments[i], c, &pass, edges);
        }
    }
    self = [super initWithCommandBuffer:buffer];
    if (self == nil) {
        return nil;
    }
    _buffer = buffer;
    _device = device;
    _kept = kept;
    _viewports[0] = (MTLViewport){0, 0, (double)pass.width, (double)pass.height, 0, 1};
    _scissors[0] = (MTLScissorRect){0, 0, pass.width, pass.height};
    _viewportCount = _scissorCount = _viewCount = 1;
    [self turnToViewport:0];
    _winding = MTLWindingClockwise;
    _stateChanged = kToldEverything;
    _depthAttached = hasDepth;
    _stencilAttached = hasStencil;
    _pass = pass;
    _lineWidth = 1.0f;
    _depthGreatest = 1.0f;
    _descriptor = [descriptor copy];
    if (BroadcomV3D71TellsPictures()) {
        _told = [NSMutableArray array];
        _encodedFrom = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    }
    _fromBehind = [descriptor respondsToSelector:@selector(openGLModeEnabled)] && descriptor.openGLModeEnabled;
    _visibility = [(id)descriptor.visibilityResultBuffer isKindOfClass:[BroadcomV3D71Buffer class]] ? descriptor.visibilityResultBuffer : nil;
    if (_visibility != nil) {
        [_kept addObject:_visibility];
    }
    if (pass.zs.storesDepth) {
        [written addObject:descriptor.depthAttachment.texture];
    }
    if (pass.zs.storesStencil) {
        [written addObject:descriptor.stencilAttachment.texture];
    }
    _written = written;
    _copied = copied;
    _edges = edges;
    _afresh = afresh;
    if (hasDepth && resolves(descriptor.depthAttachment.storeAction)) {
        [self resolveDepth:NO];
    }
    if (hasStencil && resolves(descriptor.stencilAttachment.storeAction)) {
        [self resolveDepth:YES];
    }
    return self;
}

/// The resolve of the depth, or of the stencil, that the program wants. What cannot be is said in the command buffer's error.
- (void)resolveDepth:(BOOL)stencil
{
    NSString *why = resolveDepthOf(_descriptor, stencil, &_pass.zs);
    if (why != nil) {
        [_device say:why];
        [_buffer lacks:why];
        return;
    }
    id<MTLTexture> resolve = stencil ? _descriptor.stencilAttachment.resolveTexture : _descriptor.depthAttachment.resolveTexture;
    [_kept addObject:resolve];
    _written = BroadcomV3D71Joined(_written, nil, resolve);
}

/// The texture of an attachment whose samples the CPU has to see after the pass: the attachment's, or if that is nowhere in memory
/// (MTLStorageModeMemoryless) another one like it, for this pass alone
- (BroadcomV3D71Texture *)samplesOf:(MTLRenderPassAttachmentDescriptor *)attachment
{
    BroadcomV3D71Texture *texture = (BroadcomV3D71Texture *)attachment.texture;
    if (texture.memoryless) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor new];
        d.textureType = texture.textureType;
        d.pixelFormat = texture.pixelFormat;
        d.width = texture.width;
        d.height = texture.height;
        d.arrayLength = texture.arrayLength;
        d.sampleCount = texture.sampleCount;
        d.usage = MTLTextureUsageRenderTarget;
        d.storageMode = MTLStorageModePrivate;
        texture = (BroadcomV3D71Texture *)[_device newTextureWithDescriptor:d];
        if (texture == nil) {
            return nil;
        }
        attachment.texture = texture; // of our own copy of the descriptor
        [_kept addObject:texture];
    }
    if ([_written indexOfObjectIdenticalTo:texture] == NSNotFound) {
        _written = BroadcomV3D71Joined(_written, nil, texture);
    }
    return texture;
}

/// What the CPU resolves when the job is done, as struct ByHand: of none it has no bytes. The pass is to store the samples for it, which it
/// may in any case: what is in an attachment that is only resolved is nobody's afterwards. Nil: there is no memory for them, or no such
/// layer to resolve into.
- (NSData *)resolvesByHand
{
    NSMutableData *all = [NSMutableData data];
    for (uint32_t i = 0; i < _pass.targets; i++) {
        struct Colour *c = &_pass.colours[i];
        if (c->target == NULL || !c->mixes) {
            continue;
        }
        MTLRenderPassColorAttachmentDescriptor *colour = _descriptor.colorAttachments[i];
        BroadcomV3D71Texture *from = [self samplesOf:colour], *to = (BroadcomV3D71Texture *)colour.resolveTexture;
        if (from == nil || ![from picture:&c->picture atLevel:colour.level slice:colour.slice depthPlane:colour.depthPlane]) {
            return nil;
        }
        c->stores = YES;
        for (uint32_t layer = 0; layer < _pass.layers; layer++) {
            const NSUInteger plane = to.textureType == MTLTextureType3D ? layer : 0;
            struct ByHand one = {.how = mixingOf(from.pixelFormat), .format = from.pixelFormat};
            // (outside the pass there may be anything in the samples)
            const MTLSize size = {MIN((NSUInteger)_pass.width, MAX(to.width >> colour.resolveLevel, (NSUInteger)1)),
                                  MIN((NSUInteger)_pass.height, MAX(to.height >> colour.resolveLevel, (NSUInteger)1)), 1};
            if (![from part:&one.samples kind:kBroadcomV3D71Pixels region:(MTLRegion){{0, 0, 0}, size} level:0 slice:colour.slice + layer]
                || ![to part:&one.pixels kind:kBroadcomV3D71Pixels region:(MTLRegion){{0, 0, colour.resolveDepthPlane + plane}, size}
                      level:colour.resolveLevel slice:colour.resolveSlice + layer - plane]) {
                return nil;
            }
            [all appendBytes:&one length:sizeof(one)];
        }
    }
    struct DepthStencil *zs = &_pass.zs;
    if (zs->choosesDepth || zs->choosesStencil) {
        MTLRenderPassDepthAttachmentDescriptor *depth = _descriptor.depthAttachment;
        MTLRenderPassStencilAttachmentDescriptor *stencil = _descriptor.stencilAttachment;
        const BOOL one = depth.texture == stencil.texture;
        BroadcomV3D71Texture *from = [self samplesOf:depth], *stencilFrom = nil;
        struct BroadcomV3D71Picture unused;
        if (from == nil || ![from depth:&zs->depth stencil:&unused atLevel:depth.level slice:depth.slice]) {
            return nil;
        }
        zs->storesDepth = YES;
        if (one) {
            stencil.texture = from;
        }
        if (stencil.texture != nil) {
            if (zs->choosesStencil && (stencilFrom = [self samplesOf:stencil]) == nil) {
                return nil;
            }
            if (![(BroadcomV3D71Texture *)stencil.texture depth:&unused stencil:&zs->stencil atLevel:stencil.level slice:stencil.slice]) {
                return nil;
            }
            zs->storesStencil |= zs->choosesStencil;
        }
        for (uint32_t layer = 0; layer < _pass.layers; layer++) {
            struct ByHand hand = {.how = depth.depthResolveFilter == MTLMultisampleDepthResolveFilterMin ? kNearest : kFarthest};
            const MTLRegion whole = MTLRegionMake2D(0, 0, _pass.width, _pass.height);
            const enum BroadcomV3D71PartKind kind = from.pixelFormat == MTLPixelFormatDepth32Float_Stencil8 ? kBroadcomV3D71Depth : kBroadcomV3D71Pixels;
            BOOL there = [from part:&hand.samples kind:kind region:whole level:0 slice:depth.slice + layer];
            if (zs->choosesDepth) {
                there = there && [(BroadcomV3D71Texture *)depth.resolveTexture part:&hand.pixels kind:kind region:whole level:depth.resolveLevel
                                                                              slice:depth.resolveSlice + layer];
            }
            if (zs->choosesStencil) {
                there = there && [stencilFrom part:&hand.stencilSamples kind:kBroadcomV3D71Stencil region:whole level:0 slice:stencil.slice + layer]
                    && [(BroadcomV3D71Texture *)stencil.resolveTexture part:&hand.stencils kind:kBroadcomV3D71Stencil region:whole
                                                                      level:stencil.resolveLevel slice:stencil.resolveSlice + layer];
            }
            if (!there) {
                return nil;
            }
            [all appendBytes:&hand length:sizeof(hand)];
        }
    }
    return all;
}

- (void)dealloc
{
    free(_storedSpans.list);
    free(_aheadSpans.list);
    free(_shownSpans.list);
    free(_drawnSpans.list);
    free(_followed.list);
    free(_used);
    free(_usedPlaces);
}

- (BroadcomV3D71RenderCommandEncoder *)newPart
{
    BroadcomV3D71RenderCommandEncoder *part = [[BroadcomV3D71RenderCommandEncoder alloc] initWithCommandBuffer:_buffer descriptor:_descriptor];
    part->_isPart = YES;
    [part looksForRare];
    return part;
}

/// Of a draw that is made now: whether the program had named something by then (struct Used)
SHARED BOOL hadSaid(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self, uint32_t when)
{
    return when != 0 && when <= self->_namedUntil;
}

/// Whether some of this is what the pass may write yet: it writes by an address in a buffer, and until the job runs the program may put another of what it
/// names there
static BOOL mayStore(BroadcomV3D71RenderCommandEncoder *self, const struct Spans *spans)
{
    for (uint32_t k = 0; self->_storesFollowed && k < self->_usedCount; k++) {
        if (hadSaid(self, self->_used[k].written) && spansMeet(&(struct Spans){.list = &self->_used[k].span, .count = 1}, spans)) {
            return YES;
        }
    }
    return NO;
}

/// Whether a part reads what the parts before it wrote, or writes it again, or writes what their vertex programs read, with a barrier for that in it or in
/// one before it. (Where in a part the barrier stands makes no difference: without one Metal promises neither the old nor the new.)
- (BOOL)partWaits:(BroadcomV3D71RenderCommandEncoder *)part DIRECT
{
    if (part->_lost) {
        return NO;
    }
    if ((_barred || part->_barred) && _draws && part->_meshJobs != nil) { // its mesh functions run before the job of the draws until now, whatever these write or read
        return YES;
    }
    if (!part->_draws) {
        return NO;
    }
    if ((_barred || part->_barred) && spansMeet(&part->_aheadSpans, &_storedSpans)) { // (the processor reads it before the job: no matter for which stages it was)
        return YES;
    }
    if ((_waits || part->_waits)
        && ((_storesFollowed && (part->_aheadSpans.count != 0 || part->_drawnSpans.count != 0 || part->_shownSpans.count != 0 || part->_storedSpans.count != 0 || part->_drawnElsewhere || part->_shownElsewhere))
            || (part->_storesFollowed && (_drawnSpans.count != 0 || _storedSpans.count != 0)) // the addresses may be others when the job runs
            || spansMeet(&part->_drawnSpans, &_storedSpans) || spansMeet(&part->_storedSpans, &_drawnSpans)
            || spansMeet(&part->_shownSpans, &_storedSpans) || spansMeet(&part->_storedSpans, &_storedSpans)
            || ((part->_drawnElsewhere || part->_shownElsewhere) && _storedSpans.count != 0)
            || mayStore(self, &part->_aheadSpans) || mayStore(self, &part->_drawnSpans) || mayStore(self, &part->_shownSpans) || mayStore(self, &part->_storedSpans)
            || mayStore(part, &_drawnSpans) || mayStore(part, &_storedSpans))) {
        return YES;
    }
    // It writes what fragments of the parts before it read: those of a later tile would find it (comesAfter:indices:indirect:)
    if ((_waits || part->_waits)
        && (spansMeet(&part->_storedSpans, &_shownSpans) || (_shownElsewhere && part->_storedSpans.count != 0) || (part->_storesFollowed && _shownSpans.count != 0) || mayStore(part, &_shownSpans))) {
        return YES;
    }
    if ((_waitsForVertices || part->_waitsForVertices)
        && (spansMeet(&part->_storedSpans, &_drawnSpans) || (_drawnElsewhere && part->_storedSpans.count != 0) || (part->_storesFollowed && _drawnSpans.count != 0) || mayStore(part, &_drawnSpans))) {
        return YES;
    }
    for (BroadcomV3D71Texture *image in part->_imaged) {
        const struct Bound under = {.bound = image.buffer != nil, .bytes = (void *)((BroadcomV3D71Buffer *)image.buffer).bytes, .length = (uint32_t)image.buffer.length, .programsAway = ((BroadcomV3D71Buffer *)image.buffer).programsAway};
        if (under.bound && under.length != 0) {
            struct Span span = {(uintptr_t)under.bytes + (uintptr_t)under.programsAway, 0};
            span.last = span.first + (under.length - 1);
            const struct Spans spans = {.list = &span, .count = 1};
            if (((_waits || part->_waits) && (_shownElsewhere || spansMeet(&spans, &_shownSpans))) || ((_waits || part->_waits || _waitsForVertices || part->_waitsForVertices) && (_drawnElsewhere || spansMeet(&spans, &_drawnSpans)))) {
                return YES;
            }
        }
        for (BroadcomV3D71Texture *sampled in _waitsForTextures || part->_waitsForTextures ? _sampled : nil) {
            if (sampled == image || BroadcomV3D71Overlap(sampled, image)) {
                return YES;
            }
        }
    }
    if ((_waitsForTextures || part->_waitsForTextures) && [self readsWhereItStores]) {
        return YES;
    }
    // (what a program writes of textures is among the sampled ones too)
    if ((_waitsForTextures || part->_waitsForTextures) && part->_sampled != nil) {
        if (_imagesFollowed || (part->_samplesFollowed && [self texturesWritten].count != 0)) {
            return YES; // by numbers in buffers, as with the addresses above
        }
        for (id<MTLTexture> written in [self texturesWritten]) {
            for (BroadcomV3D71Texture *texture in part->_sampled) {
                if (written == texture || BroadcomV3D71Overlap(written, texture)) {
                    return YES;
                }
            }
        }
    }
    // what lists of commands read and write is not known before the job runs
    if ((_barred || part->_barred) && _draws && (_listsWrite || part->_lists != nil)) {
        return YES;
    }
    // a texture over a buffer is sampled from a copy, which is made before the job: barrierForCopies
    for (BroadcomV3D71Buffer *buffer in (_barred || part->_barred) && part->_sampled != nil ? [self storedUntilNow] : nil) {
        for (BroadcomV3D71Texture *texture in part->_sampled) {
            if (BroadcomV3D71Overlap(buffer, texture)) {
                return YES;
            }
        }
    }
    return NO;
}

/// NULL: there is no memory, and the pass is lost
static struct Followed *addFollowed(BroadcomV3D71RenderCommandEncoder *self, const struct Followed *one)
{
    struct FollowedList *all = &self->_followed;
    if (all->count == all->room) {
        const uint32_t room = MAX(2 * all->room, 16u);
        struct Followed *list = realloc(all->list, room * sizeof(*list));
        if (list == NULL) {
            self->_lost = YES;
            return NULL;
        }
        all->list = list;
        all->room = room;
    }
    all->list[all->count] = *one;
    return &all->list[all->count++];
}

- (void)append:(BroadcomV3D71RenderCommandEncoder *)part
{
    if (!_lost && [self partWaits:part]) {
        [self beginAgain]; // all of the part is drawn in a job after that of the parts before it
        _waits = _waitsForTextures = _waitsForVertices = _barred = NO;
        _shownSpans.count = 0;
        _shownElsewhere = NO;
    }
    for (BroadcomV3D71Job *job in _lost || part->_lost ? nil : part->_meshJobs) {
        [_buffer addInside:job];
    }
    if (part->_stencilAttached && !_stencilAttached) {
        [self attachesStencil];
    }
    if (_stencilOld && part->_stencilCompared) {
        [self saysOldStencil];
    }
    _stencilOld |= part->_stencilOld;
    _waits |= part->_waits;
    _waitsForTextures |= part->_waitsForTextures;
    _waitsForVertices |= part->_waitsForVertices;
    _barred |= part->_barred;
    [_kept addObjectsFromArray:part->_kept ?: @[]]; // what the lists refer to
    _lost = _lost || part->_lost || part->_bin.full || part->_data.full;
    if (_lost || !part->_draws || ![self roomForBinning]) {
        return;
    }
    if (spansMeet(&part->_storedSpans, &_drawnSpans) || spansMeet(&part->_drawnSpans, &_storedSpans)
        || (_drawnElsewhere && part->_storedSpans.count != 0) || (part->_drawnElsewhere && _storedSpans.count != 0)) {
        [self readsStored];
        return;
    }
    if (!addSpans(&_storedSpans, &part->_storedSpans) || !addSpans(&_drawnSpans, &part->_drawnSpans) || !addSpans(&_shownSpans, &part->_shownSpans)) {
        _lost = YES;
        return;
    }
    _drawnElsewhere |= part->_drawnElsewhere;
    _shownElsewhere |= part->_shownElsewhere;
    const uint32_t said = _usedSaid; // before what the part names, for draws that are made anew before the job runs
    for (uint32_t k = 0; k < part->_usedCount; k++) {
        [self uses:part->_used[k] after:said];
    }
    _usedSaid = _namedUntil = said + part->_usedSaid;
    for (uint32_t k = 0; k < part->_followed.count; k++) {
        struct Followed one = part->_followed.list[k];
        one.until += said;
        one.behind = part->_movesBehind;
        addFollowed(self, &one);
    }
    _storesFollowed |= part->_storesFollowed;
    _imagesFollowed |= part->_imagesFollowed;
    _vertexWrites |= part->_vertexWrites;
    _drawsPut++; // and what a part draws is not noted
    _readsTile = YES;
    _pass.given = 0xff;
    _pass.written |= part->_pass.written;
    _pass.draws += part->_pass.draws;
    if (!_draws) {
        _binHead = NULL;
        _binStart = here(&_bin, 32);
        _frameAt = _bin.full ? NULL : _bin.bytes + _bin.used;
        startBinning(&_bin, &_pass);
        _draws = YES;
    }
    // the list goes on in the part's memory, as it does when a piece is full; the part's end is where the next one is put
    _bin.limit += V3D71_BRANCH_length;
    put_command(&_bin, BRANCH, .address = part->_binStart);
    _lost = _bin.full;
    _bin = part->_bin;
    if (part->_pass.right != 0) {
        const BOOL first = _pass.right == 0;
        _pass.left = first ? part->_pass.left : MIN(_pass.left, part->_pass.left);
        _pass.top = first ? part->_pass.top : MIN(_pass.top, part->_pass.top);
        _pass.right = MAX(_pass.right, part->_pass.right);
        _pass.bottom = MAX(_pass.bottom, part->_pass.bottom);
    }
    for (BroadcomV3D71Texture *texture in part->_sampled) {
        _sampled = _sampled ?: [NSMutableArray new];
        if ([_sampled indexOfObjectIdenticalTo:texture] == NSNotFound) {
            [_sampled addObject:texture];
        }
    }
    if (part->_records != nil) {
        _records = _records ?: [NSMutableData new];
        [_records appendData:part->_records];
    }
    for (NSUInteger i = 0; i < part->_imaged.count; i++) {
        _imaged = _imaged ?: [NSMutableArray new];
        _imagedSlots = _imagedSlots ?: [NSMutableArray new];
        if ([_imaged indexOfObjectIdenticalTo:part->_imaged[i]] == NSNotFound) {
            [_imaged addObject:part->_imaged[i]];
            [_imagedSlots addObject:part->_imagedSlots[i]];
        }
    }
    for (NSUInteger i = 0; i < part->_stored.count; i++) {
        [self stores:part->_stored[i] named:part->_storedNames[i] early:NO];
    }
    for (BroadcomV3D71Buffer *buffer in part->_storedEarly) {
        [self stores:buffer named:@"vbuffer" early:YES]; // it is in the list already, with its name
    }
    if (part->_visibilitySlots != nil) {
        _visibilitySlots = _visibilitySlots ?: [NSMutableIndexSet indexSet];
        [_visibilitySlots addIndexes:part->_visibilitySlots];
        _partsCounters = _partsCounters ?: [NSMutableArray array];
        [_partsCounters addObject:part->_counters];
    }
    if (part->_baseWords != nil) {
        _baseWords = _baseWords ?: [NSMutableData new];
        [_baseWords appendData:part->_baseWords];
    }
    if (part->_layerWords != nil) {
        _layerWords = _layerWords ?: [NSMutableData new];
        [_layerWords appendData:part->_layerWords];
    }
    if (part->_keyed != nil) {
        _keyed = _keyed ?: [NSMutableArray new];
        [_keyed addObjectsFromArray:part->_keyed];
        for (BroadcomV3D71KeyedDraw *draw in part->_keyed) {
            draw->namedUntil += said;
            draw->behind = part->_movesBehind && draw->numbers != nil;
        }
    }
    if (part->_patches != nil) {
        _patches = _patches ?: [NSMutableArray new];
        [_patches addObjectsFromArray:part->_patches];
    }
    if (part->_unsharedDraws != nil) {
        _unsharedDraws = _unsharedDraws ?: [NSMutableArray new];
        [_unsharedDraws addObjectsFromArray:part->_unsharedDraws];
    }
    if (part->_lists != nil) {
        _lists = _lists ?: [NSMutableArray new];
        [_lists addObjectsFromArray:part->_lists];
        BroadcomV3D71NamedAfter(part->_lists, said);
        _listsWrite |= part->_listsWrite;
    }
    if (part->_notes != nil) {
        _notes = _notes ?: [NSMutableString new];
        [_notes appendString:part->_notes];
    }
}

#pragma mark What the program sets

/// Something of a stage is set: buffers by their bits, or its textures and samplers
SHARED void changes(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self, BOOL ofVertices, uint32_t what)
{
    self->_bound = YES;
    if (ofVertices) {
        self->_lastWords[0].changed |= what;
        self->_lastWords[1].changed |= what;
        self->_lastRecord.changed |= what;
    } else {
        self->_lastWords[2].changed |= what;
        // (a vertex program may add to a place what the fragments' texture and sampler ask for: V3DC_HANDED_STEP)
        for (int k = 0; k < 2; k++) {
            self->_lastWords[k].changed |= what & kBroadcomV3D71StreamTextures;
        }
    }
    if (what == kBroadcomV3D71StreamTextures) {
        self->_heldDrawing = NULL;
    }
}

/// The pass keeps it. What draw after draw takes is in the list once, or a few times if others had its place meanwhile: before the job the
/// kext writes the caches back for each buffer in the list that is the program's own memory, all of the buffer each time.
static inline void keep(BroadcomV3D71RenderCommandEncoder *self, __unsafe_unretained id object)
{
    const void **lately = &self->_keptLately[((uintptr_t)object >> 4) * 0x9e3779b97f4a7c15ull >> 58];
    _Static_assert(kKeptLately == 1 << (64 - 58), "a place for each number");
    if (*lately != (__bridge const void *)object) {
        *lately = (__bridge const void *)object;
        [self->_kept addObject:object];
    }
}

- (void)takePipeline:(BroadcomV3D71RenderPipelineState *)pipeline DIRECT
{
    _bound = YES;
    _heldDrawing = NULL;
    _pipeline = pipeline;
    if (_moved != NULL || pipeline.beyond != NULL) {
        [self moveBeyond:pipeline.beyond];
    }
    _pipelineKeys = pipeline.keys;
    const struct BroadcomV3D71Drawing *drawing = _pipelineKeys == NULL ? pipeline.drawing : NULL;
    _pipelineDrawing = drawing != NULL && drawing->programs != NULL ? drawing : NULL;
    const uint32_t state = pipeline.state;
    if (state != _pipelineState) {
        _pipelineState = state;
        _stateChanged |= kToldTests | kToldColours;
    }
    // Whether programs for keys write depths is in no number: until a draw has told that depths are tested early, the next one is asked too
    if (_pipelineKeys != NULL && _depthAttached && (!_pass.early || _pass.way == kNoWay)) {
        _stateChanged |= kToldTests;
    }
    _pipelineWithoutPixels = pipeline.withoutVertices; // (one for patches draws no vertices either: leftOutOfPatches)
    _pipelineStencils = pipeline.stencil == V3DC_STENCIL_EACH;
    const BOOL fetches = pipeline.attributeBuffers != 0 || pipeline.corners != 0;
    if (fetches != _pipelineFetches) {
        _pipelineFetches = fetches;
        [self looksForRare];
    }
}

- (void)setRenderPipelineState:(id<MTLRenderPipelineState>)state
{
    if ((_moves || _pixels) && [(id)state isKindOfClass:[BroadcomV3D71RenderPipelineState class]]) {
        keep(self, state); // which holds the other one
        _asked = state;
        state = [(BroadcomV3D71RenderPipelineState *)state mappedBy:_moves ? _places : NULL pixels:_pixels];
    } else {
        _asked = state;
    }
    if (state != _pipeline && [(id)state isKindOfClass:[BroadcomV3D71RenderPipelineState class]]) {
        BroadcomV3D71RenderPipelineState *const now = ((BroadcomV3D71RenderPipelineState *)state).atLast; // (which `state` holds, if it is another one)
        if (now != _pipeline) {
            [self takePipeline:now];
            _apartOf = NULL;
        }
        keep(self, state);
    }
}

- (void)setViewport:(MTLViewport)viewport
{
    [self setViewports:&viewport count:1];
}

- (void)setViewports:(const MTLViewport *)viewports count:(NSUInteger)count
{
    if (count == 1 && _viewportCount == 1 && _viewportIndex == 0 && memcmp(viewports, _viewports, sizeof(*viewports)) == 0) {
        return;
    }
    if (count > 0) {
        _viewportCount = (uint32_t)MIN(count, (NSUInteger)kMostViewports);
        memcpy(_viewports, viewports, _viewportCount * sizeof(*viewports));
        _ports = kPortsUnknown;
        [self looksForRare];
        [self turnToViewport:0];
    }
    if (count > kMostViewports) {
        [self leftOut:@"it is for one of more than 16 viewports"];
    }
}

- (void)setScissorRect:(MTLScissorRect)rect
{
    [self setScissorRects:&rect count:1];
}

- (void)setScissorRects:(const MTLScissorRect *)rects count:(NSUInteger)count
{
    if (count == 1 && _scissorCount == 1 && _viewportIndex == 0 && memcmp(rects, _scissors, sizeof(*rects)) == 0) {
        return; // Core Animation says it before each layer, and it is mostly the same
    }
    if (count > 0) {
        _scissorCount = (uint32_t)MIN(count, (NSUInteger)kMostViewports);
        memcpy(_scissors, rects, _scissorCount * sizeof(*rects));
        _ports = kPortsUnknown;
        [self turnToViewport:0];
    }
}

- (void)looksForRare DIRECT
{
    // (a part always: goBehind: notes what its draws read)
    _rarely = _viewCount > 1 || _viewportCount > 1 || _behindTextures != nil || _behindBuffers != nil || _behindUnder != nil || _isPart || _pipelineFetches || _behindLists || _behindReads || _behindShown || _behindLooked || _behindDrawn || _behindLent;
}

/// Vertex amplification: what follows is drawn once for each of so many views, each into a layer and a viewport of its own if the mappings add
/// something to those that the vertex function gives. The GPU runs the vertex function for each of them.
- (void)setVertexAmplificationCount:(NSUInteger)count viewMappings:(const MTLVertexAmplificationViewMapping *)mappings
{
    if (count > kBroadcomV3D71MostViews) {
        [self leftOut:[NSString stringWithFormat:@"it is for %lu views, and there are %d at most", (unsigned long)count, kBroadcomV3D71MostViews]];
        return;
    }
    _viewCount = (uint32_t)MAX(count, (NSUInteger)1);
    [self looksForRare];
    memset(_views, 0, sizeof(_views));
    if (mappings != NULL) {
        memcpy(_views, mappings, _viewCount * sizeof(*mappings));
    }
}

/// The scissor that goes with a viewport. As an Apple M4 has it, a single one goes with all of them, and of several one that is not there lets
/// nothing through.
SHARED MTLScissorRect scissorOf(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self, uint32_t index)
{
    return index < self->_scissorCount ? self->_scissors[index] : self->_scissorCount == 1 ? self->_scissors[0] : (MTLScissorRect){0, 0, 0, 0};
}

/// What follows is drawn for this one of the viewports, and the scissor that goes with it
- (void)turnToViewport:(uint32_t)index DIRECT
{
    _viewportIndex = index;
    // (of places that are pixels, the one that the programs are made for: v3dc_options.pixels)
    _viewport = _pixels ? (MTLViewport){0, 0, V3DC_PIXELS_ACROSS, V3DC_PIXELS_ACROSS, 0, 1} : _viewports[index];
    _scissor = scissorOf(self, index);
    _stateChanged |= kToldWindow | kToldViewport;
}

/// The pixels that draws may write through a viewport: its scissor, itself and the picture together. None, if `right` is not beyond `left`, or
/// `bottom` not beyond `top`
struct Window {
    double left, top, right, bottom;
};

SHARED struct Window windowOf(const struct Pass *pass, const MTLViewport *viewport, const MTLScissorRect *scissor)
{
    // (a viewport of a negative height or width turns the picture over: programs that were written for Vulkan or OpenGL have it so)
    const double farX = viewport->originX + viewport->width, farY = viewport->originY + viewport->height;
    return (struct Window){.left = MAX(MAX((double)scissor->x, MIN(viewport->originX, farX)), 0), .top = MAX(MAX((double)scissor->y, MIN(viewport->originY, farY)), 0),
                           .right = MIN(MIN((double)(scissor->x + scissor->width), MAX(viewport->originX, farX)), (double)pass->width),
                           .bottom = MIN(MIN((double)(scissor->y + scissor->height), MAX(viewport->originY, farY)), (double)pass->height)};
}

/// Whether some pixel may be written through both of two viewports
- (BOOL)port:(uint32_t)one meets:(uint32_t)other DIRECT
{
    const MTLScissorRect scissors[2] = {scissorOf(self, one), scissorOf(self, other)};
    const struct Window a = windowOf(&_pass, &_viewports[one], &scissors[0]), b = windowOf(&_pass, &_viewports[other], &scissors[1]);
    // (Two that only touch within a pixel, as the halves of a picture of odd width do, share nothing: the middle of that pixel is in one of them. Only
    // what reaches beyond its own viewport could come there from both, as the GPU's clip window has whole pixels: putStateOf:.)
    return a.right > a.left && a.bottom > a.top && b.right > b.left && b.bottom > b.top && a.left < b.right && b.left < a.right && a.top < b.bottom && b.top < a.bottom;
}

/// How the viewports that are set lie in the picture: looked at once, by the first draw that wants to know
- (enum Ports)portsNow DIRECT
{
    BOOL alike = YES, crossing = NO;
    const MTLScissorRect first = scissorOf(self, 0);
    for (uint32_t i = 1; i < _viewportCount && _ports == kPortsUnknown; i++) {
        const MTLScissorRect own = scissorOf(self, i);
        alike &= memcmp(&_viewports[i], &_viewports[0], sizeof(_viewports[0])) == 0 && memcmp(&own, &first, sizeof(own)) == 0;
        for (uint32_t k = 0; k < i && !crossing; k++) {
            crossing = [self port:i meets:k];
        }
    }
    if (_ports == kPortsUnknown) {
        _ports = alike ? kPortsAlike : crossing ? kPortsCrossing : kPortsApart;
    }
    return _ports;
}

- (void)setCullMode:(MTLCullMode)mode
{
    if (mode == _cull) {
        return;
    }
    _cull = mode;
    _stateChanged |= kToldTests;
}

/// Of each colour of the fragment functions the attachment that it goes to: for pipelines that were made for that, as with Apple's GPUs. The
/// GPU has a program's colours in the order of the attachments, so such a pipeline has a program for each map.
- (void)setColorAttachmentMap:(MTLLogicalToPhysicalColorAttachmentMap *)map
{
    _moves = NO;
    for (NSUInteger i = 0; i < 8; i++) {
        const NSUInteger place = map != nil ? [map getPhysicalIndexForLogicalIndex:i] : i;
        _places[i] = (uint8_t)MIN(place, 7u);
        _moves |= place != i;
    }
    if (_asked != nil) {
        [self setRenderPipelineState:_asked];
    }
}

- (void)setFrontFacingWinding:(MTLWinding)winding
{
    if (winding == _winding) {
        return;
    }
    _winding = winding;
    _stateChanged |= kToldTests;
}

- (void)setDepthClipMode:(MTLDepthClipMode)mode
{
    if (mode == _depthClip) {
        return;
    }
    _depthClip = mode;
    _stateChanged |= kToldTests;
}

- (void)setBlendColorRed:(float)red green:(float)green blue:(float)blue alpha:(float)alpha
{
    const float colour[4] = {red, green, blue, alpha};
    if (memcmp(colour, _blendColour, sizeof(colour)) != 0) {
        memcpy(_blendColour, colour, sizeof(colour));
        _stateChanged |= kToldBlendColour;
    }
}

- (void)setTriangleFillMode:(MTLTriangleFillMode)mode
{
    if (mode == _fill) {
        return;
    }
    _fill = mode;
    _stateChanged |= kToldTests;
}

#pragma mark For OpenGL

// Private calls that Apple's OpenGL makes. (Two do nothing on Apple's GPUs either: setPointSize:, and setPrimitiveRestartEnabled: with NO.)

- (void)setProvokingVertexMode:(NSUInteger)mode
{
    if ((mode == 1) == _lastProvokes) {
        return;
    }
    _lastProvokes = mode == 1;
    _stateChanged |= kToldTests;
}

- (void)setTriangleFrontFillMode:(MTLTriangleFillMode)front backFillMode:(MTLTriangleFillMode)back
{
    [self setTriangleFillMode:front];
    if (front != back) {
        [self leftOut:@"it fills the front and the back of triangles in two ways, which the GPU does not"];
    }
}

/// What the alpha test of a pipeline compares with, which goes to its programs with each draw (V3DC_ALPHA_WORD). Apple's OpenGL ES gives it before every draw, as the program
/// said it, and OpenGL ES keeps it to 0 and 1: with -3 and "greater" an alpha of 0 is not drawn, on an Apple GPU either.
- (void)setAlphaTestReferenceValue:(float)value
{
    _alphaReference = fminf(fmaxf(value, 0), 1);
}

- (void)setPrimitiveRestartEnabled:(BOOL)enabled index:(NSUInteger)index
{
    if (enabled && index != UINT16_MAX && index != UINT32_MAX) {
        [self leftOut:@"its strips start anew at another index than one of all ones, which the GPU does not have"];
    }
}

- (void)setPrimitiveRestartEnabled:(BOOL)enabled
{
}

/// NO: the vertex functions of what follows give pixels, and no viewport has to do with them. Apple's OpenGL ES averages samples and copies depths so.
- (void)setViewportTransformEnabled:(BOOL)enabled
{
    if (enabled != _pixels) {
        return;
    }
    _pixels = !enabled;
    [self turnToViewport:_viewportIndex];
    if (_asked != nil) {
        [self setRenderPipelineState:_asked];
    }
}

- (void)setTransformFeedbackState:(NSUInteger)state
{
    if (state != 0) {
        [self leftOut:@"it captures its vertices, which is not written"];
    }
}

- (void)setVertexSamplerState:(id<MTLSamplerState>)sampler lodMinClamp:(float)least lodMaxClamp:(float)greatest lodBias:(float)bias atIndex:(NSUInteger)index
{
    [self bind:&_vertexTextures sampler:sampler least:least greatest:greatest atIndex:index];
    [self biases:bias];
}

- (void)setFragmentSamplerState:(id<MTLSamplerState>)sampler lodMinClamp:(float)least lodMaxClamp:(float)greatest lodBias:(float)bias atIndex:(NSUInteger)index
{
    [self bind:&_fragmentTextures sampler:sampler least:least greatest:greatest atIndex:index];
    [self biases:bias];
}

- (void)biases:(float)bias DIRECT
{
    if (bias != 0) {
        [self leftOut:@"it moves the level of a texture for a sampler that is bound, which is not written"];
    }
}

/// A pass without a stencil attachment has a stencil all the same on Apple's GPUs, whatever the descriptor says of it: 0 where the pass begins, what its draws make of it, and gone
/// when it ends. SpriteKit fills shapes so. Here it is an attachment that is nowhere in memory, from the first state that wants one.
- (void)attachesStencil DIRECT
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.pixelFormat = MTLPixelFormatStencil8;
    d.width = MAX(_pass.width, 1u);
    d.height = MAX(_pass.height, 1u);
    d.sampleCount = _pass.samples4 ? 4 : 1;
    d.arrayLength = MAX(_pass.layers, 1u);
    d.textureType = _pass.layers > 1 ? (_pass.samples4 ? MTLTextureType2DMultisampleArray : MTLTextureType2DArray) : _pass.samples4 ? MTLTextureType2DMultisample : MTLTextureType2D;
    d.usage = MTLTextureUsageRenderTarget;
    d.storageMode = MTLStorageModeMemoryless;
    BroadcomV3D71Texture *texture = (BroadcomV3D71Texture *)[_device newTextureWithDescriptor:d];
    struct BroadcomV3D71Picture unused, picture;
    if (texture == nil || ![texture depth:&unused stencil:&picture atLevel:0 slice:0]) {
        [_device say:[NSString stringWithFormat:@"a pass of %ux%u without a stencil attachment has no stencil for its tests", _pass.width, _pass.height]];
        return;
    }
    MTLRenderPassStencilAttachmentDescriptor *stencil = _descriptor.stencilAttachment; // (our own copy's)
    stencil.texture = texture;
    stencil.level = stencil.slice = 0;
    stencil.resolveTexture = nil;
    stencil.loadAction = MTLLoadActionClear;
    stencil.storeAction = MTLStoreActionDontCare;
    stencil.clearStencil = _pass.zs.clearStencil = 0;
    _pass.zs.stencil = picture;
    _pass.zs.loadsStencil = _pass.zs.storesStencil = NO;
    [_kept addObject:texture];
    _stencilAttached = _stencilOwn = YES;
}

- (void)saysOldStencil DIRECT
{
    _stencilOld = NO;
    [_device say:@"a stencil test in a pass without a stencil attachment, behind a draw whose function gives stencil values: they are not in the stencil"];
}

- (void)setDepthStencilState:(id<MTLDepthStencilState>)state
{
    BroadcomV3D71DepthStencilState *ours = [(id)state isKindOfClass:[BroadcomV3D71DepthStencilState class]] ? (BroadcomV3D71DepthStencilState *)state : nil;
    if (ours != _depthStencil) {
        _depthStencil = ours;
        if (ours != nil) {
            [_kept addObject:ours];
            const struct BroadcomV3D71DepthStencil *tests = ours.tests;
            if (!_stencilAttached && tests->stencils) {
                [self attachesStencil];
            }
            if (tests->front.function != V3D_COMPARE_FUNC_ALWAYS || tests->back.function != V3D_COMPARE_FUNC_ALWAYS) {
                _stencilCompared = YES;
                if (_stencilOld) {
                    [self saysOldStencil];
                }
            }
        }
        _stateChanged |= kToldTests;
    }
}

- (void)setStencilReferenceValue:(uint32_t)value
{
    if (value == _stencilFront && value == _stencilBack) {
        return;
    }
    _stencilFront = _stencilBack = value;
    _stateChanged |= kToldTests;
}

- (void)setStencilFrontReferenceValue:(uint32_t)front backReferenceValue:(uint32_t)back
{
    if (front == _stencilFront && back == _stencilBack) {
        return;
    }
    _stencilFront = front;
    _stencilBack = back;
    _stateChanged |= kToldTests;
}

/// OpenGL's renderer says so when a draw of its own has cleared the depth. It is a help, and none is needed: this GPU's jobs know by themselves which parts of the tiles they need.
- (void)setDepthCleared
{
}

- (void)setDepthBias:(float)bias slopeScale:(float)slope clamp:(float)clamp
{
    if (bias == _depthBias && slope == _depthSlope && clamp == _depthBiasClamp) {
        return;
    }
    _depthBias = bias;
    _depthSlope = slope;
    _depthBiasClamp = clamp;
    _stateChanged |= kToldTests;
}

- (void)setLineWidth:(float)width
{
    _lineWidth = width > 0 ? width : 1.0f;
    _stateChanged |= kToldLineWidth;
}

- (void)setDepthTestMinBound:(float)least maxBound:(float)greatest
{
    if (least == _depthLeast && greatest == _depthGreatest) {
        return;
    }
    _depthLeast = least;
    _depthGreatest = greatest;
    _stateChanged |= kToldTests;
}

/// Counts samples that pass the tests into the pass's visibility buffer at `offset`: the GPU adds 32 bits, from zeros that the
/// job writes there before it runs. Boolean or counting, the count is what is there: anything but zero is true.
- (void)setVisibilityResultMode:(MTLVisibilityResultMode)mode offset:(NSUInteger)offset
{
    if (mode == MTLVisibilityResultModeDisabled || _visibility == nil || offset + 8 > _visibility.length) {
        _visibilityAddress = 0;
    } else {
        _counters = _counters ?: [[BroadcomV3D71Counters alloc] initWithDevice:_device];
        _visibilityOffset = offset;
        _visibilityAddress = [_counters addressFor:offset];
        if (_visibilityAddress == 0) {
            [_buffer lacks:@"there was no memory for the count of visible samples" code:MTLCommandBufferErrorOutOfMemory];
        }
        _visibilitySlots = _visibilitySlots ?: [NSMutableIndexSet indexSet];
        [_visibilitySlots addIndex:offset];
    }
    _stateChanged |= kToldCount;
}

// Store actions told after the pass was begun (MTLStoreActionUnknown): the pass's lists are written when it ends
- (void)setColorStoreAction:(MTLStoreAction)action atIndex:(NSUInteger)index
{
    if (index >= _pass.targets || _pass.colours[index].target == NULL || _pass.colours[index].isAlpha || _pass.colours[index].isData) {
        return;
    }
    struct Colour *c = &_pass.colours[index];
    c->stores = (action == MTLStoreActionStore || action == MTLStoreActionStoreAndMultisampleResolve)
        && ![(BroadcomV3D71Texture *)_descriptor.colorAttachments[index].texture memoryless];
    if (BroadcomV3D71HasPlanes(c->target->format)) {
        _pass.colours[index + V3DC_ALPHA_PLACE].stores = c->stores;
    }
    c->resolves = c->mixes = NO;
    if (resolves(action)) {
        MTLRenderPassColorAttachmentDescriptor *colour = _descriptor.colorAttachments[index];
        NSString *why = resolveOf(colour, c);
        if (why == nil && c->resolvedFlips && c->resolved.height != _pass.height) { // (as with an attachment; and of a lower one the GPU would store lines before its memory)
            c->resolves = NO;
            why = @"is to be resolved upside down into a picture that is not as high as the pass, which is not written";
        }
        if (why != nil) {
            why = [NSString stringWithFormat:@"colour attachment %lu %@", (unsigned long)index, why];
            [_device say:why];
            [_buffer lacks:why];
            return;
        }
        [_kept addObject:colour.resolveTexture];
        _written = BroadcomV3D71Joined(_written, nil, colour.resolveTexture);
    }
}

/// OpenGL ES copies four samples into one so: it names the picture for them while the pass is open, and the store action at its end
- (void)setColorResolveTexture:(id<MTLTexture>)texture slice:(NSUInteger)slice depthPlane:(NSUInteger)plane level:(NSUInteger)level
                       yInvert:(BOOL)flips atIndex:(NSUInteger)index
{
    if (index >= _pass.targets || _pass.colours[index].target == NULL || _pass.colours[index].isAlpha || _pass.colours[index].isData) {
        return;
    }
    MTLRenderPassColorAttachmentDescriptor *colour = _descriptor.colorAttachments[index];
    colour.resolveTexture = texture;
    colour.resolveSlice = slice;
    colour.resolveDepthPlane = plane;
    colour.resolveLevel = level;
    _pass.colours[index].resolvedFlips = flips;
}

- (void)setColorResolveTexture:(id<MTLTexture>)texture slice:(NSUInteger)slice depthPlane:(NSUInteger)plane level:(NSUInteger)level atIndex:(NSUInteger)index
{
    [self setColorResolveTexture:texture slice:slice depthPlane:plane level:level yInvert:NO atIndex:index];
}

- (void)setColorStoreActionOptions:(MTLStoreActionOptions)options atIndex:(NSUInteger)index
{
}

- (void)setDepthStoreAction:(MTLStoreAction)action
{
    const BOOL memoryless = [(BroadcomV3D71Texture *)_descriptor.depthAttachment.texture memoryless];
    _pass.zs.storesDepth = _depthAttached && !memoryless && stores(action);
    _pass.zs.resolvesDepth = _pass.zs.choosesDepth = NO;
    if (_depthAttached && resolves(action)) {
        [self resolveDepth:NO];
    }
}

- (void)setStencilStoreAction:(MTLStoreAction)action
{
    const BOOL memoryless = [(BroadcomV3D71Texture *)_descriptor.stencilAttachment.texture memoryless];
    _pass.zs.storesStencil = _stencilAttached && !memoryless && stores(action);
    _pass.zs.resolvesStencil = _pass.zs.choosesStencil = NO;
    if (_stencilAttached && resolves(action)) {
        [self resolveDepth:YES];
    }
}

- (void)setDepthStoreActionOptions:(MTLStoreActionOptions)options
{
}

- (void)setStencilStoreActionOptions:(MTLStoreActionOptions)options
{
}

// (the program's, which are what it says or 32 x 32, and not the GPU's)
- (NSUInteger)tileWidth
{
    return _pass.metalWidth;
}

- (NSUInteger)tileHeight
{
    return _pass.metalHeight;
}

- (BOOL)isMemorylessRender
{
    return NO;
}

// The pass is one job, which runs after the jobs before it have ended, and its draws in their order: nothing more to wait for.
// (The forms without stages are Metal's older ones, which programs still call.)
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
/// A program may say so before each draw, of hundreds of resources: what is known already costs a look. `said`: what its numbers count from
- (void)uses:(struct Used)used after:(uint32_t)said DIRECT
{
    used.said += said;
    used.read += used.read != 0 ? said : 0;
    used.written += used.written != 0 ? said : 0;
    if (_usedCount == _usedRoom) {
        const uint32_t room = MAX(2 * _usedRoom, 16u);
        struct Used *list = realloc(_used, room * sizeof(*list));
        _used = list ?: _used;
        uint32_t *places = list != NULL ? calloc(2 * room, sizeof(*places)) : NULL;
        if (places == NULL) {
            _lost = YES;
            return;
        }
        free(_usedPlaces);
        _usedPlaces = places;
        _usedRoom = room;
        for (uint32_t k = 0; k < _usedCount; k++) {
            *[self placeOfUsed:(__bridge const void *)_used[k].object] = k + 1;
        }
    }
    uint32_t *place = [self placeOfUsed:(__bridge const void *)used.object];
    if (*place == 0) {
        _used[_usedCount] = used;
        *place = ++_usedCount;
    } else {
        struct Used *there = &_used[*place - 1];
        if ((there->read != 0 || used.read == 0) && (there->written != 0 || used.written == 0)) {
            return;
        }
        there->read = there->read != 0 ? there->read : used.read;
        there->written = there->written != 0 ? there->written : used.written;
    }
    _namedUntil = _usedSaid = MAX(_usedSaid, MAX(used.said, MAX(used.read, used.written)));
    _foundNamed = _foundEarly = _foundSpans = _foundSpansYet = NO;
    if (_storedSpans.count != 0) {
        _apartOf = NULL; // the next draw may read what it did not
    }
}

/// Where the number of an object is, or would be
- (uint32_t *)placeOfUsed:(const void *)object DIRECT
{
    uint32_t k = (uint32_t)(((uintptr_t)object >> 4) * 0x9e3779b97f4a7c15ull >> 32);
    while (_usedPlaces[k &= 2 * _usedRoom - 1] != 0 && (__bridge const void *)_used[_usedPlaces[k] - 1].object != object) {
        k++;
    }
    return &_usedPlaces[k];
}

- (void)useResource:(id<MTLResource>)resource usage:(MTLResourceUsage)usage stages:(MTLRenderStages)stages
{
    if (resource == nil) {
        return;
    }
    keep(self, resource);
    const BOOL read = (stages & kBeforeFragments) != 0;
    const BOOL written = (stages & (kBeforeFragments | MTLRenderStageFragment)) != 0 && (usage & MTLResourceUsageWrite) != 0;
    // (of what fragments alone read it is good to know where it is: a draw behind a barrier need not wait for what is written elsewhere)
    if ([(id)resource isKindOfClass:[BroadcomV3D71Buffer class]]) {
        BroadcomV3D71Buffer *buffer = (BroadcomV3D71Buffer *)resource;
        const uintptr_t at = (uintptr_t)buffer.bytes + (uintptr_t)buffer.programsAway;
        [self uses:(struct Used){.span = {at, at + (buffer.length - 1)}, .object = buffer, .said = 1, .read = read, .written = written} after:_usedSaid];
    } else if (written && [(id)resource isKindOfClass:[BroadcomV3D71CommandList class]]) {
        _writtenLists = _writtenLists ?: [NSMutableSet new];
        [_writtenLists addObject:resource];
    }
}

- (void)useResource:(id<MTLResource>)resource usage:(MTLResourceUsage)usage
{
    [self useResource:resource usage:usage stages:MTLRenderStageVertex | MTLRenderStageFragment];
}

- (void)useResources:(const id<MTLResource> __unsafe_unretained[])resources count:(NSUInteger)count usage:(MTLResourceUsage)usage
{
    [self useResources:resources count:count usage:usage stages:MTLRenderStageVertex | MTLRenderStageFragment];
}

- (void)useResources:(const id<MTLResource> __unsafe_unretained[])resources count:(NSUInteger)count usage:(MTLResourceUsage)usage
              stages:(MTLRenderStages)stages
{
    for (NSUInteger i = 0; i < count; i++) {
        [self useResource:resources[i] usage:usage stages:stages];
    }
}

- (void)useHeap:(id<MTLHeap>)heap
{
    [self useHeap:heap stages:MTLRenderStageVertex | MTLRenderStageFragment];
}

- (void)useHeap:(id<MTLHeap>)heap stages:(MTLRenderStages)stages
{
    if (heap == nil) {
        return;
    }
    keep(self, heap);
    if ([(id)heap isKindOfClass:[BroadcomV3D71Heap class]]) {
        // (a heap may only be read so: what is written in it the program names itself)
        const uintptr_t at = (uintptr_t)((BroadcomV3D71Heap *)heap).memory.contents;
        [self uses:(struct Used){.span = {at, at + (heap.size - 1)}, .object = heap, .said = 1, .read = (stages & kBeforeFragments) != 0} after:_usedSaid];
    }
}

- (void)useHeaps:(const id<MTLHeap> __unsafe_unretained[])heaps count:(NSUInteger)count
{
    [self useHeaps:heaps count:count stages:MTLRenderStageVertex | MTLRenderStageFragment];
}

- (void)useHeaps:(const id<MTLHeap> __unsafe_unretained[])heaps count:(NSUInteger)count stages:(MTLRenderStages)stages
{
    for (NSUInteger i = 0; i < count; i++) {
        [self useHeap:heaps[i] stages:stages];
    }
}

#pragma clang diagnostic pop

/// The buffers that the draws until now wrote, for those behind a barrier. If one wrote by an address in a buffer, the program may put another there until the job
/// runs, and then it is too late to cut the pass: so what it names as written is among them. (A part of a parallel pass cannot be cut, and draws
/// that are made as the job runs find the address that counts.)
- (NSArray<BroadcomV3D71Buffer *> *)storedUntilNow
{
    if (!_storesFollowed || _stored == nil || _isPart || _late || _foundNamed) { // (_foundNamed: all of these are in it)
        return [_stored copy];
    }
    NSMutableArray<BroadcomV3D71Buffer *> *all = [_stored mutableCopy];
    for (uint32_t k = 0; k < _usedCount; k++) {
        if (_used[k].written != 0 && [_stored indexOfObjectIdenticalTo:_used[k].object] == NSNotFound) {
            [all addObject:_used[k].object];
        }
    }
    return all;
}

/// The GPU runs all of a pass's vertex functions that write before the first of its fragments: what those wrote the fragments see. But
/// within one stage nothing waits, and a texture is sampled from a copy that is made before the pass. So what was written until now is
/// noted, and the first draw that reads some of it is drawn in a job after this one's: beginAgain. A barrier alone costs nothing.
- (void)barrierForBuffersAfter:(MTLRenderStages)after before:(MTLRenderStages)before DIRECT
{
    if (_draws && !_isPart && !_late && (_drawnSpans.count != 0 || _drawnElsewhere)) {
        _behindDrawn = _rarely = YES;
    }
    _waitsForVertices = YES; // for what the vertex functions of other parts read: append:
    if ((after & MTLRenderStageFragment) == 0 && (before & kBeforeFragments) == 0) {
        return;
    }
    _waits = YES; // for what other parts wrote: append:
    if ((after & MTLRenderStageFragment) != 0 && _draws && !_isPart && !_late) { // (a part cannot be cut)
        _behindShown = _rarely = YES;
    }
    if (_stored != nil) {
        _behindBuffers = [self storedUntilNow];
        _rarely = YES;
    }
}

/// Of a part of a parallel pass: a draw reads this buffer before its vertex program runs. All of the buffer, which is a job more at most
- (void)readsAhead:(id<MTLBuffer>)buffer DIRECT
{
    if (![(id)buffer isKindOfClass:[BroadcomV3D71Buffer class]]) {
        return;
    }
    const uintptr_t at = (uintptr_t)((BroadcomV3D71Buffer *)buffer).bytes + (uintptr_t)((BroadcomV3D71Buffer *)buffer).programsAway;
    struct Span span = {at, at + (buffer.length - 1)};
    if (!spanKnown(&_aheadSpans, span) && !addSpans(&_aheadSpans, &(struct Spans){.list = &span, .count = 1})) {
        _lost = YES;
    }
}

/// Of a part of a parallel pass, after a draw: the buffers that its fragments read. (Those that they write, and what its vertices read and
/// write, keepsApart: has noted.) Of programs that go by what buffers hold, and may be others when the job runs, it is all that are bound.
- (void)readsInFragments DIRECT
{
    const struct v3dc_pipeline *programs = _placed;
    uint32_t read = programs != NULL && _pipelineKeys == NULL ? programs->fragment_buffers & ~V3DC_ELSEWHERE : 0x7fffffff;
    for (; read != 0; read &= read - 1) {
        const struct Bound *bound = &_fragmentBuffers[__builtin_ctz(read)];
        if (!bound->bound || bound->ours || bound->bytes == NULL || bound->length == 0) {
            continue;
        }
        const uintptr_t at = (uintptr_t)bound->bytes + (uintptr_t)bound->programsAway;
        const struct Span span = {at, at + (bound->length - 1)};
        if (!spanKnown(&_shownSpans, span) && !addSpans(&_shownSpans, &(struct Spans){.list = (struct Span *)&span, .count = 1})) {
            _lost = YES;
        }
    }
    if (programs == NULL) {
        _shownElsewhere = YES;
    } else {
        // by addresses that it finds: whatever these are now, the program may put others there until the job runs
        _shownElsewhere |= programs->fragment_takes.all || programs->fragment_takes.count != 0;
    }
}

/// What this job has written of textures until now: those that its programs write, and the attachments, if something was drawn, or if the
/// pass begins with another colour or depth than is in memory
- (NSArray<id<MTLTexture>> *)texturesWritten
{
    NSMutableArray<id<MTLTexture>> *written = [NSMutableArray arrayWithArray:_imaged ?: @[]];
    // (what other encoders of a parallel one drew, append: looks at; it knows what the pass loads, too)
    const BOOL begins = !_isPart;
    for (uint32_t i = 0; i < _pass.targets; i++) {
        if (_pass.colours[i].target != NULL && !_pass.colours[i].isAlpha && !_pass.colours[i].isData && (_draws || (begins && !_pass.colours[i].loads))) {
            [written addObject:_descriptor.colorAttachments[i].texture];
        }
    }
    if (_depthAttached && (_draws || (begins && !_pass.zs.loadsDepth))) {
        [written addObject:_descriptor.depthAttachment.texture];
    }
    if (_stencilAttached && (_draws || (begins && !_pass.zs.loadsStencil))) {
        [written addObject:_descriptor.stencilAttachment.texture];
    }
    return written;
}

/// Whether a draw until now samples an attachment, and from where the job stores the tiles: four samples a pixel, which have no copy; or a texture of several levels or slices, which keeps storing its copy
/// (-jobDrawing:written:). The GPU draws tile after tile, each with all draws: so the first draw finds in one tile what the last one put into another
- (BOOL)readsWhereItStores DIRECT
{
    for (BroadcomV3D71Texture *sampled in _sampled) {
        const BOOL inPlace = sampled.sampledInPlace;
        for (uint32_t i = 0; i < _pass.targets; i++) {
            const struct Colour *c = &_pass.colours[i];
            MTLRenderPassColorAttachmentDescriptor *colour = c->target != NULL && !c->isAlpha && !c->isData && (inPlace ? c->stores || c->resolves || c->mixes : c->storesCopy) ? _descriptor.colorAttachments[i] : nil;
            BroadcomV3D71Texture *texture = (BroadcomV3D71Texture *)colour.texture;
            if (texture == nil || (sampled != texture && !BroadcomV3D71Overlap(sampled, texture))) {
                continue;
            }
            if (inPlace || (!_again && sampled.copyForSampling == texture.copyForSampling && ![sampled isJustLevel:colour.level slice:colour.slice of:texture])) {
                return YES;
            }
        }
        BroadcomV3D71Texture *depth = inPlace && _depthAttached ? (BroadcomV3D71Texture *)_descriptor.depthAttachment.texture : nil;
        if (depth != nil && (sampled == depth || BroadcomV3D71Overlap(sampled, depth))) {
            return YES;
        }
    }
    return NO;
}

/// (Vertex functions write no attachments, and of what the others wrote, theirs is not told apart)
- (void)barrierForTexturesAfter:(MTLRenderStages)after DIRECT
{
    _waitsForTextures = YES; // for what other parts wrote: append:
    NSArray<id<MTLTexture>> *behind = nil;
    if ((after & MTLRenderStageFragment) != 0) {
        behind = [self texturesWritten];
    } else { // what an earlier barrier was for stays
        behind = BroadcomV3D71Joined(_behindTextures, _imaged, nil);
    }
    _behindTextures = behind.count != 0 ? behind : nil;
    if ((after & MTLRenderStageFragment) != 0 && _draws && !_isPart && !_late) {
        _behindLooked = _behindLooked || _sampled != nil;
        _behindReads = _behindReads || [self readsWhereItStores];
    }
    _rarely |= behind.count != 0 || _behindReads || _behindLooked;
}

/// At a barrier of any kind, between whatever stages: a texture over a buffer is sampled from a copy that is made before the pass
- (void)barrierForCopies DIRECT
{
    _barred = YES;
    _barredDraws |= _draws;
    if (_stored != nil) {
        _behindUnder = [self storedUntilNow];
        _rarely = YES;
    }
    if (_listsWrite) {
        _behindLists = YES;
        _rarely = YES;
    }
    if (_lentUsed) {
        _behindLent = YES;
        _rarely = YES;
    }
}

- (void)memoryBarrierWithScope:(MTLBarrierScope)scope afterStages:(MTLRenderStages)after beforeStages:(MTLRenderStages)before
{
    [self barrierForCopies];
    if ((scope & MTLBarrierScopeBuffers) != 0) {
        [self barrierForBuffersAfter:after before:before];
    }
    if ((scope & (MTLBarrierScopeTextures | MTLBarrierScopeRenderTargets)) != 0) {
        [self barrierForTexturesAfter:after];
    }
}

- (void)memoryBarrierWithResources:(const id<MTLResource> __unsafe_unretained[])resources count:(NSUInteger)count
                       afterStages:(MTLRenderStages)after beforeStages:(MTLRenderStages)before
{
    [self barrierForCopies];
    for (NSUInteger i = 0; i < count; i++) {
        if ([(id)resources[i] isKindOfClass:[BroadcomV3D71Buffer class]]) {
            [self barrierForBuffersAfter:after before:before];
        } else if (resources[i] != nil) {
            [self barrierForTexturesAfter:after];
        }
    }
}

- (void)textureBarrier
{
    [self barrierForCopies];
    [self barrierForTexturesAfter:MTLRenderStageFragment];
}

enum Noted { kNotNoted, kNoted, kNotedBehind }; // of an address that a draw goes by: struct Followed, whose `shown` the last has

static enum Reached reaches(BroadcomV3D71RenderCommandEncoder *self, const struct v3dc_reach *reach, const struct Bound *buffers, MTLRenderStages stores,
                            struct Spans *spans, enum Noted follow);

/// Whether a draw reads, or writes again, what was written before the last barrier
- (BOOL)comesAfter:(const struct BroadcomV3D71Drawing *)drawing indices:(id<MTLBuffer>)indices indirect:(id<MTLBuffer>)indirect DIRECT
{
    const struct v3dc_pipeline *programs = drawing->programs;
    // The GPU draws tile after tile, each with all draws: what this draw's fragments write in one tile, those of an earlier draw would read in the next. And what its vertex function writes is there before the first
    // fragment of any draw. (Of buffers it is not looked up which they read)
    if (_behindShown && (programs->fragment_written | programs->vertex_written) != 0) {
        return YES;
    }
    // The same of what an earlier draw's vertex function reads, which runs again in each tile. Without a barrier such a draw is left out (keepsApart:)
    for (int stage = 0; stage < 2 && _behindDrawn; stage++) {
        const uint32_t written = stage == 0 ? programs->vertex_written : programs->fragment_written;
        if (written != 0 && (_drawnElsewhere || (written & V3DC_ELSEWHERE) != 0)) {
            return YES;
        }
        for (uint32_t bits = written; bits != 0; bits &= bits - 1) {
            const struct Bound *bound = &(stage == 0 ? _vertexBuffers : _fragmentBuffers)[__builtin_ctz(bits)];
            const uintptr_t at = (uintptr_t)bound->bytes + (uintptr_t)bound->programsAway;
            if (bound->bound && !bound->ours && bound->bytes != NULL && bound->length != 0
                && spansMeet(&(struct Spans){.list = &(struct Span){at, at + (bound->length - 1)}, .count = 1}, &_drawnSpans)) {
                return YES;
            }
        }
    }
    for (int stage = 0; stage < 2 && (_behindLooked || _behindShown || _behindDrawn); stage++) {
        for (uint32_t images = stage == 0 ? programs->vertex_images : programs->fragment_images; images != 0; images &= images - 1) {
            id<MTLTexture> texture = (stage == 0 ? _vertexNamed : _fragmentNamed)->textures[__builtin_ctz(images)];
            if ((_behindShown || _behindDrawn) && texture.buffer != nil) { // it writes that buffer
                return YES;
            }
            for (BroadcomV3D71Texture *sampled in _behindLooked && texture != nil ? _sampled : nil) {
                if (sampled == (id)texture || BroadcomV3D71Overlap(sampled, texture)) {
                    return YES;
                }
            }
        }
    }
    for (int stage = 0; stage < 2; stage++) {
        const struct v3dc_textures *named = stage == 0 ? &programs->vertex_textures : &programs->fragment_textures;
        const struct BroadcomV3D71Textures *found = stage == 0 ? _vertexNamed : _fragmentNamed;
        // (those whose depths are compared have no `units`; what is left has only its size asked for)
        uint32_t numbers = named->compared | (stage == 0 ? programs->vertex_images : programs->fragment_images);
        for (uint32_t units = named->textures; units != 0; units &= units - 1) {
            const uint8_t number = named->units[__builtin_ctz(units)];
            numbers |= number < 32 ? 1u << number : 0;
        }
        for (; numbers != 0; numbers &= numbers - 1) {
            id<MTLTexture> texture = found->textures[__builtin_ctz(numbers)];
            // A texture that is written or read by its number in a buffer may be another when the job runs; and so may a buffer that is written by its address,
            // below. Then it is too late to cut the pass: it is cut here, whichever it is now. (A part cannot be cut. It goes by what is there now, and if
            // that is another when the job runs the program is told: struct Followed. And what is made as the job runs finds what counts: _late)
            if (!_late && (((_behindTextures != nil || _behindUnder != nil)
                            && (_imagesFollowed || (named->elsewhere && named->texture_places[__builtin_ctz(numbers)].buffer != 0xff)))
                           || (_behindUnder != nil && _storesFollowed && texture.buffer != nil))) {
                if (!_isPart) {
                    return YES;
                }
                _movesBehind = YES;
            }
            for (id<MTLTexture> t in texture != nil ? _behindTextures : nil) {
                if (t == texture || BroadcomV3D71Overlap(t, texture)) {
                    return YES;
                }
            }
            for (BroadcomV3D71Buffer *b in texture != nil ? _behindBuffers : nil) {
                if (BroadcomV3D71Overlap(b, texture)) {
                    return YES;
                }
            }
            for (BroadcomV3D71Buffer *b in texture != nil ? _behindUnder : nil) {
                if (BroadcomV3D71Overlap(b, texture)) {
                    return YES;
                }
            }
        }
    }
    // where the numbers of its textures are the processor reads before the job, whatever the barrier says of stages
    for (int stage = 0; stage < 2 && _behindUnder != nil; stage++) {
        const struct Bound *buffers = stage == 0 ? _vertexBuffers : _fragmentBuffers;
        for (uint32_t bits = numbersIn(stage == 0 ? &programs->vertex_textures : &programs->fragment_textures); bits != 0; bits &= bits - 1) {
            const struct Bound *bound = &buffers[__builtin_ctz(bits)];
            if (meets(bound, _behindUnder)) {
                return YES;
            }
            if (_storesFollowed && bound->bound && !bound->ours) {
                if (!_isPart) {
                    return YES;
                }
                _movesBehind = YES;
            }
        }
    }
    if (_behindLent && programs->threadgroup_buffers != 0) {
        return YES;
    }
    if (_behindBuffers == nil) {
        return NO;
    }
    if (((programs->vertex_drawn | programs->vertex_written) & V3DC_ELSEWHERE) != 0) {
        return YES; // it may be anything
    }
    uint32_t vertex = programs->vertex_buffers | programs->vertex_written;
    for (uint32_t i = 0; i < programs->attribute_count; i++) {
        vertex |= programs->attributes[i].values != 0 ? 1u << drawing->attributes[programs->attributes[i].location].buffer : 0;
    }
    const uint32_t fragment = programs->fragment_buffers | programs->fragment_written;
    // so behind a store by an address, and for fragments that read or store by one
    const BOOL finds = programs->fragment_takes.all || programs->fragment_takes.count != 0, puts = (programs->fragment_written & V3DC_ELSEWHERE) != 0;
    BOOL moves = finds || puts || (_storesFollowed && (indices != nil || indirect != nil));
    for (uint32_t bits = _storesFollowed && !moves ? vertex & 0x7fffffff : 0; bits != 0; bits &= bits - 1) {
        const struct Bound *bound = &_vertexBuffers[__builtin_ctz(bits)];
        moves |= bound->bound && !bound->ours;
    }
    for (uint32_t bits = _storesFollowed && !moves ? fragment & 0x7fffffff : 0; bits != 0; bits &= bits - 1) {
        const struct Bound *bound = &_fragmentBuffers[__builtin_ctz(bits)];
        moves |= bound->bound && !bound->ours;
    }
    if (moves && !_isPart && !_late) {
        return YES;
    }
    _movesBehind |= moves;
    for (uint32_t bits = vertex & 0x7fffffff; bits != 0; bits &= bits - 1) {
        if (meets(&_vertexBuffers[__builtin_ctz(bits)], _behindBuffers)) {
            return YES;
        }
    }
    for (uint32_t bits = fragment & 0x7fffffff; bits != 0; bits &= bits - 1) {
        if (meets(&_fragmentBuffers[__builtin_ctz(bits)], _behindBuffers)) {
            return YES;
        }
    }
    // and what the fragments of a part, or of a list as the job runs, read or write by addresses that they find in memory: anything, if these are not to be seen here
    struct Span room[2 * V3DC_FOUND];
    struct Spans found = {.list = room};
    if ((finds && reaches(self, &programs->fragment_takes, _fragmentBuffers, 0, &found, kNotedBehind) != kSeen)
        || (puts && reaches(self, &programs->fragment_puts, _fragmentBuffers, 0, &found, kNotedBehind) != kSeen)) {
        return YES;
    }
    for (BroadcomV3D71Buffer *b in found.count != 0 ? _behindBuffers : nil) {
        const uintptr_t at = (uintptr_t)b.bytes + (uintptr_t)b.programsAway;
        if (spansMeet(&found, &(struct Spans){.list = &(struct Span){at, at + (b.length - 1)}, .count = 1})) {
            return YES;
        }
    }
    for (BroadcomV3D71Buffer *b in _behindBuffers) {
        if ((indices != nil && BroadcomV3D71Overlap(b, indices)) || (indirect != nil && BroadcomV3D71Overlap(b, indirect))) {
            return YES;
        }
    }
    return NO;
}

/// The programs that a draw will have: drawInViewport: goes by the same
- (const struct BroadcomV3D71Drawing *)programsAhead:(MTLPrimitiveType)type DIRECT
{
    const struct v3dc_keys *keys = _pipelineKeys;
    NSData *contents = nil;
    if (keys != NULL) {
        BOOL hidden = keysMeet(keys, _vertexBuffers, _fragmentBuffers, _stored);
        for (uint32_t i = 0; i < keys->count; i++) {
            hidden |= boundOf(&keys->keys[i], _vertexBuffers, _fragmentBuffers)->hidden;
        }
        contents = hidden && keys->size <= kBroadcomV3D71MostWhole ? nil : contentsOf(_variants, keys, _vertexBuffers, _fragmentBuffers);
    }
    return [self programsFor:contents type:type];
}

/// Before a draw, if there was a barrier: when it reads what was written before that, the job of the draws until now ends here. (Without a
/// place for a job of its own it is drawn as it would be without the barrier.)
- (void)goBehind:(MTLPrimitiveType)type indices:(id<MTLBuffer>)indices indirect:(id<MTLBuffer>)indirect patch:(BroadcomV3D71PatchDraw *)patch DIRECT
{
    if (_isPart) {
        [self readsAhead:indices];
        [self readsAhead:indirect];
        [self readsAhead:patch != nil ? patch->factors : nil];
        [self readsAhead:patch != nil ? patch->patchIndices : nil];
    }
    if ((_behindTextures == nil && _behindBuffers == nil && _behindUnder == nil && !_behindLists && !_behindReads && !_behindShown && !_behindLooked && !_behindDrawn && !_behindLent) || _ended || _lost
        || (patch == nil ? _pipelineWithoutPixels : _pipeline.withoutPixels)) {
        return;
    }
    if (_behindLists || _behindReads) { // it may read whatever a list wrote; or it writes what is read before it
        [self beginAgain];
        return;
    }
    for (BroadcomV3D71Buffer *b in patch != nil ? _behindBuffers : nil) {
        // what the CPU reads before the job
        _movesBehind |= _storesFollowed && _isPart;
        if ((_storesFollowed && !_isPart) || (patch->factors != nil && BroadcomV3D71Overlap(b, patch->factors)) || (patch->patchIndices != nil && BroadcomV3D71Overlap(b, patch->patchIndices))) {
            [self beginAgain];
            return;
        }
    }
    if (_pipelineKeys != NULL && _behindBuffers != nil) {
        const BOOL moves = _storesFollowed && keysMayMove(_pipelineKeys, _vertexBuffers, _fragmentBuffers);
        if (keysMeet(_pipelineKeys, _vertexBuffers, _fragmentBuffers, _behindBuffers) || (moves && !_isPart)) {
            [self beginAgain];
            return;
        }
        _movesBehind |= moves;
    }
    const struct BroadcomV3D71Drawing *drawing = [self programsAhead:type];
    if (drawing != NULL && drawing->programs != NULL ? [self comesAfter:drawing indices:indices indirect:indirect]
                                                     // none for the textures of now: others may be there by the time that the job runs
                                                     : !_isPart && !_late && _placed != NULL && (numbersIn(&_placed->vertex_textures) | numbersIn(&_placed->fragment_textures)) != 0) {
        [self beginAgain];
    }
}

/// Memory for what functions keep in the tile, when the pass is cut in two: a texture that nobody else knows of, with the pass's samples and layers
- (BOOL)placesData:(struct Colour *)c DIRECT
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Uint width:_pass.width height:_pass.height mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget;
    d.storageMode = MTLStorageModePrivate;
    d.sampleCount = _pass.samples4 ? 4 : 1;
    d.arrayLength = _pass.layers;
    d.textureType = _pass.layers > 1 ? (_pass.samples4 ? MTLTextureType2DMultisampleArray : MTLTextureType2DArray) : _pass.samples4 ? MTLTextureType2DMultisample : MTLTextureType2D;
    BroadcomV3D71Texture *texture = (BroadcomV3D71Texture *)[_device newTextureWithDescriptor:d];
    struct BroadcomV3D71Picture last = {0};
    if (texture == nil || ![texture picture:&c->picture atLevel:0 slice:0 depthPlane:0] || ![texture picture:&last atLevel:0 slice:_pass.layers - 1 depthPlane:0]) {
        [_device say:@"a pass is not drawn: there is no memory for the data in its tiles, which has to go on in another job"];
        c->picture = (struct BroadcomV3D71Picture){0};
        return NO;
    }
    c->copyStride = _pass.layers > 1 ? (last.address - c->picture.address) / (_pass.layers - 1) : 0;
    [_kept addObject:texture];
    return YES;
}

/// The attachments that are nowhere in memory get a place there, for this pass alone. NO: there is none.
- (BOOL)placesAttachments
{
    for (uint32_t i = 0; i < _pass.targets; i++) {
        struct Colour *c = &_pass.colours[i];
        if (c->isData && c->picture.address == 0 && ![self placesData:c]) {
            return NO;
        }
        MTLRenderPassColorAttachmentDescriptor *colour = c->target != NULL && !c->isAlpha && !c->isData ? _descriptor.colorAttachments[i] : nil;
        if (c->isAlpha) { // after the colour's, which has its place by now
            MTLRenderPassColorAttachmentDescriptor *of = _descriptor.colorAttachments[i - V3DC_ALPHA_PLACE];
            if ([(BroadcomV3D71Texture *)of.texture memoryless] && ![(BroadcomV3D71Texture *)of.texture alphaPicture:&c->picture atLevel:of.level slice:of.slice]) {
                return NO;
            }
        }
        if ([(BroadcomV3D71Texture *)colour.texture memoryless]
            && ([self samplesOf:colour] == nil
                || ![(BroadcomV3D71Texture *)colour.texture picture:&c->picture atLevel:colour.level slice:colour.slice depthPlane:colour.depthPlane])) {
            return NO;
        }
    }
    MTLRenderPassDepthAttachmentDescriptor *depth = _descriptor.depthAttachment;
    MTLRenderPassStencilAttachmentDescriptor *stencil = _descriptor.stencilAttachment;
    struct BroadcomV3D71Picture unused;
    const BOOL one = _depthAttached && _stencilAttached && depth.texture == stencil.texture;
    if (_depthAttached && [(BroadcomV3D71Texture *)depth.texture memoryless]) {
        if ([self samplesOf:depth] == nil
            || ![(BroadcomV3D71Texture *)depth.texture depth:&_pass.zs.depth stencil:&unused atLevel:depth.level slice:depth.slice]) {
            return NO;
        }
        if (one) {
            stencil.texture = depth.texture;
        }
    }
    const BOOL nowhere = _stencilAttached && [(BroadcomV3D71Texture *)stencil.texture memoryless];
    return (!nowhere || [self samplesOf:stencil] != nil)
        && (!(nowhere || one)
            || [(BroadcomV3D71Texture *)stencil.texture depth:&unused stencil:&_pass.zs.stencil atLevel:stencil.level slice:stencil.slice]);
}

/// The tables of what is bound were written over as a whole
- (void)forgetsWhatIsBound DIRECT
{
    _lastWords[0].program = _lastWords[1].program = _lastWords[2].program = NULL;
    _lastRecord.drawing = NULL;
    _heldDrawing = NULL;
    _bound = YES;
}

/// What was found out for the draws until now, and where in the job's memory it was written, is not for those that follow
- (void)forgets DIRECT
{
    memset(_knownTextures, 0, sizeof(_knownTextures));
    memset(_knownSamplers, 0, sizeof(_knownSamplers));
    memset(_knownPrograms, 0, sizeof(_knownPrograms));
    _lastWords[0].count = _lastWords[1].count = _lastWords[2].count = 0;
    [self forgetsWhatIsBound];
    _lastRecord.bytes = 0;
    _toldRecord = _toldIndexBytes = 0;
}

/// What was drawn until now becomes a job of its own, which stores all that the pass draws into, each sample of it, and the pass goes on
/// in another one that loads that: so the draws from here on find what those before a barrier wrote. NO: it cannot be done here, and the
/// program is told.
- (BOOL)beginAgain
{
    _behindTextures = nil;
    _behindBuffers = nil;
    _behindUnder = nil;
    _behindLists = _behindReads = _behindShown = _behindLooked = _behindDrawn = NO;
    _barredDraws = NO;
    _behindLent = NO;
    [self looksForRare];
    if (_isPart || _late) {
        NSString *why = _late ? @"not written: a barrier for what the same pass wrote, in a list of commands or before one in an encoder of a parallel encoder"
                              : @"not written: a barrier for what the same pass wrote, in an encoder of a parallel encoder";
        [_device say:why];
        if (!BroadcomV3D71IsWindowServer()) {
            [_buffer ?: _ranIn lacks:why];
        }
        return NO;
    }
    struct Pass until;
    BroadcomV3D71Job *job = nil;
    if (!_lost && [self placesAttachments]) {
        NSMutableArray *written = [NSMutableArray array];
        until = _pass;
        for (uint32_t i = 0; i < until.targets; i++) {
            struct Colour *c = &until.colours[i];
            if (c->target != NULL) {
                c->stores = YES;
                c->resolves = c->mixes = NO;
                _pass.colours[i].loads = YES;
                if (!c->isAlpha && !c->isData) {
                    [written addObject:_descriptor.colorAttachments[i].texture];
                }
            }
        }
        until.zs.storesDepth = _pass.zs.loadsDepth = _depthAttached;
        until.zs.storesStencil = _pass.zs.loadsStencil = _stencilAttached;
        until.zs.resolvesDepth = until.zs.choosesDepth = until.zs.resolvesStencil = until.zs.choosesStencil = NO;
        if (_depthAttached) {
            [written addObject:_descriptor.depthAttachment.texture];
        }
        if (_stencilAttached) {
            [written addObject:_descriptor.stencilAttachment.texture];
        }
        job = [self jobDrawing:&until written:written];
    }
    if (job == nil) {
        _lost = YES;
        return NO;
    }
    [_buffer add:job orFailure:nil];
    _again = YES;
    _kept = [_kept mutableCopy]; // what is set stays set, and what was handed over is in the memory that the job before has as well
    _afresh = nil;
    _bin = _data = (struct List){0};
    _draws = NO;
    _stateChanged = kToldEverything;
    _pass.left = _pass.top = _pass.right = _pass.bottom = 0;
    _pass.early = NO;
    _pass.written = _pass.given = _pass.draws = 0;
    _pass.way = kNoWay;
    [self forgets]; // the next draws say anew what they sample
    _storedSpans.count = _drawnSpans.count = 0;
    _foundNamed = _foundEarly = _foundSpans = _foundSpansYet = NO; // the job from here on has none of them yet
    _drawnElsewhere = NO;
    _apartOf = NULL;
    _layerWords = nil;
    _baseWords = nil;
    _lentUsed = NO;
    _notes = nil;
    if (_visibilitySlots != nil) {
        _counted = _counted ?: [NSMutableIndexSet indexSet];
        [_counted addIndexes:_visibilitySlots];
        _visibilitySlots = _visibilityAddress != 0 ? [NSMutableIndexSet indexSetWithIndex:_visibilityOffset] : nil;
    }
    return YES;
}

- (void)updateFence:(id<MTLFence>)fence afterStages:(MTLRenderStages)stages
{
}

- (void)waitForFence:(id<MTLFence>)fence beforeStages:(MTLRenderStages)stages
{
}

- (void)setDepthClipModeSPI:(MTLDepthClipMode)mode
{
    [self setDepthClipMode:mode];
}

/// The program is told by its command buffer's error, whose other work is done, and so is the log
- (void)leftOut:(NSString *)why DIRECT
{
    NSString *const what = [@"a draw is left out: " stringByAppendingString:why];
    [_buffer ?: _ranIn misses:what];
    [_device say:what];
}

- (void)bind:(struct Bound *)table buffer:(id<MTLBuffer>)given offset:(NSUInteger)offset atIndex:(NSUInteger)index DIRECT
{
    if (index >= 31) {
        return;
    }
    changes(self, table == _vertexBuffers, 1u << index);
    // (its own class, without a call, or one that macOS made from it: a buffer has that as long as somebody observes one of its properties)
    if (object_getClass(given) != [BroadcomV3D71Buffer class] && ![(id)given isKindOfClass:[BroadcomV3D71Buffer class]]) {
        table[index] = (struct Bound){.bound = NO}; // nil takes a buffer away
        return;
    }
    __unsafe_unretained BroadcomV3D71Buffer *const buffer = (BroadcomV3D71Buffer *)given;
    if (table[index].buffer != buffer || !table[index].bound) { // else the pass keeps it already
        keep(self, buffer);
    }
    // the driver's own pointer: `contents` is NULL for a private buffer, and changing its offset then left it without a length
    const NSUInteger size = buffer.size;
    table[index] = (struct Bound){YES, (uint32_t)(buffer.address + MIN(offset, size)), offset < size ? buffer.at + offset : NULL,
                                  offset < size ? (uint32_t)(size - offset) : 0, buffer.hidden, NO, buffer, buffer.away};
}

#pragma mark Textures and samplers

- (void)bind:(struct BroadcomV3D71Textures *)table texture:(id<MTLTexture>)texture atIndex:(NSUInteger)index DIRECT
{
    changes(self, table == &_vertexTextures, kBroadcomV3D71StreamTextures);
    if (index < kBroadcomV3D71TexturePlaces) {
        if (texture != nil && texture != table->textures[index]) { // the pass keeps the one that is there already
            keep(self, texture);
        }
        table->textures[index] = texture;
        table->textureCount = MAX(table->textureCount, (uint8_t)(index + 1));
    }
}

- (void)bind:(struct BroadcomV3D71Textures *)table sampler:(id<MTLSamplerState>)sampler atIndex:(NSUInteger)index DIRECT
{
    changes(self, table == &_vertexTextures, kBroadcomV3D71StreamTextures);
    if (index < V3DC_SAMPLERS) {
        if (sampler != nil && (__bridge const void *)sampler == (__bridge const void *)table->samplers[index]) {
            table->clamped[index] = NO;
            return;
        }
        const BOOL ours = [(id)sampler isKindOfClass:[BroadcomV3D71SamplerState class]];
        table->samplerCount = MAX(table->samplerCount, (uint8_t)(index + 1));
        table->samplers[index] = ours ? (BroadcomV3D71SamplerState *)sampler : nil;
        table->clamped[index] = NO;
        if (ours) {
            keep(self, sampler);
        }
    }
}

- (void)setVertexTexture:(id<MTLTexture>)texture atIndex:(NSUInteger)index
{
    [self bind:&_vertexTextures texture:texture atIndex:index];
}

- (void)setFragmentTexture:(id<MTLTexture>)texture atIndex:(NSUInteger)index
{
    [self bind:&_fragmentTextures texture:texture atIndex:index];
}

- (void)setVertexTextures:(const id<MTLTexture>[])textures withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self bind:&_vertexTextures texture:textures[i] atIndex:range.location + i];
    }
}

- (void)setFragmentTextures:(const id<MTLTexture>[])textures withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self bind:&_fragmentTextures texture:textures[i] atIndex:range.location + i];
    }
}

- (void)setVertexSamplerState:(id<MTLSamplerState>)sampler atIndex:(NSUInteger)index
{
    [self bind:&_vertexTextures sampler:sampler atIndex:index];
}

- (void)setFragmentSamplerState:(id<MTLSamplerState>)sampler atIndex:(NSUInteger)index
{
    [self bind:&_fragmentTextures sampler:sampler atIndex:index];
}

- (void)setVertexSamplerStates:(const id<MTLSamplerState>[])samplers withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self bind:&_vertexTextures sampler:samplers[i] atIndex:range.location + i];
    }
}

- (void)setFragmentSamplerStates:(const id<MTLSamplerState>[])samplers withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self bind:&_fragmentTextures sampler:samplers[i] atIndex:range.location + i];
    }
}

// The levels that a draw may sample, given with the sampler and not in it
- (void)bind:(struct BroadcomV3D71Textures *)table sampler:(id<MTLSamplerState>)sampler least:(float)least greatest:(float)greatest atIndex:(NSUInteger)index DIRECT
{
    [self bind:table sampler:sampler atIndex:index];
    if (index < V3DC_SAMPLERS) {
        table->clamped[index] = YES;
        table->least[index] = least;
        table->greatest[index] = MAX(least, greatest); // the greatest wins where they cross, as on Apple's GPUs
    }
}

- (void)setVertexSamplerState:(id<MTLSamplerState>)sampler lodMinClamp:(float)least lodMaxClamp:(float)greatest atIndex:(NSUInteger)index
{
    [self bind:&_vertexTextures sampler:sampler least:least greatest:greatest atIndex:index];
}

- (void)setFragmentSamplerState:(id<MTLSamplerState>)sampler lodMinClamp:(float)least lodMaxClamp:(float)greatest atIndex:(NSUInteger)index
{
    [self bind:&_fragmentTextures sampler:sampler least:least greatest:greatest atIndex:index];
}

- (void)setVertexSamplerStates:(const id<MTLSamplerState>[])samplers lodMinClamps:(const float[])least lodMaxClamps:(const float[])greatest
                     withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self bind:&_vertexTextures sampler:samplers[i] least:least[i] greatest:greatest[i] atIndex:range.location + i];
    }
}

- (void)setFragmentSamplerStates:(const id<MTLSamplerState>[])samplers lodMinClamps:(const float[])least lodMaxClamps:(const float[])greatest
                       withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self bind:&_fragmentTextures sampler:samplers[i] least:least[i] greatest:greatest[i] atIndex:range.location + i];
    }
}

- (void)setFragmentTexture:(id<MTLTexture>)texture atTextureIndex:(NSUInteger)textureIndex samplerState:(id<MTLSamplerState>)sampler
            atSamplerIndex:(NSUInteger)samplerIndex
{
    [self setFragmentTexture:texture atIndex:textureIndex];
    [self bind:&_fragmentTextures sampler:sampler atIndex:samplerIndex];
}

#pragma mark Buffers

/// For the places beyond Metal's, and while a pipeline has them elsewhere: where what the program binds at `index` is kept, if that is not in its place
/// itself. `offset`: its offset's. NULL: it is in its place, or there is none
- (struct Bound *)keptFor:(NSUInteger)index offset:(uint32_t **)offset DIRECT
{
    if (index >= 31 && index < 36) {
        *offset = &_beyondOffsets[index - 31];
        return &_beyond[index - 31];
    }
    for (uint32_t k = 0; k < 5 && _moved != NULL; k++) {
        if (_moved[k] == index + 1) {
            *offset = &_asideOffsets[k];
            return &_aside[k];
        }
    }
    return NULL;
}

/// What is kept for a place beyond Metal's has changed: into the place that the pipeline has for it
- (void)movesAgain:(NSUInteger)index DIRECT
{
    if (index >= 31 && _moved != NULL && _moved[index - 31] != 0) {
        const uint32_t to = _moved[index - 31] - 1u;
        _vertexBuffers[to] = _beyond[index - 31];
        _vertexOffsets[to] = _beyondOffsets[index - 31];
        changes(self, YES, 1u << to);
        _apartOf = NULL;
    }
}

/// Another pipeline is set, one of the two with such places: what was put aside comes back, and the new one's come in
- (void)moveBeyond:(const uint8_t *)moved DIRECT
{
    for (uint32_t k = 0; k < 5 && _moved != NULL; k++) {
        if (_moved[k] != 0) {
            const uint32_t to = _moved[k] - 1u;
            _vertexBuffers[to] = _aside[k];
            _vertexOffsets[to] = _asideOffsets[k];
            changes(self, YES, 1u << to);
        }
    }
    _moved = moved;
    for (uint32_t k = 0; k < 5 && moved != NULL; k++) {
        if (moved[k] != 0) {
            _aside[k] = _vertexBuffers[moved[k] - 1];
            _asideOffsets[k] = _vertexOffsets[moved[k] - 1];
            [self movesAgain:31 + k];
        }
    }
    _apartOf = NULL;
}

- (void)setVertexBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    if (index >= 31 || _moved != NULL) {
        uint32_t *from = NULL;
        struct Bound *const kept = [self keptFor:index offset:&from];
        if (kept != NULL) {
            [self bind:kept buffer:buffer offset:offset atIndex:0];
            *from = (uint32_t)offset;
            [self movesAgain:index];
            return;
        }
    }
    [self bind:_vertexBuffers buffer:buffer offset:offset atIndex:index];
    _apartOf = NULL;
    _vertexOffsets[index < 31 ? index : 31] = (uint32_t)offset;
}

- (void)setFragmentBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    [self bind:_fragmentBuffers buffer:buffer offset:offset atIndex:index];
    _fragmentOffsets[index < 31 ? index : 31] = (uint32_t)offset;
}

- (void)setVertexVisibleFunctionTable:(id<MTLVisibleFunctionTable>)table atBufferIndex:(NSUInteger)index
{
    [self setVertexBuffer:(BroadcomV3D71FunctionTable *)table offset:0 atIndex:index];
}

- (void)setVertexVisibleFunctionTables:(const id<MTLVisibleFunctionTable> __unsafe_unretained[])tables withBufferRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setVertexVisibleFunctionTable:tables[i] atBufferIndex:range.location + i];
    }
}

- (void)setFragmentVisibleFunctionTable:(id<MTLVisibleFunctionTable>)table atBufferIndex:(NSUInteger)index
{
    [self setFragmentBuffer:(BroadcomV3D71FunctionTable *)table offset:0 atIndex:index];
}

- (void)setFragmentVisibleFunctionTables:(const id<MTLVisibleFunctionTable> __unsafe_unretained[])tables withBufferRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setFragmentVisibleFunctionTable:tables[i] atBufferIndex:range.location + i];
    }
}

- (void)setVertexBuffers:(const id<MTLBuffer> __unsafe_unretained[])buffers offsets:(const NSUInteger[])offsets withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setVertexBuffer:buffers[i] offset:offsets[i] atIndex:range.location + i];
    }
}

- (void)setFragmentBuffers:(const id<MTLBuffer> __unsafe_unretained[])buffers offsets:(const NSUInteger[])offsets withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setFragmentBuffer:buffers[i] offset:offsets[i] atIndex:range.location + i];
    }
}

- (void)move:(struct Bound *)bound from:(uint32_t)old to:(NSUInteger)offset DIRECT
{
    bound->address += (uint32_t)offset - old;
    const uint64_t whole = (uint64_t)bound->length + old;
    if (bound->bytes != NULL && offset < whole) {
        bound->bytes = bound->bytes - old + offset;
        bound->length = (uint32_t)(whole - offset);
    } else {
        bound->bytes = NULL;
        bound->length = 0;
    }
}

- (void)setVertexBufferOffset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    if (index >= 31 || _moved != NULL) {
        uint32_t *from = NULL;
        struct Bound *const kept = [self keptFor:index offset:&from];
        if (kept != NULL) {
            if (kept->bound) {
                [self move:kept from:*from to:offset];
                *from = (uint32_t)offset;
                [self movesAgain:index];
            }
            return;
        }
    }
    if (index < 31 && _vertexBuffers[index].bound) {
        changes(self, YES, 1u << index);
        [self move:&_vertexBuffers[index] from:_vertexOffsets[index] to:offset];
        _apartOf = NULL;
        _vertexOffsets[index] = (uint32_t)offset;
    }
}

- (void)setFragmentBufferOffset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    if (index < 31 && _fragmentBuffers[index].bound) {
        changes(self, NO, 1u << index);
        [self move:&_fragmentBuffers[index] from:_fragmentOffsets[index] to:offset];
        _fragmentOffsets[index] = (uint32_t)offset;
    }
}

/// Bytes that the program hands over with the call: copied into the pass's own memory, and many into some of their own. NO: there are none,
/// and what is bound stays as it was. Without memory for them the pass fails.
- (BOOL)bind:(struct Bound *)table bytes:(const void *)bytes length:(NSUInteger)length atIndex:(NSUInteger)index DIRECT
{
    if (index >= 31 || bytes == NULL || length == 0) {
        return NO;
    }
    changes(self, table == _vertexBuffers, 1u << index);
    if (length > kPieceBytes / 2) {
        BroadcomV3D71Memory *memory = _lost || length > UINT32_MAX ? nil : [BroadcomV3D71Memory memoryForJobWithLength:length device:_device];
        table[index] = (struct Bound){.bound = NO};
        if (memory == nil) {
            _lost = YES;
            return YES;
        }
        memcpy(memory.contents, bytes, length);
        [_kept addObject:memory];
        table[index] = (struct Bound){.bound = YES, .address = (uint32_t)memory.gpuAddress, .bytes = memory.contents, .length = (uint32_t)length, .ours = YES};
        return YES;
    }
    table[index] = (struct Bound){.bound = NO};
    if ([self roomForData:(uint32_t)length + 16]) {
        const uint32_t at = here(&_data, 16);
        const uint8_t *copy = _data.bytes + _data.used;
        place(&_data, bytes, (uint32_t)length);
        table[index] = (struct Bound){.bound = YES, .address = at, .bytes = copy, .length = (uint32_t)length, .ours = YES};
    }
    return YES;
}

- (void)setVertexBytes:(const void *)bytes length:(NSUInteger)length atIndex:(NSUInteger)index
{
    if (index >= 31 || _moved != NULL) {
        uint32_t *from = NULL;
        struct Bound *const kept = [self keptFor:index offset:&from];
        if (kept != NULL) {
            if ([self bind:kept bytes:bytes length:length atIndex:0]) {
                *from = 0;
                [self movesAgain:index];
            }
            return;
        }
    }
    if ([self bind:_vertexBuffers bytes:bytes length:length atIndex:index]) {
        _vertexOffsets[index] = 0;
    }
}

- (void)setFragmentBytes:(const void *)bytes length:(NSUInteger)length atIndex:(NSUInteger)index
{
    if ([self bind:_fragmentBuffers bytes:bytes length:length atIndex:index]) {
        _fragmentOffsets[index] = 0;
    }
}

// The same with the distance from one vertex to the next in the buffer. A pipeline that has a distance of its own goes by that.

- (void)setVertexBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset attributeStride:(NSUInteger)stride atIndex:(NSUInteger)index
{
    [self setVertexBuffer:buffer offset:offset atIndex:index];
    _vertexStrides[index < 31 ? index : 31] = (uint32_t)stride;
}

- (void)setVertexBuffers:(const id<MTLBuffer> __unsafe_unretained[])buffers offsets:(const NSUInteger[])offsets
        attributeStrides:(const NSUInteger[])strides withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setVertexBuffer:buffers[i] offset:offsets[i] attributeStride:strides[i] atIndex:range.location + i];
    }
}

- (void)setVertexBufferOffset:(NSUInteger)offset attributeStride:(NSUInteger)stride atIndex:(NSUInteger)index
{
    [self setVertexBufferOffset:offset atIndex:index];
    _vertexStrides[index < 31 ? index : 31] = (uint32_t)stride;
}

- (void)setVertexBytes:(const void *)bytes length:(NSUInteger)length attributeStride:(NSUInteger)stride atIndex:(NSUInteger)index
{
    [self setVertexBytes:bytes length:length atIndex:index];
    _vertexStrides[index < 31 ? index : 31] = (uint32_t)stride;
}

#pragma mark The pass's memory

/// A new piece. NO: there is none, and the pass will fail.
- (BOOL)piece:(BroadcomV3D71Memory * __strong *)memory DIRECT
{
    *memory = _lost ? nil : [BroadcomV3D71Memory memoryForJobWithLength:kPieceBytes device:_device];
    if (*memory == nil) {
        _lost = YES;
        return NO;
    }
    [_kept addObject:*memory];
    return YES;
}

/// The GPU's address of zeros, for a buffer that a function reads and the program has not set: Apple's GPUs draw then, and what is read is
/// nothing. They are the job's own, since a function may write there too. 0: there is no memory for them.
- (uint32_t)zeros DIRECT
{
    if (_zeros == nil || [_kept indexOfObjectIdenticalTo:_zeros] == NSNotFound) {
        _zeros = _lost ? nil : [BroadcomV3D71Memory memoryForJobWithLength:kBroadcomV3D71BeforeZeros + kBroadcomV3D71ZeroBytes device:_device];
        if (_zeros == nil) {
            return 0;
        }
        memset(_zeros.contents, 0, kBroadcomV3D71BeforeZeros + kBroadcomV3D71ZeroBytes);
        [_kept addObject:_zeros];
    }
    return (uint32_t)_zeros.gpuAddress + kBroadcomV3D71BeforeZeros;
}

/// NO: there is no memory for so many bytes of what the lists refer to
- (BOOL)roomForData:(uint32_t)bytes DIRECT
{
    if (_data.bytes != NULL && !_data.full && _data.limit - _data.used >= bytes) {
        return YES;
    }
    BroadcomV3D71Memory *memory = nil;
    if (bytes > kPieceBytes - kFirstBinBytes || ![self piece:&memory]) {
        return NO;
    }
    if (_bin.bytes == NULL) {
        // the first piece: its start is the binner's list
        _bin = (struct List){.bytes = memory.contents, .limit = kFirstBinBytes - kBinReserve, .address = (uint32_t)memory.gpuAddress};
        _data = (struct List){.bytes = (uint8_t *)memory.contents + kFirstBinBytes, .limit = kPieceBytes - kFirstBinBytes,
                              .address = (uint32_t)memory.gpuAddress + kFirstBinBytes};
    } else {
        _data = (struct List){.bytes = memory.contents, .limit = kPieceBytes, .address = (uint32_t)memory.gpuAddress};
    }
    return YES;
}

/// NO: there is no memory for the binner's commands of one more draw. The list goes on in a new piece when one is full: its last
/// command there is a branch.
- (BOOL)roomForBinning DIRECT
{
    if (_bin.bytes == NULL && ![self roomForData:0]) {
        return NO;
    }
    if (!_bin.full && _bin.limit - _bin.used >= kDrawBinBytes) {
        return YES;
    }
    BroadcomV3D71Memory *memory = nil;
    if (![self piece:&memory]) {
        return NO;
    }
    _bin.limit += V3D71_BRANCH_length;
    put_command(&_bin, BRANCH, .address = (uint32_t)memory.gpuAddress);
    _bin = (struct List){.bytes = memory.contents, .limit = kPieceBytes - kBinReserve, .address = (uint32_t)memory.gpuAddress};
    return YES;
}

SHARED BOOL beginsList(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self);

- (uint8_t *)placeForBranch:(uint32_t *)after DIRECT
{
    if (![self roomForBinning] || !beginsList(self)) {
        return NULL;
    }
    uint8_t *branch = _bin.bytes + _bin.used;
    for (int i = 0; i < V3D71_BRANCH_length; i++) {
        put_command(&_bin, NOP);
    }
    *after = here(&_bin, 1);
    _lost |= _bin.full; // which the room above should not let happen
    return _lost ? NULL : branch;
}

- (uint32_t)nextCommand DIRECT
{
    return [self roomForBinning] ? here(&_bin, 1) : 0;
}

- (void)goOnAt:(uint32_t)to DIRECT
{
    if ([self roomForBinning]) {
        put_command(&_bin, BRANCH, .address = to);
        _lost |= _bin.full;
    }
}

- (void)branch:(uint8_t *)from to:(uint32_t)to DIRECT
{
    struct List list = {.bytes = from, .limit = V3D71_BRANCH_length};
    put_command(&list, BRANCH, .address = to);
}

#pragma mark Draws

static uint32_t bitsOf(float value)
{
    uint32_t bits;
    memcpy(&bits, &value, sizeof(bits));
    return bits;
}

static uint32_t halfBitsOf(float value)
{
    const _Float16 half = (_Float16)value;
    uint16_t bits;
    memcpy(&bits, &half, sizeof(bits));
    return bits;
}

/// What is known of a texture that the pass keeps. The first time it is asked
static struct KnownTexture *known(struct KnownTexture *all, id<MTLTexture> texture)
{
    const void *const this = (__bridge const void *)texture;
    const uint32_t first = (uint32_t)(((uintptr_t)texture >> 4) * 0x9e3779b97f4a7c15ull >> 32); // by bits that all of the address goes into
    struct KnownTexture *k = &all[first % kKnownTextures];
    for (uint32_t i = 0; i < 4; i++) { // its place, or one of the three after it if others have that
        struct KnownTexture *other = &all[(first + i) % kKnownTextures];
        if (other->texture == this) {
            return other;
        }
        if (other->texture == NULL) {
            k = other;
            break;
        }
    }
    struct BroadcomV3D71Sampled sampled;
    const BOOL can = [(id)texture isKindOfClass:[BroadcomV3D71Texture class]] && [(BroadcomV3D71Texture *)texture sampledKind:&sampled]; // (not by its copy, for which there may be no memory yet)
    // (0, 2 and 4: V3D's R8, RG8 and RGBA8; sRGB is said beside them)
    *k = (struct KnownTexture){.texture = can ? this : NULL, .wide = can && sampled.wide, .unmixed = can && sampled.wide && !sampled.filters,
                               .other = can && sampled.type != 0 && sampled.type != 2 && sampled.type != 4,
                               .halves = can && BroadcomV3D71IsSmallFloat(sampled.type) && !sampled.cube, .mixed = can && sampled.filters && !sampled.cube};
    return k;
}

/// The units whose textures, as bound now, give back 32 bits a channel. Adds to `others`, unless NULL,
/// those whose textures' channels are not 8 bits from 0 to 1, to `unmixed` the textures of which the texture unit mixes no pixels, and to `halves` those of small floats
static uint32_t wideUnits(struct KnownTexture *all, const struct v3dc_textures *named, const struct BroadcomV3D71Textures *textures, uint32_t *others,
                          uint32_t *unmixed, uint32_t *halves)
{
    uint32_t wide = 0;
    for (uint32_t units = named->textures; units != 0; units &= units - 1) {
        const uint32_t unit = (uint32_t)__builtin_ctz(units);
        const uint8_t index = named->units[unit];
        if (index < 32 && textures->textures[index] != nil) {
            const struct KnownTexture *k = known(all, textures->textures[index]);
            wide |= (uint32_t)k->wide << unit;
            *unmixed |= (uint32_t)k->unmixed << index;
            *halves |= (uint32_t)k->halves << index;
            if (others != NULL) {
                *others |= (uint32_t)k->other << unit;
            }
        }
    }
    return wide;
}

/// What else than the texture is in the record of the one that has the number `number`
static uint32_t knownHow(const struct v3dc_textures *named, uint32_t number)
{
    return (named->compared >> number & 1) | (named->textures_buffer >> number & 1) << 1 | (named->textures_3d >> number & 1) << 2
        | (named->textures_ms >> number & 1) << 3 | (uint32_t)named->texture_places[number].level << 4;
}

/// The stream of a program that had the last one, if nothing was set since but buffers: the same with other addresses. 0: it is to be made anew.
/// (Most draws of a game are such: another place in the memory of its uniforms, or bytes given with a call.)
SHARED uint32_t uniformsAgain(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self, const struct v3dc_program *program, const struct BroadcomV3D71Stream *stream,
                              const struct Bound *buffers, uint32_t spill, uint32_t code, const float *scale, struct LastWords *last)
{
    // (`program`: a stream that is another for each draw, or whose textures buffers name, never says it)
    if (last->program != program || last->count == 0 || last->code != code || last->spill != spill || memcmp(last->scale, scale, sizeof(last->scale)) != 0
        || memcmp(last->blendColour, self->_blendColour, sizeof(last->blendColour)) != 0) {
        return 0;
    }
    const uint32_t changed = last->changed & stream->buffers;
    if (changed == 0) {
        return last->address; // nothing that is in it was set since
    }
    if ((changed & kBroadcomV3D71StreamTextures) != 0) {
        return 0;
    }
    uint32_t *const words = last->words[last->which];
    uint32_t others = 0;
    for (uint32_t i = 0; i < stream->addressCount; i++) {
        const uint32_t k = stream->addresses[i];
        const struct v3dc_uniform uniform = program->uniforms[k];
        const struct Bound *bound = &buffers[uniform.buffer];
        if (uniform.buffer >= 31 || !bound->bound) {
            last->count = 0; // some of `words` are this draw's already
            return 0;
        }
        const uint32_t word = uniform.kind == V3DC_STORAGE_BYTES ? bound->length : bound->address + uniform.value;
        others |= words[k] ^ word;
        words[k] = word;
    }
    last->changed = 0;
    if (others != 0) {
        last->address = here(&self->_data, 4);
        placeWords(&self->_data, words, last->count);
    }
    return last->address;
}

/// A program's stream of uniforms for this draw, in the pass's memory. 0: something that the program reads is not there, and
/// _lacking says what.
- (uint32_t)uniformsOf:(const struct v3dc_program *)program stream:(const struct BroadcomV3D71Stream *)stream buffers:(const struct Bound *)buffers textures:(const struct BroadcomV3D71Textures *)textures
                 named:(const struct v3dc_textures *)named spill:(uint32_t)spill code:(uint32_t)code scale:(const float *)scale last:(struct LastWords *)last DIRECT
{
    _drawsOwn |= stream->own;
    const BOOL lasting = !stream->own && !named->elsewhere;
    last->program = NULL;
    // The samplers' records first, one for each sampler that the program names: the stream itself is in one piece
    const uint32_t records = named->mixed != 0 ? V3DC_ALL_SAMPLER_RECORDS : V3DC_SAMPLER_RECORDS;
    uint32_t samplers[V3DC_ALL_SAMPLER_RECORDS];
    BOOL pixels[V3DC_ALL_SAMPLER_RECORDS];
    if (stream->samplerCount != 0) {
        // (in two parts, so that a program which mixes nothing clears what it always did, by a few instructions and no call)
        memset(samplers, 0, V3DC_SAMPLER_RECORDS * sizeof(samplers[0]));
        memset(pixels, 0, V3DC_SAMPLER_RECORDS * sizeof(pixels[0]));
        if (named->mixed != 0) {
            memset(samplers + V3DC_SAMPLER_RECORDS, 0, (V3DC_ALL_SAMPLER_RECORDS - V3DC_SAMPLER_RECORDS) * sizeof(samplers[0]));
            memset(pixels + V3DC_SAMPLER_RECORDS, 0, (V3DC_ALL_SAMPLER_RECORDS - V3DC_SAMPLER_RECORDS) * sizeof(pixels[0]));
        }
    }
    for (uint32_t i = 0; i < stream->samplerCount; i++) {
        const struct v3dc_uniform uniform = program->uniforms[stream->samplers[i]];
        if (uniform.buffer >= records || samplers[uniform.buffer] != 0) {
            continue;
        }
        const uint32_t sampler = uniform.buffer % V3DC_NEAREST;
        const BOOL own = sampler >= V3DC_SAMPLERS && sampler - V3DC_SAMPLERS < named->own_sampler_count;
        const BOOL set = sampler < V3DC_SAMPLERS && textures->samplers[sampler] != nil, clamped = set && textures->clamped[sampler];
        const uint64_t what = own ? named->own_samplers[sampler - V3DC_SAMPLERS] : set ? (uintptr_t)textures->samplers[sampler] : 0;
        const uint32_t how = (uint32_t)own | (uint32_t)set << 1 | (uint32_t)clamped << 2 | (uint32_t)(uniform.buffer / V3DC_NEAREST) << 3
            | (own ? (uint32_t)named->own_biases[sampler - V3DC_SAMPLERS] << 16 : 0);
        const float least = clamped ? textures->least[sampler] : 0, greatest = clamped ? textures->greatest[sampler] : 0;
        struct KnownSampler *before = &_knownSamplers[(what >> 4 ^ what >> 9 ^ how) % kKnownSamplers];
        if (before->packed && before->what == what && before->how == how && before->least == least && before->greatest == greatest) {
            samplers[uniform.buffer] = before->address;
            pixels[uniform.buffer] = before->pixels;
            continue;
        }
        // a place where the program has set no sampler samples as a sampler does that nothing was said of
        struct BroadcomV3D71Sampling sampling = BroadcomV3D71SamplingOfBits(0x7bff0000080049, 0);
        if (sampler >= V3DC_SAMPLERS) {
            if (sampler - V3DC_SAMPLERS < named->own_sampler_count) {
                sampling = BroadcomV3D71SamplingOfBits(named->own_samplers[sampler - V3DC_SAMPLERS], named->own_biases[sampler - V3DC_SAMPLERS]);
            }
        } else if (textures->samplers[sampler] != nil) {
            sampling = *textures->samplers[sampler].sampling;
            if (textures->clamped[sampler]) {
                sampling.leastLevel = textures->least[sampler];
                sampling.greatestLevel = textures->greatest[sampler];
            }
        }
        BroadcomV3D71TakeFor(&sampling, uniform.buffer);
        uint8_t record[V3D71_SAMPLER_STATE_length];
        samplerRecord(&sampling, record);
        samplers[uniform.buffer] = here(&_data, 32);
        *before = (struct KnownSampler){.packed = BroadcomV3D71UnpackedWhat == NULL, .pixels = sampling.pixels, .what = what, .how = how, .least = least, .greatest = greatest,
                                        .address = samplers[uniform.buffer]};
        pixels[uniform.buffer] = sampling.pixels;
        place(&_data, record, sizeof(record));
    }
    // and the textures' records, as Mesa's v3d_setup_texture_shader_state(); 1: no texture at the place
    uint32_t states[32];
    if (stream->textureCount != 0) {
        memset(states, 0, sizeof(states));
    }
    for (uint32_t i = 0; i < stream->textureCount; i++) {
        const struct v3dc_uniform uniform = program->uniforms[stream->textures[i]];
        if (uniform.buffer >= 32
            || (states[uniform.buffer] != 0 && (states[uniform.buffer] != 1 || uniform.kind != V3DC_IMAGE))) {
            continue;
        }
        if (named->elsewhere && named->texture_places[uniform.buffer].buffer != 0xff) {
            _imagesFollowed |= uniform.kind == V3DC_IMAGE;
            _samplesFollowed = YES;
        }
        // (what a program writes is also put on the pass's list of those, below)
        const uint32_t how = knownHow(named, uniform.buffer);
        struct KnownTexture *before = NULL;
        if (uniform.kind == V3DC_TEXTURE && textures->textures[uniform.buffer] != nil) {
            before = known(_knownTextures, textures->textures[uniform.buffer]);
            if (before->packed && before->how == how) {
                states[uniform.buffer] = before->address;
                continue;
            }
        }
        BroadcomV3D71Texture *texture = (BroadcomV3D71Texture *)textures->textures[uniform.buffer];
        const BOOL nowhere = texture == nil && uniform.kind == V3DC_IMAGE;
        if (nowhere) {
            texture = BroadcomV3D71Nowhere(_device, named, uniform.buffer);
        }
        if (texture == nil && !nowhere) {
            states[uniform.buffer] = 1;
            continue;
        }
        struct BroadcomV3D71Sampled sampled;
        BroadcomV3D71Memory *copy = BroadcomV3D71SampledAs(texture, named, uniform.buffer, &sampled);
        if (copy == nil) {
            _lacking = [NSString stringWithFormat:@"it samples the texture at %u%@", uniform.buffer, BroadcomV3D71WhyNotSampled(texture)];
            return 0;
        }
        uint8_t record[kBroadcomV3D71TextureRecordBytes];
        BroadcomV3D71TextureRecord(&sampled, (named->compared & 1u << uniform.buffer) != 0, record);
        states[uniform.buffer] = here(&_data, 32);
        const struct TextureRecord noted = {_data.bytes + _data.used, texture, sampled, (named->compared & 1u << uniform.buffer) != 0};
        _records = _records ?: [NSMutableData new];
        [_records appendBytes:&noted length:sizeof(noted)];
        place(&_data, record, sizeof(record));
        _sampled = _sampled ?: [NSMutableArray new];
        if ([_sampled indexOfObjectIdenticalTo:texture] == NSNotFound) {
            [_sampled addObject:texture];
            [_kept addObject:copy]; // whose address the record has
        }
        if (before != NULL && before->texture != NULL && BroadcomV3D71UnpackedWhat == NULL) { // both lists have it: the pass keeps them
            before->packed = YES;
            before->how = how;
            before->address = states[uniform.buffer];
        }
        // written by the program, in its copy: the copy is made before the job as for sampling, and is the texture's
        // pixels after it
        if (uniform.kind == V3DC_IMAGE) {
            _imaged = _imaged ?: [NSMutableArray new];
            _imagedSlots = _imagedSlots ?: [NSMutableArray new];
            if ([_imaged indexOfObjectIdenticalTo:texture] == NSNotFound) {
                [_imaged addObject:texture];
                [_imagedSlots addObject:@(uniform.buffer + (textures == _vertexNamed ? 100 : 0))]; // (a vertex function's from 100 on)
            }
        }
    }
    // The constants all at once, and then the words that are this draw's: beside the job's memory if they are few, where they may be all what they were
    const uint32_t at = here(&_data, 4), count = program->uniform_count;
    uint32_t *const few = last->words[last->which ^ 1];
    uint32_t *const final = (uint32_t *)(void *)(_data.bytes + _data.used);
    uint32_t *const words = count <= kLastWords ? few : final;
    BOOL late = NO; // the job writes into them
    if (words == few) {
        copyWords(few, stream->words, count);
    } else {
        placeWords(&_data, stream->words, count);
    }
    if (_data.full) {
        return at; // and the pass is lost
    }
    for (uint32_t i = 0; i < stream->changes; i++) {
        const uint32_t k = stream->changing[i];
        const struct v3dc_uniform uniform = program->uniforms[k];
        uint32_t word = uniform.value;
        switch (uniform.kind) {
        case V3DC_CONSTANT: break;
        case V3DC_PROGRAM_ADDRESS: word += code; break;
        case V3DC_BLEND_COLOUR: word = bitsOf(_blendColour[uniform.buffer & 3]); break;
        case V3DC_VIEWPORT_X_SCALE: word = bitsOf(scale[0]); break;
        case V3DC_VIEWPORT_Y_SCALE: word = bitsOf(scale[1]); break;
        case V3DC_VIEWPORT_Z_SCALE: word = bitsOf(scale[2]); break;
        case V3DC_VIEWPORT_Z_OFFSET: word = bitsOf(scale[3]); break;
        case V3DC_BUFFER_ADDRESS: case V3DC_STORAGE_ADDRESS: // the second where a function has the address itself, to choose by
            word = uniform.buffer < 31 && buffers[uniform.buffer].bound ? buffers[uniform.buffer].address : [self zeros];
            if (word == 0) {
                _lacking = [NSString stringWithFormat:@"the buffer at %u that its functions read is not set, and there is no memory for zeros", uniform.buffer];
                return 0;
            }
            word += uniform.value;
            break;
        case V3DC_OPTIONAL_ADDRESS:
            word = uniform.buffer < 31 && buffers[uniform.buffer].bound ? buffers[uniform.buffer].address + uniform.value : 0;
            break;
        case V3DC_TEXTURE: case V3DC_IMAGE:
            // Without a texture at the place the GPU has one of its own, of nothing, as Mesa's write_tmu_p0() has it
            if (uniform.buffer >= 32 || states[uniform.buffer] == 0) {
                _lacking = @"a texture at a place that is not there";
                return 0;
            }
            word = states[uniform.buffer] == 1 ? uniform.value & 0xf : states[uniform.buffer] | uniform.value;
            break;
        case V3DC_SAMPLER:
            if (uniform.buffer >= records || samplers[uniform.buffer] == 0) {
                _lacking = @"a sampler at a place that is not there";
                return 0;
            }
            // and whether places are counted in pixels: a bit of this word, as Mesa's v3d_pack_unnormalized_coordinates()
            word = samplers[uniform.buffer] | uniform.value | (pixels[uniform.buffer] ? 2 : 0);
            break;
        case V3DC_TEXTURE_WIDTH: case V3DC_TEXTURE_HEIGHT: case V3DC_TEXTURE_DEPTH: case V3DC_TEXTURE_LAYERS: case V3DC_TEXTURE_LEVELS:
        case V3DC_TEXTURE_SAMPLES: {
            // what Metal says of the texture as it is bound, a view as the view
            id<MTLTexture> texture = uniform.buffer < 32 ? textures->textures[uniform.buffer] : nil;
            if (texture == nil) {
                word = 0;
                break;
            }
            word = uniform.kind == V3DC_TEXTURE_WIDTH ? (uint32_t)texture.width : uniform.kind == V3DC_TEXTURE_HEIGHT ? (uint32_t)texture.height
                : uniform.kind == V3DC_TEXTURE_DEPTH ? (uint32_t)texture.depth : uniform.kind == V3DC_TEXTURE_LEVELS ? (uint32_t)texture.mipmapLevelCount
                : uniform.kind == V3DC_TEXTURE_SAMPLES ? (uint32_t)texture.sampleCount
                : (uint32_t)(texture.textureType == MTLTextureTypeCube ? 6 : texture.arrayLength);
            break;
        }
        case V3DC_TEXTURE_STEP: {
            id<MTLTexture> texture = uniform.buffer < 32 ? textures->textures[uniform.buffer] : nil;
            word = bitsOf(BroadcomV3D71StepOf(texture, uniform.value));
            break;
        }
        case V3DC_HANDED_STEP: { // of the fragment function's, whichever stage this stream is for
            id<MTLTexture> texture = uniform.buffer < 32 && _placed != NULL && _fragmentNamed != NULL ? _fragmentNamed->textures[uniform.buffer] : nil;
            word = texture == nil ? 0 : bitsOf(BroadcomV3D71HandedStepOf(&_placed->fragment_textures, _fragmentNamed, uniform.buffer, uniform.value, known(_knownTextures, texture)->mixed));
            break;
        }
        case V3DC_PARAMETER:
            if (uniform.value == V3DC_LAYER_WORD) {
                // which the job writes there for each layer
                uint32_t *at = &final[k];
                late = YES;
                _layerWords = _layerWords ?: [NSMutableData new];
                [_layerWords appendBytes:&at length:sizeof(at)];
                word = 0;
            } else if (uniform.value == V3DC_BASE_VERTEX_WORD) {
                if (_baseFrom != nil) {
                    // the job looks there: what is in the buffer now may not be it yet
                    const struct BaseWord base = {&final[k], _baseFrom, _baseAt};
                    late = YES;
                    keep(self, _baseFrom);
                    _baseWords = _baseWords ?: [NSMutableData new];
                    [_baseWords appendBytes:&base length:sizeof(base)];
                }
                word = _baseVertex;
            } else if (uniform.value == V3DC_STENCIL_WORD) {
                word = _stencilWord;
            } else if (uniform.value == V3DC_ALPHA_WORD) {
                word = bitsOf(_alphaReference);
            } else if (uniform.value - V3DC_TILE_WORD <= V3DC_TILE_BYTES || uniform.value >= V3DC_THREADGROUP_WORD) {
                if (![self word:uniform.value ofTiles:&word]) {
                    return 0;
                }
            } else if (uniform.value >= V3DC_VIEW_WORD) {
                if (uniform.value >= V3DC_PATCH_POINTS_WORD) {
                    word = uniform.value == V3DC_PATCH_POINTS_WORD ? (_unshared != nil ? _unshared->how : _patch->points) : _vertexStrides[(uniform.value - V3DC_PATCH_STRIDE_WORD) % 31];
                    break;
                }
                word = uniform.value == V3DC_VIEW_WORD ? _view : uniform.value == V3DC_VIEWS_WORD ? _viewCount
                    : uniform.value == V3DC_VIEW_LAYER_WORD ? _views[_view].renderTargetArrayIndexOffset : _views[_view].viewportArrayIndexOffset;
            } else {
                word = uniform.value == V3DC_LAYERS_WORD ? _pass.layers : uniform.value == V3DC_VIEWPORT_WORD ? _viewportIndex : _viewportCount;
            }
            break;
        case V3DC_STORAGE_BYTES: // of a vertex buffer whose attributes the program fetches: beyond them it has zeros, as the GPU does (lastElement)
            word = uniform.buffer < 31 && buffers[uniform.buffer].bound ? (uint32_t)MIN(buffers[uniform.buffer].length, UINT32_MAX) : 0;
            break;
        case V3DC_PATCH_INDICES: // (a draw without them does not come here: whyNoPatches:)
            if (_unshared != nil && _unshared->late) {
                uint32_t *at = &final[k]; // which the job writes when it knows
                late = YES;
                [_unshared->addresses appendBytes:&at length:sizeof(at)];
            }
            word = (_unshared != nil ? _unshared->indices : _patch->indices) + uniform.value;
            break;
        case V3DC_MESH_ADDRESS: // of what the mesh function writes, for which there is memory when its job runs
            if (_patch == nil || _patch->mesh == nil) {
                _lacking = @"its functions are for draws of meshes";
                return 0;
            } else {
                uint32_t *at = &final[k];
                late = YES;
                [_patch->mesh->addresses appendBytes:&at length:sizeof(at)];
            }
            break;
        case V3DC_SAMPLER_LEVEL:
            word = bitsOf(BroadcomV3D71LevelOf(textures, uniform.buffer, uniform.value));
            break;
        case V3DC_SPILL_ADDRESS:
            if (spill == 0) {
                _lacking = @"no memory to put values aside";
                return 0;
            }
            word = spill;
            break;
        default:
            _lacking = @"a uniform of a kind that is not written";
            return 0;
        }
        words[k] = word;
    }
    if (words != few) {
        return at;
    }
    if (count == 0) { // a stream of nothing is still somewhere
        const uint32_t nothing = 0;
        place(&_data, &nothing, sizeof(nothing));
        return at;
    }
    if (lasting) {
        last->program = program;
        last->changed = 0;
        last->code = code;
        last->spill = spill;
        memcpy(last->scale, scale, sizeof(last->scale));
        memcpy(last->blendColour, _blendColour, sizeof(last->blendColour));
    }
    if (!late && last->count == count && sameWords(last->words[last->which], few, count)) {
        return last->address;
    }
    placeWords(&_data, few, count);
    last->which ^= 1;
    last->count = late ? 0 : count;
    last->address = at;
    return at;
}

/// The flags of the varyings, 24 a command, as Mesa's emit_varying_flags(): YES if a command was written
#define putFlags(list, PACKET, field, words)                                                                               \
    ({                                                                                                                     \
        BOOL any_ = NO;                                                                                                    \
        for (uint32_t w_ = 0; w_ < V3DC_FLAG_WORDS; w_++) {                                                                \
            if ((words)[w_] == 0) {                                                                                        \
                continue;                                                                                                  \
            }                                                                                                              \
            put_command(list, PACKET, .varying_offset_v0 = w_, .field##_flags_for_varyings_v024 = (words)[w_],                      \
                .action_for_##field##_flags_of_lower_numbered_varyings =                                                   \
                    any_ || w_ == 0 ? V3D_VARYING_FLAGS_ACTION_UNCHANGED : V3D_VARYING_FLAGS_ACTION_ZEROED,                 \
                .action_for_##field##_flags_of_higher_numbered_varyings =                                                  \
                    any_ ? V3D_VARYING_FLAGS_ACTION_UNCHANGED : V3D_VARYING_FLAGS_ACTION_ZEROED);                           \
            any_ = YES;                                                                                                    \
        }                                                                                                                  \
        any_;                                                                                                              \
    })

static void putVaryings(struct List *l, const struct Varyings *v)
{
    if (!putFlags(l, FLAT_SHADE_FLAGS, flat_shade, v->flat)) {
        put_command(l, ZERO_ALL_FLAT_SHADE_FLAGS);
    }
    if (!putFlags(l, NON_PERSPECTIVE_FLAGS, non_perspective, v->noPerspective)) {
        put_command(l, ZERO_ALL_NON_PERSPECTIVE_FLAGS);
    }
    if (!putFlags(l, CENTROID_FLAGS, centroid, v->centroid)) {
        put_command(l, ZERO_ALL_CENTROID_FLAGS);
    }
}

static NSString *namesOf(const struct v3dc_pipeline *programs)
{
    return [NSString stringWithFormat:@"%s and %s", programs->vertex_name, programs->fragment_name];
}

/// Whether a face's stencil test lets everything through and stays as it is where the depth test fails, so that the depth may be tried first
static BOOL keepsWhatFails(const struct BroadcomV3D71Stencil *s)
{
    return s->function == V3D_COMPARE_FUNC_ALWAYS && s->depthFails == V3D_STENCIL_OP_KEEP;
}

/// The vertex programs say how far a vertex is from the middle of the viewport, in 64ths of a pixel, and the GPU has 19 bits for that with the
/// sign: 4096 pixels are one too many. On a V3D 7.1.10 a viewport of 7680 is right, of one of 8192 a corner is wrong, and of 12288 nothing is drawn.
enum { kMostViewport = 8192 };

/// What the binner has to know before a draw and does not change with each: as Mesa's v3dX(emit_state). NO: the draw can touch
/// no pixel, and its vertex function writes nothing either (`writes`), or the GPU cannot draw it, which is told. `drawing` may have no
/// programs: then they are found when the job runs.
- (BOOL)putStateOf:(const struct BroadcomV3D71Drawing *)drawing writes:(BOOL)writes scale:(const float *)scale centre:(const float *)centre DIRECT
{
    const uint8_t all = _stateChanged;
    const struct Window window = windowOf(&_pass, &_viewport, &_scissor);
    const double left = window.left, top = window.top, right = window.right, bottom = window.bottom;
    const struct v3dc_pipeline *programs = drawing->programs;
    const BOOL nothing = !(right > left && bottom > top) || !_pipeline.rasterizes || drawing->sampleMask == 0;
    if (nothing && !writes) {
        return NO;
    }
    if (!nothing && _pixels && MAX(_pass.width, _pass.height) > V3DC_PIXELS_ACROSS) {
        [self leftOut:[NSString stringWithFormat:@"its positions are pixels, of a picture of %u x %u: that is written for up to %d", _pass.width, _pass.height, V3DC_PIXELS_ACROSS]];
        return NO;
    }
    if (!nothing && !(fabs(_viewport.width) < kMostViewport && fabs(_viewport.height) < kMostViewport)) {
        [self leftOut:[NSString stringWithFormat:@"its viewport of %g x %g pixels goes further than the GPU counts, which is less than %d", _viewport.width, _viewport.height,
                                                 kMostViewport]];
        return NO;
    }
    // (whether there are pixels at all is in both, and can come from the pipeline alone)
    const uint8_t changed = nothing != _noPixels ? all | kToldWindow | kToldTests : all;
    _noPixels = nothing;
    struct List *l = &_bin;
    if ((changed & kToldWindow) == 0) {
        // the same as before
    } else if (nothing) {
        put_command(l, CLIP_WINDOW); // of no pixels: the vertices are for what their function writes
    } else {
        const BOOL first = _pass.right == 0;
        _pass.left = first ? (uint32_t)left : MIN(_pass.left, (uint32_t)left);
        _pass.top = first ? (uint32_t)top : MIN(_pass.top, (uint32_t)top);
        _pass.right = MAX(_pass.right, (uint32_t)ceil(right));
        _pass.bottom = MAX(_pass.bottom, (uint32_t)ceil(bottom));
        const struct Clip clip = {l->bytes + l->used, (uint32_t)left, (uint32_t)top, (uint32_t)ceil(right), (uint32_t)ceil(bottom)};
        putClip(l, clip);
        if (_clipCount < kMostReaches) {
            _clips[_clipCount] = clip;
        }
        _clipCount++;
    }
    // Which way round is the front is right on a V3D 7.1.10: tools/scenes.m, cullback and facing
    // The depth and stencil tests: no depth test without an attachment for it, as Metal has it. For a stencil test there is always one: attachesStencil
    const struct BroadcomV3D71DepthStencil *tests = _part != kWhole ? &_partTests : _depthStencil.tests;
    // (the function's own stencil value in the place of the references; ones for each bit of a value that is not the same everywhere)
    const BOOL alone = _part == kZeros || _part == kBit, known = _part == kWhole && _pipeline.stencil == V3DC_STENCIL_KNOWN;
    const uint32_t frontValue = _part != kWhole ? 0xff : known ? _pipeline.stencilValue : _stencilFront & 0xff;
    const uint32_t backValue = _part != kWhole ? 0xff : known ? _pipeline.stencilValue : _stencilBack & 0xff;
    const BOOL depthTests = _depthAttached && tests != NULL;
    const BOOL stencils = _stencilAttached && tests != NULL && tests->stencils;
    const BOOL biased = _depthBias != 0 || _depthSlope != 0;
    if (depthTests && programs != NULL && !programs->writes_z && (!stencils || (keepsWhatFails(&tests->front) && keepsWhatFails(&tests->back)))) {
        // (this generation finds out by itself which draws of the pass go the other way or cannot be tried before their programs)
        const uint8_t f = tests->depthFunction;
        const BOOL nearer = f == V3D_COMPARE_FUNC_LESS || f == V3D_COMPARE_FUNC_LEQUAL;
        const BOOL farther = f == V3D_COMPARE_FUNC_GREATER || f == V3D_COMPARE_FUNC_GEQUAL;
        _pass.early |= nearer || farther || f == V3D_COMPARE_FUNC_EQUAL || f == V3D_COMPARE_FUNC_NEVER;
        if (_pass.way == kNoWay) {
            _pass.way = nearer ? kNearer : farther ? kFarther : kNoWay;
        }
    }
    BOOL blends = NO;
    uint32_t blendMask = 0, unwritten = 0;
    for (uint32_t i = 0; (changed & (kToldTests | kToldColours)) != 0 && i < kMostColours; i++) {
        const BOOL attached = i < _pass.targets && _pass.colours[i].target != NULL;
        const BOOL data = attached && _pass.colours[i].isData; // of which a function writes what it writes, whatever the pipeline says of this place
        blends |= attached && !data && drawing->targets[i].blends;
        blendMask |= attached && !data && drawing->targets[i].blends ? 1u << i : 0;
        unwritten |= (uint32_t)(data ? 0 : attached ? drawing->targets[i].unwritten : 0xf) << (4 * i);
    }
    // The front is clockwise to the GPU when it is counter-clockwise to Metal: y is down in memory. Mesa's v3dv has
    // it so. Values of a flat varying are the first vertex's in Metal ("direct3d provoking vertex"), unless OpenGL asks for the last.
    if ((changed & kToldTests) != 0) {
        put_command(l, CFG_BITS, .enable_forward_facing_primitive = !nothing && _cull != MTLCullModeFront,
            .enable_reverse_facing_primitive = !nothing && _cull != MTLCullModeBack,
            .clockwise_primitives = _winding == MTLWindingCounterClockwise, .direct3d_provoking_vertex = !_lastProvokes, .blend_enable = blends,
            .depth_test_function = depthTests ? tests->depthFunction : V3D_COMPARE_FUNC_ALWAYS, .z_updates_enable = depthTests && tests->depthWrites,
            .stencil_enable = stencils, .enable_depth_offset = biased, .rasterizer_oversample_mode = _pass.samples4 && !_pass.middle ? 1 : 0,
            .depth_bounds_test_enable = _depthAttached && (_depthLeast > 0.0f || _depthGreatest < 1.0f),
            .direct3d_wireframe_triangles_mode = _fill == MTLTriangleFillModeLines,
            // lines of four samples need end caps: the diamond-exit rule has no samples
            .line_rasterization = _pass.samples4 && !_pass.middle ? V3D_LINE_RASTERIZATION_PERP_END_CAPS : V3D_LINE_RASTERIZATION_DIAMOND_EXIT,
            .z_clipping_mode = _depthClip == MTLDepthClipModeClamp ? V3D_Z_CLIP_MODE_NONE : _fromBehind ? V3D_Z_CLIP_MODE_MIN_ONE_TO_ONE : V3D_Z_CLIP_MODE_ZERO_TO_ONE,
            .z_clamp_mode = _depthClip == MTLDepthClipModeClamp);
        if (stencils) {
            // one record for both faces when they are the same, as Mesa's v3d_create_depth_stencil_alpha_state()
            const struct BroadcomV3D71Stencil *front = &tests->front, *back = &tests->back;
            const BOOL same = memcmp(front, back, sizeof(*front)) == 0 && frontValue == backValue;
            put_command(l, STENCIL_CFG, .front_config = true, .back_config = same, .stencil_test_function = front->function,
                .stencil_test_fail_op = front->fails, .depth_test_fail_op = front->depthFails, .stencil_pass_op = front->passes,
                .stencil_test_mask = front->readMask, .stencil_write_mask = front->writeMask, .stencil_ref_value = frontValue);
            if (!same) {
                put_command(l, STENCIL_CFG, .back_config = true, .stencil_test_function = back->function, .stencil_test_fail_op = back->fails,
                    .depth_test_fail_op = back->depthFails, .stencil_pass_op = back->passes, .stencil_test_mask = back->readMask,
                    .stencil_write_mask = back->writeMask, .stencil_ref_value = backValue);
            }
        }
        if (biased) {
            put_command(l, DEPTH_OFFSET, .depth_offset_units = _depthBias, .depth_offset_factor = _depthSlope, .limit = _depthBiasClamp);
        }
        if (_depthAttached && (_depthLeast > 0.0f || _depthGreatest < 1.0f)) {
            put_command(l, DEPTH_BOUNDS_TEST_LIMITS, .lower_test_limit = _depthLeast, .upper_test_limit = _depthGreatest);
        }
    }
    if ((changed & kToldFixed) != 0) {
        _toldRecord = _toldIndexBytes = 0;
        put_command(l, POINT_SIZE, .point_size = 1.0f);
        put_command(l, TRANSFORM_FEEDBACK_SPECS, .enable = false);
    }
    if ((changed & kToldLineWidth) != 0) {
        put_command(l, LINE_WIDTH, .line_width = _lineWidth);
    }
    if ((changed & kToldViewport) != 0) {
        put_command(l, CLIPPER_XY_SCALING, .viewport_half_width_in_1_64th_of_pixel = scale[0], .viewport_half_height_in_1_64th_of_pixel = scale[1]);
        // a depth range of almost nothing is clipped without the guard band, as Mesa does it
        if (fabsf(scale[2]) < 0.01f) {
            put_command(l, CLIPPER_Z_SCALE_AND_OFFSET_NO_GUARDBAND, .viewport_z_scale_zc_to_zs = scale[2], .viewport_z_offset_zc_to_zs = scale[3]);
        } else {
            put_command(l, CLIPPER_Z_SCALE_AND_OFFSET, .viewport_z_scale_zc_to_zs = scale[2], .viewport_z_offset_zc_to_zs = scale[3]);
        }
        const double nearest = _fromBehind ? 2 * _viewport.znear - _viewport.zfar : _viewport.znear;
        put_command(l, CLIPPER_Z_MIN_MAX_CLIPPING_PLANES, .minimum_zw = (float)MIN(nearest, _viewport.zfar), .maximum_zw = (float)MAX(nearest, _viewport.zfar));
        // the centre of the viewport: its fine part may not be negative, the coarse part counts 64 pixels
        float fine[2] = {centre[0], centre[1]};
        int32_t coarse[2] = {0, 0};
        for (int i = 0; i < 2; i++) {
            if (fine[i] < 0) {
                const int32_t blocks = (int32_t)ceilf(-fine[i] / 64.0f);
                fine[i] += 64.0f * (float)blocks;
                coarse[i] = -blocks;
            }
        }
        put_command(l, VIEWPORT_OFFSET, .fine_x = fine[0], .coarse_x = coarse[0], .fine_y = fine[1], .coarse_y = coarse[1]);
    }
    if ((changed & kToldColours) != 0) {
        put_command(l, BLEND_ENABLES, .mask = blendMask);
        // one record for each set of attachments that blend alike
        uint32_t done = 0;
        for (uint32_t i = 0; i < kMostColours; i++) {
            if (!(blendMask & (1u << i)) || (done & (1u << i))) {
                continue;
            }
            uint32_t mask = 0;
            for (uint32_t j = i; j < kMostColours; j++) {
                const __typeof__(drawing->targets[0]) *a = &drawing->targets[i], *b = &drawing->targets[j];
                if ((blendMask & (1u << j)) && a->colourSource == b->colourSource && a->colourDestination == b->colourDestination
                    && a->colourMode == b->colourMode && a->alphaSource == b->alphaSource && a->alphaDestination == b->alphaDestination
                    && a->alphaMode == b->alphaMode) {
                    mask |= 1u << j;
                }
            }
            done |= mask;
            const __typeof__(drawing->targets[0]) *t = &drawing->targets[i];
            put_command(l, BLEND_CFG, .render_target_mask = mask, .color_blend_mode = t->colourMode, .color_blend_src_factor = t->colourSource,
                .color_blend_dst_factor = t->colourDestination, .alpha_blend_mode = t->alphaMode, .alpha_blend_src_factor = t->alphaSource,
                .alpha_blend_dst_factor = t->alphaDestination);
        }
        put_command(l, COLOR_WRITE_MASKS, .mask = alone ? UINT32_MAX : unwritten);
        _pass.written |= alone ? 0 : ~unwritten;
        put_command(l, SAMPLE_STATE, .coverage = 1.0f, .mask = drawing->samples == 4 ? drawing->sampleMask : 0xf);
    }
    if ((changed & kToldBlendColour) != 0) {
        put_command(l, BLEND_CONSTANT_COLOR, .red_f16 = halfBitsOf(_blendColour[0]), .green_f16 = halfBitsOf(_blendColour[1]),
            .blue_f16 = halfBitsOf(_blendColour[2]), .alpha_f16 = halfBitsOf(_blendColour[3]));
    }
    const struct Varyings varyings = programs != NULL ? varyingsOf(programs) : (struct Varyings){0};
    if ((changed & kToldFixed) != 0 || (programs != NULL && memcmp(&varyings, &_varyings, sizeof(varyings)) != 0)) {
        _varyings = varyings;
        putVaryings(l, &_varyings);
    }
    // the samples that pass, counted into the visibility buffer while the program asks for it
    if ((changed & kToldCount) != 0) {
        put_command(l, OCCLUSION_QUERY_COUNTER, .address = alone ? 0 : _visibilityAddress);
    }
    return YES;
}

/// What Apple's OpenGL ES draws with beside Metal's own kinds: the last vertex is joined to the first, or every triangle has the first. The GPU has both.
enum { kLineLoop = 5, kTriangleFan = 6 };

/// Whether a kind's primitives share vertices, so that an index of all ones starts anew
SHARED BOOL joins(MTLPrimitiveType type)
{
    return type == MTLPrimitiveTypeTriangleStrip || type == MTLPrimitiveTypeLineStrip || type == (MTLPrimitiveType)kLineLoop || type == (MTLPrimitiveType)kTriangleFan;
}

static uint32_t primitiveOf(MTLPrimitiveType type)
{
    switch ((NSUInteger)type) {
    case MTLPrimitiveTypePoint: return V3D_PRIM_POINTS;
    case MTLPrimitiveTypeLine: return V3D_PRIM_LINES;
    case MTLPrimitiveTypeLineStrip: return V3D_PRIM_LINE_STRIP;
    case MTLPrimitiveTypeTriangle: return V3D_PRIM_TRIANGLES;
    case kLineLoop: return V3D_PRIM_LINE_LOOP;
    case kTriangleFan: return V3D_PRIM_TRIANGLE_FAN;
    default: return V3D_PRIM_TRIANGLE_STRIP;
    }
}

/// The textures and samplers of a stage by the numbers that its program has for them
- (const struct BroadcomV3D71Textures *)namedBy:(const struct v3dc_textures *)named table:(const struct BroadcomV3D71Textures *)table
                                        buffers:(const struct Bound *)buffers found:(struct BroadcomV3D71Textures *)found DIRECT
{
    if (!named->elsewhere) {
        return table;
    }
    BroadcomV3D71Find(_device, named, table, ^struct BroadcomV3D71Bytes(uint8_t buffer) {
        return buffer < 31 && buffers[buffer].bound ? (struct BroadcomV3D71Bytes){buffers[buffer].bytes, buffers[buffer].length} : (struct BroadcomV3D71Bytes){0};
    }, _kept, found);
    return found;
}

/// The numbers that a draw found in argument buffers, which may be others when the job runs. Nil: there are none.
- (NSData *)numbersOf:(const struct v3dc_pipeline *)programs DIRECT
{
    NSMutableData *all = [NSMutableData data];
    for (int k = 0; k < 2; k++) {
        const struct Bound *buffers = k == 0 ? _vertexBuffers : _fragmentBuffers;
        NSData *some = BroadcomV3D71NumbersNow(k == 0 ? &programs->vertex_textures : &programs->fragment_textures, ^struct BroadcomV3D71Bytes(uint8_t buffer) {
            return buffer < 31 && buffers[buffer].bound && !buffers[buffer].ours ? (struct BroadcomV3D71Bytes){buffers[buffer].bytes, buffers[buffer].length}
                                                                                : (struct BroadcomV3D71Bytes){0};
        });
        [all appendData:some ?: [NSData data]];
        // (of a part of a parallel pass it is noted where they are: the processor reads them before the job)
        for (uint32_t bits = _isPart ? numbersIn(k == 0 ? &programs->vertex_textures : &programs->fragment_textures) : 0; bits != 0; bits &= bits - 1) {
            const struct Bound *bound = &buffers[__builtin_ctz(bits)];
            [self readsAhead:bound->bound && !bound->ours ? bound->buffer : nil];
        }
    }
    return all.length != 0 ? all : nil;
}

SHARED NSData *numbersNow(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self, const struct v3dc_pipeline *programs)
{
    return programs == NULL || (!programs->vertex_textures.elsewhere && !programs->fragment_textures.elsewhere) ? nil : [self numbersOf:programs];
}

/// Of the buffers `far`, those that are not set: v3dc_mixing.unset
SHARED uint32_t unsetOf(uint32_t far, const struct Bound *buffers)
{
    uint32_t unset = 0;
    for (; far != 0; far &= far - 1) {
        const int k = __builtin_ctz(far);
        unset |= buffers[k].bound ? 0 : 1u << k;
    }
    return unset;
}

/// BroadcomV3D71RenderPipelineState's drawingForContents:..., which takes locks and looks its programs up by a name that it makes: asked
/// once for what this pass's draws have in turn. `mixing`: NULL if there is nothing to mix, and no buffer that is not set and read far into
- (const struct BroadcomV3D71Drawing *)variantFor:(NSData *)contents wide:(uint64_t)wide mixing:(const struct v3dc_mixing *)mixing
                                             kind:(uint32_t)kind formats:(const uint32_t *)formats DIRECT
{
    for (int k = 0; k < kVariants; k++) {
        const struct Variant *v = &_variants[k];
        if (v->holder != nil && v->pipeline == _pipeline && v->wide == wide && v->kind == kind
            && v->mixes == (mixing != NULL) && (mixing == NULL || memcmp(v->mixing, mixing, sizeof(v->mixing)) == 0) && (v->contents == contents || (contents != nil && [v->contents isEqual:contents]))
            && (formats == NULL || memcmp(v->formats, formats, sizeof(v->formats)) == 0)) {
            return v->drawing;
        }
    }
    id holder = nil;
    const struct BroadcomV3D71Drawing *drawing = [_pipeline drawingForContents:contents wide:wide mixing:mixing points:(kind & 1) != 0
                                                                        images:formats != NULL ? [NSData dataWithBytes:formats length:sizeof(_variants[0].formats)] : nil
                                                                        layers:(kind & 2) != 0 viewports:(kind & 4) != 0 whole:(kind & kWholeKind) != 0
                                                                          near:(kind & kNearKind) != 0 stencilAlone:(kind & 32) != 0 holder:&holder];
    if (holder != nil) {
        struct Variant *v = &_variants[_nextVariant++ % kVariants];
        CFAutorelease(CFBridgingRetain(v->holder ?: holder)); // what a caller has of the one before
        _heldDrawing = _lastRecord.drawing = NULL; // which may be in that one, and another drawing may get its place in memory
        *v = (struct Variant){.pipeline = _pipeline, .contents = contents, .holder = holder, .drawing = drawing, .wide = wide, .kind = kind};
        if (mixing != NULL) {
            v->mixes = YES;
            memcpy(v->mixing, mixing, sizeof(v->mixing));
        }
        if (formats != NULL) {
            memcpy(v->formats, formats, sizeof(v->formats));
        }
    }
    // No programs that mix the pixels of 32-bit floats: the pipeline has said so in the log, and a picture of the nearest ones is better than none.
    // (For a sampler that asks for more than a mix there is none, and the draw is left out: it would be another picture without a word.)
    if (drawing == NULL && mixing != NULL && (mixing[0].must | mixing[1].must) == 0) {
        return [self variantFor:contents wide:wide mixing:NULL kind:kind formats:formats];
    }
    return drawing;
}

/// Whether the GPU has memory wherever the fragment program may read ahead of its function (v3dc_pipeline.fragment_ahead). A buffer that is not set is zeros,
/// more of them than a program reads ahead.
static BOOL reachesAhead(const struct Bound *buffers, const struct v3dc_ahead *ahead)
{
    for (uint32_t bits = ahead->buffers & 0x7fffffff; bits != 0; bits &= bits - 1) {
        const int k = __builtin_ctz(bits);
        const struct Bound *b = &buffers[k];
        if (b->bound && !BroadcomV3D71Reaches(b->address, b->length, ahead->ends[k])) {
            return NO;
        }
    }
    return YES;
}

enum { kWholeKind = 16, kNearKind = 64 }; // among variantFor:'s kinds: `whole` and `near`

/// Which other kinds of these programs a draw needs. kWholeKind: numbers of a texture go into 8 bits a channel as 16-bit floats, and the texture (`others`) has
/// others than such of 8 bits: floats beyond 0 and 1, and such that are no number. kNearKind: a buffer's memory ends before what the program may read of it.
SHARED uint32_t kindsBeside(const struct BroadcomV3D71Drawing *drawing, uint32_t others, const struct Bound *buffers)
{
    const struct v3dc_pipeline *programs = drawing != NULL ? drawing->programs : NULL;
    return programs == NULL ? 0 : ((programs->fragment_halves & others) != 0 ? kWholeKind : 0)
        | (programs->fragment_ahead.buffers != 0 && !reachesAhead(buffers, &programs->fragment_ahead) ? kNearKind : 0);
}

/// The pipeline's programs for these contents of its buffers (nil: for any), for the textures that are bound and this kind of primitive.
/// The pass keeps them. Without programs, or NULL: it has none, or none now.
- (const struct BroadcomV3D71Drawing *)programsFor:(NSData *)contents type:(MTLPrimitiveType)type DIRECT
{
    const struct BroadcomV3D71Drawing *drawing = contents != nil || _pipelineKeys != NULL ? [self variantFor:contents wide:0 mixing:NULL kind:0 formats:NULL]
        : _pipelineDrawing != NULL ? _pipelineDrawing : _pipeline.drawing;
    _placed = drawing != NULL ? drawing->programs : NULL;
    // Textures whose channels come back as 32 bits: programs made for them, by Mesa's units, which the programs say
    if (drawing != NULL && drawing->programs != NULL) {
        _vertexNamed = [self namedBy:&drawing->programs->vertex_textures table:&_vertexTextures buffers:_vertexBuffers found:&_vertexFound];
        _fragmentNamed = [self namedBy:&drawing->programs->fragment_textures table:&_fragmentTextures buffers:_fragmentBuffers found:&_fragmentFound];
        uint32_t others = 0, unmixed[2] = {0}, halves[2] = {0};
        const uint64_t wide = (uint64_t)wideUnits(_knownTextures, &drawing->programs->vertex_textures, _vertexNamed, NULL, &unmixed[0], &halves[0]) << 32
            | wideUnits(_knownTextures, &drawing->programs->fragment_textures, _fragmentNamed, &others, &unmixed[1], &halves[1]);
        halves[1] &= ~drawing->programs->carried; // (the vertices have done it)
        // and of 32-bit floats the program mixes the pixels itself, where a sampler wants them mixed; of all where one is of a kind that the GPU has not. And of 16-bit floats it puts the place
        // where the texture unit would cut it
        struct v3dc_mixing both[2];
        const struct v3dc_mixing *mixing = NULL;
        // Of a buffer that is not set a program reads zeros from memory, and there are so many of those: one that may go beyond them has no such buffer
        const uint32_t unset[2] = {unsetOf(drawing->programs->vertex_far, _vertexBuffers), unsetOf(drawing->programs->fragment_far, _fragmentBuffers)};
        // (a name as a string is made only where there is something to tell: this is on the way of every draw)
        const uint32_t missing[2] = {unsetOf(drawing->programs->vertex_keeps, _vertexBuffers), unsetOf(drawing->programs->fragment_keeps, _fragmentBuffers)};
        if (missing[0] != 0)
            BroadcomV3D71TellsOfKept(_device, @(drawing->programs->vertex_name), missing[0]);
        if (missing[1] != 0)
            BroadcomV3D71TellsOfKept(_device, @(drawing->programs->fragment_name), missing[1]);
        if ((unset[0] | unset[1] | unmixed[0] | unmixed[1] | halves[0] | halves[1]) != 0 || BroadcomV3D71MixesOtherwise(&drawing->programs->fragment_textures, _fragmentNamed)
            || BroadcomV3D71MixesOtherwise(&drawing->programs->vertex_textures, _vertexNamed)) {
            BroadcomV3D71MixingOf(&drawing->programs->vertex_textures, _vertexNamed, unmixed[0], halves[0], &both[0]);
            BroadcomV3D71MixingOf(&drawing->programs->fragment_textures, _fragmentNamed, unmixed[1], halves[1], &both[1]);
            both[0].unset = unset[0];
            both[1].unset = unset[1];
            mixing = (both[0].textures | both[1].textures | unset[0] | unset[1]) != 0 ? both : NULL;
        }
        if (wide != 0 || mixing != NULL) {
            drawing = [self variantFor:contents wide:wide mixing:mixing kind:0 formats:NULL];
        }
        uint32_t kind = 0;
        for (uint32_t more; (more = kindsBeside(drawing, others, _fragmentBuffers) & ~kind) != 0;) {
            kind |= more;
            drawing = [self variantFor:contents wide:wide mixing:mixing kind:kind formats:NULL];
        }
        // points whose vertex function gives their size: programs that put the size among a vertex's outputs, where the GPU
        // takes it (Core Animation draws the pixels of a path's edge so, with the pipeline that draws its spans as lines)
        const BOOL points = drawing != NULL && drawing->programs != NULL && type == MTLPrimitiveTypePoint && drawing->programs->sizes_points;
        // a function that writes textures: programs for the formats of the textures bound where it writes
        BOOL formats = NO;
        uint32_t bound[2][32] = {0};
        for (int stage = 0; stage < 2 && drawing != NULL && drawing->programs != NULL; stage++) {
            const struct BroadcomV3D71Textures *named = stage == 0 ? _vertexNamed : _fragmentNamed;
            for (uint32_t images = stage == 0 ? drawing->programs->vertex_images : drawing->programs->fragment_images; images != 0; images &= images - 1) {
                const int k = __builtin_ctz(images);
                bound[stage][k] = ((BroadcomV3D71Texture *)named->textures[k]).written;
                formats = YES;
            }
        }
        // in a pass of several layers, and with several viewports if the function chooses one: programs that throw away what is of others
        const BOOL alone = _part == kZeros || _part == kBit; // (the function's own programs name the same textures)
        const BOOL layers = _pass.layers > 1, viewports = _viewportCount > 1 && drawing != NULL && drawing->programs != NULL && drawing->programs->writes_viewport;
        if (points || formats || ((layers || viewports || alone) && drawing != NULL && drawing->programs != NULL)) {
            kind |= (points ? 1 : 0) | (layers ? 2 : 0) | (viewports ? 4 : 0) | (formats ? 8 : 0) | (alone ? 32 : 0);
            // (these are other programs, which may want more than the ones before)
            for (uint32_t more = 1; more != 0; kind |= more) {
                drawing = [self variantFor:contents wide:wide mixing:mixing kind:kind formats:formats ? bound[0] : NULL];
                more = kindsBeside(drawing, others, _fragmentBuffers) & ~kind;
            }
        }
    }
    if (drawing != NULL && drawing->programs != NULL && drawing->programs->stencil != V3DC_STENCIL_NONE && _pipelineKeys != NULL && _stencilAttached && !_stencilOwn) {
        [self leftOut:[NSString stringWithFormat:@"of %@: a stencil value from the function, which is found only after its linked functions are put in",
                                                 namesOf(drawing->programs)]];
        return NULL;
    }
    if (drawing != NULL && drawing->codeMemory != nil && drawing->codeMemory != _lastCode) {
        _lastCode = drawing->codeMemory;
        keep(self, drawing->codeMemory); // and so into a job's file
        if (drawing->spillMemory != nil) {
            keep(self, drawing->spillMemory);
        }
    }
    // (what is asked for a draw behind a barrier, for several views or viewports, or for a part of a draw goes by more than the pipeline and the textures)
    const struct v3dc_pipeline *own = _placed, *programs = drawing != NULL ? drawing->programs : NULL;
    const BOOL holds = own != NULL && programs != NULL && _pipelineKeys == NULL && !_rarely && _part == kWhole && !own->vertex_textures.elsewhere && !own->fragment_textures.elsewhere
        && (own->vertex_far | own->fragment_far | own->vertex_keeps | own->fragment_keeps | own->fragment_ahead.buffers | programs->fragment_ahead.buffers) == 0;
    _heldDrawing = holds ? drawing : NULL;
    _heldType = type;
    return drawing;
}

/// `early`: by a vertex function, or it may be
- (void)stores:(BroadcomV3D71Buffer *)buffer named:(NSString *)name early:(BOOL)early DIRECT
{
    if (early) {
        _storedEarly = _storedEarly ?: [NSMutableArray new];
        if ([_storedEarly indexOfObjectIdenticalTo:buffer] == NSNotFound) {
            [_storedEarly addObject:buffer];
        }
    }
    _stored = _stored ?: [NSMutableArray new];
    _storedNames = _storedNames ?: [NSMutableArray new];
    if ([_stored indexOfObjectIdenticalTo:buffer] == NSNotFound) {
        [_stored addObject:buffer];
        [_storedNames addObject:name];
    }
}

/// Of the buffers of a stage, those that its function writes: a bit for each place in `written`
- (void)stores:(uint32_t)written of:(const struct Bound *)buffers named:(const char *)name early:(BOOL)early DIRECT
{
    for (uint32_t i = 0; i < 31 && written >> i != 0; i++) {
        if ((written & 1u << i) != 0 && buffers[i].bound && buffers[i].buffer != nil) {
            [self stores:buffers[i].buffer named:[NSString stringWithFormat:@"%s%u", name, i] early:early];
        }
    }
}

static inline void freeSpans(struct Span **list)
{
    if (__builtin_expect(*list != NULL, 0)) {
        free(*list);
    }
}

static void freeAll(struct Spans *spans)
{
    free(spans->list);
}

/// Whether the program names it for the pass, or (`stores`) as written
static BOOL names(BroadcomV3D71RenderCommandEncoder *self, const void *object, MTLRenderStages stores)
{
    const uint32_t k = self->_usedCount != 0 ? *[self placeOfUsed:object] : 0;
    return k != 0 && hadSaid(self, stores ? self->_used[k - 1].written : self->_used[k - 1].said);
}

/// The memory that has an address of the GPU's: of the buffer that it is in, whether the program names that for the pass or not, or of a heap where no buffer has it.
/// Where several buffers share it, of those alone that the program names, if it names some (as written, if it is written). With `which` also what is
/// written, or for tools. NO: it is nobody's, or is written and no buffer's.
__attribute__((noinline))
static BOOL memoryAt(BroadcomV3D71RenderCommandEncoder *self, uint32_t address, MTLRenderStages stores, struct Span *span,
                     NSArray<BroadcomV3D71Buffer *> *__strong *which)
{
    BroadcomV3D71Addresses *all = self->_device.addresses;
    if (stores || BroadcomV3D71ListsFolder() != NULL) { // (for tools the job's file has what it reads, too)
        // (which buffers of a heap a function writes is not known where none has the address, so that others would not see it)
        *which = [all buffersAt:address];
        if (*which == nil && stores) {
            return NO;
        }
        NSMutableArray<BroadcomV3D71Buffer *> *named = nil;
        for (BroadcomV3D71Buffer *buffer in (*which).count > 1 ? *which : nil) {
            if (names(self, (__bridge const void *)buffer, stores)) {
                named = named ?: [NSMutableArray array];
                [named addObject:buffer];
            }
        }
        *which = named ?: *which;
    }
    return [all find:address preferring:^BOOL(const void *object) { return names(self, object, stores); } first:&span->first last:&span->last];
}

/// What is written there: the job keeps it, and tells others of its new contents. `i`: for its name, if the program does not name it
static void storesInto(BroadcomV3D71RenderCommandEncoder *self, NSArray<BroadcomV3D71Buffer *> *buffers, MTLRenderStages stores, uint32_t i)
{
    for (BroadcomV3D71Buffer *buffer in buffers) {
        keep(self, buffer);
        if (stores) {
            // by the number that it has among those that the program names, or behind them
            const uint32_t named = self->_usedCount != 0 ? *[self placeOfUsed:(__bridge const void *)buffer] : 0;
            [self stores:buffer named:[NSString stringWithFormat:@"found%u", named != 0 ? named - 1 : self->_usedCount + i] early:stores == MTLRenderStageVertex];
        }
    }
}

/// An address that the draw goes by, for the job. Draw after draw goes by the same, mostly. NULL: there is no memory, and the pass is lost
static struct Followed *follows(BroadcomV3D71RenderCommandEncoder *self, BroadcomV3D71Buffer *in, const uint8_t *at, uint32_t address, MTLRenderStages stores, BOOL shown)
{
    struct FollowedList *all = &self->_followed;
    self->_storesFollowed |= stores != 0;
    for (uint32_t k = all->count, end = k - MIN(k, 8u); k-- > end; ) {
        struct Followed *one = &all->list[k];
        if (one->at == at && one->address == address && one->stores == stores && one->shown == shown) {
            one->until = self->_namedUntil;
            return one;
        }
    }
    return addFollowed(self, &(struct Followed){.in = in, .at = at, .address = address, .until = self->_namedUntil, .stores = stores, .shown = shown});
}

/// The memory that a function reaches by the addresses which it finds in its buffers, looked up there as they are now (memoryAt). If some of them are not
/// to be seen here, or are nobody's, `spans` gets nothing, but what is written by the others is there all the same. `stores`: it is written, which is
/// noted, by the functions of this stage. `spans` has room for V3DC_FOUND more. `follow`: a draw goes by them, and they are noted for the job (struct
/// Followed), unless that runs already.
__attribute__((noinline))
static enum Reached reaches(BroadcomV3D71RenderCommandEncoder *self, const struct v3dc_reach *reach, const struct Bound *buffers, MTLRenderStages stores,
                            struct Spans *spans, enum Noted follow)
{
    if (reach->all && !stores) {
        return kAnywhere;
    }
    struct Span reached[V3DC_FOUND];
    NSArray<BroadcomV3D71Buffer *> *which[V3DC_FOUND];
    uint32_t count = 0;
    enum Reached known = reach->all ? kAnywhere : kSeen;
    for (uint32_t i = 0; i < reach->count; i++) {
        const struct Bound *bound = &buffers[reach->at[i].buffer];
        const uint32_t offset = reach->at[i].offset;
        if (!bound->bound || bound->hidden || bound->bytes == NULL || bound->length < sizeof(uint32_t) || offset > bound->length - sizeof(uint32_t)
            || (self->_stored != nil && meets(bound, self->_stored))) {
            known = kAnywhere;
            continue;
        }
        uint32_t address;
        memcpy(&address, bound->bytes + offset, sizeof(address));
        struct Followed *one = NULL;
        if (follow != kNotNoted && self->_buffer != nil && !bound->ours && bound->buffer != nil) {
            one = follows(self, bound->buffer, bound->bytes + offset, address, stores, follow == kNotedBehind);
        }
        if (address == 0 && !stores) {
            continue; // null: nobody's memory. (A function that stores by it is not to be trusted: as if nothing were known.)
        }
        struct Span span = {0};
        which[count] = nil;
        const BOOL there = address != 0 && memoryAt(self, address, stores, &span, &which[count]);
        span.found = one != NULL;
        if (one != NULL) {
            one->span = there ? span : (struct Span){0};
        }
        if (!there) {
            known = one == NULL ? kAnywhere : MIN(known, kNotYet);
            continue;
        }
        reached[count++] = span;
    }
    if (known != kSeen && !stores) {
        return known;
    }
    for (uint32_t i = 0; i < count; i++) {
        spans->list[spans->count++] = reached[i];
        storesInto(self, which[i], stores, i);
    }
    return known;
}

/// Of the buffers that the program names for a pass, those that a function may write by an address that it finds in memory. `early`: a vertex function
__attribute__((noinline)) // (a draw that finds nothing should not make room for it)
static void storesFound(BroadcomV3D71RenderCommandEncoder *self, BOOL early)
{
    for (uint32_t k = 0; k < self->_usedCount && (!self->_foundNamed || (early && !self->_foundEarly)); k++) {
        if (hadSaid(self, self->_used[k].written)) {
            [self stores:self->_used[k].object named:[NSString stringWithFormat:@"found%u", k] early:early];
        }
    }
    self->_foundNamed = YES;
    self->_foundEarly |= early;
}

/// Those in `stored`, which are known, and the pieces of memory that a function may write so, in a list with room for kStoredRoom besides, which the caller
/// frees. `yet`: the job looks again whether it is these. NULL: there is no memory for the list, or the program names none (nor a list of commands), and the
/// draw is left out.
__attribute__((noinline))
static struct Span *foundSpans(BroadcomV3D71RenderCommandEncoder *self, const struct Spans *stored, BOOL yet, uint32_t *count)
{
    struct Span *list = malloc((kStoredRoom + self->_usedCount) * sizeof(*list));
    if (list == NULL) {
        self->_lost = YES;
        return NULL;
    }
    const uint32_t before = stored->count;
    if (before != 0) {
        memcpy(list, stored->list, before * sizeof(*list));
    }
    uint32_t all = before;
    for (;;) {
        for (uint32_t k = 0; k < self->_usedCount; k++) {
            if (hadSaid(self, self->_used[k].written)) {
                list[all] = self->_used[k].span;
                list[all++].found = yet;
            }
        }
        if (all != before || self->_namedUntil >= self->_usedSaid) {
            break;
        }
        self->_namedUntil = self->_usedSaid; // of a list of draws: the program names it late, but it does
    }
    *count = all;
    const BOOL sets = (self->_buffer ?: self->_ranIn).hasResidencySets;
    if (all == before && self->_writtenLists.count != 0) {
        return list; // lists of commands, whose memory is the driver's own: nothing that the processor or a texture has a copy of
    }
    if (all == before) {
        NSString *why = sets ? @"not written: a function that writes by an address out of memory, which is not to be seen before it runs, or is no buffer's"
                             : @"not written: a function that writes by an address out of memory, in a pass that names no buffer for it (useResource)";
        [self->_device say:why];
        [self->_buffer ?: self->_ranIn lacks:why];
        free(list);
        return NULL;
    }
    if (sets) {
        // The program does what Metal asks for, and names what is written. That it writes something else, which only a set has, is not to be seen.
        [self->_device say:@"a function writes by an address out of memory that is not to be seen before it runs: taken to be in what the pass names as written, "
                            "and not in what only a residency set has"];
    }
    return list;
}

/// Whether a vertex function that reads by addresses which it finds in memory may read there: anywhere, unless the program says which
/// buffers and heaps it reaches. (It does not say so where it has residency sets: what is in these it need not name.)
__attribute__((noinline))
static BOOL verticesFind(BroadcomV3D71RenderCommandEncoder *self, const struct Spans *spans)
{
    if ((self->_buffer ?: self->_ranIn).hasResidencySets) {
        return YES;
    }
    BOOL says = NO;
    for (uint32_t k = 0; k < self->_usedCount; k++) {
        if (hadSaid(self, self->_used[k].read)) {
            says = YES;
            if (spansMeet(&(struct Spans){.list = &self->_used[k].span, .count = 1}, spans)) {
                return YES;
            }
        }
    }
    if (!says && self->_namedUntil < self->_usedSaid) {
        self->_namedUntil = self->_usedSaid; // as in foundSpans()
        return verticesFind(self, spans);
    }
    return !says;
}

/// Whether a vertex function may read what it writes itself, by addresses that it finds in memory: then it has to run once for a vertex (vertex_counts)
__attribute__((noinline))
static BOOL countsFound(BroadcomV3D71RenderCommandEncoder *self, const struct v3dc_pipeline *programs)
{
    const BOOL finds = programs->vertex_takes.all || programs->vertex_takes.count != 0, puts = (programs->vertex_written & V3DC_ELSEWHERE) != 0;
    if (programs->vertex_written == 0 || (!finds && !puts)) {
        return NO;
    }
    struct Span takenRoom[31 + V3DC_FOUND], putRoom[31 + V3DC_FOUND];
    struct Spans taken = {.list = takenRoom}, put = {.list = putRoom};
    // (which buffers are written does not change what is stored in the pass: that is noted when the draw is)
    if (reaches(self, &programs->vertex_takes, self->_vertexBuffers, 0, &taken, kNotNoted) != kSeen
        || reaches(self, &programs->vertex_puts, self->_vertexBuffers, 0, &put, kNotNoted) != kSeen) {
        return YES;
    }
    for (uint32_t i = 0; i < 31; i++) {
        const struct Bound *bound = &self->_vertexBuffers[i];
        if (!bound->bound || bound->ours || bound->bytes == NULL || bound->length == 0) {
            continue;
        }
        const uintptr_t at = (uintptr_t)bound->bytes + (uintptr_t)bound->programsAway;
        const struct Span span = {at, at + (bound->length - 1)};
        if ((programs->vertex_written >> i & 1) != 0) {
            put.list[put.count++] = span;
        } else if ((programs->vertex_buffers >> i & 1) != 0) {
            taken.list[taken.count++] = span;
        }
    }
    return spansMeet(&taken, &put);
}

- (void)readsStored DIRECT
{
    NSString *why = @"not written: a pass whose vertex functions read what the pass writes, as the GPU runs them again in each tile to draw";
    [_device say:why];
    [_buffer ?: _ranIn lacks:why];
}

/// A texture over a buffer is sampled from a copy, which is made before the GPU starts: what the pass writes into the buffer is not in it. At a
/// barrier the pass goes on in another job (goBehind:, and append: for the parts of a parallel pass). Without one Metal promises neither the old
/// nor the new of what fragments write; but what vertex functions write an Apple GPU's fragments see all the same, as those are through before.
- (void)sampledBesideStored DIRECT
{
    NSArray<BroadcomV3D71Buffer *> *seen = _storedEarly;
    if (seen == nil) {
        return;
    }
    for (BroadcomV3D71Texture *texture in _sampled) {
        BroadcomV3D71Buffer *under = (BroadcomV3D71Buffer *)texture.buffer;
        const struct Bound whole = {.bound = under != nil, .bytes = under.bytes, .length = (uint32_t)under.length, .programsAway = under.programsAway};
        if (meets(&whole, seen)) {
            NSString *why = @"not written: a pass that samples a texture over a buffer into which it writes";
            [_device say:why];
            [_buffer ?: _ranIn lacks:why];
            return;
        }
    }
}

/// Of a draw that has its programs: what they write, which the pass keeps, and what its vertex program reads as the GPU draws. The GPU runs
/// that program once to sort the triangles, and again in each tile that they are in: after all of the pass's vertex functions have written,
/// and among its fragments. NO: it would read there what the pass writes, and the pixels would be others than the function says. Such a draw
/// is left out, and so is one that writes what the draws before it read so. `pixels`: whether it can touch any; if not it is only sorted.
/// Nor is a strip drawn whose vertex function counts: the GPU runs it again for a vertex in each primitive that has it. Nor any draw with
/// such a function that this driver repeats: for each layer of the pass, and for each viewport if the function chooses one.
- (BOOL)keepsApart:(const struct BroadcomV3D71Drawing *)drawing type:(MTLPrimitiveType)type pixels:(BOOL)pixels DIRECT
{
    const struct v3dc_pipeline *programs = drawing->programs;
    const BOOL strip = joins(type);
    const BOOL again = _pass.layers > 1 || _viewCount > 1 || (_viewportCount > 1 && programs->writes_viewport);
    const BOOL counts = programs->vertex_counts || ((strip || again) && countsFound(self, programs));
    if (counts && strip) {
        NSString *why = @"not written: a strip whose vertex function counts in a buffer, as the GPU runs it several times for a vertex";
        [_device say:why];
        [_buffer ?: _ranIn lacks:why];
        return NO;
    }
    if (counts && again) {
        NSString *why = @"not written: a vertex function that counts in a buffer, in a pass of several layers or for one of several viewports or views";
        [_device say:why];
        [_buffer ?: _ranIn lacks:why];
        return NO;
    }
    if (_unshared != nil && (counts || (programs->vertex_written | programs->vertex_images) != 0)) {
        NSString *why = @"not written: a vertex function that writes memory or counts, in a draw with indices or of a strip whose fragment function asks where in its "
                        @"triangle it is ([[barycentric_coord]]): the GPU runs it for each corner of each triangle";
        [_device say:why];
        [_buffer ?: _ranIn lacks:why];
        return NO;
    }
    const uint32_t fragmentWritten = pixels ? programs->fragment_written : 0; // (V3DC_ELSEWHERE too: where to write it finds in memory)
    BOOL elsewhere = pixels && (programs->vertex_drawn & V3DC_ELSEWHERE) != 0;
    const BOOL writes = (programs->vertex_written | fragmentWritten) != 0;
    // (those that the pass knows already were looked at with what it had then, and what came later was looked at with them)
    struct Span drawnRoom[31 + V3DC_ATTRIBUTES + V3DC_FOUND], storedRoom[kStoredRoom];
    struct Spans drawn = {.list = drawnRoom}, stored = {.list = storedRoom};
    BOOL apart = YES;
    enum Reached seen = kSeen; // of what it writes by addresses
    __attribute__((cleanup(freeSpans))) struct Span *more = NULL;
    const uint32_t followed = _followed.count;
#define ADD(spans, all, from, offset)                                                                                           \
    if ((from)->bound && !(from)->ours && (from)->bytes != NULL && (from)->length > (offset)) {                                 \
        const uintptr_t at = (uintptr_t)(from)->bytes + (uintptr_t)(from)->programsAway;                                        \
        const struct Span span = {at + (offset), at + ((from)->length - 1)};                                                    \
        if (writes || !spanKnown(all, span)) {                                                                                  \
            (spans)->list[(spans)->count++] = span;                                                                             \
        }                                                                                                                       \
    }
    for (uint32_t bits = pixels ? programs->vertex_drawn & ~V3DC_ELSEWHERE : 0; bits != 0; bits &= bits - 1) {
        ADD(&drawn, &_drawnSpans, &_vertexBuffers[__builtin_ctz(bits)], 0);
    }
    for (uint32_t i = 0; pixels && i < programs->attribute_count; i++) {
        if (programs->attributes[i].values != 0) {
            const __typeof__(drawing->attributes[0]) *from = &drawing->attributes[programs->attributes[i].location];
            ADD(&drawn, &_drawnSpans, &_vertexBuffers[from->buffer], from->offset);
        }
    }
    // what it reads by addresses that it finds, also if the pass writes nothing yet: a later draw may
    if (elsewhere) {
        elsewhere = reaches(self, &programs->vertex_finds, _vertexBuffers, 0, &drawn, kNoted) != kSeen;
    }
    if (writes) {
        // and what is written so: if that is not to be seen here, it may be all that the program says is written
        if (((programs->vertex_written | fragmentWritten) & V3DC_ELSEWHERE) != 0) {
            // (of both stages, also if the first is not to be seen)
            const enum Reached vertices = (programs->vertex_written & V3DC_ELSEWHERE) == 0 ? kSeen
                : reaches(self, &programs->vertex_puts, _vertexBuffers, MTLRenderStageVertex, &stored, kNoted);
            const enum Reached fragments = (fragmentWritten & V3DC_ELSEWHERE) == 0 ? kSeen
                : reaches(self, &programs->fragment_puts, _fragmentBuffers, MTLRenderStageFragment, &stored, kNoted);
            seen = MIN(vertices, fragments);
            if (seen != kSeen && !_foundSpans && !(seen == kNotYet && _foundSpansYet)) {
                stored.list = more = foundSpans(self, &stored, seen == kNotYet, &stored.count);
                if (more == NULL) {
                    _followed.count = followed; // it is not drawn
                    return NO;
                }
            }
        }
        for (uint32_t bits = programs->vertex_written & ~V3DC_ELSEWHERE; bits != 0; bits &= bits - 1) {
            ADD(&stored, &_storedSpans, &_vertexBuffers[__builtin_ctz(bits)], 0);
        }
        for (uint32_t bits = fragmentWritten & ~V3DC_ELSEWHERE; bits != 0; bits &= bits - 1) {
            ADD(&stored, &_storedSpans, &_fragmentBuffers[__builtin_ctz(bits)], 0);
        }
        apart = !spansMeet(&drawn, &stored) && !(stored.count != 0 && (elsewhere || _drawnElsewhere) && verticesFind(self, &stored));
    }
    // from here on only what is new
    struct Spans *const lists[2] = {&drawn, &stored};
    const struct Spans *const known[2] = {&_drawnSpans, &_storedSpans};
    for (int l = 0; l < 2; l++) {
        uint32_t left = 0;
        for (uint32_t k = 0; k < lists[l]->count; k++) {
            if (!spanKnown(known[l], lists[l]->list[k])) {
                lists[l]->list[left++] = lists[l]->list[k];
            }
        }
        lists[l]->count = left;
    }
#undef ADD
    if (!apart || spansMeet(&stored, &_drawnSpans) || spansMeet(&drawn, &_storedSpans)
        || (elsewhere && _storedSpans.count != 0 && verticesFind(self, &_storedSpans))) {
        [self readsStored];
        _followed.count = followed;
        return NO;
    }
    if ((stored.count != 0 && !addSpans(&_storedSpans, &stored)) || (drawn.count != 0 && !addSpans(&_drawnSpans, &drawn))) {
        _lost = YES;
        return NO;
    }
    _drawnElsewhere |= elsewhere;
    _vertexWrites |= programs->vertex_images != 0;
    _apartOf = pixels && !writes ? programs : NULL;
    if (writes) {
        _vertexWrites |= programs->vertex_written != 0;
        [self stores:programs->vertex_written of:_vertexBuffers named:"vbuffer" early:YES];
        [self stores:fragmentWritten of:_fragmentBuffers named:"buffer" early:NO];
        if (seen != kSeen) {
            storesFound(self, (programs->vertex_written & V3DC_ELSEWHERE) != 0);
            _foundSpans |= seen == kAnywhere;
            _foundSpansYet = YES;
        }
    }
    return YES;
}

/// The same of a draw of patches, or of one whose vertices are not shared: the vertex program reads indices too, which are in none of its buffers' places.
/// `indices`: where, or NULL. One of patches that counts in a buffer may count a point more than once, as the GPU runs it for a point in every batch that has the point, but no more than once for each corner of
/// a triangle: how often a point of a patch is asked for is the GPU's to say, unlike the vertices that a program gives itself.
- (BOOL)keepsIndices:(const struct Span *)span apart:(const struct BroadcomV3D71Drawing *)drawing type:(MTLPrimitiveType)type pixels:(BOOL)pixels DIRECT
{
    const uint32_t before = _drawnSpans.count;
    if (pixels && span != NULL) {
        struct Span one = *span;
        const struct Spans indices = {.list = &one, .count = 1};
        if (spansMeet(&indices, &_storedSpans)) {
            [self readsStored];
            return NO;
        }
        if (!spanKnown(&_drawnSpans, one) && !addSpans(&_drawnSpans, &indices)) {
            _lost = YES;
            return NO;
        }
    }
    if ([self keepsApart:drawing type:type pixels:pixels]) {
        return YES;
    }
    _drawnSpans.count = MIN(_drawnSpans.count, before); // it is not drawn
    return NO;
}

- (BOOL)keepsPatch:(BroadcomV3D71PatchDraw *)patch apart:(const struct BroadcomV3D71Drawing *)drawing pixels:(BOOL)pixels DIRECT
{
    return [self keepsIndices:patch->indices != 0 ? &patch->indicesSpan : NULL apart:drawing type:BroadcomV3D71TypeOf(patch) pixels:pixels];
}

/// Room for what recordOf: writes
static uint32_t recordBytes(const struct v3dc_pipeline *programs)
{
    return 4 * (programs->bin.uniform_count + programs->vertex.uniform_count + programs->fragment.uniform_count + 3) + 32
        + 3 * 32 * (V3DC_SAMPLER_RECORDS + 32)
        + ((programs->vertex_textures.mixed | programs->fragment_textures.mixed) != 0 ? 3 * 32 * (V3DC_ALL_SAMPLER_RECORDS - V3DC_SAMPLER_RECORDS) : 0)
        + V3D71_GL_SHADER_STATE_RECORD_length + MAX(programs->attribute_count, 1u) * V3D71_GL_SHADER_STATE_ATTRIBUTE_RECORD_length + 16;
}

/// Where the uniforms of a draw's programs are, for sorting, for vertices and for fragments. 0: not there
struct Placed {
    uint32_t bin, vertex, fragment;
};

- (void)tooMuchData:(uint32_t)bytes DIRECT
{
    uint32_t colours = 0;
    for (uint32_t i = 0; i < _pass.targets; i++) {
        colours += _pass.colours[i].target != NULL && !_pass.colours[i].isData;
    }
    _lacking = [NSString stringWithFormat:@"its function has %u bytes of its own for each pixel of the tile, and the pass has room for %u: imageblockSampleLength is %lu, and %u of the GPU's "
                                          @"%d render targets are colours", bytes, _pass.dataBytes, (unsigned long)_descriptor.imageblockSampleLength, colours, kMostColours];
}

/// The uniforms of a draw's programs into the pass's memory. No `fragment`: something that they read is not there, and _lacking says what.
SHARED struct Placed placeUniforms(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self, const struct BroadcomV3D71Drawing *drawing, const float *scale)
{
    const struct v3dc_pipeline *programs = drawing->programs;
    if (self->_lacking != nil) {
        self->_lacking = nil;
    }
    self->_drawsOwn = NO;
    if (__builtin_expect(programs->tile_bytes > self->_pass.dataBytes, 0)) {
        [self tooMuchData:programs->tile_bytes];
        return (struct Placed){0};
    }
    BroadcomV3D71BeginPacking();
    struct LastWords *const last = self->_lastWords;
    const struct BroadcomV3D71Stream *const streams = drawing->streams;
    const uint32_t bin = uniformsAgain(self, &programs->bin, &streams[0], self->_vertexBuffers, drawing->spill, drawing->binCode, scale, &last[0])
        ?: [self uniformsOf:&programs->bin stream:&streams[0] buffers:self->_vertexBuffers textures:self->_vertexNamed named:&programs->vertex_textures
                      spill:drawing->spill code:drawing->binCode scale:scale last:&last[0]];
    const uint32_t vertex = bin == 0 ? 0
        : uniformsAgain(self, &programs->vertex, &streams[1], self->_vertexBuffers, drawing->spill, drawing->vertexCode, scale, &last[1])
        ?: [self uniformsOf:&programs->vertex stream:&streams[1] buffers:self->_vertexBuffers textures:self->_vertexNamed named:&programs->vertex_textures
                      spill:drawing->spill code:drawing->vertexCode scale:scale last:&last[1]];
    const uint32_t fragment = vertex == 0 ? 0
        : uniformsAgain(self, &programs->fragment, &streams[2], self->_fragmentBuffers, drawing->spill, drawing->fragmentCode, scale, &last[2])
        ?: [self uniformsOf:&programs->fragment stream:&streams[2] buffers:self->_fragmentBuffers textures:self->_fragmentNamed named:&programs->fragment_textures
                      spill:drawing->spill code:drawing->fragmentCode scale:scale last:&last[2]];
    return (struct Placed){bin, vertex, fragment};
}

/// The fields of the GPU's record of a draw that go by its programs alone, for placeShaderRecord. (Mesa's packers have to be told to stay in a draw's
/// function, as there are two that call them.)
SHARED void packRecord(struct KnownPrograms *p, const struct BroadcomV3D71Drawing *drawing, MTLPrimitiveType type, BOOL samples4, BOOL later)
{
    const struct v3dc_pipeline *programs = drawing->programs;
#define RECORD_FIELDS                                                                                                                    \
        .enable_clipping = true, .point_size_in_shaded_vertex_data = type == MTLPrimitiveTypePoint && programs->writes_point_size,       \
        .fragment_shader_does_z_writes = programs->writes_z, .turn_off_early_z_test = programs->disable_early_z,                         \
        .fragment_shader_uses_real_pixel_centre_w_in_addition_to_centroid_w2 = programs->uses_center_w,                                  \
        .any_shader_reads_hardware_written_primitive_id = programs->uses_primitive_id,                                                   \
        .insert_primitive_id_as_first_varying_to_fragment_shader = programs->uses_primitive_id,                                          \
        .do_scoreboard_wait_on_first_thread_switch = programs->locks_scoreboard_on_first_switch,                                         \
        .enable_sample_rate_shading = programs->each_sample && samples4,                                                                    \
        .disable_implicit_point_line_varyings = !programs->uses_implicit_point_line_varyings,                                            \
        .number_of_varyings_in_fragment_shader = programs->varyings, .coordinate_shader_code_address = drawing->binCode,                 \
        .vertex_shader_code_address = drawing->vertexCode, .fragment_shader_code_address = drawing->fragmentCode,                        \
        .coordinate_shader_input_vpm_segment_size = programs->bin_stage.vpm_input_size,                                                  \
        .vertex_shader_input_vpm_segment_size = programs->vertex_stage.vpm_input_size,                                                   \
        .coordinate_shader_output_vpm_segment_size = programs->bin_stage.vpm_output_size,                                                \
        .vertex_shader_output_vpm_segment_size = programs->vertex_stage.vpm_output_size,                                                 \
        .min_coord_shader_input_segments_required_in_play = programs->bin_stage.input_segments,                                          \
        .min_vertex_shader_input_segments_required_in_play = programs->vertex_stage.input_segments,                                      \
        .min_coord_shader_output_segments_required_in_play_in_addition_to_vcm_cache_size = programs->bin_stage.output_segments,          \
        .min_vertex_shader_output_segments_required_in_play_in_addition_to_vcm_cache_size = programs->vertex_stage.output_segments,      \
        .coordinate_shader_4_way_threadable = programs->bin.four_threads, .vertex_shader_4_way_threadable = programs->vertex.four_threads, \
        .fragment_shader_4_way_threadable = programs->fragment.four_threads,                                                             \
        .coordinate_shader_start_in_final_thread_section = programs->bin.single_segment,                                                 \
        .vertex_shader_start_in_final_thread_section = programs->vertex.single_segment,                                                  \
        .fragment_shader_start_in_final_thread_section = programs->fragment.single_segment,                                              \
        .vertex_id_read_by_coordinate_shader = programs->bin_stage.reads_vertex_id,                                                      \
        .base_instance_id_read_by_coordinate_shader = programs->bin_stage.reads_base_instance,                                           \
        .instance_id_read_by_coordinate_shader = programs->bin_stage.reads_instance_id,                                                  \
        .vertex_id_read_by_vertex_shader = programs->vertex_stage.reads_vertex_id,                                                       \
        .base_instance_id_read_by_vertex_shader = programs->vertex_stage.reads_base_instance,                                            \
        .instance_id_read_by_vertex_shader = programs->vertex_stage.reads_instance_id
    *p = (struct KnownPrograms){.points = type == MTLPrimitiveTypePoint, .bin = drawing->binCode, .vertex = drawing->vertexCode, .fragment = drawing->fragmentCode};
    struct List whole = {.bytes = p->record, .limit = sizeof(p->record)};
    // the GPU of a later Pi 5 (V3D 7.1.10) has the same record with its fields in other places
    if (later) {
        [[clang::always_inline]] put_record(&whole, GL_SHADER_STATE_RECORD_DRAW_INDEX, RECORD_FIELDS);
    } else {
        [[clang::always_inline]] put_record(&whole, GL_SHADER_STATE_RECORD, RECORD_FIELDS);
    }
    p->packed = BroadcomV3D71UnpackedWhat == NULL;
#undef RECORD_FIELDS
}

/// The shader record, which the attributes' records have to follow at once: as Mesa's v3d_emit_gl_shader_state()
SHARED void placeShaderRecord(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self, const struct BroadcomV3D71Drawing *drawing,
                              MTLPrimitiveType type, const struct Placed uniforms, struct List *d)
{
    const BOOL points = type == MTLPrimitiveTypePoint;
    struct KnownPrograms *p = &self->_knownPrograms[(drawing->binCode >> 4 ^ drawing->binCode >> 12) % kKnownPrograms];
    if (!p->packed || p->points != points || p->bin != drawing->binCode || p->vertex != drawing->vertexCode || p->fragment != drawing->fragmentCode) {
        packRecord(p, drawing, type, self->_pass.samples4, self->_device.info->patch >= 10);
    }
    uint8_t *const to = d->bytes + d->used;
    place(d, p->record, sizeof(p->record));
    if (!d->full) {
        memcpy(to + kFragmentUniformsAt, &uniforms.fragment, sizeof(uniforms.fragment));
        memcpy(to + kVertexUniformsAt, &uniforms.vertex, sizeof(uniforms.vertex));
        memcpy(to + kBinUniformsAt, &uniforms.bin, sizeof(uniforms.bin));
    }
}

/// How many numbers of attribute `i` one of the two vertex programs reads (`sorts`: the one for sorting). The GPU's faults GFXH-930 and
/// GFXH-1602: each has to read an attribute, and the first if it reads the vertex's or the instance's number. Either program may be the one that
/// reads less: what a function only stores, the one for sorting alone reads. The compiler counts the same (compiler/mesa.patch, 18).
SHARED uint32_t valuesRead(const struct v3dc_pipeline *programs, uint32_t i, BOOL sorts, BOOL *reads)
{
    const uint32_t values = sorts ? programs->attributes[i].bin_values : programs->attributes[i].values;
    const __typeof__(programs->bin_stage) *stage = sorts ? &programs->bin_stage : &programs->vertex_stage;
    if (values == 0 && !*reads && ((i == 0 && (stage->reads_vertex_id || stage->reads_instance_id || stage->reads_base_instance)) || i == programs->attribute_count - 1)) {
        *reads = YES;
        return 1;
    }
    *reads = *reads || values != 0;
    return values;
}

/// The last element of an attribute's array that is whole within its buffer. An index beyond comes from a program's mistake, or a translator's
/// (MoltenVK's for indices of 8 bits): on Apple's GPUs that costs a wrong picture, here it would be a bad address and a reset. The V3D gives
/// zeros for an index beyond this one, and reads this one (so a 7.1.10: the scene "beyond").
SHARED uint32_t lastElement(const struct Bound *bound, uint32_t offset, uint32_t stride, uint32_t type, uint32_t count)
{
    const uint32_t each = type == ATTRIBUTE_FLOAT || type == ATTRIBUTE_INT ? 4 : type == ATTRIBUTE_BYTE ? 1 : 2;
    const uint32_t bytes = type == ATTRIBUTE_INT2_10_10_10 ? 4 : each * count;
    if (stride == 0 || !bound->bound || bound->length == 0) {
        return 0xffffff;
    }
    return (uint64_t)offset + bytes > bound->length ? 0 : MIN((bound->length - offset - bytes) / stride, 0xffffffu);
}

SHARED void placeNoAttribute(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self, const struct v3dc_pipeline *programs, uint32_t record)
{
    if (programs->attribute_count == 0) {
        // no attribute: one that reads a number of the record itself, which nothing uses
        put_record(&self->_data, GL_SHADER_STATE_ATTRIBUTE_RECORD, .address = record, .vec_size = 1, .type = ATTRIBUTE_FLOAT,
            .number_of_values_read_by_coordinate_shader = 1, .number_of_values_read_by_vertex_shader = 1);
    }
}

/// The last record for another draw of the same `drawing`, if nothing was set since but buffers: with other addresses, and where the attributes' buffers end. 0: it is to be made anew
SHARED uint32_t recordAgain(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self, const struct BroadcomV3D71Drawing *drawing, BOOL points, const struct Placed uniforms)
{
    struct LastRecord *const last = &self->_lastRecord;
    const uint32_t changed = last->changed & last->buffers;
    if (last->drawing != drawing || last->bytes == 0 || last->points != points || (changed != 0 && !last->plain)) {
        return 0;
    }
    const struct v3dc_pipeline *programs = drawing->programs;
    uint32_t *const words = last->record[last->which];
    uint32_t others = 0;
#define TAKE(k, word) ({ const uint32_t word_ = (word); others |= words[k] ^ word_; words[k] = word_; })
    TAKE(kFragmentUniformsAt / 4, uniforms.fragment);
    TAKE(kVertexUniformsAt / 4, uniforms.vertex);
    TAKE(kBinUniformsAt / 4, uniforms.bin);
    for (uint32_t i = 0; changed != 0 && i < programs->attribute_count; i++) {
        const __typeof__(drawing->attributes[0]) *from = &drawing->attributes[programs->attributes[i].location];
        const struct Bound *bound = &self->_vertexBuffers[from->buffer];
        if ((changed >> from->buffer & 1) == 0) {
            continue;
        }
        if (!bound->bound) {
            last->bytes = 0; // some of `words` are this draw's already
            return 0;
        }
        // (as the packer puts them: address, what it is, distance, last element)
        const uint32_t at = (V3D71_GL_SHADER_STATE_RECORD_length + i * V3D71_GL_SHADER_STATE_ATTRIBUTE_RECORD_length) / 4;
        TAKE(at, bound->address + from->offset);
        TAKE(at + 3, lastElement(bound, from->offset, words[at + 2], from->type, from->count));
    }
#undef TAKE
    last->changed = 0;
    if (others != 0) {
        last->address = here(&self->_data, 32);
        placeWords(&self->_data, words, last->bytes / 4);
        placeNoAttribute(self, programs, last->address);
        if (BroadcomV3D71UnpackedWhat != NULL) {
            last->bytes = 0;
            return 0;
        }
    }
    return last->address;
}

/// The uniforms of a draw's programs, the shader record and the attributes' records, into the pass's memory. The GPU's address of the
/// record. 0: something that the programs read is not there, and _lacking says what.
- (uint32_t)recordOf:(const struct BroadcomV3D71Drawing *)drawing type:(MTLPrimitiveType)type scale:(const float *)scale DIRECT
{
    const struct v3dc_pipeline *programs = drawing->programs;
    const struct Placed uniforms = placeUniforms(self, drawing, scale);
    if (uniforms.fragment == 0) {
        return 0;
    }
    const BOOL points = type == MTLPrimitiveTypePoint;
    const uint32_t again = recordAgain(self, drawing, points, uniforms);
    if (again != 0) {
        return again;
    }
    for (uint32_t i = 0; i < programs->attribute_count; i++) {
        const uint8_t location = programs->attributes[i].location;
        if (!_vertexBuffers[drawing->attributes[location].buffer].bound && [self zeros] == 0) {
            _lacking = [NSString stringWithFormat:@"the vertex buffer of attribute %u is not set, and there is no memory for zeros", location];
            return 0;
        }
    }
    uint32_t *const words = _lastRecord.record[_lastRecord.which ^ 1];
    struct List all = {.bytes = (uint8_t *)words, .limit = sizeof(_lastRecord.record[0])}, *d = &all;
    placeShaderRecord(self, drawing, type, uniforms, d);
    BOOL binReads = NO, drawReads = NO, plain = YES;
    uint32_t buffers = 0;
    for (uint32_t i = 0; i < programs->attribute_count; i++) {
        const struct v3dc_attribute attribute = programs->attributes[i];
        const __typeof__(drawing->attributes[0]) *from = &drawing->attributes[attribute.location];
        const BOOL set = _vertexBuffers[from->buffer].bound; // or the first zeros for every vertex
        const uint32_t layout = set ? drawing->layouts[from->buffer].stride : 0;
        buffers |= 1u << from->buffer;
        plain &= set && layout != (uint32_t)MTLBufferLayoutStrideDynamic;
        const uint32_t stride = layout == (uint32_t)MTLBufferLayoutStrideDynamic ? _vertexStrides[from->buffer] : layout;
        put_record(d, GL_SHADER_STATE_ATTRIBUTE_RECORD, .address = set ? _vertexBuffers[from->buffer].address + from->offset : [self zeros], .vec_size = from->count & 3,
            .type = from->type, .signed_int_type = from->isSigned, .normalized_int_type = from->normalized, .read_as_int_uint = from->integer,
            .number_of_values_read_by_coordinate_shader = valuesRead(programs, i, YES, &binReads),
            .number_of_values_read_by_vertex_shader = valuesRead(programs, i, NO, &drawReads),
            .instance_divisor = drawing->layouts[from->buffer].divisor, .stride = stride,
            .maximum_index = lastElement(&_vertexBuffers[from->buffer], from->offset, stride, from->type, from->count));
    }
    _lastRecord.drawing = drawing;
    _lastRecord.points = points;
    _lastRecord.plain = plain;
    _lastRecord.buffers = buffers;
    _lastRecord.changed = 0;
    if (all.used == _lastRecord.bytes && BroadcomV3D71UnpackedWhat == NULL && sameWords(_lastRecord.record[_lastRecord.which], words, all.used / 4)) {
        return _lastRecord.address;
    }
    const uint32_t record = here(&_data, 32);
    placeWords(&_data, words, all.used / 4);
    placeNoAttribute(self, programs, record);
    if (BroadcomV3D71UnpackedWhat != NULL || all.full) {
        _lastRecord.bytes = 0;
        _lacking = _lacking ?: BroadcomV3D71Unpacked();
        return 0;
    }
    _lastRecord.address = record;
    _lastRecord.bytes = all.used;
    _lastRecord.which ^= 1;
    return record;
}

/// The same for a draw of patches, whose two attributes have no addresses yet: `where` gets where these are to be written. Their distances are fixed.
- (uint32_t)recordOfPatches:(const struct BroadcomV3D71Drawing *)drawing scale:(const float *)scale place:(struct PatchPlace *)where DIRECT
{
    const struct v3dc_pipeline *programs = drawing->programs;
    const struct Placed uniforms = placeUniforms(self, drawing, scale);
    if (uniforms.fragment == 0) {
        return 0;
    }
    const uint32_t record = here(&_data, 32);
    placeShaderRecord(self, drawing, BroadcomV3D71TypeOf(_patch), uniforms, &_data);
    BOOL binReads = NO, drawReads = NO;
    where->position = where->record = NULL;
    for (uint32_t i = 0; i < programs->attribute_count; i++) {
        const struct v3dc_attribute attribute = programs->attributes[i];
        const BOOL position = attribute.location == V3DC_PATCH_POSITION;
        *(position ? &where->position : &where->record) = _data.bytes + _data.used;
        const __typeof__(drawing->attributes[0]) *from = &drawing->attributes[attribute.location];
        put_record(&_data, GL_SHADER_STATE_ATTRIBUTE_RECORD, .vec_size = from->count & 3, .type = from->type, .signed_int_type = from->isSigned,
            .normalized_int_type = from->normalized, .read_as_int_uint = from->integer,
            .number_of_values_read_by_coordinate_shader = valuesRead(programs, i, YES, &binReads),
            .number_of_values_read_by_vertex_shader = valuesRead(programs, i, NO, &drawReads),
            .instance_divisor = position ? 0 : 1, .stride = position ? V3DC_PATCH_POSITION_BYTES : V3DC_PATCH_RECORD_BYTES,
            .maximum_index = kBroadcomV3D71MostRecords);
    }
    placeNoAttribute(self, programs, record);
    _lacking = _lacking ?: BroadcomV3D71Unpacked();
    return BroadcomV3D71UnpackedWhat == NULL ? record : 0;
}

/// Says why there is no record for a draw: without programs, or by what recordOf: found
- (void)leftOutWithout:(const struct BroadcomV3D71Drawing *)drawing DIRECT
{
    const struct v3dc_pipeline *programs = drawing != NULL ? drawing->programs : NULL;
    if (programs == NULL && drawing != NULL && drawing->noMemory) {
        // not for good, and the next draw asks for memory again: the rest is drawn, and the program is told that something is missing
        [_buffer ?: _ranIn misses:[NSString stringWithFormat:@"a draw is left out: there was no memory for the programs of %@ and %@",
                                                             _pipeline.descriptor.vertexFunction.name, _pipeline.descriptor.fragmentFunction.name]];
        return;
    }
    [self leftOut:programs == NULL ? [NSString stringWithFormat:@"its pipeline of %@ and %@ has no programs", _pipeline.descriptor.vertexFunction.name ?: @"nothing",
                                                                _pipeline.descriptor.fragmentFunction.name ?: @"nothing"]
                                   : [NSString stringWithFormat:@"of %@: %@", namesOf(programs), _lacking ?: @"no room for what its programs read"]];
}

/// Whether something of a draw had no room in the binner's commands since `from`: they are taken back then, the draw is left out, and the
/// next one tells its whole state again
- (BOOL)tookBack:(struct List *)l to:(uint32_t)from DIRECT
{
    // (with more windows than are noted the job does not go by them: _clipCount stays)
    while (_clipCount != 0 && _clipCount <= kMostReaches && _clips[_clipCount - 1].at >= l->bytes + from && _clips[_clipCount - 1].at < l->bytes + l->used) {
        _clipCount--; // something else will be where it was told
    }
    l->used = from;
    _stateChanged = kToldEverything;
    [self leftOut:BroadcomV3D71Unpacked()];
    return YES;
}
SHARED BOOL takesBack(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self, struct List *l, uint32_t from)
{
    return __builtin_expect(BroadcomV3D71UnpackedWhat != NULL, 0) && [self tookBack:l to:from];
}

/// The binner's commands that name a draw's programs, by their record: kNamesBytes
static void putNames(struct List *l, const struct v3dc_pipeline *programs, uint32_t record)
{
    put_command(l, VCM_CACHE_SIZE, .number_of_16_vertex_batches_for_binning = programs->bin_stage.cache_batches,
        .number_of_16_vertex_batches_for_rendering = programs->vertex_stage.cache_batches);
    put_command(l, GL_SHADER_STATE, .address = record, .number_of_attribute_arrays = MAX(programs->attribute_count, 1u));
}

/// And its indices, if the list has not named them already
SHARED void putIndices(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self, struct List *l, uint32_t address, uint32_t bytes)
{
    if (address != self->_toldIndices || bytes != self->_toldIndexBytes) {
        self->_toldIndices = address;
        self->_toldIndexBytes = bytes;
        put_command(l, INDEX_BUFFER_SETUP, .address = address, .size = bytes);
    }
}

/// One draw: the programs' uniforms and the shader record into the pass's memory, then the binner's commands. `indices` is nil for vertices taken in their
/// order from `first` on. `indirect`: the counts are in that buffer when the GPU draws, as Metal's indirect arguments have them, which are GL's
/// (MTLDrawPrimitivesIndirectArguments, MTLDrawIndexedPrimitivesIndirectArguments), as Mesa's v3d draws them
///
/// The GPU has one viewport and one scissor. A draw whose vertex function chooses among several is made once for each, and each time the
/// programs throw away what is not for it. So the primitives of one draw come viewport by viewport, not in their own order. That shows
/// only where two viewports lie one over the other, and there drawInOrder: makes the draw.
SHARED void draws(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self, MTLPrimitiveType type, NSUInteger first, NSUInteger count, NSUInteger instances,
                  __unsafe_unretained id<MTLBuffer> indices, MTLIndexType indexType, NSUInteger indexOffset, NSInteger baseVertex, NSUInteger baseInstance,
                  __unsafe_unretained id<MTLBuffer> indirect, NSUInteger indirectOffset)
{
    if (self->_rarely) {
        [self drawRarely:type first:first count:count instances:instances indices:indices indexType:indexType indexOffset:indexOffset baseVertex:baseVertex
            baseInstance:baseInstance indirect:indirect indirectOffset:indirectOffset];
    } else {
        [self drawInViewport:type first:first count:count instances:instances indices:indices indexType:indexType indexOffset:indexOffset
                  baseVertex:baseVertex baseInstance:baseInstance indirect:indirect indirectOffset:indirectOffset];
    }
}

- (void)draw:(MTLPrimitiveType)type first:(NSUInteger)first count:(NSUInteger)count instances:(NSUInteger)instances
     indices:(id<MTLBuffer>)indices indexType:(MTLIndexType)indexType indexOffset:(NSUInteger)indexOffset baseVertex:(NSInteger)baseVertex
baseInstance:(NSUInteger)baseInstance DIRECT
{
    draws(self, type, first, count, instances, indices, indexType, indexOffset, baseVertex, baseInstance, nil, 0);
}

/// How many vertices make a point, a line or a triangle
static NSUInteger verticesOf(MTLPrimitiveType type)
{
    return type == MTLPrimitiveTypePoint ? 1 : type == MTLPrimitiveTypeLine || type == MTLPrimitiveTypeLineStrip || type == (MTLPrimitiveType)kLineLoop ? 2 : 3;
}

/// The lines, triangles or points that so many vertices make
static NSUInteger primitivesOf(MTLPrimitiveType type, NSUInteger count)
{
    const NSUInteger each = verticesOf(type);
    return !joins(type) ? count / each : count < each ? 0 : type == (MTLPrimitiveType)kLineLoop ? count : count - each + 1;
}

/// A draw behind a barrier, or for each of several views and viewports. (Apart from the others, which then keep nothing for it.)
- (void)drawRarely:(MTLPrimitiveType)type first:(NSUInteger)first count:(NSUInteger)count instances:(NSUInteger)instances
           indices:(id<MTLBuffer>)indices indexType:(MTLIndexType)indexType indexOffset:(NSUInteger)indexOffset baseVertex:(NSInteger)baseVertex
      baseInstance:(NSUInteger)baseInstance indirect:(id<MTLBuffer>)indirect indirectOffset:(NSUInteger)indirectOffset DIRECT
{
    if (_viewCount > 1 && _pipeline != nil && _viewCount > _pipeline.mostViews) {
        [self leftOut:@"it is for more views than its pipeline (maxVertexAmplificationCount)"];
        return;
    }
    __unsafe_unretained BroadcomV3D71RenderPipelineState *const usual = _pipeline;
    BOOL unshares = NO;
    if (_pipelineFetches) {
        const uint8_t each = usual.corners != 0 ? (uint8_t)verticesOf(type) : 0;
        // (of a point there is one corner in any case; and what is drawn primitive by primitive counts none from the draw's first vertex)
        unshares = each > 1 && (indices != nil || joins(type) || _viewportCount > 1 || _pipelineStencils);
        [self takeStartingAnywhere:unshares ? each | V3DC_UNSHARED : each];
    }
    if (count != 0 && instances != 0) {
        [self goBehind:type indices:indices indirect:indirect patch:nil];
    }
    BroadcomV3D71UnsharedDraw *unshared = nil; // while it is drawn
    if (unshares && !_ended && !_lost && !_pipelineWithoutPixels) {
        unshared = [self unshares:type first:first count:count instances:instances indices:indices indexType:indexType indexOffset:indexOffset baseVertex:baseVertex
                     baseInstance:baseInstance indirect:indirect indirectOffset:indirectOffset];
        const NSUInteger each = verticesOf(type);
        if (unshared == nil || primitivesOf(type, count) * instances == 0) {
            if (indirect == nil || unshared == nil) {
                [self takeBack:usual];
                return;
            }
        }
        // from here on it is a list without indices
        count = unshared->late ? each : primitivesOf(type, count) * each;
        instances = unshared->late ? 1 : instances;
        baseInstance = unshared->late ? 0 : baseInstance;
        type = each == 3 ? MTLPrimitiveTypeTriangle : MTLPrimitiveTypeLine;
        first = 0;
        indices = nil;
        indirect = nil;
        baseVertex = 0;
        _unshared = unshared;
        _apartOf = NULL;
    }
    const uint32_t ports = _viewportCount;
    if (ports > 1 && [self portsNow] == kPortsAlike) {
        _viewportCount = 1; // whichever a function chooses, it is this one
    }
    const NSUInteger primitives = primitivesOf(type, count) * instances;
    const struct BroadcomV3D71Drawing *mingled = _viewportCount > 1 && (indirect != nil || primitives > 1 || (unshared != nil && unshared->late)) ? [self mingles:type] : NULL;
    // (view after view: an Apple M4 draws all of a draw for the first before any of it for the second)
    BOOL others = YES;
    for (_view = 0; _view < _viewCount && others; _view++) {
        if (mingled != NULL) {
            others = [self drawInOrder:mingled type:type first:first count:count instances:instances indices:indices indexType:indexType indexOffset:indexOffset
                            baseVertex:baseVertex baseInstance:baseInstance indirect:indirect indirectOffset:indirectOffset];
        } else {
            [self drawForAll:type first:first count:count instances:instances indices:indices indexType:indexType indexOffset:indexOffset baseVertex:baseVertex
                baseInstance:baseInstance indirect:indirect indirectOffset:indirectOffset];
        }
    }
    _view = 0;
    if (_viewportCount != ports) {
        _viewportCount = ports;
        [self looksForRare];
    }
    if (_isPart) {
        [self readsInFragments];
    }
    if (unshared != nil && unshared->late) {
        _unsharedDraws = _unsharedDraws ?: [NSMutableArray new];
        [_unsharedDraws addObject:unshared];
    }
    _unshared = nil;
    [self takeBack:usual];
}

/// What a draw needs beside its pipeline whose vertices could be shared, and are not to be: BroadcomV3D71UnsharedDraw. Nil: it is left out.
- (BroadcomV3D71UnsharedDraw *)unshares:(MTLPrimitiveType)type first:(NSUInteger)first count:(NSUInteger)count instances:(NSUInteger)instances
                                indices:(id<MTLBuffer>)indices indexType:(MTLIndexType)indexType indexOffset:(NSUInteger)indexOffset
                             baseVertex:(NSInteger)baseVertex baseInstance:(NSUInteger)baseInstance indirect:(id<MTLBuffer>)indirect
                         indirectOffset:(NSUInteger)indirectOffset DIRECT
{
    const BOOL strip = type == MTLPrimitiveTypeTriangleStrip || type == MTLPrimitiveTypeLineStrip;
    const NSUInteger indexBytes = indices == nil ? 0 : indexType == MTLIndexTypeUInt16 ? 2 : 4;
    NSString *why = nil;
    if (type > MTLPrimitiveTypeTriangleStrip || (indices != nil && ![(id)indices isKindOfClass:[BroadcomV3D71Buffer class]])) {
        why = @"of a kind of primitive or with an index buffer that is not written";
    } else if (_lastProvokes && type == MTLPrimitiveTypeTriangleStrip) {
        why = @"a strip whose last vertices are the provoking ones, with a fragment function that asks where in its triangle it is";
    } else if (indices != nil && indirect == nil && (indexOffset > indices.length || count > (indices.length - indexOffset) / indexBytes)) {
        why = @"its indices go on beyond the end of their buffer";
    } else if (count > UINT32_MAX / 3 || instances > UINT32_MAX) {
        why = @"it has more vertices or instances than the GPU counts";
    }
    if (why != nil) {
        [self leftOut:why];
        return nil;
    }
    BroadcomV3D71UnsharedDraw *draw = [BroadcomV3D71UnsharedDraw new];
    draw->late = indirect != nil || (strip && indices != nil);
    // (such a strip becomes a list of indices of 4 bytes)
    draw->how = (uint32_t)(strip && indices != nil ? 4 * V3DC_UNSHARED_BYTES : indexBytes * V3DC_UNSHARED_BYTES + (strip ? V3DC_UNSHARED_STRIP : 0));
    draw->baseVertex = (uint32_t)(indices != nil ? baseVertex : (NSInteger)first);
    draw->baseFrom = draw->indirect = (BroadcomV3D71Buffer *)indirect;
    draw->baseAt = indirectOffset + (indices != nil ? offsetof(MTLDrawIndexedPrimitivesIndirectArguments, baseVertex) : offsetof(MTLDrawPrimitivesIndirectArguments, vertexStart));
    draw->indexBuffer = (BroadcomV3D71Buffer *)indices;
    draw->indexOffset = indexOffset;
    draw->indirectOffset = indirectOffset;
    draw->type = type;
    draw->indexType = indexType;
    draw->count = (uint32_t)count;
    draw->instances = (uint32_t)instances;
    draw->baseInstance = (uint32_t)baseInstance;
    if (indices != nil) {
        keep(self, indices);
    }
    if (indirect != nil) {
        keep(self, indirect);
    }
    if (indices != nil && !strip) { // also of an indirect draw, which gets the address when the job runs
        const uintptr_t at = (uintptr_t)draw->indexBuffer.bytes + (uintptr_t)draw->indexBuffer.programsAway;
        draw->indicesSpan = (struct Span){at + indexOffset, at + (indices.length - 1)};
    }
    draw->indices = indices != nil && !draw->late ? (uint32_t)(indices.gpuAddress + indexOffset) : [self zeros];
    if (draw->late) {
        const MTLDrawPrimitivesIndirectArguments none = {0};
        if (![self roomForData:sizeof(none) + 16]) {
            return nil;
        }
        draw->addresses = [NSMutableData new];
        draw->argumentsAddress = here(&_data, 16);
        draw->arguments = (MTLDrawPrimitivesIndirectArguments *)(void *)(_data.bytes + _data.used);
        place(&_data, &none, sizeof(none));
    }
    return draw->indices != 0 && !_data.full ? draw : nil;
}

/// A draw for each viewport
- (void)drawForAll:(MTLPrimitiveType)type first:(NSUInteger)first count:(NSUInteger)count instances:(NSUInteger)instances
           indices:(id<MTLBuffer>)indices indexType:(MTLIndexType)indexType indexOffset:(NSUInteger)indexOffset baseVertex:(NSInteger)baseVertex
      baseInstance:(NSUInteger)baseInstance indirect:(id<MTLBuffer>)indirect indirectOffset:(NSUInteger)indirectOffset DIRECT
{
    BOOL others = YES;
    for (uint32_t i = 0; i < _viewportCount && others; i++) {
        if (i != _viewportIndex) {
            [self turnToViewport:i];
        }
        others = [self drawInViewport:type first:first count:count instances:instances indices:indices indexType:indexType indexOffset:indexOffset
                           baseVertex:baseVertex baseInstance:baseInstance indirect:indirect indirectOffset:indirectOffset];
    }
    if (_viewportIndex != 0) {
        [self turnToViewport:0];
    }
}

/// Whether a draw leaves the same picture in whatever order its primitives come: of each pixel the nearest is kept, or the farthest, and what is written
/// does not go by what is there. (Two of the very same depth are left: which of them is kept goes by the order still.)
- (BOOL)keepsNoOrder:(const struct BroadcomV3D71Drawing *)drawing DIRECT
{
    const struct BroadcomV3D71DepthStencil *tests = _depthStencil.tests;
    const struct v3dc_pipeline *programs = drawing->programs;
    if ((programs->fragment_written | programs->fragment_images) != 0 || programs->reads_targets || _visibilityAddress != 0
        || (_stencilAttached && tests != NULL && tests->stencils) || programs->tile_bytes != 0 || programs->threadgroup_buffers != 0) {
        return NO;
    }
    const uint8_t f = tests != NULL ? tests->depthFunction : V3D_COMPARE_FUNC_ALWAYS;
    const BOOL writes = _depthAttached && tests != NULL && tests->depthWrites;
    const BOOL sorts = writes && (f == V3D_COMPARE_FUNC_LESS || f == V3D_COMPARE_FUNC_LEQUAL || f == V3D_COMPARE_FUNC_GREATER || f == V3D_COMPARE_FUNC_GEQUAL);
    for (uint32_t i = 0; i < _pass.targets && programs->render_targets != 0; i++) {
        if (_pass.colours[i].target != NULL && drawing->targets[i].unwritten != 0xf && (!sorts || drawing->targets[i].blends)) {
            return NO;
        }
    }
    return sorts || !writes;
}

/// Whether primitives of one draw may come to one pixel by several viewports, so that their order shows: the programs that it has, or NULL
- (const struct BroadcomV3D71Drawing *)mingles:(MTLPrimitiveType)type DIRECT
{
    if ([self portsNow] != kPortsCrossing || _ended || _lost || _pipeline == nil || _pipeline.withoutPixels) { // (_pipelineWithoutPixels is of draws of vertices)
        return NULL;
    }
    const struct BroadcomV3D71Drawing *drawing = [self programsAhead:type];
    return drawing != NULL && drawing->programs != NULL && drawing->programs->chooses_viewport && ![self keepsNoOrder:drawing] ? drawing : NULL;
}

/// Whether one of a pipeline's vertex programs has this word of the draw's among its uniforms
static BOOL asksFor(const struct v3dc_pipeline *programs, uint32_t word)
{
    const struct v3dc_program *const both[2] = {&programs->bin, &programs->vertex};
    for (int k = 0; k < 2; k++) {
        for (uint32_t i = 0; i < both[k]->uniform_count; i++) {
            if (both[k]->uniforms[i].kind == V3DC_PARAMETER && both[k]->uniforms[i].value == word) {
                return YES;
            }
        }
    }
    return NO;
}

/// A draw whose primitives may come to one pixel by several viewports (mingles:). Each of them is drawn by itself, for all of these, so that they
/// come in their own order: an Apple GPU has it so. What cannot be cut into its primitives is left out, and so is what would be too many
/// draws; but one that chooses a layer too is drawn viewport by viewport, as it is usual then that each layer has its own. NO: it was left out.
- (BOOL)drawInOrder:(const struct BroadcomV3D71Drawing *)drawing type:(MTLPrimitiveType)type first:(NSUInteger)first count:(NSUInteger)count
          instances:(NSUInteger)instances indices:(id<MTLBuffer>)indices indexType:(MTLIndexType)indexType indexOffset:(NSUInteger)indexOffset
         baseVertex:(NSInteger)baseVertex baseInstance:(NSUInteger)baseInstance indirect:(id<MTLBuffer>)indirect
     indirectOffset:(NSUInteger)indirectOffset DIRECT
{
    const struct v3dc_pipeline *programs = drawing->programs;
    const BOOL strip = type == MTLPrimitiveTypeTriangleStrip || type == MTLPrimitiveTypeLineStrip;
    const NSUInteger each = verticesOf(type), primitives = primitivesOf(type, count), most = kMostCut / (_viewCount * _viewportCount);
    BOOL steps = NO; // by more than one instance: which element an instance has then goes by the draw's first
    for (uint32_t i = 0; i < programs->attribute_count; i++) {
        steps |= drawing->layouts[drawing->attributes[programs->attributes[i].location].buffer].divisor > 1;
    }
    for (uint32_t bits = _pipeline.attributeBuffers; bits != 0; bits &= bits - 1) { // and those that the program fetches
        steps |= drawing->layouts[__builtin_ctz(bits)].divisor > 1;
    }
    NSString *why = nil;
    if (indirect != nil || (_unshared != nil && _unshared->late)) {
        why = indirect != nil || _unshared->indirect != nil ? @"it is an indirect draw" : @"it is a strip by indices";
    } else if (primitives > most || instances > most || primitives * instances > most) {
        why = [NSString stringWithFormat:@"it has %lu primitives in %lu instances, and %lu are drawn one by one at most", (unsigned long)primitives,
                                         (unsigned long)instances, (unsigned long)most];
    } else if (type > MTLPrimitiveTypeTriangleStrip) {
        why = @"it is a fan of triangles or a loop of lines";
    } else if (primitives > 1 && indices != nil && strip) {
        why = @"it is a strip by indices";
    } else if (primitives > 1 && programs->uses_primitive_id) {
        why = @"its function asks for the number of a primitive";
    } else if (primitives > 1 && indices == nil && _unshared == nil && asksFor(programs, V3DC_BASE_VERTEX_WORD)) {
        why = @"its function asks for the first vertex";
    } else if (instances > 1 && (steps || programs->asks_base_instance)) {
        why = @"its function asks for the first instance, or an attribute steps by several";
    }
    if (why != nil && programs->writes_layer && _pass.layers > 1) {
        [_device say:[NSString stringWithFormat:@"the primitives of %@ are drawn viewport by viewport and not in their own order, as %@: right if those of one layer "
                                                 "go to one viewport",
                                                namesOf(programs), why]];
        [self drawForAll:type first:first count:count instances:instances indices:indices indexType:indexType indexOffset:indexOffset baseVertex:baseVertex
            baseInstance:baseInstance indirect:indirect indirectOffset:indirectOffset];
        return YES;
    }
    if (why != nil) {
        [self leftOut:[NSString stringWithFormat:@"of %@: its primitives go to viewports that lie one over the other, and to keep their order they are drawn one by one, "
                                                  "but %@", namesOf(programs), why]];
        return NO;
    }
    const MTLWinding winding = _winding;
    const NSUInteger indexBytes = indexType == MTLIndexTypeUInt16 ? 2 : 4;
    const MTLPrimitiveType alone = type == MTLPrimitiveTypeTriangleStrip ? MTLPrimitiveTypeTriangle : type == MTLPrimitiveTypeLineStrip ? MTLPrimitiveTypeLine : type;
    for (NSUInteger instance = 0; instance < instances; instance++) {
        for (NSUInteger p = 0; p < primitives; p++) {
            const NSUInteger from = strip ? p : p * each;
            if (type == MTLPrimitiveTypeTriangleStrip) {
                // every second triangle of a strip has its vertices the other way round
                _winding = p % 2 == 0 ? winding : winding == MTLWindingClockwise ? MTLWindingCounterClockwise : MTLWindingClockwise;
                _stateChanged = kToldEverything;
            }
            [self drawForAll:alone first:indices != nil ? first : first + from count:each instances:1 indices:indices indexType:indexType
                 indexOffset:indexOffset + (indices != nil ? from * indexBytes : 0) baseVertex:baseVertex baseInstance:baseInstance + instance indirect:nil
              indirectOffset:0];
        }
    }
    _winding = winding;
    _stateChanged = kToldEverything;
    return YES;
}

/// Whether an operation of the stencil test takes the function's value
static BOOL takesValue(const struct BroadcomV3D71Stencil *s)
{
    return s->fails == V3D_STENCIL_OP_REPLACE || s->depthFails == V3D_STENCIL_OP_REPLACE || s->passes == V3D_STENCIL_OP_REPLACE;
}

static BOOL comparesNothing(const struct BroadcomV3D71Stencil *s)
{
    return s->function == V3D_COMPARE_FUNC_ALWAYS || s->function == V3D_COMPARE_FUNC_NEVER;
}

/// Whether the function's stencil value makes a difference to what is set for a draw. In a pass without a stencil attachment nobody sees it but a test in that pass, and hardly any
/// program has one: there such a draw is one draw, which leaves the references in the value's place, and the test, if one comes, is told of in the log.
- (BOOL)takesStencils DIRECT
{
    const struct BroadcomV3D71DepthStencil *tests = _depthStencil.tests;
    if (_stencilOwn && tests != NULL && comparesNothing(&tests->front) && comparesNothing(&tests->back)) {
        _stencilOld |= tests->stencils;
        return NO;
    }
    return _stencilAttached && tests != NULL && tests->stencils
        && (!comparesNothing(&tests->front) || !comparesNothing(&tests->back) || (takesValue(&tests->front) && tests->front.writeMask != 0)
            || (takesValue(&tests->back) && tests->back.writeMask != 0));
}

/// A face's stencil test for a part of a draw: `bits` of what the operations that take the function's value write. `zeros`: they write none
/// now, and not nothing. All others of its operations are the rest's.
static struct BroadcomV3D71Stencil partOf(const struct BroadcomV3D71Stencil *whole, enum DrawnPart part, BOOL zeros, uint8_t bits)
{
    struct BroadcomV3D71Stencil s = *whole;
    uint8_t *const operations[3] = {&s.fails, &s.depthFails, &s.passes};
    for (int i = 0; i < 3; i++) {
        if (*operations[i] == V3D_STENCIL_OP_REPLACE) {
            *operations[i] = part == kBit ? V3D_STENCIL_OP_REPLACE : zeros ? V3D_STENCIL_OP_ZERO : V3D_STENCIL_OP_KEEP;
        } else if (part != kRest) {
            *operations[i] = V3D_STENCIL_OP_KEEP;
        }
    }
    s.writeMask &= bits;
    return s;
}

/// A draw whose function has a stencil value for each pixel. No way is known to hand the GPU one: Mesa has a name for a write of that kind to
/// the tile, but makes it nowhere, and its drivers for this GPU do not offer it. So the draw is made again for each bit that is written: first
/// the bits become 0 where the function gives a value at all, then each of them 1 where the value has it (v3dc_options.stencil_alone), and last comes the
/// function itself with its colours, its depth, what it writes into memory and the count of its samples. The depth is written by none
/// before, so all of them are tested alike. Where that is so anyway, and no program sees the colours, the function comes first and makes
/// the zeros too.
///
/// Where primitives of one draw lie one over the other, the last must win whole, and not bit by bit: each primitive is drawn by itself.
///
/// What a draw needs beyond that is refused: a test that compares the function's value with the stencil that is there, and what cannot be
/// cut into its primitives. NO: it is not to be made for the other viewports.
- (BOOL)drawStencils:(MTLPrimitiveType)type first:(NSUInteger)first count:(NSUInteger)count instances:(NSUInteger)instances
             indices:(id<MTLBuffer>)indices indexType:(MTLIndexType)indexType indexOffset:(NSUInteger)indexOffset baseVertex:(NSInteger)baseVertex
        baseInstance:(NSUInteger)baseInstance indirect:(id<MTLBuffer>)indirect indirectOffset:(NSUInteger)indirectOffset DIRECT
{
    const struct BroadcomV3D71Drawing *drawing = [self programsFor:nil type:type];
    const struct v3dc_pipeline *programs = drawing != NULL ? drawing->programs : NULL;
    if (programs == NULL) {
        [self leftOutWithout:drawing];
        return NO;
    }
    const struct BroadcomV3D71DepthStencil tests = *_depthStencil.tests;
    const BOOL strip = type == MTLPrimitiveTypeTriangleStrip || type == MTLPrimitiveTypeLineStrip;
    const NSUInteger each = verticesOf(type), primitives = MAX(primitivesOf(type, count), (NSUInteger)1);
    NSString *why = nil;
    if (!comparesNothing(&tests.front) || !comparesNothing(&tests.back)) {
        why = @"the stencil value that the function gives is compared with the stencil, which the GPU does with a value for the whole draw";
    } else if (indirect != nil || (_unshared != nil && _unshared->late)) {
        why = @"a stencil value from the function in an indirect draw, or in a strip by indices";
    } else if (instances != 1) {
        why = @"a stencil value from the function in a draw of several instances";
    } else if (type > MTLPrimitiveTypeTriangleStrip) {
        why = @"a stencil value from the function in a fan of triangles or a loop of lines";
    } else if (primitives > kMostApart) {
        why = [NSString stringWithFormat:@"a stencil value from the function in a draw of %lu primitives, and %d are drawn one by one at most",
                                         (unsigned long)primitives, kMostApart];
    } else if (primitives > 1 && indices != nil && strip) {
        why = @"a stencil value from the function in a strip by indices";
    } else if (primitives > 1 && programs->uses_primitive_id) {
        why = @"a stencil value from the function in a draw of several primitives, whose number it asks for";
    } else if (programs->vertex_counts || countsFound(self, programs)) {
        why = @"a stencil value from the function in a draw whose vertex function counts in a buffer";
    }
    if (why != nil) {
        [self leftOut:[NSString stringWithFormat:@"of %@: %@", namesOf(programs), why]];
        return NO;
    }
    const BOOL viewports = programs->writes_viewport;
    const BOOL together = !programs->reads_targets && programs->tile_bytes == 0
        && (!_depthAttached || !tests.depthWrites
            || (tests.depthFunction == V3D_COMPARE_FUNC_ALWAYS && _depthLeast <= 0.0f && _depthGreatest >= 1.0f));
    const uint8_t written = (takesValue(&tests.front) ? tests.front.writeMask : 0) | (takesValue(&tests.back) ? tests.back.writeMask : 0);
    // the other programs before anything is drawn: without them nothing is
    _part = kBit;
    drawing = [self programsFor:nil type:type];
    if (drawing == NULL || drawing->programs == NULL) {
        [self leftOutWithout:drawing];
        _part = kWhole;
        return NO;
    }
    _partTests = tests;
    const MTLWinding winding = _winding;
    const NSUInteger indexBytes = indexType == MTLIndexTypeUInt16 ? 2 : 4;
    for (NSUInteger p = 0; p < primitives; p++) {
        const NSUInteger vertices = primitives == 1 ? count : each, from = strip ? p : p * each;
        // every second triangle of a strip has its vertices the other way round
        _winding = type == MTLPrimitiveTypeTriangleStrip && p % 2 != 0
            ? (winding == MTLWindingClockwise ? MTLWindingCounterClockwise : MTLWindingClockwise) : winding;
        // the zeros, or the rest that makes them too; each bit; and else the rest
        for (int step = 0; step < 10; step++) {
            const uint8_t bit = step >= 1 && step <= 8 ? (uint8_t)(1u << (step - 1)) : 0;
            if (step == 9 ? together : step != 0 && (written & bit) == 0) {
                continue;
            }
            _part = bit != 0 ? kBit : step == 9 || together ? kRest : kZeros;
            _partTests.front = partOf(&tests.front, _part, step == 0, bit != 0 ? bit : 0xff);
            _partTests.back = partOf(&tests.back, _part, step == 0, bit != 0 ? bit : 0xff);
            _partTests.depthWrites = tests.depthWrites && _part == kRest;
            _stencilWord = bit != 0 ? bit : V3DC_STENCIL_ANY;
            _stateChanged = kToldEverything;
            [self drawInViewport:type first:indices != nil ? first : first + from count:vertices instances:1 indices:indices indexType:indexType
                     indexOffset:indexOffset + (indices != nil ? from * indexBytes : 0) baseVertex:baseVertex baseInstance:baseInstance indirect:nil
                  indirectOffset:0];
        }
    }
    _part = kWhole;
    _winding = winding;
    _stateChanged = kToldEverything;
    return viewports;
}

/// What tools ask of every draw, by the environment: asked once, and `any` is looked at once a draw
static struct {
    const char *skip; // V3DSKIP=<part of a pipeline's label>: its draws left out, for finding which draw of a picture differs (tools/glass.m GLASSSKIP)
    BOOL any, saysDraws, notes;
} gAsked;

SHARED BOOL toolsAsk(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gAsked.skip = getenv("V3DSKIP");
        gAsked.saysDraws = getenv("V3DDRAWS") != NULL;
        gAsked.notes = getenv("V3DLISTS") != NULL;
        gAsked.any = (gAsked.skip != NULL && *gAsked.skip != 0) || gAsked.saysDraws || gAsked.notes;
    });
    return gAsked.any;
}

/// Every draw that a program asks for, drawn or not. `what`: vertices, indices or patches
- (void)says:(const struct v3dc_pipeline *)programs count:(NSUInteger)count of:(const char *)what kind:(NSUInteger)kind instances:(NSUInteger)instances DIRECT
{
    if (gAsked.saysDraws) {
        [_device say:[NSString stringWithFormat:@"draw: %@ with %@ and %@%s, into %u x %u, %lu %s of kind %lu, %lu instances",
                                                _pipeline.descriptor.label ?: @"a pipeline", _pipeline.descriptor.vertexFunction.name,
                                                _pipeline.descriptor.fragmentFunction.name, programs != NULL ? "" : " (no programs)", (unsigned)_pass.width,
                                                (unsigned)_pass.height, (unsigned long)count, what, (unsigned long)kind,
                                                (unsigned long)instances]];
    }
}

- (void)notes:(const struct v3dc_pipeline *)programs DIRECT
{
    if (gAsked.notes) {
        // "draw <label> <vertex function> <fragment function> vb<index>=<address>... fb<index>=<address>... ft<index>=<width>x<height>..."
        _notes = _notes ?: [NSMutableString new];
        [_notes appendFormat:@"draw %@ %s %s", [_pipeline.descriptor.label ?: @"-" stringByReplacingOccurrencesOfString:@" " withString:@"_"],
                             programs != NULL ? programs->vertex_name : "-", programs != NULL ? programs->fragment_name : "-"];
        for (int i = 0; i < 31; i++) {
            if (_vertexBuffers[i].bound) {
                [_notes appendFormat:@" vb%d=%x", i, _vertexBuffers[i].address];
            }
        }
        for (int i = 0; i < 31; i++) {
            if (_fragmentBuffers[i].bound) {
                [_notes appendFormat:@" fb%d=%x", i, _fragmentBuffers[i].address];
            }
        }
        for (int i = 0; i < 32; i++) {
            id<MTLTexture> texture = _fragmentTextures.textures[i];
            if (texture != nil) {
                BroadcomV3D71Memory *copy = [(id)texture isKindOfClass:[BroadcomV3D71Texture class]] ? [(BroadcomV3D71Texture *)texture sampledMemory] : nil;
                [_notes appendFormat:@" ft%d=%lux%lux%lu:%lu@%llx", i, (unsigned long)texture.width, (unsigned long)texture.height,
                                     (unsigned long)texture.depth, (unsigned long)texture.pixelFormat, copy.gpuAddress];
            }
        }
        [_notes appendString:@"\n"];
    }
}

/// What decides the programs of a pipeline with keys, for what its buffers hold now, or nil: for any contents. It counts what they hold when the job
/// runs, and then it is looked at again (BroadcomV3D71KeyedDraw) if `mayChange` is set. NO: the draw is left out.
SHARED BOOL contentsNow(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self, const struct v3dc_keys *keys, NSData *__strong *contents, BOOL *mayChange)
{
    // what the draw writes itself counts too: its fragments see what its vertices wrote
    if ((self->_pipeline.vertexWritten | self->_pipeline.fragmentWritten) != 0) {
        [self stores:self->_pipeline.vertexWritten of:self->_vertexBuffers named:"vbuffer" early:YES];
        [self stores:self->_pipeline.fragmentWritten of:self->_fragmentBuffers named:"buffer" early:NO];
        if (((self->_pipeline.vertexWritten | self->_pipeline.fragmentWritten) & V3DC_ELSEWHERE) != 0) {
            storesFound(self, (self->_pipeline.vertexWritten & V3DC_ELSEWHERE) != 0);
        }
    }
    const BOOL stored = keysMeet(keys, self->_vertexBuffers, self->_fragmentBuffers, self->_stored);
    BOOL hidden = stored;
    for (uint32_t i = 0; i < keys->count; i++) {
        const struct Bound *bound = boundOf(&keys->keys[i], self->_vertexBuffers, self->_fragmentBuffers);
        hidden |= bound->hidden;
        *mayChange |= bound->bound && !bound->ours;
    }
    if (stored && keys->size > kBroadcomV3D71MostWhole) {
        [self leftOut:kGoesByStored];
        return NO;
    }
    // A private buffer is written by the GPU, in most cases after this, so that a guess is mostly wrong: the programs for any contents
    // (nil), unless they would take seconds to compile
    if (hidden && keys->size <= kBroadcomV3D71MostWhole) {
        *mayChange = NO;
    } else {
        *contents = contentsOf(self->_variants, keys, self->_vertexBuffers, self->_fragmentBuffers);
    }
    return YES;
}

/// The programs for the numbers that a draw's fragment function finds in its buffers now, where there are some: `drawing` or others in its place.
/// `mayChange` is set where these numbers have to be looked at once more when the job runs. (Such a draw costs the processor more, so not in passes of a thousand.)
SHARED const struct BroadcomV3D71Drawing *knownOf(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self, const struct BroadcomV3D71Drawing *drawing, BroadcomV3D71KnownNumbers *__strong *known,
                                                  BOOL *mayChange)
{
    const uint32_t buffers = drawing->known.buffers;
    const struct Window window = windowOf(&self->_pass, &self->_viewport, &self->_scissor);
    const double wide = window.right - window.left, high = window.bottom - window.top;
    const uint64_t pixels = wide > 0 && high > 0 ? (uint64_t)(wide * high) : 0;
    BroadcomV3D71KnownNumbers *numbers = nil;
    if (buffers != 0 && pixels != 0 && !self->_isPart && self->_part == kWhole && self->_unshared == nil && !self->_storesFollowed && self->_drawsPut < kMostReaches) {
        struct BroadcomV3D71Piece pieces[31];
        piecesOf(buffers, self->_fragmentBuffers, self->_stored, pieces);
        numbers = [drawing->known numbersOf:pieces pixels:pixels picture:self->_buffer.number];
    }
    [drawing->known drew:pixels known:numbers != nil];
    if (numbers == nil) {
        return drawing;
    }
    for (uint32_t bits = numbers.buffers; bits != 0; bits &= bits - 1) {
        *mayChange |= !self->_fragmentBuffers[__builtin_ctz(bits)].ours;
    }
    if (self->_known.lastObject != numbers && ![self->_known containsObject:numbers]) {
        self->_known = self->_known ?: [NSMutableArray array];
        [self->_known addObject:numbers];
    }
    *known = numbers;
    const struct BroadcomV3D71Drawing *others = numbers.drawing;
    self->_lastCode = others->codeMemory;
    keep(self, others->codeMemory);
    if (others->spillMemory != nil) {
        keep(self, others->spillMemory);
    }
    return others;
}

/// The start of the binner's list before the pass's first draw. NO: it cannot be told to the GPU, and the pass is lost
SHARED BOOL beginsList(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self)
{
    if (!self->_draws) {
        self->_binStart = here(&self->_bin, 32);
        self->_binHead = self->_frameAt = self->_isPart || self->_bin.full ? NULL : self->_bin.bytes + self->_bin.used;
        BroadcomV3D71BeginPacking();
        if (!self->_isPart) {
            startBinning(&self->_bin, &self->_pass);
        }
        if (BroadcomV3D71UnpackedWhat != NULL) {
            self->_lost = YES;
            return NO;
        }
        self->_draws = YES;
        self->_stateChanged = kToldEverything;
    }
    return YES;
}

/// Why the GPU does not draw with the samples where the pass wants them, or nil. With all in the middle of the pixel it finds out for the middle alone what is
/// covered, and gives all four what it finds: the packet "Cfg Bits" has it as "Rasterizer Oversample Mode", and Mesa's driver for OpenGL turns it so for
/// GL_MULTISAMPLE (v3dx_emit.c: it says that a mask of samples counts for nothing then, and has none come out of the alpha, v3d_program.c).
static NSString *whyNotThere(const struct Pass *pass, const struct BroadcomV3D71Drawing *drawing)
{
    if (pass->elsewhere) {
        return @"its pass wants the samples of a pixel at other places than the GPU's own, which it cannot move";
    }
    if (pass->middle && drawing != NULL
        && (drawing->alphaToCoverage || (drawing->samples == 4 && drawing->sampleMask != 0 && (drawing->sampleMask & 15) != 15)
            || (drawing->programs != NULL && drawing->programs->each_sample))) {
        return @"its pass wants all samples of a pixel in the pixel's middle, and it is not the same for all of them, which the GPU does not do at once";
    }
    return nil;
}

/// What the binner has to know before a draw, as far as it does not. NO: the draw has nothing to show, and nothing was told
SHARED BOOL tellsState(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self, const struct BroadcomV3D71Drawing *drawing, const float *scale)
{
    const struct v3dc_pipeline *programs = drawing != NULL ? drawing->programs : NULL;
    if (self->_moved != NULL && self->_pipeline.placesClash) {
        [self leftOut:@"its vertex function has buffers beyond Metal's 31 places, and there are not enough free ones for them"];
        return NO;
    }
    if (self->_pass.middle || self->_pass.elsewhere) {
        NSString *why = whyNotThere(&self->_pass, drawing != NULL ? drawing : self->_pipeline.drawing);
        if (why != nil) {
            [self leftOut:why];
            return NO;
        }
    }
    self->_pass.draws++;
    self->_pass.given |= programs == NULL ? self->_pipeline.touches : drawing->touches;
    if (self->_stateChanged) {
        const float centre[2] = {(float)(self->_viewport.originX + self->_viewport.width / 2), (float)(self->_viewport.originY + self->_viewport.height / 2)};
        const BOOL writes = programs != NULL ? (programs->vertex_written | programs->vertex_images) != 0
                                             : self->_pipeline.vertexWritten != 0 || self->_pipeline.vertexWritesTextures;
        if (![self putStateOf:programs != NULL ? drawing : self->_pipeline.drawing writes:writes scale:scale centre:centre]) {
            return NO; // and the state is told before the next draw that it lets through
        }
        self->_stateChanged = 0;
    } else if (programs != NULL) {
        // the same for all programs of a pipeline, but not known at a draw that has none yet
        const struct Varyings varyings = varyingsOf(programs);
        if (memcmp(&varyings, &self->_varyings, sizeof(varyings)) != 0) {
            self->_varyings = varyings;
            putVaryings(&self->_bin, &self->_varyings);
        }
    }
    return YES;
}

/// How many places of a table of buffers a keyed draw keeps: up to the last that is set, and at least `least`
SHARED uint8_t placesOf(const struct Bound *table, uint32_t least)
{
    uint32_t count = 31;
    while (count > least && !table[count - 1].bound) {
        count--;
    }
    return (uint8_t)count;
}

enum { kSamplerBytes = sizeof(void *) + sizeof(BOOL) + 2 * sizeof(float) }; // of each place in BroadcomV3D71Textures

/// What is bound, for a draw that is looked at again when the job runs. The tables are 5 KB, of which such a draw has a few hundred bytes set.
/// NO: there is no memory
static BOOL takeTables(BroadcomV3D71KeyedDraw *draw, const struct v3dc_keys *keys, const struct Bound *vertexBuffers, const struct Bound *fragmentBuffers,
                       const struct BroadcomV3D71Textures *const textures[2])
{
    uint32_t least[2] = {0, 0}; // (boundOf() finds each key's buffer there)
    for (uint32_t i = 0; keys != NULL && i < keys->count; i++) {
        const struct v3dc_key *key = &keys->keys[i];
        least[key->vertex ? 0 : 1] = MAX(least[key->vertex ? 0 : 1], key->buffer < 31 ? key->buffer + 1u : 0);
    }
    draw->vertexCount = placesOf(vertexBuffers, least[0]);
    draw->fragmentCount = placesOf(fragmentBuffers, least[1]);
    size_t bytes = (size_t)(draw->vertexCount + draw->fragmentCount) * sizeof(struct Bound);
    for (int k = 0; k < 2; k++) {
        draw->textureCount[k] = textures[k]->textureCount;
        draw->samplerCount[k] = textures[k]->samplerCount;
        bytes += draw->textureCount[k] * sizeof(void *) + draw->samplerCount[k] * (size_t)kSamplerBytes;
    }
    uint8_t *to = draw->tables = malloc(bytes + 1);
    if (to == NULL) {
        return NO;
    }
#define TAKE(from, count) memcpy(to, (const void *)(from), (count) * sizeof((from)[0])); to += (count) * sizeof((from)[0])
    draw->vertexBuffers = (const struct Bound *)(const void *)to;
    TAKE(vertexBuffers, draw->vertexCount);
    draw->fragmentBuffers = (const struct Bound *)(const void *)to;
    TAKE(fragmentBuffers, draw->fragmentCount);
    draw->textures = to;
    for (int k = 0; k < 2; k++) {
        TAKE(textures[k]->textures, draw->textureCount[k]);
        TAKE(textures[k]->samplers, draw->samplerCount[k]);
        TAKE(textures[k]->least, draw->samplerCount[k]);
        TAKE(textures[k]->greatest, draw->samplerCount[k]);
        TAKE(textures[k]->clamped, draw->samplerCount[k]);
    }
#undef TAKE
    return YES;
}

/// And back into the encoder's, whole
static void putTables(const BroadcomV3D71KeyedDraw *draw, struct Bound *vertexBuffers, struct Bound *fragmentBuffers, struct BroadcomV3D71Textures *const textures[2])
{
    memset(vertexBuffers, 0, 31 * sizeof(*vertexBuffers));
    memset(fragmentBuffers, 0, 31 * sizeof(*fragmentBuffers));
    memcpy(vertexBuffers, draw->vertexBuffers, draw->vertexCount * sizeof(*vertexBuffers));
    memcpy(fragmentBuffers, draw->fragmentBuffers, draw->fragmentCount * sizeof(*fragmentBuffers));
    const uint8_t *from = draw->textures;
#define PUT(to, count) memcpy((void *)(to), from, (count) * sizeof((to)[0])); from += (count) * sizeof((to)[0])
    for (int k = 0; k < 2; k++) {
        memset((void *)textures[k], 0, sizeof(*textures[k]));
        textures[k]->textureCount = draw->textureCount[k];
        textures[k]->samplerCount = draw->samplerCount[k];
        PUT(textures[k]->textures, draw->textureCount[k]);
        PUT(textures[k]->samplers, draw->samplerCount[k]);
        PUT(textures[k]->least, draw->samplerCount[k]);
        PUT(textures[k]->greatest, draw->samplerCount[k]);
        PUT(textures[k]->clamped, draw->samplerCount[k]);
    }
#undef PUT
}

/// What the job needs of a draw to look at its programs again
SHARED BroadcomV3D71KeyedDraw *keepsDraw(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self, MTLPrimitiveType type, const float *scale)
{
    BroadcomV3D71KeyedDraw *draw = [BroadcomV3D71KeyedDraw new];
    draw->pipeline = self->_pipeline;
    const struct BroadcomV3D71Textures *const textures[2] = {&self->_vertexTextures, &self->_fragmentTextures};
    if (!takeTables(draw, self->_pipelineKeys, self->_vertexBuffers, self->_fragmentBuffers, textures)) {
        self->_lost = YES;
    }
    memcpy(draw->vertexStrides, self->_vertexStrides, sizeof(draw->vertexStrides));
    memcpy(draw->blendColour, self->_blendColour, sizeof(self->_blendColour));
    draw->alphaReference = self->_alphaReference;
    memcpy(draw->scale, scale, sizeof(draw->scale));
    draw->type = type;
    draw->viewport = self->_viewportIndex;
    draw->viewports = self->_viewportCount;
    draw->view = self->_view;
    draw->viewCount = self->_viewCount;
    memcpy(draw->views, self->_views, sizeof(self->_views));
    draw->baseVertex = self->_baseVertex;
    draw->baseFrom = self->_baseFrom;
    draw->baseAt = self->_baseAt;
    draw->part = self->_part;
    draw->stencilWord = self->_stencilWord;
    draw->pixels = !self->_noPixels;
    draw->varyings = self->_varyings;
    draw->unshared = self->_unshared;
    draw->namedUntil = self->_namedUntil;
    self->_keyed = self->_keyed ?: [NSMutableArray new];
    [self->_keyed addObject:draw];
    self->_pass.given |= self->_pipeline.touches; // other programs may be there when the job runs, which read what these do not
    return draw;
}

/// The indices that a draw's vertex program reads itself, or NULL
static const struct Span *indicesRead(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self)
{
    return self->_unshared != nil && self->_unshared->indicesSpan.last != 0 ? &self->_unshared->indicesSpan : NULL;
}

/// The binner's commands of a draw that say which vertices
static void putVertices(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self, struct List *l, MTLPrimitiveType type, NSUInteger first, NSUInteger count,
                        NSUInteger instances, __unsafe_unretained id<MTLBuffer> indices, MTLIndexType indexType, NSUInteger indexOffset, NSInteger baseVertex,
                        NSUInteger baseInstance, __unsafe_unretained id<MTLBuffer> indirect, NSUInteger indirectOffset)
{
    const uint32_t mode = primitiveOf(type);
    self->_drawsPut += !self->_noPixels;
    self->_verticesAt = baseVertex != 0 || baseInstance != 0 ? l->bytes + l->used : NULL;
    self->_primitivesAt = NULL;
    if (baseVertex != 0 || baseInstance != 0) {
        put_command(l, BASE_VERTEX_BASE_INSTANCE, .base_vertex = (uint32_t)baseVertex, .base_instance = (uint32_t)baseInstance);
    }
    if (self->_unshared != nil && self->_unshared->late) {
        put_command(l, INDIRECT_VERTEX_ARRAY_INSTANCED_PRIMS, .mode = mode, .number_of_draw_indirect_array_records = 1,
            .stride_in_multiples_of_4_bytes = sizeof(MTLDrawPrimitivesIndirectArguments) / 4, .address = self->_unshared->argumentsAddress);
    } else if (indirect != nil) {
        keep(self, indirect);
        const uint32_t at = (uint32_t)(indirect.gpuAddress + indirectOffset);
        if (indices != nil) {
            keep(self, indices);
            const BOOL restarts = joins(type);
            putIndices(self, l, (uint32_t)(indices.gpuAddress + indexOffset), (uint32_t)(indices.length - indexOffset));
            put_command(l, INDIRECT_INDEXED_INSTANCED_PRIM_LIST, .mode = mode, .index_type = indexType == MTLIndexTypeUInt16 ? INDEX_TYPE_16_BIT : INDEX_TYPE_32_BIT,
                .enable_primitive_restarts = restarts, .number_of_draw_indirect_indexed_records = 1,
                .stride_in_multiples_of_4_bytes = sizeof(MTLDrawIndexedPrimitivesIndirectArguments) / 4, .address = at);
        } else {
            put_command(l, INDIRECT_VERTEX_ARRAY_INSTANCED_PRIMS, .mode = mode, .number_of_draw_indirect_array_records = 1,
                .stride_in_multiples_of_4_bytes = sizeof(MTLDrawPrimitivesIndirectArguments) / 4, .address = at);
        }
    } else if (indices != nil) {
        keep(self, indices);
        // a strip of Metal's always starts anew at an index of all ones
        const BOOL restarts = joins(type);
        const uint32_t kind = indexType == MTLIndexTypeUInt16 ? INDEX_TYPE_16_BIT : INDEX_TYPE_32_BIT;
        putIndices(self, l, (uint32_t)indices.gpuAddress, (uint32_t)indices.length);
        self->_primitivesAt = l->bytes + l->used;
        if (instances > 1) {
            put_command(l, INDEXED_INSTANCED_PRIM_LIST, .mode = mode, .index_type = kind, .instance_length = (uint32_t)count,
                .number_of_instances = (uint32_t)instances, .index_offset = (uint32_t)indexOffset, .enable_primitive_restarts = restarts);
        } else {
            put_command(l, INDEXED_PRIM_LIST, .mode = mode, .index_type = kind, .length = (uint32_t)count, .index_offset = (uint32_t)indexOffset,
                .enable_primitive_restarts = restarts);
        }
    } else if (instances > 1) {
        self->_primitivesAt = l->bytes + l->used;
        put_command(l, VERTEX_ARRAY_INSTANCED_PRIMS, .mode = mode, .index_of_first_vertex = (uint32_t)first, .number_of_instances = (uint32_t)instances,
            .instance_length = (uint32_t)count);
    } else {
        self->_primitivesAt = l->bytes + l->used;
        put_command(l, VERTEX_ARRAY_PRIMS, .mode = mode, .length = (uint32_t)count, .index_of_first_vertex = (uint32_t)first);
    }
}

/// The same for an encoder: one answer from its first draw to its last
static int hidesIn(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self)
{
    if (self->_hidesHow == 0) {
        self->_hidesHow = 1 + hides();
    }
    return self->_hidesHow - 1;
}

/// The colour attachments, a bit for each, that a draw writes every sample of its pixels into, whatever is there: BroadcomV3D71Reach.covers
static uint8_t coversOf(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self, const struct BroadcomV3D71Drawing *drawing)
{
    const struct BroadcomV3D71DepthStencil *tests = self->_depthStencil.tests;
    const BOOL tested = (self->_depthAttached && ((tests != NULL && tests->depthFunction != V3D_COMPARE_FUNC_ALWAYS) || self->_depthLeast > 0.0f || self->_depthGreatest < 1.0f))
        || (self->_stencilAttached && tests != NULL && tests->stencils);
    // (of a draw that culls it is not worked out which triangles are left: it covers nothing)
    if (tested || drawing->pixels != 0 || drawing->alphaToCoverage || drawing->samples == 2 || (drawing->samples == 4 && (drawing->sampleMask & 15) != 15)
        || self->_cull != MTLCullModeNone || self->_fill != MTLTriangleFillModeFill || self->_noPixels || self->_depthBias != 0 || self->_depthSlope != 0) {
        return 0; // (moved depths: whether the GPU draws what they take beyond the nearest or the farthest one is not known)
    }
    uint8_t covers = 0;
    for (uint32_t i = 0; i < self->_pass.targets; i++) {
        // (a colour whose alpha is apart is two attachments, of which only one is the program's)
        const BOOL whole = self->_pass.colours[i].target != NULL && !self->_pass.colours[i].isAlpha && !self->_pass.colours[i].isData && !BroadcomV3D71HasPlanes(self->_pass.colours[i].target->format)
            && !drawing->targets[i].blends && drawing->targets[i].unwritten == 0 && (drawing->programs->render_targets >> i & 1) != 0;
        covers |= whole ? 1u << i : 0;
    }
    return covers;
}

/// A draw as BroadcomV3D71Covered.h has to know it. `record` 0: its programs may be others when the job runs
static struct BroadcomV3D71Reach reachOf(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self, const struct BroadcomV3D71Drawing *drawing, uint32_t record, MTLPrimitiveType type, NSUInteger first,
                       NSUInteger count, NSUInteger instances, __unsafe_unretained id<MTLBuffer> indices, MTLIndexType indexType, NSUInteger indexOffset, NSInteger baseVertex,
                       NSUInteger baseInstance, BOOL indirect)
{
    const struct Window window = windowOf(&self->_pass, &self->_viewport, &self->_scissor);
    struct BroadcomV3D71Reach reach = {.left = (uint16_t)window.left, .top = (uint16_t)window.top, .right = (uint16_t)ceil(MAX(window.right, 0)),
                                       .bottom = (uint16_t)ceil(MAX(window.bottom, 0))};
    // (as lines that are wider than a pixel they go on past their corners)
    const BOOL triangles = (type == MTLPrimitiveTypeTriangle || type == MTLPrimitiveTypeTriangleStrip) && (self->_fill == MTLTriangleFillModeFill || !(self->_lineWidth > 1));
    if (record != 0 && drawing != NULL && triangles && instances <= UINT16_MAX && !indirect && count <= UINT16_MAX && self->_part == kWhole && self->_unshared == nil && self->_viewCount == 1
        && self->_viewportCount == 1 && drawing->programs->attribute_count <= UINT8_MAX) {
        const struct v3dc_pipeline *programs = drawing->programs;
        const struct v3dc_stage *const stages[2] = {&programs->bin_stage, &programs->vertex_stage};
        uint8_t own[2];
        for (int k = 0; k < 2; k++) {
            own[k] = (uint8_t)(stages[k]->reads_instance_id | stages[k]->reads_base_instance << 1 | stages[k]->reads_vertex_id << 2);
        }
        reach.record = record;
        reach.binInstructions = programs->bin.instructions - programs->bin.table_words;
        reach.vertexInstructions = programs->vertex.instructions - programs->vertex.table_words;
        reach.attributes = (uint8_t)programs->attribute_count;
        reach.binOwn = own[0];
        reach.vertexOwn = own[1];
        reach.strip = type == MTLPrimitiveTypeTriangleStrip;
        reach.samples4 = self->_pass.samples4;
        reach.lines = self->_fill != MTLTriangleFillModeFill;
        reach.covers = coversOf(self, drawing);
        reach.afterReader = self->_readsTile;
        reach.port[0] = (float)self->_viewport.originX;
        reach.port[1] = (float)self->_viewport.originY;
        reach.port[2] = (float)self->_viewport.width;
        reach.port[3] = (float)self->_viewport.height;
        reach.first = (uint32_t)first;
        reach.count = (uint32_t)count;
        if (indices != nil) {
            reach.indexBytes = indexType == MTLIndexTypeUInt16 ? 2 : 4;
            reach.indices = (uint32_t)(indices.gpuAddress + indexOffset);
            reach.indicesEnd = (uint32_t)(indices.gpuAddress + indices.length);
        }
        reach.baseVertex = (int32_t)baseVertex;
        reach.baseInstance = (uint32_t)baseInstance;
        reach.instances = (uint32_t)instances;
    }
    return reach;
}

/// For V3DPICTURE: what a draw is, now that its commands are in the list
static void tellsDraw(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self, const struct BroadcomV3D71Drawing *drawing, uint32_t record, BroadcomV3D71LookingDraw *looking, MTLPrimitiveType type, NSUInteger first,
                      NSUInteger count, NSUInteger instances, __unsafe_unretained id<MTLBuffer> indices, MTLIndexType indexType, NSUInteger indexOffset, NSInteger baseVertex,
                      NSUInteger baseInstance, BOOL indirect)
{
    BroadcomV3D71ToldDraw *told = [BroadcomV3D71ToldDraw new];
    [self->_told addObject:told];
    told->count = (uint32_t)count;
    told->instances = (uint32_t)instances;
    told->reach = reachOf(self, drawing, record, type, first, count, instances, indices, indexType, indexOffset, baseVertex, baseInstance, indirect);
    told->label = self->_pipeline.descriptor.label;
    told->vertex = self->_pipeline.descriptor.vertexFunction.name;
    told->fragment = self->_pipeline.descriptor.fragmentFunction.name;
    const struct v3dc_pipeline *programs = drawing != NULL ? drawing->programs : NULL;
    if (programs == NULL) {
        return;
    }
    told->known = YES;
    told->instructions = programs->fragment.instructions - programs->fragment.table_words;
    told->general = drawing->general;
    told->lookups = BroadcomV3D71Lookups(programs->fragment.code, told->instructions);
    told->readsTile = (drawing->pixels & kBroadcomV3D71ReadsTile) != 0;
    told->drops = (drawing->pixels & kBroadcomV3D71DropsSamples) != 0;
    for (uint32_t i = 0; i < self->_pass.targets; i++) {
        told->blends |= self->_pass.colours[i].target != NULL && drawing->targets[i].blends;
    }
    told->byNumbers = programs->fragment_textures.elsewhere;
    NSMutableArray<id<MTLTexture>> *textures = [NSMutableArray array];
    NSMutableArray<NSNumber *> *places = [NSMutableArray array];
    for (uint32_t i = 0; i < 32; i++) {
        id<MTLTexture> texture = self->_fragmentTextures.textures[i];
        if (texture != nil && ((programs->fragment_textures.textures >> i & 1) != 0 || told->byNumbers)) {
            [textures addObject:texture];
            [places addObject:@(i)];
        }
    }
    told->textures = textures;
    told->places = places;
    told->looking = looking;
    if (MAX(told->instructions, told->general) < kLongProgram) {
        return;
    }
    // What such a program goes by: the glass's bending, its colours, its blur. (A person changes them in System Settings)
    NSMutableArray<NSData *> *numbers = [NSMutableArray array];
    NSMutableArray<NSNumber *> *of = [NSMutableArray array];
    for (uint32_t read = programs->fragment_buffers & ~V3DC_ELSEWHERE; read != 0; read &= read - 1) {
        const uint32_t i = (uint32_t)__builtin_ctz(read);
        const struct Bound *bound = &self->_fragmentBuffers[i];
        if (bound->bound && !bound->hidden && bound->bytes != NULL && bound->length != 0) {
            [numbers addObject:[NSData dataWithBytes:bound->bytes length:MIN(bound->length, (uint32_t)kMostNumbers)]];
            [of addObject:@(i)];
        }
    }
    told->numbers = numbers;
    told->numbersOf = of;
}

/// Whether a draw does nothing but give its pixels a colour, the pass's first: nobody misses it where a later one covers them (BroadcomV3D71Hidden.h). In doubt it does more
static BOOL onlyColours(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self, const struct BroadcomV3D71Drawing *drawing, uint32_t record, BOOL indirect)
{
    const struct Pass *const pass = &self->_pass;
    // (`_apartOf`: its functions write no memory. A job whose others do is not asked: -seesWhatIsCovered)
    if (record == 0 || drawing == NULL || indirect || self->_primitivesAt == NULL || self->_apartOf == NULL || drawing->programs != self->_apartOf || self->_part != kWhole || self->_unshared != nil || self->_viewCount != 1
        || self->_viewportCount != 1 || self->_visibilityAddress != 0 || pass->samples4 || pass->samples2 || pass->dataBytes != 0 || pass->layers > 1) {
        return NO;
    }
    const struct BroadcomV3D71DepthStencil *tests = self->_depthStencil.tests;
    if ((self->_depthAttached || self->_stencilAttached) && tests != NULL && (tests->depthFunction != V3D_COMPARE_FUNC_ALWAYS || tests->depthWrites || tests->stencils)) {
        return NO;
    }
    for (uint32_t i = 0; i < pass->targets; i++) {
        const struct Colour *c = &pass->colours[i];
        if (c->target == NULL) {
            if (i == 0) {
                return NO;
            }
            continue;
        }
        if (c->isAlpha || c->isData || BroadcomV3D71HasPlanes(c->target->format) || (i != 0 && (drawing->programs->render_targets >> i & 1) != 0 && drawing->targets[i].unwritten != 0xf)) {
            return NO;
        }
    }
    return YES;
}

/// Which textures the programs of a draw sample, as placeUniforms() finds them: for BroadcomV3D71Job.putSamples. `put`: its place among _puts, or -1: it has none
static void notesSamples(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self, const struct BroadcomV3D71Drawing *drawing, int put)
{
    const struct v3dc_pipeline *const programs = drawing != NULL ? drawing->programs : NULL;
    if (programs == NULL || self->_samplesLack) {
        self->_samplesLack = YES;
        return;
    }
    const struct v3dc_program *const all[3] = {&programs->bin, &programs->vertex, &programs->fragment};
    const NSUInteger before = self->_putSamples.length / sizeof(struct PutSample);
    for (int k = 0; k < 3; k++) {
        const struct BroadcomV3D71Stream *const stream = &drawing->streams[k];
        const struct BroadcomV3D71Textures *const named = k < 2 ? self->_vertexNamed : self->_fragmentNamed;
        for (uint32_t i = 0; i < stream->textureCount; i++) {
            const uint32_t number = all[k]->uniforms[stream->textures[i]].buffer;
            __unsafe_unretained BroadcomV3D71Texture *const texture = number < 32 ? (BroadcomV3D71Texture *)named->textures[number] : nil;
            if (texture == nil) {
                continue;
            }
            if (put < 0) {
                self->_samplesLack = YES;
                return;
            }
            const struct PutSample *const noted = self->_putSamples.bytes;
            BOOL has = NO;
            for (NSUInteger n = before; n < self->_putSamples.length / sizeof(*noted) && !has; n++) {
                has = noted[n].texture == texture;
            }
            if (!has) {
                const struct PutSample one = {(uint32_t)put, texture};
                self->_putSamples = self->_putSamples ?: [NSMutableData new];
                [self->_putSamples appendBytes:&one length:sizeof(one)];
            }
        }
    }
}

/// Notes a draw for BroadcomV3D71Job.reaches, now that its commands are in the list. `record` 0: its programs may be others when the job runs
static void notesReach(__unsafe_unretained BroadcomV3D71RenderCommandEncoder *self, const struct BroadcomV3D71Drawing *drawing, uint32_t record, BroadcomV3D71KeyedDraw *keyed, BOOL reaches, MTLPrimitiveType type,
                       NSUInteger first, NSUInteger count, NSUInteger instances, __unsafe_unretained id<MTLBuffer> indices, MTLIndexType indexType, NSUInteger indexOffset, NSInteger baseVertex,
                       NSUInteger baseInstance, BOOL indirect)
{
    BroadcomV3D71LookingDraw *looking = nil;
    const BOOL tells = self->_told != nil || BroadcomV3D71TellsReads();
    if (!self->_looksWhereDrawn && self->_sampled.count != self->_sampledAsked && !self->_isPart) {
        // (a draw that samples a picture has put it on the list by now. Only those that are new there: a pass may have hundreds. Of the others something may be known now that was not then)
        self->_looksWhereDrawn = [self->_buffer hasDrawnOneOf:self->_sampled from:self->_sampledAsked];
        self->_sampledBefore = self->_sampledAsked;
        self->_sampledAsked = self->_sampled.count;
        self->_drawsBefore = tells ? 0 : self->_drawsPut - !self->_noPixels;
    }
    if (tells || self->_looksWhereDrawn) {
        const struct BroadcomV3D71Reach all = reachOf(self, drawing, record, type, first, count, instances, indices, indexType, indexOffset, baseVertex, baseInstance, indirect);
        self->_lookedAt += !self->_noPixels;
        looking = self->_noPixels ? nil : [self looksOf:drawing reach:&all keyed:keyed indices:indices];
        if (looking != nil) {
            self->_looking = self->_looking ?: [NSMutableArray array];
            [self->_looking addObject:looking];
        }
    }
    record = keyed != nil && !reaches ? 0 : record; // for what follows, its programs may be others when the job runs
    if (self->_told != nil) {
        tellsDraw(self, drawing, record, looking, type, first, count, instances, indices, indexType, indexOffset, baseVertex, baseInstance, indirect);
    }
    // Of what is not noted here: whether it goes by what the draws before it drew, or by their programs
    struct Put *const before = self->_putCount != 0 ? &self->_puts[self->_putCount - 1] : NULL;
    const BOOL reads = record == 0 || drawing == NULL || (drawing->pixels & kBroadcomV3D71ReadsTile) != 0;
    if (hidesIn(self) == 0) {
        // (nobody asks)
    } else if (self->_noPixels) {
        if (before != NULL) {
            before->needed |= self->_namesAt == NULL;
        }
        notesSamples(self, drawing, -1); // (its vertices are still sorted)
    } else {
        if (before != NULL) {
            before->unknown |= self->_drawsPut != self->_drawsKnown + 1;
        }
        self->_drawsKnown = self->_drawsPut;
        if (before != NULL && (self->_drawsPut > kMostReaches || self->_reaches.length >= kMostReaches * sizeof(struct BroadcomV3D71Reach))) {
            before->unknown |= reads;
            before->needed |= self->_namesAt == NULL;
        }
    }
    // First what costs nothing, for passes of a thousand draws. (With more draws in the list than are noted nothing is known of all of them: reachesAll is NO)
    if (self->_drawsPut > kMostReaches || self->_isPart || self->_pass.layers > 1 || self->_noPixels) {
        return;
    }
    if (self->_reaches.length >= kMostReaches * sizeof(struct BroadcomV3D71Reach)) {
        return;
    }
    BOOL loads = NO;
    for (uint32_t i = 0; i < self->_pass.targets; i++) {
        loads |= self->_pass.colours[i].target != NULL && self->_pass.colours[i].loads;
    }
    if (!loads) {
        return;
    }
    struct BroadcomV3D71Reach reach = reachOf(self, drawing, record, type, first, count, instances, indices, indexType, indexOffset, baseVertex, baseInstance, indirect);
    if (instances != 1) { // of these it is not worked out what they cover
        reach.record = 0;
        reach.covers = 0;
    }
    self->_readsTile |= reads;
    self->_reaches = self->_reaches ?: [NSMutableData data];
    [self->_reaches appendBytes:&reach length:sizeof(reach)];
    if (hidesIn(self) == 0) {
        return;
    }
    self->_putsLack |= self->_putCount == 0 && self->_drawsPut != 1;
    notesSamples(self, drawing, (int)self->_putCount);
    struct Put *const put = &self->_puts[self->_putCount++]; // (as many as in _reaches)
    *put = (struct Put){.vertices = self->_verticesAt, .primitives = self->_primitivesAt, .names = self->_namesAt, .spares = onlyColours(self, drawing, record, indirect), .reads = reads};
    if (put->spares) {
        const uint32_t instructions = drawing->programs->fragment.instructions - drawing->programs->fragment.table_words;
        put->after = self->_bin.address + self->_bin.used;
        put->bytes = (uint8_t)(self->_bin.bytes + self->_bin.used - put->primitives);
        put->instructions = (uint16_t)MIN(instructions, (uint32_t)UINT16_MAX);
        put->whole = drawing->asksItsGroup || drawing->programs->uses_primitive_id;
        put->plain = (drawing->programs->fragment_textures.textures | drawing->programs->fragment_textures.table_count) == 0;
    }
}

/// The draw for one viewport. NO: it is not to be made for the others
- (BOOL)drawInViewport:(MTLPrimitiveType)type first:(NSUInteger)first count:(NSUInteger)count instances:(NSUInteger)instances
               indices:(id<MTLBuffer>)indices indexType:(MTLIndexType)indexType indexOffset:(NSUInteger)indexOffset baseVertex:(NSInteger)baseVertex
          baseInstance:(NSUInteger)baseInstance indirect:(id<MTLBuffer>)indirect indirectOffset:(NSUInteger)indirectOffset DIRECT
{
    if (_ended || _lost || count == 0 || instances == 0 || _pipelineWithoutPixels) {
        [self leftOutOfPatches:count != 0 && instances != 0];
        return NO;
    }
    if (_part == kWhole) {
        _baseVertex = (uint32_t)(indices != nil ? baseVertex : (NSInteger)first);
        if (_baseFrom != indirect) {
            _baseFrom = (BroadcomV3D71Buffer *)indirect;
        }
        _baseAt = indirectOffset + (indices != nil ? offsetof(MTLDrawIndexedPrimitivesIndirectArguments, baseVertex) : offsetof(MTLDrawPrimitivesIndirectArguments, vertexStart));
        if (_unshared != nil) { // what the draw was before it became a list
            _baseVertex = _unshared->baseVertex;
            _baseFrom = _unshared->baseFrom;
            _baseAt = _unshared->baseAt;
        }
        if (_pipelineStencils && [self takesStencils]) {
            return [self drawStencils:type first:first count:count instances:instances indices:indices indexType:indexType indexOffset:indexOffset
                           baseVertex:baseVertex baseInstance:baseInstance indirect:indirect indirectOffset:indirectOffset];
        }
    }
    const BOOL asks = toolsAsk();
    if (_repeats && !_bound && _apartOf != NULL && _stateChanged == 0 && type == _repeatsType && _part == kWhole && _unshared == nil && indirect == nil && !asks
        && (indices == nil || [(id)indices isKindOfClass:[BroadcomV3D71Buffer class]])) {
        // Nothing was set since the draw before, whose programs find in memory what they found then: other vertices, and no more
        if (![self roomForBinning]) {
            return NO;
        }
        _pass.draws++;
        struct List *l = &_bin;
        const uint32_t from = l->used;
        _namesAt = NULL;
        BroadcomV3D71BeginPacking();
        putVertices(self, l, type, first, count, instances, indices, indexType, indexOffset, baseVertex, baseInstance, nil, 0);
        _lost |= _bin.full;
        if (_lost || takesBack(self, l, from)) {
            return NO;
        }
        notesReach(self, _repeatsDrawing, _toldRecord, nil, YES, type, first, count, instances, indices, indexType, indexOffset, baseVertex, baseInstance, NO);
        return _apartOf->writes_viewport;
    }
    _repeats = NO;
    if (asks && gAsked.skip != NULL && *gAsked.skip != 0 && [_pipeline.label containsString:@(gAsked.skip)]) {
        return NO;
    }
    // A pipeline whose programs are made for what its buffers hold: for what they hold now
    const struct v3dc_keys *keys = _pipelineKeys;
    NSData *contents = nil;
    BOOL mayChange = NO;
    if (keys != NULL && !contentsNow(self, keys, &contents, &mayChange)) {
        return NO;
    }
    const struct BroadcomV3D71Drawing *drawing = _heldDrawing != NULL && _heldType == type && !_rarely && _part == kWhole ? _heldDrawing : [self programsFor:contents type:type];
    BroadcomV3D71KnownNumbers *known = nil;
    BOOL mayDiffer = NO;
    const uint8_t touches = drawing != NULL && drawing->programs != NULL ? drawing->touches : 0xff; // of the programs for any numbers, which may draw in the end
    if (drawing != NULL && drawing->programs != NULL && drawing->known != nil) {
        drawing = knownOf(self, drawing, &known, &mayDiffer);
    }
    const struct v3dc_pipeline *programs = drawing != NULL ? drawing->programs : NULL;
    NSData *numbers = numbersNow(self, programs ?: _placed); // there may be none for the textures of now, and some for those of then
    mayChange |= numbers != nil;
    // (other numbers when the job runs: other programs, but those cover the same, write the same and read no more. So of what the draw reaches nothing changes)
    const BOOL reaches = !mayChange;
    mayChange |= mayDiffer;
    if (asks) {
        [self says:programs count:count of:indices != nil ? "indices" : "vertices" kind:type instances:instances];
    }
    if (programs == NULL && !mayChange) {
        [self leftOutWithout:drawing];
        return NO;
    }
    if (asks) {
        [self notes:programs];
    }
    if (drawing != NULL && drawing->slowest && (instances > kBroadcomV3D71MostInstances || indirect != nil || (_unshared != nil && _unshared->late))) {
        [self leftOut:@"an attribute of its pipeline is the same for more than 65535 instances, to which the GPU cannot count, and it has more, or a number of them "
                      @"that only a buffer says"];
        return NO;
    }
    if (type > (MTLPrimitiveType)kTriangleFan || (indices != nil && ![(id)indices isKindOfClass:[BroadcomV3D71Buffer class]])) {
        [self leftOut:@"of a kind of primitive or with an index buffer that is not written"];
        return NO;
    }
    // The viewport: x to the right and y up from its centre become pixels, of which the GPU counts 64ths; y is down in memory
    const float granularity = programs != NULL ? programs->xy_granularity : 64; // which is that of all programs for this GPU
    const float scale[4] = {(float)(_viewport.width / 2) * granularity, (float)(-_viewport.height / 2) * granularity,
                            (float)(_viewport.zfar - _viewport.znear), (float)_viewport.znear};
    const uint32_t needs = programs != NULL ? recordBytes(programs) : 0;
    const BOOL has = _bin.bytes != NULL && !_bin.full && _bin.limit - _bin.used >= kDrawBinBytes && _data.bytes != NULL && !_data.full && _data.limit - _data.used >= needs;
    if (!has && ((programs != NULL && ![self roomForData:needs]) || ![self roomForBinning])) {
        return NO;
    }
    if (!beginsList(self)) {
        return NO;
    }

    // (no record: the draw is left out, unless there is one when the job runs)
    const uint32_t record = programs != NULL ? [self recordOf:drawing type:type scale:scale] : 0;
    if (record == 0 && !mayChange) {
        [self leftOutWithout:drawing];
        return NO;
    }

    struct List *l = &_bin;
    const uint32_t from = l->used;
    BroadcomV3D71BeginPacking();
    if (!tellsState(self, drawing, scale)) {
        return programs == NULL || programs->writes_viewport;
    }
    if (takesBack(self, l, from)) {
        return NO;
    }
    if (programs != NULL && record != 0 && programs != _apartOf && ![self keepsIndices:indicesRead(self) apart:drawing type:type pixels:!_noPixels]) {
        return NO;
    }
    uint8_t *names = l->bytes + l->used;
    const uint32_t vertices = l->used + kNamesBytes; // where the commands that follow start
    if (mayChange) {
        _toldRecord = _toldIndexBytes = 0;
    }
    _namesAt = record != 0 && record == _toldRecord ? NULL : names;
    if (record != 0 && record == _toldRecord) {
        // the same programs, uniforms and attributes
    } else if (record != 0) {
        putNames(l, programs, record);
        _toldRecord = record;
    } else {
        l->used = vertices; // to be branched over, below: there is room for all commands of a draw
    }
    putVertices(self, l, type, first, count, instances, indices, indexType, indexOffset, baseVertex, baseInstance, indirect, indirectOffset);
    if (_bin.full || _data.full) {
        _lost = YES; // which the sizes above should not let happen
        return NO;
    }
    if (takesBack(self, l, from)) {
        return NO;
    }
    const uint32_t after = here(l, 1);
    if (record == 0) {
        leave(names, after);
    }
    BroadcomV3D71KeyedDraw *keyed = nil;
    if (mayChange) {
        const uint32_t given = _pass.given;
        BroadcomV3D71KeyedDraw *draw = keyed = keepsDraw(self, type, scale);
        _pass.given = reaches ? given | touches : _pass.given;
        draw->contents = contents;
        draw->known = known;
        draw->numbers = numbers;
        draw->code = record != 0 ? drawing->codeMemory : nil;
        draw->names = names;
        draw->verticesBytes = l->used - vertices;
        draw->after = after;
        _toldRecord = _toldIndexBytes = 0;
    }
    // (`_apartOf`: it writes no memory, and what it reads is looked at; `slowest` goes by how many instances there are)
    _repeats = !mayChange && record != 0 && programs == _apartOf && !_drawsOwn && !drawing->slowest && _part == kWhole && _unshared == nil;
    _repeatsType = type;
    _repeatsDrawing = drawing;
    _bound = NO;
    notesReach(self, drawing, record, keyed, reaches, type, first, count, instances, indices, indexType, indexOffset, baseVertex, baseInstance, indirect != nil);
    return programs == NULL || programs->writes_viewport;
}

#pragma mark Draws of patches

/// A draw with a pipeline for patches that is none of patches: for takePipeline: it is without pixels, and here is why
- (void)leftOutOfPatches:(BOOL)any DIRECT
{
    if (any && !_ended && !_lost && _pipeline.of != kOfDraws) {
        [self leftOut:[NSString stringWithFormat:@"its pipeline of %@ is one for tiles, and it draws vertices", _pipeline.descriptor.fragmentFunction.name]];
    } else if (any && !_ended && !_lost && (_pipeline.patches != NULL || _pipeline.meshes != nil)) {
        [self leftOut:[NSString stringWithFormat:@"its pipeline of %@ and %@ is one %@, and it draws vertices", _pipeline.descriptor.vertexFunction.name,
                                                 _pipeline.descriptor.fragmentFunction.name ?: @"nothing", _pipeline.meshes != nil ? @"of a mesh function" : @"for patches"]];
    }
}

- (void)setTessellationFactorBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset instanceStride:(NSUInteger)stride
{
    _factors = [(id)buffer isKindOfClass:[BroadcomV3D71Buffer class]] ? (BroadcomV3D71Buffer *)buffer : nil;
    if (_factors != nil) {
        keep(self, _factors);
    }
    _factorsOffset = offset;
    _factorsStride = stride;
}

- (void)setTessellationFactorScale:(float)scale
{
    _factorScale = scale;
}

- (void)drawPatches:(NSUInteger)points patchStart:(NSUInteger)start patchCount:(NSUInteger)count patchIndexBuffer:(id<MTLBuffer>)patches
    patchIndexBufferOffset:(NSUInteger)patchesOffset instanceCount:(NSUInteger)instances baseInstance:(NSUInteger)baseInstance
{
    [self drawPatches:points indexed:NO list:patches offset:patchesOffset indices:nil offset:0 start:start count:count instances:instances baseInstance:baseInstance
             indirect:nil offset:0];
}

- (void)drawPatches:(NSUInteger)points patchIndexBuffer:(id<MTLBuffer>)patches patchIndexBufferOffset:(NSUInteger)patchesOffset
     indirectBuffer:(id<MTLBuffer>)buffer indirectBufferOffset:(NSUInteger)offset
{
    if (![(id)buffer isKindOfClass:[BroadcomV3D71Buffer class]] || buffer.length < sizeof(MTLDrawPatchIndirectArguments)
        || offset > buffer.length - sizeof(MTLDrawPatchIndirectArguments)) {
        [self leftOut:@"the buffer of an indirect draw of patches is too short, or none"];
        return;
    }
    [self drawPatches:points indexed:NO list:patches offset:patchesOffset indices:nil offset:0 start:0 count:1 instances:1 baseInstance:0 indirect:buffer offset:offset];
}

- (void)drawIndexedPatches:(NSUInteger)points patchStart:(NSUInteger)start patchCount:(NSUInteger)count patchIndexBuffer:(id<MTLBuffer>)patches
    patchIndexBufferOffset:(NSUInteger)patchesOffset controlPointIndexBuffer:(id<MTLBuffer>)indices controlPointIndexBufferOffset:(NSUInteger)indicesOffset
             instanceCount:(NSUInteger)instances baseInstance:(NSUInteger)baseInstance
{
    [self drawPatches:points indexed:YES list:patches offset:patchesOffset indices:indices offset:indicesOffset start:start count:count instances:instances
         baseInstance:baseInstance indirect:nil offset:0];
}

- (void)drawIndexedPatches:(NSUInteger)points patchIndexBuffer:(id<MTLBuffer>)patches patchIndexBufferOffset:(NSUInteger)patchesOffset
    controlPointIndexBuffer:(id<MTLBuffer>)indices controlPointIndexBufferOffset:(NSUInteger)indicesOffset indirectBuffer:(id<MTLBuffer>)buffer
       indirectBufferOffset:(NSUInteger)offset
{
    if (![(id)buffer isKindOfClass:[BroadcomV3D71Buffer class]] || buffer.length < sizeof(MTLDrawPatchIndirectArguments)
        || offset > buffer.length - sizeof(MTLDrawPatchIndirectArguments)) {
        [self leftOut:@"the buffer of an indirect draw of patches is too short, or none"];
        return;
    }
    [self drawPatches:points indexed:YES list:patches offset:patchesOffset indices:indices offset:indicesOffset start:0 count:1 instances:1 baseInstance:0
             indirect:buffer offset:offset];
}

static NSString *whyUndivided(enum BroadcomV3D71Division how)
{
    switch (how) {
    case kBroadcomV3D71LacksFactors: return @"the buffer of its tessellation factors is too short, or none (setTessellationFactorBuffer)";
    case kBroadcomV3D71LacksPatchIndices: return @"its list of patches is too short";
    case kBroadcomV3D71TooManyPatches: return @"it draws more patches than the GPU counts, 16777215 with all instances";
    default: return [NSString stringWithFormat:@"its patches are divided into more than %d MB of points and triangles", kMostPatchBytes >> 20];
    }
}

/// Why nothing can be drawn of patches as they are asked for, or nil. (What the buffers hold is looked at when the job runs: divide:.)
/// A draw may have other numbers of control points than the function was written for, as an M4 has it.
- (NSString *)whyNoPatches:(NSUInteger)points indexed:(BOOL)indexed list:(id<MTLBuffer>)list indices:(id<MTLBuffer>)indices offset:(NSUInteger)indicesOffset DIRECT
{
    const struct BroadcomV3D71PatchPipeline *pipeline = _pipeline.patches;
    if (pipeline == NULL) {
        return _pipeline == nil ? @"it draws patches, and no pipeline is set"
            : [NSString stringWithFormat:@"it draws patches, and its pipeline of %@ and %@ is not one for patches", _pipeline.descriptor.vertexFunction.name,
                                         _pipeline.descriptor.fragmentFunction.name ?: @"nothing"];
    }
    if (points > 32) {
        return [NSString stringWithFormat:@"its patches have %lu control points, and there are 32 at most", (unsigned long)points];
    }
    if (indexed != (pipeline->indexBytes != 0)) {
        return indexed ? @"it finds control points by indices, and its pipeline says of no kind of index (tessellationControlPointIndexType)"
                       : @"its pipeline is for control points found by indices, and it has none";
    }
    if (indexed && (![(id)indices isKindOfClass:[BroadcomV3D71Buffer class]] || indicesOffset >= indices.length)) {
        return @"the buffer with the indices of its control points is too short, or none";
    }
    if (list != nil && ![(id)list isKindOfClass:[BroadcomV3D71Buffer class]]) {
        return @"its list of patches is not a buffer of this device";
    }
    return nil;
}

/// Whether a buffer of the pipeline's attributes starts at no multiple of 4. The pipeline's programs read whole words of them, which the GPU
/// is not known to do between words
- (BOOL)startsBetweenWords DIRECT
{
    uint32_t between = 0;
    for (uint32_t bits = _pipeline.attributeBuffers; bits != 0; bits &= bits - 1) {
        const struct Bound *buffer = &_vertexBuffers[__builtin_ctz(bits)];
        between |= buffer->bound ? buffer->address & 3 : 0;
    }
    return between != 0;
}

/// For a draw alone, if so: the pipeline that reads them byte by byte. And the one whose programs know the corners of what it draws (`corners`, 0: they need
/// not). The one that the program set, from which it is made, holds it. Until takeBack:
- (void)takeStartingAnywhere:(uint8_t)corners DIRECT
{
    __unsafe_unretained BroadcomV3D71RenderPipelineState *const usual = _pipeline;
    const BOOL ours = [(id)_asked isKindOfClass:[BroadcomV3D71RenderPipelineState class]], moved = _moves && ours;
    BroadcomV3D71RenderPipelineState *from = moved || (_pixels && ours) ? (BroadcomV3D71RenderPipelineState *)_asked : usual;
    if (corners != 0 && corners != usual.corners) {
        [self takePipeline:[from mappedBy:moved ? _places : NULL anyStart:NO corners:corners pixels:_pixels]];
    }
    if ([self startsBetweenWords]) {
        [self takePipeline:[from mappedBy:moved ? _places : NULL anyStart:YES corners:corners pixels:_pixels]];
    }
    if (_pipeline != usual) {
        _apartOf = NULL;
    }
}

- (void)takeBack:(BroadcomV3D71RenderPipelineState *)usual DIRECT
{
    if (_pipeline != usual) {
        [self takePipeline:usual];
        _apartOf = NULL;
    }
}

/// What all four say. `indirect`: the counts are there when the job runs
- (void)drawPatches:(NSUInteger)points indexed:(BOOL)indexed list:(id<MTLBuffer>)list offset:(NSUInteger)listOffset indices:(id<MTLBuffer>)indices
             offset:(NSUInteger)indicesOffset start:(NSUInteger)start count:(NSUInteger)count instances:(NSUInteger)instances
       baseInstance:(NSUInteger)baseInstance indirect:(id<MTLBuffer>)indirect offset:(NSUInteger)indirectOffset DIRECT
{
    if (_ended || _lost || count == 0 || instances == 0) {
        return;
    }
    NSString *why = [self whyNoPatches:points indexed:indexed list:list indices:indices offset:indicesOffset];
    if (why == nil && MAX(MAX(start, count), MAX(instances, baseInstance)) > UINT32_MAX) {
        why = whyUndivided(kBroadcomV3D71TooManyPatches);
    } else if (why == nil && _viewCount > 1 && _viewCount > _pipeline.mostViews) {
        why = @"it is for more views than its pipeline (maxVertexAmplificationCount)";
    }
    if (why != nil) {
        [self leftOut:why];
        return;
    }
    if (_pipeline.withoutPixels) {
        return;
    }
    const struct BroadcomV3D71PatchPipeline *pipeline = _pipeline.patches;
    BroadcomV3D71PatchDraw *patch = [BroadcomV3D71PatchDraw new];
    patch->patches = (struct BroadcomV3D71Patches){
        .quads = pipeline->kind == V3DC_PATCH_QUAD, .counterclockwise = pipeline->counterclockwise, .partition = pipeline->partition, .step = pipeline->step,
        .largest = pipeline->largest, .scale = pipeline->scales ? _factorScale : 1, .instanceStride = _factorsStride, .firstPatch = (uint32_t)start,
        .patchCount = (uint32_t)count, .baseInstance = (uint32_t)baseInstance, .instances = (uint32_t)instances, .mostBytes = kMostPatchBytes};
    patch->points = (uint32_t)points;
    patch->factors = _factors;
    patch->factorsOffset = _factorsOffset;
    patch->patchIndices = (BroadcomV3D71Buffer *)list;
    patch->patchIndicesOffset = listOffset;
    patch->indirect = (BroadcomV3D71Buffer *)indirect;
    patch->indirectOffset = indirectOffset;
    if (indexed) {
        BroadcomV3D71Buffer *buffer = (BroadcomV3D71Buffer *)indices;
        const uintptr_t at = (uintptr_t)buffer.bytes + (uintptr_t)buffer.programsAway;
        patch->controlIndices = buffer;
        patch->indices = (uint32_t)(buffer.gpuAddress + indicesOffset);
        patch->indicesSpan = (struct Span){at + indicesOffset, at + (buffer.length - 1)};
    }
    if (_rarely) {
        [self goBehind:MTLPrimitiveTypeTriangle indices:indices indirect:indirect patch:patch];
    }
    const id buffers[4] = {_factors, list, indices, indirect};
    for (int i = 0; i < 4; i++) {
        if (buffers[i] != nil) {
            keep(self, buffers[i]);
        }
    }
    [self drawEverywhere:patch];
}

- (void)drawEverywhere:(BroadcomV3D71PatchDraw *)patch DIRECT
{
    const uint32_t ports = _viewportCount;
    if (ports > 1 && [self portsNow] == kPortsAlike) {
        _viewportCount = 1; // as drawRarely:
    }
    if (_viewportCount > 1 && [self mingles:BroadcomV3D71TypeOf(patch)] != NULL) {
        [self leftOut:patch->mesh != nil ? @"its meshes go to viewports that lie one over the other, and in what order their primitives come is not kept"
                                         : @"its patches go to viewports that lie one over the other, and in what order their triangles come is not kept"];
        _viewportCount = ports;
        return;
    }
    __unsafe_unretained BroadcomV3D71RenderPipelineState *const usual = _pipeline;
    [self takeStartingAnywhere:0];
    patch->places = [NSMutableData new];
    // for each view and viewport, as drawForAll:
    for (_view = 0; _view < _viewCount; _view++) {
        BOOL others = YES;
        for (uint32_t i = 0; i < _viewportCount && others; i++) {
            if (i != _viewportIndex) {
                [self turnToViewport:i];
            }
            others = [self drawPatchInViewport:patch];
        }
        if (_viewportIndex != 0) {
            [self turnToViewport:0];
        }
    }
    _view = 0;
    if (_viewportCount != ports) {
        _viewportCount = ports;
        [self looksForRare];
    }
    if (_isPart) {
        [self readsInFragments];
    }
    _patch = nil;
    [self takeBack:usual];
    if (patch->places.length != 0) { // what is divided serves all of them
        _patches = _patches ?: [NSMutableArray new];
        [_patches addObject:patch];
    }
}

/// As drawInViewport:, which see for the parts of it
- (BOOL)drawPatchInViewport:(BroadcomV3D71PatchDraw *)patch DIRECT
{
    if (_ended || _lost) {
        return NO;
    }
    _baseVertex = 0;
    _baseFrom = nil;
    if (_pipelineStencils && [self takesStencils]) {
        [self leftOut:[NSString stringWithFormat:@"of %@: a stencil value from the function in a draw of %@, which is not cut into its triangles",
                                                 _pipeline.descriptor.fragmentFunction.name, patch->mesh != nil ? @"meshes" : @"patches"]];
        return NO;
    }
    const BOOL asks = toolsAsk();
    if (asks && gAsked.skip != NULL && *gAsked.skip != 0 && [_pipeline.label containsString:@(gAsked.skip)]) {
        return NO;
    }
    const MTLPrimitiveType type = BroadcomV3D71TypeOf(patch);
    const struct v3dc_keys *keys = _pipelineKeys;
    NSData *contents = nil;
    BOOL mayChange = NO;
    if (keys != NULL && !contentsNow(self, keys, &contents, &mayChange)) {
        return NO;
    }
    const struct BroadcomV3D71Drawing *drawing = [self programsFor:contents type:type];
    const struct v3dc_pipeline *programs = drawing != NULL ? drawing->programs : NULL;
    NSData *numbers = numbersNow(self, programs ?: _placed);
    mayChange |= numbers != nil;
    if (asks) {
        [self says:programs count:patch->patches.patchCount of:patch->mesh != nil ? "meshes" : "patches" kind:patch->mesh != nil ? type : _pipeline.patches->kind
            instances:patch->patches.instances];
    }
    if (programs == NULL && !mayChange) {
        [self leftOutWithout:drawing];
        return NO;
    }
    if (asks) {
        [self notes:programs];
    }
    const float granularity = programs != NULL ? programs->xy_granularity : 64;
    const float scale[4] = {(float)(_viewport.width / 2) * granularity, (float)(-_viewport.height / 2) * granularity,
                            (float)(_viewport.zfar - _viewport.znear), (float)_viewport.znear};
    if ((programs != NULL && ![self roomForData:recordBytes(programs)]) || ![self roomForBinning] || !beginsList(self)) {
        return NO;
    }
    _patch = patch;
    struct PatchPlace patchPlace = {0};
    const uint32_t record = programs != NULL ? [self recordOfPatches:drawing scale:scale place:&patchPlace] : 0;
    if (record == 0 && !mayChange) {
        [self leftOutWithout:drawing];
        return NO;
    }

    struct List *l = &_bin;
    const uint32_t from = l->used;
    BroadcomV3D71BeginPacking();
    if (!tellsState(self, drawing, scale)) {
        return programs == NULL || programs->writes_viewport;
    }
    if (takesBack(self, l, from)) {
        return NO;
    }
    if (programs != NULL && record != 0 && ![self keepsPatch:patch apart:drawing pixels:!_noPixels]) {
        return NO;
    }
    uint8_t *names = l->bytes + l->used;
    const uint32_t commands = l->used + kNamesBytes;
    _toldRecord = _toldIndexBytes = 0; // (its own list, to which it branches, has other indices)
    if (record != 0) {
        putNames(l, programs, record);
    } else {
        l->used = commands;
    }
    patchPlace.commands = l->bytes + l->used;
    for (int i = 0; i < V3D71_BRANCH_length; i++) {
        put_command(l, NOP);
    }
    if (_bin.full || _data.full) {
        _lost = YES; // which the sizes above should not let happen
        return NO;
    }
    if (takesBack(self, l, from)) {
        return NO;
    }
    const uint32_t after = patchPlace.after = here(l, 1);
    if (record == 0) {
        leave(names, after);
    }
    if (mayChange) {
        BroadcomV3D71KeyedDraw *draw = keepsDraw(self, type, scale);
        draw->contents = contents;
        draw->numbers = numbers;
        draw->code = record != 0 ? drawing->codeMemory : nil;
        draw->names = names;
        draw->verticesBytes = l->used - commands;
        draw->after = after;
        draw->patch = patch;
        draw->place = (uint32_t)(patch->places.length / sizeof(patchPlace));
    }
    [patch->places appendBytes:&patchPlace length:sizeof(patchPlace)];
    self->_drawsPut += !_noPixels;
    _verticesAt = _primitivesAt = NULL;
    _namesAt = names;
    notesReach(self, NULL, 0, nil, NO, type, 0, 0, 1, nil, MTLIndexTypeUInt16, 0, 0, 0, YES);
    return programs == NULL || programs->writes_viewport;
}

/// The bytes of a buffer from `offset` on, for the CPU, and how many follow. What the jobs before wrote is there: `seen` has the buffers whose
/// caches were seen to
static const uint8_t *bytesNow(BroadcomV3D71Buffer *buffer, NSUInteger offset, size_t *follow, NSMutableSet *seen)
{
    *follow = 0;
    if (buffer == nil || offset >= buffer.length) {
        return NULL;
    }
    if (![seen containsObject:buffer]) {
        [seen addObject:buffer];
        [buffer.memory syncWritten:YES];
    }
    *follow = buffer.length - offset;
    return buffer.bytes + offset;
}

/// Patches that are divided, into memory that the GPU has at `address`, and the ways there from the places of the draw and back. NO: it did not fit,
/// which the sizes should not let happen. `points`, `indices` and `commands`: where these begin; the records are first.
static BOOL putPatches(const struct BroadcomV3D71Divided *divided, const struct PatchPlace *places, uint32_t count, uint8_t *to, uint32_t address, uint64_t points,
                       uint64_t indices, uint64_t commands, uint64_t commandBytes, uint64_t *triangles)
{
    _Static_assert(sizeof(struct BroadcomV3D71PatchRecord) == V3DC_PATCH_RECORD_BYTES && (int)kBroadcomV3D71PointBytes == (int)V3DC_PATCH_POSITION_BYTES,
                   "what is divided is what the programs read");
    _Static_assert(offsetof(struct BroadcomV3D71PatchRecord, patch) == 4 * V3DC_RECORD_PATCH && offsetof(struct BroadcomV3D71PatchRecord, step) == 4 * V3DC_RECORD_STEP
                       && offsetof(struct BroadcomV3D71PatchRecord, primitive) == 4 * V3DC_RECORD_PRIMITIVE
                       && offsetof(struct BroadcomV3D71PatchRecord, instance) == 4 * V3DC_RECORD_INSTANCE, "and in their order");
    _Static_assert(V3D71_BASE_VERTEX_BASE_INSTANCE_length + V3D71_INDEXED_INSTANCED_PRIM_LIST_length == (int)kBroadcomV3D71RunBytes, "a run's commands");
    memcpy(to, divided->records, (size_t)divided->recordCount * sizeof(divided->records[0]));
    BroadcomV3D71WritePatterns(divided, to + points, to + indices);
    const uint32_t pointsAt = address + (uint32_t)points, indicesAt = address + (uint32_t)indices;
    struct List list = {.bytes = to + commands, .limit = (uint32_t)commandBytes, .address = address + (uint32_t)commands};
    BroadcomV3D71BeginPacking();
    for (uint32_t p = 0; p < count; p++) {
        const struct PatchPlace *where = &places[p];
        uint8_t branch[V3D71_BRANCH_length];
        struct List way = {.bytes = branch, .limit = sizeof(branch)};
        put_command(&way, BRANCH, .address = here(&list, 1));
        put_command(&list, INDEX_BUFFER_SETUP, .address = indicesAt, .size = divided->indexCount * kBroadcomV3D71IndexBytes);
        for (uint32_t i = 0; i < divided->runCount; i++) {
            const struct BroadcomV3D71PatchRun *run = &divided->runs[i];
            const struct BroadcomV3D71Pattern *pattern = &divided->patterns[run->pattern];
            put_command(&list, BASE_VERTEX_BASE_INSTANCE, .base_vertex = pattern->firstPoint, .base_instance = run->firstRecord);
            put_command(&list, INDEXED_INSTANCED_PRIM_LIST, .mode = V3D_PRIM_TRIANGLES, .index_type = INDEX_TYPE_16_BIT, .instance_length = 3u * pattern->triangles,
                .number_of_instances = run->count, .index_offset = pattern->firstIndex * kBroadcomV3D71IndexBytes);
            *triangles += (uint64_t)pattern->triangles * run->count;
        }
        put_command(&list, BRANCH, .address = where->after);
        if (list.full || BroadcomV3D71UnpackedWhat != NULL) {
            return NO;
        }
        // the addresses first, which are the first words of the attributes' records
        if (where->position != NULL) {
            memcpy(where->position, &pointsAt, sizeof(pointsAt));
        }
        if (where->record != NULL) {
            memcpy(where->record, &address, sizeof(address));
        }
        memcpy(where->commands, branch, sizeof(branch));
    }
    return YES;
}

- (BOOL)divide:(NSArray<BroadcomV3D71PatchDraw *> *)draws keeping:(NSMutableArray *)kept triangles:(uint64_t *)triangles
{
    NSMutableSet *seen = [NSMutableSet set];
    BroadcomV3D71Memory *memory = nil; // small draws share a piece
    uint64_t used = 0, all = 0;
    for (BroadcomV3D71PatchDraw *draw in draws) {
        if (draw->mesh != nil) {
            if (![self putMeshes:draw into:&memory used:&used all:&all keeping:kept triangles:triangles]) {
                return NO;
            }
            continue;
        }
        struct BroadcomV3D71Patches patches = draw->patches;
        patches.factors = bytesNow(draw->factors, draw->factorsOffset, &patches.factorBytes, seen);
        patches.patchIndices = bytesNow(draw->patchIndices, draw->patchIndicesOffset, &patches.patchIndexBytes, seen);
        if (draw->indirect != nil) {
            size_t follow;
            MTLDrawPatchIndirectArguments counts;
            memcpy(&counts, bytesNow(draw->indirect, draw->indirectOffset, &follow, seen), sizeof(counts)); // (they are there: it was looked at)
            patches.firstPatch = counts.patchStart;
            patches.patchCount = counts.patchCount;
            patches.baseInstance = counts.baseInstance;
            patches.instances = counts.instanceCount;
        }
        if (draw->patchIndices != nil && patches.patchIndices == NULL) {
            if (patches.patchCount != 0 && patches.instances != 0) {
                [self leftOut:whyUndivided(kBroadcomV3D71LacksPatchIndices)];
            }
            continue;
        }
        struct BroadcomV3D71Divided divided;
        const enum BroadcomV3D71Division how = BroadcomV3D71DividePatches(&patches, &divided);
        if (how == kBroadcomV3D71NoMemoryToDivide) {
            return NO;
        }
        if (how != kBroadcomV3D71Divided) {
            [self leftOut:whyUndivided(how)];
            continue;
        }
        const struct PatchPlace *places = draw->places.bytes;
        const uint32_t count = (uint32_t)(draw->places.length / sizeof(*places));
        // records, points, triangles, and the commands, once for each place
        const uint64_t points = (uint64_t)divided.recordCount * V3DC_PATCH_RECORD_BYTES, indices = points + (uint64_t)divided.pointCount * kBroadcomV3D71PointBytes;
        const uint64_t indexBytes = (uint64_t)divided.indexCount * kBroadcomV3D71IndexBytes, commands = (indices + indexBytes + 31) / 32 * 32;
        const uint64_t commandBytes = count * ((uint64_t)divided.runCount * kBroadcomV3D71RunBytes + V3D71_INDEX_BUFFER_SETUP_length + V3D71_BRANCH_length);
        const uint64_t bytes = (commands + commandBytes + kReadAhead + 31) / 32 * 32;
        BOOL there = YES;
        if (divided.runCount == 0) {
            // nothing to draw, and the places stay as they are
        } else if (commands + commandBytes > kMostPatchBytes) {
            [self leftOut:whyUndivided(kBroadcomV3D71TooManyBytes)];
        } else if (all + bytes > kMostPatchBytesOfJob) {
            [self leftOut:[NSString stringWithFormat:@"the patches of its pass are divided into more than %d MB of points and triangles", kMostPatchBytesOfJob >> 20]];
        } else {
            all += bytes;
            if (memory == nil || memory.length - used < bytes) {
                memory = [BroadcomV3D71Memory memoryForJobWithLength:MAX(bytes, (uint64_t)kPieceBytes) device:_device];
                used = 0;
                [kept addObjectsFromArray:memory != nil ? @[memory] : @[]];
            }
            there = memory != nil;
            if (there && !putPatches(&divided, places, count, (uint8_t *)memory.contents + used, (uint32_t)(memory.gpuAddress + used), points, indices, commands,
                                     commandBytes, triangles)) {
                [self leftOut:BroadcomV3D71Unpacked() ?: @"no room for the commands of its patches"];
            }
            used += bytes;
        }
        BroadcomV3D71FreeDivided(&divided);
        if (!there) {
            return NO;
        }
    }
    return YES;
}

/// The corners of all the primitives that a strip's indices make, one after the other, as a list has them: into `to`, if it is not NULL. How many there are.
/// An index of all ones starts the strip anew.
static uint32_t listOf(const uint8_t *indices, NSUInteger bytes, uint32_t count, NSUInteger each, uint32_t *to)
{
    uint32_t made = 0, run = 0; // of the strip that goes on, how many vertices were there
    uint32_t last[2] = {0, 0};
    for (uint32_t k = 0; k < count; k++) {
        uint32_t index = 0;
        memcpy(&index, indices + k * bytes, bytes);
        if (index == (bytes == 2 ? 0xffff : 0xffffffff)) {
            run = 0;
            continue;
        }
        if (++run >= each) {
            // of every second triangle the last two corners the other way round, as the vertex program has it of a strip without indices
            const BOOL odd = each == 3 && (run & 1) == 0;
            const uint32_t corners[3] = {each == 3 ? last[0] : last[1], odd ? index : each == 3 ? last[1] : index, odd ? last[1] : index};
            if (to != NULL) {
                memcpy(to + made, corners, each * sizeof(uint32_t));
            }
            made += (uint32_t)each;
        }
        last[0] = last[1];
        last[1] = index;
    }
    return made;
}

- (BOOL)unshare:(NSArray<BroadcomV3D71UnsharedDraw *> *)draws keeping:(NSMutableArray *)kept
{
    NSMutableSet *seen = [NSMutableSet set];
    BroadcomV3D71Memory *memory = nil; // small strips share a piece
    uint64_t used = 0, all = 0;
    for (BroadcomV3D71UnsharedDraw *draw in draws) {
        const NSUInteger each = verticesOf(draw->type), indexBytes = draw->indexType == MTLIndexTypeUInt16 ? 2 : 4;
        const BOOL strip = draw->type == MTLPrimitiveTypeTriangleStrip || draw->type == MTLPrimitiveTypeLineStrip;
        MTLDrawIndexedPrimitivesIndirectArguments counts = {.indexCount = draw->count, .instanceCount = draw->instances, .baseInstance = draw->baseInstance};
        if (draw->indirect != nil) {
            size_t follow;
            const uint8_t *from = bytesNow(draw->indirect, draw->indirectOffset, &follow, seen); // (they are there: it was looked at)
            if (draw->indexBuffer != nil) {
                memcpy(&counts, from, sizeof(counts));
            } else {
                MTLDrawPrimitivesIndirectArguments plain;
                memcpy(&plain, from, sizeof(plain));
                counts.indexCount = plain.vertexCount;
                counts.instanceCount = plain.instanceCount;
                counts.baseInstance = plain.baseInstance;
            }
        }
        const uint64_t most = primitivesOf(draw->type, counts.indexCount) * each;
        if (most == 0 || counts.instanceCount == 0) {
            continue;
        }
        if (most > UINT32_MAX) {
            [self leftOut:@"it has more vertices than the GPU counts"];
            continue;
        }
        uint32_t vertices = (uint32_t)most, address = draw->indices;
        if (draw->indexBuffer != nil) {
            const uint64_t offset = draw->indexOffset + (uint64_t)counts.indexStart * indexBytes;
            size_t follow;
            const uint8_t *from = bytesNow(draw->indexBuffer, offset, &follow, seen);
            if (from == NULL || counts.indexCount > follow / indexBytes) {
                [self leftOut:@"its indices go on beyond the end of their buffer"];
                continue;
            }
            address = (uint32_t)(draw->indexBuffer.gpuAddress + offset);
            if (strip) {
                vertices = listOf(from, indexBytes, counts.indexCount, each, NULL);
                const uint64_t bytes = ((uint64_t)vertices * sizeof(uint32_t) + kReadAhead + 31) / 32 * 32;
                if (all + bytes > kMostPatchBytesOfJob) {
                    [self leftOut:[NSString stringWithFormat:@"the lists of its pass's strips, for a fragment function that asks where in its triangle it is, are larger than %d MB",
                                                             kMostPatchBytesOfJob >> 20]];
                    continue;
                }
                all += bytes;
                if (memory == nil || memory.length - used < bytes) {
                    memory = [BroadcomV3D71Memory memoryForJobWithLength:MAX(bytes, (uint64_t)kPieceBytes) device:_device];
                    used = 0;
                    if (memory == nil) {
                        return NO;
                    }
                    [kept addObject:memory];
                }
                address = (uint32_t)(memory.gpuAddress + used);
                listOf(from, indexBytes, counts.indexCount, each, (uint32_t *)(void *)((uint8_t *)memory.contents + used));
                used += bytes;
            }
        }
        *draw->arguments = (MTLDrawPrimitivesIndirectArguments){.vertexCount = vertices, .instanceCount = counts.instanceCount, .baseInstance = counts.baseInstance};
        uint32_t *const *places = draw->addresses.bytes;
        for (NSUInteger i = 0; i < draw->addresses.length / sizeof(*places); i++) {
            memcpy(places[i], &address, sizeof(address));
        }
    }
    return YES;
}

- (BOOL)takesUp:(BroadcomV3D71Job *)job keeping:(NSMutableArray *)kept DIRECT
{
    _bin = _data = (struct List){0};
    _lastCode = nil;
    _kept = kept;
    memset(_keptLately, 0, sizeof(_keptLately));
    [self forgets]; // what the encoder kept until now may be gone
    _sampled = [job.sampled mutableCopy];
    _records = job.records;
    job.renewed = YES;
    _imaged = [job.imaged mutableCopy];
    _imagedSlots = [job.imagedSlots mutableCopy];
    _layerWords = job.layerWords;
    _baseWords = job.baseWords;
    _stored = [job.stored mutableCopy];
    _storedNames = [job.storedNames mutableCopy];
    _storedEarly = [job.storedEarly mutableCopy];
    _vertexWrites = job.vertexWrites;
    _foundNamed = _foundEarly = _foundSpans = _foundSpansYet = NO;
    // of this job, not of one that a barrier made after it
    const struct Spans storedThen = spansIn(job.storedSpans), drawnThen = spansIn(job.drawnSpans);
    _storedSpans.count = _drawnSpans.count = 0;
    _drawnElsewhere = job.drawnElsewhere;
    if (!addSpans(&_storedSpans, &storedThen) || !addSpans(&_drawnSpans, &drawnThen)) {
        _lost = YES;
    }
    return !_lost;
}

/// The memory that its draws write, and that its vertices read, for draws that are made when the job runs
- (void)tellsSpansTo:(BroadcomV3D71Job *)job DIRECT
{
    job.storedSpans = _storedSpans.count != 0 ? [NSData dataWithBytes:_storedSpans.list length:_storedSpans.count * sizeof(struct Span)] : nil;
    job.drawnSpans = _drawnSpans.count != 0 ? [NSData dataWithBytes:_drawnSpans.list length:_drawnSpans.count * sizeof(struct Span)] : nil;
    job.drawnElsewhere = _drawnElsewhere;
}

- (void)handsBackTo:(BroadcomV3D71Job *)job DIRECT
{
    [self sampledBesideStored];
    job.sampled = _sampled;
    job.records = _records;
    _records = nil;
    job.imaged = _imaged;
    job.imagedSlots = _imagedSlots;
    job.layerWords = _layerWords;
    job.baseWords = _baseWords;
    job.stored = _stored;
    job.storedNames = _storedNames;
    job.passMemory = _lentMemory;
    job.storedEarly = _storedEarly;
    job.vertexWrites = _vertexWrites;
    [self tellsSpansTo:job];
    _kept = nil;
    _sampled = nil;
    _imaged = nil;
    _imagedSlots = nil;
    _layerWords = nil;
    _baseWords = nil;
    _stored = _storedEarly = nil;
    _storedNames = nil;
    _vertexWrites = NO;
}

/// Without those that were found by addresses which draws follow
static void leaveFound(struct Spans *spans)
{
    uint32_t left = 0;
    for (uint32_t k = 0; k < spans->count; k++) {
        if (!spans->list[k].found) {
            spans->list[left++] = spans->list[k];
        }
    }
    spans->count = left;
}

/// NO: there is no memory, and the pass is lost
static BOOL addSpan(BroadcomV3D71RenderCommandEncoder *self, struct Spans *all, struct Span span)
{
    if (!spanKnown(all, span) && !addSpans(all, &(struct Spans){.list = &span, .count = 1})) {
        self->_lost = YES;
    }
    return !self->_lost;
}

/// An address or a texture's number is another now, in a part of a parallel pass that has a barrier which it may matter for. The part is in one job
- (void)movedBehind DIRECT
{
    NSString *why = @"not written: an address or a texture out of a buffer that is another than when it was encoded, for a barrier in an encoder of a parallel encoder";
    [_device say:why];
    [_buffer ?: _ranIn lacks:why];
}

- (BOOL)follow:(NSData *)followed ofJob:(BroadcomV3D71Job *)job keeping:(NSMutableArray *)kept
{
    const struct Followed *const list = followed.bytes;
    const NSUInteger count = followed.length / sizeof(*list);
    NSMutableSet *seen = [NSMutableSet set];
    __unsafe_unretained BroadcomV3D71Buffer *last = nil;
    BOOL same = YES;
    for (NSUInteger k = 0; k < count; k++) {
        if (list[k].in != last) {
            last = list[k].in;
            if (![seen containsObject:last]) {
                [seen addObject:last];
                [last.memory syncWritten:YES]; // what the jobs before this one wrote is there
            }
        }
        // (what was nobody's may be somebody's by now by the same address: a buffer that was made since the encoding, in the place of one that had gone)
        same = same && memcmp(list[k].at, &list[k].address, sizeof(uint32_t)) == 0 && (list[k].span.last != 0 || list[k].address == 0 || !list[k].stores);
    }
    if (same) { // nearly always
        return YES;
    }
    if (![self takesUp:job keeping:kept]) {
        return NO;
    }
    // What was found by those that are there no more does not count: with two buffers that change places the pass would read what it writes
    leaveFound(&_storedSpans);
    leaveFound(&_drawnSpans);
    __attribute__((cleanup(freeAll))) struct Spans stored = {0}, drawn = {0}; // what is new
    __attribute__((cleanup(freeAll))) struct Spans shown = {0};               // and what fragments behind a barrier go to now, in a part
    BOOL elsewhere = NO, moved = NO;
    for (NSUInteger k = 0; k < count && !_lost; k++) {
        const struct Followed *one = &list[k];
        uint32_t address;
        memcpy(&address, one->at, sizeof(address));
        const BOOL other = address != one->address;
        if (one->shown) {
            struct Span span = {0};
            NSArray<BroadcomV3D71Buffer *> *which = nil;
            if (other && one->behind && address != 0) { // it matters if it is what the pass writes, or may be
                if (memoryAt(self, address, 0, &span, &which)) {
                    addSpan(self, &shown, span);
                } else {
                    moved = YES;
                }
            }
            continue;
        }
        moved |= other && one->behind && one->stores; // (what vertices read is looked at below, with a barrier or without)
        if (address == 0) {
            continue; // nobody's memory, and by now it stays so
        }
        if (!other && one->span.last != 0) {
            addSpan(self, one->stores ? &_storedSpans : &_drawnSpans, one->span);
            continue;
        }
        if (_namedUntil != one->until) {
            _namedUntil = one->until;
            _foundNamed = _foundEarly = _foundSpans = _foundSpansYet = NO;
        }
        struct Span span = {0};
        NSArray<BroadcomV3D71Buffer *> *which = nil;
        if ((other || one->stores) && memoryAt(self, address, one->stores, &span, &which)) {
            storesInto(self, which, one->stores, (uint32_t)k);
            addSpan(self, one->stores ? &stored : &drawn, span);
        } else if (!one->stores) {
            elsewhere |= other;
        } else { // as in keepsApart:
            struct Spans named = {0};
            struct Span *all = _foundSpans ? NULL : foundSpans(self, &named, NO, &named.count);
            for (uint32_t i = 0; all != NULL && i < named.count; i++) {
                addSpan(self, &stored, all[i]);
            }
            _foundSpans |= all != NULL;
            free(all);
            if (_foundSpans) {
                storesFound(self, one->stores == MTLRenderStageVertex);
            }
        }
    }
    if (!_lost && (spansMeet(&stored, &drawn) || spansMeet(&stored, &_drawnSpans) || spansMeet(&drawn, &_storedSpans)
                   || ((elsewhere || _drawnElsewhere) && stored.count != 0 && verticesFind(self, &stored))
                   || (elsewhere && _storedSpans.count != 0 && verticesFind(self, &_storedSpans)))) {
        [self readsStored];
    }
    if (moved || spansMeet(&shown, &stored) || spansMeet(&shown, &_storedSpans)) {
        [self movedBehind];
    }
    _drawnElsewhere |= elsewhere;
    _lost = _lost || !addSpans(&_storedSpans, &stored) || !addSpans(&_drawnSpans, &drawn);
    [self handsBackTo:job];
    return !_lost;
}

- (BOOL)renew:(NSArray<BroadcomV3D71KeyedDraw *> *)draws ofJob:(BroadcomV3D71Job *)job keeping:(NSMutableArray *)kept
{
    BOOL begun = NO;
    for (BroadcomV3D71KeyedDraw *draw in draws) {
        const BOOL stored = keysMeet(draw->pipeline.keys, draw->vertexBuffers, draw->fragmentBuffers, job.stored);
        if (stored && draw->pipeline.keys->size > kBroadcomV3D71MostWhole) {
            [self leftOut:kGoesByStored];
            leave(draw->names, draw->after);
            continue;
        }
        if (BroadcomV3D71NumbersMeet(draw->numbers, job.stored)) {
            NSString *why = @"not written: a texture out of an argument buffer that the same pass writes, with no barrier between them";
            [_device say:why];
            [_buffer ?: _ranIn lacks:why];
            leave(draw->names, draw->after);
            continue;
        }
        const BOOL sameTextures = BroadcomV3D71NumbersHold(draw->numbers);
        if (!stored && draw->code != nil && sameTextures && holdsStill(draw) && (draw->known == nil || numbersHold(draw, job.stored))) {
            draw->same = YES;
            continue;
        }
        if (!sameTextures && draw->behind) {
            [self movedBehind];
        }
        if (!begun) {
            // the encoder has ended: from here on it writes for these draws alone, into memory of their own
            begun = YES;
            if (![self takesUp:job keeping:kept]) {
                break;
            }
        }
        _viewportIndex = draw->viewport;
        _viewportCount = draw->viewports;
        _view = draw->view;
        _viewCount = draw->viewCount;
        memcpy(_views, draw->views, sizeof(_views));
        _baseVertex = draw->baseVertex;
        _baseFrom = draw->baseFrom;
        _baseAt = draw->baseAt;
        _part = draw->part;
        _stencilWord = draw->stencilWord;
        _unshared = draw->unshared;
        if (_namedUntil != draw->namedUntil) {
            _namedUntil = draw->namedUntil;
            _foundNamed = _foundEarly = _foundSpans = _foundSpansYet = NO;
        }
        [self takePipeline:draw->pipeline];
        struct BroadcomV3D71Textures *const textures[2] = {&_vertexTextures, &_fragmentTextures};
        putTables(draw, _vertexBuffers, _fragmentBuffers, textures);
        [self forgetsWhatIsBound];
        _apartOf = NULL;
        memcpy(_vertexStrides, draw->vertexStrides, sizeof(draw->vertexStrides));
        memcpy(_blendColour, draw->blendColour, sizeof(_blendColour));
        _alphaReference = draw->alphaReference;
        NSData *contents = !stored && draw->contents != nil ? contentsOf(_variants, _pipeline.keys, _vertexBuffers, _fragmentBuffers) : nil;
        const struct BroadcomV3D71Drawing *drawing = [self programsFor:contents type:draw->type];
        const struct v3dc_pipeline *programs = drawing != NULL ? drawing->programs : NULL;
        if (programs != NULL && drawing->codeMemory == draw->code && sameTextures) {
            draw->same = YES;
            continue;
        }
        if (programs != NULL && draw->viewport != 0 && !programs->writes_viewport) {
            // the draw was made for each viewport because nobody knew yet whether its function chooses one: it is in the first alone
            leave(draw->names, draw->after);
            continue;
        }
        if (programs != NULL && (![self roomForData:recordBytes(programs)] || ![self roomForBinning])) {
            break;
        }
        _patch = draw->patch;
        struct PatchPlace patchPlace = {0};
        const uint32_t record = programs == NULL ? 0 : draw->patch == nil ? [self recordOf:drawing type:draw->type scale:draw->scale]
            : [self recordOfPatches:drawing scale:draw->scale place:&patchPlace];
        if (record == 0) {
            [self leftOutWithout:drawing];
            leave(draw->names, draw->after);
            continue;
        }
        NSString *why = whyNotThere(&_pass, drawing); // (what a program does for each sample is known only now)
        if (why == nil && (drawing->touches & _pass.dropped) != 0) { // the keys of its function came out of a file that says less than is true
            why = @"its program reads or gives a colour that its functions were said not to touch, and that its pass has left out";
        }
        if (why != nil) {
            [self leftOut:why];
            leave(draw->names, draw->after);
            continue;
        }
        if (draw->patch == nil ? ![self keepsIndices:indicesRead(self) apart:drawing type:draw->type pixels:draw->pixels]
                               : ![self keepsPatch:draw->patch apart:drawing pixels:draw->pixels]) {
            leave(draw->names, draw->after);
            continue;
        }
        // What names the new programs, the same vertices, and back to what follows the draw, which finds the varyings as it was told
        struct List *l = &_bin;
        const uint32_t start = here(l, 1);
        BroadcomV3D71BeginPacking();
        const struct Varyings varyings = varyingsOf(programs);
        const BOOL others = memcmp(&varyings, &draw->varyings, sizeof(varyings)) != 0;
        if (others) {
            putVaryings(l, &varyings);
        }
        putNames(l, programs, record);
        patchPlace.commands = l->bytes + l->used;
        place(l, draw->names + kNamesBytes, draw->verticesBytes);
        patchPlace.after = here(l, 1);
        if (others) {
            putVaryings(l, &draw->varyings);
        }
        put_command(l, BRANCH, .address = draw->after);
        if (_bin.full || _data.full) {
            _lost = YES; // which the sizes above should not let happen
            break;
        }
        const BOOL back = takesBack(self, l, start - l->address);
        leave(draw->names, back ? draw->after : start);
        if (draw->patch != nil && !back) {
            ((struct PatchPlace *)draw->patch->places.mutableBytes)[draw->place] = patchPlace; // here from now on
        }
    }
    _unshared = nil;
    if (begun) {
        [self handsBackTo:job];
    }
    return !_lost;
}

- (void)drawPrimitives:(MTLPrimitiveType)type vertexStart:(NSUInteger)start vertexCount:(NSUInteger)count
{
    draws(self, type, start, count, 1, nil, 0, 0, 0, 0, nil, 0);
}

- (void)drawPrimitives:(MTLPrimitiveType)type vertexStart:(NSUInteger)start vertexCount:(NSUInteger)count instanceCount:(NSUInteger)instances
{
    draws(self, type, start, count, instances, nil, 0, 0, 0, 0, nil, 0);
}

- (void)drawPrimitives:(MTLPrimitiveType)type vertexStart:(NSUInteger)start vertexCount:(NSUInteger)count instanceCount:(NSUInteger)instances
          baseInstance:(NSUInteger)baseInstance
{
    draws(self, type, start, count, instances, nil, 0, 0, 0, baseInstance, nil, 0);
}

- (void)drawIndexedPrimitives:(MTLPrimitiveType)type indexCount:(NSUInteger)count indexType:(MTLIndexType)indexType
                  indexBuffer:(id<MTLBuffer>)buffer indexBufferOffset:(NSUInteger)offset
{
    draws(self, type, 0, count, 1, buffer, indexType, offset, 0, 0, nil, 0);
}

- (void)drawIndexedPrimitives:(MTLPrimitiveType)type indexCount:(NSUInteger)count indexType:(MTLIndexType)indexType
                  indexBuffer:(id<MTLBuffer>)buffer indexBufferOffset:(NSUInteger)offset instanceCount:(NSUInteger)instances
{
    draws(self, type, 0, count, instances, buffer, indexType, offset, 0, 0, nil, 0);
}

- (void)drawIndexedPrimitives:(MTLPrimitiveType)type indexCount:(NSUInteger)count indexType:(MTLIndexType)indexType
                  indexBuffer:(id<MTLBuffer>)buffer indexBufferOffset:(NSUInteger)offset instanceCount:(NSUInteger)instances
                   baseVertex:(NSInteger)baseVertex baseInstance:(NSUInteger)baseInstance
{
    draws(self, type, 0, count, instances, buffer, indexType, offset, baseVertex, baseInstance, nil, 0);
}

- (void)drawPrimitives:(MTLPrimitiveType)type indirectBuffer:(id<MTLBuffer>)buffer indirectBufferOffset:(NSUInteger)offset
{
    if (![(id)buffer isKindOfClass:[BroadcomV3D71Buffer class]] || offset + sizeof(MTLDrawPrimitivesIndirectArguments) > buffer.length) {
        [self leftOut:@"an indirect draw's buffer is too short, or none"];
        return;
    }
    draws(self, type, 0, 1, 1, nil, 0, 0, 0, 0, buffer, offset);
}

- (void)drawIndexedPrimitives:(MTLPrimitiveType)type indexType:(MTLIndexType)indexType indexBuffer:(id<MTLBuffer>)indices
            indexBufferOffset:(NSUInteger)indexOffset indirectBuffer:(id<MTLBuffer>)buffer indirectBufferOffset:(NSUInteger)offset
{
    if (![(id)buffer isKindOfClass:[BroadcomV3D71Buffer class]] || offset + sizeof(MTLDrawIndexedPrimitivesIndirectArguments) > buffer.length
        || indexOffset >= indices.length) {
        [self leftOut:@"an indirect draw's buffer or its indices are too short, or none"];
        return;
    }
    draws(self, type, 0, 1, 1, indices, indexType, indexOffset, 0, 0, buffer, offset);
}

#pragma mark The pass's jobs

/// What was drawn since the pass began, or began again, as a job. The encoder has none of it any more. Nil: there was no memory.
- (BroadcomV3D71Job *)jobDrawing:(struct Pass *)pass written:(NSArray *)written
{
    uint32_t binEnd = _binStart;
    if (_draws) {
        _bin.limit += kBinReserve - kReadAhead; // room that was kept for a branch
        put_command(&_bin, FLUSH);
        binEnd = here(&_bin, 1);
    }
    [self sampledBesideStored];
    NSArray *copied = _copied;
    for (uint32_t i = 0; _sampled != nil && i < pass->targets; i++) {
        // An attachment that is sampled after a barrier: its copy stays as the draws before that left it, and is made anew when it is
        // sampled next. The same without anything before it: the GPU draws tile after tile, and a tile would find in the copy what later draws have put into the tiles before it. But a texture of
        // several levels or slices, which may be sampled where nothing is drawn, counts there only if it is seen by a view of that one level and slice
        BroadcomV3D71Texture *texture = pass->colours[i].storesCopy ? (BroadcomV3D71Texture *)_descriptor.colorAttachments[i].texture : nil;
        for (BroadcomV3D71Texture *sampled in texture != nil ? _sampled : nil) {
            if ([sampled isJustLevel:_descriptor.colorAttachments[i].level slice:_descriptor.colorAttachments[i].slice of:texture] || (_again && (sampled == texture || BroadcomV3D71Overlap(sampled, texture)))) {
                pass->colours[i].storesCopy = NO;
                NSMutableArray *others = [copied mutableCopy];
                [others removeObjectIdenticalTo:texture];
                copied = others;
                break;
            }
        }
    }
    struct Pass words;
    if (!_draws && clearsWords(pass, &words)) {
        pass = &words;
    }
    BroadcomV3D71Job *job = _lost || _bin.full ? nil : [[BroadcomV3D71Job alloc] initWithDevice:_device pass:pass keeping:_kept
                                                                                         binStart:_binStart binEnd:binEnd head:_frameAt];
    job.sampled = _sampled;
    job.written = written;
    job.copied = copied;
    job.edges = _edges;
    job.attachments = _descriptor;
    job.afresh = _afresh;
    job.imaged = _imaged;
    job.imagedSlots = _imagedSlots;
    job.stored = _stored;
    job.storedNames = _storedNames;
    job.passMemory = _lentMemory;
    job.vertexWrites = _vertexWrites;
    if (_visibilitySlots.count != 0) {
        job.cleared = @[_visibility, [_visibilitySlots copy]];
        job.counters = _counters != nil ? [@[_counters] arrayByAddingObjectsFromArray:_partsCounters ?: @[]] : [_partsCounters copy];
        job.accumulates = _descriptor.visibilityResultType == MTLVisibilityResultTypeAccumulate;
        NSMutableIndexSet *anew = [_visibilitySlots mutableCopy], *goesOn = [_visibilitySlots mutableCopy];
        [anew removeIndexes:_counted ?: [NSIndexSet indexSet]];
        [goesOn removeIndexes:anew];
        job.goesOn = goesOn;
    }
    job.notes = _notes;
    if (_told != nil && job != nil) {
        BroadcomV3D71ToldJob *told = [BroadcomV3D71ToldJob new];
        told->encoderBegan = _encodedFrom;
        told->encoderEnded = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        told->draws = _told;
        told->late = (uint32_t)(_keyed.count + _patches.count + _unsharedDraws.count + _lists.count + _followed.count);
        job.told = told;
        _told = [NSMutableArray array];
        _encodedFrom = told->encoderEnded;
    }
    // (a list of commands draws what is not known before the job runs, and may read the tiles)
    if (_reaches != nil && _lists == nil) {
        job.reaches = _reaches;
        job.reachesAll = _reaches.length == _drawsPut * sizeof(struct BroadcomV3D71Reach);
        job.clips = _clipCount <= kMostReaches ? [NSData dataWithBytes:_clips length:_clipCount * sizeof(_clips[0])] : nil;
        if (_putCount != 0 && !_putsLack) {
            _puts[_putCount - 1].unknown |= _drawsPut != _drawsKnown;
            _puts[_putCount - 1].ends = YES;
            job.puts = [NSData dataWithBytes:_puts length:_putCount * sizeof(_puts[0])];
            job.putSamples = _putCount == _drawsPut && !_samplesLack ? _putSamples : nil;
        }
    }
    _putCount = 0;
    _putSamples = nil;
    _samplesLack = NO;
    _putsLack = NO;
    _drawsKnown = 0;
    _reaches = nil;
    job.looking = _looking;
    job.looksAll = _lists == nil && _lookedAt != 0 && _lookedAt == _drawsPut;
    // (as many were looked at as there were from the first on that sampled such a picture: a part of a parallel pass, for one, has not told of its draws)
    job.looksWhereDrawn = _looksWhereDrawn && _lookedAt == _drawsPut - _drawsBefore;
    job.sampledBefore = _sampledBefore;
    job.drawnAtOnce = _lists == nil && _patches == nil && _unsharedDraws == nil && _followed.count == 0 && _meshJobs == nil && _lentMemory == nil;
    job.tail = binEnd != _binStart && !_bin.full ? _bin.bytes + _bin.used - V3D71_FLUSH_length : NULL;
    job.records = _records;
    _records = nil;
    [_buffer drawsInto:pass of:_descriptor];
    _looking = nil;
    _lookedAt = 0;
    _looksWhereDrawn = NO;
    _sampledAsked = _sampledBefore = 0;
    _drawsBefore = 0;
    _clipCount = 0;
    _drawsPut = 0;
    _readsTile = NO;
    job.baseWords = _baseWords;
    if (_patches != nil) {
        job.patches = _patches;
        job.encoder = self;
    }
    if (_unsharedDraws != nil) {
        job.unshared = _unsharedDraws;
        job.encoder = self;
    }
    if (_keyed.count != 0) {
        job.keyed = _keyed;
        job.encoder = self;
        [self tellsSpansTo:job];
    }
    if (_lists != nil) {
        job.listed = _lists;
        job.encoder = self;
        job.storedEarly = _storedEarly;
        [self tellsSpansTo:job];
    }
    if (_followed.count != 0) {
        job.followed = [NSData dataWithBytesNoCopy:_followed.list length:_followed.count * sizeof(struct Followed) freeWhenDone:YES];
        _followed = (struct FollowedList){0};
        job.encoder = self;
        job.storedEarly = _storedEarly;
        [self tellsSpansTo:job];
    }
    _storesFollowed = _imagesFollowed = _samplesFollowed = NO;
    if (_pass.layers > 1) {
        job.layerWords = _layerWords;
        job.layers = [self layersOf:pass];
        if (job.layers == nil) {
            job = nil;
        }
    }
    _sampled = nil;
    _imaged = nil;
    _imagedSlots = nil;
    _stored = _storedEarly = nil;
    _storedNames = nil;
    _vertexWrites = NO;
    _keyed = nil;
    _patches = nil;
    _unsharedDraws = nil;
    _lists = nil;
    _listsWrite = NO;
    return job;
}

/// What the pass does with each of its layers (struct Pass). Nil: some attachment has not so many.
- (NSData *)layersOf:(const struct Pass *)pass
{
    NSMutableData *layers = [NSMutableData dataWithLength:pass->layers * sizeof(struct Pass)];
    for (uint32_t k = 0; k < pass->layers; k++) {
        if (!passOfLayer(_descriptor, pass, k, (struct Pass *)layers.mutableBytes + k)) {
            return nil;
        }
    }
    return layers;
}

/// Colour attachments that have no memory of their own, and that no draw of the pass writes or reads, are left out before the job is made. Core Animation gives its passes one or two of them, for
/// the few draws that need them; with 8 bytes more for each pixel the GPU's tiles are half as large, and each is cleared after each tile. Only a pass whose draws are all known now. The start of
/// the binner's list has the size of the tiles, and is written anew; nothing else that is written by now goes by it.
/// One that is written and never read stays: the programs give a colour for it, and what the GPU does with one for a target that is not there is not known (Mesa makes no such program).
- (void)dropsIdleColours
{
    static BOOL never;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        never = !BroadcomV3D71IsOn("V3DIDLE", "v3didle=0"); // for tests, and to compare
    });
    if (never || _lost || !_draws || _again || _binHead == NULL || _bin.full || _edges != nil || _lists != nil || _patches != nil || _unsharedDraws != nil || _followed.count != 0
        || _pass.dataBytes != 0 || _pass.layers > 1 || _imaged != nil) {
        return;
    }
    struct Pass pass = _pass;
    uint32_t bytes = 0;
    pass.targets = 0;
    for (uint32_t i = 0; i < _pass.targets; i++) {
        struct Colour *c = &pass.colours[i];
        if (c->target == NULL) {
            continue;
        }
        const BOOL own = ![(BroadcomV3D71Texture *)_descriptor.colorAttachments[i].texture memoryless];
        if (!own && !c->loads && !c->stores && !c->storesCopy && !c->isAlpha && !c->isData && !BroadcomV3D71HasPlanes(c->target->format) && _descriptor.colorAttachments[i].resolveTexture == nil
            && (_pass.given >> i & 1) == 0) {
            *c = (struct Colour){0};
            pass.dropped |= 1u << i;
            continue;
        }
        bytes += 4 * c->target->words;
        pass.targets = i + 1;
    }
    if (pass.dropped == 0) {
        return;
    }
    pass.targets = MAX(pass.targets, 1u); // as when a pass begins
    tileSize(MAX(bytes, 4u), pass.samples4, &pass.tileWidth, &pass.tileHeight);
    struct List head = {.bytes = _binHead, .limit = kStartBytes}; // its packets are there already, as many bytes
    BroadcomV3D71BeginPacking();
    startBinning(&head, &pass);
    _pass = pass;
}

- (void)endEncoding
{
    BROADCOMV3D71_OWN_CALL;
    if (!_ended && !_isPart) {
        _ended = YES;
        [self dropsIdleColours];
        NSString *failed = @"There was no memory for a render pass's lists.";
        NSData *byHand = [self resolvesByHand];
        if (byHand == nil) {
            _lost = YES;
            failed = @"The samples of a render pass cannot be resolved after it.";
        } else if (_pass.layers > 1 && [self layersOf:&_pass] == nil) {
            // the others were looked at when the pass began
            failed = @"A resolve that was asked for late is into a texture of fewer layers than its render pass.";
        }
        BroadcomV3D71Job *job = [self jobDrawing:&_pass written:_written];
        job.byHand = byHand;
        [_buffer add:job orFailure:job != nil ? nil : failure(MTLCommandBufferErrorOutOfMemory, failed)];
        _kept = nil;
    }
    // The parts of a parallel pass end on their threads, and the base class puts something of each into an array of the command buffer
    // that they share, if the program wants to know what became of its encoders
    BroadcomV3D71CommandBuffer *buffer = _buffer;
    @synchronized(buffer.guard) {
        [super endEncoding];
    }
    if (_ended) {
        _ranIn = _buffer;
        _buffer = nil; // which has the job, and the job may have this encoder
    }
}

@end

#pragma clang diagnostic pop
