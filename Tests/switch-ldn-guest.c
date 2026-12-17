#include <arpa/inet.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <switch.h>
#include <unistd.h>

#ifndef PROOF_HOST
#define PROOF_HOST 0
#endif

#ifndef PROOF_LIVE_SECONDS
#define PROOF_LIVE_SECONDS 0
#endif

static void trace(const char *stage, unsigned result) {
    char line[96];
    snprintf(line, sizeof(line), "StudioLDN %s 0x%x\n", stage, result);
    svcOutputDebugString(line, strlen(line));
#ifdef PROOF_SHOW_CONSOLE
    printf("%s: 0x%x\n", stage, result);
    consoleUpdate(NULL);
#endif
}

static Result start_network(void) {
    LdnSecurityConfig security = {
        .security_mode = LdnSecurityMode_Product,
        .passphrase_size = 16,
        .passphrase = "Studio-test-only",
    };
    LdnUserConfig player = {0};
    strcpy(player.user_name, PROOF_HOST ? "ProofHost" : "ProofPeer");
    LdnNetworkConfig network = {.intent_id = {.local_communication_id = -1, .scene_id = 0x7453},
                                .node_count_max = 2};
    if (PROOF_HOST) {
        Result rc = ldnOpenAccessPoint();
        trace("open-host", rc);
        if (R_FAILED(rc)) return rc;
        rc = ldnCreateNetwork(&security, &player, &network);
        trace("create", rc);
        return rc;
    }

    Result rc = ldnOpenStation();
    trace("open-peer", rc);
    if (R_FAILED(rc)) return rc;
    LdnScanFilter filter = {.network_id.intent_id = network.intent_id, .flags = LdnScanFilterFlag_IntentId};
    LdnNetworkInfo network_match = {0};
    for (int attempt = 0; attempt < 20; attempt++) {
        s32 count = 0;
        rc = ldnScan(0, &filter, &network_match, 1, &count);
        trace("scan-status", rc);
        if (R_SUCCEEDED(rc) && count == 1) {
            trace("found", count);
            rc = ldnConnect(&security, &player, 0, 0, &network_match);
            trace("connect", rc);
            if (R_SUCCEEDED(rc)) return rc;
        }
        svcSleepThread(500000000L);
    }
    return MAKERESULT(Module_Libnx, LibnxError_NotFound);
}

static bool exchange(void) {
    const char *outgoing = PROOF_HOST ? "host-alpha-416" : "peer-bravo-927";
    const char *expected = PROOF_HOST ? "peer-bravo-927" : "host-alpha-416";
    const char *other_name = PROOF_HOST ? "ProofPeer" : "ProofHost";
    struct sockaddr_in own = {.sin_family = AF_INET, .sin_port = htons(27453)};
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) {
        trace("socket-failed", 1);
        return false;
    }
    if (bind(fd, (struct sockaddr *)&own, sizeof(own)) < 0) {
        trace("bind-failed", 1);
        close(fd);
        return false;
    }
    bool received = false;
    for (int tick = 0; tick < 140; tick++) {
        LdnNetworkInfo peers = {0};
        if (R_SUCCEEDED(ldnGetNetworkInfo(&peers))) {
            for (int slot = 0; slot < 2; slot++) {
                const LdnNodeInfo *node = &peers.nodes[slot];
                if (!node->is_connected || strcmp(node->user_name, other_name) != 0) continue;
                struct sockaddr_in destination = own;
                destination.sin_addr.s_addr = htonl(node->ip_addr.addr);
                if (sendto(fd, outgoing, strlen(outgoing) + 1, 0,
                           (struct sockaddr *)&destination, sizeof(destination)) > 0 && tick % 10 == 0) {
                    trace("sent", 1);
                }
            }
        }
        char data[40] = {0};
        struct sockaddr_in sender = {0};
        socklen_t sender_size = sizeof(sender);
        ssize_t bytes = recvfrom(fd, data, sizeof(data) - 1, MSG_DONTWAIT,
                                 (struct sockaddr *)&sender, &sender_size);
        if (bytes == (ssize_t)strlen(expected) + 1 && strcmp(data, expected) == 0) {
            if (!received) trace(expected, 1);
            received = true;
        }
        if (received && tick > 110) break;
        svcSleepThread(100000000L);
    }
    close(fd);
    return received;
}

int main(void) {
#ifdef PROOF_SHOW_CONSOLE
    consoleInit(NULL);
    printf("Handheld Studio RyuLDN Diagnostic\n%s\n\n", PROOF_HOST ? "Host" : "Guest");
#endif
    Result rc = ldnInitialize(LdnServiceType_User);
    trace("init", rc);
    if (R_FAILED(rc)) return 1;
    rc = socketInitializeDefault();
    trace("sockets", rc);
    if (R_FAILED(rc)) return 1;
    rc = start_network();
    if (R_FAILED(rc)) return 1;
    bool success = exchange();
    trace(success ? "PASS" : "FAIL", 0);
    if (success && PROOF_LIVE_SECONDS > 0) svcSleepThread(PROOF_LIVE_SECONDS * 1000000000ULL);
    socketExit();
    ldnExit();
    return success ? 0 : 1;
}
