#include "RetroLaunch.h"
#include "RetroSession.h"

#include <errno.h>
#include <math.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

/* libretro callbacks carry no context. Every core call is synchronous on the caller's queue. */
static _Thread_local RBSession *callingSession;
static atomic_bool sessionAllocated;

RBSession *rb_session_calling(void) {
    return callingSession;
}

struct RBEnvironment *rb_current_environment(void) {
    return callingSession ? &callingSession->environment : NULL;
}

bool rb_session_persistence(RBSession *session, struct RBPersistence *storage) {
    if (!session || !session->core.loaded) return false;
    *storage = (struct RBPersistence){&session->core, &session->environment, &session->snapshots};
    return true;
}

void rb_session_set_calling(RBSession *session) {
    callingSession = session;
}

void rb_session_set_error(RBSession *session, const char *format, ...) {
    va_list arguments;
    va_start(arguments, format);
    vsnprintf(session->error, sizeof(session->error), format, arguments);
    va_end(arguments);
}

void rb_session_set_ds_error(RBSession *session, RBDSLaunchReason reason, const char *message) {
    session->dsLaunchDiagnostic.reason = reason;
    rb_session_set_error(session, "%s", message);
}

static RBDSLaunchReason ds_secure_area_rejection(const char *detail) {
    /* Existing melonDS builds only report these cartridge boot failures through libretro text. */
    if (strstr(detail, "The Nintendo DS cartridge secure area could not be decoded.")) {
        return RB_DS_LAUNCH_SECURE_AREA_UNREADABLE;
    }
    if (strstr(detail, "encrypted and needs native NDS BIOS files")) {
        return RB_DS_LAUNCH_SECURE_AREA_NEEDS_BIOS;
    }
    return RB_DS_LAUNCH_NONE;
}

uint64_t rb_session_prepare_snapshot_restore(RBSession *session) {
    rb_video_invalidate_software(&session->video);
    return session->video.frame.sequence;
}

void rb_session_finish_snapshot_restore(RBSession *session, uint64_t sequence, bool restored) {
    rb_audio_buffer_clear(&session->audio);
#ifdef HANDHELD_NATIVE_OPENGL
    if (restored) session->video.openGLPresentationFloor = sequence;
#else
    (void)sequence;
    (void)restored;
#endif
}

static bool prepare_content(RBSession *session, enum RBContentSlot slot, bool needFullpath) {
    int systemError;
    switch (rb_content_prepare(&session->content, slot, needFullpath, &systemError)) {
        case RB_CONTENT_READY:
            return true;
        case RB_CONTENT_OPEN_FAILED:
            rb_session_set_error(session, "Could not open the game file: %s", strerror(systemError));
            break;
        case RB_CONTENT_INVALID_FILE:
            rb_session_set_error(session, "The game file must be a nonempty regular file.");
            break;
        case RB_CONTENT_MAP_FAILED:
            rb_session_set_error(session, "Could not read the game file: %s", strerror(systemError));
            break;
    }
    session->dsLaunchDiagnostic.reason = RB_DS_LAUNCH_CONTENT_READ_FAILED;
    session->dsLaunchDiagnostic.systemError = systemError;
    return false;
}

