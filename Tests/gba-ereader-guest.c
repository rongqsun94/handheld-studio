// SPDX-License-Identifier: CC0-1.0
#include <stdint.h>

#define REG8(a) (*(volatile uint8_t *)(a))
#define REG16(a) (*(volatile uint16_t *)(a))
#define SCANNER_CONTROL REG8(0x0E00FFB0)
#define SCANNER_LINE REG8(0x0E00FFB1)
#define SIO_CONTROL REG16(0x04000128)
#define SIO_SEND REG16(0x0400012A)
#define FLASH_COMMAND REG8(0x0E005555)
#define FLASH_UNLOCK REG8(0x0E002AAA)
#define FRAMEBUFFER ((volatile uint16_t *)0x06000000)
#define OPTICAL_WORDS ((volatile uint16_t *)0x0DFC0000)
#define PIXELS ((uint8_t *)0x02002000)
#define INLINE static inline __attribute__((always_inline))
#define GLYPH(a, b, c, d, e) ((a) | ((b) << 4) | ((c) << 8) | ((d) << 12) | ((e) << 16))

enum { Blank = 0, CardA = 1, CardB = 2, BadScan = 3 };
enum { ColumnCount = 107, StripeOrigin = 156, Lines = 132, Ack = 0xCA71 };

INLINE void wait_frame(void) {
    while (REG16(0x04000006) >= 160) {}
    while (REG16(0x04000006) < 160) {}
}

INLINE void scanner_byte(unsigned value) {
    for (unsigned bit = 0x80; bit; bit >>= 1) {
        unsigned data = 4 | ((value & bit) != 0);
        SCANNER_CONTROL = data;
        SCANNER_CONTROL = data | 2;
        SCANNER_CONTROL = data;
    }
}

INLINE void scanner_setup(void) {
    // Start the two-wire register write and store the vertical scan period.
    SCANNER_CONTROL = 7;
    SCANNER_CONTROL = 6;
    SCANNER_CONTROL = 4;
    scanner_byte(0x22);
    scanner_byte(0x14);
    scanner_byte(0);
    scanner_byte(Lines);
    SCANNER_CONTROL = 6;
    SCANNER_CONTROL = 7;
    SCANNER_CONTROL = 0;
}

INLINE void read_stripe(void) {
    SCANNER_CONTROL = 0x10;
    for (unsigned line = 0; line < 2 * Lines; ++line)
        SCANNER_LINE = 0;
    // The third stripe overlaps all encoded dots of the first raw dotcode block.
    unsigned scanline = 0;
    uint8_t *row = PIXELS;
    for (unsigned y = 0; y < 40; ++y) {
        while (scanline < 11 + 3 * y) {
            SCANNER_LINE = 0;
            ++scanline;
        }
        for (unsigned x = 0; x < ColumnCount; ++x) {
            unsigned sample = 3 * x;
            unsigned shift = (sample & 15) ^ 8;
            row[x] = (OPTICAL_WORDS[19 - (sample >> 4)] >> shift) & 1;
        }
        row += ColumnCount;
    }
    while (scanline < Lines) {
        SCANNER_LINE = 0;
        ++scanline;
    }
    SCANNER_CONTROL = 0;
}

INLINE int decode_nibble(unsigned symbols) {
    if (symbols == 16) return 15;
    if (symbols == 18) return 3;
    if (symbols == 20) return 11;
    if (symbols == 22) return 7;
    if (symbols == 17) return 14;
    if (symbols <= 13 && symbols != 3 && symbols != 7 && symbols != 11) return (int)symbols;
    return -1;
}

INLINE unsigned classify_card(unsigned quiet_columns) {
    unsigned count = 0, symbols = 0, high = 0, matches_a = 0, matches_b = 0;
    for (unsigned row = 4; row < 36; ++row) {
        unsigned edge = (row < 7 || row >= 33) ? 7 : 3;
        unsigned width = edge == 7 ? 26 : 34;
        const uint8_t *data = PIXELS + row * ColumnCount + 200 + edge - StripeOrigin + quiet_columns;
        for (unsigned x = 0; x < width; ++x) {
            symbols = (symbols << 1) | data[x];
            ++count;
            if (count % 5) continue;
            int value = decode_nibble(symbols);
            if (value < 0) return BadScan;
            if (count % 10) {
                high = (unsigned)value << 4;
            } else {
                unsigned index = count / 10 - 1;
                unsigned byte = high | (unsigned)value;
                matches_a += byte == ((0x41 + 29 * index) & 0xFF);
                matches_b += byte == ((0x92 - 11 * index) & 0xFF);
            }
            symbols = 0;
        }
    }
    if (matches_a == 104) return CardA;
    if (matches_b == 104) return CardB;
    return Blank;
}

