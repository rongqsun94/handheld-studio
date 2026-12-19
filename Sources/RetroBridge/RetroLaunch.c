#include "RetroLaunch.h"

#include <arpa/inet.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

void rb_copy_error(char *output, size_t capacity, const char *message) {
    if (output && capacity > 0) {
        snprintf(output, capacity, "%s", message);
    }
}

RBSession *rb_fail_ds_launch(RBDSLaunchDiagnostic *diagnostic, RBDSLaunchReason reason, int systemError,
                             unsigned resolution, char *error, size_t errorCapacity, const char *message) {
    if (diagnostic) {
        *diagnostic = (RBDSLaunchDiagnostic){.reason = reason, .systemError = systemError, .resolution = resolution};
    }
    rb_copy_error(error, errorCapacity, message);
    return NULL;
}

RBSession *rb_create(const char *corePath, const char *romPath,
                     const char *systemDirectory, const char *saveDirectory,
                     char *error, size_t errorCapacity) {
    const struct RBLaunch launch = {
        .corePath = corePath,
        .romPath = romPath,
        .systemDirectory = systemDirectory,
        .saveDirectory = saveDirectory,
        .dsResolution = 1,
    };
    return rb_session_create(&launch, error, errorCapacity);
}

RBSession *rb_create_game_boy(const char *corePath, const char *romPath,
                              const char *systemDirectory, const char *saveDirectory,
                              const char *model, bool border, char *error, size_t errorCapacity) {
    if (!model || (strcmp(model, "Game Boy") != 0 && strcmp(model, "Game Boy Color") != 0 &&
                   strcmp(model, "Super Game Boy") != 0)) {
        rb_copy_error(error, errorCapacity, "请选择有效的 Game Boy 主机模式。");
        return NULL;
    }
    const struct RBLaunch launch = {
        .corePath = corePath,
        .romPath = romPath,
        .systemDirectory = systemDirectory,
        .saveDirectory = saveDirectory,
        .dsResolution = 1,
        .gameBoyModel = model,
        .gameBoyBorder = border && strcmp(model, "Super Game Boy") == 0,
    };
    return rb_session_create(&launch, error, errorCapacity);
}

RBSession *rb_create_3ds_high_resolution(const char *corePath, const char *romPath,
                                         const char *systemDirectory, const char *saveDirectory,
                                         const char *vulkanLibraryPath, unsigned resolution,
                                         char *error, size_t errorCapacity) {
    return rb_create_3ds_with_textures(corePath, romPath, systemDirectory, saveDirectory, vulkanLibraryPath,
                                      resolution, false, false, error, errorCapacity);
}

RBSession *rb_create_3ds_with_textures(const char *corePath, const char *romPath,
                                       const char *systemDirectory, const char *saveDirectory,
                                       const char *vulkanLibraryPath, unsigned resolution,
                                       bool replaceTextures, bool dumpTextures,
                                       char *error, size_t errorCapacity) {
    const char *metalOptIn = getenv("HANDHELD_METAL_DISPLAY");
    const bool preferMetal = metalOptIn && strcmp(metalOptIn, "1") == 0;
    return rb_create_3ds_with_presentation(corePath, romPath, systemDirectory, saveDirectory, vulkanLibraryPath,
                                          resolution, replaceTextures, dumpTextures, preferMetal, error, errorCapacity);
}

RBSession *rb_create_3ds_with_presentation(const char *corePath, const char *romPath,
                                          const char *systemDirectory, const char *saveDirectory,
                                          const char *vulkanLibraryPath, unsigned resolution,
                                          bool replaceTextures, bool dumpTextures, bool preferMetal,
                                          char *error, size_t errorCapacity) {
    if (!vulkanLibraryPath || !vulkanLibraryPath[0] || resolution < 1 || resolution > 3) {
        rb_copy_error(error, errorCapacity, "请为 3DS 选择有效的 Vulkan 分辨率和图形运行库。");
        return NULL;
    }
#ifdef HANDHELD_NATIVE_VULKAN
    const struct RB3DSVulkan config = {
        .libraryPath = vulkanLibraryPath,
        .resolution = resolution,
        .replaceTextures = replaceTextures,
        .dumpTextures = dumpTextures,
        .preferMetal = preferMetal,
    };
    const struct RBLaunch launch = {
        .corePath = corePath,
        .romPath = romPath,
        .systemDirectory = systemDirectory,
        .saveDirectory = saveDirectory,
        .dsResolution = 1,
        .vulkan = &config,
    };
    return rb_session_create(&launch, error, errorCapacity);
#else
    (void)corePath;
    (void)romPath;
    (void)systemDirectory;
    (void)saveDirectory;
    (void)replaceTextures;
    (void)dumpTextures;
    (void)preferMetal;
    rb_copy_error(error, errorCapacity, "此构建未包含 3DS 的 Vulkan 支持。");
    return NULL;
#endif
}

