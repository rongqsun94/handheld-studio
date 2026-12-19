// SPDX-License-Identifier: CC0-1.0
#include <stdint.h>

#define REPORT ((volatile uint8_t *)0x023F0080)
#define SEQUENCE (*(volatile uint32_t *)0x023F0088)
#define MARKER (*(volatile uint32_t *)0x023F008C)

#ifdef DIAGNOSTIC_ARM7
#define RTC_PORT (*(volatile uint16_t *)0x04000138)
#define VCOUNT (*(volatile uint16_t *)0x04000006)

static inline __attribute__((always_inline)) void delay(void) {
    for (unsigned i = 0; i < 30; ++i) __asm__ volatile ("nop");
}

static inline __attribute__((always_inline)) void send(unsigned command) {
    RTC_PORT = 0x72;
    delay();
    RTC_PORT = 0x76;
    delay();
    for (unsigned i = 0; i < 8; ++i) {
        unsigned bit = command & 1;
        RTC_PORT = 0x74 | bit;
        delay();
        RTC_PORT = 0x76 | bit;
        delay();
        command >>= 1;
    }
}

static inline __attribute__((always_inline)) unsigned receive(void) {
    unsigned byte = 0;
    for (unsigned i = 0; i < 8; ++i) {
        RTC_PORT = 0x64;
        delay();
        byte |= (RTC_PORT & 1) << i;
        RTC_PORT = 0x66;
        delay();
    }
    return byte;
}

__attribute__((noreturn)) void probe(void) {
    for (;;) {
        while (VCOUNT >= 192) {}
        while (VCOUNT < 192) {}
        send(0x86); // Status register 1, read (LSB first).
        REPORT[7] = receive();
        RTC_PORT = 0x72;
        delay();
        send(0xA6); // Seven RTC calendar/date bytes, read (LSB first).
        for (unsigned i = 0; i < 7; ++i) REPORT[i] = receive();
        RTC_PORT = 0x72;
        MARKER = 0x31435452;
        SEQUENCE++;
    }
}
#else
__attribute__((noreturn)) void probe(void) {
    *(volatile uint16_t *)0x04000304 = 0x820F;
    *(volatile uint8_t *)0x04000240 = 0x80;
    *(volatile uint32_t *)0x04000000 = 0x00020000;
    volatile uint16_t *const brightness_a = (volatile uint16_t *)0x0400006C;
    volatile uint16_t *const brightness_b = (volatile uint16_t *)0x0400106C;
    volatile uint32_t *const brightness_report = (volatile uint32_t *)0x023F0090;
    volatile const uint16_t *const keys = (volatile const uint16_t *)0x04000130;
    volatile uint16_t *screen = (volatile uint16_t *)0x06800000;
    unsigned previous = 0;
    for (;;) {
        unsigned now = SEQUENCE;
        if (MARKER != 0x31435452 || now == previous) continue;
        previous = now;
        if ((*keys & 1) == 0) {
            *brightness_a = 0x800C;
            *brightness_b = 0x4008;
        }
        *brightness_report = (uint32_t)*brightness_b << 16 | *brightness_a;
        for (unsigned band = 0; band < 8; ++band) {
            unsigned byte = REPORT[band];
            // Each band encodes a raw BCD byte, or the raw status in the final band.
            uint16_t color = (byte & 15) | ((byte >> 4) << 5) | (21 << 10);
            for (unsigned y = 24; y < 164; ++y) {
                for (unsigned x = 1; x < 31; ++x) {
                    screen[256 * y + 32 * band + x] = color;
                }
            }
        }
    }
}
#endif
