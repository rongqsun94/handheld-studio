#!/usr/bin/env python3
"""Build self-authored DS cartridge probes that write or read one Flash byte."""

import argparse
import importlib.util
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--desmume-writer", action="store_true",
                        help="also generate a writer for DeSmuME 0.9.11's chip-select timing")
    args = parser.parse_args()
    destination = args.destination.resolve()
    destination.mkdir(parents=True, exist_ok=True)
    spec = importlib.util.spec_from_file_location(
        "ds_cartridge_probe", Path(__file__).with_name("ds-cartridge-behavior.py")
    )
    probe = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(probe)
    for name, program in (("Save Write Probe", True), ("Save Readback Probe", False)):
        code = probe.compile_guest(destination, infrared=False, program=program)
        probe.nds_diagnostic(destination / f"{name}.nds", "ADAJ", code, title=b"SAVE PROBE")

    if args.desmume_writer:
        # DeSmuME 0.9.11 queues a command reset on the held-to-released edge,
        # then consumes the final byte. Explicitly hold before a one-byte command.
        probe.GUEST = probe.GUEST.replace("AUXSPI = last ? 0xA000 : 0xA040;",
                                          "AUXSPI = 0xA040;\n    if (last) AUXSPI = 0xA000;")
        code = probe.compile_guest(destination, infrared=False, program=True)
        probe.nds_diagnostic(destination / "DeSmuME Save Probe.nds", "ADAJ", code, title=b"SAVE PROBE")


if __name__ == "__main__":
    main()
