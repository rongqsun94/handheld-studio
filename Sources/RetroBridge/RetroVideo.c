#include "RetroVideo.h"
#include "RetroSession.h"
#include "Studio3DSFrameAtlas.h"
#ifdef HANDHELD_NATIVE_OPENGL
#include "RetroGL.h"
#endif
#ifdef HANDHELD_NATIVE_VULKAN
#include "RetroVK.h"
#endif

#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#define RB_MAX_FRAME_DIMENSION 8192
#define RB_RGBA_BYTES_PER_PIXEL 4

struct RBSoftwareFrameLease {
    atomic_uint references;
    uint8_t *pixels;
    size_t capacity;
    RBFrame frame;
    RB3DSAnaglyphLayout anaglyph;
};

enum RBVideoResult {
    RB_VIDEO_ACCEPTED,
    RB_VIDEO_INVALID_LAYOUT,
    RB_VIDEO_OUT_OF_MEMORY,
    RB_VIDEO_READBACK_FAILED,
};

struct RBVideoSubmission {
    enum RBVideoResult result;
    const char *rendererError;
};

static const RB3DSAnaglyphLayout nativeAnaglyphLayout = {
    .active = true,
    .left = {0, 0, STUDIO_3DS_TOP_WIDTH, STUDIO_3DS_SCREEN_HEIGHT},
    .right = {0, STUDIO_3DS_SCREEN_HEIGHT, STUDIO_3DS_TOP_WIDTH, STUDIO_3DS_SCREEN_HEIGHT},
    .touch = {(STUDIO_3DS_TOP_WIDTH - STUDIO_3DS_TOUCH_WIDTH) / 2, STUDIO_3DS_SCREEN_HEIGHT * 2,
              STUDIO_3DS_TOUCH_WIDTH, STUDIO_3DS_SCREEN_HEIGHT},
    .width = STUDIO_3DS_TOP_WIDTH,
    .height = STUDIO_3DS_SCREEN_HEIGHT * 2,
};

static size_t pixel_size(enum retro_pixel_format format) {
    switch (format) {
        case RETRO_PIXEL_FORMAT_XRGB8888: return 4;
        case RETRO_PIXEL_FORMAT_0RGB1555:
        case RETRO_PIXEL_FORMAT_RGB565: return 2;
        default: return 0;
    }
}

bool rb_video_layout(unsigned width, unsigned height, const struct RBSoftwareVideo *software,
                     struct RBVideoLayout *layout) {
    if (!width || !height || width > RB_MAX_FRAME_DIMENSION || height > RB_MAX_FRAME_DIMENSION) return false;

    const size_t stride = (size_t)width * RB_RGBA_BYTES_PER_PIXEL;
    if (stride > SIZE_MAX / height) return false;
    if (software) {
        const size_t bytesPerPixel = pixel_size(software->format);
        if (!software->pixels || !bytesPerPixel || software->pitch < width * bytesPerPixel ||
            software->pitch > SIZE_MAX / height) return false;
    }

    *layout = (struct RBVideoLayout){width, height, stride, stride * height};
    return true;
}

static uint8_t expand_five(unsigned value) {
    return (uint8_t)((value << 3) | (value >> 2));
}

static uint8_t expand_six(unsigned value) {
    return (uint8_t)((value << 2) | (value >> 4));
}

void rb_video_pack_rgba(const struct RBSoftwareVideo *software, const struct RBVideoLayout *layout,
                        uint8_t *destination) {
    const size_t bytesPerPixel = pixel_size(software->format);
    const bool is32Bit = software->format == RETRO_PIXEL_FORMAT_XRGB8888;
    const bool isRGB565 = software->format == RETRO_PIXEL_FORMAT_RGB565;
    for (unsigned row = 0; row < layout->height; row++) {
        const uint8_t *source = (const uint8_t *)software->pixels + row * software->pitch;
        uint8_t *pixel = destination + row * layout->stride;
        for (unsigned column = 0; column < layout->width;
             column++, source += bytesPerPixel, pixel += RB_RGBA_BYTES_PER_PIXEL) {
            if (is32Bit) {
                uint32_t packed;
                memcpy(&packed, source, sizeof(packed));
                pixel[0] = (uint8_t)(packed >> 16);
                pixel[1] = (uint8_t)(packed >> 8);
                pixel[2] = (uint8_t)packed;
            } else {
                uint16_t packed;
                memcpy(&packed, source, sizeof(packed));
                pixel[0] = expand_five((packed >> (isRGB565 ? 11 : 10)) & 31);
                pixel[1] = isRGB565 ? expand_six((packed >> 5) & 63) : expand_five((packed >> 5) & 31);
                pixel[2] = expand_five(packed & 31);
            }
            pixel[3] = 255;
        }
    }
}

