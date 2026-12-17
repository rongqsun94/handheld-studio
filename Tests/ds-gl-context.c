// Compile with -DHANDHELD_NATIVE_OPENGL -ISources/RetroBridge and link RetroGL.c
// and -framework OpenGL. No emulator bundle, ROM, or window is required.
#define GL_SILENCE_DEPRECATION
#include <OpenGL/OpenGL.h>
#include <OpenGL/gl3.h>

#include "RetroGL.h"

#include <stdio.h>
#include <stdlib.h>

static void require(bool condition, const char *message) {
    if (!condition) {
        fprintf(stderr, "%s\n", message);
        exit(EXIT_FAILURE);
    }
}

static void expect_pixel(const uint8_t *rgba, unsigned row, unsigned red, unsigned green, unsigned blue) {
    const uint8_t *pixel = rgba + row * 3 * 4;
    require(pixel[0] == red && pixel[1] == green && pixel[2] == blue && pixel[3] == 255,
            "The pixel has the wrong orientation, color channels, or alpha.");
}

int main(void) {
    char error[256] = {0};
    RBGL *outer = rb_gl_create(3, 2, false, false, error, sizeof(error));
    require(outer, error);
    void *original;
    require(rb_gl_enter(outer, &original), "Could not activate the caller's OpenGL context.");
    CGLContextObj outerContext = CGLGetCurrentContext();

    RBGL *gl = rb_gl_create(3, 2, true, false, error, sizeof(error));
    require(gl, error);
    require(CGLGetCurrentContext() == outerContext, "Creating the renderer changed the caller's context.");
    require(!rb_gl_create(4, 3, true, false, error, sizeof(error)), "OpenGL 4.3 should be rejected.");
    void *previous;
    require(rb_gl_enter(gl, &previous), "Could not enter the headless context.");
    require(rb_gl_proc_address("glGetString") && rb_gl_proc_address("glReadPixels"), "Could not resolve OpenGL entry points.");
    printf("Renderer %s, OpenGL %s\n", glGetString(GL_RENDERER), glGetString(GL_VERSION));

    const GLuint framebuffer = (GLuint)rb_gl_framebuffer(gl);
    require(framebuffer && rb_gl_resize(gl, 2, 2) && rb_gl_resize(gl, 3, 3), "Could not resize the framebuffer.");
    require(framebuffer == rb_gl_framebuffer(gl), "The frontend framebuffer name changed after resize.");

    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, framebuffer);
    glViewport(0, 0, 3, 3);
    glClearColor(1, 0, 0, 0);
    glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
    glEnable(GL_SCISSOR_TEST);
    glScissor(0, 0, 3, 1);
    glClearColor(0, 1, 0, 0);
    glClear(GL_COLOR_BUFFER_BIT);
    glDisable(GL_SCISSOR_TEST);
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, 0);

    GLuint packBuffer;
    glGenBuffers(1, &packBuffer);
    glBindBuffer(GL_PIXEL_PACK_BUFFER, packBuffer);
    glPixelStorei(GL_PACK_ALIGNMENT, 8);
    glPixelStorei(GL_PACK_ROW_LENGTH, 17);
    glPixelStorei(GL_PACK_SKIP_PIXELS, 1);
    glPixelStorei(GL_PACK_SKIP_ROWS, 1);
    uint8_t rgba[3 * 3 * 4];
    require(rb_gl_read_frame(gl, 3, 3, true, rgba), "Could not read an OpenGL frame.");
    expect_pixel(rgba, 0, 255, 0, 0);
    expect_pixel(rgba, 1, 255, 0, 0);
    expect_pixel(rgba, 2, 0, 255, 0);
    require(rb_gl_read_frame(gl, 3, 3, false, rgba), "Could not read without row reversal.");
    expect_pixel(rgba, 0, 0, 255, 0);
    expect_pixel(rgba, 2, 255, 0, 0);

    GLint packBinding, alignment, rowLength, skipPixels, skipRows, readFramebuffer;
    glGetIntegerv(GL_PIXEL_PACK_BUFFER_BINDING, &packBinding);
    glGetIntegerv(GL_PACK_ALIGNMENT, &alignment);
    glGetIntegerv(GL_PACK_ROW_LENGTH, &rowLength);
    glGetIntegerv(GL_PACK_SKIP_PIXELS, &skipPixels);
    glGetIntegerv(GL_PACK_SKIP_ROWS, &skipRows);
    glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &readFramebuffer);
    require((GLuint)packBinding == packBuffer && alignment == 8 && rowLength == 17 && skipPixels == 1 &&
            skipRows == 1 && readFramebuffer == 0, "Readback changed the core's OpenGL pack or framebuffer state.");
    glDeleteBuffers(1, &packBuffer);
    rb_gl_leave(previous);
    require(CGLGetCurrentContext() == previous, "The previous OpenGL context was not restored.");
    rb_gl_destroy(gl);
    require(CGLGetCurrentContext() == previous, "Destroying the offscreen renderer changed the caller's context.");
    rb_gl_leave(original);
    rb_gl_destroy(outer);
    puts("PASS stable offscreen framebuffer, top-down RGBA pixels, and preserved OpenGL state.");
}
