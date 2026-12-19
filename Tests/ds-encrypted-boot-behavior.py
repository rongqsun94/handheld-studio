#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Verify DS secure-area boot, diagnostics and public guest input."""

import argparse
import ctypes as C
import hashlib
import json
import os
from pathlib import Path
import runpy
import struct
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
RTC_TEST = runpy.run_path(str(Path(__file__).with_name("ds-rtc-behavior.py")))
CARTRIDGE_TEST = RTC_TEST["CARTRIDGE"]
BASE_SEED_WORDS = 0x412
WORD_MASK = 0xFFFFFFFF
SECURE_OFFSET = 0x4000
SECURE_SIZE = 0x800
ARM9_BASE = 0x02004000
RAM_BYTES = 4 * 1024 * 1024
UNDEFINED_ARM = 0xE7FFDEFF
CANONICAL_MARKER = struct.pack("<2I", UNDEFINED_ARM, UNDEFINED_ARM)
LITERAL_MARKER = b"encryObj"
VARIANTS = {
    "software": ("melondsds_clock_libretro.dylib", 1, False),
    "slot2": ("melondsds_opengl_libretro.dylib", 1, True),
    "opengl": ("melondsds_opengl_libretro.dylib", 3, False),
    "opengl-slot2": ("melondsds_opengl_libretro.dylib", 3, True),
    "infrared": ("melondsds_infrared_libretro.dylib", 1, False),
}


class FixtureCipher:
    """Generate test ciphertext using only the fallback and patterned test seeds."""

    # Algorithm adapted from melonDS NDSCart.cpp (copyright melonDS team):
    # https://github.com/melonDS-emu/melonDS/blob/16f127dbb587a73371827ce79689c5d237c4b59b/src/NDSCart.cpp
    def __init__(self, id_code, level, patterned_key=False):
        # Deliberately never accept a BIOS image or externally supplied key material.
        self.table = [0x73737373 if patterned_key else 0] * BASE_SEED_WORDS
        key = [id_code, id_code >> 1, (id_code << 1) & WORD_MASK]
        for _ in range(2):
            self.expand(key)
        if level == 3:
            key[1] = (key[1] << 1) & WORD_MASK
            key[2] >>= 1
            self.expand(key)

    def encrypt(self, y, x):
        for round_key in self.table[:16]:
            z = round_key ^ x
            mixed = (self.table[0x12 + (z >> 24)] + self.table[0x112 + ((z >> 16) & 255)]) & WORD_MASK
            mixed ^= self.table[0x212 + ((z >> 8) & 255)]
            mixed = (mixed + self.table[0x312 + (z & 255)]) & WORD_MASK
            x, y = mixed ^ y, z
        return x ^ self.table[16], y ^ self.table[17]

    def expand(self, key):
        key[1:3] = self.encrypt(*key[1:3])
        key[:2] = self.encrypt(*key[:2])
        for index in range(18):
            self.table[index] ^= int.from_bytes(key[index % 2].to_bytes(4, "little"), "big")
        y, x = 0, 0
        for index in range(0, BASE_SEED_WORDS, 2):
            y, x = self.encrypt(y, x)
            self.table[index:index + 2] = x, y

    def encrypt_at(self, area, offset):
        words = struct.unpack_from("<2I", area, offset)
        struct.pack_into("<2I", area, offset, *self.encrypt(*words))


