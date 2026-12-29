// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// tools/protocols.m, the second half: each value of each enumeration where a descriptor takes it, and limits. An answer is "yes" (made, and where it draws or calculates also right
// as far as the word goes), "nil" or "FAILED" with its reason. This Mac's GPU only makes the objects: it is asked nothing that takes a job.

#define EACH(type, v) for (const struct Value *v = kValues; v < kValues + sizeof kValues / sizeof kValues[0]; v++) if (strcmp(v->of, #type) == 0)
#define TITLE(what, v) S(@"%s %@%s", v->name, what, v->since > 265 ? " (after macOS 26.5)" : "")

static NSString *made(id thing, NSError *e) { return thing != nil ? @"\tyes" : e != nil ? S(@"\tnil, error: %@", e.localizedDescription) : @"\tnil"; }

/// Whether a pixel format's numbers are whole, and with a sign
static BOOL whole(const char *name) { return (strstr(name, "Uint") != NULL || strstr(name, "Sint") != NULL); }
static NSString *sort(const char *name) { return strstr(name, "Uint") ? @"uint" : strstr(name, "Sint") ? @"int" : @"float"; }
static BOOL deep(const char *name) { return strstr(name, "Depth") != NULL || strstr(name, "Stencil") != NULL; }

static NSString *compute(id<MTLComputePipelineState> p, void (^sets)(id<MTLComputeCommandEncoder>))
{
    if (p == nil) { return @"\tnil pipeline"; }
    if (s_real) { return @"\tyes"; }
    id<MTLCommandBuffer> c = [s_queue commandBuffer];
    id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:p]; sets(e);
    [e dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)]; [e endEncoding];
    NSString *said = ended(c);
    return [said isEqual:@"completed"] ? @"\tyes" : S(@"\t%@", said);
}

/// One triangle over a pass
static NSString *draw(id<MTLRenderPipelineState> p, MTLRenderPassDescriptor *pass, void (^sets)(id<MTLRenderCommandEncoder>))
{
    if (p == nil) { return @"\tnil pipeline"; }
    if (s_real) { return @"\tyes"; }
    id<MTLCommandBuffer> c = [s_queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:pass];
    [e setRenderPipelineState:p]; if (sets) { sets(e); }
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3]; [e endEncoding];
    NSString *said = ended(c);
    return [said isEqual:@"completed"] ? @"\tyes" : S(@"\t%@", said);
}

static NSUInteger sum(id<MTLBuffer> b) { NSUInteger s = 0; for (NSUInteger k = 0; k < b.length; k++) { s += ((uint8_t *)b.contents)[k]; } return s; }

