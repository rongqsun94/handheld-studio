#include "StudioCoreCapabilityNames.h"

#include <dlfcn.h>
#include <inttypes.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>

static const struct {
    uint64_t mask;
    const char *symbol;
} required_exports[] = {
    {STUDIO_CORE_CAP_GB_PRINTER, "retro_studio_set_gb_printer"},
    {STUDIO_CORE_CAP_GBA_LINK, "retro_load_game_special"},
    {STUDIO_CORE_CAP_GBA_LINK | STUDIO_CORE_CAP_GBA_RTC, "retro_mgba_load_gba_link_rtc"},
    {STUDIO_CORE_CAP_GBA_LINK | STUDIO_CORE_CAP_GBA_RTC, "retro_mgba_save_gba_link_rtc"},
    {STUDIO_CORE_CAP_GBA_EREADER, "retro_studio_ereader_pending"},
    {STUDIO_CORE_CAP_GBA_EREADER, "retro_studio_ereader_queue"},
    {STUDIO_CORE_CAP_GBA_EREADER | STUDIO_CORE_CAP_GBA_RTC | STUDIO_CORE_CAP_CHEAT_RESET, "retro_studio_ereader_cartridge"},
    {STUDIO_CORE_CAP_GBA_EREADER | STUDIO_CORE_CAP_CHEAT_RESET, "retro_cheat_reset"},
    {STUDIO_CORE_CAP_GBA_EREADER | STUDIO_CORE_CAP_CHEAT_RESET, "retro_cheat_set"},
    {STUDIO_CORE_CAP_DS_LOCAL_LINK, "retro_set_environment"},
    {STUDIO_CORE_CAP_DS_LOCAL_LINK, "retro_load_game"},
    {STUDIO_CORE_CAP_DS_LOCAL_LINK, "retro_get_system_info"},
    {STUDIO_CORE_CAP_DS_HOST_CLOCK, "retro_melonds_set_host_clock"},
    {STUDIO_CORE_CAP_DS_OPENGL_STATE, "retro_serialize_size"},
    {STUDIO_CORE_CAP_DS_OPENGL_STATE, "retro_serialize"},
    {STUDIO_CORE_CAP_DS_OPENGL_STATE, "retro_unserialize"},
    {STUDIO_CORE_CAP_3DS_STATES, "retro_serialize_size"},
    {STUDIO_CORE_CAP_3DS_STATES, "retro_serialize"},
    {STUDIO_CORE_CAP_3DS_STATES, "retro_unserialize"},
    {STUDIO_CORE_CAP_3DS_STEREO, "retro_studio_3ds_stereo_version"},
    {STUDIO_CORE_CAP_3DS_CAMERA, "retro_studio_set_3ds_camera_frame"},
    {STUDIO_CORE_CAP_3DS_CHEATS, "retro_cheat_reset"},
    {STUDIO_CORE_CAP_3DS_CHEATS, "retro_cheat_set"},
    {STUDIO_CORE_CAP_3DS_CHEATS, "handheld_azahar_valid_cheat"},
};

static void *own_export(void *library, const struct stat *file, const char *name) {
    void *symbol = dlsym(library, name);
    Dl_info owner;
    struct stat image;
    if (!symbol || !dladdr(symbol, &owner) || !owner.dli_fname || stat(owner.dli_fname, &image) != 0 ||
        file->st_dev != image.st_dev || file->st_ino != image.st_ino) {
        return NULL;
    }
    return symbol;
}

int main(int argc, char **argv) {
    if (argc < 3) {
        fputs("Expected a dylib, state format and capability names.\n", stderr);
        return 1;
    }
    uint64_t expected = 0;
    for (int index = 3; index < argc; ++index) {
        const uint64_t bit = studio_core_named_capability_mask(argv[index]);
        if (!bit || (expected & bit)) {
            fprintf(stderr, "Unknown or repeated native capability: %s\n", argv[index]);
            return 1;
        }
        expected |= bit;
    }

    /* Each invocation loads one trusted build product without initializing libretro. */
    void *library = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL | RTLD_FIRST);
    if (!library) {
        fprintf(stderr, "Could not load the core: %s\n", dlerror());
        return 1;
    }
    struct stat file;
    if (stat(argv[1], &file) != 0) {
        fputs("Could not identify the loaded core.\n", stderr);
        return 1;
    }
    void *export = own_export(library, &file, "studio_core_manifest");
    if (!export) {
        fputs("The core does not define its own studio_core_manifest export.\n", stderr);
        return 1;
    }
    const StudioCoreManifest *manifest = ((StudioCoreManifestProvider)export)();
    if (!manifest) {
        fputs("The core returned a null native manifest.\n", stderr);
        return 1;
    }
    if (manifest->schema_version != STUDIO_CORE_MANIFEST_SCHEMA_VERSION || manifest->struct_size < sizeof(*manifest)) {
        fprintf(stderr, "Unsupported native manifest schema %" PRIu32 " or size %" PRIu32 ".\n",
                manifest->schema_version, manifest->struct_size);
        return 1;
    }
    if (argv[2][0] == '\0') {
        if (manifest->state_format) {
            fputs("A capability-only native manifest must declare a null state format.\n", stderr);
            return 1;
        }
    } else if (!manifest->state_format || strncmp(manifest->state_format, argv[2], strlen(argv[2]) + 1) != 0) {
        fprintf(stderr, "The native state format differs from %s.\n", argv[2]);
        return 1;
    }
    if (manifest->capabilities != expected) {
        fprintf(stderr, "Native capability mask 0x%" PRIx64 " differs from the expected 0x%" PRIx64 ".\n",
                manifest->capabilities, expected);
        return 1;
    }
    for (size_t index = 0; index < sizeof(required_exports) / sizeof(*required_exports); ++index) {
        const uint64_t mask = required_exports[index].mask;
        const char *symbol = required_exports[index].symbol;
        if ((expected & mask) == mask && !own_export(library, &file, symbol)) {
            fprintf(stderr, "The core declares a capability without its own %s export.\n", symbol);
            return 1;
        }
    }
    if (expected & STUDIO_CORE_CAP_3DS_STEREO) {
        unsigned (*stereo_version)(void) = dlsym(library, "retro_studio_3ds_stereo_version");
        if (stereo_version() != 1) {
            fputs("The core declares an unsupported 3DS stereo API version.\n", stderr);
            return 1;
        }
    }
    return 0;
}
