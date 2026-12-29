// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  learned.m
//
//  learned <folder> <case>...: networks that macOS has learned, on the GPU that tools/programs/pretend.m gives (build/soft/soft.dylib): Vision's requests, networks of Core ML, and MetalFX's
//  larger pictures from small ones. With V3DHOW=cpu the same is asked of the processor: that is what the numbers have to be, so this Mac's GPU is not needed. (The GPU in software brings
//  Vision's pictures to the size of the network then, too: without any GPU Vision gives its networks black pictures, and no error.) Each case writes <folder>/<case>.txt, a line for each
//  result: "<its name> <how many> <number>...". tools/soft/learned.py compares two folders, tools/soft.sh does all of it.
//  Any network of Core ML can be tried by its place: ml:/System/Library/...mlmodelc.
//  learned --list [<start of a name>]: the cases. learned --pictures <folder>: the drawings that the requests get, to look at.
//
//  The networks are Apple's own, read where macOS has them; one that this macOS lacks is "not there". The pictures are drawn here, by the processor.
//  A line "picture <case>" in the error output goes before each, so that what the driver says and the jobs of the GPU in software (V3DSOFTLOG=1) belong to one.
//
#import <AppKit/AppKit.h>
#import <CoreML/CoreML.h>
#import <CoreVideo/CoreVideo.h>
#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>
#import <Vision/Vision.h>
#import <mach-o/dyld.h>
#import "again.h"

extern id<MTLDevice> pretendDevice(void);
static id<MTLDevice> device;
static BOOL byProcessor;
static NSMutableString *results;

static void result(NSString *name, NSUInteger count, double (^number)(NSUInteger))
{
    [results appendFormat:@"%@ %lu", [name stringByReplacingOccurrencesOfString:@" " withString:@"_"], (unsigned long)count];
    for (NSUInteger i = 0; i < count; i++) {
        [results appendFormat:@" %.7g", number(i)];
    }
    [results appendString:@"\n"];
}

static BOOL failed(NSError *error)
{
    fprintf(stderr, "learned: %s\n", error.description.UTF8String ?: "no reason given");
    return NO;
}

// ---- pictures

static const struct { const char *text; double size, y; } kWords[3] = {{"Raspberry 2026", 30, 170}, {"seven green boats", 24, 110}, {"OPEN 9-17", 36, 40}};
static const CGRect kSquare = {{40, 50}, {70, 60}}, kDisc = {{140, 120}, {80, 80}};

/// Colours, and what a request can find in it: "scene" (a landscape with a house), "face" (a drawn face), "person" (a dancer from head to foot), "text" (kWords), "shapes" (kSquare and kDisc, black)
static CGImageRef drawn(NSString *what, size_t width, size_t height)
{
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, width, height, 8, 4 * width, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextScaleCTM(c, width / 256.0, height / 256.0);
    void (^fill)(double, double, double) = ^(double r, double g, double b) { CGContextSetRGBFillColor(c, r, g, b, 1); };
    const CGFloat sky[] = {0.75, 0.85, 1, 1, 0.2, 0.45, 0.9, 1};
    CGGradientRef gradient = CGGradientCreateWithColorComponents(space, sky, NULL, 2);
    if ([what isEqual:@"text"]) {
        fill(1, 1, 1);
        CGContextFillRect(c, CGRectMake(0, 0, 256, 256));
    } else if ([what isEqual:@"face"] || [what isEqual:@"person"]) {
        fill(0.8, 0.8, 0.75);
        CGContextFillRect(c, CGRectMake(0, 0, 256, 256));
    } else {
        CGContextDrawLinearGradient(c, gradient, CGPointMake(0, 90), CGPointMake(0, 256), kCGGradientDrawsBeforeStartLocation);
    }
    if ([what isEqual:@"shapes"]) {
        fill(1, 1, 1);
        CGContextFillRect(c, CGRectMake(0, 0, 256, 256));
        fill(0, 0, 0);
        CGContextFillRect(c, kSquare);
        CGContextFillEllipseInRect(c, kDisc);
    }
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:c flipped:NO];
    void (^write)(NSString *, double, double, double) = ^(NSString *text, double size, double x, double y) {
        [text drawAtPoint:NSMakePoint(x, y) withAttributes:@{NSFontAttributeName : [NSFont systemFontOfSize:size], NSForegroundColorAttributeName : NSColor.blackColor}];
    };
    if ([what isEqual:@"text"]) {
        for (int i = 0; i < 3; i++) {
            write(@(kWords[i].text), kWords[i].size, 14, kWords[i].y);
        }
    } else if ([what isEqual:@"shapes"]) {
    } else if ([what isEqual:@"face"]) {
        write(@"🧑🏽", 100, 68, 68);
    } else if ([what isEqual:@"person"]) {
        write(@"🕺🏽", 180, 20, 20);
    } else {
        fill(1, 0.9, 0.3), CGContextFillEllipseInRect(c, CGRectMake(190, 190, 40, 40));
        fill(0.25, 0.55, 0.2), CGContextFillRect(c, CGRectMake(0, 0, 256, 90));
        fill(0.7, 0.3, 0.2), CGContextFillRect(c, CGRectMake(60, 60, 90, 70));
        fill(0.35, 0.15, 0.1);
        CGContextMoveToPoint(c, 50, 130), CGContextAddLineToPoint(c, 105, 180), CGContextAddLineToPoint(c, 160, 130), CGContextFillPath(c);
        fill(0.95, 0.95, 0.7), CGContextFillRect(c, CGRectMake(75, 95, 20, 20)), CGContextFillRect(c, CGRectMake(115, 95, 20, 20));
        fill(0.2, 0.1, 0.05), CGContextFillRect(c, CGRectMake(97, 60, 16, 28));
    }
    [NSGraphicsContext restoreGraphicsState];
    CGImageRef made = CGBitmapContextCreateImage(c);
    CGGradientRelease(gradient);
    CGContextRelease(c);
    CGColorSpaceRelease(space);
    return (CGImageRef)CFAutorelease(made);
}

