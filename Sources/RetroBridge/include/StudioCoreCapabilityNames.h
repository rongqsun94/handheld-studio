#ifndef HANDHELD_STUDIO_CORE_CAPABILITY_NAMES_H
#define HANDHELD_STUDIO_CORE_CAPABILITY_NAMES_H

#include "StudioCoreManifest.h"
#include "StudioCoreAccessoryCapabilities.h"
#include "StudioDSCapabilities.h"
#include "StudioGBACapabilities.h"
#include <string.h>

/* Host-side names used by build receipts. The masks come from the core ABI. */
static inline uint64_t studio_core_named_capability_mask(const char *name) {
    static const struct {
        const char *name;
        uint64_t mask;
    } capabilities[] = {
        {"cheat_reset", STUDIO_CORE_CAP_CHEAT_RESET},
        {"gb_rtc", STUDIO_CORE_CAP_GB_RTC},
        {"gba_rtc", STUDIO_CORE_CAP_GBA_RTC},
        {"ds_host_clock", STUDIO_CORE_CAP_DS_HOST_CLOCK},
        {"ds_slot2_flash", STUDIO_CORE_CAP_DS_SLOT2_FLASH},
        {"3ds_vulkan", STUDIO_CORE_CAP_VULKAN},
        {"ds_secure_area", STUDIO_CORE_CAP_DS_SECURE_AREA},
        {"ds_slot2_sram", STUDIO_CORE_CAP_DS_SLOT2_SRAM},
        {"ds_opengl", STUDIO_CORE_CAP_DS_OPENGL},
        {"ds_opengl_state_restore", STUDIO_CORE_CAP_DS_OPENGL_STATE},
        {"ds_jit", STUDIO_CORE_CAP_DS_JIT},
        {"3ds_states", STUDIO_CORE_CAP_3DS_STATES},
        {"3ds_stereo", STUDIO_CORE_CAP_3DS_STEREO},
        {"3ds_camera", STUDIO_CORE_CAP_3DS_CAMERA},
        {"3ds_motion", STUDIO_CORE_CAP_3DS_MOTION},
        {"3ds_cheats", STUDIO_CORE_CAP_3DS_CHEATS},
        {"3ds_host_clock", STUDIO_CORE_CAP_3DS_HOST_CLOCK},
        {"3ds_state_rebind", STUDIO_CORE_CAP_3DS_STATE_REBIND},
        {"3ds_textures", STUDIO_CORE_CAP_3DS_TEXTURES},
        {"gb_link", STUDIO_CORE_CAP_GB_LINK},
        {"gb_infrared", STUDIO_CORE_CAP_GB_INFRARED},
        {"gb_printer", STUDIO_CORE_CAP_GB_PRINTER},
        {"gba_link", STUDIO_CORE_CAP_GBA_LINK},
        {"gba_wireless", STUDIO_CORE_CAP_GBA_WIRELESS},
        {"ereader", STUDIO_CORE_CAP_GBA_EREADER},
        {"ds_local_link", STUDIO_CORE_CAP_DS_LOCAL_LINK},
        {"ds_infrared", STUDIO_CORE_CAP_DS_INFRARED},
        {"ds_native_menu", STUDIO_CORE_CAP_DS_NATIVE_MENU},
    };
    for (size_t index = 0; index < sizeof(capabilities) / sizeof(*capabilities); ++index) {
        if (strcmp(name, capabilities[index].name) == 0) return capabilities[index].mask;
    }
    return 0;
}

#endif