def make_cartridge(path, profile, guest, *, patterned_key=False, plaintext_marker=None):
    # Reuse the original cartridge's slot/save metadata. Move the actual entry code into
    # the encrypted part and wipe the old location, so running it proves decryption worked.
    CARTRIDGE_TEST["nds_diagnostic"](path, profile, guest)
    rom = bytearray(path.read_bytes())
    arm9_end = SECURE_OFFSET + SECURE_SIZE
    rom[arm9_end:arm9_end + len(guest)] = bytes(len(guest))
    struct.pack_into("<I", rom, 0x24, ARM9_BASE + 8)
    struct.pack_into("<I", rom, 0x2C, SECURE_SIZE)
    secure = bytearray(SECURE_SIZE)
    secure[:8] = LITERAL_MARKER if plaintext_marker is None else plaintext_marker
    secure[8:8 + len(guest)] = guest
    if plaintext_marker is None:
        id_code = int.from_bytes(rom[0x0C:0x10], "little")
        inner = FixtureCipher(id_code, 3, patterned_key)
        for offset in range(0, SECURE_SIZE, 8):
            inner.encrypt_at(secure, offset)
        FixtureCipher(id_code, 2, patterned_key).encrypt_at(secure, 0)
        assert secure[8:8 + len(guest)] != guest
    rom[SECURE_OFFSET:arm9_end] = secure
    checksum = CARTRIDGE_TEST["crc16"]
    struct.pack_into("<H", rom, 0x6C, checksum(rom[SECURE_OFFSET:0x8000]))
    struct.pack_into("<H", rom, 0x15E, checksum(rom[:0x15E]))
    path.write_bytes(rom)


def synthetic_system_files(directory, *, wrong_key=False):
    # Both stubs are correctly sized synthetic data with no native BIOS code.
    # melonDS uses its fallback seed for the unrecognized patterned stub.
    system = directory / "melonDS DS"
    system.mkdir(parents=True)
    (system / "bios7.bin").write_bytes((b"\x73" if wrong_key else b"\0") * 0x4000)
    (system / "bios9.bin").write_bytes(bytes(0x1000))
    firmware = bytearray(0x20000)
    firmware[0x08:0x0C] = b"MAC0"
    firmware[0x1D:0x20] = b"\x20\xff\xff"
    struct.pack_into("<H", firmware, 0x20, 0x1FE00 >> 3)
    struct.pack_into("<H", firmware, 0x2C, 0x138)
    for offset in (0x1FE00, 0x1FF00):
        struct.pack_into("<H", firmware, offset + 0x72, CARTRIDGE_TEST["crc16"](firmware[offset:offset + 0x70]))
    (system / "firmware.bin").write_bytes(firmware)


def build_bridge(work):
    bridge = RTC_TEST["make_bridge"](work)
    ptr = C.c_void_p
    sig = C.c_char_p
    for name, arguments, result in (
        ("create_ds", [sig] * 6 + [C.c_bool, ptr, C.c_size_t], ptr),
        ("write_memory", [ptr, C.c_uint, ptr, C.c_size_t], C.c_bool),
        ("set_input", [ptr, C.c_uint16, C.c_int16, C.c_int16, C.c_bool], None),
    ):
        call = getattr(bridge, "rb_" + name)
        call.argtypes, call.restype = arguments, result
    return bridge


def start(bridge, core, resolution, rom, system, saves, *, slot2=None, interpreter=False):
    error = C.create_string_buffer(1024)
    saves.mkdir(exist_ok=True, parents=True)
    gba_path, gba_save = slot2 or (None, None)
    inputs = [os.fsencode(path) if path is not None else None
              for path in (core, rom, gba_path, gba_save, system, saves)]
    if resolution == 1:
        session = bridge.rb_create_ds(*inputs, interpreter, error, len(error))
    else:
        session = bridge.rb_create_ds_high_resolution(*inputs, interpreter, resolution, error, len(error))
    return session, error.value.decode(errors="replace")


def check_missing_files(bridge, *args, **keywords):
    session, error = start(bridge, *args, **keywords)
    if session:
        bridge.rb_destroy(session)
    assert not session and "encrypted" in error and "BIOS" in error, error
    return error


