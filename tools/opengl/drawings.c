// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  drawings.c
//
//  drawings <folder> [<name>...]: small drawings through Apple's OpenGL, each into a picture of 64 x 64 that is read back and written to <folder>/<name>.rgba.
//  LIST=1 names them. A line for each: its name, and OpenGL's error if there is one. "old" ones are of OpenGL 2.1, the others of 4.1.
//
#define GL_SILENCE_DEPRECATION 1
#define GL_DO_NOT_WARN_IF_MULTI_GL_VERSION_HEADERS_INCLUDED 1
#include <OpenGL/OpenGL.h>
#include <OpenGL/gl.h>
#include <OpenGL/glext.h>
#include <OpenGL/gl3.h>
#include <OpenGL/gl3ext.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { SIDE = 64 };
static GLuint gPicture, gFrame, gArray;
static char gSaid[2000];

#pragma mark - What the drawings share

static GLuint shader(GLenum kind, const char *source)
{
    GLuint s = glCreateShader(kind);
    glShaderSource(s, 1, &source, NULL);
    glCompileShader(s);
    GLint good = 0;
    glGetShaderiv(s, GL_COMPILE_STATUS, &good);
    if (!good) {
        glGetShaderInfoLog(s, 900, NULL, gSaid + strlen(gSaid));
    }
    return s;
}

static GLuint linked(GLuint p)
{
    glLinkProgram(p);
    GLint good = 0;
    glGetProgramiv(p, GL_LINK_STATUS, &good);
    if (!good) {
        glGetProgramInfoLog(p, 900, NULL, gSaid + strlen(gSaid));
    }
    glUseProgram(p);
    return p;
}

static GLuint program(const char *vertex, const char *fragment)
{
    GLuint p = glCreateProgram();
    glAttachShader(p, shader(GL_VERTEX_SHADER, vertex));
    glAttachShader(p, shader(GL_FRAGMENT_SHADER, fragment));
    return linked(p);
}

static const char *kPlain = "#version 410 core\nlayout(location=0) in vec4 a; layout(location=1) in vec4 c; out vec4 k; void main() { gl_Position = a; k = c; }";
static const char *kColour = "#version 410 core\nin vec4 k; layout(location=0) out vec4 o; void main() { o = k; }";
static const char *kWhole = "#version 410 core\nout vec2 t; void main() { vec2 p = vec2(gl_VertexID & 1, gl_VertexID >> 1); t = p; gl_Position = vec4(p * 2 - 1, 0, 1); }";

static GLuint buffer(GLenum target, const void *bytes, size_t length)
{
    GLuint b;
    glGenBuffers(1, &b);
    glBindBuffer(target, b);
    glBufferData(target, (GLsizeiptr)length, bytes, GL_STATIC_DRAW);
    return b;
}

// a triangle of three colours, in attributes 0 and 1
static void triangle(void)
{
    static const float corners[] = {-0.9f, -0.9f, 0, 1, 1, 0, 0, 1, 0.9f, -0.8f, 0, 1, 0, 1, 0, 1, 0, 0.9f, 0, 1, 0, 0, 1, 1, 0.9f, 0.9f, 0, 1, 1, 1, 0, 1};
    buffer(GL_ARRAY_BUFFER, corners, sizeof(corners));
    glVertexAttribPointer(0, 4, GL_FLOAT, 0, 32, NULL);
    glVertexAttribPointer(1, 4, GL_FLOAT, 0, 32, (void *)16);
    glEnableVertexAttribArray(0);
    glEnableVertexAttribArray(1);
}

static GLuint texture(GLenum target, GLenum filter)
{
    GLuint t;
    glGenTextures(1, &t);
    glBindTexture(target, t);
    glTexParameteri(target, GL_TEXTURE_MIN_FILTER, (GLint)filter);
    glTexParameteri(target, GL_TEXTURE_MAG_FILTER, (GLint)filter);
    return t;
}

static unsigned char gTexels[SIDE * SIDE * 16];
static void fillTexels(void)
{
    for (unsigned i = 0; i < sizeof(gTexels); i++) {
        gTexels[i] = (unsigned char)(i * 37 + (i >> 5) * 11);
    }
}

static void image(GLenum inside, GLenum format, GLenum type, int side)
{
    glTexImage2D(GL_TEXTURE_2D, 0, (GLint)inside, side, side, 0, format, type, gTexels);
}

static void whole(void)
{
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
}

#pragma mark - OpenGL 2.1

static void corner3(void)
{
    glBegin(GL_TRIANGLES);
    glColor4f(1, 0, 0, 1); glTexCoord2f(0, 0); glNormal3f(0, 0, 1); glVertex3f(-0.9f, -0.9f, 0);
    glColor4f(0, 1, 0, 1); glTexCoord2f(1, 0); glNormal3f(0.7f, 0, 0.7f); glVertex3f(0.9f, -0.8f, 0.4f);
    glColor4f(0, 0, 1, 1); glTexCoord2f(0.5f, 1); glNormal3f(0, 0.7f, 0.7f); glVertex3f(0, 0.9f, -0.4f);
    glEnd();
}

static void quad(void)
{
    glBegin(GL_QUADS);
    glTexCoord2f(0, 0); glVertex2f(-0.9f, -0.9f); glTexCoord2f(1, 0); glVertex2f(0.9f, -0.9f);
    glTexCoord2f(1, 1); glVertex2f(0.9f, 0.9f); glTexCoord2f(0, 1); glVertex2f(-0.9f, 0.9f);
    glEnd();
}

