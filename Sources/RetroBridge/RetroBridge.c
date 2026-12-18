#include "RetroBridge.h"
#ifdef HANDHELD_NATIVE_OPENGL
#include "RetroGL.h"
#endif
#ifdef HANDHELD_NATIVE_VULKAN
#include "RetroVK.h"
#endif
#include "vendor/libretro.h"

#ifdef __APPLE__
#include <TargetConditionals.h>
#endif
#include <arpa/inet.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <math.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#define RB_MAX_FRAME_DIMENSION 8192
#define RB_MAX_AUDIO_FRAMES 262144
#define RB_MAX_OPTIONS 256
#define RB_MAX_CHEAT_LENGTH 4096
#define RB_NORMALIZED_CHEAT_CAPACITY (2 * RB_MAX_CHEAT_LENGTH + 1)
#define RB_DS_MIC_RATE (33513982U / 704U)
#define RB_DS_MIC_MAX_SAMPLES (10U * RB_DS_MIC_RATE)
#define RB_DS_MIC_LIVE_CAPACITY (RB_DS_MIC_RATE / 4U)
#define RB_DS_WIFI_HEADER_SIZE 10U
#define RB_DS_WIFI_PACKET_SIZE (RB_DS_WIFI_HEADER_SIZE + 2048U)
#define RB_DS_WIFI_PEER_CHECK_NS 10000000U
#define RB_PRINTER_WIDTH 160U
#define RB_PRINTER_LINE_ROWS 16U
#define RB_PRINTER_MAX_ROWS 2048U
#define RB_PRINTER_PENDING 8U

struct retro_microphone {
    int16_t *clip;
    size_t clipLength;
    size_t offset;
    uint32_t noiseState;
    int32_t filteredNoise;
    int16_t liveSamples[RB_DS_MIC_LIVE_CAPACITY];
    size_t liveCount;
    bool open;
    bool active;
    bool pressed;
    bool live;
};

typedef void (*RBPrinterCallback)(const uint32_t *, unsigned, unsigned, unsigned);

struct RBCore {
    __typeof__(&retro_api_version) api_version;
    __typeof__(&retro_set_environment) set_environment;
    __typeof__(&retro_set_video_refresh) set_video_refresh;
    __typeof__(&retro_set_audio_sample) set_audio_sample;
    __typeof__(&retro_set_audio_sample_batch) set_audio_sample_batch;
    __typeof__(&retro_set_input_poll) set_input_poll;
    __typeof__(&retro_set_input_state) set_input_state;
    __typeof__(&retro_set_controller_port_device) set_controller_port_device;
    __typeof__(&retro_init) init;
    __typeof__(&retro_deinit) deinit;
    __typeof__(&retro_get_system_info) get_system_info;
    __typeof__(&retro_get_system_av_info) get_system_av_info;
    __typeof__(&retro_load_game) load_game;
    __typeof__(&retro_load_game_special) load_game_special;
    __typeof__(&retro_unload_game) unload_game;
    __typeof__(&retro_run) run;
    __typeof__(&retro_reset) reset;
    __typeof__(&retro_serialize_size) serialize_size;
    __typeof__(&retro_serialize) serialize;
    __typeof__(&retro_unserialize) unserialize;
    __typeof__(&retro_cheat_reset) cheat_reset;
    __typeof__(&retro_cheat_set) cheat_set;
    bool (*azahar_valid_cheat)(const char *code);
    __typeof__(&retro_get_memory_size) get_memory_size;
    __typeof__(&retro_get_memory_data) get_memory_data;
    bool (*studio_set_gb_printer)(RBPrinterCallback callback);
    int (*studio_ereader_pending)(unsigned player);
    bool (*studio_ereader_queue)(unsigned player, const uint8_t *bytes, size_t byteCount,
                                const size_t *stripSizes, size_t stripCount);
    bool (*mgba_load_gba_rtc)(const uint8_t *bytes, size_t size);
    bool (*mgba_save_gba_rtc)(void *bytes, size_t size);
    bool (*mgba_load_gba_link_rtc)(unsigned player, const uint8_t *bytes, size_t size);
    bool (*mgba_save_gba_link_rtc)(unsigned player, void *bytes, size_t size);
    bool (*melonds_set_host_clock)(bool enabled);
    bool (*studio_set_3ds_camera_frame)(const uint8_t *rgba, unsigned width, unsigned height, size_t stride);
};

struct RBOption {
    char *key;
    char *value;
};

struct RBDSWiFi {
    struct retro_netpacket_callback callbacks;
    struct sockaddr_un local;
    struct sockaddr_un peer;
    struct stat boundSocket;
    uint64_t nextPeerCheck;
    uint16_t player;
    int socket;
    int directory;
    bool started;
    bool peerSeen;
};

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

struct RB3DSVulkan {
    const char *libraryPath;
    unsigned resolution;
    bool replaceTextures;
    bool dumpTextures;
};

struct RBLaunchOptions {
    const char *gameBoyModel;
    bool gameBoyBorder;
    const char *dsDns;
    const char *dsLanguage;
};

static bool is_game_boy_pair(enum RBLink link) {
    return link == RB_LINK_GB || link == RB_LINK_GBC_INFRARED;
}

static bool is_game_boy_advance_pair(enum RBLink link) {
    return link == RB_LINK_GBA || link == RB_LINK_GBA_WIRELESS;
}

enum RBCheatFormat {
    RB_CHEAT_NONE,
    RB_CHEAT_GB,
    RB_CHEAT_GBA,
    RB_CHEAT_DS,
    RB_CHEAT_3DS,
};

struct RBSession {
    struct RBCore core;
    void *library;
    char *corePath;
    char *romPath;
    char *secondaryROMPath;
    char *gbaSavePath;
    char *systemDirectory;
    char *saveDirectory;
    struct retro_game_info content[3];
    unsigned contentSubsystem;
    unsigned secondSaveMemory;
    bool hasContentSubsystem;
    bool hasSecondSaveMemory;
    enum RBLink link;
    enum RBDSBoot dsBoot;
    unsigned dsResolution;
    unsigned threeDSResolution;
    bool threeDSReplaceTextures;
    bool threeDSDumpTextures;
#ifdef HANDHELD_NATIVE_OPENGL
    RBGL *gl;
#endif
#ifdef HANDHELD_NATIVE_VULKAN
    RBVK *vk;
#endif
#if defined(HANDHELD_NATIVE_OPENGL) || defined(HANDHELD_NATIVE_VULKAN)
    struct retro_hw_render_callback hardware;
    bool hardwareRequested;
    bool hardwareReady;
#endif
    enum RBCheatFormat cheatFormat;
    const char *libraryVersion;
    struct retro_system_av_info av;
    struct retro_frame_time_callback frameTime;
    enum retro_pixel_format pixelFormat;
    struct RBOption options[RB_MAX_OPTIONS];
    size_t optionCount;
    struct retro_microphone microphone;
    struct RBDSWiFi dsWiFi;
    RBPrinterStrip printerQueue[RB_PRINTER_PENDING];
    unsigned printerHead;
    unsigned printerCount;
    uint8_t *pixels;
    size_t pixelCapacity;
    RBFrame video;
    int16_t *samples;
    size_t sampleCapacity;
    size_t audioFrames;
    uint16_t buttons;
    uint16_t secondButtons;
    int16_t leftX;
    int16_t leftY;
    int16_t rightX;
    int16_t rightY;
    int16_t pointerX;
    int16_t pointerY;
    bool pointerDown;
    bool initialized;
    bool loaded;
    bool shutdown;
    bool failed;
    bool melonDS;
    bool dsInterpreter;
    bool horizontal;
    bool fastForward;
    bool optionsChanged;
    bool snapshotsSupported;
    bool stateSizePreparesSnapshot;
    bool threeDSStereoSupported;
    bool threeDSMotionContract;
    bool accelerometerEnabled;
    bool gyroscopeEnabled;
    float motion[RETRO_SENSOR_GYROSCOPE_Z + 1];
    RB3DSStereoMode threeDSStereoMode;
    char threeDSStereoDepth[4];
    size_t preparedStateSize;
    char error[512];
    char diagnostic[512];
};

/* libretro callbacks carry no context. Every core call is synchronous on the caller's queue. */
static _Thread_local RBSession *callingSession;
static atomic_bool sessionAllocated;

static void receive_printer_strip(const uint32_t *rgb, unsigned height, unsigned top, unsigned bottom) {
    RBSession *session = callingSession;
    if (!session || !rgb || height > RB_PRINTER_MAX_ROWS || top > 15 || bottom > 15 ||
        (!height && !top && !bottom) || session->printerCount == RB_PRINTER_PENDING) {
        return;
    }

    const size_t size = (size_t)height * RB_PRINTER_WIDTH;
    uint8_t *pixels = malloc(size ? size : 1);
    if (!pixels) return;
    // SameBoy supplies an XRGB8888 grayscale palette. Each RGB channel has the same value.
    for (size_t index = 0; index < size; ++index) pixels[index] = (uint8_t)rgb[index];
    const unsigned tail = (session->printerHead + session->printerCount) % RB_PRINTER_PENDING;
    // A Pocket Printer line feed is one 16-dot thermal head height (2.64 mm).
    session->printerQueue[tail] = (RBPrinterStrip){pixels, RB_PRINTER_WIDTH, height,
                                                 top * RB_PRINTER_LINE_ROWS, bottom * RB_PRINTER_LINE_ROWS};
    ++session->printerCount;
}

static void set_error(RBSession *session, const char *format, ...) {
    va_list arguments;
    va_start(arguments, format);
    vsnprintf(session->error, sizeof(session->error), format, arguments);
    va_end(arguments);
}

static void copy_error(char *output, size_t capacity, const char *message) {
    if (output && capacity > 0) {
        snprintf(output, capacity, "%s", message);
    }
}

static bool ds_wifi_address(struct sockaddr_un *address, const char *path) {
    if (!path || path[0] != '/' || strnlen(path, sizeof(address->sun_path)) >= sizeof(address->sun_path)) {
        return false;
    }
    const char *name = strrchr(path, '/') + 1;
    if (!*name || strcmp(name, ".") == 0 || strcmp(name, "..") == 0 || strcmp(name, "stop") == 0) {
        return false;
    }
    address->sun_family = AF_UNIX;
    strcpy(address->sun_path, path);
    address->sun_len = SUN_LEN(address);
    return true;
}

static const char *ds_wifi_name(const struct sockaddr_un *address) {
    return strrchr(address->sun_path, '/') + 1;
}

static bool ds_wifi_room(struct RBDSWiFi *wifi) {
    const size_t localLength = (size_t)(ds_wifi_name(&wifi->local) - wifi->local.sun_path - 1);
    const size_t peerLength = (size_t)(ds_wifi_name(&wifi->peer) - wifi->peer.sun_path - 1);
    if (!localLength || localLength != peerLength || memcmp(wifi->local.sun_path, wifi->peer.sun_path, localLength)) {
        return false;
    }
    char room[sizeof(wifi->local.sun_path)] = {0};
    memcpy(room, wifi->local.sun_path, localLength);
    wifi->directory = open(room, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    struct stat info;
    return wifi->directory >= 0 && fstat(wifi->directory, &info) == 0 &&
        info.st_uid == geteuid() && (info.st_mode & 0777) == 0700;
}

static bool ds_wifi_open(RBSession *session) {
    const char *local = getenv("HANDHELD_DS_WIFI_LOCAL");
    const char *peer = getenv("HANDHELD_DS_WIFI_PEER");
    if (!local && !peer) {
        return true;
    }
    // This transport can stop from inside the core's polling callback.
    if (!session->libraryVersion || !strstr(session->libraryVersion, "+ds-link1")) {
        set_error(session, "请使用 Handheld Studio 的 DS 联机内核。");
        return false;
    }
    const char *player = getenv("HANDHELD_DS_PLAYER");
    struct RBDSWiFi *wifi = &session->dsWiFi;
    if (!player || (strcmp(player, "1") && strcmp(player, "2")) ||
        !ds_wifi_address(&wifi->local, local) || !ds_wifi_address(&wifi->peer, peer) ||
        strcmp(local, peer) == 0) {
        set_error(session, "DS 本地无线需要两条独立的通信路径和玩家编号。");
        return false;
    }
    if (!ds_wifi_room(wifi)) {
        set_error(session, "DS 本地无线通信路径必须位于同一个仅当前用户可访问的目录。");
        return false;
    }
    wifi->player = (uint16_t)(player[0] - '1');

    int fd = socket(AF_UNIX, SOCK_DGRAM, 0);
    if (fd < 0) {
        set_error(session, "无法打开 DS 本地无线通信：%s", strerror(errno));
        return false;
    }
    // Darwin defaults to 2048 bytes per Unix datagram. The core adds a header to its Wi-Fi frame.
    const int sendBuffer = 4096;
    const int receiveBuffer = 256 * 1024;
    if (fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 ||
        setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &sendBuffer, sizeof(sendBuffer)) < 0 ||
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &receiveBuffer, sizeof(receiveBuffer)) < 0 ||
        bind(fd, (const struct sockaddr *)&wifi->local, wifi->local.sun_len) < 0) {
        set_error(session, "无法绑定 DS 本地无线通信：%s", strerror(errno));
        close(fd);
        return false;
    }
    wifi->socket = fd;
    if (fstatat(wifi->directory, ds_wifi_name(&wifi->local), &wifi->boundSocket, AT_SYMLINK_NOFOLLOW) < 0 ||
        !S_ISSOCK(wifi->boundSocket.st_mode)) {
        set_error(session, "无法验证 DS 本地无线通信路径。");
        return false;
    }
    return true;
}

