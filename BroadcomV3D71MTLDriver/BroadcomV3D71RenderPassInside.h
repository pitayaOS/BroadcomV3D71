// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71RenderPassInside.h
//  BroadcomV3D71MTLDriver
//
//  The inside of a render pass: the lists that are written for the GPU, what a pass and a draw are made of, and what the encoder keeps. For
//  BroadcomV3D71RenderPass.m and the files with more of the encoder's methods (categories of it), which nobody else needs.
//

#pragma once
#import "BroadcomV3D71RenderPass.h"
#import "BroadcomV3D71Arguments.h"
#import "BroadcomV3D71CommandQueue.h"
#import "BroadcomV3D71Buffer.h"
#import "BroadcomV3D71Compiler.h"
#include "BroadcomV3D71Covered.h"
#include "BroadcomV3D71Hidden.h"
#import "BroadcomV3D71Drawn.h"
#import "BroadcomV3D71Heap.h"
#import "BroadcomV3D71KnownDraws.h"
#import "BroadcomV3D71Mesh.h"
#import "BroadcomV3D71Pixels.h"
#import "BroadcomV3D71States.h"
#import "BroadcomV3D71Tessellation.h"
#import "BroadcomV3D71Told.h"
#import "BroadcomV3D71Texture.h"
#import <os/lock.h>
#import <stdatomic.h>

// put_command() and put_record(), over Mesa's packers. They write with place(), below.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunused-function"
#include "packets.h"

/// Metal's own array: the descriptor at a place if the program set one there, or nil
@protocol GivenAttachments
- (MTLRenderPassColorAttachmentDescriptor *)_descriptorAtIndex:(NSUInteger)index;
@end
#pragma clang diagnostic pop

enum {
    kListsBytes = 16384,     // the two lists, and what they refer to: the start of a job's memory
    kReadAhead = 1024,       // the GPU reads a list that much past its end
    kTileStateBytes = 256,   // the binner's, for each tile
    kTileListsFirst = 128,   // what the binner takes for each tile's list at first, and then for each piece more
    kTileListsMore = 64,
    kMostSupertiles = 256,   // the renderer is told groups of tiles, and no more groups than that
    kMostTilesOfKext = 16384, // of a pass whose empty tiles the kext is to leave out: one of more it refuses, the whole job (V3DTiles::kMostTiles)
    // What is drawn is written as the program says it, into pieces of memory that are taken as they fill:
    kPieceBytes = 128 * 1024, // a piece, of which the first is shared by the two kinds below
    kFirstBinBytes = 32 * 1024, // of the first piece, for the binner's list: the rest is for what the list refers to
    kBinReserve = V3D71_BRANCH_length + kReadAhead, // the end of a piece of the binner's list: the way to the next, and read ahead
    kDrawBinBytes = 512,     // more than the binner's commands of one draw with all its state
    kTileListsDrawn = 512 * 1024, // more memory for the tiles' lists when something is drawn. The kext has 8 MiB for those that need more,
    kTileListsAgain = 32 << 20,   // and for a pass that needs more than that, the triangles are sorted again with so much,
    kTileListsMost = 128 << 20,   // and at last with this
    kTileListsOfKext = 8 << 20,
    kMostPatchBytes = 64 << 20, // for the points, triangles, records and commands that a draw of patches is divided into
    kMostPatchBytesOfJob = 256 << 20, // and for all such draws of a job, which has them until it ends: a Pi may have only 4 GB for all programs
};

/// What the numbers of a format are, for a clear colour, which the GPU takes as it holds them in a tile
enum Numbers {
    kFloats,        // any
    kUnit,          // 0 to 1
    kUnitCurved,    // the same, but light, which is held with sRGB's curve: the program puts it on (v3dc_targets.curved)
    kAlphaOnly,     // 0 to 1, one channel, which is alpha: held as red (the compiler's v3dc_targets.alpha)
    kUnsigned,      // integers
    kSigned,
    kUnsigned1010102, // integers of 10, 10, 10 and 2 bits, held in 16 each
    kUnitAsInteger, // 0 to 1, held as an integer of 16 bits
    kSignedUnitAsInteger, // -1 to 1, held as an integer of 8 or 16 bits with a sign
    kSharedExponent, // three floats with one exponent, held as the word that they are: the program packs them (v3dc_targets.shared)
};

/// How the GPU holds a pixel while it draws a tile, and how it stores and loads the picture
struct Target {
    MTLPixelFormat format;
    uint8_t stored;   // V3D71_Output_Image_Format: the pixels in memory
    uint8_t held;     // V3D71_Internal_Type: the pixels of a tile
    uint8_t words;    // of 32 bits, for a pixel of a tile: 1, 2 or 4
    BOOL swaps;       // red and blue change places on the way to memory
    uint8_t numbers;  // enum Numbers
};

/// A list that is written: bytes in the program's memory, which the GPU has at `address`
struct List {
    uint8_t *bytes;
    uint32_t used, limit;
    uint32_t address;
    BOOL full;
};

static inline void place(struct List *list, const void *bytes, uint32_t count)
{
    if (list->full || count > list->limit - list->used) {
        list->full = YES;
        return;
    }
    memcpy(list->bytes + list->used, bytes, count);
    list->used += count;
}

/// Of a few words, as nearly all that a draw writes is: a loop is shorter than the call that copies memory of any length
static inline void copyWords(uint32_t *to, const uint32_t *from, uint32_t count)
{
    uint32_t i = 0;
    for (; i + 4 <= count; i += 4) {
        memcpy(to + i, from + i, 16);
    }
    for (; i < count; i++) {
        to[i] = from[i];
    }
}

/// The same as place() of `count` words. The list is at a multiple of 4
static inline void placeWords(struct List *list, const uint32_t *words, uint32_t count)
{
    if (list->full || count * 4 > list->limit - list->used) {
        list->full = YES;
        return;
    }
    copyWords((uint32_t *)(void *)(list->bytes + list->used), words, count);
    list->used += count * 4;
}

/// The GPU's address of what is written next, which starts at a multiple of `alignment`
static inline uint32_t here(struct List *list, uint32_t alignment)
{
    const uint32_t at = (list->used + alignment - 1) / alignment * alignment;
    if (at > list->limit) {
        list->full = YES;
    } else {
        list->used = at;
    }
    return list->address + list->used;
}

enum { kMostColours = 8 }; // V3D 7.1's render targets
enum { kMostViewports = 16, kMostLayers = 2048 }; // Metal's

/// A colour attachment of a pass
struct Colour {
    const struct Target *target;          // NULL: the pass has no attachment at this place
    BOOL isAlpha;                         // no attachment of the program's: the alpha of the one V3DC_ALPHA_PLACE before
    BOOL isData;                          // nor of anybody's: 16 bytes of what functions keep for each pixel of the tile. In no memory, unless the pass is cut in two
    struct BroadcomV3D71Picture picture;  // in blocks if it has four samples
    BOOL loads, stores;
    BOOL resolves;                        // the mix of the four samples of each pixel is stored into `resolved` as well
    BOOL mixes;                           // the same, but the CPU mixes them when the job is done (struct ByHand)
    struct BroadcomV3D71Picture resolved;
    BOOL flips, resolvedFlips;            // the pass's first line is the last of the picture, and of its copy; or of the resolved one
    uint32_t clear[4];
    // stored again into the texture's copy for sampling, in its own order, so that the CPU need not make it anew
    BOOL storesCopy;
    uint64_t copyAddress;
    uint8_t copyFormat;
    uint32_t copyHeight, copyBytes;
    uint64_t copyStride;                  // from one layer of a pass of several to the next, there (or in the picture, of `isData`)
};

/// The depth and the stencil of a pass. The GPU has them in a tile in any case: without an attachment they are not loaded or stored.
struct DepthStencil {
    uint8_t internal;                     // V3D_INTERNAL_TYPE_DEPTH_
    uint8_t depthFormat;                  // V3D_OUTPUT_IMAGE_FORMAT_D32F, D24S8 or D16; D24S8 holds the stencil too
    struct BroadcomV3D71Picture depth, stencil; // address 0: none
    BOOL loadsDepth, storesDepth, loadsStencil, storesStencil;
    BOOL resolvesDepth, resolvesStencil;  // the first of a pixel's four samples is stored into these as well
    BOOL choosesDepth, choosesStencil;    // the nearest or the farthest is, or the stencil that goes with it: by the CPU (struct ByHand)
    struct BroadcomV3D71Picture resolvedDepth, resolvedStencil;
    float clearDepth;
    uint32_t clearStencil;
};

