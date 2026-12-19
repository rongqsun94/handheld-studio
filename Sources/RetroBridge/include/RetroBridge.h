#ifndef HANDHELD_STUDIO_RETRO_BRIDGE_H
#define HANDHELD_STUDIO_RETRO_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include "RetroAudioMetrics.h"
#include "RetroAudioRing.h"
#include "StudioCoreAccessoryCapabilities.h"
#include "StudioCoreCapabilityNames.h"
#include "StudioDSCapabilities.h"
#include "StudioGBACapabilities.h"
#include "StudioCoreManifest.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct RBSession RBSession;
typedef struct RBSoftwareFrameLease RBSoftwareFrameLease;
typedef struct RBGLFrameLease RBGLFrameLease;

typedef struct {
    const uint8_t *pixels;
    unsigned width;
    unsigned height;
    size_t stride;
    uint64_t sequence;
} RBFrame;

typedef struct {
    unsigned x, y, width, height;
} RBFrameRect;

/* Optional presentation metadata for the raw software lease. The canonical
 * frame keeps the original 3DS anaglyph geometry and contains a single top screen. */
typedef struct {
    bool active;
    RBFrameRect left, right, touch;
    unsigned width, height;
} RB3DSAnaglyphLayout;

/* A leased Metal frame. Texture and event are borrowed until the lease is released. */
typedef struct {
    void *lease;
    void *texture;
    void *readyEvent;
    uint64_t readyValue;
    unsigned width;
    unsigned height;
    uint64_t sequence;
    bool bottomLeftOrigin;
} RBMetalFrame;

/* A completed OpenGL frame. The IOSurface remains immutable until its lease is released. */
typedef struct {
    RBGLFrameLease *lease;
    void *surface;
    unsigned width;
    unsigned height;
    uint64_t sequence;
    bool bottomLeftOrigin;
} RBGLMetalFrame;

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
/* Request Metal interoperability during Vulkan device creation. A caller enables
 * delivery separately after launch with rb_set_vulkan_metal_delivery. */
RBSession *rb_create_3ds_with_presentation(const char *corePath, const char *romPath,
                                          const char *systemDirectory, const char *saveDirectory,
                                          const char *vulkanLibraryPath, unsigned resolution,
                                          bool replaceTextures, bool dumpTextures, bool preferMetal,
                                          char *error, size_t errorCapacity);

/* Stable DS launch reasons. The optional diagnostic is independent of the legacy text buffer. */
typedef enum {
    RB_DS_LAUNCH_NONE = 0,
    RB_DS_LAUNCH_MISSING_PATHS = 1,
    RB_DS_LAUNCH_SESSION_BUSY = 2,
    RB_DS_LAUNCH_OUT_OF_MEMORY = 3,
    RB_DS_LAUNCH_CORE_OPEN_FAILED = 4,
    RB_DS_LAUNCH_CONTENT_READ_FAILED = 5,
    RB_DS_LAUNCH_CONTENT_REJECTED = 6,
    RB_DS_LAUNCH_SECURE_AREA_NEEDS_BIOS = 7,
    RB_DS_LAUNCH_SECURE_AREA_UNREADABLE = 8,
    RB_DS_LAUNCH_DOWNLOAD_PLAY_UNAVAILABLE = 9,
    RB_DS_LAUNCH_DOWNLOAD_PLAY_BOOT_FAILED = 10,
    RB_DS_LAUNCH_SLOT2_CARTRIDGE_REQUIRED = 11,
    RB_DS_LAUNCH_SLOT2_UNAVAILABLE = 12,
    RB_DS_LAUNCH_SLOT2_WRITABLE_UNAVAILABLE = 13,
    RB_DS_LAUNCH_DNS_INVALID = 14,
    RB_DS_LAUNCH_DNS_REQUIRES_SOLO = 15,
    RB_DS_LAUNCH_DNS_CONFIGURATION_FAILED = 16,
    RB_DS_LAUNCH_LANGUAGE_INVALID = 17,
    RB_DS_LAUNCH_LANGUAGE_CONFIGURATION_FAILED = 18,
    RB_DS_LAUNCH_RESOLUTION_INVALID = 19,
    RB_DS_LAUNCH_RESOLUTION_REQUIRES_NATIVE = 20,
    RB_DS_LAUNCH_OPENGL_BUILD_UNAVAILABLE = 21,
    RB_DS_LAUNCH_OPENGL_CORE_UNAVAILABLE = 22,
    RB_DS_LAUNCH_OPENGL_INITIALIZATION_FAILED = 23,
    RB_DS_LAUNCH_WIFI_CORE_UNAVAILABLE = 24,
    RB_DS_LAUNCH_WIFI_ENDPOINTS_INVALID = 25,
    RB_DS_LAUNCH_WIFI_ROOM_INVALID = 26,
    RB_DS_LAUNCH_WIFI_SOCKET_FAILED = 27,
    RB_DS_LAUNCH_WIFI_BIND_FAILED = 28,
    RB_DS_LAUNCH_WIFI_VERIFY_FAILED = 29,
    RB_DS_LAUNCH_WIFI_INTERFACE_UNAVAILABLE = 30,
    RB_DS_LAUNCH_INFRARED_CORE_UNAVAILABLE = 31,
    RB_DS_LAUNCH_INFRARED_ENDPOINT_UNAVAILABLE = 32,
} RBDSLaunchReason;

