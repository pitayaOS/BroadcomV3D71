// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Compiler.h
//  BroadcomV3D71MTLDriver
//
//  The compiler of Metal's shader functions for this GPU: a library of its own in the bundle, Contents/Frameworks/
//  libBroadcomV3D71Compiler.dylib, which is the translator of this repository's compiler/ with LLVM's reader of bitcode and Mesa's
//  compiler inside. It is loaded when something has to be compiled: programs that are kept need only its number. A bundle without it
//  still loads and its pipelines draw nothing: so Xcode builds the plug-in alone, and tools/build-plugin.sh puts the library in.
//

#import "BroadcomV3D71Device.h"
#import "pipeline.h"

/// Functions that a pipeline's function calls by reference (Metal's linked functions: public, private and binary ones), for the compiler
@interface BroadcomV3D71Linked : NSObject
/// Nil: there are none
+ (instancetype)of:(MTLLinkedFunctions *)functions;
/// The same, and after them all that the dynamic libraries have that `function`'s library names, and `preloaded`. `why`: of one that is not found, or nil
+ (instancetype)of:(MTLLinkedFunctions *)functions with:(NSArray<id<MTLDynamicLibrary>> *)preloaded for:(id<MTLFunction>)function
            device:(BroadcomV3D71Device *)device why:(NSString **)why;
/// The number by which a table of functions names this one: its place in `list` and one more. 0: it is not there, or is one of the private ones, which have none
- (uint32_t)numberOf:(id<MTLFunction>)function;
/// One that has a number, by its name, or nil
- (id<MTLFunction>)functionNamed:(NSString *)name;
/// Holds as long as this object does
@property(readonly, nonatomic) struct v3dc_linked list;
@end

/// What the programs of a pipeline draw into
struct BroadcomV3D71Targets {
    uint8_t present;      // a bit for each colour attachment of the pipeline
    uint8_t floats;       // of those, the ones that the program gives 32 bits a channel
    struct v3dc_targets kinds; // and what else it has to know of them
    uint8_t samples;      // 1 or 4
    BOOL alphaToCoverage, alphaToOne;
    BOOL pointsUp;                // a point's own y is counted from below, as OpenGL has it
    uint8_t alphaTest;            // v3dc_options.alpha_test
    BOOL roundPoints;             // v3dc_options.round_points
    BOOL pixels;                  // v3dc_options.pixels
    uint8_t clipsOff;             // v3dc_options.clips_off
    BOOL points;          // programs for drawing points: each vertex gives its size, if the function writes one
    BOOL views;           // a draw is made for each view (v3dc_options.views)
    BOOL layers, viewports; // vertex programs that throw away primitives of other layers, or viewports, than the draw's
    BOOL stencilAlone;    // v3dc_options.stencil_alone
    BOOL near;            // v3dc_options.fragment_near
    BOOL covers, ofTile;  // of a tile function: there is no vertex function (v3dc_options.covers), and the "fragment function" is a kernel (.of_tile)
    uint8_t packedAttributes[V3DC_PLACES]; // v3dc_options.packed_attributes; all 0 with patches
    // v3dc_options.patch: what a pipeline for patches says of them, or where the attributes are of one that has more than the GPU fetches. Filled once
    // when it is made and the same for all its programs. All 0: it is neither
    struct v3dc_patch patch;
    uint8_t corners;      // v3dc_options.corners
    uint32_t imageFormats[2][32]; // V3DC_IMAGE() of each texture that the vertex and the fragment function write, by place; 0 not known
    uint32_t wideVertex, wideFragment; // Mesa's units whose textures give back 32 bits a channel
    struct v3dc_mixing mixingVertex, mixingFragment; // and of those, the ones whose pixels the programs mix
    // functions that the functions call by reference; the pipeline holds them
    __unsafe_unretained BroadcomV3D71Linked *vertexLinked, *fragmentLinked;
    // or nil: BroadcomV3D71NameOfPipeline() of the pipeline that this one was made from for a map of attachments. Archives ask for the programs by that name
    __unsafe_unretained NSString *madeFrom;
};