RBSession *rb_create_ds(const char *corePath, const char *ndsPath,
                        const char *gbaPath, const char *gbaSavePath,
                        const char *systemDirectory, const char *saveDirectory, bool interpreter,
                        char *error, size_t errorCapacity) {
    if (gbaSavePath && !gbaPath) {
        rb_copy_error(error, errorCapacity, "A Game Boy Advance ROM is required for the Nintendo DS cartridge slot.");
        return NULL;
    }
    const struct RBLaunch launch = {
        .corePath = corePath,
        .romPath = ndsPath,
        .secondaryROMPath = gbaPath,
        .gbaSavePath = gbaSavePath,
        .systemDirectory = systemDirectory,
        .saveDirectory = saveDirectory,
        .dsInterpreter = interpreter,
        .dsResolution = 1,
    };
    return rb_session_create(&launch, error, errorCapacity);
}

RBSession *rb_create_ds_high_resolution(const char *corePath, const char *ndsPath,
                                         const char *gbaPath, const char *gbaSavePath,
                                         const char *systemDirectory, const char *saveDirectory, bool interpreter,
                                         unsigned resolution, char *error, size_t errorCapacity) {
    if (resolution < 2 || resolution > 4 || (gbaSavePath && !gbaPath)) {
        rb_copy_error(error, errorCapacity, "请为 DS 高清渲染选择有效分辨率和卡带文件。");
        return NULL;
    }
#ifdef HANDHELD_NATIVE_OPENGL
    const struct RBLaunch launch = {
        .corePath = corePath,
        .romPath = ndsPath,
        .secondaryROMPath = gbaPath,
        .gbaSavePath = gbaSavePath,
        .systemDirectory = systemDirectory,
        .saveDirectory = saveDirectory,
        .dsInterpreter = interpreter,
        .dsResolution = resolution,
    };
    return rb_session_create(&launch, error, errorCapacity);
#else
    (void)corePath;
    (void)ndsPath;
    (void)systemDirectory;
    (void)saveDirectory;
    (void)interpreter;
    rb_copy_error(error, errorCapacity, "此构建未包含 DS 的 OpenGL 支持。");
    return NULL;
#endif
}

RBSession *rb_create_ds_with_dns(const char *corePath, const char *ndsPath,
                                 const char *gbaPath, const char *gbaSavePath,
                                 const char *systemDirectory, const char *saveDirectory, bool interpreter,
                                 unsigned resolution, const char *dns, char *error, size_t errorCapacity) {
    if (!dns) {
        rb_copy_error(error, errorCapacity, "请输入有效的 IPv4 DNS 地址。");
        return NULL;
    }
    return rb_create_ds_with_options(corePath, ndsPath, gbaPath, gbaSavePath, systemDirectory, saveDirectory,
                                     interpreter, resolution, dns, NULL, error, errorCapacity);
}

static bool valid_ds_language(const char *language) {
    if (!language) return true;
    const char *const supported[] = {"ja", "en", "fr", "de", "it", "es"};
    for (size_t index = 0; index < sizeof(supported) / sizeof(supported[0]); ++index) {
        if (strcmp(language, supported[index]) == 0) return true;
    }
    return false;
}

RBSession *rb_create_ds_with_options(const char *corePath, const char *ndsPath,
                                     const char *gbaPath, const char *gbaSavePath,
                                     const char *systemDirectory, const char *saveDirectory, bool interpreter,
                                     unsigned resolution, const char *dns, const char *language,
                                     char *error, size_t errorCapacity) {
    return rb_create_ds_with_diagnostic(corePath, ndsPath, gbaPath, gbaSavePath, systemDirectory, saveDirectory,
                                        interpreter, resolution, dns, language, NULL, error, errorCapacity);
}

