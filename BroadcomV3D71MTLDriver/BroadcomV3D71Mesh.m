// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Mesh.m
//  BroadcomV3D71MTLDriver
//

#import "BroadcomV3D71Mesh.h"
#import "BroadcomV3D71Compiler.h"
#import "BroadcomV3D71Memory.h"
#import "BroadcomV3D71Metal.h"

enum {
    kMostPayload = 16384,   // Metal's, for all its GPUs
    kUsualGroups = 1024,    // that an object threadgroup may ask for where the program names no number: Metal's for the families Apple7 and Apple8
    kMostNamed = 1048575,   // and that it may name: Metal's for Apple9
    kGridBytes = 16,        // of an object threadgroup in V3DC_MESH_GRIDS
    kRecordBytes = 8,       // of a mesh threadgroup in V3DC_MESH_RECORDS
    kMostBytes = 256 << 20, // for all draws of meshes of a pass, which has them until it ends: a Pi may have only 4 GB for all programs
};

BOOL BroadcomV3D71MakesMeshes(void)
{
    return (BroadcomV3D71Allowed() & V3DC_MESHES) != 0;
}

@implementation BroadcomV3D71MeshPipeline

/// A compute pipeline of one of the two functions
static BroadcomV3D71ComputePipelineState *stageOf(BroadcomV3D71Device *device, id<MTLFunction> function, NSUInteger most, MTLSize fixed, MTLLinkedFunctions *linked,
                                                  MTLMeshRenderPipelineDescriptor *of, BOOL checked, BOOL afterObjects, uint32_t payloadBytes)
{
    MTLComputePipelineDescriptor *descriptor = [MTLComputePipelineDescriptor new];
    descriptor.label = of.label ?: @""; // (Metal ends the program over none)
    descriptor.computeFunction = function;
    descriptor.maxTotalThreadsPerThreadgroup = most;
    descriptor.requiredThreadsPerThreadgroup = fixed;
    descriptor.linkedFunctions = linked;
    descriptor.binaryArchives = of.binaryArchives;
    return [[BroadcomV3D71ComputePipelineState alloc] initWithDevice:device descriptor:descriptor checked:checked afterObjects:afterObjects payloadBytes:payloadBytes];
}

+ (instancetype)of:(MTLMeshRenderPipelineDescriptor *)descriptor device:(BroadcomV3D71Device *)device checked:(BOOL)checked why:(NSString **)why
{
    BroadcomV3D71MeshPipeline *made = [self new];
    made->_descriptor = [descriptor copy];
    id<MTLFunction> const object = descriptor.objectFunction, mesh = descriptor.meshFunction;
    struct v3dc_mesh ofMesh = {0}, ofObject = {0};
    NSUInteger groups = 0, none = 0;
    *why = BroadcomV3D71MeshSays(device, mesh, NO, &ofMesh, &none);
    if (*why == nil && object != nil) {
        *why = BroadcomV3D71MeshSays(device, object, YES, &ofObject, &groups);
    }
    if (*why != nil) {
        return nil;
    }
    // One length for both functions, so that the second finds what the first has written
    const NSUInteger payload = MAX(descriptor.payloadMemoryLength, (NSUInteger)MAX(ofMesh.payload, ofObject.payload));
    if (payload > kMostPayload) {
        *why = [NSString stringWithFormat:@"its payload is %lu bytes, and it can be %d at most", (unsigned long)payload, kMostPayload];
        return nil;
    }
    groups = descriptor.maxTotalThreadgroupsPerMeshGrid ?: groups ?: kUsualGroups;
    if (groups > kMostNamed) {
        *why = [NSString stringWithFormat:@"an object threadgroup of it may ask for %lu mesh threadgroups, and there can be %d at most", (unsigned long)groups, kMostNamed];
        return nil;
    }
    made->_payloadBytes = (uint32_t)(payload + 15) / 16 * 16;
    made->_mostGroups = (uint32_t)groups;
    made->_corners = ofMesh.corners;
    if (object != nil) {
        made->_object = stageOf(device, object, descriptor.maxTotalThreadsPerObjectThreadgroup, descriptor.requiredThreadsPerObjectThreadgroup,
                                descriptor.objectLinkedFunctions, descriptor, checked, NO, made->_payloadBytes);
        *why = made->_object.refused;
    }
    if (*why == nil) {
        made->_mesh = stageOf(device, mesh, descriptor.maxTotalThreadsPerMeshThreadgroup, descriptor.requiredThreadsPerMeshThreadgroup, descriptor.meshLinkedFunctions,
                              descriptor, checked, object != nil, made->_payloadBytes);
        *why = made->_mesh.refused;
    }
    return *why == nil ? made : nil;
}