/// What a pass draws into, and what it does with it before and after
struct Pass {
    struct Colour colours[kMostColours];
    uint32_t targets;                     // the GPU's render targets: up to the last colour attachment, at least one
    uint32_t dataBytes;                   // that functions may keep for each pixel of a tile (Colour.isData); 0: none. A function that has more is not for this pass
    struct DepthStencil zs;
    uint32_t width, height;               // of the pictures: the smallest of the attachments'
    BOOL samples4;
    BOOL middle;      // the samples of a pixel are wanted all in its middle
    BOOL elsewhere;   // or at places where the GPU has none: nothing is drawn
    BOOL samples2;                       // the program's: two of the GPU's four are one of them
    uint32_t layers;                      // that the pass draws into: 1, or the descriptor's renderTargetArrayLength
    uint32_t tileWidth, tileHeight;
    BOOL halves;                          // tiles of half that size: while one is stored the GPU draws into the other half of its memory (inHalves())
    // The tiles that the program knows, which are not the GPU's: its functions of tiles, and what fragments ask of theirs, go by these. (All that they say is worked out from a
    // pixel's place.) As the descriptor says it, or 32 x 32; 0: of a size that Metal does not have, and a function that asks is not drawn with
    uint32_t metalWidth, metalHeight;
    // the pixels that draws may write: what their clip windows have between them. Right 0: there was no draw
    uint32_t left, top, right, bottom;
    // Pixels that the depth test refuses need no program: the GPU can try them before (its early test), with depths that it keeps for
    // that and that go one way in a pass, down or up. Whether a draw gains from it, and the way of the first that has one.
    BOOL early;
    // What the draws had: four bits for each colour attachment of which one writes that part; the attachments that some program gives a colour for or may read in the tile,
    // and all if one's are not known; how many draws there were (for V3DPERF), and the attachments that were left out as nothing touched them (dropsIdleColours)
    uint32_t written, given, draws, dropped;
    enum { kNoWay, kNearer, kFarther } way;
};

/// Lines of a pass's pictures: those of the tiles that a job's lists name, by whole tiles. The kext leaves out some of these tiles, and adds none
struct TileRows {
    uint32_t first, end;
};
/// And where they are for the GPU
struct Bytes {
    uint64_t first, end;
};

/// A picture whose copy for sampling lacks some of its cells
@interface BroadcomV3D71Tracked : NSObject {
@public
    BroadcomV3D71Texture *texture;
    BOOL asked;                           // the pass stores into the copy because somebody reads it in the same command buffer
}
@end
/// Which cells of a copy a job reads
@interface BroadcomV3D71Asks : NSObject {
@public
    __unsafe_unretained BroadcomV3D71Copy *copy;
    int how;                              // 1: `cells`; 0: nothing; -1: it is not known, and `why` says why
    NSString *why;
    struct BroadcomV3D71Cells cells;
}
@end

/// A record that a pass's draws have of a texture, and what was put there: a pass that waits gets another address when the copy is written again
struct TextureRecord {
    uint8_t *at;
    __unsafe_unretained BroadcomV3D71Texture *texture; // which the pass keeps
    struct BroadcomV3D71Sampled sampled;
    BOOL compared;
};

/// Of RenderPass.m, for passes that are drawn together
void BroadcomV3D71StartBinning(struct List *list, const struct Pass *pass);
uint32_t BroadcomV3D71StartBytes(void);
/// The texture's copy for sampling as it is now, for a colour that had none when its pass was encoded. Nil: there is none, or nothing samples it
BroadcomV3D71Memory *BroadcomV3D71CopyNow(BroadcomV3D71Texture *texture, struct Colour *c);
void BroadcomV3D71TileSize(uint32_t colourBytes, BOOL samples4, uint32_t *width, uint32_t *height);
void BroadcomV3D71BinnerBytes(uint32_t tiles, uint32_t *state, uint32_t *lists);
/// How many bytes such a pass needed for its tiles' lists lately, when so many were too few that it was sorted again; or 0
uint32_t BroadcomV3D71LongLists(const struct Pass *pass, uint32_t listBytes);
/// How many cells the GPU draws in a frame of so many tiles to have these: whole groups of tiles
double BroadcomV3D71CellsInGroups(const struct BroadcomV3D71Cells *cells, uint32_t across, uint32_t down, uint32_t tileWidth, uint32_t tileHeight);
struct Clip;
void BroadcomV3D71PutClip(uint8_t *at, struct Clip clip);
/// Whether a pixel is in the tile what it is in memory, bit for bit: else it comes to something else whether it is stored and loaded again between two draws, or not
BOOL BroadcomV3D71KeepsBits(const struct Target *target);
/// The same, and no draw sees in the tile what the memory has not: a red picture has no alpha there, and a function that reads the tile finds what the last one wrote
BOOL BroadcomV3D71KeepsAll(const struct Target *target);
/// Whether the GPU can make a texture's copy for sampling out of the texture, by its format: to be asked before the texture's memory gets an address for the GPU for that alone
BOOL BroadcomV3D71CanBring(BroadcomV3D71Texture *texture);
/// A pass without a draw that makes these cells of a texture's copy for sampling out of the texture, by who has the copy's _making. Nil: the GPU cannot do that
BroadcomV3D71Job *BroadcomV3D71JobBringing(BroadcomV3D71Device *device, BroadcomV3D71Texture *texture, const struct BroadcomV3D71Cells *cells);

/// What the draws of a pass reach of its pixels, as far as it is known just before the GPU draws them (BroadcomV3D71Covered.h). Only a pass that loads a colour has it.
enum { kMostReaches = 64, kMostBoxes = 128, kTilesForAVertex = 16 };
/// Beyond that, vertices of draws of plain colour that may be hidden (struct Put): one for so many areas of 64 x 64 that a later draw covers, and no more than these
enum { kAreasForAVertex = 4, kMostForHidden = 96 };
struct Covers {
    struct BroadcomV3D71Box boxes[kMostBoxes];
    uint32_t count;
    BOOL all;                             // no draw reaches a pixel that is in none of them
};
/// What BroadcomV3D71Boxes() said of one of a job's `reaches`, once somebody has asked
struct Found {
    struct BroadcomV3D71Box *boxes;
    uint8_t count;
    BOOL known;
};

@class BroadcomV3D71LookingDraw;
/// The pieces of the GPU's memory that a job keeps, as they are now: all that was committed before this job has run. The last few that were looked at are found at once
struct Looks {
    __unsafe_unretained NSArray *kept;
    struct {
        const uint8_t *bytes;
        uint64_t address, length;
    } last[8];
    uint32_t looks;
    CFMutableSetRef seen;
};

const uint8_t *BroadcomV3D71LookedAt(void *looks, uint32_t address, uint32_t bytes);

/// A clip window in the binner's list, in pixels: where it is, for the job to make it smaller
struct Clip {
    uint8_t *at;
    uint32_t left, top, right, bottom;
};

/// The commands of a draw in the binner's list, beside its BroadcomV3D71Reach: for the job to leave them out, or to draw it through windows (BroadcomV3D71Hidden.h)
struct Put {
    uint8_t *vertices;        // V3D71_BASE_VERTEX_BASE_INSTANCE, or NULL: it has none
    uint8_t *primitives;      // the command that draws. (Between the two may be one that names the indices, which holds for later draws too)
    uint8_t *names;           // kNamesBytes that name its programs, or NULL: it has those that the draw before it had
    uint32_t after;           // the GPU's address of what follows the primitives
    uint8_t bytes;            // of the primitives
    BOOL spares, whole, reads, unknown; // as struct BroadcomV3D71Layer has them
    BOOL plain;               // its function samples nothing
    BOOL needed;              // a draw that is not noted here has the same programs
    BOOL ends;                // the next draw is another pass's, which tells everything anew
    uint16_t instructions;
};

/// A texture that one of these draws samples, by any of its programs
struct PutSample {
    uint32_t draw;            // its place among them
    __unsafe_unretained BroadcomV3D71Texture *texture; // which the pass keeps
};

/// Load or store a picture: its address, and how it is in memory
#define PICTURE_FIELDS(picture)                                                                                                   \
    .address = (uint32_t)(picture).address,                                                                                          \
    .memory_format = (picture).blockRows != 0 ? V3D_MEMORY_FORMAT_UIF_NO_XOR : V3D_MEMORY_FORMAT_RASTER,                             \
    .height_in_ub_or_stride = (picture).blockRows != 0 ? (picture).blockRows : (uint32_t)(picture).rowBytes
/// The same, and upside down if `flips`. The packet's Height does nothing for a picture of rows, as a V3D 7.1.10 shows (tools/visit, scenes flip-...):
/// the pass's line y is stored at the address less y rows, so the address is the last line's. That is known of a picture's first row of tiles, about 40 lines, and not of
/// the others, nor what a tile does that the picture's end cuts. What it does with blocks is not known, and none are given.
#define PICTURE_FIELDS_TURNED(picture, flips)                                                                                      \
    .address = (uint32_t)((picture).address + ((flips) ? ((picture).height - 1) * (picture).rowBytes : 0)),                          \
    .memory_format = (picture).blockRows != 0 ? V3D_MEMORY_FORMAT_UIF_NO_XOR : V3D_MEMORY_FORMAT_RASTER,                             \
    .height_in_ub_or_stride = (picture).blockRows != 0 ? (picture).blockRows : (uint32_t)(picture).rowBytes,                         \
    .flip_y = (flips), .height = (flips) ? (uint32_t)(picture).height : 0

