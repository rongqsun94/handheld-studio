// SPDX-License-Identifier: GPL-3.0-or-later
#include <algorithm>
#include <array>
#include <cerrno>
#include <chrono>
#include <csignal>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <stdexcept>
#include <string>
#include <system_error>
#include <thread>

#include <fcntl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

#include "core/pokewalker/pocketwalker.h"
#include "core/soc/defines.h"

namespace {
using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;
namespace fs = std::filesystem;

constexpr size_t PacketLimit = 184;
constexpr uint64_t PacketSilenceCycles = PHI_CLK * 5 / 1000;
constexpr int LCDWidth = 96;
constexpr int LCDHeight = 64;
using Frame = std::array<uint8_t, 1 + LCDWidth * LCDHeight>;
volatile std::sig_atomic_t stopping = 0;

void stop(int) { stopping = 1; }

void Check(bool success, const char* message)
{
    if (!success)
        throw std::system_error(errno, std::generic_category(), message);
}

class Descriptor {
public:
    explicit Descriptor(int value) : fd(value) {}
    ~Descriptor() { if (fd >= 0) close(fd); }
    Descriptor(const Descriptor&) = delete;
    Descriptor& operator=(const Descriptor&) = delete;
    const int fd;
};

template <typename Buffer>
bool ReadImage(const char* path, Buffer& data, bool optional = false)
{
    const Descriptor file(open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK));
    if (file.fd < 0 && optional && errno == ENOENT)
        return false;
    Check(file.fd >= 0, "Cannot open accessory image");
    struct stat metadata{};
    Check(fstat(file.fd, &metadata) == 0, "Cannot inspect accessory image");
    if (!S_ISREG(metadata.st_mode) || metadata.st_size != static_cast<off_t>(data.size()))
        throw std::runtime_error("Expected image size of " + std::to_string(data.size()) + " bytes");
    size_t offset = 0;
    while (offset < data.size()) {
        const auto count = read(file.fd, data.data() + offset, data.size() - offset);
        if (count < 0 && errno == EINTR)
            continue;
        Check(count >= 0, "Cannot read accessory image");
        if (count == 0)
            throw std::runtime_error("Accessory image is incomplete");
        offset += static_cast<size_t>(count);
    }
    return true;
}

void SaveImage(const char* path, const EepromBuffer& image)
{
    auto pattern = fs::path(path).parent_path() / ".walker-save-XXXXXX";
    auto name = pattern.string();
    const Descriptor file(mkstemp(name.data()));
    Check(file.fd >= 0, "Cannot create EEPROM save");
    try {
        size_t offset = 0;
        while (offset < image.size()) {
            const auto count = write(file.fd, image.data() + offset, image.size() - offset);
            if (count < 0 && errno == EINTR)
                continue;
            Check(count > 0, "Cannot write EEPROM save");
            offset += static_cast<size_t>(count);
        }
        Check(fsync(file.fd) == 0, "Cannot flush EEPROM save");
        Check(rename(name.c_str(), path) == 0, "Cannot install EEPROM save");
    } catch (...) {
        unlink(name.c_str());
        throw;
    }
}

sockaddr_un Address(const char* path)
{
    sockaddr_un result{};
    if (path[0] != '/' || strlen(path) >= sizeof(result.sun_path))
        throw std::runtime_error("Invalid accessory socket path");
    result.sun_family = AF_UNIX;
    strcpy(result.sun_path, path);
    result.sun_len = SUN_LEN(&result);
    return result;
}

class OpticalLink {
public:
    OpticalLink(const char* localPath, const char* peerPath)
        : local(localPath), peer(peerPath), socket(Create(local, peer))
    {
        if (socket.fd < 0)
            return;
        const sockaddr_un address = Address(local.c_str());
        Check(bind(socket.fd, reinterpret_cast<const sockaddr*>(&address), address.sun_len) == 0,
              "Cannot bind accessory infrared channel");
        if (lstat(local.c_str(), &identity) != 0 || !S_ISSOCK(identity.st_mode))
            throw std::runtime_error("Cannot confirm accessory infrared channel");
        destination = Address(peer.c_str());
    }

    ~OpticalLink()
    {
        struct stat current{};
        if (socket.fd >= 0 && lstat(local.c_str(), &current) == 0 &&
            current.st_dev == identity.st_dev && current.st_ino == identity.st_ino)
            unlink(local.c_str());
    }

