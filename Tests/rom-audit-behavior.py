#!/usr/bin/env python3
"""Exercise HandheldAudit with synthetic headers and one open fixture per platform."""

import argparse
import hashlib
import json
import os
import platform
import shutil
import struct
import subprocess
import tempfile
import unicodedata
from pathlib import Path


PROJECT = Path(__file__).resolve().parents[1]
APP_CONTENTS = PROJECT / "dist" / "Handheld Studio.app" / "Contents"
CATALOG = PROJECT / "Resources" / "PokemonCatalog.json"
FIXTURES = {
    "dmg-acid2.gb": ("dmg-acid2.gb", "gb", (160, 144)),
    "conways-conquerors.gbc": ("conways-conquerors.gb", "gbc", (160, 144)),
    "varooom-3d.gba": ("varooom-3d.gba", "gba", (240, 160)),
    "quina.nds": ("quina.nds", "nds", (256, 384)),
    "2048-3ds.3dsx": ("2048-3ds.3dsx", "3ds", None),
    "2048-switch.nro": ("2048-switch.nro", "switch", None),
}


def gba_header(code):
    header = bytearray(0xC0)
    header[0xA0:0xAC] = b"AUDIT-HEADER"
    header[0xAC:0xB0] = code
    header[0xB0:0xB3] = b"01\x96"
    header[0xBD] = (-sum(header[0xA0:0xBD]) - 0x19) % 256
    return header


def ds_header(code, secure_area_probe=False):
    header = bytearray(0x20000 if secure_area_probe else 0x160)
    header[:12] = b"AUDIT-HEADER"
    header[12:18] = code + b"01"
    if secure_area_probe:
        struct.pack_into("<8I", header, 0x20, 0x4000, 0x02004800, 0x02004000, 0x804,
                         0xC000, 0x02380000, 0x02380000, 4)
        struct.pack_into("<2I", header, 0x80, len(header), 0x4000)
        # The core checks the logo CRC field. The diagnostic carries no logo bytes.
        struct.pack_into("<H", header, 0x15C, 0xCF56)
        struct.pack_into("<I", header, 0x4800, 0xEAFFFFFE)
        struct.pack_into("<I", header, 0xC000, 0xEAFFFFFE)
    struct.pack_into("<H", header, 0x15E, ds_header_crc(header))
    return header


def ds_header_crc(header):
    crc = 0xFFFF
    for byte in header[:0x15E]:
        crc ^= byte
        for _ in range(8):
            last_bit = crc % 2
            crc //= 2
            if last_bit:
                crc ^= 0xA001
    return crc


def ncch(program_id):
    header = bytearray(0x200)
    header[0x100:0x104] = b"NCCH"
    struct.pack_into("<I", header, 0x104, 1)
    struct.pack_into("<Q", header, 0x108, 0x0004000000055E00)
    struct.pack_into("<Q", header, 0x118, program_id)
    return header


def ncsd(program_id):
    header = bytearray(0x400)
    header[0x100:0x104] = b"NCSD"
    struct.pack_into("<II", header, 0x120, 2, 1)
    return header + ncch(program_id)


def switch_partition(entries, hashed=False):
    rows = bytearray()
    names = bytearray()
    payload = bytearray()
    for name, contents in entries:
        rows.extend(struct.pack("<QQI", len(payload), len(contents), len(names)))
        if hashed:
            hashed_contents = contents[:0x200]
            rows.extend(struct.pack("<IQ", len(hashed_contents), 0))
            rows.extend(hashlib.sha256(hashed_contents).digest())
        else:
            rows.extend(bytes(4))
        names.extend(name.encode("ascii") + b"\0")
        payload.extend(contents)
    if hashed:
        names.extend(bytes((-(16 + len(rows) + len(names))) % 0x200))
    magic = b"HFS0" if hashed else b"PFS0"
    header = struct.pack("<4sIII", magic, len(entries), len(names), 0) + rows + names
    return header + payload, len(header)


