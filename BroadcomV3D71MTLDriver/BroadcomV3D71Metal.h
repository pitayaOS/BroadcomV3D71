// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  BroadcomV3D71Metal.h
//  BroadcomV3D71MTLDriver
//
//  The classes that Metal has for a GPU's plug-in to build on, and no public header for. They are declared here as far
//  as this driver needs them, with the names and types that they have in macOS 26.5.
//

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

NS_ASSUME_NONNULL_BEGIN

/// Every device. It does the bookkeeping (limits by feature profile, families, libraries, the shader compiler's service) and leaves
/// the GPU to its subclass.
@interface _MTLDevice : NSObject
- (id<MTLLogState>)newLogStateWithDescriptor:(MTLLogStateDescriptor *)descriptor error:(NSError **)error;
- (instancetype)init;
- (void)getDefaultSamplePositions:(MTLSamplePosition *)positions count:(NSUInteger)count;
/// The dynamic libraries that a function's library names, those that they name themselves, and `libraries`, which are looked into first
- (nullable NSArray<id<MTLDynamicLibrary>> *)loadDynamicLibrariesForFunction:(id<MTLFunction>)function insertLibraries:(nullable NSArray<id<MTLDynamicLibrary>> *)libraries
                                                                    options:(NSUInteger)options error:(NSError **)error;
- (BOOL)validateDynamicLibraryURL:(NSURL *)url error:(NSError **)error;
/// All ways to make a dynamic library of a library end here. `descriptor` has it as `library`
- (nullable id<MTLDynamicLibrary>)_newDynamicLibraryWithDescriptor:(id)descriptor computeDescriptor:(nullable id)compute error:(NSError **)error;
@end


/// What a device's compiled programs are for, as Metal's loader asks it
typedef struct {
    uint16_t major;
    uint8_t minor, patch;
} MTLTargetDeviceArchVersion;

@interface MTLTargetDeviceArchitecture : NSObject
@property (nonatomic) uint32_t cpuType, subType;
@property (nonatomic) MTLTargetDeviceArchVersion version;
@property (nonatomic) uint64_t driverVersion;
@property (readonly, nonatomic) uint32_t versionCombined;
@end

/// The kind of this GPU's programs, where a file says the kind of CPU: 64-bit (the highest byte), and "V3D". Not a number of Apple's.
enum { kBroadcomV3D71CPUType = 0x01563344 };

@interface MTLArchitecture (BroadcomV3D71)
- (instancetype)initWithCPUType:(int)type cpuSubtype:(int)subtype;
@end

@interface _MTLObjectWithLabel : NSObject
@property (nullable, copy, atomic) NSString *label;
@end

@interface _MTLAllocation : _MTLObjectWithLabel
@end

/// A dynamic library. It keeps the library's functions as AIR, `airData`, which is a whole compiled library
@interface _MTLDynamicLibrary : _MTLObjectWithLabel
- (nullable instancetype)initWithLibrary:(id<MTLLibrary>)library binaryData:(NSObject<OS_dispatch_data> *)data device:(id<MTLDevice>)device error:(NSError **)error;
- (nullable instancetype)initWithURL:(NSURL *)url device:(id<MTLDevice>)device options:(NSUInteger)options error:(NSError **)error;
@property (readonly, nullable) NSObject<OS_dispatch_data> *airData;
@end

/// A buffer or a texture. It has little but the label, and "no" for what only some GPUs have.
@interface _MTLResource : _MTLAllocation
- (instancetype)init;
@property (readonly) MTLBufferSparseTier sparseBufferTier;
@property (readonly) MTLTextureSparseTier sparseTextureTier;
- (nullable id<MTLTensor>)newTensorWithDescriptor:(MTLTensorDescriptor *)descriptor offset:(NSUInteger)offset error:(NSError **)error;
- (nullable id<MTLTexture>)newTextureViewWithDescriptor:(MTLTextureViewDescriptor *)descriptor;
@end

/// It keeps the type and the options, and answers storageMode, cpuCacheMode, hazardTrackingMode and resourceOptions from them. Its
/// newBufferWithLength:options:offset: and newTextureWithDescriptor:offset: call the same with "atOffset:".
@interface _MTLHeap : _MTLAllocation
- (instancetype)initWithType:(MTLHeapType)type options:(MTLResourceOptions)options;
@property (readonly) MTLStorageMode storageMode;
@property (readonly) MTLCPUCacheMode cpuCacheMode;
@property (readonly) MTLHazardTrackingMode hazardTrackingMode;
@property (readonly) MTLResourceOptions resourceOptions;
@property (readonly) MTLHeapType type;
- (nullable id<MTLBuffer>)newBufferWithLength:(NSUInteger)length options:(MTLResourceOptions)options offset:(NSUInteger)offset;
- (nullable id<MTLTexture>)newTextureWithDescriptor:(MTLTextureDescriptor *)descriptor offset:(NSUInteger)offset;
- (nullable id<MTLAccelerationStructure>)newAccelerationStructureWithSize:(NSUInteger)size;
- (nullable id<MTLAccelerationStructure>)newAccelerationStructureWithDescriptor:(MTLAccelerationStructureDescriptor *)descriptor;
- (nullable id<MTLAccelerationStructure>)newAccelerationStructureWithSize:(NSUInteger)size offset:(NSUInteger)offset;
- (nullable id<MTLAccelerationStructure>)newAccelerationStructureWithDescriptor:(MTLAccelerationStructureDescriptor *)descriptor offset:(NSUInteger)offset;
@end