@class BroadcomV3D71KeyedDraw, BroadcomV3D71PatchDraw, BroadcomV3D71UnsharedDraw, BroadcomV3D71ListPlace;
/// What one of the draws is for that a draw with a stencil value for each pixel is made of: drawStencils:
enum DrawnPart { kWhole, kZeros, kBit, kRest };
enum { kMostApart = 64 }; // primitives of such a draw, each of which is drawn some ten times
enum { kMostCut = 1024 }; // draws that one is made of whose primitives keep their order over several viewports: drawInOrder:

/// A word of a draw's uniforms, in memory that the job keeps, and where its value is when the job runs. The job keeps that buffer too.
struct BaseWord {
    uint32_t *at;
    __unsafe_unretained BroadcomV3D71Buffer *from;
    NSUInteger offset;
};

@interface BroadcomV3D71Job () {
    BroadcomV3D71Device *_device;
    BroadcomV3D71Memory *_memory; // the lists, then the binner's memory
    uint32_t _listsUsed;
    BOOL _ownBinning;             // nothing was drawn: the binner's list is with the renderer's
    uint32_t _stateAt, _listsAt, _listsLength; // where the binner's memory is in _memory
    NSMutableSet *_remade;        // the textures whose copies for sampling this job made anew
    NSMutableArray *_doubted;     // of those that it stored into (_copied), what another thread made anew meanwhile
    uint64_t _afreshAt[kMostColours]; // for each of `afresh`: its changes before the job, which its copy has after it; UINT64_MAX: the copy was made
    NSArray *_kept;               // what the lists refer to, until the job goes
    struct Pass _pass;            // what is drawn into
    uint8_t *_head;               // the start of the binner's list, in memory among _kept; NULL: it is the job's own, or somewhere else
    struct Pass _inFrame;         // the same, with the frame that the GPU is told of: framed()
    NSData *_covers;              // struct Covers, once it is known, or nil
    NSData *_named;               // struct Named of a pass that keeps the tiles that are not in it: what it draws, or nil
    struct TileRows _rows;            // what the lists load and store, as they were written last
    NSError * (^_block)(void);    // a job for the CPU is only this
    BOOL _withoutPictures;        // -dumpWithoutPictures
    uint32_t _tile[2];            // a tile's size, as long as it is not halved
    NSMutableData *_hidden;       // struct Hid: what is not drawn of the draws, as long as the job runs. Or nil
    uint32_t _leftOut, _cut;      // how many are left out, how many drawn through windows, and pixels that need no colour by that
    uint64_t _sparedPixels;
    NSMutableData *_unseen;       // a BOOL for each of `puts`: it is left out. Nil: none is
@package // for passes that are drawn together (BroadcomV3D71Together.h)
    BOOL _isReady;                // what it samples is there already, as it was when its turn came: -drawPass leaves that alone. But for:
    // Textures whose copies for sampling are not made yet, as all draws that sample them may turn out to be hidden: that is known when the job runs in which they are drawn. Nobody has drawn into
    // them since the job's turn came: before that they are made (-getsCopyOf:). What is still here after such a job was not made, and its copy counts as old. Nil: none
    NSMutableArray<BroadcomV3D71Texture *> *_unmade;
    NSArray<BroadcomV3D71Job *> *_partsUnmade; // of one that is made of others: these, and for each the place of its first draw in `puts` (uint32_t)
    NSData *_firstPuts;
    NSError *_lateFailed;
    BOOL _together;               // it is made of the lists of others
    uint32_t _parts;              // and of how many
    BOOL _drawnWith;              // its draws are in the list of such a one
    BOOL _drawsWhatIsRead;        // it draws into memory that a pass of its command buffer reads as a buffer
    NSData *_intoPlaces, *_sampledPlaces; // struct BroadcomV3D71Place, once somebody asks: of the textures that it draws into, resolves into, or loads; and of `sampled`
    uint32_t _listBytes;          // the binner's lists of all that it draws: what it takes for its triangles is known by that (longLists)
    uint32_t _took;               // the GPU's microseconds
    NSData *_only;                // struct BroadcomV3D71Cells: it draws the groups of tiles that touch these alone, whatever is in them. Or nil
    __unsafe_unretained BroadcomV3D71Copy *_isAhead; // a copy that has what the job reads of it already, and that is not to be made again
    BOOL _brings;                 // it is one of BroadcomV3D71JobBringing()
    BOOL _undrawn;                // it failed before the GPU drew anything, for want of memory for the tiles' lists
    BOOL _marked;                 // it runs, and what it writes has -writes:YES
    // Of a pass that may be drawn together with others: what was found of each of its `reaches`, as the plan, what is drawn early and the job that draws them all follow the same vertices. NULL: nobody has asked
    struct Found *_found;
    NSUInteger _foundCount;
    NSArray<BroadcomV3D71Job *> *_foundIn; // of a job that is made of others: these, whose `reaches` it has one after the other
}
/// The draws whose programs were made for what buffers held, the draws of patches, which are divided when the job runs, and, if there are any
/// of either, the encoder that made them: it can make the commands of the first anew, and makes those of the others
@property (nonatomic) NSArray<BroadcomV3D71KeyedDraw *> *keyed;
@property (nonatomic) NSArray<BroadcomV3D71PatchDraw *> *patches;
/// And the draws whose vertices are counted, and whose indices are looked at, when the job runs (`late`)
@property (nonatomic) NSArray<BroadcomV3D71UnsharedDraw *> *unshared;
/// Where the pass runs lists of commands, whose draws the encoder makes when the job runs, before it looks at the others
@property (nonatomic) NSArray<BroadcomV3D71ListPlace *> *listed;
/// The addresses that its draws go by (struct Followed), or nil. With these too the encoder is here
@property (nonatomic) NSData *followed;
/// With `listed` and `followed`: those of `stored` that vertex functions write (_storedEarly)
@property (nonatomic) NSArray<BroadcomV3D71Buffer *> *storedEarly;
@property (readwrite, nonatomic) struct BroadcomV3D71Draw draw;
/// What it draws into, and what of that its draws reach
@property (readonly, nonatomic) struct Pass pass;
/// After draws that were made late: they reach so much of the picture, have such depth tests, and sample a picture whose copy for sampling the job was to
/// store. NO: its lists do not fit their memory.
- (BOOL)drawsAsIn:(const struct Pass *)pass;
@property (nonatomic) BroadcomV3D71RenderCommandEncoder *encoder;
/// With `keyed`, `listed` and `followed`: what the job's draws write, and what their vertices read (struct Span each, or nil), which the encoder knows of its last
/// job alone; and whether vertices read by addresses that they find in memory
@property (nonatomic) NSData *storedSpans, *drawnSpans;
@property (nonatomic) BOOL drawnElsewhere;
/// Of a pass that draws into several layers, which the job draws one after the other: what it draws into each time (struct Pass), and where
/// the draws' uniforms have the number of the layer (uint32_t *, in memory that the job keeps)
@property (nonatomic) NSData *layers;
@property (nonatomic) NSMutableData *layerWords;
/// Where its draws' uniforms have the base vertex of an indirect draw (struct BaseWord), which is in the draw's buffer when the job runs, or nil
@property (nonatomic) NSMutableData *baseWords;
/// Resolves that the CPU makes of the samples that the job stored (struct ByHand), or nil
@property (nonatomic) NSData *byHand;
/// The first draws of a pass that loads a colour (struct BroadcomV3D71Reach), of which the job sees before it runs what they cover, or nil; and whether these are all of them
@property (nonatomic) NSData *reaches;
@property (nonatomic) BOOL reachesAll;
/// Of the same draws where their commands are (struct Put), or nil
@property (nonatomic) NSData *puts;
/// What these sample (struct PutSample), if they are all of its draws, or nil
@property (nonatomic) NSData *putSamples;
/// Its draws that sample something, if somebody wants to know what they read (BroadcomV3D71LookingDraw.h), or nil
@property (nonatomic) NSArray<BroadcomV3D71LookingDraw *> *looking;
/// Whether these are all of its draws that do. NO: a list of commands, patches, a part of a parallel pass or meshes may read what nobody asked about
@property (nonatomic) BOOL looksAll;
/// The clip windows in the binner's list (struct Clip), or nil: there are more than are noted
@property (nonatomic) NSData *clips;
/// Where the binner's list ends: V3D71_FLUSH, with room for a branch. NULL: nothing was drawn
@property (nonatomic) uint8_t *tail;
/// The records of the textures that its draws sample (struct TextureRecord), in memory that the job keeps
@property (nonatomic) NSMutableData *records;
/// All that it draws was there when it was encoded, but for the programs and textures that go by what buffers hold (`keyed`): no lists of commands, patches or addresses to follow
@property (nonatomic) BOOL drawnAtOnce;
/// Each of its draws that may sample a picture which an earlier pass of the command buffer drew is among `looking`
@property (nonatomic) BOOL looksWhereDrawn;
/// But for the draws before the first of these, which sample nothing but the first so many of `sampled`
@property (nonatomic) NSUInteger sampledBefore;
/// Draws got other programs or textures than when they were encoded
@property (nonatomic) BOOL renewed;
/// Pictures that the pass loads and draws into, and whose copies for sampling need not be right before it nor after it: what they lack is noted (BroadcomV3D71Tracked)
@property (nonatomic) NSArray<BroadcomV3D71Tracked *> *tracked;
/// Of what it samples, where it reads (BroadcomV3D71Asks): nil, or not among them: all of it
@property (nonatomic) NSArray<BroadcomV3D71Asks *> *asks;
/// Makes those of its commands that go by what is in memory now. All jobs before this one that write buffers have run
- (NSError *)makesWhatIsLate;
/// That, and what it samples and draws into as it is now; -run leaves all this alone then. The copies that may turn out to be needed by nobody wait (_unmade)
- (NSError *)getsReady;
/// Whether the copy of a texture waits; and it is made now, as somebody is about to draw into the texture. Or all that wait, for a job that leaves out none of its draws
- (BOOL)lacksCopyOf:(BroadcomV3D71Texture *)texture;
- (void)getsCopyOf:(BroadcomV3D71Texture *)texture;
- (void)getsAllCopies;
/// Adds the cells that its draws reach, as their vertices say, until `enough` of them are among `others` (NULL: until there are so many). It follows no more than so many vertices that nobody has followed
/// yet, and takes those off. For a job whose turn has come, or that could run now as well as when it does. NO: these are not all; of some draws it is not known, or it was enough
- (BOOL)addsReached:(struct BroadcomV3D71Cells *)cells among:(const struct BroadcomV3D71Cells *)others until:(double)enough following:(uint32_t *)vertices;
/// It does not store what it draws into this colour's copy for sampling. Its lists are written anew
- (void)leavesOutCopy:(uint32_t)colour of:(BroadcomV3D71Texture *)texture;
/// For V3DPICTURE, of a job that has run: how much it drew
@property (readonly, nonatomic) NSString *drawnText;
- (BOOL)writeLists;
@end

