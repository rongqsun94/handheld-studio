#!/usr/bin/env python3
import argparse
import hashlib
import os
import resource
import runpy
import shutil
import tempfile
from pathlib import Path


TESTS = Path(__file__).resolve().parent
XCI = runpy.run_path(str(TESTS / "check-switch-xci.py"))
ROMFS = XCI["ROMFS"]
GUEST = XCI["GUEST"]
MOD_TEST = XCI["MOD_TEST"]
TITLE = "Handheld Save Probe"
TITLE_ID = "0100000012ab3000"


def build(work):
    ROMFS["build"](work, source=TESTS / "switch-save-guest.c", title_id=TITLE_ID,
                   name=TITLE, services=("acc:u0",))
    ryubing = ROMFS["build_gui_profile"](work)
    archives = XCI["build_content"](work, "gamecard", title=TITLE, title_id=TITLE_ID, save_data_size=0x40000)
    image = XCI["build_xci"](work, archives, title=TITLE)

    eden = work / "eden"
    eden_environment, eden_config = MOD_TEST["prepare_trial"](eden)
    key_file = eden / "data/eden/keys/prod.keys"
    key_file.parent.mkdir(parents=True)
    shutil.copyfile(work / "fixture.keys", key_file)
    return image, eden, eden_environment, eden_config, ryubing


def verify_eden_boots(arguments, profile, environment):
    for launch, (old, new) in enumerate(((0, 1), (1, 2)), 1):
        receipt = f"Handheld Switch save probe: Read {old} | Wrote {new}".encode()
        capture = profile / f"eden-boot-{launch}.log"
        contents = MOD_TEST["run_guest"](arguments, profile, environment, capture, (receipt,))
        if receipt not in contents:
            raise SystemExit(f"Missing guest save receipt on Eden boot {launch}: {capture}")
        print(f"Eden read {old} and committed {new}: {capture}")
    saves = list((profile / "data/eden/nand/user/save").glob(f"*/*/{TITLE_ID.upper()}/counter.bin"))
    if len(saves) != 1 or saves[0].read_bytes() != (2).to_bytes(4, "little"):
        raise SystemExit(f"Eden's persisted counter is missing or unexpected: {saves}")
    print(f"Eden's persisted game save: {saves[0]}")


def verify_ryubing_loader(engine, profile, image):
    arguments = [engine, "--no-gui", "--enable-debug-logs", "--profile", "RyuPlayer",
                 "--root-data-dir", profile, image]
    environment = {**os.environ, "SDL_VIDEODRIVER": "offscreen", "SDL_AUDIODRIVER": "dummy"}
    capture = profile / "ryubing-loader.log"
    receipt = f"Application Loaded: {TITLE} v1.0.0 [{TITLE_ID}] [64-bit]".encode()
    # Stock Ryubing creates the account save in its loader before making a native Vulkan window.
    contents = MOD_TEST["run_guest"](arguments, profile, environment, capture, (receipt,))
    slots = list((profile / "bis/user/save").glob("*/0"))
    if receipt not in contents or b"Ensuring required savedata exists." not in contents or len(slots) != 1:
        raise SystemExit(f"Ryubing did not initialize the original account save: {capture}")
    print(f"Ryubing initialized the account save: {slots[0]} ({capture})")


def main():
    parser = argparse.ArgumentParser(description="Build and verify an original Switch account game save.")
    parser.add_argument("--build-only", action="store_true", help="Prepare the game and isolated desktop profiles.")
    parser.add_argument("--engine", choices=("eden", "ryubing", "both"), default="both",
                        help="Eden cold boots verify writes; Ryubing verifies save creation in its native loader.")
    parser.add_argument("--eden-cli", type=Path, default=GUEST["EDEN"])
    parser.add_argument("--ryubing", type=Path, default=ROMFS["ENGINE"])
    options = parser.parse_args()
    eden = options.eden_cli.resolve()
    ryubing = options.ryubing.resolve()
    check_eden = not options.build_only and options.engine in ("eden", "both")
    check_ryubing = not options.build_only and options.engine in ("ryubing", "both")
    for checked, engine in ((check_eden, eden), (check_ryubing, ryubing)):
        if checked and not os.access(engine, os.X_OK):
            parser.error(f"Missing executable: {engine}")

    root = GUEST["WORK"]
    root.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="switch-save.", dir=root))
    print(f"Verification files: {work}", flush=True)
    image, eden_profile, eden_environment, eden_config, ryubing_profile = build(work)
    print(f"Original XCI: {image}")
    print(f"SHA-256: {hashlib.sha256(image.read_bytes()).hexdigest()}")
    print(f"Eden data/config/cache: {eden_profile}")
    print(f"Ryubing isolated GUI profile: {ryubing_profile}")

    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    if check_eden:
        verify_eden_boots([eden, "--config", eden_config, "--game", image], eden_profile, eden_environment)
    if check_ryubing:
        verify_ryubing_loader(ryubing, ryubing_profile, image)


if __name__ == "__main__":
    main()