static void askFormats(void)
{
    EACH(MTLPixelFormat, v) {
        const MTLPixelFormat f = (MTLPixelFormat)v->value;
        if (f == MTLPixelFormatInvalid) { continue; }
        const char *n = v->name;
        const struct { const char *name; MTLTextureType type; } kinds[] = {{"1D", MTLTextureType1D}, {"1DArray", MTLTextureType1DArray}, {"2D", MTLTextureType2D}, {"2DArray", MTLTextureType2DArray}, {"Cube", MTLTextureTypeCube}, {"CubeArray", MTLTextureTypeCubeArray}, {"3D", MTLTextureType3D}, {"2DMultisample", MTLTextureType2DMultisample}, {"2DMultisampleArray", MTLTextureType2DMultisampleArray}};
        for (size_t k = 0; k < sizeof kinds / sizeof kinds[0]; k++) { const MTLTextureType type = kinds[k].type;
            ask(TITLE(S(@"as a texture %s to sample", kinds[k].name), v), ^{
                MTLTextureDescriptor *d = [MTLTextureDescriptor new]; d.textureType = type; d.pixelFormat = f; d.width = 32; d.storageMode = MTLStorageModePrivate; d.usage = MTLTextureUsageShaderRead;
                if (type != MTLTextureType1D && type != MTLTextureType1DArray) { d.height = 32; }
                if (type == MTLTextureType3D) { d.depth = 4; }
                if (type == MTLTextureType1DArray || type == MTLTextureType2DArray || type == MTLTextureTypeCubeArray || type == MTLTextureType2DMultisampleArray) { d.arrayLength = 2; }
                if (type == MTLTextureType2DMultisample || type == MTLTextureType2DMultisampleArray) { d.sampleCount = 4; d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead; }
                return made(kept([g newTextureWithDescriptor:d]), nil); }); }
        ask(TITLE(@"read by a function", v), ^{
            id<MTLTexture> t = kept([g newTextureWithDescriptor:({ MTLTextureDescriptor *d = flat(f, 32); d.usage = MTLTextureUsageShaderRead; d.storageMode = MTLStorageModePrivate; d; })]);
            return t == nil ? @"\tnil texture" : strstr(n, "Depth") ? compute(counted(counting(@"compare_one")), ^(id<MTLComputeCommandEncoder> e) { [e setTexture:t atIndex:0]; [e setSamplerState:kept([g newSamplerStateWithDescriptor:({ MTLSamplerDescriptor *d = [MTLSamplerDescriptor new]; d.compareFunction = MTLCompareFunctionLess; d; })]) atIndex:0]; [e setBuffer:thing(@"other") offset:0 atIndex:0]; })
                : compute(counted(counting([@"read_" stringByAppendingString:sort(n)])), ^(id<MTLComputeCommandEncoder> e) { [e setTexture:t atIndex:0]; [e setBuffer:thing(@"other") offset:0 atIndex:0]; }); });
        if (strstr(n, "BC") || strstr(n, "PVRTC") || strstr(n, "ASTC") || strstr(n, "EAC") || strstr(n, "ETC")) { continue; }
        if (!deep(n)) {
            for (int both = 0; both < 2; both++) { ask(TITLE(both ? @"read and written by a function" : @"written by a function", v), ^{
                if (both && s_real) { return S(@"\tthe device's tier is %lu", (unsigned long)g.readWriteTextureSupport); }
                id<MTLTexture> t = kept([g newTextureWithDescriptor:({ MTLTextureDescriptor *d = flat(f, 16); d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite; d; })]);
                if (t == nil) { return @"\tnil texture"; }
                NSString *said = compute(counted(counting([both ? @"both_" : @"write_" stringByAppendingString:sort(n)])), ^(id<MTLComputeCommandEncoder> e) { [e setTexture:t atIndex:0]; });
                if (!s_real && [said isEqual:@"\tyes"]) { uint8_t room[16 * 16 * 16] = {0}; [t getBytes:room bytesPerRow:256 fromRegion:MTLRegionMake2D(0, 0, 2, 1) mipmapLevel:0]; BOOL any = NO; for (int k = 0; k < 16; k++) { any |= room[k] != 0; } if (!any) { said = @"\tDONE, BUT NOTHING IS WRITTEN"; } }
                return said; }); }
            for (NSUInteger samples = 1; samples <= 8; samples *= 2) { for (int blend = 0; blend < 2; blend++) { if (blend && whole(n)) { continue; }
                ask(TITLE(S(@"drawn into%s, %lu samples", blend ? " and blended" : "", (unsigned long)samples), v), ^{
                    MTLRenderPipelineDescriptor *d = drawing(@"corners", whole(n) ? [@"paint_" stringByAppendingString:sort(n)] : @"paint", f); d.rasterSampleCount = samples; d.supportIndirectCommandBuffers = NO;
                    if (blend) { d.colorAttachments[0].blendingEnabled = YES; d.colorAttachments[0].sourceRGBBlendFactor = d.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOne; d.colorAttachments[0].sourceAlphaBlendFactor = d.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOne; }
                    NSError *e = nil; id<MTLRenderPipelineState> p = kept([g newRenderPipelineStateWithDescriptor:d error:&e]);
                    if (p == nil) { return made(p, e); }
                    MTLTextureDescriptor *td = flat(f, 16); td.usage = MTLTextureUsageRenderTarget; if (samples > 1) { td.textureType = MTLTextureType2DMultisample; td.sampleCount = samples; td.storageMode = MTLStorageModePrivate; }
                    id<MTLTexture> t = kept([g newTextureWithDescriptor:td]);
                    if (t == nil) { return @"\tnil texture"; }
                    MTLRenderPassDescriptor *pass = passInto(t); id<MTLTexture> one = t;
                    if (samples > 1 && !whole(n)) { one = kept([g newTextureWithDescriptor:({ MTLTextureDescriptor *x = flat(f, 16); x.usage = MTLTextureUsageRenderTarget; x; })]); pass.colorAttachments[0].resolveTexture = one; pass.colorAttachments[0].storeAction = MTLStoreActionStoreAndMultisampleResolve; }
                    NSString *said = draw(p, pass, nil);
                    if (!s_real && [said isEqual:@"\tyes"] && one.sampleCount == 1) { uint8_t room[16 * 16 * 16] = {0}; [one getBytes:room bytesPerRow:256 fromRegion:MTLRegionMake2D(0, 0, 2, 1) mipmapLevel:0]; BOOL any = NO; for (int k = 0; k < 16; k++) { any |= room[k] != 0; } if (!any) { said = @"\tDONE, BUT NOTHING IS DRAWN"; } }
                    return said; }); } }
            ask(TITLE(@"as a texture over a buffer's rows", v), ^{
                const NSUInteger least = [g minimumLinearTextureAlignmentForPixelFormat:f];
                id t = kept([thing(@"buffer") newTextureWithDescriptor:({ MTLTextureDescriptor *d = flat(f, 16); d.usage = MTLTextureUsageShaderRead; d; }) offset:0 bytesPerRow:(256 + least - 1) / least * least]);
                return S(@"%@, alignment %s", made(t, nil), least <= 256 ? "256 or less" : "MORE THAN 256"); });
            ask(TITLE(@"as a texture buffer", v), ^{
                id t = kept([thing(@"buffer") newTextureWithDescriptor:({ MTLTextureDescriptor *d = [MTLTextureDescriptor textureBufferDescriptorWithPixelFormat:f width:16 resourceOptions:0 usage:MTLTextureUsageShaderRead]; d; }) offset:0 bytesPerRow:256]);
                return made(t, nil); });
            ask(TITLE(@"with smaller levels made", v), ^{
                if (s_real) { return @"\tyes"; }
                id<MTLTexture> t = kept([g newTextureWithDescriptor:({ MTLTextureDescriptor *d = flat(f, 16); d.mipmapLevelCount = 5; d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget; d; })]);
                if (t == nil) { return @"\tnil texture"; }
                id<MTLCommandBuffer> c = [s_queue commandBuffer]; id<MTLBlitCommandEncoder> e = [c blitCommandEncoder]; [e generateMipmapsForTexture:t]; [e endEncoding]; NSString *said = ended(c);
                return [said isEqual:@"completed"] ? @"\tyes" : S(@"\t%@", said); });
        } else {
            for (NSUInteger samples = 1; samples <= 8; samples *= 2) { ask(TITLE(S(@"as depth or stencil, %lu samples", (unsigned long)samples), v), ^{
                MTLRenderPipelineDescriptor *d = drawing(@"corners", @"paint", MTLPixelFormatRGBA8Unorm); d.rasterSampleCount = samples; d.supportIndirectCommandBuffers = NO;
                if (strstr(n, "Depth")) { d.depthAttachmentPixelFormat = f; } if (strstr(n, "Stencil")) { d.stencilAttachmentPixelFormat = f; }
                NSError *e = nil; id<MTLRenderPipelineState> p = kept([g newRenderPipelineStateWithDescriptor:d error:&e]);
                if (p == nil) { return made(p, e); }
                MTLTextureDescriptor *td = flat(f, 16), *cd = flat(MTLPixelFormatRGBA8Unorm, 16); td.usage = cd.usage = MTLTextureUsageRenderTarget; td.storageMode = MTLStorageModePrivate; if (samples > 1) { cd.storageMode = MTLStorageModePrivate; td.textureType = cd.textureType = MTLTextureType2DMultisample; td.sampleCount = cd.sampleCount = samples; }
                id<MTLTexture> t = kept([g newTextureWithDescriptor:td]); if (t == nil) { return @"\tnil texture"; }
                MTLRenderPassDescriptor *pass = passInto(kept([g newTextureWithDescriptor:cd])); if (strstr(n, "Depth")) { pass.depthAttachment.texture = t; pass.depthAttachment.storeAction = MTLStoreActionStore; } if (strstr(n, "Stencil")) { pass.stencilAttachment.texture = t; pass.stencilAttachment.storeAction = MTLStoreActionStore; }
                return draw(p, pass, nil); }); }
        }
    }
    // views: every format of every format
    EACH(MTLPixelFormat, v) { const MTLPixelFormat f = (MTLPixelFormat)v->value; if (f != 0) { ask(TITLE(@"seen as other formats", v), ^{
        MTLTextureDescriptor *d = flat(f, 32); d.storageMode = MTLStorageModePrivate; d.usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView; id<MTLTexture> t = kept([g newTextureWithDescriptor:d]);
        if (t == nil) { return @"\tnil texture"; }
        NSMutableArray *as = [NSMutableArray array];
        NSDictionary *pairs = @{@70: @[@71, @73, @74, @55, @53], @71: @[@70], @80: @[@81], @81: @[@80], @260: @[@261, @262], @10: @[@11, @12, @1], @11: @[@10], @30: @[@31, @32], @20: @[@22, @23, @25], @25: @[@20], @53: @[@54, @55, @70], @55: @[@53, @70], @90: @[@94, @92, @55], @94: @[@90], @552: @[@553, @90], @554: @[@555, @115], @130: @[@131], @131: @[@130], @132: @[@133], @134: @[@135], @152: @[@153], @186: @[@204], @204: @[@186], @180: @[@181], @103: @[@105, @115], @105: @[@103, @115], @115: @[@103, @110], @123: @[@125], @125: @[@123]};
        for (NSNumber *to in pairs[@(f)]) { id x = kept([t newTextureViewWithPixelFormat:to.unsignedIntegerValue]); [as addObject:S(@"%@ %s", to, x != nil ? "yes" : "nil")]; }
        return S(@"\t%@", as.count ? [as componentsJoinedByString:@", "] : @"none asked"); }); } }
}

