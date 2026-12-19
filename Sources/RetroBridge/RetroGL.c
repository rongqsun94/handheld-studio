#include "RetroGL.h"

#ifdef HANDHELD_NATIVE_OPENGL

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#define GL_SILENCE_DEPRECATION
#include <CoreFoundation/CoreFoundation.h>
#include <IOSurface/IOSurface.h>
#include <OpenGL/CGLIOSurface.h>
#include <OpenGL/OpenGL.h>
#include <OpenGL/gl3.h>

#include <dlfcn.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { RB_GL_METAL_SLOTS = 3 };
#define RB_GL_BGRA_PIXEL_FORMAT UINT32_C(0x42475241) // 'BGRA'

struct RBGLFrameLease {
    atomic_uint references;
    IOSurfaceRef surface;
    unsigned width;
    unsigned height;
    uint64_t sequence;
    bool bottomLeftOrigin;
};

struct RBGLMetalSlot {
    RBGLFrameLease *lease;
    GLuint texture;
    GLuint framebuffer;
    GLsync fence;
    bool publishable;
};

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
    bool indexedScissor;
    uint8_t *row;
    size_t rowCapacity;
    bool metalDelivery;
    bool metalFaulted;
    struct RBGLMetalSlot metalSlots[RB_GL_METAL_SLOTS];
    struct RBGLMetalSlot *latestMetal;
};

void rb_gl_release_metal_frame(RBGLFrameLease *lease) {
    if (!lease || atomic_fetch_sub_explicit(&lease->references, 1, memory_order_acq_rel) != 1) return;
    CFRelease(lease->surface);
    free(lease);
}

/* The current context owns these GL names. A consumer retains only the surface lease. */
static void delete_metal_slot(struct RBGLMetalSlot *slot) {
    if (slot->fence) glDeleteSync(slot->fence);
    if (slot->framebuffer) glDeleteFramebuffers(1, &slot->framebuffer);
    if (slot->texture) glDeleteTextures(1, &slot->texture);
    rb_gl_release_metal_frame(slot->lease);
    *slot = (struct RBGLMetalSlot){0};
}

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
    gl->indexedScissor = actualMajor > 4 || (actualMajor == 4 && actualMinor >= 1);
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
        // Drain any unfinished producer writes before releasing their IOSurface storage.
        for (size_t i = 0; i < RB_GL_METAL_SLOTS; ++i) {
            if (gl->metalSlots[i].fence) {
                glFinish();
                break;
            }
        }
        for (size_t i = 0; i < RB_GL_METAL_SLOTS; ++i) delete_metal_slot(&gl->metalSlots[i]);
        glDeleteRenderbuffers(1, &gl->depthBuffer);
        glDeleteRenderbuffers(1, &gl->colorBuffer);
        glDeleteFramebuffers(1, &gl->framebuffer);
        rb_gl_leave(previous == gl->context ? NULL : previous);
    }
    if (gl->context) CGLReleaseContext(gl->context);
    for (size_t i = 0; i < RB_GL_METAL_SLOTS; ++i) rb_gl_release_metal_frame(gl->metalSlots[i].lease);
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

bool rb_gl_set_metal_delivery(RBGL *gl, bool enabled) {
    if (!gl || (enabled && gl->metalFaulted)) return false;
    if (gl->metalDelivery != enabled) {
        gl->metalDelivery = enabled;
        gl->latestMetal = NULL;
        // Retire older publications without reusing a surface while GL or Metal still needs it.
        for (size_t i = 0; i < RB_GL_METAL_SLOTS; ++i) gl->metalSlots[i].publishable = false;
    }
    return true;
}

bool rb_gl_metal_delivery_enabled(const RBGL *gl) {
    return gl && gl->metalDelivery;
}

static bool disable_faulted_metal_delivery(RBGL *gl) {
    gl->metalFaulted = true;
    (void)rb_gl_set_metal_delivery(gl, false);
    return false;
}

static IOSurfaceRef create_bgra_surface(unsigned width, unsigned height) {
    const CFStringRef keys[] = {kIOSurfaceWidth, kIOSurfaceHeight, kIOSurfaceBytesPerElement,
                                kIOSurfaceBytesPerRow, kIOSurfacePixelFormat};
    const size_t rowBytes = IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, (size_t)width * 4);
    const int64_t sizes[] = {width, height, 4, (int64_t)rowBytes, RB_GL_BGRA_PIXEL_FORMAT};
    CFMutableDictionaryRef properties = CFDictionaryCreateMutable(kCFAllocatorDefault, 0,
                                     &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    if (!properties) return NULL;
    for (size_t i = 0; i < sizeof(keys) / sizeof(keys[0]); ++i) {
        CFNumberRef value = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt64Type, &sizes[i]);
        if (!value) {
            CFRelease(properties);
            return NULL;
        }
        CFDictionarySetValue(properties, keys[i], value);
        CFRelease(value);
    }
    IOSurfaceRef surface = IOSurfaceCreate(properties);
    CFRelease(properties);
    return surface;
}

