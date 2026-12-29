// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  drawings.m
//
//  drawings <folder> <name>: small drawings through Apple's OpenGL ES as a Catalyst program has it, each into a picture of 64 x 64 that is read back
//  and written to <folder>/<name>.rgba. LIST=1 names them. "old" ones are of OpenGL ES 1.1, "layer" is drawn for a CAEAGLLayer, as a window is.
//  Apple gives no headers of OpenGL ES to Catalyst programs, though every Mac has the framework: tools/gles.sh takes those of the iPhone's SDK.
//  It draws only with our driver: the process's Metal device has to be Broadcom's, else it ends with 98 before OpenGL ES is touched. V3DREAL=1: with
//  this Mac's own GPU instead, for what a picture has to be (tools/gles-pictures.sh).
//
#define GLES_SILENCE_DEPRECATION 1
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <OpenGLES/EAGL.h>
#import <OpenGLES/ES1/gl.h>
#import <OpenGLES/ES1/glext.h>
#import <OpenGLES/ES3/gl.h>
#import <OpenGLES/ES3/glext.h>
#import <QuartzCore/QuartzCore.h>

enum { SIDE = 64 };
static GLuint gFrame, gPicture;
static EAGLContext *gContext;
static CALayer *gLayer;

static void say(const char *what, GLuint of, void (*log)(GLuint, GLsizei, GLsizei *, char *))
{
    char said[2000] = "";
    log(of, sizeof(said), NULL, said);
    printf("%s: %s\n", what, said);
    exit(1);
}

static GLuint program(const char *vertex, const char *fragment)
{
    const char *sources[] = {vertex, fragment};
    const GLenum kinds[] = {GL_VERTEX_SHADER, GL_FRAGMENT_SHADER};
    const GLuint p = glCreateProgram();
    GLint good = 0;
    for (int i = 0; i < 2; i++) {
        const GLuint s = glCreateShader(kinds[i]);
        glShaderSource(s, 1, &sources[i], NULL);
        glCompileShader(s);
        glGetShaderiv(s, GL_COMPILE_STATUS, &good);
        if (!good) say("a shader does not compile", s, glGetShaderInfoLog);
        glAttachShader(p, s);
    }
    glBindAttribLocation(p, 0, "a");
    glBindAttribLocation(p, 1, "c");
    glLinkProgram(p);
    glGetProgramiv(p, GL_LINK_STATUS, &good);
    if (!good) say("a program does not link", p, glGetProgramInfoLog);
    glUseProgram(p);
    return p;
}

static const GLfloat kCorners[] = {-0.8f, -0.8f, 0.8f, -0.8f, 0, 0.8f}, kWhole[] = {-1, -1, 1, -1, -1, 1, 1, 1};
static const GLfloat kColours[] = {1, 0, 0, 1, 0, 1, 0, 1, 0, 0, 1, 1}, kFading[] = {1, 1, 1, 0, 1, 1, 1, 1, 1, 1, 1, 0.5f, 1, 1, 1, 1};
static const char *kPlace = "attribute vec4 a; attribute vec4 c; varying vec4 k; void main() { gl_Position = a; k = c; }";
static const char *kColour = "precision mediump float; varying vec4 k; void main() { gl_FragColor = k; }";

static void attributes(const GLfloat *places, const GLfloat *colours)
{
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, places);
    glEnableVertexAttribArray(0);
    if (colours != NULL) {
        glVertexAttribPointer(1, 4, GL_FLOAT, GL_FALSE, 0, colours);
        glEnableVertexAttribArray(1);
    }
}

static void texture(int side)
{
    GLuint t;
    uint32_t *texels = malloc((size_t)(side * side) * 4);
    for (int i = 0; i < side * side; i++) {
        texels[i] = 0xff000000u | (uint32_t)(i % side * 255 / side) << 8 | (uint32_t)((i / side ^ i % side) & 1 ? 255 : 40);
    }
    glGenTextures(1, &t);
    glBindTexture(GL_TEXTURE_2D, t);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, side, side, 0, GL_RGBA, GL_UNSIGNED_BYTE, texels);
    free(texels);
}

#pragma mark - The drawings

static void triangle(void)
{
    program(kPlace, kColour);
    attributes(kCorners, kColours);
    glDrawArrays(GL_TRIANGLES, 0, 3);
}

static void textured(void)
{
    const GLuint p = program("attribute vec4 a; varying vec2 t; void main() { gl_Position = a; t = a.xy * 0.5 + 0.5; }",
                             "precision mediump float; varying vec2 t; uniform sampler2D s; void main() { gl_FragColor = texture2D(s, t); }");
    texture(16);
    glGenerateMipmap(GL_TEXTURE_2D);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR_MIPMAP_LINEAR);
    glUniform1i(glGetUniformLocation(p, "s"), 0);
    attributes(kWhole, NULL);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
}

static void blended(void)
{
    program(kPlace, kColour);
    glEnable(GL_BLEND);
    glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
    attributes(kWhole, kFading);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
}

static void deep(void)
{
    GLuint d;
    const GLuint p = program("attribute vec4 a; uniform float z; void main() { gl_Position = vec4(a.xy, z, 1); }",
                             "precision mediump float; uniform vec4 k; void main() { gl_FragColor = k; }");
    glGenRenderbuffers(1, &d);
    glBindRenderbuffer(GL_RENDERBUFFER, d);
    glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH_COMPONENT16, SIDE, SIDE);
    glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_RENDERBUFFER, d);
    glBindRenderbuffer(GL_RENDERBUFFER, gPicture);
    glClear(GL_DEPTH_BUFFER_BIT);
    glEnable(GL_DEPTH_TEST);
    attributes(kCorners, NULL);
    glUniform1f(glGetUniformLocation(p, "z"), -0.5f);
    glUniform4f(glGetUniformLocation(p, "k"), 0, 1, 0, 1);
    glDrawArrays(GL_TRIANGLES, 0, 3);
    attributes(kWhole, NULL);
    glUniform1f(glGetUniformLocation(p, "z"), 0.5f);
    glUniform4f(glGetUniformLocation(p, "k"), 0, 0, 1, 1);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
}

