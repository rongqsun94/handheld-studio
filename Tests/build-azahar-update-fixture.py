#!/usr/bin/env python3
"""Build a small original 3DS program and two unencrypted CIA updates."""

import argparse
import hashlib
import os
from pathlib import Path
import platform
import struct
import subprocess
import tarfile
import tempfile

TESTS = Path(__file__).resolve().parent
ROOT = TESTS.parent
DEFAULT_OUTPUT = ROOT / ".build/azahar-update-fixture"
TOOLCHAIN = "docker.io/devkitpro/devkitarm@sha256:d532dbc32d4ed7412ecf2df2a9710070d0f11a01cc7334e28d102871746533cf"
CXITOOL_REVISION = "26a73b75d37db9c5be2e6ea172ddfc0c6f278bea"
BASE_TITLE = 0x000400000F57A200
UPDATE_TITLE = 0x0004000E0F57A200
BASE_NAME = "Handheld 3DS Update Probe"


def align(data, boundary):
    return data + bytes(-len(data) % boundary)


def stub_signature():
    # Test-only ticket and TMD envelopes encode the RSA-2048/SHA-256 layout.
    # Original unencrypted emulator fixtures have no production signatures.
    return struct.pack(">I", 0x00010004).ljust(0x140, b"\0")


def make_ticket(revision, update_title=UPDATE_TITLE):
    ticket = bytearray(0x164)
    ticket[:18] = b"Handheld Test Root"
    ticket[0x7C] = 1
    struct.pack_into(">Q", ticket, 0x90, update_title)
    struct.pack_into(">Q", ticket, 0x9C, update_title)
    struct.pack_into(">H", ticket, 0xA6, revision)
    content_index = struct.pack(">HHIIHHI", 1, 20, 20, 20, 0, 20, 0)
    return stub_signature() + ticket + content_index


def make_metadata(revision, contents, update_title=UPDATE_TITLE):
    rows = b"".join(
        struct.pack(">IHHQ", 0x100 * revision + index, index, 0, len(content))
        + hashlib.sha256(content).digest()
        for index, content in enumerate(contents)
    )
    info = (struct.pack(">HH", 0, len(contents)) + hashlib.sha256(rows).digest()).ljust(0x900, b"\0")
    metadata = bytearray(0x9C4)
    metadata[:18] = b"Handheld Test Root"
    metadata[0x40] = 1
    struct.pack_into(">QI", metadata, 0x4C, update_title, 0x40)
    struct.pack_into(">HHH", metadata, 0x9C, revision, len(contents), 0)
    metadata[0xA4:0xC4] = hashlib.sha256(info).digest()
    metadata[0xC4:] = info
    return stub_signature() + metadata + rows


def make_cia(revision, contents, update_title=UPDATE_TITLE):
    ticket = make_ticket(revision, update_title)
    metadata = make_metadata(revision, contents, update_title)
    payload = b"".join(contents)
    present = ((0xFF << (8 - len(contents))) & 0xFF).to_bytes(1)
    header = struct.pack("<IHHIIIIQ", 0x2020, 0, 0, 0, len(ticket), len(metadata), 0, len(payload))
    return align(header + present.ljust(0x2000, b"\0"), 0x40) + align(ticket, 0x40) + align(metadata, 0x40) + payload