static RBSoftwareFrameLease *available_slot(struct RBSoftwareFramePool *pool, size_t byteCount) {
    for (size_t index = 0; index < RB_SOFTWARE_FRAME_SLOTS; ++index) {
        RBSoftwareFrameLease *lease = pool->slots[index];
        if (!lease) {
            lease = calloc(1, sizeof(*lease));
            if (!lease) continue;
            atomic_init(&lease->references, 1);
            pool->slots[index] = lease;
        }
        // The pool owns one reference. All consumers must release before reuse.
        if (atomic_load_explicit(&lease->references, memory_order_acquire) != 1) continue;
        if (byteCount > lease->capacity) {
            uint8_t *pixels = realloc(lease->pixels, byteCount);
            if (!pixels) continue;
            lease->pixels = pixels;
            lease->capacity = byteCount;
        }
        return lease;
    }
    return NULL;
}

bool rb_software_video_publish(struct RBSoftwareFramePool *pool, const struct RBSoftwareVideo *software,
                               const struct RBVideoLayout *layout, uint64_t sequence, RBFrame *frame) {
    RBSoftwareFrameLease *lease = available_slot(pool, layout->byteCount);
    if (!lease) return false;
    rb_video_pack_rgba(software, layout, lease->pixels);
    lease->frame = (RBFrame){lease->pixels, layout->width, layout->height, layout->stride, sequence};
    lease->anaglyph = (RB3DSAnaglyphLayout){0};
    pool->latest = lease;
    *frame = lease->frame;
    return true;
}

RBSoftwareFrameLease *rb_software_video_acquire(struct RBSoftwareFramePool *pool, RBFrame scratch) {
    if (pool->scratchPending) {
        // A duplicate callback may be the only output after this scratch frame.
        const size_t byteCount = scratch.stride * scratch.height;
        RBSoftwareFrameLease *slot = available_slot(pool, byteCount);
        if (!slot) return NULL;
        memcpy(slot->pixels, scratch.pixels, byteCount);
        slot->frame = scratch;
        slot->frame.pixels = slot->pixels;
        slot->anaglyph = (RB3DSAnaglyphLayout){0};
        pool->latest = slot;
        pool->scratchPending = false;
    }
    RBSoftwareFrameLease *lease = pool->latest;
    if (lease) atomic_fetch_add_explicit(&lease->references, 1, memory_order_relaxed);
    return lease;
}

void rb_software_video_invalidate(struct RBSoftwareFramePool *pool) {
    pool->latest = NULL;
    pool->scratchPending = false;
}

RBFrame rb_software_frame(const RBSoftwareFrameLease *lease) {
    return lease ? lease->frame : (RBFrame){0};
}

RB3DSAnaglyphLayout rb_software_frame_3ds_anaglyph(const RBSoftwareFrameLease *lease) {
    return lease ? lease->anaglyph : (RB3DSAnaglyphLayout){0};
}

static bool same_region(RBFrameRect lhs, RBFrameRect rhs) {
    return lhs.x == rhs.x && lhs.y == rhs.y && lhs.width == rhs.width && lhs.height == rhs.height;
}

