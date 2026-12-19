#include "../../Sources/RetroBridge/include/StudioCoreManifest.h"

#include <stddef.h>
#include <TargetConditionals.h>

#if !TARGET_OS_IOS || !defined(__aarch64__)
#error "The iPad core manifest requires an arm64 iOS device or simulator target."
#endif

/* Keep the ABI object and its state ID together so packaging can verify foreign
 * iOS Mach-O binaries without loading them into a macOS process. */
static const struct {
    StudioCoreManifest manifest;
    char state_format[sizeof(STUDIO_IPAD_STATE_FORMAT)];
} ipad_core __attribute__((section("__DATA_CONST,__studio_core"))) = {
    .manifest = {
        .schema_version = STUDIO_CORE_MANIFEST_SCHEMA_VERSION,
        .struct_size = sizeof(StudioCoreManifest),
        .capabilities = STUDIO_IPAD_CAPABILITIES,
        .state_format = ipad_core.state_format,
    },
    .state_format = STUDIO_IPAD_STATE_FORMAT,
};

_Static_assert(offsetof(StudioCoreManifest, state_format) == 16 &&
               offsetof(__typeof__(ipad_core), state_format) == 24,
               "Update the iPad package verifier for changes to the native manifest ABI.");

__attribute__((visibility("default")))
const StudioCoreManifest *studio_core_manifest(void) {
    return &ipad_core.manifest;
}
