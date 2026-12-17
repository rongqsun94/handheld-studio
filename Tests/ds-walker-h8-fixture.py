#!/usr/bin/env python3
"""Generate original H8/38606F firmware and EEPROM images for the DS infrared accessory test."""

import argparse
from pathlib import Path


ROM_SIZE = 48 * 1024
EEPROM_SIZE = 64 * 1024
RESET_ENTRY = 0x0100
EEPROM_SEED_ADDRESS = 0x4219
EEPROM_SEED_BYTE = 0x69
EEPROM_RESULT_ADDRESS = 0x4220
EEPROM_RESULT = b"H8PASS"
BEACON = 0x56
REQUEST = bytes.fromhex("50 AB 2A E4 B1 87 93 E5")
REPLY = bytes.fromhex("52 A8 C0 D5 7E 69 18 0B")

CKSTPR1, CKSTPR2 = 0xFFFA, 0xFFFB
SMR, BRR, SCR, TDR, SSR, RDR, IRCR = 0xFF98, 0xFF99, 0xFF9A, 0xFF9B, 0xFF9C, 0xFF9D, 0xFFA7
SSMR, SSER, SSSR, SSRDR, SSTDR = 0xF0E2, 0xF0E3, 0xF0E4, 0xF0E9, 0xF0EB
PDR1, PDR9 = 0xFFD4, 0xFFDC
TDRE, RDRF = 0x80, 0x40
R0L, R1L = 8, 9


class Firmware:
    """Encode the H8/300H instructions used by this diagnostic."""

    def __init__(self):
        self.code = bytearray()
        self.labels = {}
        self.destinations = []

    def emit(self, *code):
        self.code.extend(code)

    def label(self, name):
        assert name not in self.labels
        self.labels[name] = RESET_ENTRY + len(self.code)

    def load(self, register, address):
        if address >= 0xFF00:
            self.emit(0x20 | register, address & 0xFF)
        else:
            self.emit(0x6A, register, address >> 8, address & 0xFF)

    def store(self, register, address):
        if address >= 0xFF00:
            self.emit(0x30 | register, address & 0xFF)
        else:
            self.emit(0x6A, 0x80 | register, address >> 8, address & 0xFF)

    def write(self, address, value):
        self.emit(0xF0 | R0L, value)  # MOV.B #value,R0L
        self.store(R0L, address)

    def wait_flag(self, address, flag):
        start = len(self.code)
        self.load(R1L, address)
        self.emit(0xE0 | R1L, flag)  # AND.B #flag,R1L
        self.emit(0x47, (start - len(self.code) - 2) & 0xFF)  # BEQ back to register read

    def jump(self, label):
        self.destinations.append((len(self.code) + 2, label))
        self.emit(0x5A, 0, 0, 0)  # JMP @aa:24

    def expect(self, register, value, mismatch="idle"):
        self.emit(0xA0 | register, value)  # CMP.B #value,Rn
        self.emit(0x47, 4)  # BEQ past failure jump
        self.jump(mismatch)

    def spi_write(self, values):
        for value in values:
            self.write(SSTDR, value)
            self.wait_flag(SSSR, 0x04)

    def open_eeprom_read(self, address):
        self.write(PDR1, 0x01)
        self.spi_write(b"\x03" + address.to_bytes(2, "big"))
        self.load(R0L, SSRDR)  # Clear a stale receive flag before starting a read.
        self.write(SSER, 0x40)

    def check_eeprom_bytes(self, expected, mismatch="idle"):
        for value in expected:
            self.wait_flag(SSSR, 0x02)
            self.load(R0L, SSRDR)
            self.expect(R0L, value, mismatch)

    def deselect_eeprom(self):
        self.write(PDR1, 0x05)
        self.write(SSER, 0x80)
        self.emit(*([0x00, 0x00] * 32))  # Leave chip select high for an SSU cycle.

    def infrared_send(self, values):
        for value in values:
            self.wait_flag(SSR, TDRE)
            self.write(TDR, value)
            # Allow a complete 8N1 byte between writes in the SCI3 model.
            self.emit(0xF0 | R1L, 100)  # MOV.B #100,R1L
            self.emit(0x1A, R1L, 0x46, 0xFC)  # DEC.B R1L / BNE loop

    def draw_mark(self, x, page, columns):
        self.write(PDR1, 0x04)  # LCD chip select on, command mode.
        self.spi_write((0xE1, 0xB0 | page, x & 0x0F, 0x10 | x >> 4))
        self.write(PDR1, 0x06)  # LCD chip select on, data mode.
        self.spi_write(value for column in columns for value in (column, column))
        self.write(PDR1, 0x05)

    def build(self):
        for offset, target in self.destinations:
            self.code[offset:offset + 2] = self.labels[target].to_bytes(2, "big")
        image = bytearray(b"\xFF" * ROM_SIZE)
        image[:2] = RESET_ENTRY.to_bytes(2, "big")
        image[RESET_ENTRY:RESET_ENTRY + len(self.code)] = self.code
        return bytes(image)


