// SPDX-License-Identifier: CC0-1.0
#include "RetroBridge.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { eyeWidth = 400, eyeHeight = 240, screenWidth = 320, fullHeight = 480 };
enum { channels = 4, pairWidth = 2 * eyeWidth, waitFrames = 180 };
enum { keyB = 1U << 0 };

typedef struct { unsigned r, g, b; } Color;
typedef struct { void *bytes; size_t size; } State;

static RBSession *session;
static const char *outputDirectory;
static uint8_t flatPixels[eyeWidth * fullHeight * channels];
static uint8_t pairPixels[pairWidth * fullHeight * channels];
static const Color idle = {211, 153, 67};
static const Color lime = {80, 217, 150};

static void require(bool valid, const char *message) {
    if (!valid) {
        fprintf(stderr, "%s\n", message);
        if (session) rb_destroy(session);
        exit(EXIT_FAILURE);
    }
}

static bool near(Color actual, Color expected, int tolerance) {
    return abs((int)actual.r - (int)expected.r) <= tolerance &&
           abs((int)actual.g - (int)expected.g) <= tolerance &&
           abs((int)actual.b - (int)expected.b) <= tolerance;
}

static Color pixel(RBFrame frame, unsigned x, unsigned y) {
    const uint8_t *rgba = frame.pixels + y * frame.stride + x * channels;
    return (Color){rgba[0], rgba[1], rgba[2]};
}

static unsigned bottom_origin(unsigned width) { return (width - screenWidth) / 2; }

static bool has_size(RBFrame frame, unsigned width) {
    return frame.pixels && frame.width == width && frame.height == fullHeight && frame.stride >= width * channels;
}

static void capture(RBFrame frame, const char *name) {
    if (!outputDirectory) return;
    char path[4096];
    const int length = snprintf(path, sizeof(path), "%s/%s.ppm", outputDirectory, name);
    require(length >= 0 && (size_t)length < sizeof(path), "Stereo test output path is too long.");
    FILE *file = fopen(path, "wb");
    require(file != NULL, "Could not save stereo evidence.");
    require(fprintf(file, "P6\n%u %u\n255\n", frame.width, frame.height) > 0, "Could not write PPM header.");
    for (unsigned y = 0; y < frame.height; ++y) {
        for (unsigned x = 0; x < frame.width; ++x) {
            require(fwrite(frame.pixels + y * frame.stride + x * channels, 1, 3, file) == 3,
                    "Could not write PPM pixels.");
        }
    }
    require(fclose(file) == 0, "Could not finish saving stereo evidence.");
}

static RBFrame wait_frame(unsigned width, unsigned depth, bool touched) {
    const unsigned intensity = (255 * depth + 50) / 100;
    const Color expected = {intensity, intensity, intensity};
    RBFrame frame = {0};
    Color readback = {0}, status = {0};
    uint64_t lastSequence = 0;
    unsigned matchingFrames = 0;
    for (unsigned step = 0; step < waitFrames; ++step) {
        require(rb_run(session), rb_error(session));
        frame = rb_frame(session);
        if (frame.sequence == lastSequence) continue;
        lastSequence = frame.sequence;
        if (has_size(frame, width)) {
            readback = pixel(frame, 23, 20);
            status = pixel(frame, bottom_origin(width) + 24, eyeHeight + 20);
            if (near(readback, expected, 1) && near(status, touched ? lime : idle, 1)) {
                if (++matchingFrames == 3) return frame;
                continue;
            }
        }
        matchingFrames = 0;
    }
    fprintf(stderr, "Expected %u×%u, slider %u%%, touch %s. Got %u×%u, slider RGB %u,%u,%u, status RGB %u,%u,%u.\n",
            width, fullHeight, depth, touched ? "active" : "idle", frame.width, frame.height,
            readback.r, readback.g, readback.b, status.r, status.g, status.b);
    if (frame.pixels) capture(frame, "3DS-Stereo-Failure");
    require(false, "The guest did not settle to the requested presentation and input state.");
    return frame;
}

