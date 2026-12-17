#ifndef HANDHELD_STUDIO_RETRO_GL_H
#define HANDHELD_STUDIO_RETRO_GL_H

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

#endif
