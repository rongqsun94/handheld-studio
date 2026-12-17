#include "LinkRawWireless.hpp"

// Original two-seat GBA Wireless Adapter diagnostic using the open LinkRawWireless driver.
// It uses the cartridge's SRAM for machine-readable progress and Mode 3 for visible results.
namespace {
using Link::u8;
using Link::u16;
using Link::u32;

constexpr bool host = RFU_HOST != 0;
constexpr u16 gameID = 0x4B53;
constexpr u32 signature = 0x52465531;
constexpr u32 sentWord = host ? 0x484F5354 : 0x434C4E54;
constexpr u32 peerWord = host ? 0x434C4E54 : 0x484F5354;
constexpr u16 screenWidth = 240;
constexpr u16 screenHeight = 160;
constexpr u16 navy = 0x1884;
constexpr u16 white = 0x7FFF;
constexpr u16 green = 0x2FE8;
constexpr u16 red = 0x31FF;
constexpr u16 amber = 0x2FFF;

auto* const display = reinterpret_cast<volatile u16*>(0x04000000);
auto* const scanline = reinterpret_cast<volatile u16*>(0x04000006);
auto* const keypad = reinterpret_cast<volatile u16*>(0x04000130);
auto* const screen = reinterpret_cast<volatile u16*>(0x06000000);
auto* const battery = reinterpret_cast<volatile u8*>(0x0E000000);
__attribute__((used)) const char batteryType[] = "SRAM_V113";

constexpr u8 alphabet[][7] = {
    {14,17,17,31,17,17,17}, {30,17,17,30,17,17,30}, {14,17,16,16,16,17,14},
    {30,17,17,17,17,17,30}, {31,16,16,30,16,16,31}, {31,16,16,30,16,16,16},
    {14,17,16,23,17,17,15}, {17,17,17,31,17,17,17}, {14,4,4,4,4,4,14},
    {7,2,2,2,18,18,12}, {17,18,20,24,20,18,17}, {16,16,16,16,16,16,31},
    {17,27,21,21,17,17,17}, {17,25,21,19,17,17,17}, {14,17,17,17,17,17,14},
    {30,17,17,30,16,16,16}, {14,17,17,17,21,18,13}, {30,17,17,30,20,18,17},
    {15,16,16,14,1,1,30}, {31,4,4,4,4,4,4}, {17,17,17,17,17,17,14},
    {17,17,17,17,17,10,4}, {17,17,17,21,21,21,10}, {17,17,10,4,10,17,17},
    {17,17,10,4,4,4,4}, {31,1,2,4,8,16,31},
};
constexpr u8 digits[][7] = {
    {14,17,19,21,25,17,14}, {4,12,4,4,4,4,14}, {14,17,1,2,4,8,31},
    {30,1,1,14,1,1,30}, {2,6,10,18,31,2,2}, {31,16,16,30,1,1,30},
    {14,16,16,30,17,17,14}, {31,1,2,4,8,8,8}, {14,17,17,14,17,17,14},
    {14,17,17,15,1,1,14},
};

void waitFrame() {
    while (*scanline >= screenHeight) {}
    while (*scanline < screenHeight) {}
}

void fill(int left, int top, int width, int height, u16 color) {
    for (int y = top; y < top + height; ++y) {
        for (int x = left; x < left + width; ++x) screen[y * screenWidth + x] = color;
    }
}

void text(int x, int y, const char* value, u16 color, int scale = 2) {
    while (const char c = *value++) {
        const u8* glyph = c >= 'A' && c <= 'Z' ? alphabet[c - 'A']
                        : c >= '0' && c <= '9' ? digits[c - '0'] : nullptr;
        if (glyph) {
            for (int row = 0; row < 7; ++row) {
                for (int column = 0; column < 5; ++column) {
                    if (glyph[row] & (16 >> column)) {
                        fill(x + column * scale, y + row * scale, scale, scale, color);
                    }
                }
            }
        }
        x += 6 * scale;
    }
}

void hex(int y, const char* label, u32 word, u16 color) {
    char value[9];
    for (int digit = 0; digit < 8; ++digit) {
        unsigned nibble = (word >> (28 - digit * 4)) & 0xF;
        value[digit] = "0123456789ABCDEF"[nibble];
    }
    value[8] = 0;
    fill(12, y, 144, 14, navy);
    text(12, y, label, color);
    text(50, y, value, color);
}

void saveWord(unsigned offset, u32 word) {
    for (unsigned byte = 0; byte < 4; ++byte) battery[offset + byte] = word >> (byte * 8);
}

void status(u8 stage, const char* label, u16 color = amber) {
    battery[5] = stage;
    fill(0, 40, 240, 35, navy);
    text(12, 48, label, color);
}

void fail(u8 code, const char* label) {
    status(code, label, red);
    for (;;) waitFrame();
}

void hostConnection(LinkRawWireless& wireless) {
    if (!wireless.broadcast("STUDIO RFU", "HOST", gameID) || !wireless.startHost()) {
        fail(0x83, "HOST FAILED");
    }
    status(4, "HOST ADVERTISING");
    for (unsigned frame = 0; frame < 1800; ++frame) {
        waitFrame();
        LinkRawWireless::PollConnectionsResponse peers{};
        if (wireless.pollConnections(peers) && peers.connectedClientsSize > 0) {
            saveWord(16, peers.connectedClients[0].deviceId);
            return;
        }
    }
    fail(0x84, "NO CLIENT");
}

void clientConnection(LinkRawWireless& wireless) {
    if (!wireless.broadcastReadStart()) fail(0x85, "SCAN FAILED");
    status(4, "SCANNING");
    u16 id = 0;
    for (unsigned frame = 0; frame < 1800 && !id; ++frame) {
        waitFrame();
        LinkRawWireless::BroadcastReadPollResponse servers{};
        if (!wireless.broadcastReadPoll(servers)) continue;
        for (unsigned n = 0; n < servers.serversSize; ++n) {
            const auto& server = servers.servers[n];
            if (server.gameId == gameID) {
                id = server.id;
                break;
            }
        }
    }
    if (!id) fail(0x86, "NO HOST");
    saveWord(16, id);
    status(5, "HOST FOUND");
    if (!wireless.broadcastReadEnd() || !wireless.connect(id)) fail(0x87, "JOIN FAILED");
    for (unsigned frame = 0; frame < 360; ++frame) {
        waitFrame();
        LinkRawWireless::ConnectionStatus response{};
        if (!wireless.keepConnecting(response)) break;
        if (response.phase == LinkRawWireless::ConnectionPhase::SUCCESS) {
            if (wireless.finishConnection()) return;
            break;
        }
    }
    fail(0x88, "NO CONNECTION");
}
} // namespace