def switch_card(partitions):
    root, root_header_size = switch_partition(partitions, hashed=True)
    header = bytearray(0xF000)
    header[0x100:0x104] = b"HEAD"
    # This challenge-response identifier must never be matched as a game Title ID.
    struct.pack_into("<Q", header, 0x110, 0x0100A3D008C5C000)
    struct.pack_into("<QQ", header, 0x130, len(header), root_header_size)
    header[0x140:0x160] = hashlib.sha256(root[:root_header_size]).digest()
    return header + root


def verify_switch_containers(audit, catalog, cores, workspace):
    folder = workspace / "Switch Container Headers"
    folder.mkdir()
    # The placeholder archive exercises the table offsets and external engine handoff.
    archive = ("0123456789abcdef0123456789abcdef.nca", bytes(0x400))
    secure, _ = switch_partition([archive], hashed=True)
    empty_secure, _ = switch_partition([(archive[0], b"")], hashed=True)
    normal, _ = switch_partition([], hashed=True)
    card = switch_card([("secure", secure), ("normal", normal)])
    wrong_root_size = bytearray(card)
    root_size, = struct.unpack_from("<Q", card, 0x138)
    struct.pack_into("<Q", wrong_root_size, 0x138, root_size + 1)
    packed, _ = switch_partition([archive, ("title.tik", b"testing only")])
    readme_package, _ = switch_partition([("README.txt", b"audit placeholder")])
    metadata = bytearray(0xC0)
    metadata[:4] = b"META"
    metadata[0x80:0x84] = b"ACI0"
    struct.pack_into("<II", metadata, 0x70, 0x80, 0x40)
    struct.pack_into("<Q", metadata, 0x90, 0x0100000012AB1000)
    standalone, _ = switch_partition([("main", b"NSO0"), ("main.npdm", metadata)])
    bad_name = bytearray(packed)
    struct.pack_into("<I", bad_name, 16 + 16, 0xFFFFFFFF)
    oversized_header = struct.pack("<4sIII", b"PFS0", 65536, 1, 0)
    oversized = oversized_header + bytes(65536 * 24 + 1)
    xci_fields = {"hasCardInitialData": False, "hasNormalPartition": True,
                  "entryCount": 1, "contentArchiveCount": 1}
    fixtures = {
        "cartridge.XCI": (card, "readByEngine", xci_fields),
        "card-with-initial-data.xci": (bytes(0x1000) + card, "readByEngine",
                                       {**xci_fields, "hasCardInitialData": True}),
        "HEAD-only.xci": (bytes(0x100) + b"HEAD", "invalid", {"issue": "truncated"}),
        "bad-root-size.xci": (wrong_root_size, "invalid", {"issue": "invalidFileTable"}),
        "missing-secure.xci": (switch_card([("normal", normal)]), "invalid",
                               {"issue": "missingSecurePartition", "hasNormalPartition": True,
                                "hasCardInitialData": False}),
        "outside-secure.xci": (switch_card([("secure", secure[:-1]), ("normal", normal)]), "invalid",
                               {"issue": "truncated", "hasNormalPartition": True, "hasCardInitialData": False}),
        "empty-archive.xci": (switch_card([("secure", empty_secure), ("normal", normal)]), "invalid",
                              {**xci_fields, "issue": "emptyContent", "contentArchiveCount": 0}),
        "packed-content.NSP": (packed, "readByEngine", {"entryCount": 2, "contentArchiveCount": 1}),
        "standalone.nsp": (standalone, "readByEngine", {"entryCount": 2, "contentArchiveCount": 0,
                                                       "hasStandaloneProgram": True,
                                                       "standaloneTitleID": "0100000012AB1000"}),
        "PFS0-only.nsp": (b"PFS0", "invalid", {"issue": "truncated"}),
        "readme-only.nsp": (readme_package, "invalid", {"issue": "emptyContent", "entryCount": 1,
                                                      "contentArchiveCount": 0}),
        "short-content.nsp": (packed[:-1], "invalid", {"issue": "truncated"}),
        "invalid-name.nsp": (bad_name, "invalid", {"issue": "invalidFileTable"}),
        "truncated-oversized-index.nsp": (oversized_header, "invalid", {"issue": "truncated"}),
        "oversized-index.nsp": (oversized, "readByEngine", {"issue": "tableTooLarge"}),
    }
    for name, (contents, _, _) in fixtures.items():
        (folder / name).write_bytes(contents)
    files, titles, ds_system = run_audit(audit, catalog, cores, workspace, "--boot", folder)
    assert ds_system is None
    assert set(files) == {folder / name for name in fixtures}, files
    for name, (contents, header, fields) in fixtures.items():
        path = folder / name
        entry = files[path]
        inspection = entry["inspection"]
        assert inspection == {
            "platform": "switch", "header": header,
            "switchContainer": {"format": path.suffix[1:].lower(), **fields},
        }, entry
        assert "catalogTitleID" not in entry, entry
        boot_status = "externalEngineRequired" if header == "readByEngine" else "skippedHeader"
        assert entry["boot"]["status"] == boot_status, entry
        assert path.read_bytes() == contents, path
    assert all(title["matchingFiles"] == title["nativeBootFiles"] == 0 for title in titles.values())


