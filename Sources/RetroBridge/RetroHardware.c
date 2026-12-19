#include "RetroHardware.h"
#include "RetroSession.h"
#ifdef HANDHELD_NATIVE_OPENGL
#include "RetroGL.h"
#endif
#ifdef HANDHELD_NATIVE_VULKAN
#include "RetroVK.h"
#endif

bool rb_hardware_enter(struct RBHardwareContext *context, void **previous) {
    *previous = NULL;
#ifdef HANDHELD_NATIVE_OPENGL
    if (context->gl) return rb_gl_enter(context->gl, previous);
#else
    (void)context;
#endif
    return true;
}

void rb_hardware_leave(struct RBHardwareContext *context, void *previous) {
#ifdef HANDHELD_NATIVE_OPENGL
    if (context->gl) rb_gl_leave(previous);
#else
    (void)context;
    (void)previous;
#endif
}

void rb_hardware_notify_destroy(struct RBHardwareContext *context) {
#if defined(HANDHELD_NATIVE_OPENGL) || defined(HANDHELD_NATIVE_VULKAN)
    if (context->ready && context->requested && context->callback.context_destroy) {
        context->callback.context_destroy();
    }
#else
    (void)context;
#endif
}

struct RBHardwareVideo rb_hardware_video(const struct RBHardwareContext *context) {
#if defined(HANDHELD_NATIVE_OPENGL) || defined(HANDHELD_NATIVE_VULKAN)
    return (struct RBHardwareVideo){
        .ready = context->ready && context->requested,
        .bottomLeftOrigin = context->callback.bottom_left_origin,
#ifdef HANDHELD_NATIVE_OPENGL
        .gl = context->gl,
#endif
#ifdef HANDHELD_NATIVE_VULKAN
        .vk = context->vk,
#endif
    };
#else
    (void)context;
    return (struct RBHardwareVideo){0};
#endif
}

#ifdef HANDHELD_NATIVE_OPENGL
enum RBOpenGLRequest rb_hardware_request_gl(struct RBHardwareContext *context, unsigned resolution,
                                           struct retro_hw_render_callback *renderer,
                                           retro_hw_get_current_framebuffer_t getFramebuffer,
                                           char *error, size_t errorCapacity) {
    if (resolution < 2 || !renderer) return RB_GL_REQUEST_REJECTED;
    if (renderer->context_type == RETRO_HW_CONTEXT_NONE) {
        context->requested = false;
        return RB_GL_REQUEST_ACCEPTED;
    }
    if (renderer->context_type != RETRO_HW_CONTEXT_OPENGL_CORE || !renderer->context_reset || context->gl) {
        return RB_GL_REQUEST_REJECTED;
    }
    context->gl = rb_gl_create(renderer->version_major, renderer->version_minor, renderer->depth, renderer->stencil,
                              error, errorCapacity);
    if (!context->gl) return RB_GL_REQUEST_CONTEXT_FAILED;
    renderer->get_current_framebuffer = getFramebuffer;
    renderer->get_proc_address = rb_gl_proc_address;
    context->callback = *renderer;
    context->requested = true;
    return RB_GL_REQUEST_ACCEPTED;
}

uintptr_t rb_hardware_gl_framebuffer(struct RBHardwareContext *context, const struct retro_game_geometry *geometry,
                                     bool *resizeFailed) {
    *resizeFailed = false;
    if (!context->gl) return 0;
    *resizeFailed = !rb_gl_resize(context->gl, geometry->base_width, geometry->base_height);
    return rb_gl_framebuffer(context->gl);
}

bool rb_hardware_start_gl(struct RBHardwareContext *context, const bool *failed) {
    void *previous;
    if (!rb_hardware_enter(context, &previous)) return false;
    if (context->callback.get_current_framebuffer() && !*failed) {
        context->ready = true;
        context->callback.context_reset();
    }
    rb_hardware_leave(context, previous);
    return true;
}

void rb_hardware_close_gl(struct RBHardwareContext *context) {
    rb_gl_destroy(context->gl);
}
#endif

#ifdef HANDHELD_NATIVE_VULKAN
bool rb_hardware_request_vulkan(struct RBHardwareContext *context, struct retro_hw_render_callback *renderer,
                                retro_hw_get_proc_address_t getProcAddress) {
    if (!renderer) return false;
    if (renderer->context_type == RETRO_HW_CONTEXT_NONE) {
        context->requested = false;
        return true;
    }
    if (renderer->context_type != RETRO_HW_CONTEXT_VULKAN || !renderer->context_reset || context->requested) return false;
    renderer->get_current_framebuffer = NULL;
    renderer->get_proc_address = getProcAddress;
    context->callback = *renderer;
    context->requested = true;
    return true;
}

retro_proc_address_t rb_hardware_vulkan_proc_address(struct RBHardwareContext *context, const char *symbol) {
    return context->vk ? rb_vk_proc_address(context->vk, symbol) : NULL;
}

bool rb_hardware_prepare_vulkan(struct RBHardwareContext *context, const char *libraryPath, bool preferMetal,
                                char *error, size_t errorCapacity) {
    context->vk = rb_vk_create(libraryPath, preferMetal, error, errorCapacity);
    return context->vk != NULL;
}

bool rb_hardware_start_vulkan(struct RBHardwareContext *context) {
    if (!context->requested || !rb_vk_initialize(context->vk)) return false;
    context->ready = true;
    context->callback.context_reset();
    return true;
}

void rb_hardware_close_vulkan(struct RBHardwareContext *context) {
    rb_vk_destroy(context->vk);
}
#endif

