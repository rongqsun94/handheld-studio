// SPDX-License-Identifier: CC0-1.0
#include <stdint.h>

#define SPICNT (*(volatile uint16_t*)0x040001C0)
#define SPIDATA (*(volatile uint8_t*)0x040001C2)

static inline __attribute__((always_inline)) uint8_t firmware_spi(uint8_t value, int last) {
    SPICNT = last ? 0x8100 : 0x8900;
    SPIDATA = value;
    while (SPICNT & 0x80) {}
    return SPIDATA;
}

static inline __attribute__((always_inline)) uint32_t read_settings(uint32_t offset) {
    firmware_spi(0x03, 0);
    firmware_spi((offset >> 16) & 255, 0);
    firmware_spi((offset >> 8) & 255, 0);
    firmware_spi(offset & 255, 0);
    const uint8_t low = firmware_spi(0, 0);
    const uint8_t high = firmware_spi(0, 1);
    return low | ((uint32_t)high << 8);
}

__attribute__((noreturn)) void probe(void) {
    volatile uint32_t* result = (volatile uint32_t*)SettingsResult;
    result[0] = read_settings(0x3FE64);
    result[1] = read_settings(0x3FF64);
    result[2] = Completed;
    for (;;) {}
}
