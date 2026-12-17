// SPDX-License-Identifier: CC0-1.0
#include <arpa/inet.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <switch.h>
#include <unistd.h>

#ifndef HANDHELD_FIXTURE_VERSION
#define HANDHELD_FIXTURE_VERSION "1.0.0"
#endif

enum Role { EXIT, HOST, CLIENT };
static bool show_console;

static void report(const char *text)
{
    char line[128];
    int written = snprintf(line, sizeof(line), "%s\n", text);
    if (written > 0 && (size_t)written < sizeof(line)) {
        svcOutputDebugString(line, (size_t)written);
    }
    if (show_console) {
        puts(text);
        consoleUpdate(NULL);
    }
}

static bool checked(Result result, const char *operation)
{
    if (R_SUCCEEDED(result)) return true;
    char message[80];
    snprintf(message, sizeof(message), "%s failed 0x%08x", operation, result);
    report(message);
    return false;
}

static bool read_orchard(void)
{
    Service aoc;
    if (R_FAILED(smGetService(&aoc, "aoc:u"))) return false;
    u32 count = 0;
    u64 process = 0;
    Result result = serviceDispatchInOut(&aoc, 2, process, count, .in_send_pid = true);
    u32 returned = 0;
    u32 indexes[4] = {0};
    if (R_SUCCEEDED(result) && count == 1) {
        struct { u32 offset, count; u64 process; } query = {0, 1, 0};
        result = serviceDispatchInOut(&aoc, 3, query, returned, .in_send_pid = true,
            .buffer_attrs = {SfBufferAttr_Out | SfBufferAttr_HipcMapAlias},
            .buffers = {{indexes, sizeof(indexes)}});
    }
    serviceClose(&aoc);
    if (R_FAILED(result) || returned != 1 || indexes[0] != 1 ||
        R_FAILED(romfsMountFromDataArchive(0x0100000012ab9001ULL, NcmStorageId_None, "orchard"))) {
        return false;
    }
    FILE *file = fopen("orchard:/fixture.txt", "r");
    char contents[32];
    bool matches = file != NULL && fgets(contents, sizeof(contents), file) != NULL &&
                   strcmp(contents, "Original Orchard DLC\n") == 0 && fgetc(file) == EOF && !ferror(file);
    if (file != NULL) fclose(file);
    romfsUnmount("orchard");
    return matches;
}

static enum Role test_role(void)
{
    // The headless test supplies this file in each isolated virtual SD card.
    FILE *file = fopen("sdmc:/studio-ldn-role.txt", "r");
    if (file == NULL && R_SUCCEEDED(fsdevMountSdmc())) {
        file = fopen("sdmc:/studio-ldn-role.txt", "r");
    }
    if (file == NULL) return EXIT;
    int role = fgetc(file);
    fclose(file);
    if (role == 'H') return HOST;
    if (role == 'C') return CLIENT;
    return EXIT;
}

static enum Role pick_role(PadState *pad)
{
    report("Join the Eden room first.");
    report("A: create host | B: connect client");
    while (appletMainLoop()) {
        padUpdate(pad);
        u64 buttons = padGetButtonsDown(pad);
        if (buttons & HidNpadButton_A) return HOST;
        if (buttons & HidNpadButton_B) return CLIENT;
        if (buttons & HidNpadButton_Plus) break;
        svcSleepThread(10000000);
    }
    return EXIT;
}

static bool start_network(enum Role role)
{
    LdnSecurityConfig security = {
        .security_mode = LdnSecurityMode_Product,
        .passphrase_size = 16,
        .passphrase = "Studio-test-only",
    };
    LdnUserConfig player = {0};
    strcpy(player.user_name, role == HOST ? "StudioHost" : "StudioPeer");
    LdnNetworkConfig network = {.intent_id = {.local_communication_id = -1, .scene_id = 0x7454},
                                .node_count_max = 2};
    if (role == HOST) {
        if (!checked(ldnOpenAccessPoint(), "Open host") ||
            !checked(ldnCreateNetwork(&security, &player, &network), "Create network")) return false;
        report("Created the LDN network.");
        return true;
    }
    if (!checked(ldnOpenStation(), "Open client")) return false;
    report("Scanning for the LDN host.");
    LdnScanFilter filter = {.network_id.intent_id = network.intent_id, .flags = LdnScanFilterFlag_IntentId};
    LdnNetworkInfo match = {0};
    for (int attempt = 0; attempt < 20; attempt++) {
        s32 count = 0;
        if (R_SUCCEEDED(ldnScan(0, &filter, &match, 1, &count)) && count == 1 &&
            R_SUCCEEDED(ldnConnect(&security, &player, 0, 0, &match))) {
            report("Connected to the LDN host.");
            return true;
        }
        svcSleepThread(500000000L);
    }
    report("No LDN host connected.");
    return false;
}