static bool prepare_metal_slot(RBGL *gl, struct RBGLMetalSlot *slot, unsigned width, unsigned height) {
    if (slot->lease && slot->lease->width == width && slot->lease->height == height) return true;
    delete_metal_slot(slot);
    RBGLFrameLease *lease = calloc(1, sizeof(*lease));
    if (!lease) return false;
    lease->surface = create_bgra_surface(width, height);
    if (!lease->surface) {
        free(lease);
        return false;
    }
    lease->width = width;
    lease->height = height;
    atomic_init(&lease->references, 1); // The slot owns the first reference.
    slot->lease = lease;

    GLint textureBinding, drawFramebuffer;
    glGetIntegerv(GL_TEXTURE_BINDING_RECTANGLE, &textureBinding);
    glGetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &drawFramebuffer);
    glGenTextures(1, &slot->texture);
    glGenFramebuffers(1, &slot->framebuffer);
    GLenum framebufferStatus = GL_NONE;
    if (slot->texture && slot->framebuffer) {
        glBindTexture(GL_TEXTURE_RECTANGLE, slot->texture);
        if (CGLTexImageIOSurface2D(gl->context, GL_TEXTURE_RECTANGLE, GL_RGBA8, (GLsizei)width, (GLsizei)height,
                                   GL_BGRA, GL_UNSIGNED_INT_8_8_8_8_REV, lease->surface, 0) == kCGLNoError) {
            glBindFramebuffer(GL_DRAW_FRAMEBUFFER, slot->framebuffer);
            glFramebufferTexture2D(GL_DRAW_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_RECTANGLE, slot->texture, 0);
            framebufferStatus = glCheckFramebufferStatus(GL_DRAW_FRAMEBUFFER);
        }
    }
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, (GLuint)drawFramebuffer);
    glBindTexture(GL_TEXTURE_RECTANGLE, (GLuint)textureBinding);
    const GLenum error = glGetError();
    if (error == GL_NO_ERROR && framebufferStatus == GL_FRAMEBUFFER_COMPLETE) return true;
    delete_metal_slot(slot);
    return false;
}

static bool poll_metal_slots(RBGL *gl) {
    for (size_t i = 0; i < RB_GL_METAL_SLOTS; ++i) {
        struct RBGLMetalSlot *slot = &gl->metalSlots[i];
        if (!slot->fence) continue;
        const GLenum status = glClientWaitSync(slot->fence, 0, 0);
        if (status == GL_TIMEOUT_EXPIRED) continue;
        if (status != GL_ALREADY_SIGNALED && status != GL_CONDITION_SATISFIED) return false;
        glDeleteSync(slot->fence);
        slot->fence = NULL;
        if (slot->publishable && (!gl->latestMetal || slot->lease->sequence > gl->latestMetal->lease->sequence)) {
            gl->latestMetal = slot;
        }
        slot->publishable = false;
    }
    return true;
}

static struct RBGLMetalSlot *available_metal_slot(RBGL *gl, unsigned width, unsigned height) {
    struct RBGLMetalSlot *available = NULL;
    for (size_t i = 0; i < RB_GL_METAL_SLOTS; ++i) {
        struct RBGLMetalSlot *slot = &gl->metalSlots[i];
        if (slot == gl->latestMetal || slot->fence) continue;
        if (slot->lease) {
            if (atomic_load_explicit(&slot->lease->references, memory_order_acquire) != 1) continue;
            if (slot->lease->width == width && slot->lease->height == height) return slot;
        }
        if (!available) available = slot;
    }
    return available;
}

static void set_scissor(const RBGL *gl, bool enabled) {
    if (gl->indexedScissor) {
        if (enabled) glEnablei(GL_SCISSOR_TEST, 0);
        else glDisablei(GL_SCISSOR_TEST, 0);
    } else {
        if (enabled) glEnable(GL_SCISSOR_TEST);
        else glDisable(GL_SCISSOR_TEST);
    }
}

