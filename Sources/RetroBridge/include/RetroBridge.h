#ifndef HANDHELD_STUDIO_RETRO_BRIDGE_H
#define HANDHELD_STUDIO_RETRO_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct RBSession RBSession;

typedef struct {
    const uint8_t *pixels;
    unsigned width;
    unsigned height;
    size_t stride;
    uint64_t sequence;
} RBFrame;

typedef struct {
    const int16_t *samples;
    size_t frames;
    double sampleRate;
} RBAudio;

/* Game Boy Printer image rows are 8-bit grayscale. Blank paper margins are in rows. */
typedef struct {
    const uint8_t *pixels;
    unsigned width;
    unsigned height;
    unsigned topMargin;
    unsigned bottomMargin;
} RBPrinterStrip;

/* Call session functions serially. A core's ABI has a single active instance. */
RBSession *rb_create(const char *corePath, const char *romPath,
                     const char *systemDirectory, const char *saveDirectory,
                     char *error, size_t errorCapacity);
/* mGBA accepts Game Boy, Game Boy Color, and Super Game Boy. */
RBSession *rb_create_game_boy(const char *corePath, const char *romPath,
                              const char *systemDirectory, const char *saveDirectory,
                              const char *model, bool border, char *error, size_t errorCapacity);
/* Render 3DS with Vulkan at one to three times the native resolution. */
RBSession *rb_create_3ds_high_resolution(const char *corePath, const char *romPath,
                                         const char *systemDirectory, const char *saveDirectory,
                                         const char *vulkanLibraryPath, unsigned resolution,
                                         char *error, size_t errorCapacity);
/* Texture packs and dumps use Azahar's per-title directories in the normal save profile. */
RBSession *rb_create_3ds_with_textures(const char *corePath, const char *romPath,
                                       const char *systemDirectory, const char *saveDirectory,
                                       const char *vulkanLibraryPath, unsigned resolution,
                                       bool replaceTextures, bool dumpTextures,
                                       char *error, size_t errorCapacity);
/* Start melonDS in the interpreter when requested. Both Slot-2 paths can be null. */
RBSession *rb_create_ds(const char *corePath, const char *ndsPath,
                        const char *gbaPath, const char *gbaSavePath,
                        const char *systemDirectory, const char *saveDirectory, bool interpreter,
                        char *error, size_t errorCapacity);
/* Render DS 3D at two to four times the native size using a hardware-enabled core. */
RBSession *rb_create_ds_high_resolution(const char *corePath, const char *ndsPath,
                                         const char *gbaPath, const char *gbaSavePath,
                                         const char *systemDirectory, const char *saveDirectory,
                                         bool interpreter, unsigned resolution, char *error, size_t errorCapacity);
/* Use an IPv4 DNS override in single-player DS mode at 1x to 4x resolution.
 * melonDS can persist the override to firmware in the supplied system directory. */
RBSession *rb_create_ds_with_dns(const char *corePath, const char *ndsPath,
                                 const char *gbaPath, const char *gbaSavePath,
                                 const char *systemDirectory, const char *saveDirectory, bool interpreter,
                                 unsigned resolution, const char *dns, char *error, size_t errorCapacity);
/* A null language preserves the loaded firmware language. Explicit languages use ISO 639-1 codes. */
RBSession *rb_create_ds_with_options(const char *corePath, const char *ndsPath,
                                     const char *gbaPath, const char *gbaSavePath,
                                     const char *systemDirectory, const char *saveDirectory, bool interpreter,
                                     unsigned resolution, const char *dns, const char *language,
                                     char *error, size_t errorCapacity);
/* Start in DS mode. A receiver keeps its cartridge inserted and requires a native
 * DS firmware boot. The caller can attach the usual two-window Wi-Fi transport. */
RBSession *rb_create_ds_transfer(const char *corePath, const char *ndsPath,
                                const char *systemDirectory, const char *saveDirectory,
                                bool firmwareReceiver, bool interpreter, char *error, size_t errorCapacity);
RBSession *rb_create_ds_transfer_with_language(const char *corePath, const char *ndsPath,
                                              const char *systemDirectory, const char *saveDirectory,
                                              bool firmwareReceiver, bool interpreter, const char *language,
                                              char *error, size_t errorCapacity);
/* gbaSavePath can be null; a provided path must be a writable working copy. */
RBSession *rb_create_with_gba_slot(const char *corePath, const char *ndsPath,
                                  const char *gbaPath, const char *gbaSavePath,
                                  const char *systemDirectory, const char *saveDirectory,
                                  char *error, size_t errorCapacity);
/* Both ROMs have an independent battery buffer available before the first frame. */
RBSession *rb_create_with_gba_link(const char *corePath, const char *player1ROM,
                                  const char *player2ROM, const char *systemDirectory,
                                  const char *saveDirectory, char *error, size_t errorCapacity);
/* Two GBA cartridges with one Wireless Adapter each in the same local radio room. */
RBSession *rb_create_with_gba_wireless(const char *corePath, const char *player1ROM,
                                      const char *player2ROM, const char *systemDirectory,
                                      const char *saveDirectory, char *error, size_t errorCapacity);
RBSession *rb_create_with_gb_link(const char *corePath, const char *player1ROM,
                                 const char *player2ROM, const char *systemDirectory,
                                 const char *saveDirectory, char *error, size_t errorCapacity);
/* Use two CGB cartridges with only the Game Boy Color infrared ports connected. */
RBSession *rb_create_with_gbc_infrared(const char *corePath, const char *player1ROM,
                                      const char *player2ROM, const char *systemDirectory,
                                      const char *saveDirectory, char *error, size_t errorCapacity);
void rb_destroy(RBSession *session);
const char *rb_error(const RBSession *session);
const char *rb_library_version(const RBSession *session);