static void oldTriangle(void) { corner3(); }
static void oldFlat(void) { glShadeModel(GL_FLAT); corner3(); }
static void oldQuads(void) { glColor3f(1, 0.5f, 0); quad(); glColor3f(0, 0.5f, 1); glRectf(-0.5f, -0.5f, 0.5f, 0.5f); }
static void oldArrays(void)
{
    static const float at[] = {-1, -1, 1, -1, 1, 1, -1, 1};
    static const unsigned char colour[] = {255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255}, order[] = {0, 1, 2, 3};
    glEnableClientState(GL_VERTEX_ARRAY); glEnableClientState(GL_COLOR_ARRAY);
    glVertexPointer(2, GL_FLOAT, 0, at); glColorPointer(4, GL_UNSIGNED_BYTE, 0, colour);
    glDrawElements(GL_QUADS, 4, GL_UNSIGNED_BYTE, order);
}
static void oldList(void) { GLuint l = glGenLists(1); glNewList(l, GL_COMPILE); corner3(); glEndList(); glCallList(l); glScalef(0.5f, 0.5f, 1); glCallList(l); }
static void oldLit(void)
{
    const float at[] = {0.5f, 0.5f, 1, 0}, colour[] = {1, 0.8f, 0.6f, 1};
    glEnable(GL_LIGHTING); glEnable(GL_LIGHT0); glEnable(GL_NORMALIZE);
    glLightfv(GL_LIGHT0, GL_POSITION, at); glMaterialfv(GL_FRONT_AND_BACK, GL_DIFFUSE, colour); glMaterialfv(GL_FRONT, GL_SPECULAR, colour); glMaterialf(GL_FRONT, GL_SHININESS, 20);
    corner3();
}
static void oldFog(void) { const float c[] = {0, 1, 1, 1}; glEnable(GL_FOG); glFogi(GL_FOG_MODE, GL_LINEAR); glFogf(GL_FOG_START, -0.5f); glFogf(GL_FOG_END, 0.5f); glFogfv(GL_FOG_COLOR, c); corner3(); }
static void oldAlphaTest(void) { texture(GL_TEXTURE_2D, GL_NEAREST); image(GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, 16); glEnable(GL_TEXTURE_2D); glEnable(GL_ALPHA_TEST); glAlphaFunc(GL_GREATER, 0.5f); quad(); }
static void oldTexture(void) { texture(GL_TEXTURE_2D, GL_LINEAR); image(GL_RGBA8, GL_BGRA, GL_UNSIGNED_INT_8_8_8_8_REV, 16); glEnable(GL_TEXTURE_2D); glColor3f(1, 1, 1); quad(); }
static void oldCombine(void)
{
    const float k[] = {0.5f, 0.2f, 0.9f, 1};
    texture(GL_TEXTURE_2D, GL_NEAREST); image(GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, 8); glEnable(GL_TEXTURE_2D);
    glTexEnvi(GL_TEXTURE_ENV, GL_TEXTURE_ENV_MODE, GL_COMBINE); glTexEnvi(GL_TEXTURE_ENV, GL_COMBINE_RGB, GL_INTERPOLATE); glTexEnvi(GL_TEXTURE_ENV, GL_SOURCE2_RGB, GL_CONSTANT);
    glTexEnvfv(GL_TEXTURE_ENV, GL_TEXTURE_ENV_COLOR, k); corner3();
}
static void oldTwoTextures(void)
{
    texture(GL_TEXTURE_2D, GL_NEAREST); image(GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, 8); glEnable(GL_TEXTURE_2D);
    glActiveTexture(GL_TEXTURE1); texture(GL_TEXTURE_2D, GL_LINEAR); image(GL_LUMINANCE8, GL_LUMINANCE, GL_UNSIGNED_BYTE, 16); glEnable(GL_TEXTURE_2D);
    glTexGeni(GL_S, GL_TEXTURE_GEN_MODE, GL_OBJECT_LINEAR); glTexGeni(GL_T, GL_TEXTURE_GEN_MODE, GL_SPHERE_MAP); glEnable(GL_TEXTURE_GEN_S); glEnable(GL_TEXTURE_GEN_T);
    corner3(); glActiveTexture(GL_TEXTURE0);
}
static void packed(GLenum inside, GLenum format, GLenum type) { texture(GL_TEXTURE_2D, GL_NEAREST); image(inside, format, type, 16); glEnable(GL_TEXTURE_2D); glColor3f(1, 1, 1); quad(); }
static void old1555(void) { packed(GL_RGB5_A1, GL_BGRA, GL_UNSIGNED_SHORT_1_5_5_5_REV); }
static void old565(void) { packed(GL_RGB8, GL_RGB, GL_UNSIGNED_SHORT_5_6_5); }
static void old4444(void) { packed(GL_RGBA4, GL_RGBA, GL_UNSIGNED_SHORT_4_4_4_4); }
static void old332(void) { packed(GL_R3_G3_B2, GL_RGB, GL_UNSIGNED_BYTE_3_3_2); }
static void oldRGB(void) { packed(GL_RGB8, GL_RGB, GL_UNSIGNED_BYTE); }
static void oldLuminance(void) { packed(GL_LUMINANCE8_ALPHA8, GL_LUMINANCE_ALPHA, GL_UNSIGNED_BYTE); }
static void old1010102(void) { packed(GL_RGB10_A2, GL_RGBA, GL_UNSIGNED_INT_2_10_10_10_REV); }
static void oldYUV(void) { packed(GL_RGB8, GL_YCBCR_422_APPLE, GL_UNSIGNED_SHORT_8_8_APPLE); }
static void oldRectangle(void) { texture(GL_TEXTURE_RECTANGLE_ARB, GL_LINEAR); glTexImage2D(GL_TEXTURE_RECTANGLE_ARB, 0, GL_RGBA8, 20, 12, 0, GL_RGBA, GL_UNSIGNED_BYTE, gTexels);
    glEnable(GL_TEXTURE_RECTANGLE_ARB); glColor3f(1, 1, 1); glMatrixMode(GL_TEXTURE); glScalef(20, 12, 1); quad(); }