bool rb_copy_software_3ds_anaglyph(RBFrame atlas, RB3DSAnaglyphLayout layout, uint8_t *rgba, size_t capacity) {
    const size_t stride = STUDIO_3DS_TOP_WIDTH * RB_RGBA_BYTES_PER_PIXEL;
    if (!atlas.pixels || !rgba || !layout.active || layout.width != nativeAnaglyphLayout.width ||
        layout.height != nativeAnaglyphLayout.height || !same_region(layout.left, nativeAnaglyphLayout.left) ||
        !same_region(layout.right, nativeAnaglyphLayout.right) || !same_region(layout.touch, nativeAnaglyphLayout.touch) ||
        atlas.width != layout.width || atlas.height != STUDIO_3DS_SCREEN_HEIGHT * 3 || atlas.stride != stride ||
        capacity < stride * layout.height) return false;

    for (unsigned row = 0; row < STUDIO_3DS_SCREEN_HEIGHT; ++row) {
        const uint8_t *left = atlas.pixels + (layout.left.y + row) * stride;
        const uint8_t *right = atlas.pixels + (layout.right.y + row) * stride;
        uint8_t *top = rgba + row * stride;
        for (size_t pixel = 0; pixel < stride; pixel += RB_RGBA_BYTES_PER_PIXEL) {
            top[pixel] = left[pixel];
            top[pixel + 1] = right[pixel + 1];
            top[pixel + 2] = right[pixel + 2];
            top[pixel + 3] = 255;
        }
        const uint8_t *touch = atlas.pixels + (layout.touch.y + row) * stride;
        uint8_t *bottom = rgba + (STUDIO_3DS_SCREEN_HEIGHT + row) * stride;
        memcpy(bottom, touch, stride);
        for (size_t alpha = 3; alpha < stride; alpha += RB_RGBA_BYTES_PER_PIXEL) bottom[alpha] = 255;
    }
    return true;
}

void rb_release_software_frame(RBSoftwareFrameLease *lease) {
    if (!lease || atomic_fetch_sub_explicit(&lease->references, 1, memory_order_acq_rel) != 1) return;
    free(lease->pixels);
    free(lease);
}

void rb_software_video_destroy(struct RBSoftwareFramePool *pool) {
    for (size_t index = 0; index < RB_SOFTWARE_FRAME_SLOTS; ++index) {
        rb_release_software_frame(pool->slots[index]);
    }
}

static bool reserve_scratch(struct RBVideoOutput *output, size_t byteCount) {
    if (byteCount <= output->scratchCapacity) return true;
    uint8_t *pixels = realloc(output->scratch, byteCount);
    if (!pixels) return false;
    output->scratch = pixels;
    output->scratchCapacity = byteCount;
    return true;
}

static bool rb_video_receive_3ds_anaglyph(struct RBVideoOutput *output, const struct Studio3DSAnaglyphFrame *source) {
    const size_t stride = STUDIO_3DS_TOP_WIDTH * RB_RGBA_BYTES_PER_PIXEL;
    const size_t eyeBytes = stride * STUDIO_3DS_SCREEN_HEIGHT;
    const size_t touchStride = STUDIO_3DS_TOUCH_WIDTH * RB_RGBA_BYTES_PER_PIXEL;
    const unsigned atlasHeight = STUDIO_3DS_SCREEN_HEIGHT * 3;
    if (!output->anaglyphAtlasEnabled || !output->softwareLeases || !source || !source->left.pixels ||
        !source->right.pixels || !source->touch.pixels || source->left.byteCount != eyeBytes ||
        source->right.byteCount != eyeBytes || source->touch.byteCount != touchStride * STUDIO_3DS_SCREEN_HEIGHT) {
        return false;
    }

    RBSoftwareFrameLease *lease = available_slot(&output->software, stride * atlasHeight);
    if (!lease) return false;
    memcpy(lease->pixels, source->left.pixels, eyeBytes);
    memcpy(lease->pixels + eyeBytes, source->right.pixels, eyeBytes);
    uint8_t *touch = lease->pixels + eyeBytes * 2;
    const size_t margin = nativeAnaglyphLayout.touch.x * RB_RGBA_BYTES_PER_PIXEL;
    for (unsigned row = 0; row < STUDIO_3DS_SCREEN_HEIGHT; ++row, touch += stride) {
        memset(touch, 0, margin);
        memcpy(touch + margin, source->touch.pixels + row * touchStride, touchStride);
        memset(touch + margin + touchStride, 0, stride - margin - touchStride);
    }
    const uint64_t sequence = output->frame.sequence + 1;
    lease->frame = (RBFrame){lease->pixels, STUDIO_3DS_TOP_WIDTH, atlasHeight, stride, sequence};
    lease->anaglyph = nativeAnaglyphLayout;
    output->software.latest = lease;
    output->software.scratchPending = false;
    output->frame = (RBFrame){NULL, nativeAnaglyphLayout.width, nativeAnaglyphLayout.height, stride, sequence};
    return true;
}

