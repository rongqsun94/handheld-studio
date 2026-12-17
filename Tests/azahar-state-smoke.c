#include "RetroBridge.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static void require(bool condition, const char *message) {
    if (!condition) {
        fprintf(stderr, "%s\n", message);
        exit(EXIT_FAILURE);
    }
}

static void run_frames(RBSession *session, unsigned count, uint16_t buttons) {
    rb_set_input(session, buttons, 0, 0, false);
    for (unsigned index = 0; index < count; ++index) {
        require(rb_run(session), rb_error(session));
    }
}

static uint64_t board_hash(RBSession *session) {
    const RBFrame frame = rb_frame(session);
    require(frame.pixels && frame.width == 400 && frame.height == 480,
            "Expected a rendered Azahar frame.");
    uint64_t hash = UINT64_C(1469598103934665603);
    for (unsigned y = 48; y < 179; ++y) {
        for (unsigned x = 70; x < 330; ++x) {
            const uint8_t *pixel = frame.pixels + y * frame.stride + x * 4;
            for (unsigned channel = 0; channel < 3; ++channel) {
                hash = (hash ^ pixel[channel]) * UINT64_C(1099511628211);
            }
        }
    }
    return hash;
}

static void change_2048_board(RBSession *session, uint64_t before) {
    for (unsigned direction = 4; direction <= 7; ++direction) {
        run_frames(session, 3, (uint16_t)(1U << direction));
        run_frames(session, 3, 0);
        if (board_hash(session) != before) {
            return;
        }
    }
    require(false, "Directional input did not change the 2048 board.");
}

static double milliseconds(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return (double)now.tv_sec * 1000 + (double)now.tv_nsec / 1000000;
}

int main(int argc, char **argv) {
    if (argc != 6) {
        fprintf(stderr, "usage: %s CORE ROM SYSTEM_DIRECTORY SAVE_DIRECTORY 2048|MINESWEEPER\n", argv[0]);
        return EXIT_FAILURE;
    }
    const bool verifyBoard = strcmp(argv[5], "2048") == 0;
    require(verifyBoard || strcmp(argv[5], "MINESWEEPER") == 0, "Unexpected fixture.");
    char error[512] = {0};
    RBSession *session = rb_create(argv[1], argv[2], argv[3], argv[4], error, sizeof(error));
    require(session != NULL, error);
    const char *version = rb_library_version(session);
    require(strstr(version, "+state-workers1") != NULL, "Expected the patched Azahar core.");

    run_frames(session, 120, 0);
    for (unsigned cycle = 1; cycle <= 6; ++cycle) {
        const uint64_t before = board_hash(session);
        const double saveStart = milliseconds();
        const size_t size = rb_state_size(session);
        require(size > 0, "The core did not expose a snapshot.");
        void *snapshot = malloc(size);
        require(snapshot && rb_save_state(session, snapshot, size), "Could not save the snapshot.");
        const double saveEnd = milliseconds();

        if (verifyBoard) {
            change_2048_board(session, before);
            if (cycle == 1) {
                run_frames(session, 15, 0);
                const uint64_t changed = board_hash(session);
                require(changed != before, "Expected the live board to differ from the saved one.");
                require(size > 1 && !rb_load_state(session, snapshot, size - 1),
                        "The core accepted a truncated compressed snapshot.");
                run_frames(session, 4, 0);
                require(board_hash(session) == changed, "The rejected snapshot changed the live board.");
                puts("2048 kept the live board after rejecting a truncated snapshot.");
            }
        } else {
            run_frames(session, 5, 0);
        }

        const double restoreStart = milliseconds();
        require(rb_load_state(session, snapshot, size), "Could not restore the snapshot.");
        const double restoreEnd = milliseconds();
        free(snapshot);

        run_frames(session, 4, 0);
        const uint64_t after = board_hash(session);
        if (verifyBoard) {
            require(after == before, "The restored 2048 board differed from the saved board.");
        }
        printf("%s cycle %u: save %.1f ms, restore %.1f ms\n",
               argv[5], cycle, saveEnd - saveStart, restoreEnd - restoreStart);
        fflush(stdout);
    }
    rb_destroy(session);
    return EXIT_SUCCESS;
}