RBSession *rb_session_create(const struct RBLaunch *launch, char *error, size_t errorCapacity) {
    RBDSLaunchDiagnostic *diagnostic = launch->dsDiagnostic;
    const unsigned dsResolution = launch->dsResolution;
    const enum RBDSBoot dsBoot = launch->dsBoot;
    const enum RBLink link = launch->link;
    const struct RB3DSVulkan *vulkan = launch->vulkan;
    if (diagnostic) *diagnostic = (RBDSLaunchDiagnostic){.resolution = dsResolution};
    rb_copy_error(error, errorCapacity, "");
    if (!launch->corePath || !launch->romPath || !launch->systemDirectory || !launch->saveDirectory) {
        return rb_fail_ds_launch(diagnostic, RB_DS_LAUNCH_MISSING_PATHS, 0, dsResolution, error, errorCapacity,
                              "The core, game, system, and save paths are required.");
    }
    if (atomic_exchange(&sessionAllocated, true)) {
        return rb_fail_ds_launch(diagnostic, RB_DS_LAUNCH_SESSION_BUSY, 0, dsResolution, error, errorCapacity,
                              "Another emulation session is already active.");
    }
    RBSession *session = calloc(1, sizeof(*session));
    if (!session) {
        atomic_store(&sessionAllocated, false);
        return rb_fail_ds_launch(diagnostic, RB_DS_LAUNCH_OUT_OF_MEMORY, ENOMEM, dsResolution, error, errorCapacity,
                              "Could not allocate an emulation session.");
    }
    struct RBEnvironment *environment = &session->environment;
    environment->core = &session->core;
    environment->input = &session->input;
    environment->microphone = &session->microphone;
    environment->dsWiFi = &session->dsWiFi;
    session->dsLaunchDiagnostic.resolution = dsResolution;
    session->dsWiFi.socket = -1;
    session->dsWiFi.directory = -1;
    environment->corePath = strdup(launch->corePath);
    const bool contentPathsReady = rb_content_copy_paths(&session->content, launch->romPath, launch->secondaryROMPath, launch->gbaSavePath);
    environment->hasSecondaryROM = launch->secondaryROMPath != NULL;
    environment->hasGBASave = launch->gbaSavePath != NULL;
    environment->link = link;
    // The original HD and writable Slot-2 builds used the interpreter.
    environment->dsInterpreter = launch->dsInterpreter || dsResolution > 1 || launch->gbaSavePath != NULL;
    environment->dsBoot = dsBoot;
    environment->dsResolution = dsResolution;
    environment->threeDSResolution = vulkan ? vulkan->resolution : 0;
    environment->threeDSReplaceTextures = vulkan && vulkan->replaceTextures;
    environment->threeDSDumpTextures = vulkan && vulkan->dumpTextures;
    environment->systemDirectory = strdup(launch->systemDirectory);
    environment->saveDirectory = strdup(launch->saveDirectory);
    if (!environment->corePath || !contentPathsReady || !environment->systemDirectory || !environment->saveDirectory) {
        session->dsLaunchDiagnostic.systemError = ENOMEM;
        rb_session_set_ds_error(session, RB_DS_LAUNCH_OUT_OF_MEMORY, "Could not allocate the game paths.");
        goto failed;
    }
    if (!rb_core_open(&session->core, environment->corePath, session->error, sizeof(session->error))) {
        session->dsLaunchDiagnostic.reason = RB_DS_LAUNCH_CORE_OPEN_FAILED;
        goto failed;
    }

    callingSession = session;
    struct retro_system_info info = {0};
    session->core.get_system_info(&info);
    session->libraryVersion = info.library_version;
    environment->melonDS = info.library_name && strcmp(info.library_name, "melonDS DS") == 0;
    const bool dsInfraredRequested = environment->melonDS &&
        (getenv("HANDHELD_DS_IR_LOCAL") || getenv("HANDHELD_DS_IR_PEER"));
    const bool dsAccessory = environment->melonDS && (dsBoot != RB_DS_BOOT_DEFAULT || dsInfraredRequested ||
        getenv("HANDHELD_DS_WIFI_LOCAL") || getenv("HANDHELD_DS_WIFI_PEER"));
    if (dsAccessory) {
        environment->dsInterpreter = true;
        if (dsResolution > 1) {
            rb_session_set_ds_error(session, RB_DS_LAUNCH_RESOLUTION_REQUIRES_NATIVE, "DS 本地联机和配件需要使用原始分辨率。");
            goto failed;
        }
    }
    const bool azahar = info.library_name && strcmp(info.library_name, "Azahar") == 0;
    rb_input_initialize_motion(&session->input, azahar &&
        rb_core_supports_capability(&session->core, STUDIO_CORE_CAP_3DS_MOTION,
                                    rb_core_version_has_feature(info.library_version, "+motion1")));
    const char *gameBoyModel = launch->gameBoyModel;
    if (gameBoyModel) {
        if (!info.library_name || strcmp(info.library_name, "mGBA") != 0) {
            rb_session_set_error(session, "Game Boy 主机模式需要 mGBA 内核。");
            goto failed;
        }
        // Copy the requested options before the core registers its defaults. mGBA
        // retains the resulting model and border settings when resetting the cartridge.
        const char *border = launch->gameBoyBorder ? "ON" : "OFF";
        if (!rb_environment_seed_option(environment, "mgba_gb_model", gameBoyModel) ||
            !rb_environment_seed_option(environment, "mgba_sgb_borders", border)) {
            rb_session_set_error(session, "无法设置 Game Boy 主机模式。");
            goto failed;
        }
    }
#ifdef HANDHELD_NATIVE_VULKAN
    if (vulkan) {
        if (!azahar || !rb_core_supports_capability(&session->core, STUDIO_CORE_CAP_VULKAN,
                                                   rb_core_version_has_feature(info.library_version, "+vk1"))) {
            rb_session_set_error(session, "当前 Azahar 内核不支持内置 Vulkan 渲染。");
            goto failed;
        }
        if ((vulkan->replaceTextures || vulkan->dumpTextures) &&
            !rb_core_supports_capability(&session->core, STUDIO_CORE_CAP_3DS_TEXTURES, true)) {
            rb_session_set_error(session, "当前 Azahar 内核不支持 3DS 贴图替换或导出。");
            goto failed;
        }
        if (!rb_hardware_prepare_vulkan(&session->hardware, vulkan->libraryPath, vulkan->preferMetal,
                                        session->error, sizeof(session->error))) goto failed;
    }
#endif
    if (dsResolution > 1 && (!environment->melonDS ||
        !rb_core_supports_capability(&session->core, STUDIO_CORE_CAP_DS_OPENGL | STUDIO_CORE_CAP_DS_OPENGL_STATE,
                                     info.library_version && strstr(info.library_version, "+opengl1+restore1")))) {
        rb_session_set_ds_error(session, RB_DS_LAUNCH_OPENGL_CORE_UNAVAILABLE, "当前 melonDS DS 内核不支持 OpenGL 高清渲染。");
        goto failed;
    }
    if (dsBoot != RB_DS_BOOT_DEFAULT &&
        (!environment->melonDS || !rb_core_supports_ds_native_menu(&session->core, info.library_version))) {
        rb_session_set_ds_error(session, RB_DS_LAUNCH_DOWNLOAD_PLAY_UNAVAILABLE, "当前 melonDS DS 内核不支持从系统菜单开始下载游玩。");
        goto failed;
    }
    if (environment->melonDS) {
        if (dsInfraredRequested && !rb_core_supports_ds_infrared(&session->core, info.library_version)) {
            rb_session_set_ds_error(session, RB_DS_LAUNCH_INFRARED_CORE_UNAVAILABLE, "请使用支持 DS 卡带红外的内核。");
            goto failed;
        }
        if (!rb_session_prepare_ds_wifi(session, rb_core_supports_ds_local_link(&session->core, info.library_version))) {
            goto failed;
        }
        const char *language = launch->dsLanguage ? launch->dsLanguage : "default";
        // Avoid melonDS's default host-language override. A loaded firmware already
        // has its own language, and melonDS generates an English firmware as needed.
        if (!rb_environment_seed_option(environment, "melonds_firmware_language", language)) {
            rb_session_set_ds_error(session, RB_DS_LAUNCH_LANGUAGE_CONFIGURATION_FAILED, "无法设置 DS 系统语言。");
            goto failed;
        }
    }
    if (launch->dsDns) {
        if (!environment->melonDS || session->dsWiFi.socket >= 0) {
            rb_session_set_ds_error(session, RB_DS_LAUNCH_DNS_REQUIRES_SOLO, "自定义 DS DNS 需要使用 melonDS DS 单人模式。");
            goto failed;
        }
        // Keep the session's value when melonDS registers its preset defaults.
        if (!rb_environment_seed_option(environment, "melonds_firmware_wfc_dns", launch->dsDns)) {
            rb_session_set_ds_error(session, RB_DS_LAUNCH_DNS_CONFIGURATION_FAILED, "无法设置 DS DNS。");
            goto failed;
        }
    }
    const struct RBCoreFrontend frontend = {
        .environment = rb_environment_dispatch,
        .video = rb_video_refresh,
        .audioSample = rb_audio_sample,
        .audioBatch = rb_audio_batch,
        .inputPoll = rb_input_poll,
        .inputState = rb_input_state,
    };
    rb_core_register_frontend(&session->core, &frontend);
    /* Only the Azahar build with synchronized renderer teardown can restore states here. */
    session->snapshots.supported = link == RB_LINK_NONE && !launch->gbaSavePath && !dsAccessory && session->dsWiFi.socket < 0 &&
        (!azahar || rb_core_supports_3ds_snapshots(&session->core, info.library_version));
    session->snapshots.sizePreparesSnapshot = azahar;
    if (!prepare_content(session, RB_CONTENT_PRIMARY, info.need_fullpath)) {
        goto failed;
    }
    if (gameBoyModel) {
        const enum RBGameBoyHeader header = rb_content_game_boy_header(&session->content, RB_CONTENT_PRIMARY);
        if (header == RB_GB_HEADER_INCOMPLETE) {
            rb_session_set_error(session, "请选择包含完整卡带头的 Game Boy 游戏。");
            goto failed;
        }
        if (header == RB_GB_HEADER_COLOR_ONLY && strcmp(gameBoyModel, "Game Boy Color") != 0) {
            rb_session_set_error(session, "这张卡带需要 Game Boy Color 模式。");
            goto failed;
        }
    }
    rb_core_initialize(&session->core);

    if (launch->secondaryROMPath) {
        if (!session->core.load_game_special || !session->environment.hasContentSubsystem) {
            if (link == RB_LINK_NONE) {
                rb_session_set_ds_error(session, RB_DS_LAUNCH_SLOT2_UNAVAILABLE,
                             "This core does not provide the Nintendo DS GBA cartridge slot.");
            } else {
                rb_session_set_error(session, "This core does not provide the requested two-player link cable.");
            }
            goto failed;
        }
        if (is_game_boy_advance_pair(link) && (!session->environment.hasSecondSaveMemory ||
                !rb_core_supports_gba_link(&session->core, info.library_version))) {
            rb_session_set_error(session, "This build does not support two distinct GBA cartridges and independent battery saves.");
            goto failed;
        }
        if (link == RB_LINK_GBA_WIRELESS && !rb_core_supports_gba_wireless(&session->core, info.library_version)) {
            rb_session_set_error(session, "当前 mGBA 双人内核不支持 GBA 无线适配器。");
            goto failed;
        }
        if (is_game_boy_pair(link) && (!info.library_name || strcmp(info.library_name, "SameBoy") != 0 ||
                !rb_core_supports_capability(&session->core, STUDIO_CORE_CAP_GB_LINK, true))) {
            rb_session_set_error(session, "Game Boy two-player mode requires a SameBoy core with link support.");
            goto failed;
        }
        if (link == RB_LINK_GBC_INFRARED && !rb_core_supports_capability(&session->core, STUDIO_CORE_CAP_GB_INFRARED,
                rb_core_version_has_feature(info.library_version, "+link-ir1"))) {
            rb_session_set_error(session, "当前 SameBoy 内核不支持独立红外联机。");
            goto failed;
        }
        if (launch->gbaSavePath && !rb_core_supports_capability(&session->core,
                STUDIO_CORE_CAP_DS_SLOT2_SRAM | STUDIO_CORE_CAP_DS_SLOT2_FLASH,
                info.library_version && strstr(info.library_version, "+slot2-sram1"))) {
            rb_session_set_ds_error(session, RB_DS_LAUNCH_SLOT2_WRITABLE_UNAVAILABLE,
                         "This build does not safely preserve a writable Slot-2 save file.");
            goto failed;
        }
        if (!prepare_content(session, RB_CONTENT_SECONDARY, false) ||
            (launch->gbaSavePath && !prepare_content(session, RB_CONTENT_GBA_SAVE, false))) {
            goto failed;
        }
        if (is_game_boy_pair(link)) {
            const enum RBGameBoyHeader first = rb_content_game_boy_header(&session->content, RB_CONTENT_PRIMARY);
            const enum RBGameBoyHeader second = rb_content_game_boy_header(&session->content, RB_CONTENT_SECONDARY);
            if (first == RB_GB_HEADER_INCOMPLETE || second == RB_GB_HEADER_INCOMPLETE) {
                rb_session_set_error(session, "Each Game Boy cartridge must contain a complete ROM header.");
                goto failed;
            }
            if (link == RB_LINK_GBC_INFRARED &&
                (first == RB_GB_HEADER_MONOCHROME || second == RB_GB_HEADER_MONOCHROME)) {
                rb_session_set_error(session, "红外联机需要两份支持 Game Boy Color 模式的卡带文件。");
                goto failed;
            }
        }
        rb_core_load_content(&session->core, session->content.games, launch->gbaSavePath ? 3 : 2, environment->contentSubsystem);
    } else {
        rb_core_load_content(&session->core, session->content.games, 1, 0);
    }
    /* The melonDS message screen exposes no system RAM, even when it submits frames. */
    const bool coreReady = session->core.loaded && !session->environment.shutdown && !session->failed &&
        (!session->environment.melonDS || session->core.get_memory_size(RETRO_MEMORY_SYSTEM_RAM) > 0);
    if (!coreReady) {
        if (!session->error[0]) {
            if (session->environment.diagnostic[0]) {
                rb_session_set_error(session, "The core could not start the game. %s", session->environment.diagnostic);
            } else {
                rb_session_set_error(session, "The core could not start the game.");
            }
        }
        if (session->dsLaunchDiagnostic.reason == RB_DS_LAUNCH_NONE) {
            session->dsLaunchDiagnostic.reason = session->environment.melonDS && session->environment.dsBoot == RB_DS_BOOT_TRANSFER_RECEIVER
                ? RB_DS_LAUNCH_DOWNLOAD_PLAY_BOOT_FAILED : RB_DS_LAUNCH_CONTENT_REJECTED;
        }
        goto failed;
    }
    if (session->snapshots.supported && rb_core_ereader_blocks_snapshots(&session->core)) {
        session->snapshots.supported = false;
    }
    if (!rb_session_start_ds_wifi(session)) goto failed;
    rb_core_configure_av(&session->core, link != RB_LINK_NONE, &environment->av);
    if (gameBoyModel && session->environment.av.geometry.base_width == 240 && session->environment.av.geometry.base_height == 160) {
        rb_session_set_error(session, "Game Boy 主机模式适用于 GB 和 GBC 游戏。");
        goto failed;
    }
    if (!rb_session_start_graphics(session)) goto failed;
    session->cheatFormat = rb_session_cheat_format(session, info.library_name);
    rb_initialize_mgba_rtc(&session->core, info.library_name);
    callingSession = NULL;
    return session;

failed:
    if (diagnostic) {
        *diagnostic = session->dsLaunchDiagnostic;
        if (session->environment.melonDS) {
            const RBDSLaunchReason secureArea = ds_secure_area_rejection(session->error);
            if (secureArea != RB_DS_LAUNCH_NONE) diagnostic->reason = secureArea;
        }
    }
    rb_copy_error(error, errorCapacity, session->error);
    rb_destroy(session);
    return NULL;
}

