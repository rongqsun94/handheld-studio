#!/usr/bin/env python3
"""Build two original Switch DLCs and verify activation with isolated emulator profiles."""
import argparse
import hashlib
import json
import os
import re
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
TITLE = "Handheld DLC Probe"
TITLE_ID = "0100000012ab6000"
PATCH_ID = "0100000012ab6800"
ADD_ONS = {"Orchard": "0100000012ab7001", "Workshop": "0100000012ab7002"}


def build_archive(work, output, nca_type, title_id, *options):
    output.mkdir(parents=True)
    command = [work / "hacPack/hacpack", "-k", work / "fixture.keys", "--type", "nca",
               "--ncatype", nca_type, "--disttype", "download", "--titleid", title_id,
               "--plaintext", "--noselfsignncasig2", "-o", output, *options]
    with (work / "dlc-build.log").open("ab") as log:
        subprocess.run(command, cwd=work, check=True, stdout=log, stderr=log)
    archive, = output.glob("*.nca")
    return archive


def write_manifest(path, *, title_id, version, meta_type, extension, records, extra=b""):
    # PackagedContentMetaHeader and PackagedContentInfo from the public CNMT layout.
    manifest = bytearray(struct.pack("<QIBBHHH12x", int(title_id, 16), version, meta_type,
                                     0, len(extension), len(records), 0))
    manifest += extension
    for nca, record_type in records:
        contents = nca.read_bytes()
        digest = hashlib.sha256(contents).digest()
        if nca.stem != digest[:16].hex():
            raise ValueError(f"NCA filename differs from its content ID: {nca.name}")
        manifest += digest + digest[:16] + len(contents).to_bytes(6, "little") + bytes((record_type, 0))
    manifest += extra
    manifest += hashlib.sha256(manifest).digest()
    path.write_bytes(manifest)


def build_dlc(work, name, title_id, *, base_id=TITLE_ID):
    stage = work / "dlc" / name
    files = stage / "romfs"
    files.mkdir(parents=True)
    (files / "fixture.txt").write_text(f"Original {name} DLC\n")
    data = build_archive(work, stage / "data", "publicdata", title_id, "--romfsdir", files)
    cnmt = stage / "addon.cnmt"
    extension = struct.pack("<QI4xQ", int(base_id, 16), 0, 0)
    write_manifest(cnmt, title_id=title_id, version=0, meta_type=0x82, extension=extension, records=((data, 2),))
    meta = build_archive(work, stage / "meta", "meta", title_id, "--titletype", "addon",
                         "--publicdatanca", data, "--cnmt", cnmt)
    package = XCI["build_nsp"](work, (data, meta), name=f"Handheld {name} DLC.nsp")
    return package, (data, meta)


def build_update(work, source, *, title=TITLE, title_id=TITLE_ID, patch_id=PATCH_ID):
    stage = work / "update"
    controls = stage / "control"
    controls.mkdir(parents=True)
    variant = stage / "guest.c"
    variant.write_text('#define HANDHELD_FIXTURE_VERSION "1.0.1"\n' + source.read_text())
    control = XCI["control_metadata"](title=title, title_id=title_id)
    control[0x3060:0x3070] = b"1.0.1".ljust(16, b"\0")
    (controls / "control.nacp").write_bytes(control)
    with tempfile.TemporaryDirectory(prefix="switch-dlc-update-code.", dir=GUEST["WORK"]) as folder:
        compiled = Path(folder)
        GUEST["build_guest"](compiled, source=variant, configuration=work / "guest.json")
        program = build_archive(work, stage / "program", "program", title_id,
                                "--exefsdir", compiled / "exefs", "--romfsdir", work / "original")
    properties = build_archive(work, stage / "properties", "control", patch_id, "--romfsdir", controls)
    cnmt = stage / "patch.cnmt"
    extra = bytes(0x1C)  # A complete replacement has an empty patch/delta history.
    extension = struct.pack("<QII8x", int(title_id, 16), 0, len(extra))
    write_manifest(cnmt, title_id=patch_id, version=0x1000100, meta_type=0x81, extension=extension,
                   records=((program, 1), (properties, 3)), extra=extra)
    meta = build_archive(work, stage / "meta", "meta", patch_id, "--titletype", "patch", "--cnmt", cnmt)
    archives = (program, properties, meta)
    return XCI["build_nsp"](work, archives, name=f"{title} Update 1.0.1.nsp"), archives


