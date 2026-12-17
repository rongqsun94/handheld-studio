// SPDX-License-Identifier: CC0-1.0
#include "RetroBridge.h"

#include <stdio.h>
#include <stdlib.h>

typedef struct { int red, green, blue; } Color;
typedef struct { void *data; size_t size; } Snapshot;

static const Color marker = {80, 217, 150};
static const Color idle = {211, 153, 67};

static void require(bool condition, const char *message) {
    if (!condition) {
        fprintf(stderr, "%s\n", message);
        exit(EXIT_FAILURE);
    }
}

static Color pixel(RBFrame frame, unsigned x, unsigned y) {
    const uint8_t *bytes = frame.pixels + y * frame.stride + 4 * x;
    return (Color){bytes[0], bytes[1], bytes[2]};
}

static bool matches(Color first, Color second) {
    return abs(first.red - second.red) <= 3 &&
           abs(first.green - second.green) <= 3 &&
           abs(first.blue - second.blue) <= 3;
}

static bool screen(RBFrame frame, unsigned scale, bool paired) {
    return frame.pixels && frame.width == (paired ? 800 : 400) * scale &&
           frame.height == 480 * scale && frame.stride >= frame.width * 4;
}

static unsigned bottom_left(RBFrame frame, unsigned scale) {
    return (frame.width - 320 * scale) / 2;
}

static RBFrame wait_screen(RBSession *session, unsigned scale, bool paired, bool touched) {
    for (unsigned attempt = 0; attempt < 180; ++attempt) {
        require(rb_run(session), rb_error(session));
        RBFrame frame = rb_frame(session);
        if (screen(frame, scale, paired) &&
            matches(pixel(frame, bottom_left(frame, scale) + 24 * scale, 260 * scale), touched ? marker : idle)) {
            return frame;
        }
    }
    RBFrame last = rb_frame(session);
    fprintf(stderr, "Expected %u×%u / touch %d; got %u×%u with frame sequence %llu.\n",
            (paired ? 800 : 400) * scale, 480 * scale, touched, last.width, last.height,
            (unsigned long long)last.sequence);
    if (last.pixels && screen(last, scale, paired)) {
        const Color status = pixel(last, bottom_left(last, scale) + 24 * scale, 260 * scale);
        fprintf(stderr, "Lower panel status RGB %d,%d,%d.\n", status.red, status.green, status.blue);
    }
    require(false, "The 3DS guest did not reach the expected frame and input state.");
    return last;
}

static void check_marker(RBFrame frame, unsigned scale, unsigned x, unsigned y) {
    const unsigned center_x = bottom_left(frame, scale) + x * scale + scale / 2;
    const unsigned center_y = (240 + y) * scale + scale / 2;
    require(matches(pixel(frame, center_x, center_y), marker), "Touch marker moved from the expected guest coordinates.");
    require(!matches(pixel(frame, center_x + 9 * scale, center_y), marker), "Lower-screen marker appears too wide.");
    require(!matches(pixel(frame, center_x, center_y + 9 * scale), marker), "Lower-screen marker appears too tall.");
}

static unsigned mixed_geometric_edges(RBFrame frame, unsigned scale) {
    const Color background = {20, 20, 20};
    const Color foreground = {115, 115, 115};
    unsigned count = 0;
    // The guest renders a fixed, untextured circle in this part of the upper screen.
    for (unsigned y = 35; y < 82; ++y) {
        for (unsigned x = 176; x < 224; ++x) {
            bool dark = false, light = false, other = false;
            for (unsigned dy = 0; dy < scale; ++dy) {
                for (unsigned dx = 0; dx < scale; ++dx) {
                    const Color sample = pixel(frame, x * scale + dx, y * scale + dy);
                    if (matches(sample, background)) dark = true;
                    else if (matches(sample, foreground)) light = true;
                    else other = true;
                }
            }
            if (dark && light && !other) ++count;
        }
    }
    return count;
}

static void touch(RBSession *session, unsigned scale, bool paired, unsigned x, unsigned y) {
    const double width = paired ? 800.0 : 400.0;
    const double xFraction = (x + 0.5) / 320.0;
    const double yFraction = (y + 0.5) / 240.0;
    rb_set_input(session, 0, (int16_t)((xFraction * 2 - 1) * 32764 * 320.0 / width),
                 (int16_t)(50 + yFraction * 32714), true);
    check_marker(wait_screen(session, scale, paired, true), scale, x, y);
    rb_set_input(session, 0, 0, 0, false);
    for (unsigned delay = 0; delay < 4; ++delay) require(rb_run(session), rb_error(session));
}

static void clear_touch(RBSession *session, unsigned scale, bool paired) {
    rb_set_input(session, 1, 0, 0, false);
    wait_screen(session, scale, paired, false);
    rb_set_input(session, 0, 0, 0, false);
}

static Snapshot snapshot(RBSession *session) {
    const size_t size = rb_state_size(session);
    require(size > 0 && size <= 64 * 1024 * 1024, "The core did not expose a valid snapshot size.");
    void *data = malloc(size);
    require(data && rb_save_state(session, data, size), "The core rejected snapshot creation.");
    return (Snapshot){data, size};
}

