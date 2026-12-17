#!/usr/bin/env python3
"""Build two original title updates and verify the native emulators select them."""
import argparse
import hashlib
import json
import os
import resource
import runpy
import shutil
import struct
import subprocess
import tempfile
from pathlib import Path


TESTS = Path(__file__).resolve().parent
XCI = runpy.run_path(str(TESTS / "check-switch-xci.py"))
ROMFS = XCI["ROMFS"]
GUEST = XCI["GUEST"]
MOD_TEST = XCI["MOD_TEST"]
TITLE = "Handheld Update Probe"
TITLE_ID = "0100000012ab4000"
PATCH_ID = "0100000012ab4800"
VERSIONS = ((1, "1.0.1"), (2, "1.0.2"))


def build_archive(work, output, content_type, *options):
    output.mkdir(parents=True)
    title_id = TITLE_ID if content_type == "program" else PATCH_ID
    command = [work / "hacPack/hacpack", "-k", work / "fixture.keys", "--type", "nca",
               "--ncatype", content_type, "--disttype", "download", "--titleid", title_id,
               "--plaintext", "--noselfsignncasig2", "-o", output, *options]
    with (work / "update-build.log").open("ab") as log:
        subprocess.run(command, cwd=work, check=True, stdout=log, stderr=log)
    archive, = output.glob("*.nca")
    return archive


def make_patch_manifest(path, number, archive_types):
    # PackagedContentMetaHeader and PatchMetaExtendedHeader, as documented by Switchbrew.
    version = (1 << 24) | (number << 8)
    extended_data = bytes(0x1C)  # A complete replacement has no patch or delta history.
    packed = bytearray(struct.pack("<QIBBHHH12x", int(PATCH_ID, 16), version, 0x81,
                                   0, 0x18, len(archive_types), 0))
    packed += struct.pack("<QII8x", int(TITLE_ID, 16), 0, len(extended_data))
    for archive, content_type in archive_types:
        nca = archive.read_bytes()
        digest = hashlib.sha256(nca).digest()
        if archive.stem != digest[:16].hex():
            raise ValueError(f"Archive name differs from its content ID: {archive.name}")
        packed += digest + digest[:16] + len(nca).to_bytes(6, "little") + bytes((content_type, 0))
    packed += extended_data
    packed += hashlib.sha256(packed).digest()
    path.write_bytes(packed)


def main_build_id(exefs):
    with (exefs / "main").open("rb") as executable:
        if executable.read(4) != b"NSO0":
            raise ValueError("Expected an NSO main executable")
        executable.seek(0x40)
        return executable.read(0x20).hex().upper()


def build(work):
    source = TESTS / "switch-update-guest.c"
    ROMFS["build"](work, source=source, title_id=TITLE_ID, name=TITLE)
    stock = XCI["build_content"](work, "gamecard", title=TITLE, title_id=TITLE_ID)
    base = XCI["build_xci"](work, stock, title=TITLE)
    anchors = {}
    for number, version in VERSIONS:
        version_dir = work / "updates" / version
        program_root = version_dir / "program-romfs"
        program_root.mkdir(parents=True)
        (program_root / "fixture.txt").write_text(f"Original update reached {version}\n")
        variant = version_dir / "guest.c"
        variant.write_text(f'#define HANDHELD_FIXTURE_VERSION "{version}"\n' + source.read_text())
        with tempfile.TemporaryDirectory(prefix="switch-update-code.", dir=GUEST["WORK"]) as tmp:
            compiled = Path(tmp)
            GUEST["build_guest"](compiled, source=variant, configuration=work / "guest.json")
            shutil.copytree(compiled / "exefs", version_dir / "exefs")
        control_root = version_dir / "control-romfs"
        control_root.mkdir()
        control = XCI["control_metadata"](title=TITLE, title_id=TITLE_ID)
        control[0x3060:0x3070] = version.encode().ljust(16, b"\0")
        (control_root / "control.nacp").write_bytes(control)
        program = build_archive(work, version_dir / "program", "program", "--exefsdir", version_dir / "exefs",
                                "--romfsdir", program_root)
        properties = build_archive(work, version_dir / "control", "control", "--romfsdir", control_root)
        cnmt = version_dir / "patch.cnmt"
        make_patch_manifest(cnmt, number, ((program, 1), (properties, 3)))
        manifest = build_archive(work, version_dir / "meta", "meta", "--titletype", "patch", "--cnmt", cnmt)
        if not manifest.name.endswith(".cnmt.nca"):
            raise ValueError("Expected a Patch CNMT archive")
        archives = (program, properties, manifest)
        pack = version_dir / "package"
        pack.mkdir()
        package = XCI["build_nsp"](pack, archives, name=f"Handheld Update {version}.nsp")
        anchors[version] = (package, archives, main_build_id(version_dir / "exefs"))
    gui = ROMFS["build_gui_profile"](work)
    return base, anchors, gui


