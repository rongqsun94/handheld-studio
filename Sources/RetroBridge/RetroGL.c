#include "RetroGL.h"

#ifdef HANDHELD_NATIVE_OPENGL

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#define GL_SILENCE_DEPRECATION
#include <OpenGL/OpenGL.h>
#include <OpenGL/gl3.h>

#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct RBGL {
    CGLContextObj context;
    GLuint framebuffer;
    GLuint colorBuffer;
    GLuint depthBuffer;
    unsigned maxDimension;
    unsigned width;
    unsigned height;
    bool depth;
    bool stencil;
    uint8_t *row;
    size_t rowCapacity;
};

static CGLError open_context(RBGL *gl, CGLOpenGLProfile profile) {
    const CGLPixelFormatAttribute attributes[] = {
        kCGLPFAOpenGLProfile, (CGLPixelFormatAttribute)profile,
        kCGLPFAAccelerated, kCGLPFANoRecovery, 0,
    };
    CGLPixelFormatObj format = NULL;
    GLint count = 0;
    CGLError result = CGLChoosePixelFormat(attributes, &format, &count);
    if (result == kCGLNoError && format && count > 0) {
        result = CGLCreateContext(format, NULL, &gl->context);
    } else if (result == kCGLNoError) {
        result = kCGLBadPixelFormat;
    }
    if (format) CGLReleasePixelFormat(format);
    return result;
}

RBGL *rb_gl_create(unsigned major, unsigned minor, bool depth, bool stencil, char *error, size_t capacity) {
    if (major < 3 || major > 4 || (major == 4 && minor > 1)) {
        snprintf(error, capacity, "This Mac cannot provide the requested OpenGL %u.%u core context.", major, minor);
        return NULL;
    }
    RBGL *gl = calloc(1, sizeof(*gl));
    if (!gl) {
        snprintf(error, capacity, "Could not allocate the OpenGL renderer.");
        return NULL;
    }
    gl->depth = depth;
    gl->stencil = depth && stencil;

    CGLError result = open_context(gl, kCGLOGLPVersion_GL4_Core);
    if (result != kCGLNoError && major == 3 && minor <= 2) {
        result = open_context(gl, kCGLOGLPVersion_GL3_Core);
    }
    void *previous;
    if (result != kCGLNoError || !gl->context || !rb_gl_enter(gl, &previous)) {
        snprintf(error, capacity, "Could not activate a hardware OpenGL context (%d).", result);
        rb_gl_destroy(gl);
        return NULL;
    }

    GLint actualMajor = 0, actualMinor = 0, limit = 0;
    glGetIntegerv(GL_MAJOR_VERSION, &actualMajor);
    glGetIntegerv(GL_MINOR_VERSION, &actualMinor);
    glGetIntegerv(GL_MAX_RENDERBUFFER_SIZE, &limit);
    if (actualMajor < (GLint)major || (actualMajor == (GLint)major && actualMinor < (GLint)minor) || limit <= 0) {
        snprintf(error, capacity, "The OpenGL context is incompatible with the core's requested version %u.%u.",
                 major, minor);
        rb_gl_leave(previous);
        rb_gl_destroy(gl);
        return NULL;
    }

    gl->maxDimension = (unsigned)limit;
    glGenFramebuffers(1, &gl->framebuffer);
    glGenRenderbuffers(1, &gl->colorBuffer);
    if (depth) glGenRenderbuffers(1, &gl->depthBuffer);
    rb_gl_leave(previous);
    if (!gl->framebuffer || !gl->colorBuffer || (depth && !gl->depthBuffer)) {
        snprintf(error, capacity, "Could not allocate an OpenGL framebuffer.");
        rb_gl_destroy(gl);
        return NULL;
    }
    return gl;
}

bool rb_gl_enter(RBGL *gl, void **previous) {
    if (!gl || !previous) return false;
    CGLContextObj current = CGLGetCurrentContext();
    if (current != gl->context && CGLSetCurrentContext(gl->context) != kCGLNoError) return false;
    *previous = current;
    return true;
}

void rb_gl_leave(void *previous) {
    if (CGLGetCurrentContext() != previous) CGLSetCurrentContext((CGLContextObj)previous);
}

void rb_gl_destroy(RBGL *gl) {
    if (!gl) return;
    void *previous;
    if (gl->context && rb_gl_enter(gl, &previous)) {
        glDeleteRenderbuffers(1, &gl->depthBuffer);
        glDeleteRenderbuffers(1, &gl->colorBuffer);
        glDeleteFramebuffers(1, &gl->framebuffer);
        rb_gl_leave(previous == gl->context ? NULL : previous);
    }
    if (gl->context) CGLReleaseContext(gl->context);
    free(gl->row);
    free(gl);
}

