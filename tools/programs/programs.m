// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  programs.m
//
//  What the libraries do that programs draw with, on the plug-in's device (pretend.m), each in as small a program as shows it. See
//  tools/programs.sh, which runs them and reads the log.
//
//  programs webgl <libGLESv2 or libANGLE-shared>   a frame of everything that WebGL 2 has, through ANGLE: Safari's, or a Chromium's
//  programs webgpu                                 the adapter that Safari's WebGPU has
//  programs sdl <libSDL3>                          SDL's 2D renderer, and whether SDL_GPU takes the device
//  programs mps <pixel format>                     Metal Performance Shaders' blur into a picture of that format
//
//  "through" is the last line of what went through, "wrong ..." says what did not.
//

#import <Metal/Metal.h>
#import <MetalPerformanceShaders/MetalPerformanceShaders.h>
#import <OpenGL/gl3.h>
#import <OpenGL/gl3ext.h>
#import <dlfcn.h>

extern id<MTLDevice> pretendDevice(void);
static int gWrong;

static void wrong(NSString *what)
{
    printf("wrong %s\n", what.UTF8String);
    gWrong++;
}

#pragma mark ANGLE

static void *gANGLE;

/// A function of ANGLE's: Safari's library has a prefix before the names, which the system's own OpenGL has too
static void *entry(const char *name)
{
    const BOOL ofEGL = strncmp(name, "egl", 3) == 0;
    void *found = dlsym(gANGLE, [NSString stringWithFormat:@"%s_%s", ofEGL ? "EGL" : "GL", name + (ofEGL ? 3 : 2)].UTF8String) ?: dlsym(gANGLE, name);
    if (found == NULL) {
        printf("wrong the library has no %s\n", name);
        exit(1);
    }
    return found;
}

#define GL(name) ((__typeof__(&name))entry(#name))

// what the system's headers for OpenGL 4.1 do not declare
extern void glTexStorage2D(GLenum target, GLsizei levels, GLenum format, GLsizei width, GLsizei height);
extern void glTexStorage3D(GLenum target, GLsizei levels, GLenum format, GLsizei width, GLsizei height, GLsizei depth);
extern void *eglGetPlatformDisplayEXT(unsigned platform, void *native, const int *attributes);
extern unsigned eglInitialize(void *display, int *major, int *minor);
extern unsigned eglChooseConfig(void *display, const int *attributes, void **configs, int most, int *count);
extern void *eglCreateContext(void *display, void *config, void *shared, const int *attributes);
extern void *eglCreatePbufferSurface(void *display, void *config, const int *attributes);
extern unsigned eglMakeCurrent(void *display, void *draw, void *read, void *context);

static GLuint shader(GLenum kind, const char *body)
{
    char *source = NULL;
    asprintf(&source, "#version 300 es\nprecision highp float; precision highp int; precision highp sampler3D; precision highp sampler2DArray; "
             "precision highp sampler2DShadow; precision highp isampler2D; precision highp usampler2D; precision highp sampler2DArrayShadow; "
             "precision highp samplerCubeShadow;\n%s", body);
    const GLuint made = GL(glCreateShader)(kind);
    const char *const text = source;
    GL(glShaderSource)(made, 1, &text, NULL);
    GL(glCompileShader)(made);
    GLint good = 0;
    GL(glGetShaderiv)(made, GL_COMPILE_STATUS, &good);
    if (!good) {
        char log[800] = "";
        GL(glGetShaderInfoLog)(made, sizeof(log), NULL, log);
        wrong([NSString stringWithFormat:@"a shader: %s", log]);
    }
    free(source);
    return made;
}

/// Makes a program and draws with it from here on. `kept`: the output that the GPU writes back (transform feedback)
static GLuint use(const char *vertex, const char *fragment, const char *kept)
{
    const GLuint program = GL(glCreateProgram)();
    GL(glAttachShader)(program, shader(GL_VERTEX_SHADER, vertex));
    GL(glAttachShader)(program, shader(GL_FRAGMENT_SHADER, fragment));
    if (kept != NULL) {
        GL(glTransformFeedbackVaryings)(program, 1, &kept, GL_INTERLEAVED_ATTRIBS);
    }
    GL(glLinkProgram)(program);
    GLint good = 0;
    GL(glGetProgramiv)(program, GL_LINK_STATUS, &good);
    if (!good) {
        char log[800] = "";
        GL(glGetProgramInfoLog)(program, sizeof(log), NULL, log);
        wrong([NSString stringWithFormat:@"a program: %s", log]);
    }
    GL(glUseProgram)(program);
    return program;
}

static GLuint texture(GLenum kind)
{
    GLuint name = 0;
    GL(glGenTextures)(1, &name);
    GL(glBindTexture)(kind, name);
    return name;
}

