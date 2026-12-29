// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  pictures.m
//
//  pictures <folder> <picture>...: pictures of macOS's own frameworks, each into <folder>/<name>.raw, 128 x 128 pixels of RGBA with 32-bit floats a channel, with the device that
//  tools/programs/pretend.m gives: ours with a GPU in software (build/soft/soft.dylib), or with V3DREAL=1 this Mac's own. tools/soft/compare.py compares two folders, and
//  tools/soft.sh does all of it. pictures --list [<start of a name>]: the names that there are.
//  <picture>: ci:<filter> (Core Image, from a picture with edges, a ramp and an alpha), cik:<way> (functions that a program brings to Core Image), hdr:<way> (pictures of high range),
//  scn:<kind> (SceneKit), sk:<kind> (SpriteKit), mps:<kernel>:<format>, mfx:<format> (MetalFX's spatial scaler, from
//  a quarter of the pixels; tools/soft/learned.m tries it with pictures that need no other GPU), own:<kind> (functions of ours). Results that are numbers and no picture (histograms) go into <name>.numbers, 32-bit floats.
//
//  Each picture has a line "picture <name>" in the error output before it, so that what the driver says belongs to one. A picture that takes longer than V3DLIMIT seconds (60), or that ends
//  the program, is told, and the program starts itself again for those after it.
//
#import <AppKit/AppKit.h>
#import <CoreImage/CoreImage.h>
#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>
#import <MetalPerformanceShaders/MetalPerformanceShaders.h>
#import <SceneKit/SceneKit.h>
#import <SpriteKit/SpriteKit.h>
#import "again.h"

extern id<MTLDevice> pretendDevice(void);
enum { SIDE = 128 };
static id<MTLDevice> device;
static id<MTLCommandQueue> queue;

/// The picture that filters get: a ramp in each colour, a disc, bars of one and two pixels, a corner that is half clear
static void paint(uint8_t *to, int which)
{
    for (int y = 0; y < SIDE; y++) {
        for (int x = 0; x < SIDE; x++, to += 4) {
            const BOOL disc = (x - 80) * (x - 80) + (y - 48) * (y - 48) < 30 * 30, bars = y > 96 && (x / (x < 64 ? 1 : 2)) % 2;
            const int alpha = x < 32 && y < 32 ? 128 : 255;
            const int c[3] = {which ? 255 - x : 2 * x, which ? 2 * y : disc ? 230 : y, bars ? 255 : disc ? 40 : 128 - x / 2};
            for (int k = 0; k < 3; k++) {
                to[k] = (uint8_t)(MIN(MAX(c[k], 0), 255) * alpha / 255);
            }
            to[3] = (uint8_t)alpha;
        }
    }
}

static CIImage *image(int which)
{
    NSMutableData *data = [NSMutableData dataWithLength:SIDE * SIDE * 4];
    paint(data.mutableBytes, which);
    return [CIImage imageWithBitmapData:data bytesPerRow:SIDE * 4 size:CGSizeMake(SIDE, SIDE) format:kCIFormatRGBA8 colorSpace:CGColorSpaceCreateWithName(kCGColorSpaceSRGB)];
}

/// What Core Image makes of a picture, as floats
static BOOL rendered(CIImage *out, float *to)
{
    static CIContext *context;
    context = context ?: [CIContext contextWithMTLDevice:device options:@{kCIContextCacheIntermediates : @NO}];
    if (out == nil) {
        printf("no picture for these inputs\n");
        return NO;
    }
    [context render:out toBitmap:to rowBytes:SIDE * 16 bounds:CGRectMake(0, 0, SIDE, SIDE) format:kCIFormatRGBAf colorSpace:CGColorSpaceCreateWithName(kCGColorSpaceExtendedSRGB)];
    return YES;
}

static BOOL filter(NSString *name, float *to)
{
    CIFilter *f = [CIFilter filterWithName:name];
    [f setDefaults];
    for (NSString *key in f.inputKeys) {
        NSString *of = f.attributes[key][kCIAttributeClass];
        if ([of isEqual:@"CIImage"]) {
            [f setValue:image([key isEqual:@"inputImage"] ? 0 : 1) forKey:key];
        } else if ([key isEqual:kCIInputExtentKey]) {
            [f setValue:[CIVector vectorWithCGRect:CGRectMake(0, 0, SIDE, SIDE)] forKey:key];
        } else if ([key isEqual:kCIInputCenterKey]) {
            [f setValue:[CIVector vectorWithX:70 Y:60] forKey:key];
        } else if ([key isEqual:@"inputMessage"]) {
            [f setValue:[of isEqual:@"NSData"] ? (id)[@"123456789012" dataUsingEncoding:NSASCIIStringEncoding] : (id)@"123456789012" forKey:key];
        } else if ([key isEqual:kCIInputTimeKey]) {
            [f setValue:@0.4 forKey:key];
        } else if ([name isEqual:@"CIDroste"] && [key hasPrefix:@"inputInsetPoint"]) { // (those of its own lie outside of the picture, and then no place is a number)
            [f setValue:[key hasSuffix:@"0"] ? [CIVector vectorWithX:40 Y:44] : [CIVector vectorWithX:80 Y:90] forKey:key];
        }
    }
    return rendered(f.outputImage, to);
}

/// Core Image with functions of the program's own: in the old language ("string"), in Metal's language as text ("source"), and out of a library that was made before ("library", which
/// tools/soft/build.sh makes of kernels.ci.metal); one of each kind: a colour, a place, any place
static BOOL brought(NSString *way, float *to)
{
    NSArray<CIKernel *> *kernels = nil;
    NSError *error = nil;
    if ([way isEqual:@"string"]) {
        kernels = [CIKernel kernelsWithString:@"kernel vec4 tinted(__sample s, float by) { return vec4(s.b * by, s.r, s.g, s.a); }"
            "kernel vec2 waved(float by) { return destCoord() + vec2(by * sin(destCoord().y / 9.0), 0.0); }"
            "kernel vec4 spread(sampler s, float by) { vec2 d = destCoord(); return 0.5 * (sample(s, samplerTransform(s, d + vec2(by, 0.0))) + sample(s, samplerTransform(s, d - vec2(0.0, by)))); }"];
    } else {
        NSURL *beside = [[NSURL fileURLWithPath:NSProcessInfo.processInfo.arguments[0]].URLByDeletingLastPathComponent URLByAppendingPathComponent:[way isEqual:@"source"] ? @"kernels.ci.metal" : @"kernels.ci.metallib"];
        if ([way isEqual:@"source"]) {
            kernels = [CIKernel kernelsWithMetalString:[NSString stringWithContentsOfURL:beside encoding:NSUTF8StringEncoding error:&error] error:&error];
        } else {
            NSData *data = [NSData dataWithContentsOfURL:beside];
            CIKernel *all[3] = {[CIColorKernel kernelWithFunctionName:@"tinted" fromMetalLibraryData:data error:&error], [CIWarpKernel kernelWithFunctionName:@"waved" fromMetalLibraryData:data error:&error],
                                [CIKernel kernelWithFunctionName:@"spread" fromMetalLibraryData:data error:&error]};
            kernels = all[0] != nil && all[1] != nil && all[2] != nil ? [NSArray arrayWithObjects:all count:3] : nil;
        }
    }
    CIImage *now = image(0);
    const CGRect whole = CGRectMake(0, 0, SIDE, SIDE);
    unsigned used = 0;
    for (CIKernel *k in kernels) {
        if ([k.name isEqual:@"tinted"]) {
            now = [(CIColorKernel *)k applyWithExtent:whole arguments:@[now, @0.7]];
        } else if ([k.name isEqual:@"waved"]) {
            now = [(CIWarpKernel *)k applyWithExtent:whole roiCallback:^(int index, CGRect rect) { return CGRectInset(rect, -8, 0); } inputImage:now arguments:@[@5.5]];
        } else if ([k.name isEqual:@"spread"]) {
            now = [k applyWithExtent:whole roiCallback:^(int index, CGRect rect) { return CGRectInset(rect, -8, -8); } arguments:@[now, @3.5]];
        }
        used++;
    }
    if (used != 3) {
        printf("%u of 3 kernels: %s\n", used, error.localizedDescription.UTF8String);
        return NO;
    }
    return rendered(now, to);
}

/// Pictures of high range: "map" puts a gain map on a picture as an iPhone's photographs have one, "photo" does so by way of a file (made by this Mac's GPU: tools/soft.sh lets that run first, and
/// both read the same), "tone" brings it back to an ordinary screen
static BOOL range(NSString *way, float *to)
{
    CIImage *base = image(0), *map = [image(1) imageByApplyingTransform:CGAffineTransformMakeScale(.5, .5)];
    map = [[map imageByApplyingFilter:@"CIColorMonochrome" withInputParameters:@{kCIInputColorKey : [CIColor colorWithRed:1 green:1 blue:1]}] imageBySettingProperties:@{}];
    if ([way isEqual:@"photo"]) {
        NSString *path = [[NSProcessInfo.processInfo.arguments[0] stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"photo.heic"];
        if (getenv("V3DREAL") != NULL) {
            CIContext *context = [CIContext contextWithMTLDevice:device];
            CIImage *bright = [base imageByApplyingFilter:@"CIExposureAdjust" withInputParameters:@{kCIInputEVKey : @1.5}];
            NSError *error = nil;
            if (![context writeHEIFRepresentationOfImage:base toURL:[NSURL fileURLWithPath:path] format:kCIFormatRGBA8 colorSpace:CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3)
                                                 options:@{kCIImageRepresentationHDRImage : bright} error:&error]) {
                printf("no photograph: %s\n", error.localizedDescription.UTF8String);
                return NO;
            }
        }
        return rendered([CIImage imageWithContentsOfURL:[NSURL fileURLWithPath:path] options:@{kCIImageExpandToHDR : @YES}], to);
    }
    CIImage *out = [base imageByApplyingGainMap:map headroom:4];
    if ([way isEqual:@"tone"]) {
        out = [out imageByApplyingFilter:@"CIToneMapHeadroom" withInputParameters:@{@"inputSourceHeadroom" : @4, @"inputTargetHeadroom" : @1}];
    }
    return rendered(out, to);
}

