#!/usr/bin/env python3
import argparse
import hashlib
import os
import resource
import runpy
import shutil
import struct
import subprocess
import tempfile
from pathlib import Path


TESTS = Path(__file__).resolve().parent
ROMFS = runpy.run_path(str(TESTS / "check-ryubing-romfs.py"))
GUEST = ROMFS["GUEST"]
MOD_TEST = runpy.run_path(str(TESTS / "switch-mod-probe.py"))
TITLE_ID = ROMFS["TITLE_ID"]
TITLE = "Handheld XCI Probe"
MEDIA_UNIT = 0x200
ROOT_OFFSET = 0x10000


def control_metadata(*, title=TITLE, title_id=TITLE_ID, save_data_size=0):
    # American English entry and display version from the public NACP layout.
    fields = {0x000: title.encode(), 0x200: b"Handheld Studio", 0x3060: b"1.0.0"}
    metadata = bytearray(0x4000)
    for offset, field in fields.items():
        metadata[offset:offset + len(field)] = field
    struct.pack_into("<I", metadata, 0x302C, 1)  # Supported language mask.
    struct.pack_into("<Q", metadata, 0x3078, int(title_id, 16))  # Save data owner.
    if save_data_size:
        metadata[0x3025] = 1  # Select a user account at startup.
        struct.pack_into("<QQ", metadata, 0x3080, save_data_size, save_data_size)
    return metadata


def build_content(work, distribution, *, title=TITLE, title_id=TITLE_ID, save_data_size=0):
    control = work / "control"
    control.mkdir(exist_ok=True)
    (control / "control.nacp").write_bytes(control_metadata(title=title, title_id=title_id, save_data_size=save_data_size))
    output = work / (distribution + "-contents")

    def build(content_type, *args):
        directory = output / content_type
        directory.mkdir(parents=True)
        with (work / "container-build.log").open("ab") as log:
            subprocess.run([work / "hacPack/hacpack", "-k", work / "fixture.keys", "--type", "nca",
                            "--ncatype", content_type, "--disttype", distribution, "--titleid", title_id, "--plaintext",
                            "--noselfsignncasig2", "-o", directory, *args], cwd=work,
                           check=True, stdout=log, stderr=log)
        archive, = directory.glob("*.nca")
        return archive

    program = build("program", "--exefsdir", work / "exefs", "--romfsdir", work / "original")
    properties = build("control", "--romfsdir", control)
    manifest = build("meta", "--titletype", "application", "--programnca", program, "--controlnca", properties)
    if not manifest.name.endswith(".cnmt.nca"):
        raise ValueError("Expected the generated Application CNMT archive")
    return (program, properties, manifest)


def build_nsp(work, archives, *, name="Handheld NCA Package Probe.nsp"):
    entries = bytearray()
    names = bytearray()
    payload = bytearray()
    # Write the manifest first and preserve a fixed order independent of readdir.
    for archive in reversed(archives):
        contents = archive.read_bytes()
        entries += struct.pack("<QQII", len(payload), len(contents), len(names), 0)
        names += archive.name.encode("ascii") + b"\0"
        payload += contents
    names += bytes(-(16 + len(entries) + len(names)) % 0x20)
    header = struct.pack("<4sIII", b"PFS0", len(archives), len(names), 0) + entries + names
    package = work / name
    package.write_bytes(header + payload)
    return package


def hfs0(files):
    """Return the HFS0 header and media-aligned payload for the original files."""
    entries = bytearray()
    names = bytearray()
    payload = bytearray()
    for name, contents, hashed_size in files:
        entries += struct.pack("<QQIIQ32s", len(payload), len(contents), len(names), hashed_size, 0,
                               hashlib.sha256(contents[:hashed_size]).digest())
        names += name.encode("ascii") + b"\0"
        payload += contents
        payload += bytes(-len(payload) % MEDIA_UNIT)
    names += bytes(-(16 + len(entries) + len(names)) % MEDIA_UNIT)
    header = struct.pack("<4sIII", b"HFS0", len(files), len(names), 0) + entries + names
    return header, payload


