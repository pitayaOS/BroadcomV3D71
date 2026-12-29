// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  bench.m
//
//  bench [--seconds <n>] [--size <width>x<height>] [--screen] [--as <user's number>] [--hours <h>] [--save <folder>] [--list] [<scene>...]
//  A benchmark and an endurance test for OpenGL, the same for every Mac: frames a second for a few scenes, each of which leans on another part of a
//  GPU and its driver. Without --screen they are drawn into a renderbuffer, with it into a window, whose frames WindowServer then puts on the screen; there it is looked at too.
//  With --as a program of root's becomes one of that user's for good, after its window is there and before OpenGL comes: a window is opened by the program's own user (macOS in QEMU,
//  where nobody is logged in).
//  What a frame looks like depends on its number alone (0 to 63, over and over). Two frames of each scene are read back at its start and drawn again at
//  its end: other pixels are a fault. With --hours the scenes take turns until the time is over, and each round is compared with the first.
//  The last line is the verdict; exit 0 if it is GOOD. On a V3D whose kext refuses or fails a job meanwhile, anybody's, it ends with exit 3 and tells no frames a second: OpenGL
//  says nothing of it, and a GPU that draws nothing is very fast.
//
#import <dlfcn.h>
#import <Cocoa/Cocoa.h>
#import <OpenGL/OpenGL.h>
#import <OpenGL/gl3.h>
#import <OpenGL/gl3ext.h>
#import <IOKit/IOKitLib.h>
#import <mach/mach.h>
#import <time.h>

// of the old OpenGL, which gl3.h leaves out
extern void glBegin(GLenum mode); extern void glEnd(void); extern void glVertex3f(GLfloat x, GLfloat y, GLfloat z); extern void glNormal3f(GLfloat x, GLfloat y, GLfloat z);
extern void glColor3f(GLfloat r, GLfloat g, GLfloat b); extern void glMatrixMode(GLenum mode); extern void glLoadIdentity(void); extern void glRotatef(GLfloat a, GLfloat x, GLfloat y, GLfloat z);
extern void glScalef(GLfloat x, GLfloat y, GLfloat z); extern void glLightfv(GLenum light, GLenum name, const GLfloat *v);
enum { OLD_LIGHTING = 0x0B50, OLD_LIGHT0 = 0x4000, OLD_POSITION = 0x1203, OLD_COLOR_MATERIAL = 0x0B57, OLD_NORMALIZE = 0x0BA1, OLD_MODELVIEW = 0x1700 };

enum { FRAMES = 64, GRID = 256, SPRITES = 400, DRAWS = 1500, STREAMED = 60000 };
static int gWide = 1280, gHigh = 720;
static GLuint gTarget, gProgram, gSecond, gTextures[2], gFrames[2], gBuffers[3];

static double now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) * 1e-9; }

static GLuint program(const char *vertex, const char *fragment)
{
    const char *sources[2] = {vertex, fragment}; const GLenum kinds[2] = {GL_VERTEX_SHADER, GL_FRAGMENT_SHADER}; GLuint p = glCreateProgram(); GLint good = 0; char said[2000] = "";
    for (int i = 0; i < 2; i++) {
        GLuint s = glCreateShader(kinds[i]);
        glShaderSource(s, 1, &sources[i], NULL); glCompileShader(s); glGetShaderiv(s, GL_COMPILE_STATUS, &good);
        if (!good) { glGetShaderInfoLog(s, sizeof(said), NULL, said); printf("a shader does not compile: %s\n", said); exit(2); }
        glAttachShader(p, s); glDeleteShader(s);
    }
    glLinkProgram(p); glGetProgramiv(p, GL_LINK_STATUS, &good);
    if (!good) { glGetProgramInfoLog(p, sizeof(said), NULL, said); printf("a program does not link: %s\n", said); exit(2); }
    return p;
}
/// Of our kext: the jobs that it did not run, or that failed, since the start of macOS; LONG_MAX if the GPU does not work now, 0 for another GPU
static long lost(void)
{
    const io_service_t kext = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("BroadcomV3D71Accelerator")); if (kext == IO_OBJECT_NULL) return 0;
    NSDictionary *said = CFBridgingRelease(IORegistryEntryCreateCFProperty(kext, CFSTR("PerformanceStatistics"), kCFAllocatorDefault, 0)); IOObjectRelease(kext);
    if (![said isKindOfClass:NSDictionary.class] || said[@"V3DWorks"] == nil) return 0;
    return [said[@"V3DWorks"] longValue] == 0 ? LONG_MAX : [said[@"V3DRefusedJobs"] longValue] + [said[@"V3DFailedJobs"] longValue];
}
static GLint place(GLuint p, const char *name) { return glGetUniformLocation(p, name); }
static void attribute(GLuint number, GLint count, GLsizei stride, size_t offset) { glEnableVertexAttribArray(number); glVertexAttribPointer(number, count, GL_FLOAT, GL_FALSE, stride, (void *)offset); }
static void pictureOf(GLuint texture, int side)
{
    unsigned *texels = malloc((size_t)side * side * 4);
    for (int i = 0; i < side * side; i++) { const int x = i % side, y = i / side; texels[i] = 0xff000000u | (unsigned)((x ^ y) & 255) << 16 | (unsigned)(x * 255 / side) << 8 | (unsigned)(y * 255 / side); }
    glBindTexture(GL_TEXTURE_2D, texture); glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, side, side, 0, GL_RGBA, GL_UNSIGNED_BYTE, texels); glGenerateMipmap(GL_TEXTURE_2D);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR_MIPMAP_LINEAR); glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR); free(texels);
}
static const char *kWhole = "#version 330 core\nout vec2 t; void main() { t = vec2((gl_VertexID << 1) & 2, gl_VertexID & 2); gl_Position = vec4(t * 2 - 1, 0, 1); }";

