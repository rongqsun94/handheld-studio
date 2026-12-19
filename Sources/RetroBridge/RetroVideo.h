#ifndef RETRO_VIDEO_H
#define RETRO_VIDEO_H

#include "RetroBridge.h"
#include "vendor/libretro.h"

enum { RB_SOFTWARE_FRAME_SLOTS = 4 };

struct RBSoftwareFramePool {
    RBSoftwareFrameLease *slots[RB_SOFTWARE_FRAME_SLOTS];
    RBSoftwareFrameLease *latest;
    bool scratchPending;
};

struct RBSoftwareVideo {
    const void *pixels;
    size_t pitch;
    enum retro_pixel_format format;
};

struct RBVideoLayout {
    unsigned width;
    unsigned height;
    size_t stride;
    size_t byteCount;
};

struct RBVideoOutput {
    RBFrame frame;
    uint8_t *scratch;
    size_t scratchCapacity;
    struct RBSoftwareFramePool software;
    bool softwareLeases;
    bool anaglyphAtlasEnabled;
#ifdef HANDHELD_NATIVE_OPENGL
    bool deferredOpenGLReadback;
    uint64_t openGLReadbacks;
    uint64_t openGLPresentationFloor;
#endif
#ifdef HANDHELD_NATIVE_VULKAN
    bool metal;
#endif
};

struct Studio3DSAnaglyphFrame;

/* Renderer handles are borrowed. The session still owns and enters the graphics context. */
struct RBHardwareVideo {
    bool ready;
    bool bottomLeftOrigin;
#ifdef HANDHELD_NATIVE_OPENGL
    struct RBGL *gl;
#endif
#ifdef HANDHELD_NATIVE_VULKAN
    struct RBVK *vk;
#endif
};

__attribute__((visibility("hidden"))) void RETRO_CALLCONV rb_video_refresh(
    const void *data, unsigned width, unsigned height, size_t pitch);
__attribute__((visibility("hidden"))) bool rb_video_submit_3ds_anaglyph(const struct Studio3DSAnaglyphFrame *source);
__attribute__((visibility("hidden"))) void rb_video_destroy(struct RBVideoOutput *output);
__attribute__((visibility("hidden"))) void rb_video_invalidate_software(struct RBVideoOutput *output);

/* A null software source validates and sizes a hardware readback buffer. */
bool rb_video_layout(unsigned width, unsigned height, const struct RBSoftwareVideo *software,
                     struct RBVideoLayout *layout);

/* The source and destination are borrowed. Use a validated layout for this source
 * and a separate destination of at least layout->byteCount bytes. Output is tightly
 * packed RGBA with opaque alpha. Input row padding is skipped. */
void rb_video_pack_rgba(const struct RBSoftwareVideo *software, const struct RBVideoLayout *layout,
                        uint8_t *destination);

bool rb_software_video_publish(struct RBSoftwareFramePool *pool, const struct RBSoftwareVideo *software,
                               const struct RBVideoLayout *layout, uint64_t sequence, RBFrame *frame);
RBSoftwareFrameLease *rb_software_video_acquire(struct RBSoftwareFramePool *pool, RBFrame scratch);
void rb_software_video_invalidate(struct RBSoftwareFramePool *pool);
void rb_software_video_destroy(struct RBSoftwareFramePool *pool);

#endif
