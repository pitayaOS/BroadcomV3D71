// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  graph.m
//
//  graph <file> <operation>...: small graphs of MPSGraph, one for each operation, on the device that tools/programs/pretend.m gives (build/soft/soft.dylib: ours with a GPU in software; V3DREAL=1:
//  this Mac's own); every number of their results is added to <file>, a line for each graph, with the error or the exception that it ended with. graph --list: the operations that there are.
//  <operation>_half: the same with 16-bit floats. V3DHOW, how it is run, as programs do: "handler" (not said): with a handler for the error, waiting; "run": with run..., which has no
//  place for an error (and none for the order to use the GPU alone, so not for halves on a Mac); "own": in a command buffer of the program's own, which commits it and waits, as PyTorch does; "goeson": the same, but another graph follows after commitAndContinue;
//  "heard": as "handler", without waiting in MPSGraph. "beside": as "own", and what is told is how another command buffer of the program ended, which it made before it committed the graph's.
//  tools/graph-compare.py compares two such files, and tools/soft.sh does all of it. An operation that ends the program or takes longer than V3DLIMIT seconds (60) is told in the error output.
//
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <MetalPerformanceShadersGraph/MetalPerformanceShadersGraph.h>
#import <objc/message.h>
#import "soft/again.h"

extern id<MTLDevice> pretendDevice(void);

typedef MPSGraphTensor *T;
#undef I // (complex.h's)
static MPSDataType F = MPSDataTypeFloat32; // of the graph that is made: <operation>_half has the other
static const MPSDataType H = MPSDataTypeFloat16, I = MPSDataTypeInt32;

/// The operations of one tensor, and of two, that go number by number: by the first part of their methods' names
static NSString *const kOfOne = @"identity exponent exponentBase2 exponentBase10 logarithm logarithmBase2 logarithmBase10 square squareRoot reciprocalSquareRoot reciprocal absolute absoluteSquare negative "
    "sign signbit ceil floor round rint sin cos tan sinh cosh tanh asin acos atan asinh acosh atanh erf truncate reLU sigmoid";
static NSString *const kOfTwo = @"addition subtraction multiplication division modulo power minimum maximum minimumWithNaNPropagation maximumWithNaNPropagation lessThan lessThanOrEqualTo greaterThan "
    "greaterThanOrEqualTo atan2 divisionNoNaN floorModulo";
static NSString *const kOfWhole = @"bitwiseAND bitwiseOR bitwiseXOR bitwiseLeftShift bitwiseRightShift addition subtraction multiplication division modulo minimum maximum lessThan";
static NSString *const kOfTruths = @"logicalAND logicalOR logicalNAND logicalNOR logicalXOR logicalXNOR";
static NSString *const kReductions = @"reductionSum reductionMaximum reductionMinimum reductionMaximumPropagateNaN reductionMinimumPropagateNaN reductionProduct reductionArgMaximum reductionArgMinimum";

static BOOL isHow(const char *what)
{
    return getenv("V3DHOW") != NULL && strcmp(getenv("V3DHOW"), what) == 0;
}