/// What a fragment function reads of the picture itself, which iPhone programs do a lot
static void fetched(void)
{
    program(kPlace, "#extension GL_EXT_shader_framebuffer_fetch : require\nprecision mediump float; varying vec4 k; void main() { gl_FragColor = vec4(1.0 - gl_LastFragData[0].rgb, 1) * k.a; }");
    attributes(kWhole, kFading);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
}

/// OpenGL ES 3: instances, a block of uniforms, whole numbers
static void instances(void)
{
    const GLuint p = program("#version 300 es\nin vec4 a; layout(std140) uniform Places { vec4 places[4]; }; flat out int n; void main() { gl_Position = vec4(a.xy * 0.4 + places[gl_InstanceID].xy, 0, 1); n = gl_InstanceID; }",
                             "#version 300 es\nprecision highp float; flat in int n; out vec4 o; void main() { o = vec4(n & 1, n >> 1, 1, 1); }");
    static const GLfloat places[] = {-0.5f, -0.5f, 0, 0, 0.5f, -0.5f, 0, 0, -0.5f, 0.5f, 0, 0, 0.5f, 0.5f, 0, 0};
    GLuint b;
    glGenBuffers(1, &b);
    glBindBufferBase(GL_UNIFORM_BUFFER, 0, b);
    glBufferData(GL_UNIFORM_BUFFER, sizeof(places), places, GL_STATIC_DRAW);
    glUniformBlockBinding(p, glGetUniformBlockIndex(p, "Places"), 0);
    attributes(kCorners, NULL);
    glDrawArraysInstanced(GL_TRIANGLES, 0, 3, 4);
}

/// Four samples a pixel, resolved by a copy, as OpenGL ES 3 has it
static void samples(void)
{
    GLuint f, r;
    glGenFramebuffers(1, &f);
    glGenRenderbuffers(1, &r);
    glBindFramebuffer(GL_FRAMEBUFFER, f);
    glBindRenderbuffer(GL_RENDERBUFFER, r);
    glRenderbufferStorageMultisample(GL_RENDERBUFFER, 4, GL_RGBA8, SIDE, SIDE);
    glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, r);
    glClear(GL_COLOR_BUFFER_BIT);
    triangle();
    glBindFramebuffer(GL_READ_FRAMEBUFFER, f);
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, gFrame);
    glBlitFramebuffer(0, 0, SIDE, SIDE, 0, 0, SIDE, SIDE, GL_COLOR_BUFFER_BIT, GL_NEAREST);
    glBindFramebuffer(GL_FRAMEBUFFER, gFrame);
}

/// The numbers of vertices and instances of vertices in the program's own memory, in order and by indices
static void numbers(void)
{
    program("#version 300 es\nin vec4 a; flat out ivec2 n; void main() { gl_Position = vec4(a.xy * 0.4 + vec2(gl_InstanceID & 1, gl_InstanceID >> 1) - 0.5, 0, 1); n = ivec2(gl_VertexID, gl_InstanceID); }",
            "#version 300 es\nprecision highp float; flat in ivec2 n; out vec4 o; void main() { o = vec4(float(n.x) / 8.0, float(n.y) / 4.0, 1, 1); }");
    static const GLushort order[] = {5, 3, 4};
    GLfloat corners[12];
    memcpy(corners, kCorners, sizeof(kCorners));
    memcpy(corners + 6, kCorners, sizeof(kCorners));
    attributes(corners, NULL);
    glDrawArraysInstanced(GL_TRIANGLES, 3, 3, 2);
    glViewport(0, 0, SIDE, SIDE / 2);
    glDrawElementsInstanced(GL_TRIANGLES, 3, GL_UNSIGNED_SHORT, order, 4);
}

/// A depth and a stencil of four samples a pixel, copied to ones of one sample, and shown by what they let through
static void deepSamples(BOOL both)
{
    GLuint frames[2], colours[2], depths[2];
    glGenFramebuffers(2, frames);
    glGenRenderbuffers(2, colours);
    glGenRenderbuffers(2, depths);
    for (int i = 0; i < 2; i++) {
        glBindFramebuffer(GL_FRAMEBUFFER, frames[i]);
        glBindRenderbuffer(GL_RENDERBUFFER, colours[i]);
        glRenderbufferStorageMultisample(GL_RENDERBUFFER, i == 0 ? 4 : 0, GL_RGBA8, SIDE, SIDE);
        glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, colours[i]);
        glBindRenderbuffer(GL_RENDERBUFFER, depths[i]);
        glRenderbufferStorageMultisample(GL_RENDERBUFFER, i == 0 ? 4 : 0, GL_DEPTH24_STENCIL8, SIDE, SIDE);
        glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_STENCIL_ATTACHMENT, GL_RENDERBUFFER, depths[i]);
        glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT);
    }
    const GLuint p = program("attribute vec4 a; uniform float z; void main() { gl_Position = vec4(a.xy, z, 1); }",
                             "precision mediump float; uniform vec4 k; void main() { gl_FragColor = k; }");
    glBindFramebuffer(GL_FRAMEBUFFER, frames[0]);
    glEnable(GL_DEPTH_TEST);
    glEnable(GL_STENCIL_TEST);
    glStencilFunc(GL_ALWAYS, 5, 255);
    glStencilOp(GL_KEEP, GL_KEEP, GL_REPLACE);
    attributes(kCorners, NULL);
    glUniform1f(glGetUniformLocation(p, "z"), -0.5f);
    glUniform4f(glGetUniformLocation(p, "k"), 0, 1, 0, 1);
    glDrawArrays(GL_TRIANGLES, 0, 3);
    glBindFramebuffer(GL_READ_FRAMEBUFFER, frames[0]);
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, frames[1]);
    glBlitFramebuffer(0, 0, SIDE, SIDE, 0, 0, SIDE, SIDE, (both ? GL_DEPTH_BUFFER_BIT : 0) | GL_STENCIL_BUFFER_BIT, GL_NEAREST);
    // the stencil shows where the triangle was, in one colour, and the depth in the other
    glBindFramebuffer(GL_FRAMEBUFFER, frames[1]);
    attributes(kWhole, NULL);
    glStencilOp(GL_KEEP, GL_KEEP, GL_KEEP);
    glStencilFunc(GL_EQUAL, 5, 255);
    glDepthFunc(GL_ALWAYS);
    glDepthMask(GL_FALSE);
    glUniform4f(glGetUniformLocation(p, "k"), 1, 1, 0, 1);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    glDisable(GL_STENCIL_TEST);
    glDepthFunc(GL_LESS);
    glUniform1f(glGetUniformLocation(p, "z"), 0);
    glUniform4f(glGetUniformLocation(p, "k"), 0, 0, 1, 1);
    glEnable(GL_BLEND);
    glBlendFunc(GL_ONE, GL_ONE);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    glDisable(GL_BLEND);
    glBindFramebuffer(GL_READ_FRAMEBUFFER, frames[1]);
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, gFrame);
    glBlitFramebuffer(0, 0, SIDE, SIDE, 0, 0, SIDE, SIDE, GL_COLOR_BUFFER_BIT, GL_NEAREST);
    glBindFramebuffer(GL_FRAMEBUFFER, gFrame);
}