+ (MTLRenderPipelineDescriptor *)renderPartOf:(MTLMeshRenderPipelineDescriptor *)from
{
    MTLRenderPipelineDescriptor *to = [MTLRenderPipelineDescriptor new];
    to.label = from.label ?: @"";
    to.vertexFunction = from.meshFunction;
    to.fragmentFunction = from.fragmentFunction;
    to.fragmentLinkedFunctions = from.fragmentLinkedFunctions;
    to.rasterSampleCount = from.rasterSampleCount;
    to.alphaToCoverageEnabled = from.isAlphaToCoverageEnabled;
    to.alphaToOneEnabled = from.isAlphaToOneEnabled;
    to.rasterizationEnabled = from.isRasterizationEnabled;
    to.maxVertexAmplificationCount = from.maxVertexAmplificationCount;
    to.depthAttachmentPixelFormat = from.depthAttachmentPixelFormat;
    to.stencilAttachmentPixelFormat = from.stencilAttachmentPixelFormat;
    to.supportIndirectCommandBuffers = from.supportIndirectCommandBuffers;
    to.binaryArchives = from.binaryArchives;
    for (NSUInteger i = 0; i < 8; i++) {
        to.colorAttachments[i] = from.colorAttachments[i];
    }
    // What Metal's own classes have beside their headers, the same on both
    MTLRenderPipelineDescriptor *const same = (MTLRenderPipelineDescriptor *)from;
#define TAKE(name, get, set) \
    if ([same respondsToSelector:@selector(get)] && [to respondsToSelector:@selector(set)]) { \
        to.name = same.name; \
    }
    TAKE(logicOperationEnabled, isLogicOperationEnabled, setLogicOperationEnabled:)
    TAKE(logicOperation, logicOperation, setLogicOperation:)
    TAKE(colorAttachmentMappingState, colorAttachmentMappingState, setColorAttachmentMappingState:)
    TAKE(sampleMask, sampleMask, setSampleMask:)
    TAKE(sampleCoverage, sampleCoverage, setSampleCoverage:)
    TAKE(sampleCoverageInvert, sampleCoverageInvert, setSampleCoverageInvert:)
    TAKE(openGLModeEnabled, openGLModeEnabled, setOpenGLModeEnabled:)
    TAKE(alphaTestEnabled, isAlphaTestEnabled, setAlphaTestEnabled:)
    TAKE(alphaTestFunction, alphaTestFunction, setAlphaTestFunction:)
    TAKE(pointSmoothEnabled, isPointSmoothEnabled, setPointSmoothEnabled:)
#undef TAKE
    return to;
}

@end

@implementation BroadcomV3D71MeshTotal
@end

static NSError *wrong(MTLCommandBufferError code, NSString *text)
{
    return [NSError errorWithDomain:MTLCommandBufferErrorDomain code:code
                           userInfo:@{NSLocalizedDescriptionKey : [@"A draw of meshes is left out: " stringByAppendingString:text]}];
}

@implementation BroadcomV3D71MeshDraw

- (BroadcomV3D71MeshStage *)stageOfObjects:(BOOL)ofObjects
{
    BroadcomV3D71MeshStage *stage = [BroadcomV3D71MeshStage new];
    stage->draw = self;
    stage->ofObjects = ofObjects;
    return stage;
}

