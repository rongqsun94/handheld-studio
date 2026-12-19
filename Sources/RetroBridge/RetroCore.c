#include "RetroCore.h"
#include "RetroBridge.h"
#include "StudioCoreAccessoryCapabilities.h"
#include "StudioDSCapabilities.h"
#include "StudioGBACapabilities.h"

#include <dlfcn.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>

static bool valid_state_format(const char *format) {
    if (!format) return true;
    const size_t size = strnlen(format, 64);
    if (!size || size == 64) return false;
    for (size_t index = 0; index < size; index++) {
        const unsigned char byte = (unsigned char)format[index];
        if (!((byte >= 'a' && byte <= 'z') || (byte >= '0' && byte <= '9') ||
              byte == '-' || byte == '.' || byte == '/')) return false;
    }
    return true;
}

static bool symbol_defined_in_file(const void *symbol, const char *path) {
    Dl_info image;
    struct stat selected, provider;
    return dladdr(symbol, &image) && image.dli_fname && stat(path, &selected) == 0 &&
        stat(image.dli_fname, &provider) == 0 && selected.st_dev == provider.st_dev && selected.st_ino == provider.st_ino;
}

static void load_core_manifest(struct RBCore *core, const char *path) {
    StudioCoreManifestProvider provider = dlsym(core->library, "studio_core_manifest");
    core->hasManifest = provider != NULL;
    if (!provider || !symbol_defined_in_file(provider, path)) return;
    const StudioCoreManifest *manifest = provider();
    if (manifest && manifest->schema_version == STUDIO_CORE_MANIFEST_SCHEMA_VERSION &&
        manifest->struct_size >= sizeof(*manifest) && valid_state_format(manifest->state_format)) {
        core->manifest = manifest;
    }
}

