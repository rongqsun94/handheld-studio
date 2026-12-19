#ifndef HANDHELD_STUDIO_RETRO_GL_H
#define HANDHELD_STUDIO_RETRO_GL_H

#include "RetroBridge.h"
#include "vendor/libretro.h"

typedef struct RBGL RBGL;

/* The caller serializes access and keeps the context current during core calls. */
RBGL *rb_gl_create(unsigned major, unsigned minor, bool depth, bool stencil, char *error, size_t capacity);
bool rb_gl_enter(RBGL *gl, void **previous);
void rb_gl_leave(void *previous);
void rb_gl_destroy(RBGL *gl);

/* The framebuffer name stays stable across successful resizes. */
bool rb_gl_resize(RBGL *gl, unsigned width, unsigned height);
uintptr_t rb_gl_framebuffer(const RBGL *gl);
retro_proc_address_t RETRO_CALLCONV rb_gl_proc_address(const char *symbol);

/* The destination has width * height * 4 bytes. Its rows are top-down RGBA. */
bool rb_gl_read_frame(RBGL *gl, unsigned width, unsigned height, bool bottomLeftOrigin, uint8_t *rgba);

bool rb_gl_set_metal_delivery(RBGL *gl, bool enabled);
bool rb_gl_metal_delivery_enabled(const RBGL *gl);
/* A busy pool drops the incoming frame without disabling delivery. */
bool rb_gl_submit_metal_frame(RBGL *gl, unsigned width, unsigned height, bool bottomLeftOrigin, uint64_t sequence);
/* Acquire on the core owner and keep the lease until Metal finishes sampling. */
RBGLMetalFrame rb_gl_acquire_metal_frame(RBGL *gl);
/* Leases remain valid after the GL context closes. Reads copy top-down, tightly packed RGBA8. */
bool rb_gl_read_retained_metal_frame(const RBGLFrameLease *lease, uint8_t *rgba, size_t capacity);
void rb_gl_release_metal_frame(RBGLFrameLease *lease);

#endif