/// A framebuffer of a colour and a depth with stencil, cleared: what is drawn goes there from here on
static GLuint target(GLenum format, GLsizei samples)
{
    GLuint framebuffer = 0, buffers[2] = {0};
    GL(glGenFramebuffers)(1, &framebuffer);
    GL(glBindFramebuffer)(GL_FRAMEBUFFER, framebuffer);
    GL(glGenRenderbuffers)(2, buffers);
    if (samples != 0) {
        GL(glBindRenderbuffer)(GL_RENDERBUFFER, buffers[0]);
        GL(glRenderbufferStorageMultisample)(GL_RENDERBUFFER, samples, format, 64, 64);
        GL(glFramebufferRenderbuffer)(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, buffers[0]);
    } else {
        const GLuint colour = texture(GL_TEXTURE_2D);
        GL(glTexStorage2D)(GL_TEXTURE_2D, 1, format, 64, 64);
        GL(glFramebufferTexture2D)(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, colour, 0);
    }
    GL(glBindRenderbuffer)(GL_RENDERBUFFER, buffers[1]);
    GL(glRenderbufferStorageMultisample)(GL_RENDERBUFFER, samples, GL_DEPTH24_STENCIL8, 64, 64);
    GL(glFramebufferRenderbuffer)(GL_FRAMEBUFFER, GL_DEPTH_STENCIL_ATTACHMENT, GL_RENDERBUFFER, buffers[1]);
    if (GL(glCheckFramebufferStatus)(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) {
        wrong(@"a framebuffer is not complete");
    }
    GL(glViewport)(0, 0, 64, 64);
    GL(glClear)(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT);
    return framebuffer;
}

static void draw(void)
{
    GL(glDrawArrays)(GL_TRIANGLES, 0, 3);
}

static const char *const kPlaces = "layout(location=0) in vec4 a; out vec2 t; void main() { gl_Position = a; gl_PointSize = 3.0; t = a.xy * .5 + .5; }";
static const char *const kPlain = "in vec2 t; out vec4 o; void main() { o = vec4(t, 1, 1); }";
static uint8_t gBytes[64 * 64 * 16];

static void modes(void)
{
    target(GL_RGBA8, 0);
    use(kPlaces, kPlain, NULL);
    static const uint8_t indices[] = {0, 1, 2, 255, 3, 1};
    for (GLenum mode = GL_POINTS; mode <= GL_TRIANGLE_FAN; mode++) {
        GL(glDrawArrays)(mode, 0, 4);
    }
    const GLenum restart = 0x8D69; // GL_PRIMITIVE_RESTART_FIXED_INDEX, which WebGL 2 always has on
    GL(glEnable)(restart);
    for (GLenum mode = GL_POINTS; mode <= GL_TRIANGLE_FAN; mode++) {
        GL(glDrawElements)(mode, 6, GL_UNSIGNED_BYTE, indices);
    }
    GL(glDisable)(restart);
}

/// What a canvas with antialiasing does: a WebGL page has it if it says nothing
static void samples(void)
{
    const GLuint four = target(GL_RGBA8, 4);
    use(kPlaces, kPlain, NULL);
    draw();
    GL(glEnable)(GL_SAMPLE_ALPHA_TO_COVERAGE);
    draw();
    GL(glDisable)(GL_SAMPLE_ALPHA_TO_COVERAGE);
    GL(glEnable)(GL_SAMPLE_COVERAGE);
    GL(glSampleCoverage)(.5f, GL_FALSE);
    draw();
    GL(glDisable)(GL_SAMPLE_COVERAGE);
    target(GL_RGBA8, 0);
    GL(glBindFramebuffer)(GL_READ_FRAMEBUFFER, four);
    GL(glBlitFramebuffer)(0, 0, 64, 64, 0, 0, 64, 64, GL_COLOR_BUFFER_BIT, GL_NEAREST);
}

static void depthOfSamples(void)
{
    const GLuint four = target(GL_RGBA8, 4);
    target(GL_RGBA8, 0);
    GL(glBindFramebuffer)(GL_READ_FRAMEBUFFER, four);
    GL(glBlitFramebuffer)(0, 0, 64, 64, 0, 0, 64, 64, GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT, GL_NEAREST);
}

static void blits(void)
{
    const GLuint from = target(GL_RGBA8, 0);
    use(kPlaces, kPlain, NULL);
    draw();
    target(GL_RGBA16F, 0);
    GL(glBindFramebuffer)(GL_READ_FRAMEBUFFER, from);
    GL(glBlitFramebuffer)(0, 0, 64, 64, 32, 0, 0, 32, GL_COLOR_BUFFER_BIT, GL_LINEAR);
}

static void depthAndStencil(void)
{
    target(GL_RGBA8, 0);
    use(kPlaces, "in vec2 t; out vec4 o; void main() { if (t.x < .1) discard; o = vec4(t, gl_PointCoord.x, 1); gl_FragDepth = t.y; }", NULL);
    static const GLenum on[] = {GL_DEPTH_TEST, GL_STENCIL_TEST, GL_POLYGON_OFFSET_FILL};
    for (int i = 0; i < 3; i++) {
        GL(glEnable)(on[i]);
    }
    GL(glStencilFuncSeparate)(GL_BACK, GL_LESS, 3, 0xff);
    GL(glStencilOp)(GL_INCR_WRAP, GL_INVERT, GL_REPLACE);
    GL(glPolygonOffset)(1, 1);
    draw();
    for (int i = 0; i < 3; i++) {
        GL(glDisable)(on[i]);
    }
}

static void clears(void)
{
    target(GL_RGBA8, 0);
    GL(glEnable)(GL_SCISSOR_TEST);
    GL(glScissor)(3, 3, 20, 20);
    GL(glColorMask)(1, 0, 1, 1);
    GL(glClear)(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT);
    GL(glColorMask)(1, 1, 1, 1);
    GL(glDisable)(GL_SCISSOR_TEST);
}

static void fourTargets(void)
{
    target(GL_RGBA8, 0);
    static const GLenum formats[] = {GL_RGBA16F, GL_R32F, GL_RGBA8UI};
    static const GLenum all[] = {GL_COLOR_ATTACHMENT0, GL_COLOR_ATTACHMENT1, GL_COLOR_ATTACHMENT2, GL_COLOR_ATTACHMENT3};
    for (GLenum i = 0; i < 3; i++) {
        const GLuint colour = texture(GL_TEXTURE_2D);
        GL(glTexStorage2D)(GL_TEXTURE_2D, 1, formats[i], 64, 64);
        GL(glFramebufferTexture2D)(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT1 + i, GL_TEXTURE_2D, colour, 0);
    }
    GL(glDrawBuffers)(4, all);
    use(kPlaces, "in vec2 t; layout(location=0) out vec4 o; layout(location=1) out vec4 p; layout(location=2) out float r; layout(location=3) out uvec4 u; "
        "void main() { o = vec4(t, 1, 1); p = o * 2.; r = t.x; u = uvec4(t * 9., 1, 2); }", NULL);
    draw();
    GL(glClearBufferuiv)(GL_COLOR, 3, (const GLuint[]){1, 2, 3, 4});
}

/// What vertex shaders write into a buffer, with and without a picture
static void feedback(void)
{
    target(GL_RGBA8, 0);
    use("layout(location=0) in vec4 a; out vec4 w; void main() { w = a * 2. + float(gl_VertexID); gl_Position = a; }", "in vec4 w; out vec4 o; void main() { o = w; }", "w");
    GLuint to = 0, object = 0, query = 0;
    GL(glGenBuffers)(1, &to);
    GL(glBindBuffer)(GL_TRANSFORM_FEEDBACK_BUFFER, to);
    GL(glBufferData)(GL_TRANSFORM_FEEDBACK_BUFFER, 4096, NULL, GL_DYNAMIC_COPY);
    GL(glGenTransformFeedbacks)(1, &object);
    GL(glBindTransformFeedback)(GL_TRANSFORM_FEEDBACK, object);
    GL(glBindBufferBase)(GL_TRANSFORM_FEEDBACK_BUFFER, 0, to);
    GL(glGenQueries)(1, &query);
    GL(glBeginQuery)(GL_TRANSFORM_FEEDBACK_PRIMITIVES_WRITTEN, query);
    for (int picture = 1; picture >= 0; picture--) {
        picture ? GL(glDisable)(GL_RASTERIZER_DISCARD) : GL(glEnable)(GL_RASTERIZER_DISCARD);
        GL(glBeginTransformFeedback)(GL_TRIANGLES);
        draw();
        GL(glEndTransformFeedback)();
    }
    GL(glEndQuery)(GL_TRANSFORM_FEEDBACK_PRIMITIVES_WRITTEN);
    GL(glDisable)(GL_RASTERIZER_DISCARD);
    if (GL(glMapBufferRange)(GL_TRANSFORM_FEEDBACK_BUFFER, 0, 64, GL_MAP_READ_BIT) == NULL) {
        wrong(@"a buffer is not mapped");
    }
    GL(glUnmapBuffer)(GL_TRANSFORM_FEEDBACK_BUFFER);
    GL(glBindTransformFeedback)(GL_TRANSFORM_FEEDBACK, 0);
}

/// Values of one vertex for the whole triangle: OpenGL's is the last, Metal's the first, and ANGLE makes other indices
static void flat(void)
{
    target(GL_RGBA8, 0);
    use("layout(location=0) in vec4 a; flat out int k; flat out uvec2 u; centroid out vec2 c; void main() { gl_Position = a; k = gl_VertexID; u = uvec2(k, 3); c = a.xy; }",
        "flat in int k; flat in uvec2 u; centroid in vec2 c; out vec4 o; void main() { o = vec4(k, u.x, c.x, gl_FrontFacing ? 1 : 0); }", NULL);
    static const uint16_t indices[] = {0, 1, 2, 3};
    draw();
    GL(glDrawArrays)(GL_TRIANGLE_STRIP, 0, 4);
    GL(glDrawArrays)(GL_TRIANGLE_FAN, 0, 4);
    GL(glDrawElements)(GL_TRIANGLE_STRIP, 4, GL_UNSIGNED_SHORT, indices);
    GL(glDrawElements)(GL_LINE_STRIP, 4, GL_UNSIGNED_SHORT, indices);
}

static void instances(GLuint corners)
{
    target(GL_RGBA8, 0);
    use("layout(location=0) in vec4 a; layout(location=1) in vec4 b; layout(location=2) in ivec4 e; layout(location=3) in mat4 m; out vec4 w; "
        "void main() { gl_Position = a + b * float(gl_InstanceID); w = m * b + vec4(e); }", "in vec4 w; out vec4 o; void main() { o = w; }", NULL);
    GLuint attributes = 0;
    GL(glGenBuffers)(1, &attributes);
    GL(glBindBuffer)(GL_ARRAY_BUFFER, attributes);
    GL(glBufferData)(GL_ARRAY_BUFFER, 4096, gBytes, GL_DYNAMIC_DRAW);
    GL(glVertexAttribPointer)(1, 3, GL_BYTE, GL_TRUE, 3, NULL);
    GL(glVertexAttribDivisor)(1, 1);
    GL(glVertexAttribIPointer)(2, 4, GL_SHORT, 8, NULL);
    for (GLuint i = 0; i < 4; i++) {
        GL(glVertexAttribPointer)(3 + i, 4, i == 1 ? GL_INT_2_10_10_10_REV : i == 2 ? GL_HALF_FLOAT : GL_FLOAT, GL_FALSE, 0, NULL);
        GL(glVertexAttribDivisor)(3 + i, 2);
    }
    for (GLuint i = 1; i < 7; i++) {
        GL(glEnableVertexAttribArray)(i);
    }
    GL(glDrawArraysInstanced)(GL_TRIANGLES, 0, 3, 5);
    GL(glDrawElementsInstanced)(GL_TRIANGLE_STRIP, 4, GL_UNSIGNED_BYTE, "\0\1\2\3", 5);
    for (GLuint i = 1; i < 7; i++) {
        GL(glDisableVertexAttribArray)(i);
    }
    GL(glBindBuffer)(GL_ARRAY_BUFFER, corners);
}

static void allSamplers(void)
{
    target(GL_RGBA8, 0);
    const GLuint program = use(kPlaces,
        "in vec2 t; out vec4 o; uniform sampler2D a; uniform sampler3D b; uniform samplerCube c; uniform sampler2DArray d; uniform sampler2DShadow e; "
        "uniform isampler2D f; uniform usampler2D g; uniform samplerCubeShadow h; uniform sampler2DArrayShadow i; uniform B { vec4 k[8]; }; "
        "uniform C { mat4 m; } cs[2]; void main() { o = texture(a, t, 1.) + textureLod(b, t.xyx, 1.) + texture(c, t.xyx) + textureGrad(d, vec3(t, 1), dFdx(t), dFdy(t)) "
        "+ texture(e, vec3(t, .5)) + vec4(texelFetch(f, ivec2(3), 0)) + vec4(textureOffset(g, t, ivec2(1, 2))) + texture(h, vec4(t, 1, .5)) + texture(i, vec4(t, 1, .5)) "
        "+ k[int(t.x * 7.)] * cs[0].m[1] + cs[1].m[2] + vec4(textureSize(a, 1), unpackHalf2x16(uint(t.x))) + textureProj(a, vec3(t, 2)); }", NULL);
    static const struct {
        const char *name;
        GLenum kind, format;
        BOOL compares;
    } all[] = {
        {"a", GL_TEXTURE_2D, GL_SRGB8_ALPHA8, NO}, {"b", GL_TEXTURE_3D, GL_RGBA8, NO}, {"c", GL_TEXTURE_CUBE_MAP, GL_RGBA8, NO},
        {"d", GL_TEXTURE_2D_ARRAY, GL_RGB9_E5, NO}, {"e", GL_TEXTURE_2D, GL_DEPTH_COMPONENT24, YES}, {"f", GL_TEXTURE_2D, GL_RGBA32I, NO},
        {"g", GL_TEXTURE_2D, GL_RGBA8UI, NO}, {"h", GL_TEXTURE_CUBE_MAP, GL_DEPTH_COMPONENT16, YES}, {"i", GL_TEXTURE_2D_ARRAY, GL_DEPTH_COMPONENT32F, YES},
    };
    for (GLuint i = 0; i < sizeof(all) / sizeof(all[0]); i++) {
        GL(glUniform1i)(GL(glGetUniformLocation)(program, all[i].name), (GLint)i);
        GL(glActiveTexture)(GL_TEXTURE0 + i);
        texture(all[i].kind);
        if (all[i].kind == GL_TEXTURE_3D || all[i].kind == GL_TEXTURE_2D_ARRAY) {
            GL(glTexStorage3D)(all[i].kind, 3, all[i].format, 16, 16, 4);
        } else {
            GL(glTexStorage2D)(all[i].kind, 3, all[i].format, 16, 16);
        }
        if (all[i].compares) {
            GL(glTexParameteri)(all[i].kind, GL_TEXTURE_COMPARE_MODE, GL_COMPARE_REF_TO_TEXTURE);
        }
        if (all[i].format == GL_RGBA32I || all[i].format == GL_RGBA8UI) {
            GL(glTexParameteri)(all[i].kind, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
            GL(glTexParameteri)(all[i].kind, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
        }
    }
    GL(glActiveTexture)(GL_TEXTURE0);
    GLuint uniforms = 0;
    GL(glGenBuffers)(1, &uniforms);
    GL(glBindBuffer)(GL_UNIFORM_BUFFER, uniforms);
    GL(glBufferData)(GL_UNIFORM_BUFFER, 4096, gBytes, GL_DYNAMIC_DRAW);
    for (GLuint i = 0; i < 3; i++) {
        GL(glUniformBlockBinding)(program, i, i);
        GL(glBindBufferRange)(GL_UNIFORM_BUFFER, i, uniforms, i * 256, 256);
    }
    draw();
}

/// Pictures of every format that a page has: uploaded, their small levels made, sampled, and drawn into where OpenGL allows it
static void formats(void)
{
    static const struct {
        GLenum format, layout, type; // without a layout: blocks of so many bytes
        BOOL small, filtered;        // has small levels made, is filtered
    } all[] = {
        {GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, YES, YES}, {GL_RGB8, GL_RGB, GL_UNSIGNED_BYTE, YES, YES}, {GL_SRGB8, GL_RGB, GL_UNSIGNED_BYTE, NO, YES},
        {GL_SRGB8_ALPHA8, GL_RGBA, GL_UNSIGNED_BYTE, YES, YES}, {GL_RGBA4, GL_RGBA, GL_UNSIGNED_SHORT_4_4_4_4, YES, YES},
        {GL_RGB5_A1, GL_RGBA, GL_UNSIGNED_SHORT_5_5_5_1, YES, YES}, {0x8D62 /* RGB565 */, GL_RGB, GL_UNSIGNED_SHORT_5_6_5, YES, YES},
        {GL_RGB10_A2, GL_RGBA, GL_UNSIGNED_INT_2_10_10_10_REV, YES, YES}, {GL_R8, GL_RED, GL_UNSIGNED_BYTE, YES, YES}, {GL_RG8, GL_RG, GL_UNSIGNED_BYTE, YES, YES},
        {GL_R16F, GL_RED, GL_FLOAT, YES, YES}, {GL_RG16F, GL_RG, GL_HALF_FLOAT, YES, YES}, {GL_RGB16F, GL_RGB, GL_FLOAT, NO, YES},
        {GL_RGBA16F, GL_RGBA, GL_HALF_FLOAT, YES, YES}, {GL_R32F, GL_RED, GL_FLOAT, NO, NO}, {GL_RG32F, GL_RG, GL_FLOAT, NO, NO}, {GL_RGB32F, GL_RGB, GL_FLOAT, NO, NO},
        {GL_RGBA32F, GL_RGBA, GL_FLOAT, NO, NO}, {GL_R11F_G11F_B10F, GL_RGB, GL_FLOAT, YES, YES}, {GL_RGB9_E5, GL_RGB, GL_FLOAT, NO, YES},
        {GL_RGBA8_SNORM, GL_RGBA, GL_BYTE, NO, YES}, {GL_RGB8_SNORM, GL_RGB, GL_BYTE, NO, YES},
        {0x83F0 /* DXT1 */, 0, 8, NO, YES}, {0x83F3 /* DXT5 */, 0, 16, NO, YES}, {0x8E8C /* BC7 */, 0, 16, NO, YES},
        {0x9274 /* ETC2, which OpenGL ES 3 always has */, 0, 8, NO, YES}, {0x9278 /* with alpha */, 0, 16, NO, YES}, {0x9270 /* EAC, one part */, 0, 8, NO, YES},
        {0x93B0 /* ASTC of 4 by 4 */, 0, 16, NO, YES}, {0x8C02 /* PVRTC of 4 bits */, 0, 8, NO, YES},
    };
    static const struct {
        GLenum format;
        const char *needs;
    } extensions[] = {{0x83F0, "GL_EXT_texture_compression_dxt1"}, {0x83F3, "GL_EXT_texture_compression_dxt1"}, {0x8E8C, "GL_EXT_texture_compression_bptc"},
                      {0x93B0, "GL_KHR_texture_compression_astc_ldr"}, {0x8C02, "GL_IMG_texture_compression_pvrtc"}};
    const char *has = (const char *)GL(glGetString)(GL_EXTENSIONS);
    for (size_t i = 0; i < sizeof(all) / sizeof(all[0]); i++) {
        BOOL there = YES;
        for (size_t k = 0; k < sizeof(extensions) / sizeof(extensions[0]); k++) {
            there &= extensions[k].format != all[i].format || strstr(has ?: "", extensions[k].needs) != NULL;
        }
        if (!there) {
            continue;
        }
        target(GL_RGBA8, 0);
        use(kPlaces, "in vec2 t; out vec4 o; uniform sampler2D a; void main() { o = texture(a, t * 3.); }", NULL);
        const GLuint from = texture(GL_TEXTURE_2D);
        if (all[i].layout != 0) {
            GL(glTexImage2D)(GL_TEXTURE_2D, 0, (GLint)all[i].format, 64, 64, 0, all[i].layout, all[i].type, gBytes);
        } else {
            GL(glCompressedTexImage2D)(GL_TEXTURE_2D, 0, all[i].format, 64, 64, 0, (GLsizei)(16 * 16 * all[i].type), gBytes);
        }
        const GLint filter = all[i].filtered ? GL_LINEAR : GL_NEAREST;
        GL(glTexParameteri)(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, filter);
        GL(glTexParameteri)(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, filter);
        if (all[i].small) {
            GL(glGenerateMipmap)(GL_TEXTURE_2D);
        }
        draw();
        const GLenum error = GL(glGetError)();
        if (error != GL_NO_ERROR && all[i].format == 0x8C02) {
            printf("PVRTC, which ANGLE promises for Apple1: an error\n"); // the page is told, and the driver has none
            continue;
        }
        if (error != GL_NO_ERROR) {
            wrong([NSString stringWithFormat:@"format 0x%x: OpenGL error 0x%x", all[i].format, error]);
        }
        GLuint into = 0;
        GL(glGenFramebuffers)(1, &into);
        GL(glBindFramebuffer)(GL_FRAMEBUFFER, into);
        GL(glFramebufferTexture2D)(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, from, 0);
        if (GL(glCheckFramebufferStatus)(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) {
            continue;
        }
        use(kPlaces, kPlain, NULL);
        GL(glEnable)(GL_BLEND);
        GL(glBlendFuncSeparate)(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA, GL_ONE, GL_ONE);
        draw();
        GL(glDisable)(GL_BLEND);
    }
}

static void layers(void)
{
    target(GL_RGBA8, 0);
    use(kPlaces, kPlain, NULL);
    const GLuint deep = texture(GL_TEXTURE_3D);
    GL(glTexStorage3D)(GL_TEXTURE_3D, 7, GL_RGBA8, 64, 64, 8);
    GL(glFramebufferTextureLayer)(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, deep, 0, 3);
    draw();
    GL(glGenerateMipmap)(GL_TEXTURE_3D);
    const GLuint cube = texture(GL_TEXTURE_CUBE_MAP);
    GL(glTexStorage2D)(GL_TEXTURE_CUBE_MAP, 7, GL_RGBA16F, 64, 64);
    GL(glFramebufferTexture2D)(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_CUBE_MAP_POSITIVE_X + 3, cube, 0);
    draw();
    GL(glGenerateMipmap)(GL_TEXTURE_CUBE_MAP);
    GL(glTexSubImage3D)(GL_TEXTURE_3D, 0, 0, 0, 0, 16, 16, 2, GL_RGBA, GL_UNSIGNED_BYTE, gBytes);
}

static void shadows(void)
{
    GLuint framebuffer = 0;
    GL(glGenFramebuffers)(1, &framebuffer);
    GL(glBindFramebuffer)(GL_FRAMEBUFFER, framebuffer);
    const GLuint depth = texture(GL_TEXTURE_2D);
    GL(glTexStorage2D)(GL_TEXTURE_2D, 1, GL_DEPTH24_STENCIL8, 64, 64);
    GL(glFramebufferTexture2D)(GL_FRAMEBUFFER, GL_DEPTH_STENCIL_ATTACHMENT, GL_TEXTURE_2D, depth, 0);
    GL(glDrawBuffers)(1, (const GLenum[]){GL_NONE});
    GL(glViewport)(0, 0, 64, 64);
    GL(glClear)(GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT);
    GL(glEnable)(GL_DEPTH_TEST);
    use(kPlaces, "void main() {}", NULL);
    draw();
    GL(glDisable)(GL_DEPTH_TEST);
    target(GL_RGBA8, 0);
    GL(glBindTexture)(GL_TEXTURE_2D, depth);
    GL(glTexParameteri)(GL_TEXTURE_2D, GL_TEXTURE_COMPARE_MODE, GL_COMPARE_REF_TO_TEXTURE);
    GL(glTexParameteri)(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    use(kPlaces, "in vec2 t; out vec4 o; uniform sampler2DShadow a; void main() { o = vec4(texture(a, vec3(t, .3))); }", NULL);
    draw();
}

static void queries(void)
{
    target(GL_RGBA8, 0);
    use(kPlaces, kPlain, NULL);
    GLuint query[2] = {0}, passed = 0;
    GL(glGenQueries)(2, query);
    for (int i = 0; i < 2; i++) {
        const GLenum kind = i == 0 ? GL_ANY_SAMPLES_PASSED : 0x8D6A /* GL_ANY_SAMPLES_PASSED_CONSERVATIVE */;
        GL(glBeginQuery)(kind, query[i]);
        draw();
        GL(glEndQuery)(kind);
    }
    const GLsync sync = GL(glFenceSync)(GL_SYNC_GPU_COMMANDS_COMPLETE, 0);
    GL(glFlush)();
    if (GL(glClientWaitSync)(sync, GL_SYNC_FLUSH_COMMANDS_BIT, 5 * NSEC_PER_SEC) == GL_TIMEOUT_EXPIRED) {
        wrong(@"a fence is not reached");
    }
    GL(glGetQueryObjectuiv)(query[0], GL_QUERY_RESULT, &passed);
}

static void reads(void)
{
    GLuint buffer = 0;
    float one[4];
    target(GL_RGBA16F, 0);
    use(kPlaces, kPlain, NULL);
    draw();
    GL(glReadPixels)(1, 1, 1, 1, GL_RGBA, GL_FLOAT, one);
    GL(glGenBuffers)(1, &buffer);
    GL(glBindBuffer)(GL_PIXEL_PACK_BUFFER, buffer);
    GL(glBufferData)(GL_PIXEL_PACK_BUFFER, 65536, NULL, GL_STREAM_READ);
    GL(glReadPixels)(0, 0, 64, 64, GL_RGBA, GL_FLOAT, NULL);
    GL(glBindBuffer)(GL_PIXEL_PACK_BUFFER, 0);
    GL(glBindBuffer)(GL_PIXEL_UNPACK_BUFFER, buffer);
    texture(GL_TEXTURE_2D);
    GL(glTexImage2D)(GL_TEXTURE_2D, 0, GL_RGBA16F, 64, 64, 0, GL_RGBA, GL_HALF_FLOAT, NULL);
    GL(glBindBuffer)(GL_PIXEL_UNPACK_BUFFER, 0);
}

static void sums(void)
{
    target(GL_RGBA8, 0);
    use(kPlaces, "in vec2 t; out vec4 o; void main() { float s = 0.; for (int i = 0; i < 100; i++) { s += sin(t.x * float(i)); if (s > 40.) break; } "
        "mat3 m = inverse(transpose(mat3(t.x, 1, 2, 3, t.y, 5, 6, 7, 8))); o = vec4(m * vec3(s), determinant(m)); uvec4 u = uvec4(o) ^ uvec4(3u); "
        "o += vec4(u % 7u) + vec4(floatBitsToInt(o)) + fwidth(o); if (isnan(o.x) || isinf(o.y)) o = vec4(0); }", NULL);
    draw();
}

/// Pictures up to the size that ANGLE promises for Mac2 (16384): one that the driver does not take is an error that the page sees
static void large(void)
{
    static const GLsizei widths[] = {4096, 7680, 8192, 16384};
    for (int i = 0; i < 4; i++) {
        target(GL_RGBA8, 0);
        use(kPlaces, "in vec2 t; out vec4 o; uniform sampler2D a; void main() { o = texture(a, t); }", NULL);
        const GLuint wide = texture(GL_TEXTURE_2D);
        GL(glTexStorage2D)(GL_TEXTURE_2D, 1, GL_RGBA8, widths[i], 16);
        GL(glTexSubImage2D)(GL_TEXTURE_2D, 0, 0, 0, 64, 16, GL_RGBA, GL_UNSIGNED_BYTE, gBytes);
        GLenum error = GL(glGetError)();
        while (GL(glGetError)() != GL_NO_ERROR) {
        }
        printf("a picture of %d pixels: %s\n", widths[i], error == GL_NO_ERROR ? "made" : "an error");
        if (error != GL_NO_ERROR && i < 2) {
            wrong(@"a picture that the driver takes is an error");
        }
        if (error == GL_NO_ERROR) {
            draw();
            GLuint framebuffer = 0;
            GL(glGenFramebuffers)(1, &framebuffer);
            GL(glBindFramebuffer)(GL_FRAMEBUFFER, framebuffer);
            GL(glFramebufferTexture2D)(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, wide, 0);
            GL(glClear)(GL_COLOR_BUFFER_BIT);
        }
    }
}

static void webgl(const char *library)
{
    gANGLE = dlopen(library, RTLD_NOW);
    if (gANGLE == NULL) {
        printf("skipped: %s\n", dlerror());
        return;
    }
    // EGL's names for: ANGLE's platform with Metal; a colour of 8 bits a part, for OpenGL ES 3; version 3; a picture of 64 pixels a side
    static const int platform[] = {0x3203, 0x3489, 0x3038}, colours[] = {0x3024, 8, 0x3023, 8, 0x3022, 8, 0x3021, 8, 0x3040, 0x40, 0x3033, 1, 0x3038},
        version[] = {0x3098, 3, 0x3038}, size[] = {0x3057, 64, 0x3056, 64, 0x3038};
    void *display = GL(eglGetPlatformDisplayEXT)(0x3202, NULL, platform), *config = NULL;
    int major = 0, minor = 0, count = 0;
    if (display == NULL || !GL(eglInitialize)(display, &major, &minor)) {
        wrong(@"ANGLE takes no device: a page gets no context");
        return;
    }
    GL(eglChooseConfig)(display, colours, &config, 1, &count);
    void *context = GL(eglCreateContext)(display, config, NULL, version), *surface = GL(eglCreatePbufferSurface)(display, config, size);
    if (context == NULL || surface == NULL || !GL(eglMakeCurrent)(display, surface, surface, context)) {
        wrong(@"no context for WebGL 2");
        return;
    }
    printf("%s\n", (const char *)GL(glGetString)(GL_RENDERER));
    for (size_t i = 0; i < sizeof(gBytes); i++) {
        gBytes[i] = (uint8_t)(i * 7);
    }
    static const float at[] = {-1, -1, 3, -1, -1, 3, 1, 1};
    GLuint corners = 0, vertices = 0;
    GL(glGenBuffers)(1, &corners);
    GL(glBindBuffer)(GL_ARRAY_BUFFER, corners);
    GL(glBufferData)(GL_ARRAY_BUFFER, sizeof(at), at, GL_STATIC_DRAW);
    GL(glGenVertexArrays)(1, &vertices);
    GL(glBindVertexArray)(vertices);
    GL(glVertexAttribPointer)(0, 2, GL_FLOAT, GL_FALSE, 0, NULL);
    GL(glEnableVertexAttribArray)(0);
    const struct {
        const char *name;
        void (^does)(void);
    } steps[] = {
        {"kinds of lines and triangles", ^{ modes(); }}, {"four samples", ^{ samples(); }}, {"depth and stencil of four samples", ^{ depthOfSamples(); }},
        {"blits", ^{ blits(); }}, {"depth and stencil", ^{ depthAndStencil(); }}, {"clears", ^{ clears(); }}, {"four targets", ^{ fourTargets(); }},
        {"transform feedback", ^{ feedback(); }}, {"flat values", ^{ flat(); }}, {"instances", ^{ instances(corners); }}, {"samplers", ^{ allSamplers(); }},
        {"formats", ^{ formats(); }}, {"layers", ^{ layers(); }}, {"a shadow", ^{ shadows(); }}, {"queries", ^{ queries(); }}, {"reads", ^{ reads(); }},
        {"sums", ^{ sums(); }}, {"large pictures", ^{ large(); }},
    };
    for (size_t i = 0; i < sizeof(steps) / sizeof(steps[0]); i++) {
        // into the log as well, between what the driver says
        fprintf(stderr, "step %s\n", steps[i].name);
        steps[i].does();
        GL(glFinish)();
        const GLenum error = GL(glGetError)();
        if (error != GL_NO_ERROR) {
            wrong([NSString stringWithFormat:@"%s: OpenGL error 0x%x", steps[i].name, error]);
        }
    }
}

#pragma mark The others

static void adapterIsThere(int status, void *adapter, const char *message, void *to)
{
    printf("adapter: status %d %s\n", status, message ?: "");
    *(void **)to = adapter;
}

static void webgpu(void)
{
    void *library = dlopen("/System/Library/PrivateFrameworks/WebGPU.framework/Versions/A/WebGPU", RTLD_NOW);
    void *(*instance)(const void *) = library != NULL ? dlsym(library, "_Z18wgpuCreateInstancePK22WGPUInstanceDescriptor") : NULL;
    void (*request)(void *, const void *, void (*)(int, void *, const char *, void *), void *) = library != NULL
        ? dlsym(library, "_Z26wgpuInstanceRequestAdapterP16WGPUInstanceImplPK25WGPURequestAdapterOptionsPFv24WGPURequestAdapterStatusP15WGPUAdapterImplPKcPvES9_") : NULL;
    bool (*valid)(void *) = library != NULL ? dlsym(library, "_Z18wgpuAdapterIsValidP15WGPUAdapterImpl") : NULL;
    if (instance == NULL || request == NULL || valid == NULL) {
        printf("skipped: this macOS has no WebGPU by the names that are known\n");
        return;
    }
    const long nothing[64] = {0};
    void *adapter = NULL;
    request(instance(nothing), nothing, adapterIsThere, &adapter);
    if (adapter == NULL || !valid(adapter)) {
        wrong(@"no adapter that is valid: a page gets no WebGPU");
    }
}

static void sdl(const char *path)
{
    // of SDL3's headers, which this Mac need not have
    typedef struct { float x, y, w, h; } Rect;
    void *library = dlopen(path, RTLD_NOW);
    if (library == NULL) {
        printf("skipped: %s\n", dlerror());
        return;
    }
    bool (*init)(uint32_t) = dlsym(library, "SDL_Init"), (*hint)(const char *, const char *) = dlsym(library, "SDL_SetHint");
    const char *(*error)(void) = dlsym(library, "SDL_GetError");
    void *(*window)(const char *, int, int, uint64_t) = dlsym(library, "SDL_CreateWindow"), *(*renderer)(void *, const char *) = dlsym(library, "SDL_CreateRenderer");
    void *(*picture)(void *, uint32_t, int, int, int) = dlsym(library, "SDL_CreateTexture"), *(*gpu)(uint32_t, bool, const char *) = dlsym(library, "SDL_CreateGPUDevice");
    bool (*into)(void *, void *) = dlsym(library, "SDL_SetRenderTarget"), (*colour)(void *, uint8_t, uint8_t, uint8_t, uint8_t) = dlsym(library, "SDL_SetRenderDrawColor");
    bool (*clear)(void *) = dlsym(library, "SDL_RenderClear"), (*fill)(void *, const Rect *) = dlsym(library, "SDL_RenderFillRect");
    bool (*line)(void *, float, float, float, float) = dlsym(library, "SDL_RenderLine"), (*show)(void *) = dlsym(library, "SDL_RenderPresent");
    bool (*copy)(void *, void *, const Rect *, const Rect *) = dlsym(library, "SDL_RenderTexture");
    const uint32_t video = 0x20, argb = 0x16362004, msl = 1u << 4;
    const uint64_t hidden = 0x8, withMetal = 0x20000000;
    hint("SDL_MAC_BACKGROUND_APP", "1");
    if (!init(video)) {
        printf("skipped: no video for SDL: %s\n", error());
        return;
    }
    void *r = renderer(window("programs", 64, 64, hidden | withMetal), "metal");
    if (r == NULL) {
        wrong([NSString stringWithFormat:@"no renderer: %s", error()]);
    } else {
        void *t = picture(r, argb, 2 /* a target */, 32, 32);
        const Rect rect = {2, 2, 9, 9};
        const bool all = t != NULL && into(r, t) && colour(r, 255, 0, 0, 255) && clear(r) && fill(r, &rect) && line(r, 0, 0, 9, 9) && into(r, NULL)
            && copy(r, t, NULL, NULL) && show(r);
        if (!all) {
            wrong([NSString stringWithFormat:@"the renderer: %s", error()]);
        }
    }
    if (gpu(msl, true, "metal") == NULL) {
        wrong([NSString stringWithFormat:@"no SDL_GPU: %s", error()]);
    }
}

static void mps(MTLPixelFormat format)
{
    id<MTLDevice> device = pretendDevice();
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:64 height:64 mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
    id<MTLTexture> from = [device newTextureWithDescriptor:d], to = [device newTextureWithDescriptor:d];
    id<MTLCommandBuffer> buffer = [[device newCommandQueue] commandBuffer];
    [[[MPSImageGaussianBlur alloc] initWithDevice:device sigma:3] encodeToCommandBuffer:buffer sourceTexture:from destinationTexture:to];
    [buffer commit];
    [buffer waitUntilCompleted];
    if (from == nil || to == nil || buffer.status != MTLCommandBufferStatusCompleted || buffer.error != nil) {
        wrong([NSString stringWithFormat:@"a blur into format %lu: %@", (unsigned long)format, buffer.error.localizedDescription]);
    }
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IONBF, 0);
        const char *what = argc > 1 ? argv[1] : "", *with = argc > 2 ? argv[2] : "";
        pretendDevice();
        if (strcmp(what, "webgl") == 0) {
            webgl(with);
        } else if (strcmp(what, "webgpu") == 0) {
            webgpu();
        } else if (strcmp(what, "sdl") == 0) {
            sdl(with);
        } else if (strcmp(what, "mps") == 0) {
            mps((MTLPixelFormat)atoi(with));
        } else {
            fprintf(stderr, "programs webgl <library>, webgpu, sdl <library>, mps <pixel format>\n");
            return 2;
        }
        printf(gWrong == 0 ? "through\n" : "not through\n");
        return gWrong != 0;
    }
}