static void oldLines(void) { glLineWidth(3); glEnable(GL_LINE_STIPPLE); glLineStipple(2, 0x3f3f); glBegin(GL_LINE_LOOP); glColor3f(1, 1, 0); glVertex2f(-0.8f, -0.8f); glVertex2f(0.8f, -0.6f); glColor3f(1, 0, 1); glVertex2f(0.1f, 0.8f); glEnd(); }
static void oldPoints(void) { glPointSize(9); glEnable(GL_POINT_SMOOTH); glEnable(GL_BLEND); glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA); glBegin(GL_POINTS); glColor3f(1, 1, 0); glVertex2f(-0.5f, -0.5f); glColor3f(0, 1, 1); glVertex2f(0.5f, 0.3f); glEnd(); }
static void oldPolygonStipple(void) { unsigned char m[128]; for (int i = 0; i < 128; i++) { m[i] = (i / 4) & 2 ? 0x33 : 0xcc; } glEnable(GL_POLYGON_STIPPLE); glPolygonStipple(m); corner3(); }
static void oldOutline(void) { glPolygonMode(GL_FRONT_AND_BACK, GL_LINE); corner3(); }
static void oldClipPlane(void) { const double p[] = {1, 0.5, 0, 0.1}; glEnable(GL_CLIP_PLANE0); glClipPlane(GL_CLIP_PLANE0, p); corner3(); }
static void oldLogic(void) { glColor3f(1, 1, 0); quad(); glEnable(GL_COLOR_LOGIC_OP); glLogicOp(GL_XOR); corner3(); }
static void oldPixels(void) { glRasterPos2f(-0.7f, -0.7f); glPixelZoom(2, 1.5f); glDrawPixels(16, 16, GL_RGBA, GL_UNSIGNED_BYTE, gTexels); glRasterPos2f(0.2f, 0.2f); glColor3f(1, 1, 1); glBitmap(32, 16, 0, 0, 0, 0, gTexels); }
static void oldCopy(void) { corner3(); texture(GL_TEXTURE_2D, GL_LINEAR); glCopyTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 0, 0, 32, 32, 0); glEnable(GL_TEXTURE_2D); glColor3f(1, 1, 1); glScalef(0.4f, 0.4f, 1); quad(); }
static void oldPrograms(void)
{
    const char *v = "!!ARBvp1.0\nMOV result.position, vertex.position; MUL result.color, vertex.color, {0.5, 1, 1, 1}; END", *f = "!!ARBfp1.0\nTEMP a; ADD a, fragment.color, {0.1, 0.2, 0, 0}; MOV result.color, a.brga; END";
    GLuint p[2]; glGenProgramsARB(2, p);
    glBindProgramARB(GL_VERTEX_PROGRAM_ARB, p[0]); glProgramStringARB(GL_VERTEX_PROGRAM_ARB, GL_PROGRAM_FORMAT_ASCII_ARB, (GLsizei)strlen(v), v); glEnable(GL_VERTEX_PROGRAM_ARB);
    glBindProgramARB(GL_FRAGMENT_PROGRAM_ARB, p[1]); glProgramStringARB(GL_FRAGMENT_PROGRAM_ARB, GL_PROGRAM_FORMAT_ASCII_ARB, (GLsizei)strlen(f), f); glEnable(GL_FRAGMENT_PROGRAM_ARB);
    corner3();
}
static void oldShader(void)
{
    GLuint p = program("#version 120\nvarying vec3 n; varying vec2 t; void main() { gl_Position = ftransform(); n = gl_NormalMatrix * gl_Normal; t = gl_MultiTexCoord0.xy; gl_FrontColor = gl_Color; }",
                       "#version 120\nvarying vec3 n; varying vec2 t; uniform sampler2D s; uniform float k[3]; void main() { gl_FragColor = texture2D(s, t) * k[1] + gl_Color * normalize(n).z * k[2]; }");
    const float k[] = {9, 0.5f, 0.5f};
    texture(GL_TEXTURE_2D, GL_NEAREST); image(GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, 8); glUniform1fv(glGetUniformLocation(p, "k"), 3, k);
    corner3(); glUseProgram(0);
}

#pragma mark - OpenGL 4.1