@interface BroadcomV3D71RenderCommandEncoder ()
/// Of draws of a pass that has ended, before its job runs: other commands for those whose buffers hold something else by now. What the job
/// has to keep and to sample for them is added to `kept` and to the job's lists. NO: there is no memory for them.
- (BOOL)renew:(NSArray<BroadcomV3D71KeyedDraw *> *)draws ofJob:(BroadcomV3D71Job *)job keeping:(NSMutableArray *)kept;
/// Likewise, and before all others: where another address is by now than one that a draw follows, what the job writes and what its vertices read is put
/// right. If the one is the other by that, the program is told; the draw stays. NO: there is no memory.
- (BOOL)follow:(NSData *)followed ofJob:(BroadcomV3D71Job *)job keeping:(NSMutableArray *)kept;
/// Likewise, and after that: divides the patches by the factors that are in memory now, and puts what comes of them where the draws are in the list.
/// `triangles`: how many there are to be sorted. NO: there is no memory for them.
- (BOOL)divide:(NSArray<BroadcomV3D71PatchDraw *> *)draws keeping:(NSMutableArray *)kept triangles:(uint64_t *)triangles;
/// Likewise: says how many vertices draws have whose vertices are not shared, and makes lists of their strips. NO: there is no memory for these.
- (BOOL)unshare:(NSArray<BroadcomV3D71UnsharedDraw *> *)draws keeping:(NSMutableArray *)kept;
@end

/// BroadcomV3D71ListedDraws.m
/// Lists of a part of a parallel pass, which goes into that: what the program had named for the pass by then counts from what it named for the parts before
void BroadcomV3D71NamedAfter(NSArray<BroadcomV3D71ListPlace *> *places, uint32_t said);
@interface BroadcomV3D71RenderCommandEncoder (ListedDraws)
/// Before the two above, and also of a pass that has ended: makes the draws of the lists as they are now, in memory of their own, to which their places in
/// the pass's list branch. NO: there is no memory for them.
- (BOOL)makeListed:(NSArray<BroadcomV3D71ListPlace *> *)places ofJob:(BroadcomV3D71Job *)job keeping:(NSMutableArray *)kept;
@end

/// A resolve that the GPU does not make as it stores its tiles: it mixes 8 bits a channel and 16-bit floats alone, and takes the first
/// depth and the first stencil. The pass stores the four samples of each pixel, and the CPU makes one of them when the job is done.
struct ByHand {
    enum Mixing { kMixesNothing, kMixesFloats, kMixesUnsigned16, kMixesSigned16, kMixesSigned8, kMixesShared, kMixesExtended, kMixesCurved, kNearest, kFarthest } how;
    struct BroadcomV3D71Part samples, pixels;           // of the colours or the depths; no `pixels.bytes`: the depths only choose
    MTLPixelFormat format;                              // for kMixesExtended
    struct BroadcomV3D71Part stencilSamples, stencils;  // and what is stencil goes with the depth, if there are bytes
};

/// How the varyings of a fragment program go from a triangle's corners to its pixels, a bit for each in the program's own order
struct Varyings {
    uint32_t flat[V3DC_FLAG_WORDS], noPerspective[V3DC_FLAG_WORDS], centroid[V3DC_FLAG_WORDS];
};

static inline struct Varyings varyingsOf(const struct v3dc_pipeline *programs)
{
    struct Varyings v;
    memcpy(v.flat, programs->flat, sizeof(v.flat));
    memcpy(v.noPerspective, programs->no_perspective, sizeof(v.noPerspective));
    memcpy(v.centroid, programs->centroid, sizeof(v.centroid));
    return v;
}

/// A buffer as a draw finds it: the GPU's address of the byte that the program named
enum { kStoredRoom = 62 + 2 * V3DC_FOUND }; // what a draw's functions may write: buffers of two stages, and what they find

struct Bound {
    BOOL bound;
    uint32_t address;
    const uint8_t *bytes; // the same byte for this program, if it has the memory, and how many follow
    uint32_t length;
    BOOL hidden; // private: the GPU writes it, so what is in it now says nothing of what the draw will find
    BOOL ours;   // bytes that the program handed over with a call: nobody changes them
    __unsafe_unretained BroadcomV3D71Buffer *buffer; // which the pass keeps; nil: `ours`
    ptrdiff_t programsAway;                          // of that buffer
};

/// Whether a bound buffer is some of the memory of one of these, whatever object it was bound as
static inline BOOL meets(const struct Bound *bound, NSArray<BroadcomV3D71Buffer *> *buffers)
{
    if (bound->bound && !bound->ours && bound->bytes != NULL) {
        for (BroadcomV3D71Buffer *b in buffers) {
            const uintptr_t first = (uintptr_t)b.bytes + (uintptr_t)b.programsAway, own = (uintptr_t)bound->bytes + (uintptr_t)bound->programsAway;
            if (own < first + b.length && first < own + bound->length) {
                return YES;
            }
        }
    }
    return NO;
}

/// What is known of the memory that a function reaches by addresses which it finds: it may be any; or a buffer has no address there yet that is somebody's, and the
/// job looks again (struct Followed); or all of it
enum Reached { kAnywhere, kNotYet, kSeen };

/// Pieces of memory, the first byte of each and the last: by this program's addresses, as the GPU has another for each buffer that a
/// program makes of the same memory
struct Spans {
    struct Span {
        uintptr_t first, last;
        BOOL found; // by an address that a draw follows (struct Followed): the job may find another there. NO also where it is not said
    } *list;
    uint32_t count, room;
};
#pragma clang diagnostic ignored "-Wmissing-field-initializers"

static inline BOOL spansMeet(const struct Spans *a, const struct Spans *b)
{
    for (uint32_t i = 0; i < a->count; i++) {
        for (uint32_t k = 0; k < b->count; k++) {
            if (a->list[i].first <= b->list[k].last && b->list[k].first <= a->list[i].last) {
                return YES;
            }
        }
    }
    return NO;
}

/// Whether it is in one of the last few: draw after draw takes the same buffers. (Not in one that may be another when the job runs, unless it may be so too.)
static inline BOOL spanKnown(const struct Spans *all, struct Span span)
{
    for (uint32_t k = all->count, end = k - MIN(k, 8u); k-- > end; ) {
        if (all->list[k].first <= span.first && all->list[k].last >= span.last && all->list[k].found <= span.found) {
            return YES;
        }
    }
    return NO;
}

/// Of those that a job keeps
static inline struct Spans spansIn(NSData *spans)
{
    return (struct Spans){.list = (struct Span *)spans.bytes, .count = (uint32_t)(spans.length / sizeof(struct Span))};
}

/// Adds them. NO: there is no memory for it.
static inline BOOL addSpans(struct Spans *all, const struct Spans *more)
{
    if (all->count + more->count > all->room) {
        const uint32_t room = MAX(2 * all->room, all->count + MAX(more->count, 32u));
        struct Span *list = realloc(all->list, room * sizeof(*list));
        if (list == NULL) {
            return NO;
        }
        all->list = list;
        all->room = room;
    }
    if (more->count != 0) {
        memcpy(all->list + all->count, more->list, more->count * sizeof(*more->list));
        all->count += more->count;
    }
    return YES;
}

