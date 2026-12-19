#include "../../Sources/RetroBridge/include/StudioCoreManifest.h"
#include "../../Sources/RetroBridge/include/StudioGBACapabilities.h"

__attribute__((visibility("default")))
const StudioCoreManifest *studio_core_manifest(void) {
    static const StudioCoreManifest manifest = {
        .schema_version = STUDIO_CORE_MANIFEST_SCHEMA_VERSION,
        .struct_size = sizeof(StudioCoreManifest),
        .capabilities = STUDIO_CORE_CAP_CHEAT_RESET | STUDIO_CORE_CAP_GB_RTC | STUDIO_CORE_CAP_GBA_RTC |
                        STUDIO_CORE_CAP_GBA_EREADER,
        .state_format = "mgba-0756cfb/v1",
    };
    return &manifest;
}