static void newTriangle(void) { program(kPlain, kColour); triangle(); glDrawArrays(GL_TRIANGLES, 0, 3); }
static void newIndices(void)
{
    static const unsigned char bytes[] = {0, 1, 2, 255, 1, 3, 2}; static const unsigned longs[] = {0, 2, 3};
    program(kPlain, kColour); triangle(); glEnable(GL_PRIMITIVE_RESTART); glPrimitiveRestartIndex(255);
    buffer(GL_ELEMENT_ARRAY_BUFFER, bytes, sizeof(bytes)); glDrawElements(GL_TRIANGLE_STRIP, 7, GL_UNSIGNED_BYTE, NULL);
    buffer(GL_ELEMENT_ARRAY_BUFFER, longs, sizeof(longs)); glDrawElementsBaseVertex(GL_LINE_LOOP, 3, GL_UNSIGNED_INT, NULL, 0);
}
static void newInstances(void)
{
    static const float shift[] = {-0.5f, 0, 0.5f, 0, 0, 0.5f};
    program("#version 410 core\nlayout(location=0) in vec4 a; layout(location=1) in vec4 c; layout(location=2) in vec2 s; out vec4 k; void main() { gl_Position = vec4(a.xy * 0.4 + s, 0, 1); k = c * (0.5 + 0.25 * gl_InstanceID); }", kColour);
    triangle(); buffer(GL_ARRAY_BUFFER, shift, sizeof(shift)); glVertexAttribPointer(2, 2, GL_FLOAT, 0, 0, NULL); glEnableVertexAttribArray(2); glVertexAttribDivisor(2, 1);
    glDrawArraysInstanced(GL_TRIANGLES, 0, 3, 3);
}
static void newUniforms(void)
{
    float block[64]; for (int i = 0; i < 64; i++) { block[i] = (float)i / 64; }
    GLuint p = program(kWhole, "#version 410 core\nin vec2 t; out vec4 o; layout(std140) uniform B { mat4 m; vec4 k[4]; }; uniform mat3 n; uniform ivec2 w; void main() { o = m * vec4(t, 0, 1) * 0.4 + k[w.y] * 0.3 + vec4(n[2], 0); }");
    const float n[9] = {0, 0, 0, 0, 0, 0, 0.1f, 0.2f, 0.3f}; buffer(GL_UNIFORM_BUFFER, block, sizeof(block)); GLint b; glGetIntegerv(GL_UNIFORM_BUFFER_BINDING, &b); glBindBufferBase(GL_UNIFORM_BUFFER, 3, (GLuint)b);
    glUniformBlockBinding(p, glGetUniformBlockIndex(p, "B"), 3); glUniformMatrix3fv(glGetUniformLocation(p, "n"), 1, 0, n); glUniform2i(glGetUniformLocation(p, "w"), 1, 2); whole();
}
static void newGeometry(void)
{
    GLuint p = glCreateProgram(); glAttachShader(p, shader(GL_VERTEX_SHADER, "#version 410 core\nlayout(location=0) in vec4 a; layout(location=1) in vec4 c; out vec4 v; void main() { gl_Position = a; v = c; }"));
    glAttachShader(p, shader(GL_GEOMETRY_SHADER, "#version 410 core\nlayout(points) in; layout(triangle_strip, max_vertices=4) out; in vec4 v[]; out vec4 k; void main() { for (int i = 0; i < 4; i++) { gl_Position = gl_in[0].gl_Position * 0.6 + vec4(i & 1, i >> 1, 0, 0) * 0.4; gl_Position.w = 1; k = v[0]; EmitVertex(); } EndPrimitive(); }"));
    glAttachShader(p, shader(GL_FRAGMENT_SHADER, kColour)); linked(p); triangle(); glDrawArrays(GL_POINTS, 0, 4);
}
static void newTessellation(void)
{
    GLuint p = glCreateProgram(); glAttachShader(p, shader(GL_VERTEX_SHADER, "#version 410 core\nlayout(location=0) in vec4 a; layout(location=1) in vec4 c; out vec4 v; void main() { gl_Position = a; v = c; }"));
    glAttachShader(p, shader(GL_TESS_CONTROL_SHADER, "#version 410 core\nlayout(vertices=3) out; in vec4 v[]; out vec4 w[]; void main() { gl_out[gl_InvocationID].gl_Position = gl_in[gl_InvocationID].gl_Position; w[gl_InvocationID] = v[gl_InvocationID]; gl_TessLevelInner[0] = 3; gl_TessLevelOuter[0] = gl_TessLevelOuter[1] = gl_TessLevelOuter[2] = 4; }"));
    glAttachShader(p, shader(GL_TESS_EVALUATION_SHADER, "#version 410 core\nlayout(triangles, equal_spacing, ccw) in; in vec4 w[]; out vec4 k; void main() { vec3 t = gl_TessCoord; gl_Position = vec4(normalize(t.x * gl_in[0].gl_Position.xyz + t.y * gl_in[1].gl_Position.xyz + t.z * gl_in[2].gl_Position.xyz + 0.001) * 0.9, 1); k = t.x * w[0] + t.y * w[1] + t.z * w[2]; }"));
    glAttachShader(p, shader(GL_FRAGMENT_SHADER, kColour)); linked(p); triangle(); glPatchParameteri(GL_PATCH_VERTICES, 3); glDrawArrays(GL_PATCHES, 0, 3);
}
static void newFeedback(void)
{
    GLuint p = glCreateProgram(), out; const char *kept[] = {"at", "k"};
    glAttachShader(p, shader(GL_VERTEX_SHADER, "#version 410 core\nlayout(location=0) in vec4 a; layout(location=1) in vec4 c; out vec4 at; out vec4 k; void main() { at = vec4(-a.x, a.y, 0, 1); k = c.gbra; gl_Position = a; }")); glAttachShader(p, shader(GL_FRAGMENT_SHADER, kColour));
    glTransformFeedbackVaryings(p, 2, kept, GL_INTERLEAVED_ATTRIBS); linked(p); triangle(); out = buffer(GL_TRANSFORM_FEEDBACK_BUFFER, NULL, 1024); glBindBufferBase(GL_TRANSFORM_FEEDBACK_BUFFER, 0, out);
    glEnable(GL_RASTERIZER_DISCARD); glBeginTransformFeedback(GL_TRIANGLES); glDrawArrays(GL_TRIANGLES, 0, 3); glEndTransformFeedback(); glDisable(GL_RASTERIZER_DISCARD);
    program(kPlain, kColour); glBindBuffer(GL_ARRAY_BUFFER, out); glVertexAttribPointer(0, 4, GL_FLOAT, 0, 32, NULL); glVertexAttribPointer(1, 4, GL_FLOAT, 0, 32, (void *)16); glDrawArrays(GL_TRIANGLES, 0, 3);
}
static void sampled(const char *kind, const char *how)
{
    char f[700]; snprintf(f, sizeof(f), "#version 410 core\nin vec2 t; out vec4 o; uniform %s s; void main() { o = %s; }", kind, how); program(kWhole, f); whole();
}
static void newMipmaps(void) { texture(GL_TEXTURE_2D, GL_LINEAR); image(GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, 64); glGenerateMipmap(GL_TEXTURE_2D); glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR_MIPMAP_LINEAR); sampled("sampler2D", "texture(s, t * 3)"); }
static void newArrayTexture(void) { texture(GL_TEXTURE_2D_ARRAY, GL_NEAREST); glTexImage3D(GL_TEXTURE_2D_ARRAY, 0, GL_RGBA8, 16, 16, 4, 0, GL_RGBA, GL_UNSIGNED_BYTE, gTexels); sampled("sampler2DArray", "texture(s, vec3(t, floor(t.x * 4)))"); }
static void newVolume(void) { texture(GL_TEXTURE_3D, GL_LINEAR); glTexImage3D(GL_TEXTURE_3D, 0, GL_RGBA8, 8, 8, 8, 0, GL_RGBA, GL_UNSIGNED_BYTE, gTexels); sampled("sampler3D", "texture(s, vec3(t, t.x))"); }
static void newCube(void) { texture(GL_TEXTURE_CUBE_MAP, GL_LINEAR); for (unsigned i = 0; i < 6; i++) { glTexImage2D(GL_TEXTURE_CUBE_MAP_POSITIVE_X + i, 0, GL_RGBA8, 8, 8, 0, GL_RGBA, GL_UNSIGNED_BYTE, gTexels + i * 256); } sampled("samplerCube", "texture(s, vec3(t * 2 - 1, 0.6))"); }
static void newWholeNumbers(void) { texture(GL_TEXTURE_2D, GL_NEAREST); image(GL_RGBA16UI, GL_RGBA_INTEGER, GL_UNSIGNED_SHORT, 16); sampled("usampler2D", "vec4(texelFetch(s, ivec2(t * 16), 0) >> 8u) / 255"); }
static void newHalves(void) { float *f = (float *)gTexels; for (int i = 0; i < 1024; i++) { f[i] = sinf((float)i) * 2; } texture(GL_TEXTURE_2D, GL_NEAREST); image(GL_RGBA16F, GL_RGBA, GL_FLOAT, 16); sampled("sampler2D", "textureLod(s, t, 0) * 0.5"); }
static void newBufferTexture(void) { GLuint b = buffer(GL_TEXTURE_BUFFER, gTexels, 4096), t; glGenTextures(1, &t); glBindTexture(GL_TEXTURE_BUFFER, t); glTexBuffer(GL_TEXTURE_BUFFER, GL_RGBA8, b); sampled("samplerBuffer", "texelFetch(s, int(t.x * 32) + 32 * int(t.y * 32))"); }
static void newSRGB(void) { texture(GL_TEXTURE_2D, GL_NEAREST); image(GL_SRGB8_ALPHA8, GL_RGBA, GL_UNSIGNED_BYTE, 16); sampled("sampler2D", "texture(s, t)"); }
static void newSwizzle(void) { const GLint w[] = {GL_BLUE, GL_ONE, GL_RED, GL_ALPHA}; texture(GL_TEXTURE_2D, GL_NEAREST); image(GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, 16); glTexParameteriv(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_RGBA, w); sampled("sampler2D", "textureOffset(s, t, ivec2(1, -1)) + textureGather(s, t) * 0.1"); }
static void newBC1(void) { texture(GL_TEXTURE_2D, GL_NEAREST); glCompressedTexImage2D(GL_TEXTURE_2D, 0, GL_COMPRESSED_RGBA_S3TC_DXT5_EXT, 16, 16, 0, 256, gTexels); sampled("sampler2D", "texture(s, t)"); }
static void newBorder(void) { const float c[] = {1, 0.5f, 0, 1}; texture(GL_TEXTURE_2D, GL_LINEAR); image(GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, 16); glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_BORDER); glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_MIRRORED_REPEAT); glTexParameterfv(GL_TEXTURE_2D, GL_TEXTURE_BORDER_COLOR, c); sampled("sampler2D", "texture(s, t * 2 - 0.5)"); }
static void newShadow(void)
{
    GLuint d = texture(GL_TEXTURE_2D, GL_LINEAR), f; glTexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT32F, 32, 32, 0, GL_DEPTH_COMPONENT, GL_FLOAT, NULL); glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_COMPARE_MODE, GL_COMPARE_REF_TO_TEXTURE);
    glGenFramebuffers(1, &f); glBindFramebuffer(GL_FRAMEBUFFER, f); glFramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_TEXTURE_2D, d, 0); glDrawBuffer(GL_NONE); glReadBuffer(GL_NONE);
    glViewport(0, 0, 32, 32); glEnable(GL_DEPTH_TEST); glClear(GL_DEPTH_BUFFER_BIT); program(kPlain, "#version 410 core\nvoid main() { }"); triangle(); glDrawArrays(GL_TRIANGLES, 0, 3);
    glDisable(GL_DEPTH_TEST); glBindFramebuffer(GL_FRAMEBUFFER, gFrame); glViewport(0, 0, SIDE, SIDE); sampled("sampler2DShadow", "vec4(texture(s, vec3(t, 0.7)), t, 1)");
}
static void newDepthStencil(void)
{
    GLuint r; glGenRenderbuffers(1, &r); glBindRenderbuffer(GL_RENDERBUFFER, r); glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH24_STENCIL8, SIDE, SIDE); glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_STENCIL_ATTACHMENT, GL_RENDERBUFFER, r);
    glClearStencil(1); glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT); glEnable(GL_STENCIL_TEST); glStencilOp(GL_KEEP, GL_KEEP, GL_INCR); glStencilFunc(GL_ALWAYS, 0, 255); program(kPlain, kColour); triangle(); glDrawArrays(GL_TRIANGLES, 0, 3);
    glStencilFunc(GL_EQUAL, 1, 255); program(kWhole, "#version 410 core\nin vec2 t; out vec4 o; void main() { o = vec4(t, 1, 1); }"); whole();
}
static void newTargets(void)
{
    GLuint f, t[2]; const GLenum both[] = {GL_COLOR_ATTACHMENT0, GL_COLOR_ATTACHMENT1}; glGenFramebuffers(1, &f); glBindFramebuffer(GL_FRAMEBUFFER, f);
    for (unsigned i = 0; i < 2; i++) { t[i] = texture(GL_TEXTURE_2D, GL_NEAREST); glTexImage2D(GL_TEXTURE_2D, 0, i ? GL_RGBA16F : GL_RG8, 32, 32, 0, GL_RGBA, GL_FLOAT, NULL); glFramebufferTexture2D(GL_FRAMEBUFFER, both[i], GL_TEXTURE_2D, t[i], 0); }
    glDrawBuffers(2, both); glViewport(0, 0, 32, 32); glClear(GL_COLOR_BUFFER_BIT); program(kPlain, "#version 410 core\nin vec4 k; layout(location=0) out vec4 a; layout(location=1) out vec4 b; void main() { a = k; b = k.brga * 0.5; }"); triangle();
    glEnablei(GL_BLEND, 1); glBlendFunc(GL_ONE, GL_ONE); glDrawArrays(GL_TRIANGLES, 0, 3); glDrawArrays(GL_TRIANGLES, 0, 3); glDisablei(GL_BLEND, 1);
    glBindFramebuffer(GL_FRAMEBUFFER, gFrame); glViewport(0, 0, SIDE, SIDE); GLuint p = program(kWhole, "#version 410 core\nin vec2 t; out vec4 o; uniform sampler2D a, b; void main() { o = t.x < 0.5 ? texture(a, t) : texture(b, t); }");
    glActiveTexture(GL_TEXTURE1); glBindTexture(GL_TEXTURE_2D, t[1]); glActiveTexture(GL_TEXTURE0); glBindTexture(GL_TEXTURE_2D, t[0]); glUniform1i(glGetUniformLocation(p, "b"), 1); whole();
}
static void newSamples(void)
{
    GLuint f, r; glGenFramebuffers(1, &f); glBindFramebuffer(GL_FRAMEBUFFER, f); glGenRenderbuffers(1, &r); glBindRenderbuffer(GL_RENDERBUFFER, r); glRenderbufferStorageMultisample(GL_RENDERBUFFER, 4, GL_RGBA8, SIDE, SIDE);
    glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, r); glClear(GL_COLOR_BUFFER_BIT); program(kPlain, kColour); triangle(); glDrawArrays(GL_TRIANGLES, 0, 3);
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, gFrame); glBlitFramebuffer(0, 0, SIDE, SIDE, 0, 0, SIDE, SIDE, GL_COLOR_BUFFER_BIT, GL_NEAREST); glBindFramebuffer(GL_FRAMEBUFFER, gFrame);
}
/// Depths and stencil values of four samples, copied as OpenGL has it into a picture of one sample or of four, and then looked at: green where the triangle was
/// drawn by its stencil, blue where it was in front by its depth
static void newSampledDepth(GLbitfield what, int samplesToo)
{
    GLuint f[2], r[4]; glGenFramebuffers(2, f); glGenRenderbuffers(4, r);
    for (unsigned i = 0; i < 2; i++) {
        const int samples = i == 0 || samplesToo ? 4 : 0;
        glBindFramebuffer(GL_FRAMEBUFFER, f[i]);
        glBindRenderbuffer(GL_RENDERBUFFER, r[i]); glRenderbufferStorageMultisample(GL_RENDERBUFFER, samples, GL_RGBA8, SIDE, SIDE); glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, r[i]);
        glBindRenderbuffer(GL_RENDERBUFFER, r[2 + i]); glRenderbufferStorageMultisample(GL_RENDERBUFFER, samples, GL_DEPTH24_STENCIL8, SIDE, SIDE); glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_STENCIL_ATTACHMENT, GL_RENDERBUFFER, r[2 + i]);
        glClearStencil(i == 0 ? 3 : 7); glClearDepth(i == 0 ? 1 : 0.25f); glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT);
    }
    glBindFramebuffer(GL_FRAMEBUFFER, f[0]); glEnable(GL_DEPTH_TEST); glEnable(GL_STENCIL_TEST); glStencilOp(GL_KEEP, GL_KEEP, GL_INCR); glStencilFunc(GL_ALWAYS, 0, 255); program(kPlain, kColour); triangle(); glDrawArrays(GL_TRIANGLES, 0, 3);
    glBindFramebuffer(GL_READ_FRAMEBUFFER, f[0]); glBindFramebuffer(GL_DRAW_FRAMEBUFFER, f[1]); glBlitFramebuffer(0, 0, SIDE, SIDE, 0, 0, SIDE, SIDE, what, GL_NEAREST);
    glBindFramebuffer(GL_FRAMEBUFFER, f[1]); glStencilOp(GL_KEEP, GL_KEEP, GL_KEEP); glDepthMask(GL_FALSE); GLuint p = program("#version 410 core\nuniform float z; void main() { gl_Position = vec4(vec2(gl_VertexID & 1, gl_VertexID >> 1) * 2 - 1, z, 1); }", "#version 410 core\nuniform vec4 c; layout(location=0) out vec4 o; void main() { o = c; }");
    glEnable(GL_BLEND); glBlendFunc(GL_ONE, GL_ONE); glDisable(GL_DEPTH_TEST);
    for (GLint value = 3; value < 8; value++) { glStencilFunc(GL_EQUAL, value, 255); glUniform4f(glGetUniformLocation(p, "c"), 0, (GLfloat)(value - 2) / 6, 0, 0); whole(); }
    glDisable(GL_STENCIL_TEST); glEnable(GL_DEPTH_TEST); glUniform1f(glGetUniformLocation(p, "z"), 0.2f); glUniform4f(glGetUniformLocation(p, "c"), 0, 0, 0.7f, 0); whole();
    glDisable(GL_DEPTH_TEST); glBindFramebuffer(GL_READ_FRAMEBUFFER, f[1]); glBindFramebuffer(GL_DRAW_FRAMEBUFFER, gFrame); glBlitFramebuffer(0, 0, SIDE, SIDE, 0, 0, SIDE, SIDE, GL_COLOR_BUFFER_BIT, GL_NEAREST); glBindFramebuffer(GL_FRAMEBUFFER, gFrame);
}
static void newSampleStencil(void) { newSampledDepth(GL_STENCIL_BUFFER_BIT, 0); }
static void newSampleDepth(void) { newSampledDepth(GL_DEPTH_BUFFER_BIT, 0); }
static void newSampleBoth(void) { newSampledDepth(GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT, 0); }
static void newSamplesKept(void) { newSampledDepth(GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT, 1); }
static void newCoverage(void) { glEnable(GL_SAMPLE_COVERAGE); glSampleCoverage(0.25f, GL_TRUE); newSamples(); }
/// Four samples a pixel that OpenGL is told not to use (GL_MULTISAMPLE off), after which the settings that go with samples count for nothing
static void newSamplesOff(void) { glDisable(GL_MULTISAMPLE); newSamples(); }
static void newCoverageOff(void) { glDisable(GL_MULTISAMPLE); newCoverage(); }
static void newAlphaCoverageOff(void) { glDisable(GL_MULTISAMPLE); glEnable(GL_SAMPLE_ALPHA_TO_COVERAGE); newSamples(); }
static void newSampleTexture(void)
{
    GLuint f, t; glGenFramebuffers(1, &f); glBindFramebuffer(GL_FRAMEBUFFER, f); glGenTextures(1, &t); glBindTexture(GL_TEXTURE_2D_MULTISAMPLE, t); glTexImage2DMultisample(GL_TEXTURE_2D_MULTISAMPLE, 4, GL_RGBA8, SIDE, SIDE, 1);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D_MULTISAMPLE, t, 0); glClear(GL_COLOR_BUFFER_BIT); program(kPlain, kColour); triangle(); glDrawArrays(GL_TRIANGLES, 0, 3);
    glBindFramebuffer(GL_FRAMEBUFFER, gFrame); sampled("sampler2DMS", "(texelFetch(s, ivec2(gl_FragCoord), 0) + texelFetch(s, ivec2(gl_FragCoord), 3)) / 2");
}
static void newStretch(void)
{
    newTriangle(); GLuint f, t = texture(GL_TEXTURE_2D, GL_NEAREST); glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 32, 32, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL); glGenFramebuffers(1, &f); glBindFramebuffer(GL_DRAW_FRAMEBUFFER, f); glFramebufferTexture2D(GL_DRAW_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, t, 0);
    glBlitFramebuffer(0, 0, 64, 64, 32, 0, 0, 32, GL_COLOR_BUFFER_BIT, GL_LINEAR); glBindFramebuffer(GL_READ_FRAMEBUFFER, f); glBindFramebuffer(GL_DRAW_FRAMEBUFFER, gFrame); glBlitFramebuffer(0, 0, 32, 32, 8, 8, 56, 56, GL_COLOR_BUFFER_BIT, GL_NEAREST); glBindFramebuffer(GL_FRAMEBUFFER, gFrame);
}
static void newLayers(void)
{
    GLuint f, t = texture(GL_TEXTURE_2D_ARRAY, GL_NEAREST), p = glCreateProgram(); glTexImage3D(GL_TEXTURE_2D_ARRAY, 0, GL_RGBA8, 32, 32, 3, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL); glGenFramebuffers(1, &f); glBindFramebuffer(GL_FRAMEBUFFER, f); glFramebufferTexture(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, t, 0);
    glViewport(0, 0, 32, 32); glClear(GL_COLOR_BUFFER_BIT); glAttachShader(p, shader(GL_VERTEX_SHADER, "#version 410 core\nlayout(location=0) in vec4 a; layout(location=1) in vec4 c; out vec4 v; void main() { gl_Position = a; v = c; }")); glAttachShader(p, shader(GL_FRAGMENT_SHADER, kColour));
    glAttachShader(p, shader(GL_GEOMETRY_SHADER, "#version 410 core\nlayout(triangles, invocations=3) in; layout(triangle_strip, max_vertices=3) out; in vec4 v[]; out vec4 k; void main() { for (int i = 0; i < 3; i++) { gl_Layer = gl_InvocationID; gl_Position = gl_in[i].gl_Position; k = v[(i + gl_InvocationID) % 3]; EmitVertex(); } EndPrimitive(); }"));
    linked(p); triangle(); glDrawArrays(GL_TRIANGLES, 0, 3); glBindFramebuffer(GL_FRAMEBUFFER, gFrame); glViewport(0, 0, SIDE, SIDE); glBindTexture(GL_TEXTURE_2D_ARRAY, t); sampled("sampler2DArray", "texture(s, vec3(t, floor(t.y * 3)))");
}
static void newClipDistance(void) { program("#version 410 core\nlayout(location=0) in vec4 a; layout(location=1) in vec4 c; out vec4 k; out float gl_ClipDistance[2]; void main() { gl_Position = a; k = c; gl_ClipDistance[0] = a.x + 0.3; gl_ClipDistance[1] = 0.4 - a.y; }", kColour); triangle(); glEnable(GL_CLIP_DISTANCE0); glEnable(GL_CLIP_DISTANCE1); glDrawArrays(GL_TRIANGLES, 0, 3); }
static void newQueries(void)
{
    GLuint q[2], n = 0; GLuint64 time = 0; glGenQueries(2, q); program(kPlain, kColour); triangle(); glBeginQuery(GL_SAMPLES_PASSED, q[0]); glBeginQuery(GL_TIME_ELAPSED, q[1]); glDrawArrays(GL_TRIANGLES, 0, 3); glEndQuery(GL_SAMPLES_PASSED); glEndQuery(GL_TIME_ELAPSED);
    glBeginConditionalRender(q[0], GL_QUERY_WAIT); glDrawArrays(GL_TRIANGLES, 1, 3); glEndConditionalRender(); glGetQueryObjectuiv(q[0], GL_QUERY_RESULT, &n); glGetQueryObjectui64v(q[1], GL_QUERY_RESULT, &time); fprintf(stderr, "samples %u, time %s\n", n, time > 0 ? "passed" : "none");
}
static void newMapped(void)
{
    program(kPlain, kColour); triangle(); float *m = glMapBufferRange(GL_ARRAY_BUFFER, 32, 32, GL_MAP_WRITE_BIT | GL_MAP_UNSYNCHRONIZED_BIT); if (m) { m[0] = 0.3f; m[5] = 0; m[6] = 1; } glUnmapBuffer(GL_ARRAY_BUFFER); glDrawArrays(GL_TRIANGLES, 0, 3);
    GLuint b = buffer(GL_PIXEL_PACK_BUFFER, NULL, 16384); glReadPixels(0, 0, 32, 32, GL_BGRA, GL_UNSIGNED_INT_8_8_8_8_REV, NULL); glBindBuffer(GL_PIXEL_PACK_BUFFER, 0); glBindBuffer(GL_PIXEL_UNPACK_BUFFER, b);
    texture(GL_TEXTURE_2D, GL_NEAREST); glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 32, 32, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL); glBindBuffer(GL_PIXEL_UNPACK_BUFFER, 0); glViewport(32, 32, 32, 32); sampled("sampler2D", "texture(s, t)"); glViewport(0, 0, SIDE, SIDE);
}
static void newPointSprites(void) { program("#version 410 core\nlayout(location=0) in vec4 a; layout(location=1) in vec4 c; out vec4 k; void main() { gl_Position = a * vec4(0.7, 0.7, 1, 1); k = c; gl_PointSize = 12; }", "#version 410 core\nin vec4 k; out vec4 o; void main() { if (length(gl_PointCoord - 0.5) > 0.5) discard; o = k * vec4(gl_PointCoord, 1, 1); }"); triangle(); glEnable(GL_PROGRAM_POINT_SIZE); glDrawArrays(GL_POINTS, 0, 4); }
static void newFormats(void)
{
    static const signed char s[] = {-100, -100, 0, 127, 100, -90, 0, 127, 0, 110, 0, 127}; static const unsigned c[] = {0x3ff | 3u << 30, 0x3ff << 10 | 3u << 30, 0x3ff << 20 | 3u << 30};
    program(kPlain, kColour); buffer(GL_ARRAY_BUFFER, s, sizeof(s)); glVertexAttribPointer(0, 4, GL_BYTE, 1, 0, NULL); glEnableVertexAttribArray(0); buffer(GL_ARRAY_BUFFER, c, sizeof(c)); glVertexAttribPointer(1, 4, GL_UNSIGNED_INT_2_10_10_10_REV, 1, 0, NULL); glEnableVertexAttribArray(1); glDrawArrays(GL_TRIANGLES, 0, 3);
}
static void newDualBlend(void) { program(kPlain, kColour); triangle(); glDrawArrays(GL_TRIANGLES, 0, 3); GLuint p = glCreateProgram(); glAttachShader(p, shader(GL_VERTEX_SHADER, kWhole)); glAttachShader(p, shader(GL_FRAGMENT_SHADER, "#version 410 core\nin vec2 t; out vec4 a; out vec4 b; void main() { a = vec4(t, 0, 1) * 0.5; b = vec4(t.yx, 1, 1); }")); glBindFragDataLocationIndexed(p, 0, 0, "a"); glBindFragDataLocationIndexed(p, 0, 1, "b"); linked(p); glEnable(GL_BLEND); glBlendFunc(GL_ONE, GL_SRC1_COLOR); whole(); }
static void newMath(void) { program(kWhole, "#version 410 core\nin vec2 t; out vec4 o; vec3 turn(vec3 v, float a) { mat3 m = mat3(cos(a), sin(a), 0, -sin(a), cos(a), 0, 0, 0, 1); return inverse(m) * v; } void main() { float d = 0; for (int i = 0; i < 8; i++) { d += fract(sin(t.x * i) * 7) / 8; } uvec2 b = uvec2(t * 255); o = vec4(turn(vec3(t, d), 0.5) + fwidth(t.x) * 9, 1); o.g += float(bitCount(b.x ^ b.y)) / 40; o.b = mix(o.b, uintBitsToFloat(floatBitsToUint(t.y) ^ 0x400000u), 0.5); }"); whole(); }