/// The programs of a pipeline of the two functions, to free with BroadcomV3D71FreePrograms(). NULL: there are none, and the log says
/// why, once for each reason. `known`: contents of the fragment function's buffers that the programs are made for and hold for
/// alone; `count` of them, or 0
/// `why`, unless NULL: what the compiler says of functions that it refuses
const struct v3dc_pipeline *BroadcomV3D71Compile(BroadcomV3D71Device *device, id<MTLFunction> vertex, id<MTLFunction> fragment,
                                                 struct BroadcomV3D71Targets targets, const struct v3dc_known *known, uint32_t count, NSString **why);
/// The same with V3DC_EXACTLY, for programs that take the place of others while something is drawn with those: the driver's own idea, so nobody hears of it if there are none, no archive has
/// them, and they go into no folder. To free as those. `never`: there will not be any later either, for it is not for want of memory
const struct v3dc_pipeline *BroadcomV3D71CompileExactly(BroadcomV3D71Device *device, id<MTLFunction> vertex, id<MTLFunction> fragment,
                                                        struct BroadcomV3D71Targets targets, const struct v3dc_known *known, uint32_t count, BOOL *never);
/// What of its buffers decides which way a vertex or a fragment function goes. NO: not to be had.
BOOL BroadcomV3D71Keys(BroadcomV3D71Device *device, id<MTLFunction> function, struct v3dc_keys *keys);
/// For BroadcomV3D71Archive.m. Which build the compiler is, in 16 bytes, after BroadcomV3D71LoadCompiler(), which loads it only if its file does
/// not say; nil: it does not say, and no program of it is kept
NSData *BroadcomV3D71CompilerDigest(void);
void BroadcomV3D71LoadCompiler(BroadcomV3D71Device *device);
/// A pipeline says what it is before it asks for programs, for the case that it is being added to an archive (BroadcomV3D71Looking.pipelines)
void BroadcomV3D71Adds(BroadcomV3D71Device *device, id<MTLFunction> vertex, id<MTLFunction> fragment, struct BroadcomV3D71Targets targets);
/// The name of a pipeline there. Nil: there is no compiler
NSString *BroadcomV3D71NameOfPipeline(BroadcomV3D71Device *device, id<MTLFunction> vertex, id<MTLFunction> fragment, struct BroadcomV3D71Targets targets);
/// The programs that were asked for by draws and dispatches of such a pipeline in this process, by name: those that are still kept, or in `archives`
NSDictionary<NSString *, NSData *> *BroadcomV3D71ProgramsOf(NSString *pipeline, NSArray *archives);
void BroadcomV3D71FreePrograms(const struct v3dc_pipeline *programs);
/// For tools: keeps the bitcode of a function, and of functions linked to it, that does not compile (v3dfailed=1, V3DFAILED)
void BroadcomV3D71KeepFailed(id<MTLFunction> function, NSArray<id<MTLFunction>> *linked);
/// For V3DPICTURE with "jobs": what the job told the GPU, without the pixels that it sampled, as picture-<picture>-<job>.txt in the folder "told" beside the kept programs
@class BroadcomV3D71Job;
void BroadcomV3D71KeepToldJob(int picture, unsigned number, BroadcomV3D71Job *job);
/// The same for a job that failed: its file (BroadcomV3D71Job.dump) and why; the first 16 of a program's. The file is megabytes of text, so
/// `dump` is called only for a job that is kept: of a GPU that fails, every job comes here, on the thread that commits
void BroadcomV3D71KeepFailedJob(NSString *(^dump)(void), NSString *why);

/// For tools (tools/given.m), on any Mac: makes what a file of V3DASKED or v3dasked=1 asks for, for the GPU of `device`, and keeps it as programs
/// are kept. Returns who asked, and for what. `made`: NO if it does not compile. Nil: this is no such file, or it is of another V3DC_VERSION
NSString *BroadcomV3D71MakeAsked(BroadcomV3D71Device *device, NSString *file, BOOL *made);

/// A function's bitcode, that of Apple's renderer for OpenGL and OpenCL converted to AIR; nil: it has none that is known
NSData *BroadcomV3D71Bitcode(id<MTLFunction> function);

/// What was told of such a function as it was converted, for its pipeline's reflection
NSData *BroadcomV3D71Told(id<MTLFunction> function);

