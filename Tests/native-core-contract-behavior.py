#!/usr/bin/env python3
"""Exercise source preparation and release verification with small local fixtures."""

import hashlib
import json
import os
from pathlib import Path
import platform
import runpy
import shlex
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
PROVISIONER = ROOT / "Scripts/core-provenance.py"
ARCHIVE_SOURCE = ROOT / "Scripts/patched-archive-source.py"
BRIDGE = ROOT / "Sources/RetroBridge"
HEADERS = BRIDGE / "include"
MGBA = "mgba_cheats"
MGBA_FORMAT = '"mgba-0756cfb/v1"'
MGBA_CAPS = ("STUDIO_CORE_CAP_CHEAT_RESET | STUDIO_CORE_CAP_GB_RTC | STUDIO_CORE_CAP_GBA_RTC | "
             "STUDIO_CORE_CAP_GBA_EREADER")
SAMEBOY = "sameboy"
SAMEBOY_CAPS = "STUDIO_CORE_CAP_GB_LINK | STUDIO_CORE_CAP_GB_INFRARED | STUDIO_CORE_CAP_GB_PRINTER"
SPLITSCREEN = "mgba_splitscreen"
SPLITSCREEN_CAPS = ("STUDIO_CORE_CAP_GBA_LINK | STUDIO_CORE_CAP_GBA_WIRELESS | "
                    "STUDIO_CORE_CAP_GBA_RTC | STUDIO_CORE_CAP_GBA_EREADER")
EREADER = "mgba_ereader"
EREADER_CAPS = "STUDIO_CORE_CAP_CHEAT_RESET | STUDIO_CORE_CAP_GBA_EREADER"
INFRARED_DS = "melondsds_infrared"
INFRARED_DS_CAPS = ("STUDIO_CORE_CAP_DS_HOST_CLOCK | STUDIO_CORE_CAP_DS_SECURE_AREA | "
                    "STUDIO_CORE_CAP_DS_LOCAL_LINK | STUDIO_CORE_CAP_DS_INFRARED | STUDIO_CORE_CAP_DS_NATIVE_MENU")
DS_CLOCK_EXPORT = "\nbool retro_melonds_set_host_clock(bool enabled) { return enabled; }\n"
CHEAT_EXPORTS = """
void retro_cheat_reset(void) {}
void retro_cheat_set(unsigned index, bool enabled, const char *code) { (void)index; (void)enabled; (void)code; }
"""
PRINTER_EXPORT = """
bool retro_studio_set_gb_printer(void (*callback)(const uint32_t *, unsigned, unsigned, unsigned)) {
    return callback != NULL;
}
"""
# The loader calls only the API version when opening these diagnostic libraries.
LIBRETRO_EXPORTS = """
unsigned retro_api_version(void) { return RETRO_API_VERSION; }
void retro_set_environment(retro_environment_t callback) { (void)callback; }
void retro_set_video_refresh(retro_video_refresh_t callback) { (void)callback; }
void retro_set_audio_sample(retro_audio_sample_t callback) { (void)callback; }
void retro_set_audio_sample_batch(retro_audio_sample_batch_t callback) { (void)callback; }
void retro_set_input_poll(retro_input_poll_t callback) { (void)callback; }
void retro_set_input_state(retro_input_state_t callback) { (void)callback; }
void retro_set_controller_port_device(unsigned port, unsigned device) { (void)port; (void)device; }
void retro_init(void) {}
void retro_deinit(void) {}
void retro_get_system_info(struct retro_system_info *info) { (void)info; }
void retro_get_system_av_info(struct retro_system_av_info *info) { (void)info; }
bool retro_load_game(const struct retro_game_info *game) { (void)game; return false; }
void retro_unload_game(void) {}
void retro_run(void) {}
void retro_reset(void) {}
size_t retro_serialize_size(void) { return 0; }
bool retro_serialize(void *data, size_t length) { (void)data; (void)length; return false; }
bool retro_unserialize(const void *data, size_t length) { (void)data; (void)length; return false; }
size_t retro_get_memory_size(unsigned id) { (void)id; return 0; }
void *retro_get_memory_data(unsigned id) { (void)id; return NULL; }
"""
SPLITSCREEN_EXPORTS = {
    "retro_load_game_special": """
bool retro_load_game_special(unsigned type, const struct retro_game_info *games, size_t count) {
    return type != 0 && games != NULL && count == 2;
}
""",
    "retro_mgba_load_gba_link_rtc": """
bool retro_mgba_load_gba_link_rtc(unsigned player, const uint8_t *bytes, size_t count) {
    return player < 2 && bytes != NULL && count == 16;
}
""",
    "retro_mgba_save_gba_link_rtc": """
bool retro_mgba_save_gba_link_rtc(unsigned player, void *bytes, size_t count) {
    return player < 2 && bytes != NULL && count == 16;
}
""",
    "retro_studio_ereader_pending": """
int retro_studio_ereader_pending(unsigned player) { return player < 2 ? 0 : -1; }
""",
    "retro_studio_ereader_queue": """
bool retro_studio_ereader_queue(unsigned player, const uint8_t *bytes, size_t length,
                               const size_t *strip_sizes, size_t count) {
    return player < 2 && bytes != NULL && length != 0 && strip_sizes != NULL && count != 0;
}
""",
}
EREADER_EXPORTS = SPLITSCREEN_EXPORTS["retro_studio_ereader_pending"] + SPLITSCREEN_EXPORTS["retro_studio_ereader_queue"]
EREADER_CARTRIDGE_EXPORT = "\nbool retro_studio_ereader_cartridge(void) { return false; }\n"
ENHANCED_EXPORTS = EREADER_EXPORTS + EREADER_CARTRIDGE_EXPORT + CHEAT_EXPORTS
MELONDS_CAPS = (
    "STUDIO_CORE_CAP_DS_HOST_CLOCK | STUDIO_CORE_CAP_DS_SECURE_AREA | STUDIO_CORE_CAP_DS_SLOT2_FLASH | "
    "STUDIO_CORE_CAP_DS_SLOT2_SRAM | STUDIO_CORE_CAP_DS_OPENGL | STUDIO_CORE_CAP_DS_OPENGL_STATE | STUDIO_CORE_CAP_DS_JIT | "
    "STUDIO_CORE_CAP_DS_LOCAL_LINK | STUDIO_CORE_CAP_DS_INFRARED | STUDIO_CORE_CAP_DS_NATIVE_MENU"
)
LEGACY_MELONDS_DEFINITIONS = {
    "clock": ("HAVE_OPENGL", "ENABLE_JIT"),
    "slot2": (),
    "opengl": ("HAVE_OPENGL",),
}
AZAHAR_CAPS = (
    "STUDIO_CORE_CAP_3DS_STATES | STUDIO_CORE_CAP_3DS_STEREO | STUDIO_CORE_CAP_3DS_CAMERA | "
    "STUDIO_CORE_CAP_3DS_MOTION | STUDIO_CORE_CAP_3DS_CHEATS | STUDIO_CORE_CAP_3DS_HOST_CLOCK | "
    "STUDIO_CORE_CAP_3DS_STATE_REBIND"
)
AZAHAR_EXTENSIONS = """\
unsigned retro_studio_3ds_stereo_version(void) { return 1; }
bool retro_studio_set_3ds_camera_frame(const uint8_t *rgba, unsigned width, unsigned height, size_t stride) {
    return rgba == NULL && width == 0 && height == 0 && stride == 0;
}
bool handheld_azahar_valid_cheat(const char *code) { return code != NULL; }
"""
AZAHAR_EXPORTS = LIBRETRO_EXPORTS + CHEAT_EXPORTS + AZAHAR_EXTENSIONS


