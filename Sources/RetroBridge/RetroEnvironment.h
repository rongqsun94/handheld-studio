#ifndef RETRO_ENVIRONMENT_H
#define RETRO_ENVIRONMENT_H

#include "RetroBridge.h"
#include "vendor/libretro.h"

enum RBLink {
    RB_LINK_NONE,
    RB_LINK_GBA,
    RB_LINK_GBA_WIRELESS,
    RB_LINK_GB,
    RB_LINK_GBC_INFRARED,
};

enum RBDSBoot {
    RB_DS_BOOT_DEFAULT,
    RB_DS_BOOT_TRANSFER_HOST,
    RB_DS_BOOT_TRANSFER_RECEIVER,
};

static inline bool is_game_boy_pair(enum RBLink link) {
    return link == RB_LINK_GB || link == RB_LINK_GBC_INFRARED;
}

static inline bool is_game_boy_advance_pair(enum RBLink link) {
    return link == RB_LINK_GBA || link == RB_LINK_GBA_WIRELESS;
}

struct RBOption {
    char *key;
    char *value;
};

enum { RB_MAX_OPTIONS = 256 };

struct RBCore;
struct RBDSWiFi;
struct RBInput;

/* Core-facing state owned by the session. The core may borrow paths and option values. */
struct RBEnvironment {
    const struct RBCore *core;
    struct RBInput *input;
    struct retro_microphone *microphone;
    struct RBDSWiFi *dsWiFi;
    char *corePath;
    char *systemDirectory;
    char *saveDirectory;
    bool hasSecondaryROM;
    bool hasGBASave;
    unsigned contentSubsystem;
    unsigned secondSaveMemory;
    bool hasContentSubsystem;
    bool hasSecondSaveMemory;
    struct retro_system_av_info av;
    struct retro_frame_time_callback frameTime;
    enum retro_pixel_format pixelFormat;
    enum RBLink link;
    enum RBDSBoot dsBoot;
    unsigned dsResolution;
    unsigned threeDSResolution;
    RB3DSStereoMode threeDSStereoMode;
    char threeDSStereoDepth[4];
    bool threeDSReplaceTextures;
    bool threeDSDumpTextures;
    bool melonDS;
    bool dsInterpreter;
    bool shutdown;
    bool horizontal;
    bool fastForward;
    bool optionsChanged;
    struct RBOption options[RB_MAX_OPTIONS];
    size_t optionCount;
    char diagnostic[512];
};

bool RETRO_CALLCONV rb_environment_dispatch(unsigned command, void *data);
bool rb_environment_seed_option(struct RBEnvironment *environment, const char *key, const char *value);
void rb_environment_destroy_options(struct RBEnvironment *environment);

/* Adapters to the synchronous libretro caller and its renderer. */
struct RBEnvironment *rb_current_environment(void);
void RETRO_CALLCONV rb_environment_log(enum retro_log_level level, const char *format, ...);
bool rb_environment_request_hardware(struct retro_hw_render_callback *renderer);
#ifdef HANDHELD_NATIVE_VULKAN
struct RBVK;
struct RBVK *rb_environment_vulkan(void);
#endif

#endif