#pragma mark Scenes

// 131,072 lit triangles with depth: corners
static void meshReady(void)
{
    gProgram = program("#version 330 core\nlayout(location=0) in vec2 a; uniform float n; out vec3 v; out vec3 k; void main() { float r = 0.62 + 0.12 * sin(a.x * 37.7 + n) * sin(a.y * 25.1); float u = a.x * 6.2831853, w = a.y * 3.1415927;"
        " vec3 p = vec3(sin(w) * cos(u + n), cos(w), sin(w) * sin(u + n)); v = p; k = vec3(a, 1 - a.x); gl_Position = vec4(p.x * r * 0.5625, p.y * r, p.z * r * 0.5, 1); }",
        "#version 330 core\nin vec3 v; in vec3 k; out vec4 o; void main() { vec3 n = normalize(v), l = normalize(vec3(0.4, 0.7, -0.6)); float d = max(dot(n, l), 0), s = pow(max(dot(reflect(-l, n), vec3(0, 0, -1)), 0), 24); o = vec4(k * (0.15 + 0.85 * d) + s * 0.6, 1); }");
    float *corners = malloc((GRID + 1) * (GRID + 1) * 8); unsigned *numbers = malloc(GRID * GRID * 24), *w = numbers;
    for (int i = 0; i < (GRID + 1) * (GRID + 1); i++) { corners[2 * i] = (float)(i % (GRID + 1)) / GRID; corners[2 * i + 1] = (float)(i / (GRID + 1)) / GRID; }
    for (unsigned y = 0; y < GRID; y++) for (unsigned x = 0; x < GRID; x++) { const unsigned a = y * (GRID + 1) + x, b = a + GRID + 1; *w++ = a; *w++ = b; *w++ = a + 1; *w++ = a + 1; *w++ = b; *w++ = b + 1; }
    glBindBuffer(GL_ARRAY_BUFFER, gBuffers[0]); glBufferData(GL_ARRAY_BUFFER, (GRID + 1) * (GRID + 1) * 8, corners, GL_STATIC_DRAW); attribute(0, 2, 8, 0);
    glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, gBuffers[1]); glBufferData(GL_ELEMENT_ARRAY_BUFFER, GRID * GRID * 24, numbers, GL_STATIC_DRAW); free(corners); free(numbers); glEnable(GL_DEPTH_TEST);
}
static void meshDraw(int n) { glUseProgram(gProgram); glUniform1f(place(gProgram, "n"), n * 6.2831853f / FRAMES); glDrawElements(GL_TRIANGLES, GRID * GRID * 6, GL_UNSIGNED_INT, NULL); }

// 400 large see-through pictures one over the other: pixels and mixing
static void spritesReady(void)
{
    gProgram = program("#version 330 core\nuniform float n; uniform vec2 one; out vec2 t; flat out float h; void main() { int i = gl_InstanceID; vec2 c = vec2(gl_VertexID & 1, gl_VertexID >> 1); t = c; h = 0.15 + 0.5 * fract(i * 0.317);"
        " vec2 at = vec2(fract(i * 0.61803 + n), fract(i * 0.41421)) * 2 - 1; gl_Position = vec4(at + (c - 0.5) * 256 * one, 0, 1); }",
        "#version 330 core\nin vec2 t; flat in float h; uniform sampler2D s; out vec4 o; void main() { vec4 c = texture(s, t); o = vec4(c.rgb * h, h); }");
    pictureOf(gTextures[0], 256); glEnable(GL_BLEND); glBlendFunc(GL_ONE, GL_ONE_MINUS_SRC_ALPHA);
}
static void spritesDraw(int n) { glUseProgram(gProgram); glUniform1f(place(gProgram, "n"), (float)n / FRAMES); glUniform2f(place(gProgram, "one"), 2.0f / gWide, 2.0f / gHigh); glDrawArraysInstanced(GL_TRIANGLE_STRIP, 0, 4, SPRITES); }

