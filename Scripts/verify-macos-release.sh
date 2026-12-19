#!/bin/bash
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
archive="${1:-$root/dist/Release/Handheld-Studio-macOS-arm64.zip}"
staging="$(mktemp -d "${TMPDIR:-/tmp}/handheld-macos-release.XXXXXX")"
record_storage() {
    if [[ -n "${HANDHELD_CI_RELEASE_STORAGE_REPORT:-}" ]]; then
        python3 "$root/Scripts/check-release-ci-storage.py" --project "$root" \
            --report "$HANDHELD_CI_RELEASE_STORAGE_REPORT" --phase "$1" --staging "$staging" --archive "$archive" >&2
    fi
}
cleanup() {
    local status=$? cleanup_status=0
    trap - EXIT
    record_storage verify-before-cleanup || cleanup_status=$?
    rm -rf -- "$staging" || cleanup_status=1
    if (( status == 0 )); then status=$cleanup_status; fi
    exit "$status"
}
trap cleanup EXIT
report="${2:-$staging/boot.json}"

IFS=' ' read -r expected filename < "$archive.sha256"
digest="$(shasum -a 256 < "$archive")"
if [[ ! "$expected" =~ ^[0-9a-f]{64}$ || "$filename" != "${archive##*/}" || "${digest%% *}" != "$expected" ]]; then
    printf 'Release archive does not match its SHA-256 receipt: %s\n' "$archive" >&2
    exit 1
fi

python3 - "$archive" <<'PY'
from pathlib import PurePosixPath
import stat
import sys
from zipfile import ZipFile

with ZipFile(sys.argv[1]) as archive:
    members = archive.infolist()
    if len(members) != len({member.filename for member in members}):
        sys.exit("Duplicate entries in the release archive.")
    for member in members:
        path = PurePosixPath(member.filename)
        mode = stat.S_IFMT(member.external_attr >> 16)
        if (not path.parts or path.parts[0] not in {"Handheld Studio.app", "__MACOSX"}
                or ".." in path.parts or mode not in {stat.S_IFDIR, stat.S_IFREG}):
            sys.exit(f"Unexpected entry in the release archive: {member.filename}")
    if damaged := archive.testzip():
        sys.exit(f"Damaged entry in the release archive: {damaged}")
PY

ditto -x -k "$archive" "$staging"
record_storage verify-extracted
bundle="$staging/Handheld Studio.app"
resources="$bundle/Contents/Resources"
cores="$resources/Cores/arm64"
audit="$bundle/Contents/Helpers/HandheldAudit"
samples="$resources/Test Games"
codesign --verify --deep --strict "$bundle"
xcrun swift "$root/Tests/verify-ds-launch-alerts.swift" "$bundle"
for item in MacOS/HandheldStudio Helpers/HandheldAudit Helpers/xdelta3 Frameworks/libMoltenVK.dylib; do
    lipo -verify_arch arm64 "$bundle/Contents/$item"
done

python3 - "$root/Scripts/fetch-fixtures.py" "$samples" "$staging/fixtures.json" <<'PY'
import hashlib
import json
from pathlib import Path
import runpy
import sys

spec = runpy.run_path(sys.argv[1])
pins = {fixture.name: fixture.sha256 for fixture in spec["FIXTURES"]}
samples = Path(sys.argv[2])
digests = {}
for name in ("quina.nds", "2048-3ds.3dsx"):
    sample = samples / name
    with sample.open("rb") as stream:
        data = stream.read(spec["MAX_ASSET_SIZE"] + 1)
    if len(data) > spec["MAX_ASSET_SIZE"] or hashlib.sha256(data).hexdigest() != pins[name]:
        sys.exit(f"Extracted release sample {name} does not match the pinned SHA-256.")
    digests[name] = pins[name]
    print(f"Verified extracted sample {name} SHA-256 {pins[name]}")
Path(sys.argv[3]).write_text(json.dumps(digests))
PY

python3 "$root/Scripts/core-provenance.py" verify-native-manifests --output-dir "$cores" \
    --release-manifest "$resources/CoreProvenance.json"
