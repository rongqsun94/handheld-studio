#!/usr/bin/env python3
"""Provision pinned macOS cores and record build provenance and tested state contracts."""

import argparse
import fcntl
import hashlib
import inspect
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile


ROOT = Path(__file__).resolve().parent.parent
SCRIPTS = ROOT / "Scripts"
REGISTRY = SCRIPTS / "core-inputs.json"
SWIFT_STATE_REGISTRY = ROOT / "Sources/HandheldStudio/Runtime/CoreStateContractRegistry.swift"
SWIFT_IPAD_STATE_REGISTRY = ROOT / "Sources/StudioCoreSupport/IPadCoreStateRegistry.swift"
CONFIG = json.loads(REGISTRY.read_text())
BASELINES = CONFIG["baselines"]
VARIANTS = CONFIG["variants"]
NATIVE_VARIANTS = tuple(core for core, spec in VARIANTS.items() if spec.get("nativeManifestInputs"))
RELEASE_VARIANTS = ("mgba_cheats", "melondsds_unified", "azahar_vulkan")
DEPLOYMENT = "14.0"
# The preceding provisioner hashed its whole file. Its binary-producing functions
# have these exact same sources, allowing verified cached outputs to be restamped.
LEGACY_BASELINE_PROVISIONER_SHA256 = "30c7df5690f944419440fe09acb2b23ff78e1cba6cb2f3ffd9753e352e69448d"
LEGACY_BASELINE_RECIPE_SHA256 = "298a8ca96e6e0ee6642575b24d4efaa2e9dcfe04ffda07686041719276b30f18"
STATE_INPUT_KEYS = {"source", "recipe", "recipeSHA256", "patches", "upstreams", "dependencies",
                    "patchSourceVerifierSHA256"}
LEGACY_SNAPSHOT_ARTIFACT_FIELDS = {
    "mgbaSnapshotArtifacts": "mgbaSnapshotBuildIDs",
    "azaharSnapshotArtifacts": "azaharSnapshotBuildIDs",
    "azaharRendererSnapshotArtifacts": "azaharRendererSnapshotBuildIDs",
}
PATCHED_GIT_RECIPES = {"build-mgba-cheats.sh", "build-melonds.sh"}
PATCHED_GIT_SOURCE_VERIFIER = SCRIPTS / "patched-git-source.sh"
PATCHED_GIT_SOURCE_VERIFIER_SHA256 = "3888fda30a3d71a512d8d3b78e2485473ca0896d74388e9ecd04042441854e36"
PATCHED_ACCESSORY_GIT_RECIPES = {"build-mgba-splitscreen.sh", "build-sameboy.sh"}
PATCHED_ACCESSORY_SOURCE_VERIFIER = SCRIPTS / "patched-accessory-source.sh"
PATCHED_ARCHIVE_SOURCE_VERIFIER = SCRIPTS / "patched-archive-source.py"
AZAHAR_MIG_PATCH = "azahar-dynarmic-mig-build-tree.patch"
# These exact recipe transitions change only validation. Preserve the original receipt
# when its other inputs and all output hashes still match.
VALIDATION_ONLY_RECIPES = {
    "build-azahar.sh": {
        "c7faecf74ab108584a52c114b3d51136b5ff7a1e2188f9731e1764c36d1a0348":
            ("ed82f3ce8786e33dd4fc181d44b26ca8712befb6f5dbc98955a43527fe59979c", None),
    },
    "build-melonds-infrared.sh": {
        "153329f20fd87439934f65f1aeed850db1dfef633a20ab63f0bde44ae41f9032":
            ("34a09b9ba21151f7cce228f84108d2af6b81164f5155e89354ff1af16317e98d", None),
    },
    "build-mgba-cheats.sh": {
        "7f55274a8c828fb7f7bde5667c6fbbc71fbcf9e1f646c4e1cd945c27989da9f7":
            ("64076a67a83d6f5e4874c09ca8cbd82266079b21e60516206640d8cc1a65fb16", None),
        "b742a35cf8a904e547716d100111381443b90e24797b63e2407980712f8a2f0d":
            ("e4eaa7b959611c360e89772aadcac4be3fb969fc0714a029cef01b5df9bc3246", PATCHED_GIT_SOURCE_VERIFIER_SHA256),
    },
    "build-melonds.sh": {
        "6e38d23b04e57b5be7cf2b8eb817cc2f01d9e5679edd1cd1edb885c1c990c04f":
            ("39a562c687e9f6f8f8e021904a87f24449d96bc28d495cdb3b9a95193eef5b90", PATCHED_GIT_SOURCE_VERIFIER_SHA256),
    },
}


class NativeManifestVerifier:
    def __init__(self):
        self.scratch = None

    def __enter__(self):
        return self

    def __exit__(self, *_):
        if self.scratch is not None:
            self.scratch.cleanup()

    def verify(self, core, library):
        if core not in NATIVE_VARIANTS:
            return
        if not library.is_file() or library.is_symlink():
            raise ValueError(f"Missing regular native core library: {library}")
        if self.scratch is None:
            self.scratch = tempfile.TemporaryDirectory(prefix="handheld-native-manifest-")
            self.probe = Path(self.scratch.name) / "verify-native-core-manifest"
            run("xcrun", "clang", "-std=gnu11", "-Wall", "-Wextra", "-Werror",
                "-I", ROOT / "Sources/RetroBridge/include", SCRIPTS / "verify-native-core-manifest.c",
                "-o", self.probe)
        spec = VARIANTS[core]
        state_format = spec.get("stateFormat", "")
        try:
            result = subprocess.run((self.probe, library.absolute(), state_format, *spec["capabilities"]),
                                    capture_output=True, text=True, timeout=15)
        except subprocess.TimeoutExpired as error:
            raise ValueError(f"Native manifest probe timed out for {library}.") from error
        if result.returncode != 0:
            detail = result.stderr.strip() or f"Probe exited with status {result.returncode}."
            raise ValueError(f"Invalid native manifest in {library}: {detail}")
        print(f"Verified native manifest for {core}: {state_format or 'capabilities only'}")


