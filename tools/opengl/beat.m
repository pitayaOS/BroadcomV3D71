// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

//
//  beat.m
//
//  beat: whether a program of OpenGL waits for the screen. 60 pictures in a small window (SHOW=1: it is on the screen, else it is not) with the swap
//  interval 0, 1 and 2, and how long they took. On a Mac: with 1 and 2 as long as the screen needs for 60, with 0 less, and less in any case when
//  the window is not to be seen. To build: xcrun clang -fobjc-arc -Wno-deprecated-declarations -mmacosx-version-min=26.0 -framework Cocoa -framework OpenGL
//
#import <Cocoa/Cocoa.h>
#include <OpenGL/gl.h>
int main(void) { @autoreleasepool { [NSApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
 NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(40, 40, 64, 64) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
 NSOpenGLPixelFormatAttribute a[] = {NSOpenGLPFADoubleBuffer, NSOpenGLPFAColorSize, 32, 0};
 NSOpenGLContext *c = [[NSOpenGLContext alloc] initWithFormat:[[NSOpenGLPixelFormat alloc] initWithAttributes:a] shareContext:nil];
 if (getenv("SHOW")) [w orderFrontRegardless]; [c setView:w.contentView]; [c makeCurrentContext]; [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]]; [c update];
 for (GLint i = 0; i < 3; i++) { [c setValues:&i forParameter:NSOpenGLContextParameterSwapInterval]; NSDate *d = [NSDate date];
  for (int n = 0; n < 60; n++) { glClearColor(0.5f, 0.5f, 0.5f, 1); glClear(GL_COLOR_BUFFER_BIT); [c flushBuffer]; }
  printf("interval %d: 60 pictures in %.0f ms, %s\n", i, -d.timeIntervalSinceNow * 1000, glGetString(GL_RENDERER)); } return 0; } }
