#!/usr/bin/env python3
"""Fetch pinned homebrew and test assets into the local build directory."""

import argparse
import hashlib
import io
from pathlib import Path
import sys
import tempfile
from typing import NamedTuple, Optional
from urllib.error import URLError
from urllib.request import Request, urlopen
from zipfile import BadZipFile, ZipFile


class Fixture(NamedTuple):
    name: str
    url: str
    sha256: str
    archive_member: Optional[str] = None


FIXTURES = (
    Fixture("libbet.gb",
            "https://github.com/pinobatch/libbet/releases/download/v0.08/libbet.gb",
            "3607412031c8287cf878299ce96e581e85b852dde703806343b95576fa3ff1a9"),
    Fixture("dmg-acid2.gb",
            "https://github.com/mattcurrie/dmg-acid2/releases/download/v1.0/dmg-acid2.gb",
            "464e14b7d42e7feea0b7ede42be7071dc88913f75b9ffa444299424b63d1dff1"),
    Fixture("dmg-acid2-reference.png",
            "https://raw.githubusercontent.com/mattcurrie/dmg-acid2/v1.0/img/reference-dmg.png",
            "ca966d50895c7efef05838590d148c2cbfd7fba57dab986f25b35b4da71abb57"),
    Fixture("cgb-acid2.gbc",
            "https://github.com/mattcurrie/cgb-acid2/releases/download/v1.1/cgb-acid2.gbc",
            "197fb0bcec544f0400527fc707e0a94f55435974986e6986b424ace5de81720e"),
    Fixture("cgb-acid2-reference.png",
            "https://raw.githubusercontent.com/mattcurrie/cgb-acid2/v1.1/img/reference.png",
            "9ea9c262c5383353e77d715d021a0f7c5ccbe438f88082cb225756e50c4fdf01"),
    Fixture("conways-conquerors.gbc",
            "https://github.com/terriblecrow/Pocket-Conquerors/releases/download/v25/conways-conquerors-gbc.gb",
            "9ce09742802a4f0a28d1b224b3d0622fcbb082ddc24932fd4dada1abe41d4440"),
    Fixture("rtc3test.gb",
            "https://github.com/aaaaaa123456789/rtc3test/releases/download/v004/rtc3test.gb",
            "a271013fb37ea1d927b854798401320b220d57abb3ca77f3d318ceb8a9def30d"),
    Fixture("varooom-3d.gba",
            "https://github.com/GValiente/butano/releases/download/7.3.0/varooom-3d.zip",
            "e6c557b9211fefa03837d395a439111bda10ba59abe3b2464948c6fc7dbe39b0",
            "varooom-3d.gba"),
    Fixture("quina.nds",
            "https://github.com/Coimbrice/quina-ds/releases/download/v1.0/quina.nds",
            "5cbe9be94403add7980afc6df9b6b01b7a1e33a637dd9fe676605053baea8aa3"),
    Fixture("2048-3ds.3dsx",
            "https://github.com/0rientd/2048-port-3ds/releases/download/v1.1.1/2048-port-3ds.3dsx",
            "fba1c58729e08699bb364be77055077dd28b832f5c971036e1609cc500f6dfc0"),
    Fixture("minesweeper.cia",
            "https://github.com/Cam-2002/Minesweeper-3DS/releases/download/11/minesweeper.cia",
            "0ca6f49b8b075e36a2ebef1535b3c70704c2660fa8c844fd1d2a03e10e9c392b"),
    Fixture("2048-switch.nro",
            "https://github.com/BernardoGiordano/2048/releases/download/1.1.0/2048.nro",
            "cd7e7f343830920196590d99c82a9f1ab8a375eeaeb943fa6c671aa68250a20d"),
)
MAX_ASSET_SIZE = 32 * 1024 * 1024


def fetch(fixture: Fixture, directory: Path) -> None:
    destination = directory / fixture.name
    if destination.is_file() and hashlib.sha256(destination.read_bytes()).hexdigest() == fixture.sha256:
        print(f"Verified {destination.name}")
        return

    request = Request(fixture.url, headers={"User-Agent": "HandheldStudio-fixtures/1.0"})
    with urlopen(request, timeout=60) as response:
        data = response.read(MAX_ASSET_SIZE + 1)
    if len(data) > MAX_ASSET_SIZE:
        raise ValueError("download exceeds size limit")

    if fixture.archive_member:
        with ZipFile(io.BytesIO(data)) as archive:
            member = archive.getinfo(fixture.archive_member)
            if member.file_size > MAX_ASSET_SIZE:
                raise ValueError("archive member exceeds size limit")
            data = archive.read(member)

    digest = hashlib.sha256(data).hexdigest()
    if digest != fixture.sha256:
        raise ValueError(f"SHA-256 mismatch ({digest})")

    with tempfile.NamedTemporaryFile(dir=directory, delete=False) as temporary:
        temporary_path = Path(temporary.name)
        try:
            temporary.write(data)
            temporary.close()
            temporary_path.replace(destination)
        finally:
            temporary_path.unlink(missing_ok=True)
    print(f"Downloaded and verified {destination.name}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=Path(__file__).resolve().parents[1] / ".build" / "fixtures")
    parser.add_argument("--fixture", action="append", choices=[fixture.name for fixture in FIXTURES],
                        help="Fetch only this fixture. Repeat to select multiple fixtures.")
    options = parser.parse_args()
    output = options.output
    output.mkdir(parents=True, exist_ok=True)

    for fixture in FIXTURES:
        if options.fixture and fixture.name not in options.fixture:
            continue
        try:
            fetch(fixture, output)
        except (URLError, OSError, ValueError, BadZipFile, KeyError) as error:
            print(f"{fixture.name}: {error}", file=sys.stderr)
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