def diagnostic_rom():
    program = Firmware()
    program.write(PDR1, 0x05)  # Deselect EEPROM and LCD (both active-low).
    program.write(PDR9, 0x01)  # Deselect accelerometer.
    program.write(CKSTPR1, 0x40)  # Enable SCI3.
    program.write(CKSTPR2, 0x10)  # Enable SSU.
    program.write(SSMR, 0x03)
    program.write(SSSR, 0xFF)
    program.write(SSER, 0x80)  # SSU transmitter enabled.
    program.open_eeprom_read(EEPROM_SEED_ADDRESS)
    program.check_eeprom_bytes((EEPROM_SEED_BYTE,))
    program.deselect_eeprom()

    program.open_eeprom_read(EEPROM_RESULT_ADDRESS)
    program.check_eeprom_bytes(EEPROM_RESULT, mismatch="new_eeprom")
    program.deselect_eeprom()
    program.draw_mark(18, 4, (0x7F, 0x09, 0x19, 0x29, 0x46))  # Restored R marker.
    program.jump("start_infrared")
    program.label("new_eeprom")
    program.deselect_eeprom()

    program.label("start_infrared")
    program.write(SMR, 0x00)  # 8N1, internal clock.
    program.write(BRR, 0x00)
    program.write(IRCR, 0x80)
    program.write(SSR, 0x00)  # Initialize transmit-empty with transmitter disabled.
    program.write(SCR, 0x30)  # Enable receive and transmit without interrupts.
    program.infrared_send(bytes((BEACON,)))
    for value in REQUEST:
        program.wait_flag(SSR, RDRF)
        program.load(R0L, RDR)
        program.expect(R0L, value)
    program.infrared_send(REPLY)

    program.write(PDR1, 0x01)
    program.spi_write(b"\x06")  # EEPROM write enable.
    program.deselect_eeprom()
    program.write(PDR1, 0x01)
    program.spi_write(b"\x02" + EEPROM_RESULT_ADDRESS.to_bytes(2, "big") + EEPROM_RESULT)
    program.write(PDR1, 0x05)

    # Render a small custom OK mark on the NT7508 after the EEPROM write.
    glyph_columns = (0x3E, 0x41, 0x41, 0x41, 0x3E, 0x00, 0x7F, 0x08, 0x14, 0x22, 0x41)
    program.draw_mark(42, 3, glyph_columns)
    program.label("idle")
    program.emit(0x40, 0xFE)  # BRA to self.
    return program.build()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path)
    output = parser.parse_args().output
    output.mkdir(parents=True, exist_ok=True)
    (output / "Accessory-Diagnostic.bin").write_bytes(diagnostic_rom())
    eeprom = bytearray(b"\xFF" * EEPROM_SIZE)
    eeprom[EEPROM_SEED_ADDRESS] = EEPROM_SEED_BYTE
    (output / "Accessory-EEPROM.bin").write_bytes(eeprom)


if __name__ == "__main__":
    main()