/// The numbers of a picture in memory, rows without what is behind them
static void takenFrom(NSString *name, CVPixelBufferRef from)
{
    CVPixelBufferLockBaseAddress(from, kCVPixelBufferLock_ReadOnly);
    const OSType format = CVPixelBufferGetPixelFormatType(from);
    const size_t width = CVPixelBufferGetWidth(from), height = CVPixelBufferGetHeight(from), row = CVPixelBufferGetBytesPerRow(from);
    const uint8_t *at = CVPixelBufferGetBaseAddress(from);
    if (format == kCVPixelFormatType_OneComponent32Float || format == kCVPixelFormatType_OneComponent16Half || format == kCVPixelFormatType_OneComponent8) {
        result(name, width * height, ^double(NSUInteger i) {
            const uint8_t *line = at + i / width * row;
            const size_t x = i % width;
            return format == kCVPixelFormatType_OneComponent8 ? line[x] / 255.0 : format == kCVPixelFormatType_OneComponent16Half ? ((const __fp16 *)line)[x] : ((const float *)line)[x];
        });
    } else {
        fprintf(stderr, "learned: Error: a picture of a format that is not read here: %08x\n", format);
    }
    CVPixelBufferUnlockBaseAddress(from, kCVPixelBufferLock_ReadOnly);
}

// ---- Vision

// (all that is asked of one picture at once: Vision runs a network that several of them share only once. The large one for whole pictures, of "scene" and "aesthetics", takes the GPU in software minutes)
static const struct { const char *name, *picture, *requests[6]; } kRequests[] = {
    {"text", "text", {"VNRecognizeTextRequest"}}, {"textfast", "text", {"VNRecognizeTextRequest"}}, {"contours", "shapes", {"VNDetectContoursRequest"}},
    {"face", "face", {"VNDetectFaceRectanglesRequest", "VNDetectFaceLandmarksRequest", "VNDetectFaceCaptureQualityRequest"}}, {"person", "person", {"VNGeneratePersonSegmentationRequest"}},
    {"human", "person", {"VNDetectHumanRectanglesRequest"}}, // (VNDetectHumanBodyPoseRequest is not here: asked for the GPU it has one job there, for the picture, and calculates the rest itself)
    {"scene", "scene", {"VNClassifyImageRequest", "VNGenerateImageFeaturePrintRequest", "VNGenerateAttentionBasedSaliencyImageRequest", "VNGenerateObjectnessBasedSaliencyImageRequest"}},
    {"aesthetics", "scene", {"VNCalculateImageAestheticsScoresRequest"}},
};
enum { kRequestCount = sizeof(kRequests) / sizeof(kRequests[0]) };

