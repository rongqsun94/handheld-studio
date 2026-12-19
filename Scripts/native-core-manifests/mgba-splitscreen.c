#include "../../Sources/RetroBridge/include/StudioCoreManifest.h"
#include "../../Sources/RetroBridge/include/StudioGBACapabilities.h"

#include <stddef.h>

__attribute__((visibility("default")))
const StudioCoreManifest *studio_core_manifest(void) {
    static const StudioCoreManifest manifest = {
        .schema_version = STUDIO_CORE_MANIFEST_SCHEMA_VERSION,
        .struct_size = sizeof(StudioCoreManifest),
        .capabilities = STUDIO_CORE_CAP_GBA_LINK | STUDIO_CORE_CAP_GBA_WIRELESS |
                        STUDIO_CORE_CAP_GBA_RTC | STUDIO_CORE_CAP_GBA_EREADER,
        .state_format = NULL,
    };
    return &manifest;
}