/// An address that a draw's function goes by, as the encoder found it in a buffer. The GPU reads it there when the job runs, and until then the program or an
/// earlier job may put another in its place, as with the contents of a keyed draw (below): so it is compared before the job runs, and where it is another
/// the driver looks up anew what the pass writes, or what its vertices read (follow:ofJob:keeping:).
struct Followed {
    __unsafe_unretained BroadcomV3D71Buffer *in; // which the pass keeps
    const uint8_t *at;      // the place, for this program
    uint32_t address;       // that was there
    uint32_t until;         // what the program had named for the pass by then: _namedUntil
    MTLRenderStages stores; // the function writes there, one of this stage; 0: vertices read there as the GPU draws
    BOOL shown;             // or fragments do, behind a barrier in a part of a parallel pass: noted for `behind` alone
    BOOL behind;            // of a part that would have been cut for it, if a part could be: where it is another when the job runs the program is told
    struct Span span;       // the memory that it was. `last` 0: nobody's, or not to be known
};

/// A draw whose programs were made for what buffers hold, or whose textures buffers name, with what it takes to make its commands anew.
///
/// The GPU reads a buffer when the job runs, so what is in it then counts, and a program may write it until the commit; an earlier job, or
/// one of another queue that this one waits for, may do so even later. So the programs that a draw gets as it is encoded are a guess, and
/// before the job runs the bytes that they were made for are compared with what is there: all jobs before it have ended by then, those of
/// the GPU too. Nearly always they are the same, and the comparison of some ten bytes a draw is all that this costs. If they are not, the
/// draw gets the programs for the new ones, in a piece of list of its own to which the place of the old ones branches. (To choose at the
/// commit would miss what earlier jobs write. To choose for all draws only when the job runs would move the work of encoding there, onto
/// one thread and behind the GPU. To watch writes cannot be done: a program writes through a pointer.)
///
/// The same goes for the textures and samplers that a draw has in argument buffers, of which these hold numbers: BroadcomV3D71Arguments.h.
///
/// If the pass writes such a buffer itself, the draw gets the programs for any contents, as with a private buffer.
@interface BroadcomV3D71KeyedDraw : NSObject {
@public
    // (the pass keeps what is not retained here)
    __unsafe_unretained BroadcomV3D71RenderPipelineState *pipeline;
    NSData *contents;           // that the programs were made for: contentsOf(). Nil: they are for any
    BroadcomV3D71KnownNumbers *known; // that the programs were made for beside the contents, or nil: then they are for any
    NSData *numbers;            // of the textures and samplers that it found in argument buffers, and where: BroadcomV3D71NumbersNow()
    __unsafe_unretained BroadcomV3D71Memory *code;  // the programs; nil: there are none for it, or not all that they read is there
    // What the program had set. The pass's list of what it keeps holds the textures and samplers
    void *tables;               // the four below, up to the last place that has something in it or that decides the programs: tablesOf()
    const struct Bound *vertexBuffers, *fragmentBuffers;
    const void *textures;
    uint8_t vertexCount, fragmentCount, textureCount[2], samplerCount[2];
    uint32_t vertexStrides[31];
    float blendColour[4], scale[4], alphaReference;
    uint32_t viewport, viewports; // which of how many the draw is for
    uint32_t view, viewCount;     // and which view
    MTLVertexAmplificationViewMapping views[kBroadcomV3D71MostViews];
    uint32_t baseVertex;
    __unsafe_unretained BroadcomV3D71Buffer *baseFrom;
    NSUInteger baseAt;
    enum DrawnPart part;
    uint32_t stencilWord;
    MTLPrimitiveType type;
    BOOL pixels;                // it can touch some
    // Its commands in the binner's list: kNamesBytes that name the programs, then those that name the vertices
    uint8_t *names;
    uint32_t verticesBytes;
    uint32_t after;             // the GPU's address of what follows them
    struct Varyings varyings;   // as the list has told them there
    BroadcomV3D71PatchDraw *patch; // of a draw of patches, and which of its places it is; nil: it is none
    uint32_t place;
    BroadcomV3D71UnsharedDraw *unshared; // of a draw whose vertices are not shared, or nil
    uint32_t namedUntil;        // _namedUntil
    BOOL behind;                // its textures' numbers must be the same when the job runs, as with struct Followed's
    BOOL same;                  // the job has looked at it, and it stays as it was encoded
}
@end

/// A place in the binner's list for a draw of patches, behind the commands that name its programs: one for each view and viewport
struct PatchPlace {
    uint8_t *commands;          // V3D71_BRANCH_length bytes that do nothing until the patches are divided
    uint32_t after;             // the GPU's address of what follows them
    uint8_t *position, *record; // the records of the two attributes, which begin with the addresses of points and patches; NULL: the programs do not read it
};

/// A draw of patches. The GPU divides none for Metal: the processor does it when the job runs, since the factors are often written by a kernel just before,
/// and draws each kind of patch as instances (BroadcomV3D71Tessellation.h). Until then the list has a place that does nothing: it
/// gets a branch to the draws, which branch back.
@interface BroadcomV3D71PatchDraw : NSObject {
@public
    struct BroadcomV3D71Patches patches; // without what is in buffers
    uint32_t points;                     // control points of a patch, as the draw says it
    uint32_t indices;                    // the GPU's address of the control points' indices; 0: there are none
    struct Span indicesSpan;             // and where they are for this program
    // The pass keeps these
    __unsafe_unretained BroadcomV3D71Buffer *factors, *patchIndices, *controlIndices, *indirect; // nil: none
    NSUInteger factorsOffset, patchIndicesOffset, indirectOffset;
    NSMutableData *places;               // struct PatchPlace
    /// Or it is none of patches: a draw of meshes, which it is like in this: the job knows what there is to draw when it is about to run. Of what is above
    /// it has `places` alone.
    BroadcomV3D71MeshDraw *mesh;
}
@end

/// What the GPU assembles of a draw of either kind
static inline MTLPrimitiveType BroadcomV3D71TypeOf(const BroadcomV3D71PatchDraw *patch)
{
    const uint32_t corners = patch->mesh != nil ? patch->mesh->pipeline.corners : 3;
    return corners == 1 ? MTLPrimitiveTypePoint : corners == 2 ? MTLPrimitiveTypeLine : MTLPrimitiveTypeTriangle;
}

/// A draw whose fragments ask where in their primitive they are, and whose vertices could be shared, by indices or in a strip: it is made as a list
/// without indices, whose program finds each vertex itself (V3DC_UNSHARED)
@interface BroadcomV3D71UnsharedDraw : NSObject {
@public
    uint32_t how;                        // V3DC_UNSHARED_WORD
    uint32_t indices;                    // the GPU's address of the first index, or of some zeros
    struct Span indicesSpan;             // and where they are for this program, if the GPU reads them there
    uint32_t baseVertex;                 // or, of an indirect draw, where it is when the job runs
    // The pass keeps these
    __unsafe_unretained BroadcomV3D71Buffer *baseFrom, *indexBuffer, *indirect; // nil: none
    NSUInteger baseAt, indexOffset, indirectOffset;
    // The job looks at its counts and its indices before it runs: an indirect draw, and a strip by indices, which start it anew where they are all ones.
    // Such a strip gets a list of its own.
    BOOL late;
    MTLPrimitiveType type;
    MTLIndexType indexType;
    uint32_t count, baseInstance, instances;
    MTLDrawPrimitivesIndirectArguments *arguments; // what the GPU takes the counts from, nothing until then
    uint32_t argumentsAddress;
    NSMutableData *addresses;            // where its uniforms have the address of the indices (uint32_t *)
}
@end

enum { kNamesBytes = V3D71_VCM_CACHE_SIZE_length + V3D71_GL_SHADER_STATE_length };
_Static_assert(kNamesBytes >= V3D71_BRANCH_length && V3D71_NOP_length == 1, "a branch fits in the place of what names a draw's programs");

/// A pipeline's programs for contents of its buffers, for textures and for a kind of primitive, as a draw of this pass found them
struct Variant {
    __strong BroadcomV3D71RenderPipelineState *pipeline;
    __strong NSData *contents;
    __strong id holder; // of `drawing`
    const struct BroadcomV3D71Drawing *drawing;
    uint64_t wide;
    BOOL mixes;                   // `mixing` is not all zeros
    struct v3dc_mixing mixing[2]; // of the vertex programs, and of the fragment program
    uint32_t kind;        // 1: points, 2: layers, 4: viewports, 8: `formats` are given, 16: whole, 32: for the stencil alone
    uint32_t formats[2][32];
};
enum { kVariants = 8 };

