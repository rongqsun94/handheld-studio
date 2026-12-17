#!/usr/bin/env python3
"""Fetch the author's DSi camera diagnostic and write two synthetic camera inputs."""

import argparse
import hashlib
from pathlib import Path
import runpy
import struct


ROOT = Path(__file__).resolve().parents[1]
SOURCE_REVISION = "b153db70b369b5747b18bdadee4546049af7aacb"
RELEASE_URL = "https://github.com/Epicpkmn11/dsi-camera/releases/download/v1.0.0/dsi-camera.nds"
ROM_SHA256 = "5c4ba385788af5382e04e740cbbe2dec19ee591d29c25d9ecaed668834b11f5a"
WIDTH, HEIGHT = 640, 480
OUTER = ((224, 40, 40), (40, 216, 40), (40, 56, 224), (224, 208, 40))
INNER = ((40, 208, 224), (224, 40, 208), (224, 208, 40), (40, 56, 224))


def write_pattern(path, colors):
    top_left, top_right, bottom_left, bottom_right = (bytes(reversed(color)) for color in colors)
    top = top_left * (WIDTH // 2) + top_right * (WIDTH // 2)
    bottom = bottom_left * (WIDTH // 2) + bottom_right * (WIDTH // 2)
    # A 640-pixel BGR row is already aligned to four bytes. Positive height stores the bottom first.
    pixels = bottom * (HEIGHT // 2) + top * (HEIGHT // 2)
    header = struct.pack("<2sIHHI", b"BM", 54 + len(pixels), 0, 0, 54)
    dib = struct.pack("<IiiHHIIiiII", 40, WIDTH, HEIGHT, 1, 24, 0, len(pixels), 0, 0, 0, 0)
    bmp = header + dib + pixels
    path.write_bytes(bmp)
    print(f"{path.name} SHA-256 {hashlib.sha256(bmp).hexdigest()}, RGB from top-left: {colors}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=ROOT / ".build" / "dsi-camera-public")
    destination = parser.parse_args().output
    destination.mkdir(parents=True, exist_ok=True)

    fetcher = runpy.run_path(ROOT / "Scripts" / "fetch-fixtures.py")
    fixture = fetcher["Fixture"]("dsi-camera.nds", RELEASE_URL, ROM_SHA256)
    fetcher["fetch"](fixture, destination)
    print(f"Epicpkmn11 dsi-camera v1.0.0, source {SOURCE_REVISION}, SHA-256 {ROM_SHA256}")
    write_pattern(destination / "Outer.bmp", OUTER)
    write_pattern(destination / "Inner.bmp", INNER)


if __name__ == "__main__":
    main()