/// What patches a vertex function is for. A function of OpenGL's says so in its converted code alone, not when Metal asks it.
MTLPatchType BroadcomV3D71PatchType(BroadcomV3D71Device *device, id<MTLFunction> function, NSInteger *points);

/// What a function takes, read from its code, in the form that Metal makes a reflection of
NSObject<OS_dispatch_data> *BroadcomV3D71Description(BroadcomV3D71Device *device, id<MTLFunction> function);

/// A kernel's program for these threadgroups, to free with BroadcomV3D71FreeKernel(). NULL: there is none, and the log says why.
const struct v3dc_kernel *BroadcomV3D71CompileKernel(BroadcomV3D71Device *device, id<MTLFunction> function, const struct v3dc_kernel_options *options);
void BroadcomV3D71FreeKernel(const struct v3dc_kernel *kernel);
/// Why the kernel cannot be translated, for whatever threadgroups and textures; nil if it can. The answer is kept as programs are.
NSString *BroadcomV3D71WhyNoKernel(BroadcomV3D71Device *device, id<MTLFunction> function, const struct v3dc_kernel_options *options);
/// The threads of a SIMD group, as the kernel is told and as its pipeline says: 16, which is what the GPU has, or 32 (v3dc_kernel_width())
NSUInteger BroadcomV3D71KernelWidth(BroadcomV3D71Device *device, id<MTLFunction> function, const struct v3dc_kernel_options *options);
/// Whether who asks for a pipeline now, on this thread, is told that it cannot work: nil with a reason, as Metal has it. A program's own code is,
/// and so are Safari's WebGL and WebGPU, behind which there is a page that looks for errors. macOS's other frameworks are not: they never see a
/// nil on Apple's GPUs, and Metal Performance Shaders end the program there, as WindowServer ended.
/// They get a pipeline whose work is left out, which the command buffer's error says. V3DLATE, for tools: 1 tells nobody, 0 everybody.
BOOL BroadcomV3D71TellsCaller(void);
/// Whether functions may call those of dynamic libraries: NO if the boot arguments say v3dlibraries=0. V3DLIBRARIES, for tools: 1 or 0
BOOL BroadcomV3D71JoinsLibraries(void);
/// What the compiler may make that this plug-in can go on with (pipeline.h: V3DC_FOLDS and so on), for whoever makes a program.
/// V3DALLOW=<bits>, for checks of the compiler alone: these in their place, though what is made then does not always run
uint32_t BroadcomV3D71Allowed(void);
/// The words of the compute dispatch registers for so many threadgroups, the program at `code`: v3dc_kernel_dispatch()
uint32_t BroadcomV3D71KernelDispatch(BroadcomV3D71Device *device, const struct v3dc_kernel *kernel, const uint32_t groups[3], uint32_t code,
                                     uint32_t cfg[7]);
/// What a function made for stitching takes and gives, in Metal's form: v3dc_stitching(). nil: it is none, or has a type that is not known.
NSObject<OS_dispatch_data> *BroadcomV3D71Stitching(BroadcomV3D71Device *device, id<MTLFunction> function);
/// How many threads a kernel says that a threadgroup of it has at most: v3dc_most_threads(). 0: it says nothing.
NSUInteger BroadcomV3D71MostThreads(BroadcomV3D71Device *device, id<MTLFunction> function);
/// Why the function cannot stand where one of another kind has to, or nil
NSString *BroadcomV3D71Misplaced(id<MTLFunction> function, MTLFunctionType wanted);
/// What a mesh function says of its mesh, or an object function of its payload: v3dc_mesh_says(). `mostGroups`: that one of its threadgroups may ask
/// for; 0: it does not say. Nil, or why it is no such function.
NSString *BroadcomV3D71MeshSays(BroadcomV3D71Device *device, id<MTLFunction> function, BOOL object, struct v3dc_mesh *mesh, NSUInteger *mostGroups);
/// Pixels of a compressed format that the GPU has not: v3dc_unpack(). NO: there is no compiler.
BOOL BroadcomV3D71Unpack(BroadcomV3D71Device *device, enum v3dc_packed kind, void *to, NSUInteger toRow, const void *from, NSUInteger fromRow,
                         uint32_t width, uint32_t height);
