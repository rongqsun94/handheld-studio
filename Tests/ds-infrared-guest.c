// SPDX-License-Identifier: CC0-1.0
#include <stdint.h>

#define AUXSPI (*(volatile uint16_t *)0x040001A0)
#define AUXDATA (*(volatile uint8_t *)0x040001A2)
#define EXMEMCNT (*(volatile uint16_t *)0x04000204)
#define VCOUNT (*(volatile uint16_t *)0x04000006)
#define DISPCNT (*(volatile uint32_t *)0x04000000)
#define VRAMCNT_A (*(volatile uint8_t *)0x04000240)
#define POWCNT1 (*(volatile uint16_t *)0x04000304)
#define VRAM ((volatile uint16_t *)0x06800000)
#define INLINE static inline __attribute__((always_inline))
#define RGB(r, g, b) ((r) | ((g) << 5) | ((b) << 10))
#define GLYPH(a, b, c, d, e) ((a) | ((b) << 4) | ((c) << 8) | ((d) << 12) | ((e) << 16))

enum { Waiting = 1, Passed, Invalid };
enum { MaxPayload = 184 };

typedef struct {
    uint32_t magic, role, stage, firstID, secondID, emptyReads, received, length;
    uint8_t payload[MaxPayload];
    uint32_t restoredLength;
} Result;

INLINE uint8_t exchange(uint8_t value, int last) {
    // Enable Slot-1 AUX SPI at 1 MHz. Keep chip select asserted until the final byte.
    AUXSPI = last ? 0xA002 : 0xA042;
    AUXDATA = value;
    while (AUXSPI & 0x80) {}
    return AUXDATA;
}

INLINE unsigned packet_length(unsigned seat) {
    return seat == 0 ? MaxPayload : 7;
}

INLINE uint8_t packet_byte(unsigned seat, unsigned index) {
    return (uint8_t)((seat == 0 ? 0x4B : 0x93) + 29 * index);
}

INLINE void send_packet(void) {
    unsigned length = packet_length(Seat);
    exchange(0x02, 0);
    for (unsigned index = 0; index < length; ++index)
        exchange(packet_byte(Seat, index), index + 1 == length);
}

INLINE unsigned read_packet(volatile Result *result) {
    exchange(0x01, 0);
    unsigned length = exchange(0, 0);
    if (length == 0) {
        exchange(0, 1);
        return 0;
    }
    for (unsigned index = 0; index < length; ++index) {
        uint8_t value = exchange(0, index + 1 == length);
        if (index < MaxPayload)
            result->payload[index] = value;
    }
    return length;
}

INLINE void open_flash(unsigned command) {
    exchange(0x00, 0);  // Forward the remainder to the cartridge's flash chip.
    exchange(command, 0);
    exchange(FlashAddress >> 16, 0);
    exchange((FlashAddress >> 8) & 0xFF, 0);
    exchange(FlashAddress & 0xFF, 0);
}

INLINE unsigned restore_length(void) {
    open_flash(0x03);
    uint8_t d = exchange(0, 0);
    uint8_t s = exchange(0, 0);
    uint8_t i = exchange(0, 0);
    uint8_t r = exchange(0, 0);
    uint8_t role = exchange(0, 0);
    uint8_t length = exchange(0, 1);
    if (d == 'D' && s == 'S' && i == 'I' && r == 'R' && role == Seat && length == packet_length(1 - Seat))
        return length;
    return 0;
}

INLINE void save_packet(const volatile Result *result) {
    unsigned length = result->length;
    exchange(0x00, 0);
    exchange(0x06, 1);  // Write enable.
    open_flash(0x0A);   // Page write. The complete record fits within one 256-byte page.
    exchange('D', 0);
    exchange('S', 0);
    exchange('I', 0);
    exchange('R', 0);
    exchange(Seat, 0);
    exchange((uint8_t)length, 0);
    for (unsigned index = 0; index < length; ++index)
        exchange(result->payload[index], index + 1 == length);
}

INLINE void fill(unsigned x, unsigned y, unsigned width, unsigned height, uint16_t color) {
    for (unsigned row = y; row < y + height; ++row)
        for (unsigned column = x; column < x + width; ++column)
            VRAM[row * 256 + column] = color;
}

INLINE void glyph(unsigned x, unsigned y, uint32_t pixels, unsigned scale) {
    for (unsigned row = 0; row < 5; ++row) {
        for (unsigned column = 0; column < 4; ++column) {
            if (pixels & 1)
                fill(x + column * scale, y + row * scale, scale, scale, RGB(30, 31, 29));
            pixels >>= 1;
        }
    }
}