static void copy_pixels(uint8_t *destination, RBFrame frame) {
    const size_t rowBytes = frame.width * channels;
    for (unsigned y = 0; y < frame.height; ++y) {
        memcpy(destination + y * rowBytes, frame.pixels + y * frame.stride, rowBytes);
    }
}

static void check_flat(RBFrame frame, bool previousCore) {
    const size_t rowBytes = eyeWidth * channels;
    for (unsigned y = 0; y < fullHeight; ++y) {
        const uint8_t *actual = frame.pixels + y * frame.stride;
        const uint8_t *expected = flatPixels + y * rowBytes;
        if (previousCore && (y == 0 || y == eyeHeight)) {
            // The previous core sampled one pixel beyond the source at the rotated upper-right corner.
            const unsigned corner = y == 0 ? eyeWidth - 1 : bottom_origin(eyeWidth) + screenWidth - 1;
            const size_t prefix = corner * channels;
            const size_t next = prefix + channels;
            require(memcmp(actual, expected, prefix) == 0 &&
                    memcmp(actual + next, expected + next, rowBytes - next) == 0,
                    "Mono pixels differ from the previous core outside the corrected edge.");
        } else {
            require(memcmp(actual, expected, rowBytes) == 0, "Mono pixels differ from the 2D baseline.");
        }
    }
}

static int eye_center(RBFrame frame, unsigned start) {
    unsigned count = 0, total = 0;
    for (unsigned x = 110; x < 290; ++x) {
        if (near(pixel(frame, start + x, 105), (Color){242, 242, 242}, 1)) {
            ++count;
            total += x;
        }
    }
    require(count >= 29 && count <= 31, "An eye did not display the guest's 30-pixel foreground object.");
    return (int)((total + count / 2) / count);
}

static void check_eye_pair(RBFrame frame, unsigned depth) {
    const int displacement = (54 * (int)depth + 50) / 100;
    const int left = eye_center(frame, 0);
    const int right = eye_center(frame, eyeWidth);
    if (abs(left - (200 - displacement)) > 2 || abs(right - (200 + displacement)) > 2) {
        fprintf(stderr, "Wrong eye order or disparity at %u%%: left %d, right %d, expected displacement %d.\n",
                depth, left, right, displacement);
        require(false, "Side-by-side pixels do not contain the guest's distinct left and right eyes.");
    }
    printf("Guest slider %u%%: left x=%d, right x=%d, disparity=%d pixels.\n", depth, left, right, right - left);
}

static void check_bottom(RBFrame frame) {
    const size_t rowBytes = screenWidth * channels;
    for (unsigned y = eyeHeight; y < fullHeight; ++y) {
        const uint8_t *row = frame.pixels + y * frame.stride + bottom_origin(frame.width) * channels;
        const uint8_t *baseline = flatPixels + (y * eyeWidth + bottom_origin(eyeWidth)) * channels;
        if (memcmp(row, baseline, rowBytes) != 0) {
            size_t byte = 0;
            while (row[byte] == baseline[byte]) ++byte;
            fprintf(stderr, "Lower-screen pixel x=%zu y=%u channel %zu: got %u, expected %u.\n",
                    byte / channels, y - eyeHeight, byte % channels, row[byte], baseline[byte]);
            capture(frame, "3DS-Stereo-Failure");
            require(false, "Stereo altered the guest's lower-screen pixels.");
        }
        if (frame.width == pairWidth) {
            const Color black = {0, 0, 0};
            require(near(pixel(frame, bottom_origin(pairWidth) - 1, y), black, 0) &&
                    near(pixel(frame, bottom_origin(pairWidth) + screenWidth, y), black, 0),
                    "The side-by-side output must have one centered lower screen.");
        }
    }
}

