#include <algorithm>
#include <cstdio>
#include <cstring>
#include <ifaddrs.h>
#include <memory>
#include <net/if.h>
#include <netinet/in.h>
#include <string>
#include <vector>

#include "common/logging.h"
#include "core/internal_network/network_interface.h"

// Standalone test backend. The interface implementation still uses its normal logging calls.
void Common::Log::FmtLogMessageImpl(Class, Level, const char*, unsigned int, const char*,
                                    fmt::string_view format, const fmt::format_args& args) {
    const auto message = fmt::vformat(format, args);
    std::fprintf(stderr, "%s\n", message.c_str());
}

static sockaddr_in CopySockaddr(const sockaddr* raw) {
    sockaddr_in result{};
    std::memcpy(&result, raw, std::min(sizeof(result), static_cast<std::size_t>(raw->sa_len)));
    return result;
}

int main() {
    ifaddrs* raw_addresses = nullptr;
    if (getifaddrs(&raw_addresses) != 0) {
        std::perror("getifaddrs");
        return 1;
    }
    const std::unique_ptr<ifaddrs, decltype(&freeifaddrs)> addresses(raw_addresses, freeifaddrs);
    std::vector<Network::NetworkInterface> expected;
    for (const auto* entry = addresses.get(); entry != nullptr; entry = entry->ifa_next) {
        if (entry->ifa_addr == nullptr || entry->ifa_netmask == nullptr ||
            entry->ifa_addr->sa_family != AF_INET || (entry->ifa_flags & IFF_UP) == 0 ||
            (entry->ifa_flags & IFF_LOOPBACK) != 0) {
            continue;
        }
        expected.push_back({entry->ifa_name, CopySockaddr(entry->ifa_addr).sin_addr,
                            CopySockaddr(entry->ifa_netmask).sin_addr, {}});
    }
    if (expected.empty()) {
        std::fputs("No active non-loopback IPv4 interface available for this test\n", stderr);
        return 77;
    }
    const auto actual = Network::GetAvailableNetworkInterfaces();
    if (!std::ranges::equal(expected, actual, [](const auto& a, const auto& b) {
            return a.name == b.name && a.ip_address.s_addr == b.ip_address.s_addr &&
                   a.subnet_mask.s_addr == b.subnet_mask.s_addr &&
                   a.gateway.s_addr == b.gateway.s_addr;
        })) {
        std::fprintf(stderr, "Expected %zu active IPv4 records, Eden returned %zu or changed data\n",
                     expected.size(), actual.size());
        return 1;
    }
    std::printf("Eden matched %zu active macOS IPv4 interface records\n", expected.size());
}
