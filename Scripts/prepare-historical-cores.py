#!/usr/bin/env python3
"""Verify and extract selected signed cores from the pinned historical release."""

import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit
import zipfile


RECEIPT = Path(__file__).with_name("historical-core-fixtures.json")
MAX_ARCHIVE_BYTES = 40_000_000
SHA256 = re.compile(r"[0-9a-f]{64}")


def read_receipt():
    receipt = json.loads(RECEIPT.read_text())
    if (receipt["schemaVersion"] != 1 or receipt["architecture"] != "arm64"
            or not re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", receipt["tag"])
            or not re.fullmatch(r"[0-9a-f]{40}", receipt["sourceCommit"])):
        raise ValueError("Invalid historical release identity")
    archive = receipt["archive"]
    url = urlsplit(archive["url"])
    directory = PurePosixPath(archive["coreDirectory"])
    if (url.scheme != "https" or url.netloc != "github.com"
            or f"/releases/download/{receipt['tag']}/" not in url.path
            or not SHA256.fullmatch(archive["sha256"])
            or not directory.parts or directory.is_absolute() or ".." in directory.parts):
        raise ValueError("Invalid historical archive receipt")
    cores = receipt["cores"]
    if (not isinstance(cores, dict) or not cores
            or not all(re.fullmatch(r"[a-z0-9_]+_libretro\.dylib", name) and SHA256.fullmatch(digest)
                       for name, digest in cores.items())):
        raise ValueError("Invalid historical core receipts")
    return receipt


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def extract(receipt, archive, destination, names):
    if not archive.is_file() or not 0 < archive.stat().st_size <= MAX_ARCHIVE_BYTES:
        raise ValueError(f"Missing or oversized historical archive: {archive}")
    if sha256(archive) != receipt["archive"]["sha256"]:
        raise ValueError(f"SHA-256 mismatch for historical archive: {archive}")

    members = {}
    with zipfile.ZipFile(archive) as bundle, tempfile.TemporaryDirectory(prefix=".historical-cores-",
                                                                         dir=destination.parent) as temporary:
        archive_names = bundle.namelist()
        staged = Path(temporary)
        for name in names:
            member = f"{receipt['archive']['coreDirectory']}/{name}"
            if archive_names.count(member) != 1 or not stat.S_ISREG(bundle.getinfo(member).external_attr >> 16):
                raise ValueError(f"Expected one regular file for historical member: {member}")
            core = staged / name
            with bundle.open(member) as source, core.open("xb") as output:
                shutil.copyfileobj(source, output)
            digest = sha256(core)
            if digest != receipt["cores"][name]:
                raise ValueError(f"SHA-256 mismatch for historical member: {member}")
            subprocess.run(["lipo", "-verify_arch", receipt["architecture"], core], check=True)
            subprocess.run(["codesign", "--verify", "--strict", core], check=True)
            members[name] = {"path": member, "sha256": digest}
        destination.mkdir()
        for name in names:
            (staged / name).replace(destination / name)
    return members


def main():
    receipt = read_receipt()
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--archive", type=Path, help="use an existing archive without downloading")
    source.add_argument("--download", type=Path, help="download into a new archive path")
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument("--core", choices=receipt["cores"], action="append", required=True)
    parser.add_argument("--candidate", type=Path, action="append", default=[])
    parser.add_argument("--fixture", type=Path, action="append", default=[])
    args = parser.parse_args()

    candidates = {path.name: sha256(path) for path in args.candidate}
    fixtures = {path.name: sha256(path) for path in args.fixture}
    archive = args.archive or args.download
    if args.download is not None:
        if archive.exists() or archive.is_symlink():
            raise ValueError(f"Download destination already exists: {archive}")
        subprocess.run(["curl", "--fail", "--location", "--silent", "--show-error", "--retry", "2", "--max-time", "90",
                        "--proto", "=https", "--max-filesize", str(MAX_ARCHIVE_BYTES), receipt["archive"]["url"],
                        "--output", archive], check=True)
    members = extract(receipt, archive, args.output_dir, list(dict.fromkeys(args.core)))
    report = {"schemaVersion": 1, "kind": "historical-core-inputs", "tag": receipt["tag"],
              "sourceCommit": receipt["sourceCommit"], "architecture": receipt["architecture"],
              "archiveURL": receipt["archive"]["url"], "archiveSHA256": receipt["archive"]["sha256"], "members": members,
              "candidateSHA256": candidates, "fixtureSHA256": fixtures}
    print(json.dumps(report, sort_keys=True))


if __name__ == "__main__":
    try:
        main()
    except (OSError, TypeError, KeyError, ValueError, subprocess.CalledProcessError, zipfile.BadZipFile) as error:
        print(f"Could not prepare historical cores: {error}", file=sys.stderr)
        sys.exit(1)
