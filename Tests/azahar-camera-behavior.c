// SPDX-License-Identifier: CC0-1.0
#include "RetroBridge.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { sourceWidth = 640, sourceHeight = 480, sourceStride = sourceWidth * 4 + 32 };
enum { blank, alpha, beta, other, errorState, stopped };
enum { rgb565 = 1, yuv422 = 0 };
enum { keyA = 1U << 8, keyB = 1U << 0, keyX = 1U << 9, keyY = 1U << 1 };
typedef struct { unsigned r, g, b; } Color;

static RBSession *session;
static const char *output;
static void capture(RBFrame frame, const char *directory, const char *name);
static const Color indicators[] = {
    {105,105,105}, {30,220,80}, {40,130,230}, {196,110,35}, {240,25,45}, {59,62,115}
};
static const Color corners[] = {{232,32,32}, {32,216,32}, {32,72,232}, {232,200,32}};

static void fail(const char *message) {
    fprintf(stderr, "%s\n", message);
    if (session) rb_destroy(session);
    exit(EXIT_FAILURE);
}

static bool near(Color actual, Color expected, int tolerance) {
    return abs((int)actual.r - (int)expected.r) <= tolerance &&
           abs((int)actual.g - (int)expected.g) <= tolerance &&
           abs((int)actual.b - (int)expected.b) <= tolerance;
}

static Color pixel(RBFrame frame, unsigned x, unsigned y) {
    const uint8_t *rgba = frame.pixels + y * frame.stride + x * 4;
    return (Color){rgba[0], rgba[1], rgba[2]};
}

static RBFrame wait_for_frame(unsigned result, unsigned camera, unsigned format, unsigned flip) {
    const Color expectedMode = {camera * 70 + 40, format * 95 + 40, flip * 55 + 40};
    Color got = {0}, mode = {0};
    for (unsigned index = 0; index < 180; ++index) {
        if (!rb_run(session)) fail(rb_error(session));
        const RBFrame frame = rb_frame(session);
        if (!frame.pixels || frame.width != 400 || frame.height != 480) continue;
        got = pixel(frame, 45, 245);
        mode = pixel(frame, 55, 245);
        if (near(got, indicators[result], 0) && near(mode, expectedMode, 0)) return frame;
    }
    fprintf(stderr, "Guest status rgb %u,%u,%u (expected %u,%u,%u); mode rgb %u,%u,%u (expected %u,%u,%u)\n",
            got.r, got.g, got.b, indicators[result].r, indicators[result].g, indicators[result].b,
            mode.r, mode.g, mode.b, expectedMode.r, expectedMode.g, expectedMode.b);
    const RBFrame failed = rb_frame(session);
    if (failed.pixels) capture(failed, output, "3DS-Camera-Failure");
    fail("Camera guest did not report the expected mode and QR result.");
    return (RBFrame){0};
}

static void press(unsigned button) {
    rb_set_input(session, button, 0, 0, false);
    for (unsigned index = 0; index < 40; ++index) {
        if (!rb_run(session)) fail(rb_error(session));
    }
    rb_set_input(session, 0, 0, 0, false);
    for (unsigned index = 0; index < 24; ++index) {
        if (!rb_run(session)) fail(rb_error(session));
    }
}

static void check_corners(RBFrame frame, unsigned image, unsigned flip) {
    for (unsigned index = 0; index < 4; ++index) {
        const unsigned x = (index & 1) ? 340 : 60;
        const unsigned y = (index & 2) ? 460 : 260;
        const Color got = pixel(frame, x, y);
        const Color expected = image == blank ? (Color){0,0,0} : corners[((index ^ flip) + image - 1) % 4];
        if (!near(got, expected, 8)) {
            fprintf(stderr, "Camera preview (%u,%u) expected %u,%u,%u; got %u,%u,%u\n", x, y,
                    expected.r, expected.g, expected.b, got.r, got.g, got.b);
            fail("Camera guest preview did not preserve the source pixels and orientation.");
        }
    }
}