static void ds_wifi_stop(struct RBDSWiFi *wifi) {
    if (wifi->started) {
        wifi->started = false;
        wifi->callbacks.stop();
    }
}

static void ds_wifi_check_peer(struct RBDSWiFi *wifi) {
    const uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    if (now < wifi->nextPeerCheck) {
        return;
    }
    wifi->nextPeerCheck = now + RB_DS_WIFI_PEER_CHECK_NS;
    struct stat info;
    if (fstatat(wifi->directory, "stop", &info, AT_SYMLINK_NOFOLLOW) == 0 ||
        (wifi->peerSeen && fstatat(wifi->directory, ds_wifi_name(&wifi->peer), &info, AT_SYMLINK_NOFOLLOW) < 0 &&
         errno == ENOENT)) {
        ds_wifi_stop(wifi);
    }
}

static void RETRO_CALLCONV ds_wifi_send(int flags, const void *data, size_t length, uint16_t to) {
    // melonDS DS sends these Wi-Fi frames as unsequenced datagrams with an immediate flush hint.
    (void)flags;
    struct RBDSWiFi *wifi = &callingSession->dsWiFi;
    if (!wifi->started || length < RB_DS_WIFI_HEADER_SIZE || length > RB_DS_WIFI_PACKET_SIZE || !data ||
        (to != RETRO_NETPACKET_BROADCAST && to != (wifi->player ^ 1))) {
        return;
    }
    const ssize_t sent = sendto(wifi->socket, data, length, MSG_DONTWAIT,
                                (const struct sockaddr *)&wifi->peer, wifi->peer.sun_len);
    if (sent < 0 && wifi->peerSeen && (errno == ENOENT || errno == ECONNREFUSED)) {
        ds_wifi_stop(wifi);
    }
}

static void RETRO_CALLCONV ds_wifi_receive(void) {
    struct RBDSWiFi *wifi = &callingSession->dsWiFi;
    ds_wifi_check_peer(wifi);
    if (!wifi->started) {
        return;
    }
    // The pinned core reads its timestamp through a uint64_t pointer and copies the frame into 2 KiB.
    _Alignas(uint64_t) uint8_t packet[RB_DS_WIFI_PACKET_SIZE + 1];
    struct sockaddr_un source = {0};
    socklen_t sourceLength = sizeof(source);
    const ssize_t length = recvfrom(wifi->socket, packet, sizeof(packet), MSG_DONTWAIT,
                                    (struct sockaddr *)&source, &sourceLength);
    if (length < (ssize_t)RB_DS_WIFI_HEADER_SIZE || length > (ssize_t)RB_DS_WIFI_PACKET_SIZE ||
        sourceLength < wifi->peer.sun_len || sourceLength > sizeof(source) || source.sun_family != AF_UNIX ||
        strncmp(source.sun_path, wifi->peer.sun_path, sizeof(source.sun_path))) {
        return;
    }
    const uint8_t association = packet[8];
    const uint8_t type = packet[9];
    // The core indexes reply slots by AID minus one. An AID zero reply is an empty placeholder.
    if (type > 2 || (type == 1 && (association == 0 || association >= 16))) {
        return;
    }
    wifi->peerSeen = true;
    wifi->callbacks.receive(packet, (size_t)length, wifi->player ^ 1);
}