static void samplesDeep(void) { deepSamples(YES); }
static void samplesStencil(void) { deepSamples(NO); }

static void points(void)
{
    program("attribute vec4 a; void main() { gl_Position = vec4(a.xy, 0, 1); gl_PointSize = 21.0; }",
            "precision mediump float; void main() { gl_FragColor = vec4(gl_PointCoord, 0, 1); }");
    attributes(kCorners, NULL);
    glDrawArrays(GL_POINTS, 0, 3);
}

/// A texture of a kind that the GPU or its driver may lack: what OpenGL ES says it has, a program takes without asking
static void sampled(GLenum format, int width, int height, GLsizei bytes)
{
    const GLuint p = program("attribute vec4 a; varying vec2 t; void main() { gl_Position = a; t = a.xy * 0.5 + 0.5; }",
                             "precision mediump float; varying vec2 t; uniform sampler2D s; void main() { gl_FragColor = texture2D(s, t); }");
    GLuint t;
    glGenTextures(1, &t);
    glBindTexture(GL_TEXTURE_2D, t);
    void *data = calloc(1, (size_t)bytes);
    memset(data, 0x5a, (size_t)bytes);
    if (format == GL_RGBA) glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, width, height, 0, GL_RGBA, GL_UNSIGNED_BYTE, data);
    else glCompressedTexImage2D(GL_TEXTURE_2D, 0, format, width, height, 0, bytes, data);
    free(data);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glUniform1i(glGetUniformLocation(p, "s"), 0);
    attributes(kWhole, NULL);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
}

static void etc2(void) { sampled(GL_COMPRESSED_RGBA8_ETC2_EAC, 16, 16, 256); }
static void pvrtc(void) { sampled(GL_COMPRESSED_RGBA_PVRTC_4BPPV1_IMG, 16, 16, 128); }
static void tooWide(void) { sampled(GL_RGBA, 8192, 16, 8192 * 16 * 4); }

static void old(void)
{
    glMatrixMode(GL_MODELVIEW);
    glLoadIdentity();
    glRotatef(30, 0, 0, 1);
    glEnableClientState(GL_VERTEX_ARRAY);
    glEnableClientState(GL_COLOR_ARRAY);
    glVertexPointer(2, GL_FLOAT, 0, kCorners);
    glColorPointer(4, GL_FLOAT, 0, kColours);
    glDrawArrays(GL_TRIANGLES, 0, 3);
}

/// Pixels that are left out by their alpha: leaves and fences of older games
static void oldAlpha(void)
{
    glEnable(GL_ALPHA_TEST);
    glAlphaFunc(GL_GREATER, 0.5f);
    glEnableClientState(GL_VERTEX_ARRAY);
    glEnableClientState(GL_COLOR_ARRAY);
    glVertexPointer(2, GL_FLOAT, 0, kWhole);
    glColorPointer(4, GL_FLOAT, 0, kFading);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
}

static void oldTexture(void)
{
    texture(16);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glEnable(GL_TEXTURE_2D);
    glTexEnvi(GL_TEXTURE_ENV, GL_TEXTURE_ENV_MODE, GL_MODULATE);
    glColor4f(1, 0.5f, 1, 1);
    glEnableClientState(GL_VERTEX_ARRAY);
    glEnableClientState(GL_TEXTURE_COORD_ARRAY);
    glVertexPointer(2, GL_FLOAT, 0, kWhole);
    glTexCoordPointer(2, GL_FLOAT, 0, kWhole);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
}

static void oldPoints(void)
{
    glEnable(GL_POINT_SMOOTH);
    glPointSize(21);
    glEnableClientState(GL_VERTEX_ARRAY);
    glVertexPointer(2, GL_FLOAT, 0, kCorners);
    glDrawArrays(GL_POINTS, 0, 3);
}