/// What a pass has asked of a texture that its draws sample, and the texture's record for the GPU: none of it changes while the pass is
/// encoded, as the pass keeps the texture and its copy. Found by the texture's address; a texture that has the place of another takes it.
struct KnownTexture {
    const void *texture;      // NULL: nothing is known here
    BOOL wide;                // what it gives back is 32 bits a channel (NO also for one that cannot be sampled)
    BOOL unmixed;             // and the texture unit gives the nearest of its pixels, whatever the sampler says (NO likewise)
    BOOL other;               // its channels are not 8 bits that say 0 to 1 (NO likewise)
    BOOL halves;              // they are floats of 16 bits or less, and it is no cube: BroadcomV3D71MixingOf() (NO likewise)
    BOOL mixed;               // the texture unit mixes its pixels, and it is no cube: V3DC_HANDED_STEP (NO likewise)
    BOOL packed;              // `record` is there, made for `how`
    uint32_t how;             // knownHow()
    uint32_t address;         // where the GPU has the record
};
/// The same of a sampler: its record says nothing but what is in the key
struct KnownSampler {
    BOOL packed, pixels;
    uint64_t what;            // the sampler's address, or the 64 bits of one that a function has itself
    uint32_t how;             // which of the two, whether to the nearest pixel, whether with the encoder's levels, and a bias
    float least, greatest;
    uint32_t address;         // where the GPU has the record
};
/// The uniforms that one of a draw's three programs was last given. A draw that needs the same has them there: nothing is written into memory that the
/// processor does not cache, and the GPU may have them in its own caches yet
enum { kLastWords = 64 };
struct LastWords {
    uint32_t address, count;  // no count: there are none
    uint32_t which;           // of the two places; the next draw's are written into the other
    // What they were made of. The buffers that were set since then are in `changed`, as BroadcomV3D71Stream.buffers has them
    const struct v3dc_program *program; // NULL: not to be asked
    uint32_t changed, code, spill;
    float scale[4], blendColour[4];
    uint32_t words[2][kLastWords];
};
/// Likewise the shader record with the attributes' records behind it
struct LastRecord {
    uint32_t address, bytes, which; // no bytes: there is none
    // What it was made of. If that is there still, the next draw's differs in the addresses alone of its uniforms and of the attributes whose buffers were set
    const struct BroadcomV3D71Drawing *drawing; // NULL: not to be asked
    BOOL points, plain;             // `plain`: each attribute has a buffer, and its distance from the pipeline
    uint32_t buffers, changed;      // the attributes' vertex buffers, a bit for each; and which were set since then, any of them
    uint32_t record[2][(V3D71_GL_SHADER_STATE_RECORD_length + V3DC_ATTRIBUTES * V3D71_GL_SHADER_STATE_ATTRIBUTE_RECORD_length) / 4];
};
_Static_assert(V3D71_GL_SHADER_STATE_RECORD_length % 4 == 0 && V3D71_GL_SHADER_STATE_ATTRIBUTE_RECORD_length % 4 == 0, "whole words");
static inline BOOL sameWords(const uint32_t *a, const uint32_t *b, uint32_t count)
{
    uint32_t i = 0;
    while (i < count && a[i] == b[i]) { // (what differs does so early, in most cases)
        i++;
    }
    return i == count;
}
/// The stages whose work for a pass is done before that of its first fragment
enum : NSUInteger { kBeforeFragments = MTLRenderStageVertex | MTLRenderStageObject | MTLRenderStageMesh };
/// A method that only this file calls: a call of a function, not a message. Several are for every draw
#define DIRECT __attribute__((objc_direct))
/// What draws and draws of patches have in common, put into both: a draw makes no call for it
#define SHARED static inline __attribute__((always_inline))

/// The GPU's record of a pipeline's programs, without the addresses of their uniforms, which are a draw's. The programs' own addresses say
/// which they are: the pass keeps their memory, so that no others get it.
struct KnownPrograms {
    BOOL packed, points;
    uint32_t bin, vertex, fragment;
    uint8_t record[V3D71_GL_SHADER_STATE_RECORD_length];
};
_Static_assert(V3D71_GL_SHADER_STATE_RECORD_DRAW_INDEX_length == V3D71_GL_SHADER_STATE_RECORD_length, "either of the two");
enum { kFragmentUniformsAt = 12, kVertexUniformsAt = 20, kBinUniformsAt = 28 }; // in either of them, 32 bits each

enum { kKeptLately = 64, kKnownPrograms = 8, kKnownTextures = 64, kKnownSamplers = 16 }; // powers of two

/// What the binner's list is told apart from each other, as Mesa's v3dv has it by its dirty bits
enum Told {
    kToldWindow = 1,      // the clip window: viewport and scissor
    kToldTests = 2,       // the configuration bits, the stencil's, the depth's bias and bounds
    kToldViewport = 4,    // the clipper's scales and planes, and the viewport's place
    kToldColours = 8,     // how the attachments blend, what of them is written, and the samples
    kToldBlendColour = 16,
    kToldCount = 32,      // the place where samples are counted
    kToldLineWidth = 64,    // their width
    kToldFixed = 128,    // what no call changes
    kToldEverything = 255,
};

/// What the program has set for functions of tiles. Few passes have any
@interface BroadcomV3D71TileTables : NSObject {
@public
    struct Bound buffers[31];
    struct BroadcomV3D71Textures textures;
    uint32_t offsets[32];     // (the last for places that there are not)
}
@end