/// It keeps the device, the label and the descriptor's pixel format. All of MTLSamplerState.
@interface _MTLSamplerState : NSObject
- (instancetype)initWithDevice:(id<MTLDevice>)device samplerDescriptor:(MTLSamplerDescriptor *)descriptor;
@end

/// It keeps the device and the label. All of MTLDepthStencilState.
@interface _MTLDepthStencilState : NSObject
- (instancetype)initWithDevice:(id<MTLDevice>)device depthStencilDescriptor:(MTLDepthStencilDescriptor *)descriptor;
@end

/// A function of a library. Its bitcode is the function alone, in LLVM's wrapper, with the constants that it was made with put in.
@interface NSObject (BroadcomV3D71Function)
- (dispatch_data_t)bitcodeData;
- (NSUInteger)bitcodeType; // 0: AIR. 1, 2 and 3: the forms of Apple's renderers for OpenGL, for OpenCL and for OpenGL ES, see bitcodeOf()
- (NSData *)pluginData;       // and what that renderer says beside it
@end

@interface _MTLFence : _MTLObjectWithLabel
@end

/// Metal's own event between programs. (It inherits from a class of IOSurface's, which counts.)
@interface _MTLSharedEvent : NSObject <MTLSharedEvent>
- (instancetype)initWithOptions:(NSUInteger)options;
@end

/// What an argument buffer has, for Metal: it keeps the structure for itself. The device makes one for a structure, Metal calls
/// -setStructType:withDevice:, and then the device's -newArgumentEncoderWithLayout:.
@interface _MTLIndirectArgumentBufferLayout : NSObject
- (void)setStructType:(MTLStructType *)type withDevice:(id<MTLDevice>)device;
- (NSUInteger)encodedLength;
- (NSUInteger)alignment;
@end

/// It keeps the layout, the device and the label, and its methods do nothing.
@interface _MTLIndirectArgumentEncoder : _MTLObjectWithLabel
- (instancetype)initWithLayout:(_MTLIndirectArgumentBufferLayout *)layout device:(id<MTLDevice>)device;
@property (readonly) id<MTLDevice> device;
@end

/// What a member of an argument buffer's structure or an element of an array in it is, beside its MTLDataType: of a number its size and
/// alignment, which tell a packed vector from another
@interface NSObject (BroadcomV3D71ArgumentTypes)
- (nullable id)indirectArgumentType;        // of an MTLStructMember
- (nullable id)elementIndirectArgumentType; // of an MTLArrayType
- (NSUInteger)indirectConstantAlignment;    // of what these answer, for numbers alone
- (NSUInteger)indirectConstantDataSize;
@end

/// What a function takes, as its library has it: a method of Metal's functions gives the data, and Metal's class reads it
@interface NSObject (BroadcomV3D71Reflection)
- (nullable NSObject<OS_dispatch_data> *)reflectionData;
- (BOOL)needsFunctionConstantValues;
- (nullable id<MTLFunction>)newSpecializedFunctionWithDescriptor:(MTLFunctionDescriptor *)descriptor destinationArchive:(nullable id)archive
                                                   functionCache:(nullable id)cache error:(NSError *_Nullable *_Nullable)error;
- (nullable instancetype)initWithDevice:(id<MTLDevice>)device libReflectionData:(NSObject<OS_dispatch_data> *)data functionType:(MTLFunctionType)type;
- (nullable NSArray<id<MTLBinding>> *)bindings;
- (nullable NSArray *)arguments; // of MTLArgument, an old class that programs still ask for
@end

/// The same of a whole pipeline, with what its descriptor says of the attributes: Metal's classes again, whose methods these are
@interface NSObject (BroadcomV3D71PipelineReflection)
- (nullable NSObject<OS_dispatch_data> *)newSerializedVertexDataWithFlags:(NSUInteger)flags options:(MTLPipelineOption)options
                                                                    error:(NSError *_Nullable *_Nullable)error; // of an MTLRenderPipelineDescriptor
