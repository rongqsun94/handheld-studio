// SPDX-License-Identifier: CC0-1.0
#include <stdint.h>

#define REG16(address) (*(volatile uint16_t*)(address))
#define REG32(address) (*(volatile uint32_t*)(address))
#define AUXSPI REG16(0x040001A0)
#define AUXDATA (*(volatile uint8_t*)0x040001A2)
#define ROMCTRL REG32(0x040001A4)
#define EXMEMCNT REG16(0x04000204)

static inline __attribute__((always_inline)) uint32_t chip_id(void) {
    volatile uint8_t* command = (volatile uint8_t*)0x040001A8;
    AUXSPI = 0x8000;
    for (unsigned index = 0; index < 8; ++index) command[index] = 0;
    // The card speaks the raw command set before BIOS boot and the main set after direct boot.
    command[0] = NativeReset ? 0x90 : 0xB8;
    ROMCTRL = 0xA7000000;
    for (unsigned wait = 0; wait < 0x2000; ++wait) {
        if (ROMCTRL & (1u << 23)) return REG32(0x04100010);
    }
    return 0;
}

static inline __attribute__((always_inline)) uint8_t exchange(uint8_t value, int last) {
    AUXSPI = last ? 0xA000 : 0xA040;
    AUXDATA = value;
    while (AUXSPI & 0x80) {}
    return AUXDATA;
}

static inline __attribute__((always_inline)) void flash_command(uint8_t command, int last) {
    if (InfraredCart) exchange(0, 0);  // First select the Flash chip behind the IR peripheral.
    exchange(command, last);
}

static inline __attribute__((always_inline)) void address(uint32_t offset) {
    exchange((offset >> 16) & 255, 0);
    exchange((offset >> 8) & 255, 0);
    exchange(offset & 255, 0);
}

static inline __attribute__((always_inline)) uint8_t read_byte(uint32_t offset) {
    flash_command(0x03, 0);
    address(offset);
    return exchange(0, 1);
}

__attribute__((noreturn)) void probe(void) {
    EXMEMCNT &= ~(1u << 11);
    volatile uint32_t* result = (volatile uint32_t*)ResultAddress;
    result[0] = NativeReset ? ResetMarker : DirectMarker;
    result[1] = chip_id();
    result[2] = read_byte(FlashAddress);
    if (NativeReset && result[2] == SeedByte) {
        flash_command(0x06, 1);
        flash_command(0x0A, 0);
        address(FlashAddress + 1);
        exchange(ResultByte, 1);
    }
    result[3] = read_byte(FlashAddress + 1);
    REG16(0x04000304) = 0x820F;
    (*(volatile uint8_t*)0x04000240) = 0x80; // VRAM A in LCDC mode
    REG32(0x04000000) = 0x00020000; // Direct VRAM display on engine A
    volatile uint16_t* pixels = (volatile uint16_t*)0x06800000;
    const uint16_t background = NativeReset ? 0x0360 : (result[3] == ResultByte ? 0x581A : 0x5800);
    for (unsigned y = 0; y < 192; ++y) {
        for (unsigned x = 0; x < 256; ++x) {
            const int stripe = x > 24 && x < 232 && y > 72 && y < 120;
            pixels[y * 256 + x] = stripe ? 0xFFFF : background;
        }
    }
    result[4] = Completed;
    for (;;) {}
}