bool rb_gl_resize(RBGL *gl, unsigned width, unsigned height) {
    if (!gl || CGLGetCurrentContext() != gl->context || !width || !height ||
        width > gl->maxDimension || height > gl->maxDimension) return false;
    if (width == gl->width && height == gl->height) return true;

    GLint drawBinding, readBinding, renderBinding;
    glGetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &drawBinding);
    glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &readBinding);
    glGetIntegerv(GL_RENDERBUFFER_BINDING, &renderBinding);

    glBindFramebuffer(GL_FRAMEBUFFER, gl->framebuffer);
    glBindRenderbuffer(GL_RENDERBUFFER, gl->colorBuffer);
    glRenderbufferStorage(GL_RENDERBUFFER, GL_RGBA8, (GLsizei)width, (GLsizei)height);
    glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, gl->colorBuffer);
    if (gl->depth) {
        glBindRenderbuffer(GL_RENDERBUFFER, gl->depthBuffer);
        const GLenum storage = gl->stencil ? GL_DEPTH24_STENCIL8 : GL_DEPTH_COMPONENT24;
        const GLenum attachment = gl->stencil ? GL_DEPTH_STENCIL_ATTACHMENT : GL_DEPTH_ATTACHMENT;
        glRenderbufferStorage(GL_RENDERBUFFER, storage, (GLsizei)width, (GLsizei)height);
        glFramebufferRenderbuffer(GL_FRAMEBUFFER, attachment, GL_RENDERBUFFER, gl->depthBuffer);
    }
    const GLenum status = glCheckFramebufferStatus(GL_FRAMEBUFFER);
    const GLenum error = glGetError();
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, (GLuint)drawBinding);
    glBindFramebuffer(GL_READ_FRAMEBUFFER, (GLuint)readBinding);
    glBindRenderbuffer(GL_RENDERBUFFER, (GLuint)renderBinding);
    if (status != GL_FRAMEBUFFER_COMPLETE || error != GL_NO_ERROR) {
        gl->width = gl->height = 0;
        return false;
    }
    gl->width = width;
    gl->height = height;
    return true;
}

uintptr_t rb_gl_framebuffer(const RBGL *gl) {
    return gl ? gl->framebuffer : 0;
}

retro_proc_address_t RETRO_CALLCONV rb_gl_proc_address(const char *symbol) {
    return symbol ? (retro_proc_address_t)dlsym(RTLD_DEFAULT, symbol) : NULL;
}

bool rb_gl_read_frame(RBGL *gl, unsigned width, unsigned height, bool bottomLeftOrigin, uint8_t *rgba) {
    if (!gl || CGLGetCurrentContext() != gl->context || !rgba || !width || !height ||
        width > gl->width || height > gl->height) return false;

    const size_t stride = (size_t)width * 4;
    if (bottomLeftOrigin && gl->rowCapacity < stride) {
        uint8_t *row = realloc(gl->row, stride);
        if (!row) return false;
        gl->row = row;
        gl->rowCapacity = stride;
    }

    GLint framebufferBinding, packBuffer, alignment, rowLength, skipRows, skipPixels;
    glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &framebufferBinding);
    glGetIntegerv(GL_PIXEL_PACK_BUFFER_BINDING, &packBuffer);
    glGetIntegerv(GL_PACK_ALIGNMENT, &alignment);
    glGetIntegerv(GL_PACK_ROW_LENGTH, &rowLength);
    glGetIntegerv(GL_PACK_SKIP_ROWS, &skipRows);
    glGetIntegerv(GL_PACK_SKIP_PIXELS, &skipPixels);

    glBindFramebuffer(GL_READ_FRAMEBUFFER, gl->framebuffer);
    glBindBuffer(GL_PIXEL_PACK_BUFFER, 0);
    glPixelStorei(GL_PACK_ALIGNMENT, 4);
    glPixelStorei(GL_PACK_ROW_LENGTH, 0);
    glPixelStorei(GL_PACK_SKIP_ROWS, 0);
    glPixelStorei(GL_PACK_SKIP_PIXELS, 0);
    glReadPixels(0, 0, (GLsizei)width, (GLsizei)height, GL_RGBA, GL_UNSIGNED_BYTE, rgba);
    const GLenum error = glGetError();

    glPixelStorei(GL_PACK_ALIGNMENT, alignment);
    glPixelStorei(GL_PACK_ROW_LENGTH, rowLength);
    glPixelStorei(GL_PACK_SKIP_ROWS, skipRows);
    glPixelStorei(GL_PACK_SKIP_PIXELS, skipPixels);
    glBindBuffer(GL_PIXEL_PACK_BUFFER, (GLuint)packBuffer);
    glBindFramebuffer(GL_READ_FRAMEBUFFER, (GLuint)framebufferBinding);
    if (error != GL_NO_ERROR) return false;

    if (bottomLeftOrigin) {
        for (unsigned y = 0; y < height / 2; ++y) {
            uint8_t *first = rgba + y * stride;
            uint8_t *last = rgba + (height - y - 1) * stride;
            memcpy(gl->row, first, stride);
            memcpy(first, last, stride);
            memcpy(last, gl->row, stride);
        }
    }
    for (size_t i = 3; i < stride * height; i += 4) rgba[i] = 255;
    return true;
}

#pragma clang diagnostic pop
#endif