RBSession *rb_create_ds_with_diagnostic(const char *corePath, const char *ndsPath,
                                        const char *gbaPath, const char *gbaSavePath,
                                        const char *systemDirectory, const char *saveDirectory, bool interpreter,
                                        unsigned resolution, const char *dns, const char *language,
                                        RBDSLaunchDiagnostic *diagnostic, char *error, size_t errorCapacity) {
    if (gbaSavePath && !gbaPath) {
        return rb_fail_ds_launch(diagnostic, RB_DS_LAUNCH_SLOT2_CARTRIDGE_REQUIRED, 0, resolution, error, errorCapacity,
                                "A Game Boy Advance ROM is required for the Nintendo DS cartridge slot.");
    }
    if (resolution < 1 || resolution > 4) {
        return rb_fail_ds_launch(diagnostic, RB_DS_LAUNCH_RESOLUTION_INVALID, 0, resolution, error, errorCapacity,
                                "请选择有效的 DS 渲染分辨率。");
    }
#ifndef HANDHELD_NATIVE_OPENGL
    if (resolution > 1) {
        return rb_fail_ds_launch(diagnostic, RB_DS_LAUNCH_OPENGL_BUILD_UNAVAILABLE, 0, resolution, error, errorCapacity,
                                "此构建未包含 DS 的 OpenGL 支持。");
    }
#endif
    struct in_addr address;
    if (dns && (inet_pton(AF_INET, dns, &address) != 1 ||
        address.s_addr == htonl(INADDR_ANY) || address.s_addr == htonl(INADDR_BROADCAST))) {
        return rb_fail_ds_launch(diagnostic, RB_DS_LAUNCH_DNS_INVALID, 0, resolution, error, errorCapacity,
                                "请输入有效的 IPv4 DNS 地址。");
    }
    if (!valid_ds_language(language)) {
        return rb_fail_ds_launch(diagnostic, RB_DS_LAUNCH_LANGUAGE_INVALID, 0, resolution, error, errorCapacity,
                                "请选择有效的 DS 系统语言。");
    }
    const struct RBLaunch launch = {
        .corePath = corePath,
        .romPath = ndsPath,
        .secondaryROMPath = gbaPath,
        .gbaSavePath = gbaSavePath,
        .systemDirectory = systemDirectory,
        .saveDirectory = saveDirectory,
        .dsInterpreter = interpreter,
        .dsResolution = resolution,
        .dsDns = dns,
        .dsLanguage = language,
        .dsDiagnostic = diagnostic,
    };
    return rb_session_create(&launch, error, errorCapacity);
}

RBSession *rb_create_ds_transfer(const char *corePath, const char *ndsPath,
                                const char *systemDirectory, const char *saveDirectory,
                                bool firmwareReceiver, bool interpreter, char *error, size_t errorCapacity) {
    return rb_create_ds_transfer_with_language(corePath, ndsPath, systemDirectory, saveDirectory,
                                               firmwareReceiver, interpreter, NULL, error, errorCapacity);
}

RBSession *rb_create_ds_transfer_with_language(const char *corePath, const char *ndsPath,
                                              const char *systemDirectory, const char *saveDirectory,
                                              bool firmwareReceiver, bool interpreter, const char *language,
                                              char *error, size_t errorCapacity) {
    return rb_create_ds_transfer_with_diagnostic(corePath, ndsPath, systemDirectory, saveDirectory,
                                                 firmwareReceiver, interpreter, language, NULL, error, errorCapacity);
}

RBSession *rb_create_ds_transfer_with_diagnostic(const char *corePath, const char *ndsPath,
                                                const char *systemDirectory, const char *saveDirectory,
                                                bool firmwareReceiver, bool interpreter, const char *language,
                                                RBDSLaunchDiagnostic *diagnostic, char *error, size_t errorCapacity) {
    if (!valid_ds_language(language)) {
        return rb_fail_ds_launch(diagnostic, RB_DS_LAUNCH_LANGUAGE_INVALID, 0, 1, error, errorCapacity,
                                "请选择有效的 DS 系统语言。");
    }
    const enum RBDSBoot boot = firmwareReceiver ? RB_DS_BOOT_TRANSFER_RECEIVER : RB_DS_BOOT_TRANSFER_HOST;
    const struct RBLaunch launch = {
        .corePath = corePath,
        .romPath = ndsPath,
        .systemDirectory = systemDirectory,
        .saveDirectory = saveDirectory,
        .dsInterpreter = interpreter,
        .dsBoot = boot,
        .dsResolution = 1,
        .dsLanguage = language,
        .dsDiagnostic = diagnostic,
    };
    return rb_session_create(&launch, error, errorCapacity);
}