static void check_anaglyph(RBFrame frame) {
    RBFrame pair = {pairPixels, pairWidth, fullHeight, pairWidth * channels, 0};
    unsigned split = 0;
    for (unsigned y = 0; y < eyeHeight; ++y) {
        for (unsigned x = 0; x < eyeWidth; ++x) {
            const Color left = pixel(pair, x, y);
            const Color right = pixel(pair, x + eyeWidth, y);
            const Color actual = pixel(frame, x, y);
            if (!near(actual, (Color){left.r, right.g, right.b}, 0)) {
                fprintf(stderr, "Anaglyph x=%u y=%u: got %u,%u,%u, expected %u,%u,%u.\n",
                        x, y, actual.r, actual.g, actual.b, left.r, right.g, right.b);
                capture(frame, "3DS-Stereo-Failure");
                require(false, "Anaglyph channels differ from the independent left and right eye images.");
            }
            if (left.r > right.g + 180 || right.g > left.r + 180) ++split;
        }
    }
    require(split > 1000, "The anaglyph lacks a distinguishable red/cyan split.");
    check_bottom(frame);
}

static void run_frames(unsigned count) {
    for (unsigned step = 0; step < count; ++step) require(rb_run(session), rb_error(session));
}

static void check_touch(unsigned width, unsigned depth, unsigned x, unsigned y) {
    // Use the same lower-screen-to-full-frame mapping as Runtime.setTouch and
    // position inside the requested target pixel to avoid integer truncation at its edge.
    const double xFraction = (x + 0.5) / screenWidth;
    const double yFraction = (y + 0.5) / eyeHeight;
    const double displayWidth = (double)screenWidth / width;
    const int16_t pointerX = (int16_t)((xFraction * 2 - 1) * 32764 * displayWidth);
    const int16_t pointerY = (int16_t)(50 + yFraction * 32714);
    rb_set_input(session, 0, pointerX, pointerY, true);
    RBFrame frame = wait_frame(width, depth, true);
    const unsigned centerX = bottom_origin(width) + x;
    const unsigned centerY = eyeHeight + y;
    require(near(pixel(frame, centerX, centerY), lime, 1), "The guest touch marker is missing at the intended coordinates.");
    unsigned count = 0, totalX = 0, totalY = 0;
    for (unsigned py = centerY - 8; py <= centerY + 8; ++py) {
        for (unsigned px = centerX - 8; px <= centerX + 8; ++px) {
            if (near(pixel(frame, px, py), lime, 1)) {
                ++count;
                totalX += px;
                totalY += py;
            }
        }
    }
    require(count == 81 && abs((int)(totalX / count) - (int)centerX) <= 2 &&
            abs((int)(totalY / count) - (int)centerY) <= 2, "The guest received a shifted lower-screen touch coordinate.");
    printf("%u×%u touch (%u,%u): guest marker (%u,%u).\n", width, fullHeight, x, y,
           totalX / count - bottom_origin(width), totalY / count - eyeHeight);
    rb_set_input(session, 0, 0, 0, false);
    run_frames(8);
    if (width == pairWidth && x > screenWidth / 2) capture(rb_frame(session), "3DS-Stereo-Touch");
    rb_set_input(session, keyB, 0, 0, false);
    check_bottom(wait_frame(width, depth, false));
    rb_set_input(session, 0, 0, 0, false);
    run_frames(8);
}

static void open_session(const char *core, char **argv) {
    char error[1024] = {0};
    session = rb_create(core, argv[2], argv[3], argv[4], error, sizeof(error));
    require(session != NULL, error);
}

static void close_session(void) {
    rb_destroy(session);
    session = NULL;
}

static State save_state(void) {
    const size_t size = rb_state_size(session);
    require(size > 0 && size <= 64 * 1024 * 1024, "Unexpected 3DS state size.");
    void *bytes = malloc(size);
    require(bytes && rb_save_state(session, bytes, size), "Could not save the guest state.");
    return (State){bytes, size};
}

