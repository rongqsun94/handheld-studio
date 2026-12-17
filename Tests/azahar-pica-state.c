#include "RetroBridge.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

enum { replayFrames = 35, settlingFrames = 4 };
static unsigned scale = 1;

static void require(bool condition, const char *message) {
    if (!condition) {
        fprintf(stderr, "%s\n", message);
        exit(EXIT_FAILURE);
    }
}

static RBFrame upper_screen(RBSession *session) {
    const RBFrame frame = rb_frame(session);
    require(frame.pixels && frame.width == 400 * scale && frame.height == 480 * scale,
            "Expected a correctly sized composed 3DS frame.");
    return frame;
}

static uint64_t upper_screen_hash(RBSession *session) {
    const RBFrame frame = upper_screen(session);
    uint64_t hash = UINT64_C(1469598103934665603);
    for (unsigned row = 12 * scale; row < 228 * scale; row += 3 * scale) {
        for (unsigned column = 12 * scale; column < 388 * scale; column += 3 * scale) {
            const uint8_t *pixel = frame.pixels + row * frame.stride + column * 4;
            for (unsigned channel = 0; channel < 3; ++channel) {
                hash = (hash ^ pixel[channel]) * UINT64_C(1099511628211);
            }
        }
    }
    return hash;
}

static void require_texture(RBSession *session) {
    const RBFrame frame = upper_screen(session);
    bool palette[4096] = {false};
    unsigned colors = 0;
    unsigned foreground = 0;
    for (unsigned row = 12 * scale; row < 228 * scale; row += 3 * scale) {
        for (unsigned column = 12 * scale; column < 388 * scale; column += 3 * scale) {
            const uint8_t *pixel = frame.pixels + row * frame.stride + column * 4;
            unsigned color = (pixel[0] >> 4) * 256U + (pixel[1] >> 4) * 16U + (pixel[2] >> 4);
            if (!palette[color]) {
                ++colors;
                palette[color] = true;
            }
            // Both upstream fixtures clear the top screen to RGB 0x68B0D8.
            if (abs(pixel[0] - 0x68) > 5 || abs(pixel[1] - 0xb0) > 5 || abs(pixel[2] - 0xd8) > 5) {
                ++foreground;
            }
        }
    }
    require(colors > 12 && foreground > 500, "The upper screen lacks the expected texture detail.");
}

static void run_frames(RBSession *session, unsigned count) {
    for (unsigned frame = 0; frame < count; ++frame) {
        require(rb_run(session), rb_error(session));
    }
}

int main(int argc, char **argv) {
    if (argc != 5 && argc != 7) {
        fprintf(stderr, "usage: %s CORE ROM SYSTEM_DIRECTORY SAVE_DIRECTORY [MOLTENVK SCALE]\n", argv[0]);
        return EXIT_FAILURE;
    }
    char error[512] = {0};
    RBSession *session;
    if (argc == 7) {
        require(argv[6][0] >= '1' && argv[6][0] <= '3' && !argv[6][1], "Invalid Vulkan resolution.");
        scale = (unsigned)(argv[6][0] - '0');
        session = rb_create_3ds_high_resolution(argv[1], argv[2], argv[3], argv[4], argv[5], scale, error, sizeof(error));
    } else {
        session = rb_create(argv[1], argv[2], argv[3], argv[4], error, sizeof(error));
    }
    require(session != NULL, error);
    run_frames(session, 75);
    require_texture(session);

    const size_t size = rb_state_size(session);
    require(size > 0, "The core did not expose a snapshot.");
    void *snapshot = malloc(size);
    require(snapshot && rb_save_state(session, snapshot, size), "Could not save the 3D scene state.");

    uint64_t expected[replayFrames];
    for (unsigned frame = 0; frame < replayFrames; ++frame) {
        run_frames(session, 1);
        expected[frame] = upper_screen_hash(session);
    }
    require(expected[settlingFrames] != expected[replayFrames - 1], "The upper screen did not animate.");
    run_frames(session, 17);
    require(rb_load_state(session, snapshot, size), "Could not restore the 3D scene state.");
    free(snapshot);

    for (unsigned frame = 0; frame < replayFrames; ++frame) {
        run_frames(session, 1);
        if (frame >= settlingFrames) {
            require(upper_screen_hash(session) == expected[frame], "The restored upper screen differs from the original animation.");
        }
    }
    require_texture(session);
    printf("PASS %s at %u×: %u matching animated upper-screen frames after restoring a snapshot.\n",
           argv[2], scale, replayFrames - settlingFrames);
    rb_destroy(session);
    return EXIT_SUCCESS;
}
