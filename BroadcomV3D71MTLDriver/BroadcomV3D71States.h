// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71States.h
//  BroadcomV3D71MTLDriver
//
//  The small objects that a program makes once and names in its draws. Metal's base classes do all that a program sees of them:
//  these keep what the GPU will be told.
//

#import "BroadcomV3D71Device.h"

@class BroadcomV3D71KnownDraws;
@class BroadcomV3D71Memory;
struct v3dc_mixing;
struct v3dc_pipeline;

/// Memory for what programs put aside, `bytes` for each thread: the one that `spills` has for as many, or a new one. Nil: there is none. A thread's part is
/// by a number that no other running thread has, times `bytes`: so programs with the same `bytes` can share it, whatever runs at the same time, and others
/// cannot. `spills` (strong to weak) is a pipeline's, whose programs hold what they use.
BroadcomV3D71Memory *BroadcomV3D71SpillMemory(NSMapTable<NSNumber *, BroadcomV3D71Memory *> *spills, uint32_t bytes, BroadcomV3D71Device *device);

/// The colour attachments that a pipeline's fragment program gives a colour for or may read in the tile, a bit for each. The program may be out of a file, so what its code reads counts too,
/// and not only what is said of it.
uint8_t BroadcomV3D71Touches(const struct v3dc_pipeline *programs);

/// How a sampler samples, as the GPU's record of a sampler (SAMPLER_STATE) says it
struct BroadcomV3D71Sampling {
    uint8_t wrap[3];                               // V3D's wrap mode along s, t and r
    BOOL minNearest, magNearest;                   // the nearest pixel, not a mix of the four around
    uint8_t mip;                                   // 0: the first level only, 1: the nearest level, 2: a mix of two
    BOOL pixels;                                   // a place is counted in pixels, not from 0 to 1
    uint8_t border;                                // V3D's border colour mode
    uint32_t colour[4];                            // of a border of its own (kBorderFollows): the words of the GPU's record, BroadcomV3D71BorderWords()
    uint8_t anisotropy;                            // Metal's: 1 is none
    uint8_t compare;                               // for a depth texture: V3D's compare function, as Metal numbers it; 0 none
    float leastLevel, greatestLevel;
    float bias;                                    // added to the level
    uint8_t way;                                   // enum v3dc_way: not 0, and the GPU has nothing for it, so the program does it (v3dc_mixing)
};

/// A sampler that a function describes itself, in the 64 bits that Metal's compiler packs it into (compiler/pipeline.h), and its bias
struct BroadcomV3D71Sampling BroadcomV3D71SamplingOfBits(uint64_t bits, uint16_t bias);
/// The same sampler for a texture of whole numbers: the nearest pixel of the nearest level, and no mix of any
void BroadcomV3D71TakeNearest(struct BroadcomV3D71Sampling *sampling);
/// The same sampler for the record `record` of V3DC_SAMPLER: as it is, or as the two above V3DC_NEAREST and V3DC_TEXEL say
void BroadcomV3D71TakeFor(struct BroadcomV3D71Sampling *sampling, uint32_t record);

/// There has been a sampler with a `way` in this program: hardly one ever makes such, and its draws need not look for them
extern _Atomic(BOOL) BroadcomV3D71HasOtherSamplers;

@interface BroadcomV3D71SamplerState : _MTLSamplerState <MTLSamplerState>
@property (readonly, nonatomic) MTLSamplerDescriptor *descriptor;
@property (readonly, nonatomic, direct) const struct BroadcomV3D71Sampling *sampling;
@end

/// A face's stencil test, in V3D's numbers
struct BroadcomV3D71Stencil {
    uint8_t function, fails, depthFails, passes; // V3D's compare function and stencil ops
    uint8_t readMask, writeMask;
};

/// The depth and stencil tests, in V3D's numbers
struct BroadcomV3D71DepthStencil {
    uint8_t depthFunction;                         // V3D's compare function; Metal's has the same numbers
    BOOL depthWrites;
    BOOL stencils;                                 // either face tests or changes the stencil
    struct BroadcomV3D71Stencil front, back;
};

@class BroadcomV3D71MeshPipeline;

@interface BroadcomV3D71DepthStencilState : _MTLDepthStencilState <MTLDepthStencilState>
@property (readonly, nonatomic) MTLDepthStencilDescriptor *descriptor;
@property (readonly, nonatomic, direct) const struct BroadcomV3D71DepthStencil *tests;
@end

