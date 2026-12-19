#include "RetroBridge.h"
#include "../Sources/RetroBridge/RetroVideo.h"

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
        fprintf(stderr, "%s: %s\n", fixture ? fixture->game : "Software video", message);
        fflush(stderr);
        _Exit(EXIT_FAILURE);
    }
}

static void check_software_video(enum retro_pixel_format format, const void *words, size_t rowBytes,
                                 const uint8_t expected[16]) {
    uint8_t input[19];
    uint8_t output[18];
    const size_t pitch = rowBytes + 1;
    memset(input, 0xD5, sizeof(input));
    memset(output, 0xCC, sizeof(output));
    memcpy(input + 1, words, rowBytes);
    memcpy(input + 1 + pitch, (const uint8_t *)words + rowBytes, rowBytes);

    const struct RBSoftwareVideo software = {input + 1, pitch, format};
    struct RBVideoLayout layout;
    require(rb_video_layout(2, 2, &software, &layout), NULL, "Padded source layout was rejected.");
    require(layout.stride == 8 && layout.byteCount == 16, NULL, "RGBA output was not tightly packed.");
    rb_video_pack_rgba(&software, &layout, output + 1);
    require(memcmp(output + 1, expected, 16) == 0, NULL, "Converted RGBA channels or alpha are incorrect.");
    require(output[0] == 0xCC && output[17] == 0xCC, NULL, "Conversion wrote outside the destination.");
}

static void check_software_video_formats(void) {
    const uint16_t rgb1555[] = {0x7C00, 0x03E0, 0x001F, 0x80A1};
    const uint16_t rgb565[] = {0xF800, 0x07E0, 0x001F, 0x0021};
    const uint32_t xrgb8888[] = {0x11FF0000, 0x2200FF00, 0x330000FF, 0x4480A001};
    const uint8_t expected1555[] = {255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 0, 41, 8, 255};
    const uint8_t expected565[] = {255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 0, 4, 8, 255};
    const uint8_t expected8888[] = {255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 128, 160, 1, 255};
    check_software_video(RETRO_PIXEL_FORMAT_0RGB1555, rgb1555, 4, expected1555);
    check_software_video(RETRO_PIXEL_FORMAT_RGB565, rgb565, 4, expected565);
    check_software_video(RETRO_PIXEL_FORMAT_XRGB8888, xrgb8888, 8, expected8888);

    struct RBVideoLayout layout;
    struct RBSoftwareVideo software = {xrgb8888, 7, RETRO_PIXEL_FORMAT_XRGB8888};
    require(!rb_video_layout(2, 2, &software, &layout), NULL, "A truncated source row was accepted.");
    software.pitch = SIZE_MAX;
    require(!rb_video_layout(2, 2, &software, &layout), NULL, "An overflowing source pitch was accepted.");
    software.pitch = 8;
    software.format = RETRO_PIXEL_FORMAT_UNKNOWN;
    require(!rb_video_layout(2, 2, &software, &layout), NULL, "An unsupported pixel format was accepted.");
    require(!rb_video_layout(0, 2, NULL, &layout), NULL, "An empty readback buffer was accepted.");
    require(!rb_video_layout(2, 8193, NULL, &layout), NULL, "An oversized readback buffer was accepted.");
    require(rb_video_layout(8192, 8192, NULL, &layout), NULL, "The maximum readback dimensions were rejected.");
    require(layout.stride == 32768 && layout.byteCount == 268435456, NULL, "The maximum readback size is incorrect.");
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
    check_software_video_formats();
    for (size_t index = 0; index < sizeof(fixtures) / sizeof(fixtures[0]); index++) {
        check_fixture(&fixtures[index], argv[1], argv[2], argv[3], argv[4]);
    }
    return EXIT_SUCCESS;
}