static const struct Drawing { const char *name; void (*draw)(void); } kDrawings[] = {
    {"old-triangle", oldTriangle}, {"old-flat", oldFlat}, {"old-quads", oldQuads}, {"old-arrays", oldArrays}, {"old-list", oldList}, {"old-lit", oldLit}, {"old-fog", oldFog}, {"old-alphatest", oldAlphaTest},
    {"old-texture", oldTexture}, {"old-combine", oldCombine}, {"old-twotextures", oldTwoTextures}, {"old-1555", old1555}, {"old-565", old565}, {"old-4444", old4444}, {"old-332", old332}, {"old-rgb", oldRGB},
    {"old-luminance", oldLuminance}, {"old-1010102", old1010102}, {"old-yuv", oldYUV}, {"old-rectangle", oldRectangle}, {"old-lines", oldLines}, {"old-points", oldPoints}, {"old-polygonstipple", oldPolygonStipple},
    {"old-outline", oldOutline}, {"old-clipplane", oldClipPlane}, {"old-logic", oldLogic}, {"old-pixels", oldPixels}, {"old-copy", oldCopy}, {"old-programs", oldPrograms}, {"old-shader", oldShader},
    {"triangle", newTriangle}, {"indices", newIndices}, {"instances", newInstances}, {"uniforms", newUniforms}, {"geometry", newGeometry}, {"tessellation", newTessellation}, {"feedback", newFeedback}, {"mipmaps", newMipmaps},
    {"arraytexture", newArrayTexture}, {"volume", newVolume}, {"cube", newCube}, {"wholenumbers", newWholeNumbers}, {"halves", newHalves}, {"buffertexture", newBufferTexture}, {"srgb", newSRGB}, {"swizzle", newSwizzle},
    {"bc3", newBC1}, {"border", newBorder}, {"shadow", newShadow}, {"depthstencil", newDepthStencil}, {"targets", newTargets}, {"samples", newSamples}, {"coverage", newCoverage}, {"sampletexture", newSampleTexture}, {"stretch", newStretch}, {"layers", newLayers},
    {"clipdistance", newClipDistance}, {"queries", newQueries}, {"mapped", newMapped}, {"pointsprites", newPointSprites}, {"formats", newFormats}, {"dualblend", newDualBlend}, {"math", newMath},
    {"samplesoff", newSamplesOff}, {"coverageoff", newCoverageOff}, {"alphacoverageoff", newAlphaCoverageOff},
    {"samplestencil", newSampleStencil}, {"sampledepth", newSampleDepth}, {"sampleboth", newSampleBoth}, {"sampleskept", newSamplesKept},
};