static void observed(NSString *name, VNObservation *o)
{
    result([name stringByAppendingString:@":sure"], 1, ^double(NSUInteger i) { return o.confidence; });
    if ([o isKindOfClass:VNDetectedObjectObservation.class]) {
        const CGRect box = ((VNDetectedObjectObservation *)o).boundingBox;
        result([name stringByAppendingString:@":box"], 4, ^double(NSUInteger i) { return ((const CGFloat *)&box)[i]; });
    }
    if ([o isKindOfClass:VNFaceObservation.class]) {
        VNFaceObservation *f = (VNFaceObservation *)o;
        if (f.landmarks.allPoints != nil) {
            result([name stringByAppendingString:@":marks"], 2 * f.landmarks.allPoints.pointCount, ^double(NSUInteger i) { return ((const CGFloat *)f.landmarks.allPoints.normalizedPoints)[i]; });
        }
        if (f.faceCaptureQuality != nil) {
            result([name stringByAppendingString:@":quality"], 1, ^double(NSUInteger i) { return f.faceCaptureQuality.doubleValue; });
        }
    }
    if ([o isKindOfClass:VNPixelBufferObservation.class]) {
        takenFrom([name stringByAppendingString:@":picture"], ((VNPixelBufferObservation *)o).pixelBuffer);
    }
    if ([o isKindOfClass:VNImageAestheticsScoresObservation.class]) {
        VNImageAestheticsScoresObservation *a = (VNImageAestheticsScoresObservation *)o;
        result([name stringByAppendingString:@":score"], 2, ^double(NSUInteger i) { return i == 0 ? a.overallScore : a.isUtility; });
    }
    if ([o isKindOfClass:VNFeaturePrintObservation.class]) {
        VNFeaturePrintObservation *f = (VNFeaturePrintObservation *)o;
        const BOOL single = f.elementType == VNElementTypeFloat;
        result([name stringByAppendingString:@":print"], f.elementCount, ^double(NSUInteger i) { return single ? ((const float *)f.data.bytes)[i] : ((const double *)f.data.bytes)[i]; });
    }
    if ([o isKindOfClass:VNContoursObservation.class]) {
        VNContoursObservation *k = (VNContoursObservation *)o;
        const CGRect box = CGPathGetBoundingBox(k.normalizedPath);
        result([name stringByAppendingString:@":contours"], 5, ^double(NSUInteger i) { return i == 0 ? k.contourCount : ((const CGFloat *)&box)[i - 1]; });
    }
    if ([o isKindOfClass:VNRecognizedTextObservation.class]) {
        VNRecognizedText *t = [(VNRecognizedTextObservation *)o topCandidates:1].firstObject;
        const CGRect box = ((VNRecognizedTextObservation *)o).boundingBox;
        result([name stringByAppendingFormat:@":\"%@\"", t.string], 4, ^double(NSUInteger i) { return ((const CGFloat *)&box)[i]; });
    }
}

/// What is written in a picture, and where a shape is, one knows without asking Vision: the numbers have to be what was drawn
static BOOL drawnNumbers(NSString *name)
{
    double (^unknown)(NSUInteger) = ^(NSUInteger i) { return (double)NAN; };
    if ([name isEqual:@"contours"]) {
        result(@"VNDetectContours:found", 1, ^double(NSUInteger i) { return 1; });
        result(@"VNDetectContours:0:sure", 1, unknown);
        const CGRect box = CGRectUnion(kSquare, kDisc);
        result(@"VNDetectContours:0:contours", 5, ^double(NSUInteger i) { return i == 0 ? 2 : ((const CGFloat *)&box)[i - 1] / 256; });
        return YES;
    }
    if (![name hasPrefix:@"text"]) {
        return NO;
    }
    result(@"VNRecognizeText:found", 1, ^double(NSUInteger i) { return 3; }); // (a line that nobody wrote is a mistake, too)
    for (int i = 0; i < 3; i++) { // (how high the box of a line is, is Vision's own affair)
        const NSSize size = [@(kWords[i].text) sizeWithAttributes:@{NSFontAttributeName : [NSFont systemFontOfSize:kWords[i].size]}];
        result([NSString stringWithFormat:@"VNRecognizeText:%d:sure", i], 1, unknown);
        result([NSString stringWithFormat:@"VNRecognizeText:%d:box", i], 4, unknown);
        result([NSString stringWithFormat:@"VNRecognizeText:%d:\"%s\"", i, kWords[i].text], 4, ^double(NSUInteger k) { return k == 0 ? 14 / 256.0 : k == 2 ? size.width / 256 : NAN; });
    }
    return YES;
}