def verify_eden(engine, trial, base, keys, archives, version, *, use_base=False):
    environment, config = MOD_TEST["prepare_trial"](trial)
    data = trial / "data/eden"
    (data / "keys").mkdir(parents=True)
    shutil.copyfile(keys, data / "keys/prod.keys")
    if archives:
        nand = data / "nand/user/Contents/registered"
        nand.mkdir(parents=True)
        for archive in archives:
            shutil.copyfile(archive, nand / archive.name)
    if use_base:
        disabled = ("Update", "Update (NAND)", "Update (SDMC)")
        with config.open("a") as settings:
            settings.write(f"\n[DisabledAddOns]\nsize=1\n1\\title_id={int(TITLE_ID, 16)}\n")
            settings.write(f"1\\title_id\\default=false\n1\\disabled\\size={len(disabled)}\n")
            for index, label in enumerate(disabled, start=1):
                key = f"1\\disabled\\{index}\\d"
                settings.write(f"{key}={label}\n{key}\\default=false\n")
    receipt = f"Handheld Title Update guest: {version}".encode()
    capture = trial / "eden.log"
    contents = MOD_TEST["run_guest"]([engine, "--config", config, "--game", base], trial, environment, capture,
                                     (receipt,))
    update_receipt = f"ExeFS: Update (v{version}) applied successfully".encode()
    matches_update = update_receipt in contents if archives and not use_base else b"ExeFS: Update (" not in contents
    if receipt not in contents or not matches_update:
        raise SystemExit(f"Eden did not run the expected {version} guest: {capture}")
    print(f"Eden executed the original version {version}: {capture}")


def verify_ryubing(engine, trial, base, packages, selected, version, build_id, step):
    meta = trial / "games" / TITLE_ID / "updates.json"
    meta.parent.mkdir(parents=True, exist_ok=True)
    metadata = {"selected": str(selected) if selected else "", "paths": list(map(str, packages))}
    meta.write_text(json.dumps(metadata))
    environment = {**os.environ, "SDL_VIDEODRIVER": "offscreen", "SDL_AUDIODRIVER": "dummy"}
    capture = trial / f"{step}-{version}.log"
    receipt = f"Application Loaded: {TITLE} v{version} [{TITLE_ID}] [64-bit]".encode()
    args = [engine, "--no-gui", "--enable-debug-logs", "--profile", "RyuPlayer", "--root-data-dir", trial, base]
    contents = MOD_TEST["run_guest"](args, trial, environment, capture, (receipt,))
    if receipt not in contents or build_id.encode() not in contents:
        raise SystemExit(f"Ryubing did not launch the expected {version}: {capture}")
    print(f"Ryubing loaded version {version}, executable {build_id}: {capture}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-only", action="store_true", help="Prepare the original fixtures and an isolated GUI profile.")
    parser.add_argument("--eden-cli", type=Path, default=GUEST["EDEN"])
    parser.add_argument("--ryubing", type=Path, default=ROMFS["ENGINE"])
    options = parser.parse_args()
    if not options.build_only:
        for engine in (options.eden_cli, options.ryubing):
            if not os.access(engine, os.X_OK):
                parser.error(f"Missing emulator executable: {engine}")

    scratch = GUEST["WORK"]
    scratch.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="switch-update.", dir=scratch))
    print(f"Verification files: {work}", flush=True)
    base, updates, gui = build(work)
    print(f"Original base XCI: {base}")
    print(f"SHA-256: {hashlib.sha256(base.read_bytes()).hexdigest()}")
    print(f"Synthetic fixture keys: {work / 'fixture.keys'}")
    print(f"Isolated Ryubing GUI profile: {gui}")
    for version, (package, _, _) in updates.items():
        print(f"Original {version} update NSP: {package}")
        print(f"SHA-256: {hashlib.sha256(package.read_bytes()).hexdigest()}")
    if options.build_only:
        return

    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    keys = work / "fixture.keys"
    phases = {"1.0.0": (None, (), main_build_id(work / "exefs")), **updates}
    eden = options.eden_cli.resolve()
    for version, (_, archives, _) in phases.items():
        verify_eden(eden, work / f"eden-{version}", base, keys, archives, version)
    verify_eden(eden, work / "eden-rollback", base, keys, updates["1.0.2"][1], "1.0.0", use_base=True)

    trial = work / "ryubing"
    shutil.copytree(gui, trial)
    ryubing = options.ryubing.resolve()
    packages = [package for package, _, _ in updates.values()]
    for step, version in enumerate(("1.0.0", "1.0.2", "1.0.1", "1.0.0"), start=1):
        package, _, build_id = phases[version]
        verify_ryubing(ryubing, trial, base, packages, package, version, build_id, step)


if __name__ == "__main__":
    main()