def build(work):
    source = TESTS / "switch-dlc-guest.c"
    ROMFS["build"](work, source=source, title_id=TITLE_ID, name=TITLE, services=("aoc:u",))
    stock = XCI["build_content"](work, "gamecard", title=TITLE, title_id=TITLE_ID)
    base = XCI["build_xci"](work, stock, title=TITLE)
    dlcs = {name: build_dlc(work, name, title_id) for name, title_id in ADD_ONS.items()}
    bundle = XCI["build_nsp"](work, [archive for _, archives in dlcs.values() for archive in archives],
                             name="Handheld Combined DLC Bundle.nsp")
    update = build_update(work, source)
    gui = ROMFS["build_gui_profile"](work)
    metadata = [{"name": name, "path": str(package), "nca": "/" + archives[0].name, "title_id": ADD_ONS[name]}
                for name, (package, archives) in dlcs.items()]
    (work / "fixture-dlc.json").write_text(json.dumps(metadata, indent=2) + "\n")
    return base, dlcs, bundle, update, gui


def write_ryubing_dlc(profile, dlcs, enabled):
    document = profile / "games" / TITLE_ID / "dlc.json"
    document.parent.mkdir(parents=True, exist_ok=True)
    grouped = {}
    for name, (package, archives) in dlcs.items():
        records = grouped.setdefault(str(package), [])
        records.append({"path": "/" + archives[0].name, "title_id": int(ADD_ONS[name], 16), "is_enabled": name in enabled})
    rows = [{"path": path, "dlc_nca_list": content} for path, content in grouped.items()]
    document.write_text(json.dumps(rows, indent=2) + "\n")


def prepare_eden(trial, keys, dlcs, enabled, *, both_installed=False, update=None):
    environment, config = MOD_TEST["prepare_trial"](trial)
    data = trial / "data/eden"
    (data / "keys").mkdir(parents=True)
    shutil.copyfile(keys, data / "keys/prod.keys")
    nand = data / "nand/user/Contents/registered"
    nand.mkdir(parents=True)
    for name, (_, archives) in dlcs.items():
        if name in enabled or both_installed:
            for archive in archives:
                shutil.copyfile(archive, nand / archive.name)
    if update:
        for archive in update[1]:
            shutil.copyfile(archive, nand / archive.name)
    if both_installed:
        with config.open("a") as settings:
            settings.write(f"\n[DisabledAddOns]\nsize=1\n1\\title_id={int(TITLE_ID, 16)}\n")
            settings.write("1\\title_id\\default=false\n1\\disabled\\size=1\n")
            settings.write("1\\disabled\\1\\d=DLC\n1\\disabled\\1\\d\\default=false\n")
    return environment, config


def verify_eden(engine, trial, base, keys, dlcs, enabled, *, both_installed=False, update=None):
    environment, config = prepare_eden(trial, keys, dlcs, enabled, both_installed=both_installed, update=update)
    capture = trial / "eden.log"
    indicators = " | ".join(f"{name} {'read' if name in enabled else 'off'}" for name in dlcs)
    version = "1.0.1" if update else "1.0.0"
    expected = f"Handheld DLC guest {version}: DLC count {len(enabled)} | {indicators}".encode()
    contents = MOD_TEST["run_guest"]([engine, "--config", config, "--game", base], trial, environment,
                                     capture, (expected,))
    if expected not in contents or (update and b"ExeFS: Update (v1.0.1) applied successfully" not in contents):
        raise SystemExit(f"Eden guest did not read the expected DLC payloads: {capture}")
    print(f"Eden guest: {expected.decode()}: {capture}", flush=True)