/// A program's stream of uniforms (v3dc_program.uniforms), sorted once when the programs are made and not for each draw: the words with
/// the constants in their places, those that a draw fills in, and those that ask for a record of a sampler or a texture, once for each.
struct BroadcomV3D71Stream {
    const uint32_t *words;                         // as many as the program has uniforms
    const uint32_t *changing, *samplers, *textures; // places in the program's uniforms
    uint32_t changes, samplerCount, textureCount;
    uint32_t buffers;                              // whose addresses or lengths are in it, a bit for each; and kBroadcomV3D71StreamTextures
    BOOL own;                                      // it can be another one for the next draw with nothing set between
    const uint32_t *addresses;                     // those of `changing` that go by a buffer alone: its address, or how long it is
    uint32_t addressCount;
};
enum { kBroadcomV3D71StreamTextures = 1u << 31 };  // records, sizes or levels of textures and samplers are in it

/// Bytes that functions may have of their own for each pixel of a tile: 16 in each of four of the GPU's eight render targets (compiler/tiledata.c)
enum { kMostData = 64 };

/// What a draw needs of its pipeline, as the encoder reads it for each draw
struct BroadcomV3D71Drawing {
    const struct v3dc_pipeline *programs;          // the compiler's: BroadcomV3D71Compiler.h
    const struct BroadcomV3D71Stream *streams;     // of its programs for sorting, for vertices and for fragments
    uint32_t fragmentCode, vertexCode, binCode;    // the GPU's addresses of the three programs
    uint8_t pixels;                                // what the first of them does with its pixels: BroadcomV3D71PixelsOf()
    BOOL asksItsGroup;                             // and whether it goes by others that are shaded with one: BroadcomV3D71AsksItsGroup()
    uint8_t touches;                               // the colour attachments that it gives a colour for, or may read in the tile, a bit for each
    uint32_t spill;                                // of memory for a program to put values aside; 0: no program does
    __unsafe_unretained BroadcomV3D71Memory *codeMemory, *spillMemory; // held by the pipeline: for a job's file
    struct {
        BOOL known;                                // the pipeline's vertex descriptor has it, in a format that the GPU reads
        uint8_t buffer;                            // which of the encoder's vertex buffers
        uint8_t type, count;                       // V3D's ATTRIBUTE_ type, and how many numbers a vertex has of it
        BOOL isSigned, normalized, integer;
        uint32_t offset;
    } attributes[31];                              // by Metal's attribute index: V3DC_PLACES of them
    struct {
        uint32_t stride, divisor;                  // divisor 0: one for each vertex
    } layouts[31];
    BOOL slowest;                                  // an attribute stays the same for more instances than the GPU can count, kBroadcomV3D71MostInstances:
                                                   // it is told that number, so the draws of no more instances than those are right
    struct {
        BOOL blends;                               // in V3D's numbers
        uint8_t colourSource, colourDestination, colourMode, alphaSource, alphaDestination, alphaMode;
        uint8_t unwritten;                         // a bit for each of red, green, blue, alpha that is not written
    } targets[8];                                  // by colour attachment
    uint8_t samples;                               // 1 or 4; to the compiler also 2, which is a pass of 4
    BOOL alphaToCoverage;
    uint8_t sampleMask;                            // a bit for each sample that may be drawn at all; 0: none
    __unsafe_unretained BroadcomV3D71KnownDraws *known; // held by the pipeline: programs for the numbers that draws with these come with. Nil: there are none
    uint32_t general;                              // of a program for known numbers: how many instructions the one for any has. 0: it is that
    BOOL noMemory;                                 // `programs` is NULL because there is no memory for them now: the next draw may have them
};

enum { kBroadcomV3D71MostInstances = 0xffff }; // for one value of an attribute: the GPU's field for it has 16 bits

/// The place of a vertex buffer that an encoder has and never fills: the `buffer` of attributes that are in none (tessellation)
enum { kBroadcomV3D71NoVertexBuffer = 31 };