static bool materialize_anaglyph(struct RBVideoOutput *output) {
    const RBSoftwareFrameLease *lease = output->software.latest;
    if (output->frame.pixels || !lease || !lease->anaglyph.active) return true;
    const size_t bytes = output->frame.stride * output->frame.height;
    if (!reserve_scratch(output, bytes) ||
        !rb_copy_software_3ds_anaglyph(lease->frame, lease->anaglyph, output->scratch, output->scratchCapacity)) {
        return false;
    }
    output->frame.pixels = output->scratch;
    return true;
}

void rb_video_invalidate_software(struct RBVideoOutput *output) {
    /* State restore/reset retire the pool's presentation without retiring the
     * canonical RBFrame that earlier code could still read until a new frame. */
    (void)materialize_anaglyph(output);
    rb_software_video_invalidate(&output->software);
}

static struct RBVideoSubmission rb_video_receive(struct RBVideoOutput *output, const struct RBHardwareVideo *hardware,
                                                unsigned width, unsigned height, const struct RBSoftwareVideo *software) {
    (void)hardware;
    struct RBVideoLayout layout;
    if (!rb_video_layout(width, height, software, &layout)) {
        return (struct RBVideoSubmission){.result = RB_VIDEO_INVALID_LAYOUT};
    }

    const uint64_t sequence = output->frame.sequence + 1;
#ifdef HANDHELD_NATIVE_OPENGL
    output->deferredOpenGLReadback = false;
    if (!software && hardware->gl && hardware->ready &&
        rb_gl_submit_metal_frame(hardware->gl, width, height, hardware->bottomLeftOrigin, sequence)) {
        output->deferredOpenGLReadback = true;
#ifdef HANDHELD_NATIVE_VULKAN
        output->metal = false;
#endif
        output->frame = (RBFrame){NULL, width, height, layout.stride, sequence};
        return (struct RBVideoSubmission){0};
    }
#endif

    if (output->softwareLeases) {
        rb_software_video_invalidate(&output->software);
        if (software && rb_software_video_publish(&output->software, software, &layout, sequence, &output->frame)) {
#ifdef HANDHELD_NATIVE_VULKAN
            output->metal = false;
#endif
            return (struct RBVideoSubmission){0};
        }
    }
    if (!reserve_scratch(output, layout.byteCount)) {
        return (struct RBVideoSubmission){.result = RB_VIDEO_OUT_OF_MEMORY};
    }

    if (!software) {
        bool rendered = false;
        bool metal = false;
        const char *renderError = NULL;
#ifdef HANDHELD_NATIVE_VULKAN
        if (hardware->vk && hardware->ready) {
            rendered = rb_vk_submit_frame(hardware->vk, width, height, hardware->bottomLeftOrigin, output->scratch, &metal);
            if (!rendered) renderError = rb_vk_error(hardware->vk);
        }
        output->metal = metal;
#endif
#ifdef HANDHELD_NATIVE_OPENGL
        if (hardware->gl && hardware->ready) {
            ++output->openGLReadbacks;
            rendered = rb_gl_read_frame(hardware->gl, width, height, hardware->bottomLeftOrigin, output->scratch);
        }
#endif
        if (!rendered) return (struct RBVideoSubmission){RB_VIDEO_READBACK_FAILED, renderError};
        output->frame = (RBFrame){metal ? NULL : output->scratch, width, height, layout.stride, sequence};
        return (struct RBVideoSubmission){0};
    }

#ifdef HANDHELD_NATIVE_VULKAN
    output->metal = false;
#endif
    rb_video_pack_rgba(software, &layout, output->scratch);
    output->frame = (RBFrame){output->scratch, width, height, layout.stride, sequence};
    if (output->softwareLeases) output->software.scratchPending = true;
    return (struct RBVideoSubmission){0};
}

