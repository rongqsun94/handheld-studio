// SPDX-License-Identifier: GPL-2.0-or-later
#include <chrono>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <string>
#include <thread>

#include "common/file_util.h"
#include "common/logging/backend.h"
#include "common/settings.h"
#include "core/core.h"
#include "core/frontend/emu_window.h"
#include "core/hle/service/service.h"
#include "network/network.h"

class HeadlessWindow final : public Frontend::EmuWindow {
public:
    void PollEvents() override {}
};

int main(int argc, char** argv) {
    using namespace std::chrono_literals;
    if (argc != 6 || (std::string{argv[5]} != "H" && std::string{argv[5]} != "C")) {
        std::fputs("usage: azahar_link_update_runner GAME PROFILE PORT PASSWORD H|C\n", stderr);
        return 2;
    }
    const auto profile = std::filesystem::absolute(argv[2]);
    std::filesystem::create_directories(profile / "sysdata");
    std::filesystem::create_directories(profile / "sdmc");
    std::ofstream(profile / "sdmc/handheld-uds-test-role.txt") << argv[5];
    FileUtil::SetUserPath(profile.string() + "/");
    Common::Log::Initialize("wireless-update-probe.log");
    Common::Log::Filter filter;
    filter.ParseFilterString("*:Info Debug.Emulated:Debug Service.NWM:Debug");
    Common::Log::SetGlobalFilter(filter);
    Common::Log::SetColorConsoleBackendEnabled(true);
    Common::Log::Start();
    Settings::values.graphics_api.SetValue(Settings::GraphicsAPI::Software);
    Settings::values.output_type.SetValue(AudioCore::SinkType::Null);
    for (const auto& service : Service::service_module_map) {
        Settings::values.lle_modules.emplace(service.name, false);
    }
    if (!Network::Init()) return 3;
    auto member = Network::GetRoomMember().lock();
    if (!member) return 3;
    const auto nickname = argv[5][0] == 'H' ? "FixtureHost" : "FixtureClient";
    member->Join(nickname, nickname, "127.0.0.1", static_cast<u16>(std::stoul(argv[3])),
                 0, Network::NoPreferredMac, argv[4]);
    const auto join_deadline = std::chrono::steady_clock::now() + 10s;
    while (member->GetState() == Network::RoomMember::State::Joining &&
           std::chrono::steady_clock::now() < join_deadline) {
        std::this_thread::sleep_for(30ms);
    }
    if (!member->IsConnected()) {
        std::fputs("Failed to join the Azahar test room\n", stderr);
        return 4;
    }
    HeadlessWindow window;
    auto& system = Core::System::GetInstance();
    if (system.Load(window, argv[1]) != Core::System::ResultStatus::Success) {
        std::fputs("Failed to load the original wireless program\n", stderr);
        return 5;
    }
    const auto run_deadline = std::chrono::steady_clock::now() + 16s;
    while (std::chrono::steady_clock::now() < run_deadline) {
        const auto result = system.RunLoop();
        if (result != Core::System::ResultStatus::Success) {
            std::fprintf(stderr, "Azahar run loop returned %u\n", static_cast<unsigned>(result));
            break;
        }
    }
    system.Shutdown();
    member->Leave();
    member.reset();
    Network::Shutdown();
    Common::Log::Stop();
    return 0;
}