RBSession *rb_create_with_gba_slot(const char *corePath, const char *ndsPath,
                                  const char *gbaPath, const char *gbaSavePath,
                                  const char *systemDirectory, const char *saveDirectory,
                                  char *error, size_t errorCapacity) {
    if (!gbaPath) {
        rb_copy_error(error, errorCapacity, "A Game Boy Advance ROM is required for the Nintendo DS cartridge slot.");
        return NULL;
    }
    return rb_create_ds(corePath, ndsPath, gbaPath, gbaSavePath,
                        systemDirectory, saveDirectory, false, error, errorCapacity);
}

RBSession *rb_create_with_gba_link(const char *corePath, const char *player1ROM,
                                  const char *player2ROM, const char *systemDirectory,
                                  const char *saveDirectory, char *error, size_t errorCapacity) {
    if (!player2ROM) {
        rb_copy_error(error, errorCapacity, "Two Game Boy Advance ROMs are required for the link cable.");
        return NULL;
    }
    const struct RBLaunch launch = {
        .corePath = corePath,
        .romPath = player1ROM,
        .secondaryROMPath = player2ROM,
        .link = RB_LINK_GBA,
        .systemDirectory = systemDirectory,
        .saveDirectory = saveDirectory,
        .dsResolution = 1,
    };
    return rb_session_create(&launch, error, errorCapacity);
}

RBSession *rb_create_with_gba_wireless(const char *corePath, const char *player1ROM,
                                      const char *player2ROM, const char *systemDirectory,
                                      const char *saveDirectory, char *error, size_t errorCapacity) {
    if (!player2ROM) {
        rb_copy_error(error, errorCapacity, "GBA 无线联机需要两份 Game Boy Advance 卡带文件。");
        return NULL;
    }
    const struct RBLaunch launch = {
        .corePath = corePath,
        .romPath = player1ROM,
        .secondaryROMPath = player2ROM,
        .link = RB_LINK_GBA_WIRELESS,
        .systemDirectory = systemDirectory,
        .saveDirectory = saveDirectory,
        .dsResolution = 1,
    };
    return rb_session_create(&launch, error, errorCapacity);
}

RBSession *rb_create_with_gb_link(const char *corePath, const char *player1ROM,
                                 const char *player2ROM, const char *systemDirectory,
                                 const char *saveDirectory, char *error, size_t errorCapacity) {
    if (!player2ROM) {
        rb_copy_error(error, errorCapacity, "Two Game Boy or Game Boy Color ROMs are required for the link cable.");
        return NULL;
    }
    const struct RBLaunch launch = {
        .corePath = corePath,
        .romPath = player1ROM,
        .secondaryROMPath = player2ROM,
        .link = RB_LINK_GB,
        .systemDirectory = systemDirectory,
        .saveDirectory = saveDirectory,
        .dsResolution = 1,
    };
    return rb_session_create(&launch, error, errorCapacity);
}

RBSession *rb_create_with_gbc_infrared(const char *corePath, const char *player1ROM,
                                      const char *player2ROM, const char *systemDirectory,
                                      const char *saveDirectory, char *error, size_t errorCapacity) {
    if (!player2ROM) {
        rb_copy_error(error, errorCapacity, "红外联机需要两份 Game Boy Color 卡带文件。");
        return NULL;
    }
    const struct RBLaunch launch = {
        .corePath = corePath,
        .romPath = player1ROM,
        .secondaryROMPath = player2ROM,
        .link = RB_LINK_GBC_INFRARED,
        .systemDirectory = systemDirectory,
        .saveDirectory = saveDirectory,
        .dsResolution = 1,
    };
    return rb_session_create(&launch, error, errorCapacity);
}