/// The eight functions of the alpha test, a strip for each, with alphas that go by steps: also those that are equal
static void oldAlphas(void)
{
    static const GLenum functions[8] = {GL_NEVER, GL_LESS, GL_EQUAL, GL_LEQUAL, GL_GREATER, GL_NOTEQUAL, GL_GEQUAL, GL_ALWAYS};
    glEnable(GL_ALPHA_TEST);
    glEnableClientState(GL_VERTEX_ARRAY);
    for (int row = 0; row < 8; row++) {
        glAlphaFunc(functions[row], 0.25f * (float)(row % 3 + 1));
        for (int step = 0; step < 5; step++) {
            const GLfloat x = -1 + 0.4f * (GLfloat)step, y = -1 + 0.25f * (GLfloat)row, corners[] = {x, y, x + 0.35f, y, x, y + 0.2f, x + 0.35f, y + 0.2f};
            glColor4f(1, (GLfloat)row / 8, 0, 0.25f * (GLfloat)step);
            glVertexPointer(2, GL_FLOAT, 0, corners);
            glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
        }
    }
}

/// Round points of several sizes that are blended, and of which the alpha test takes the soft edge away
static void oldSpots(void)
{
    static const GLfloat places[] = {-0.6f, -0.6f, 0.5f, -0.5f}, others[] = {-0.55f, 0.45f, 0.5f, 0.5f};
    glEnable(GL_POINT_SMOOTH);
    glEnable(GL_BLEND);
    glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
    glEnableClientState(GL_VERTEX_ARRAY);
    glColor4f(1, 0.8f, 0, 0.8f);
    glVertexPointer(2, GL_FLOAT, 0, places);
    glPointSize(17);
    glDrawArrays(GL_POINTS, 0, 2);
    glEnable(GL_ALPHA_TEST);
    glAlphaFunc(GL_GEQUAL, 0.7f);
    glVertexPointer(2, GL_FLOAT, 0, others);
    glPointSize(9.5f);
    glDrawArrays(GL_POINTS, 0, 2);
}

/// A picture and a depth and a stencil that are there already, behind what the alpha test leaves out: all three have to stay where a pixel is given up, also when the pass begins with
/// what an earlier one has left and its first draw goes over the whole of it
static void oldHoles(void)
{
    GLuint d;
    glGenRenderbuffers(1, &d);
    glBindRenderbuffer(GL_RENDERBUFFER, d);
    glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH24_STENCIL8, SIDE, SIDE);
    glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_RENDERBUFFER, d);
    glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_STENCIL_ATTACHMENT, GL_RENDERBUFFER, d);
    glBindRenderbuffer(GL_RENDERBUFFER, gPicture);
    glClear(GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT);
    glEnableClientState(GL_VERTEX_ARRAY);
    glVertexPointer(2, GL_FLOAT, 0, kCorners);
    glColor4f(0, 1, 0, 1);
    glDrawArrays(GL_TRIANGLES, 0, 3);
    glFinish();
    // over the whole picture, and nothing of it below three quarters
    glEnable(GL_ALPHA_TEST);
    glAlphaFunc(GL_GEQUAL, 0.75f);
    glEnableClientState(GL_COLOR_ARRAY);
    glVertexPointer(2, GL_FLOAT, 0, kWhole);
    glColorPointer(4, GL_FLOAT, 0, kFading);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    glFinish();
    // into the depth and the stencil alone
    glColorMask(GL_FALSE, GL_FALSE, GL_FALSE, GL_FALSE);
    glEnable(GL_DEPTH_TEST);
    glEnable(GL_STENCIL_TEST);
    glStencilFunc(GL_ALWAYS, 1, 255);
    glStencilOp(GL_KEEP, GL_KEEP, GL_REPLACE);
    glAlphaFunc(GL_LESS, 0.6f);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
    // what is behind that depth, and what has the stencil
    glDisable(GL_ALPHA_TEST);
    glDisableClientState(GL_COLOR_ARRAY);
    glStencilOp(GL_KEEP, GL_KEEP, GL_KEEP);
    glEnable(GL_BLEND);
    glBlendFunc(GL_ONE, GL_ONE);
    glStencilFunc(GL_EQUAL, 1, 255);
    glDisable(GL_DEPTH_TEST);
    glColor4f(0.3f, 0, 0, 1);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    glDisable(GL_STENCIL_TEST);
    glEnable(GL_DEPTH_TEST);
    glTranslatef(0, 0, -0.5f);
    glColor4f(0, 0, 0.5f, 1);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
}

static const GLfloat kFan[] = {0, 0, 0.9f, 0.05f, 0.6f, 0.7f, 0.03f, 0.9f, -0.8f, 0.5f, -0.7f, -0.6f, 0.2f, -0.9f};
static const GLfloat kFanColours[] = {1, 1, 1, 1, 1, 0, 0, 1, 0, 1, 0, 1, 0, 0, 1, 1, 1, 1, 0, 1, 0, 1, 1, 1, 1, 0, 1, 1};

/// Fans of triangles, for which Metal has no kind of primitive in its header: in order, by indices with one that starts anew, for several instances, and with one side of them left out
static void fans(void)
{
    program(kPlace, kColour);
    attributes(kFan, kFanColours);
    glViewport(0, 0, SIDE / 2, SIDE / 2);
    glDrawArrays(GL_TRIANGLE_FAN, 0, 7);
    static const GLushort order[] = {9, 0, 1, 2, 3, 0xffff, 0, 4, 5, 6};
    GLuint b;
    glGenBuffers(1, &b);
    glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, b);
    glBufferData(GL_ELEMENT_ARRAY_BUFFER, sizeof(order), order, GL_STATIC_DRAW);
    glEnable(GL_PRIMITIVE_RESTART_FIXED_INDEX);
    glViewport(SIDE / 2, 0, SIDE / 2, SIDE / 2);
    glDrawElements(GL_TRIANGLE_FAN, 9, GL_UNSIGNED_SHORT, (void *)2);
    glDisable(GL_PRIMITIVE_RESTART_FIXED_INDEX);
    glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, 0);
    glEnable(GL_CULL_FACE);
    glViewport(0, SIDE / 2, SIDE / 2, SIDE / 2);
    glDrawArrays(GL_TRIANGLE_FAN, 0, 7);
    glCullFace(GL_FRONT);
    glViewport(SIDE / 2, SIDE / 2, SIDE / 2, SIDE / 2);
    glDrawArrays(GL_TRIANGLE_FAN, 0, 7); // nothing
    glDisable(GL_CULL_FACE);
    // each triangle in the colour of its last vertex
    program("#version 300 es\nin vec4 a; in vec4 c; flat out vec4 k; void main() { gl_Position = vec4(a.xy * 0.4 + vec2(float(gl_InstanceID) - 0.5, 0), 0, 1); k = c; }",
            "#version 300 es\nprecision highp float; flat in vec4 k; out vec4 o; void main() { o = k; }");
    glDrawArraysInstanced(GL_TRIANGLE_FAN, 0, 7, 2);
}