static bool load_symbols(struct RBCore *core, const char *path, char *error, size_t errorCapacity) {
#define LOAD_SYMBOL(field) \
    do { \
        core->field = (__typeof__(core->field))dlsym(core->library, "retro_" #field); \
        if (!core->field) { \
            snprintf(error, errorCapacity, "The core is missing retro_%s.", #field); \
            return false; \
        } \
    } while (0)

    LOAD_SYMBOL(api_version);
    LOAD_SYMBOL(set_environment);
    LOAD_SYMBOL(set_video_refresh);
    LOAD_SYMBOL(set_audio_sample);
    LOAD_SYMBOL(set_audio_sample_batch);
    LOAD_SYMBOL(set_input_poll);
    LOAD_SYMBOL(set_input_state);
    LOAD_SYMBOL(set_controller_port_device);
    LOAD_SYMBOL(init);
    LOAD_SYMBOL(deinit);
    LOAD_SYMBOL(get_system_info);
    LOAD_SYMBOL(get_system_av_info);
    LOAD_SYMBOL(load_game);
    LOAD_SYMBOL(unload_game);
    LOAD_SYMBOL(run);
    LOAD_SYMBOL(reset);
    LOAD_SYMBOL(serialize_size);
    LOAD_SYMBOL(serialize);
    LOAD_SYMBOL(unserialize);
    LOAD_SYMBOL(get_memory_size);
    LOAD_SYMBOL(get_memory_data);
#undef LOAD_SYMBOL
    core->load_game_special = dlsym(core->library, "retro_load_game_special");
    core->cheat_reset = dlsym(core->library, "retro_cheat_reset");
    core->cheat_set = dlsym(core->library, "retro_cheat_set");
    core->azahar_valid_cheat = dlsym(core->library, "handheld_azahar_valid_cheat");
    core->studio_set_gb_printer = dlsym(core->library, "retro_studio_set_gb_printer");
    core->studio_ereader_cartridge = dlsym(core->library, "retro_studio_ereader_cartridge");
    core->studio_ereader_pending = dlsym(core->library, "retro_studio_ereader_pending");
    core->studio_ereader_queue = dlsym(core->library, "retro_studio_ereader_queue");
    core->mgba_load_gba_rtc = dlsym(core->library, "retro_mgba_load_gba_rtc");
    core->mgba_save_gba_rtc = dlsym(core->library, "retro_mgba_save_gba_rtc");
    core->mgba_load_gba_link_rtc = dlsym(core->library, "retro_mgba_load_gba_link_rtc");
    core->mgba_save_gba_link_rtc = dlsym(core->library, "retro_mgba_save_gba_link_rtc");
    core->melonds_set_host_clock = dlsym(core->library, "retro_melonds_set_host_clock");
    core->studio_set_3ds_camera_frame = dlsym(core->library, "retro_studio_set_3ds_camera_frame");

    if (core->api_version() != RETRO_API_VERSION) {
        snprintf(error, errorCapacity, "The core uses an unsupported libretro API version.");
        return false;
    }
    load_core_manifest(core, path);
#define REQUIRE_OWN_EXPORT(field) \
        if (core->field && !symbol_defined_in_file(core->field, path)) core->field = NULL;
    if (core->hasManifest) {
        REQUIRE_OWN_EXPORT(studio_set_gb_printer)
        REQUIRE_OWN_EXPORT(studio_ereader_cartridge)
        REQUIRE_OWN_EXPORT(melonds_set_host_clock)
        REQUIRE_OWN_EXPORT(studio_set_3ds_camera_frame)
        REQUIRE_OWN_EXPORT(azahar_valid_cheat)
    }
    if (rb_core_supports_capability(core, STUDIO_CORE_CAP_CHEAT_RESET, false) ||
        rb_core_supports_capability(core, STUDIO_CORE_CAP_3DS_CHEATS, false)) {
        REQUIRE_OWN_EXPORT(cheat_reset)
        REQUIRE_OWN_EXPORT(cheat_set)
    }
    if (rb_core_supports_capability(core, STUDIO_CORE_CAP_GBA_LINK, false)) {
        REQUIRE_OWN_EXPORT(load_game_special)
        REQUIRE_OWN_EXPORT(mgba_load_gba_link_rtc)
        REQUIRE_OWN_EXPORT(mgba_save_gba_link_rtc)
    }
#undef REQUIRE_OWN_EXPORT
    if (rb_core_supports_capability(core, STUDIO_CORE_CAP_GBA_EREADER, false)) {
        core->ownsEReaderExports = core->studio_ereader_pending && core->studio_ereader_queue &&
            symbol_defined_in_file(core->studio_ereader_pending, path) && symbol_defined_in_file(core->studio_ereader_queue, path);
    }
    const uint64_t dsAccessories = STUDIO_CORE_CAP_DS_LOCAL_LINK | STUDIO_CORE_CAP_DS_INFRARED | STUDIO_CORE_CAP_DS_NATIVE_MENU;
    if (core->manifest && (core->manifest->capabilities & dsAccessories)) {
        core->ownsDSConfiguration = symbol_defined_in_file(core->get_system_info, path) &&
            symbol_defined_in_file(core->set_environment, path) &&
            symbol_defined_in_file(core->load_game, path);
    }
    if (rb_core_supports_capability(core, STUDIO_CORE_CAP_3DS_STEREO, true)) {
        unsigned (*stereo_version)(void) = dlsym(core->library, "retro_studio_3ds_stereo_version");
        core->stereoSupported = stereo_version && (!core->hasManifest || symbol_defined_in_file(stereo_version, path)) &&
            stereo_version() == 1;
    }
    if (rb_core_supports_capability(core, STUDIO_CORE_CAP_3DS_STATES, false)) {
        core->ownsAzaharSnapshotExports = symbol_defined_in_file(core->serialize_size, path) &&
            symbol_defined_in_file(core->serialize, path) && symbol_defined_in_file(core->unserialize, path);
    }
    return true;
}

bool rb_core_open(struct RBCore *core, const char *path, char *error, size_t errorCapacity) {
    core->library = dlopen(path, RTLD_NOW | RTLD_LOCAL | RTLD_FIRST);
    if (!core->library) {
        const char *libraryError = dlerror();
        snprintf(error, errorCapacity, "Could not load the core: %s", libraryError ? libraryError : "Unknown error.");
        return false;
    }
    return load_symbols(core, path, error, errorCapacity);
}

void rb_core_close(struct RBCore *core) {
    if (core->library) dlclose(core->library);
}

void rb_core_register_frontend(struct RBCore *core, const struct RBCoreFrontend *frontend) {
    core->set_environment(frontend->environment);
    core->set_video_refresh(frontend->video);
    core->set_audio_sample(frontend->audioSample);
    core->set_audio_sample_batch(frontend->audioBatch);
    core->set_input_poll(frontend->inputPoll);
    core->set_input_state(frontend->inputState);
}

void rb_core_initialize(struct RBCore *core) {
    core->init();
    core->initialized = true;
}

void rb_core_load_content(struct RBCore *core, const struct retro_game_info *content, size_t count, unsigned subsystem) {
    core->loaded = count > 1 ? core->load_game_special(subsystem, content, count) : core->load_game(content);
}

void rb_core_configure_av(const struct RBCore *core, bool secondController, struct retro_system_av_info *info) {
    core->set_controller_port_device(0, RETRO_DEVICE_JOYPAD);
    if (secondController) core->set_controller_port_device(1, RETRO_DEVICE_JOYPAD);
    core->get_system_av_info(info);
}

void rb_core_deactivate(const struct RBCore *core) {
    if (core->loaded) core->unload_game();
    if (core->initialized) core->deinit();
}

bool rb_core_version_has_feature(const char *version, const char *marker) {
    const char *feature = version ? strstr(version, marker) : NULL;
    if (!feature) return false;
    const char end = feature[strlen(marker)];
    return end == '\0' || end == '+';
}

bool rb_core_supports_capability(const struct RBCore *core, uint64_t capability, bool historicalSupport) {
    if (!core->hasManifest) return historicalSupport;
    return core->manifest && (core->manifest->capabilities & capability) == capability;
}

bool rb_core_supports_game_boy_printer(const struct RBCore *core) {
    return core->studio_set_gb_printer && rb_core_supports_capability(core, STUDIO_CORE_CAP_GB_PRINTER, true);
}

bool rb_core_supports_gba_link(const struct RBCore *core, const char *version) {
    return core->load_game_special && rb_core_supports_capability(core, STUDIO_CORE_CAP_GBA_LINK,
        rb_core_version_has_feature(version, "+per-game1"));
}

bool rb_core_supports_gba_wireless(const struct RBCore *core, const char *version) {
    return rb_core_supports_gba_link(core, version) && rb_core_supports_capability(core, STUDIO_CORE_CAP_GBA_WIRELESS,
        rb_core_version_has_feature(version, "+rfu1"));
}

bool rb_core_allows_gba_link_rtc(const struct RBCore *core) {
    return !core->hasManifest || (rb_core_supports_capability(core, STUDIO_CORE_CAP_GBA_LINK | STUDIO_CORE_CAP_GBA_RTC, false) &&
        core->mgba_load_gba_link_rtc && core->mgba_save_gba_link_rtc);
}

bool rb_core_allows_gba_ereader(const struct RBCore *core) {
    return !core->hasManifest ||
        (rb_core_supports_capability(core, STUDIO_CORE_CAP_GBA_EREADER, false) && core->ownsEReaderExports);
}

bool rb_core_can_identify_ereader_cartridge(const struct RBCore *core) {
    return core->hasManifest && core->studio_ereader_cartridge && rb_core_allows_gba_ereader(core);
}

bool rb_core_ereader_blocks_snapshots(const struct RBCore *core) {
    if (!core->studio_ereader_queue && !rb_core_supports_capability(core, STUDIO_CORE_CAP_GBA_EREADER, false)) return false;
    return !rb_core_can_identify_ereader_cartridge(core) || core->studio_ereader_cartridge();
}

bool rb_core_supports_ds_local_link(const struct RBCore *core, const char *version) {
    return rb_core_supports_capability(core, STUDIO_CORE_CAP_DS_LOCAL_LINK,
        rb_core_version_has_feature(version, "+ds-link1")) && (!core->hasManifest || core->ownsDSConfiguration);
}

bool rb_core_supports_ds_native_menu(const struct RBCore *core, const char *version) {
    return rb_core_supports_capability(core, STUDIO_CORE_CAP_DS_LOCAL_LINK | STUDIO_CORE_CAP_DS_NATIVE_MENU,
        rb_core_version_has_feature(version, "+ds-link1+ds-menu1")) && (!core->hasManifest || core->ownsDSConfiguration);
}

bool rb_core_supports_ds_infrared(const struct RBCore *core, const char *version) {
    return rb_core_supports_capability(core, STUDIO_CORE_CAP_DS_INFRARED,
        rb_core_version_has_feature(version, "+ds-link1")) &&
        (!core->hasManifest || core->ownsDSConfiguration);
}

bool rb_core_supports_ds_host_clock(const struct RBCore *core) {
    return core->melonds_set_host_clock && rb_core_supports_capability(core, STUDIO_CORE_CAP_DS_HOST_CLOCK, true);
}

bool rb_core_supports_3ds_snapshots(const struct RBCore *core, const char *version) {
    return rb_core_supports_capability(core, STUDIO_CORE_CAP_3DS_STATES,
        rb_core_version_has_feature(version, "+state-workers1")) &&
        (!core->hasManifest || core->ownsAzaharSnapshotExports);
}

RBDSAccessorySupport rb_probe_ds_accessories(const char *corePath) {
    RBDSAccessorySupport support = {0};
    if (!corePath) return support;

    struct RBCore core = {0};
    char diagnostic[160];
    if (rb_core_open(&core, corePath, diagnostic, sizeof(diagnostic))) {
        struct retro_system_info info = {0};
        core.get_system_info(&info);
        if (info.library_name && strcmp(info.library_name, "melonDS DS") == 0) {
            support.localLink = rb_core_supports_ds_local_link(&core, info.library_version);
            support.downloadPlay = rb_core_supports_ds_native_menu(&core, info.library_version);
            support.infrared = rb_core_supports_ds_infrared(&core, info.library_version);
        }
    }
    rb_core_close(&core);
    return support;
}

bool rb_probe_ereader_core(const char *corePath) {
    if (!corePath) return false;
    struct RBCore core = {0};
    char diagnostic[256];
    const bool supported = rb_core_open(&core, corePath, diagnostic, sizeof(diagnostic)) &&
        rb_core_can_identify_ereader_cartridge(&core);
    rb_core_close(&core);
    return supported;
}
