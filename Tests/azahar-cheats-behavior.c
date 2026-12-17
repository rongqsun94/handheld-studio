// SPDX-License-Identifier: CC0-1.0
#include "RetroBridge.h"

#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum {
    initialReward = 20, initialBadge = 36, initialScene = 52,
    cyanReward = 184, amberReward = 240, unlockedBadge = 200, patchBadge = 157, alternateScene = 222,
    buttonB = 1u << 0, buttonX = 1u << 9,
};

typedef struct { int reward, badge, scene; } GuestState;
typedef struct { void *bytes; size_t size; } Snapshot;

static void require(bool condition, const char *message) {
    if (condition) return;
    fprintf(stderr, "%s\n", message ? message : "The core stopped unexpectedly.");
    exit(EXIT_FAILURE);
}

static GuestState state(RBFrame frame, unsigned scale) {
    const GuestState notReady = {-1, -1, -1};
    if (!frame.pixels || frame.width != 400 * scale || frame.height != 480 * scale ||
        frame.stride < frame.width * 4) return notReady;
    const uint8_t *row = frame.pixels + 360 * scale * frame.stride;
    const uint8_t *reward = row + 4 * 88 * scale;
    const uint8_t *badge = row + 4 * 200 * scale;
    const uint8_t *scene = row + 4 * 312 * scale;
    if (reward[1] != 72 || reward[2] != 128 || badge[0] != 58 || badge[2] != 90 ||
        scene[0] != 78 || scene[1] != 106) return notReady;
    return (GuestState){reward[0], badge[1], scene[2]};
}

static bool matches(GuestState sample, GuestState expected) {
    return sample.reward == expected.reward && sample.badge == expected.badge && sample.scene == expected.scene;
}

static void run(RBSession *session, unsigned count) {
    for (unsigned n = 0; n < count; ++n) require(rb_run(session), rb_error(session));
}

static void wait_state(RBSession *session, unsigned scale, GuestState expected, const char *stage) {
    GuestState sample = {0};
    for (unsigned n = 0; n < 120; ++n) {
        run(session, 1);
        sample = state(rb_frame(session), scale);
        if (matches(sample, expected)) return;
    }
    fprintf(stderr, "%s expected reward %d, badge %d, scene %d; rendered %d, %d, %d.\n",
            stage, expected.reward, expected.badge, expected.scene,
            sample.reward, sample.badge, sample.scene);
    exit(EXIT_FAILURE);
}

static void stable(RBSession *session, unsigned scale, GuestState expected, const char *stage) {
    wait_state(session, scale, expected, stage);
    // At 60 Hz forty frames span several Gateway cheat engine ticks.
    for (unsigned n = 0; n < 40; ++n) {
        run(session, 1);
        require(matches(state(rb_frame(session), scale), expected), stage);
    }
}

static void press(RBSession *session, uint16_t button) {
    rb_set_input(session, button, 0, 0, false);
    run(session, 3);
    rb_set_input(session, 0, 0, 0, false);
}

static Snapshot save_snapshot(RBSession *session) {
    const size_t size = rb_state_size(session);
    require(size > 0 && size <= 64 * 1024 * 1024, "Invalid 3DS snapshot size.");
    void *bytes = malloc(size);
    require(bytes && rb_save_state(session, bytes, size), "Could not save the 3DS snapshot.");
    return (Snapshot){bytes, size};
}

static void load_snapshot(RBSession *session, Snapshot snapshot) {
    require(rb_load_state(session, snapshot.bytes, snapshot.size), "Could not restore the 3DS snapshot.");
}

static RBSession *open(const char *core, const char *rom, const char *system, const char *saves,
                       const char *vulkan, unsigned scale) {
    char error[1024] = {0};
    RBSession *session = scale == 1 ? rb_create(core, rom, system, saves, error, sizeof(error))
                                    : rb_create_3ds_high_resolution(core, rom, system, saves, vulkan,
                                                                   scale, error, sizeof(error));
    require(session != NULL, error);
    return session;
}

