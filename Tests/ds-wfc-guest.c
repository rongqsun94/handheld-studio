// SPDX-License-Identifier: CC0-1.0
#include <arpa/inet.h>
#include <dswifi9.h>
#include <nds.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <sys/socket.h>
#ifdef HHS_DNS_PROBE
#include <netdb.h>
#include <stdio.h>
#endif

enum {
    ProbeAddress = 0x023E0000,
    ProbeMagic = 0x31504357,
    Port = 46785,
    WaitingForWifi = 1,
    WaitingForAssociation = 2,
    WaitingForReply = 3,
    Passed = 4,
    InitFailed = 5,
    AssociationFailed = 6,
    SocketFailed = 7,
    ReplyFailed = 8,
#ifdef HHS_DNS_PROBE
    FirmwareFailed = 9,
    DnsFailed = 10,
    DnsTestPort = 46786,
#endif
};

struct Probe {
    uint32_t magic;
    uint32_t phase;
    uint32_t association;
    uint32_t address;
    uint32_t gateway;
    uint32_t nameserver;
#ifdef HHS_DNS_PROBE
    uint32_t primary_dns;
    uint32_t secondary_dns;
    uint32_t resolved_address;
#endif
};

static const char request[] = "HHS DS WFC request 3ed1";
static const char response[] = "HHS Mac WFC reply ed32";

#ifdef HHS_DNS_PROBE
struct udp_pcb;
struct pbuf;
extern int8_t __real_udp_sendto(struct udp_pcb *, struct pbuf *, const void *, uint16_t);

int8_t __wrap_udp_sendto(struct udp_pcb *pcb, struct pbuf *packet, const void *destination, uint16_t port)
{
    // Exercise the SDK resolver without requiring a privileged socket on the host.
    return __real_udp_sendto(pcb, packet, destination, port == 53 ? DnsTestPort : port);
}

static bool read_firmware_dns(uint32_t dns[2])
{
    uint16_t user_settings;
    if (readFirmware(0x20, &user_settings, sizeof(user_settings)) != 0) return false;
    const uint32_t user_offset = (uint32_t)user_settings << 3;
    if (user_offset < 0x400) return false;
    // AP slot 0 lies 0x400 bytes before user settings. Its two DNS addresses start at 0xC8.
    return readFirmware(user_offset - 0x400 + 0xc8, dns, 2 * sizeof(*dns)) == 0;
}

static void verify_dns(volatile struct Probe *probe, uint32_t subnet)
{
    uint32_t firmware_dns[2] = {0};
    if (read_firmware_dns(firmware_dns)) {
        probe->primary_dns = firmware_dns[0];
        probe->secondary_dns = firmware_dns[1];
    }
    const uint32_t resolver = inet_addr("10.64.0.1");
    if (probe->primary_dns != resolver || probe->secondary_dns != resolver) {
        probe->phase = FirmwareFailed;
        puts("WFC DNS firmware mismatch");
        return;
    }

    // BlocksDS uses the DNS from DHCP by default. Use the firmware DNS here, as WFC does.
    Wifi_SetIP(probe->address, probe->gateway, subnet, firmware_dns[0], firmware_dns[1]);
    const struct addrinfo hints = {.ai_family = AF_INET, .ai_socktype = SOCK_DGRAM};
    struct addrinfo *host = NULL;
    uint32_t answer = 0;
    if (getaddrinfo("handheld-wfc.test", NULL, &hints, &host) == 0 && host) {
        if (host->ai_family == AF_INET && host->ai_addr && host->ai_addrlen >= sizeof(struct sockaddr_in)) {
            answer = ((const struct sockaddr_in *)host->ai_addr)->sin_addr.s_addr;
        }
        freeaddrinfo(host);
    }
    probe->resolved_address = answer;
    if (answer == inet_addr("192.0.2.41")) {
        probe->phase = Passed;
        puts("WFC DNS PASS\n\n10.64.0.1\nhandheld-wfc.test\n192.0.2.41");
    } else {
        probe->phase = DnsFailed;
        puts("WFC DNS answer mismatch");
    }
}
#endif

static _Noreturn void wait_forever(void)
{
    for (;;) swiWaitForVBlank();
}

int main(void)
{
#ifdef HHS_DNS_PROBE
    consoleDemoInit();
    puts("Handheld Studio DNS test\n\nWaiting for DS network...\n");
    uint32_t subnet = 0;
#endif
    volatile struct Probe *probe = memUncached((void *)ProbeAddress);
    *probe = (struct Probe){.magic = ProbeMagic, .phase = WaitingForWifi};
    if (!Wifi_InitDefault(INIT_ONLY | WIFI_DS_MODE_ONLY)) {
        probe->phase = InitFailed;
        wait_forever();
    }

    Wifi_AutoConnect();
    probe->phase = WaitingForAssociation;
    for (int frame = 0; frame < 600; ++frame) {
        swiWaitForVBlank();
        probe->association = Wifi_AssocStatus();
        if (probe->association == ASSOCSTATUS_CANNOTCONNECT) break;
        if (probe->association == ASSOCSTATUS_ASSOCIATED) {
            struct in_addr gateway = {0}, mask = {0}, dns1 = {0}, dns2 = {0};
            const struct in_addr address = Wifi_GetIPInfo(&gateway, &mask, &dns1, &dns2);
            if (address.s_addr == INADDR_ANY || address.s_addr == INADDR_NONE) continue;
            probe->address = address.s_addr;
            probe->gateway = gateway.s_addr;
            probe->nameserver = dns1.s_addr;
#ifdef HHS_DNS_PROBE
            subnet = mask.s_addr;
#endif
            break;
        }
    }
    if (!probe->address || probe->gateway != inet_addr("10.64.0.1")) {
        probe->phase = AssociationFailed;
        wait_forever();
    }

    // The virtual router address maps to loopback on the host.
    const struct sockaddr_in host = {
        .sin_len = sizeof(struct sockaddr_in),
        .sin_family = AF_INET,
        .sin_port = htons(Port),
        .sin_addr.s_addr = probe->gateway,
    };
    const int fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (fd < 0) {
        probe->phase = SocketFailed;
        wait_forever();
    }

    probe->phase = WaitingForReply;
    for (int frame = 0; frame < 360; ++frame) {
        if (frame % 30 == 0)
            sendto(fd, request, sizeof(request) - 1, 0, (const struct sockaddr *)&host, sizeof(host));
        char reply[sizeof(response)];
        struct sockaddr_in sender = {0};
        socklen_t length = sizeof(sender);
        const int received = recvfrom(fd, reply, sizeof(reply), MSG_DONTWAIT, (struct sockaddr *)&sender, &length);
        if (received == sizeof(response) - 1 && memcmp(reply, response, sizeof(response) - 1) == 0
            && sender.sin_addr.s_addr == host.sin_addr.s_addr && sender.sin_port == host.sin_port) {
#ifdef HHS_DNS_PROBE
            closesocket(fd);
            verify_dns(probe, subnet);
#else
            probe->phase = Passed;
            closesocket(fd);
#endif
            wait_forever();
        }
        swiWaitForVBlank();
    }
    closesocket(fd);
    probe->phase = ReplyFailed;
    wait_forever();
}
