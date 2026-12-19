#ifndef RETRO_DS_WIFI_H
#define RETRO_DS_WIFI_H

#include "RetroBridge.h"
#include "vendor/libretro.h"
#include <sys/stat.h>
#include <sys/un.h>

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

RBDSLaunchReason rb_ds_wifi_open(struct RBDSWiFi *wifi, bool coreSupportsLocalLink, int *systemError);
void rb_ds_wifi_send(struct RBDSWiFi *wifi, const void *data, size_t length, uint16_t to);
void rb_ds_wifi_receive(struct RBDSWiFi *wifi);
void rb_ds_wifi_close(struct RBDSWiFi *wifi);

__attribute__((visibility("hidden"))) bool rb_session_prepare_ds_wifi(RBSession *session, bool coreSupportsLocalLink);
__attribute__((visibility("hidden"))) bool rb_session_start_ds_wifi(RBSession *session);

#endif