static RBFrame rb_video_cpu_frame(struct RBVideoOutput *output, const struct RBHardwareVideo *hardware,
                                  bool *allocationFailed) {
    (void)hardware;
    *allocationFailed = !materialize_anaglyph(output);
#ifdef HANDHELD_NATIVE_VULKAN
    /* Only callers requesting CPU pixels wait for the presented Metal frame. */
    if (output->metal && !output->frame.pixels &&
        rb_vk_read_metal_frame(hardware->vk, output->scratch, output->scratchCapacity)) {
        output->frame.pixels = output->scratch;
    }
#endif
#ifdef HANDHELD_NATIVE_OPENGL
    if (output->deferredOpenGLReadback && !output->frame.pixels) {
        const RBFrame frame = output->frame;
        void *previous;
        if (!reserve_scratch(output, frame.stride * frame.height)) {
            *allocationFailed = true;
        } else if (rb_gl_enter(hardware->gl, &previous)) {
            ++output->openGLReadbacks;
            if (rb_gl_read_frame(hardware->gl, frame.width, frame.height, hardware->bottomLeftOrigin, output->scratch)) {
                output->frame.pixels = output->scratch;
            }
            rb_gl_leave(previous);
        }
    }
#endif
    return output->frame;
}

void rb_video_destroy(struct RBVideoOutput *output) {
    rb_software_video_destroy(&output->software);
    free(output->scratch);
}

static void video_allocation_failed(RBSession *session) {
    session->failed = true;
    rb_session_set_error(session, "Could not allocate the video frame.");
}

bool rb_video_submit_3ds_anaglyph(const struct Studio3DSAnaglyphFrame *source) {
    RBSession *session = rb_session_calling();
    if (!session || session->failed || !session->core.stereoSupported || session->environment.threeDSResolution ||
        session->environment.threeDSStereoMode != RB_3DS_STEREO_ANAGLYPH) return false;
    return rb_video_receive_3ds_anaglyph(&session->video, source);
}

void RETRO_CALLCONV rb_video_refresh(const void *data, unsigned width, unsigned height, size_t pitch) {
    RBSession *session = rb_session_calling();
    if (!session || !data || session->failed) return;

    const struct RBHardwareVideo hardware = rb_hardware_video(&session->hardware);
    const struct RBSoftwareVideo software = {data, pitch, session->environment.pixelFormat};
    const struct RBVideoSubmission submission = rb_video_receive(&session->video, &hardware, width, height,
        data == RETRO_HW_FRAME_BUFFER_VALID ? NULL : &software);
    switch (submission.result) {
        case RB_VIDEO_ACCEPTED:
            break;
        case RB_VIDEO_INVALID_LAYOUT:
            session->failed = true;
            rb_session_set_error(session, "The core returned an unsupported framebuffer.");
            break;
        case RB_VIDEO_OUT_OF_MEMORY:
            video_allocation_failed(session);
            break;
        case RB_VIDEO_READBACK_FAILED:
            session->failed = true;
            rb_session_set_error(session, "%s",
                submission.rendererError && *submission.rendererError ? submission.rendererError :
                    session->environment.threeDSResolution ? "无法读取 3DS 的 Vulkan 画面。" : "无法读取 DS 的 OpenGL 画面。");
            break;
    }
}

RBFrame rb_frame(const RBSession *session) {
    if (!session) return (RBFrame){0};
    RBSession *mutableSession = (RBSession *)session;
    const struct RBHardwareVideo hardware = rb_hardware_video(&session->hardware);
    bool allocationFailed;
    const RBFrame frame = rb_video_cpu_frame(&mutableSession->video, &hardware, &allocationFailed);
    if (allocationFailed) video_allocation_failed(mutableSession);
    return frame;
}

uint64_t rb_frame_sequence(const RBSession *session) {
    return session ? session->video.frame.sequence : 0;
}

void rb_enable_software_frame_leases(RBSession *session) {
    if (!session || session->environment.dsResolution > 1 || session->environment.threeDSResolution) return;
    session->video.softwareLeases = true;
}

bool rb_set_software_3ds_anaglyph_atlas(RBSession *session, bool enabled) {
    if (!rb_3ds_stereo_supported(session) || session->environment.threeDSResolution ||
        (enabled && !session->video.softwareLeases)) return false;
    session->video.anaglyphAtlasEnabled = enabled;
    return true;
}