/// What a draw of patches (tessellation) needs of its pipeline beside its programs. Filled once, when the pipeline is made, from its
/// descriptor and its vertex function; the numbers are Metal's, and those that BroadcomV3D71Tessellation.h takes.
/// The programs of such a pipeline read two attributes that the draw makes (compiler/pipeline.h: V3DC_PATCH_POSITION, V3DC_PATCH_RECORD). The
/// places of these two in BroadcomV3D71Drawing.attributes say how the GPU reads them: `known`, type, count, and offset 0. Their `buffer` is
/// kBroadcomV3D71NoVertexBuffer, since no buffer of the encoder has them; so their stride and divisor are not in `layouts` but fixed:
/// V3DC_PATCH_POSITION_BYTES and 0, V3DC_PATCH_RECORD_BYTES and 1. The buffers of the program's own attributes are in v3dc_pipeline.vertex_buffers.
struct BroadcomV3D71PatchPipeline {
    uint8_t kind;                                  // enum v3dc_patch_kind: V3DC_PATCH_TRIANGLE or V3DC_PATCH_QUAD, never 0
    uint8_t points;                                // the control points of a patch that the function was written for, 1 to 32; 0: it does not say, the draw does
    uint8_t partition;                             // MTLTessellationPartitionMode: 0 is powers of two
    uint8_t largest;                               // maxTessellationFactor, 1 to 64: a number of pieces of an edge
    uint8_t step;                                  // MTLTessellationFactorStepFunction: 0 is one set of factors for all patches and instances
    uint8_t indexBytes;                            // of a control point index, 2 or 4; 0: its draws are without indices
    BOOL counterclockwise;                         // tessellationOutputWindingOrder; NO: clockwise
    BOOL scales;                                   // the encoder's factor scale counts, which draws nothing if it was never set; NO: it does not, and is 1
};