// one large program for every pixel: calculating
static void fractalReady(void)
{
    gProgram = program(kWhole, "#version 330 core\nin vec2 t; uniform float n; out vec4 o; void main() { vec2 c = vec2(-0.745, 0.11) + (t - 0.5) * vec2(0.032, 0.018) * (1.5 + sin(n)), z = c; int i = 0; for (; i < 96 && dot(z, z) < 16; i++) z = vec2(z.x * z.x - z.y * z.y, 2 * z.x * z.y) + c;"
        " float f = i / 96.0; o = vec4(0.5 + 0.5 * cos(vec3(0, 2, 4) + f * 12), 1); }");
}
static void fractalDraw(int n) { glUseProgram(gProgram); glUniform1f(place(gProgram, "n"), n * 6.2831853f / FRAMES); glDrawArrays(GL_TRIANGLES, 0, 3); }

// 1,500 small draws, each with its own uniforms: the driver
static void drawsReady(void)
{
    gProgram = program("#version 330 core\nuniform vec4 at; void main() { vec2 c = vec2(gl_VertexID & 1, gl_VertexID >> 1); gl_Position = vec4(at.xy + c * at.zw, 0, 1); }", "#version 330 core\nuniform vec4 k; out vec4 o; void main() { o = k; }");
}
static void drawsDraw(int n)
{
    glUseProgram(gProgram); const GLint at = place(gProgram, "at"), k = place(gProgram, "k");
    for (int i = 0; i < DRAWS; i++) {
        const int x = i % 50, y = i / 50;
        glUniform4f(at, x / 25.0f - 1, y / 15.0f - 1, 0.03f, 0.05f); glUniform4f(k, x / 50.0f, y / 30.0f, ((i + n) % FRAMES) / (float)FRAMES, 1); glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    }
}

// a picture, made soft in four passes from texture to texture: passes and sampling
static void blurReady(void)
{
    gProgram = program(kWhole, "#version 330 core\nin vec2 t; uniform float n; uniform sampler2D s; out vec4 o; void main() { o = texture(s, t * vec2(3, 2) + n) * step(0.3, fract(t.x * 9 + n)); }");
    gSecond = program(kWhole, "#version 330 core\nin vec2 t; uniform vec2 d; uniform sampler2D s; out vec4 o; void main() { vec4 a = vec4(0); float w = 0; for (int i = -8; i <= 8; i++) { float g = exp(-i * i / 24.0); a += g * texture(s, t + d * i); w += g; } o = a / w; }");
    pictureOf(gTextures[0], 256); glGenFramebuffers(2, gFrames); GLuint made[2]; glGenTextures(2, made); gTextures[1] = made[0];
    for (int i = 0; i < 2; i++) {
        glBindTexture(GL_TEXTURE_2D, made[i]); glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, gWide, gHigh, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR); glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE); glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        glBindFramebuffer(GL_FRAMEBUFFER, gFrames[i]); glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, made[i], 0); gBuffers[i] = made[i];
    }
}
static void blurDraw(int n)
{
    glBindFramebuffer(GL_FRAMEBUFFER, gFrames[0]); glUseProgram(gProgram); glUniform1f(place(gProgram, "n"), (float)n / FRAMES); glBindTexture(GL_TEXTURE_2D, gTextures[0]); glDrawArrays(GL_TRIANGLES, 0, 3);
    glUseProgram(gSecond);
    for (int i = 0; i < 4; i++) {
        glBindFramebuffer(GL_FRAMEBUFFER, i == 3 ? gTarget : gFrames[(i + 1) & 1]); glBindTexture(GL_TEXTURE_2D, gBuffers[i & 1]);
        glUniform2f(place(gSecond, "d"), i & 1 ? 0 : 1.0f / gWide, i & 1 ? 1.0f / gHigh : 0); glDrawArrays(GL_TRIANGLES, 0, 3);
    }
}