bool rb_run(RBSession *session);
void rb_reset(RBSession *session);
void rb_set_input(RBSession *session, uint16_t buttons,
                  int16_t pointerX, int16_t pointerY, bool pointerDown);
void rb_set_second_input(RBSession *session, uint16_t buttons);
void rb_set_analog(RBSession *session, int16_t leftX, int16_t leftY,
                   int16_t rightX, int16_t rightY);
void rb_set_ds_layout(RBSession *session, bool horizontal);
/* Selects Mac local time or emulated elapsed time on a loaded Nintendo DS core. */
bool rb_set_ds_host_clock(RBSession *session, bool enabled);
void rb_set_fast_forward(RBSession *session, bool enabled);

/* Zero rate means unsupported. A clip is copied, starts on each press and plays once.
 * Passing NULL and zero restores simulated blowing. PCM is signed 16-bit mono. */
unsigned rb_microphone_rate(const RBSession *session);
bool rb_set_microphone_clip(RBSession *session, const int16_t *samples, size_t count);
void rb_set_microphone_pressed(RBSession *session, bool pressed);
/* Live mono PCM at rb_microphone_rate. Feed on the same thread that runs the core. */
bool rb_set_microphone_live(RBSession *session, bool enabled);
bool rb_push_microphone_live(RBSession *session, const int16_t *samples, size_t count);

/* Available with the printer-capable SameBoy core in single-player mode. Copy a strip
 * before consuming it. A peek returns an empty strip when there is no pending output. */
bool rb_game_boy_printer_supported(const RBSession *session);
bool rb_set_game_boy_printer(RBSession *session, bool connected);
RBPrinterStrip rb_game_boy_printer_strip(const RBSession *session);
void rb_consume_game_boy_printer_strip(RBSession *session);

/* A player index is zero-based. Pending is -1 for a cartridge without the reader.
 * Queue appends copied strips in order and rejects the entire batch on failure. */
int rb_ereader_pending(RBSession *session, unsigned player);
bool rb_ereader_queue(RBSession *session, unsigned player, const uint8_t *bytes, size_t byteCount,
                      const size_t *stripSizes, size_t stripCount);

/* A 3DS camera image is copied and fed to the guest cameras. Pixels are top-down RGBA8.
 * Pass NULL with zero dimensions and stride to restore the blank camera. */
bool rb_3ds_camera_supported(const RBSession *session);
bool rb_set_3ds_camera_frame(RBSession *session, const uint8_t *rgba, unsigned width,
                             unsigned height, size_t stride);

/* Device axes are right, up, and toward the viewer. Acceleration includes gravity
 * in m/s² and angular velocity is in rad/s. */
typedef struct {
    float accelerationX, accelerationY, accelerationZ;
    float angularX, angularY, angularZ;
} RB3DSMotion;

bool rb_3ds_motion_supported(const RBSession *session);
bool rb_set_3ds_motion(RBSession *session, RB3DSMotion motion);

typedef enum {
    RB_3DS_STEREO_OFF,
    RB_3DS_STEREO_ANAGLYPH,
    RB_3DS_STEREO_SIDE_BY_SIDE,
} RB3DSStereoMode;

/* The guest slider is expressed as 0...100 in steps of 10. When 3D is off the
 * guest slider is zero. The mode is applied during the next call to rb_run. */
bool rb_3ds_stereo_supported(const RBSession *session);
bool rb_set_3ds_stereo(RBSession *session, RB3DSStereoMode mode, unsigned depth);

/* Frame data is tightly packed RGBA8. Audio is interleaved signed 16-bit stereo. */
/* Returned buffers remain valid until the next mutating session operation. */
RBFrame rb_frame(const RBSession *session);
RBAudio rb_audio(const RBSession *session);
double rb_fps(const RBSession *session);
double rb_aspect_ratio(const RBSession *session);

size_t rb_state_size(RBSession *session);
bool rb_snapshots_supported(const RBSession *session);
bool rb_save_state(RBSession *session, void *buffer, size_t size);
bool rb_load_state(RBSession *session, const void *buffer, size_t size);

/* Checks the code format. The core decides whether a valid code affects this game.
 * mGBA appends enabled codes. To edit or disable them, clear and reapply the enabled list.
 * Azahar accepts a null code when disabled to remove exactly that index. */
bool rb_cheats_supported(const RBSession *session);
bool rb_cheat_code_is_valid(const RBSession *session, const char *code);
bool rb_clear_cheats(RBSession *session);
bool rb_set_cheat(RBSession *session, unsigned index, bool enabled, const char *code);

/* Memory IDs: 0 cartridge save RAM, 1 real-time clock, 2 read-only system RAM,
 * 3 player two's cartridge save RAM, 4 player two's real-time clock.
 * Clock buffers use the core's native format. */
size_t rb_memory_size(RBSession *session, unsigned id);
bool rb_read_memory(RBSession *session, unsigned id, void *buffer, size_t size);
bool rb_write_memory(RBSession *session, unsigned id, const void *buffer, size_t size);
/* Load the mGBA desktop Flash1M clock trailer, or clear an imported clock with NULL and 0. */
bool rb_load_gba_rtc(RBSession *session, const uint8_t *bytes, size_t size);
/* Capture the active Flash1M clock in the 16-byte mGBA desktop format. */
bool rb_save_gba_rtc(RBSession *session, void *bytes, size_t size);
/* In a GBA link session, player 0 and player 1 address separate cartridge clocks. */
bool rb_load_gba_rtc_for_player(RBSession *session, unsigned player, const uint8_t *bytes, size_t size);
bool rb_save_gba_rtc_for_player(RBSession *session, unsigned player, void *bytes, size_t size);

#ifdef __cplusplus
}
#endif

#endif
