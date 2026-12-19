#ifndef STUDIO_3DS_FRAME_ATLAS_H
#define STUDIO_3DS_FRAME_ATLAS_H

#include <stddef.h>
#include <stdint.h>

/* Libretro private environment message v1. Plane data is borrowed only for
 * the callback and contains contiguous rows of native RGBA8 pixels. A false
 * return requests normal libretro video output for the same frame. */
#define STUDIO_ENVIRONMENT_SUBMIT_3DS_ANAGLYPH (0x20000u | 0x4833u)

enum {
    STUDIO_3DS_TOP_WIDTH = 400,
    STUDIO_3DS_TOUCH_WIDTH = 320,
    STUDIO_3DS_SCREEN_HEIGHT = 240,
};

struct Studio3DSScreenPlane {
    const uint8_t *pixels;
    size_t byteCount;
};

struct Studio3DSAnaglyphFrame {
    struct Studio3DSScreenPlane left, right, touch;
};

#endif
