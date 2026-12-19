#include "RetroDSWiFi.h"
#include "RetroSession.h"

#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#define RB_DS_WIFI_HEADER_SIZE 10U
#define RB_DS_WIFI_PACKET_SIZE (RB_DS_WIFI_HEADER_SIZE + 2048U)
#define RB_DS_WIFI_PEER_CHECK_NS 10000000U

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

static bool ds_wifi_room(struct RBDSWiFi *wifi, int *systemError) {
    const size_t localLength = (size_t)(ds_wifi_name(&wifi->local) - wifi->local.sun_path - 1);
    const size_t peerLength = (size_t)(ds_wifi_name(&wifi->peer) - wifi->peer.sun_path - 1);
    if (!localLength || localLength != peerLength || memcmp(wifi->local.sun_path, wifi->peer.sun_path, localLength)) {
        return false;
    }
    char room[sizeof(wifi->local.sun_path)] = {0};
    memcpy(room, wifi->local.sun_path, localLength);
    wifi->directory = open(room, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    struct stat info;
    if (wifi->directory < 0 || fstat(wifi->directory, &info) < 0) {
        *systemError = errno;
        return false;
    }
    return info.st_uid == geteuid() && (info.st_mode & 0777) == 0700;
}

RBDSLaunchReason rb_ds_wifi_open(struct RBDSWiFi *wifi, bool coreSupportsLocalLink, int *systemError) {
    *systemError = 0;
    const char *local = getenv("HANDHELD_DS_WIFI_LOCAL");
    const char *peer = getenv("HANDHELD_DS_WIFI_PEER");
    if (!local && !peer) {
        return RB_DS_LAUNCH_NONE;
    }
    // This transport can stop from inside the core's polling callback.
    if (!coreSupportsLocalLink) {
        return RB_DS_LAUNCH_WIFI_CORE_UNAVAILABLE;
    }
    const char *player = getenv("HANDHELD_DS_PLAYER");
    if (!player || (strcmp(player, "1") && strcmp(player, "2")) ||
        !ds_wifi_address(&wifi->local, local) || !ds_wifi_address(&wifi->peer, peer) ||
        strcmp(local, peer) == 0) {
        return RB_DS_LAUNCH_WIFI_ENDPOINTS_INVALID;
    }
    if (!ds_wifi_room(wifi, systemError)) {
        return RB_DS_LAUNCH_WIFI_ROOM_INVALID;
    }
    wifi->player = (uint16_t)(player[0] - '1');

    int fd = socket(AF_UNIX, SOCK_DGRAM, 0);
    if (fd < 0) {
        *systemError = errno;
        return RB_DS_LAUNCH_WIFI_SOCKET_FAILED;
    }
    // Darwin defaults to 2048 bytes per Unix datagram. The core adds a header to its Wi-Fi frame.
    const int sendBuffer = 4096;
    const int receiveBuffer = 256 * 1024;
    if (fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 ||
        setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &sendBuffer, sizeof(sendBuffer)) < 0 ||
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &receiveBuffer, sizeof(receiveBuffer)) < 0 ||
        bind(fd, (const struct sockaddr *)&wifi->local, wifi->local.sun_len) < 0) {
        *systemError = errno;
        close(fd);
        return RB_DS_LAUNCH_WIFI_BIND_FAILED;
    }
    wifi->socket = fd;
    if (fstatat(wifi->directory, ds_wifi_name(&wifi->local), &wifi->boundSocket, AT_SYMLINK_NOFOLLOW) < 0) {
        *systemError = errno;
        return RB_DS_LAUNCH_WIFI_VERIFY_FAILED;
    }
    if (!S_ISSOCK(wifi->boundSocket.st_mode)) {
        *systemError = ENOTSOCK;
        return RB_DS_LAUNCH_WIFI_VERIFY_FAILED;
    }
    return RB_DS_LAUNCH_NONE;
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

void rb_ds_wifi_send(struct RBDSWiFi *wifi, const void *data, size_t length, uint16_t to) {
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

void rb_ds_wifi_receive(struct RBDSWiFi *wifi) {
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

void rb_ds_wifi_close(struct RBDSWiFi *wifi) {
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

bool rb_session_prepare_ds_wifi(RBSession *session, bool coreSupportsLocalLink) {
    int systemError;
    const RBDSLaunchReason reason = rb_ds_wifi_open(&session->dsWiFi, coreSupportsLocalLink, &systemError);
    if (reason == RB_DS_LAUNCH_NONE) return true;

    session->dsLaunchDiagnostic.reason = reason;
    session->dsLaunchDiagnostic.systemError = systemError;
    /* Keep the legacy diagnostic for clients that do not request the structured result. */
    switch (reason) {
        case RB_DS_LAUNCH_WIFI_CORE_UNAVAILABLE:
            rb_session_set_error(session, "请使用 Handheld Studio 的 DS 联机内核。");
            break;
        case RB_DS_LAUNCH_WIFI_ENDPOINTS_INVALID:
            rb_session_set_error(session, "DS 本地无线需要两条独立的通信路径和玩家编号。");
            break;
        case RB_DS_LAUNCH_WIFI_ROOM_INVALID:
            rb_session_set_error(session, "DS 本地无线通信路径必须位于同一个仅当前用户可访问的目录。");
            break;
        case RB_DS_LAUNCH_WIFI_SOCKET_FAILED:
            rb_session_set_error(session, "无法打开 DS 本地无线通信：%s", strerror(systemError));
            break;
        case RB_DS_LAUNCH_WIFI_BIND_FAILED:
            rb_session_set_error(session, "无法绑定 DS 本地无线通信：%s", strerror(systemError));
            break;
        default:
            rb_session_set_error(session, "无法验证 DS 本地无线通信路径。");
            break;
    }
    return false;
}

static void RETRO_CALLCONV ds_wifi_send(int flags, const void *data, size_t length, uint16_t to) {
    // melonDS DS sends unsequenced datagrams with an immediate flush hint.
    (void)flags;
    RBSession *session = rb_session_calling();
    if (session) rb_ds_wifi_send(&session->dsWiFi, data, length, to);
}

static void RETRO_CALLCONV ds_wifi_receive(void) {
    RBSession *session = rb_session_calling();
    if (session) rb_ds_wifi_receive(&session->dsWiFi);
}

bool rb_session_start_ds_wifi(RBSession *session) {
    if (session->dsWiFi.socket >= 0) {
        struct RBDSWiFi *wifi = &session->dsWiFi;
        if (!wifi->callbacks.start) {
            rb_session_set_ds_error(session, RB_DS_LAUNCH_WIFI_INTERFACE_UNAVAILABLE, "当前 melonDS 内核没有提供 DS 本地无线通信接口。");
            return false;
        }
        wifi->started = true;
        wifi->callbacks.start(wifi->player, ds_wifi_send, ds_wifi_receive);
    }
    return true;
}