void rb_destroy(RBSession *session) {
    if (!session) {
        return;
    }
    void *previous;
    const bool graphicsActive = rb_session_enter_graphics(session, &previous);
    callingSession = session;
    rb_ds_wifi_close(&session->dsWiFi);
    if (graphicsActive) rb_hardware_notify_destroy(&session->hardware);
    rb_core_deactivate(&session->core);
#ifdef HANDHELD_NATIVE_VULKAN
    rb_hardware_close_vulkan(&session->hardware);
#endif
    rb_core_close(&session->core);
    callingSession = NULL;
    if (graphicsActive) rb_session_leave_graphics(session, previous);
#ifdef HANDHELD_NATIVE_OPENGL
    rb_hardware_close_gl(&session->hardware);
#endif
    rb_content_release(&session->content);
    rb_environment_destroy_options(&session->environment);
    rb_video_destroy(&session->video);
    rb_audio_buffer_destroy(&session->audio);
    rb_mic_destroy(&session->microphone);
    rb_printer_destroy(&session->printer);
    free(session->environment.corePath);
    free(session->environment.systemDirectory);
    free(session->environment.saveDirectory);
    free(session);
    atomic_store(&sessionAllocated, false);
}

const char *rb_error(const RBSession *session) {
    return session ? session->error : "No active session.";
}