def expected(platform_name, header, kind=None, value=None, match=None):
    inspection = {"platform": platform_name, "header": header}
    if kind:
        inspection["identity"] = {"kind": kind, "value": value}
    return inspection, match


def write_headers(folder, fixtures):
    nested = folder / "Nested Headers"
    nested.mkdir()
    gba = gba_header(b"BPRJ")
    gba_bad = bytearray(gba)
    gba_bad[0xBD] ^= 1
    ds = ds_header(b"IRDJ")
    ds_bad = bytearray(ds)
    ds_bad[0x15E] ^= 1
    wrapped = ncsd(0x0004000000055D00)
    entries = {
        "plain.GBA": (gba, expected("gba", "valid", "cartCode", "BPRJ", "firered")),
        "bad-checksum.gba": (gba_bad, expected("gba", "invalid")),
        "truncated.gba": (gba[:0xBD], expected("gba", "invalid")),
        "different-platform.gba": (
            gba_header(b"IRDJ"), expected("gba", "valid", "cartCode", "IRDJ"),
        ),
        "ordinary.nds": (ds, expected("nds", "valid", "cartCode", "IRDJ", "white-2")),
        "bad-crc.nds": (ds_bad, expected("nds", "invalid")),
        "truncated.nds": (ds[:0x15F], expected("nds", "invalid")),
        "raw.cxi": (
            ncch(0x0004000000055D00), expected("3ds", "valid", "titleId", "0004000000055D00", "x"),
        ),
        "wrapped.3ds": (wrapped, expected("3ds", "valid", "titleId", "0004000000055D00", "x")),
        "partition-outside-file.cci": (wrapped[:-1], expected("3ds", "invalid")),
        "empty-program-id.cxi": (ncch(0), expected("3ds", "valid")),
        "Pokémon Scarlet.nro": (b"NRO0" + bytes(0x1C), expected("switch", "invalid")),
    }
    expectations = {}
    for name, (contents, outcome) in entries.items():
        path = nested / name
        path.write_bytes(contents)
        expectations[path] = outcome
    title_only = folder / "Pokémon 火红 BPRJ.gba"
    shutil.copyfile(fixtures / "varooom-3d.gba", title_only)
    expectations[title_only] = expected("gba", "valid", "cartCode", "SV3D")
    (folder / "notes.txt").write_text("Unsupported extensions are skipped by directory inventory.")
    return expectations


def run_audit(audit, catalog, cores, workspace, *arguments):
    command = [audit, "--catalog", catalog, "--cores", cores, *arguments]
    result = subprocess.run(
        command, cwd=workspace, text=True, capture_output=True, timeout=150, check=False,
    )
    assert result.returncode == 0, (command, result.returncode, result.stderr)
    report = json.loads(result.stdout)
    assert report["schemaVersion"] == 1, report
    assert len(report["titles"]) == 39, report["titles"]
    # The CLI can use a decomposed name or omit /private from a macOS temporary path.
    files = {
        Path(unicodedata.normalize("NFC", str(Path(entry["path"]).resolve()))): entry
        for entry in report["files"]
    }
    assert len(files) == len(report["files"]), report["files"]
    return files, {entry["id"]: entry for entry in report["titles"]}, report.get("dsSystem")