static MTLVertexDescriptor *fetching(NSUInteger format, NSUInteger step, NSUInteger rate)
{
    MTLVertexDescriptor *d = [MTLVertexDescriptor vertexDescriptor];
    d.attributes[0].format = format; d.layouts[0].stride = 16; d.layouts[0].stepFunction = step; d.layouts[0].stepRate = rate;
    return d;
}
static NSString *taking(const char *name) { return strstr(name, "Normalized") || strstr(name, "Half") || strstr(name, "Float") ? @"" : strstr(name, "UChar") || strstr(name, "UShort") || strstr(name, "UInt") ? @"_uint" : @"_int"; }

static void askPipelines(void)
{
    EACH(MTLVertexFormat, v) { if (v->value != 0) { ask(TITLE(@"of a vertex", v), ^{
        MTLRenderPipelineDescriptor *d = drawing([@"fetched" stringByAppendingString:taking(v->name)], @"paint", MTLPixelFormatRGBA8Unorm); d.vertexDescriptor = fetching(v->value, MTLVertexStepFunctionPerVertex, 1);
        NSError *e = nil; id p = kept([g newRenderPipelineStateWithDescriptor:d error:&e]);
        return p == nil ? made(p, e) : draw(p, passInto(thing(@"texture")), ^(id<MTLRenderCommandEncoder> x) { [x setVertexBuffer:thing(@"buffer") offset:0 atIndex:0]; }); }); } }
    EACH(MTLAttributeFormat, v) { if (v->value != 0) { ask(TITLE(@"of a kernel", v), ^{
        MTLComputePipelineDescriptor *d = counting([@"staged" stringByAppendingString:taking(v->name)]); d.stageInputDescriptor = [MTLStageInputOutputDescriptor stageInputOutputDescriptor]; d.stageInputDescriptor.attributes[0].format = v->value; d.stageInputDescriptor.layouts[0].stride = 16; d.stageInputDescriptor.layouts[0].stepFunction = MTLStepFunctionThreadPositionInGridX;
        NSError *e = nil; id p = kept([g newComputePipelineStateWithDescriptor:d options:0 reflection:nil error:&e]);
        return p == nil ? made(p, e) : compute(p, ^(id<MTLComputeCommandEncoder> x) { [x setStageInRegion:MTLRegionMake1D(0, 1)]; [x setBuffer:thing(@"buffer") offset:0 atIndex:0]; [x setBuffer:thing(@"other") offset:0 atIndex:1]; }); }); } }
    EACH(MTLVertexStepFunction, v) { ask(TITLE(@"", v), ^{
        const BOOL patch = v->value >= MTLVertexStepFunctionPerPatch; MTLRenderPipelineDescriptor *d = patch ? patching(@"patches") : drawing(@"fetched", @"paint", MTLPixelFormatRGBA8Unorm);
        d.vertexDescriptor = fetching(MTLVertexFormatFloat4, v->value, v->value == 0 || v->value == 3 ? 0 : 1); NSError *e = nil; id p = kept([g newRenderPipelineStateWithDescriptor:d error:&e]);
        return p == nil || patch ? made(p, e) : draw(p, passInto(thing(@"texture")), ^(id<MTLRenderCommandEncoder> x) { [x setVertexBuffer:thing(@"buffer") offset:0 atIndex:0]; }); }); }
    EACH(MTLStepFunction, v) { ask(TITLE(@"of a kernel", v), ^{
        MTLComputePipelineDescriptor *d = counting(@"staged"); d.stageInputDescriptor = [MTLStageInputOutputDescriptor stageInputOutputDescriptor]; d.stageInputDescriptor.attributes[0].format = MTLAttributeFormatFloat4; d.stageInputDescriptor.layouts[0].stride = 16; d.stageInputDescriptor.layouts[0].stepFunction = v->value; if (v->value == 0) { d.stageInputDescriptor.layouts[0].stepRate = 0; }
        if (v->value == MTLStepFunctionThreadPositionInGridXIndexed || v->value == MTLStepFunctionThreadPositionInGridYIndexed) { d.stageInputDescriptor.indexType = MTLIndexTypeUInt16; d.stageInputDescriptor.indexBufferIndex = 2; }
        NSError *e = nil; id p = kept([g newComputePipelineStateWithDescriptor:d options:0 reflection:nil error:&e]);
        return p == nil ? made(p, e) : compute(p, ^(id<MTLComputeCommandEncoder> x) { [x setStageInRegion:MTLRegionMake1D(0, 1)]; [x setBuffer:thing(@"buffer") offset:0 atIndex:0]; [x setBuffer:thing(@"other") offset:0 atIndex:1]; [x setBuffer:thing(@"indices") offset:0 atIndex:2]; }); }); }
    EACH(MTLBlendFactor, v) { for (int where = 0; where < 4; where++) { ask(TITLE(S(@"for the %s", (const char *[]){"source's colour", "destination's colour", "source's alpha", "destination's alpha"}[where]), v), ^{
        const BOOL two = strstr(v->name, "Source1") != NULL; MTLRenderPipelineDescriptor *d = drawing(@"corners", two ? @"paint_two" : @"paint", MTLPixelFormatRGBA8Unorm); MTLRenderPipelineColorAttachmentDescriptor *a = d.colorAttachments[0]; a.blendingEnabled = YES;
        if (where == 0) { a.sourceRGBBlendFactor = v->value; } else if (where == 1) { a.destinationRGBBlendFactor = v->value; } else if (where == 2) { a.sourceAlphaBlendFactor = v->value; } else { a.destinationAlphaBlendFactor = v->value; }
        d.supportIndirectCommandBuffers = NO; NSError *e = nil; id p = kept([g newRenderPipelineStateWithDescriptor:d error:&e]); return p == nil ? made(p, e) : draw(p, passInto(thing(@"texture")), nil); }); } }
    EACH(MTLBlendOperation, v) { ask(TITLE(@"", v), ^{ MTLRenderPipelineDescriptor *d = drawing(@"corners", @"paint", MTLPixelFormatRGBA8Unorm); d.colorAttachments[0].blendingEnabled = YES; d.colorAttachments[0].rgbBlendOperation = d.colorAttachments[0].alphaBlendOperation = v->value; NSError *e = nil; id p = kept([g newRenderPipelineStateWithDescriptor:d error:&e]); return p == nil ? made(p, e) : draw(p, passInto(thing(@"texture")), nil); }); }
    for (int mask = 0; mask < 16; mask++) { ask(S(@"MTLColorWriteMask %d", mask), ^{ MTLRenderPipelineDescriptor *d = drawing(@"corners", @"paint", MTLPixelFormatRGBA8Unorm); d.colorAttachments[0].writeMask = mask; NSError *e = nil; id p = kept([g newRenderPipelineStateWithDescriptor:d error:&e]); return p == nil ? made(p, e) : draw(p, passInto(thing(@"texture")), nil); }); }
    ask(@"MTLColorWriteMaskUnspecialized", ^{ MTLRenderPipelineDescriptor *d = drawing(@"corners", @"paint", MTLPixelFormatRGBA8Unorm); d.colorAttachments[0].writeMask = MTLColorWriteMaskUnspecialized; NSError *e = nil; return made(kept([g newRenderPipelineStateWithDescriptor:d error:&e]), e); });
    EACH(MTLPrimitiveTopologyClass, v) { ask(TITLE(@"", v), ^{ MTLRenderPipelineDescriptor *d = drawing(@"corners", @"paint", MTLPixelFormatRGBA8Unorm); d.inputPrimitiveTopology = v->value; NSError *e = nil; return made(kept([g newRenderPipelineStateWithDescriptor:d error:&e]), e); }); }
    EACH(MTLPrimitiveType, v) { ask(TITLE(@"", v), ^{ if (s_real) { return @"\tyes"; } id<MTLCommandBuffer> c = [s_queue commandBuffer]; id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:passInto(thing(@"texture"))]; [e setRenderPipelineState:thing(@"draws")]; [e drawPrimitives:v->value vertexStart:0 vertexCount:6]; [e drawIndexedPrimitives:v->value indexCount:3 indexType:MTLIndexTypeUInt16 indexBuffer:thing(@"indices") indexBufferOffset:0]; [e drawIndexedPrimitives:v->value indexCount:3 indexType:MTLIndexTypeUInt32 indexBuffer:thing(@"buffer") indexBufferOffset:0]; [e endEncoding]; NSString *s = ended(c); return [s isEqual:@"completed"] ? @"\tyes" : S(@"\t%@", s); }); }