INLINE void draw_status(unsigned stage) {
    uint16_t banner = RGB(15, 9, 2);
    if (stage == Passed)
        banner = RGB(3, 15, 7);
    if (stage == Invalid)
        banner = RGB(18, 4, 5);
    fill(16, 77, 224, 89, banner);
    if (stage == Passed) {
        glyph(51, 103, GLYPH(7, 9, 7, 1, 1), 8);    // P
        glyph(91, 103, GLYPH(6, 9, 15, 9, 9), 8);   // A
        glyph(131, 103, GLYPH(14, 1, 6, 8, 7), 8);  // S
        glyph(171, 103, GLYPH(14, 1, 6, 8, 7), 8);
    } else if (stage == Invalid) {
        glyph(51, 103, GLYPH(15, 1, 7, 1, 1), 8);   // F
        glyph(91, 103, GLYPH(6, 9, 15, 9, 9), 8);   // A
        glyph(131, 103, GLYPH(7, 2, 2, 2, 7), 8);   // I
        glyph(171, 103, GLYPH(1, 1, 1, 1, 15), 8);  // L
    } else {
        glyph(51, 103, GLYPH(9, 9, 9, 15, 6), 8);   // W
        glyph(91, 103, GLYPH(6, 9, 15, 9, 9), 8);   // A
        glyph(131, 103, GLYPH(7, 2, 2, 2, 7), 8);   // I
        glyph(171, 103, GLYPH(15, 6, 6, 6, 6), 8);  // T
    }
}

__attribute__((noreturn)) void probe(void) {
    EXMEMCNT &= ~(1 << 11);  // ARM9 owns Slot-1.
    volatile Result *result = (volatile Result *)ResultAddress;
    result->role = Seat;
    result->emptyReads = 0;
    result->received = 0;
    result->length = 0;
    exchange(0x08, 0);
    result->firstID = exchange(0, 1);
    exchange(0x08, 0);
    result->secondID = exchange(0, 1);
    result->restoredLength = restore_length();
    unsigned stage = result->secondID == 0xAA ? Waiting : Invalid;
    result->stage = stage;
    result->magic = Magic;

    POWCNT1 |= 0x8003;  // Power the LCD and place engine A on the upper screen.
    VRAMCNT_A = 0x80;
    DISPCNT = 2 << 16;  // Display the direct-color bitmap in VRAM A.
    fill(0, 0, 256, 192, RGB(2, 4, 6));
    fill(16, 20, 224, 40, Seat == 0 ? RGB(3, 12, 19) : RGB(10, 7, 19));
    glyph(73, 30, GLYPH(7, 9, 9, 9, 7), 4);   // D
    glyph(93, 30, GLYPH(14, 1, 6, 8, 7), 4);  // S
    glyph(120, 30, GLYPH(7, 2, 2, 2, 7), 4);  // I
    glyph(140, 30, GLYPH(7, 9, 7, 5, 9), 4);  // R
    glyph(167, 30, Seat == 0 ? GLYPH(6, 9, 15, 9, 9) : GLYPH(7, 9, 7, 9, 7), 4);
    if (result->restoredLength) {
        glyph(92, 174, GLYPH(14, 1, 6, 8, 7), 3);   // S
        glyph(107, 174, GLYPH(6, 9, 15, 9, 9), 3);  // A
        glyph(122, 174, GLYPH(9, 9, 9, 6, 6), 3);   // V
        glyph(137, 174, GLYPH(15, 1, 7, 1, 15), 3);  // E
        glyph(152, 174, GLYPH(7, 9, 9, 9, 7), 3);   // D
    }

    unsigned drawn = 0;
    unsigned retry = 20;
    for (;;) {
        if (drawn != stage) {
            draw_status(stage);
            drawn = stage;
        }
        while (VCOUNT >= 192) {}
        while (VCOUNT < 192) {}
        if (stage == Invalid) continue;

        const unsigned length = read_packet(result);
        if (length == 0) {
            ++result->emptyReads;
        } else {
            result->length = length;
            ++result->received;
            stage = Invalid;
            if (length == packet_length(1 - Seat)) {
                unsigned index = 0;
                while (index < length && result->payload[index] == packet_byte(1 - Seat, index))
                    ++index;
                if (index == length) {
                    stage = Passed;
                    if (result->received == 1) save_packet(result);
                    if (Seat == 1) send_packet();
                }
            }
            result->stage = stage;
        }
        // A retries on a quiet bus so the two emulators can finish booting in either order.
        if (Seat == 0 && stage == Waiting && --retry == 0) {
            send_packet();
            retry = 30;
        }
    }
}