def make_card(content):
    unit = 0x200
    card = bytearray(0x4000)
    card[0x100:0x104] = b"NCSD"
    struct.pack_into("<I", card, 0x104, (len(card) + len(content)) // unit)
    struct.pack_into("<II", card, 0x120, len(card) // unit, len(content) // unit)
    card[0x108:0x110] = card[0x190:0x198] = content[0x108:0x110]
    return card + content


def find_cxitool(output):
    if override := os.environ.get("HANDHELD_CXITOOL"):
        return Path(override).resolve(strict=True)
    binary = output / "cxitool"
    if binary.is_file():
        return binary
    repository = ROOT / ".build/azahar-save-fixture/3dstools"
    query = ["git", "-C", repository, "cat-file", "-e", f"{CXITOOL_REVISION}^{{commit}}"]
    if subprocess.run(query, stderr=subprocess.DEVNULL).returncode:
        repository = output / "3dstools"
        subprocess.run(["git", "init", "--quiet", repository], check=True)
        subprocess.run(["git", "-C", repository, "fetch", "--depth", "1",
                        "https://github.com/devkitPro/3dstools.git", CXITOOL_REVISION], check=True)
    archive = subprocess.check_output(["git", "-C", repository, "archive", CXITOOL_REVISION])
    with tempfile.TemporaryDirectory(prefix="cxitool-", dir=output) as name:
        work = Path(name)
        subprocess.run(["tar", "-xf", "-", "-C", work], input=archive, check=True)
        src = work / "src"
        builder = src / "CxiBuilder.cpp"
        original = builder.read_text()
        truncated = "memset(&exh, 0, sizeof(hdr));"
        if original.count(truncated) != 1:
            raise ValueError("The pinned cxitool extended-header initialization has changed.")
        builder.write_text(original.replace(truncated, "memset(&exh, 0, sizeof(exh));"))
        objects = []
        for source in [src / "blz.c", *sorted(src.glob("polarssl/*.c")), *sorted(src.glob("libyaml/*.c"))]:
            obj = work / f"{source.name}.o"
            subprocess.run(["xcrun", "clang", "-I.", "-std=gnu99", "-w", "-O2", "-c", source, "-o", obj],
                           cwd=work, check=True)
            objects.append(obj)
        modules = ("cxitool", "CxiBuilder", "CxiSettings", "CxiExeFS", "CxiRomFS", "3dsx_loader", "crypto", "YamlReader")
        subprocess.run(["xcrun", "clang++", "-I.", "-std=gnu++14", "-w", "-O2", '-DPACKAGE_STRING="cxitool"',
                        *(src / f"{module}.cpp" for module in modules), *objects, "-o", binary], cwd=work, check=True)
    return binary


def build_guests(output, *, source_file=TESTS / "azahar-update-guest.c", base_title=BASE_TITLE,
                 update_title=UPDATE_TITLE, short_name="HHUpdate", product_code="CTR-HB-HHUP"):
    cxitool = find_cxitool(output)
    env = {**os.environ, "LIMA_HOME": str(ROOT / ".build/ls")}

    def lima(*args, **options):
        return subprocess.run(["limactl", "shell", "s", *args], env=env, check=True, **options)

    subprocess.run(["limactl", "start", "--tty=false", "s"], env=env, check=True)
    guest = lima("mktemp", "-d", "/tmp/handheld-azahar-update.XXXXXX", capture_output=True, text=True).stdout.strip()
    try:
        uid = lima("id", "-u", capture_output=True, text=True).stdout.strip()
        gid = lima("id", "-g", capture_output=True, text=True).stdout.strip()
        with source_file.open("rb") as source:
            lima("tee", f"{guest}/guest.c", stdin=source, stdout=subprocess.DEVNULL)
        lima("sudo", "nerdctl", "run", "--rm", "--network=none", "--user", f"{uid}:{gid}",
             "--volume", f"{guest}:/work", "--workdir", "/work", TOOLCHAIN, "bash", "-euc", """
            for revision in 0 1 2; do
                "$DEVKITARM/bin/arm-none-eabi-gcc" -O2 -Wall -Wextra -Werror -marm -march=armv6k \
                    -mword-relocations -mtune=mpcore -mfloat-abi=hard -mtp=soft -ffunction-sections \
                    -fdata-sections -I"$DEVKITPRO/libctru/include" -specs=3dsx.specs -L"$DEVKITPRO/libctru/lib" \
                    -Wl,--gc-sections -DHH_UPDATE_REVISION="$revision" guest.c -lctru -o program.elf
                "$DEVKITPRO/tools/bin/3dsxtool" program.elf "$revision.3dsx"
            done
        """)
        for revision in range(3):
            homebrew = output / f"{revision}.3dsx"
            cxi = output / f"{revision}.cxi"
            with homebrew.open("wb") as compiled:
                lima("cat", f"{guest}/{revision}.3dsx", stdout=compiled)
            title = base_title if revision == 0 else update_title
            subprocess.run([cxitool, "--name", short_name, "--code", product_code,
                            "--tid", f"{title:016X}", homebrew, cxi], check=True)
    finally:
        lima("rm", "-r", "--", guest)


def package(output, *, base_name=BASE_NAME, base_title=BASE_TITLE, update_title=UPDATE_TITLE):
    contents = [(output / f"{revision}.cxi").read_bytes() for revision in range(3)]
    for index, content in enumerate(contents):
        title = base_title if index == 0 else update_title
        if (content[0x100:0x104] != b"NCCH" or not content[0x18F] & 4
                or struct.unpack_from("<I", content, 0x104)[0] * 0x200 != len(content)
                or struct.unpack_from("<Q", content, 0x118)[0] != title):
            raise ValueError(f"Invalid original NCCH {index}")

    card = output / f"{base_name}.cci"
    card.write_bytes(make_card(contents[0]))
    products = [card]
    for revision in (1, 2):
        cia = output / f"{base_name} 1.0.{revision}.cia"
        # Update 2 has a second NCCH. The guest check must see the code from content index 0.
        segments = [contents[revision]] if revision == 1 else [contents[2], contents[1]]
        cia.write_bytes(make_cia(revision, segments, update_title))
        bundle = output / f"{base_name} 1.0.{revision}.bcci"
        with tarfile.open(bundle, "w", format=tarfile.USTAR_FORMAT) as container:
            for part in (card, cia):
                entry = tarfile.TarInfo(part.name)
                entry.size = part.stat().st_size
                with part.open("rb") as data:
                    container.addfile(entry, data)
        products += [cia, bundle]
    for path in products:
        print(f"{hashlib.sha256(path.read_bytes()).hexdigest()}  {path}", flush=True)


def bridge_probe(output):
    core = ROOT / "dist/Handheld Studio.app/Contents/Resources/Cores" / platform.machine() / "azahar_states_libretro.dylib"
    check = output / "check-update"
    subprocess.run(["xcrun", "clang", "-std=c11", "-Wall", "-Wextra", "-Werror", "-O2",
                    f"-I{ROOT / 'Sources/RetroBridge/include'}", ROOT / "Sources/RetroBridge/RetroBridge.c",
                    TESTS / "azahar-update-behavior.c", "-o", check], check=True)
    return check, core


def run_probe(bridge, rom, profile, revision):
    system = profile / "system"
    saves = profile / "saves"
    system.mkdir(parents=True, exist_ok=True)
    saves.mkdir(parents=True, exist_ok=True)
    subprocess.run([*bridge, rom, system, saves, str(revision)], check=True)


def verify_bundles(output, bridge, *, base_name=BASE_NAME):
    paths = [
        (output / f"{base_name}.cci", 0),
        (output / f"{base_name} 1.0.1.bcci", 1),
        (output / f"{base_name} 1.0.2.bcci", 2),
        (output / f"{base_name}.cci", 0),
    ]
    for rom, revision in paths:
        with tempfile.TemporaryDirectory(prefix="bundle-check-", dir=output) as profile:
            run_probe(bridge, rom, Path(profile), revision)


def verify_native(output, bridge, application):
    bundle = application.resolve(strict=True)
    binary = bundle / "Contents/MacOS/azahar"
    if not binary.is_file() or (bundle.parent / "user").exists():
        raise ValueError("Choose an Azahar bundle outside a portable profile.")
    with tempfile.TemporaryDirectory(prefix="native-check-", dir=output) as name:
        profile = Path(name)
        environment = {**os.environ, "HOME": str(profile)}
        for label, folder in [("DATA", "data"), ("CONFIG", "config"), ("CACHE", "cache")]:
            directory = profile / folder / "azahar-emu"
            directory.mkdir(parents=True)
            environment[f"XDG_{label}_HOME"] = str(directory.parent)
        native_data = profile / "data/azahar-emu"
        (profile / "saves").mkdir()
        (profile / "saves/Azahar").symlink_to(native_data, target_is_directory=True)
        base = output / f"{BASE_NAME}.cci"
        for revision in (1, 2, 1):
            cia = output / f"{BASE_NAME} 1.0.{revision}.cia"
            result = subprocess.run([binary, "--install", cia], env=environment, cwd=profile,
                                    capture_output=True, text=True, timeout=18)
            if result.returncode or "Installed CIA successfully." not in result.stdout:
                raise RuntimeError(f"{bundle.name} failed to install {cia.name}: {result.stdout} {result.stderr}")
            tables = list(native_data.glob("sdmc/Nintendo 3DS/*/*/title/0004000e/0f57a200/content"))
            if len(tables) != 1:
                raise ValueError("Expected an installed update in the temporary native profile.")
            expected_ids = {f"{0x100 * revision + index:08x}.app" for index in range(revision)}
            if {p.name for p in tables[0].glob("*.app")} != expected_ids:
                raise ValueError(f"{bundle.name} installed unexpected content for 1.0.{revision}.")
            print(f"{bundle.name} installed original update 1.0.{revision}.", flush=True)
            run_probe(bridge, base, profile, revision)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    parser.add_argument("--package-only", action="store_true", help="Reuse the three already compiled .cxi fixtures.")
    parser.add_argument("--verify", action="store_true", help="Run the base and two update bundles in the embedded core.")
    parser.add_argument("--native", type=Path, action="append", default=[], metavar="AZAHAR_APP",
                        help="Verify CIA replacement by the selected native bundle in an isolated profile.")
    options = parser.parse_args()
    out = options.output.resolve()
    out.mkdir(parents=True, exist_ok=True)
    if not options.package_only:
        build_guests(out)
    package(out)
    if options.verify or options.native:
        probe = bridge_probe(out)
        if options.verify:
            verify_bundles(out, probe)
        for app in options.native:
            verify_native(out, probe, app)
