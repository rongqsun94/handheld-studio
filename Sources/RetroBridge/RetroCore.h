#ifndef RETRO_CORE_H
#define RETRO_CORE_H

#include "StudioCoreManifest.h"
#include "vendor/libretro.h"

typedef void (*RBPrinterCallback)(const uint32_t *, unsigned, unsigned, unsigned);

struct RBCoreFrontend {
    retro_environment_t environment;
    retro_video_refresh_t video;
    retro_audio_sample_t audioSample;
    retro_audio_sample_batch_t audioBatch;
    retro_input_poll_t inputPoll;
    retro_input_state_t inputState;
};

struct RBCore {
    void *library;
    bool initialized;
    bool loaded;
    bool hasManifest;
    const StudioCoreManifest *manifest;
    bool stereoSupported;
    bool ownsAzaharSnapshotExports;
    bool ownsDSConfiguration;
    bool ownsEReaderExports;
    __typeof__(&retro_api_version) api_version;
    __typeof__(&retro_set_environment) set_environment;
    __typeof__(&retro_set_video_refresh) set_video_refresh;
    __typeof__(&retro_set_audio_sample) set_audio_sample;
    __typeof__(&retro_set_audio_sample_batch) set_audio_sample_batch;
    __typeof__(&retro_set_input_poll) set_input_poll;
    __typeof__(&retro_set_input_state) set_input_state;
    __typeof__(&retro_set_controller_port_device) set_controller_port_device;
    __typeof__(&retro_init) init;
    __typeof__(&retro_deinit) deinit;
    __typeof__(&retro_get_system_info) get_system_info;
    __typeof__(&retro_get_system_av_info) get_system_av_info;
    __typeof__(&retro_load_game) load_game;
    __typeof__(&retro_load_game_special) load_game_special;
    __typeof__(&retro_unload_game) unload_game;
    __typeof__(&retro_run) run;
    __typeof__(&retro_reset) reset;
    __typeof__(&retro_serialize_size) serialize_size;
    __typeof__(&retro_serialize) serialize;
    __typeof__(&retro_unserialize) unserialize;
    __typeof__(&retro_cheat_reset) cheat_reset;
    __typeof__(&retro_cheat_set) cheat_set;
    bool (*azahar_valid_cheat)(const char *code);
    __typeof__(&retro_get_memory_size) get_memory_size;
    __typeof__(&retro_get_memory_data) get_memory_data;
    bool (*studio_set_gb_printer)(RBPrinterCallback callback);
    bool (*studio_ereader_cartridge)(void);
    int (*studio_ereader_pending)(unsigned player);
    bool (*studio_ereader_queue)(unsigned player, const uint8_t *bytes, size_t byteCount,
                                const size_t *stripSizes, size_t stripCount);
    bool (*mgba_load_gba_rtc)(const uint8_t *bytes, size_t size);
    bool (*mgba_save_gba_rtc)(void *bytes, size_t size);
    bool (*mgba_load_gba_link_rtc)(unsigned player, const uint8_t *bytes, size_t size);
    bool (*mgba_save_gba_link_rtc)(unsigned player, void *bytes, size_t size);
    bool (*melonds_set_host_clock)(bool enabled);
    bool (*studio_set_3ds_camera_frame)(const uint8_t *rgba, unsigned width, unsigned height, size_t stride);
};

/* The session owner closes the image even if symbol or version validation fails. */
bool rb_core_open(struct RBCore *core, const char *path, char *error, size_t errorCapacity);
void rb_core_close(struct RBCore *core);
/* The session supplies the active callback and graphics context for core calls. */
__attribute__((visibility("hidden"))) void rb_core_register_frontend(
    struct RBCore *core, const struct RBCoreFrontend *frontend);
__attribute__((visibility("hidden"))) void rb_core_initialize(struct RBCore *core);
__attribute__((visibility("hidden"))) void rb_core_load_content(
    struct RBCore *core, const struct retro_game_info *content, size_t count, unsigned subsystem);
__attribute__((visibility("hidden"))) void rb_core_configure_av(
    const struct RBCore *core, bool secondController, struct retro_system_av_info *info);
__attribute__((visibility("hidden"))) void rb_core_deactivate(const struct RBCore *core);
bool rb_core_version_has_feature(const char *version, const char *marker);
bool rb_core_supports_capability(const struct RBCore *core, uint64_t capability, bool historicalSupport);
bool rb_core_supports_game_boy_printer(const struct RBCore *core);
bool rb_core_supports_gba_link(const struct RBCore *core, const char *version);
bool rb_core_supports_gba_wireless(const struct RBCore *core, const char *version);
bool rb_core_allows_gba_link_rtc(const struct RBCore *core);
bool rb_core_allows_gba_ereader(const struct RBCore *core);
bool rb_core_can_identify_ereader_cartridge(const struct RBCore *core);
bool rb_core_ereader_blocks_snapshots(const struct RBCore *core);
bool rb_core_supports_ds_local_link(const struct RBCore *core, const char *version);
bool rb_core_supports_ds_native_menu(const struct RBCore *core, const char *version);
bool rb_core_supports_ds_infrared(const struct RBCore *core, const char *version);
bool rb_core_supports_ds_host_clock(const struct RBCore *core);
bool rb_core_supports_3ds_snapshots(const struct RBCore *core, const char *version);

#endif