/// Two parts of the draw in one piece of memory, `first` and `second` of so many bytes each. The memory that they had before goes: a loop of the command
/// buffer may run the same jobs again.
- (NSError *)take:(int)first bytes:(uint64_t)firstBytes and:(int)second bytes:(uint64_t)secondBytes
{
    total->bytes -= parts[first].length + parts[second].length;
    parts[first] = parts[second] = (struct BroadcomV3D71MeshPart){0};
    if (firstBytes > kMostBytes || secondBytes > kMostBytes || total->bytes + firstBytes + secondBytes > kMostBytes) {
        return wrong(MTLCommandBufferErrorOutOfMemory, [NSString stringWithFormat:@"the %@ of its pass take more than %d MB",
                                                                                  first == V3DC_MESH_PAYLOADS ? @"payloads" : @"meshes", kMostBytes >> 20]);
    }
    BroadcomV3D71Memory *memory = [BroadcomV3D71Memory memoryForJobWithLength:(NSUInteger)MAX(firstBytes + secondBytes, 64ull) device:device];
    if (memory == nil) {
        return wrong(MTLCommandBufferErrorOutOfMemory, @"there was no memory for what its functions write");
    }
    total->bytes += firstBytes + secondBytes;
    parts[first] = (struct BroadcomV3D71MeshPart){memory, 0, (uint32_t)memory.gpuAddress, (NSUInteger)firstBytes};
    parts[second] = (struct BroadcomV3D71MeshPart){memory, (NSUInteger)firstBytes, (uint32_t)(memory.gpuAddress + firstBytes), (NSUInteger)secondBytes};
    return nil;
}

- (uint32_t)primitivesIn:(uint64_t)slot
{
    const struct BroadcomV3D71MeshPart *p = &parts[V3DC_MESH_SLOTS];
    uint32_t count;
    memcpy(&count, (const uint8_t *)p->memory.contents + p->offset + slot * slotBytes, sizeof(count));
    return MIN(count, mostPrimitives);
}

- (void)dealloc
{
    total->bytes -= parts[V3DC_MESH_PAYLOADS].length + parts[V3DC_MESH_GRIDS].length + parts[V3DC_MESH_SLOTS].length + parts[V3DC_MESH_RECORDS].length;
}

@end

@implementation BroadcomV3D71MeshStage

- (BOOL)waits
{
    return !ofObjects && draw->pipeline.object != nil;
}

- (NSError *)count:(uint32_t[3])counts
{
    if (ofObjects) {
        draw->objects = 0;
        draw->meshes = 0;
        return nil;
    }
    draw->meshes = 0;
    if (!self.waits) {
        return nil;
    }
    const uint32_t most = draw->pipeline.mostGroups;
    const struct BroadcomV3D71MeshPart *grids = &draw->parts[V3DC_MESH_GRIDS];
    const uint8_t *bytes = draw->objects != 0 ? (const uint8_t *)grids->memory.contents + grids->offset : NULL;
    uint64_t all = 0;
    counts[0] = 0;
    for (uint64_t i = 0; i < draw->objects; i++) {
        uint32_t grid[3];
        memcpy(grid, bytes + i * kGridBytes, sizeof(grid));
        if (grid[0] == 0 || grid[1] == 0 || grid[2] == 0) {
            continue;
        }
        if (grid[0] > most || grid[1] > most || grid[2] > most || (uint64_t)grid[0] * grid[1] > most || (uint64_t)grid[0] * grid[1] * grid[2] > most) {
            return wrong(MTLCommandBufferErrorInvalidResource,
                         [NSString stringWithFormat:@"the object function %@ asks for %u x %u x %u mesh threadgroups, and its pipeline allows %u for each of its own",
                                                    draw->pipeline.object.function.name, grid[0], grid[1], grid[2], most]);
        }
        all += (uint64_t)grid[0] * grid[1] * grid[2];
    }
    if (all > kMostBytes / kRecordBytes) {
        return wrong(MTLCommandBufferErrorOutOfMemory, [NSString stringWithFormat:@"the meshes of its pass take more than %d MB", kMostBytes >> 20]);
    }
    counts[0] = (uint32_t)all;
    counts[1] = counts[2] = 1;
    return nil;
}