extern "C" void rfuMain() {
    *display = 0x403;  // Mode 3, background 2
    fill(0, 0, screenWidth, screenHeight, navy);
    text(12, 12, host ? "GBA RFU HOST" : "GBA RFU CLIENT", white);
    hex(92, "TX", sentWord, white);
    hex(115, "RX", 0, white);
    battery[0] = 'R';
    battery[1] = 'F';
    battery[2] = 'U';
    battery[3] = '1';
    battery[4] = host ? 0 : 1;
    battery[6] = 0;
    battery[7] = 0;
    saveWord(8, sentWord);
    saveWord(12, 0);
    saveWord(16, 0);
    status(1, "PRESS A TO START");
    while (*keypad & 1) waitFrame();
    status(2, "ADAPTER LOGIN");

    LinkRawWireless wireless{};
    if (!wireless.activate()) fail(0x81, "NO ADAPTER");
    status(3, "ADAPTER FOUND");
    if (!wireless.setup(host ? 2 : 5, 0, 32)) fail(0x82, "SETUP FAILED");
    if constexpr (host) hostConnection(wireless);
    else clientConnection(wireless);
    status(6, "EXCHANGING");

    const u32 payload[] = {signature, sentWord};
    bool success = false;
    for (unsigned frame = 0; frame < 1200 || success; ++frame) {
        waitFrame();
        if (!wireless.sendData(payload, 2)) {
            if (!success) fail(0x89, "SEND FAILED");
            break;
        }

        LinkRawWireless::ReceiveDataResponse response{};
        if (!wireless.receiveData(response)) {
            if (!success) fail(0x8A, "RECEIVE FAILED");
            break;
        }
        if (!success && response.dataSize >= 2 && response.data[0] == signature &&
            response.data[1] == peerWord) {
            success = true;
            saveWord(12, response.data[1]);
            hex(115, "RX", response.data[1], green);
            status(7, "EXCHANGE OK", green);
        }
    }
    if (!success) fail(0x8B, "NO PEER DATA");
    for (;;) waitFrame();
}