int main(int argc, char **argv) {
    if (argc != 9 && argc != 10) {
        fprintf(stderr, "Usage: %s CORE ROM SYSTEM SAVES ADDRESSES SCALE MOLTENVK baseline|cheats [PREVIOUS_CORE]\n", argv[0]);
        return EXIT_FAILURE;
    }
    require(!strcmp(argv[6], "1") || !strcmp(argv[6], "3"), "Expected 1× software or 3× Vulkan.");
    const unsigned scale = !strcmp(argv[6], "1") ? 1 : 3;
    const GuestState initial = {initialReward, initialBadge, initialScene};
    const GuestState initialAlt = {initialReward, initialBadge, alternateScene};
    RBSession *session = open(argv[1], argv[2], argv[3], argv[4], argv[7], scale);
    wait_state(session, scale, initial, "cold boot");
    printf("Initial guest frame %u×%u, core %s.\n", rb_frame(session).width, rb_frame(session).height,
           rb_library_version(session));
    if (!strcmp(argv[8], "baseline")) {
        require(!rb_cheats_supported(session), "An unpatched core must not advertise Gateway cheats.");
        press(session, buttonX);
        wait_state(session, scale, initialAlt, "changed scene");
        rb_destroy(session);
        puts("PASS old core rendered both diagnostic scenes and did not advertise Gateway cheats.");
        return EXIT_SUCCESS;
    }
    require(!strcmp(argv[8], "cheats"), "Unknown test mode.");
    require(rb_cheats_supported(session), "This 3DS core does not expose Gateway cheats.");
    const Snapshot clean = save_snapshot(session);

    FILE *addresses = fopen(argv[5], "r");
    uint32_t reward = 0;
    uint32_t badge = 0;
    require(addresses && fscanf(addresses, "%" SCNx32 " %" SCNx32, &reward, &badge) == 2,
            "Could not read the diagnostic cartridge's symbols.");
    fclose(addresses);
    require(reward >= 0x100000U && reward < 0x10000000U && reward % 4 == 0 &&
            badge >= 0x100000U && badge < 0x10000000U && badge % 4 == 0, "Invalid diagnostic addresses.");
    char cyan[32], amber[32], conditional[64], patch[48], incompletePatch[32];
    snprintf(cyan, sizeof(cyan), "%08" PRIX32 " %08X", reward, cyanReward);
    snprintf(amber, sizeof(amber), "%08" PRIX32 " %08X", reward, amberReward);
    snprintf(conditional, sizeof(conditional), "%08" PRIX32 " %08X\r\n%08" PRIX32 " %08X\nD0000000 00000000",
             reward | 0x50000000U, amberReward, badge, unlockedBadge);
    snprintf(patch, sizeof(patch), "%08" PRIX32 " 00000001\nF000009D 00000000", badge | 0xe0000000U);
    snprintf(incompletePatch, sizeof(incompletePatch), "%08" PRIX32 " 00000009", badge | 0xe0000000U);

    require(!rb_cheat_code_is_valid(session, "YZ000000 00000000") &&
            !rb_cheat_code_is_valid(session, "F0000000 00000000") &&
            !rb_cheat_code_is_valid(session, incompletePatch), "An invalid line or truncated block was accepted.");
    require(rb_cheat_code_is_valid(session, cyan) && rb_cheat_code_is_valid(session, conditional) &&
            rb_cheat_code_is_valid(session, patch),
            "The core rejected the diagnostic Gateway code.");
    require(rb_set_cheat(session, 4, true, conditional), "Could not set the multiline cheat.");
    stable(session, scale, initial, "incorrect multiline condition affected the guest");
    require(rb_set_cheat(session, 2, true, cyan), "Could not set the reward entry.");
    wait_state(session, scale, (GuestState){cyanReward, initialBadge, initialScene}, "single write");
    require(rb_set_cheat(session, 2, true, amber), "Could not replace the reward entry.");
    stable(session, scale, (GuestState){amberReward, unlockedBadge, initialScene}, "edited write and conditional");
    require(!rb_set_cheat(session, 2, true, incompletePatch), "A malformed edit replaced an active entry.");
    load_snapshot(session, clean);
    stable(session, scale, (GuestState){amberReward, unlockedBadge, initialScene}, "active codes after clean snapshot");
    free(clean.bytes);
    puts("PASS single and multiline entries changed real guest variables; editing replaced the selected index.");

    press(session, buttonX);
    wait_state(session, scale, (GuestState){amberReward, unlockedBadge, alternateScene}, "altered scene");
    const Snapshot altered = save_snapshot(session);
    require(rb_set_cheat(session, 4, false, NULL), "Could not disable the multiline entry.");
    press(session, buttonB);
    stable(session, scale, (GuestState){amberReward, initialBadge, alternateScene}, "one disabled entry");
    require(rb_clear_cheats(session), "Could not clear all entries.");
    press(session, buttonB);
    stable(session, scale, initialAlt, "cleared cheats reapplied");

    load_snapshot(session, altered);
    wait_state(session, scale, (GuestState){amberReward, unlockedBadge, alternateScene}, "restored guest values");
    press(session, buttonB);
    stable(session, scale, initialAlt, "snapshot restored the old active cheat list");
    puts("PASS disabling one entry retained the other; restore used the current cheat list, including when empty.");
    free(altered.bytes);

    require(rb_set_cheat(session, 2, true, patch), "Could not activate the byte patch.");
    stable(session, scale, (GuestState){initialReward, patchBadge, alternateScene}, "E-code inline byte patch");
    require(rb_clear_cheats(session), "Could not clear the byte patch.");
    press(session, buttonB);
    wait_state(session, scale, initialAlt, "guest reset after byte patch");
    puts("PASS a complete E-code wrote its inline byte payload; a truncated E-code was rejected.");

    require(rb_set_cheat(session, 2, true, cyan), "Could not activate the reward before reset.");
    wait_state(session, scale, (GuestState){cyanReward, initialBadge, alternateScene}, "cheat before reset");
    rb_reset(session);
    stable(session, scale, (GuestState){cyanReward, initialBadge, initialScene}, "active cheat after reset");
    rb_destroy(session);
    session = open(argv[1], argv[2], argv[3], argv[4], argv[7], scale);
    stable(session, scale, initial, "active cheat leaked into a fresh session");
    puts("PASS active entry kept working after reset; a fresh session started with no cheats.");

    if (argc == 10) {
        const Snapshot current = save_snapshot(session);
        rb_destroy(session);
        session = open(argv[9], argv[2], argv[3], argv[4], argv[7], scale);
        wait_state(session, scale, initial, "cold boot on previous core");
        press(session, buttonX);
        wait_state(session, scale, initialAlt, "different guest scene on previous core");
        const Snapshot previous = save_snapshot(session);
        load_snapshot(session, current);
        wait_state(session, scale, initial, "updated snapshot on previous core");
        free(current.bytes);
        rb_destroy(session);
        session = open(argv[1], argv[2], argv[3], argv[4], argv[7], scale);
        wait_state(session, scale, initial, "cold boot on updated core");
        load_snapshot(session, previous);
        wait_state(session, scale, initialAlt, "previous snapshot on updated core");
        free(previous.bytes);
        puts("PASS previous and updated cores restored the original guest scene in both directions.");
    }
    rb_destroy(session);
    return EXIT_SUCCESS;
}