// 20,000 triangles written anew by the processor for each frame: buffers that change
static void streamReady(void)
{
    gProgram = program("#version 330 core\nlayout(location=0) in vec2 a; layout(location=1) in vec3 c; out vec3 k; void main() { k = c; gl_Position = vec4(a, 0, 1); }", "#version 330 core\nin vec3 k; out vec4 o; void main() { o = vec4(k, 1); }");
    glBindBuffer(GL_ARRAY_BUFFER, gBuffers[0]); glBufferData(GL_ARRAY_BUFFER, STREAMED * 20, NULL, GL_STREAM_DRAW); attribute(0, 2, 20, 0); attribute(1, 3, 20, 8);
}
static void streamDraw(int n)
{
    glBufferData(GL_ARRAY_BUFFER, STREAMED * 20, NULL, GL_STREAM_DRAW);
    float *v = glMapBufferRange(GL_ARRAY_BUFFER, 0, STREAMED * 20, GL_MAP_WRITE_BIT | GL_MAP_INVALIDATE_BUFFER_BIT);
    if (v == NULL) return;
    for (int i = 0; i < STREAMED; i++) {
        const int t = i / 3, c = i % 3; const float x = (float)(t % 200) / 100 - 1, y = (float)(t / 200) / 50 - 1, in = (float)((t + n) % FRAMES) / FRAMES;
        *v++ = x + (c == 1 ? 0.009f : 0); *v++ = y + (c == 2 ? 0.018f : 0); *v++ = in; *v++ = (float)c / 2; *v++ = 1 - in;
    }
    glUnmapBuffer(GL_ARRAY_BUFFER); glUseProgram(gProgram); glDrawArrays(GL_TRIANGLES, 0, STREAMED);
}

// OpenGL as in 1997: corner by corner, with its fixed light
static void oldReady(void) { const float at[] = {0.4f, 0.7f, -1, 0}; glEnable(GL_DEPTH_TEST); glEnable(OLD_LIGHTING); glEnable(OLD_LIGHT0); glEnable(OLD_COLOR_MATERIAL); glEnable(OLD_NORMALIZE); glMatrixMode(OLD_MODELVIEW); glLoadIdentity(); glLightfv(OLD_LIGHT0, OLD_POSITION, at); }
static void oldDraw(int n)
{
    glLoadIdentity(); glScalef(0.45f, 0.8f, 0.5f); glRotatef(n * 360.0f / FRAMES, 0.3f, 1, 0.1f);
    for (int y = 0; y < 48; y++) {
        glBegin(GL_TRIANGLE_STRIP);
        for (int x = 0; x <= 96; x++) for (int k = 0; k < 2; k++) {
            const float u = x * 6.2831853f / 96, w = (y + k) * 3.1415927f / 48, a = sinf(w) * cosf(u), b = cosf(w), c = sinf(w) * sinf(u);
            glColor3f(x / 96.0f, (y + k) / 48.0f, 0.7f); glNormal3f(a, b, c); glVertex3f(a, b, c);
        }
        glEnd();
    }
}

static const struct Scene { const char *name; void (*ready)(void); void (*draw)(int frame); bool old; int samples; } kScenes[] = {
    {"mesh", meshReady, meshDraw, false, 0}, {"mesh4x", meshReady, meshDraw, false, 4}, {"sprites", spritesReady, spritesDraw, false, 0}, {"fractal", fractalReady, fractalDraw, false, 0},
    {"draws", drawsReady, drawsDraw, false, 0}, {"blur", blurReady, blurDraw, false, 0}, {"stream", streamReady, streamDraw, false, 0}, {"old", oldReady, oldDraw, true, 0},
};
enum { SCENES = sizeof(kScenes) / sizeof(kScenes[0]) };

#pragma mark One scene

static NSWindow *gWindow;
static NSView *gView;
static NSString *gFolder;
static const int kLooked[2] = {5, 42};
static NSData *gFirst[SCENES][2];
static unsigned gErrors, gWrong, gChecked, gNearly;
static unsigned long gDrawn;

