#ifndef RETRO_HARDWARE_H
#define RETRO_HARDWARE_H

#include "RetroVideo.h"

/* Owned by the session and used synchronously on its core thread. */
struct RBHardwareContext {
#if defined(HANDHELD_NATIVE_OPENGL) || defined(HANDHELD_NATIVE_VULKAN)
    struct retro_hw_render_callback callback;
    bool requested;
    bool ready;
#else
    bool unavailable;
#endif
#ifdef HANDHELD_NATIVE_OPENGL
    struct RBGL *gl;
#endif
#ifdef HANDHELD_NATIVE_VULKAN
    struct RBVK *vk;
#endif
};

__attribute__((visibility("hidden"))) bool rb_hardware_enter(struct RBHardwareContext *context, void **previous);
__attribute__((visibility("hidden"))) void rb_hardware_leave(struct RBHardwareContext *context, void *previous);
__attribute__((visibility("hidden"))) void rb_hardware_notify_destroy(struct RBHardwareContext *context);
__attribute__((visibility("hidden"))) struct RBHardwareVideo rb_hardware_video(const struct RBHardwareContext *context);

__attribute__((visibility("hidden"))) bool rb_session_start_graphics(RBSession *session);
__attribute__((visibility("hidden"))) void rb_session_check_graphics(RBSession *session);

#ifdef HANDHELD_NATIVE_OPENGL
enum RBOpenGLRequest {
    RB_GL_REQUEST_REJECTED,
    RB_GL_REQUEST_ACCEPTED,
    RB_GL_REQUEST_CONTEXT_FAILED,
};

__attribute__((visibility("hidden"))) enum RBOpenGLRequest rb_hardware_request_gl(
    struct RBHardwareContext *context, unsigned resolution, struct retro_hw_render_callback *renderer,
    retro_hw_get_current_framebuffer_t getFramebuffer, char *error, size_t errorCapacity);
__attribute__((visibility("hidden"))) uintptr_t rb_hardware_gl_framebuffer(
    struct RBHardwareContext *context, const struct retro_game_geometry *geometry, bool *resizeFailed);
__attribute__((visibility("hidden"))) bool rb_hardware_start_gl(struct RBHardwareContext *context, const bool *failed);
__attribute__((visibility("hidden"))) void rb_hardware_close_gl(struct RBHardwareContext *context);
#endif

#ifdef HANDHELD_NATIVE_VULKAN
__attribute__((visibility("hidden"))) bool rb_hardware_request_vulkan(
    struct RBHardwareContext *context, struct retro_hw_render_callback *renderer, retro_hw_get_proc_address_t getProcAddress);
__attribute__((visibility("hidden"))) retro_proc_address_t rb_hardware_vulkan_proc_address(
    struct RBHardwareContext *context, const char *symbol);
__attribute__((visibility("hidden"))) bool rb_hardware_prepare_vulkan(
    struct RBHardwareContext *context, const char *libraryPath, bool preferMetal, char *error, size_t errorCapacity);
__attribute__((visibility("hidden"))) bool rb_hardware_start_vulkan(struct RBHardwareContext *context);
__attribute__((visibility("hidden"))) void rb_hardware_close_vulkan(struct RBHardwareContext *context);
#endif

#endif