static bool exchange(enum Role role, bool orchard)
{
    const char *local = role == HOST ? "host" : "client";
    const char *peer = role == HOST ? "client" : "host";
    const char *peer_name = role == HOST ? "StudioPeer" : "StudioHost";
    char outgoing[48];
    char expected[48];
    snprintf(outgoing, sizeof(outgoing), "%s " HANDHELD_FIXTURE_VERSION " Orchard %s", local, orchard ? "read" : "off");
    snprintf(expected, sizeof(expected), "%s " HANDHELD_FIXTURE_VERSION " Orchard %s", peer, orchard ? "read" : "off");
    struct sockaddr_in own = {.sin_family = AF_INET, .sin_port = htons(27454)};
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) { report("Cannot open a UDP socket."); return false; }
    if (bind(fd, (struct sockaddr *)&own, sizeof(own)) < 0) {
        report("Cannot bind the UDP socket.");
        close(fd);
        return false;
    }
    int first_receipt = -1;
    for (int tick = 0; tick < 280; tick++) {
        LdnNetworkInfo peers = {0};
        if (R_SUCCEEDED(ldnGetNetworkInfo(&peers))) {
            for (int slot = 0; slot < 2; slot++) {
                const LdnNodeInfo *node = &peers.nodes[slot];
                if (!node->is_connected || strcmp(node->user_name, peer_name) != 0) continue;
                struct sockaddr_in destination = own;
                destination.sin_addr.s_addr = htonl(node->ip_addr.addr);
                sendto(fd, outgoing, strlen(outgoing) + 1, 0, (struct sockaddr *)&destination, sizeof(destination));
            }
        }
        char data[48] = {0};
        struct sockaddr_in sender = {0};
        socklen_t sender_size = sizeof(sender);
        ssize_t bytes = recvfrom(fd, data, sizeof(data) - 1, MSG_DONTWAIT,
                                 (struct sockaddr *)&sender, &sender_size);
        if (first_receipt < 0 && bytes == (ssize_t)strlen(expected) + 1 && memcmp(data, expected, (size_t)bytes) == 0) {
            first_receipt = tick;
            char message[90];
            snprintf(message, sizeof(message), "%s verified %s", role == HOST ? "Host" : "Client", expected);
            report(message);
        }
        if (first_receipt >= 0 && tick - first_receipt >= 25) break;
        svcSleepThread(100000000L);
    }
    close(fd);
    return first_receipt >= 0;
}

int main(void)
{
    enum Role role = test_role();
    if (role == EXIT) {
        PrintConsole *console = consoleInit(NULL);
        show_console = console->consoleInitialised;
    }
    report("Switch wireless program " HANDHELD_FIXTURE_VERSION);
    bool orchard = read_orchard();
    report(orchard ? "Orchard DLC read" : "Orchard DLC off");
    padConfigureInput(1, HidNpadStyleSet_NpadStandard);
    PadState pad;
    padInitializeDefault(&pad);
    if (role == EXIT) role = pick_role(&pad);
    if (role != EXIT && checked(ldnInitialize(LdnServiceType_User), "Initialize LDN")) {
        if (checked(socketInitializeDefault(), "Initialize sockets")) {
            report(start_network(role) && exchange(role, orchard) ? "Wireless content PASS" : "Wireless content FAIL");
            socketExit();
        }
        ldnExit();
    }
    report("Plus: exit");
    while (role != EXIT && appletMainLoop()) {
        padUpdate(&pad);
        if (padGetButtonsDown(&pad) & HidNpadButton_Plus) break;
        svcSleepThread(30000000);
    }
    if (show_console) consoleExit(NULL);
    return 0;
}