static void ds_wifi_close(RBSession *session) {
    struct RBDSWiFi *wifi = &session->dsWiFi;
    ds_wifi_stop(wifi);
    if (wifi->socket >= 0) {
        close(wifi->socket);
        struct stat info;
        const char *name = ds_wifi_name(&wifi->local);
        if (S_ISSOCK(wifi->boundSocket.st_mode) && fstatat(wifi->directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 &&
            info.st_dev == wifi->boundSocket.st_dev && info.st_ino == wifi->boundSocket.st_ino) {
            unlinkat(wifi->directory, name, 0);
        }
    }
    if (wifi->directory >= 0) {
        close(wifi->directory);
    }
}

static void RETRO_CALLCONV core_log(enum retro_log_level level, const char *format, ...) {
    RBSession *session = callingSession;
    if (!session || level < RETRO_LOG_ERROR || !format) {
        return;
    }
    char message[sizeof(session->diagnostic)];
    va_list arguments;
    va_start(arguments, format);
    vsnprintf(message, sizeof(message), format, arguments);
    va_end(arguments);
    message[strcspn(message, "\r\n")] = '\0';
    /* melonDS DS reports its error screen as a successful load. Its preceding
       diagnostic explains why, including the native BIOS requirement. */
    if (session->melonDS && strcmp(message, "Error screen initialized") == 0) {
        set_error(session, "%s", session->diagnostic[0] ? session->diagnostic : "melonDS could not start the game.");
        session->failed = true;
        return;
    }
    copy_error(session->diagnostic, sizeof(session->diagnostic), message);
}

static struct RBOption *find_option(RBSession *session, const char *key) {
    if (!key) {
        return NULL;
    }
    for (size_t index = 0; index < session->optionCount; index++) {
        if (strcmp(session->options[index].key, key) == 0) {
            return &session->options[index];
        }
    }
    return NULL;
}

static bool set_option(RBSession *session, const char *key, const char *value, size_t length, bool overwrite) {
    if (!key || !value || length == 0) {
        return false;
    }
    struct RBOption *option = find_option(session, key);
    if (option && !overwrite) {
        return true;
    }
    if (!option && session->optionCount == RB_MAX_OPTIONS) {
        return false;
    }
    char *newValue = strndup(value, length);
    if (!newValue) {
        return false;
    }
    if (!option) {
        char *newKey = strdup(key);
        if (!newKey) {
            free(newValue);
            return false;
        }
        option = &session->options[session->optionCount++];
        option->key = newKey;
    }
    free(option->value);
    option->value = newValue;
    return true;
}

static void register_legacy_options(RBSession *session, const struct retro_variable *variables) {
    for (const struct retro_variable *option = variables; option && option->key; option++) {
        const char *values = option->value ? strchr(option->value, ';') : NULL;
        if (!values) {
            continue;
        }
        values += 1;
        values += strspn(values, " \t");
        set_option(session, option->key, values, strcspn(values, "|"), false);
    }
}

static void register_v1_options(RBSession *session, const struct retro_core_option_definition *definitions) {
    for (const struct retro_core_option_definition *option = definitions; option && option->key; option++) {
        const char *value = option->default_value ? option->default_value : option->values[0].value;
        if (value) {
            set_option(session, option->key, value, strlen(value), false);
        }
    }
}

static void register_v2_options(RBSession *session, const struct retro_core_options_v2 *options) {
    if (!options) {
        return;
    }
    for (const struct retro_core_option_v2_definition *option = options->definitions; option && option->key; option++) {
        const char *value = option->default_value ? option->default_value : option->values[0].value;
        if (value) {
            set_option(session, option->key, value, strlen(value), false);
        }
    }
}

static retro_microphone_t *RETRO_CALLCONV microphone_open(const retro_microphone_params_t *params) {
    (void)params;
    if (!callingSession || !callingSession->melonDS || callingSession->microphone.open) {
        return NULL;
    }
    retro_microphone_t *mic = &callingSession->microphone;
    mic->open = true;
    return mic;
}

static void RETRO_CALLCONV microphone_close(retro_microphone_t *mic) {
    if (mic) {
        mic->active = false;
        mic->open = false;
        mic->live = false;
        mic->liveCount = 0;
    }
}

static bool RETRO_CALLCONV microphone_params(const retro_microphone_t *mic, retro_microphone_params_t *params) {
    if (!mic || !mic->open || !params) {
        return false;
    }
    params->rate = RB_DS_MIC_RATE;
    return true;
}

static bool RETRO_CALLCONV microphone_set_state(retro_microphone_t *mic, bool active) {
    if (!mic || !mic->open) {
        return false;
    }
    if (active && !mic->active) {
        mic->offset = 0;
        mic->noiseState = UINT32_C(0x84d2a641);
        mic->filteredNoise = 0;
    }
    mic->active = active;
    return true;
}

static bool RETRO_CALLCONV microphone_get_state(const retro_microphone_t *mic) {
    return mic && mic->open && mic->active;
}

static int RETRO_CALLCONV microphone_read(retro_microphone_t *mic, int16_t *output, size_t count) {
    if (!microphone_get_state(mic) || !output || count > INT_MAX) {
        return -1;
    }
    if (mic->live) {
        const size_t copied = count < mic->liveCount ? count : mic->liveCount;
        memcpy(output, mic->liveSamples, copied * sizeof(*output));
        memset(output + copied, 0, (count - copied) * sizeof(*output));
        mic->liveCount -= copied;
        memmove(mic->liveSamples, mic->liveSamples + copied, mic->liveCount * sizeof(*output));
    } else if (mic->clip) {
        size_t available = mic->clipLength - mic->offset;
        size_t copied = count < available ? count : available;
        memcpy(output, mic->clip + mic->offset, copied * sizeof(*output));
        memset(output + copied, 0, (count - copied) * sizeof(*output));
        mic->offset += copied;
    } else {
        for (size_t index = 0; index < count; ++index) {
            mic->noiseState ^= mic->noiseState << 13;
            mic->noiseState ^= mic->noiseState >> 17;
            mic->noiseState ^= mic->noiseState << 5;
            const int32_t noise = (int32_t)(mic->noiseState >> 16) - 32768;
            mic->filteredNoise = (3 * mic->filteredNoise + noise) / 4;
            output[index] = (int16_t)mic->filteredNoise;
        }
    }
    return (int)count;
}

static const char *session_option(RBSession *session, const char *key) {
    if (strcmp(key, "citra_graphics_api") == 0) {
        return session->threeDSResolution ? "Vulkan" : "Software";
    }
    if (session->threeDSResolution) {
        static const char *const resolutions[] = {"", "1", "2", "3"};
        if (strcmp(key, "citra_resolution_factor") == 0) return resolutions[session->threeDSResolution];
        if (strcmp(key, "citra_layout_option") == 0) return "default";
        if (strcmp(key, "citra_custom_textures") == 0) return session->threeDSReplaceTextures ? "enabled" : "disabled";
        if (strcmp(key, "citra_dump_textures") == 0) return session->threeDSDumpTextures ? "enabled" : "disabled";
    }
    if (session->threeDSStereoSupported) {
        if (strcmp(key, "citra_render_3d") == 0) {
            switch (session->threeDSStereoMode) {
                case RB_3DS_STEREO_ANAGLYPH: return "anaglyph";
                case RB_3DS_STEREO_SIDE_BY_SIDE: return "side-by-side-full";
                case RB_3DS_STEREO_OFF: return "off";
            }
        }
        if (strcmp(key, "citra_factor_3d") == 0) {
            return session->threeDSStereoMode == RB_3DS_STEREO_OFF ? "0" : session->threeDSStereoDepth;
        }
    }
    if (session->dsBoot != RB_DS_BOOT_DEFAULT) {
        const bool receiver = session->dsBoot == RB_DS_BOOT_TRANSFER_RECEIVER;
        if (strcmp(key, "melonds_console_mode") == 0) return "ds";
        if (strcmp(key, "melonds_boot_mode") == 0) return receiver ? "native" : "direct";
        if (receiver && strcmp(key, "melonds_sysfile_mode") == 0) return "native";
        if (receiver && strcmp(key, "handheld_studio_ds_menu_required") == 0) return "enabled";
    }
    if (strcmp(key, "melonds_screen_layout1") == 0) {
        return session->horizontal ? "left-right" : "top-bottom";
    }
    if (strcmp(key, "melonds_touch_mode") == 0) {
        return "touch";
    }
    if (strcmp(key, "melonds_mic_input") == 0) {
        return "microphone";
    }
    if (strcmp(key, "melonds_mic_input_active") == 0) {
        return "hold";
    }
    if (session->dsInterpreter && strcmp(key, "melonds_jit_enable") == 0) {
        return "disabled";
    }
#if defined(TARGET_OS_IOS) && TARGET_OS_IOS
    if (session->melonDS && strcmp(key, "melonds_network_mode") == 0) {
        return "disabled";
    }
#endif
    if (session->dsWiFi.socket >= 0) {
        if (strcmp(key, "melonds_mac_address_mode") == 0) {
            return session->dsWiFi.player == 0 ? "00:08:BF:48:53:01" : "00:08:BF:48:53:02";
        }
        if (strcmp(key, "melonds_network_mode") == 0) {
            return "disabled";
        }
    }
    if (session->secondaryROMPath && session->link == RB_LINK_NONE && strcmp(key, "melonds_console_mode") == 0) {
        return "ds";
    }
    if (is_game_boy_advance_pair(session->link)) {
        if (strcmp(key, "splitscreen_audio") == 0) {
            return "mixed";
        }
        if (strcmp(key, "splitscreen_link_mode") == 0) {
            return session->link == RB_LINK_GBA_WIRELESS ? "wireless" : "cable";
        }
    }
    if (is_game_boy_pair(session->link)) {
        if (strcmp(key, "sameboy_link") == 0) {
            return session->link == RB_LINK_GBC_INFRARED ? "infrared" : "enabled";
        }
        if (strcmp(key, "sameboy_screen_layout") == 0) {
            return "left-right";
        }
        if (strcmp(key, "sameboy_audio_output") == 0) {
            return "Mix Both";
        }
    }
    if (strcmp(key, "melonds_render_mode") == 0) {
        return session->dsResolution > 1 ? "opengl" : "software";
    }
    if (session->dsResolution > 1) {
        static const char *const resolutions[] = {"", "1", "2", "3", "4"};
        if (strcmp(key, "melonds_opengl_resolution") == 0) return resolutions[session->dsResolution];
        if (strcmp(key, "melonds_opengl_filtering") == 0) return "nearest";
    }
    if (strcmp(key, "melonds_screen_gap") == 0) {
        return "0";
    }
    if (strcmp(key, "melonds_show_cursor") == 0) {
        return "disabled";
    }
    struct RBOption *option = find_option(session, key);
    return option ? option->value : NULL;
}

#ifdef HANDHELD_NATIVE_OPENGL
static uintptr_t RETRO_CALLCONV get_gl_framebuffer(void) {
    RBSession *session = callingSession;
    if (!session || !session->gl) return 0;
    const struct retro_game_geometry *geometry = &session->av.geometry;
    if (!rb_gl_resize(session->gl, geometry->base_width, geometry->base_height)) {
        set_error(session, "无法为 DS 高清画面分配 OpenGL 帧缓冲。");
        session->failed = true;
    }
    return rb_gl_framebuffer(session->gl);
}

static bool request_gl(RBSession *session, struct retro_hw_render_callback *renderer) {
    if (session->dsResolution < 2 || !renderer) return false;
    if (renderer->context_type == RETRO_HW_CONTEXT_NONE) {
        session->hardwareRequested = false;
        return true;
    }
    if (renderer->context_type != RETRO_HW_CONTEXT_OPENGL_CORE || !renderer->context_reset || session->gl) return false;
    session->gl = rb_gl_create(renderer->version_major, renderer->version_minor, renderer->depth, renderer->stencil,
                              session->error, sizeof(session->error));
    if (!session->gl) return false;
    renderer->get_current_framebuffer = get_gl_framebuffer;
    renderer->get_proc_address = rb_gl_proc_address;
    session->hardware = *renderer;
    session->hardwareRequested = true;
    return true;
}
#endif

#ifdef HANDHELD_NATIVE_VULKAN
static retro_proc_address_t RETRO_CALLCONV get_vk_proc_address(const char *symbol) {
    RBSession *session = callingSession;
    return session && session->vk ? rb_vk_proc_address(session->vk, symbol) : NULL;
}

static bool request_vk(RBSession *session, struct retro_hw_render_callback *renderer) {
    if (!renderer) return false;
    if (renderer->context_type == RETRO_HW_CONTEXT_NONE) {
        session->hardwareRequested = false;
        return true;
    }
    if (renderer->context_type != RETRO_HW_CONTEXT_VULKAN || !renderer->context_reset ||
        session->hardwareRequested) return false;
    renderer->get_current_framebuffer = NULL;
    renderer->get_proc_address = get_vk_proc_address;
    session->hardware = *renderer;
    session->hardwareRequested = true;
    return true;
}
#endif

static bool enter_core_graphics(RBSession *session, void **previous) {
    *previous = NULL;
#ifdef HANDHELD_NATIVE_OPENGL
    if (session->gl && !rb_gl_enter(session->gl, previous)) {
        set_error(session, "无法启用 DS 的 OpenGL 渲染上下文。");
        session->failed = true;
        return false;
    }
#else
    (void)session;
#endif
    return true;
}

static void leave_core_graphics(RBSession *session, void *previous) {
#ifdef HANDHELD_NATIVE_OPENGL
    if (session->gl) rb_gl_leave(previous);
#else
    (void)session;
    (void)previous;
#endif
}

static bool RETRO_CALLCONV set_sensor_state(unsigned port, enum retro_sensor_action action, unsigned rate) {
    (void)rate;
    RBSession *session = callingSession;
    if (!session || !session->threeDSMotionContract || port != 0) return false;
    switch (action) {
        case RETRO_SENSOR_ACCELEROMETER_ENABLE:
        case RETRO_SENSOR_ACCELEROMETER_DISABLE:
            session->accelerometerEnabled = action == RETRO_SENSOR_ACCELEROMETER_ENABLE;
            return true;
        case RETRO_SENSOR_GYROSCOPE_ENABLE:
        case RETRO_SENSOR_GYROSCOPE_DISABLE:
            session->gyroscopeEnabled = action == RETRO_SENSOR_GYROSCOPE_ENABLE;
            return true;
        default:
            return false;
    }
}

static float RETRO_CALLCONV get_sensor_input(unsigned port, unsigned id) {
    const RBSession *session = callingSession;
    if (!session || !session->threeDSMotionContract || port != 0 || id > RETRO_SENSOR_GYROSCOPE_Z) return 0;
    const bool enabled = id <= RETRO_SENSOR_ACCELEROMETER_Z ? session->accelerometerEnabled : session->gyroscopeEnabled;
    return enabled ? session->motion[id] : 0;
}

static bool RETRO_CALLCONV environment(unsigned command, void *data) {
    RBSession *session = callingSession;
    if (!session) {
        return false;
    }
    switch (command) {
        case RETRO_ENVIRONMENT_SHUTDOWN:
            session->shutdown = true;
            return true;
        case RETRO_ENVIRONMENT_GET_INPUT_BITMASKS:
            return true;
        case RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS:
        case RETRO_ENVIRONMENT_SET_SUPPORT_NO_GAME:
        case RETRO_ENVIRONMENT_SET_CONTROLLER_INFO:
        case RETRO_ENVIRONMENT_SET_PERFORMANCE_LEVEL:
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_DISPLAY:
            return true;
        case RETRO_ENVIRONMENT_SET_HW_RENDER:
#ifdef HANDHELD_NATIVE_VULKAN
            if (session->vk) return request_vk(session, data);
#endif
#ifdef HANDHELD_NATIVE_OPENGL
            return request_gl(session, data);
#else
            return false;
#endif
        case RETRO_ENVIRONMENT_GET_VFS_INTERFACE:
            return false;
        default:
            break;
    }
    if (!data) {
        return false;
    }
    switch (command) {
#if defined(HANDHELD_NATIVE_OPENGL) || defined(HANDHELD_NATIVE_VULKAN)
        case RETRO_ENVIRONMENT_GET_PREFERRED_HW_RENDER:
#ifdef HANDHELD_NATIVE_VULKAN
            if (session->vk) {
                *(enum retro_hw_context_type *)data = RETRO_HW_CONTEXT_VULKAN;
                return true;
            }
#endif
#ifdef HANDHELD_NATIVE_OPENGL
            if (session->dsResolution > 1) {
                *(enum retro_hw_context_type *)data = RETRO_HW_CONTEXT_OPENGL_CORE;
                return true;
            }
#endif
            return false;
#endif
#ifdef HANDHELD_NATIVE_VULKAN
        case RETRO_ENVIRONMENT_GET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE_SUPPORT: {
            if (!session->vk) return false;
            struct retro_hw_render_context_negotiation_interface *negotiation = data;
            negotiation->interface_version =
                negotiation->interface_type == RETRO_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE_VULKAN ? 2 : 0;
            return true;
        }
        case RETRO_ENVIRONMENT_SET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE:
            return session->vk && rb_vk_negotiate(session->vk, data);
        case RETRO_ENVIRONMENT_GET_HW_RENDER_INTERFACE: {
            if (!session->vk) return false;
            const struct retro_hw_render_interface *interface = rb_vk_interface(session->vk);
            *(const struct retro_hw_render_interface **)data = interface;
            return interface != NULL;
        }
#endif
        case RETRO_ENVIRONMENT_GET_SENSOR_INTERFACE:
            if (!session->threeDSMotionContract) return false;
            *(struct retro_sensor_interface *)data = (struct retro_sensor_interface){
                .set_sensor_state = set_sensor_state,
                .get_sensor_input = get_sensor_input,
            };
            return true;
        case RETRO_ENVIRONMENT_GET_MICROPHONE_INTERFACE: {
            struct retro_microphone_interface *interface = data;
            if (!session->melonDS || interface->interface_version != RETRO_MICROPHONE_INTERFACE_VERSION) {
                return false;
            }
            *interface = (struct retro_microphone_interface){
                .interface_version = RETRO_MICROPHONE_INTERFACE_VERSION,
                .open_mic = microphone_open,
                .close_mic = microphone_close,
                .get_params = microphone_params,
                .set_mic_state = microphone_set_state,
                .get_mic_state = microphone_get_state,
                .read_mic = microphone_read,
            };
            return true;
        }
        case RETRO_ENVIRONMENT_SET_NETPACKET_INTERFACE: {
            const struct retro_netpacket_callback *interface = data;
            if (session->dsWiFi.socket < 0 || !interface->start || !interface->receive || !interface->stop) {
                return false;
            }
            session->dsWiFi.callbacks = *interface;
            return true;
        }
        case RETRO_ENVIRONMENT_SET_FASTFORWARDING_OVERRIDE:
            return session->dsWiFi.socket >= 0;
        case RETRO_ENVIRONMENT_SET_SUBSYSTEM_INFO: {
            if (session->secondaryROMPath) {
                const char *wanted;
                switch (session->link) {
                    case RB_LINK_GB:
                    case RB_LINK_GBC_INFRARED: wanted = "gb_link_2p"; break;
                    case RB_LINK_GBA:
                    case RB_LINK_GBA_WIRELESS: wanted = "gba_link_2p"; break;
                    default: wanted = session->gbaSavePath ? "gba" : "gbanosav"; break;
                }
                const unsigned count = session->gbaSavePath ? 3 : 2;
                for (const struct retro_subsystem_info *subsystem = data; subsystem->desc; subsystem++) {
                    if (subsystem->ident && strcmp(subsystem->ident, wanted) == 0 && subsystem->num_roms == count) {
                        session->contentSubsystem = subsystem->id;
                        session->hasContentSubsystem = true;
                        if (is_game_boy_advance_pair(session->link) && subsystem->roms && subsystem->roms[1].memory) {
                            const struct retro_subsystem_rom_info *playerTwo = &subsystem->roms[1];
                            for (unsigned index = 0; index < playerTwo->num_memory; index++) {
                                const struct retro_subsystem_memory_info *memory = &playerTwo->memory[index];
                                if (memory->extension && strcmp(memory->extension, "sav2") == 0) {
                                    session->secondSaveMemory = memory->type;
                                    session->hasSecondSaveMemory = true;
                                    break;
                                }
                            }
                        }
                        break;
                    }
                }
            }
            return true;
        }
        case RETRO_ENVIRONMENT_GET_CAN_DUPE:
            *(bool *)data = true;
            return true;
        case RETRO_ENVIRONMENT_GET_OVERSCAN:
        case RETRO_ENVIRONMENT_GET_JIT_CAPABLE:
            *(bool *)data = false;
            return true;
        case RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY:
        case RETRO_ENVIRONMENT_GET_CORE_ASSETS_DIRECTORY:
            *(const char **)data = session->systemDirectory;
            return true;
        case RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY:
            *(const char **)data = session->saveDirectory;
            return true;
        case RETRO_ENVIRONMENT_GET_LIBRETRO_PATH:
            *(const char **)data = session->corePath;
            return true;
        case RETRO_ENVIRONMENT_SET_PIXEL_FORMAT: {
            enum retro_pixel_format format = *(enum retro_pixel_format *)data;
            switch (format) {
                case RETRO_PIXEL_FORMAT_0RGB1555:
                case RETRO_PIXEL_FORMAT_RGB565:
                case RETRO_PIXEL_FORMAT_XRGB8888:
                    session->pixelFormat = format;
                    return true;
                default:
                    return false;
            }
        }
        case RETRO_ENVIRONMENT_GET_VARIABLE: {
            struct retro_variable *variable = data;
            variable->value = variable->key ? session_option(session, variable->key) : NULL;
            return variable->value != NULL;
        }
        case RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE:
            *(bool *)data = session->optionsChanged;
            session->optionsChanged = false;
            return true;
        case RETRO_ENVIRONMENT_SET_VARIABLE: {
            const struct retro_variable *variable = data;
            if (!variable->value || !set_option(session, variable->key, variable->value, strlen(variable->value), true)) {
                return false;
            }
            session->optionsChanged = true;
            return true;
        }
        case RETRO_ENVIRONMENT_SET_VARIABLES:
            register_legacy_options(session, data);
            return true;
        case RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION:
            *(unsigned *)data = 2;
            return true;
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS:
            register_v1_options(session, data);
            return true;
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_INTL:
            register_v1_options(session, ((const struct retro_core_options_intl *)data)->us);
            return true;
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2:
            register_v2_options(session, data);
            return true;
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2_INTL:
            register_v2_options(session, ((const struct retro_core_options_v2_intl *)data)->us);
            return true;
        case RETRO_ENVIRONMENT_GET_LANGUAGE:
            *(unsigned *)data = RETRO_LANGUAGE_ENGLISH;
            return true;
        case RETRO_ENVIRONMENT_GET_MESSAGE_INTERFACE_VERSION:
            *(unsigned *)data = 1;
            return true;
        case RETRO_ENVIRONMENT_SET_MESSAGE: {
            const struct retro_message *message = data;
            if (message->msg) {
                copy_error(session->diagnostic, sizeof(session->diagnostic), message->msg);
            }
            return true;
        }
        case RETRO_ENVIRONMENT_SET_MESSAGE_EXT: {
            const struct retro_message_ext *message = data;
            if (message->level >= RETRO_LOG_ERROR && message->msg) {
                copy_error(session->diagnostic, sizeof(session->diagnostic), message->msg);
            }
            return true;
        }
        case RETRO_ENVIRONMENT_GET_LOG_INTERFACE:
            ((struct retro_log_callback *)data)->log = core_log;
            return true;
        case RETRO_ENVIRONMENT_GET_INPUT_MAX_USERS:
            *(unsigned *)data = session->link == RB_LINK_NONE ? 1 : 2;
            return true;
        case RETRO_ENVIRONMENT_GET_TARGET_SAMPLE_RATE:
            if (!is_game_boy_pair(session->link) && !session->core.studio_set_gb_printer) {
                return false;
            }
            *(unsigned *)data = 48000;
            return true;
        case RETRO_ENVIRONMENT_GET_INPUT_DEVICE_CAPABILITIES:
            *(uint64_t *)data = (UINT64_C(1) << RETRO_DEVICE_JOYPAD) |
                (UINT64_C(1) << RETRO_DEVICE_POINTER) | (UINT64_C(1) << RETRO_DEVICE_ANALOG);
            return true;
        case RETRO_ENVIRONMENT_GET_AUDIO_VIDEO_ENABLE:
            *(int *)data = RETRO_AV_ENABLE_VIDEO | RETRO_AV_ENABLE_AUDIO;
            return true;
        case RETRO_ENVIRONMENT_GET_FASTFORWARDING:
            *(bool *)data = session->fastForward;
            return true;
        case RETRO_ENVIRONMENT_GET_TARGET_REFRESH_RATE:
            *(float *)data = 60.0f;
            return true;
        case RETRO_ENVIRONMENT_GET_SAVESTATE_CONTEXT:
            *(enum retro_savestate_context *)data = RETRO_SAVESTATE_CONTEXT_NORMAL;
            return true;
        case RETRO_ENVIRONMENT_SET_FRAME_TIME_CALLBACK:
            session->frameTime = *(const struct retro_frame_time_callback *)data;
            return true;
        case RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO:
            session->av = *(const struct retro_system_av_info *)data;
            return true;
        case RETRO_ENVIRONMENT_SET_GEOMETRY:
            session->av.geometry = *(const struct retro_game_geometry *)data;
            return true;
        default:
            return false;
    }
}

static uint8_t expand_five(unsigned value) {
    return (uint8_t)((value << 3) | (value >> 2));
}

static uint8_t expand_six(unsigned value) {
    return (uint8_t)((value << 2) | (value >> 4));
}

static void RETRO_CALLCONV video_refresh(const void *data, unsigned width, unsigned height, size_t pitch) {
    RBSession *session = callingSession;
    if (!session || !data || session->failed) {
        return;
    }
    const bool is32Bit = session->pixelFormat == RETRO_PIXEL_FORMAT_XRGB8888;
    const size_t bytesPerPixel = is32Bit ? 4 : 2;
    const bool hardwareFrame = data == RETRO_HW_FRAME_BUFFER_VALID;
    if (width == 0 || height == 0 ||
        width > RB_MAX_FRAME_DIMENSION || height > RB_MAX_FRAME_DIMENSION ||
        (!hardwareFrame && (pitch < width * bytesPerPixel || pitch > SIZE_MAX / height))) {
        session->failed = true;
        set_error(session, "The core returned an unsupported framebuffer.");
        return;
    }
    const size_t stride = (size_t)width * 4;
    const size_t required = stride * height;
    if (required > session->pixelCapacity) {
        uint8_t *pixels = realloc(session->pixels, required);
        if (!pixels) {
            session->failed = true;
            set_error(session, "Could not allocate the video frame.");
            return;
        }
        session->pixels = pixels;
        session->pixelCapacity = required;
    }
    if (hardwareFrame) {
        bool rendered = false;
        const char *renderError = NULL;
#ifdef HANDHELD_NATIVE_VULKAN
        if (session->vk && session->hardwareReady && session->hardwareRequested) {
            rendered = rb_vk_read_frame(session->vk, width, height, session->hardware.bottom_left_origin, session->pixels);
            if (!rendered) renderError = rb_vk_error(session->vk);
        }
#endif
#ifdef HANDHELD_NATIVE_OPENGL
        if (session->gl && session->hardwareReady && session->hardwareRequested) {
            rendered = rb_gl_read_frame(session->gl, width, height, session->hardware.bottom_left_origin, session->pixels);
        }
#endif
        if (!rendered) {
            session->failed = true;
            set_error(session, "%s", renderError && *renderError ? renderError :
                      session->threeDSResolution ? "无法读取 3DS 的 Vulkan 画面。" : "无法读取 DS 的 OpenGL 画面。");
            return;
        }
        session->video = (RBFrame){session->pixels, width, height, stride, session->video.sequence + 1};
        return;
    }
    for (unsigned row = 0; row < height; row++) {
        const uint8_t *source = (const uint8_t *)data + row * pitch;
        uint8_t *destination = session->pixels + row * stride;
        for (unsigned column = 0; column < width; column++, source += bytesPerPixel, destination += 4) {
            if (is32Bit) {
                uint32_t packed;
                memcpy(&packed, source, sizeof(packed));
                destination[0] = (uint8_t)(packed >> 16);
                destination[1] = (uint8_t)(packed >> 8);
                destination[2] = (uint8_t)packed;
            } else {
                uint16_t packed;
                memcpy(&packed, source, sizeof(packed));
                const bool rgb565 = session->pixelFormat == RETRO_PIXEL_FORMAT_RGB565;
                destination[0] = expand_five((packed >> (rgb565 ? 11 : 10)) & 31);
                destination[1] = rgb565 ? expand_six((packed >> 5) & 63) : expand_five((packed >> 5) & 31);
                destination[2] = expand_five(packed & 31);
            }
            destination[3] = 255;
        }
    }
    session->video = (RBFrame){session->pixels, width, height, stride, session->video.sequence + 1};
}

static size_t RETRO_CALLCONV audio_batch(const int16_t *samples, size_t frames) {
    RBSession *session = callingSession;
    if (!session || !samples || !frames || session->failed || frames > RB_MAX_AUDIO_FRAMES - session->audioFrames) {
        return 0;
    }
    const size_t required = session->audioFrames + frames;
    if (required > session->sampleCapacity) {
        size_t capacity = session->sampleCapacity ? session->sampleCapacity : 2048;
        while (capacity < required) {
            capacity *= 2;
        }
        int16_t *buffer = realloc(session->samples, capacity * 2 * sizeof(*samples));
        if (!buffer) {
            session->failed = true;
            set_error(session, "Could not allocate the audio buffer.");
            return 0;
        }
        session->samples = buffer;
        session->sampleCapacity = capacity;
    }
    memcpy(session->samples + session->audioFrames * 2, samples, frames * 2 * sizeof(*samples));
    session->audioFrames = required;
    return frames;
}

static void RETRO_CALLCONV audio_sample(int16_t left, int16_t right) {
    const int16_t frame[2] = {left, right};
    audio_batch(frame, 1);
}

static void RETRO_CALLCONV input_poll(void) {}

static int16_t RETRO_CALLCONV input_state(unsigned port, unsigned device, unsigned index, unsigned id) {
    RBSession *session = callingSession;
    if (!session || port > (session->link == RB_LINK_NONE ? 0U : 1U)) {
        return 0;
    }
    if (port && (device & RETRO_DEVICE_MASK) != RETRO_DEVICE_JOYPAD) {
        return 0;
    }
    switch (device & RETRO_DEVICE_MASK) {
        case RETRO_DEVICE_JOYPAD: {
            if (index) {
                return 0;
            }
            uint16_t buttons = port ? session->secondButtons : session->buttons;
            if (!port && (session->microphone.pressed || session->microphone.live)) {
                buttons |= 1U << RETRO_DEVICE_ID_JOYPAD_L3;
            }
            if (id == RETRO_DEVICE_ID_JOYPAD_MASK) {
                return (int16_t)buttons;
            }
            return id < 16 ? (int16_t)((buttons >> id) & 1) : 0;
        }
        case RETRO_DEVICE_ANALOG:
            switch (index) {
                case RETRO_DEVICE_INDEX_ANALOG_LEFT:
                    return id == RETRO_DEVICE_ID_ANALOG_X ? session->leftX :
                        id == RETRO_DEVICE_ID_ANALOG_Y ? session->leftY : 0;
                case RETRO_DEVICE_INDEX_ANALOG_RIGHT:
                    return id == RETRO_DEVICE_ID_ANALOG_X ? session->rightX :
                        id == RETRO_DEVICE_ID_ANALOG_Y ? session->rightY : 0;
                default:
                    return 0;
            }
        case RETRO_DEVICE_POINTER:
            if (index) {
                return 0;
            }
            switch (id) {
                case RETRO_DEVICE_ID_POINTER_X:
                    return session->pointerX;
                case RETRO_DEVICE_ID_POINTER_Y:
                    return session->pointerY;
                case RETRO_DEVICE_ID_POINTER_COUNT:
                case RETRO_DEVICE_ID_POINTER_PRESSED:
                    return session->pointerDown;
                default:
                    return 0;
            }
        default:
            return 0;
    }
}

static bool load_symbols(RBSession *session) {
#define LOAD_SYMBOL(field) \
    do { \
        session->core.field = (__typeof__(session->core.field))dlsym(session->library, "retro_" #field); \
        if (!session->core.field) { \
            set_error(session, "The core is missing retro_%s.", #field); \
            return false; \
        } \
    } while (0)

    LOAD_SYMBOL(api_version);
    LOAD_SYMBOL(set_environment);
    LOAD_SYMBOL(set_video_refresh);
    LOAD_SYMBOL(set_audio_sample);
    LOAD_SYMBOL(set_audio_sample_batch);
    LOAD_SYMBOL(set_input_poll);
    LOAD_SYMBOL(set_input_state);
    LOAD_SYMBOL(set_controller_port_device);
    LOAD_SYMBOL(init);
    LOAD_SYMBOL(deinit);
    LOAD_SYMBOL(get_system_info);
    LOAD_SYMBOL(get_system_av_info);
    LOAD_SYMBOL(load_game);
    LOAD_SYMBOL(unload_game);
    LOAD_SYMBOL(run);
    LOAD_SYMBOL(reset);
    LOAD_SYMBOL(serialize_size);
    LOAD_SYMBOL(serialize);
    LOAD_SYMBOL(unserialize);
    LOAD_SYMBOL(get_memory_size);
    LOAD_SYMBOL(get_memory_data);
#undef LOAD_SYMBOL
    session->core.load_game_special = dlsym(session->library, "retro_load_game_special");
    session->core.cheat_reset = dlsym(session->library, "retro_cheat_reset");
    session->core.cheat_set = dlsym(session->library, "retro_cheat_set");
    session->core.azahar_valid_cheat = dlsym(session->library, "handheld_azahar_valid_cheat");
    session->core.studio_set_gb_printer = dlsym(session->library, "retro_studio_set_gb_printer");
    session->core.studio_ereader_pending = dlsym(session->library, "retro_studio_ereader_pending");
    session->core.studio_ereader_queue = dlsym(session->library, "retro_studio_ereader_queue");
    session->core.mgba_load_gba_rtc = dlsym(session->library, "retro_mgba_load_gba_rtc");
    session->core.mgba_save_gba_rtc = dlsym(session->library, "retro_mgba_save_gba_rtc");
    session->core.mgba_load_gba_link_rtc = dlsym(session->library, "retro_mgba_load_gba_link_rtc");
    session->core.mgba_save_gba_link_rtc = dlsym(session->library, "retro_mgba_save_gba_link_rtc");
    session->core.melonds_set_host_clock = dlsym(session->library, "retro_melonds_set_host_clock");
    session->core.studio_set_3ds_camera_frame = dlsym(session->library, "retro_studio_set_3ds_camera_frame");
    unsigned (*stereo_version)(void) = dlsym(session->library, "retro_studio_3ds_stereo_version");
    session->threeDSStereoSupported = stereo_version && stereo_version() == 1;

    if (session->core.api_version() != RETRO_API_VERSION) {
        set_error(session, "The core uses an unsupported libretro API version.");
        return false;
    }
    return true;
}

static bool prepare_content(RBSession *session, size_t index, const char *path, bool pathOnly) {
    int file = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
    if (file < 0) {
        set_error(session, "Could not open the game file: %s", strerror(errno));
        return false;
    }
    struct stat metadata;
    if (fstat(file, &metadata) < 0 || !S_ISREG(metadata.st_mode) || metadata.st_size <= 0 ||
        (uintmax_t)metadata.st_size > SIZE_MAX) {
        close(file);
        set_error(session, "The game file must be a nonempty regular file.");
        return false;
    }
    session->content[index].path = path;
    if (!pathOnly) {
        const size_t size = (size_t)metadata.st_size;
        void *mapping = mmap(NULL, size, PROT_READ, MAP_PRIVATE, file, 0);
        if (mapping == MAP_FAILED) {
            set_error(session, "Could not read the game file: %s", strerror(errno));
            close(file);
            return false;
        }
        session->content[index].data = mapping;
        session->content[index].size = size;
    }
    close(file);
    return true;
}

static void initialize_mgba_rtc(RBSession *session, const char *coreName) {
    /* mGBA reads this erased buffer on its first frame, after the frontend can load a real save. */
    enum { timestampOffset = 40, rtcSize = 48 };
    if (!coreName || strcmp(coreName, "mGBA") != 0 || session->core.get_memory_size(RETRO_MEMORY_RTC) != rtcSize) {
        return;
    }
    uint8_t *rtc = session->core.get_memory_data(RETRO_MEMORY_RTC);
    if (!rtc) {
        return;
    }
    for (size_t index = 0; index < rtcSize; index++) {
        if (rtc[index] != UINT8_MAX) {
            return;
        }
    }
    const time_t currentTime = time(NULL);
    if (currentTime < 0) {
        return;
    }
    memset(rtc, 0, timestampOffset);
    uint64_t timestamp = (uint64_t)currentTime;
    for (size_t index = timestampOffset; index < rtcSize; index++) {
        rtc[index] = (uint8_t)timestamp;
        timestamp >>= 8;
    }
}

static bool has_library_feature(const char *version, const char *marker) {
    const char *feature = version ? strstr(version, marker) : NULL;
    if (!feature) return false;
    const char end = feature[strlen(marker)];
    return end == '\0' || end == '+';
}

static enum RBCheatFormat cheat_format(const RBSession *session, const char *coreName) {
    if (!coreName || !session->core.cheat_reset || !session->core.cheat_set ||
        session->link != RB_LINK_NONE || session->gbaSavePath) {
        return RB_CHEAT_NONE;
    }
    /* Older Azahar builds export the libretro cheat functions as no-ops. */
    if (strcmp(coreName, "Azahar") == 0) {
        return has_library_feature(session->libraryVersion, "+cheats1") && session->core.azahar_valid_cheat
            ? RB_CHEAT_3DS : RB_CHEAT_NONE;
    }
    if (strcmp(coreName, "mGBA") == 0) {
        /* The stock libretro reset drops Game Genie and GameShark ROM patch metadata without restoring bytes. */
        if (!has_library_feature(session->libraryVersion, "+cheat-reset1")) {
            return RB_CHEAT_NONE;
        }
        const struct retro_game_geometry geometry = session->av.geometry;
        return geometry.base_width == 240 && geometry.base_height == 160 ? RB_CHEAT_GBA : RB_CHEAT_GB;
    }
    return strcmp(coreName, "melonDS DS") == 0 ? RB_CHEAT_DS : RB_CHEAT_NONE;
}

static bool is_color_cartridge(const struct retro_game_info *content) {
    const uint8_t *rom = content->data;
    return rom && content->size >= 0x150 && (rom[0x143] == 0x80 || rom[0x143] == 0xc0);
}

static RBSession *create_session(const char *corePath, const char *romPath,
                                 const char *secondaryROMPath, const char *gbaSavePath, enum RBLink link,
                                 const char *systemDirectory, const char *saveDirectory, bool dsInterpreter,
                                 enum RBDSBoot dsBoot, unsigned dsResolution, const struct RB3DSVulkan *vulkan,
                                 const struct RBLaunchOptions *options, char *error, size_t errorCapacity) {
    copy_error(error, errorCapacity, "");
    if (!corePath || !romPath || !systemDirectory || !saveDirectory) {
        copy_error(error, errorCapacity, "The core, game, system, and save paths are required.");
        return NULL;
    }
    if (atomic_exchange(&sessionAllocated, true)) {
        copy_error(error, errorCapacity, "Another emulation session is already active.");
        return NULL;
    }
    RBSession *session = calloc(1, sizeof(*session));
    if (!session) {
        atomic_store(&sessionAllocated, false);
        copy_error(error, errorCapacity, "Could not allocate an emulation session.");
        return NULL;
    }
    session->dsWiFi.socket = -1;
    session->dsWiFi.directory = -1;
    session->corePath = strdup(corePath);
    session->romPath = strdup(romPath);
    session->secondaryROMPath = secondaryROMPath ? strdup(secondaryROMPath) : NULL;
    session->gbaSavePath = gbaSavePath ? strdup(gbaSavePath) : NULL;
    session->link = link;
    session->dsInterpreter = dsInterpreter;
    session->dsBoot = dsBoot;
    session->dsResolution = dsResolution;
    session->threeDSResolution = vulkan ? vulkan->resolution : 0;
    session->threeDSReplaceTextures = vulkan && vulkan->replaceTextures;
    session->threeDSDumpTextures = vulkan && vulkan->dumpTextures;
    session->systemDirectory = strdup(systemDirectory);
    session->saveDirectory = strdup(saveDirectory);
    if (!session->corePath || !session->romPath || !session->systemDirectory || !session->saveDirectory ||
        (secondaryROMPath && !session->secondaryROMPath) || (gbaSavePath && !session->gbaSavePath)) {
        set_error(session, "Could not allocate the game paths.");
        goto failed;
    }
    session->library = dlopen(session->corePath, RTLD_NOW | RTLD_LOCAL | RTLD_FIRST);
    if (!session->library) {
        const char *libraryError = dlerror();
        set_error(session, "Could not load the core: %s", libraryError ? libraryError : "Unknown error.");
        goto failed;
    }
    if (!load_symbols(session)) {
        goto failed;
    }

    callingSession = session;
    struct retro_system_info info = {0};
    session->core.get_system_info(&info);
    session->libraryVersion = info.library_version;
    session->melonDS = info.library_name && strcmp(info.library_name, "melonDS DS") == 0;
    const bool azahar = info.library_name && strcmp(info.library_name, "Azahar") == 0;
    session->threeDSMotionContract = azahar && has_library_feature(info.library_version, "+motion1");
    session->motion[RETRO_SENSOR_ACCELEROMETER_Y] = -9.80665f;
    const char *gameBoyModel = options ? options->gameBoyModel : NULL;
    if (gameBoyModel) {
        if (!info.library_name || strcmp(info.library_name, "mGBA") != 0) {
            set_error(session, "Game Boy 主机模式需要 mGBA 内核。");
            goto failed;
        }
        // Copy the requested options before the core registers its defaults. mGBA
        // retains the resulting model and border settings when resetting the cartridge.
        const char *border = options->gameBoyBorder ? "ON" : "OFF";
        if (!set_option(session, "mgba_gb_model", gameBoyModel, strlen(gameBoyModel), false) ||
            !set_option(session, "mgba_sgb_borders", border, strlen(border), false)) {
            set_error(session, "无法设置 Game Boy 主机模式。");
            goto failed;
        }
    }
#ifdef HANDHELD_NATIVE_VULKAN
    if (vulkan) {
        if (!azahar || !info.library_version || !strstr(info.library_version, "+vk1")) {
            set_error(session, "当前 Azahar 内核不支持内置 Vulkan 渲染。");
            goto failed;
        }
        session->vk = rb_vk_create(vulkan->libraryPath, session->error, sizeof(session->error));
        if (!session->vk) goto failed;
    }
#endif
    if (dsResolution > 1 &&
        (!session->melonDS || !info.library_version || !strstr(info.library_version, "+opengl1+restore1"))) {
        set_error(session, "当前 melonDS DS 内核不支持 OpenGL 高清渲染。");
        goto failed;
    }
    if (dsBoot != RB_DS_BOOT_DEFAULT &&
        (!session->melonDS || !info.library_version || !strstr(info.library_version, "+ds-link1+ds-menu1"))) {
        set_error(session, "当前 melonDS DS 内核不支持从系统菜单开始下载游玩。");
        goto failed;
    }
    if (session->melonDS && !ds_wifi_open(session)) {
        goto failed;
    }
    if (session->melonDS) {
        const char *language = options && options->dsLanguage ? options->dsLanguage : "default";
        // Avoid melonDS's default host-language override. A loaded firmware already
        // has its own language, and melonDS generates an English firmware as needed.
        if (!set_option(session, "melonds_firmware_language", language, strlen(language), false)) {
            set_error(session, "无法设置 DS 系统语言。");
            goto failed;
        }
    }
    if (options && options->dsDns) {
        if (!session->melonDS || session->dsWiFi.socket >= 0) {
            set_error(session, "自定义 DS DNS 需要使用 melonDS DS 单人模式。");
            goto failed;
        }
        // Keep the session's value when melonDS registers its preset defaults.
        if (!set_option(session, "melonds_firmware_wfc_dns", options->dsDns, strlen(options->dsDns), false)) {
            set_error(session, "无法设置 DS DNS。");
            goto failed;
        }
    }
    session->core.set_environment(environment);
    session->core.set_video_refresh(video_refresh);
    session->core.set_audio_sample(audio_sample);
    session->core.set_audio_sample_batch(audio_batch);
    session->core.set_input_poll(input_poll);
    session->core.set_input_state(input_state);
    /* Only the Azahar build with synchronized renderer teardown can restore states here. */
    const bool stateWorkerFix = info.library_version && strstr(info.library_version, "+state-workers1");
    session->snapshotsSupported = link == RB_LINK_NONE && !gbaSavePath && session->dsWiFi.socket < 0 &&
        !session->core.studio_ereader_queue &&
        (!azahar || stateWorkerFix);
    session->stateSizePreparesSnapshot = azahar;
    if (!prepare_content(session, 0, session->romPath, !secondaryROMPath && info.need_fullpath)) {
        goto failed;
    }
    if (gameBoyModel) {
        const struct retro_game_info *cartridge = &session->content[0];
        const uint8_t *bytes = cartridge->data;
        if (!bytes || cartridge->size < 0x150) {
            set_error(session, "请选择包含完整卡带头的 Game Boy 游戏。");
            goto failed;
        }
        if (bytes[0x143] == 0xc0 && strcmp(gameBoyModel, "Game Boy Color") != 0) {
            set_error(session, "这张卡带需要 Game Boy Color 模式。");
            goto failed;
        }
    }
    session->core.init();
    session->initialized = true;

    if (secondaryROMPath) {
        if (!session->core.load_game_special || !session->hasContentSubsystem) {
            set_error(session, link != RB_LINK_NONE ? "This core does not provide the requested two-player link cable."
                                                    : "This core does not provide the Nintendo DS GBA cartridge slot.");
            goto failed;
        }
        if (is_game_boy_advance_pair(link) && (!session->hasSecondSaveMemory || !info.library_version ||
                                               !strstr(info.library_version, "+per-game1"))) {
            set_error(session, "This build does not support two distinct GBA cartridges and independent battery saves.");
            goto failed;
        }
        if (link == RB_LINK_GBA_WIRELESS && !strstr(info.library_version, "+rfu1")) {
            set_error(session, "当前 mGBA 双人内核不支持 GBA 无线适配器。");
            goto failed;
        }
        if (is_game_boy_pair(link) && (!info.library_name || strcmp(info.library_name, "SameBoy") != 0)) {
            set_error(session, "Game Boy two-player mode requires the SameBoy core.");
            goto failed;
        }
        if (link == RB_LINK_GBC_INFRARED && (!info.library_version || !strstr(info.library_version, "+link-ir1"))) {
            set_error(session, "当前 SameBoy 内核不支持独立红外联机。");
            goto failed;
        }
        if (gbaSavePath && (!info.library_version || !strstr(info.library_version, "+slot2-sram1"))) {
            set_error(session, "This build does not safely preserve a writable Slot-2 save file.");
            goto failed;
        }
        if (!prepare_content(session, 1, session->secondaryROMPath, false) ||
            (gbaSavePath && !prepare_content(session, 2, session->gbaSavePath, true))) {
            goto failed;
        }
        if (is_game_boy_pair(link) && (session->content[0].size < 0x150 || session->content[1].size < 0x150)) {
            set_error(session, "Each Game Boy cartridge must contain a complete ROM header.");
            goto failed;
        }
        if (link == RB_LINK_GBC_INFRARED &&
            (!is_color_cartridge(&session->content[0]) || !is_color_cartridge(&session->content[1]))) {
            set_error(session, "红外联机需要两份支持 Game Boy Color 模式的卡带文件。");
            goto failed;
        }
        session->loaded = session->core.load_game_special(session->contentSubsystem, session->content, gbaSavePath ? 3 : 2);
    } else {
        session->loaded = session->core.load_game(session->content);
    }
    /* The melonDS message screen exposes no system RAM, even when it submits frames. */
    const bool coreReady = session->loaded && !session->shutdown && !session->failed &&
        (!session->melonDS || session->core.get_memory_size(RETRO_MEMORY_SYSTEM_RAM) > 0);
    if (!coreReady) {
        if (!session->error[0]) {
            if (session->diagnostic[0]) {
                set_error(session, "The core could not start the game. %s", session->diagnostic);
            } else {
                set_error(session, "The core could not start the game.");
            }
        }
        goto failed;
    }
    if (session->dsWiFi.socket >= 0) {
        struct RBDSWiFi *wifi = &session->dsWiFi;
        if (!wifi->callbacks.start) {
            set_error(session, "当前 melonDS 内核没有提供 DS 本地无线通信接口。");
            goto failed;
        }
        wifi->started = true;
        wifi->callbacks.start(wifi->player, ds_wifi_send, ds_wifi_receive);
    }
    session->core.set_controller_port_device(0, RETRO_DEVICE_JOYPAD);
    if (link != RB_LINK_NONE) {
        session->core.set_controller_port_device(1, RETRO_DEVICE_JOYPAD);
    }
    session->core.get_system_av_info(&session->av);
    if (gameBoyModel && session->av.geometry.base_width == 240 && session->av.geometry.base_height == 160) {
        set_error(session, "Game Boy 主机模式适用于 GB 和 GBC 游戏。");
        goto failed;
    }
#ifdef HANDHELD_NATIVE_VULKAN
    if (session->vk) {
        if (!session->hardwareRequested || !rb_vk_initialize(session->vk)) {
            const char *reason = rb_vk_error(session->vk);
            set_error(session, "%s", reason && *reason ? reason : "无法初始化 3DS 的 Vulkan 渲染器。");
            goto failed;
        }
        session->hardwareReady = true;
        session->hardware.context_reset();
        if (!session->hardwareRequested || session->failed || session->shutdown) {
            if (!session->error[0]) {
                set_error(session, "%s", session->diagnostic[0] ? session->diagnostic : "3DS 的 Vulkan 内核无法启动游戏。");
            }
            goto failed;
        }
    }
#endif
#ifdef HANDHELD_NATIVE_OPENGL
    if (dsResolution > 1) {
        if (!session->hardwareRequested || !session->gl) {
            if (!session->error[0]) set_error(session, "DS 内核未能启用 OpenGL 高清渲染。");
            goto failed;
        }
        void *previous;
        if (!enter_core_graphics(session, &previous)) goto failed;
        if (get_gl_framebuffer() && !session->failed) {
            session->hardwareReady = true;
            session->hardware.context_reset();
        }
        leave_core_graphics(session, previous);
        if (!session->hardwareReady || !session->hardwareRequested || session->failed || session->shutdown) {
            if (!session->error[0]) {
                set_error(session, "%s", session->diagnostic[0] ? session->diagnostic : "无法初始化 DS 的 OpenGL 渲染器。");
            }
            goto failed;
        }
    }
#endif
    session->cheatFormat = cheat_format(session, info.library_name);
    initialize_mgba_rtc(session, info.library_name);
    callingSession = NULL;
    return session;

failed:
    copy_error(error, errorCapacity, session->error);
    rb_destroy(session);
    return NULL;
}

RBSession *rb_create(const char *corePath, const char *romPath,
                     const char *systemDirectory, const char *saveDirectory,
                     char *error, size_t errorCapacity) {
    return create_session(corePath, romPath, NULL, NULL, RB_LINK_NONE,
                          systemDirectory, saveDirectory, false, RB_DS_BOOT_DEFAULT, 1, NULL, NULL, error, errorCapacity);
}

RBSession *rb_create_game_boy(const char *corePath, const char *romPath,
                              const char *systemDirectory, const char *saveDirectory,
                              const char *model, bool border, char *error, size_t errorCapacity) {
    if (!model || (strcmp(model, "Game Boy") != 0 && strcmp(model, "Game Boy Color") != 0 &&
                   strcmp(model, "Super Game Boy") != 0)) {
        copy_error(error, errorCapacity, "请选择有效的 Game Boy 主机模式。");
        return NULL;
    }
    const struct RBLaunchOptions config = {
        .gameBoyModel = model,
        .gameBoyBorder = border && strcmp(model, "Super Game Boy") == 0,
    };
    return create_session(corePath, romPath, NULL, NULL, RB_LINK_NONE, systemDirectory, saveDirectory,
                          false, RB_DS_BOOT_DEFAULT, 1, NULL, &config, error, errorCapacity);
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
    if (!vulkanLibraryPath || !vulkanLibraryPath[0] || resolution < 1 || resolution > 3) {
        copy_error(error, errorCapacity, "请为 3DS 选择有效的 Vulkan 分辨率和图形运行库。");
        return NULL;
    }
#ifdef HANDHELD_NATIVE_VULKAN
    const struct RB3DSVulkan config = {vulkanLibraryPath, resolution, replaceTextures, dumpTextures};
    return create_session(corePath, romPath, NULL, NULL, RB_LINK_NONE,
                          systemDirectory, saveDirectory, false, RB_DS_BOOT_DEFAULT, 1, &config, NULL, error, errorCapacity);
#else
    (void)corePath;
    (void)romPath;
    (void)systemDirectory;
    (void)saveDirectory;
    (void)replaceTextures;
    (void)dumpTextures;
    copy_error(error, errorCapacity, "此构建未包含 3DS 的 Vulkan 支持。");
    return NULL;
#endif
}

RBSession *rb_create_ds(const char *corePath, const char *ndsPath,
                        const char *gbaPath, const char *gbaSavePath,
                        const char *systemDirectory, const char *saveDirectory, bool interpreter,
                        char *error, size_t errorCapacity) {
    if (gbaSavePath && !gbaPath) {
        copy_error(error, errorCapacity, "A Game Boy Advance ROM is required for the Nintendo DS cartridge slot.");
        return NULL;
    }
    return create_session(corePath, ndsPath, gbaPath, gbaSavePath, RB_LINK_NONE,
                          systemDirectory, saveDirectory, interpreter, RB_DS_BOOT_DEFAULT, 1, NULL, NULL, error, errorCapacity);
}

RBSession *rb_create_ds_high_resolution(const char *corePath, const char *ndsPath,
                                         const char *gbaPath, const char *gbaSavePath,
                                         const char *systemDirectory, const char *saveDirectory, bool interpreter,
                                         unsigned resolution, char *error, size_t errorCapacity) {
    if (resolution < 2 || resolution > 4 || (gbaSavePath && !gbaPath)) {
        copy_error(error, errorCapacity, "请为 DS 高清渲染选择有效分辨率和卡带文件。");
        return NULL;
    }
#ifdef HANDHELD_NATIVE_OPENGL
    return create_session(corePath, ndsPath, gbaPath, gbaSavePath, RB_LINK_NONE,
                          systemDirectory, saveDirectory, interpreter, RB_DS_BOOT_DEFAULT, resolution, NULL, NULL, error, errorCapacity);
#else
    (void)corePath;
    (void)ndsPath;
    (void)systemDirectory;
    (void)saveDirectory;
    (void)interpreter;
    copy_error(error, errorCapacity, "此构建未包含 DS 的 OpenGL 支持。");
    return NULL;
#endif
}

RBSession *rb_create_ds_with_dns(const char *corePath, const char *ndsPath,
                                 const char *gbaPath, const char *gbaSavePath,
                                 const char *systemDirectory, const char *saveDirectory, bool interpreter,
                                 unsigned resolution, const char *dns, char *error, size_t errorCapacity) {
    if (!dns) {
        copy_error(error, errorCapacity, "请输入有效的 IPv4 DNS 地址。");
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
    if (gbaSavePath && !gbaPath) {
        copy_error(error, errorCapacity, "A Game Boy Advance ROM is required for the Nintendo DS cartridge slot.");
        return NULL;
    }
    if (resolution < 1 || resolution > 4) {
        copy_error(error, errorCapacity, "请选择有效的 DS 渲染分辨率。");
        return NULL;
    }
#ifndef HANDHELD_NATIVE_OPENGL
    if (resolution > 1) {
        copy_error(error, errorCapacity, "此构建未包含 DS 的 OpenGL 支持。");
        return NULL;
    }
#endif
    struct in_addr address;
    if (dns && (inet_pton(AF_INET, dns, &address) != 1 ||
        address.s_addr == htonl(INADDR_ANY) || address.s_addr == htonl(INADDR_BROADCAST))) {
        copy_error(error, errorCapacity, "请输入有效的 IPv4 DNS 地址。");
        return NULL;
    }
    if (!valid_ds_language(language)) {
        copy_error(error, errorCapacity, "请选择有效的 DS 系统语言。");
        return NULL;
    }
    const struct RBLaunchOptions options = {.dsDns = dns, .dsLanguage = language};
    return create_session(corePath, ndsPath, gbaPath, gbaSavePath, RB_LINK_NONE,
                          systemDirectory, saveDirectory, interpreter, RB_DS_BOOT_DEFAULT, resolution,
                          NULL, &options, error, errorCapacity);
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
    if (!valid_ds_language(language)) {
        copy_error(error, errorCapacity, "请选择有效的 DS 系统语言。");
        return NULL;
    }
    const enum RBDSBoot boot = firmwareReceiver ? RB_DS_BOOT_TRANSFER_RECEIVER : RB_DS_BOOT_TRANSFER_HOST;
    const struct RBLaunchOptions options = {.dsLanguage = language};
    return create_session(corePath, ndsPath, NULL, NULL, RB_LINK_NONE,
                          systemDirectory, saveDirectory, interpreter, boot, 1, NULL, &options, error, errorCapacity);
}

RBSession *rb_create_with_gba_slot(const char *corePath, const char *ndsPath,
                                  const char *gbaPath, const char *gbaSavePath,
                                  const char *systemDirectory, const char *saveDirectory,
                                  char *error, size_t errorCapacity) {
    if (!gbaPath) {
        copy_error(error, errorCapacity, "A Game Boy Advance ROM is required for the Nintendo DS cartridge slot.");
        return NULL;
    }
    return rb_create_ds(corePath, ndsPath, gbaPath, gbaSavePath,
                        systemDirectory, saveDirectory, false, error, errorCapacity);
}

RBSession *rb_create_with_gba_link(const char *corePath, const char *player1ROM,
                                  const char *player2ROM, const char *systemDirectory,
                                  const char *saveDirectory, char *error, size_t errorCapacity) {
    if (!player2ROM) {
        copy_error(error, errorCapacity, "Two Game Boy Advance ROMs are required for the link cable.");
        return NULL;
    }
    return create_session(corePath, player1ROM, player2ROM, NULL, RB_LINK_GBA,
                          systemDirectory, saveDirectory, false, RB_DS_BOOT_DEFAULT, 1, NULL, NULL, error, errorCapacity);
}

RBSession *rb_create_with_gba_wireless(const char *corePath, const char *player1ROM,
                                      const char *player2ROM, const char *systemDirectory,
                                      const char *saveDirectory, char *error, size_t errorCapacity) {
    if (!player2ROM) {
        copy_error(error, errorCapacity, "GBA 无线联机需要两份 Game Boy Advance 卡带文件。");
        return NULL;
    }
    return create_session(corePath, player1ROM, player2ROM, NULL, RB_LINK_GBA_WIRELESS,
                          systemDirectory, saveDirectory, false, RB_DS_BOOT_DEFAULT, 1, NULL, NULL, error, errorCapacity);
}

RBSession *rb_create_with_gb_link(const char *corePath, const char *player1ROM,
                                 const char *player2ROM, const char *systemDirectory,
                                 const char *saveDirectory, char *error, size_t errorCapacity) {
    if (!player2ROM) {
        copy_error(error, errorCapacity, "Two Game Boy or Game Boy Color ROMs are required for the link cable.");
        return NULL;
    }
    return create_session(corePath, player1ROM, player2ROM, NULL, RB_LINK_GB,
                          systemDirectory, saveDirectory, false, RB_DS_BOOT_DEFAULT, 1, NULL, NULL, error, errorCapacity);
}

RBSession *rb_create_with_gbc_infrared(const char *corePath, const char *player1ROM,
                                      const char *player2ROM, const char *systemDirectory,
                                      const char *saveDirectory, char *error, size_t errorCapacity) {
    if (!player2ROM) {
        copy_error(error, errorCapacity, "红外联机需要两份 Game Boy Color 卡带文件。");
        return NULL;
    }
    return create_session(corePath, player1ROM, player2ROM, NULL, RB_LINK_GBC_INFRARED,
                          systemDirectory, saveDirectory, false, RB_DS_BOOT_DEFAULT, 1, NULL, NULL, error, errorCapacity);
}

void rb_destroy(RBSession *session) {
    if (!session) {
        return;
    }
    void *previous;
    const bool graphicsActive = enter_core_graphics(session, &previous);
    callingSession = session;
    ds_wifi_close(session);
#if defined(HANDHELD_NATIVE_OPENGL) || defined(HANDHELD_NATIVE_VULKAN)
    if (graphicsActive && session->hardwareReady && session->hardwareRequested && session->hardware.context_destroy) {
        session->hardware.context_destroy();
    }
#endif
    if (session->loaded) {
        session->core.unload_game();
    }
    if (session->initialized) {
        session->core.deinit();
    }
#ifdef HANDHELD_NATIVE_VULKAN
    rb_vk_destroy(session->vk);
#endif
    if (session->library) {
        dlclose(session->library);
    }
    callingSession = NULL;
    if (graphicsActive) leave_core_graphics(session, previous);
#ifdef HANDHELD_NATIVE_OPENGL
    rb_gl_destroy(session->gl);
#endif
    for (size_t index = 0; index < sizeof(session->content) / sizeof(*session->content); index++) {
        if (session->content[index].data) {
            munmap((void *)session->content[index].data, session->content[index].size);
        }
    }
    for (size_t index = 0; index < session->optionCount; index++) {
        free(session->options[index].key);
        free(session->options[index].value);
    }
    free(session->pixels);
    free(session->samples);
    free(session->microphone.clip);
    while (session->printerCount) rb_consume_game_boy_printer_strip(session);
    free(session->romPath);
    free(session->secondaryROMPath);
    free(session->gbaSavePath);
    free(session->corePath);
    free(session->systemDirectory);
    free(session->saveDirectory);
    free(session);
    atomic_store(&sessionAllocated, false);
}

const char *rb_error(const RBSession *session) {
    return session ? session->error : "No active session.";
}

const char *rb_library_version(const RBSession *session) {
    return session && session->libraryVersion ? session->libraryVersion : "";
}

bool rb_snapshots_supported(const RBSession *session) {
    return session && session->loaded && session->snapshotsSupported;
}

bool rb_cheats_supported(const RBSession *session) {
    return session && session->loaded && !session->failed && !session->shutdown && session->cheatFormat != RB_CHEAT_NONE;
}

static const char cheatSeparators[] = " \t\r\n\v\f+";
static const char cheatHexDigits[] = "0123456789abcdefABCDEF";

static bool valid_gb_cheat(const char *start, size_t length) {
    if (length == 8) {
        return strspn(start, cheatHexDigits) == 8;
    }
    if (length != 7 && length != 11) {
        return false;
    }
    return strspn(start, cheatHexDigits) == 3 && start[3] == '-' &&
           strspn(start + 4, cheatHexDigits) == 3 &&
           (length == 7 || (start[7] == '-' && strspn(start + 8, cheatHexDigits) == 3));
}

static bool normalize_cheat(const RBSession *session, const char *code, char *normalized) {
    if (!code || strnlen(code, RB_MAX_CHEAT_LENGTH + 1) > RB_MAX_CHEAT_LENGTH) {
        return false;
    }
    const bool gateway = session->cheatFormat == RB_CHEAT_3DS;
    char *output = normalized;
    code += strspn(code, cheatSeparators);
    while (*code) {
        if (output != normalized) {
            *output++ = gateway ? '\n' : '+';
        }
        size_t length = strcspn(code, cheatSeparators);
        if (session->cheatFormat == RB_CHEAT_GB) {
            if (!valid_gb_cheat(code, length)) {
                return false;
            }
            memcpy(output, code, length);
            output += length;
            code += length;
        } else {
            if (length < 8 || strspn(code, cheatHexDigits) != length) {
                return false;
            }
            const char *value = code + 8;
            size_t valueLength = length - 8;
            if (!valueLength) {
                value += strspn(value, cheatSeparators);
                valueLength = strcspn(value, cheatSeparators);
                if (strspn(value, cheatHexDigits) != valueLength) {
                    return false;
                }
            }
            if (valueLength != 8 && (session->cheatFormat != RB_CHEAT_GBA || valueLength != 4)) {
                return false;
            }
            memcpy(output, code, 8);
            output += 8;
            *output++ = ' ';
            memcpy(output, value, valueLength);
            output += valueLength;
            code = value + valueLength;
        }
        code += strspn(code, cheatSeparators);
    }
    *output = '\0';
    return output != normalized && (!gateway || session->core.azahar_valid_cheat(normalized));
}

bool rb_cheat_code_is_valid(const RBSession *session, const char *code) {
    char normalized[RB_NORMALIZED_CHEAT_CAPACITY];
    return rb_cheats_supported(session) && normalize_cheat(session, code, normalized);
}

bool rb_clear_cheats(RBSession *session) {
    if (!rb_cheats_supported(session)) {
        return false;
    }
    callingSession = session;
    session->core.cheat_reset();
    callingSession = NULL;
    return true;
}

bool rb_set_cheat(RBSession *session, unsigned index, bool enabled, const char *code) {
    if (!rb_cheats_supported(session)) {
        return false;
    }
    char normalized[RB_NORMALIZED_CHEAT_CAPACITY];
    const bool remove = !enabled && session->cheatFormat == RB_CHEAT_3DS;
    if (!remove && ((!enabled && session->cheatFormat != RB_CHEAT_DS) || !normalize_cheat(session, code, normalized))) {
        return false;
    }
    callingSession = session;
    session->core.cheat_set(index, enabled, remove ? NULL : normalized);
    callingSession = NULL;
    return true;
}

bool rb_run(RBSession *session) {
    if (!session || !session->loaded || session->failed || session->shutdown) {
        return false;
    }
    void *previous;
    if (!enter_core_graphics(session, &previous)) return false;
    session->audioFrames = 0;
    session->preparedStateSize = 0;
    callingSession = session;
    if (session->frameTime.callback) {
        const retro_usec_t duration = (retro_usec_t)(1000000.0 / rb_fps(session));
        session->frameTime.callback(duration);
    }
    session->core.run();
    callingSession = NULL;
    leave_core_graphics(session, previous);
#ifdef HANDHELD_NATIVE_OPENGL
    if (session->dsResolution > 1 && !session->hardwareRequested && !session->shutdown) {
        if (!session->error[0]) set_error(session, "DS 的 OpenGL 渲染已中断。可使用原始分辨率重新启动。");
        session->failed = true;
    }
#endif
#ifdef HANDHELD_NATIVE_VULKAN
    if (session->vk && !session->hardwareRequested && !session->shutdown) {
        if (!session->error[0]) set_error(session, "3DS 的 Vulkan 渲染已中断。可使用原始模式重新启动。");
        session->failed = true;
    }
#endif
    if (session->shutdown && !session->error[0]) {
        set_error(session, "%s", session->diagnostic[0] ? session->diagnostic : "The emulation core stopped the game.");
    }
    return !session->failed && !session->shutdown;
}

void rb_reset(RBSession *session) {
    if (!session || !session->loaded) {
        return;
    }
    void *previous;
    if (!enter_core_graphics(session, &previous)) return;
    rb_set_microphone_pressed(session, false);
    session->preparedStateSize = 0;
    callingSession = session;
    session->core.reset();
    callingSession = NULL;
    leave_core_graphics(session, previous);
    session->audioFrames = 0;
}

unsigned rb_microphone_rate(const RBSession *session) {
    return session && session->loaded && session->microphone.open ? RB_DS_MIC_RATE : 0;
}

bool rb_set_microphone_clip(RBSession *session, const int16_t *samples, size_t count) {
    if (!rb_microphone_rate(session) || count > RB_DS_MIC_MAX_SAMPLES || (count && !samples)) {
        return false;
    }
    int16_t *replacement = NULL;
    if (count) {
        replacement = malloc(count * sizeof(*replacement));
        if (!replacement) {
            return false;
        }
        memcpy(replacement, samples, count * sizeof(*replacement));
    }
    free(session->microphone.clip);
    session->microphone.clip = replacement;
    session->microphone.clipLength = count;
    session->microphone.offset = 0;
    return true;
}

void rb_set_microphone_pressed(RBSession *session, bool pressed) {
    if (rb_microphone_rate(session)) {
        session->microphone.pressed = pressed;
    }
}

bool rb_set_microphone_live(RBSession *session, bool enabled) {
    if (!rb_microphone_rate(session)) {
        return false;
    }
    retro_microphone_t *mic = &session->microphone;
    if (mic->live != enabled) {
        mic->live = enabled;
        mic->liveCount = 0;
        mic->pressed = false;
    }
    return true;
}

bool rb_push_microphone_live(RBSession *session, const int16_t *samples, size_t count) {
    if (!rb_microphone_rate(session) || !session->microphone.live || !samples || !count || count > RB_DS_MIC_MAX_SAMPLES) {
        return false;
    }
    retro_microphone_t *mic = &session->microphone;
    if (count > RB_DS_MIC_LIVE_CAPACITY) {
        samples += count - RB_DS_MIC_LIVE_CAPACITY;
        count = RB_DS_MIC_LIVE_CAPACITY;
    }
    const size_t freeCount = RB_DS_MIC_LIVE_CAPACITY - mic->liveCount;
    if (count > freeCount) {
        const size_t discard = count - freeCount;
        mic->liveCount -= discard;
        memmove(mic->liveSamples, mic->liveSamples + discard, mic->liveCount * sizeof(*samples));
    }
    memcpy(mic->liveSamples + mic->liveCount, samples, count * sizeof(*samples));
    mic->liveCount += count;
    return true;
}

bool rb_set_ds_host_clock(RBSession *session, bool enabled) {
    if (!session || !session->loaded || !session->core.melonds_set_host_clock) return false;
    callingSession = session;
    const bool result = session->core.melonds_set_host_clock(enabled);
    callingSession = NULL;
    return result;
}

bool rb_game_boy_printer_supported(const RBSession *session) {
    return session && session->loaded && session->link == RB_LINK_NONE && session->core.studio_set_gb_printer;
}

bool rb_set_game_boy_printer(RBSession *session, bool connected) {
    if (!rb_game_boy_printer_supported(session)) return false;
    callingSession = session;
    const bool result = session->core.studio_set_gb_printer(connected ? receive_printer_strip : NULL);
    callingSession = NULL;
    return result;
}

RBPrinterStrip rb_game_boy_printer_strip(const RBSession *session) {
    return session && session->printerCount ? session->printerQueue[session->printerHead] : (RBPrinterStrip){0};
}

void rb_consume_game_boy_printer_strip(RBSession *session) {
    if (!session || !session->printerCount) return;
    free((void *)session->printerQueue[session->printerHead].pixels);
    session->printerQueue[session->printerHead] = (RBPrinterStrip){0};
    session->printerHead = (session->printerHead + 1) % RB_PRINTER_PENDING;
    --session->printerCount;
}

int rb_ereader_pending(RBSession *session, unsigned player) {
    if (!session || !session->loaded || !session->core.studio_ereader_pending ||
        player >= (session->link == RB_LINK_NONE ? 1U : 2U)) {
        return -1;
    }
    callingSession = session;
    const int result = session->core.studio_ereader_pending(player);
    callingSession = NULL;
    return result;
}

bool rb_ereader_queue(RBSession *session, unsigned player, const uint8_t *bytes, size_t byteCount,
                      const size_t *stripSizes, size_t stripCount) {
    if (!bytes || !byteCount || !stripSizes || !stripCount || rb_ereader_pending(session, player) < 0 ||
        !session->core.studio_ereader_queue) {
        return false;
    }
    callingSession = session;
    const bool result = session->core.studio_ereader_queue(player, bytes, byteCount, stripSizes, stripCount);
    callingSession = NULL;
    return result;
}

bool rb_3ds_camera_supported(const RBSession *session) {
    return session && session->loaded && session->core.studio_set_3ds_camera_frame;
}

bool rb_3ds_motion_supported(const RBSession *session) {
    return session && session->loaded && session->threeDSMotionContract;
}

bool rb_set_3ds_motion(RBSession *session, RB3DSMotion motion) {
    if (!rb_3ds_motion_supported(session) ||
        !isfinite(motion.accelerationX) || !isfinite(motion.accelerationY) || !isfinite(motion.accelerationZ) ||
        !isfinite(motion.angularX) || !isfinite(motion.angularY) || !isfinite(motion.angularZ)) return false;
    session->motion[RETRO_SENSOR_ACCELEROMETER_X] = motion.accelerationX;
    session->motion[RETRO_SENSOR_ACCELEROMETER_Y] = motion.accelerationY;
    session->motion[RETRO_SENSOR_ACCELEROMETER_Z] = motion.accelerationZ;
    session->motion[RETRO_SENSOR_GYROSCOPE_X] = motion.angularX;
    session->motion[RETRO_SENSOR_GYROSCOPE_Y] = motion.angularY;
    session->motion[RETRO_SENSOR_GYROSCOPE_Z] = motion.angularZ;
    return true;
}

bool rb_set_3ds_camera_frame(RBSession *session, const uint8_t *rgba, unsigned width,
                             unsigned height, size_t stride) {
    enum { maxDimension = 4096, maxCameraPixels = 4194304 };
    if (!rb_3ds_camera_supported(session) ||
        (rgba && (!width || !height || width > maxDimension || height > maxDimension ||
                  (size_t)width * height > maxCameraPixels ||
                  stride < (size_t)width * 4 || stride > maxDimension * 4)) ||
        (!rgba && (width || height || stride))) {
        return false;
    }
    callingSession = session;
    const bool result = session->core.studio_set_3ds_camera_frame(rgba, width, height, stride);
    if (result) session->preparedStateSize = 0;
    callingSession = NULL;
    return result;
}

bool rb_3ds_stereo_supported(const RBSession *session) {
    return session && session->loaded && session->threeDSStereoSupported;
}

bool rb_set_3ds_stereo(RBSession *session, RB3DSStereoMode mode, unsigned depth) {
    if (!rb_3ds_stereo_supported(session) || mode < RB_3DS_STEREO_OFF || mode > RB_3DS_STEREO_SIDE_BY_SIDE ||
        depth > 100 || depth % 10 != 0) {
        return false;
    }
    session->threeDSStereoMode = mode;
    snprintf(session->threeDSStereoDepth, sizeof(session->threeDSStereoDepth), "%u", depth);
    session->optionsChanged = true;
    session->preparedStateSize = 0;
    return true;
}

void rb_set_input(RBSession *session, uint16_t buttons, int16_t pointerX, int16_t pointerY, bool pointerDown) {
    if (session) {
        session->buttons = buttons;
        session->pointerX = pointerX;
        session->pointerY = pointerY;
        session->pointerDown = pointerDown;
    }
}

void rb_set_second_input(RBSession *session, uint16_t buttons) {
    if (session && session->link != RB_LINK_NONE) {
        session->secondButtons = buttons;
    }
}

void rb_set_analog(RBSession *session, int16_t leftX, int16_t leftY, int16_t rightX, int16_t rightY) {
    if (session) {
        session->leftX = leftX;
        session->leftY = leftY;
        session->rightX = rightX;
        session->rightY = rightY;
    }
}

void rb_set_ds_layout(RBSession *session, bool horizontal) {
    if (session && session->horizontal != horizontal) {
        session->horizontal = horizontal;
        session->optionsChanged = true;
    }
}

void rb_set_fast_forward(RBSession *session, bool enabled) {
    if (session) {
        session->fastForward = enabled && session->dsWiFi.socket < 0;
    }
}

RBFrame rb_frame(const RBSession *session) {
    return session ? session->video : (RBFrame){0};
}

RBAudio rb_audio(const RBSession *session) {
    return session ? (RBAudio){session->samples, session->audioFrames, session->av.timing.sample_rate} : (RBAudio){0};
}

double rb_fps(const RBSession *session) {
    const double fps = session ? session->av.timing.fps : 0;
    return isfinite(fps) && fps >= 1.0 ? fps : 60.0;
}

double rb_aspect_ratio(const RBSession *session) {
    if (!session) {
        return 0;
    }
    const double aspect = session->av.geometry.aspect_ratio;
    if (isfinite(aspect) && aspect > 0) {
        return aspect;
    }
    return session->video.height ? (double)session->video.width / session->video.height : 0;
}

size_t rb_state_size(RBSession *session) {
    if (!session || !session->loaded || !session->snapshotsSupported) {
        return 0;
    }
    if (session->stateSizePreparesSnapshot && session->preparedStateSize) {
        return session->preparedStateSize;
    }
    void *previous;
    if (!enter_core_graphics(session, &previous)) return 0;
    callingSession = session;
    const size_t size = session->core.serialize_size();
    callingSession = NULL;
    leave_core_graphics(session, previous);
    if (session->stateSizePreparesSnapshot) {
        session->preparedStateSize = size;
    }
    return size;
}

bool rb_save_state(RBSession *session, void *buffer, size_t size) {
    if (!session || !session->loaded || !session->snapshotsSupported || !buffer || !size) {
        return false;
    }
    const size_t required = rb_state_size(session);
    if (!required || size < required) {
        return false;
    }
    void *previous;
    if (!enter_core_graphics(session, &previous)) return false;
    callingSession = session;
    const bool result = session->core.serialize(buffer, size);
    callingSession = NULL;
    leave_core_graphics(session, previous);
    session->preparedStateSize = 0;
    return result;
}

bool rb_load_state(RBSession *session, const void *buffer, size_t size) {
    if (!session || !session->loaded || !session->snapshotsSupported || !buffer || !size) {
        return false;
    }
    void *previous;
    if (!enter_core_graphics(session, &previous)) return false;
    session->preparedStateSize = 0;
    callingSession = session;
    const bool result = session->core.unserialize(buffer, size);
    callingSession = NULL;
    leave_core_graphics(session, previous);
    session->audioFrames = 0;
    return result;
}

static bool core_memory_id(RBSession *session, unsigned id, unsigned *coreID) {
    if (!session || !session->loaded) {
        return false;
    }
    /* SameBoy assigns separate subsystem IDs for both carts. Its RTC IDs are
     * implemented even though the subsystem advertises only the SRAM entries. */
    if (is_game_boy_pair(session->link)) {
        static const unsigned sameBoyMemoryIDs[] = {0x100, 0x201, 0, 0x300, 0x401};
        if (id >= sizeof(sameBoyMemoryIDs) / sizeof(sameBoyMemoryIDs[0]) || !sameBoyMemoryIDs[id]) {
            return false;
        }
        *coreID = sameBoyMemoryIDs[id];
        return true;
    }
    if (id <= RETRO_MEMORY_SYSTEM_RAM) {
        *coreID = id;
        return true;
    }
    if (id == 3 && session->hasSecondSaveMemory) {
        *coreID = session->secondSaveMemory;
        return true;
    }
    return false;
}

size_t rb_memory_size(RBSession *session, unsigned id) {
    unsigned coreID;
    if (!core_memory_id(session, id, &coreID)) {
        return 0;
    }
    callingSession = session;
    const size_t size = session->core.get_memory_size(coreID);
    const void *memory = size > 0 ? session->core.get_memory_data(coreID) : NULL;
    callingSession = NULL;
    return memory ? size : 0;
}

bool rb_read_memory(RBSession *session, unsigned id, void *buffer, size_t size) {
    unsigned coreID;
    if (!buffer || !size || !core_memory_id(session, id, &coreID) || size != rb_memory_size(session, id)) {
        return false;
    }
    callingSession = session;
    const void *memory = session->core.get_memory_data(coreID);
    if (memory) {
        memcpy(buffer, memory, size);
    }
    callingSession = NULL;
    return memory != NULL;
}

bool rb_write_memory(RBSession *session, unsigned id, const void *buffer, size_t size) {
    unsigned coreID;
    if (id == RETRO_MEMORY_SYSTEM_RAM || !buffer || !size ||
        !core_memory_id(session, id, &coreID) || size != rb_memory_size(session, id)) {
        return false;
    }
    callingSession = session;
    void *memory = session->core.get_memory_data(coreID);
    if (memory) {
        memcpy(memory, buffer, size);
        session->preparedStateSize = 0;
    }
    callingSession = NULL;
    return memory != NULL;
}

bool rb_load_gba_rtc(RBSession *session, const uint8_t *bytes, size_t size) {
    return rb_load_gba_rtc_for_player(session, 0, bytes, size);
}

bool rb_load_gba_rtc_for_player(RBSession *session, unsigned player, const uint8_t *bytes, size_t size) {
    if (!session || !session->loaded || player > 1) {
        return false;
    }
    callingSession = session;
    bool loaded = false;
    if (is_game_boy_advance_pair(session->link) && session->core.mgba_load_gba_link_rtc) {
        loaded = session->core.mgba_load_gba_link_rtc(player, bytes, size);
    } else if (player == 0 && session->core.mgba_load_gba_rtc) {
        loaded = session->core.mgba_load_gba_rtc(bytes, size);
    }
    if (loaded) {
        session->preparedStateSize = 0;
    }
    callingSession = NULL;
    return loaded;
}

bool rb_save_gba_rtc(RBSession *session, void *bytes, size_t size) {
    return rb_save_gba_rtc_for_player(session, 0, bytes, size);
}

bool rb_save_gba_rtc_for_player(RBSession *session, unsigned player, void *bytes, size_t size) {
    if (!session || !session->loaded || player > 1 || !bytes) {
        return false;
    }
    callingSession = session;
    bool saved = false;
    if (is_game_boy_advance_pair(session->link) && session->core.mgba_save_gba_link_rtc) {
        saved = session->core.mgba_save_gba_link_rtc(player, bytes, size);
    } else if (player == 0 && session->core.mgba_save_gba_rtc) {
        saved = session->core.mgba_save_gba_rtc(bytes, size);
    }
    callingSession = NULL;
    return saved;
}