static BOOL request(const char *name)
{
    if (byProcessor && drawnNumbers(@(name))) {
        return YES;
    }
    int k = 0;
    while (k < kRequestCount && strcmp(kRequests[k].name, name) != 0) {
        k++;
    }
    if (k == kRequestCount) {
        return failed([NSError errorWithDomain:@"no request of that name" code:0 userInfo:nil]);
    }
    NSMutableArray<VNImageBasedRequest *> *asked = [NSMutableArray array];
    NSError *error = nil;
    for (int i = 0; i < 6 && kRequests[k].requests[i] != NULL; i++) {
        VNImageBasedRequest *r = [NSClassFromString(@(kRequests[k].requests[i])) new];
        if (r == nil) {
            [results appendString:@"NOT THERE\n"];
            return YES;
        }
        if ([r isKindOfClass:VNGeneratePersonSegmentationRequest.class]) {
            ((VNGeneratePersonSegmentationRequest *)r).qualityLevel = VNGeneratePersonSegmentationRequestQualityLevelFast;
            ((VNGeneratePersonSegmentationRequest *)r).outputPixelFormat = kCVPixelFormatType_OneComponent8;
        }
        if (strcmp(name, "textfast") == 0) {
            ((VNRecognizeTextRequest *)r).recognitionLevel = VNRequestTextRecognitionLevelFast;
        }
        NSDictionary<VNComputeStage, NSArray<id<MLComputeDeviceProtocol>> *> *stages = [r supportedComputeStageDevicesAndReturnError:&error];
        for (VNComputeStage stage in stages) {
            id<MLComputeDeviceProtocol> wanted = nil;
            for (id<MLComputeDeviceProtocol> d in stages[stage]) {
                if ([d isKindOfClass:byProcessor ? MLCPUComputeDevice.class : MLGPUComputeDevice.class]) {
                    wanted = d;
                }
            }
            fprintf(stderr, "learned: %s, the stage %s: %s\n", kRequests[k].requests[i], stage.UTF8String, wanted == nil ? "NO such device" : wanted.description.UTF8String);
            if (wanted != nil) {
                [r setComputeDevice:wanted forComputeStage:stage];
            }
        }
        [asked addObject:r];
    }
    VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:drawn(@(kRequests[k].picture), 256, 256) options:@{}];
    if (![handler performRequests:asked error:&error]) {
        return failed(error);
    }
    for (VNImageBasedRequest *r in asked) {
        NSString *of = [NSStringFromClass(r.class) stringByReplacingOccurrencesOfString:@"Request" withString:@""];
        if (r.results == nil) {
            return failed([NSError errorWithDomain:[of stringByAppendingString:@" has no results"] code:0 userInfo:nil]);
        }
        result([of stringByAppendingString:@":found"], 1, ^double(NSUInteger i) { return r.results.count; });
        if ([r isKindOfClass:VNClassifyImageRequest.class]) { // (in the order of the names: that of the results is by the numbers)
            NSArray<VNClassificationObservation *> *all = [r.results sortedArrayUsingDescriptors:@[ [NSSortDescriptor sortDescriptorWithKey:@"identifier" ascending:YES] ]];
            result([of stringByAppendingString:@":classes"], all.count, ^double(NSUInteger i) { return all[i].confidence; });
            continue;
        }
        [r.results enumerateObjectsUsingBlock:^(id o, NSUInteger i, BOOL *stop) { observed([NSString stringWithFormat:@"%@:%lu", of, (unsigned long)i], o); }];
    }
    return YES;
}

// ---- Core ML

