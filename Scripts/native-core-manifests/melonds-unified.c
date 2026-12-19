#include "../../Sources/RetroBridge/include/StudioCoreManifest.h"
#include "../../Sources/RetroBridge/include/StudioDSCapabilities.h"

#if !defined(ENABLE_JIT)
#error "The unified melonDS core must support JIT."
#endif

__attribute__((visibility("default")))
const StudioCoreManifest *studio_core_manifest(void) {
    static const StudioCoreManifest manifest = {
        .schema_version = STUDIO_CORE_MANIFEST_SCHEMA_VERSION,
        .struct_size = sizeof(StudioCoreManifest),
        .capabilities = STUDIO_CORE_CAP_DS_HOST_CLOCK | STUDIO_CORE_CAP_DS_SECURE_AREA |
                        STUDIO_CORE_CAP_DS_SLOT2_FLASH | STUDIO_CORE_CAP_DS_SLOT2_SRAM |
                        STUDIO_CORE_CAP_DS_OPENGL | STUDIO_CORE_CAP_DS_OPENGL_STATE | STUDIO_CORE_CAP_DS_JIT |
                        STUDIO_CORE_CAP_DS_LOCAL_LINK | STUDIO_CORE_CAP_DS_INFRARED | STUDIO_CORE_CAP_DS_NATIVE_MENU,
        .state_format = "melonds-16f127d/v1",
    };
    return &manifest;
}