def run(*args, capture=False, check=True, env=None):
    return subprocess.run(
        args, cwd=ROOT, check=check, text=True, env=env,
        stdout=subprocess.PIPE if capture else None,
    )


def sha256(path):
    with path.open("rb") as stream:
        digest = hashlib.sha256()
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
        return digest.hexdigest()


def json_digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True).encode()).hexdigest()


def read_record(path):
    try:
        return json.loads(path.read_text())
    except (OSError, ValueError):
        return None


def write_record(path, record):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".provenance-", dir=path.parent) as temporary:
        candidate = Path(temporary) / path.name
        candidate.write_text(json.dumps(record, indent=2, sort_keys=True) + "\n")
        candidate.replace(path)


def library_name(name):
    return f"{name}_libretro.dylib"


def record_path(output, core):
    return output / ".provenance" / f"{core}.json"


def file_matches(path, expected):
    return path.is_file() and not path.is_symlink() and sha256(path) == expected


def state_inputs_sha256(inputs):
    relevant = {name: value for name, value in inputs.items() if name in STATE_INPUT_KEYS}
    if "recipeSHA256" not in relevant and inputs.get("provisionerSHA256") == LEGACY_BASELINE_PROVISIONER_SHA256:
        relevant["recipeSHA256"] = LEGACY_BASELINE_RECIPE_SHA256
    canonical = json.dumps(relevant, sort_keys=True, ensure_ascii=False, separators=(",", ":"))
    return hashlib.sha256(canonical.encode("utf-8")).hexdigest()


def validate_legacy_state_compatibility(policy):
    def is_sha256(value):
        return isinstance(value, str) and re.fullmatch(r"[0-9a-f]{64}", value) is not None

    def artifacts(field, digests):
        if (not isinstance(digests, list) or not digests or not all(map(is_sha256, digests)) or
                len(digests) != len(set(digests))):
            raise ValueError(f"Invalid legacy state artifacts for {field}")
        return set(digests)

    fields = set(LEGACY_SNAPSHOT_ARTIFACT_FIELDS) | {"dsReplayArtifacts", "dsClockMigration", "pinnedMGBAStockSource"}
    if not isinstance(policy, dict) or policy.keys() != fields:
        raise ValueError("Invalid legacy state compatibility fields")
    source = policy["pinnedMGBAStockSource"]
    if (not isinstance(source, list) or len(source) != 2 or not all(isinstance(item, str) for item in source) or
            not re.fullmatch(r"https://[^\s]+\.git", source[0]) or not re.fullmatch(r"[0-9a-f]{40}", source[1])):
        raise ValueError("Invalid pinned stock mGBA source")
    for field in LEGACY_SNAPSHOT_ARTIFACT_FIELDS:
        artifacts(field, policy[field])

    clock = policy["dsClockMigration"]
    if not isinstance(clock, dict) or clock.keys() != {"artifacts", "buildKey"} or not is_sha256(clock["buildKey"]):
        raise ValueError("Invalid DS clock migration declaration")
    migrated = artifacts("dsClockMigration", clock["artifacts"])
    renderers = policy["dsReplayArtifacts"]
    if not isinstance(renderers, dict) or renderers.keys() != {"software", "opengl"}:
        raise ValueError("Invalid legacy DS replay renderers")
    software = artifacts("dsReplayArtifacts.software", renderers["software"])
    opengl = artifacts("dsReplayArtifacts.opengl", renderers["opengl"])
    if software & opengl or migrated & (software | opengl):
        raise ValueError("Legacy DS replay and clock migration artifacts must be disjoint")


def swift_legacy_state_registry(policy):
    validate_legacy_state_compatibility(policy)
    artifact_groups = {name: policy[field] for field, name in LEGACY_SNAPSHOT_ARTIFACT_FIELDS.items()}
    artifact_groups.update({
        "dsSoftwareReplayBuildIDs": policy["dsReplayArtifacts"]["software"],
        "dsOpenGLReplayBuildIDs": policy["dsReplayArtifacts"]["opengl"],
        "migratedDSClockBuildIDs": policy["dsClockMigration"]["artifacts"],
    })
    source = json.dumps(policy["pinnedMGBAStockSource"])
    rows = ["    enum Legacy {", f"        static let pinnedMGBAStockSource = {source}"]
    for property_name, digests in artifact_groups.items():
        rows.append(f"        static let {property_name}: Set<String> = [")
        rows.extend(f'            "SHA256 digest: {digest}",' for digest in sorted(digests))
        rows.append("        ]")
    rows.append(f'        static let migratedDSClockBuildKey = "{policy["dsClockMigration"]["buildKey"]}"')
    rows.append("    }")
    return rows