#define SPOTLIGHT "/System/Library/PrivateFrameworks/SpotlightResources.framework/Versions/A/Resources/"
#define SOUND "/System/Library/Frameworks/SoundAnalysis.framework/Versions/A/Resources/"
// (networks that Core ML gives to a GPU. Most of those in macOS it does not: of 30 that were asked it left 22 to the processor, all of them small. Three of MusicUnderstanding go to the GPU, too, but the one in software was not done with DownbeatTracker after 20 minutes)
static const struct { const char *name, *path; } kModels[] = {
    {"U2Head", SPOTLIGHT "RequiredAssets_es.bundle/AssetData/qu/U2Head.mlmodelc"},
    {"SNVGGishEmbeddingModel", SOUND "SNVGGishEmbeddingModel.mlmodelc"}, // with macOS 27.2 this one and MonzaV4_1 need places of textures from 32 on
    {"MonzaV4_1", "/System/Library/PrivateFrameworks/MediaAnalysis.framework/Versions/A/Resources/MonzaV4_1.mlmodelc"},
    {"PlanResolutionModel", "/System/Library/PrivateFrameworks/IntelligenceFlowPlannerRuntime.framework/Versions/A/Resources/PlanResolutionModel.mlmodelc"},
    {"action_repetition_counter", "/System/Library/PrivateFrameworks/MediaAnalysis.framework/Versions/A/Resources/action_repetition_counter.mlmodelc"},
};
enum { kModelCount = sizeof(kModels) / sizeof(kModels[0]) };

/// Between 0 and 1, never the same for long, the same in every run, others for each `time` that a network is asked; whole numbers are small, as places in a table are
static double some(NSUInteger i, int time)
{
    return fmod(0.137 + 0.21 * time + (0.618034 + 0.0717 * time) * i + 0.01 * (i / 64), 1);
}

static MLMultiArray *filled(MLMultiArrayConstraint *how, int time, NSError **error)
{
    MLMultiArray *a = [[MLMultiArray alloc] initWithShape:how.shape dataType:how.dataType error:error];
    for (NSInteger i = 0; i < a.count; i++) {
        a[i] = how.dataType == MLMultiArrayDataTypeInt32 ? @((int)(some((NSUInteger)i, time) * 2)) : @(some((NSUInteger)i, time));
    }
    return a;
}