def build_xci(work, archives, *, title=TITLE):
    secure = [(archive.name, archive.read_bytes(), MEDIA_UNIT) for archive in archives]
    normal = secure[1:]
    partitions = []
    for name, files in (("update", []), ("normal", normal), ("secure", secure)):
        header, payload = hfs0(files)
        partitions.append((name, header + payload, len(header)))
    root_header, root_payload = hfs0(partitions)
    secure_offset = ROOT_OFFSET + len(root_header) + sum(len(data) for _, data, _ in partitions[:-1])
    image_size = ROOT_OFFSET + len(root_header) + len(root_payload)

    # Unsigned, trimmed test card image. There is no console certificate or firmware data.
    header = bytearray(ROOT_OFFSET)
    struct.pack_into("<4sII", header, 0x100, b"HEAD", secure_offset // MEDIA_UNIT, 0xFFFFFFFF)
    header[0x10D] = 0xFA  # Capacity class for the untrimmed card.
    struct.pack_into("<Q", header, 0x118, image_size // MEDIA_UNIT - 1)
    struct.pack_into("<QQ", header, 0x130, ROOT_OFFSET, len(root_header))
    header[0x140:0x160] = hashlib.sha256(root_header).digest()
    struct.pack_into("<IIII", header, 0x180, 1, 2, 0, secure_offset // MEDIA_UNIT - 1)
    image = work / (title + ".xci")
    with image.open("wb") as output:
        output.write(header)
        output.write(root_header)
        output.write(root_payload)
    return image


def verify_eden(engine, profile, image, keys):
    format_name = image.suffix.removeprefix(".").upper()
    environment, config = MOD_TEST["prepare_trial"](profile)
    key_file = profile / "data/eden/keys/prod.keys"
    key_file.parent.mkdir(parents=True)
    shutil.copyfile(keys, key_file)
    capture = profile / "eden.log"
    guest_message = b"Handheld ROMFS probe: Original RomFS message"
    contents = MOD_TEST["run_guest"]([engine, "--config", config, "--game", image], profile, environment,
                                     capture, (guest_message,))
    format_message = f"Loading file {image.name} as {format_name}".encode()
    title_message = f"Loading {TITLE} ({TITLE_ID.upper()})".encode()
    if any(marker not in contents for marker in (guest_message, format_message, title_message)):
        raise SystemExit(f"Eden did not execute the original {format_name} guest with its expected metadata: {capture}")
    print(f"Eden executed the original {format_name} guest and read its RomFS: {capture}")


def verify_ryubing(engine, profile, image):
    format_name = image.suffix.removeprefix(".").upper()
    environment = {**os.environ, "SDL_VIDEODRIVER": "offscreen", "SDL_AUDIODRIVER": "dummy"}
    capture = profile / f"ryubing-{format_name.lower()}.log"
    ready = f"Loader Start: Application Loaded: {TITLE} v1.0.0 [{TITLE_ID}] [64-bit]".encode()
    arguments = [engine, "--no-gui", "--enable-debug-logs", "--profile", "RyuPlayer",
                 "--root-data-dir", profile, image]
    contents = MOD_TEST["run_guest"](arguments, profile, environment, capture, (ready,))
    if f"Loading as {format_name}.".encode() not in contents or ready not in contents:
        raise SystemExit(f"Ryubing did not start the original title from the {format_name}: {capture}")
    print(f"Ryubing's native {format_name} loader started the original title: {capture}")


def main():
    parser = argparse.ArgumentParser(description="Build and verify XCI and NCA-based NSP versions of the original RomFS probe.")
    parser.add_argument("--eden-cli", type=Path, default=GUEST["EDEN"])
    parser.add_argument("--ryubing", type=Path, default=ROMFS["ENGINE"])
    parser.add_argument("--build-only", action="store_true", help="Prepare the containers and isolated profiles.")
    parser.add_argument("--prefixed", action="store_true", help="Also verify an XCI with a blank 0x1000-byte initial area.")
    options = parser.parse_args()
    eden = options.eden_cli.resolve()
    ryubing = options.ryubing.resolve()
    if not options.build_only:
        for engine in (eden, ryubing):
            if not os.access(engine, os.X_OK):
                parser.error(f"Missing engine executable {engine}")

    scratch = GUEST["WORK"]
    scratch.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="switch-xci.", dir=scratch))
    print(f"Verification files: {work}", flush=True)
    ROMFS["build"](work)
    gui_profile = ROMFS["build_gui_profile"](work)
    image = build_xci(work, build_content(work, "gamecard"))
    package = build_nsp(work, build_content(work, "download"))
    keys = work / "fixture.keys"
    print(f"Original XCI: {image}")
    print(f"XCI SHA-256: {hashlib.sha256(image.read_bytes()).hexdigest()}")
    print(f"Original NCA-based NSP: {package}")
    print(f"NSP SHA-256: {hashlib.sha256(package.read_bytes()).hexdigest()}")
    print(f"Synthetic fixture keys: {keys}")
    print(f"Isolated Ryubing GUI profile: {gui_profile}")
    prefixed = None
    if options.prefixed:
        prefixed = work / "Handheld Prefixed XCI Probe.xci"
        prefixed.write_bytes(bytes(0x1000) + image.read_bytes())
        print(f"Original prefixed XCI: {prefixed}")
    if not options.build_only:
        resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
        profile = work / "profile-off"
        verify_eden(eden, work / "eden-cli", image, keys)
        verify_ryubing(ryubing, profile, image)
        verify_eden(eden, work / "eden-cli-nsp", package, keys)
        verify_ryubing(ryubing, profile, package)
        if prefixed is not None:
            prefix_profile = work / "profile-prefixed"
            (prefix_profile / "system").mkdir(parents=True)
            shutil.copyfile(keys, prefix_profile / "system/prod.keys")
            verify_eden(eden, work / "eden-cli-prefixed", prefixed, keys)
            verify_ryubing(ryubing, prefix_profile, prefixed)


if __name__ == "__main__":
    main()