static id<MTLTexture> texture(MTLPixelFormat format, MTLStorageMode mode)
{
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:SIDE height:SIDE mipmapped:NO];
    t.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
    t.storageMode = mode;
    return [device newTextureWithDescriptor:t];
}

static BOOL ran(id<MTLCommandBuffer> buffer)
{
    [buffer commit];
    [buffer waitUntilCompleted];
    if (buffer.error != nil) {
        printf("wrong: %s\n", buffer.error.localizedDescription.UTF8String);
    }
    return buffer.error == nil;
}

/// The formats that the kernels of MPS are tried with: the bytes and the channels of a pixel
static const struct { const char *name; MTLPixelFormat format; int bytes, channels; } kFormats[] = {
    {"rgba8", MTLPixelFormatRGBA8Unorm, 4, 4}, {"bgra8", MTLPixelFormatBGRA8Unorm, 4, 4}, {"r8", MTLPixelFormatR8Unorm, 1, 1}, {"rgba16f", MTLPixelFormatRGBA16Float, 8, 4},
    {"r32f", MTLPixelFormatR32Float, 4, 1}, {"rgb10a2", MTLPixelFormatRGB10A2Unorm, 4, 4}, {"rgba32f", MTLPixelFormatRGBA32Float, 16, 4},
};
enum { kFormatCount = sizeof(kFormats) / sizeof(kFormats[0]) };

static int formatOf(id<MTLTexture> t)
{
    int f = 0;
    while (kFormats[f].format != t.pixelFormat) {
        f++;
    }
    return f;
}

/// A texture's pixels as floats
static void taken(id<MTLTexture> from, float *to)
{
    const int f = formatOf(from), size = kFormats[f].bytes, channels = kFormats[f].channels;
    uint8_t *all = calloc(SIDE * SIDE, 16);
    [from getBytes:all bytesPerRow:SIDE * (NSUInteger)size fromRegion:MTLRegionMake2D(0, 0, from.width, from.height) mipmapLevel:0];
    for (int i = 0; i < SIDE * SIDE; i++, to += 4) {
        const uint8_t *p = all + i * size;
        to[0] = to[1] = to[2] = 0;
        to[3] = 1;
        for (int k = 0; k < channels; k++) {
            if (from.pixelFormat == MTLPixelFormatRGB10A2Unorm) {
                to[k] = k < 3 ? (float)(*(const uint32_t *)p >> 10 * k & 1023) / 1023 : (float)(*(const uint32_t *)p >> 30) / 3;
            } else {
                const int at = from.pixelFormat == MTLPixelFormatBGRA8Unorm && k != 3 ? 2 - k : k, each = size / channels;
                to[k] = each == 1 ? p[at] / 255.0f : each == 2 ? (float)((const __fp16 *)p)[at] : ((const float *)p)[at];
            }
        }
    }
    free(all);
}

/// The picture of paint() in a texture of any of those formats
static id<MTLTexture> painted(int which, int f)
{
    id<MTLTexture> t = texture(kFormats[f].format, MTLStorageModeShared);
    uint8_t *bytes = malloc(SIDE * SIDE * 4), *all = calloc(SIDE * SIDE, 16);
    paint(bytes, which);
    for (int i = 0; i < SIDE * SIDE; i++) {
        uint8_t *p = all + i * kFormats[f].bytes;
        const uint8_t *c = bytes + 4 * i;
        switch (t.pixelFormat) {
        case MTLPixelFormatRGB10A2Unorm: *(uint32_t *)p = c[0] * 1023u / 255 | (c[1] * 1023u / 255) << 10 | (c[2] * 1023u / 255) << 20 | (c[3] * 3u / 255) << 30; break;
        case MTLPixelFormatRGBA16Float: for (int k = 0; k < 4; k++) ((__fp16 *)p)[k] = c[k] / 255.0f; break;
        case MTLPixelFormatRGBA32Float: for (int k = 0; k < 4; k++) ((float *)p)[k] = c[k] / 255.0f; break;
        case MTLPixelFormatR32Float: *(float *)p = c[0] / 255.0f; break;
        case MTLPixelFormatR8Unorm: *p = c[0]; break;
        default: for (int k = 0; k < 4; k++) p[k] = c[t.pixelFormat == MTLPixelFormatBGRA8Unorm && k != 3 ? 2 - k : k];
        }
    }
    [t replaceRegion:MTLRegionMake2D(0, 0, SIDE, SIDE) mipmapLevel:0 withBytes:all bytesPerRow:SIDE * (NSUInteger)kFormats[f].bytes];
    free(bytes);
    free(all);
    return t;
}

static MTLRenderPassDescriptor *passInto(id<MTLTexture> t, id<MTLTexture> depth)
{
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = t;
    p.colorAttachments[0].loadAction = MTLLoadActionClear;
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    p.colorAttachments[0].clearColor = MTLClearColorMake(0.1, 0.2, 0.3, 1);
    p.depthAttachment.texture = depth;
    p.depthAttachment.loadAction = MTLLoadActionClear;
    p.depthAttachment.clearDepth = 1;
    return p;
}

static NSArray<NSString *> *kinds(NSString *of)
{
    return [([of isEqual:@"scn"] ? @"plain clear pbr shadow slanted onelevel fog finer morph text floor changed surrounded bright blurred skin copies" : @"plain shader nostencil effect light label crop add multiply tiles warp")
        componentsSeparatedByString:@" "];
}