typedef struct {
    RBDSLaunchReason reason;
    int systemError;       /* POSIX errno when available, otherwise zero. */
    unsigned resolution;  /* Requested DS renderer scale, or zero for an endpoint check. */
} RBDSLaunchDiagnostic;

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
RBSession *rb_create_ds_with_diagnostic(const char *corePath, const char *ndsPath,
                                        const char *gbaPath, const char *gbaSavePath,
                                        const char *systemDirectory, const char *saveDirectory, bool interpreter,
                                        unsigned resolution, const char *dns, const char *language,
                                        RBDSLaunchDiagnostic *diagnostic, char *error, size_t errorCapacity);
/* Start in DS mode. A receiver keeps its cartridge inserted and requires a native
 * DS firmware boot. The caller can attach the usual two-window Wi-Fi transport. */
RBSession *rb_create_ds_transfer(const char *corePath, const char *ndsPath,
                                const char *systemDirectory, const char *saveDirectory,
                                bool firmwareReceiver, bool interpreter, char *error, size_t errorCapacity);
RBSession *rb_create_ds_transfer_with_language(const char *corePath, const char *ndsPath,
                                              const char *systemDirectory, const char *saveDirectory,
                                              bool firmwareReceiver, bool interpreter, const char *language,
                                              char *error, size_t errorCapacity);
RBSession *rb_create_ds_transfer_with_diagnostic(const char *corePath, const char *ndsPath,
                                                const char *systemDirectory, const char *saveDirectory,
                                                bool firmwareReceiver, bool interpreter, const char *language,
                                                RBDSLaunchDiagnostic *diagnostic, char *error, size_t errorCapacity);
/* A cartridge endpoint is ready once the local socket exists. The peer may still be starting. */
bool rb_check_ds_infrared_endpoint(const char *path, RBDSLaunchDiagnostic *diagnostic);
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
/* A present symbol may offer an unsupported or malformed manifest. It never prevents legacy play. */
bool rb_core_manifest_present(const RBSession *session);
/* Borrowed until rb_destroy(), or null if absent or invalid. */
const StudioCoreManifest *rb_core_manifest(const RBSession *session);

typedef struct {
    bool localLink;
    bool downloadPlay;
    bool infrared;
} RBDSAccessorySupport;

/* Inspect a melonDS library without starting or reserving an emulation session. */
RBDSAccessorySupport rb_probe_ds_accessories(const char *corePath);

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

/* Probe for the declared standalone reader and cartridge classifier without starting a session. */
bool rb_probe_ereader_core(const char *corePath);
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
/* Query the latest callback sequence without requesting CPU pixels. */
uint64_t rb_frame_sequence(const RBSession *session);
/* Enable software frame leasing and acquire on the owning serial core context.
 * Acquisition can return null until a new software frame arrives or when all
 * frame slots are busy. The latest scratch frame can be acquired once a slot
 * is available. The borrowed rb_frame remains available in either case. */
void rb_enable_software_frame_leases(RBSession *session);
RBSoftwareFrameLease *rb_acquire_software_frame(RBSession *session);
/* A lease holds an immutable frame beyond the session's lifetime. The consumer
 * may read and release the lease on another thread after handing it off safely. */
RBFrame rb_software_frame(const RBSoftwareFrameLease *lease);
/* Enable the optional raw eye atlas on an already software-leased session. Older
 * Azahar cores continue to return canonical frames through the same lease API. */
bool rb_set_software_3ds_anaglyph_atlas(RBSession *session, bool enabled);
RB3DSAnaglyphLayout rb_software_frame_3ds_anaglyph(const RBSoftwareFrameLease *lease);
/* Copy the raw atlas into its canonical top-down tightly packed RGBA8 frame. */
bool rb_copy_software_3ds_anaglyph(RBFrame atlas, RB3DSAnaglyphLayout layout, uint8_t *rgba, size_t capacity);
void rb_release_software_frame(RBSoftwareFrameLease *lease);
/* Enable delivery after an opt-in Vulkan session creates a compatible Metal device. */
bool rb_set_vulkan_metal_delivery(RBSession *session, bool enabled);
RBMetalFrame rb_acquire_metal_frame(const RBSession *session);
/* Copy a lease from the active owning session into caller-owned, tightly packed
 * top-down RGBA8. Keep the lease retained through the call and provide at least
 * width * height * 4 bytes of capacity. */
bool rb_read_retained_metal_frame(RBSession *session, const void *lease, uint8_t *rgba, size_t capacity);
/* After encoding a frame, keep its lease until the Metal command buffer completes. */
void rb_release_metal_frame(void *lease);
/* OpenGL IOSurface delivery is optional and can drop a picture while the GPU is busy. */
bool rb_set_opengl_metal_delivery(RBSession *session, bool enabled);
bool rb_opengl_metal_delivery_enabled(const RBSession *session);
RBGLMetalFrame rb_acquire_opengl_metal_frame(RBSession *session);
/* Copy a ready lease to tightly packed top-down RGBA8, including after its session closes. */
bool rb_read_retained_opengl_metal_frame(const RBGLFrameLease *lease, uint8_t *rgba, size_t capacity);
void rb_release_opengl_metal_frame(RBGLFrameLease *lease);
/* Counts OpenGL framebuffer reads, excluding CPU copies from a retained IOSurface. */
uint64_t rb_opengl_readback_count(const RBSession *session);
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