/// Asks `m` for the `time`th time. The names of the results begin with `before`
static BOOL asked(MLModel *m, int time, NSString *before)
{
    NSError *error = nil;
    NSMutableDictionary<NSString *, MLFeatureValue *> *in = [NSMutableDictionary dictionary];
    for (NSString *n in m.modelDescription.inputDescriptionsByName) {
        MLFeatureDescription *f = m.modelDescription.inputDescriptionsByName[n];
        if (f.type == MLFeatureTypeMultiArray) {
            in[n] = [MLFeatureValue featureValueWithMultiArray:filled(f.multiArrayConstraint, time, &error)];
        } else if (f.type == MLFeatureTypeDouble) {
            in[n] = [MLFeatureValue featureValueWithDouble:some(n.length, time)];
        } else if (f.type == MLFeatureTypeInt64) {
            in[n] = [MLFeatureValue featureValueWithInt64:1];
        } else if (f.type == MLFeatureTypeString) {
            in[n] = [MLFeatureValue featureValueWithString:@"seven green boats"];
        } else if (f.type == MLFeatureTypeImage) {
            in[n] = [MLFeatureValue featureValueWithCGImage:drawn(@"scene", 256, 256) constraint:f.imageConstraint options:nil error:&error];
        } else {
            fprintf(stderr, "learned: the input %s is of type %ld, which is not made here\n", n.UTF8String, (long)f.type);
        }
    }
    id<MLFeatureProvider> out = [m predictionFromFeatures:[[MLDictionaryFeatureProvider alloc] initWithDictionary:in error:&error] error:&error];
    if (out == nil) {
        return failed(error);
    }
    for (NSString *of in [out.featureNames.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
        MLFeatureValue *v = [out featureValueForName:of];
        NSString *n = [before stringByAppendingString:of];
        if (v.type == MLFeatureTypeMultiArray) {
            result(n, (NSUInteger)v.multiArrayValue.count, ^double(NSUInteger i) { return v.multiArrayValue[(NSInteger)i].doubleValue; });
        } else if (v.type == MLFeatureTypeDouble || v.type == MLFeatureTypeInt64) {
            result(n, 1, ^double(NSUInteger i) { return v.type == MLFeatureTypeDouble ? v.doubleValue : v.int64Value; });
        } else if (v.type == MLFeatureTypeDictionary) {
            NSArray *keys = [v.dictionaryValue.allKeys sortedArrayUsingComparator:^(id a, id b) { return [[a description] compare:[b description]]; }];
            result(n, keys.count, ^double(NSUInteger i) { return v.dictionaryValue[keys[i]].doubleValue; });
        } else if (v.type == MLFeatureTypeString) {
            result([NSString stringWithFormat:@"%@:\"%@\"", n, v.stringValue], 0, nil);
        } else if (v.type == MLFeatureTypeImage) {
            takenFrom(n, v.imageBufferValue);
        } else {
            return failed([NSError errorWithDomain:[NSString stringWithFormat:@"the result %@ is of type %ld, which is not read here", of, (long)v.type] code:0 userInfo:nil]);
        }
    }
    return YES;
}

static BOOL model(const char *name)
{
    NSString *path = nil;
    for (int k = 0; k < kModelCount; k++) {
        path = strcmp(kModels[k].name, name) == 0 ? @(kModels[k].path) : path;
    }
    if (name[0] == '/') { // (any other one, by its place)
        path = @(name);
    }
    if (path == nil || ![NSFileManager.defaultManager fileExistsAtPath:path]) {
        [results appendString:@"NOT THERE\n"];
        return YES;
    }
    MLModelConfiguration *how = [MLModelConfiguration new];
    how.computeUnits = byProcessor ? MLComputeUnitsCPUOnly : MLComputeUnitsCPUAndGPU;
    if (!byProcessor) {
        how.preferredMetalDevice = device;
    }
    NSError *error = nil;
    MLModel *m = [MLModel modelWithContentsOfURL:[NSURL fileURLWithPath:path] configuration:how error:&error];
    if (m == nil) {
        return failed(error);
    }
    // (a program asks more than once: what the first time left in memory must not be seen the second time. Only the quick one)
    return asked(m, 0, @"") && (strcmp(name, "U2Head") != 0 || asked(m, 1, @"again:"));
}

// ---- MetalFX: a picture of 64 x 64 pixels made one of 128 x 128

enum { SMALL = 64, LARGE = 128 };
static const struct { const char *name; MTLPixelFormat format; MTLFXSpatialScalerColorProcessingMode mode; float most; } kScalers[] = {
    {"rgba8", MTLPixelFormatRGBA8Unorm, MTLFXSpatialScalerColorProcessingModePerceptual, 1}, {"bgra8", MTLPixelFormatBGRA8Unorm, MTLFXSpatialScalerColorProcessingModePerceptual, 1},
    {"rgb10a2", MTLPixelFormatRGB10A2Unorm, MTLFXSpatialScalerColorProcessingModePerceptual, 1}, {"linear", MTLPixelFormatRGBA16Float, MTLFXSpatialScalerColorProcessingModeLinear, 1},
    {"hdr", MTLPixelFormatRGBA16Float, MTLFXSpatialScalerColorProcessingModeHDR, 4},
};
enum { kScalerCount = sizeof(kScalers) / sizeof(kScalers[0]) };

/// The pictures of which one knows without any GPU what they are when they are larger: one colour, a ramp in two directions, four fields that meet in the middle. x and y are places in the small one
static float shown(int which, double x, double y, int channel, float most)
{
    static const float one[3] = {0.25f, 0.5f, 0.75f}, fields[4][3] = {{0.1f, 0.2f, 0.8f}, {0.9f, 0.3f, 0.1f}, {0.2f, 0.7f, 0.4f}, {0.6f, 0.9f, 0.9f}};
    x = MIN(MAX(x, 0), SMALL - 1), y = MIN(MAX(y, 0), SMALL - 1);
    const float ramp[3] = {(float)(0.1 + 0.8 * x / (SMALL - 1)), (float)(0.9 - 0.8 * y / (SMALL - 1)), 0.5f};
    return channel == 3 ? 1 : most * (which == 0 ? one[channel] : which == 1 ? ramp[channel] : fields[(x > 31.5) + 2 * (y > 31.5)][channel]);
}

static void stored(uint8_t *to, MTLPixelFormat format, const float *v)
{
    if (format == MTLPixelFormatRGBA16Float) {
        for (int k = 0; k < 4; k++) {
            ((__fp16 *)to)[k] = (__fp16)v[k];
        }
    } else if (format == MTLPixelFormatRGB10A2Unorm) {
        *(uint32_t *)to = (uint32_t)lroundf(v[0] * 1023) | (uint32_t)lroundf(v[1] * 1023) << 10 | (uint32_t)lroundf(v[2] * 1023) << 20 | 3u << 30;
    } else {
        for (int k = 0; k < 4; k++) {
            to[k] = (uint8_t)lroundf(v[format == MTLPixelFormatBGRA8Unorm && k < 3 ? 2 - k : k] * 255);
        }
    }
}

static float loaded(const uint8_t *from, MTLPixelFormat format, int channel)
{
    return format == MTLPixelFormatRGBA16Float ? (float)((const __fp16 *)from)[channel] : format == MTLPixelFormatRGB10A2Unorm ? (float)(*(const uint32_t *)from >> 10 * channel & 1023) / 1023
        : from[format == MTLPixelFormatBGRA8Unorm ? 2 - channel : channel] / 255.0f;
}

static BOOL larger(const char *name)
{
    int f = 0;
    while (f < kScalerCount && strcmp(kScalers[f].name, name) != 0) {
        f++;
    }
    if (f == kScalerCount) {
        return failed([NSError errorWithDomain:@"no scaler of that name" code:0 userInfo:nil]);
    }
    static NSString *const pictures[] = {@"one_colour", @"ramp", @"fields"};
    const MTLPixelFormat format = kScalers[f].format;
    const float most = kScalers[f].most;
    if (byProcessor) { // MetalFX has no way for it: what has to be, and no number (nan) where the fields meet, as sharp as it may be there
        for (int which = 0; which < 3; which++) {
            result(pictures[which], LARGE * LARGE * 3, ^double(NSUInteger i) {
                const int x = (int)(i / 3) % LARGE, y = (int)(i / 3) / LARGE;
                return which == 2 && (abs(2 * x + 1 - LARGE) < 8 || abs(2 * y + 1 - LARGE) < 8) ? NAN : shown(which, (x + 0.5) / 2 - 0.5, (y + 0.5) / 2 - 0.5, i % 3, most);
            });
        }
        return YES;
    }
    if (![MTLFXSpatialScalerDescriptor supportsDevice:device]) {
        return failed([NSError errorWithDomain:@"MetalFX does not take this device" code:0 userInfo:nil]);
    }
    MTLFXSpatialScalerDescriptor *d = [MTLFXSpatialScalerDescriptor new];
    d.inputWidth = d.inputHeight = SMALL;
    d.outputWidth = d.outputHeight = LARGE;
    d.colorTextureFormat = d.outputTextureFormat = format;
    d.colorProcessingMode = kScalers[f].mode;
    id<MTLFXSpatialScaler> scaler = [d newSpatialScalerWithDevice:device];
    if (scaler == nil) {
        return failed([NSError errorWithDomain:@"no scaler" code:0 userInfo:nil]);
    }
    const NSUInteger size = format == MTLPixelFormatRGBA16Float ? 8 : 4;
    id<MTLCommandQueue> queue = [device newCommandQueue];
    for (int which = 0; which < 3; which++) {
        MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:SMALL height:SMALL mipmapped:NO];
        t.usage = scaler.colorTextureUsage;
        t.storageMode = MTLStorageModeShared;
        id<MTLTexture> small = [device newTextureWithDescriptor:t];
        t.width = t.height = LARGE;
        t.usage = scaler.outputTextureUsage;
        t.storageMode = MTLStorageModePrivate; // (as MetalFX wants it)
        id<MTLTexture> large = [device newTextureWithDescriptor:t];
        NSMutableData *in = [NSMutableData dataWithLength:SMALL * SMALL * size];
        for (int i = 0; i < SMALL * SMALL; i++) {
            const float v[4] = {shown(which, i % SMALL, i / SMALL, 0, most), shown(which, i % SMALL, i / SMALL, 1, most), shown(which, i % SMALL, i / SMALL, 2, most), 1};
            stored((uint8_t *)in.mutableBytes + (NSUInteger)i * size, format, v);
        }
        [small replaceRegion:MTLRegionMake2D(0, 0, SMALL, SMALL) mipmapLevel:0 withBytes:in.bytes bytesPerRow:SMALL * size];
        id<MTLBuffer> out = [device newBufferWithLength:LARGE * LARGE * size options:MTLResourceStorageModeShared];
        id<MTLCommandBuffer> buffer = [queue commandBuffer];
        scaler.colorTexture = small;
        scaler.outputTexture = large;
        [scaler encodeToCommandBuffer:buffer];
        id<MTLBlitCommandEncoder> copy = [buffer blitCommandEncoder];
        [copy copyFromTexture:large sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(LARGE, LARGE, 1) toBuffer:out destinationOffset:0 destinationBytesPerRow:LARGE * size
            destinationBytesPerImage:LARGE * LARGE * size];
        [copy endEncoding];
        [buffer commit];
        [buffer waitUntilCompleted];
        if (buffer.error != nil) {
            return failed(buffer.error);
        }
        result(pictures[which], LARGE * LARGE * 3, ^double(NSUInteger i) { return loaded((const uint8_t *)out.contents + i / 3 * size, format, i % 3); });
    }
    return YES;
}