static void frame(const struct Scene *s, int n, GLuint into) { gTarget = into; glBindFramebuffer(GL_FRAMEBUFFER, into); glViewport(0, 0, gWide, gHigh); glClearColor(0.05f, 0.06f, 0.1f, 1); glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT); s->draw(n); }
static GLuint target(int samples)
{
    GLuint f, r[2]; glGenFramebuffers(1, &f); glBindFramebuffer(GL_FRAMEBUFFER, f); glGenRenderbuffers(2, r);
    glBindRenderbuffer(GL_RENDERBUFFER, r[0]); glRenderbufferStorageMultisample(GL_RENDERBUFFER, samples, GL_RGBA8, gWide, gHigh); glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, r[0]);
    glBindRenderbuffer(GL_RENDERBUFFER, r[1]); glRenderbufferStorageMultisample(GL_RENDERBUFFER, samples, GL_DEPTH_COMPONENT24, gWide, gHigh); glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_RENDERBUFFER, r[1]);
    if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) { printf("a target is not complete\n"); exit(2); }
    return f;
}
static NSData *picture(const struct Scene *s, int n, GLuint samples, GLuint plain)
{
    NSMutableData *pixels = [NSMutableData dataWithLength:(NSUInteger)gWide * (NSUInteger)gHigh * 4];
    frame(s, n, samples != 0 ? samples : plain);
    if (samples != 0) { glBindFramebuffer(GL_READ_FRAMEBUFFER, samples); glBindFramebuffer(GL_DRAW_FRAMEBUFFER, plain); glBlitFramebuffer(0, 0, gWide, gHigh, 0, 0, gWide, gHigh, GL_COLOR_BUFFER_BIT, GL_NEAREST); }
    glBindFramebuffer(GL_FRAMEBUFFER, plain); glReadPixels(0, 0, gWide, gHigh, GL_RGBA, GL_UNSIGNED_BYTE, pixels.mutableBytes); return pixels;
}
/// The two pictures again: as at the first time?
static void look(int number, GLuint samples, GLuint plain)
{
    for (int k = 0; k < 2; k++) {
        NSData *is = picture(&kScenes[number], kLooked[k], samples, plain);
        if (gFirst[number][k] == nil) {
            gFirst[number][k] = is; unsigned drawn = 0; const unsigned *p = is.bytes;
            for (NSUInteger i = 0; i < is.length / 4; i++) drawn += p[i] != p[0];
            if (drawn < 1000) { printf("%s: frame %d is empty: WRONG\n", kScenes[number].name, kLooked[k]); gWrong++; }
            if (gFolder != nil) [is writeToFile:[gFolder stringByAppendingFormat:@"/%s-%d.rgba", kScenes[number].name, kLooked[k]] atomically:NO];
            continue;
        }
        gChecked++;
        if ([is isEqual:gFirst[number][k]]) continue;
        const unsigned char *a = is.bytes, *b = gFirst[number][k].bytes; NSUInteger other = 0, at = 0; int far = 0;
        for (NSUInteger i = 0; i < is.length; i++) if (a[i] != b[i]) { if (other++ == 0) at = i / 4; far = MAX(far, abs(a[i] - b[i])); }
        if (far <= 2 && other <= is.length / 10000) { gNearly++; continue; } // an M4 does this at edges with four samples: a byte in a picture, by 1
        printf("%s: frame %d is not what it was: %lu bytes, by up to %d, the first at %lu %lu: WRONG\n", kScenes[number].name, kLooked[k], other, far, at % (NSUInteger)gWide, at / (NSUInteger)gWide); gWrong++;
    }
}

