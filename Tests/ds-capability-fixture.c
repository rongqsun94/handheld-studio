#include "StudioCoreManifest.h"
#include "libretro.h"

/* The linker re-exports the real core. These two functions vary its advertised features. */
void retro_get_system_info(struct retro_system_info *info) {
    *info = (struct retro_system_info) {
        .library_name = "melonDS DS",
        .library_version = TEST_LIBRARY_VERSION,
        .valid_extensions = "nds|ids|dsi",
    };
}

const StudioCoreManifest *studio_core_manifest(void) {
    static const StudioCoreManifest manifest = {
        .schema_version = TEST_MANIFEST_SCHEMA,
        .struct_size = sizeof(manifest),
        .capabilities = TEST_MANIFEST_CAPABILITIES,
    };
    return &manifest;
}
