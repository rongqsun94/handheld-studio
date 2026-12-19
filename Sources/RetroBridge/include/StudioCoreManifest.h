#ifndef HANDHELD_STUDIO_CORE_MANIFEST_H
#define HANDHELD_STUDIO_CORE_MANIFEST_H

#include <stdint.h>

#define STUDIO_CORE_MANIFEST_SCHEMA_VERSION 1u

/* Capability assignments are independent of the format's compatibility version. */
#define STUDIO_CORE_CAP_CHEAT_RESET     (UINT64_C(1) << 0)
#define STUDIO_CORE_CAP_GB_RTC          (UINT64_C(1) << 1)
#define STUDIO_CORE_CAP_GBA_RTC         (UINT64_C(1) << 2)
#define STUDIO_CORE_CAP_DS_HOST_CLOCK   (UINT64_C(1) << 3)
#define STUDIO_CORE_CAP_DS_SLOT2_FLASH  (UINT64_C(1) << 4)
#define STUDIO_CORE_CAP_VULKAN          (UINT64_C(1) << 5)
#define STUDIO_CORE_CAP_DS_SECURE_AREA  (UINT64_C(1) << 6)
#define STUDIO_CORE_CAP_DS_SLOT2_SRAM   (UINT64_C(1) << 7)
#define STUDIO_CORE_CAP_DS_OPENGL       (UINT64_C(1) << 8)
#define STUDIO_CORE_CAP_DS_OPENGL_STATE (UINT64_C(1) << 9)
#define STUDIO_CORE_CAP_DS_JIT          (UINT64_C(1) << 10)
#define STUDIO_CORE_CAP_3DS_STATES      (UINT64_C(1) << 11)
#define STUDIO_CORE_CAP_3DS_STEREO      (UINT64_C(1) << 12)
#define STUDIO_CORE_CAP_3DS_CAMERA      (UINT64_C(1) << 13)
#define STUDIO_CORE_CAP_3DS_MOTION      (UINT64_C(1) << 14)
#define STUDIO_CORE_CAP_3DS_CHEATS      (UINT64_C(1) << 15)
#define STUDIO_CORE_CAP_3DS_HOST_CLOCK  (UINT64_C(1) << 16)
#define STUDIO_CORE_CAP_3DS_STATE_REBIND (UINT64_C(1) << 17)
#define STUDIO_CORE_CAP_3DS_TEXTURES    (UINT64_C(1) << 18)

/* Optional studio_core_manifest export. Call without initializing libretro.
 * The result and state_format string must remain valid until the library unloads.
 * A null state_format declares no portable snapshot format. */
typedef struct StudioCoreManifest {
    uint32_t schema_version;
    uint32_t struct_size;
    uint64_t capabilities;
    const char *state_format;
} StudioCoreManifest;

typedef const StudioCoreManifest *(*StudioCoreManifestProvider)(void);

#endif