def check_invalid_secure_area(bridge, core, resolution, *args, baseline=False, **keywords):
    session, error = start(bridge, core, resolution, *args, **keywords)
    if session:
        try:
            assert baseline, "Invalid secure area was accepted as a playable session."
            snapshot = C.create_string_buffer(RAM_BYTES)
            assert bridge.rb_read_memory(session, 2, snapshot, len(snapshot))
            offset = ARM9_BASE - 0x02000000
            area = snapshot[offset:offset + SECURE_SIZE]
            if resolution > 1:
                assert area == bytes(SECURE_SIZE), area[:16].hex()
                return "accepted before OpenGL's deferred ARM9 load"
            assert area == struct.pack("<I", UNDEFINED_ARM) * (SECURE_SIZE // 4)
            return "accepted with all 512 ARM9 secure instructions undefined"
        finally:
            bridge.rb_destroy(session)
    assert not baseline, f"Signed baseline unexpectedly rejected the fixture: {error}"
    assert "secure" in error.lower() and "BIOS" in error and "needs native NDS BIOS files" not in error, error
    return error


def check_secure_boot(bridge, core, resolution, *args, guest, **keywords):
    session, error = start(bridge, core, resolution, *args, **keywords)
    assert session, error
    try:
        size = CARTRIDGE_TEST["FLASH_SIZE"]
        assert bridge.rb_memory_size(session, 0) == size
        assert bridge.rb_write_memory(session, 0, b"\xff" * size, size)

        # OpenGL direct boot starts on the first frame after context setup.
        deferred = int(resolution > 1)
        if deferred:
            RTC_TEST["run"](bridge, session, deferred)
        snapshot = C.create_string_buffer(RAM_BYTES)
        assert bridge.rb_read_memory(session, 2, snapshot, len(snapshot))
        offset = ARM9_BASE - 0x02000000
        assert struct.unpack_from("<2I", snapshot, offset) == (UNDEFINED_ARM, UNDEFINED_ARM)
        assert snapshot[offset + 8:offset + 8 + len(guest)] == guest

        RTC_TEST["run"](bridge, session, 25 - deferred)
        assert bridge.rb_read_memory(session, 2, snapshot, len(snapshot))
        probe = struct.unpack_from("<4I", snapshot, CARTRIDGE_TEST["RESULT"] - 0x02000000)
        value = CARTRIDGE_TEST["VALUE"]
        assert probe == (0xAA, 0xFF, value, CARTRIDGE_TEST["MARKER"]), probe
        flash = C.create_string_buffer(size)
        assert bridge.rb_read_memory(session, 0, flash, size)
        assert flash.raw[CARTRIDGE_TEST["FLASH_ADDRESS"]] == value
    finally:
        bridge.rb_destroy(session)


def check_quina(bridge, core, resolution, rom, no_bios, saves, *, slot2):
    session, error = start(bridge, core, resolution, rom, no_bios, saves, slot2=slot2)
    assert session, error

    def run(frames):
        RTC_TEST["run"](bridge, session, frames)

    def touch(x, y, wait):
        pointer_x = int((x / 256 * 2 - 1) * 32764)
        pointer_y = int(50 + y / 192 * 32714)
        bridge.rb_set_input(session, 0, pointer_x, pointer_y, True)
        run(4)
        bridge.rb_set_input(session, 0, 0, 0, False)
        run(wait)

    def tiles():
        frame = bridge.rb_frame(session)
        assert frame.pixels and (frame.width, frame.height) == (256 * resolution, 384 * resolution)
        pixels = C.string_at(frame.pixels, frame.stride * frame.height)
        return tuple(hashlib.sha256(b"".join(
            pixels[row * frame.stride + 54 * 4 * resolution:row * frame.stride + 77 * 4 * resolution]
            for row in range(y * resolution, (y + 22) * resolution)
        )).hexdigest() for y in (6, 219))

    try:
        run(179)
        bridge.rb_set_input(session, 1 << 3, 0, 0, False)
        run(2)
        bridge.rb_set_input(session, 0, 0, 0, False)
        run(53)
        touch(110, 50, 68)
        before = tiles()
        touch(18, 99, 23)
        after = tiles()
        assert all(a != b for a, b in zip(before, after)), (before, after)
        return " ".join(f"{a[:12]}->{b[:12]}" for a, b in zip(before, after))
    finally:
        bridge.rb_destroy(session)


def check_audit(app, valid, literal, tampered, mismatched, stubs, wrong, *, baseline):
    def run(rom, system=None):
        inputs = [rom]
        options = []
        if system is not None:
            inputs += sorted((system / "melonDS DS").glob("*.bin"))
            options = ["--ds-system", system]
        original = {path: path.read_bytes() for path in inputs}
        audit = app / "Helpers/HandheldAudit"
        result = subprocess.run([audit, "--boot", *options, rom], check=True,
                                text=True, capture_output=True, timeout=30)
        report = json.loads(result.stdout)
        if system is not None:
            assert report["dsSystem"]["status"] == "complete", report.get("dsSystem")
        assert len(report["files"]) == 1 and report["files"][0].get("catalogTitleID") is None
        assert all(title["nativeBootFiles"] == 0 for title in report["titles"])
        assert {path: path.read_bytes() for path in inputs} == original
        return report["files"][0]["boot"]

    assert run(valid, stubs)["status"] == "rendered"
    missing = run(valid)
    assert missing["status"] == "rejected" and missing.get("requirement") == "nativeDSSystemFiles", missing
    literal_result = run(literal)
    if baseline:
        assert literal_result["status"] == "rejected" and literal_result.get("requirement") == "nativeDSSystemFiles"
    else:
        assert literal_result["status"] == "rendered", literal_result
    print(f"Packaged audit plaintext marker: {literal_result}", flush=True)
    for label, rom, system in (("tampered cart", tampered, stubs), ("wrong BIOS", mismatched, wrong)):
        result = run(rom, system)
        if baseline:
            # Older cores started a session with unusable ARM9 instructions. The
            # worker could then report blank frames or crash while trying to run it.
            assert result["status"] in {"rendered", "workerFailed"}, (label, result)
        else:
            assert result["status"] == "invalidDSSecureArea" and not result.get("requirement"), (label, result)
            assert "secure" in result.get("detail", "").lower(), (label, result)
        print(f"Packaged audit {label}: {result}", flush=True)
    print("PASS packaged audit distinguishes missing files and preserves all inputs", flush=True)


def corrupt_cart(source, destination):
    broken = bytearray(source.read_bytes())
    broken[SECURE_OFFSET] ^= 1
    # Isolate the encrypted identifier failure from a purely structural CRC mismatch.
    checksum = CARTRIDGE_TEST["crc16"]
    struct.pack_into("<H", broken, 0x6C, checksum(broken[SECURE_OFFSET:0x8000]))
    struct.pack_into("<H", broken, 0x15E, checksum(broken[:0x15E]))
    destination.write_bytes(broken)


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--app", type=Path, default=ROOT / "dist/Handheld Studio.app")
    cli.add_argument("--cores", type=Path, help="exercise staged cores separately from the packaged audit")
    cli.add_argument("--infrared-core", type=Path,
                     help="verify one infrared dylib using generated fixtures without a packaged app")
    cli.add_argument("--mode", action="append", choices=VARIANTS)
    cli.add_argument("--baseline", action="store_true", help="verify the old silent secure-area failure")
    cli.add_argument("--skip-audit", action="store_true")
    args = cli.parse_args()
    app = args.app.resolve() / "Contents"
    cores = args.cores or app / "Resources/Cores" / os.uname().machine
    variants = args.mode or VARIANTS
    if args.infrared_core:
        if args.cores or args.mode or args.baseline:
            cli.error("--infrared-core cannot be combined with --cores, --mode, or --baseline")
        if not args.infrared_core.is_file():
            cli.error(f"missing infrared dylib: {args.infrared_core}")
        variants = ("infrared",)
        samples = None
        for name in tuple(os.environ):
            if name.startswith("HANDHELD_DS_"):
                del os.environ[name]
    else:
        samples = app / "Resources/Test Games"
        if not (samples / "quina.nds").is_file():
            samples = ROOT / ".build/fixtures"
        assert all((samples / name).is_file() for name in ("quina.nds", "varooom-3d.gba"))
        build = subprocess.check_output(
            ["/usr/libexec/PlistBuddy", "-c", "Print CFBundleVersion", app / "Info.plist"], text=True).strip()
        print(f"Signed application build {build}; cores {cores}", flush=True)

    with tempfile.TemporaryDirectory(prefix="handheld-ds-encrypted-") as temporary:
        scratch = Path(temporary)
        bridge = build_bridge(scratch)
        guest = CARTRIDGE_TEST["compile_guest"](scratch, True, True)
        rom = scratch / "encrypted-original.nds"
        make_cartridge(rom, "IRBJ", guest)
        decrypted = scratch / "already-decrypted.nds"
        make_cartridge(decrypted, "IRBJ", guest, plaintext_marker=CANONICAL_MARKER)
        literal = scratch / "already-decrypted-literal.nds"
        make_cartridge(literal, "IRBJ", guest, plaintext_marker=LITERAL_MARKER)
        mismatched = scratch / "encrypted-with-another-key.nds"
        make_cartridge(mismatched, "IRBJ", guest, patterned_key=True)
        tampered = scratch / "tampered-original.nds"
        corrupt_cart(rom, tampered)
        missing = scratch / "no-system-files"
        missing.mkdir()
        stubs = scratch / "synthetic-system-files"
        synthetic_system_files(stubs)
        wrong = scratch / "wrong-but-correct-size-bios"
        synthetic_system_files(wrong, wrong_key=True)
        if not args.infrared_core and not args.skip_audit:
            audit_rom = scratch / "non-catalog-original.nds"
            make_cartridge(audit_rom, "XQ7J", guest)
            audit_literal = scratch / "non-catalog-literal.nds"
            make_cartridge(audit_literal, "XQ7J", guest, plaintext_marker=LITERAL_MARKER)
            audit_mismatched = scratch / "non-catalog-another-key.nds"
            make_cartridge(audit_mismatched, "XQ7J", guest, patterned_key=True)
            bad_audit_rom = scratch / "non-catalog-tampered.nds"
            corrupt_cart(audit_rom, bad_audit_rom)
            check_audit(app, audit_rom, audit_literal, bad_audit_rom, audit_mismatched, stubs, wrong,
                        baseline=args.baseline)
        for variant in variants:
            filename, resolution, use_slot2 = VARIANTS[variant]
            unified = "melondsds_unified_libretro.dylib"
            if variant != "infrared" and not args.baseline and (cores / unified).is_file():
                filename = unified
            core = (args.infrared_core or cores / filename).resolve()
            assert core.is_file(), core
            work = scratch / variant
            work.mkdir()
            slot2 = None
            if use_slot2:
                gba_save = work / "Slot-2 Working.sav"
                gba_save.write_bytes(b"\xff" * 32768)
                slot2 = (samples / "varooom-3d.gba", gba_save)
            print(f"=== {variant} {core} {hashlib.sha256(core.read_bytes()).hexdigest()} ===", flush=True)
            outcome = check_missing_files(bridge, core, resolution, rom, missing, work / "missing", slot2=slot2)
            print(f"Missing system: {outcome}", flush=True)
            for label, card, system in (("tampered cart", tampered, stubs), ("wrong BIOS", mismatched, wrong)):
                outcome = check_invalid_secure_area(
                    bridge, core, resolution, card, system, work / label, baseline=args.baseline, slot2=slot2)
                print(f"{label}: {outcome}", flush=True)
            for interpreter in (False, True):
                mode = "interpreter requested" if interpreter else "core default"
                check_secure_boot(bridge, core, resolution, rom, stubs, work / mode, guest=guest,
                                  slot2=slot2, interpreter=interpreter)
                print(f"PASS {mode}: decrypted ARM9 entry executed, checked IR chip ID, wrote Flash", flush=True)
            check_secure_boot(bridge, core, resolution, decrypted, missing, work / "already-decrypted",
                              guest=guest, slot2=slot2)
            print("PASS already-decrypted ARM9 entry and cartridge Flash without native files", flush=True)
            if args.baseline:
                outcome = check_missing_files(bridge, core, resolution, literal, missing, work / "literal", slot2=slot2)
                print(f"Plaintext literal marker rejected by the baseline: {outcome}", flush=True)
            else:
                check_secure_boot(bridge, core, resolution, literal, missing, work / "literal", guest=guest, slot2=slot2)
                print("PASS plaintext encryObj ARM9 entry and cartridge Flash without native files", flush=True)
            if samples is not None:
                regions = check_quina(bridge, core, resolution, samples / "quina.nds", missing, work / "public", slot2=slot2)
                print(f"PASS public Quina with built-in files, touch changed both framebuffer regions: {regions}", flush=True)


if __name__ == "__main__":
    main()