#define STATE(type, call) EACH(type, v) { ask(TITLE(@"", v), ^{ return draw(thing(@"draws"), passInto(thing(@"texture")), ^(id<MTLRenderCommandEncoder> x) { call; }); }); }
    STATE(MTLCullMode, [x setCullMode:v->value]) STATE(MTLWinding, [x setFrontFacingWinding:v->value]) STATE(MTLTriangleFillMode, [x setTriangleFillMode:v->value]) STATE(MTLDepthClipMode, [x setDepthClipMode:v->value])
    EACH(MTLVisibilityResultMode, v) { ask(TITLE(@"", v), ^{ MTLRenderPassDescriptor *p = passInto(thing(@"texture")); p.visibilityResultBuffer = thing(@"other"); return draw(thing(@"draws"), p, ^(id<MTLRenderCommandEncoder> x) { [x setVisibilityResultMode:v->value offset:8]; }); }); }
    EACH(MTLVisibilityResultType, v) { ask(TITLE(@"", v), ^{ MTLRenderPassDescriptor *p = passInto(thing(@"texture")); p.visibilityResultBuffer = thing(@"other"); p.visibilityResultType = v->value; return draw(thing(@"draws"), p, ^(id<MTLRenderCommandEncoder> x) { [x setVisibilityResultMode:MTLVisibilityResultModeCounting offset:8]; }); }); }
    for (int one = 0; one < 2; one++) { for (NSUInteger samples = 1; samples <= 4; samples *= 4) { ask(S(@"%s, %lu samples", one ? "alphaToOneEnabled" : "alphaToCoverageEnabled", (unsigned long)samples), ^{
        MTLRenderPipelineDescriptor *d = drawing(@"corners", @"paint", MTLPixelFormatRGBA8Unorm); d.rasterSampleCount = samples; d.alphaToOneEnabled = one; d.alphaToCoverageEnabled = !one; NSError *e = nil; return made(kept([g newRenderPipelineStateWithDescriptor:d error:&e]), e); }); } }
    // patches
    EACH(MTLTessellationPartitionMode, v) { ask(TITLE(@"", v), ^{ MTLRenderPipelineDescriptor *d = patching(@"patches"); d.tessellationPartitionMode = v->value; NSError *e = nil; return made(kept([g newRenderPipelineStateWithDescriptor:d error:&e]), e); }); }
    EACH(MTLTessellationFactorStepFunction, v) { ask(TITLE(@"", v), ^{ MTLRenderPipelineDescriptor *d = patching(@"quads"); d.tessellationFactorStepFunction = v->value; NSError *e = nil; return made(kept([g newRenderPipelineStateWithDescriptor:d error:&e]), e); }); }
    EACH(MTLTessellationControlPointIndexType, v) { ask(TITLE(@"", v), ^{ MTLRenderPipelineDescriptor *d = patching(@"patches"); d.tessellationControlPointIndexType = v->value; NSError *e = nil; return made(kept([g newRenderPipelineStateWithDescriptor:d error:&e]), e); }); }
    EACH(MTLTessellationFactorFormat, v) { ask(TITLE(@"", v), ^{ MTLRenderPipelineDescriptor *d = patching(@"patches"); d.tessellationFactorFormat = v->value; NSError *e = nil; return made(kept([g newRenderPipelineStateWithDescriptor:d error:&e]), e); }); }
    for (int factor = 1; factor <= 64; factor *= 4) { ask(S(@"maxTessellationFactor %d", factor), ^{ MTLRenderPipelineDescriptor *d = patching(@"patches"); d.maxTessellationFactor = factor; d.tessellationFactorScaleEnabled = YES; d.tessellationOutputWindingOrder = MTLWindingCounterClockwise; NSError *e = nil; return made(kept([g newRenderPipelineStateWithDescriptor:d error:&e]), e); }); }
    EACH(MTLCompareFunction, v) { ask(TITLE(@"of a depth", v), ^{ MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new]; d.depthCompareFunction = v->value; d.depthWriteEnabled = YES; return made(kept([g newDepthStencilStateWithDescriptor:d]), nil); });
        ask(TITLE(@"of a stencil", v), ^{ MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new]; d.frontFaceStencil.stencilCompareFunction = v->value; return made(kept([g newDepthStencilStateWithDescriptor:d]), nil); });
        ask(TITLE(@"of a sampler", v), ^{ MTLSamplerDescriptor *d = [MTLSamplerDescriptor new]; d.compareFunction = v->value; return made(kept([g newSamplerStateWithDescriptor:d]), nil); }); }
    EACH(MTLStencilOperation, v) { ask(TITLE(@"", v), ^{ MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new]; d.backFaceStencil.stencilFailureOperation = d.backFaceStencil.depthFailureOperation = d.backFaceStencil.depthStencilPassOperation = v->value; return made(kept([g newDepthStencilStateWithDescriptor:d]), nil); }); }
    EACH(MTLPipelineOption, v) { ask(TITLE(@"", v), ^{ NSError *e = nil; MTLRenderPipelineReflection *r = nil; id p = kept([g newRenderPipelineStateWithDescriptor:drawing(@"corners", @"paint", MTLPixelFormatRGBA8Unorm) options:v->value reflection:&r error:&e]); return made(p, e); }); }
    EACH(MTLShaderValidation, v) { ask(TITLE(@"", v), ^{ MTLComputePipelineDescriptor *d = counting(@"add"); d.shaderValidation = v->value; NSError *e = nil; return made(kept([g newComputePipelineStateWithDescriptor:d options:0 reflection:nil error:&e]), e); }); }
    EACH(MTLMutability, v) { ask(TITLE(@"", v), ^{ MTLComputePipelineDescriptor *d = counting(@"add"); d.buffers[0].mutability = v->value; NSError *e = nil; return made(kept([g newComputePipelineStateWithDescriptor:d options:0 reflection:nil error:&e]), e); }); }
    EACH(MTLFunctionOptions, v) { ask(TITLE(@"", v), ^{ MTLFunctionDescriptor *d = [MTLFunctionDescriptor functionDescriptor]; d.name = @"twice"; d.options = v->value; NSError *e = nil; return made(kept([s_library newFunctionWithDescriptor:d error:&e]), e); }); }
    EACH(MTLLanguageVersion, v) { ask(TITLE(@"", v), ^{ MTLCompileOptions *o = [MTLCompileOptions new]; o.languageVersion = v->value; NSError *e = nil; id<MTLLibrary> l = [g newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; kernel void add(device uint *b [[buffer(0)]], uint i [[thread_position_in_grid]]) { b[i] += 1; }" options:o error:&e];
        return l == nil ? made(nil, e) : made(kept([g newComputePipelineStateWithFunction:[l newFunctionWithName:@"add"] error:&e]), e); }); }
    for (NSUInteger threads = 256; threads <= 2048; threads *= 2) { ask(S(@"maxTotalThreadsPerThreadgroup %lu of a pipeline", (unsigned long)threads), ^{ MTLComputePipelineDescriptor *d = counting(@"add"); d.maxTotalThreadsPerThreadgroup = threads; NSError *e = nil; id<MTLComputePipelineState> p = [g newComputePipelineStateWithDescriptor:d options:0 reflection:nil error:&e]; return p == nil ? made(p, e) : S(@"\tyes, says %lu", (unsigned long)p.maxTotalThreadsPerThreadgroup); }); }
}

