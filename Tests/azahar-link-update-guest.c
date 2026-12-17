// SPDX-License-Identifier: CC0-1.0
#include <3ds.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef HH_UPDATE_REVISION
#error Define the compiled update revision from 0 to 2.
#endif
#define STRING_VALUE(value) #value
#define STRING(value) STRING_VALUE(value)

enum { HOST = 1, CLIENT = 2, CHANNEL = 1 };
static const u32 wlan_id = 0x48485718;
static const u32 marker = 0x504C4848;
static const char passphrase[] = "Handheld Studio original wireless fixture";
static const char *const program = "Running UDS program 1.0." STRING(HH_UPDATE_REVISION);

typedef struct {
    u32 magic;
    u32 revision;
    u32 role;
    u32 value;
} LinkPacket;

static void report(const char *line) {
    printf("%s\n", line);
    svcOutputDebugString(line, (s32)strlen(line));
}

static bool check(Result result, const char *operation) {
    if (R_SUCCEEDED(result)) return true;
    char message[96];
    snprintf(message, sizeof(message), "%s failed: 0x%08lx", operation, (unsigned long)(u32)result);
    report(message);
    return false;
}

static void paint_bottom(void) {
    u16 width, height;
    u8 *pixel = gfxGetFramebuffer(GFX_BOTTOM, GFX_LEFT, &width, &height);
    for (size_t index = 0; index < (size_t)width * height; ++index) {
        *pixel++ = 32;
        *pixel++ = 48 + 64 * HH_UPDATE_REVISION;
        *pixel++ = 160;
    }
}

static int read_role(void) {
    // Test harnesses can set a role in an isolated virtual SD card. Ordinary launches wait for input.
    FILE *profile = fopen("sdmc:/handheld-uds-test-role.txt", "r");
    if (profile != NULL) {
        int role = fgetc(profile);
        fclose(profile);
        if (role == 'H') return HOST;
        if (role == 'C') return CLIENT;
    }
    while (aptMainLoop()) {
        hidScanInput();
        u32 buttons = hidKeysDown();
        if (buttons & KEY_A) return HOST;
        if (buttons & KEY_B) return CLIENT;
        if (buttons & KEY_START) return 0;
        gspWaitForVBlank();
    }
    return 0;
}

static bool start_host(udsBindContext *binding) {
    udsNetworkStruct network;
    udsGenerateDefaultNetworkStruct(&network, wlan_id, 0, 2);
    if (!check(udsCreateNetwork(&network, passphrase, sizeof(passphrase), binding,
                                CHANNEL, UDS_DEFAULT_RECVBUFSIZE), "Create network")) return false;
    const LinkPacket beacon = {marker, HH_UPDATE_REVISION, HOST, 0};
    if (!check(udsSetApplicationData(&beacon, sizeof(beacon)), "Set beacon")) {
        udsDestroyNetwork();
        udsUnbind(binding);
        return false;
    }
    report("Created UDS host network");
    return true;
}

static bool start_client(udsBindContext *binding) {
    enum { SCAN_BYTES = 0x4000 };
    u32 *buffer = calloc(1, SCAN_BYTES);
    if (buffer == NULL) return false;
    bool connected = false;
    report("Scanning for UDS host");
    for (unsigned attempt = 0; attempt < 30 && !connected && aptMainLoop(); ++attempt) {
        udsNetworkScanInfo *networks = NULL;
        size_t count = 0;
        memset(buffer, 0, SCAN_BYTES);
        Result result = udsScanBeacons(buffer, SCAN_BYTES, &networks, &count, wlan_id, 0, NULL, false);
        if (!check(result, "Scan")) break;
        for (size_t i = 0; i < count && !connected; ++i) {
            LinkPacket beacon;
            size_t size = 0;
            result = udsGetNetworkStructApplicationData(&networks[i].network, &beacon, sizeof(beacon), &size);
            if (R_FAILED(result) || size != sizeof(beacon) || beacon.magic != marker || beacon.role != HOST) continue;
            if (beacon.revision != HH_UPDATE_REVISION) {
                char message[64];
                snprintf(message, sizeof(message), "Host version mismatch: 1.0.%lu", (unsigned long)beacon.revision);
                report(message);
                continue;
            }
            result = udsConnectNetwork(&networks[i].network, passphrase, sizeof(passphrase), binding,
                                       UDS_BROADCAST_NETWORKNODEID, UDSCONTYPE_Client, CHANNEL, UDS_DEFAULT_RECVBUFSIZE);
            connected = check(result, "Connect");
        }
        free(networks);
    }
    free(buffer);
    if (connected) report("Connected to UDS host");
    return connected;
}

static void exchange(udsBindContext *binding, int role) {
    enum { HOST_WORD = 0x1000, CLIENT_WORD = 0x2000 };
    LinkPacket outgoing = {marker, HH_UPDATE_REVISION, (u32)role,
                           (u32)(role == HOST ? HOST_WORD : CLIENT_WORD) + HH_UPDATE_REVISION};
    bool reported = false;
    for (unsigned frame = 0; aptMainLoop(); ++frame) {
        hidScanInput();
        if (hidKeysDown() & KEY_START) break;
        if (frame % 12 == 0) {
            Result result = udsSendTo(UDS_BROADCAST_NETWORKNODEID, CHANNEL, UDS_SENDFLAG_Default,
                                      &outgoing, sizeof(outgoing));
            // libctru treats the temporary UDS send error as retryable.
            if (R_FAILED(result) && (u32)result != 0xC86113F0u) {
                check(result, "Send");
                break;
            }
        }
        LinkPacket received;
        size_t size = 0;
        u16 node = 0;
        if (!check(udsPullPacket(binding, &received, sizeof(received), &size, &node), "Receive")) break;
        const u32 peer_role = role == HOST ? CLIENT : HOST;
        const u32 peer_word = role == HOST ? CLIENT_WORD : HOST_WORD;
        if (!reported && size == sizeof(received) && received.magic == marker && received.role == peer_role &&
            received.revision == HH_UPDATE_REVISION && received.value == peer_word + HH_UPDATE_REVISION) {
            char message[96];
            snprintf(message, sizeof(message), "%s received 1.0.%u from %s",
                     role == HOST ? "Host" : "Client", HH_UPDATE_REVISION,
                     role == HOST ? "client" : "host");
            report(message);
            snprintf(message, sizeof(message), "Verified %zu bytes, word %04lx, node %u",
                     size, (unsigned long)received.value, (unsigned)node);
            report(message);
            reported = true;
        }
        gspWaitForVBlank();
    }
}

int main(void) {
    gfxInitDefault();
    consoleInit(GFX_TOP, NULL);
    gfxSetDoubleBuffering(GFX_BOTTOM, false);
    paint_bottom();
    gfxFlushBuffers();
    report("Handheld Studio - 3DS wireless update");
    report(program);
    report("Join the Azahar room first.");
    report("A: create host | B: connect client");
    report("START: exit");

    int role = read_role();
    if (role != 0 && check(udsInit(0x3000, NULL), "Initialize UDS")) {
        udsBindContext binding;
        bool online = role == HOST ? start_host(&binding) : start_client(&binding);
        if (online) {
            exchange(&binding, role);
            if (role == HOST) udsDestroyNetwork();
            else udsDisconnectNetwork();
            udsUnbind(&binding);
        } else {
            report("No UDS session");
            while (aptMainLoop()) {
                hidScanInput();
                if (hidKeysDown() & KEY_START) break;
                gspWaitForVBlank();
            }
        }
        udsExit();
    }
    gfxExit();
    return 0;
}