- (nullable NSObject<OS_dispatch_data> *)newSerializedComputeDataWithFlags:(NSUInteger)flags options:(MTLPipelineOption)options;
- (nullable instancetype)initWithVertexData:(NSObject<OS_dispatch_data> *)vertex fragmentData:(nullable NSObject<OS_dispatch_data> *)fragment
                 serializedVertexDescriptor:(nullable NSObject<OS_dispatch_data> *)attributes device:(id<MTLDevice>)device
                                    options:(MTLPipelineOption)options flags:(uint64_t)flags;
- (nullable instancetype)initWithObjectData:(nullable NSObject<OS_dispatch_data> *)object meshData:(NSObject<OS_dispatch_data> *)mesh
                               fragmentData:(nullable NSObject<OS_dispatch_data> *)fragment device:(id<MTLDevice>)device
                                    options:(MTLPipelineOption)options flags:(uint64_t)flags;
- (nullable instancetype)initWithTileData:(NSObject<OS_dispatch_data> *)tile functionType:(NSUInteger)type device:(id<MTLDevice>)device
                                  options:(MTLPipelineOption)options flags:(uint64_t)flags;
- (nullable instancetype)initWithSerializedData:(NSObject<OS_dispatch_data> *)kernel
                 serializedStageInputDescriptor:(nullable NSObject<OS_dispatch_data> *)attributes device:(id<MTLDevice>)device
                                        options:(MTLPipelineOption)options flags:(uint64_t)flags;
@end

/// What Metal's own descriptor has beside its header: a logic operation instead of blending, for OpenGL, in the order that
/// compiler/pipeline.c lists, 1 for a pipeline that goes by an encoder's setColorAttachmentMap:
@interface MTLRenderPipelineDescriptor (BroadcomV3D71)
@property (nonatomic, getter=isLogicOperationEnabled) BOOL logicOperationEnabled;
@property (nonatomic) NSUInteger logicOperation;
@property (nonatomic) NSInteger colorAttachmentMappingState;
@property (nonatomic) uint64_t sampleMask;    // also for OpenGL: the samples that are drawn,
@property (nonatomic) float sampleCoverage;   // and what part of them
@property (nonatomic) BOOL sampleCoverageInvert; // the others instead, as OpenGL has it (an Apple M4 does not do it, though it is asked to)
@property (nonatomic) BOOL openGLModeEnabled; // the one above counts
@property (nonatomic) uint8_t clipDistanceEnableMask; // the distances from planes that cut: all, if nothing is said
@property (nonatomic, getter=isAlphaTestEnabled) BOOL alphaTestEnabled;
@property (nonatomic) MTLCompareFunction alphaTestFunction; // with the encoder's setAlphaTestReferenceValue:
@property (nonatomic, getter=isPointSmoothEnabled) BOOL pointSmoothEnabled;
@end

/// And a pass's. Tried on an Apple M4: in OpenGL's mode a draw is seen from -w to w in depth, not from 0 (the viewport's range stays what w gives, so
/// OpenGL's 0 to 1 comes as 0.5 to 1), and a point's own y is counted from below. The pipelines' settings of the like change nothing there.
@interface MTLRenderPassDescriptor (BroadcomV3D71)
@property (nonatomic) BOOL openGLModeEnabled;
@property (nonatomic) BOOL pointCoordYFlipEnabled;
@end

/// And an attachment's: the pass's first line is the picture's last. OpenGL ES asks for it of the surface of a window.
@interface MTLRenderPassAttachmentDescriptor (BroadcomV3D71)
@property (nonatomic) BOOL yInvert;
@end

/// It keeps the device, the label and a few of the descriptor's numbers, and answers most of MTLRenderPipelineState with nothing.
/// The device has to be a _MTLDevice and the descriptor one of Metal's. A subclass of _MTLDevice makes its pipelines itself: without
/// that a program gets nil.
@interface _MTLRenderPipelineState : NSObject
- (instancetype)initWithDevice:(id<MTLDevice>)device pipelineStateDescriptor:(MTLRenderPipelineDescriptor *)descriptor;
@end

/// (_MTLCommandQueue, below:) It keeps the command buffers of a program in the order of their enqueueing and hands those that are committed, on a queue of
/// its own, to -submitCommandBuffers:count:, which is the subclass's. The subclass tells each buffer when it is scheduled, and the
/// queue when it is completed. Times are those of mach_absolute_time().
@interface _MTLComputePipelineState : NSObject
- (instancetype)initWithDevice:(id<MTLDevice>)device pipelineStateDescriptor:(MTLComputePipelineDescriptor *)descriptor;
@end