/// Lines that end where they began (the V3D in software draws no lines)
static void loop(void)
{
    program(kPlace, kColour);
    attributes(kFan, kFanColours);
    glDrawArrays(GL_LINE_LOOP, 1, 6);
    static const GLushort order[] = {0, 2, 4};
    glDrawElements(GL_LINE_LOOP, 3, GL_UNSIGNED_SHORT, order);
}

/// Two planes of the program's own, of which one is switched on, and then both
static void planes(void)
{
    program("#extension GL_APPLE_clip_distance : require\nattribute vec4 a; attribute vec4 c; varying vec4 k;"
            "void main() { gl_Position = a; k = c; gl_ClipDistance[0] = a.x + 0.31; gl_ClipDistance[1] = 0.4 - a.y; }", kColour);
    attributes(kCorners, kColours);
    glEnable(GL_CLIP_DISTANCE0_APPLE);
    glDrawArrays(GL_TRIANGLES, 0, 3);
    glEnable(GL_CLIP_DISTANCE1_APPLE);
    glViewport(0, 0, SIDE / 2, SIDE / 2);
    glDrawArrays(GL_TRIANGLES, 0, 3);
}

/// The planes of OpenGL ES 1.1: the first and the last of six, then the last alone
static void oldPlanes(void)
{
    static const GLfloat first[] = {1, 0.5f, 0, 0.1f}, last[] = {0, -1, 0, 0.4f};
    glClipPlanef(GL_CLIP_PLANE0, first);
    glClipPlanef(GL_CLIP_PLANE5, last);
    glEnable(GL_CLIP_PLANE0);
    glEnable(GL_CLIP_PLANE5);
    glEnableClientState(GL_VERTEX_ARRAY);
    glVertexPointer(2, GL_FLOAT, 0, kWhole);
    glColor4f(1, 1, 0, 1);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    glDisable(GL_CLIP_PLANE0);
    glVertexPointer(2, GL_FLOAT, 0, kCorners);
    glColor4f(1, 0, 1, 1);
    glDrawArrays(GL_TRIANGLES, 0, 3);
}

/// An alpha test against numbers that no alpha has: they are kept to 0 and 1
static void oldFar(void)
{
    static const GLfloat other[] = {1, -1, 0, 1, 1, 1};
    glEnable(GL_ALPHA_TEST);
    glEnableClientState(GL_VERTEX_ARRAY);
    glVertexPointer(2, GL_FLOAT, 0, kCorners);
    glAlphaFunc(GL_GEQUAL, 2);
    glColor4f(1, 0, 0, 1);
    glDrawArrays(GL_TRIANGLES, 0, 3); // all of it
    glVertexPointer(2, GL_FLOAT, 0, other);
    glAlphaFunc(GL_GREATER, -3);
    glColor4f(0, 1, 0, 0);
    glDrawArrays(GL_TRIANGLES, 0, 3); // nothing
}

/// Textures of three channels, as most of an OpenGL ES program's are, with a part changed and smaller levels made; and one that is drawn into, whose alpha is 1 whatever is written
static void threeChannels(void)
{
    static const char *const place = "attribute vec4 a; varying vec2 t; void main() { gl_Position = a; t = a.xy * 0.5 + 0.5; }";
    GLubyte all[32 * 32 * 3], part[7 * 5 * 3];
    for (int i = 0; i < (int)sizeof(all); i++) {
        all[i] = (GLubyte)(i * 7 + i / 96 * 31);
    }
    for (int i = 0; i < (int)sizeof(part); i++) {
        part[i] = (GLubyte)(255 - i);
    }
    GLuint made[2], f;
    glGenTextures(2, made);
    glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
    for (int i = 0; i < 2; i++) {
        glBindTexture(GL_TEXTURE_2D, made[i]);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, i == 0 ? GL_NEAREST_MIPMAP_NEAREST : GL_NEAREST);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
        glTexImage2D(GL_TEXTURE_2D, 0, GL_RGB, 32, 32, 0, GL_RGB, GL_UNSIGNED_BYTE, i == 0 ? all : NULL);
    }
    glBindTexture(GL_TEXTURE_2D, made[0]);
    glTexSubImage2D(GL_TEXTURE_2D, 0, 3, 4, 7, 5, GL_RGB, GL_UNSIGNED_BYTE, part);
    glGenerateMipmap(GL_TEXTURE_2D);
    glGenFramebuffers(1, &f);
    glBindFramebuffer(GL_FRAMEBUFFER, f);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, made[1], 0);
    glViewport(0, 0, 32, 32);
    glClearColor(0.2f, 0.4f, 0.6f, 0);
    glClear(GL_COLOR_BUFFER_BIT);
    program(kPlace, "precision mediump float; varying vec4 k; void main() { gl_FragColor = vec4(k.r, 0.5, k.b, 0.25); }");
    attributes(kCorners, kColours);
    glDrawArrays(GL_TRIANGLES, 0, 3);
    glEnable(GL_BLEND); // by the alpha that is there: 1 where it was cleared to 0 and where 0.25 was written
    glBlendFunc(GL_DST_ALPHA, GL_ONE_MINUS_DST_ALPHA);
    glViewport(2, 2, 12, 28);
    glDrawArrays(GL_TRIANGLES, 0, 3);
    glDisable(GL_BLEND);
    glBindFramebuffer(GL_FRAMEBUFFER, gFrame);
    glViewport(0, 0, SIDE, SIDE);
    program(place, "precision mediump float; varying vec2 t; uniform sampler2D s; void main() { vec4 c = texture2D(s, t * 2.0); gl_FragColor = vec4(c.rgb * c.a, c.a); }");
    attributes(kWhole, NULL);
    glViewport(0, 0, SIDE, SIDE / 2);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    glViewport(0, SIDE / 2, SIDE / 4, SIDE / 4);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4); // from a smaller level
    glBindTexture(GL_TEXTURE_2D, made[1]);
    glViewport(SIDE / 2, SIDE / 2, SIDE / 2, SIDE / 2);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    GLubyte read[4];
    glBindFramebuffer(GL_FRAMEBUFFER, f);
    glReadPixels(31, 31, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, read);
    glBindFramebuffer(GL_FRAMEBUFFER, gFrame);
    glEnable(GL_SCISSOR_TEST);
    glScissor(SIDE / 4, SIDE / 2, 8, 8);
    glClearColor(read[3] == 255 ? 0 : 1, read[3] == 255 ? 1 : 0, 0, 1); // green if a program reads the alpha as 1
    glClear(GL_COLOR_BUFFER_BIT);
    glDisable(GL_SCISSOR_TEST);
}

