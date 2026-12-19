#ifndef RETRO_SESSION_H
#define RETRO_SESSION_H

#include "RetroAudio.h"
#include "RetroCheats.h"
#include "RetroContent.h"
#include "RetroCore.h"
#include "RetroDSWiFi.h"
#include "RetroEnvironment.h"
#include "RetroHardware.h"
#include "RetroInput.h"
#include "RetroPeripherals.h"
#include "RetroPersistence.h"

/* Private to the bridge. The core and its callbacks run on the session's owning thread. */
struct RBSession {
    struct RBCore core;
    struct RBEnvironment environment;
    struct RBContent content;
    struct RBHardwareContext hardware;
    enum RBCheatFormat cheatFormat;
    const char *libraryVersion;
    struct retro_microphone microphone;
    struct RBDSWiFi dsWiFi;
    struct RBPrinterQueue printer;
    struct RBVideoOutput video;
    struct RBAudioBuffer audio;
    struct RBInput input;
    bool failed;
    struct RBStateCache snapshots;
    char error[512];
    RBDSLaunchDiagnostic dsLaunchDiagnostic;
};

__attribute__((visibility("hidden"))) RBSession *rb_session_calling(void);
__attribute__((visibility("hidden"), format(printf, 2, 3))) void rb_session_set_error(
    RBSession *session, const char *format, ...);
__attribute__((visibility("hidden"))) void rb_session_set_ds_error(RBSession *session,
    RBDSLaunchReason reason, const char *message);

#endif