int main(int argc, char **argv) {
    if (argc < 5 || argc > 7) {
        fprintf(stderr, "Usage: %s CORE ROM SYSTEM SAVES [SCREENSHOTS [PREVIOUS_CORE]]\n", argv[0]);
        return EXIT_FAILURE;
    }
    outputDirectory = argc >= 6 ? argv[5] : NULL;
    State previousState = {0};
    if (argc == 7) {
        open_session(argv[6], argv);
        require(!rb_3ds_stereo_supported(session), "The comparison core already exposes the stereo presentation ABI.");
        copy_pixels(flatPixels, wait_frame(eyeWidth, 0, false));
        previousState = save_state();
        close_session();
    }

    open_session(argv[1], argv);
    require(rb_3ds_stereo_supported(session), "This signed 3DS core does not provide the stereo presentation ABI.");
    require(!rb_set_3ds_stereo(session, RB_3DS_STEREO_ANAGLYPH, 55) &&
            !rb_set_3ds_stereo(session, RB_3DS_STEREO_ANAGLYPH, 110) &&
            !rb_set_3ds_stereo(session, (RB3DSStereoMode)99, 50), "An invalid stereo configuration was accepted.");
    RBFrame frame = wait_frame(eyeWidth, 0, false);
    if (previousState.bytes) check_flat(frame, true);
    require(near(pixel(frame, eyeWidth - 1, 0), (Color){20, 20, 20}, 0) &&
            near(pixel(frame, bottom_origin(eyeWidth) + screenWidth - 1, eyeHeight), (Color){24, 32, 39}, 0),
            "The rotated right corners did not render valid pixels from the guest screens.");
    copy_pixels(flatPixels, frame);
    capture(frame, "3DS-Stereo-Off");
    State snapshot = previousState.bytes ? previousState : save_state();

    require(rb_set_3ds_stereo(session, RB_3DS_STEREO_SIDE_BY_SIDE, 20), "Could not enable side-by-side presentation.");
    frame = wait_frame(pairWidth, 20, false);
    check_eye_pair(frame, 20);
    check_bottom(frame);
    require(rb_set_3ds_stereo(session, RB_3DS_STEREO_SIDE_BY_SIDE, 0), "Could not lower the 3D slider to zero.");
    frame = wait_frame(pairWidth, 0, false);
    check_eye_pair(frame, 0);
    check_bottom(frame);
    require(rb_set_3ds_stereo(session, RB_3DS_STEREO_SIDE_BY_SIDE, 80), "Could not raise the 3D slider to 80%.");
    frame = wait_frame(pairWidth, 80, false);
    check_eye_pair(frame, 80);
    check_bottom(frame);
    copy_pixels(pairPixels, frame);
    capture(frame, "3DS-Stereo-Side-by-Side");
    check_touch(pairWidth, 80, 30, 64);
    check_touch(pairWidth, 80, 280, 179);

    require(rb_set_3ds_stereo(session, RB_3DS_STEREO_ANAGLYPH, 80), "Could not enable anaglyph presentation.");
    frame = wait_frame(eyeWidth, 80, false);
    check_anaglyph(frame);
    capture(frame, "3DS-Stereo-Anaglyph");
    check_touch(eyeWidth, 80, 244, 144);

    require(rb_load_state(session, snapshot.bytes, snapshot.size), "Could not restore the 2D snapshot during anaglyph play.");
    free(snapshot.bytes);
    check_anaglyph(wait_frame(eyeWidth, 80, false));
    require(rb_set_3ds_stereo(session, RB_3DS_STEREO_OFF, 80), "Could not turn off stereoscopic presentation.");
    check_flat(wait_frame(eyeWidth, 0, false), false);
    check_touch(eyeWidth, 0, 73, 117);
    close_session();

    open_session(argv[1], argv);
    check_flat(wait_frame(eyeWidth, 0, false), false);
    close_session();
    puts("PASS real 3DS eye order, live guest slider and red/cyan composition, stereo touch, 2D snapshot and reopen.");
    return EXIT_SUCCESS;
}
