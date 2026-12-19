#ifndef RETRO_LAUNCH_H
#define RETRO_LAUNCH_H

#include "RetroEnvironment.h"

struct RB3DSVulkan {
    const char *libraryPath;
    unsigned resolution;
    bool replaceTextures;
    bool dumpTextures;
    bool preferMetal;
};

/* The launch arguments are borrowed for the duration of rb_session_create. */
struct RBLaunch {
    const char *corePath;
    const char *romPath;
    const char *secondaryROMPath;
    const char *gbaSavePath;
    enum RBLink link;
    const char *systemDirectory;
    const char *saveDirectory;
    bool dsInterpreter;
    enum RBDSBoot dsBoot;
    unsigned dsResolution;
    const struct RB3DSVulkan *vulkan;
    const char *gameBoyModel;
    bool gameBoyBorder;
    const char *dsDns;
    const char *dsLanguage;
    RBDSLaunchDiagnostic *dsDiagnostic;
};

__attribute__((visibility("hidden"))) RBSession *rb_session_create(
    const struct RBLaunch *launch, char *error, size_t errorCapacity);
__attribute__((visibility("hidden"))) void rb_copy_error(
    char *output, size_t capacity, const char *message);
__attribute__((visibility("hidden"))) RBSession *rb_fail_ds_launch(
    RBDSLaunchDiagnostic *diagnostic, RBDSLaunchReason reason, int systemError,
    unsigned resolution, char *error, size_t errorCapacity, const char *message);

#endif
