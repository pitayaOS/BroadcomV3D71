// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Mesh.h
//  BroadcomV3D71MTLDriver
//
//  Object and mesh functions. The GPU has no unit for them: each is a job of its compute dispatcher, as a kernel is, which runs before the pass and
//  writes into memory of the draw; and the pass draws what lies there with a small vertex program that fetches it (compiler/mesh.c). Between the jobs the
//  processor reads how many mesh threadgroups each object threadgroup asks for, and then how many primitives each mesh has.
//

#import "BroadcomV3D71Compute.h"

/// What a render pipeline has in place of a vertex function. Shared by the forms of the pipeline that BroadcomV3D71RenderPipelineState makes of itself.
@interface BroadcomV3D71MeshPipeline : NSObject
/// Nil, or `why` there is no such pipeline: words for the program that asks for it
+ (instancetype)of:(MTLMeshRenderPipelineDescriptor *)descriptor device:(BroadcomV3D71Device *)device checked:(BOOL)checked why:(NSString **)why;
/// The descriptor's render part, as the rest of the driver takes one: the mesh function stands where the vertex function does.
+ (MTLRenderPipelineDescriptor *)renderPartOf:(MTLMeshRenderPipelineDescriptor *)descriptor;
@property (readonly, nonatomic) MTLMeshRenderPipelineDescriptor *descriptor;
@property (readonly, nonatomic) BroadcomV3D71ComputePipelineState *object; // nil: none, and the draw says how many mesh threadgroups there are
@property (readonly, nonatomic) BroadcomV3D71ComputePipelineState *mesh;
@property (readonly, nonatomic, direct) uint32_t payloadBytes; // of an object threadgroup, a multiple of 16
@property (readonly, nonatomic, direct) uint32_t mostGroups;   // that one object threadgroup may ask for
@property (readonly, nonatomic, direct) uint32_t corners;      // of a primitive, 1 to 3; 0: the function has no mesh, and only writes into memory
@end

/// The bytes that all draws of meshes of one pass have
@interface BroadcomV3D71MeshTotal : NSObject {
@public
    uint64_t bytes;
}
@end

struct BroadcomV3D71MeshPart {
    BroadcomV3D71Memory *memory;
    NSUInteger offset;
    uint32_t address;           // the GPU's
    NSUInteger length;
};

/// A draw of meshes. Its jobs, which run one after the other before that of the pass, fill it in
@interface BroadcomV3D71MeshDraw : NSObject {
@public
    BroadcomV3D71Device *device;
    BroadcomV3D71MeshPipeline *pipeline;
    BroadcomV3D71MeshTotal *total;
    // as they are when the jobs have run
    uint64_t objects, meshes;   // threadgroups that ran of each function. Without an object function `objects` stays 0
    uint32_t slotBytes;         // what each of the second wrote, a slot: v3dc_kernel.mesh.bytes, 0 if it has no mesh
    uint32_t mostPrimitives;    // and how many primitives a slot has room for
    struct BroadcomV3D71MeshPart parts[4]; // by V3DC_MESH_GRIDS and so on
    NSMutableData *addresses;   // where the pass's uniforms have the address of the slots (uint32_t *, in memory that the pass keeps)
}
/// Two jobs or one: the object function's, or nil, and the mesh function's
- (BroadcomV3D71MeshStage *)stageOfObjects:(BOOL)objects;
/// How many primitives the mesh in this slot has, and no more than it can have
- (uint32_t)primitivesIn:(uint64_t)slot;
@end

/// One of the jobs of a draw, for what a kernel's job has not
@interface BroadcomV3D71MeshStage : NSObject {
@public
    BroadcomV3D71MeshDraw *draw;
    BOOL ofObjects;
    BOOL writes;                // -jobOf: says it: the job may write what a draw could read, or images
}
/// It looks at what a job before it wrote
@property (readonly, nonatomic) BOOL waits;
/// `counts`: the threadgroups that the draw says; for a mesh function behind an object function it becomes those that this one asked for. 0: there is
/// nothing to do. An error if there are too many
- (NSError *)count:(uint32_t[3])counts;
/// The memory of the draw that this job writes, now that its program is known
- (NSError *)takeMemoryFor:(const struct v3dc_kernel *)kernel counts:(const uint32_t[3])counts;
/// The same memory for a job's file, for tools: what the job reads with its bytes, and what it writes as a thing to compare
- (void)writeInto:(NSMutableString *)text;
@end

/// Whether pipelines of mesh functions are made at all: V3DC_MESHES in BroadcomV3D71Allowed()
BOOL BroadcomV3D71MakesMeshes(void);
