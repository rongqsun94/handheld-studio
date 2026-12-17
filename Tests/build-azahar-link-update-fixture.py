#!/usr/bin/env python3
"""Build an original 3DS wireless game with two unencrypted updates."""

import argparse
from pathlib import Path
import runpy


TESTS = Path(__file__).resolve().parent
DEFAULT_OUTPUT = TESTS.parent / ".build/azahar-link-update-fixture"
BASE_NAME = "Handheld 3DS Wireless Update Probe"
BASE_TITLE = 0x000400000F57A300
UPDATE_TITLE = 0x0004000E0F57A300


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    parser.add_argument("--verify-versions", action="store_true",
                        help="Check base and both CIA versions in the embedded Azahar core.")
    arguments = parser.parse_args()
    output = arguments.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    helpers = runpy.run_path(str(TESTS / "build-azahar-update-fixture.py"))
    helpers["build_guests"](output, source_file=TESTS / "azahar-link-update-guest.c",
                            base_title=BASE_TITLE, update_title=UPDATE_TITLE,
                            short_name="HHUDSLnk", product_code="CTR-HB-HHUL")
    helpers["package"](output, base_name=BASE_NAME, base_title=BASE_TITLE, update_title=UPDATE_TITLE)
    base_cia = output / f"{BASE_NAME} Base.cia"
    base_cia.write_bytes(helpers["make_cia"](0, [(output / "0.cxi").read_bytes()], BASE_TITLE))
    print(f"Original installable base: {base_cia}")
    if arguments.verify_versions:
        helpers["verify_bundles"](output, helpers["bridge_probe"](output), base_name=BASE_NAME)


if __name__ == "__main__":
    main()
