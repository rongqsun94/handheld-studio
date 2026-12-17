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
#define COLOR(r, g, b) ((r) | ((g) << 5) | ((b) << 10))
#define GLYPH(a, b, c, d, e) ((a) | ((b) << 4) | ((c) << 8) | ((d) << 12) | ((e) << 16))

enum { Waiting = 1, ReplyReceived, Passed, Failed };
enum { AccessoryBeacon = 0x56, PacketLength = 8, MaxPacketLength = 184 };

typedef struct {
    uint32_t magic, stage, cartID, beacons, sent, received, quietFrames, restored;
    uint8_t reply[PacketLength];
} Result;

INLINE uint8_t transfer(uint8_t value, int last) {
    AUXSPI = last ? 0xA002 : 0xA042;
    AUXDATA = value;
    while (AUXSPI & 0x80) {}
    return AUXDATA;
}

INLINE uint8_t packet_byte(uint32_t low, uint32_t high, unsigned index) {
    uint32_t word = index < 4 ? low : high;
    return (uint8_t)(word >> (8 * (index & 3)));
}

INLINE uint8_t reply_byte(unsigned index) {
    return packet_byte(0xD5C0A852, 0x0B18697E, index);
}

INLINE void send_request(void) {
    // Original session bytes 1B 2D 39 4F, checksum 80 4E, and wire XOR AA.
    transfer(0x02, 0);
    for (unsigned index = 0; index < PacketLength; ++index)
        transfer(packet_byte(0xE42AAB50, 0xE59387B1, index), index + 1 == PacketLength);
}

INLINE unsigned read_packet(uint8_t *data, uint8_t *tail) {
    transfer(0x01, 0);
    unsigned length = transfer(0, 0);
    for (unsigned index = 0; index < length && index < MaxPacketLength; ++index) {
        uint8_t byte = transfer(0, 0);
        if (index < PacketLength) data[index] = byte;
    }
    *tail = transfer(0, 1);
    return length;
}

INLINE void flash_address(unsigned command) {
    transfer(0x00, 0);
    transfer(command, 0);
    transfer(FlashAddress >> 16, 0);
    transfer((FlashAddress >> 8) & 255, 0);
    transfer(FlashAddress & 255, 0);
}

INLINE uint8_t saved_byte(unsigned index) {
    return index < 4 ? (uint8_t)(0x52495750 >> (8 * index)) : reply_byte(index - 4);
}

INLINE int restore(void) {
    int valid = 1;
    flash_address(0x03);
    for (unsigned index = 0; index < 4 + PacketLength; ++index) {
        if (transfer(0, index + 1 == 4 + PacketLength) != saved_byte(index)) valid = 0;
    }
    return valid;
}

INLINE void save(void) {
    transfer(0x00, 0);
    transfer(0x06, 1);
    flash_address(0x0A);
    for (unsigned index = 0; index < 4 + PacketLength; ++index)
        transfer(saved_byte(index), index + 1 == 4 + PacketLength);
}

INLINE void fill(unsigned x, unsigned y, unsigned width, unsigned height, uint16_t color) {
    for (unsigned row = y; row < y + height; ++row)
        for (unsigned column = x; column < x + width; ++column)
            VRAM[row * 256 + column] = color;
}

INLINE void glyph(unsigned x, unsigned y, uint32_t mask, unsigned size) {
    for (unsigned row = 0; row < 5; ++row) {
        for (unsigned column = 0; column < 4; ++column) {
            if (mask & 1) fill(x + column * size, y + row * size, size, size, COLOR(31, 31, 31));
            mask >>= 1;
        }
    }
}

INLINE void draw_title(unsigned restored) {
    fill(0, 0, 256, 192, COLOR(2, 4, 7));
    fill(16, 16, 224, 38, COLOR(4, 9, 17));
    glyph(85, 25, GLYPH(1, 1, 1, 1, 15), 4);  // L
    glyph(105, 25, GLYPH(7, 2, 2, 2, 7), 4);  // I
    glyph(125, 25, GLYPH(9, 11, 13, 9, 9), 4); // N
    glyph(145, 25, GLYPH(9, 5, 3, 5, 9), 4);  // K
    if (restored) fill(56, 172, 144, 8, COLOR(4, 20, 12));
}

INLINE void draw_status(unsigned stage) {
    uint16_t color = stage == Passed ? COLOR(3, 18, 8) : COLOR(18, 10, 2);
    if (stage == Failed) color = COLOR(20, 3, 5);
    fill(16, 71, 224, 89, color);
    if (stage == Passed) {
        glyph(51, 96, GLYPH(7, 9, 7, 1, 1), 8);  // P
        glyph(91, 96, GLYPH(6, 9, 15, 9, 9), 8); // A
        glyph(131, 96, GLYPH(14, 1, 6, 8, 7), 8); // S
        glyph(171, 96, GLYPH(14, 1, 6, 8, 7), 8); // S
    }
}

__attribute__((noreturn)) void probe(void) {
    EXMEMCNT &= ~(1 << 11);
    volatile Result *result = (volatile Result *)ResultAddress;
    result->beacons = 0;
    result->sent = 0;
    result->received = 0;
    result->quietFrames = 0;
    transfer(0x08, 0);
    result->cartID = transfer(0, 1);
    result->restored = restore();
    unsigned stage = result->cartID == 0xAA ? Waiting : Failed;
    result->stage = stage;
    result->magic = Magic;

    POWCNT1 |= 0x8003;
    VRAMCNT_A = 0x80;
    DISPCNT = 2 << 16;
    draw_title(result->restored);
    unsigned drawn = 0;
    for (;;) {
        if (drawn != stage) {
            draw_status(stage);
            drawn = stage;
        }
        while (VCOUNT >= 192) {}
        while (VCOUNT < 192) {}
        if (stage == Passed || stage == Failed) continue;

        uint8_t data[PacketLength] = {0};
        uint8_t tail;
        unsigned length = read_packet(data, &tail);
        if (tail != 0) {
            stage = Failed;
        } else if (length == 1 && data[0] == AccessoryBeacon) {
            ++result->beacons;
            result->quietFrames = 0;
            if (result->sent == 0) {
                send_request();
                result->sent = 1;
            }
        } else if (length == PacketLength && stage == Waiting && result->sent == 1) {
            int valid = 1;
            for (unsigned index = 0; index < PacketLength; ++index) {
                result->reply[index] = data[index];
                if (data[index] != reply_byte(index)) valid = 0;
            }
            result->received = 1;
            stage = valid ? ReplyReceived : Failed;
        } else if (length == 0) {
            if (stage == ReplyReceived && ++result->quietFrames == 3) {
                save();
                stage = restore() ? Passed : Failed;
            }
        } else {
            stage = Failed;
        }
        result->stage = stage;
    }
}