// ----

static NSArray<NSString *> *names(void)
{
    NSMutableArray<NSString *> *all = [NSMutableArray array];
    for (int k = 0; k < kModelCount; k++) {
        [all addObject:[@"ml:" stringByAppendingString:@(kModels[k].name)]];
    }
    for (int k = 0; k < kRequestCount; k++) {
        [all addObject:[@"vn:" stringByAppendingString:@(kRequests[k].name)]];
    }
    for (int k = 0; k < kScalerCount; k++) {
        [all addObject:[@"fx:" stringByAppendingString:@(kScalers[k].name)]];
    }
    return all;
}

/// A way past the place where the device is given would compare this Mac's GPU, and prove nothing. (After each case: the program may begin again with the next one, and have forgotten)
static void tellOwnGPU(void)
{
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        if (strstr(_dyld_get_image_name(i), "/AGXMetal") != NULL) {
            fprintf(stderr, "learned: this Mac's own GPU has its driver in here: %s\n", _dyld_get_image_name(i));
        }
    }
}

int main(int argc, char **argv)
{
    if (argc > 1 && strcmp(argv[1], "--list") == 0) {
        for (NSString *name in names()) {
            if (argc == 2 || [name hasPrefix:@(argv[2])]) {
                puts(name.UTF8String);
            }
        }
        return 0;
    }
    if (argc > 2 && strcmp(argv[1], "--pictures") == 0) {
        for (NSString *what in @[ @"scene", @"face", @"person", @"text", @"shapes" ]) {
            NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:drawn(what, 256, 256)];
            [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[NSString stringWithFormat:@"%s/%@.png", argv[2], what] atomically:YES];
        }
        return 0;
    }
    byProcessor = getenv("V3DHOW") != NULL && strcmp(getenv("V3DHOW"), "cpu") == 0;
    device = pretendDevice();
    fprintf(stderr, "learned: on %s\n", device.name.UTF8String ?: "nothing");
    againAfter(argv);
    int wrong = 0;
    for (int i = 2; i < argc; i++) {
        @autoreleasepool {
            s_now = i;
            results = [NSMutableString string];
            NSString *file = strncmp(argv[i], "ml:/", 4) == 0 ? [@"ml-" stringByAppendingString:@(argv[i]).lastPathComponent.stringByDeletingPathExtension] : [@(argv[i]) stringByReplacingOccurrencesOfString:@":" withString:@"-"];
            file = [NSString stringWithFormat:@"%s/%@.txt", argv[1], file];
            unlink(file.fileSystemRepresentation);
            fprintf(stderr, "picture %s\n", argv[i]);
            alarm(getenv("V3DLIMIT") != NULL ? (unsigned)atoi(getenv("V3DLIMIT")) : 120);
            const uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            BOOL good = NO;
            @try {
                good = strncmp(argv[i], "ml:", 3) == 0 ? model(argv[i] + 3) : strncmp(argv[i], "vn:", 3) == 0 ? request(argv[i] + 3) : strncmp(argv[i], "fx:", 3) == 0 ? larger(argv[i] + 3) : NO;
            } @catch (NSException *e) {
                fprintf(stderr, "learned: %s\n", e.reason.UTF8String);
            }
            alarm(0);
            if (good) {
                [results writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:NULL];
            }
            tellOwnGPU();
            fprintf(stderr, "picture %s: %s, %llu ms\n", argv[i], good ? "made" : "NOT made", (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) / 1000000);
            wrong += !good;
        }
    }
    return wrong != 0;
}
