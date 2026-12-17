#!/usr/bin/env python3
"""Check native Azahar Qt captures of the stereo probe at 1×, 2× and 3×."""

import argparse
from pathlib import Path
import struct
import subprocess
import tempfile


def load_bitmap(path, temporary, scale):
    destination = temporary / "frame.bmp"
    subprocess.run(
        ["sips", "-s", "format", "bmp", path, "--out", destination],
        check=True, stdout=subprocess.DEVNULL,
    )
    data = destination.read_bytes()
    offset, = struct.unpack_from("<I", data, 10)
    _, width, signed_height, planes, bits = struct.unpack_from("<IiiHH", data, 14)
    height = abs(signed_height)
    if (width, height) != (400 * scale, 480 * scale) or planes != 1 or bits not in (24, 32):
        raise ValueError(f"Unexpected Azahar {scale}× frame layout {width}×{height}, {bits} bpp")
    stride = (width * bits + 31) // 32 * 4
    bytes_per_pixel = bits // 8

    def color(x, y):
        row = height - y - 1 if signed_height > 0 else y
        pixel = offset + row * stride + x * bytes_per_pixel
        return data[pixel:pixel + 3]

    return color


def check_edges(color, scale):
    # This crop contains only the background and the circle drawn by the guest.
    foreground = bytes([115, 115, 115])
    background = bytes([20, 20, 20])
    expected = {foreground, background}
    mixed = 0
    seen = set()
    for y in range(34, 82):
        for x in range(176, 224):
            cell = {
                color(x * scale + local_x, y * scale + local_y)
                for local_y in range(scale) for local_x in range(scale)
            }
            seen.update(cell)
            mixed += cell == expected
    if seen != expected or (scale > 1 and mixed < 20):
        raise ValueError(f"{scale}× capture lacks exact subpixel coverage at the circle edge")
    print(f"{scale}×, {400 * scale}×{480 * scale}: {mixed} mixed native pixel cells with exact guest colors")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("captures", type=Path, nargs=3, help="original 1×, 2× and 3× screenshots")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="azahar-resolution-check-") as temporary:
        for scale, capture in enumerate(args.captures, start=1):
            check_edges(load_bitmap(capture, Path(temporary), scale), scale)


if __name__ == "__main__":
    main()