/// Does a frame arrive on the screen? The program reads its own window as WindowServer has composed it, for which macOS asks nobody's permission, and compares it with the same
/// frame drawn off the screen. Four frames in turn, so that each of the window's pictures is seen twice. The older function: ScreenCaptureKit wants the permission always.
static void seen(int number, NSOpenGLContext *context, GLuint samples)
{
    typedef CGImageRef (*Capture)(CGRect, uint32_t, uint32_t, uint32_t); static Capture capture; if (capture == NULL) capture = (Capture)dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
    const struct Scene *s = &kScenes[number]; const BOOL sharp = gWindow.backingScaleFactor == 1; const int near = sharp ? 12 : 40; const double least = sharp ? 0.98 : 0.85; // else each pixel is made larger, and smaller again
    if (capture == NULL) { printf("%s: this macOS has no CGWindowListCreateImage: not looked at in the window\n", s->name); return; }
    for (int turn = 0; turn < 4; turn++) @autoreleasepool {
        const int k = turn & 1; frame(s, kLooked[k], samples);
        if (samples != 0) { glBindFramebuffer(GL_READ_FRAMEBUFFER, samples); glBindFramebuffer(GL_DRAW_FRAMEBUFFER, 0); glBlitFramebuffer(0, 0, gWide, gHigh, 0, 0, gWide, gHigh, GL_COLOR_BUFFER_BIT, GL_NEAREST); }
        [context flushBuffer]; glFinish(); const double until = now() + 0.4; while (now() < until) [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:0.05] inMode:NSDefaultRunLoopMode dequeue:YES];
        CGImageRef image = capture(CGRectNull, 1u << 3, (uint32_t)gWindow.windowNumber, 1u << 0 | 1u << 4); // this window alone, without its shadow, a pixel a point
        gChecked++; if (image == NULL) { printf("%s: the window cannot be read: WRONG\n", s->name); gWrong++; continue; }
        NSMutableData *is = [NSMutableData dataWithLength:(NSUInteger)gWide * (NSUInteger)gHigh * 4]; CGColorSpaceRef space = CGImageGetColorSpace(image), other = NULL;
        if (space == NULL || CGColorSpaceGetModel(space) != kCGColorSpaceModelRGB) space = other = CGColorSpaceCreateDeviceRGB();
        CGContextRef into = CGBitmapContextCreate(is.mutableBytes, (size_t)gWide, (size_t)gHigh, 8, (size_t)gWide * 4, space, kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big);
        CGContextDrawImage(into, CGRectMake(0, 0, CGImageGetWidth(image), CGImageGetHeight(image)), image); // the content is at the window's lower left, under the title
        const unsigned char *a = is.bytes, *b = gFirst[number][k].bytes; unsigned long good = 0, all = (unsigned long)gWide * (unsigned long)gHigh; double sum = 0;
        for (int y = 0; y < gHigh; y++) for (int x = 0; x < gWide; x++) {
            const unsigned char *p = a + 4 * ((size_t)y * (size_t)gWide + (size_t)x), *q = b + 4 * ((size_t)(gHigh - 1 - y) * (size_t)gWide + (size_t)x); int far = 0;
            for (int c = 0; c < 3; c++) { far = MAX(far, abs(p[c] - q[c])); sum += abs(p[c] - q[c]); }
            good += far <= near;
        }
        const unsigned *flat = gFirst[number][k].bytes; unsigned drawn = 0; for (unsigned long i = 0; i < all; i++) drawn += flat[i] != flat[0];
        if (drawn < 1000) { printf("%s: frame %d: nothing is drawn, so the window says nothing: WRONG\n", s->name, kLooked[k]); gWrong++; CGContextRelease(into); CGColorSpaceRelease(other); CGImageRelease(image); continue; } // black is like black
        const BOOL right = good >= least * all; if (!right) gWrong++;
        printf("%s: frame %d in the window: %.2f%% of the pixels are right, by %.2f of 255 off on average: %s\n", s->name, kLooked[k], 100.0 * good / all, sum / all / 3, right ? "good" : "WRONG");
        if (gFolder != nil && turn < 2 && gFirst[number][k].length == (NSUInteger)gWide * (NSUInteger)gHigh * 4) {
            CGDataProviderRef from = CGDataProviderCreateWithCFData((__bridge CFDataRef)gFirst[number][k]);
            CGImageRef pictures[2] = {CGBitmapContextCreateImage(into), CGImageCreate((size_t)gWide, (size_t)gHigh, 8, 32, (size_t)gWide * 4, space, kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big, from, NULL, false, kCGRenderingIntentDefault)};
            for (int i = 0; i < 2; i++) { // (what OpenGL gives has its lowest row first: that file is upside down)
                NSData *file = [[[NSBitmapImageRep alloc] initWithCGImage:pictures[i]] representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
                [file writeToFile:[gFolder stringByAppendingFormat:@"/%s-%d-%s.png", s->name, kLooked[k], i == 0 ? "window" : "drawn-upside-down"] atomically:NO]; CGImageRelease(pictures[i]);
            }
            CGDataProviderRelease(from);
        }
        CGContextRelease(into); CGColorSpaceRelease(other); CGImageRelease(image);
    }
}