def verify_headers(audit, catalog, cores, workspace, fixtures):
    expected_files = write_headers(workspace, fixtures)
    direct_file = workspace / "Nested Headers" / "plain.GBA"
    files, titles, ds_system = run_audit(audit, catalog, cores, workspace, workspace, direct_file)
    assert ds_system is None
    assert set(files) == set(expected_files), (set(files) - set(expected_files), set(expected_files) - set(files))
    expected_sources = {
        "firered": ("JP", "no-intro-gba"),
        "white-2": ("JP", "no-intro-nds"),
        "x": ("ANY", "azahar"),
    }
    for path, (inspection, match) in expected_files.items():
        entry = files[path]
        if inspection["header"] == "valid" and inspection["platform"] in {"gba", "nds"}:
            inspection = inspection | {"cartridgeSHA1": hashlib.sha1(path.read_bytes()).hexdigest().upper()}
        assert entry["inspection"] == inspection, entry
        assert entry.get("catalogTitleID") == match and entry.get("boot") is None, entry
        if match:
            assert (entry.get("region"), entry.get("evidenceSource")) == expected_sources[match], entry
    assert {id: title["matchingFiles"] for id, title in titles.items() if title["matchingFiles"]} == {
        "firered": 1, "white-2": 1, "x": 2,
    }
    assert all(title["nativeBootFiles"] == 0 for title in titles.values()), titles
    return workspace / "Nested Headers" / "bad-checksum.gba"


def verify_fixture_boots(audit, catalog, cores, workspace, fixtures, bad_header):
    copied = workspace / "Open Fixtures"
    copied.mkdir()
    for original, (name, _, _) in FIXTURES.items():
        shutil.copyfile(fixtures / original, copied / name)
    files, titles, ds_system = run_audit(audit, catalog, cores, workspace, "--boot", copied, bad_header)
    assert ds_system is None
    assert set(files) == {copied / name for name, _, _ in FIXTURES.values()} | {bad_header}, files
    assert files[bad_header]["boot"]["status"] == "skippedHeader", files[bad_header]
    for original, (name, system, dimensions) in FIXTURES.items():
        path = copied / name
        entry = files[path]
        inspection = entry["inspection"]
        assert (inspection["platform"], inspection["header"]) == (system, "valid"), entry
        assert entry.get("catalogTitleID") is None, entry
        if system in {"gb", "gbc"}:
            digest = hashlib.sha1(path.read_bytes()).hexdigest().upper()
            assert inspection["identity"] == {"kind": "sha1", "value": digest}, entry
        boot = entry["boot"]
        if system == "switch":
            assert boot["status"] == "externalEngineRequired", entry
        else:
            assert boot["status"] == "rendered", entry
            assert boot["coreVersion"] and boot["frameCount"] > 0 and boot["distinctFrames"] > 0, entry
            assert boot["width"] > 0 and boot["height"] > 0, entry
            if dimensions:
                assert (boot["width"], boot["height"]) == dimensions, entry
                assert boot["audioFrames"] > 0, entry
        assert path.read_bytes() == (fixtures / original).read_bytes(), path
    assert set(copied.iterdir()) == {copied / name for name, _, _ in FIXTURES.values()}
    assert all(title["matchingFiles"] == title["nativeBootFiles"] == 0 for title in titles.values())