/// What a scene has beside its box and its ball
static void added(NSString *kind, SCNScene *scene, SCNNode *box, SCNNode *ball, SCNNode *camera)
{
    if ([kind isEqual:@"fog"]) {
        scene.fogColor = NSColor.whiteColor;
        scene.fogStartDistance = 3;
        scene.fogEndDistance = 7;
    } else if ([kind isEqual:@"finer"]) {
        ball.geometry.subdivisionLevel = 1;
    } else if ([kind isEqual:@"morph"]) {
        ball.morpher = [SCNMorpher new];
        ball.morpher.targets = @[ [SCNSphere sphereWithRadius:1.2] ];
        [ball.morpher setWeight:.5 forTargetAtIndex:0];
    } else if ([kind isEqual:@"text"]) {
        SCNNode *text = [SCNNode nodeWithGeometry:[SCNText textWithString:@"V3D" extrusionDepth:1]];
        text.scale = SCNVector3Make(.08, .08, .08);
        text.position = SCNVector3Make(-1.8, -2.2, 0);
        [scene.rootNode addChildNode:text];
    } else if ([kind isEqual:@"floor"]) {
        SCNFloor *floor = [SCNFloor floor];
        floor.reflectivity = .4;
        SCNNode *n = [SCNNode nodeWithGeometry:floor];
        n.position = SCNVector3Make(0, -1.2, 0);
        [scene.rootNode addChildNode:n];
    } else if ([kind isEqual:@"changed"]) { // a program's own lines in SceneKit's functions
        ball.geometry.firstMaterial.shaderModifiers = @{SCNShaderModifierEntryPointGeometry : @"_geometry.position.xyz *= 1.0 + 0.2 * sin(_geometry.position.y * 8.0);",
                                                       SCNShaderModifierEntryPointFragment : @"_output.color.b = 0.5 + 0.5 * _surface.normal.z;"};
    } else if ([kind isEqual:@"surrounded"]) {
        NSMutableArray *sides = [NSMutableArray array];
        for (int k = 0; k < 6; k++) {
            [sides addObject:[NSColor colorWithSRGBRed:k % 2 green:k / 2 % 2 blue:k / 4 alpha:1]];
        }
        NSMutableArray *images = [NSMutableArray array];
        for (NSColor *c in sides) {
            CGContextRef one = CGBitmapContextCreate(NULL, 16, 16, 8, 64, CGColorSpaceCreateWithName(kCGColorSpaceSRGB), (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
            CGContextSetFillColorWithColor(one, c.CGColor);
            CGContextFillRect(one, CGRectMake(0, 0, 16, 16));
            [images addObject:(__bridge_transfer id)CGBitmapContextCreateImage(one)];
        }
        scene.background.contents = images;
        ball.geometry.firstMaterial.reflective.contents = images;
        ball.geometry.firstMaterial.reflective.maxAnisotropy = 1;
    } else if ([kind isEqual:@"bright"]) {
        camera.camera.wantsHDR = YES;
        camera.camera.bloomIntensity = 1;
        camera.camera.bloomThreshold = .5;
        camera.camera.wantsExposureAdaptation = NO;
    } else if ([kind isEqual:@"blurred"]) {
        camera.camera.wantsDepthOfField = YES;
        camera.camera.focusDistance = 3;
        camera.camera.fStop = .5;
    } else if ([kind isEqual:@"skin"]) { // the box hangs on two bones
        SCNNode *low = [SCNNode node], *high = [SCNNode node];
        high.eulerAngles = SCNVector3Make(0, 0, .5);
        [scene.rootNode addChildNode:low];
        [scene.rootNode addChildNode:high];
        SCNGeometrySource *places = [box.geometry geometrySourcesForSemantic:SCNGeometrySourceSemanticVertex].firstObject;
        const NSInteger count = places.vectorCount;
        NSMutableData *weights = [NSMutableData dataWithLength:(NSUInteger)count * 8], *which = [NSMutableData dataWithLength:(NSUInteger)count * 2];
        for (NSInteger i = 0; i < count; i++) {
            const float y = *(const float *)((const char *)places.data.bytes + places.dataOffset + i * places.dataStride + places.bytesPerComponent), share = fminf(fmaxf(y / 1.6f + .5f, 0), 1);
            ((float *)weights.mutableBytes)[2 * i] = 1 - share;
            ((float *)weights.mutableBytes)[2 * i + 1] = share;
            ((uint8_t *)which.mutableBytes)[2 * i + 1] = 1;
        }
        SCNGeometrySource *w = [SCNGeometrySource geometrySourceWithData:weights semantic:SCNGeometrySourceSemanticBoneWeights vectorCount:count floatComponents:YES componentsPerVector:2 bytesPerComponent:4 dataOffset:0 dataStride:8];
        SCNGeometrySource *i = [SCNGeometrySource geometrySourceWithData:which semantic:SCNGeometrySourceSemanticBoneIndices vectorCount:count floatComponents:NO componentsPerVector:2 bytesPerComponent:1 dataOffset:0 dataStride:2];
        NSValue *same = [NSValue valueWithSCNMatrix4:SCNMatrix4Identity];
        box.skinner = [SCNSkinner skinnerWithBaseGeometry:box.geometry bones:@[ low, high ] boneInverseBindTransforms:@[ same, same ] boneWeights:w boneIndices:i];
    } else if ([kind isEqual:@"copies"]) {
        for (int k = 0; k < 12; k++) {
            SCNNode *n = [SCNNode nodeWithGeometry:ball.geometry];
            n.scale = SCNVector3Make(.2, .2, .2);
            n.position = SCNVector3Make(-1.8 + .33 * k, -1.7, .3);
            [scene.rootNode addChildNode:n];
        }
    }
}

static BOOL scene(NSString *kind, float *to)
{
    SCNRenderer *renderer = [SCNRenderer rendererWithDevice:device options:nil];
    SCNScene *scene = [SCNScene scene];
    SCNNode *box = [SCNNode nodeWithGeometry:[SCNBox boxWithWidth:1.6 height:1.6 length:1.6 chamferRadius:.2]], *ball = [SCNNode nodeWithGeometry:[SCNSphere sphereWithRadius:.8]];
    box.eulerAngles = SCNVector3Make(.5, .6, 0);
    ball.position = SCNVector3Make(1.1, .8, .6);
    uint8_t *bytes = malloc(SIDE * SIDE * 4);
    paint(bytes, 0);
    CGContextRef bitmap = CGBitmapContextCreate(bytes, SIDE, SIDE, 8, SIDE * 4, CGColorSpaceCreateWithName(kCGColorSpaceSRGB), (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    box.geometry.firstMaterial.diffuse.contents = (__bridge_transfer id)CGBitmapContextCreateImage(bitmap);
    if (![kind isEqual:@"slanted"]) { // SceneKit asks for anisotropic filters if it is not told otherwise, which softgpu.c has not
        box.geometry.firstMaterial.diffuse.maxAnisotropy = 1;
    }
    box.geometry.firstMaterial.diffuse.mipFilter = [kind isEqual:@"onelevel"] ? SCNFilterModeNone : SCNFilterModeLinear;
    ball.geometry.firstMaterial.diffuse.contents = NSColor.orangeColor;
    ball.geometry.firstMaterial.lightingModelName = [kind isEqual:@"pbr"] ? SCNLightingModelPhysicallyBased : SCNLightingModelBlinn;
    ball.geometry.firstMaterial.specular.contents = NSColor.whiteColor;
    ball.geometry.firstMaterial.transparency = [kind isEqual:@"clear"] ? .5 : 1;
    SCNNode *light = [SCNNode node], *camera = [SCNNode node];
    light.light = [SCNLight light];
    light.light.type = [kind isEqual:@"shadow"] ? SCNLightTypeDirectional : SCNLightTypeOmni;
    light.light.castsShadow = [kind isEqual:@"shadow"];
    light.position = SCNVector3Make(3, 5, 6);
    light.eulerAngles = SCNVector3Make(-.8, .4, 0);
    camera.camera = [SCNCamera camera];
    camera.position = SCNVector3Make(0, 0, 5);
    for (SCNNode *n in @[ box, ball, light, camera ]) {
        [scene.rootNode addChildNode:n];
    }
    added(kind, scene, box, ball, camera);
    renderer.scene = scene;
    renderer.pointOfView = camera;
    id<MTLTexture> into = texture(MTLPixelFormatBGRA8Unorm, MTLStorageModeShared), depth = texture(MTLPixelFormatDepth32Float, MTLStorageModePrivate);
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    [renderer renderAtTime:0 viewport:CGRectMake(0, 0, SIDE, SIDE) commandBuffer:buffer passDescriptor:passInto(into, depth)];
    const BOOL good = ran(buffer);
    taken(into, to);
    return good;
}

static BOOL sprites(NSString *kind, float *to)
{
    SKRenderer *renderer = [SKRenderer rendererWithDevice:device];
    SKScene *s = [SKScene sceneWithSize:CGSizeMake(SIDE, SIDE)];
    SKSpriteNode *red = [SKSpriteNode spriteNodeWithColor:NSColor.redColor size:CGSizeMake(50, 30)];
    red.position = CGPointMake(40, 40);
    red.zRotation = .4;
    SKShapeNode *disc = [SKShapeNode shapeNodeWithCircleOfRadius:25];
    disc.position = CGPointMake(85, 80);
    disc.fillColor = NSColor.greenColor;
    disc.alpha = .7;
    [s addChild:red];
    [s addChild:disc];
    if ([kind isEqual:@"shader"]) {
        SKSpriteNode *n = [SKSpriteNode spriteNodeWithColor:NSColor.redColor size:CGSizeMake(40, 40)];
        n.shader = [SKShader shaderWithSource:@"void main() { gl_FragColor = vec4(v_tex_coord, 0.5, 1.0); }"];
        n.position = CGPointMake(90, 30);
        [s addChild:n];
    }
    if ([kind isEqual:@"effect"]) {
        SKEffectNode *n = [SKEffectNode node];
        n.filter = [CIFilter filterWithName:@"CIGaussianBlur" withInputParameters:@{kCIInputRadiusKey : @4}];
        SKSpriteNode *blue = [SKSpriteNode spriteNodeWithColor:NSColor.blueColor size:CGSizeMake(40, 40)];
        blue.position = CGPointMake(90, 35);
        [n addChild:blue];
        [s addChild:n];
    } else if ([kind isEqual:@"light"]) {
        SKLightNode *n = [SKLightNode node];
        n.categoryBitMask = 1;
        n.position = CGPointMake(20, 100);
        n.ambientColor = [NSColor colorWithWhite:.2 alpha:1];
        n.falloff = .5;
        red.lightingBitMask = red.shadowCastBitMask = 1;
        s.backgroundColor = NSColor.grayColor;
        SKSpriteNode *ground = [SKSpriteNode spriteNodeWithColor:NSColor.whiteColor size:CGSizeMake(SIDE, SIDE)];
        ground.position = CGPointMake(SIDE / 2, SIDE / 2);
        ground.zPosition = -1;
        ground.lightingBitMask = ground.shadowedBitMask = 1;
        [s addChild:ground];
        [s addChild:n];
    } else if ([kind isEqual:@"label"]) {
        SKLabelNode *n = [SKLabelNode labelNodeWithText:@"Sprites"];
        n.fontSize = 24;
        n.position = CGPointMake(64, 90);
        [s addChild:n];
    } else if ([kind isEqual:@"crop"]) {
        SKCropNode *n = [SKCropNode node];
        n.maskNode = [SKShapeNode shapeNodeWithCircleOfRadius:18];
        ((SKShapeNode *)n.maskNode).fillColor = NSColor.whiteColor;
        n.position = CGPointMake(90, 30);
        [n addChild:[SKSpriteNode spriteNodeWithColor:NSColor.cyanColor size:CGSizeMake(30, 60)]];
        [s addChild:n];
    } else if ([kind isEqual:@"add"] || [kind isEqual:@"multiply"]) {
        SKSpriteNode *n = [SKSpriteNode spriteNodeWithColor:[NSColor colorWithSRGBRed:.3 green:.5 blue:.9 alpha:1] size:CGSizeMake(80, 50)];
        n.position = CGPointMake(70, 60);
        n.blendMode = [kind isEqual:@"add"] ? SKBlendModeAdd : SKBlendModeMultiply;
        [s addChild:n];
    } else if ([kind isEqual:@"tiles"] || [kind isEqual:@"warp"]) {
        uint8_t *bytes = malloc(SIDE * SIDE * 4);
        paint(bytes, 0);
        SKTexture *t = [SKTexture textureWithData:[NSData dataWithBytesNoCopy:bytes length:SIDE * SIDE * 4] size:CGSizeMake(SIDE, SIDE)];
        if ([kind isEqual:@"tiles"]) {
            SKTileGroup *group = [SKTileGroup tileGroupWithTileDefinition:[SKTileDefinition tileDefinitionWithTexture:t size:CGSizeMake(16, 16)]];
            SKTileMapNode *map = [SKTileMapNode tileMapNodeWithTileSet:[SKTileSet tileSetWithTileGroups:@[ group ]] columns:5 rows:3 tileSize:CGSizeMake(16, 16) fillWithTileGroup:group];
            map.position = CGPointMake(60, 95);
            [s addChild:map];
        } else {
            SKSpriteNode *n = [SKSpriteNode spriteNodeWithTexture:t size:CGSizeMake(60, 60)];
            const vector_float2 from[4] = {{0, 0}, {1, 0}, {0, 1}, {1, 1}}, into[4] = {{.1f, 0}, {1, .2f}, {0, 1}, {.7f, .9f}};
            n.warpGeometry = [SKWarpGeometryGrid gridWithColumns:1 rows:1 sourcePositions:from destPositions:into];
            n.position = CGPointMake(85, 40);
            [s addChild:n];
        }
    }
    renderer.scene = s;
    [renderer updateAtTime:1];
    id<MTLTexture> into = texture(MTLPixelFormatBGRA8Unorm, MTLStorageModeShared);
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    MTLRenderPassDescriptor *pass = passInto(into, nil);
    if (![kind isEqual:@"nostencil"]) { // SpriteKit fills shapes by way of the stencil
        pass.stencilAttachment.texture = texture(MTLPixelFormatStencil8, MTLStorageModePrivate);
        pass.stencilAttachment.loadAction = MTLLoadActionClear;
    }
    [renderer renderWithViewport:CGRectMake(0, 0, SIDE, SIDE) commandBuffer:buffer renderPassDescriptor:pass];
    const BOOL good = ran(buffer);
    taken(into, to);
    return good;
}

/// One kernel of MPS over a picture of a format, into one of the same: mps:<kernel>:<format>. Histograms are numbers
static MPSUnaryImageKernel *unary(NSString *name)
{
    const float weights[9] = {.1f, .2f, .1f, 0, .3f, -.1f, .2f, .1f, .1f}, mean[3] = {.3f, .6f, .1f};
    const float probe[25] = {.2f, .1f, 0, .1f, .2f, .1f, 0, 0, 0, .1f, 0, 0, 0, 0, 0, .1f, 0, 0, 0, .1f, .2f, .1f, 0, .1f, .2f};
    MPSUnaryImageKernel *k = nil;
#define KERNEL(called, ...) if ([name isEqual:@"MPSImage" #called]) k = [[MPSImage##called alloc] __VA_ARGS__]
    KERNEL(GaussianBlur, initWithDevice:device sigma:3);
    KERNEL(Box, initWithDevice:device kernelWidth:5 kernelHeight:7);
    KERNEL(Tent, initWithDevice:device kernelWidth:7 kernelHeight:5);
    KERNEL(Median, initWithDevice:device kernelDiameter:5);
    KERNEL(Convolution, initWithDevice:device kernelWidth:3 kernelHeight:3 weights:weights);
    KERNEL(Sobel, initWithDevice:device linearGrayColorTransform:mean);
    KERNEL(Dilate, initWithDevice:device kernelWidth:5 kernelHeight:5 values:probe);
    KERNEL(Erode, initWithDevice:device kernelWidth:5 kernelHeight:5 values:probe);
    KERNEL(AreaMax, initWithDevice:device kernelWidth:7 kernelHeight:5);
    KERNEL(AreaMin, initWithDevice:device kernelWidth:7 kernelHeight:5);
    KERNEL(ThresholdBinary, initWithDevice:device thresholdValue:.4f maximumValue:.9f linearGrayColorTransform:mean);
    KERNEL(ThresholdBinaryInverse, initWithDevice:device thresholdValue:.4f maximumValue:.9f linearGrayColorTransform:mean);
    KERNEL(ThresholdTruncate, initWithDevice:device thresholdValue:.4f linearGrayColorTransform:mean);
    KERNEL(ThresholdToZero, initWithDevice:device thresholdValue:.4f linearGrayColorTransform:mean);
    KERNEL(ThresholdToZeroInverse, initWithDevice:device thresholdValue:.4f linearGrayColorTransform:mean);
    KERNEL(EuclideanDistanceTransform, initWithDevice:device);
    KERNEL(Canny, initWithDevice:device);
    if (k == nil && [NSClassFromString(name) isSubclassOfClass:MPSUnaryImageKernel.class]) {
        k = [[(Class)NSClassFromString(name) alloc] initWithDevice:device];
    }
    if ([k isKindOfClass:MPSImageScale.class]) {
        static MPSScaleTransform by = {1.7, .6, -30, 12};
        ((MPSImageScale *)k).scaleTransform = &by;
    }
    return k;
}

/// The kernels with two sources, the one into a buffer, and the one with a guide
static NSArray<NSString *> *const others(void)
{
    return @[ @"MPSImageAdd", @"MPSImageSubtract", @"MPSImageMultiply", @"MPSImageDivide", @"MPSImageHistogram", @"MPSImageHistogramEqualization", @"MPSImageNormalizedHistogram", @"MPSImageGuidedFilter" ];
}

static NSArray<NSString *> *unaries(void)
{
    return [@"GaussianBlur Box Tent Median Convolution Sobel Laplacian Dilate Erode AreaMax AreaMin ThresholdBinary ThresholdBinaryInverse ThresholdTruncate ThresholdToZero ThresholdToZeroInverse "
        "EuclideanDistanceTransform Canny Integral IntegralOfSquares LanczosScale BilinearScale StatisticsMinAndMax StatisticsMean StatisticsMeanAndVariance Transpose ReduceRowMin ReduceColumnMin "
        "ReduceRowMax ReduceColumnMax ReduceRowMean ReduceColumnMean ReduceRowSum ReduceColumnSum" componentsSeparatedByString:@" "];
}

static BOOL mps(NSString *name, NSString *format, float *to, BOOL *numbers)
{
    int f = 0;
    while (f < kFormatCount - 1 && ![format isEqual:@(kFormats[f].name)]) {
        f++;
    }
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    id<MTLTexture> from = painted(0, f), into = texture(kFormats[f].format, MTLStorageModeShared);
    if ([others() containsObject:name] && ![name hasSuffix:@"Filter"]) {
        if ([NSClassFromString(name) isSubclassOfClass:MPSBinaryImageKernel.class]) {
            MPSBinaryImageKernel *k = [[(Class)NSClassFromString(name) alloc] initWithDevice:device];
            [k encodeToCommandBuffer:buffer primaryTexture:from secondaryTexture:painted(1, f) destinationTexture:into];
        } else {
            MPSImageHistogramInfo info = {.numberOfHistogramEntries = 256, .histogramForAlpha = YES, .minPixelValue = {0, 0, 0, 0}, .maxPixelValue = {1, 1, 1, 1}};
            id h = [name isEqual:@"MPSImageNormalizedHistogram"] ? [[MPSImageNormalizedHistogram alloc] initWithDevice:device histogramInfo:&info] : [[MPSImageHistogram alloc] initWithDevice:device histogramInfo:&info];
            if ([h isKindOfClass:MPSImageHistogram.class]) {
                [h setZeroHistogram:YES];
            }
            const NSUInteger size = [h histogramSizeForSourceFormat:from.pixelFormat];
            id<MTLBuffer> counts = [device newBufferWithLength:size options:MTLResourceStorageModeShared];
            if ([h isKindOfClass:MPSImageHistogram.class]) {
                [(MPSImageHistogram *)h encodeToCommandBuffer:buffer sourceTexture:from histogram:counts histogramOffset:0];
            } else {
                MTLTextureDescriptor *two = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:2 height:1 mipmapped:NO];
                const float ends[8] = {0, 0, 0, 0, 1, 1, 1, 1}; // the least of each channel, and the greatest
                id<MTLTexture> least = [device newTextureWithDescriptor:two];
                [least replaceRegion:MTLRegionMake2D(0, 0, 2, 1) mipmapLevel:0 withBytes:ends bytesPerRow:32];
                [(MPSImageNormalizedHistogram *)h encodeToCommandBuffer:buffer sourceTexture:from minmaxTexture:least histogram:counts histogramOffset:0];
            }
            if ([name isEqual:@"MPSImageHistogramEqualization"]) {
                MPSImageHistogramEqualization *k = [[MPSImageHistogramEqualization alloc] initWithDevice:device histogramInfo:&info];
                [k encodeTransformToCommandBuffer:buffer sourceTexture:from histogram:counts histogramOffset:0];
                [k encodeToCommandBuffer:buffer sourceTexture:from destinationTexture:into];
            } else {
                const BOOL good = ran(buffer);
                for (NSUInteger k = 0; k < size / 4; k++) {
                    to[k] = (float)((const uint32_t *)counts.contents)[k];
                }
                *numbers = YES;
                return good;
            }
        }
    } else if ([name isEqual:@"MPSImageGuidedFilter"]) {
        // what it makes of a picture and its guide are four numbers for each pixel, and the second half of it applies them
        MPSImageGuidedFilter *k = [[MPSImageGuidedFilter alloc] initWithDevice:device kernelDiameter:9];
        k.epsilon = .01f;
        id<MTLTexture> middle = texture(MTLPixelFormatRGBA32Float, MTLStorageModePrivate);
        [k encodeRegressionToCommandBuffer:buffer sourceTexture:painted(1, 4) guidanceTexture:from weightsTexture:nil destinationCoefficientsTexture:middle];
        into = texture(MTLPixelFormatR32Float, MTLStorageModeShared);
        [k encodeReconstructionToCommandBuffer:buffer guidanceTexture:from coefficientsTexture:middle destinationTexture:into];
    } else {
        MPSUnaryImageKernel *k = unary(name);
        if (k == nil) {
            printf("no such kernel\\n");
            return NO;
        }
        if ([name hasPrefix:@"MPSImageIntegral"]) { // sums over the picture, larger than the number formats hold
            into = texture(kFormats[f].channels == 1 ? MTLPixelFormatR32Float : MTLPixelFormatRGBA32Float, MTLStorageModeShared);
        }
        [k encodeToCommandBuffer:buffer sourceTexture:from destinationTexture:into];
    }
    const BOOL good = ran(buffer);
    taken(into, to);
    return good;
}

/// Every number of a texture's channel as a function has it that calculates: k / most, to seven digits, is white, and anything else red. Ten rows for each kind of 4 to 10 bits a
/// channel, whose kernel reads the pixels; for RGBA8 a pixel has to be white for int(v * 255) as well, which is how a histogram finds the byte. Four rows of the
/// last eight are drawn by a fragment function that has them through a filter, from the middle of each pixel, and four are of a kernel that may write the texture that it reads
static BOOL bytesAgain(float *to)
{
    enum { ROWS = 10 };
    static const struct { MTLPixelFormat format; uint8_t bytes, shifts[4], bits[4]; BOOL sign; } kinds[] = {
        {MTLPixelFormatRGBA8Unorm, 4, {0, 8, 16, 24}, {8, 8, 8, 8}, NO}, {MTLPixelFormatBGRA8Unorm, 4, {16, 8, 0, 24}, {8, 8, 8, 8}, NO}, {MTLPixelFormatR8Unorm, 1, {0}, {8}, NO},
        {MTLPixelFormatRG8Unorm, 2, {0, 8}, {8, 8}, NO}, {MTLPixelFormatA8Unorm, 1, {0}, {0, 0, 0, 8}, NO}, {MTLPixelFormatRGBA8Snorm, 4, {0, 8, 16, 24}, {8, 8, 8, 8}, YES},
        {MTLPixelFormatRGB10A2Unorm, 4, {0, 10, 20, 30}, {10, 10, 10, 2}, NO}, {MTLPixelFormatBGR10A2Unorm, 4, {20, 10, 0, 30}, {10, 10, 10, 2}, NO},
        {MTLPixelFormatB5G6R5Unorm, 2, {11, 5, 0}, {5, 6, 5}, NO}, {MTLPixelFormatABGR4Unorm, 2, {12, 8, 4, 0}, {4, 4, 4, 4}, NO},
        {MTLPixelFormatA1BGR5Unorm, 2, {11, 6, 1, 0}, {5, 5, 5, 1}, NO}, {MTLPixelFormatBGR5A1Unorm, 2, {10, 5, 0, 15}, {5, 5, 5, 1}, NO}};
    enum { KINDS = sizeof(kinds) / sizeof(kinds[0]) };
    struct { float most[4]; uint32_t first, sign, counts; } said;
    NSError *error = nil;
    id<MTLLibrary> library = [device newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; struct Said { float4 most; uint first, sign, counts; };"
        " float4 judged(float4 v, uint n, constant Said &s) { const float4 k = float4(n % (uint4(s.most) * (s.sign != 0 ? 2 : 1) + 1)) - (s.sign != 0 ? s.most : 0);"
        " const bool4 right = abs(v - k / max(s.most, 1)) < 1e-6 || s.most == 0; return all(right) && (s.counts == 0 || uint(v.x * 255) == n % 256) ? float4(1) : float4(1, 0, 0, 1); }"
        " kernel void again(texture2d<float> a [[texture(0)]], texture2d<float, access::write> b [[texture(1)]], constant Said &s [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {"
        " b.write(judged(a.read(at), at.y * 128 + at.x, s), at + uint2(0, s.first)); }"
        " kernel void both(texture2d<float, access::read_write> a [[texture(0)]], texture2d<float, access::write> b [[texture(1)]], constant Said &s [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {"
        " b.write(judged(a.read(at), at.y * 128 + at.x, s), at + uint2(0, s.first)); if (at.x > 999) a.write(1, at); }"
        " vertex float4 v(uint id [[vertex_id]]) { return float4(id == 1 ? 3 : -1, id == 2 ? 3 : -1, 0, 1); }"
        " fragment float4 f(float4 at [[position]], texture2d<float> a [[texture(0)]], constant Said &s [[buffer(0)]]) { constexpr sampler mixed(coord::normalized, filter::linear);"
        " const float2 in = at.xy - float2(0, s.first); return judged(a.sample(mixed, in / float2(a.get_width(), a.get_height())), uint(in.y) * 128 + uint(in.x), s); }" options:nil error:&error];
    id<MTLComputePipelineState> state = library == nil ? nil : [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"again"] error:&error];
    id<MTLComputePipelineState> writing = state == nil ? nil : [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"both"] error:&error];
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [library newFunctionWithName:@"v"];
    d.fragmentFunction = [library newFunctionWithName:@"f"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    id<MTLRenderPipelineState> drawn = writing == nil ? nil : [device newRenderPipelineStateWithDescriptor:d error:&error];
    if (drawn == nil) {
        printf("own:bytes: %s\n", error.localizedDescription.UTF8String);
        return NO;
    }
    id<MTLTexture> into = texture(MTLPixelFormatRGBA8Unorm, MTLStorageModeShared), first = nil;
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    for (int i = 0; i <= KINDS; i++) { // (the last time the first texture again, drawn)
        const int kind = i % KINDS;
        for (int c = 0; c < 4; c++) {
            said.most[c] = kinds[kind].bits[c] != 0 ? (1 << (kinds[kind].bits[c] - (kinds[kind].sign ? 1 : 0))) - 1 : 0;
        }
        said.first = i * ROWS;
        said.sign = kinds[kind].sign;
        said.counts = kind == 0;
        if (i == KINDS) {
            MTLRenderPassDescriptor *pass = passInto(into, nil);
            pass.colorAttachments[0].loadAction = MTLLoadActionLoad;
            id<MTLRenderCommandEncoder> encoder = [buffer renderCommandEncoderWithDescriptor:pass];
            [encoder setRenderPipelineState:drawn];
            [encoder setScissorRect:(MTLScissorRect){0, KINDS * ROWS, SIDE, 4}];
            [encoder setFragmentTexture:first atIndex:0];
            [encoder setFragmentBytes:&said length:sizeof(said) atIndex:0];
            [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [encoder endEncoding];
            said.first += 4;
            id<MTLComputeCommandEncoder> last = [buffer computeCommandEncoder];
            [last setComputePipelineState:writing];
            [last setTexture:first atIndex:0];
            [last setTexture:into atIndex:1];
            [last setBytes:&said length:sizeof(said) atIndex:0];
            [last dispatchThreads:MTLSizeMake(SIDE, 4, 1) threadsPerThreadgroup:MTLSizeMake(8, 4, 1)];
            [last endEncoding];
            break;
        }
        MTLTextureDescriptor *how = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:kinds[kind].format width:SIDE height:ROWS mipmapped:NO];
        how.storageMode = MTLStorageModeShared;
        how.usage = kind == 0 ? MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite : MTLTextureUsageShaderRead;
        id<MTLTexture> from = [device newTextureWithDescriptor:how];
        first = first ?: from;
        uint8_t bytes[SIDE * ROWS * 4];
        for (uint32_t n = 0; n < SIDE * ROWS; n++) {
            uint32_t word = 0;
            for (int c = 0; c < 4; c++) {
                const uint32_t values = kinds[kind].sign ? 255 : 1u << kinds[kind].bits[c]; // (with a sign from -127 on)
                word |= kinds[kind].bits[c] != 0 ? ((n % values - (kinds[kind].sign ? 127 : 0)) & ((1u << kinds[kind].bits[c]) - 1)) << kinds[kind].shifts[c] : 0;
            }
            memcpy(bytes + n * kinds[kind].bytes, &word, kinds[kind].bytes);
        }
        [from replaceRegion:MTLRegionMake2D(0, 0, SIDE, ROWS) mipmapLevel:0 withBytes:bytes bytesPerRow:SIDE * kinds[kind].bytes];
        id<MTLComputeCommandEncoder> encoder = [buffer computeCommandEncoder];
        [encoder setComputePipelineState:state];
        [encoder setTexture:from atIndex:0];
        [encoder setTexture:into atIndex:1];
        [encoder setBytes:&said length:sizeof(said) atIndex:0];
        [encoder dispatchThreads:MTLSizeMake(SIDE, ROWS, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [encoder endEncoding];
    }
    const BOOL good = ran(buffer);
    taken(into, to);
    if (getenv("ROWS") != NULL) {
        for (int i = 0; i <= KINDS; i++) {
            int red = 0;
            for (int k = i * ROWS * SIDE; k < MIN((i + 1) * ROWS, SIDE) * SIDE; k++) {
                red += to[4 * k + 1] < 0.5f;
            }
            printf("own:bytes: rows of format %lu%s: %d of %d wrong\n", (unsigned long)kinds[i % KINDS].format, i == KINDS ? ", drawn, and by a kernel that may write it" : "", red, (MIN((i + 1) * ROWS, SIDE) - i * ROWS) * SIDE);
        }
    }
    return good;
}

/// A texture of 8 bits on sRGB's curve whose numbers are only compared with known ones: each of these thresholds lies between a colour and what 16 bits make of it. From the top
/// to the bottom the colour before that one, that one, and the one after it
static BOOL curvedCompared(float *to)
{
    static const uint8_t colours[] = {71, 112, 186, 232}; // 0.063010, 0.162029, 0.491021, 0.806952
    NSError *error = nil;
    id<MTLLibrary> library = [device newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;"
        " kernel void above(texture2d<float> a [[texture(0)]], texture2d<float, access::write> b [[texture(1)]], uint2 at [[thread_position_in_grid]]) { const float4 v = a.read(at);"
        " b.write(float4(v.x > 0.063f, v.y > 0.162f, v.z > 0.491f, v.x < 0.807f) * 0.75 + 0.25, at); }" options:nil error:&error];
    id<MTLComputePipelineState> state = library == nil ? nil : [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"above"] error:&error];
    if (state == nil) {
        printf("own:curved: %s\n", error.localizedDescription.UTF8String);
        return NO;
    }
    MTLTextureDescriptor *how = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm_sRGB width:SIDE height:SIDE mipmapped:NO];
    how.storageMode = MTLStorageModeShared;
    id<MTLTexture> from = [device newTextureWithDescriptor:how], into = texture(MTLPixelFormatRGBA8Unorm, MTLStorageModeShared);
    uint8_t *bytes = malloc(SIDE * SIDE * 4);
    for (int i = 0; i < SIDE * SIDE; i++) {
        const int beside = i / SIDE / 43 - 1;
        for (int c = 0; c < 4; c++) {
            bytes[4 * i + c] = c == 0 && i % SIDE >= 64 ? colours[3] + beside : c == 3 ? 255 : colours[c] + beside;
        }
    }
    [from replaceRegion:MTLRegionMake2D(0, 0, SIDE, SIDE) mipmapLevel:0 withBytes:bytes bytesPerRow:SIDE * 4];
    free(bytes);
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [buffer computeCommandEncoder];
    [encoder setComputePipelineState:state];
    [encoder setTexture:from atIndex:0];
    [encoder setTexture:into atIndex:1];
    [encoder dispatchThreads:MTLSizeMake(SIDE, SIDE, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [encoder endEncoding];
    const BOOL good = ran(buffer);
    taken(into, to);
    return good;
}

/// Two triangles whose functions choose by a branch among buffers of which one is not set, far behind its zeros: the vertex function for its places (nothing moves the left one and `set` the
/// right one), the fragment function for its colour. This Mac's GPU gets a buffer of zeros there
static BOOL unsetChosen(float *to)
{
    NSError *error = nil;
    id<MTLLibrary> library = [device newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; struct V { float4 at [[position]]; float2 in; };"
        " vertex V v(uint id [[vertex_id]], constant float4 *none [[buffer(0)]], constant float4 *set [[buffer(1)]]) { constant float4 *p = id < 3 ? none : set;"
        " const float2 c = float2(id % 3 == 1, id % 3 == 2) * 1.5; V r; r.at = float4(c + (id < 3 ? -0.9f : -0.4f), 0, 1) + p[20000 + id] / 8; r.in = c; return r; }"
        " fragment float4 f(V in [[stage_in]], device const float4 *none [[buffer(2)]], device const float4 *set [[buffer(3)]]) { device const float4 *p = none; uint2 at = uint2(in.at.xy);"
        " if ((at.x / 8 + at.y / 8) % 2 != 0) p = set; else at.y *= 3; return float4(in.in, 0.5, 1) * 0.5 + p[30000 + at.y] / 2; }" options:nil error:&error];
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [library newFunctionWithName:@"v"];
    d.fragmentFunction = [library newFunctionWithName:@"f"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    id<MTLRenderPipelineState> state = library == nil ? nil : [device newRenderPipelineStateWithDescriptor:d error:&error];
    if (state == nil) {
        printf("own:unset: %s\n", error.localizedDescription.UTF8String);
        return NO;
    }
    id<MTLBuffer> set = [device newBufferWithLength:1 << 20 options:MTLResourceStorageModeShared], zeros = [device newBufferWithLength:1 << 20 options:MTLResourceStorageModeShared];
    float *numbers = set.contents;
    for (int i = 0; i < 1 << 18; i++) {
        numbers[i] = i * 7 % 32 / 32.0f;
    }
    id<MTLTexture> into = texture(MTLPixelFormatBGRA8Unorm, MTLStorageModeShared);
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    MTLRenderPassDescriptor *pass = passInto(into, nil);
    id<MTLRenderCommandEncoder> encoder = [buffer renderCommandEncoderWithDescriptor:pass];
    [encoder setRenderPipelineState:state];
    [encoder setVertexBuffer:set offset:0 atIndex:1];
    [encoder setFragmentBuffer:set offset:0 atIndex:3];
    if (getenv("V3DREAL") != NULL) {
        [encoder setVertexBuffer:zeros offset:0 atIndex:0];
        [encoder setFragmentBuffer:zeros offset:0 atIndex:2];
    }
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    [encoder endEncoding];
    const BOOL good = ran(buffer);
    taken(into, to);
    return good;
}

/// Stencil tests in a pass without a stencil attachment, where a pixel's stencil is 0 at first: each of the eight comparisons (across) with several references, masks and faces (up), and in
/// the last two rows after a draw that writes 5 there
static BOOL withoutStencil(float *to)
{
    NSError *error = nil;
    id<MTLLibrary> library = [device newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\n"
        "vertex float4 v(uint id [[vertex_id]], constant float4 &r [[buffer(0)]], constant bool &turned [[buffer(1)]]) { const uint k = turned ? (id ^ 1) : id;"
        " return float4(r.x + (k & 1) * r.z, r.y + (k >> 1) * r.w, 0.5, 1); }\n"
        "fragment float4 f(constant float4 &c [[buffer(0)]]) { return c; }\n" options:nil error:&error];
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [library newFunctionWithName:@"v"];
    d.fragmentFunction = [library newFunctionWithName:@"f"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    id<MTLRenderPipelineState> state = library == nil ? nil : [device newRenderPipelineStateWithDescriptor:d error:&error];
    if (state == nil) {
        printf("own:nostencil: %s\n", error.localizedDescription.UTF8String);
        return NO;
    }
    id<MTLTexture> into = texture(MTLPixelFormatBGRA8Unorm, MTLStorageModeShared);
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    id<MTLParallelRenderCommandEncoder> both = [buffer parallelRenderCommandEncoderWithDescriptor:passInto(into, nil)];
    id<MTLRenderCommandEncoder> encoder = [both renderCommandEncoder], after = [both renderCommandEncoder]; // (which finds what the first left in the stencil)
    [encoder setRenderPipelineState:state];
    [after setRenderPipelineState:state];
    static const struct { uint32_t front, back, mask; int faces; BOOL turned; } rows[8] = {
        {0, 0, 0xff, 3, NO}, {5, 5, 0xff, 3, NO}, {4, 4, 3, 3, NO}, {5, 0, 0xff, 3, NO}, {5, 0, 0xff, 3, YES}, {5, 5, 0xff, 1, YES}, {5, 5, 0xff, 3, NO}, {2, 2, 0xff, 3, NO}};
    MTLDepthStencilDescriptor *writing = [MTLDepthStencilDescriptor new];
    writing.frontFaceStencil.depthStencilPassOperation = writing.backFaceStencil.depthStencilPassOperation = MTLStencilOperationReplace;
    [encoder setDepthStencilState:[device newDepthStencilStateWithDescriptor:writing]];
    [encoder setStencilReferenceValue:5];
    [encoder setVertexBytes:(const float[4]){-1, 0.5f, 2, 0.5f} length:16 atIndex:0];
    [encoder setVertexBytes:&(const BOOL){NO} length:1 atIndex:1];
    [encoder setFragmentBytes:(const float[4]){0, 0, 0.2f, 1} length:16 atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    for (NSUInteger i = 0; i < 64; i++) {
        if (i == 48) {
            [encoder endEncoding];
            encoder = after;
        }
        MTLDepthStencilDescriptor *tests = [MTLDepthStencilDescriptor new];
        MTLStencilDescriptor *face = [MTLStencilDescriptor new];
        face.stencilCompareFunction = (MTLCompareFunction)(i % 8);
        face.readMask = rows[i / 8].mask;
        face.stencilFailureOperation = MTLStencilOperationInvert;
        tests.frontFaceStencil = (rows[i / 8].faces & 1) != 0 ? face : nil;
        tests.backFaceStencil = (rows[i / 8].faces & 2) != 0 ? face : nil;
        [encoder setDepthStencilState:[device newDepthStencilStateWithDescriptor:tests]];
        [encoder setStencilFrontReferenceValue:rows[i / 8].front backReferenceValue:rows[i / 8].back];
        const float place[4] = {(float)(i % 8) / 4 - 0.98f, (float)(i / 8) / 4 - 0.98f, 0.21f, 0.21f}, colour[4] = {(float)(i % 8) / 8 + 0.1f, 1, (float)(i / 8) / 8 + 0.1f, 1};
        const BOOL turned = rows[i / 8].turned;
        [encoder setVertexBytes:place length:sizeof(place) atIndex:0];
        [encoder setVertexBytes:&turned length:1 atIndex:1];
        [encoder setFragmentBytes:colour length:sizeof(colour) atIndex:0];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    }
    [encoder endEncoding];
    [both endEncoding];
    const BOOL good = ran(buffer);
    taken(into, to);
    return good;
}

/// A kernel that calls functions which were stitched together from others: one is linked with it by its name, the other too, or called through a table of visible functions. The graphs have an input that
/// two nodes read, a function used twice, a texture and a buffer among the inputs, and a node that runs for its order alone
static BOOL stitched(BOOL tabled, float *to)
{
    NSError *error = nil;
    id<MTLLibrary> parts = [device newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\n"
        "[[stitchable]] float4 look(texture2d<float> t, uint2 at) { return t.read(at); }\n"
        "[[stitchable]] float4 weigh(float4 a, float4 b, constant float *by) { return a * by[0] + b.zyxw * by[1]; }\n"
        "[[stitchable]] uint2 aside(uint2 at) { return uint2(127 - at.x, at.y ^ 8); }\n"
        "[[stitchable]] void count(device atomic_uint *n) { atomic_fetch_add_explicit(n, 1, memory_order_relaxed); }\n" options:nil error:&error];
    MTLFunctionStitchingInputNode *(^input)(NSUInteger) = ^(NSUInteger k) { return [[MTLFunctionStitchingInputNode alloc] initWithArgumentIndex:k]; };
    MTLFunctionStitchingFunctionNode *(^call)(NSString *, NSArray *, NSArray *) = ^(NSString *name, NSArray *with, NSArray *after) {
        return [[MTLFunctionStitchingFunctionNode alloc] initWithName:name arguments:with controlDependencies:after];
    };
    // (texture, place, weights, count)
    MTLFunctionStitchingFunctionNode *counted = call(@"count", @[ input(3) ], @[]), *here = call(@"look", @[ input(0), input(1) ], @[ counted ]),
        *aside = call(@"aside", @[ input(1) ], @[]), *there = call(@"look", @[ input(0), aside ], @[]), *both = call(@"weigh", @[ here, there, input(2) ], @[]),
        *once = call(@"weigh", @[ there, there, input(2) ], @[]);
    MTLStitchedLibraryDescriptor *d = [MTLStitchedLibraryDescriptor new];
    d.functions = @[ [parts newFunctionWithName:@"look"], [parts newFunctionWithName:@"weigh"], [parts newFunctionWithName:@"aside"], [parts newFunctionWithName:@"count"] ];
    d.functionGraphs = @[ [[MTLFunctionStitchingGraph alloc] initWithFunctionName:@"joined" nodes:@[ counted, here, aside, there, both ] outputNode:both attributes:@[]],
                          [[MTLFunctionStitchingGraph alloc] initWithFunctionName:@"other" nodes:@[ aside, there, once ] outputNode:once attributes:@[ [MTLFunctionStitchingAttributeAlwaysInline new] ]] ];
    id<MTLLibrary> graphs = [device newLibraryWithStitchedDescriptor:d error:&error];
    id<MTLLibrary> library = graphs == nil ? nil : [device newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\n"
        "typedef float4 F(texture2d<float>, uint2, constant float *, device atomic_uint *);\n"
        "[[visible]] F other, joined;\nconstant bool tabled [[function_constant(0)]];\n"
        "kernel void all(texture2d<float> t [[texture(0)]], texture2d<float, access::write> o [[texture(1)]], constant float *by [[buffer(0)]], device atomic_uint *n [[buffer(1)]],"
        " visible_function_table<F> f [[buffer(2), function_constant(tabled)]], uint2 at [[thread_position_in_grid]]) { o.write(at.y >= 64 ? other(t, at, by, n) : tabled ? f[0](t, at, by, n) : joined(t, at, by, n), at); }" options:nil error:&error];
    id<MTLFunction> joined = [graphs newFunctionWithName:@"joined"], other = [graphs newFunctionWithName:@"other"];
    id<MTLComputePipelineState> state = nil;
    if (library != nil && joined != nil && other != nil) {
        MTLComputePipelineDescriptor *p = [MTLComputePipelineDescriptor new];
        MTLFunctionConstantValues *values = [MTLFunctionConstantValues new];
        [values setConstantValue:&tabled type:MTLDataTypeBool atIndex:0];
        p.computeFunction = [library newFunctionWithName:@"all" constantValues:values error:&error];
        p.linkedFunctions = [MTLLinkedFunctions linkedFunctions];
        p.linkedFunctions.functions = tabled ? @[ joined ] : @[];
        p.linkedFunctions.privateFunctions = tabled ? @[ other ] : @[ other, joined ];
        state = [device newComputePipelineStateWithDescriptor:p options:0 reflection:nil error:&error];
    }
    if (state == nil) {
        printf("own:%s: %s\n", tabled ? "table" : "stitched", error.localizedDescription.UTF8String);
        return NO;
    }
    id<MTLTexture> from = painted(0, 0), into = texture(MTLPixelFormatRGBA8Unorm, MTLStorageModeShared);
    id<MTLBuffer> count = [device newBufferWithLength:4 options:MTLResourceStorageModeShared];
    memset(count.contents, 0, 4);
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [buffer computeCommandEncoder];
    [encoder setComputePipelineState:state];
    [encoder setTexture:from atIndex:0];
    [encoder setTexture:into atIndex:1];
    [encoder setBytes:(const float[]){.75f, .25f} length:8 atIndex:0];
    [encoder setBuffer:count offset:0 atIndex:1];
    if (tabled) {
        MTLVisibleFunctionTableDescriptor *t = [MTLVisibleFunctionTableDescriptor visibleFunctionTableDescriptor];
        t.functionCount = 1;
        id<MTLVisibleFunctionTable> table = [state newVisibleFunctionTableWithDescriptor:t];
        [table setFunction:[state functionHandleWithFunction:joined] atIndex:0];
        [encoder setVisibleFunctionTable:table atBufferIndex:2];
    }
    [encoder dispatchThreads:MTLSizeMake(SIDE, SIDE, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [encoder endEncoding];
    const BOOL good = ran(buffer);
    taken(into, to);
    to[0] = *(const uint32_t *)count.contents; // 128 x 64 calls of the first graph
    return good;
}

@protocol ForOpenGL
- (void)setViewportTransformEnabled:(BOOL)enabled;
@end

/// Vertices whose places are pixels (setViewportTransformEnabled:NO, Metal's private setting for OpenGL ES) among others, with depths, and with a viewport that is not theirs. This Mac's
/// own GPU is never asked for that: there the function makes ordinary places of them.
/// Points whose places are pixels, in a picture larger than 1,024 each way: one of no size and one of less leave nothing. (The programs hide such a point at 1,024, far outside of
/// what a viewport shows, and as a pixel that is in this picture.) For our driver alone: this Mac's own is asked for nothing private
static BOOL pointsInPixels(void)
{
    enum { kLarge = 1100 };
    NSError *error = nil;
    id<MTLLibrary> library = [device newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\n"
        "struct P { float4 at [[position]]; float size [[point_size]]; };\n"
        "vertex P v(uint id [[vertex_id]], constant float3 *p [[buffer(0)]]) { return {float4(p[id].xy, 0, 1), p[id].z}; }\n"
        "fragment float4 f() { return 1; }\n" options:nil error:&error];
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [library newFunctionWithName:@"v"];
    d.fragmentFunction = [library newFunctionWithName:@"f"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    d.inputPrimitiveTopology = MTLPrimitiveTopologyClassPoint;
    id<MTLRenderPipelineState> state = library == nil ? nil : [device newRenderPipelineStateWithDescriptor:d error:&error];
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:kLarge height:kLarge mipmapped:NO];
    t.usage = MTLTextureUsageRenderTarget;
    id<MTLTexture> into = [device newTextureWithDescriptor:t];
    MTLRenderPassDescriptor *pass = passInto(into, nil);
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    id<MTLRenderCommandEncoder> encoder = [buffer renderCommandEncoderWithDescriptor:pass];
    [(id<ForOpenGL>)encoder setViewportTransformEnabled:NO];
    if (state != nil) {
        [encoder setRenderPipelineState:state];
    }
    static const float points[3][4] = {{500, 400, 0, 0}, {300, 200, -8, 0}, {1000.5f, 900.5f, 3, 0}};
    [encoder setVertexBytes:points length:sizeof(points) atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypePoint vertexStart:0 vertexCount:3];
    [encoder endEncoding];
    if (state == nil || !ran(buffer)) {
        printf("own:pixels: no points: %s\n", error.localizedDescription.UTF8String);
        return NO;
    }
    uint32_t *all = calloc(kLarge * kLarge, 4);
    [into getBytes:all bytesPerRow:kLarge * 4 fromRegion:MTLRegionMake2D(0, 0, kLarge, kLarge) mipmapLevel:0];
    int inside = 0, elsewhere = 0;
    for (int y = 0; y < kLarge; y++) {
        for (int x = 0; x < kLarge; x++) {
            const BOOL there = x >= 999 && x <= 1001 && y >= 899 && y <= 901;
            inside += there && all[y * kLarge + x] != 0;
            elsewhere += !there && all[y * kLarge + x] != 0;
        }
    }
    free(all);
    if (inside != 9 || elsewhere != 0) {
        printf("own:pixels: %d of 9 pixels of a point, and %d where there is none\n", inside, elsewhere);
    }
    return inside == 9 && elsewhere == 0;
}

static BOOL placesInPixels(float *to)
{
    const BOOL real = getenv("V3DREAL") != NULL;
    NSError *error = nil;
    id<MTLLibrary> library = [device newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\n"
        "struct V { float4 at [[position]]; float2 in; };\n"
        "vertex V v(uint id [[vertex_id]], constant float4 *p [[buffer(0)]], constant bool &turn [[buffer(1)]]) { V r; r.at = p[id]; r.in = float2(id & 1, id >> 1);"
        " if (turn) r.at.xy = float2(r.at.x / 64 - 1, 1 - r.at.y / 64); return r; }\n"
        "fragment float4 f(V in [[stage_in]], constant float4 &c [[buffer(0)]]) { return float4(in.in, in.at.z, 1) * c; }\n" options:nil error:&error];
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [library newFunctionWithName:@"v"];
    d.fragmentFunction = [library newFunctionWithName:@"f"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
    id<MTLRenderPipelineState> state = library == nil ? nil : [device newRenderPipelineStateWithDescriptor:d error:&error];
    if (state == nil) {
        printf("own:pixels: %s\n", error.localizedDescription.UTF8String);
        return NO;
    }
    MTLDepthStencilDescriptor *nearer = [MTLDepthStencilDescriptor new];
    nearer.depthCompareFunction = MTLCompareFunctionLess;
    nearer.depthWriteEnabled = YES;
    id<MTLTexture> into = texture(MTLPixelFormatBGRA8Unorm, MTLStorageModeShared);
    MTLRenderPassDescriptor *pass = passInto(into, nil);
    pass.depthAttachment.texture = texture(MTLPixelFormatDepth32Float, MTLStorageModePrivate);
    pass.depthAttachment.loadAction = MTLLoadActionClear;
    pass.depthAttachment.clearDepth = 1;
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    id<MTLRenderCommandEncoder> encoder = [buffer renderCommandEncoderWithDescriptor:pass];
    [encoder setRenderPipelineState:state];
    [encoder setDepthStencilState:[device newDepthStencilStateWithDescriptor:nearer]];
    static const float strips[4][16] = {{8.25f, 4.5f, 0.6f, 1, 100, 10, 0.2f, 1, 20, 90.75f, 0.6f, 1, 120.5f, 121, 0.2f, 1}, // pixels
                                        {-1, -1, 0.4f, 1, 0.5f, -1, 0.4f, 1, -1, 0.75f, 0.4f, 1, 0.5f, 0.75f, 0.4f, 1},      // no pixels
                                        {-50, 40, 0.3f, 1, 300, 44, 0.3f, 1, -50, 60, 0.3f, 1, 300, 52, 0.3f, 1},            // pixels that reach beyond the picture
                                        {-1, -1, 0.1f, 1, 1, -1, 0.1f, 1, -1, 1, 0.1f, 1, 1, 1, 0.1f, 1}};
    for (int i = 0; i < 4; i++) {
        const BOOL pixels = i % 2 == 0;
        const MTLViewport small = {90, 90, 30, 34, 0, 0.5}, whole = {0, 0, SIDE, SIDE, 0, 1};
        [encoder setViewport:real && pixels ? whole : i == 3 ? small : whole];
        if (!real) {
            [(id<ForOpenGL>)encoder setViewportTransformEnabled:!pixels];
        }
        if (!real && i == 2) {
            [encoder setViewport:small]; // which these have nothing to do with
        }
        [encoder setVertexBytes:strips[i] length:sizeof(strips[i]) atIndex:0];
        [encoder setVertexBytes:&(const BOOL){real && pixels} length:1 atIndex:1];
        [encoder setFragmentBytes:(const float[4]){i == 1 ? 0.5f : 1, 1, i == 3 ? 0.5f : 1, 1} length:16 atIndex:0];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    }
    [encoder endEncoding];
    const BOOL good = ran(buffer) && (real || pointsInPixels());
    taken(into, to);
    return good;
}

static BOOL own(NSString *kind, float *to)
{
    return [kind isEqual:@"pixels"] ? placesInPixels(to) : [kind isEqual:@"bytes"] ? bytesAgain(to) : [kind isEqual:@"curved"] ? curvedCompared(to) : [kind isEqual:@"unset"] ? unsetChosen(to) : [kind isEqual:@"nostencil"] ? withoutStencil(to) : stitched([kind isEqual:@"table"], to);
}

/// MetalFX: every second pixel of the painted picture, made as large as that again
static BOOL larger(NSString *format, float *to)
{
    const BOOL high = [format isEqual:@"hdr"];
    int f = 0;
    while (strcmp(kFormats[f].name, high ? "rgba16f" : format.UTF8String) != 0) {
        if (++f == kFormatCount) {
            return NO;
        }
    }
    MTLFXSpatialScalerDescriptor *d = [MTLFXSpatialScalerDescriptor new];
    d.inputWidth = d.inputHeight = SIDE / 2;
    d.outputWidth = d.outputHeight = SIDE;
    d.colorTextureFormat = d.outputTextureFormat = kFormats[f].format;
    d.colorProcessingMode = high ? MTLFXSpatialScalerColorProcessingModeHDR : f == 3 ? MTLFXSpatialScalerColorProcessingModeLinear : MTLFXSpatialScalerColorProcessingModePerceptual;
    id<MTLFXSpatialScaler> scaler = [d newSpatialScalerWithDevice:device];
    if (scaler == nil) {
        printf("no scaler\n");
        return NO;
    }
    const NSUInteger size = (NSUInteger)kFormats[f].bytes;
    uint8_t *all = malloc(SIDE * SIDE * size);
    [painted(0, f) getBytes:all bytesPerRow:SIDE * size fromRegion:MTLRegionMake2D(0, 0, SIDE, SIDE) mipmapLevel:0];
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:kFormats[f].format width:SIDE / 2 height:SIDE / 2 mipmapped:NO];
    t.usage = scaler.colorTextureUsage;
    t.storageMode = MTLStorageModeShared;
    id<MTLTexture> small = [device newTextureWithDescriptor:t];
    for (NSUInteger i = 0; i < SIDE / 2 * SIDE / 2; i++) {
        [small replaceRegion:MTLRegionMake2D(i % (SIDE / 2), i / (SIDE / 2), 1, 1) mipmapLevel:0 withBytes:all + (2 * (i / (SIDE / 2)) * SIDE + 2 * (i % (SIDE / 2))) * size bytesPerRow:size];
    }
    free(all);
    id<MTLTexture> large = texture(kFormats[f].format, MTLStorageModePrivate), out = texture(kFormats[f].format, MTLStorageModeShared);
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    scaler.colorTexture = small;
    scaler.outputTexture = large;
    [scaler encodeToCommandBuffer:buffer];
    id<MTLBlitCommandEncoder> copy = [buffer blitCommandEncoder];
    [copy copyFromTexture:large toTexture:out];
    [copy endEncoding];
    const BOOL good = ran(buffer);
    taken(out, to);
    return good;
}

static NSArray<NSString *> *names(void)
{
    NSMutableArray<NSString *> *all = [NSMutableArray array];
    for (NSString *f in [[CIFilter filterNamesInCategory:nil] sortedArrayUsingSelector:@selector(compare:)]) {
        [all addObject:[@"ci:" stringByAppendingString:f]];
    }
    [all addObjectsFromArray:@[ @"cik:string", @"cik:source", @"cik:library", @"hdr:map", @"hdr:tone", @"hdr:photo", @"own:bytes", @"own:curved", @"own:unset", @"own:nostencil", @"own:stitched", @"own:table", @"own:pixels", @"mfx:rgba8", @"mfx:bgra8", @"mfx:rgb10a2", @"mfx:rgba16f", @"mfx:hdr" ]];
    for (NSString *kind in kinds(@"scn")) {
        [all addObject:[@"scn:" stringByAppendingString:kind]];
    }
    for (NSString *kind in kinds(@"sk")) {
        [all addObject:[@"sk:" stringByAppendingString:kind]];
    }
    for (int f = 0; f < kFormatCount - 1; f++) {
        for (NSString *k in unaries()) {
            [all addObject:[NSString stringWithFormat:@"mps:MPSImage%@:%s", k, kFormats[f].name]];
        }
        for (NSString *k in others()) {
            [all addObject:[NSString stringWithFormat:@"mps:%@:%s", k, kFormats[f].name]];
        }
    }
    return all;
}

int main(int argc, char **argv)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    if (argc > 1 && strcmp(argv[1], "--list") == 0) {
        for (NSString *name in names()) {
            if (argc == 2 || [name hasPrefix:@(argv[2])]) {
                puts(name.UTF8String);
            }
        }
        return 0;
    }
    device = pretendDevice();
    queue = [device newCommandQueue];
    fprintf(stderr, "pictures: %s\n", device.name.UTF8String);
    againAfter(argv);
    int wrong = 0;
    for (int i = 2; i < argc; i++) {
        @autoreleasepool {
            s_now = i;
            fprintf(stderr, "picture %s\n", argv[i]);
            alarm(getenv("V3DLIMIT") != NULL ? (unsigned)atoi(getenv("V3DLIMIT")) : 60);
            const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            NSArray<NSString *> *of = [@(argv[i]) componentsSeparatedByString:@":"];
            float *to = calloc(SIDE * SIDE * 4, sizeof(float));
            BOOL good = NO, numbers = NO;
            for (NSString *end in @[@"raw", @"numbers", @"png"]) { // (one from an earlier run would hide that there is none now)
                unlink([NSString stringWithFormat:@"%s/%@.%@", argv[1], [of componentsJoinedByString:@"-"], end].fileSystemRepresentation);
            }
            @try {
                good = [of[0] isEqual:@"ci"] ? filter(of[1], to) : [of[0] isEqual:@"cik"] ? brought(of[1], to) : [of[0] isEqual:@"hdr"] ? range(of[1], to) : [of[0] isEqual:@"scn"] ? scene(of[1], to)
                    : [of[0] isEqual:@"own"] ? own(of[1], to) : [of[0] isEqual:@"mfx"] ? larger(of[1], to) : [of[0] isEqual:@"sk"] ? sprites(of[1], to) : mps(of[1], of.count > 2 ? of[2] : @"rgba8", to, &numbers);
            } @catch (NSException *e) {
                printf("%s\n", e.reason.UTF8String);
            }
            alarm(0);
            if (good) {
                [[NSData dataWithBytes:to length:SIDE * SIDE * 16] writeToFile:[NSString stringWithFormat:@"%s/%@.%@", argv[1], [of componentsJoinedByString:@"-"], numbers ? @"numbers" : @"raw"] atomically:YES];
            }
            fprintf(stderr, "picture %s: %s, %llu ms\n", argv[i], good ? "made" : "NOT made", (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1000000);
            wrong += !good;
            free(to);
        }
    }
    return wrong != 0;
}
