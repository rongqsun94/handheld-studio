#!/usr/bin/env python3
"""Build the original Switch wireless cartridge, update, and Orchard DLC."""
import hashlib
import runpy
import tempfile
from pathlib import Path


TESTS = Path(__file__).resolve().parent
DLC = runpy.run_path(str(TESTS / "switch-dlc-probe.py"))
XCI = DLC["XCI"]
ROOT = TESTS.parent
WORK = DLC["GUEST"]["WORK"]
TITLE = "Handheld Switch Wireless Content Probe"
BASE_ID = "0100000012ab8000"
PATCH_ID = "0100000012ab8800"
ORCHARD_ID = "0100000012ab9001"


def build(work):
    source = TESTS / "switch-ldn-content-guest.c"
    services = ("aoc:u", "ldn:u", "bsd:u", "bsd:s", "sfdnsres")
    DLC["ROMFS"]["build"](work, source=source, title_id=BASE_ID, name=TITLE, services=services)
    archives = XCI["build_content"](work, "gamecard", title=TITLE, title_id=BASE_ID)
    base = XCI["build_xci"](work, archives, title=TITLE)
    update = DLC["build_update"](work, source, title=TITLE, title_id=BASE_ID, patch_id=PATCH_ID)
    orchard = DLC["build_dlc"](work, "Orchard", ORCHARD_ID, base_id=BASE_ID)
    return base, update[0], orchard[0]


if __name__ == "__main__":
    WORK.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="switch-ldn-content.", dir=WORK))
    print(f"Fixture directory: {work}", flush=True)
    for asset in build(work):
        print(f"{asset.name} SHA-256: {hashlib.sha256(asset.read_bytes()).hexdigest()}", flush=True)
