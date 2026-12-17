#include "RetroBridge.h"

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct Fixture {
    const char *core;
    const char *game;
    unsigned width;
    unsigned height;
    bool expectAudio;
    bool expectBattery;
    bool expectSnapshots;
};

static const struct Fixture fixtures[] = {
    {"mgba", "libbet.gb", 160, 144, true, false, true},
    {"mgba", "cgb-acid2.gbc", 160, 144, true, false, true},
    {"mgba", "varooom-3d.gba", 240, 160, true, true, true},
    {"melondsds", "quina.nds", 256, 384, true, false, true},
    {"azahar", "2048-3ds.3dsx", 400, 480, false, false, false},
    {"azahar", "minesweeper.cci", 400, 480, false, false, false},
    {"azahar", "minesweeper.3ds", 400, 480, false, false, false},
};

static void require(bool condition, const struct Fixture *fixture, const char *message) {
    if (!condition) {
        fprintf(stderr, "%s: %s\n", fixture->game, message);
        fflush(stderr);
        _Exit(EXIT_FAILURE);
    }
}

static bool frame_has_detail(RBFrame frame) {
    for (unsigned row = 0; row < frame.height; row++) {
        const uint8_t *pixels = frame.pixels + row * frame.stride;
        for (unsigned column = 0; column < frame.width; column++) {
            if (memcmp(frame.pixels, pixels + column * 4, 3) != 0) {
                return true;
            }
        }
    }
    return false;
}

static void check_cartridge_save(RBSession *session, const struct Fixture *fixture) {
    const size_t size = rb_memory_size(session, 0);
    require(size > 0, fixture, "Core did not expose cartridge save RAM.");
    uint8_t *original = malloc(size);
    uint8_t *reloaded = malloc(size);
    require(original && reloaded, fixture, "Could not allocate the cartridge save test buffers.");
    require(rb_read_memory(session, 0, original, size), fixture, "Could not read cartridge save RAM.");
    original[0] ^= 0xFF;
    require(rb_write_memory(session, 0, original, size), fixture, "Could not write cartridge save RAM.");
    require(rb_read_memory(session, 0, reloaded, size), fixture, "Could not read back cartridge save RAM.");
    require(memcmp(original, reloaded, size) == 0, fixture, "Cartridge save RAM changed during round trip.");
    original[0] ^= 0xFF;
    require(rb_write_memory(session, 0, original, size), fixture, "Could not restore original cartridge save RAM.");
    free(original);
    free(reloaded);
}

static void check_fixture(const struct Fixture *fixture, const char *coreDirectory,
                          const char *fixtureDirectory, const char *systemDirectory, const char *saveDirectory) {
    char corePath[4096];
    char gamePath[4096];
    const int coreLength = snprintf(corePath, sizeof(corePath), "%s/%s_libretro.dylib", coreDirectory, fixture->core);
    const int gameLength = snprintf(gamePath, sizeof(gamePath), "%s/%s", fixtureDirectory, fixture->game);
    require(coreLength > 0 && (size_t)coreLength < sizeof(corePath), fixture, "Core path is too long.");
    require(gameLength > 0 && (size_t)gameLength < sizeof(gamePath), fixture, "Game path is too long.");
    char error[512];
    RBSession *session = rb_create(corePath, gamePath, systemDirectory, saveDirectory, error, sizeof(error));
    require(session != NULL, fixture, error);

    size_t audioFrames = 0;
    for (unsigned frameNumber = 0; frameNumber < 180; frameNumber++) {
        require(rb_run(session), fixture, rb_error(session));
        audioFrames += rb_audio(session).frames;
    }
    const RBFrame frame = rb_frame(session);
    require(frame.pixels && frame.width == fixture->width && frame.height == fixture->height &&
            frame.stride == frame.width * 4 && frame.sequence > 0, fixture, "Incorrect video output geometry.");
    require(frame_has_detail(frame), fixture, "The core displayed a solid-color frame.");
    if (fixture->expectAudio) {
        require(audioFrames > 0 && rb_audio(session).sampleRate > 0, fixture, "The core produced no audio frames.");
    }

    const size_t stateSize = rb_state_size(session);
    if (fixture->expectSnapshots) {
        require(stateSize > 0, fixture, "The core did not expose a snapshot.");
        void *state = malloc(stateSize);
        require(state && rb_save_state(session, state, stateSize), fixture, "Could not create a snapshot.");
        require(rb_run(session), fixture, rb_error(session));
        require(rb_load_state(session, state, stateSize), fixture, "Could not restore the snapshot.");
        require(rb_run(session), fixture, rb_error(session));
        free(state);
    } else {
        require(stateSize == 0, fixture, "Unsupported snapshots are exposed.");
        const uint8_t unavailable = 0;
        require(!rb_load_state(session, &unavailable, sizeof(unavailable)), fixture, "Unsupported snapshot restoration was allowed.");
    }

    if (fixture->expectBattery) {
        check_cartridge_save(session, fixture);
    }
    printf("%s  %ux%u  %.2f fps  %zu audio frames  %zu-byte snapshot  %zu-byte cartridge save  [%s]\n",
           fixture->game, frame.width, frame.height, rb_fps(session), audioFrames, stateSize,
           rb_memory_size(session, 0), rb_library_version(session));
    fflush(stdout);
    rb_destroy(session);
}

int main(int argc, char **argv) {
    if (argc != 5) {
        fprintf(stderr, "usage: %s CORE_DIRECTORY FIXTURE_DIRECTORY SYSTEM_DIRECTORY SAVE_DIRECTORY\n", argv[0]);
        return EXIT_FAILURE;
    }
    for (size_t index = 0; index < sizeof(fixtures) / sizeof(fixtures[0]); index++) {
        check_fixture(&fixtures[index], argv[1], argv[2], argv[3], argv[4]);
    }
    return EXIT_SUCCESS;
}