@interface _MTLCommandQueue : _MTLObjectWithLabel
- (instancetype)initWithDevice:(id<MTLDevice>)device descriptor:(MTLCommandQueueDescriptor *)descriptor;
- (id<MTLCommandBuffer>)commandBufferWithDescriptor:(MTLCommandBufferDescriptor *)descriptor;
- (void)commandBufferDidComplete:(id<MTLCommandBuffer>)buffer startTime:(uint64_t)start completionTime:(uint64_t)end error:(nullable NSError *)error;
@end

/// _MTLLogState: the messages in its buffer become text, and its handlers are told
@interface NSObject (BroadcomV3D71Log)
- (void)decodeLog;
@end

/// It does what a program sees of a command buffer but the encoders: status, handlers, waiting, committing.
@interface _MTLCommandBuffer : _MTLObjectWithLabel
- (instancetype)initWithQueue:(id<MTLCommandQueue>)queue retainedReferences:(BOOL)retained;
- (void)didScheduleWithStartTime:(uint64_t)start endTime:(uint64_t)end error:(nullable NSError *)error;
@property (nonatomic) MTLCommandBufferErrorOption errorOptions; // those of the program's that the device says it has
@end

/// One of the objects in the error of a command buffer (MTLCommandBufferEncoderInfoErrorKey)
@interface _MTLCommandBufferEncoderInfo : NSObject
@property (nonatomic) MTLCommandEncoderErrorState errorState;
@end

/// Metal's archive of compiled pipelines. It opens and writes files, and takes what a device of its own family puts into it.
@interface _MTLBinaryArchive : _MTLObjectWithLabel
- (nullable instancetype)initWithDevice:(id<MTLDevice>)device descriptor:(MTLBinaryArchiveDescriptor *)descriptor
                                  error:(NSError *_Nullable *_Nullable)error;
@end

/// What a program without public headers makes a buffer of
@interface MTLBufferDescriptor : NSObject
@property (readonly) NSUInteger length, alignment, resourceOptions;
@property (readonly) uint64_t pinnedGPUAddress, parentGPUAddress;
@property (readonly) NSInteger placementSparsePageSize;
@property (nullable, readonly) void *contents;
@property (readonly) BOOL noCopy;
@property (nullable, readonly) void (^deallocator)(void *, NSUInteger);
@property (nullable, readonly) IOSurfaceRef iosurface;
@end

/// What all encoders share: it tells the command buffer which encoder is open, and keeps labels and debug groups.
@interface _MTLCommandEncoder : _MTLObjectWithLabel
- (instancetype)initWithCommandBuffer:(id<MTLCommandBuffer>)buffer;
- (void)endEncoding;
@property (readonly) id<MTLDevice> device;
@property (readonly) id<MTLCommandBuffer> commandBuffer;
@end

/// A parallel encoder is none of those: it has a maker of its own, and with its -endEncoding the command buffer has no
/// open encoder any more.
@interface _MTLParallelRenderCommandEncoder : _MTLObjectWithLabel
- (instancetype)initWithCommandBuffer:(id<MTLCommandBuffer>)buffer renderPassDescriptor:(MTLRenderPassDescriptor *)descriptor;
- (void)endEncoding;
@property (readonly) id<MTLDevice> device;
@property (nullable, readonly) id<MTLCommandBuffer> commandBuffer;
@end

/// What a program asks of an object of `class` that the object does not have, so that the program does not end there with
/// "unrecognized selector": for a class's +load. Two kinds of calls are answered with nothing or zero, and said once to the device's log:
/// those that Metal's base class has only to refuse them, and those of the protocols of
/// the class that nobody has written. -respondsToSelector: still says NO of the second kind, so that whoever asks first takes the way
/// that needs no such method. What is in no protocol, returns more than a word, or would call a block when it is done still ends the
/// program, and the log says what it was.
void BroadcomV3D71AnswerMissing(Class class);

/// Metal has a second protocol for each kind of object, like MTLBufferSPI for MTLBuffer, without a public header. This adds those
/// of `names` that this system has to `class`, as Metal asks some objects whether they conform. In a class's +load.
void BroadcomV3D71AddProtocols(Class class, const char *const _Nonnull *_Nonnull names, unsigned count);

/// For a class's +resolveInstanceMethod:, while much of a protocol is not written: gives `class` a method for `selector`, if one of
/// the protocols `names` has it, that says once to the device's log what was asked and does nothing; it returns nothing, or zero.
/// So a program goes on past what this driver cannot do yet, with a picture that lacks it, and the log says what to write next. If
/// what was asked for is work (a draw, a dispatch, a copy, an encoder), its command buffer ends with an error.
/// NO: the protocols have no such method.
BOOL BroadcomV3D71AnswerNothing(Class class, SEL selector, const char *const _Nonnull *_Nonnull names, unsigned count);

NS_ASSUME_NONNULL_END