/// Whole numbers of 32 bits that a function takes as floats: the GPU makes them so
static void wholes(void)
{
    static const GLint numbers[] = {2000000000, -1000000000, 3, 1, -2000000000, 500000000, 2, 1, 1000000000, 1500000000, 1, 1, 0, -2000000000, 4, 1};
    program(kPlace, "precision highp float; varying vec4 k; void main() { gl_FragColor = vec4(abs(k.xy) / 2147483648.0, k.z / 4.0, k.w); }");
    attributes(kWhole, NULL);
    glVertexAttribPointer(1, 4, GL_INT, GL_FALSE, 0, numbers);
    glEnableVertexAttribArray(1);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
}

/// What a vertex function gives, kept in a buffer and drawn from there (Apple's renderer binds that buffer behind Metal's 31 places)
static void feedback(void)
{
    static const char *const sources[] = {"#version 300 es\nin vec4 a; out vec4 w; void main() { w = a * 0.5; gl_Position = a; }",
                                          "#version 300 es\nprecision highp float; out vec4 o; void main() { o = vec4(1); }"}, *const kept = "w";
    GLuint p = glCreateProgram(), b;
    for (int i = 0; i < 2; i++) {
        GLuint s = glCreateShader(i == 0 ? GL_VERTEX_SHADER : GL_FRAGMENT_SHADER);
        glShaderSource(s, 1, &sources[i], NULL);
        glCompileShader(s);
        glAttachShader(p, s);
    }
    glBindAttribLocation(p, 0, "a");
    glTransformFeedbackVaryings(p, 1, &kept, GL_INTERLEAVED_ATTRIBS);
    glLinkProgram(p);
    glUseProgram(p);
    glGenBuffers(1, &b);
    glBindBufferBase(GL_TRANSFORM_FEEDBACK_BUFFER, 0, b);
    glBufferData(GL_TRANSFORM_FEEDBACK_BUFFER, 48, NULL, GL_DYNAMIC_READ);
    attributes(kCorners, NULL);
    glEnable(GL_RASTERIZER_DISCARD);
    glBeginTransformFeedback(GL_TRIANGLES);
    glDrawArrays(GL_TRIANGLES, 0, 3);
    glEndTransformFeedback();
    glDisable(GL_RASTERIZER_DISCARD);
    glBindBufferBase(GL_TRANSFORM_FEEDBACK_BUFFER, 0, 0);
    program(kPlace, kColour);
    glBindBuffer(GL_ARRAY_BUFFER, b);
    glVertexAttribPointer(0, 4, GL_FLOAT, GL_FALSE, 0, NULL);
    glVertexAttribPointer(1, 4, GL_FLOAT, GL_FALSE, 0, NULL);
    glEnableVertexAttribArray(1);
    glDrawArrays(GL_TRIANGLES, 0, 3);
    glBindBuffer(GL_ARRAY_BUFFER, 0);
}