def verify_content_evidence(audit, catalog, cores, workspace, fixtures):
    gba = bytearray((fixtures / "varooom-3d.gba").read_bytes())
    gba[0xAC:0xB0] = b"BPEJ"
    gba[0xBD] = (-sum(gba[0xA0:0xBD]) - 0x19) % 256
    gba_base = workspace / "Synthetic Emerald header.gba"
    gba_variant = workspace / "Synthetic Emerald payload change.gba"
    gba_base.write_bytes(gba)
    gba[-1] ^= 2
    gba_variant.write_bytes(gba)

    # Both playable open copies resemble Emerald by header alone, including the modified copy.
    files, titles, _ = run_audit(audit, catalog, cores, workspace, "--boot", gba_base, gba_variant)
    for game in (gba_base, gba_variant):
        row = files[game]
        assert row["catalogTitleID"] == "emerald" and row["catalogEvidence"] == "cartridgeCode", row
        assert row["region"] == "JP" and row["boot"]["status"] == "rendered", row
        assert row["inspection"]["cartridgeSHA1"] == hashlib.sha1(game.read_bytes()).hexdigest().upper(), row
    emerald = titles["emerald"]
    assert emerald["matchingFiles"] == emerald["identityOnlyMatchingFiles"] == emerald["identityOnlyNativeBootFiles"] == 2
    assert emerald["exactMatchingFiles"] == emerald["nativeBootFiles"] == 0

    nds = bytearray((fixtures / "quina.nds").read_bytes())
    nds[0x0C:0x10] = b"IRDJ"
    struct.pack_into("<H", nds, 0x15E, ds_header_crc(nds))
    nds_base = workspace / "Synthetic White 2 header.nds"
    nds_variant = workspace / "Synthetic White 2 payload change.nds"
    nds_base.write_bytes(nds)
    nds[-1] ^= 2
    nds_variant.write_bytes(nds)

    # Register the generated base images under different fixture IDs to check match precedence.
    custom = json.loads(catalog.read_text())
    for title_id, game in (("firered", gba_base), ("black", nds_base)):
        title = next(item for item in custom["titles"] if item["id"] == title_id)
        title["identifiers"].append({
            "kind": "sha1", "value": hashlib.sha1(game.read_bytes()).hexdigest(),
            "region": "fixture", "source": "open test fixture",
        })
    custom_catalog = workspace / "Content evidence catalog.json"
    custom_catalog.write_text(json.dumps(custom))
    exact_files, exact_titles, _ = run_audit(audit, custom_catalog, cores, workspace, "--boot", gba_base, gba_variant)
    assert exact_files[gba_base]["catalogTitleID"] == "firered", exact_files[gba_base]
    assert exact_files[gba_base]["inspection"]["identity"] == {"kind": "cartCode", "value": "BPEJ"}
    assert exact_files[gba_base]["catalogEvidence"] == "exactCartridgeSHA1"
    assert exact_files[gba_base]["region"] == "fixture"
    assert exact_titles["firered"]["nativeBootFiles"] == exact_titles["firered"]["exactMatchingFiles"] == 1
    assert exact_titles["firered"]["identityOnlyNativeBootFiles"] == 0
    assert exact_titles["emerald"]["nativeBootFiles"] == 0 and exact_titles["emerald"]["identityOnlyNativeBootFiles"] == 1

    nds_files, _, _ = run_audit(audit, custom_catalog, cores, workspace, nds_base, nds_variant)
    assert nds_files[nds_base]["catalogTitleID"] == "black" and nds_files[nds_base]["catalogEvidence"] == "exactCartridgeSHA1"
    assert nds_files[nds_variant]["catalogTitleID"] == "white-2" and nds_files[nds_variant]["catalogEvidence"] == "cartridgeCode"
    assert nds_files[nds_variant]["inspection"]["cartridgeSHA1"] == hashlib.sha1(nds).hexdigest().upper()

    oversized = []
    for game, maximum in ((gba_base, 32 * 1024 * 1024), (nds_base, 512 * 1024 * 1024)):
        large = workspace / ("Oversized" + game.suffix)
        with large.open("wb") as output:
            output.write(game.read_bytes()[:0x200])
            output.truncate(maximum + 1)
        oversized.append(large)
    large_files, _, _ = run_audit(audit, catalog, cores, workspace, *oversized)
    for path in oversized:
        assert large_files[path]["catalogEvidence"] == "cartridgeCode", large_files[path]
        assert "cartridgeSHA1" not in large_files[path]["inspection"], large_files[path]