INLINE unsigned identify_card(void) {
    unsigned raw = classify_card(0);
    if (raw == CardA || raw == CardB) return raw;
    unsigned raster = classify_card(2);  // The classic bitmap has two leading quiet columns.
    return raster == CardA || raster == CardB ? raster : raw;
}

INLINE void save_byte(unsigned offset, uint8_t value) {
    FLASH_COMMAND = 0xAA;
    FLASH_UNLOCK = 0x55;
    FLASH_COMMAND = 0xA0;
    REG8(0x0E000000 + offset) = value;
}

INLINE void fill(unsigned x, unsigned y, unsigned width, unsigned height, uint16_t color) {
    for (unsigned r = y; r < y + height; ++r)
        for (unsigned c = x; c < x + width; ++c)
            FRAMEBUFFER[r * 240 + c] = color;
}

INLINE void glyph(unsigned x, unsigned y, unsigned dots) {
    for (unsigned row = 0; row < 5; ++row) {
        for (unsigned column = 0; column < 4; ++column) {
            if (dots & 1) fill(x + 4 * column, y + 4 * row, 4, 4, 0x7FFF);
            dots >>= 1;
        }
    }
}

INLINE void status(unsigned card, unsigned linked) {
    fill(0, 0, 240, 160, 0x2083);
    fill(17, 18, 206, 28, 0x3486);
    if (IS_READER) {
        glyph(80, 22, GLYPH(14, 1, 6, 8, 7));
        glyph(101, 22, GLYPH(14, 1, 1, 1, 14));
        glyph(122, 22, GLYPH(6, 9, 15, 9, 9));
        glyph(143, 22, GLYPH(9, 11, 13, 9, 9));
    } else {
        glyph(80, 22, GLYPH(1, 1, 1, 1, 15));
        glyph(101, 22, GLYPH(7, 2, 2, 2, 7));
        glyph(122, 22, GLYPH(9, 11, 13, 9, 9));
        glyph(143, 22, GLYPH(9, 5, 3, 5, 9));
    }
    fill(17, 60, 206, 78, card == Blank ? 0x0198 : (card == BadScan ? 0x009C : 0x1A24));
    if (card == CardA || card == CardB) {
        glyph(66, 87, GLYPH(7, 9, 7, 1, 1));
        glyph(87, 87, GLYPH(6, 9, 15, 9, 9));
        glyph(108, 87, GLYPH(14, 1, 6, 8, 7));
        glyph(129, 87, GLYPH(14, 1, 6, 8, 7));
        glyph(157, 87, card == CardA ? GLYPH(6, 9, 15, 9, 9) : GLYPH(7, 9, 7, 9, 7));
    }
    if (linked) fill(52, 143, 136, 7, 0x1EE0);
}

INLINE unsigned card_word(unsigned card) {
    return card == CardA ? 0x3141 : (card == CardB ? 0x6292 : 0);
}

__attribute__((noreturn)) void probe(void) {
    REG16(0x04000000) = 0x0403;
    REG16(0x04000134) = 0;
    SIO_CONTROL = 0x2003;
    SIO_SEND = IS_READER ? 0 : Ack;
    unsigned card = Blank, linked = 0, was_pressed = 0;
    if (IS_READER) {
        scanner_setup();
        read_stripe();  // Establish the empty swipe and prime the mechanism for a queued card.
        card = identify_card();
    }
    status(card, linked);
    for (;;) {
        wait_frame();
        if (IS_READER) {
            unsigned pressed = !(REG16(0x04000130) & 1);
            if (pressed && !was_pressed) {
                read_stripe();
                card = identify_card();
                if (card == CardA || card == CardB) {
                    save_byte(0x1234 + card, card == CardA ? 0x41 : 0x92);
                    SIO_SEND = card_word(card);
                }
                linked = 0;
                status(card, linked);
            }
            was_pressed = pressed;
        }
        unsigned control = SIO_CONTROL;
        if ((control & 0x88) != 0x08) continue;
        unsigned local = REG16(0x04000120 + ((control & 4) >> 1));
        unsigned peer = REG16(0x04000122 - ((control & 4) >> 1));
        if (IS_READER) {
            if (!linked && peer == Ack && card_word(card) && local == card_word(card)) {
                linked = 1;
                status(card, linked);
            }
        } else {
            unsigned received = peer == card_word(CardA) ? CardA : (peer == card_word(CardB) ? CardB : Blank);
            if (local == Ack && received && received != card) {
                card = received;
                save_byte(0x2345 + card, card == CardA ? 0x41 : 0x92);
                status(card, 1);
            }
        }
        if (!(control & 4)) SIO_CONTROL = control | 0x80;
    }
}