class PatchInventoryTests(unittest.TestCase):
    def test_warm_git_source_accepts_only_reviewed_patch_prefixes_without_touching_local_edits(self):
        with tempfile.TemporaryDirectory(prefix="handheld-warm-source-") as temporary:
            work = Path(temporary)
            checkout = work / "source"
            checkout.mkdir()
            git = ["git", "-C", checkout]
            subprocess.run([*git, "init", "--quiet"], check=True)
            tracked = checkout / "core.c"
            separate = checkout / "separate.c"
            excluded = checkout / "excluded.c"
            tracked.write_text("base\n")
            separate.write_text("pinned\n")
            excluded.write_text("base excluded\n")
            (checkout / ".gitignore").write_text("build-*\n")
            subprocess.run([*git, "add", "."], check=True)
            subprocess.run([*git, "-c", "user.name=Local fixture", "-c", "user.email=fixture@example.invalid",
                            "-c", "commit.gpgSign=false", "commit", "--quiet", "-m", "Pinned source"], check=True)
            revision = subprocess.check_output([*git, "rev-parse", "HEAD"], text=True).strip()
            index = checkout / ".git/index"
            first = work / "first.patch"
            second = work / "second.patch"
            tracked.write_text("first\n")
            first.write_bytes(subprocess.check_output([*git, "diff", "--", "core.c"]))
            subprocess.run([*git, "add", "core.c"], check=True)
            tracked.write_text("final\n")
            excluded.write_text("excluded patch content\n")
            second.write_bytes(subprocess.check_output([*git, "diff", "--", "core.c", "excluded.c"]))
            subprocess.run([*git, "restore", "--source=HEAD", "--staged", "--worktree", "core.c", "excluded.c"],
                           check=True)
            pinned_index = index.read_bytes()

            shell = r"""
set -euo pipefail
source "$1"
shift
apply_fixture_patch() { git -C "$1" apply "${@:3}" --exclude=excluded.c "$2"; }
"$1" "$2" "$3" apply_fixture_patch "$4" "$5"
"""
            command = ["bash", "-c", shell, "test", ROOT / "Scripts/patched-git-source.sh"]

            def verify(action):
                return subprocess.run([*command, action, checkout, revision, first, second], capture_output=True,
                                      text=True, check=False)

            self.assertEqual(verify("git_source_patch_prefix").stdout.strip(), "0")
            subprocess.run([*git, "apply", first], check=True)
            self.assertEqual(verify("git_source_patch_prefix").stdout.strip(), "1")
            self.assertEqual(index.read_bytes(), pinned_index)

            separate.write_text("developer tracked edit\n")
            ignored = checkout / "build-extra.h"
            ignored.write_text("developer ignored edit\n")
            rejected = verify("prepare_patched_git_source")
            self.assertNotEqual(rejected.returncode, 0, rejected.stdout)
            self.assertIn("separate.c", rejected.stderr)
            self.assertIn("build-extra.h", rejected.stderr)
            self.assertEqual(tracked.read_text(), "first\n")
            self.assertEqual(separate.read_text(), "developer tracked edit\n")
            self.assertEqual(ignored.read_text(), "developer ignored edit\n")
            self.assertEqual(index.read_bytes(), pinned_index)

            separate.write_text("pinned\n")
            ignored.unlink()
            resumed = verify("prepare_patched_git_source")
            self.assertEqual(resumed.returncode, 0, resumed.stderr)
            self.assertEqual(tracked.read_text(), "final\n")
            self.assertEqual(excluded.read_text(), "base excluded\n")
            self.assertEqual(verify("git_source_patch_prefix").stdout.strip(), "2")
            self.assertEqual(index.read_bytes(), pinned_index)

    def test_validated_desktop_recipes_can_reuse_only_their_exact_previous_inputs(self):
        scripts = runpy.run_path(str(PROVISIONER))
        inventory = scripts["patch_inventory"]()
        older_melonds = "39a562c687e9f6f8f8e021904a87f24449d96bc28d495cdb3b9a95193eef5b90"
        cases = {
            MGBA: "e4eaa7b959611c360e89772aadcac4be3fb969fc0714a029cef01b5df9bc3246",
            "melondsds_clock": older_melonds,
            "melondsds_slot2": older_melonds,
            "melondsds_opengl": older_melonds,
            "melondsds_unified": older_melonds,
        }
        for core, older_sha in cases.items():
            with self.subTest(core=core):
                inputs = scripts["variant_inputs"](core, {"cmake": "fixture"}, inventory)
                previous = {**inputs, "recipeSHA256": older_sha}
                del previous["patchSourceVerifierSHA256"]
                aliases = scripts["previous_variant_inputs"]
                self.assertEqual(list(aliases(inputs)), [previous])
                altered = {**inputs, "patchSourceVerifierSHA256": "a" * 64}
                self.assertEqual(list(aliases(altered)), [])

    def test_accessory_source_checks_verified_overlays_and_preserves_generated_files(self):
        with tempfile.TemporaryDirectory(prefix="handheld-accessory-source-") as temporary:
            work = Path(temporary)
            checkout = work / "source"
            checkout.mkdir()
            git = ["git", "-C", checkout]
            subprocess.run([*git, "init", "--quiet"], check=True)
            tracked = checkout / "core.c"
            unchanged = checkout / "adapter.c"
            tracked.write_text("upstream\n")
            unchanged.write_text("pinned\n")
            (checkout / ".gitignore").write_text("build/\nlocal/\n")
            subprocess.run([*git, "add", "."], check=True)
            subprocess.run([*git, "-c", "user.name=Local fixture", "-c", "user.email=fixture@example.invalid",
                            "-c", "commit.gpgSign=false", "commit", "--quiet", "-m", "Pinned source"], check=True)
            revision = subprocess.check_output([*git, "rev-parse", "HEAD"], text=True).strip()
            index = checkout / ".git/index"
            pinned_index = index.read_bytes()
            patch = work / "recipe.patch"
            tracked.write_text("patched\n")
            patch.write_bytes(subprocess.check_output([*git, "diff", "--", "core.c"]))
            tracked.write_text("upstream\n")

            overlay = checkout / "rfu.c"
            overlay.write_text("pinned RFU input\n")
            digest = hashlib.sha256(overlay.read_bytes()).hexdigest()
            output = checkout / "build/core.o"
            output.parent.mkdir()
            output.write_bytes(b"reusable build output")
            output_time = output.stat().st_mtime_ns
            shell = r"""
set -euo pipefail
source "$1"
verify_accessory_cache_file "$2/rfu.c" "$3"
prepare_patched_accessory_source "$2" "$4" apply_git_source_patch build rfu.c -- "$5"
"""
            command = ["bash", "-c", shell, "test", ROOT / "Scripts/patched-accessory-source.sh",
                       checkout, digest, revision, patch]

            for expected in ("first build", "warm build"):
                with self.subTest(mode=expected):
                    result = subprocess.run(command, capture_output=True, text=True)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(tracked.read_text(), "patched\n")
                    self.assertEqual(index.read_bytes(), pinned_index)
                    self.assertEqual(output.stat().st_mtime_ns, output_time)

            unchanged.write_text("unrelated tracked change\n")
            ignored = checkout / "local/extra.h"
            ignored.parent.mkdir()
            ignored.write_text("unexpected ignored source\n")
            result = subprocess.run(command, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("adapter.c", result.stderr)
            self.assertIn("local/extra.h", result.stderr)
            self.assertEqual(unchanged.read_text(), "unrelated tracked change\n")
            self.assertEqual(ignored.read_text(), "unexpected ignored source\n")
            self.assertEqual(index.read_bytes(), pinned_index)

            unchanged.write_text("pinned\n")
            ignored.unlink()
            overlay.write_text("unexpected RFU input\n")
            result = subprocess.run(command, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("rfu.c", result.stderr)
            self.assertEqual(overlay.read_text(), "unexpected RFU input\n")
            self.assertEqual(output.read_bytes(), b"reusable build output")

    def test_accessory_receipts_bind_both_source_verifiers_without_legacy_alias(self):
        scripts = runpy.run_path(str(PROVISIONER))
        inventory = scripts["patch_inventory"]()
        verifier_digests = {name: hashlib.sha256((ROOT / "Scripts" / name).read_bytes()).hexdigest()
                            for name in ("patched-git-source.sh", "patched-accessory-source.sh")}
        digest = scripts["json_digest"](verifier_digests)
        for core in (SAMEBOY, SPLITSCREEN):
            with self.subTest(core=core):
                inputs = scripts["variant_inputs"](core, {"cmake": "fixture"}, inventory)
                self.assertEqual(inputs["patchSourceVerifierSHA256"], digest)
                self.assertEqual(list(scripts["previous_variant_inputs"](inputs)), [])

    def test_azahar_mig_relocation_preserves_the_exact_vulkan_receipt(self):
        scripts = runpy.run_path(str(PROVISIONER))
        inventory = scripts["patch_inventory"]()
        inputs = scripts["variant_inputs"]("azahar_vulkan", {"cmake": "fixture"}, inventory)
        patch = "azahar-dynarmic-mig-build-tree.patch"
        expected = {**inputs, "recipeSHA256": "4d32c55d6fc96e24f9c6beb2fa36641b8c39b6b7323b777f7d293cb6944926fc",
                    "patches": dict(inputs["patches"])}
        del expected["patchSourceVerifierSHA256"]
        del expected["patches"][patch]
        aliases = scripts["previous_variant_inputs"]
        self.assertEqual(list(aliases(inputs)), [expected])
        for override in (
            {"recipeSHA256": "a" * 64},
            {"patchSourceVerifierSHA256": "b" * 64},
            {"patches": {**inputs["patches"], patch: "c" * 64}},
            {"recipe": ["build-azahar.sh"]},
        ):
            with self.subTest(override=override):
                self.assertEqual(list(aliases({**inputs, **override})), [])

    def test_patch_entrypoints_and_upstream_status_must_match_local_evidence(self):
        validate = runpy.run_path(str(PROVISIONER))["patch_inventory"]
        original = (ROOT / "Scripts/patches/manifest.json").read_text()
        shared = "mgba-gba-rtc-tail.patch"
        backport = "eden-debug-output-exit-v0.2.1.patch"
        cases = (
            (shared, "entrypoints", ["build-mgba-cheats.sh"], "Build entrypoints do not match"),
            (shared, "entrypoints", ["build-azahar.sh"], "Build entrypoints do not match"),
            (shared, "upstreamStatus", "merged", "Missing or invalid upstream status"),
            (backport, "upstreamReference", None, "Upstream status backport needs a reference"),
        )
        with tempfile.TemporaryDirectory(prefix="handheld-patch-inventory-") as temporary:
            manifest = Path(temporary) / "manifest.json"
            manifest.write_text(original)
            validate(manifest)
            for patch, key, value, diagnostic in cases:
                with self.subTest(patch=patch, key=key, value=value):
                    inventory = json.loads(original)
                    inventory["patches"][patch][key] = value
                    manifest.write_text(json.dumps(inventory))
                    with self.assertRaisesRegex(ValueError, diagnostic):
                        validate(manifest)

    def test_legacy_state_capabilities_are_bound_to_reviewed_inputs(self):
        recipes = runpy.run_path(str(PROVISIONER))
        describe = recipes["runtime_contract"]
        for core in (MGBA, "melondsds_unified"):
            spec = recipes["VARIANTS"][core]
            legacy = spec["legacyStateCapabilities"]
            new_digest = next(digest for digest in spec["stateInputsSHA256"] if digest not in legacy)
            new_capabilities = spec["capabilities"]
            legacy_capabilities = next(iter(legacy.values()))
            cohorts = [(old, capabilities, new_capabilities) for old, capabilities in legacy.items()]
            cohorts.append((new_digest, new_capabilities, legacy_capabilities))
            for digest, supported, other in cohorts:
                with self.subTest(core=core, digest=digest), patch.dict(describe.__globals__, state_inputs_sha256=lambda _: digest):
                    contract = describe(core, "arm64", {"capabilities": supported})
                    self.assertEqual(contract["capabilities"], supported)
                    self.assertEqual(contract["stateFormat"], spec["stateFormat"])
                    self.assertIsNone(describe(core, "arm64", {"capabilities": other}))

    def test_historical_artifacts_and_migration_key_require_unambiguous_sha256_evidence(self):
        scripts = runpy.run_path(str(PROVISIONER))
        validate = scripts["validate_legacy_state_compatibility"]
        original = json.dumps(scripts["CONFIG"]["legacyStateCompatibility"])
        reviewed = json.loads(original)
        software = reviewed["dsReplayArtifacts"]["software"][0]
        cases = (
            (("pinnedMGBAStockSource",), ["https://github.com/libretro/mgba.git", "main"], "Invalid pinned stock mGBA source"),
            (("mgbaSnapshotArtifacts",), ["SHA256 digest: " + software], "Invalid legacy state artifacts"),
            (("azaharSnapshotArtifacts",), [17], "Invalid legacy state artifacts"),
            (("azaharRendererSnapshotArtifacts",), [], "Invalid legacy state artifacts"),
            (("dsReplayArtifacts", "software"), [software, software], "Invalid legacy state artifacts"),
            (("dsReplayArtifacts", "opengl"), [software], "must be disjoint"),
            (("dsClockMigration", "artifacts"), [software], "must be disjoint"),
            (("dsClockMigration", "buildKey"), software.upper(), "Invalid DS clock migration"),
            (("dsReplayArtifacts",), {"software": [software]}, "Invalid legacy DS replay renderers"),
            (("unexpectedField",), [software], "Invalid legacy state compatibility fields"),
        )
        validate(reviewed)
        for fields, value, diagnostic in cases:
            with self.subTest(fields=fields):
                policy = json.loads(original)
                branch = policy
                for field in fields[:-1]:
                    branch = branch[field]
                branch[fields[-1]] = value
                with self.assertRaisesRegex(ValueError, diagnostic):
                    validate(policy)

    def test_ipad_state_registry_rejects_mixed_targets_and_unversioned_inputs(self):
        scripts = runpy.run_path(str(PROVISIONER))
        generate = scripts["swift_ipad_state_registry"]
        policy = scripts["CONFIG"]["ipadStateCompatibility"]
        original = json.dumps(policy)
        self.assertIn("mgba-0756cfb-ipad/v1", generate(policy))

        mixed = json.loads(original)
        mixed["mgba"]["legacyBuildIDs"]["iphoneos"] = policy["mgba"]["legacyBuildIDs"]["iphonesimulator"]
        with self.assertRaisesRegex(ValueError, "shared iPad legacy state build"):
            generate(mixed)

        for field, value in (("stateFormat", "Unsafe format"), ("stateFormat", "melonds-16f127d-ipad"),
                             ("capabilities", True)):
            changed = json.loads(original)
            changed["melonDS"][field] = value
            with self.subTest(field=field), self.assertRaisesRegex(ValueError, "state format or capabilities"):
                generate(changed)


class PatchedArchiveSourceTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="handheld-archive-source-")
        self.addCleanup(temporary.cleanup)
        self.work = Path(temporary.name)
        original = self.work / "upstream"
        files = original / "src"
        files.mkdir(parents=True)
        (files / "core.c").write_text("prefix\nbefore\nbase\nafter\n")
        (files / "current.c").symlink_to("core.c")
        (files / "untouched.bin").write_bytes(b"\x00\xffsource")
        runner = files / "run.sh"
        runner.write_text("#!/bin/sh\nexit 0\n")
        runner.chmod(0o755)

        self.archive = self.work / "source.tar.xz"
        with tarfile.open(self.archive, "w:xz", dereference=False) as archive:
            archive.add(original, arcname="upstream")
        self.digest = hashlib.sha256(self.archive.read_bytes()).hexdigest()
        self.source = self.work / "cached source"
        self.core = self.source / "src/core.c"
        self.first = self.work / "01-add-code.patch"
        self.first.write_text("""\
--- a/src/core.c
+++ b/src/core.c
@@ -1,3 +1,3 @@
 before
-base
+first
 after
--- /dev/null
+++ b/src/added.c
@@ -0,0 +1 @@
+new source
""")
        self.second = self.work / "02-update-code.patch"
        self.second.write_text("""\
--- a/src/core.c
+++ b/src/core.c
@@ -1,4 +1,4 @@
 prefix
 before
-first
+final
 after
--- a/src/added.c
+++ b/src/added.c
@@ -1 +1 @@
-new source
+updated source
""")

    def prepare(self, *patches, digest=None):
        command = [sys.executable, ARCHIVE_SOURCE, "prepare", "--archive", self.archive,
                   "--archive-sha256", self.digest if digest is None else digest,
                   "--strip-components", "1", "--source", self.source]
        for item in patches:
            command.extend(("--patch", item))
        return subprocess.run(command, capture_output=True, text=True, check=False)

    def expect_prepared(self, *patches):
        result = self.prepare(*patches)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    @staticmethod
    def snapshot(source):
        contents = {}
        for item in sorted(source.rglob("*")):
            info = item.lstat()
            if item.is_symlink():
                value = os.readlink(item)
            elif item.is_file():
                value = item.read_bytes()
            else:
                value = None
            contents[item.relative_to(source)] = (info.st_mode, info.st_ino, info.st_mtime_ns, value)
        return contents

    def expect_rejected_and_preserved(self, *patches, digest=None):
        before = self.snapshot(self.source)
        root = self.source.lstat()
        result = self.prepare(*patches, digest=digest)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertEqual(self.source.lstat().st_ino, root.st_ino)
        self.assertEqual(self.source.lstat().st_mtime_ns, root.st_mtime_ns)
        self.assertEqual(self.snapshot(self.source), before)

    def test_archive_patches_keep_exact_offsets_chaining_and_added_files_on_cold_and_warm_runs(self):
        self.expect_prepared()
        self.assertEqual(self.core.read_text(), "prefix\nbefore\nbase\nafter\n")
        self.expect_prepared()
        shutil.rmtree(self.source)

        self.expect_prepared(self.first, self.second)
        self.assertEqual(self.core.read_text(), "prefix\nbefore\nfinal\nafter\n")
        self.assertEqual((self.source / "src/added.c").read_text(), "updated source\n")
        self.assertEqual((self.source / "src/untouched.bin").read_bytes(), b"\x00\xffsource")
        self.assertEqual(os.readlink(self.source / "src/current.c"), "core.c")
        self.assertEqual(stat.S_IMODE((self.source / "src/run.sh").stat().st_mode), 0o755)
        self.assertFalse(list(self.source.rglob("*.orig")))
        before = self.snapshot(self.source)
        source_inode = self.source.stat().st_ino
        self.expect_prepared(self.first, self.second)
        self.assertEqual(self.source.stat().st_ino, source_inode)
        self.assertEqual(self.snapshot(self.source), before)
        self.expect_rejected_and_preserved(self.first)

    def test_archive_source_rejects_local_changes_and_keeps_the_modified_tree(self):
        def retarget_link():
            link = self.source / "src/current.c"
            link.unlink()
            link.symlink_to("./core.c")

        cases = {
            "changed bytes": lambda: self.core.write_text("local material\n"),
            "removed path": lambda: (self.source / "src/untouched.bin").unlink(),
            "untracked path": lambda: (self.source / "src/unexpected.c").write_text("local material\n"),
            "patch backup": lambda: self.core.with_suffix(".c.orig").write_text("local backup\n"),
            "empty directory": lambda: (self.source / "src/generated").mkdir(),
            "executable mode": lambda: (self.source / "src/run.sh").chmod(0o744),
            "different link target": retarget_link,
        }
        for name, modify in cases.items():
            with self.subTest(change=name):
                self.expect_prepared(self.first, self.second)
                modify()
                self.expect_rejected_and_preserved(self.first, self.second)
                shutil.rmtree(self.source)

    def test_checksum_and_later_patch_failures_never_publish_partial_source(self):
        lock = self.work / f".{self.source.name}.lock"
        for name, arguments, digest in (
                ("archive checksum", (self.first, self.second), "0" * 64),
                ("patch order", (self.second, self.first), self.digest),
                ("late patch", (self.first, self.second, self.first), self.digest)):
            with self.subTest(failure=name):
                siblings = set(self.work.iterdir()) - {lock}
                result = self.prepare(*arguments, digest=digest)
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertEqual(set(self.work.iterdir()) - {lock}, siblings)

        self.expect_prepared(self.first, self.second)
        self.expect_rejected_and_preserved(self.first, self.second, digest="0" * 64)
        self.expect_rejected_and_preserved(self.second, self.first)


class NativeCoreContractTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="handheld-native-contract-")
        self.addCleanup(temporary.cleanup)
        self.directory = Path(temporary.name)

    def test_bridge_exports_public_header_functions_and_hides_extracted_helpers(self):
        graphics_definitions = ["-DHANDHELD_NATIVE_OPENGL", "-DHANDHELD_NATIVE_VULKAN"]
        graphics_sources = [BRIDGE / "RetroGL.c", BRIDGE / "RetroVK.c", "-framework", "OpenGL"]
        private_functions = {
            "ds_wifi_receive", "ds_wifi_send", "get_gl_framebuffer", "get_vk_proc_address", "receive_printer_strip",
            "rb_audio_batch", "rb_audio_sample", "rb_input_poll", "rb_input_state",
            "rb_core_register_frontend", "rb_core_initialize", "rb_core_load_content", "rb_core_configure_av",
            "rb_core_deactivate", "rb_copy_error", "rb_fail_ds_launch", "rb_video_refresh", "rb_video_submit_3ds_anaglyph",
            "rb_session_calling", "rb_session_check_graphics", "rb_session_cheat_format", "rb_session_create",
            "rb_session_prepare_ds_wifi", "rb_session_set_calling", "rb_session_set_ds_error", "rb_session_set_error",
            "rb_session_start_ds_wifi", "rb_session_start_graphics",
        }
        for name, definitions, graphics in (("software", [], []), ("desktop", graphics_definitions, graphics_sources)):
            with self.subTest(configuration=name):
                clang = ["xcrun", "clang", "-std=c11", "-I", HEADERS, *definitions]
                dependencies = subprocess.check_output(
                    [*clang, "-MM", "-MT", "bridge", "-x", "c", HEADERS / "RetroBridge.h"], text=True, timeout=15)
                dependency_paths = map(Path, shlex.split(dependencies.partition(":")[2].replace("\\\n", " ")))
                public_headers = [path for path in dependency_paths if path.is_relative_to(HEADERS)]
                # ExtractAPI only reports declarations from its explicit input headers.
                graph = json.loads(subprocess.check_output(
                    [*clang, "-extract-api", "-x", "c-header", *public_headers, "-o", "-"], timeout=15))
                public_functions = {
                    symbol["names"]["title"] for symbol in graph["symbols"]
                    if symbol["kind"]["identifier"] == "c.func"
                    and not any(token["spelling"] == "static" for token in symbol["declarationFragments"])
                }
                self.assertTrue(public_functions, "Clang did not report any public bridge functions")

                library = self.directory / f"RetroBridge-{name}.dylib"
                subprocess.run([ROOT / "Scripts/clang-retro-bridge.sh", "-std=c11", "-dynamiclib", "-Wall", "-Wextra",
                                "-Werror", *definitions, BRIDGE / "RetroAudioMetrics.c", BRIDGE / "RetroAudioRing.c",
                                *graphics, "-o", library], check=True, timeout=60)
                symbols = subprocess.check_output(["xcrun", "nm", "-gjU", library], text=True, timeout=15)
                exports = {symbol.removeprefix("_") for symbol in symbols.splitlines()}
                self.assertFalse(missing := sorted(public_functions - exports), f"Missing public exports: {missing}")
                self.assertFalse(leaked := sorted(private_functions & exports), f"New private exports: {leaked}")

    def core_path(self, core=MGBA):
        return self.directory / f"{core}_libretro.dylib"

    def compile_core(self, core=MGBA, *, state_format=MGBA_FORMAT, capabilities=MGBA_CAPS,
                     schema="STUDIO_CORE_MANIFEST_SCHEMA_VERSION", size="sizeof(StudioCoreManifest)",
                     provider=None, exports=None, destination=None, reexport=None, definitions=()):
        if exports is None:
            exports = ENHANCED_EXPORTS if core == MGBA else ""
        if provider is None:
            provider = f"""
const StudioCoreManifest *studio_core_manifest(void) {{
    static const StudioCoreManifest manifest = {{
        .schema_version = {schema},
        .struct_size = {size},
        .capabilities = {capabilities},
        .state_format = {state_format},
    }};
    return &manifest;
}}
"""
        source = self.directory / "fixture.c"
        source.write_text('#include "StudioCoreManifest.h"\n#include "StudioCoreAccessoryCapabilities.h"\n'
                          '#include "StudioGBACapabilities.h"\n#include "StudioDSCapabilities.h"\n#include "vendor/libretro.h"\n'
                          '#include <stdbool.h>\n#include <stddef.h>\n' + provider + exports)
        dependencies = ["-Xlinker", "-reexport_library", "-Xlinker", reexport] if reexport else []
        compile_flags = [f"-D{definition}" for definition in definitions]
        subprocess.run(["xcrun", "--sdk", "macosx", "clang", "-arch", platform.machine(), "-std=c11", "-dynamiclib",
                        "-Wall", "-Wextra", "-Werror", "-I", BRIDGE, "-I", HEADERS, *compile_flags, source, *dependencies,
                        "-o", destination or self.core_path(core)],
                       check=True)

    def provisioner(self, command, *arguments, library=None):
        location = ("--library", library) if library else ("--output-dir", self.directory)
        return subprocess.run([sys.executable, PROVISIONER, command, *location, *arguments],
                              cwd=ROOT, capture_output=True, text=True, timeout=20)

    def expect_accepted(self, result):
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def expect_rejected(self, result, filename=MGBA):
        self.assertGreater(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(filename, result.stdout + result.stderr)

    def compile_other_release_cores(self):
        self.compile_core("melondsds_unified", state_format='"melonds-16f127d/v1"', capabilities=MELONDS_CAPS,
                          exports=LIBRETRO_EXPORTS + DS_CLOCK_EXPORT)
        self.compile_core("azahar_vulkan", state_format='"azahar-2127.1.1/v1"',
                          capabilities=AZAHAR_CAPS + " | STUDIO_CORE_CAP_VULKAN | STUDIO_CORE_CAP_3DS_TEXTURES",
                          exports=AZAHAR_EXPORTS)

    def compile_legacy_azahar(self):
        self.compile_core("azahar_states", state_format='"azahar-2127.1.1/v1"', capabilities=AZAHAR_CAPS,
                          exports=AZAHAR_EXPORTS)

    def compile_legacy_melonds(self, mode, exports=LIBRETRO_EXPORTS + DS_CLOCK_EXPORT, reexport=None):
        source = ROOT / "Scripts/native-core-manifests" / f"melonds-{mode}.c"
        self.compile_core(f"melondsds_{mode}", provider=f'#include "{source}"\n', exports=exports,
                          reexport=reexport, definitions=LEGACY_MELONDS_DEFINITIONS[mode])

    def test_azahar_capabilities_require_own_compatible_exports(self):
        core = "azahar_states"
        contract = {"state_format": '"azahar-2127.1.1/v1"', "capabilities": AZAHAR_CAPS}
        source = self.directory / "azahar-contract.c"
        source.write_text(r"""
#include "RetroBridge.h"
#include <assert.h>
#include <dlfcn.h>
#include <stdio.h>

int main(int argc, char **argv) {
    assert(argc == 4 || argc == 5);
    if (argc == 5) {
        void *core = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL | RTLD_FIRST);
        assert(core && dlsym(core, argv[4]));
        dlclose(core);
    }
    char error[512];
    RBSession *session = rb_create(argv[1], argv[2], argv[3], argv[3], error, sizeof(error));
    if (!session) {
        fprintf(stderr, "%s\n", error);
        return 1;
    }
    printf("%d %d %d %d\n", rb_snapshots_supported(session), rb_3ds_stereo_supported(session),
           rb_3ds_camera_supported(session), rb_cheats_supported(session));
    rb_destroy(session);
    return 0;
}
""")
        probe = self.directory / "azahar-contract"
        subprocess.run([ROOT / "Scripts/clang-retro-bridge.sh", "-std=gnu11", source, "-o", probe], check=True)
        rom = self.directory / "fixture.3dsx"
        rom.write_bytes(b"3DSX")
        run_arguments = [probe, self.core_path(core), rom, self.directory]
        exports = AZAHAR_EXPORTS.replace(
            "void retro_get_system_info(struct retro_system_info *info) { (void)info; }",
            'void retro_get_system_info(struct retro_system_info *info) {'
            ' info->library_name = "Azahar"; info->library_version = "unmarked"; }',
        ).replace("bool retro_load_game(const struct retro_game_info *game) { (void)game; return false; }",
                  "bool retro_load_game(const struct retro_game_info *game) { return game != NULL; }")
        legacy_version = "2127.1.1+state-workers1+cheats1"
        cases = (
            ("declared", "unmarked", {}, "1 1 1 1"),
            ("legacy", legacy_version, {"provider": ""}, "1 1 1 1"),
            ("legacy marker prefixes", "2127.1.1+state-workers10+cheats10", {"provider": ""}, "0 1 1 0"),
            ("disabled capabilities", legacy_version, {"capabilities": "0"}, "0 0 0 0"),
            ("invalid manifest", legacy_version, {"schema": "STUDIO_CORE_MANIFEST_SCHEMA_VERSION + 1"}, "0 0 0 0"),
        )
        for mode, version, settings, expected in cases:
            with self.subTest(mode=mode):
                self.compile_core(core, **(contract | settings), exports=exports.replace("unmarked", version))
                reported = subprocess.check_output(run_arguments, text=True, timeout=15)
                self.assertEqual(reported.strip(), expected)

        unsupported_stereo = exports.replace("retro_studio_3ds_stereo_version(void) { return 1; }",
                                             "retro_studio_3ds_stereo_version(void) { return 2; }")
        self.compile_core(core, **contract, exports=unsupported_stereo)
        self.assertEqual(subprocess.check_output(run_arguments, text=True, timeout=15).strip(), "1 0 1 1")
        rejected = self.provisioner("verify-native-manifests", "--core", core)
        self.expect_rejected(rejected, core)
        self.assertIn("unsupported 3DS stereo API version", rejected.stderr)

        callbacks = {
            "retro_serialize_size": "0 1 1 1",
            "retro_serialize": "0 1 1 1",
            "retro_unserialize": "0 1 1 1",
            "retro_studio_3ds_stereo_version": "1 0 1 1",
            "retro_studio_set_3ds_camera_frame": "1 1 0 1",
            "retro_cheat_reset": "1 1 1 0",
            "retro_cheat_set": "1 1 1 0",
            "handheld_azahar_valid_cheat": "1 1 1 0",
        }
        for symbol, expected in callbacks.items():
            with self.subTest(reexport=symbol):
                definition = exports.index(f" {symbol}(")
                start = exports.rindex("\n", 0, definition) + 1
                end = exports.index("}", definition) + 1
                dependency = self.directory / f"{symbol}.dylib"
                self.compile_core(provider="", exports=exports[start:end], destination=dependency)
                self.compile_core(core, **contract, exports=exports[:start] + exports[end:], reexport=dependency)
                rejected = self.provisioner("verify-native-manifests", "--core", core)
                self.expect_rejected(rejected, core)
                self.assertIn(f"{symbol} export", rejected.stderr)
                reported = subprocess.check_output([*run_arguments, symbol], text=True, timeout=15)
                self.assertEqual(reported.strip(), expected)

    def test_azahar_texture_requests_check_manifest_before_driver(self):
        core = "azahar_vulkan"
        source = self.directory / "azahar-texture-contract.c"
        source.write_text(r"""
#include "RetroBridge.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

int main(int argc, char **argv) {
    assert(argc == 6);
    char error[512];
    RBSession *session = rb_create_3ds_with_presentation(argv[1], argv[2], argv[3], argv[3], argv[4], 1,
        strcmp(argv[5], "replace") == 0, strcmp(argv[5], "dump") == 0, false, error, sizeof(error));
    assert(!session);
    puts(error);
    return 0;
}
""")
        probe = self.directory / "azahar-texture-contract"
        subprocess.run([ROOT / "Scripts/clang-retro-bridge.sh", "-std=gnu11", "-DHANDHELD_NATIVE_VULKAN",
                        BRIDGE / "RetroVK.c", source, "-framework", "IOSurface", "-framework", "CoreFoundation",
                        "-o", probe], check=True)
        rom = self.directory / "fixture.3dsx"
        rom.write_bytes(b"3DSX")
        arguments = [probe, self.core_path(core), rom, self.directory, self.directory / "missing-MoltenVK.dylib"]
        exports = AZAHAR_EXPORTS.replace(
            "void retro_get_system_info(struct retro_system_info *info) { (void)info; }",
            'void retro_get_system_info(struct retro_system_info *info) {'
            ' info->library_name = "Azahar"; info->library_version = "2127.1.1+vk1"; }',
        )
        modes = ("replace", "dump", "off")
        cases = (
            ("texture capability omitted", "STUDIO_CORE_CAP_VULKAN", {},
             ("贴图替换或导出", "贴图替换或导出", "Could not load MoltenVK")),
            ("texture capability declared", "STUDIO_CORE_CAP_VULKAN | STUDIO_CORE_CAP_3DS_TEXTURES", {},
             ("Could not load MoltenVK",) * 3),
            ("legacy Vulkan core", "0", {"provider": ""}, ("Could not load MoltenVK",) * 3),
        )
        for case, caps, settings, expected in cases:
            with self.subTest(case=case):
                self.compile_core(core, state_format='"azahar-2127.1.1/v1"', capabilities=caps, exports=exports, **settings)
                for mode, diagnostic in zip(modes, expected):
                    failure = subprocess.check_output([*arguments, mode], text=True, timeout=15)
                    self.assertIn(diagnostic, failure)

    def test_accepted_subset_and_default_contracts(self):
        fields = f"""
struct ExtendedManifest {{ StudioCoreManifest manifest; uint64_t extension; }};
const StudioCoreManifest *studio_core_manifest(void) {{
    static const struct ExtendedManifest extended = {{
        .manifest = {{ STUDIO_CORE_MANIFEST_SCHEMA_VERSION, sizeof(struct ExtendedManifest),
                      {MGBA_CAPS}, {MGBA_FORMAT} }},
    }};
    return &extended.manifest;
}}
"""
        self.compile_core(provider=fields)
        self.expect_accepted(self.provisioner("verify-native-manifests", "--core", MGBA))

        self.compile_other_release_cores()
        self.compile_legacy_azahar()
        sameboy_provider = (ROOT / "Scripts/native-core-manifests/sameboy.c").read_text()
        self.compile_core(SAMEBOY, provider=sameboy_provider, exports=PRINTER_EXPORT)
        splitscreen_provider = (ROOT / "Scripts/native-core-manifests/mgba-splitscreen.c").read_text()
        self.compile_core(SPLITSCREEN, provider=splitscreen_provider, exports="".join(SPLITSCREEN_EXPORTS.values()))
        infrared_provider = (ROOT / "Scripts/native-core-manifests/melonds-infrared.c").read_text()
        self.compile_core(INFRARED_DS, provider=infrared_provider, exports=LIBRETRO_EXPORTS + DS_CLOCK_EXPORT)
        ereader_provider = (ROOT / "Scripts/native-core-manifests/mgba-ereader.c").read_text()
        self.compile_core(EREADER, provider=ereader_provider, exports=EREADER_EXPORTS + CHEAT_EXPORTS)
        for mode in LEGACY_MELONDS_DEFINITIONS:
            self.compile_legacy_melonds(mode)
        self.expect_accepted(self.provisioner("verify-native-manifests"))
        self.expect_accepted(self.provisioner("verify-native-manifests", "--core", SAMEBOY,
                                              library=self.core_path(SAMEBOY)))

    def test_legacy_melonds_manifests_require_owned_clock_and_restore_exports(self):
        foreign_clock = self.directory / "foreign-ds-clock.dylib"
        self.compile_core(provider="", exports=DS_CLOCK_EXPORT, destination=foreign_clock)
        for mode in LEGACY_MELONDS_DEFINITIONS:
            with self.subTest(mode=mode):
                core = f"melondsds_{mode}"
                self.compile_legacy_melonds(mode, exports=LIBRETRO_EXPORTS, reexport=foreign_clock)
                rejected = self.provisioner("verify-native-manifests", "--core", core)
                self.expect_rejected(rejected, core)
                self.assertIn("retro_melonds_set_host_clock export", rejected.stderr)

        for symbol in ("retro_serialize_size", "retro_serialize", "retro_unserialize"):
            with self.subTest(opengl_restore=symbol):
                definition = next(line for line in LIBRETRO_EXPORTS.splitlines() if f" {symbol}(" in line)
                dependency = self.directory / f"foreign-{symbol}.dylib"
                self.compile_core(provider="", exports=definition, destination=dependency)
                self.compile_legacy_melonds("opengl", exports=LIBRETRO_EXPORTS.replace(definition, "") + DS_CLOCK_EXPORT,
                                            reexport=dependency)
                rejected = self.provisioner("verify-native-manifests", "--core", "melondsds_opengl")
                self.expect_rejected(rejected, "melondsds_opengl")
                self.assertIn(f"{symbol} export", rejected.stderr)

    def test_sameboy_requires_a_capability_only_manifest_and_own_printer_export(self):
        arguments = ("verify-native-manifests", "--core", SAMEBOY)
        dependency = self.directory / "printer_dependency.dylib"
        self.compile_core(provider="", exports=PRINTER_EXPORT, destination=dependency)
        cases = (
            ("absent manifest", {"provider": ""}, "studio_core_manifest export"),
            ("null provider result", {"provider": "const StudioCoreManifest *studio_core_manifest(void) { return NULL; }"},
             "returned a null native manifest"),
            ("malformed schema", {"schema": "STUDIO_CORE_MANIFEST_SCHEMA_VERSION + 1"}, "manifest schema"),
            ("short manifest", {"size": "offsetof(StudioCoreManifest, state_format)"}, "manifest schema"),
            ("claimed portable state", {"state_format": MGBA_FORMAT}, "null state format"),
            ("empty state format", {"state_format": '""'}, "null state format"),
            ("missing bit", {"capabilities": "STUDIO_CORE_CAP_GB_LINK | STUDIO_CORE_CAP_GB_PRINTER"}, "capability mask"),
            ("extra bit", {"capabilities": SAMEBOY_CAPS + " | STUDIO_CORE_CAP_GB_RTC"}, "capability mask"),
            ("missing printer export", {"exports": ""}, "retro_studio_set_gb_printer export"),
            ("reexported printer", {"exports": "", "reexport": dependency}, "retro_studio_set_gb_printer export"),
        )
        defaults = {"state_format": "NULL", "capabilities": SAMEBOY_CAPS, "exports": PRINTER_EXPORT}
        for name, parameters, diagnostic in cases:
            with self.subTest(name=name):
                self.compile_core(SAMEBOY, **(defaults | parameters))
                result = self.provisioner(*arguments)
                self.expect_rejected(result, SAMEBOY)
                self.assertIn(diagnostic, result.stderr)

    def test_runtime_printer_checks_manifest_and_printer_ownership(self):
        source = self.directory / "printer-contract.c"
        source.write_text(r"""
#include "RetroCore.h"
#include <assert.h>
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>

int main(int argc, char **argv) {
    assert(argc == 4 || argc == 5);
    struct RBCore core = {0};
    char error[512] = {0};
    if (!rb_core_open(&core, argv[1], error, sizeof(error))) {
        fprintf(stderr, "%s\n", error);
        return 1;
    }
    // Confirm a reexported symbol is discoverable, so the case exercises ownership.
    if (argc == 5) assert(dlsym(core.library, argv[4]) != NULL);
    assert(core.hasManifest == (strcmp(argv[2], "absent") != 0));
    assert((core.manifest != NULL) == (strcmp(argv[2], "valid") == 0));
    assert(rb_core_supports_game_boy_printer(&core) == (strcmp(argv[3], "supported") == 0));
    rb_core_close(&core);
    return 0;
}
""")
        probe = self.directory / "printer-contract"
        subprocess.run(["xcrun", "--sdk", "macosx", "clang", "-std=gnu11", "-Wall", "-Wextra", "-Werror",
                        "-I", BRIDGE, "-I", HEADERS, source, BRIDGE / "RetroCore.c", "-o", probe], check=True)
        dependency = self.directory / "foreign-printer.dylib"
        defaults = {"state_format": "NULL", "capabilities": SAMEBOY_CAPS}
        self.compile_core(SAMEBOY, **defaults, exports=PRINTER_EXPORT, destination=dependency)
        cases = (
            ("legacy local printer", {"provider": ""}, PRINTER_EXPORT, "absent", "supported", ()),
            ("legacy without printer", {"provider": ""}, "", "absent", "unsupported", ()),
            ("local printer", {}, PRINTER_EXPORT, "valid", "supported", ()),
            ("omitted printer", {}, "", "valid", "unsupported", ()),
            ("omitted printer bit", {"capabilities": "STUDIO_CORE_CAP_GB_LINK"},
             PRINTER_EXPORT, "valid", "unsupported", ()),
            ("invalid manifest", {"schema": "STUDIO_CORE_MANIFEST_SCHEMA_VERSION + 1"},
             PRINTER_EXPORT, "invalid", "unsupported", ()),
            ("reexported printer", {"reexport": dependency}, "", "valid", "unsupported",
             ("retro_studio_set_gb_printer",)),
            ("reexported manifest", {"provider": "", "reexport": dependency}, PRINTER_EXPORT,
             "invalid", "unsupported", ("studio_core_manifest",)),
        )
        for name, parameters, exports, state, support, forwarded_symbols in cases:
            with self.subTest(name=name):
                self.compile_core(SAMEBOY, **(defaults | parameters), exports=LIBRETRO_EXPORTS + exports)
                subprocess.run([probe, self.core_path(SAMEBOY), state, support, *forwarded_symbols],
                               check=True, timeout=15)

    def test_splitscreen_requires_own_content_rtc_and_reader_exports(self):
        contract = {"state_format": "NULL", "capabilities": SPLITSCREEN_CAPS}
        for missing in SPLITSCREEN_EXPORTS:
            with self.subTest(missing=missing):
                own = "".join(code for symbol, code in SPLITSCREEN_EXPORTS.items() if symbol != missing)
                dependency = self.directory / "foreign-gba-export.dylib"
                self.compile_core(provider="", exports=SPLITSCREEN_EXPORTS[missing], destination=dependency)
                self.compile_core(SPLITSCREEN, **contract, exports=own, reexport=dependency)
                rejected = self.provisioner("verify-native-manifests", "--core", SPLITSCREEN)
                self.expect_rejected(rejected, SPLITSCREEN)
                self.assertIn(f"{missing} export", rejected.stderr)

    def test_runtime_splitscreen_capabilities_override_legacy_markers(self):
        source = self.directory / "gba-contract.c"
        source.write_text(r"""
#include "RetroCore.h"
#include <assert.h>
#include <dlfcn.h>
#include <stdio.h>

int main(int argc, char **argv) {
    assert(argc == 3 || argc == 4);
    struct RBCore core = {0};
    char error[512] = {0};
    if (!rb_core_open(&core, argv[1], error, sizeof(error))) {
        fprintf(stderr, "%s\n", error);
        return 1;
    }
    if (argc == 4) assert(dlsym(core.library, argv[3]) != NULL);
    printf("%d %d %d %d\n", rb_core_supports_gba_link(&core, argv[2]),
           rb_core_supports_gba_wireless(&core, argv[2]), rb_core_allows_gba_link_rtc(&core),
           rb_core_allows_gba_ereader(&core));
    rb_core_close(&core);
    return 0;
}
""")
        probe = self.directory / "gba-contract"
        subprocess.run(["xcrun", "--sdk", "macosx", "clang", "-std=gnu11", "-Wall", "-Wextra", "-Werror",
                        "-I", BRIDGE, "-I", HEADERS, source, BRIDGE / "RetroCore.c", "-o", probe], check=True)
        defaults = {"state_format": "NULL", "capabilities": SPLITSCREEN_CAPS}
        version = "0.1.0"
        legacy_version = "0.1.0+per-game1+rfu1+ereader1+gba-rtc-link1"
        all_exports = LIBRETRO_EXPORTS + "".join(SPLITSCREEN_EXPORTS.values())
        cases = (
            (version, {}, (True, True, True, True)),
            (legacy_version, {"provider": ""}, (True, True, True, True)),
            ("0.1.0+per-game10+rfu1", {"provider": ""}, (False, False, True, True)),
            ("0.1.0+per-game1+rfu10", {"provider": ""}, (True, False, True, True)),
            (legacy_version, {"capabilities": "STUDIO_CORE_CAP_GBA_LINK"}, (True, False, False, False)),
            (legacy_version, {"schema": "STUDIO_CORE_MANIFEST_SCHEMA_VERSION + 1"}, (False, False, False, False)),
        )
        for reported_version, parameters, expected in cases:
            with self.subTest(version=reported_version, manifest=parameters):
                self.compile_core(SPLITSCREEN, **(defaults | parameters), exports=all_exports)
                reported = subprocess.check_output([probe, self.core_path(SPLITSCREEN), reported_version], text=True,
                                                   timeout=15)
                self.assertEqual(tuple(value == "1" for value in reported.split()), expected)

        borrowed_rtc = "retro_mgba_save_gba_link_rtc"
        dependency = self.directory / "foreign-gba-rtc.dylib"
        own = "".join(code for symbol, code in SPLITSCREEN_EXPORTS.items() if symbol != borrowed_rtc)
        self.compile_core(provider="", exports=SPLITSCREEN_EXPORTS[borrowed_rtc], destination=dependency)
        self.compile_core(SPLITSCREEN, **defaults, exports=LIBRETRO_EXPORTS + own, reexport=dependency)
        result = subprocess.check_output([probe, self.core_path(SPLITSCREEN), version, borrowed_rtc], text=True,
                                         timeout=15)
        self.assertEqual(result.split(), ["1", "1", "0", "1"])

    def test_specialized_cores_require_own_capabilities_and_preserve_absent_manifest_fallback(self):
        source = self.directory / "specialized-contract.c"
        source.write_text(r"""
#include "RetroCore.h"
#include <assert.h>
#include <dlfcn.h>
#include <stdio.h>

int main(int argc, char **argv) {
    assert(argc == 3 || argc == 4);
    struct RBCore core = {0};
    char error[512] = {0};
    if (!rb_core_open(&core, argv[1], error, sizeof(error))) {
        fprintf(stderr, "%s\n", error);
        return 1;
    }
    if (argc == 4) assert(dlsym(core.library, argv[3]) != NULL);
    const bool cheats = core.cheat_reset && core.cheat_set &&
        rb_core_supports_capability(&core, STUDIO_CORE_CAP_CHEAT_RESET, rb_core_version_has_feature(argv[2], "+cheat-reset1"));
    printf("%d %d %d %d %d %d\n", rb_core_supports_ds_local_link(&core, argv[2]),
           rb_core_supports_ds_native_menu(&core, argv[2]), rb_core_supports_ds_infrared(&core, argv[2]),
           rb_core_supports_ds_host_clock(&core), core.studio_ereader_pending && rb_core_allows_gba_ereader(&core), cheats);
    rb_core_close(&core);
    return 0;
}
""")
        probe = self.directory / "specialized-contract"
        subprocess.run(["xcrun", "--sdk", "macosx", "clang", "-std=gnu11", "-Wall", "-Wextra", "-Werror",
                        "-I", BRIDGE, "-I", HEADERS, source, BRIDGE / "RetroCore.c", "-o", probe], check=True)
        legacy_ds = "1.4.0 +ds-link1+ds-menu1"
        legacy_reader = "0.10.5+ereader1+cheat-reset1"
        unsupported = ["0"] * 6
        for core, caps, version, exports, prefix_version, supported, prefix_supported in (
            (INFRARED_DS, INFRARED_DS_CAPS, legacy_ds, DS_CLOCK_EXPORT, "1.4.0 +ds-link10+ds-menu1", "1 1 1 1 0 0", "0 0 0 1 0 0"),
            (EREADER, EREADER_CAPS, legacy_reader, EREADER_EXPORTS + CHEAT_EXPORTS,
             "0.10.5+ereader1+cheat-reset10", "0 0 0 0 1 1", "0 0 0 0 1 0"),
        ):
            contract = {"state_format": "NULL", "capabilities": caps, "exports": LIBRETRO_EXPORTS + exports}
            cases = (
                ("declared", "unmarked", {}, supported.split()),
                ("legacy", version, {"provider": ""}, supported.split()),
                ("legacy prefix collision", prefix_version, {"provider": ""}, prefix_supported.split()),
                ("declared malformed", version, {"schema": "STUDIO_CORE_MANIFEST_SCHEMA_VERSION + 1"}, unsupported),
            )
            for name, reported_version, settings, expected in cases:
                with self.subTest(core=core, mode=name):
                    self.compile_core(core, **(contract | settings))
                    result = subprocess.check_output([probe, self.core_path(core), reported_version], text=True, timeout=15)
                    self.assertEqual(result.split(), expected)

        config = next(line for line in LIBRETRO_EXPORTS.splitlines() if line.startswith("void retro_set_environment("))
        system_info = next(line for line in LIBRETRO_EXPORTS.splitlines() if line.startswith("void retro_get_system_info("))
        tests = (
            (INFRARED_DS, INFRARED_DS_CAPS, "retro_set_environment", config,
             LIBRETRO_EXPORTS.replace(config, "") + DS_CLOCK_EXPORT, "0 0 0 1 0 0"),
            (INFRARED_DS, INFRARED_DS_CAPS, "retro_get_system_info", system_info,
             LIBRETRO_EXPORTS.replace(system_info, "") + DS_CLOCK_EXPORT, "0 0 0 1 0 0"),
            (INFRARED_DS, INFRARED_DS_CAPS, "retro_melonds_set_host_clock", DS_CLOCK_EXPORT,
             LIBRETRO_EXPORTS, "1 1 1 0 0 0"),
            (EREADER, EREADER_CAPS, "retro_studio_ereader_queue", SPLITSCREEN_EXPORTS["retro_studio_ereader_queue"],
             LIBRETRO_EXPORTS + SPLITSCREEN_EXPORTS["retro_studio_ereader_pending"] + CHEAT_EXPORTS, "0 0 0 0 0 1"),
        )
        for core, caps, symbol, borrowed_export, own_exports, expected in tests:
            with self.subTest(core=core, reexport=symbol):
                dependency = self.directory / f"{symbol}.dylib"
                self.compile_core(provider="", exports=borrowed_export, destination=dependency)
                self.compile_core(core, state_format="NULL", capabilities=caps, exports=own_exports, reexport=dependency)
                rejected = self.provisioner("verify-native-manifests", "--core", core)
                self.expect_rejected(rejected, core)
                self.assertIn(f"{symbol} export", rejected.stderr)
                result = subprocess.check_output([probe, self.core_path(core), "unmarked", symbol], text=True, timeout=15)
                self.assertEqual(result.split(), expected.split())

    @unittest.skipUnless(platform.machine() == "arm64", "Only Apple Silicon receives this bundle.")
    def test_extracted_bundle_requires_reviewed_state_contract(self):
        self.compile_core()
        self.compile_other_release_cores()
        compiler_input = self.directory / "fixture.c"
        compiler_input.unlink()

        recipes = runpy.run_path(str(PROVISIONER))
        inventory = recipes["patch_inventory"]()
        entries = []
        for core in (MGBA, "melondsds_unified", "azahar_vulkan"):
            inputs = recipes["variant_inputs"](core, {}, inventory)
            contract = recipes["runtime_contract"](core, "arm64", inputs)
            self.assertIsNotNone(contract, core)
            entries.append({"core": core, "inputs": inputs, "buildKey": recipes["json_digest"](inputs),
                            "bundledSHA256": recipes["sha256"](self.core_path(core)), "runtimeContract": contract})
        manifest = self.directory.parent / f"{self.directory.name}.json"
        self.addCleanup(manifest.unlink, missing_ok=True)
        receipt = {"schemaVersion": 1, "platform": "macOS", "architecture": "arm64", "cores": entries}
        manifest.write_text(json.dumps(receipt))
        arguments = ("--release-manifest", manifest)
        self.expect_accepted(self.provisioner("verify-native-manifests", *arguments))

        self.compile_legacy_azahar()
        compiler_input.unlink()
        extra_core = self.provisioner("verify-native-manifests", *arguments)
        self.assertGreater(extra_core.returncode, 0, extra_core.stdout + extra_core.stderr)
        self.assertIn("Unexpected cores in the release bundle", extra_core.stderr)
        self.core_path("azahar_states").unlink()

        mgba = next(entry for entry in entries if entry["core"] == MGBA)
        mgba["runtimeContract"]["stateFormat"] = "unchecked-state-format"
        manifest.write_text(json.dumps(receipt))
        rejected = self.provisioner("verify-native-manifests", *arguments)
        self.expect_rejected(rejected)
        self.assertIn("Invalid release state contract", rejected.stderr)

    def test_staged_library_must_own_its_manifest(self):
        self.compile_core()
        staged = self.directory / "staged core.dylib"
        shutil.copyfile(self.core_path(), staged)
        self.expect_accepted(self.provisioner("verify-native-manifests", "--core", MGBA, library=staged))

        self.compile_core(provider="int unrelated_export(void) { return 1; }",
                          destination=staged, reexport=self.core_path())
        rejected = self.provisioner("verify-native-manifests", "--core", MGBA, library=staged)
        self.expect_rejected(rejected, staged.name)
        self.assertIn("studio_core_manifest export", rejected.stderr)

    def test_enhanced_mgba_requires_own_early_reader_classifier(self):
        dependency = self.directory / "foreign-reader-classifier.dylib"
        self.compile_core(provider="", exports=EREADER_CARTRIDGE_EXPORT, destination=dependency)
        self.compile_core(exports=EREADER_EXPORTS + CHEAT_EXPORTS, reexport=dependency)
        rejected = self.provisioner("verify-native-manifests", "--core", MGBA)
        self.expect_rejected(rejected)
        self.assertIn("retro_studio_ereader_cartridge export", rejected.stderr)

    def test_rejects_missing_or_incorrect_native_contracts(self):
        cases = {
            "missing library": None,
            "missing export": {"provider": "int unrelated_export(void) { return 1; }"},
            "null manifest": {"provider": "const StudioCoreManifest *studio_core_manifest(void) { return NULL; }"},
            "unknown schema": {"schema": "STUDIO_CORE_MANIFEST_SCHEMA_VERSION + 1"},
            "undersize": {"size": "offsetof(StudioCoreManifest, state_format)"},
            "missing state format": {"state_format": "NULL"},
            "incorrect state format": {"state_format": '"mgba-different-format/v1"'},
            "missing capability": {"capabilities": "STUDIO_CORE_CAP_CHEAT_RESET | STUDIO_CORE_CAP_GB_RTC"},
            "unexpected known capability": {"capabilities": MGBA_CAPS + " | STUDIO_CORE_CAP_DS_HOST_CLOCK"},
            "unknown capability bit": {"capabilities": MGBA_CAPS + " | (UINT64_C(1) << 63)"},
        }
        for name, parameters in cases.items():
            with self.subTest(name=name):
                if parameters is not None:
                    self.compile_core(**parameters)
                self.expect_rejected(self.provisioner("verify-native-manifests", "--core", MGBA))

    def test_packaging_checks_native_contract_despite_matched_provenance(self):
        receipt = self.directory / ".provenance" / f"{MGBA}.json"
        receipt.parent.mkdir()
        source = self.directory / "origin.json"
        destination = self.directory / "bundle.json"
        inputs = {"fixture": True}
        build_key = hashlib.sha256(json.dumps(inputs, sort_keys=True).encode()).hexdigest()
        library = self.core_path()
        bundle = self.directory / "bundle"
        bundle.mkdir()
        packaged = bundle / library.name
        architecture = platform.machine()

        def write_matching_provenance():
            source_sha = hashlib.sha256(library.read_bytes()).hexdigest()
            bundled_sha = hashlib.sha256(packaged.read_bytes()).hexdigest()
            entry = {"core": MGBA, "inputs": inputs, "buildKey": build_key, "bundledSHA256": bundled_sha}
            metadata = {"schemaVersion": 1, "platform": "macOS", "architecture": architecture}
            source.write_text(json.dumps({**metadata, "cores": [entry]}))
            receipt.write_text(json.dumps({**metadata, **entry, "sha256": {library.name: source_sha}}))

        self.compile_core()
        for origin in ((), ("--from-manifest", source)):
            with self.subTest(source=origin):
                arguments = ("--bundle-dir", bundle, "--manifest", destination, *origin)
                shutil.copyfile(library, packaged)
                write_matching_provenance()
                self.expect_accepted(self.provisioner("bundle-manifest", *arguments))
                previous_bundle = destination.read_bytes()

                self.compile_core(capabilities="STUDIO_CORE_CAP_CHEAT_RESET", destination=packaged)
                write_matching_provenance()
                self.expect_rejected(self.provisioner("bundle-manifest", *arguments))
                self.assertEqual(destination.read_bytes(), previous_bundle)


if __name__ == "__main__":
    unittest.main()