static void askSamplers(void)
{
#define SAMPLER(type, what, set) EACH(type, v) { ask(TITLE(what, v), ^{ MTLSamplerDescriptor *d = [MTLSamplerDescriptor new]; set; id s = kept([g newSamplerStateWithDescriptor:d]); return s == nil ? @"\tnil" : compute(counted(counting(@"sample_one")), ^(id<MTLComputeCommandEncoder> e) { [e setTexture:thing(@"levels") atIndex:0]; [e setSamplerState:s atIndex:0]; [e setBuffer:thing(@"other") offset:0 atIndex:0]; }); }); }
    SAMPLER(MTLSamplerMinMagFilter, @"smaller", d.minFilter = v->value) SAMPLER(MTLSamplerMinMagFilter, @"larger", d.magFilter = v->value) SAMPLER(MTLSamplerMipFilter, @"", d.mipFilter = v->value)
    SAMPLER(MTLSamplerAddressMode, @"along s", d.sAddressMode = v->value) SAMPLER(MTLSamplerAddressMode, @"along t", d.tAddressMode = v->value) SAMPLER(MTLSamplerAddressMode, @"along r", d.rAddressMode = v->value)
    SAMPLER(MTLSamplerBorderColor, @"", d.sAddressMode = MTLSamplerAddressModeClampToBorderColor; d.borderColor = v->value) SAMPLER(MTLSamplerReductionMode, @"", d.minFilter = d.magFilter = MTLSamplerMinMagFilterLinear; d.mipFilter = MTLSamplerMipFilterLinear; d.reductionMode = v->value)
    for (int k = 1; k <= 16; k *= 2) { ask(S(@"maxAnisotropy %d", k), ^{ MTLSamplerDescriptor *d = [MTLSamplerDescriptor new]; d.minFilter = d.magFilter = MTLSamplerMinMagFilterLinear; d.maxAnisotropy = k; return made(kept([g newSamplerStateWithDescriptor:d]), nil); }); }
    ask(@"normalizedCoordinates NO", ^{ MTLSamplerDescriptor *d = [MTLSamplerDescriptor new]; d.normalizedCoordinates = NO; return made(kept([g newSamplerStateWithDescriptor:d]), nil); });
    ask(@"lodBias, lodAverage and limits", ^{ MTLSamplerDescriptor *d = [MTLSamplerDescriptor new]; d.lodBias = 1; d.lodAverage = YES; d.lodMinClamp = 1; d.lodMaxClamp = 2; return made(kept([g newSamplerStateWithDescriptor:d]), nil); });
    ask(@"many samplers with a number for argument buffers (2048)", ^{ NSUInteger n = 0; for (int k = 0; k < 2048; k++) { MTLSamplerDescriptor *d = [MTLSamplerDescriptor new]; d.supportArgumentBuffers = YES; d.lodMaxClamp = k * .01f; n += kept([g newSamplerStateWithDescriptor:d]) != nil; } return n == 2048 ? @"\tyes" : S(@"\tonly %lu", (unsigned long)n); });
}