static int draw(const char *folder, const struct Drawing *d)
{
    const int old = strncmp(d->name, "old-", 4) == 0;
    const CGLPixelFormatAttribute wanted[] = {kCGLPFAAccelerated, kCGLPFAAllowOfflineRenderers, kCGLPFAColorSize, 24, kCGLPFAOpenGLProfile, old ? (CGLPixelFormatAttribute)kCGLOGLPVersion_Legacy : (CGLPixelFormatAttribute)kCGLOGLPVersion_GL4_Core, 0};
    CGLPixelFormatObj format = NULL;
    CGLContextObj context = NULL;
    GLint n = 0;
    CGLError e = CGLChoosePixelFormat(wanted + (getenv("ANYRENDERER") != NULL), &format, &n); // (then without the first: the CPU may draw too)
    if (e != 0 || format == NULL || (e = CGLCreateContext(format, NULL, &context)) != 0) {
        printf("%s: no context: %s\n", d->name, CGLErrorString(e));
        return 1;
    }
    CGLSetCurrentContext(context);
    static int told;
    if (!told++) {
        fprintf(stderr, "renderer %s, version %s\n", glGetString(GL_RENDERER), glGetString(GL_VERSION));
    }
    gSaid[0] = 0;
    fillTexels();
    glGenFramebuffers(1, &gFrame);
    glBindFramebuffer(GL_FRAMEBUFFER, gFrame);
    glGenTextures(1, &gPicture);
    glBindTexture(GL_TEXTURE_2D, gPicture);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, SIDE, SIDE, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, gPicture, 0);
    glBindTexture(GL_TEXTURE_2D, 0);
    if (!old) {
        glGenVertexArrays(1, &gArray);
        glBindVertexArray(gArray);
    }
    glViewport(0, 0, SIDE, SIDE);
    glClearColor(0.1f, 0.1f, 0.2f, 1);
    glClear(GL_COLOR_BUFFER_BIT);
    d->draw();
    static unsigned char pixels[SIDE * SIDE * 4];
    memset(pixels, 0, sizeof(pixels));
    glReadPixels(0, 0, SIDE, SIDE, GL_RGBA, GL_UNSIGNED_BYTE, pixels);
    const GLenum error = glGetError();
    const GLenum complete = glCheckFramebufferStatus(GL_FRAMEBUFFER);
    glFinish();
    char path[1200];
    snprintf(path, sizeof(path), "%s/%s.rgba", folder, d->name);
    FILE *f = fopen(path, "wb");
    if (f != NULL) {
        fwrite(pixels, 1, sizeof(pixels), f);
        fclose(f);
    }
    printf("%s:%s%s", d->name, error == 0 && complete == GL_FRAMEBUFFER_COMPLETE && gSaid[0] == 0 ? " drawn" : " WRONG", gSaid[0] ? " " : "");
    if (error != 0) {
        printf(" error %x", error);
    }
    printf("%s\n", gSaid);
    fflush(stdout);
    CGLSetCurrentContext(NULL);
    CGLDestroyContext(context);
    CGLDestroyPixelFormat(format);
    return error != 0 || gSaid[0] != 0;
}

int main(int argc, char **argv)
{
    int bad = 0;
    for (size_t i = 0; i < sizeof(kDrawings) / sizeof(kDrawings[0]); i++) {
        if (getenv("LIST")) {
            puts(kDrawings[i].name);
            continue;
        }
        int wanted = argc == 2;
        for (int k = 2; k < argc; k++) {
            wanted |= strcmp(argv[k], kDrawings[i].name) == 0;
        }
        if (wanted) {
            bad += draw(argv[1], &kDrawings[i]);
        }
    }
    return bad != 0;
}