#ifdef HANDHELD_NATIVE_OPENGL
static uintptr_t RETRO_CALLCONV get_gl_framebuffer(void) {
    RBSession *session = rb_session_calling();
    if (!session) return 0;
    bool resizeFailed;
    const uintptr_t framebuffer = rb_hardware_gl_framebuffer(&session->hardware, &session->environment.av.geometry,
                                                              &resizeFailed);
    if (resizeFailed) {
        rb_session_set_ds_error(session, RB_DS_LAUNCH_OPENGL_INITIALIZATION_FAILED, "无法为 DS 高清画面分配 OpenGL 帧缓冲。");
        session->failed = true;
    }
    return framebuffer;
}
#endif

#ifdef HANDHELD_NATIVE_VULKAN
static retro_proc_address_t RETRO_CALLCONV get_vk_proc_address(const char *symbol) {
    RBSession *session = rb_session_calling();
    return session ? rb_hardware_vulkan_proc_address(&session->hardware, symbol) : NULL;
}
#endif

bool rb_environment_request_hardware(struct retro_hw_render_callback *renderer) {
#if defined(HANDHELD_NATIVE_OPENGL) || defined(HANDHELD_NATIVE_VULKAN)
    RBSession *session = rb_session_calling();
    if (!session) return false;
#endif
#ifdef HANDHELD_NATIVE_VULKAN
    if (session->hardware.vk) return rb_hardware_request_vulkan(&session->hardware, renderer, get_vk_proc_address);
#endif
#ifdef HANDHELD_NATIVE_OPENGL
    const enum RBOpenGLRequest result = rb_hardware_request_gl(&session->hardware, session->environment.dsResolution,
        renderer, get_gl_framebuffer, session->error, sizeof(session->error));
    if (result == RB_GL_REQUEST_CONTEXT_FAILED) {
        session->dsLaunchDiagnostic.reason = RB_DS_LAUNCH_OPENGL_INITIALIZATION_FAILED;
    }
    return result == RB_GL_REQUEST_ACCEPTED;
#else
    (void)renderer;
    return false;
#endif
}

#ifdef HANDHELD_NATIVE_VULKAN
struct RBVK *rb_environment_vulkan(void) {
    RBSession *session = rb_session_calling();
    return session ? session->hardware.vk : NULL;
}
#endif

static void set_gl_enter_failure(RBSession *session) {
    rb_session_set_ds_error(session, RB_DS_LAUNCH_OPENGL_INITIALIZATION_FAILED, "无法启用 DS 的 OpenGL 渲染上下文。");
    session->failed = true;
}

bool rb_session_enter_graphics(RBSession *session, void **previous) {
    if (rb_hardware_enter(&session->hardware, previous)) return true;
    set_gl_enter_failure(session);
    return false;
}

void rb_session_leave_graphics(RBSession *session, void *previous) {
    rb_hardware_leave(&session->hardware, previous);
}

bool rb_session_start_graphics(RBSession *session) {
#if !defined(HANDHELD_NATIVE_OPENGL) && !defined(HANDHELD_NATIVE_VULKAN)
    (void)session;
#endif
#ifdef HANDHELD_NATIVE_VULKAN
    if (session->hardware.vk) {
        if (!rb_hardware_start_vulkan(&session->hardware)) {
            const char *reason = rb_vk_error(session->hardware.vk);
            rb_session_set_error(session, "%s", reason && *reason ? reason : "无法初始化 3DS 的 Vulkan 渲染器。");
            return false;
        }
        if (!session->hardware.requested || session->failed || session->environment.shutdown) {
            if (!session->error[0]) {
                rb_session_set_error(session, "%s", session->environment.diagnostic[0] ? session->environment.diagnostic : "3DS 的 Vulkan 内核无法启动游戏。");
            }
            return false;
        }
    }
#endif
#ifdef HANDHELD_NATIVE_OPENGL
    if (session->environment.dsResolution > 1) {
        if (!session->hardware.requested || !session->hardware.gl) {
            session->dsLaunchDiagnostic.reason = RB_DS_LAUNCH_OPENGL_INITIALIZATION_FAILED;
            if (!session->error[0]) rb_session_set_error(session, "DS 内核未能启用 OpenGL 高清渲染。");
            return false;
        }
        if (!rb_hardware_start_gl(&session->hardware, &session->failed)) {
            set_gl_enter_failure(session);
            return false;
        }
        if (!session->hardware.ready || !session->hardware.requested || session->failed || session->environment.shutdown) {
            session->dsLaunchDiagnostic.reason = RB_DS_LAUNCH_OPENGL_INITIALIZATION_FAILED;
            if (!session->error[0]) {
                rb_session_set_error(session, "%s", session->environment.diagnostic[0] ? session->environment.diagnostic : "无法初始化 DS 的 OpenGL 渲染器。");
            }
            return false;
        }
    }
#endif
    return true;
}

void rb_session_check_graphics(RBSession *session) {
#if !defined(HANDHELD_NATIVE_OPENGL) && !defined(HANDHELD_NATIVE_VULKAN)
    (void)session;
#endif
#ifdef HANDHELD_NATIVE_OPENGL
    if (session->environment.dsResolution > 1 && !session->hardware.requested && !session->environment.shutdown) {
        if (!session->error[0]) rb_session_set_error(session, "DS 的 OpenGL 渲染已中断。可使用原始分辨率重新启动。");
        session->failed = true;
    }
#endif
#ifdef HANDHELD_NATIVE_VULKAN
    if (session->hardware.vk && !session->hardware.requested && !session->environment.shutdown) {
        if (!session->error[0]) rb_session_set_error(session, "3DS 的 Vulkan 渲染已中断。可使用原始模式重新启动。");
        session->failed = true;
    }
#endif
}
