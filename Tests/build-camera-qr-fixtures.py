#!/usr/bin/env python3
"""Generate original camera QR images and matching RGB rasters for the 3DS test."""

import argparse
import hashlib
import json
from pathlib import Path
import struct
import sys
import tempfile
from urllib.request import urlopen
import zlib


WHEEL_NAME = "qrcodegen-1.8.0-py3-none-any.whl"
# Project Nayuki, MIT. The digest is from the qrcodegen 1.8.0 PyPI index.
WHEEL_URL = (
    "https://files.pythonhosted.org/packages/10/2b/"
    "fb03f5a840469f627d71690a95e8a53e3ea53ef6d752c93f34a5a65ee061/" + WHEEL_NAME
)
WHEEL_SHA256 = "06bf87021bc351f1c6e722ac67db8a059c4fe27bbfbca39ed7a9a2364abdd7a6"
WIDTH, HEIGHT = 640, 480
MARKERS = [(40, 40), (600, 40), (40, 440), (600, 440)]
PALETTE = [(232, 32, 32), (32, 216, 32), (32, 72, 232), (232, 200, 32)]


def generator(output):
    wheel = output / WHEEL_NAME
    if not wheel.is_file() or hashlib.sha256(wheel.read_bytes()).hexdigest() != WHEEL_SHA256:
        with urlopen(WHEEL_URL, timeout=30) as download:
            archive = download.read(65537)
        if hashlib.sha256(archive).hexdigest() != WHEEL_SHA256:
            raise RuntimeError("Downloaded qrcodegen archive did not match the pinned SHA-256")
        with tempfile.TemporaryDirectory(dir=output) as staging:
            candidate = Path(staging) / WHEEL_NAME
            candidate.write_bytes(archive)
            candidate.replace(wheel)
    sys.path.insert(0, str(wheel))
    from qrcodegen import QrCode
    return QrCode


def png_chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))


def fixture(code, colors):
    modules = code.get_size()
    scale = 12
    left = (WIDTH - modules * scale) // 2
    top = (HEIGHT - modules * scale) // 2
    pixels = bytearray(b"\xff" * (WIDTH * HEIGHT * 3))

    def square(x, y, size, color):
        row = bytes(color) * size
        for py in range(y, y + size):
            start = (py * WIDTH + x) * 3
            pixels[start : start + len(row)] = row

    for y in range(modules):
        for x in range(modules):
            if code.get_module(x, y):
                square(left + x * scale, top + y * scale, scale, (0, 0, 0))
    for (x, y), color in zip(MARKERS, colors):
        square(x - 24, y - 24, 48, color)

    stride = WIDTH * 3
    raster = b"".join(b"\0" + pixels[row : row + stride] for row in range(0, len(pixels), stride))
    header = struct.pack(">IIBBBBB", WIDTH, HEIGHT, 8, 2, 0, 0, 0)
    png = (b"\x89PNG\r\n\x1a\n" + png_chunk(b"IHDR", header)
           + png_chunk(b"IDAT", zlib.compress(raster, 9)) + png_chunk(b"IEND", b""))
    ppm = f"P6\n{WIDTH} {HEIGHT}\n255\n".encode() + pixels
    return png, ppm


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    output = parser.parse_args().output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    qr = generator(output)

    manifest = {}
    for suffix, colors in (("A", PALETTE), ("B", PALETTE[1:] + PALETTE[:1])):
        text = f"HHSCAM-{suffix}"
        name = f"Camera-QR-{suffix}"
        png, ppm = fixture(qr.encode_text(text, qr.Ecc.HIGH), colors)
        (output / f"{name}.png").write_bytes(png)
        (output / f"{name}.ppm").write_bytes(ppm)
        manifest[f"{name}.png"] = {
            "width": WIDTH,
            "height": HEIGHT,
            "text": text,
            "sha256": hashlib.sha256(png).hexdigest(),
            "markers": [{"x": x, "y": y, "rgb": color} for (x, y), color in zip(MARKERS, colors)],
        }
    (output / "camera-qr-patterns.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(output)


if __name__ == "__main__":
    main()