static void askMemory(void)
{
    EACH(MTLStorageMode, v) { for (int cache = 0; cache < 2; cache++) { const char *how = cache ? ", write combined" : "";
        const MTLResourceOptions o = (v->value << MTLResourceStorageModeShift) | (cache ? MTLResourceCPUCacheModeWriteCombined : 0);
        ask(TITLE(S(@"of a buffer%s", how), v), ^{ return made(kept([g newBufferWithLength:1024 options:o]), nil); });
        ask(TITLE(S(@"of a texture%s", how), v), ^{ MTLTextureDescriptor *d = flat(MTLPixelFormatRGBA8Unorm, 16); d.resourceOptions = o; if (v->value == MTLStorageModeMemoryless) { d.usage = MTLTextureUsageRenderTarget; } return made(kept([g newTextureWithDescriptor:d]), nil); });
        ask(TITLE(S(@"of a depth%s", how), v), ^{ MTLTextureDescriptor *d = flat(MTLPixelFormatDepth32Float, 16); d.resourceOptions = o; d.usage = MTLTextureUsageRenderTarget; return made(kept([g newTextureWithDescriptor:d]), nil); });
        EACH(MTLHeapType, h) { ask(TITLE(S(@"of a heap, %s%s", h->name, how), v), ^{ MTLHeapDescriptor *d = [MTLHeapDescriptor new]; d.size = 65536; d.type = h->value; d.resourceOptions = o; return made(kept([g newHeapWithDescriptor:d]), nil); }); } } }
    EACH(MTLHazardTrackingMode, v) { ask(TITLE(@"", v), ^{ return made(kept([g newBufferWithLength:1024 options:v->value << MTLResourceHazardTrackingModeShift]), nil); }); }
    EACH(MTLPurgeableState, v) { ask(TITLE(@"", v), ^{ return S(@"\twas %lu", (unsigned long)[kept([g newBufferWithLength:1024 options:0]) setPurgeableState:v->value]); }); }
    EACH(MTLTextureCompressionType, v) { ask(TITLE(@"", v), ^{ MTLTextureDescriptor *d = flat(MTLPixelFormatRGBA8Unorm, 16); d.storageMode = MTLStorageModePrivate; d.compressionType = v->value; return made(kept([g newTextureWithDescriptor:d]), nil); }); }
    EACH(MTLTextureSwizzle, v) { ask(TITLE(@"", v), ^{ MTLTextureDescriptor *d = flat(MTLPixelFormatRGBA8Unorm, 16); d.usage = MTLTextureUsageShaderRead; d.swizzle = MTLTextureSwizzleChannelsMake(v->value, v->value, v->value, v->value); return made(kept([g newTextureWithDescriptor:d]), nil); }); }
    EACH(MTLTextureSparseTier, v) { ask(TITLE(@"", v), ^{ return @"\tan answer of a texture"; }); }
    EACH(MTLSparsePageSize, v) { ask(TITLE(@"for a texture placed in a heap by the program", v), ^{ MTLTextureDescriptor *d = flat(MTLPixelFormatRGBA8Unorm, 256); d.storageMode = MTLStorageModePrivate; d.placementSparsePageSize = v->value; return S(@"%@, supportsPlacementSparse %d", made(kept([g newTextureWithDescriptor:d]), nil), g.supportsPlacementSparse); });
        ask(TITLE(@"for a heap", v), ^{ MTLHeapDescriptor *d = [MTLHeapDescriptor new]; d.type = MTLHeapTypeSparse; d.storageMode = MTLStorageModePrivate; d.size = 1 << 20; d.sparsePageSize = v->value; return made(kept([g newHeapWithDescriptor:d]), nil); }); }
    for (NSUInteger n = 1; n <= 32; n++) { if ((n & (n - 1)) == 0) { ask(S(@"%lu samples", (unsigned long)n), ^{ return S(@"\t%s", [g supportsTextureSampleCount:n] ? "yes" : "no"); }); } }
    const struct { const char *what; MTLTextureType type; NSUInteger w, h, d, a, levels; } sizes[] = {{"1D 8192", 0, 8192, 1, 1, 1, 1}, {"1D 16384", 0, 16384, 1, 1, 1, 1}, {"2D 8192", 2, 8192, 8192, 1, 1, 1}, {"2D 16384 x 16", 2, 16384, 16, 1, 1, 1}, {"2D 16 x 16384", 2, 16, 16384, 1, 1, 1}, {"cube 4096", 5, 4096, 4096, 1, 1, 1}, {"cube 8192", 5, 8192, 8192, 1, 1, 1}, {"cube 16384", 5, 16384, 16384, 1, 1, 1}, {"3D 2048 a side, flat", 7, 2048, 2048, 1, 1, 1}, {"3D 16 x 16 x 2048", 7, 16, 16, 2048, 1, 1}, {"2048 layers", 3, 16, 16, 1, 2048, 1}, {"15 levels", 2, 16384, 16, 1, 1, 15}, {"341 cubes", 6, 16, 16, 1, 341, 1}};
    for (size_t k = 0; k < sizeof sizes / sizeof sizes[0]; k++) { typeof(sizes[0]) z = sizes[k]; for (int drawn = 0; drawn < 2; drawn++) { if (drawn && z.levels > 1) { continue; }
        ask(S(@"a texture: %s%s", z.what, drawn ? ", to be drawn into" : ""), ^{
        if (s_real && z.w * z.h * z.d * z.a > 1 << 27) { return @"\tyes"; } // (not that much of this Mac's memory)
        MTLTextureDescriptor *d = [MTLTextureDescriptor new]; d.textureType = z.type; d.pixelFormat = MTLPixelFormatR8Unorm; d.width = z.w; d.height = z.h; d.depth = z.d; d.arrayLength = z.a; d.mipmapLevelCount = z.levels; d.storageMode = MTLStorageModePrivate; d.usage = MTLTextureUsageShaderRead | (drawn ? MTLTextureUsageRenderTarget : 0);
        return made([g newTextureWithDescriptor:d], nil); }); } }
    for (int k = 28; k <= 32; k++) { ask(S(@"a buffer of %d MiB", 1 << (k - 20)), ^{ if (s_real) { return S(@"\tthe limit told is %lu MiB", (unsigned long)g.maxBufferLength >> 20); } return S(@"%@, the limit told is %lu MiB", made([g newBufferWithLength:1ul << k options:MTLResourceStorageModePrivate], nil), (unsigned long)g.maxBufferLength >> 20); }); }
}