/// The same with four results, each into a buffer of its own from an offset on, by a function that takes ten attributes from as many buffers and reads ten
/// blocks of uniforms, so that hardly a place is free; drawn with instances, behind an ordinary draw and before another, whose buffers have to be what they were
static void captures(void)
{
    char text[4096];
    int n = snprintf(text, sizeof(text), "#version 300 es\nout vec4 w0, w1, w2, w3; uniform vec4 u;");
    for (int i = 0; i < 10; i++) {
        n += snprintf(text + n, sizeof(text) - (size_t)n, "in vec4 a%d;", i);
    }
    for (int i = 0; i < 10; i++) {
        n += snprintf(text + n, sizeof(text) - (size_t)n, "layout(std140) uniform B%d { vec4 b%d; };", i, i);
    }
    snprintf(text + n, sizeof(text) - (size_t)n, "void main() { vec4 s = a2 + a3 + a4 + a5 + a6 + a7 + a8 + a9 + b0 + b1 + b2 + b3 + b4 + b5"
             " + b6 + b7 + b8 + b9 + u; w0 = vec4(a0.xy * (gl_InstanceID == 0 ? 0.9 : 0.5), 0, 1); w1 = a1 + s * 0.01; w2 = s; w3 = a0 + float(gl_VertexID); gl_Position = a0; }");
    const char *const sources[] = {text, "#version 300 es\nprecision highp float; out vec4 o; void main() { o = vec4(1); }"}, *const kept[] = {"w0", "w1", "w2", "w3"};
    program(kPlace, kColour);
    attributes(kCorners, kColours);
    glDrawArrays(GL_TRIANGLES, 0, 3);
    GLuint p = glCreateProgram(), out[4], in[10], blocks[10];
    for (int i = 0; i < 2; i++) {
        GLuint s = glCreateShader(i == 0 ? GL_VERTEX_SHADER : GL_FRAGMENT_SHADER);
        glShaderSource(s, 1, &sources[i], NULL);
        glCompileShader(s);
        glAttachShader(p, s);
    }
    for (GLuint i = 0; i < 10; i++) {
        char name[8];
        snprintf(name, sizeof(name), "a%u", i);
        glBindAttribLocation(p, i, name);
    }
    glTransformFeedbackVaryings(p, 4, kept, GL_SEPARATE_ATTRIBS);
    glLinkProgram(p);
    GLint linked = 0;
    glGetProgramiv(p, GL_LINK_STATUS, &linked);
    if (linked == 0) {
        glGetProgramInfoLog(p, sizeof(text), NULL, text);
        printf("captures: not linked: %s\n", text);
        exit(3);
    }
    glUseProgram(p);
    glUniform4f(glGetUniformLocation(p, "u"), 1, 2, 3, 4);
    glGenBuffers(4, out);
    glGenBuffers(10, in);
    glGenBuffers(10, blocks);
    for (GLuint i = 0; i < 10; i++) {
        const GLfloat b[4] = {(GLfloat)i, 1, 2, 3};
        char name[8];
        snprintf(name, sizeof(name), "B%u", i);
        glUniformBlockBinding(p, glGetUniformBlockIndex(p, name), i);
        glBindBufferBase(GL_UNIFORM_BUFFER, i, blocks[i]);
        glBufferData(GL_UNIFORM_BUFFER, sizeof(b), b, GL_STATIC_DRAW);
    }
    for (GLuint i = 0; i < 10; i++) {
        GLfloat a[3][4];
        for (int v = 0; v < 12; v++) {
            a[v / 4][v % 4] = i == 0 ? (v % 4 < 2 ? kCorners[v / 4 * 2 + v % 4] : (GLfloat)(v % 4 == 3)) : i == 1 ? (GLfloat)(v % 4 == v / 4) * 0.5f : (GLfloat)(i * 3 + (GLuint)v);
        }
        glBindBuffer(GL_ARRAY_BUFFER, in[i]);
        glBufferData(GL_ARRAY_BUFFER, sizeof(a), a, GL_STATIC_DRAW);
        glVertexAttribPointer(i, 4, GL_FLOAT, GL_FALSE, 0, NULL);
        glEnableVertexAttribArray(i);
    }
    for (GLuint i = 0; i < 4; i++) {
        glBindBuffer(GL_TRANSFORM_FEEDBACK_BUFFER, out[i]);
        glBufferData(GL_TRANSFORM_FEEDBACK_BUFFER, 512, NULL, GL_DYNAMIC_READ);
        glBindBufferRange(GL_TRANSFORM_FEEDBACK_BUFFER, i, out[i], 16 * (GLintptr)(i + 1), 256);
    }
    glEnable(GL_RASTERIZER_DISCARD);
    glBeginTransformFeedback(GL_TRIANGLES);
    glDrawArraysInstanced(GL_TRIANGLES, 0, 3, 2);
    glEndTransformFeedback();
    glDisable(GL_RASTERIZER_DISCARD);
    for (GLuint i = 0; i < 4; i++) {
        glBindBufferBase(GL_TRANSFORM_FEEDBACK_BUFFER, i, 0);
    }
    for (GLuint i = 0; i < 10; i++) {
        glDisableVertexAttribArray(i);
    }
    // both instances' triangles, in the captured colours
    program(kPlace, kColour);
    glBindBuffer(GL_ARRAY_BUFFER, out[0]);
    glVertexAttribPointer(0, 4, GL_FLOAT, GL_FALSE, 0, (void *)16);
    glEnableVertexAttribArray(0);
    glBindBuffer(GL_ARRAY_BUFFER, out[1]);
    glVertexAttribPointer(1, 4, GL_FLOAT, GL_FALSE, 0, (void *)32);
    glEnableVertexAttribArray(1);
    glDrawArrays(GL_TRIANGLES, 0, 6);
    glBindBuffer(GL_ARRAY_BUFFER, 0);
    // what was captured, for a look at the numbers
    for (GLuint i = 0; i < 4; i++) {
        glBindBuffer(GL_TRANSFORM_FEEDBACK_BUFFER, out[i]);
        const GLfloat *f = glMapBufferRange(GL_TRANSFORM_FEEDBACK_BUFFER, 16 * (GLintptr)(i + 1), 96, GL_MAP_READ_BIT);
        for (int v = 0; f != NULL && v < 6; v++) {
            printf("captured w%u %d: %g %g %g %g\n", i, v, (double)f[4 * v], (double)f[4 * v + 1], (double)f[4 * v + 2], (double)f[4 * v + 3]);
        }
        glUnmapBuffer(GL_TRANSFORM_FEEDBACK_BUFFER);
    }
}