/// What the encoder keeps. A category that needs one of its methods has it declared here.
@interface BroadcomV3D71RenderCommandEncoder () {
    BroadcomV3D71CommandBuffer *_buffer;        // until the pass ends
    __weak BroadcomV3D71CommandBuffer *_ranIn;  // the same afterwards
    BroadcomV3D71Device *_device;
    struct Pass _pass;
    BOOL _depthAttached, _stencilAttached;
    BOOL _stencilOwn, _stencilOld; // the program attached no stencil: attachesStencil. A draw before left the function's value for it out: takesStencils
    BOOL _stencilCompared; // a state that was set compares what is in the stencil, for append:
    NSArray *_written;            // what the pass stores into
    NSArray *_copied;             // of those, the ones whose copies for sampling it stores into too
    NSArray *_afresh;             // of those, the ones of which it needs nothing that was there
    NSArray *_edges;              // and what of these copies is old after it (edgesOf)
    BOOL _ended;
    // What the program has set, for the draws that follow
    BroadcomV3D71RenderPipelineState *_pipeline;
    // What it says of itself for every draw, asked when it is set (takePipeline:)
    const struct v3dc_keys *_pipelineKeys;
    const struct BroadcomV3D71Drawing *_pipelineDrawing; // NULL: to be asked for, since it has keys or is not in the GPU's memory yet
    uint32_t _pipelineState; // BroadcomV3D71RenderPipelineState.state
    BOOL _pipelineWithoutPixels;
    BOOL _pipelineFetches;  // its programs may read attributes themselves, whose buffers are looked at then, or have `corners`: drawRarely:
    BOOL _pipelineStencils; // its function has a stencil value for each pixel: drawStencils:
    enum DrawnPart _part;   // of such a draw, what is drawn now; its tests, in the place of the program's; and V3DC_STENCIL_WORD
    struct BroadcomV3D71DepthStencil _partTests;
    uint32_t _stencilWord;
    MTLViewport _viewport;                         // the one that is drawn for now, and its scissor
    MTLScissorRect _scissor;
    MTLViewport _viewports[kMostViewports];        // all that are set
    MTLScissorRect _scissors[kMostViewports];
    uint32_t _viewportCount, _scissorCount, _viewportIndex;
    // How several of them lie in the picture, each with its scissor: not looked at yet, none over another, all one and the same, or others: portsNow
    enum Ports : uint8_t { kPortsUnknown, kPortsApart, kPortsAlike, kPortsCrossing } _ports;
    uint32_t _viewCount, _view;                    // that a draw is made for: setVertexAmplificationCount:viewMappings:
    MTLVertexAmplificationViewMapping _views[kBroadcomV3D71MostViews];
    uint32_t _baseVertex;                          // of the draw that is made now
    BroadcomV3D71Buffer *_baseFrom;                // or the buffer of an indirect draw, which has it there
    NSUInteger _baseAt;
    NSMutableData *_baseWords;                     // where the draws' uniforms have it then (BroadcomV3D71Job.baseWords)
    NSMutableData *_layerWords;                    // where the draws' uniforms have the number of the layer (BroadcomV3D71Job.layerWords)
    MTLCullMode _cull;
    MTLWinding _winding;
    MTLDepthClipMode _depthClip;
    BOOL _fromBehind;                              // OpenGL's pass: what is seen begins at a depth of -w, not of 0
    MTLTriangleFillMode _fill;
    float _blendColour[4], _alphaReference; // (the second is what OpenGL ES 1.1's alpha test compares with)
    BroadcomV3D71DepthStencilState *_depthStencil; // nil: no test, nothing written
    uint32_t _stencilFront, _stencilBack;          // the reference values
    float _depthBias, _depthSlope, _depthBiasClamp;
    float _lineWidth;
    float _depthLeast, _depthGreatest;             // the depth bounds test: none from 0 to 1
    id<MTLBuffer> _visibility;                     // the pass's buffer of visibility results
    uint32_t _visibilityAddress;                   // where the draws count their samples now; 0: they do not
    NSUInteger _visibilityOffset;                  // and for which place of the buffer
    BroadcomV3D71Counters *_counters;
    NSMutableArray<BroadcomV3D71Counters *> *_partsCounters; // of a parallel encoder's parts
    NSMutableIndexSet *_visibilitySlots;           // the offsets of the buffer that the pass counts in
    id<MTLTexture> _resolveTextures[kMostColours]; // for store actions set late
    MTLRenderPassDescriptor *_descriptor;
    struct Bound _vertexBuffers[kBroadcomV3D71NoVertexBuffer + 1], _fragmentBuffers[31]; // (never one at kBroadcomV3D71NoVertexBuffer)
    struct BroadcomV3D71Textures _vertexTextures, _fragmentTextures;
    // The same by the numbers that a draw's programs have for them: these tables, or for programs with others than those `_found...`
    const struct BroadcomV3D71Textures *_vertexNamed, *_fragmentNamed;
    const struct v3dc_pipeline *_placed; // of the draw: programs that say where its textures are, for whatever textures
    struct BroadcomV3D71Textures _vertexFound, _fragmentFound;
    const void *_keptLately[kKeptLately]; // of `_kept`, by their addresses
    struct KnownTexture _knownTextures[kKnownTextures];
    struct KnownSampler _knownSamplers[kKnownSamplers];
    struct KnownPrograms _knownPrograms[kKnownPrograms];
    struct LastWords _lastWords[3]; // of the programs for sorting, for vertices and for fragments
    struct LastRecord _lastRecord;
    // What the binner's list named last, the record and the indices, which hold for the draws after it too (Mesa's v3dv and its driver for OpenGL do the
    // same). 0: another one, or not known, as after a draw whose commands may be left out or done elsewhere when the job runs
    uint32_t _toldRecord, _toldIndices, _toldIndexBytes;
    BOOL _repeats;                  // the last draw's record is there for another of `_repeatsType`, unless something is set
    BOOL _bound;                    // buffers, textures, samplers or a pipeline, since the last draw
    BOOL _drawsOwn;                 // the uniforms of a draw have a word that is not the same for the next one
    MTLPrimitiveType _repeatsType;
    const struct BroadcomV3D71Drawing *_repeatsDrawing; // its pipeline is the one that is set still
    // What programsFor: found for the pipeline and the textures that are set still, for primitives of _heldType, if buffers have no say in it. NULL: to be asked
    const struct BroadcomV3D71Drawing *_heldDrawing;
    MTLPrimitiveType _heldType;
    struct Variant _variants[kVariants];
    uint32_t _nextVariant;
    NSMutableArray *_sampled; // the textures that the pass's draws sample
    NSMutableArray *_imaged;  // the textures that its programs write
    NSMutableArray *_imagedSlots; // where each is bound
    NSMutableArray<BroadcomV3D71Buffer *> *_stored; // the buffers that its programs write
    NSMutableArray<BroadcomV3D71Buffer *> *_storedEarly; // those of them that vertex functions write, or may
    NSMutableArray<NSString *> *_storedNames;       // BroadcomV3D71Job.storedNames
    // The memory that its programs write, and what its vertex programs read as the GPU draws: keepsApart:pixels:
    struct Spans _storedSpans, _drawnSpans;
    BOOL _drawnElsewhere;     // and one of them reads by addresses that it finds in memory
    struct FollowedList {
        struct Followed *list;
        uint32_t count, room;
    } _followed;              // the addresses that its draws go by, until the job has them
    BOOL _storesFollowed;     // and some of these are written: storedUntilNow
    BOOL _imagesFollowed, _samplesFollowed; // it writes, or only reads, textures by numbers that it finds in buffers, which may be others when the job runs
    BOOL _movesBehind;        // of a parallel encoder's part: a draw behind a barrier may read what it wrote if some of these are others by then
    // Of a parallel encoder's part: the buffers that its draws read ahead of their vertex programs, for counts, indices, lists and factors of
    // patches, and the numbers of textures, and those that its fragments read, or whether these read by addresses that are not to be seen here; and whether it had a
    // barrier for buffers, for textures, and any. Of the parallel encoder's pass: whether a part until now had one. append:
    struct Spans _aheadSpans, _shownSpans;
    BOOL _shownElsewhere;
    BOOL _waits, _waitsForTextures, _barred;
    BOOL _waitsForVertices;   // a barrier for buffers behind vertex functions alone: for what these read
    BOOL _vertexWrites;       // BroadcomV3D71Job.vertexWrites
    const struct v3dc_pipeline *_apartOf; // the last draw's programs, if the next with them and the same vertex buffers reads nothing else
    BOOL _lastProvokes;       // setProvokingVertexMode:
    BOOL _noPixels;           // what the program has set lets a draw touch no pixel
    BOOL _pixels;             // the vertex functions give places in pixels (setViewportTransformEnabled:)
    BOOL _moves;              // the functions' colours go to other attachments, `_places` (setColorAttachmentMap:)
    uint8_t _places[8];
    __unsafe_unretained id<MTLRenderPipelineState> _asked; // the pipeline as the program set it, which `_kept` holds
    BroadcomV3D71TileTables *_ofTiles; // what is set for functions of tiles (setTileBuffer:...), or nil
    // Threadgroup memory of the pass, for functions of tiles and of fragments: ordinary memory with a piece for each of the program's tiles, which lasts as long as the pass. The GPU's
    // address of what each index has in the first of them; 0: nothing, and why, if the program did set something
    BroadcomV3D71Buffer *_lentMemory;
    uint32_t _lent[31];
    NSString *_lentWhy;
    BOOL _lentUsed;           // a draw of this job has used some of it
    BOOL _behindLent;         // and there was a barrier after that, or a function of tiles: the next one that does is drawn in a job after it
    // What the draws before the last barrier wrote, attachments too: nil if there was no barrier, or none for that
    NSArray<id<MTLTexture>> *_behindTextures;
    NSArray<BroadcomV3D71Buffer *> *_behindBuffers;
    NSArray<BroadcomV3D71Buffer *> *_behindUnder; // written before a barrier of any kind: for textures over these alone
    BOOL _rarely;             // there are some of either, or several views or viewports: drawRarely:
    BOOL _again;              // the draws before some barrier are in a job of their own: beginAgain
    NSMutableIndexSet *_counted; // the offsets of the visibility buffer that those jobs count in
    NSMutableString *_notes;  // with V3DLISTS: what each draw was given, for tools
    NSMutableArray<BroadcomV3D71ToldDraw *> *_told; // for V3DPICTURE: the draws of the job that is made now, or nil: nobody asks
    uint64_t _encodedFrom;
    NSString *_lacking;       // why the uniforms of a draw could not be written
    NSMutableArray<BroadcomV3D71KeyedDraw *> *_keyed; // draws whose programs the job has to look at before it runs
    NSMutableArray<BroadcomV3D71PatchDraw *> *_patches; // and draws whose patches it has to divide
    NSMutableArray<BroadcomV3D71ListPlace *> *_lists; // and where it runs lists of commands, whose draws are made then
    NSMutableSet *_writtenLists; // lists that the pass's functions write, as the program says (useResource:); nil: none
    BOOL _listsWrite;         // these may write buffers and textures: what they will have is not known yet
    BOOL _behindLists;        // and there was a barrier after that
    // There was a barrier for buffers, and one for textures, after fragments of this job: what they may have read, a function that comes later writes in a job behind it
    BOOL _behindShown, _behindLooked;
    BOOL _behindDrawn;        // a barrier for buffers after vertex functions that read some (_drawnSpans): these run again in each tile
    BOOL _behindReads;        // draws of this job sample what it draws into, where the tiles are stored: what comes after a barrier would be in the tiles that they read (readsWhereItStores)
    BOOL _late;               // the pass has ended, and draws of lists are made: makeListed:
    BroadcomV3D71ComputeCommandEncoder *_stages[2]; // what the program has set for mesh functions, and for object functions; nil: nothing yet
    BroadcomV3D71ComputeSet *_setThen[2]; // the same at the place of the list whose draws are made
    BroadcomV3D71MeshTotal *_meshTotal;
    NSMutableArray<BroadcomV3D71Job *> *_meshJobs; // of a parallel encoder's part: those that run before the pass, kernelOf:behind:
    BOOL _barredDraws;        // there was a barrier of any kind behind some of the draws
    BroadcomV3D71Buffer *_factors; // for these: setTessellationFactorBuffer:
    NSUInteger _factorsOffset, _factorsStride;
    float _factorScale;       // 0 until it is set, with which an M4 draws nothing
    __unsafe_unretained BroadcomV3D71PatchDraw *_patch; // the one whose uniforms are written
    __unsafe_unretained BroadcomV3D71UnsharedDraw *_unshared; // likewise, of a draw whose vertices are not shared
    NSMutableArray<BroadcomV3D71UnsharedDraw *> *_unsharedDraws; // those of them that the job looks at before it runs
    NSMutableArray<BroadcomV3D71LookingDraw *> *_looking; // BroadcomV3D71Job.looking
    uint32_t _lookedAt;       // and how many draws there were when somebody wanted to know, those that sample nothing too
    // Whether the pass samples a picture that an earlier one of the command buffer drew, for how many textures of _sampled that was asked, and how many draws there were before the first that does
    BOOL _looksWhereDrawn;
    NSUInteger _sampledAsked, _sampledBefore; // (the second: BroadcomV3D71Job.sampledBefore)
    uint32_t _drawsBefore;
    NSMutableData *_records;  // BroadcomV3D71Job.records
    NSMutableData *_reaches;  // the first draws, if the pass loads a colour: BroadcomV3D71Job.reaches
    struct Clip _clips[kMostReaches]; // the windows that are told in the list since then, and how many: there may be more
    uint32_t _clipCount;
    uint32_t _drawsPut;       // how many there were in all, and what else draws: a list of commands, a draw of patches
    struct Put _puts[kMostReaches]; // of the draws in _reaches, one for each
    uint32_t _putCount;
    int _hidesHow;            // 1 more than what hides() said at its first draw, or 0: for all of its draws, as "pace hidden=0" may change it at any moment
    BOOL _putsLack;           // something was drawn before the first of them
    NSMutableData *_putSamples; // BroadcomV3D71Job.putSamples
    BOOL _samplesLack;        // there was a draw that is not among them and samples something, or of which that is not known
    uint32_t _drawsKnown;     // _drawsPut at the last draw that was told to notesReach(): more by now, and something else has drawn
    uint8_t *_verticesAt, *_primitivesAt, *_namesAt; // struct Put's, of the draw that is made now
    BOOL _readsTile;          // one of them until now read what the tile holds, or it is not known yet whether it does: the tiles are loaded for it, whatever is drawn after it
    uint8_t _stateChanged;    // since the binner's list was last told: enum Told
    struct Varyings _varyings; // as the list was last told
    // What is drawn: the binner's list, and what it refers to, in pieces of memory that the GPU has
    NSMutableArray *_kept;    // the pieces, and all that the lists refer to, until the job has run
    struct List _bin, _data;
    BroadcomV3D71Memory *_lastCode; // of the last draw
    NSMutableArray<BroadcomV3D71KnownNumbers *> *_known; // whose programs draws of this encoder have
    BroadcomV3D71Memory *_zeros;    // see -zeros
    uint32_t _binStart;
    uint8_t *_frameAt; // where that is, for the size of the frame, which the job writes: writeLists()
    uint8_t *_binHead; // and for the size of the tiles; NULL: somebody else began it
    // (The last of each is for places that there are not.)
    uint32_t _vertexOffsets[32], _fragmentOffsets[32]; // as the program set them, for the calls that change an offset alone
    // The vertex function's buffers beyond Metal's places, 31 to 35, which Apple's OpenGL ES has. While a pipeline is set that has them elsewhere
    // (BroadcomV3D71RenderPipelineState.beyond) they are bound there too, and what the program binds at those places is kept aside.
    struct Bound _beyond[5], _aside[5];
    uint32_t _beyondOffsets[5], _asideOffsets[5];
    const uint8_t *_moved;       // that pipeline's, or NULL
    uint32_t _vertexStrides[32]; // set with a buffer, for pipelines that leave the stride to it (MTLBufferLayoutStrideDynamic)
    BOOL _draws;              // the binner's list is begun
    BOOL _isPart;             // of another encoder's pass, which begins the list and makes the job
    BOOL _lost;               // there was no memory for a draw: the pass fails
    // The memory that the program says its functions reach by addresses that they find in memory, each buffer (useResource) and heap once:
    // what vertex functions may read, and what fragment functions may write
    struct Used {
        struct Span span;
        __unsafe_unretained id object; // (the pass keeps it)
        // when it was named, and when as one that vertex functions may read, and that any may write (a heap is only read): counted from 1; 0: never
        uint32_t said, read, written;
    } *_used;
    uint32_t _usedCount, _usedRoom;
    uint32_t _usedSaid;       // how often there was something new to name
    uint32_t _namedUntil;     // a draw goes by what was named until it was encoded: _usedSaid, and less when draws are made as the job runs
    uint32_t *_usedPlaces;    // by the object's address: twice as many as there is room, each the number of one of them and 1, or 0
    // All of the written ones are in _stored, in _storedEarly, in _storedSpans; in these for addresses that the job looks at again (Span.found)
    BOOL _foundNamed, _foundEarly, _foundSpans, _foundSpansYet;
}