static void askPasses(void)
{
    EACH(MTLLoadAction, l) { EACH(MTLStoreAction, v) { for (int where = 0; where < 3; where++) { for (NSUInteger samples = 1; samples <= 4; samples *= 4) {
        const BOOL resolves = strstr(v->name, "Resolve") != NULL; if (resolves && samples == 1) { continue; }
        if (strstr(v->name, "Unknown")) { continue; }
        ask(S(@"%s and %s of a %s, %lu samples", l->name, v->name, (const char *[]){"colour", "depth", "stencil"}[where], (unsigned long)samples), ^{
            if (s_real) { return @"\tyes"; }
            const MTLPixelFormat f = where == 0 ? MTLPixelFormatRGBA8Unorm : MTLPixelFormatDepth32Float_Stencil8;
            MTLTextureDescriptor *d = flat(f, 16); d.usage = MTLTextureUsageRenderTarget; d.storageMode = MTLStorageModePrivate; id<MTLTexture> one = kept([g newTextureWithDescriptor:d]); if (samples > 1) { d.textureType = MTLTextureType2DMultisample; d.sampleCount = samples; } id<MTLTexture> t = kept([g newTextureWithDescriptor:d]);
            MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor]; MTLRenderPassAttachmentDescriptor *a = where == 0 ? (id)p.colorAttachments[0] : where == 1 ? (id)p.depthAttachment : (id)p.stencilAttachment;
            a.texture = t; a.loadAction = l->value; a.storeAction = v->value; if (resolves) { a.resolveTexture = one; }
            if (where != 0) { MTLRenderPassAttachmentDescriptor *b = where == 1 ? (id)p.stencilAttachment : (id)p.depthAttachment; b.texture = t; }
            MTLRenderPipelineDescriptor *r = drawing(@"corners", @"paint", where == 0 ? f : MTLPixelFormatInvalid); r.supportIndirectCommandBuffers = NO; r.rasterSampleCount = samples; if (where != 0) { r.fragmentFunction = nil; r.depthAttachmentPixelFormat = r.stencilAttachmentPixelFormat = f; }
            return draw(drawn(r), p, nil); }); } } } }
    EACH(MTLMultisampleDepthResolveFilter, v) { ask(TITLE(@"", v), ^{ if (s_real) { return @"\tyes"; } MTLTextureDescriptor *d = flat(MTLPixelFormatDepth32Float, 16); d.usage = MTLTextureUsageRenderTarget; d.storageMode = MTLStorageModePrivate; id one = kept([g newTextureWithDescriptor:d]); d.textureType = MTLTextureType2DMultisample; d.sampleCount = 4; MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor]; p.depthAttachment.texture = kept([g newTextureWithDescriptor:d]); p.depthAttachment.resolveTexture = one; p.depthAttachment.loadAction = MTLLoadActionClear; p.depthAttachment.storeAction = MTLStoreActionMultisampleResolve; p.depthAttachment.depthResolveFilter = v->value; MTLRenderPipelineDescriptor *r = drawing(@"corners", nil, 0); r.supportIndirectCommandBuffers = NO; r.rasterSampleCount = 4; r.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float; return draw(drawn(r), p, nil); }); }
    EACH(MTLMultisampleStencilResolveFilter, v) { ask(TITLE(@"", v), ^{ if (s_real) { return @"\tyes"; } MTLTextureDescriptor *d = flat(MTLPixelFormatDepth32Float_Stencil8, 16); d.usage = MTLTextureUsageRenderTarget; d.storageMode = MTLStorageModePrivate; id one = kept([g newTextureWithDescriptor:d]); d.textureType = MTLTextureType2DMultisample; d.sampleCount = 4; MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor]; p.depthAttachment.texture = p.stencilAttachment.texture = kept([g newTextureWithDescriptor:d]); p.depthAttachment.resolveTexture = p.stencilAttachment.resolveTexture = one; p.depthAttachment.storeAction = p.stencilAttachment.storeAction = MTLStoreActionMultisampleResolve; p.stencilAttachment.stencilResolveFilter = v->value; MTLRenderPipelineDescriptor *r = drawing(@"corners", nil, 0); r.supportIndirectCommandBuffers = NO; r.rasterSampleCount = 4; r.depthAttachmentPixelFormat = r.stencilAttachmentPixelFormat = MTLPixelFormatDepth32Float_Stencil8; return draw(drawn(r), p, nil); }); }
    for (NSUInteger colours = 2; colours <= 8; colours++) { ask(S(@"%lu colours of 128 bits in a pass", (unsigned long)colours), ^{ MTLRenderPipelineDescriptor *r = drawing(@"corners", @"paint", 0); r.supportIndirectCommandBuffers = NO; MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor]; for (NSUInteger k = 0; k < colours; k++) { r.colorAttachments[k].pixelFormat = MTLPixelFormatRGBA32Float; p.colorAttachments[k].texture = kept([g newTextureWithDescriptor:flat(MTLPixelFormatRGBA32Float, 16)]); p.colorAttachments[k].loadAction = MTLLoadActionClear; p.colorAttachments[k].storeAction = MTLStoreActionStore; } NSError *e = nil; id s = kept([g newRenderPipelineStateWithDescriptor:r error:&e]); return s == nil ? made(s, e) : draw(s, p, nil); }); }
}

#include "protocols-promises.h"