- (NSError *)takeMemoryFor:(const struct v3dc_kernel *)kernel counts:(const uint32_t[3])counts
{
    // (up to 2^96: what does not fit is caught by the first two)
    const uint64_t rows = (uint64_t)counts[0] * counts[1], all = rows > kMostBytes || rows * counts[2] > kMostBytes ? kMostBytes : rows * counts[2];
    if (ofObjects) {
        NSError *error = [draw take:V3DC_MESH_PAYLOADS bytes:all * draw->pipeline.payloadBytes and:V3DC_MESH_GRIDS bytes:all * kGridBytes];
        if (error != nil) {
            return error;
        }
        const struct BroadcomV3D71MeshPart *grids = &draw->parts[V3DC_MESH_GRIDS]; // one that says nothing asks for none
        memset((uint8_t *)grids->memory.contents + grids->offset, 0, grids->length);
        draw->objects = all;
        return nil;
    }
    draw->slotBytes = kernel->mesh.bytes;
    draw->mostPrimitives = kernel->mesh.primitives;
    NSError *error = [draw take:V3DC_MESH_SLOTS bytes:all * draw->slotBytes and:V3DC_MESH_RECORDS bytes:self.waits ? all * kRecordBytes : 0];
    if (error != nil) {
        return error;
    }
    const struct BroadcomV3D71MeshPart *slots = &draw->parts[V3DC_MESH_SLOTS], *records = &draw->parts[V3DC_MESH_RECORDS], *grids = &draw->parts[V3DC_MESH_GRIDS];
    for (uint64_t i = 0; i < all && draw->slotBytes != 0; i++) { // one that says no number has no primitives
        *(uint32_t *)((uint8_t *)slots->memory.contents + slots->offset + i * draw->slotBytes) = 0;
    }
    uint32_t *record = (uint32_t *)((uint8_t *)records->memory.contents + records->offset);
    for (uint64_t i = 0, done = 0; self.waits && i < draw->objects; i++) {
        const uint32_t *grid = (const uint32_t *)((const uint8_t *)grids->memory.contents + grids->offset + i * kGridBytes);
        const uint64_t of = (uint64_t)grid[0] * grid[1] * grid[2]; // (-count: has looked at them)
        for (uint64_t k = 0; k < of && done < all; k++, done++) {
            *record++ = (uint32_t)i;
            *record++ = (uint32_t)k;
        }
    }
    draw->meshes = all;
    return nil;
}

- (void)writeInto:(NSMutableString *)text
{
    static NSString *const names[] = {[V3DC_MESH_GRIDS] = @"grids", [V3DC_MESH_RECORDS] = @"records", [V3DC_MESH_PAYLOADS] = @"payloads", [V3DC_MESH_SLOTS] = @"slots"};
    for (int i = 0; i < 4; i++) {
        const struct BroadcomV3D71MeshPart *part = &draw->parts[i];
        const BOOL written = ofObjects ? i == V3DC_MESH_PAYLOADS || i == V3DC_MESH_GRIDS : i == V3DC_MESH_SLOTS;
        if (part->length == 0 || (ofObjects && !written)) {
            continue;
        }
        [text appendFormat:@"span %x %lx\n@%x ", part->address, (unsigned long)part->length, part->address];
        for (NSUInteger k = 0; k < part->length; k++) {
            [text appendFormat:@"%02x", ((const uint8_t *)part->memory.contents)[part->offset + k]];
        }
        [text appendString:@"\n"];
        if (written) {
            [text appendFormat:@"stored %@ %x %lx %lx 1 0\n", names[i], part->address, (unsigned long)part->length, (unsigned long)part->length];
        }
    }
}

@end