python3 "$root/Tests/ds-download-play-behavior.py" "$cores/melondsds_unified_libretro.dylib"
mkdir -p -- "$(dirname -- "$report")"
"$audit" --boot --catalog "$resources/PokemonCatalog.json" --cores "$cores" \
    "$samples/quina.nds" "$samples/2048-3ds.3dsx" > "$staging/boot.raw.json"

python3 - "$staging/boot.raw.json" "$report" "$expected" "$staging/fixtures.json" <<'PY'
import json
from pathlib import Path
import sys

expected = {"quina.nds": (256, 384), "2048-3ds.3dsx": (400, 480)}
report = json.loads(Path(sys.argv[1]).read_text())
report["archiveSHA256"] = sys.argv[3]
report["fixtureSHA256"] = json.loads(Path(sys.argv[4]).read_text())
for item in report["files"]:
    item["path"] = Path(item["path"]).name
Path(sys.argv[2]).write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
names = [item["path"] for item in report["files"]]
if report["schemaVersion"] != 1 or sorted(names) != sorted(expected):
    sys.exit("The extracted release did not report both bundled boot samples.")
for item in report["files"]:
    name = item["path"]
    boot = item.get("boot") or {}
    width, height = expected[name]
    if (boot.get("status") != "rendered" or (boot.get("width"), boot.get("height")) != (width, height)
            or boot.get("frameCount", 0) < 1 or boot.get("distinctFrames", 0) < 1
            or (name == "quina.nds" and boot.get("audioFrames", 0) < 1)):
        sys.exit(f"Unexpected boot result for {name}: {boot}")
    print(f"{name}: {width}×{height}, {boot['frameCount']} frames, {boot['audioFrames']} audio frames")
PY

if [[ -n "${HANDHELD_VERIFY_RELEASE_AZAHAR_ATLAS_FIXTURE:-}" ]]; then
    TMPDIR="$staging" "$root/Scripts/check-azahar-anaglyph.sh" "$cores/azahar_vulkan_libretro.dylib" \
        "$HANDHELD_VERIFY_RELEASE_AZAHAR_ATLAS_FIXTURE"
fi

if [[ "${HANDHELD_VERIFY_RELEASE_VULKAN:-0}" == 1 ]]; then
    vulkan_core="$cores/azahar_vulkan_libretro.dylib"
    vulkan_driver="$bundle/Contents/Frameworks/libMoltenVK.dylib"
    "$audit" --performance --core "$vulkan_core" --scenario idle \
        --vulkan "$vulkan_driver" --scale 2 \
        --frames 120 --warm-up 60 "$samples/2048-3ds.3dsx" > "$staging/vulkan.json"

    python3 - "$staging/vulkan.json" "$report" "$vulkan_core" "$vulkan_driver" <<'PY'
import hashlib
import json
from pathlib import Path
import sys

def sha256(path):
    with Path(path).open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()

result = json.loads(Path(sys.argv[1]).read_text())
report_path = Path(sys.argv[2])
report = json.loads(report_path.read_text())
fixture = "2048-3ds.3dsx"
size = (result.get("outputWidth"), result.get("outputHeight"))
frames = result.get("nonBlackFrameSamples", 0)
if (result.get("renderer") != "vulkan-2x" or size != (800, 960) or frames != 120
        or result.get("measuredFrames") != 120
        or result.get("romSHA256") != report["fixtureSHA256"][fixture]
        or result.get("coreSHA256") != sha256(sys.argv[3])
        or result.get("vulkanSHA256") != sha256(sys.argv[4])):
    sys.exit(f"Unexpected packaged Vulkan render: {result}")
report["vulkan"] = {
    "rom": Path(result["rom"]).name,
    "romSHA256": result["romSHA256"],
    "core": Path(result["core"]).name,
    "coreSHA256": result["coreSHA256"],
    "vulkanSHA256": result["vulkanSHA256"],
    "renderer": result["renderer"],
    "outputWidth": size[0],
    "outputHeight": size[1],
    "measuredFrames": result["measuredFrames"],
    "nonBlackFrameSamples": frames,
}
report_path.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
print(f"2048-3ds.3dsx (Vulkan 2×): {size[0]}×{size[1]}, {frames} nonblack samples")
PY
fi