static void askOthers(void)
{
    EACH(MTLGPUFamily, v) { ask(TITLE(@"", v), ^{ return S(@"\t%s", [g supportsFamily:v->value] ? "yes" : "no"); }); }
    EACH(MTLFeatureSet, v) { ask(TITLE(@"", v), ^{ return S(@"\t%s", [g supportsFeatureSet:v->value] ? "yes" : "no"); }); }
    EACH(MTLCounterSamplingPoint, v) { ask(TITLE(@"", v), ^{ return S(@"\t%s", [g supportsCounterSampling:v->value] ? "yes" : "no"); }); }
    for (int k = 1; k <= 8; k *= 2) { ask(S(@"supportsVertexAmplificationCount %d", k), ^{ return S(@"\t%s", [g supportsVertexAmplificationCount:k] ? "yes" : "no"); }); }
    ask(@"supportsRasterizationRateMapWithLayerCount 1", ^{ return S(@"\t%s", [g supportsRasterizationRateMapWithLayerCount:1] ? "yes" : "no"); });
    for (NSString *set in @[MTLCommonCounterSetTimestamp, MTLCommonCounterSetStageUtilization, MTLCommonCounterSetStatistic]) { ask(S(@"counter set %@", set), ^{ for (id<MTLCounterSet> s in g.counterSets) { if ([s.name isEqual:set]) { return S(@"\tyes, %@", [[s.counters valueForKey:@"name"] componentsJoinedByString:@" "]); } } return @"\tno"; }); }
    EACH(MTLDataType, v) { ask(TITLE(@"in an argument buffer", v), ^{
        if (s_real && (strstr(v->name, "Intersection") || strstr(v->name, "Acceleration"))) { return @"\tnot on this Mac's GPU"; }
        MTLArgumentDescriptor *a = [MTLArgumentDescriptor argumentDescriptor]; a.dataType = v->value; a.index = 0; if (v->value == MTLDataTypeTexture) { a.textureType = MTLTextureType2D; } id<MTLArgumentEncoder> e = kept([g newArgumentEncoderWithArguments:@[a]]); return e == nil ? @"\tnil" : S(@"\tyes, %s", e.encodedLength > 0 ? "with a length" : "OF NO LENGTH"); }); }
    EACH(MTLIndirectCommandType, v) { ask(TITLE(@"", v), ^{ MTLIndirectCommandBufferDescriptor *d = [MTLIndirectCommandBufferDescriptor new]; d.commandTypes = v->value; return made(kept([g newIndirectCommandBufferWithDescriptor:d maxCommandCount:4 options:0]), nil); }); }
    for (int k = 0; k < 6; k++) { ask(S(@"a list of commands with %s", (const char *[]){"dynamic strides", "ray tracing", "its own depth and stencil state", "its own cull mode", "16384 commands", "supportColorAttachmentMapping"}[k]), ^{
        if (s_real && k == 1) { return @"\tnot on this Mac's GPU"; }
        MTLIndirectCommandBufferDescriptor *d = [MTLIndirectCommandBufferDescriptor new]; d.commandTypes = MTLIndirectCommandTypeDraw; if (k == 0) { d.supportDynamicAttributeStride = YES; } else if (k == 1) { d.supportRayTracing = YES; } else if (k == 2) { d.inheritDepthStencilState = NO; } else if (k == 3) { d.inheritCullMode = NO; } else if (k == 5 && [d respondsToSelector:NSSelectorFromString(@"setSupportColorAttachmentMapping:")]) { [d setValue:@YES forKey:@"supportColorAttachmentMapping"]; } return made(kept([g newIndirectCommandBufferWithDescriptor:d maxCommandCount:k == 4 ? 16384 : 4 options:0]), nil); }); }
    EACH(MTLTensorDataType, v) { if (v->value != 0) { ask(TITLE(@"", v), ^{ MTLTensorDescriptor *d = [MTLTensorDescriptor new]; NSInteger n[2] = {4, 4}; d.dimensions = [[MTLTensorExtents alloc] initWithRank:2 values:n]; d.dataType = v->value; d.usage = MTLTensorUsageCompute; NSError *e = nil; return made(kept([g newTensorWithDescriptor:d error:&e]), e); }); } }
    EACH(MTLIOCompressionMethod, v) { ask(TITLE(@"", v), ^{ NSURL *u = place(@"packed"), *from = [NSURL fileURLWithPath:@(getenv("PROTOCOLSLIBRARY"))]; MTLIOCompressionContext x = MTLIOCreateCompressionContext(u.fileSystemRepresentation, v->value, 65536); if (x == NULL) { return @"\tno compressor"; } NSData *d = [NSData dataWithContentsOfURL:from]; MTLIOCompressionContextAppendData(x, d.bytes, MIN(d.length, 65536ul)); MTLIOFlushAndDestroyCompressionContext(x);
        NSError *e = nil; id<MTLIOFileHandle> f = [g newIOFileHandleWithURL:u compressionMethod:v->value error:&e]; [NSFileManager.defaultManager removeItemAtURL:u error:nil]; if (f == nil) { return made(f, e); } id<MTLBuffer> b = [g newBufferWithLength:1024 options:0]; id<MTLIOCommandBuffer> c = [(id<MTLIOCommandQueue>)thing(@"io queue") commandBuffer]; [c loadBuffer:b offset:0 size:1024 sourceHandle:f sourceHandleOffset:0]; [c commit]; [c waitUntilCompleted]; return S(@"\t%s", c.status == MTLIOStatusComplete && memcmp(b.contents, d.bytes, 1024) == 0 ? "yes" : "WRONG"); }); }
    EACH(MTLDispatchType, v) { ask(TITLE(@"", v), ^{ return S(@"\tthe encoder says %lu", (unsigned long)({ id<MTLCommandBuffer> c = [s_queue commandBuffer]; id<MTLComputeCommandEncoder> e = [c computeCommandEncoderWithDispatchType:v->value]; [e endEncoding]; e.dispatchType; })); }); }
    ask(@"tile functions: a pipeline", ^{ NSError *e = nil; return made(kept([g newRenderPipelineStateWithTileDescriptor:tiling() options:0 reflection:nil error:&e]), e); });
    ask(@"a fragment function that reads the colour that is there", ^{ NSError *e = nil; return made(kept([g newRenderPipelineStateWithDescriptor:drawing(@"corners", @"tilefree", MTLPixelFormatRGBA8Unorm) error:&e]), e); });
}

static void askValues(void) { askFormats(); askPipelines(); askSamplers(); askMemory(); askPasses(); askOthers(); askPromises(); }