def verify_ryubing(engine, profile, base, dlcs, enabled, step, *, update=None):
    write_ryubing_dlc(profile, dlcs, enabled)
    if update:
        document = profile / "games" / TITLE_ID / "updates.json"
        package = str(update[0])
        document.write_text(json.dumps({"selected": package, "paths": [package]}) + "\n")
    environment = {**os.environ, "SDL_VIDEODRIVER": "offscreen", "SDL_AUDIODRIVER": "dummy"}
    capture = profile / f"dlc-{step}.log"
    version = "1.0.1" if update else "1.0.0"
    ready = f"Application Loaded: {TITLE} v{version} [{TITLE_ID}] [64-bit]".encode()
    command = [engine, "--no-gui", "--enable-debug-logs", "--profile", "RyuPlayer",
               "--root-data-dir", profile, base]
    contents = MOD_TEST["run_guest"](command, profile, environment, capture, (ready,))
    actual = re.findall(rb"Found AddOnContent with TitleId ([0-9A-F]{16})", contents)
    expected = sorted(ADD_ONS[name].upper().encode() for name in enabled)
    if ready not in contents or sorted(actual) != expected:
        raise SystemExit(f"Ryubing did not register the expected DLCs: {capture}")
    print(f"Ryubing registered {', '.join(enabled) or 'no DLCs'}: {capture}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-only", action="store_true", help="Prepare fixtures and an isolated graphical Ryubing profile.")
    parser.add_argument("--eden-cli", type=Path, default=GUEST["EDEN"])
    parser.add_argument("--ryubing", type=Path, default=ROMFS["ENGINE"])
    args = parser.parse_args()
    engines = (args.eden_cli.resolve(), args.ryubing.resolve())
    if not args.build_only:
        for engine in engines:
            if not os.access(engine, os.X_OK):
                parser.error(f"Missing engine executable: {engine}")

    scratch = GUEST["WORK"]
    scratch.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="switch-dlc.", dir=scratch))
    print(f"Verification files: {work}", flush=True)
    base, dlcs, bundle, update, gui = build(work)
    print(f"Original XCI: {base}", flush=True)
    for package in (base, bundle, update[0]) + tuple(package for package, _ in dlcs.values()):
        print(f"{package.name} SHA-256: {hashlib.sha256(package.read_bytes()).hexdigest()}", flush=True)
    print(f"DLC identities: {work / 'fixture-dlc.json'}", flush=True)
    print(f"Isolated Ryubing GUI profile: {gui}", flush=True)
    if args.build_only:
        return

    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    keys = work / "fixture.keys"
    eden, ryubing = engines
    profiles = ((), ("Orchard",), ("Orchard", "Workshop"), ("Workshop",), ())
    for step, enabled in enumerate(profiles, start=1):
        verify_eden(eden, work / f"eden-{step}", base, keys, dlcs, enabled, both_installed=step == len(profiles))
    native_profile = work / "ryubing"
    shutil.copytree(gui, native_profile)
    for step, enabled in enumerate(profiles, start=1):
        verify_ryubing(ryubing, native_profile, base, dlcs, enabled, step)
    verify_eden(eden, work / "eden-update", base, keys, dlcs, ("Orchard", "Workshop"), update=update)
    verify_ryubing(ryubing, native_profile, base, dlcs, ("Orchard", "Workshop"), "update", update=update)
    bundled = {name: (bundle, archives) for name, (_, archives) in dlcs.items()}
    verify_ryubing(ryubing, native_profile, base, bundled, ("Orchard", "Workshop"), "bundle-both", update=update)
    verify_ryubing(ryubing, native_profile, base, bundled, ("Workshop",), "bundle-workshop", update=update)


if __name__ == "__main__":
    main()