- (void)leftOut:(NSString *)why DIRECT;
- (void)looksForRare DIRECT;
- (void)forgets DIRECT;
- (void)forgetsWhatIsBound DIRECT;
- (BOOL)beginAgain;
/// A job of the driver's own that works for this pass, as those of mesh functions: it runs before the pass, and before those that come here after it. `behind`:
/// it goes by what the draws until now do, or they by what is there before it: these become a job before it. As draws of lists are made it runs now. NO: that
/// cannot be, or it failed, or the pass is lost: the program has been told, and what needs the job is left out
- (BOOL)kernelOf:(BroadcomV3D71Job *)job behind:(BOOL)behind;
/// What the program sets for mesh functions, or for object functions
enum { kOfMeshes, kOfObjects };
- (BroadcomV3D71ComputeCommandEncoder *)stage:(int)which;
/// All five of Metal's draws of meshes. `threads`: the draw says them, not threadgroups. `indirect`: or the threadgroups are there when the jobs run
- (void)drawMeshes:(MTLSize)grid threads:(BOOL)threads object:(MTLSize)object mesh:(MTLSize)mesh indirect:(BroadcomV3D71Buffer *)indirect
            offset:(NSUInteger)offset;
/// A draw of patches or of meshes, whose pipeline is the one that is set, for every view and viewport
- (void)drawEverywhere:(BroadcomV3D71PatchDraw *)patch DIRECT;
- (void)goBehind:(MTLPrimitiveType)type indices:(id<MTLBuffer>)indices indirect:(id<MTLBuffer>)indirect patch:(BroadcomV3D71PatchDraw *)patch DIRECT;
/// What is drawn of a draw of meshes, once its jobs have run: divide:keeping:triangles:. `memory`: a piece that small draws share, of which so much is `used`;
/// `all`: what the pass's draws have together. NO: there is no memory
- (BOOL)putMeshes:(BroadcomV3D71PatchDraw *)draw into:(BroadcomV3D71Memory *__strong *)memory used:(uint64_t *)used all:(uint64_t *)all
          keeping:(NSMutableArray *)kept triangles:(uint64_t *)triangles;
- (void)bind:(struct Bound *)table buffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index DIRECT;
- (BOOL)bind:(struct Bound *)table bytes:(const void *)bytes length:(NSUInteger)length atIndex:(NSUInteger)index DIRECT;
- (void)move:(struct Bound *)bound from:(uint32_t)old to:(NSUInteger)offset DIRECT;
- (void)bind:(struct BroadcomV3D71Textures *)table texture:(id<MTLTexture>)texture atIndex:(NSUInteger)index DIRECT;
- (void)bind:(struct BroadcomV3D71Textures *)table sampler:(id<MTLSamplerState>)sampler atIndex:(NSUInteger)index DIRECT;
- (void)bind:(struct BroadcomV3D71Textures *)table sampler:(id<MTLSamplerState>)sampler least:(float)least greatest:(float)greatest atIndex:(NSUInteger)index DIRECT;
- (void)turnToViewport:(uint32_t)index DIRECT;
- (void)takePipeline:(BroadcomV3D71RenderPipelineState *)pipeline DIRECT;
- (void)draw:(MTLPrimitiveType)type first:(NSUInteger)first count:(NSUInteger)count instances:(NSUInteger)instances
     indices:(id<MTLBuffer>)indices indexType:(MTLIndexType)indexType indexOffset:(NSUInteger)indexOffset baseVertex:(NSInteger)baseVertex
baseInstance:(NSUInteger)baseInstance DIRECT;
/// Of a pass that has ended: from here on the encoder writes into memory that `kept` gets, for draws of this job alone, and has the job's lists of what it
/// samples and writes; then the job gets these back, with what came to them. NO: there is no memory.
- (BOOL)takesUp:(BroadcomV3D71Job *)job keeping:(NSMutableArray *)kept DIRECT;
- (void)handsBackTo:(BroadcomV3D71Job *)job DIRECT;
/// Room in the binner's list for a branch, which does nothing until it is written; `after`: the GPU's address of what follows. NULL: the pass is lost.
- (uint8_t *)placeForBranch:(uint32_t *)after DIRECT;
/// The GPU's address of where the encoder writes the binner's commands next. 0: there is no memory
- (uint32_t)nextCommand DIRECT;
/// The list goes on at `to`: the encoder's own, and the one that has a place for a branch
- (void)goOnAt:(uint32_t)to DIRECT;
- (void)branch:(uint8_t *)from to:(uint32_t)to DIRECT;
@end

/// BroadcomV3D71TileFunctions.m
@interface BroadcomV3D71RenderCommandEncoder (TileFunctions)
/// A word that a program asks for of the pass's tiles, or of its threadgroup memory: V3DC_TILE_WORD and those after it, V3DC_THREADGROUP_WORD and those after it. NO: there is none,
/// and _lacking says why
- (BOOL)word:(uint32_t)which ofTiles:(uint32_t *)word DIRECT;
@end