static double run(int number, double seconds)
{
    const struct Scene *s = &kScenes[number];
    const NSOpenGLPixelFormatAttribute wanted[] = {NSOpenGLPFAAccelerated, NSOpenGLPFADoubleBuffer, NSOpenGLPFAColorSize, 24, NSOpenGLPFADepthSize, 24, NSOpenGLPFAOpenGLProfile, s->old ? NSOpenGLProfileVersionLegacy : NSOpenGLProfileVersion3_2Core, 0};
    NSOpenGLPixelFormat *format = [[NSOpenGLPixelFormat alloc] initWithAttributes:wanted]; NSOpenGLContext *context = format == nil ? nil : [[NSOpenGLContext alloc] initWithFormat:format shareContext:nil];
    if (context == nil) { printf("%s: no context: OpenGL has no GPU here\n", s->name); exit(2); }
    if (gView != nil) context.view = gView;
    [context makeCurrentContext]; GLint interval = 0; [context setValues:&interval forParameter:NSOpenGLContextParameterSwapInterval];
    static bool named; if (!named) { named = true; printf("%s, %s, %d x %d, %s\n", glGetString(GL_RENDERER), glGetString(GL_VERSION), gWide, gHigh, gView != nil ? "in a window" : "off the screen"); if (gView != nil) printf("Screen Recording is %sallowed for this program, which reads only its own window\n", CGPreflightScreenCaptureAccess() ? "" : "not "); }
    if (!s->old) { GLuint v; glGenVertexArrays(1, &v); glBindVertexArray(v); }
    glPixelStorei(GL_PACK_ALIGNMENT, 1); glGenBuffers(3, gBuffers); glGenTextures(1, gTextures);
    const GLuint plain = target(0), samples = s->samples != 0 ? target(s->samples) : 0; s->ready(); look(number, samples, plain); glFinish();
    // not more than three frames ahead of the GPU
    GLsync ahead[3] = {0}; unsigned long n = 0; double start = now(), end = start;
    if (gView != nil) { // is there anything behind the window, and does what is drawn there arrive?
        glBindFramebuffer(GL_FRAMEBUFFER, 0); const GLenum state = glCheckFramebufferStatus(GL_FRAMEBUFFER); unsigned drawn = 0;
        if (state == GL_FRAMEBUFFER_COMPLETE && samples == 0) { const unsigned *p = picture(s, kLooked[0], 0, 0).bytes; for (int i = 0; i < gWide * gHigh; i++) drawn += p[i] != p[0]; }
        if (state != GL_FRAMEBUFFER_COMPLETE || (samples == 0 && drawn < 1000)) { printf("%s: nothing is drawn into the window (state 0x%x): WRONG\n", s->name, state); gWrong++; if (state != GL_FRAMEBUFFER_COMPLETE) { while (glGetError() != GL_NO_ERROR) { } seconds = 0; } }
    }
    if (gView != nil && seconds > 0) {
        seen(number, context, samples); static BOOL resized;
        if (!resized && samples == 0) { // once: the window smaller, larger and as it was, and each time the content has to follow
            resized = YES; const int wide = gWide, high = gHigh; NSData *first[2] = {gFirst[number][0], gFirst[number][1]};
            for (int i = 0; i < 3; i++) {
                gWide = i == 0 ? wide / 2 + 3 : i == 1 ? wide + 40 : wide; gHigh = i == 0 ? high / 2 + 1 : i == 1 ? high + 20 : high;
                [gWindow setContentSize:NSMakeSize(gWide, gHigh)]; [context update]; printf("the window is now %d x %d\n", gWide, gHigh);
                for (int k = 0; k < 2; k++) gFirst[number][k] = picture(s, kLooked[k], 0, 0);
                seen(number, context, 0);
            }
            gFirst[number][0] = first[0]; gFirst[number][1] = first[1];
        }
        start = end = now();
    }
    while (end - start < seconds) @autoreleasepool {
        frame(s, (int)(n % FRAMES), samples != 0 ? samples : gView != nil ? 0 : plain);
        if (samples != 0) { glBindFramebuffer(GL_READ_FRAMEBUFFER, samples); glBindFramebuffer(GL_DRAW_FRAMEBUFFER, gView != nil ? 0 : plain); glBlitFramebuffer(0, 0, gWide, gHigh, 0, 0, gWide, gHigh, GL_COLOR_BUFFER_BIT, GL_NEAREST); }
        if (gView != nil) { [context flushBuffer]; [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:nil inMode:NSDefaultRunLoopMode dequeue:YES]; }
        if (s->old) { if (n % 3 == 2) glFinish(); }
        else { GLsync *old = &ahead[n % 3]; if (*old != 0) { glClientWaitSync(*old, GL_SYNC_FLUSH_COMMANDS_BIT, 5000000000ull); glDeleteSync(*old); } *old = glFenceSync(GL_SYNC_GPU_COMMANDS_COMPLETE, 0); glFlush(); }
        n++; end = now();
    }
    glFinish(); end = now(); look(number, samples, plain);
    for (GLenum e; (e = glGetError()) != GL_NO_ERROR;) { if (gErrors++ < 20) printf("%s: OpenGL's error 0x%x\n", s->name, e); }
    gDrawn += n; [NSOpenGLContext clearCurrentContext]; if (gView != nil) [context clearDrawable];
    return n / (end - start);
}

static double memory(void) { task_vm_info_data_t info; mach_msg_type_number_t count = TASK_VM_INFO_COUNT; return task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) == KERN_SUCCESS ? info.phys_footprint / 1048576.0 : 0; }

