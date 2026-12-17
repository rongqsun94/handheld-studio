// SPDX-License-Identifier: CC0-1.0
#include "RetroBridge.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct {
    unsigned count;
    unsigned xsum;
} DarkPixels;

static RBSession *session;

static void fail(const char *message) {
    fprintf(stderr, "%s\n", message);
    if (session) rb_destroy(session);
    exit(EXIT_FAILURE);
}

static RBFrame run(unsigned frames) {
    for (unsigned index = 0; index < frames; ++index) {
        if (!rb_run(session)) fail(rb_error(session));
    }
    return rb_frame(session);
}

static DarkPixels dark_pixels(RBFrame frame, unsigned start) {
    DarkPixels result = {0};
    for (unsigned y = 28; y < 132; ++y) {
        for (unsigned x = 0; x < 400; ++x) {
            const uint8_t *pixel = frame.pixels + y * frame.stride + (start + x) * 4;
            if (pixel[0] >= 120 || pixel[1] >= 120 || pixel[2] >= 120) continue;
            ++result.count;
            result.xsum += x;
        }
    }
    return result;
}

static double center(DarkPixels pixels) {
    if (pixels.count < 50) fail("The public sample's upper image did not render.");
    return (double)pixels.xsum / (double)pixels.count;
}

static void geometry(RBFrame frame, unsigned width) {
    if (!frame.pixels || frame.width != width || frame.height != 480 || frame.stride < width * 4U) {
        fprintf(stderr, "Expected %ux480, received %ux%u.\n", width, frame.width, frame.height);
        fail("Unexpected composite frame geometry.");
    }
}

static void check_anaglyph(RBFrame frame) {
    geometry(frame, 400);
    unsigned cyan = 0;
    unsigned red = 0;
    for (unsigned y = 28; y < 132; ++y) {
        for (unsigned x = 0; x < 400; ++x) {
            const uint8_t *pixel = frame.pixels + y * frame.stride + x * 4;
            if (pixel[0] < 120 && pixel[1] > 180 && pixel[2] > 180) ++cyan;
            if (pixel[0] > 180 && pixel[1] < 120 && pixel[2] < 120) ++red;
        }
    }
    if (cyan < 50 || red < 50) fail("The public sample did not produce both anaglyph colors.");
    printf("Public example filtered stereo: %u cyan pixels and %u red pixels.\n", cyan, red);
}

int main(int argc, char **argv) {
    if (argc != 5) {
        fprintf(stderr, "Usage: %s CORE stereoscopic_2d.3dsx SYSTEM SAVES\n", argv[0]);
        return EXIT_FAILURE;
    }
    char error[1024] = {0};
    session = rb_create(argv[1], argv[2], argv[3], argv[4], error, sizeof(error));
    if (!session) fail(error);
    if (!rb_set_3ds_stereo(session, RB_3DS_STEREO_SIDE_BY_SIDE, 100)) {
        fail("The packaged core does not expose stereoscopic rendering.");
    }
    RBFrame frame = run(100);
    geometry(frame, 800);
    const double neutralLeft = center(dark_pixels(frame, 0));
    const double neutralRight = center(dark_pixels(frame, 400));
    if (fabs(neutralLeft - neutralRight) > 1) fail("Neutral views are expected to match.");

    // The upstream sample increases the upper sprite offset while D-pad Up is held.
    rb_set_input(session, 1U << 4, 0, 0, false);
    run(28);
    rb_set_input(session, 0, 0, 0, false);
    frame = run(10);
    geometry(frame, 800);
    const double left = center(dark_pixels(frame, 0));
    const double right = center(dark_pixels(frame, 400));
    if (left - neutralLeft < 10 || neutralRight - right < 10 || fabs(left + right - neutralLeft - neutralRight) > 2) {
        fail("The public sample's artwork did not move equally in opposite directions.");
    }
    printf("Public example parallel stereo: per-eye image centers %.1f/%.1f to %.1f/%.1f.\n",
           neutralLeft, neutralRight, left, right);

    if (!rb_set_3ds_stereo(session, RB_3DS_STEREO_ANAGLYPH, 100)) fail("Failed to select anaglyph.");
    check_anaglyph(run(12));
    if (!rb_set_3ds_stereo(session, RB_3DS_STEREO_OFF, 0)) fail("Failed to restore 2D display.");
    frame = run(12);
    geometry(frame, 400);
    if (fabs(center(dark_pixels(frame, 0)) - neutralLeft) > 1) fail("Returning to 2D should center the public artwork.");
    rb_destroy(session);
    return EXIT_SUCCESS;
}