static T one(MPSGraph *g, NSString *name, T a)
{
    return ((T(*)(id, SEL, T, id))objc_msgSend)(g, NSSelectorFromString([name stringByAppendingString:@"WithTensor:name:"]), a, nil);
}
static T two(MPSGraph *g, NSString *name, T a, T b)
{
    return ((T(*)(id, SEL, T, T, id))objc_msgSend)(g, NSSelectorFromString([name stringByAppendingString:@"WithPrimaryTensor:secondaryTensor:name:"]), a, b, nil);
}
static T along(MPSGraph *g, NSString *name, T a, NSInteger axis)
{
    return ((T(*)(id, SEL, T, NSInteger, id))objc_msgSend)(g, NSSelectorFromString([name stringByAppendingString:@"WithTensor:axis:name:"]), a, axis, nil);
}

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "graph --list | <file> <operation>...\n");
            return 2;
        }
        if (strcmp(argv[1], "--list") != 0) {
            againAfter((char **)argv);
        }
        const BOOL lists = strcmp(argv[1], "--list") == 0, plain = isHow("run"), goesOn = isHow("goeson"), beside = isHow("beside"), own = goesOn || beside || isHow("own"), heard = isHow("heard");
        FILE *out = lists ? stdout : fopen(argv[1], "a");
        id<MTLDevice> device = lists ? nil : pretendDevice();
        id<MTLCommandQueue> queue = [device newCommandQueue];
        if (!lists) {
            fprintf(stderr, "graph: on %s\n", device.name.UTF8String);
        }
        // a, b: 8 x 8, between 0.1 and 0.9; m, n: 40 x 24 and 24 x 32; p: 1 x 4 x 12 x 12, w: 6 x 4 x 3 x 3; i: 8 x 8 whole numbers
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        NSMutableArray<T (^)(MPSGraph *, T, T, T, T, T, T, T)> *makes = [NSMutableArray array];
#define OP(name, ...) [names addObject:@name]; [makes addObject:^T(MPSGraph *g, T a, T b, T m, T n, T p, T w, T i) { return __VA_ARGS__; }]
        OP("add", [g additionWithPrimaryTensor:a secondaryTensor:b name:nil]);
        OP("divide", [g divisionWithPrimaryTensor:a secondaryTensor:b name:nil]);
        OP("power", [g powerWithPrimaryTensor:a secondaryTensor:b name:nil]);
        OP("exp", [g exponentWithTensor:a name:nil]);
        OP("log", [g logarithmWithTensor:a name:nil]);
        OP("tanh", [g tanhWithTensor:a name:nil]);
        OP("erf", [g erfWithTensor:a name:nil]);
        OP("sigmoid", [g sigmoidWithTensor:a name:nil]);
        OP("less", [g castTensor:[g lessThanWithPrimaryTensor:a secondaryTensor:b name:nil] toType:F name:@"c"]);
        OP("select", [g selectWithPredicateTensor:[g lessThanWithPrimaryTensor:a secondaryTensor:b name:nil] truePredicateTensor:a falsePredicateTensor:b name:nil]);
        OP("half", [g castTensor:[g squareWithTensor:[g castTensor:a toType:MPSDataTypeFloat16 name:@"h"] name:nil] toType:F name:@"f"]);
        OP("matmul8", [g matrixMultiplicationWithPrimaryTensor:a secondaryTensor:b name:nil]);
        OP("matmul40", [g matrixMultiplicationWithPrimaryTensor:m secondaryTensor:n name:nil]);
        OP("matmulhalf", [g castTensor:[g matrixMultiplicationWithPrimaryTensor:[g castTensor:m toType:MPSDataTypeFloat16 name:@"x"]
                                                                secondaryTensor:[g castTensor:n toType:MPSDataTypeFloat16 name:@"y"] name:nil] toType:F name:@"z"]);
        OP("softmax", [g softMaxWithTensor:a axis:1 name:nil]);
        OP("sum0", [g reductionSumWithTensor:a axis:0 name:nil]);
        OP("sum1", [g reductionSumWithTensor:m axis:1 name:nil]);
        OP("sumall", [g reductionSumWithTensor:m axes:@[@0, @1] name:nil]);
        OP("max0", [g reductionMaximumWithTensor:m axis:0 name:nil]);
        OP("argmax", [g castTensor:[g reductionArgMaximumWithTensor:m axis:1 name:nil] toType:F name:@"c"]);
        OP("mean", [g meanOfTensor:m axes:@[@0] name:nil]);
        OP("variance", [g varianceOfTensor:m axes:@[@1] name:nil]);
        OP("cumsum", [g cumulativeSumWithTensor:a axis:1 name:nil]);
        OP("sort0", [g sortWithTensor:a axis:0 name:nil]);
        OP("sort1", [g sortWithTensor:m axis:1 descending:YES name:nil]);
        OP("argsort", [g castTensor:[g argSortWithTensor:a axis:1 name:nil] toType:F name:@"c"]);
        OP("topk", [g topKWithSourceTensor:m k:4 name:nil][0]);
        OP("transpose", [g transposeTensor:m dimension:0 withDimension:1 name:nil]);
        OP("permute", [g transposeTensor:p permutation:@[@0, @2, @3, @1] name:nil]);
        OP("reshape", [g reshapeTensor:m withShape:@[@24, @40] name:nil]);
        OP("concat", [g concatTensor:a withTensor:b dimension:0 name:nil]);
        OP("slice", [g sliceTensor:m starts:@[@3, @5] ends:@[@30, @20] strides:@[@2, @3] name:nil]);
        OP("pad", [g padTensor:a withPaddingMode:MPSGraphPaddingModeConstant leftPadding:@[@1, @2] rightPadding:@[@3, @1] constantValue:7 name:nil]);
        OP("tile", [g tileTensor:a withMultiplier:@[@2, @3] name:nil]);
        OP("reverse", [g reverseTensor:a axes:@[@1] name:nil]);
        OP("broadcast", [g broadcastTensor:[g sliceTensor:a dimension:0 start:2 length:1 name:nil] toShape:@[@8, @8] name:nil]);
        OP("gather", [g gatherWithUpdatesTensor:m indicesTensor:i axis:0 batchDimensions:0 name:nil]);
        OP("scatter", [g scatterWithUpdatesTensor:a indicesTensor:[g sliceTensor:i dimension:0 start:0 length:8 name:nil] shape:@[@8, @8] axis:0 mode:MPSGraphScatterModeAdd name:nil]);
        OP("onehot", [g oneHotWithIndicesTensor:i depth:8 axis:1 dataType:F name:nil]);
        OP("bandpart", [g bandPartWithTensor:a numLower:1 numUpper:2 name:nil]);
        OP("conv", [g convolution2DWithSourceTensor:p weightsTensor:w descriptor:[MPSGraphConvolution2DOpDescriptor descriptorWithStrideInX:1 strideInY:1
            dilationRateInX:1 dilationRateInY:1 groups:1 paddingStyle:MPSGraphPaddingStyleTF_SAME dataLayout:MPSGraphTensorNamedDataLayoutNCHW
            weightsLayout:MPSGraphTensorNamedDataLayoutOIHW] name:nil]);
        OP("convstride", [g convolution2DWithSourceTensor:p weightsTensor:w descriptor:[MPSGraphConvolution2DOpDescriptor descriptorWithStrideInX:2 strideInY:2
            dilationRateInX:1 dilationRateInY:1 groups:1 paddingStyle:MPSGraphPaddingStyleTF_VALID dataLayout:MPSGraphTensorNamedDataLayoutNCHW
            weightsLayout:MPSGraphTensorNamedDataLayoutOIHW] name:nil]);
        OP("maxpool", [g maxPooling2DWithSourceTensor:p descriptor:[MPSGraphPooling2DOpDescriptor descriptorWithKernelWidth:2 kernelHeight:2 strideInX:2 strideInY:2
            paddingStyle:MPSGraphPaddingStyleTF_VALID dataLayout:MPSGraphTensorNamedDataLayoutNCHW] name:nil]);
        OP("avgpool", [g avgPooling2DWithSourceTensor:p descriptor:[MPSGraphPooling2DOpDescriptor descriptorWithKernelWidth:3 kernelHeight:3 strideInX:1 strideInY:1
            paddingStyle:MPSGraphPaddingStyleTF_SAME dataLayout:MPSGraphTensorNamedDataLayoutNCHW] name:nil]);
        OP("normalize", [g normalizationWithTensor:p meanTensor:[g meanOfTensor:p axes:@[@2, @3] name:nil] varianceTensor:[g varianceOfTensor:p axes:@[@2, @3] name:nil]
                                       gammaTensor:nil betaTensor:nil epsilon:1e-5 name:nil]);
        OP("resize", [g resizeTensor:p size:@[@20, @20] mode:MPSGraphResizeBilinear centerResult:YES alignCorners:NO layout:MPSGraphTensorNamedDataLayoutNCHW name:nil]);
        OP("random", [g randomPhiloxStateTensorWithSeed:7 name:nil]);
        OP("dropoutless", [g multiplicationWithPrimaryTensor:a secondaryTensor:[g constantWithScalar:3 dataType:F] name:nil]);
        OP("fft", [g realPartOfTensor:[g fastFourierTransformWithTensor:a axes:@[@1] descriptor:[MPSGraphFFTDescriptor descriptor] name:nil] name:nil]);
        OP("inverse", [g inverseOfTensor:[g additionWithPrimaryTensor:a secondaryTensor:[g bandPartWithTensor:[g constantWithScalar:9 shape:@[@8, @8] dataType:F]
                                                                                                    numLower:0 numUpper:0 name:nil] name:nil] name:nil]);
        OP("attention", [g scaledDotProductAttentionWithQueryTensor:[g reshapeTensor:m withShape:@[@1, @4, @10, @24] name:nil]
                                                          keyTensor:[g reshapeTensor:m withShape:@[@1, @4, @10, @24] name:nil]
                                                        valueTensor:[g reshapeTensor:m withShape:@[@1, @4, @10, @24] name:nil] scale:0.2f name:nil]);
        OP("bitand", [g castTensor:[g bitwiseANDWithPrimaryTensor:i secondaryTensor:[g constantWithScalar:3 dataType:MPSDataTypeInt32] name:nil] toType:F name:@"c"]);
        OP("nonzero", [g castTensor:[g nonZeroIndicesOfTensor:[g castTensor:i toType:F name:@"x"] name:nil] toType:F name:@"c"]);
        OP("ifelse", [g ifWithPredicateTensor:[g lessThanWithPrimaryTensor:[g reductionSumWithTensor:a axes:@[@0, @1] name:nil] secondaryTensor:[g constantWithScalar:99 dataType:F] name:nil]
                                    thenBlock:^{ return @[[g squareWithTensor:a name:nil]]; } elseBlock:^{ return @[b]; } name:nil][0]);
        OP("loop", [g forLoopWithNumberOfIterations:[g constantWithScalar:3 dataType:MPSDataTypeInt32] initialBodyArguments:@[a]
                                               body:^(T index, NSArray<T> *now) { return @[[g additionWithPrimaryTensor:now[0] secondaryTensor:b name:nil]]; } name:nil][0]);
        for (NSString *name in [kOfOne componentsSeparatedByString:@" "]) {
            // numbers of both signs, and for some those that they are meant for
            const double from = [@[@"logarithm", @"logarithmBase2", @"logarithmBase10", @"squareRoot", @"reciprocalSquareRoot"] containsObject:name] ? 0 : [name isEqual:@"acosh"] ? -1 : 0.5;
            const double by = [name hasPrefix:@"a"] && ![name hasPrefix:@"abs"] ? 1 : 3;
            OP("-", one(g, name, [g multiplicationWithPrimaryTensor:[g subtractionWithPrimaryTensor:a secondaryTensor:[g constantWithScalar:from dataType:F] name:nil]
                                                    secondaryTensor:[g constantWithScalar:by dataType:F] name:nil]));
            names[names.count - 1] = [@"one_" stringByAppendingString:name];
        }
        for (NSString *name in [kOfTwo componentsSeparatedByString:@" "]) {
            OP("-", two(g, name, a, b));
            names[names.count - 1] = [@"two_" stringByAppendingString:name];
            OP("-", two(g, name, [g castTensor:a toType:H name:@"p"], [g castTensor:b toType:H name:@"q"]));
            names[names.count - 1] = [@"halves_" stringByAppendingString:name];
        }
        for (NSString *name in [kOfWhole componentsSeparatedByString:@" "]) {
            OP("-", two(g, name, [g multiplicationWithPrimaryTensor:i secondaryTensor:[g constantWithScalar:77 dataType:I] name:nil], [g reverseTensor:[g additionWithPrimaryTensor:i secondaryTensor:[g constantWithScalar:1 dataType:I] name:nil] name:nil]));
            names[names.count - 1] = [@"whole_" stringByAppendingString:name];
        }
        for (NSString *name in [kOfTruths componentsSeparatedByString:@" "]) {
            OP("-", two(g, name, [g lessThanWithPrimaryTensor:a secondaryTensor:b name:nil], [g greaterThanWithPrimaryTensor:a secondaryTensor:[g constantWithScalar:0.5 dataType:F] name:nil]));
            names[names.count - 1] = [@"truths_" stringByAppendingString:name];
        }
        for (NSString *name in [kReductions componentsSeparatedByString:@" "]) {
            for (NSInteger axis = 0; axis < 2; axis++) {
                OP("-", along(g, name, m, axis));
                names[names.count - 1] = [NSString stringWithFormat:@"%@%ld", name, (long)axis];
            }
        }
        for (NSString *name in @[@"cumulativeSum", @"cumulativeProduct", @"cumulativeMinimum", @"cumulativeMaximum"]) {
            OP("-", along(g, name, a, 1));
            names[names.count - 1] = name;
        }
        MPSGraphConvolution2DOpDescriptor *(^flat)(NSUInteger, NSUInteger, NSUInteger) = ^(NSUInteger stride, NSUInteger dilation, NSUInteger groups) {
            return [MPSGraphConvolution2DOpDescriptor descriptorWithStrideInX:stride strideInY:stride dilationRateInX:dilation dilationRateInY:dilation groups:groups
                                                                 paddingStyle:MPSGraphPaddingStyleTF_SAME dataLayout:MPSGraphTensorNamedDataLayoutNCHW weightsLayout:MPSGraphTensorNamedDataLayoutOIHW];
        };
        MPSGraphConvolution3DOpDescriptor *solid = [MPSGraphConvolution3DOpDescriptor descriptorWithStrideInX:1 strideInY:1 strideInZ:1 dilationRateInX:1 dilationRateInY:1 dilationRateInZ:1 groups:1
                                                                                                paddingStyle:MPSGraphPaddingStyleTF_SAME dataLayout:MPSGraphTensorNamedDataLayoutNCDHW weightsLayout:MPSGraphTensorNamedDataLayoutOIDHW];
        MPSGraphPooling2DOpDescriptor *pool = [MPSGraphPooling2DOpDescriptor descriptorWithKernelWidth:2 kernelHeight:2 strideInX:2 strideInY:2 paddingStyle:MPSGraphPaddingStyleTF_VALID dataLayout:MPSGraphTensorNamedDataLayoutNCHW];
        MPSGraphPooling2DOpDescriptor *poolPlaces = [MPSGraphPooling2DOpDescriptor descriptorWithKernelWidth:2 kernelHeight:2 strideInX:2 strideInY:2 paddingStyle:MPSGraphPaddingStyleTF_VALID dataLayout:MPSGraphTensorNamedDataLayoutNCHW];
        poolPlaces.returnIndicesMode = MPSGraphPoolingReturnIndicesGlobalFlatten2D;
        poolPlaces.returnIndicesDataType = I;
        MPSGraphPooling4DOpDescriptor *pool4 = [MPSGraphPooling4DOpDescriptor descriptorWithKernelSizes:@[@1, @2, @2, @2] paddingStyle:MPSGraphPaddingStyleTF_VALID];
        pool4.strides = @[@1, @2, @2, @2];
        T (^gradient)(MPSGraph *, T, T) = ^(MPSGraph *g, T of, T by) { // with weights, or many gradients are nothing
            T sum = [g reductionSumWithTensor:[g multiplicationWithPrimaryTensor:of secondaryTensor:[g sinWithTensor:of name:nil] name:nil] axes:nil name:nil];
            return [g gradientForPrimaryTensor:sum withTensors:@[by] name:nil][by];
        };
        T (^places)(MPSGraph *, NSArray<NSNumber *> *, NSArray<NSNumber *> *) = ^(MPSGraph *g, NSArray<NSNumber *> *numbers, NSArray<NSNumber *> *shape) {
            NSMutableData *data = [NSMutableData dataWithLength:4 * numbers.count];
            for (NSUInteger e = 0; e < numbers.count; e++) {
                ((int32_t *)data.mutableBytes)[e] = numbers[e].intValue;
            }
            return [g constantWithData:data shape:shape dataType:I];
        };
        for (NSString *name in @[@"isInfinite", @"isFinite", @"isNaN"]) {
            const double odd = [name isEqual:@"isNaN"] ? NAN : -INFINITY;
            OP("-", one(g, name, [g selectWithPredicateTensor:[g lessThanWithPrimaryTensor:a secondaryTensor:b name:nil] truePredicateTensor:[g constantWithScalar:odd dataType:F] falsePredicateTensor:a name:nil]));
            names[names.count - 1] = [@"one_" stringByAppendingString:name];
        }
        for (NSString *name in @[@"equal", @"notEqual"]) {
            OP("-", two(g, name, [g floorWithTensor:[g additionWithPrimaryTensor:a secondaryTensor:a name:nil] name:nil], [g floorWithTensor:[g additionWithPrimaryTensor:b secondaryTensor:b name:nil] name:nil]));
            names[names.count - 1] = [@"two_" stringByAppendingString:name];
        }
        OP("clamp", [g clampWithTensor:a minValueTensor:[g constantWithScalar:.3 dataType:F] maxValueTensor:[g constantWithScalar:.6 dataType:F] name:nil]);
        OP("not", [g notWithTensor:[g lessThanWithPrimaryTensor:a secondaryTensor:b name:nil] name:nil]);
        OP("bitwiseNOT", [g bitwiseNOTWithTensor:i name:nil]);
        OP("bitwisePopulationCount", [g bitwisePopulationCountWithTensor:i name:nil]);
        OP("conjugate", [g imaginaryPartOfTensor:[g conjugateWithTensor:[g complexTensorWithRealTensor:a imaginaryTensor:b name:nil] name:nil] name:nil]);
        OP("complexproduct", [g realPartOfTensor:[g multiplicationWithPrimaryTensor:[g complexTensorWithRealTensor:a imaginaryTensor:b name:nil] secondaryTensor:[g complexTensorWithRealTensor:b imaginaryTensor:a name:nil] name:nil] name:nil]);
        OP("leakyReLU", [g leakyReLUWithTensor:[g subtractionWithPrimaryTensor:a secondaryTensor:b name:nil] alpha:.2 name:nil]);
        OP("logsoftmax", [g logarithmWithTensor:[g softMaxWithTensor:m axis:0 name:nil] name:nil]);
        OP("crossentropy", [g softMaxCrossEntropyWithSourceTensor:a labelsTensor:b axis:1 reductionType:MPSGraphLossReductionTypeMean name:nil]);
        OP("reductionAnd", [g reductionAndWithTensor:[g lessThanWithPrimaryTensor:a secondaryTensor:[g constantWithScalar:.8 dataType:F] name:nil] axis:1 name:nil]);
        OP("reductionOr", [g reductionOrWithTensor:[g lessThanWithPrimaryTensor:a secondaryTensor:[g constantWithScalar:.2 dataType:F] name:nil] axis:1 name:nil]);
        OP("cumsumback", [g cumulativeSumWithTensor:m axis:0 exclusive:YES reverse:YES name:nil]);
        OP("bottomk", [g bottomKWithSourceTensor:m axis:1 k:3 name:nil][0]);
        OP("topkplaces", [g topKWithSourceTensor:m axis:1 k:3 name:nil][1]);
        OP("topkgradient", [g topKWithGradientTensor:[g sliceTensor:m dimension:1 start:0 length:3 name:nil] source:m axis:1 k:3 name:nil]);
        OP("sortlong", [g sortWithTensor:[g reshapeTensor:[g tileTensor:m withMultiplier:@[@2, @2] name:nil] withShape:@[@3840] name:nil] axis:0 name:nil]);
        OP("matmulvector", [g matrixMultiplicationWithPrimaryTensor:m secondaryTensor:[g sliceTensor:n dimension:1 start:3 length:1 name:nil] name:nil]);
        OP("matmulbatch", [g matrixMultiplicationWithPrimaryTensor:[g reshapeTensor:m withShape:@[@2, @20, @24] name:nil] secondaryTensor:n name:nil]);
        OP("matmullarge", [g reductionSumWithTensor:[g matrixMultiplicationWithPrimaryTensor:[g tileTensor:m withMultiplier:@[@3, @4] name:nil] secondaryTensor:[g tileTensor:n withMultiplier:@[@4, @3] name:nil] name:nil] axis:1 name:nil]);
        OP("hamming", [g HammingDistanceWithPrimaryTensor:[g castTensor:[g reshapeTensor:i withShape:@[@8, @1] name:nil] toType:MPSDataTypeUInt32 name:@"u"] secondaryTensor:[g castTensor:[g reshapeTensor:i withShape:@[@8, @1] name:nil] toType:MPSDataTypeUInt32 name:@"u"] resultDataType:MPSDataTypeUInt32 name:nil]);
        OP("attentionmask", [g scaledDotProductAttentionWithQueryTensor:[g reshapeTensor:m withShape:@[@1, @4, @10, @24] name:nil] keyTensor:[g reshapeTensor:m withShape:@[@1, @4, @10, @24] name:nil]
                                                            valueTensor:[g reshapeTensor:m withShape:@[@1, @4, @10, @24] name:nil]
                                                             maskTensor:[g logarithmWithTensor:[g bandPartWithTensor:[g constantWithScalar:1 shape:@[@1, @1, @10, @10] dataType:F] numLower:-1 numUpper:0 name:nil] name:nil] scale:0.2f name:nil]);
        OP("conv1", [g convolution2DWithSourceTensor:p weightsTensor:[g sliceTensor:[g sliceTensor:w dimension:2 start:1 length:1 name:nil] dimension:3 start:1 length:1 name:nil] descriptor:flat(1, 1, 1) name:nil]);
        OP("convdilated", [g convolution2DWithSourceTensor:p weightsTensor:w descriptor:flat(1, 2, 1) name:nil]);
        OP("convgroups", [g convolution2DWithSourceTensor:p weightsTensor:[g sliceTensor:w dimension:1 start:0 length:2 name:nil] descriptor:flat(1, 1, 2) name:nil]);
        OP("convhalf", [g convolution2DWithSourceTensor:[g castTensor:p toType:H name:@"p"] weightsTensor:[g castTensor:w toType:H name:@"w"] descriptor:flat(1, 1, 1) name:nil]);
        OP("convbysource", gradient(g, [g convolution2DWithSourceTensor:p weightsTensor:w descriptor:flat(1, 1, 1) name:nil], p));
        OP("convbyweights", gradient(g, [g convolution2DWithSourceTensor:p weightsTensor:w descriptor:flat(2, 1, 1) name:nil], w));
        OP("convtranspose", [g convolutionTranspose2DWithSourceTensor:[g sliceTensor:[g concatTensor:p withTensor:p dimension:1 name:nil] dimension:1 start:0 length:6 name:nil] weightsTensor:w outputShape:@[@1, @4, @24, @24] descriptor:flat(2, 1, 1) name:nil]);
        OP("conv3", [g convolution3DWithSourceTensor:[g reshapeTensor:p withShape:@[@1, @2, @2, @12, @12] name:nil] weightsTensor:[g reshapeTensor:w withShape:@[@6, @2, @2, @3, @3] name:nil] descriptor:solid name:nil]);
        OP("conv3byweights", ({ T weights = [g reshapeTensor:w withShape:@[@6, @2, @2, @3, @3] name:nil]; gradient(g, [g convolution3DWithSourceTensor:[g reshapeTensor:p withShape:@[@1, @2, @2, @12, @12] name:nil] weightsTensor:weights descriptor:solid name:nil], weights); }));
        OP("depthwise", [g depthwiseConvolution2DWithSourceTensor:p weightsTensor:[g sliceTensor:[g transposeTensor:w dimension:0 withDimension:1 name:nil] dimension:1 start:0 length:1 name:nil]
            descriptor:({ MPSGraphDepthwiseConvolution2DOpDescriptor *d = [MPSGraphDepthwiseConvolution2DOpDescriptor descriptorWithDataLayout:MPSGraphTensorNamedDataLayoutNCHW weightsLayout:MPSGraphTensorNamedDataLayoutOIHW]; d.paddingStyle = MPSGraphPaddingStyleTF_SAME; d; }) name:nil]);
        OP("depthwise3", [g depthwiseConvolution3DWithSourceTensor:[g reshapeTensor:p withShape:@[@2, @2, @12, @12] name:nil] weightsTensor:[g sliceTensor:[g reshapeTensor:w withShape:@[@2, @2, @3, @18] name:nil] dimension:3 start:0 length:3 name:nil]
            descriptor:[MPSGraphDepthwiseConvolution3DOpDescriptor descriptorWithPaddingStyle:MPSGraphPaddingStyleTF_VALID] name:nil]);
        OP("poolplaces", ({ NSArray<T> *both = [g maxPooling2DReturnIndicesWithSourceTensor:p descriptor:poolPlaces name:nil]; [g additionWithPrimaryTensor:both[0] secondaryTensor:[g castTensor:both[1] toType:F name:@"f"] name:nil]; }));
        OP("poolbysource", gradient(g, [g maxPooling2DWithSourceTensor:p descriptor:pool name:nil], p));
        OP("averagebysource", gradient(g, [g avgPooling2DWithSourceTensor:p descriptor:pool name:nil], p));
        OP("maxpool4", [g maxPooling4DWithSourceTensor:p descriptor:pool4 name:nil]);
        OP("avgpool4", [g avgPooling4DWithSourceTensor:p descriptor:pool4 name:nil]);
        OP("l2pool4", [g L2NormPooling4DWithSourceTensor:p descriptor:pool4 name:nil]);
        OP("gathernd", [g gatherNDWithUpdatesTensor:m indicesTensor:places(g, @[@1, @2, @39, @23, @7, @0], @[@3, @2]) batchDimensions:0 name:nil]);
        OP("gatheralong", [g gatherAlongAxis:0 withUpdatesTensor:a indicesTensor:[g broadcastTensor:i toShape:@[@8, @8] name:nil] name:nil]);
        OP("scatternd", [g scatterNDWithUpdatesTensor:[g sliceTensor:[g reshapeTensor:a withShape:@[@64] name:nil] dimension:0 start:0 length:3 name:nil] indicesTensor:places(g, @[@1, @2, @3, @3, @1, @2], @[@3, @2]) shape:@[@4, @4] batchDimensions:0 mode:MPSGraphScatterModeAdd name:nil]);
        OP("scatterdata", [g scatterWithDataTensor:a updatesTensor:b indicesTensor:i axis:0 mode:MPSGraphScatterModeMax name:nil]);
        OP("scatteralong", [g scatterAlongAxis:1 withDataTensor:a updatesTensor:b indicesTensor:[g broadcastTensor:i toShape:@[@8, @8] name:nil] mode:MPSGraphScatterModeSet name:nil]);
        OP("samplegrid", [g sampleGridWithSourceTensor:p coordinateTensor:[g subtractionWithPrimaryTensor:[g multiplicationWithPrimaryTensor:[g reshapeTensor:[g sliceTensor:m dimension:0 start:0 length:12 name:nil] withShape:@[@1, @12, @12, @2] name:nil] secondaryTensor:[g constantWithScalar:2 dataType:F] name:nil]
            secondaryTensor:[g constantWithScalar:1 dataType:F] name:nil] layout:MPSGraphTensorNamedDataLayoutNCHW normalizeCoordinates:YES relativeCoordinates:NO alignCorners:NO paddingMode:MPSGraphPaddingModeZero samplingMode:MPSGraphResizeBilinear constantValue:0 name:nil]);
        OP("resizenearest", [g resizeTensor:p size:@[@7, @31] mode:MPSGraphResizeNearest centerResult:YES alignCorners:NO layout:MPSGraphTensorNamedDataLayoutNCHW name:nil]);
        OP("resizebysource", gradient(g, [g resizeTensor:p size:@[@20, @20] mode:MPSGraphResizeBilinear centerResult:YES alignCorners:NO layout:MPSGraphTensorNamedDataLayoutNCHW name:nil], p));
        OP("rnn", ({ MPSGraphSingleGateRNNDescriptor *d = [MPSGraphSingleGateRNNDescriptor descriptor]; [g singleGateRNNWithSourceTensor:[g reshapeTensor:m withShape:@[@5, @8, @24] name:nil] recurrentWeight:[g sliceTensor:[g reshapeTensor:n withShape:@[@32, @24] name:nil] dimension:0 start:0 length:24 name:nil]
            inputWeight:nil bias:nil initState:nil mask:nil descriptor:d name:nil][0]; }));
        OP("lstm", ({ MPSGraphLSTMDescriptor *d = [MPSGraphLSTMDescriptor descriptor]; T many = [g reshapeTensor:[g sliceTensor:[g tileTensor:[g subtractionWithPrimaryTensor:m secondaryTensor:[g constantWithScalar:.5 dataType:F] name:nil] withMultiplier:@[@3, @1] name:nil] dimension:0 start:0 length:32 name:nil] withShape:@[@32, @24] name:nil];
            [g LSTMWithSourceTensor:[g reshapeTensor:m withShape:@[@5, @8, @24] name:nil] recurrentWeight:[g sliceTensor:many dimension:1 start:0 length:8 name:nil] inputWeight:many bias:nil initState:nil initCell:nil descriptor:d name:nil][0]; }));
        OP("gru", ({ MPSGraphGRUDescriptor *d = [MPSGraphGRUDescriptor descriptor]; T many = [g sliceTensor:[g subtractionWithPrimaryTensor:m secondaryTensor:[g constantWithScalar:.5 dataType:F] name:nil] dimension:0 start:0 length:24 name:nil];
            [g GRUWithSourceTensor:[g reshapeTensor:m withShape:@[@5, @8, @24] name:nil] recurrentWeight:[g sliceTensor:many dimension:1 start:0 length:8 name:nil] inputWeight:many bias:nil initState:nil descriptor:d name:nil][0]; }));
        OP("quantize", [g quantizeTensor:a scale:.01 zeroPoint:-20 dataType:MPSDataTypeInt8 name:nil]);
        OP("dequantize", [g dequantizeTensor:[g castTensor:i toType:MPSDataTypeInt8 name:@"i8"] scale:.01 zeroPoint:3 dataType:F name:nil]);
        OP("stencil", [g stencilWithSourceTensor:p weightsTensor:[g sliceTensor:w dimension:0 start:0 length:1 name:nil] descriptor:[MPSGraphStencilOpDescriptor descriptorWithPaddingStyle:MPSGraphPaddingStyleTF_SAME] name:nil]);
        OP("imtocol", [g imToColWithSourceTensor:p descriptor:[MPSGraphImToColOpDescriptor descriptorWithKernelWidth:3 kernelHeight:3 strideInX:2 strideInY:2 dilationRateInX:1 dilationRateInY:1 dataLayout:MPSGraphTensorNamedDataLayoutNCHW] name:nil]);
        OP("fftback", [g realPartOfTensor:[g fastFourierTransformWithTensor:[g complexTensorWithRealTensor:m imaginaryTensor:m name:nil] axes:@[@0, @1] descriptor:({ MPSGraphFFTDescriptor *d = [MPSGraphFFTDescriptor descriptor]; d.inverse = YES; d.scalingMode = MPSGraphFFTScalingModeSize; d; }) name:nil] name:nil]);
        OP("fftreal", [g imaginaryPartOfTensor:[g realToHermiteanFFTWithTensor:m axes:@[@1] descriptor:[MPSGraphFFTDescriptor descriptor] name:nil] name:nil]);
        OP("fftrealback", [g HermiteanToRealFFTWithTensor:[g realToHermiteanFFTWithTensor:m axes:@[@1] descriptor:[MPSGraphFFTDescriptor descriptor] name:nil] axes:@[@1] descriptor:[MPSGraphFFTDescriptor descriptor] name:nil]);
        OP("uniform", [g randomUniformTensorWithShape:@[@50] seed:11 name:nil]);
        OP("normal", [g randomTensorWithShape:@[@50] descriptor:[MPSGraphRandomOpDescriptor descriptorWithDistribution:MPSGraphRandomDistributionNormal dataType:F] seed:5 name:nil]);
        OP("wholerandom", ({ MPSGraphRandomOpDescriptor *d = [MPSGraphRandomOpDescriptor descriptorWithDistribution:MPSGraphRandomDistributionUniform dataType:I]; d.minInteger = -9; d.maxInteger = 100; [g randomTensorWithShape:@[@50] descriptor:d seed:5 name:nil]; }));
        OP("depthtospace", [g depthToSpace2DTensor:p widthAxis:3 heightAxis:2 depthAxis:1 blockSize:2 usePixelShuffleOrder:YES name:nil]);
        OP("spacetodepth", [g spaceToDepth2DTensor:p widthAxis:3 heightAxis:2 depthAxis:1 blockSize:3 usePixelShuffleOrder:NO name:nil]);
        OP("spacetobatch", [g spaceToBatchTensor:p spatialAxes:@[@2, @3] batchAxis:0 blockDimensions:@[@2, @3] usePixelShuffleOrder:NO name:nil]);
        OP("batchtospace", [g batchToSpaceTensor:[g transposeTensor:p dimension:0 withDimension:1 name:nil] spatialAxes:@[@2, @3] batchAxis:0 blockDimensions:@[@2, @2] usePixelShuffleOrder:NO name:nil]);
        OP("padreflect", [g padTensor:p withPaddingMode:MPSGraphPaddingModeReflect leftPadding:@[@0, @0, @2, @3] rightPadding:@[@0, @0, @1, @4] constantValue:0 name:nil]);
        OP("padbysource", gradient(g, [g padTensor:p withPaddingMode:MPSGraphPaddingModeSymmetric leftPadding:@[@0, @0, @2, @3] rightPadding:@[@0, @0, @1, @4] constantValue:0 name:nil], p));
        OP("sliceback", gradient(g, [g sliceTensor:m starts:@[@3, @5] ends:@[@30, @20] strides:@[@2, @3] name:nil], m));
        OP("sliceupdate", [g sliceUpdateDataTensor:m updateTensor:a starts:@[@3, @5] ends:@[@19, @21] strides:@[@2, @2] name:nil]);
        OP("stack", [g stackTensors:@[a, b, a] axis:1 name:nil]);
        OP("split", [g splitTensor:m splitSizes:@[@10, @25, @5] axis:0 name:nil][1]);
        OP("interleave", [g concatTensors:@[a, b] dimension:1 interleave:YES name:nil]);
        OP("shape", [g shapeOfTensor:p name:nil]);
        OP("coordinate", [g coordinateAlongAxis:1 withShape:@[@5, @6] name:nil]);
        OP("bitcast", [g reinterpretCastTensor:a toType:I name:nil]);
        OP("bytes", [g castTensor:[g castTensor:[g multiplicationWithPrimaryTensor:a secondaryTensor:[g constantWithScalar:200 dataType:F] name:nil] toType:MPSDataTypeUInt8 name:@"u"] toType:I name:@"i"]);
        OP("shorts", [g additionWithPrimaryTensor:[g castTensor:i toType:MPSDataTypeInt16 name:@"s"] secondaryTensor:[g constantWithScalar:30000 dataType:MPSDataTypeInt16] name:nil]);
        OP("longs", [g castTensor:[g bitwiseRightShiftWithPrimaryTensor:[g multiplicationWithPrimaryTensor:[g castTensor:i toType:MPSDataTypeInt64 name:@"l"] secondaryTensor:[g constantWithScalar:5000000000 dataType:MPSDataTypeInt64] name:nil] secondaryTensor:[g constantWithScalar:20 dataType:MPSDataTypeInt64] name:nil] toType:I name:@"i"]);
        OP("bfloats", [g castTensor:[g additionWithPrimaryTensor:[g castTensor:a toType:MPSDataTypeBFloat16 name:@"x"] secondaryTensor:[g castTensor:b toType:MPSDataTypeBFloat16 name:@"y"] name:nil] toType:F name:@"z"]);
        OP("normbygamma", ({ T gamma = [g constantWithScalar:1.5 shape:@[@1, @4, @1, @1] dataType:F], mean = [g meanOfTensor:p axes:@[@0, @2, @3] name:nil], var = [g varianceOfTensor:p axes:@[@0, @2, @3] name:nil];
            [g normalizationGammaGradientWithIncomingGradientTensor:[g normalizationWithTensor:p meanTensor:mean varianceTensor:var gammaTensor:gamma betaTensor:nil epsilon:1e-5f name:nil] sourceTensor:p meanTensor:mean varianceTensor:var reductionAxes:@[@0, @2, @3] epsilon:1e-5f name:nil]; }));
        OP("adam", ({ T zero = [g constantWithScalar:0 shape:@[@8, @8] dataType:F]; T (^c)(double) = ^(double v) { return [g constantWithScalar:v dataType:F]; };
            [g adamWithLearningRateTensor:c(.01) beta1Tensor:c(.9) beta2Tensor:c(.999) epsilonTensor:c(1e-7) beta1PowerTensor:c(.9) beta2PowerTensor:c(.999) valuesTensor:a momentumTensor:zero velocityTensor:zero maximumVelocityTensor:nil gradientTensor:b name:nil][0]; }));
        OP("descent", [g stochasticGradientDescentWithLearningRateTensor:[g constantWithScalar:.1 dataType:F] valuesTensor:a gradientTensor:b name:nil]);
        OP("while", [g whileWithInitialInputs:@[a, [g constantWithScalar:0 dataType:I]] before:^T(NSArray<T> *now, NSMutableArray<T> *results) { [results addObjectsFromArray:now]; return [g lessThanWithPrimaryTensor:now[1] secondaryTensor:[g constantWithScalar:4 dataType:I] name:nil]; }
            after:^(NSArray<T> *now) { return @[[g multiplicationWithPrimaryTensor:now[0] secondaryTensor:b name:nil], [g additionWithPrimaryTensor:now[1] secondaryTensor:[g constantWithScalar:1 dataType:I] name:nil]]; } name:nil][0]);
        OP("learning", ({ T weights = n, off = [g subtractionWithPrimaryTensor:[g sigmoidWithTensor:[g matrixMultiplicationWithPrimaryTensor:m secondaryTensor:weights name:nil] name:nil] secondaryTensor:[g constantWithScalar:.5 dataType:F] name:nil];
            [g gradientForPrimaryTensor:[g meanOfTensor:[g squareWithTensor:off name:nil] axes:@[@0, @1] name:nil] withTensors:@[weights] name:nil][weights]; }));

        if (lists) {
            for (NSString *name in names) {
                puts(name.UTF8String);
                // (the first two are for 32 bits alone. This Mac's GPU, macOS 27.2, gives other numbers for the least three of a line of halves each time it is
                // asked, and wrong ones: nothing to compare with)
                if (![@[@"inverse", @"imtocol", @"bottomk"] containsObject:name]) {
                    printf("%s_half\n", name.UTF8String);
                }
            }
            return 0;
        }
        int wrong = 0;
        for (int j = 2; j < argc; j++) {
            NSString *name = @(argv[j]);
            const BOOL half = [name hasSuffix:@"_half"];
            F = half ? H : MPSDataTypeFloat32;
            const NSUInteger k = [names indexOfObject:half ? [name substringToIndex:name.length - 5] : name];
            s_now = j;
            if (k == NSNotFound) {
                fprintf(stderr, "graph: no operation %s\n", argv[j]);
                continue;
            }
            alarm(getenv("V3DLIMIT") != NULL ? (unsigned)atoi(getenv("V3DLIMIT")) : 60);
            @autoreleasepool {
                MPSGraph *g = [MPSGraph new];
                NSArray<NSArray<NSNumber *> *> *shapes = @[@[@8, @8], @[@8, @8], @[@40, @24], @[@24, @32], @[@1, @4, @12, @12], @[@6, @4, @3, @3], @[@8]];
                T in[7];
                NSMutableDictionary<T, MPSGraphTensorData *> *all = [NSMutableDictionary dictionary], *feeds = [NSMutableDictionary dictionary];
                MPSGraphDevice *on = [MPSGraphDevice deviceWithMTLDevice:device];
                uint32_t seed = 12345;
                for (int s = 0; s < 7; s++) {
                    in[s] = [g placeholderWithShape:shapes[s] dataType:s == 6 ? MPSDataTypeInt32 : MPSDataTypeFloat32 name:[NSString stringWithFormat:@"in%d", s]];
                    NSUInteger count = 1;
                    for (NSNumber *n in shapes[s]) {
                        count *= n.unsignedIntegerValue;
                    }
                    NSMutableData *data = [NSMutableData dataWithLength:4 * count];
                    for (NSUInteger e = 0; e < count; e++) {
                        seed = seed * 1103515245u + 12345u;
                        if (s == 6) {
                            ((int32_t *)data.mutableBytes)[e] = (int32_t)((e * 5 + 2) % 8); // each once
                        } else {
                            ((float *)data.mutableBytes)[e] = 0.1f + 0.8f * (float)(seed >> 8 & 0xffff) / 65536;
                        }
                    }
                    all[in[s]] = [[MPSGraphTensorData alloc] initWithDevice:on data:data shape:shapes[s] dataType:in[s].dataType];
                }
                fprintf(stderr, "picture %s\n", argv[j]); // (as tools/soft/pictures.m says it, for who reads the log)
                NSArray<T> *given0 = [NSArray arrayWithObjects:in count:7]; // (what is fed stays as it is)
                for (int s = 0; s < 6 && half; s++) {
                    in[s] = [g castTensor:in[s] toType:H name:[NSString stringWithFormat:@"half%d", s]];
                }
                T result = makes[k](g, in[0], in[1], in[2], in[3], in[4], in[5], in[6]);
                if (result.dataType != MPSDataTypeFloat32 && result.dataType != I) {
                    result = [g castTensor:result toType:MPSDataTypeFloat32 name:@"as floats"];
                }
                for (T t in g.placeholderTensors) {
                    feeds[t] = all[t];
                }
                __block NSError *failed = nil;
                NSString *thrown = nil;
                NSDictionary<T, MPSGraphTensorData *> *given = nil;
                @try {
                    MPSGraphExecutionDescriptor *how = [MPSGraphExecutionDescriptor new];
                    // everything on the GPU: else half floats go to a Mac's Neural Engine, which a Pi does not have
                    how.compilationDescriptor = [MPSGraphCompilationDescriptor new];
                    how.compilationDescriptor.optimizationLevel = MPSGraphOptimizationLevel0;
                    if (own) {
                        MPSCommandBuffer *buffer = [MPSCommandBuffer commandBufferFromCommandQueue:queue];
                        given = [g encodeToCommandBuffer:buffer feeds:feeds targetTensors:@[result] targetOperations:nil executionDescriptor:how];
                        if (goesOn) {
                            [buffer commitAndContinue];
                            T two = [g additionWithPrimaryTensor:given0[0] secondaryTensor:given0[1] name:nil];
                            [g encodeToCommandBuffer:buffer feeds:@{given0[0] : all[given0[0]], given0[1] : all[given0[1]]} targetTensors:@[two] targetOperations:nil executionDescriptor:nil];
                        }
                        id<MTLCommandBuffer> other = beside ? [queue commandBuffer] : nil;
                        id<MTLBlitCommandEncoder> fill = [other blitCommandEncoder];
                        [fill fillBuffer:[device newBufferWithLength:64 options:0] range:NSMakeRange(0, 64) value:7];
                        [fill endEncoding];
                        [buffer commit];
                        @try {
                            [buffer waitUntilCompleted];
                        } @catch (NSException *exception) {
                            if (!beside) {
                                @throw;
                            }
                        }
                        [other commit];
                        [other waitUntilCompleted];
                        failed = beside ? other.error : buffer.error;
                    } else if (plain) {
                        given = [g runWithMTLCommandQueue:queue feeds:feeds targetTensors:@[result] targetOperations:nil];
                    } else {
                        how.waitUntilCompleted = !heard;
                        dispatch_semaphore_t ended = dispatch_semaphore_create(0);
                        how.completionHandler = ^(NSDictionary *results, NSError *error) {
                            failed = error;
                            dispatch_semaphore_signal(ended);
                        };
                        given = [g runAsyncWithMTLCommandQueue:queue feeds:feeds targetTensors:@[result] targetOperations:nil executionDescriptor:how];
                        dispatch_semaphore_wait(ended, DISPATCH_TIME_FOREVER);
                    }
                } @catch (NSException *exception) {
                    thrown = exception.reason;
                }
                MPSNDArray *array = given[result].mpsndarray;
                NSUInteger count = array != nil ? 1 : 0;
                for (NSUInteger d = 0; d < array.numberOfDimensions; d++) {
                    count *= [array lengthOfDimension:d];
                }
                fprintf(out, "%s%s%s%s%s:", argv[j], failed != nil ? " ERROR " : "", failed != nil ? failed.localizedDescription.UTF8String : "",
                        thrown != nil ? " THROWN " : "", thrown != nil ? thrown.UTF8String : "");
                wrong += failed != nil || thrown != nil;
                if (array != nil && (array.dataType == MPSDataTypeFloat32 || array.dataType == MPSDataTypeInt32)) {
                    NSMutableData *data = [NSMutableData dataWithLength:4 * count];
                    [array readBytes:data.mutableBytes strideBytes:nil];
                    for (NSUInteger e = 0; e < count; e++) {
                        fprintf(out, " %.7g", array.dataType == MPSDataTypeFloat32 ? (double)((const float *)data.bytes)[e] : (double)((const int32_t *)data.bytes)[e]);
                    }
                }
                fprintf(out, "\n");
                fflush(out);
                alarm(0);
            }
        }
        fclose(out);
        fprintf(stderr, "graph: %d ended with an error\n", wrong);
    }
    return 0;
}