/// What a draw is made with: the functions for vertices and pixels, and how the pixels go into the pictures. The functions are
/// compiled when it is made. If they cannot be, the pipeline is still made, since programs like WindowServer end when one is not:
/// the log says what the compiler lacks, and what is drawn with it leaves no trace.
@interface BroadcomV3D71RenderPipelineState : _MTLRenderPipelineState <MTLRenderPipelineState>
@property (readonly, nonatomic) MTLRenderPipelineDescriptor *descriptor;
/// Why nothing can ever be drawn with it, or nil: the device hands on such a pipeline to WindowServer only
@property (readonly, nonatomic) NSString *refused;
/// Its `programs` are NULL if nothing can be drawn with it, or not now (`noMemory`)
@property (readonly, nonatomic) const struct BroadcomV3D71Drawing *drawing; // (tools/calls.m asks for it by its name)
/// The pipeline to draw with now: itself, but if its programs were not to be had when it was made, for a reason that may pass (BroadcomV3D71Again.h). Then it is made once more
/// whenever it is asked for this, once a second at most, and as soon as that goes well another one like it is given, which it holds
@property (readonly, nonatomic, direct) BroadcomV3D71RenderPipelineState *atLast;
/// A number for all that the binner's list is told of a pipeline: two with the same number are the same there. Never 0
@property (readonly, nonatomic, direct) uint32_t state;
/// Not NULL: it is one for patches, and nothing but the draws of patches can be drawn with it. NULL: it is not, and they cannot. The same for
/// as long as the pipeline lives, also if it is `refused`, has `keys`, or is without pixels.
@property (readonly, nonatomic, direct) const struct BroadcomV3D71PatchPipeline *patches;
/// Not NULL: the pipeline has no programs of its own. A function of it is large, and which way it goes is decided by these
/// places of its buffers: it is compiled for each set of contents that it is drawn with, which is fast and gives small programs.
/// Core Animation's general function is 36,000 instructions and five minutes on a Pi whole, and some 40 instructions for one layer.
@property (readonly, nonatomic) const struct v3dc_keys *keys;
/// Of a pipeline with keys, which has no programs yet to say so: the buffers that its functions write, a bit for each index
@property (readonly, nonatomic, direct) uint32_t vertexWritten, fragmentWritten;
/// And the colour attachments that any program of it may give a colour for or read in the tile, a bit for each; all if that is not known
@property (readonly, nonatomic, direct) uint8_t touches;
/// Where the vertex function has the five buffers beyond Metal's places (v3dc_keys.beyond), or NULL: it has none
@property (readonly, nonatomic, direct) const uint8_t *beyond;
/// And one of those places is that of a buffer that the vertices come from, so that nothing can be drawn with the pipeline
@property (readonly, nonatomic, direct) BOOL placesClash;
/// And whether the vertex function writes textures
@property (readonly, nonatomic, direct) BOOL vertexWritesTextures;
/// Instructions of NIR up to which a pipeline with keys is compiled whole when its buffers are private, so that their contents are known
/// only when the job runs. A vertex function of SwiftUI's, of 3438, takes 0.1 s on a Mac, Core Animation's general function of 36,000 takes 2.4 s, and a Pi is
/// several times slower.
enum { kBroadcomV3D71MostWhole = 8192 };
/// For `contents`, the bytes of each of `keys` one after the other (nil for a pipeline without keys), and programs whose
/// textures at these units give back 32 bits a channel: `wide` has the vertex programs' in its high 32 bits, the fragment
/// program's in its low ones. NULL, or without `programs`: nothing can be drawn with them. What it points to stays until the caller's autorelease pool ends.
- (const struct BroadcomV3D71Drawing *)drawingForContents:(NSData *)contents wide:(uint64_t)wide;
/// The same, for drawing points: programs whose vertices give their size (when the vertex function writes one)
- (const struct BroadcomV3D71Drawing *)drawingForContents:(NSData *)contents wide:(uint64_t)wide points:(BOOL)points;
/// The pipeline as it is to be for a map of attachments (setColorAttachmentMap:): `places` has for each of the 8 colours of its functions and
/// its descriptor the attachment of the pass that it goes to. Itself, unless the program made it for such maps: without that Apple's GPUs do
/// not look at the map either. The one that is given holds the others.
- (BroadcomV3D71RenderPipelineState *)mappedBy:(const uint8_t *)places;
/// The same of such a pipeline, and for vertices whose places are pixels (setViewportTransformEnabled:), if so. `places`: or NULL
- (BroadcomV3D71RenderPipelineState *)mappedBy:(const uint8_t *)places pixels:(BOOL)pixels;
/// The vertex buffers of attributes that its programs may read themselves, a bit for each: `startingAnywhere:`. Those of a pipeline for patches, and of one
/// whose vertex descriptor has more attributes than the GPU fetches; 0: it is neither
@property (readonly, nonatomic, direct) uint32_t attributeBuffers;
/// The same of such a pipeline, for draws some of whose vertex buffers start at no multiple of 4: its programs read attributes byte by byte. Made
/// when it is asked for the first time, which hardly a program does. `places`: as above, or NULL for none.
- (BroadcomV3D71RenderPipelineState *)startingAnywhere:(const uint8_t *)places;
/// Not kOfDraws: it runs a function for each pixel of a tile (dispatchThreadsPerTile:), one for fragments or a kernel, and draws nothing. Its programs are those of a triangle over the
/// whole pass (v3dc_options.covers), and `descriptor` has the function as the one for fragments, and none for vertices
enum BroadcomV3D71Of { kOfDraws, kOfTileFragments, kOfTileKernel };
@property (readonly, nonatomic, direct) enum BroadcomV3D71Of of;
/// Such a pipeline, whose descriptor is one that BroadcomV3D71TileFunctions.m can make a render pipeline's of (`drawn`)
- (instancetype)initWithDevice:(id<MTLDevice>)device tileDescriptor:(MTLTileRenderPipelineDescriptor *)descriptor drawn:(MTLRenderPipelineDescriptor *)drawn;
/// Not 0: its fragment function asks where in its primitive it is ([[barycentric_coord]]), and this is what the programs are for, as v3dc_options.corners
/// has it. As the program makes it that is triangles without indices.
@property (readonly, nonatomic, direct) uint8_t corners;
/// The same of such a pipeline, for what a draw of another kind needs (`corners`, 0: as it is), and as above. Made when it is asked for the first time.
- (BroadcomV3D71RenderPipelineState *)mappedBy:(const uint8_t *)places anyStart:(BOOL)anyStart corners:(uint8_t)corners pixels:(BOOL)pixels;
enum { kBroadcomV3D71MostViews = 2 }; // of vertex amplification, as with Apple's GPUs
/// How many views its draws can be for (maxVertexAmplificationCount)
@property (readonly, nonatomic, direct) uint32_t mostViews;
/// Not nil: it is one of a mesh function, and nothing but the draws of meshes can be drawn with it. Its descriptor has the mesh function where others have
/// the vertex function, and its vertex programs fetch what the mesh function wrote.
@property (readonly, nonatomic) BroadcomV3D71MeshPipeline *meshes;
- (instancetype)initWithDevice:(id<MTLDevice>)device pipelineStateDescriptor:(MTLRenderPipelineDescriptor *)descriptor meshes:(BroadcomV3D71MeshPipeline *)meshes;
/// Its draws have nothing to show: rasterizationEnabled is NO, and the vertex function writes no memory
@property (readonly, nonatomic, direct) BOOL withoutPixels;
/// Its descriptor's rasterizationEnabled
@property (readonly, nonatomic, direct) BOOL rasterizes;
/// Its draws of vertices draw nothing: it is `withoutPixels`, or for patches or meshes
@property (readonly, nonatomic, direct) BOOL withoutVertices;
/// The same, for the formats of the textures that the fragment function writes (32 MTLPixelFormats, by place), or nil
- (const struct BroadcomV3D71Drawing *)drawingForContents:(NSData *)contents wide:(uint64_t)wide points:(BOOL)points images:(NSData *)formats;
/// The same, for a pass of several layers, and for a draw with several viewports: programs that throw away what is of others than the one
/// that is drawn for (v3dc_options.layers, .viewports)
- (const struct BroadcomV3D71Drawing *)drawingForContents:(NSData *)contents wide:(uint64_t)wide points:(BOOL)points images:(NSData *)formats
                                                   layers:(BOOL)layers viewports:(BOOL)viewports;