const char *rb_library_version(const RBSession *session) {
    return session && session->libraryVersion ? session->libraryVersion : "";
}

bool rb_core_manifest_present(const RBSession *session) {
    return session && session->core.hasManifest;
}

const StudioCoreManifest *rb_core_manifest(const RBSession *session) {
    return session ? session->core.manifest : NULL;
}

bool rb_check_ds_infrared_endpoint(const char *path, RBDSLaunchDiagnostic *diagnostic) {
    struct stat info;
    int systemError = 0;
    if (!path || !*path) {
        systemError = EINVAL;
    } else if (lstat(path, &info) < 0) {
        systemError = errno;
    } else if (!S_ISSOCK(info.st_mode)) {
        systemError = ENOTSOCK;
    }
    if (diagnostic) {
        *diagnostic = (RBDSLaunchDiagnostic){
            .reason = systemError ? RB_DS_LAUNCH_INFRARED_ENDPOINT_UNAVAILABLE : RB_DS_LAUNCH_NONE,
            .systemError = systemError,
        };
    }
    return systemError == 0;
}

bool rb_snapshots_supported(const RBSession *session) {
    return session && session->core.loaded && session->snapshots.supported;
}

bool rb_run(RBSession *session) {
    if (!session || !session->core.loaded || session->failed || session->environment.shutdown) {
        return false;
    }
    void *previous;
    if (!rb_session_enter_graphics(session, &previous)) return false;
    rb_audio_buffer_clear(&session->audio);
    session->snapshots.preparedSize = 0;
    callingSession = session;
    if (session->environment.frameTime.callback) {
        const retro_usec_t duration = (retro_usec_t)(1000000.0 / rb_fps(session));
        session->environment.frameTime.callback(duration);
    }
    session->core.run();
    callingSession = NULL;
    rb_session_leave_graphics(session, previous);
    rb_session_check_graphics(session);
    if (session->environment.shutdown && !session->error[0]) {
        rb_session_set_error(session, "%s", session->environment.diagnostic[0] ? session->environment.diagnostic : "The emulation core stopped the game.");
    }
    return !session->failed && !session->environment.shutdown;
}

void rb_reset(RBSession *session) {
    if (!session || !session->core.loaded) {
        return;
    }
    void *previous;
    if (!rb_session_enter_graphics(session, &previous)) return;
    rb_set_microphone_pressed(session, false);
    session->snapshots.preparedSize = 0;
    rb_video_invalidate_software(&session->video);
#ifdef HANDHELD_NATIVE_OPENGL
    session->video.openGLPresentationFloor = session->video.frame.sequence;
#endif
    callingSession = session;
    session->core.reset();
    callingSession = NULL;
    rb_session_leave_graphics(session, previous);
    rb_audio_buffer_clear(&session->audio);
}

double rb_fps(const RBSession *session) {
    const double fps = session ? session->environment.av.timing.fps : 0;
    return isfinite(fps) && fps >= 1.0 ? fps : 60.0;
}