    bool PeerReady() const
    {
        struct stat metadata{};
        return socket.fd < 0 || (lstat(peer.c_str(), &metadata) == 0 && S_ISSOCK(metadata.st_mode));
    }

    void Receive(PocketWalker& walker)
    {
        if (socket.fd < 0)
            return;
        std::array<uint8_t, PacketLimit + 1> data{};
        sockaddr_un source{};
        socklen_t sourceLength = sizeof(source);
        const auto count = recvfrom(socket.fd, data.data(), data.size(), MSG_DONTWAIT,
                                    reinterpret_cast<sockaddr*>(&source), &sourceLength);
        if (count <= 0 || count > static_cast<ssize_t>(PacketLimit) || sourceLength > sizeof(source) ||
            source.sun_family != AF_UNIX || strnlen(source.sun_path, sizeof(source.sun_path)) >= sizeof(source.sun_path) ||
            peer != source.sun_path)
            return;
        for (ssize_t index = 0; index < count; ++index)
            walker.ReceiveIR(data[static_cast<size_t>(index)]);
    }

    void Accumulate(uint8_t byte, uint64_t cycle)
    {
        Flush(cycle);
        if (size < packet.size())
            packet[size++] = byte;
        else
            overflow = true;
        lastByte = cycle;
    }

    void Flush(uint64_t cycle)
    {
        if (size == 0 || cycle - lastByte < PacketSilenceCycles)
            return;
        if (socket.fd >= 0 && !overflow)
            sendto(socket.fd, packet.data(), size, MSG_DONTWAIT,
                   reinterpret_cast<const sockaddr*>(&destination), destination.sun_len);
        size = 0;
        overflow = false;
    }

private:
    static int Create(const std::string& local, const std::string& peer)
    {
        if (local == "-" && peer == "-")
            return -1;
        Address(local.c_str());
        Address(peer.c_str());
        const auto directory = fs::path(local).parent_path();
        struct stat metadata{};
        if (local == peer || directory != fs::path(peer).parent_path() ||
            lstat(directory.c_str(), &metadata) != 0 || !S_ISDIR(metadata.st_mode) ||
            metadata.st_uid != geteuid() || (metadata.st_mode & 0777) != 0700)
            throw std::runtime_error("Infrared endpoints require the same private session directory");
        int fd = ::socket(AF_UNIX, SOCK_DGRAM, 0);
        Check(fd >= 0, "Cannot open accessory infrared channel");
        if (fcntl(fd, F_SETFD, FD_CLOEXEC) < 0) {
            const int code = errno;
            close(fd);
            throw std::system_error(code, std::generic_category(), "Cannot configure accessory infrared channel");
        }
        return fd;
    }

    const std::string local;
    const std::string peer;
    const Descriptor socket;
    struct stat identity{};
    sockaddr_un destination{};
    std::array<uint8_t, PacketLimit> packet{};
    size_t size = 0;
    uint64_t lastByte = 0;
    bool overflow = false;
};

Frame ScanLCD(NT7508DrawInfo display)
{
    Frame frame{};
    frame[0] = 0x46;
    for (int y = 0; y < LCDHeight; ++y) {
        const int row = (y + display.initial_display_line) % NT7508_GRAPHICS_HEIGHT;
        const int pageOffset = row / 8 * NT7508_TOTAL_COLUMNS * NT7508_COLUMN_SIZE;
        const int shift = row % 8;
        for (int x = 0; x < LCDWidth; ++x) {
            const int column = pageOffset + x * NT7508_COLUMN_SIZE;
            const int highBit = (display.vram.Read8(column) >> shift) & 1;
            const int lowBit = (display.vram.Read8(column + 1) >> shift) & 1;
            frame[1 + y * LCDWidth + x] = display.power_save ? 255 : 255 - (2 * highBit + lowBit) * 85;
        }
    }
    return frame;
}

void ApplyInput(char key, PocketWalker& walker, Clock::time_point& motionUntil)
{
    switch (key) {
    case 'l': walker.PressButton(ButtonType::LEFT); break;
    case 'L': walker.ReleaseButton(ButtonType::LEFT); break;
    case 'm': walker.PressButton(ButtonType::CENTER); break;
    case 'M': walker.ReleaseButton(ButtonType::CENTER); break;
    case 'r': walker.PressButton(ButtonType::RIGHT); break;
    case 'R': walker.ReleaseButton(ButtonType::RIGHT); break;
    case 's': motionUntil = std::max(motionUntil, Clock::now()) + 650ms; break;
    case 'q': stopping = 1; break;
    }
}