int main(int argc, char **argv)
{
    double seconds = 5, hours = 0; uid_t as = 0; bool screen = false, wanted[SCENES] = {0}, some = false;
    setvbuf(stdout, NULL, _IOLBF, 0);
    for (int i = 1; i < argc; i++) {
        const char *a = argv[i], *value = i + 1 < argc ? argv[i + 1] : ""; bool known = true;
        if (strcmp(a, "--list") == 0) { for (int k = 0; k < SCENES; k++) puts(kScenes[k].name); return 0; }
        else if (strcmp(a, "--screen") == 0) screen = true; else if (strcmp(a, "--as") == 0 && i + 1 < argc) as = (uid_t)atoi(argv[++i]);
        else if (strcmp(a, "--seconds") == 0) { seconds = atof(value); i++; }
        else if (strcmp(a, "--hours") == 0) { hours = atof(value); i++; }
        else if (strcmp(a, "--save") == 0) { gFolder = @(value); i++; }
        else if (strcmp(a, "--size") == 0) { known = sscanf(value, "%dx%d", &gWide, &gHigh) == 2 && gWide >= 64 && gHigh >= 64; i++; }
        else { known = false; for (int k = 0; k < SCENES; k++) if (strcmp(a, kScenes[k].name) == 0) known = wanted[k] = some = true; }
        if (!known) { printf("not known: %s\n", a); return 2; }
    }
    if (gFolder != nil) [NSFileManager.defaultManager createDirectoryAtPath:gFolder withIntermediateDirectories:YES attributes:nil error:NULL];
    if (screen) {
        [NSApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular]; [NSApp finishLaunching];
        gWindow = [[NSWindow alloc] initWithContentRect:NSMakeRect(40, 40, gWide, gHigh) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
        gWindow.title = @"OpenGL benchmark"; gWindow.colorSpace = gWindow.screen.colorSpace; gView = gWindow.contentView; gView.wantsBestResolutionOpenGLSurface = NO; [gWindow makeKeyAndOrderFront:nil]; [NSApp activateIgnoringOtherApps:YES];
        const double until = now() + 0.5; while (now() < until) { [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:0.05] inMode:NSDefaultRunLoopMode dequeue:YES]; }
    }
    if (as != 0) { if (setgid(20) != 0 || setuid(as) != 0 || setuid(0) == 0) { printf("it does not become a program of user %u: FAILED\n", as); return 2; } printf("a program of user %u from here\n", geteuid()); }
    const double start = now(); double least[SCENES], most[SCENES], early = 0; int rounds = 0; const long before = lost();
    do {
        for (int k = 0; k < SCENES; k++) @autoreleasepool {
            if (some && !wanted[k]) continue;
            const double rate = run(k, seconds); least[k] = rounds == 0 ? rate : MIN(least[k], rate); most[k] = rounds == 0 ? rate : MAX(most[k], rate);
            if (hours == 0) usleep(1100000); // the kext tells its numbers once a second
            const long after = lost();
            if (after != before || after == LONG_MAX) { if (after == LONG_MAX) printf("%s: WORTHLESS: the GPU does not work, its jobs are refused\n", kScenes[k].name); else printf("%s: WORTHLESS: %ld jobs failed or were refused meanwhile\n", kScenes[k].name, after - before); return 3; }
            if (rounds == 0) printf("%-8s %8.1f frames a second\n", kScenes[k].name, rate);
        }
        rounds++; if (rounds == 2 || early == 0) early = memory();
        if (hours > 0) printf("round %d after %.0f minutes: %lu frames, %u pictures looked at, %u wrong, %u errors, %.0f MB\n", rounds, (now() - start) / 60, gDrawn, gChecked, gWrong, gErrors, memory());
    } while (now() - start < hours * 3600);
    if (rounds > 1) for (int k = 0; k < SCENES; k++) if (!some || wanted[k]) printf("%-8s %8.1f to %8.1f frames a second\n", kScenes[k].name, least[k], most[k]);
    const double grown = memory() - early; const bool good = gWrong == 0 && gErrors == 0 && grown < 100 + 2 * rounds; // Apple's OpenGL keeps some half a megabyte of each round's contexts, on a Mac's GPU too
    printf("verdict: %s: %lu frames in %d rounds, %u pictures looked at, %u wrong (%u others off by 2 at most in a few bytes), %u errors of OpenGL's, memory %+.0f MB\n", good ? "GOOD" : "BAD", gDrawn, rounds, gChecked, gWrong, gNearly, gErrors, grown);
    return !good;
}