def swift_ipad_state_registry(policy):
    if not isinstance(policy, dict) or policy.keys() != {"mgba", "melonDS"}:
        raise ValueError("Invalid iPad state contract declarations")
    rows = []
    formats, seen_builds = set(), set()
    for core, spec in sorted(policy.items()):
        if not isinstance(spec, dict) or spec.keys() != {"stateFormat", "capabilities", "legacyBuildIDs"}:
            raise ValueError(f"Invalid iPad state contract for {core}")
        state_format, mask = spec["stateFormat"], spec["capabilities"]
        if (not isinstance(state_format, str) or len(state_format) > 63
                or not re.fullmatch(r"[a-z0-9.-]+/v[1-9][0-9]*", state_format)
                or state_format in formats or type(mask) is not int or not 0 < mask < 2**64):
            raise ValueError(f"Invalid iPad state format or capabilities for {core}")
        formats.add(state_format)
        targets = spec["legacyBuildIDs"]
        if not isinstance(targets, dict) or targets.keys() != {"iphoneos", "iphonesimulator"}:
            raise ValueError(f"Invalid iPad legacy state targets for {core}")
        rows.append(f"    static let {core} = Contract(format: {json.dumps(state_format)}, capabilities: {mask}, legacyBuildIDs: [")
        for target, builds in sorted(targets.items()):
            if not isinstance(builds, list) or not builds:
                raise ValueError(f"Missing iPad legacy state builds for {core} on {target}")
            for build in builds:
                if not isinstance(build, str) or not re.fullmatch(r"[0-9a-f]{64}", build) or build in seen_builds:
                    raise ValueError(f"Invalid or shared iPad legacy state build for {core} on {target}")
                seen_builds.add(build)
            rows.append(f"        {json.dumps(target)}: {json.dumps(sorted(builds))},")
        rows.append("    ])")
    return "\n".join([
        "// Generated by Scripts/core-provenance.py generate-state-contract-registry.",
        "// The reviewed compatibility fingerprints are maintained in Scripts/core-inputs.json.",
        "enum IPadCoreStateRegistry {",
        "    struct Contract {",
        "        let format: String",
        "        let capabilities: UInt64",
        "        let legacyBuildIDs: [String: Set<String>]",
        "    }",
        "",
        *rows,
        "}",
        "",
    ])


def swift_state_registry():
    members = [(core, descriptor) for core, descriptor in sorted((BASELINES | VARIANTS).items())
               if "stateInputsSHA256" in descriptor]
    dictionaries = (
        ("stateInputs", "Set<String>", "stateInputsSHA256"),
        ("stateFormats", "String", "stateFormat"),
        ("capabilities", "[String]", "capabilities"),
        ("stateArchitectures", "Set<String>", "stateArchitectures"),
    )
    rows = []
    for name, value_type, field in dictionaries:
        rows.append(f"    static let {name}: [String: {value_type}] = [")
        for core, descriptor in members:
            values = descriptor[field]
            if value_type == "Set<String>":
                values = sorted(values)
            rows.append(f"        {json.dumps(core)}: {json.dumps(values)},")
        rows.append("    ]")
    rows.append("    static let legacyCapabilitiesByStateInput: [String: [String: [String]]] = [")
    for core, descriptor in members:
        if legacy := descriptor.get("legacyStateCapabilities"):
            rows.append(f"        {json.dumps(core)}: [")
            for anchor, capabilities in sorted(legacy.items()):
                rows.append(f"            {json.dumps(anchor)}: {json.dumps(capabilities)},")
            rows.append("        ],")
    rows.append("    ]")
    replay_members = [(core, descriptor["replayCompatibleArtifacts"]) for core, descriptor in members
                      if "replayCompatibleArtifacts" in descriptor]
    if replay_members:
        rows.append("    static let replayArtifactsByRenderer: [String: [String: [String]]] = [")
        for core, renderers in replay_members:
            rows.append(f"        {json.dumps(core)}: [")
            for renderer, digests in sorted(renderers.items()):
                rows.append(f"            {json.dumps(renderer)}: {json.dumps(sorted(digests))},")
            rows.append("        ],")
        rows.append("    ]")
    else:
        rows.append("    static let replayArtifactsByRenderer: [String: [String: [String]]] = [:]")
    inputs = ", ".join(json.dumps(name) for name in sorted(STATE_INPUT_KEYS))
    return "\n".join([
        "// Generated by Scripts/core-provenance.py generate-state-contract-registry.",
        "// The reviewed state ABI anchors and compatibility fingerprints are maintained in Scripts/core-inputs.json.",
        "enum CoreStateContractRegistry {",
        f"    static let stateInputFields: Set<String> = [{inputs}]",
        *rows,
        *swift_legacy_state_registry(CONFIG.get("legacyStateCompatibility")),
        f"    static let legacyBaselineProvisioner = {json.dumps(LEGACY_BASELINE_PROVISIONER_SHA256)}",
        f"    static let legacyBaselineRecipe = {json.dumps(LEGACY_BASELINE_RECIPE_SHA256)}",
        "}",
        "",
    ])


def runtime_contract(core, arch, inputs):
    descriptor = BASELINES.get(core) or VARIANTS.get(core)
    if not descriptor or arch not in descriptor.get("stateArchitectures", ()):
        return None
    state_inputs = state_inputs_sha256(inputs)
    if state_inputs not in descriptor["stateInputsSHA256"]:
        return None
    capabilities = descriptor.get("legacyStateCapabilities", {}).get(state_inputs, descriptor["capabilities"])
    if inputs.get("capabilities") != capabilities:
        return None
    return {
        "schemaVersion": 1,
        "stateFormat": descriptor["stateFormat"],
        "capabilities": capabilities,
        "stateInputsSHA256": state_inputs,
    }


def stamp_runtime_contract(record, core, arch):
    contract = runtime_contract(core, arch, record["inputs"])
    if contract is None:
        record.pop("runtimeContract", None)
    else:
        record["runtimeContract"] = contract