static void supply(const char *path, bool checkInvalid) {
    static const char header[] = "P6\n640 480\n255\n";
    char received[sizeof(header)-1];
    FILE *input = fopen(path, "rb");
    if (!input || fread(received, sizeof(received), 1, input) != 1 ||
        memcmp(received, header, sizeof(received)) != 0) fail("Expected an original 640×480 P6 fixture.");
    uint8_t *padded = malloc(sourceStride * sourceHeight);
    if (!padded) fail("Could not allocate camera test data.");
    for (unsigned y = 0; y < sourceHeight; ++y) {
        uint8_t rgb[sourceWidth * 3];
        uint8_t *row = padded + y * sourceStride;
        if (fread(rgb, sizeof(rgb), 1, input) != 1) fail("Camera fixture ended before a full frame.");
        for (unsigned x = 0; x < sourceWidth; ++x) {
            memcpy(row + x * 4, rgb + x * 3, 3);
            row[x * 4 + 3] = 255;
        }
        memset(row + sourceWidth * 4, 0x5a, sourceStride - sourceWidth * 4);
    }
    if (fgetc(input) != EOF || fclose(input) != 0) fail("Camera fixture must contain exactly one frame.");
    if (!rb_set_3ds_camera_frame(session, padded, sourceWidth, sourceHeight, sourceStride)) {
        fail("Camera rejected valid padded RGBA data.");
    }
    memset(padded, 0, sourceStride * sourceHeight);
    if (checkInvalid && (rb_set_3ds_camera_frame(session, padded, sourceWidth, sourceHeight, 4) ||
                         rb_set_3ds_camera_frame(session, NULL, 1, 0, 0))) {
        fail("Camera accepted a malformed frame or malformed clear request.");
    }
    free(padded);
}

static void capture(RBFrame frame, const char *directory, const char *name) {
    if (!directory) return;
    char path[4096];
    if (snprintf(path, sizeof(path), "%s/%s.ppm", directory, name) >= (int)sizeof(path)) {
        fail("Camera test output path is too long.");
    }
    FILE *output = fopen(path, "wb");
    if (!output) fail("Could not write verified camera screenshot.");
    if (fprintf(output, "P6\n%u %u\n255\n", frame.width, frame.height) < 0) fail("Could not write PPM header.");
    for (unsigned y = 0; y < frame.height; ++y) {
        for (unsigned x = 0; x < frame.width; ++x) {
            if (fwrite(frame.pixels + y * frame.stride + x * 4, 3, 1, output) != 1) {
                fail("Could not write camera screenshot pixels.");
            }
        }
    }
    if (fclose(output) != 0) fail("Could not finish writing camera screenshot.");
}

static void open_camera(char **args) {
    char error[1024] = {0};
    session = rb_create(args[1], args[2], args[3], args[4], error, sizeof(error));
    if (!session) fail(error);
    if (!rb_3ds_camera_supported(session)) fail("This 3DS core does not expose the camera bridge.");
}

int main(int argc, char **argv) {
    if (argc != 7 && argc != 8) {
        fprintf(stderr, "Usage: %s CORE ROM SYSTEM SAVES A.ppm B.ppm [SCREENSHOTS]\n", argv[0]);
        return EXIT_FAILURE;
    }
    output = argc == 8 ? argv[7] : NULL;
    open_camera(argv);
    check_corners(wait_for_frame(blank, 0, yuv422, 0), blank, 0);
    supply(argv[5], true);
    RBFrame frame = wait_for_frame(alpha, 0, yuv422, 0);
    check_corners(frame, alpha, 0);
    capture(frame, output, "3DS-Camera-A");

    supply(argv[6], false);
    frame = wait_for_frame(beta, 0, yuv422, 0);
    check_corners(frame, beta, 0);
    capture(frame, output, "3DS-Camera-B");
    press(keyB);
    check_corners(wait_for_frame(beta, 0, rgb565, 0), beta, 0);

    press(keyY);
    check_corners(wait_for_frame(beta, 1, rgb565, 0), beta, 0);
    press(keyX);
    check_corners(wait_for_frame(beta, 1, rgb565, 1), beta, 1);
    press(keyX);
    check_corners(wait_for_frame(beta, 1, rgb565, 2), beta, 2);
    press(keyY);
    check_corners(wait_for_frame(beta, 2, rgb565, 2), beta, 2);
    press(keyX);
    check_corners(wait_for_frame(beta, 2, rgb565, 3), beta, 3);

    press(keyA);
    wait_for_frame(stopped, 2, rgb565, 3);
    supply(argv[5], false);
    press(keyA);
    check_corners(wait_for_frame(alpha, 2, rgb565, 3), alpha, 3);
    if (!rb_set_3ds_camera_frame(session, NULL, 0, 0, 0)) fail("Could not clear the camera.");
    frame = wait_for_frame(blank, 2, rgb565, 3);
    check_corners(frame, blank, 0);
    capture(frame, output, "3DS-Camera-Cleared");

    supply(argv[6], false);
    check_corners(wait_for_frame(beta, 2, rgb565, 3), beta, 3);
    rb_reset(session);
    check_corners(wait_for_frame(beta, 0, yuv422, 0), beta, 0);
    rb_destroy(session);
    session = NULL;
    open_camera(argv);
    check_corners(wait_for_frame(blank, 0, yuv422, 0), blank, 0);
    rb_destroy(session);
    session = NULL;
    puts("PASS original 3DS CAM guest decoded both QR images in YUV422 and RGB565, received pixels on all three cameras, and verified flips, stop/resume, clear, reset and fresh-session isolation.");
    return EXIT_SUCCESS;
}
