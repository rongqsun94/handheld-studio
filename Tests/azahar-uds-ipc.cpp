#include <array>
#include <cstddef>
#include <cstdio>
#include <filesystem>
#include <utility>
#include <vector>

#include "common/file_util.h"
#include "common/settings.h"
#include "core/core.h"
#include "core/frontend/emu_window.h"
#include "core/hle/ipc.h"
#include "core/hle/kernel/hle_ipc.h"
#include "core/hle/kernel/kernel.h"
#include "core/hle/service/nwm/nwm_uds.h"
#include "core/hle/service/service.h"
#include "core/hle/service/sm/sm.h"
#include "network/network.h"

class HeadlessWindow final : public Frontend::EmuWindow {
public:
    void PollEvents() override {}
};

static bool CheckApplicationData(Core::System& system) {
    const auto service = system.ServiceManager().GetService<Service::NWM::NWM_UDS>("nwm::UDS");
    if (!service) {
        std::fputs("Azahar did not register nwm::UDS\n", stderr);
        return false;
    }

    for (const auto size : std::array<u32, 3>{0x14, 0, Service::NWM::ApplicationDataSize}) {
        auto [server, client] = system.Kernel().CreateSessionPair();
        Kernel::HLERequestContext context(system.Kernel(), std::move(server), nullptr);
        auto* words = context.CommandBuffer();
        std::vector<u8> payload(size);
        for (u32 index = 0; index < size; ++index) {
            payload[index] = static_cast<u8>(index + 1);
        }

        words[0] = IPC::MakeHeader(0x10, 1, 2);
        words[1] = size;
        words[2] = IPC::StaticBufferDesc(size, 4);
        words[3] = 0;
        context.AddStaticBuffer(4, payload);
        service->HandleSyncRequest(context);
        if (words[1] != 0) {
            std::fprintf(stderr, "UDS rejected application data of size %#x\n", size);
            return false;
        }

        words[0] = IPC::MakeHeader(0x11, 1, 0);
        words[1] = size;
        // The request has no third word. Poison retained bytes before building the response.
        words[2] = 0x000258ff;
        service->HandleSyncRequest(context);
        if (words[1] != 0 || words[2] != size || context.GetStaticBuffer(0) != payload) {
            std::fprintf(stderr, "Expected UDS application data of size %#x, returned %#x\n",
                         size, words[2]);
            return false;
        }
        std::printf("UDS application data size %#x and payload matched\n", size);
    }
    return true;
}

int main(int argc, char** argv) {
    if (argc != 3) {
        std::fputs("usage: azahar_uds_appdata_test HOMEBREW.3dsx PROFILE\n", stderr);
        return 2;
    }
    const auto profile = std::filesystem::absolute(argv[2]);
    std::filesystem::create_directories(profile / "sysdata");
    FileUtil::SetUserPath(profile.string() + "/");
    Settings::values.graphics_api.SetValue(Settings::GraphicsAPI::Software);
    Settings::values.output_type.SetValue(AudioCore::SinkType::Null);
    for (const auto& service : Service::service_module_map) {
        Settings::values.lle_modules.emplace(service.name, false);
    }
    Network::Init();
    HeadlessWindow window;
    auto& system = Core::System::GetInstance();
    const bool loaded = system.Load(window, argv[1]) == Core::System::ResultStatus::Success;
    if (!loaded) {
        std::fputs("Unable to load the open 3DS homebrew fixture\n", stderr);
    }
    const bool passed = loaded && CheckApplicationData(system);
    if (loaded) {
        system.Shutdown();
    }
    Network::Shutdown();
    return passed ? 0 : 1;
}
