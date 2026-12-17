#include "RetroBridge.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void fail(const char *message) {
    fprintf(stderr, "%s\n", message ? message : "Azahar stopped unexpectedly.");
    exit(EXIT_FAILURE);
}

static void close_and_fail(RBSession *session, const char *message) {
    char diagnostic[512];
    snprintf(diagnostic, sizeof(diagnostic), "%s", message ? message : "Azahar stopped unexpectedly.");
    rb_destroy(session);
    fail(diagnostic);
}

static void run_frames(RBSession *session, unsigned count) {
    for (unsigned index = 0; index < count; ++index) {
        if (!rb_run(session)) close_and_fail(session, rb_error(session));
    }
}

static void require_counter(RBSession *session, unsigned expected) {
    const RBFrame frame = rb_frame(session);
    const unsigned scale = frame.width / 400;
    if (!frame.pixels || scale == 0 || frame.width != 400 * scale || frame.height != 480 * scale) {
        close_and_fail(session, "Expected both 3DS screens.");
    }
    const uint8_t *sample = frame.pixels + (360 * scale) * frame.stride + (200 * scale) * 4;
    if (sample[0] != 32 || sample[1] != expected || sample[2] != 160) {
        fprintf(stderr, "Expected counter %u. Bottom screen pixel RGBA %u %u %u %u.\n",
                expected, sample[0], sample[1], sample[2], sample[3]);
        close_and_fail(session, "3DS counter verification failed.");
    }
}

static RBSession *boot_counter(const char *core, const char *rom, const char *system,
                               const char *saves, unsigned expected) {
    char error[512] = {0};
    RBSession *session = rb_create(core, rom, system, saves, error, sizeof(error));
    if (!session) fail(error);
    run_frames(session, 90);
    require_counter(session, expected);
    printf("Cold boot read counter %u from %s\n", expected, saves);
    return session;
}

static void commit_counter(RBSession *session, unsigned expected) {
    rb_set_input(session, 1U << 8, 0, 0, false); // RetroPad A
    run_frames(session, 3);
    rb_set_input(session, 0, 0, 0, false);
    run_frames(session, 45);
    require_counter(session, expected);
    printf("Guest committed counter %u\n", expected);
}

static void open_counter(const char *core, const char *rom, const char *system, const char *saves,
                         unsigned expected, bool increment) {
    RBSession *session = boot_counter(core, rom, system, saves, expected);
    if (increment) commit_counter(session, expected + 1);
    rb_destroy(session);
}

static void cross_restore(const char *core, const char *source, const char *target,
                          const char *system, const char *saves) {
    RBSession *session = boot_counter(core, source, system, saves, 0);
    commit_counter(session, 1);
    const size_t length = rb_state_size(session);
    uint8_t *state = length ? malloc(length) : NULL;
    if (!state || !rb_save_state(session, state, length)) close_and_fail(session, "Could not capture counter 1.");
    commit_counter(session, 2);
    rb_destroy(session);

    session = boot_counter(core, target, system, saves, 2);
    if (!rb_load_state(session, state, length)) close_and_fail(session, rb_error(session));
    free(state);
    run_frames(session, 10);
    require_counter(session, 1);
    commit_counter(session, 2);
    commit_counter(session, 3);
    rb_destroy(session);
    open_counter(core, target, system, saves, 3, false);
    puts("PASS restored the RomFS cursor and continued reading across compressed frames.");
}

int main(int argc, char **argv) {
    if (argc == 7 && strcmp(argv[1], "--cross-restore") == 0) {
        cross_restore(argv[2], argv[3], argv[4], argv[5], argv[6]);
        return EXIT_SUCCESS;
    }
    if (argc == 8 && strcmp(argv[1], "--vulkan") == 0) {
        open_counter(argv[2], argv[5], argv[6], argv[7], 0, true);
        char error[512] = {0};
        RBSession *hardware = rb_create_3ds_high_resolution(argv[3], argv[5], argv[6], argv[7],
                                                            argv[4], 3, error, sizeof(error));
        if (!hardware) fail(error);
        run_frames(hardware, 90);
        if (rb_frame(hardware).width != 1200) close_and_fail(hardware, "Expected a Vulkan 3x frame.");
        require_counter(hardware, 1);
        printf("Vulkan 3x cold boot read the software core's counter 1.\n");
        commit_counter(hardware, 2);
        rb_destroy(hardware);
        open_counter(argv[2], argv[5], argv[6], argv[7], 2, false);
        puts("PASS both 3DS renderers continued the same game save.");
        return EXIT_SUCCESS;
    }
    if (argc == 8 && strcmp(argv[1], "--isolation") == 0) {
        open_counter(argv[2], argv[3], argv[4], argv[5], 0, true);
        RBSession *second = boot_counter(argv[2], argv[3], argv[6], argv[7], 0);
        commit_counter(second, 1);
        commit_counter(second, 2);
        rb_destroy(second);
        open_counter(argv[2], argv[3], argv[4], argv[5], 1, false);
        return EXIT_SUCCESS;
    }
    if (argc != 6 && argc != 7) {
        fprintf(stderr, "Usage: %s CORE ROM SYSTEM SAVES COUNTER [--increment]\n"
                        "       %s --isolation CORE ROM SYSTEM_A SAVES_A SYSTEM_B SAVES_B\n"
                        "       %s --vulkan SOFTWARE VULKAN MOLTENVK ROM SYSTEM SAVES\n"
                        "       %s --cross-restore SOFTWARE SOURCE_ROM TARGET_ROM SYSTEM SAVES\n",
                argv[0], argv[0], argv[0], argv[0]);
        return EXIT_FAILURE;
    }
    char *end;
    const unsigned long expected = strtoul(argv[5], &end, 10);
    const bool increment = argc == 7 && strcmp(argv[6], "--increment") == 0;
    if (!argv[5][0] || *end || expected > 254 || (argc == 7 && !increment)) fail("Invalid counter or flag.");
    open_counter(argv[1], argv[2], argv[3], argv[4], (unsigned)expected, increment);
    return EXIT_SUCCESS;
}