def verify_ds_system_audit(audit, catalog, cores, workspace, fixtures):
    system = workspace / "DS System Files"
    nested = system / "melonDS DS"
    nested.mkdir(parents=True)
    firmware = bytearray(0x20000)
    firmware[8:12] = b"MAC0"
    firmware[0x1D:0x20] = b"\x20\xff\xff"
    struct.pack_into("<H", firmware, 0x20, (len(firmware) - 0x200) // 8)
    struct.pack_into("<H", firmware, 0x2C, 0x138)
    images = {
        nested / "bios7.bin": b"wrong size in the preferred directory",
        system / "bios7.bin": bytes(0x4000),
        nested / "bios9.bin": b"wrong size",
        system / "firmware.bin": bytes(firmware),
    }
    for path, contents in images.items():
        path.write_bytes(contents)

    encrypted = workspace / "Secure Area Probe.nds"
    encrypted.write_bytes(ds_header(b"IRBJ", secure_area_probe=True))
    homebrew = (fixtures / "quina.nds").resolve()
    files, _, status = run_audit(audit, catalog, cores, workspace, "--boot", "--ds-system", system, encrypted, homebrew)
    assert status["status"] == "incomplete", status
    assert status["files"] == {"bios7.bin": "available", "bios9.bin": "invalid", "firmware.bin": "available"}, status
    assert files[encrypted]["boot"]["status"] == "rejected", files[encrypted]
    assert files[encrypted]["boot"]["requirement"] == "nativeDSSystemFiles", files[encrypted]
    assert files[homebrew]["boot"]["status"] == "rendered", files[homebrew]
    assert "requirement" not in files[homebrew]["boot"], files[homebrew]
    assert {path: path.read_bytes() for path in images} == images

    (nested / "bios9.bin").unlink()
    _, _, status = run_audit(audit, catalog, cores, workspace, "--ds-system", system, encrypted)
    assert status["files"]["bios9.bin"] == "missing", status
    (nested / "bios9.bin").write_bytes(bytes(0x1000))
    _, _, status = run_audit(audit, catalog, cores, workspace, "--ds-system", system, encrypted)
    assert status["status"] == "complete" and set(status["files"].values()) == {"available"}, status


def main():
    debug = PROJECT / ".build" / "debug" / "HandheldAudit"
    packaged = APP_CONTENTS / "Helpers" / "HandheldAudit"
    default_audit = debug if debug.is_file() else packaged
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--audit", type=Path, default=default_audit)
    parser.add_argument("--fixtures", type=Path, default=PROJECT / ".build" / "fixtures")
    parser.add_argument("--cores", type=Path)
    args = parser.parse_args()
    audit = args.audit.resolve()
    fixtures = args.fixtures.resolve()
    if not os.access(audit, os.X_OK):
        parser.error(f"Build HandheldAudit with swift build --product HandheldAudit or pass --audit: {audit}")
    missing = [name for name in FIXTURES if not (fixtures / name).is_file()]
    if missing:
        parser.error(f"Run python3 Scripts/fetch-fixtures.py to get samples: {', '.join(missing)}")
    if args.cores:
        cores = args.cores.resolve()
    else:
        resources = audit.parent.parent / "Resources" if audit.parent.name == "Helpers" else PROJECT
        cores = resources / "Cores" / platform.machine()
    with tempfile.TemporaryDirectory(prefix="handheld-audit-behavior-") as directory:
        workspace = Path(directory).resolve()
        bad_header = verify_headers(audit, CATALOG, cores, workspace, fixtures)
        verify_fixture_boots(audit, CATALOG, cores, workspace, fixtures, bad_header)
        verify_content_evidence(audit, CATALOG, cores, workspace, fixtures)
        verify_ds_system_audit(audit, CATALOG, cores, workspace, fixtures)
        verify_switch_containers(audit, CATALOG, cores, workspace)
    print("HandheldAudit verified 39 catalog entries, exact cartridge evidence, six open fixtures, and DS and Switch reports")


if __name__ == "__main__":
    main()