static const struct { const char *name; void (*draw)(void); EAGLRenderingAPI api; BOOL layer; } kDrawings[] = {
    {"triangle", triangle, kEAGLRenderingAPIOpenGLES2, NO}, {"layer", triangle, kEAGLRenderingAPIOpenGLES2, YES}, {"textured", textured, kEAGLRenderingAPIOpenGLES2, NO},
    {"blended", blended, kEAGLRenderingAPIOpenGLES2, NO}, {"deep", deep, kEAGLRenderingAPIOpenGLES2, NO}, {"fetched", fetched, kEAGLRenderingAPIOpenGLES2, NO},
    {"points", points, kEAGLRenderingAPIOpenGLES2, NO}, {"instances", instances, kEAGLRenderingAPIOpenGLES3, NO}, {"samples", samples, kEAGLRenderingAPIOpenGLES3, NO},
    {"etc2", etc2, kEAGLRenderingAPIOpenGLES3, NO}, {"pvrtc", pvrtc, kEAGLRenderingAPIOpenGLES2, NO}, {"wide", tooWide, kEAGLRenderingAPIOpenGLES3, NO},
    {"old", old, kEAGLRenderingAPIOpenGLES1, NO}, {"old-alpha", oldAlpha, kEAGLRenderingAPIOpenGLES1, NO}, {"old-texture", oldTexture, kEAGLRenderingAPIOpenGLES1, NO},
    {"old-points", oldPoints, kEAGLRenderingAPIOpenGLES1, NO}, {"old-alphas", oldAlphas, kEAGLRenderingAPIOpenGLES1, NO}, {"old-spots", oldSpots, kEAGLRenderingAPIOpenGLES1, NO},
    {"old-holes", oldHoles, kEAGLRenderingAPIOpenGLES1, NO}, {"old-planes", oldPlanes, kEAGLRenderingAPIOpenGLES1, NO}, {"old-far", oldFar, kEAGLRenderingAPIOpenGLES1, NO},
    {"fans", fans, kEAGLRenderingAPIOpenGLES3, NO}, {"loop", loop, kEAGLRenderingAPIOpenGLES2, NO}, {"planes", planes, kEAGLRenderingAPIOpenGLES2, NO},
    {"rgb", threeChannels, kEAGLRenderingAPIOpenGLES2, NO}, {"wholes", wholes, kEAGLRenderingAPIOpenGLES3, NO}, {"feedback", feedback, kEAGLRenderingAPIOpenGLES3, NO}, {"captures", captures, kEAGLRenderingAPIOpenGLES3, NO},
    {"numbers", numbers, kEAGLRenderingAPIOpenGLES3, NO}, {"samples-deep", samplesDeep, kEAGLRenderingAPIOpenGLES3, NO}, {"samples-stencil", samplesStencil, kEAGLRenderingAPIOpenGLES3, NO},
};
enum { DRAWINGS = sizeof(kDrawings) / sizeof(*kDrawings) };

int main(int argc, char **argv)
{
    @autoreleasepool {
        setlinebuf(stdout);
        if (getenv("LIST") != NULL) {
            for (int i = 0; i < DRAWINGS; i++) puts(kDrawings[i].name);
            return 0;
        }
        int which = 0;
        while (argc == 3 && which < DRAWINGS && strcmp(argv[2], kDrawings[which].name) != 0) which++;
        if (argc != 3 || which == DRAWINGS) {
            fprintf(stderr, "drawings <folder> <name>\n");
            return 2;
        }
        NSString *name = MTLCreateSystemDefaultDevice().name;
        printf("device %s\n", name.UTF8String ?: "none");
        if (![name containsString:@"Broadcom"] && getenv("V3DREAL") == NULL) {
            return 98;
        }
        gContext = [[EAGLContext alloc] initWithAPI:kDrawings[which].api];
        if (gContext == nil || ![EAGLContext setCurrentContext:gContext]) {
            printf("no context\n");
            return 3;
        }
        printf("renderer %s, %s, %s\n", glGetString(GL_RENDERER), glGetString(GL_VENDOR), glGetString(GL_VERSION));
        printf("extensions %s\n", glGetString(GL_EXTENSIONS));
        glGenFramebuffers(1, &gFrame);
        glGenRenderbuffers(1, &gPicture);
        glBindFramebuffer(GL_FRAMEBUFFER, gFrame);
        glBindRenderbuffer(GL_RENDERBUFFER, gPicture);
        if (kDrawings[which].layer) {
            // (as UIKit does for a view of the class CAEAGLLayer)
            gLayer = [NSClassFromString(@"CAEAGLLayer") layer];
            gLayer.bounds = CGRectMake(0, 0, SIDE, SIDE);
            [(id<EAGLDrawable>)gLayer setDrawableProperties:@{kEAGLDrawablePropertyRetainedBacking : @NO, kEAGLDrawablePropertyColorFormat : kEAGLColorFormatRGBA8}];
            [CATransaction flush];
            if (![gContext renderbufferStorage:GL_RENDERBUFFER fromDrawable:(id<EAGLDrawable>)gLayer]) {
                printf("no picture of the layer's\n");
                return 4;
            }
        } else {
            glRenderbufferStorage(GL_RENDERBUFFER, GL_RGBA8_OES, SIDE, SIDE);
        }
        glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, gPicture);
        const GLenum whole = glCheckFramebufferStatus(GL_FRAMEBUFFER);
        printf("framebuffer 0x%x\n", whole);
        glViewport(0, 0, SIDE, SIDE);
        glClearColor(0.2f, 0.2f, 0.4f, 1);
        glClear(GL_COLOR_BUFFER_BIT);
        kDrawings[which].draw();
        static uint8_t pixels[SIDE * SIDE * 4];
        glPixelStorei(GL_PACK_ALIGNMENT, 1);
        glReadPixels(0, 0, SIDE, SIDE, GL_RGBA, GL_UNSIGNED_BYTE, pixels);
        const GLenum error = glGetError();
        BOOL shown = YES;
        if (kDrawings[which].layer) {
            glBindRenderbuffer(GL_RENDERBUFFER, gPicture);
            shown = [gContext presentRenderbuffer:GL_RENDERBUFFER];
            glClear(GL_COLOR_BUFFER_BIT); // the next picture, which the layer has to give
            glFinish();
            shown = shown && [gContext presentRenderbuffer:GL_RENDERBUFFER];
        }
        [[NSData dataWithBytes:pixels length:sizeof(pixels)] writeToFile:[NSString stringWithFormat:@"%s/%s.rgba", argv[1], argv[2]] atomically:NO];
        printf("%s: error 0x%x%s\n", argv[2], error, shown ? "" : ", not shown");
        [EAGLContext setCurrentContext:nil];
        return whole != GL_FRAMEBUFFER_COMPLETE || error != GL_NO_ERROR || !shown;
    }
}
