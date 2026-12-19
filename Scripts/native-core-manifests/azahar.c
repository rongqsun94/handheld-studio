#include "../../Sources/RetroBridge/include/StudioCoreManifest.h"

#ifndef STUDIO_AZAHAR_VULKAN
#error "The Azahar manifest requires the renderer selection from CMake."
#endif

#if STUDIO_AZAHAR_VULKAN
#define STUDIO_AZAHAR_RENDERER_CAPABILITIES (STUDIO_CORE_CAP_VULKAN | STUDIO_CORE_CAP_3DS_TEXTURES)
#else
#define STUDIO_AZAHAR_RENDERER_CAPABILITIES 0
#endif

__attribute__((visibility("default")))
const StudioCoreManifest *studio_core_manifest(void) {
    static const StudioCoreManifest manifest = {
        .schema_version = STUDIO_CORE_MANIFEST_SCHEMA_VERSION,
        .struct_size = sizeof(StudioCoreManifest),
        .capabilities = STUDIO_CORE_CAP_3DS_STATES | STUDIO_CORE_CAP_3DS_STEREO |
                        STUDIO_CORE_CAP_3DS_CAMERA | STUDIO_CORE_CAP_3DS_MOTION |
                        STUDIO_CORE_CAP_3DS_CHEATS | STUDIO_CORE_CAP_3DS_HOST_CLOCK |
                        STUDIO_CORE_CAP_3DS_STATE_REBIND | STUDIO_AZAHAR_RENDERER_CAPABILITIES,
        .state_format = "azahar-2127.1.1/v1",
    };
    return &manifest;
}