bool rb_gl_submit_metal_frame(RBGL *gl, unsigned width, unsigned height, bool bottomLeftOrigin, uint64_t sequence) {
    if (!rb_gl_metal_delivery_enabled(gl)) return false;
    if (CGLGetCurrentContext() != gl->context || !width || !height || width > gl->width || height > gl->height ||
        !poll_metal_slots(gl)) return disable_faulted_metal_delivery(gl);
    struct RBGLMetalSlot *slot = available_metal_slot(gl, width, height);
    if (!slot) return true;
    if (!prepare_metal_slot(gl, slot, width, height)) return disable_faulted_metal_delivery(gl);

    GLint readFramebuffer, drawFramebuffer, readBuffer;
    glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &readFramebuffer);
    glGetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &drawFramebuffer);
    const GLboolean scissoring = gl->indexedScissor ? glIsEnabledi(GL_SCISSOR_TEST, 0) : glIsEnabled(GL_SCISSOR_TEST);
    glBindFramebuffer(GL_READ_FRAMEBUFFER, gl->framebuffer);
    glGetIntegerv(GL_READ_BUFFER, &readBuffer);
    glReadBuffer(GL_COLOR_ATTACHMENT0);
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, slot->framebuffer);
    if (scissoring) set_scissor(gl, false);
    glBlitFramebuffer(0, 0, (GLint)width, (GLint)height, 0, 0, (GLint)width, (GLint)height, GL_COLOR_BUFFER_BIT, GL_NEAREST);
    slot->fence = glFenceSync(GL_SYNC_GPU_COMMANDS_COMPLETE, 0);
    glFlush();
    if (scissoring) set_scissor(gl, true);
    glReadBuffer((GLenum)readBuffer);
    glBindFramebuffer(GL_READ_FRAMEBUFFER, (GLuint)readFramebuffer);
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, (GLuint)drawFramebuffer);

    const GLenum error = glGetError();
    if (!slot->fence || error != GL_NO_ERROR) {
        // A blit without a fence must still finish before its backing storage can be released.
        if (!slot->fence) glFinish();
        return disable_faulted_metal_delivery(gl);
    }
    slot->lease->sequence = sequence;
    slot->lease->bottomLeftOrigin = bottomLeftOrigin;
    slot->publishable = true;
    return true;
}

RBGLMetalFrame rb_gl_acquire_metal_frame(RBGL *gl) {
    if (!rb_gl_metal_delivery_enabled(gl)) return (RBGLMetalFrame){0};
    void *previous;
    if (!rb_gl_enter(gl, &previous)) {
        (void)disable_faulted_metal_delivery(gl);
        return (RBGLMetalFrame){0};
    }
    const bool ready = poll_metal_slots(gl);
    rb_gl_leave(previous);
    if (!ready) {
        (void)disable_faulted_metal_delivery(gl);
        return (RBGLMetalFrame){0};
    }
    if (!gl->latestMetal) return (RBGLMetalFrame){0};
    RBGLFrameLease *lease = gl->latestMetal->lease;
    atomic_fetch_add_explicit(&lease->references, 1, memory_order_relaxed);
    return (RBGLMetalFrame){.lease = lease, .surface = (void *)lease->surface, .width = lease->width,
                            .height = lease->height, .sequence = lease->sequence, .bottomLeftOrigin = lease->bottomLeftOrigin};
}

bool rb_gl_read_retained_metal_frame(const RBGLFrameLease *lease, uint8_t *rgba, size_t capacity) {
    if (!lease || !rgba || !lease->height) return false;
    IOSurfaceRef surface = lease->surface;
    const size_t packedStride = (size_t)lease->width * 4;
    const size_t sourceStride = IOSurfaceGetBytesPerRow(surface);
    const size_t height = lease->height;
    if (packedStride > capacity / height || sourceStride < packedStride ||
        sourceStride > IOSurfaceGetAllocSize(surface) / height) return false;
    if (IOSurfaceLock(surface, kIOSurfaceLockReadOnly, NULL) != KERN_SUCCESS) return false;

    const uint8_t *pixels = IOSurfaceGetBaseAddress(surface);
    if (pixels) {
        for (size_t y = 0; y < height; ++y) {
            const size_t sourceY = lease->bottomLeftOrigin ? height - 1 - y : y;
            const uint8_t *source = pixels + sourceY * sourceStride;
            uint8_t *target = rgba + y * packedStride;
            for (size_t x = 0; x < packedStride; x += 4) {
                target[x] = source[x + 2];
                target[x + 1] = source[x + 1];
                target[x + 2] = source[x];
                target[x + 3] = 255;
            }
        }
    }
    const kern_return_t unlocked = IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, NULL);
    return pixels != NULL && unlocked == KERN_SUCCESS;
}

#pragma clang diagnostic pop
#endif