static RBSession *open_session(char **argv, const char *vulkan_core, unsigned scale) {
    char error[1024];
    RBSession *session = scale ? rb_create_3ds_high_resolution(vulkan_core, argv[4], argv[5], argv[6], argv[3],
                                                                scale, error, sizeof(error))
                               : rb_create(argv[1], argv[4], argv[5], argv[6], error, sizeof(error));
    require(session != NULL, error);
    return session;
}

int main(int argc, char **argv) {
    if (argc != 7 && argc != 8) {
        fprintf(stderr, "Usage: %s SOFTWARE_CORE VULKAN_CORE MOLTENVK STEREO_ROM SYSTEM SAVES [PREVIOUS_VULKAN_CORE]\n", argv[0]);
        return EXIT_FAILURE;
    }
    RBSession *session = open_session(argv, argv[2], 0);
    wait_screen(session, 1, false, false);
    touch(session, 1, false, 67, 77);
    const Snapshot software = snapshot(session);
    rb_destroy(session);

    session = open_session(argv, argv[2], 3);
    const unsigned details = mixed_geometric_edges(wait_screen(session, 3, false, false), 3);
    require(details > 20, "Vulkan 3× lacked the guest's subpixel geometry.");
    printf("PASS Vulkan 3× rendered %u native cells with real subpixel geometric edges.\n", details);
    require(rb_load_state(session, software.data, software.size), "Vulkan rejected the software snapshot.");
    free(software.data);
    check_marker(wait_screen(session, 3, false, true), 3, 67, 77);
    puts("PASS Software → Vulkan 3× snapshot restored real guest touch state.");

    clear_touch(session, 3, false);
    require(rb_3ds_stereo_supported(session), "The Vulkan core lacks the stereo ABI.");
    require(rb_set_3ds_stereo(session, RB_3DS_STEREO_ANAGLYPH, 100), "Could not enable red/cyan stereo.");
    bool anaglyph = false;
    for (unsigned attempt = 0; attempt < 180 && !anaglyph; ++attempt) {
        require(rb_run(session), rb_error(session));
        const RBFrame frame = rb_frame(session);
        if (!screen(frame, 3, false)) continue;
        const Color left = pixel(frame, 146 * 3, 104 * 3);
        const Color right = pixel(frame, 254 * 3, 104 * 3);
        anaglyph = left.red > 200 && left.green < 60 && left.blue < 60 &&
                   right.red < 60 && right.green > 200 && right.blue > 200;
    }
    require(anaglyph, "Vulkan red/cyan stereo did not combine the two guest eyes.");
    puts("PASS Vulkan 3× red/cyan mode combined the guest's left and right eye channels.");
    require(rb_set_3ds_stereo(session, RB_3DS_STEREO_SIDE_BY_SIDE, 80), "Could not enable full side-by-side stereo.");
    RBFrame paired = wait_screen(session, 3, true, false);
    require(matches(pixel(paired, bottom_left(paired, 3) - 5, 260 * 3), (Color){0, 0, 0}) &&
            matches(pixel(paired, bottom_left(paired, 3) + 960 + 5, 260 * 3), (Color){0, 0, 0}),
            "Vulkan full side-by-side must keep one centered touch screen.");
    touch(session, 3, true, 235, 165);
    puts("PASS Vulkan 3× full side-by-side with one centered lower screen and accurate touch.");
    const Snapshot vulkan = snapshot(session);
    rb_destroy(session);

    session = open_session(argv, argv[2], 0);
    wait_screen(session, 1, false, false);
    require(rb_load_state(session, vulkan.data, vulkan.size), "Software rejected the Vulkan snapshot.");
    free(vulkan.data);
    check_marker(wait_screen(session, 1, false, true), 1, 235, 165);
    rb_destroy(session);
    puts("PASS Vulkan 3× → software snapshot restored real guest touch state.");

    for (unsigned scale = 1; scale <= 2; ++scale) {
        session = open_session(argv, argv[2], scale);
        wait_screen(session, scale, false, false);
        touch(session, scale, false, 67, 77);
        rb_destroy(session);
        printf("PASS Vulkan %u× rendered and accepted touch after reopening.\n", scale);
    }

    if (argc == 8) {
        session = open_session(argv, argv[7], 3);
        wait_screen(session, 3, false, false);
        touch(session, 3, false, 67, 77);
        const Snapshot previous = snapshot(session);
        rb_destroy(session);

        session = open_session(argv, argv[2], 3);
        wait_screen(session, 3, false, false);
        require(rb_load_state(session, previous.data, previous.size), "Current Vulkan rejected the previous snapshot.");
        free(previous.data);
        check_marker(wait_screen(session, 3, false, true), 3, 67, 77);
        clear_touch(session, 3, false);
        touch(session, 3, false, 235, 165);
        const Snapshot current = snapshot(session);
        rb_destroy(session);

        session = open_session(argv, argv[7], 3);
        wait_screen(session, 3, false, false);
        require(rb_load_state(session, current.data, current.size), "Previous Vulkan rejected the current snapshot.");
        free(current.data);
        check_marker(wait_screen(session, 3, false, true), 3, 235, 165);
        rb_destroy(session);
        puts("PASS Previous and current Vulkan cores restored each other's guest touch state.");
    }
    return EXIT_SUCCESS;
}
