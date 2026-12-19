#include "../../Sources/RetroBridge/include/StudioCoreManifest.h"
#include "../../Sources/RetroBridge/include/StudioDSCapabilities.h"

#include <stddef.h>

__attribute__((visibility("default")))
const StudioCoreManifest *studio_core_manifest(void) {
    static const StudioCoreManifest manifest = {
        .schema_version = STUDIO_CORE_MANIFEST_SCHEMA_VERSION,
        .struct_size = sizeof(StudioCoreManifest),
        .capabilities = STUDIO_CORE_CAP_DS_HOST_CLOCK | STUDIO_CORE_CAP_DS_SECURE_AREA |
                        STUDIO_CORE_CAP_DS_LOCAL_LINK | STUDIO_CORE_CAP_DS_INFRARED | STUDIO_CORE_CAP_DS_NATIVE_MENU,
        .state_format = NULL,
    };
    return &manifest;
}