void SetNonblocking(int fd)
{
    const int flags = fcntl(fd, F_GETFL);
    Check(flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0, "Cannot configure accessory controls");
}

void Run(const char* romPath, const char* savePath, const char* local, const char* peer)
{
    RomBuffer rom{};
    ReadImage(romPath, rom);
    EepromBuffer saved{};
    saved.fill(0xff);
    if (!ReadImage(savePath, saved, true))
        SaveImage(savePath, saved);
    PocketWalker walker(rom);
    walker.SetEepromBuffer(saved);
    SetNonblocking(STDIN_FILENO);
    SetNonblocking(STDOUT_FILENO);
    OpticalLink link(local, peer);

    uint64_t cycles = 0;
    walker.OnTransmitIR([&](uint8_t byte) { link.Accumulate(byte, cycles); });
    auto scheduled = Clock::now();
    auto nextFrame = scheduled;
    auto nextSave = scheduled + 3s;
    auto motionUntil = scheduled;
    int64_t cycleBalance = 0;
    Frame frame{};
    size_t frameOffset = frame.size();
    bool started = false;
    const auto save = [&] {
        const auto image = walker.GetEepromBuffer();
        if (image != saved) {
            SaveImage(savePath, image);
            saved = image;
        }
    };
    while (!stopping) {
        std::array<char, 64> input{};
        const auto count = read(STDIN_FILENO, input.data(), input.size());
        if (count == 0)
            break;
        if (count < 0 && errno != EAGAIN && errno != EINTR)
            Check(false, "Cannot read accessory controls");
        for (ssize_t index = 0; index < count && !stopping; ++index)
            ApplyInput(input[static_cast<size_t>(index)], walker, motionUntil);
        if (stopping)
            break;

        auto now = Clock::now();
        walker.UseSyntheticSteps(now < motionUntil);
        link.Receive(walker);
        // A connected accessory may transmit as soon as the firmware starts.
        if (!started) {
            started = link.PeerReady();
            scheduled = now;
        }
        // Keep dispatch responsive after sleep or disk latency while retaining fractional cycles.
        scheduled = std::max(scheduled, now - 12ms);
        const auto elapsed = std::chrono::duration_cast<std::chrono::microseconds>(now - scheduled).count();
        if (elapsed >= 1000) {
            scheduled += std::chrono::microseconds(elapsed);
            cycleBalance += elapsed * PHI_CLK;
            while (cycleBalance > 0) {
                const uint8_t instructionCycles = std::max(uint8_t{1}, walker.RunInstruction());
                cycles += instructionCycles;
                cycleBalance -= static_cast<int64_t>(instructionCycles) * 1'000'000;
            }
        }
        link.Flush(cycles);

        if (frameOffset == frame.size() && now >= nextFrame) {
            frame = ScanLCD(walker.GetDrawInfo());
            frameOffset = 0;
            nextFrame = now + 33ms;
        }
        if (frameOffset < frame.size()) {
            const auto written = write(STDOUT_FILENO, frame.data() + frameOffset, frame.size() - frameOffset);
            if (written < 0 && errno == EPIPE)
                break;
            if (written < 0 && errno != EAGAIN && errno != EINTR)
                Check(false, "Cannot write accessory screen");
            if (written > 0)
                frameOffset += static_cast<size_t>(written);
        }
        if (now >= nextSave) {
            save();
            nextSave = now + 3s;
        }
        std::this_thread::sleep_for(1ms);
    }
    save();
}
} // namespace

int main(int argc, char** argv)
{
    if (argc == 2 && std::strcmp(argv[1], "--version") == 0) {
        std::puts("pocketwalker-host 86026a0 +handheld1");
        return 0;
    }
    if (argc != 5) {
        std::fputs("Usage: pocketwalker-host ROM EEPROM LOCAL_SOCKET PEER_SOCKET\n", stderr);
        return 2;
    }
    std::signal(SIGPIPE, SIG_IGN);
    std::signal(SIGTERM, stop);
    std::signal(SIGINT, stop);
    try {
        Run(argv[1], argv[2], argv[3], argv[4]);
        return 0;
    } catch (const std::exception& error) {
        std::fprintf(stderr, "%s\n", error.what());
        return 1;
    }
}