RBSoftwareFrameLease *rb_acquire_software_frame(RBSession *session) {
    if (!session || session->failed) return NULL;
    return rb_software_video_acquire(&session->video.software, session->video.frame);
}

bool rb_set_vulkan_metal_delivery(RBSession *session, bool enabled) {
#ifdef HANDHELD_NATIVE_VULKAN
    return session && rb_vk_set_metal_delivery(session->hardware.vk, enabled);
#else
    (void)session;
    (void)enabled;
    return false;
#endif
}

RBMetalFrame rb_acquire_metal_frame(const RBSession *session) {
#ifdef HANDHELD_NATIVE_VULKAN
    if (session && session->video.metal) return rb_vk_acquire_metal_frame(session->hardware.vk, session->video.frame.sequence);
#else
    (void)session;
#endif
    return (RBMetalFrame){0};
}

bool rb_read_retained_metal_frame(RBSession *session, const void *lease, uint8_t *rgba, size_t capacity) {
#ifdef HANDHELD_NATIVE_VULKAN
    return session && session->core.loaded && rb_vk_read_retained_metal_frame(session->hardware.vk, lease, rgba, capacity);
#else
    (void)session;
    (void)lease;
    (void)rgba;
    (void)capacity;
    return false;
#endif
}

void rb_release_metal_frame(void *lease) {
#ifdef HANDHELD_NATIVE_VULKAN
    rb_vk_release_metal_frame(lease);
#else
    (void)lease;
#endif
}

bool rb_set_opengl_metal_delivery(RBSession *session, bool enabled) {
#ifdef HANDHELD_NATIVE_OPENGL
    if (!session || !session->hardware.gl ||
        (enabled && (!session->core.loaded || !session->hardware.ready || !session->hardware.requested))) return false;
    if (enabled && !rb_gl_metal_delivery_enabled(session->hardware.gl)) {
        session->video.openGLPresentationFloor = session->video.frame.sequence;
    }
    return rb_gl_set_metal_delivery(session->hardware.gl, enabled);
#else
    (void)session;
    (void)enabled;
    return false;
#endif
}

bool rb_opengl_metal_delivery_enabled(const RBSession *session) {
#ifdef HANDHELD_NATIVE_OPENGL
    return session && rb_gl_metal_delivery_enabled(session->hardware.gl);
#else
    (void)session;
    return false;
#endif
}

RBGLMetalFrame rb_acquire_opengl_metal_frame(RBSession *session) {
#ifdef HANDHELD_NATIVE_OPENGL
    if (rb_opengl_metal_delivery_enabled(session)) {
        RBGLMetalFrame frame = rb_gl_acquire_metal_frame(session->hardware.gl);
        if (frame.lease && frame.sequence > session->video.openGLPresentationFloor) return frame;
        rb_gl_release_metal_frame(frame.lease);
    }
#else
    (void)session;
#endif
    return (RBGLMetalFrame){0};
}

bool rb_read_retained_opengl_metal_frame(const RBGLFrameLease *lease, uint8_t *rgba, size_t capacity) {
#ifdef HANDHELD_NATIVE_OPENGL
    return rb_gl_read_retained_metal_frame(lease, rgba, capacity);
#else
    (void)lease;
    (void)rgba;
    (void)capacity;
    return false;
#endif
}

void rb_release_opengl_metal_frame(RBGLFrameLease *lease) {
#ifdef HANDHELD_NATIVE_OPENGL
    rb_gl_release_metal_frame(lease);
#else
    (void)lease;
#endif
}

uint64_t rb_opengl_readback_count(const RBSession *session) {
#ifdef HANDHELD_NATIVE_OPENGL
    return session ? session->video.openGLReadbacks : 0;
#else
    (void)session;
    return 0;
#endif
}

double rb_aspect_ratio(const RBSession *session) {
    if (!session) {
        return 0;
    }
    const double aspect = session->environment.av.geometry.aspect_ratio;
    if (isfinite(aspect) && aspect > 0) {
        return aspect;
    }
    return session->video.frame.height ? (double)session->video.frame.width / session->video.frame.height : 0;
}