def checked_out(folder, url, revision, reference=None):
    """Reuse only the requested Git object, even if a reference worktree has patches."""
    folder.mkdir(parents=True, exist_ok=True)
    run("git", "-C", folder, "init", "--quiet")
    head = subprocess.run(("git", "-C", folder, "rev-parse", "--verify", "HEAD"),
                          text=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    if head.returncode == 0:
        if run("git", "-C", folder, "status", "--porcelain", capture=True).stdout:
            raise ValueError(f"Pinned source cache has uncommitted changes: {folder}")
        if head.stdout.strip() == revision:
            return
    if subprocess.run(("git", "-C", folder, "cat-file", "-e", f"{revision}^{{commit}}"),
                      stderr=subprocess.DEVNULL).returncode:
        if reference and (reference / ".git").exists() and not subprocess.run(
            ("git", "-C", reference, "cat-file", "-e", f"{revision}^{{commit}}"),
            stderr=subprocess.DEVNULL,
        ).returncode:
            url = str(reference)
        run("git", "-C", folder, "fetch", "--quiet", "--depth", "1", "--no-tags", url, revision)
    run("git", "-C", folder, "checkout", "--quiet", "--detach", revision)
    if run("git", "-C", folder, "rev-parse", "HEAD", capture=True).stdout.strip() != revision:
        raise ValueError(f"Core sources did not resolve to pinned revision: {folder}")


def build_context():
    return {
        "deploymentTarget": DEPLOYMENT,
        "xcode": run("xcodebuild", "-version", capture=True).stdout.strip(),
        "sdkBuild": run("xcrun", "--sdk", "macosx", "--show-sdk-build-version", capture=True).stdout.strip(),
        "cmake": run("cmake", "--version", capture=True).stdout.splitlines()[0],
    }


def pin_melonds_dependencies(folder, include_engine=False):
    for name, spec in CONFIG["melonDSDependencies"].items():
        if name == "melonds" and not include_engine:
            continue
        reference = ROOT / f".build/melonds-build/_deps/{name}-src"
        checked_out(folder / f"{name}-src", *spec, reference=reference)


def patch_recipe_entrypoints(patch_names):
    entrypoints = {name: set() for name in patch_names}
    for recipe in SCRIPTS.glob("build-*.sh"):
        source = recipe.read_text()
        names = set(re.findall(r"(?<![\w.-])[\w-]+(?:\.[\w-]+)*\.patch(?![\w.-])", source))
        if recipe.name == "build-eden-exit-fix.sh":
            # The recipe's set_patch helper expands a stem to its pinned release filename.
            stems = re.findall(r"^set_patch ([\w-]+) ", source, re.MULTILINE)
            names.update(f"{stem}-v0.2.1.patch" for stem in stems)
        for name in names & patch_names:
            entrypoints[name].add(recipe.name)
    return entrypoints


def patch_inventory(manifest_path=None):
    folder = SCRIPTS / "patches"
    manifest = json.loads((manifest_path or folder / "manifest.json").read_text())
    patches = manifest["patches"]
    difference = patches.keys() ^ {path.name for path in folder.glob("*.patch")}
    if difference:
        raise ValueError(f"Unlisted or missing patch files: {', '.join(sorted(difference))}")
    actual_entrypoints = patch_recipe_entrypoints(patches.keys())
    for name, data in patches.items():
        if not data["purpose"] or not data["sources"] or any(
            source not in manifest["sources"] for source in data["sources"]
        ):
            raise ValueError(f"Missing purpose or upstream source for {name}")
        entrypoints = data.get("entrypoints")
        if not isinstance(entrypoints, list) or not entrypoints or any(not isinstance(item, str) for item in entrypoints):
            raise ValueError(f"Missing or invalid build entrypoints for {name}")
        expected = actual_entrypoints[name]
        if len(entrypoints) != len(expected) or set(entrypoints) != expected:
            raise ValueError(f"Build entrypoints do not match {name}: expected {', '.join(sorted(expected)) or 'none'}")
        status = data.get("upstreamStatus")
        reference = data.get("upstreamReference")
        if status not in ("unverified", "related", "backport"):
            raise ValueError(f"Missing or invalid upstream status for {name}")
        if status != "unverified" and (not isinstance(reference, str) or not reference.strip()):
            raise ValueError(f"Upstream status {status} needs a reference for {name}")
    for core, spec in VARIANTS.items():
        recipe = spec["recipe"][0]
        for patch in spec["patches"]:
            name = f"{patch}.patch"
            if name not in patches:
                raise ValueError(f"The core recipe references an unlisted patch: {core}: {name}")
            if recipe not in actual_entrypoints[name]:
                raise ValueError(f"The core recipe {recipe} does not reference {name}: {core}")
        for source in spec.get("nativeManifestInputs", []):
            path = ROOT / source
            if not path.is_file() or not path.resolve().is_relative_to(ROOT):
                raise ValueError(f"Missing native manifest input for {core}: {source}")
    for core, spec in (BASELINES | VARIANTS).items():
        state_fields = {"stateFormat", "stateArchitectures", "stateInputsSHA256"}
        declared = spec.keys() & state_fields
        if declared and (declared != state_fields or not spec["stateFormat"] or
                         not spec["stateArchitectures"] or
                         set(spec["stateArchitectures"]) - {"arm64", "x86_64"} or
                         not spec["stateInputsSHA256"] or any(
                             len(anchor) != 64 or set(anchor) - set("0123456789abcdef")
                             for anchor in spec["stateInputsSHA256"]
                         )):
            raise ValueError(f"Invalid state contract declaration for {core}")
        if "legacyStateCapabilities" in spec:
            legacy = spec["legacyStateCapabilities"]
            if (not isinstance(legacy, dict) or not legacy or set(legacy) - set(spec.get("stateInputsSHA256", ())) or
                    any(not isinstance(names, list) or not names or
                        any(not isinstance(name, str) for name in names) or
                        len(names) != len(set(names)) or not set(names) < set(spec["capabilities"])
                        for names in legacy.values())):
                raise ValueError(f"Invalid legacy state capability declaration for {core}")
        if "replayCompatibleArtifacts" in spec:
            renderers = spec["replayCompatibleArtifacts"]
            if (declared != state_fields or not isinstance(renderers, dict) or not renderers or
                    set(renderers) - {"software", "opengl"} or
                    any(not isinstance(digests, list) or not digests or
                        any(not isinstance(digest, str) or not re.fullmatch(r"[0-9a-f]{64}", digest)
                            for digest in digests) or len(digests) != len(set(digests))
                        for digests in renderers.values())):
                raise ValueError(f"Invalid replay compatibility declaration for {core}")
    for source in manifest["sources"].values():
        if not (SCRIPTS / source["recipe"]).is_file():
            raise ValueError(f"Patch source recipe is missing: {source['recipe']}")
    return manifest


def build_baseline(core, descriptor, arch, cache):
    source = cache / f"{core}-source"
    build = cache / f"{core}-build"
    sdk = run("xcrun", "--sdk", "macosx", "--show-sdk-path", capture=True).stdout.strip()
    environment = {**os.environ, "SDKROOT": sdk}
    cmake_flags = [
        "-DCMAKE_BUILD_TYPE=Release",
        f"-DCMAKE_OSX_ARCHITECTURES={arch}",
        f"-DCMAKE_OSX_SYSROOT={sdk}",
        f"-DCMAKE_OSX_DEPLOYMENT_TARGET={DEPLOYMENT}",
    ]
    if core == "mgba":
        checked_out(source, *descriptor["source"], reference=ROOT / ".build/mgba-cheats-source")
        cmake_flags += ["-DLIBMGBA_ONLY=ON", "-DBUILD_LIBRETRO=ON"]
        target, output = "mgba_libretro", build / library_name(core)
    else:
        checked_out(source, *descriptor["source"], reference=ROOT / ".build/melonds-source")
        pin_melonds_dependencies(build / "_deps", include_engine=True)
        cmake_flags += [
            "-DFETCHCONTENT_FULLY_DISCONNECTED=ON",
            f"-DMELONDS_REPOSITORY_TAG={CONFIG['melonDSDependencies']['melonds'][1]}",
            "-DENABLE_OPENGL=OFF", "-DENABLE_COMPUTE_RENDERER=OFF",
            "-DBUILD_AS_SHARED_LIBRARY=ON",
        ]
        target, output = "melondsds_libretro", build / "src/libretro" / library_name(core)
    run("cmake", "-S", source, "-B", build, *cmake_flags, env=environment)
    run("cmake", "--build", build, "--parallel", os.environ.get("HANDHELD_BUILD_JOBS", "6"),
        "--target", target, env=environment)
    return output


def azahar_artifact(descriptor, arch, cache, candidate):
    version = descriptor["release"]
    name = f"azahar-libretro-macos-{arch}-{version}.zip"
    return {
        "archiveURL": f"https://github.com/azahar-emu/azahar/releases/download/{version}/{name}",
        "archiveSHA256": descriptor["archiveSHA256"][arch],
        "librarySHA256": descriptor["librarySHA256"][arch],
        "cachedArchive": cache / name,
        "candidate": candidate,
    }


def fetch_azahar(artifact):
    cache = artifact["cachedArchive"]
    if not file_matches(cache, artifact["archiveSHA256"]):
        with tempfile.TemporaryDirectory(prefix=".core-download-", dir=cache.parent) as temporary:
            archive = Path(temporary) / cache.name
            run("curl", "--fail", "--silent", "--show-error", "--location", "--retry", "2",
                artifact["archiveURL"], "--output", archive)
            if not file_matches(archive, artifact["archiveSHA256"]):
                raise ValueError(f"SHA-256 mismatch for {artifact['archiveURL']}")
            archive.replace(cache)
    with zipfile.ZipFile(cache) as archive, archive.open("azahar_libretro.dylib") as source:
        with artifact["candidate"].open("wb") as destination:
            shutil.copyfileobj(source, destination)
    if not file_matches(artifact["candidate"], artifact["librarySHA256"]):
        raise ValueError("SHA-256 mismatch for extracted Azahar core.")


def describe_cache(core, arch, output, inputs, additional_outputs=(), legacy_inputs=None, verifier=None):
    record = {
        "schemaVersion": 1,
        "core": core,
        "platform": "macOS",
        "architecture": arch,
        "inputs": inputs,
        "buildKey": json_digest(inputs),
    }
    path = record_path(output, core)
    stored = read_record(path)
    filenames = (library_name(core), *additional_outputs)
    if not isinstance(stored, dict):
        return record, False
    expected = [record]
    if legacy_inputs is not None:
        expected.append({**record, "inputs": legacy_inputs, "buildKey": json_digest(legacy_inputs)})
    if not any(all(stored.get(key) == value for key, value in entry.items()) for entry in expected):
        return record, False
    hashes = stored.get("sha256")
    if not isinstance(hashes, dict) or not all(file_matches(output / name, hashes.get(name)) for name in filenames):
        return record, False
    if verifier is not None:
        verifier.verify(core, output / library_name(core))
    verified = {**stored, **record}
    stamp_runtime_contract(verified, core, arch)
    if verified != stored:
        write_record(path, verified)
    return verified, True


def write_cache(core, output, record, additional_outputs=()):
    filenames = (library_name(core), *additional_outputs)
    record["sha256"] = {name: sha256(output / name) for name in filenames}
    stamp_runtime_contract(record, core, record["architecture"])
    write_record(record_path(output, core), record)


def fetch(args, arch, output, cache, _verifier):
    context = None
    recipe_sha256 = json_digest([inspect.getsource(function)
                                 for function in (checked_out, build_baseline, pin_melonds_dependencies)])
    for core in dict.fromkeys(args.core or BASELINES):
        descriptor = BASELINES[core]
        inputs = {
            "source": descriptor["source"],
            "capabilities": descriptor["capabilities"],
            "recipeSHA256": recipe_sha256,
        }
        name = library_name(core)
        with tempfile.TemporaryDirectory(prefix=".core-install-", dir=output) as temporary:
            candidate = Path(temporary) / name
            if core == "azahar":
                artifact = azahar_artifact(descriptor, arch, cache, candidate)
                inputs.update({key: artifact[key] for key in ("archiveURL", "archiveSHA256", "librarySHA256")})
            else:
                if context is None:
                    context = build_context()
                inputs["buildEnvironment"] = context
                if core == "melondsds":
                    inputs["dependencies"] = CONFIG["melonDSDependencies"]
            legacy_inputs = None
            if recipe_sha256 == LEGACY_BASELINE_RECIPE_SHA256:
                legacy_inputs = dict(inputs)
                del legacy_inputs["recipeSHA256"]
                legacy_inputs["provisionerSHA256"] = LEGACY_BASELINE_PROVISIONER_SHA256
            record, valid = describe_cache(core, arch, output, inputs, legacy_inputs=legacy_inputs)
            if core == "azahar" and valid:
                valid = record["sha256"][name] == artifact["librarySHA256"]
            if not args.refresh and valid:
                print(f"Verified {output / name}")
                continue
            # Unstamped copies can be adopted only when their bytes match the upstream archive.
            if core == "azahar" and not args.refresh and file_matches(output / name, artifact["librarySHA256"]):
                run("xcrun", "lipo", "-verify_arch", arch, output / name)
                write_cache(core, output, record)
                continue
            if core == "azahar":
                fetch_azahar(artifact)
            else:
                shutil.copyfile(build_baseline(core, descriptor, arch, cache), candidate)
            run("xcrun", "lipo", "-verify_arch", arch, candidate)
            candidate.chmod(0o755)
            candidate.replace(output / name)
            write_cache(core, output, record)
            print(f"Staged {output / name}")


def variant_inputs(core, context, inventory):
    spec = VARIANTS[core]
    patches = [f"{patch}.patch" for patch in spec["patches"]]
    sources = {source for patch in patches for source in inventory["patches"][patch]["sources"]}
    inputs = {
        "recipe": spec["recipe"],
        "recipeSHA256": sha256(SCRIPTS / spec["recipe"][0]),
        "buildEnvironment": context,
        "capabilities": spec["capabilities"],
        "patches": {patch: sha256(SCRIPTS / "patches" / patch) for patch in patches},
        "upstreams": {name: inventory["sources"][name] for name in sorted(sources)},
    }
    if core.startswith("melondsds_"):
        inputs["dependencies"] = CONFIG["melonDSDependencies"]
    if spec["recipe"][0] in PATCHED_GIT_RECIPES:
        inputs["patchSourceVerifierSHA256"] = sha256(PATCHED_GIT_SOURCE_VERIFIER)
    elif spec["recipe"][0] in PATCHED_ACCESSORY_GIT_RECIPES:
        inputs["patchSourceVerifierSHA256"] = json_digest({
            path.name: sha256(path) for path in (PATCHED_GIT_SOURCE_VERIFIER, PATCHED_ACCESSORY_SOURCE_VERIFIER)
        })
    elif spec["recipe"][0] == "build-azahar.sh":
        inputs["patchSourceVerifierSHA256"] = sha256(PATCHED_ARCHIVE_SOURCE_VERIFIER)
    if manifest_inputs := spec.get("nativeManifestInputs"):
        inputs["nativeManifestInputs"] = {file: sha256(ROOT / file) for file in manifest_inputs}
    return inputs


def previous_variant_inputs(inputs):
    # Moving MIG outputs preserves the generated sources and arm64 Release objects.
    # The build date is pinned to the archive independently of the save-state format.
    # Retain the exact reviewed Vulkan build and its original receipt when already installed.
    if (inputs["recipe"] == ["build-azahar.sh", "--vulkan"]
        and inputs["recipeSHA256"] == "f7d95707c06bb6114fbe01220507ed7b4c3f14c3b7dc485cbe3b35bec30b3722"
        and inputs.get("patchSourceVerifierSHA256") == "914ab1b0d1edaaba4ece5249d9475dc0d7c47e96b6d28f98a3953c44fdbdead9"
        and inputs["patches"].get(AZAHAR_MIG_PATCH) == "f33191d7f170625510e6c0edf288dd061d9941f90bc99898df2cf43bbacd3818"):
        previous = {**inputs, "recipeSHA256": "4d32c55d6fc96e24f9c6beb2fa36641b8c39b6b7323b777f7d293cb6944926fc",
                    "patches": {name: value for name, value in inputs["patches"].items() if name != AZAHAR_MIG_PATCH}}
        del previous["patchSourceVerifierSHA256"]
        yield previous
        return
    change = VALIDATION_ONLY_RECIPES.get(inputs["recipe"][0], {}).get(inputs["recipeSHA256"])
    if change is None:
        return
    previous_sha, validation_sha = change
    if inputs.get("patchSourceVerifierSHA256") == validation_sha:
        previous = {**inputs, "recipeSHA256": previous_sha}
        previous.pop("patchSourceVerifierSHA256", None)
        yield previous


def ensure_variants(args, arch, output, _, verifier):
    standard_output = (ROOT / f"Cores/{arch}").resolve()
    context = build_context()
    sdk = run("xcrun", "--sdk", "macosx", "--show-sdk-path", capture=True).stdout.strip()
    environment = {**os.environ, "SDKROOT": sdk}
    inventory = patch_inventory()
    for core in dict.fromkeys(args.core):
        spec = VARIANTS[core]
        recipe, *flags = spec["recipe"]
        installs_from_stage = output != standard_output and recipe in (
            "build-mgba-cheats.sh", "build-mgba-ereader.sh", "build-mgba-splitscreen.sh",
        )
        if output != standard_output:
            if recipe in ("build-melonds.sh", "build-melonds-infrared.sh", "build-azahar.sh"):
                flags.extend(("--stage", output))
            elif not installs_from_stage:
                raise ValueError(f"{recipe} installs to the standard Cores directory.")
        inputs = variant_inputs(core, context, inventory)
        extra = spec.get("additionalOutputs", [])
        record, valid = describe_cache(core, arch, output, inputs, extra, verifier=verifier)
        if not args.refresh and not valid:
            for previous in previous_variant_inputs(inputs):
                _, valid = describe_cache(core, arch, output, previous, extra, verifier=verifier)
                if valid:
                    break
        if not args.refresh and valid:
            print(f"Verified {output / library_name(core)}")
            continue
        if installs_from_stage:
            build = run(SCRIPTS / recipe, *flags, "--stage", env=environment, capture=True)
            print(build.stdout, end="")
            candidate = Path(build.stdout.splitlines()[-1])
            run("install", "-m", "755", candidate, output / library_name(core))
        else:
            run(SCRIPTS / recipe, *flags, env=environment)
        run("xcrun", "lipo", "-verify_arch", arch, output / library_name(core))
        verifier.verify(core, output / library_name(core))
        write_cache(core, output, record, extra)


def write_bundle_manifest(args, arch, output, _, verifier):
    bundled = args.bundle_dir.resolve()
    manifest = {"schemaVersion": 1, "platform": "macOS", "architecture": arch, "cores": []}
    origins = None
    if args.from_manifest:
        source = read_record(args.from_manifest)
        if (not isinstance(source, dict) or source.get("platform") != "macOS" or
                source.get("architecture") != arch or source.get("schemaVersion") != 1 or
                not isinstance(source.get("cores"), list)):
            raise ValueError("The source application has invalid core provenance.")
        origins = {}
        for item in source["cores"]:
            if (not isinstance(item, dict) or not isinstance(item.get("core"), str) or
                    item["core"] in origins or not isinstance(item.get("bundledSHA256"), str)):
                raise ValueError("The source application has an invalid core entry.")
            origins[item["core"]] = item
    for library in sorted(bundled.glob("*_libretro.dylib")):
        core = library.name.removesuffix("_libretro.dylib")
        if origins is not None:
            origin = origins.get(core)
            if not origin or not file_matches(library, origin["bundledSHA256"]):
                raise ValueError(f"Release core differs from its recorded origin: {library.name}")
            inputs = origin.get("inputs")
            if not isinstance(inputs, dict) or origin.get("buildKey") != json_digest(inputs):
                raise ValueError(f"Release core has invalid build inputs: {library.name}")
            verifier.verify(core, library)
            entry = dict(origin)
            stamp_runtime_contract(entry, core, arch)
            manifest["cores"].append(entry)
            continue
        record = read_record(record_path(output, core))
        if (not isinstance(record, dict) or record.get("core") != core or record.get("architecture") != arch or
                record.get("platform") != "macOS" or record.get("schemaVersion") != 1 or
                not isinstance(record.get("inputs"), dict) or record.get("buildKey") != json_digest(record["inputs"])):
            raise ValueError(f"Missing provenance for bundled core {library.name}")
        if not file_matches(output / library.name, record.get("sha256", {}).get(library.name)):
            raise ValueError(f"Local core changed after provenance was generated: {library.name}")
        verifier.verify(core, library)
        entry = {
            "core": core,
            "buildKey": record["buildKey"],
            "inputs": record["inputs"],
            "sourceArtifactSHA256": record["sha256"][library.name],
            "bundledSHA256": sha256(library),
        }
        stamp_runtime_contract(entry, core, arch)
        manifest["cores"].append(entry)
    if not manifest["cores"]:
        raise ValueError(f"No cores to record in {bundled}")
    write_record(args.manifest, manifest)


def verify_release_core_records(manifest_path, arch, output):
    if not set(RELEASE_VARIANTS).issubset(NATIVE_VARIANTS):
        raise ValueError("A release core is missing its configured native manifest.")
    manifest = read_record(manifest_path)
    if (not isinstance(manifest, dict) or manifest.get("schemaVersion") != 1 or
            manifest.get("platform") != "macOS" or manifest.get("architecture") != arch or
            not isinstance(manifest.get("cores"), list)):
        raise ValueError(f"Invalid release core provenance: {manifest_path}")
    entries = manifest["cores"]
    names = [item.get("core") for item in entries if isinstance(item, dict)]
    if (len(entries) != len(RELEASE_VARIANTS) or not all(isinstance(name, str) for name in names) or
            sorted(names) != sorted(RELEASE_VARIANTS) or
            {path.name for path in output.iterdir()} != {library_name(core) for core in RELEASE_VARIANTS}):
        raise ValueError("Unexpected cores in the release bundle.")
    for entry in entries:
        core = entry["core"]
        library = output / library_name(core)
        if not file_matches(library, entry.get("bundledSHA256")):
            raise ValueError(f"Signed core does not match its recorded digest: {library.name}")
        inputs = entry.get("inputs")
        if not isinstance(inputs, dict) or entry.get("buildKey") != json_digest(inputs):
            raise ValueError(f"Invalid release provenance inputs: {library.name}")
        contract = runtime_contract(core, arch, inputs)
        if (contract is None or contract != entry.get("runtimeContract") or
                contract["capabilities"] != VARIANTS[core]["capabilities"]):
            raise ValueError(f"Invalid release state contract: {library.name}")
        print(f"Verified signed core digest and state contract: {library.name}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    for name, action in (("fetch", fetch), ("ensure-variants", ensure_variants), ("bundle-manifest", write_bundle_manifest)):
        command = commands.add_parser(name)
        command.set_defaults(action=action)
        command.add_argument("--output-dir", type=Path, help="core directory (defaults to Cores/<architecture>)")
        if name != "bundle-manifest":
            command.add_argument("--core", action="append", choices=BASELINES if name == "fetch" else VARIANTS,
                                 required=name == "ensure-variants")
            command.add_argument("--refresh", action="store_true")
        else:
            command.add_argument("--bundle-dir", type=Path, required=True)
            command.add_argument("--manifest", type=Path, required=True)
            command.add_argument("--from-manifest", type=Path, help="filter and validate an existing application manifest")
    pin = commands.add_parser("pin-melonds-support")
    pin.add_argument("directory", type=Path)
    digest = commands.add_parser("state-inputs-digest", help="print the state-input fingerprint of a local receipt")
    digest.add_argument("receipt", type=Path)
    commands.add_parser("generate-state-contract-registry", help="update the reviewed runtime state ABI anchors")
    commands.add_parser("verify-patch-inventory")
    commands.add_parser("release-variants", help="list the cores shipped in the macOS release archive")
    manifest_probe = commands.add_parser("verify-native-manifests", help="probe the exports of trusted built cores")
    manifest_probe.add_argument("--core", action="append", choices=NATIVE_VARIANTS)
    manifest_probe.add_argument("--release-manifest", type=Path, help="also verify the extracted release's provenance")
    probe_location = manifest_probe.add_mutually_exclusive_group()
    probe_location.add_argument("--output-dir", type=Path, help="core directory (defaults to Cores/<architecture>)")
    probe_location.add_argument("--library", type=Path, help="probe one staged dylib (requires one --core)")
    args = parser.parse_args()
    if args.command == "release-variants":
        print("\n".join(RELEASE_VARIANTS))
        return 0
    if args.command == "state-inputs-digest":
        receipt = read_record(args.receipt)
        if (not isinstance(receipt, dict) or receipt.get("schemaVersion") != 1 or
                not isinstance(receipt.get("inputs"), dict) or receipt.get("buildKey") != json_digest(receipt["inputs"])):
            print(f"Invalid core receipt: {args.receipt}", file=sys.stderr)
            return 1
        print(state_inputs_sha256(receipt["inputs"]))
        return 0
    if args.command in ("verify-patch-inventory", "generate-state-contract-registry"):
        try:
            inventory = patch_inventory()
            registries = {
                SWIFT_STATE_REGISTRY: swift_state_registry(),
                SWIFT_IPAD_STATE_REGISTRY: swift_ipad_state_registry(CONFIG.get("ipadStateCompatibility")),
            }
            if args.command == "generate-state-contract-registry":
                for path, source in registries.items():
                    path.write_text(source)
                    print(f"Updated {path.relative_to(ROOT)}")
                return 0
            for path, source in registries.items():
                if not path.exists() or path.read_text() != source:
                    raise ValueError(f"The Swift state contract registry {path.name} is stale. Run generate-state-contract-registry.")
        except (OSError, KeyError, ValueError) as error:
            print(f"Patch inventory validation failed: {error}", file=sys.stderr)
            return 1
        print(f"Verified {len(inventory['patches'])} patches")
        return 0
    if args.command == "pin-melonds-support":
        try:
            pin_melonds_dependencies(args.directory.resolve())
        except (OSError, ValueError, subprocess.CalledProcessError) as error:
            print(f"Core source pinning failed: {error}", file=sys.stderr)
            return 1
        return 0
    arch = platform.machine()
    if platform.system() != "Darwin" or arch not in ("arm64", "x86_64"):
        parser.error(f"macOS with arm64 or x86_64 is required, got {platform.system()} {arch}.")
    output = (args.output_dir or ROOT / f"Cores/{arch}").resolve()
    if args.command == "verify-native-manifests":
        if args.library and len(args.core or []) != 1:
            manifest_probe.error("--library requires exactly one --core")
        if args.release_manifest and (not args.output_dir or args.core):
            manifest_probe.error("--release-manifest requires --output-dir and uses the release core list")
        try:
            if args.release_manifest:
                verify_release_core_records(args.release_manifest, arch, output)
            cores = RELEASE_VARIANTS if args.release_manifest else args.core or NATIVE_VARIANTS
            with NativeManifestVerifier() as verifier:
                for core in dict.fromkeys(cores):
                    verifier.verify(core, args.library or output / library_name(core))
        except (OSError, ValueError, subprocess.CalledProcessError) as error:
            print(error, file=sys.stderr)
            return 1
        return 0
    cache = ROOT / f".build/macos-baseline-cores/{arch}"
    output.mkdir(parents=True, exist_ok=True)
    cache.mkdir(parents=True, exist_ok=True)
    try:
        with (cache / ".lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            with NativeManifestVerifier() as verifier:
                args.action(args, arch, output, cache, verifier)
    except (OSError, KeyError, ValueError, subprocess.CalledProcessError, zipfile.BadZipFile) as error:
        print(f"Core provisioning failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