/// The same; `whole`: programs that give attachments of 8 bits a channel 32-bit floats in any case, for textures of another kind where the
/// others take 8 bits a channel for granted (v3dc_pipeline.fragment_halves). `stencilAlone`: the programs that a pipeline with a stencil value
/// for each pixel (`stencil`) has beside its own, see v3dc_options.stencil_alone. `holder` is what the answer is in, and for who keeps it the
/// answer stays. Nil: it is not to be kept (there are no programs, or no memory for them now).
- (const struct BroadcomV3D71Drawing *)drawingForContents:(NSData *)contents wide:(uint64_t)wide points:(BOOL)points images:(NSData *)formats
                                                   layers:(BOOL)layers viewports:(BOOL)viewports whole:(BOOL)whole stencilAlone:(BOOL)stencilAlone
                                                   holder:(__strong id *)holder;
/// The same, for textures of which the programs mix the pixels themselves: `mixing` is the vertex programs' and the fragment program's, or NULL.
/// Without it a sampler that mixes gives the nearest pixel of such a texture, and one that the GPU has not (`way`) the usual mix. `near`: for buffers whose
/// memory ends before what the others may read of them (v3dc_pipeline.fragment_ahead).
- (const struct BroadcomV3D71Drawing *)drawingForContents:(NSData *)contents wide:(uint64_t)wide mixing:(const struct v3dc_mixing *)mixing
                                                   points:(BOOL)points images:(NSData *)formats
                                                   layers:(BOOL)layers viewports:(BOOL)viewports whole:(BOOL)whole near:(BOOL)near stencilAlone:(BOOL)stencilAlone
                                                   holder:(__strong id *)holder;
/// What its fragment function says of the stencil, for a pass with one. V3DC_STENCIL_NONE too if the program made it for passes without a
/// stencil: the value is not looked at then.
@property (readonly, nonatomic, direct) enum v3dc_stencil stencil;
@property (readonly, nonatomic, direct) uint8_t stencilValue; // with V3DC_STENCIL_KNOWN
@end

/// Why no pass has the attachments that a pipeline says it draws into, by their formats, or nil. A program is told that instead of getting the
/// pipeline. macOS's frameworks and WindowServer get it, and what they draw with it in a pass whose own attachments are of other formats.
NSString *BroadcomV3D71WhyInNoPass(MTLRenderPipelineDescriptor *descriptor);

/// What one command buffer updates and another waits for. Jobs run one after the other here, so there is nothing to it yet.
@interface BroadcomV3D71Fence : _MTLFence <MTLFence>
- (instancetype)initWithDevice:(BroadcomV3D71Device *)device;
@end

/// What -newEvent makes: Metal's event, which the command queue signals and waits for, and which knows its device
@interface BroadcomV3D71Event : _MTLSharedEvent
- (instancetype)initWithDevice:(BroadcomV3D71Device *)device;
@end
