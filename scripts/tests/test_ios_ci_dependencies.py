"""Offline checks for Xcode Cloud and GitHub Actions package selection."""

import contextlib
import hashlib
import os
import subprocess
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify_ios_ci_dependencies as verifier


class SiblingPinsTests(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory()
        self.addCleanup(workspace.cleanup)
        self.root = Path(workspace.name).resolve()
        self.expected = json.loads(verifier.MANIFEST.read_text())
        self.petrel = self.expected["packages"]["Petrel"]
        self.petrel.update(revision="a" * 40, publishedRevision="a" * 40)
        self.overlay = self.root / "PetrelCatbird"
        self.core = self.root / "CatbirdMLSCore"
        self.overlay.mkdir()
        self.core.mkdir()
        (self.overlay / "Package.swift").write_text(
            '.package(url: "https://github.com/joshlacal/Petrel.git", .upToNextMinor(from: "3.3.0"))'
        )
        (self.overlay / "Package.resolved").write_text(json.dumps({"pins": [{
            "identity": "petrel", "location": "https://github.com/joshlacal/Petrel.git",
            "state": {"revision": self.petrel["publishedRevision"], "version": "3.3.0"},
        }]}))
        (self.core / "Package.swift").write_text("\n".join(
            f'.package(url: "https://github.com/joshlacal/{name}.git", revision: "{revision}")'
            for name, revision in (
                ("Petrel", self.petrel["publishedRevision"]),
                ("PetrelCatbird", self.expected["packages"]["PetrelCatbird"]["revision"]),
            )
        ))
        self.dumps = {
            owner: {"dependencies": [
                {"fileSystem": [{"identity": name.lower(), "path": str(self.root / name)}]}
                for name in dependencies
            ]}
            for owner, dependencies in (
                ("PetrelCatbird", ["Petrel"]), ("CatbirdMLSCore", ["Petrel", "PetrelCatbird"]),
            )
        }
        self.manifest_path = self.root / "pins.json"
        self.manifest_path.write_text(json.dumps(self.expected))

    def verify(self):
        def swift(*args):
            return json.dumps(self.dumps[Path(args[-2]).name])

        with mock.patch.object(verifier, "ROOT", self.root / "Catbird"), \
             mock.patch.object(verifier, "command", side_effect=swift):
            return verifier.wrapper_manifests(self.expected)

    def test_xcode_cloud_and_actions_receive_app_revision(self):
        output = io.StringIO()
        with mock.patch.object(verifier, "MANIFEST", self.manifest_path), \
             mock.patch.object(sys, "argv", ["verifier", "manifest"]), contextlib.redirect_stdout(output):
            verifier.main()
        self.assertIn("petrel_revision=" + self.petrel["revision"], output.getvalue().splitlines())
        self.assertEqual(len(output.getvalue().splitlines()), 3)
        self.assertEqual(self.verify(), self.dumps)

    def test_published_pin_must_match_the_checkout(self):
        for revision in ("main", "b" * 40, None):
            self.petrel["publishedRevision"] = revision
            self.manifest_path.write_text(json.dumps(self.expected))
            with mock.patch.object(verifier, "MANIFEST", self.manifest_path), \
                 self.assertRaisesRegex(ValueError, "published revision"):
                verifier.manifest()

    def test_release_url_must_be_versioned_and_identify_the_binary(self):
        prefix = "https://github.com/joshlacal/CatbirdMLSCore/releases/download/"
        for path in ("latest/CatbirdMLSFFI.xcframework.zip", "v1.5.49/other.zip"):
            self.expected["nativeArtifact"]["url"] = prefix + path
            self.manifest_path.write_text(json.dumps(self.expected))
            with mock.patch.object(verifier, "MANIFEST", self.manifest_path), \
                 self.assertRaisesRegex(ValueError, "versioned"):
                verifier.manifest()

    def test_each_wrapper_must_resolve_its_siblings_once_by_exact_local_path(self):
        for owner, dump in self.dumps.items():
            for declaration in dump["dependencies"]:
                entry = declaration["fileSystem"][0]
                for invalid in (
                    {"sourceControl": [entry]},
                    {"fileSystem": [{**entry, "path": "/other/Petrel"}]},
                    {"fileSystem": [entry, entry]},
                ):
                    with self.subTest(owner=owner, declaration=invalid), \
                         mock.patch.dict(declaration, invalid, clear=True), \
                         self.assertRaisesRegex(ValueError, "exact sibling checkout"):
                        self.verify()

    def test_stale_pin_in_either_wrapper_blocks_selection(self):
        for path in (self.overlay / "Package.resolved", self.core / "Package.swift"):
            with self.subTest(wrapper=path.parent.name):
                source = path.read_text()
                path.write_text(source.replace(self.petrel["publishedRevision"], "b" * 40))
                try:
                    with self.assertRaisesRegex(ValueError, "pin disagrees"):
                        self.verify()
                finally:
                    path.write_text(source)


class PublishedArtifactTests(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory()
        self.addCleanup(workspace.cleanup)
        root = Path(workspace.name)
        self.core = root / "CatbirdMLSCore"
        self.integration = self.core / "DevelopmentIntegration"
        self.integration.mkdir(parents=True)
        (self.core / "Scripts").mkdir()
        self.expected = json.loads(verifier.MANIFEST.read_text())
        self.artifact = self.expected["nativeArtifact"]
        self.artifact.update(
            url="https://github.com/joshlacal/CatbirdMLSCore/releases/download/v1.5.53/CatbirdMLSFFI.xcframework.zip",
            checksum="a" * 64,
        )
        self.binary = {"name": "CatbirdMLSFFI", "type": "binary", **self.artifact}
        self.dump = {"targets": [self.binary, {"name": "CatbirdMLS", "path": "Sources/CatbirdMLS"}]}
        self.binding = self.core / "Sources/CatbirdMLS/CatbirdMLS.swift"
        self.binding.parent.mkdir(parents=True)
        self.binding.write_text("fixture")
        digest = verifier.sha256(self.binding)
        self.release = {
            "release_tag": "v1.5.53", "archive_sha256": self.artifact["checksum"],
            "generated_swift_sha256": digest,
            "sources": {name: package["revision"] for name, package in self.expected["packages"].items()},
        }
        # The wrapper itself was built before the final pinned release commit was created.
        self.release["sources"]["CatbirdMLSCore"] = "d" * 40
        native = {"catbird-mls": "e" * 40, "catbird-atproto": "f" * 40, "labyrinth": "1" * 40}
        for sdk in ("Petrel", "PetrelCatbird"):
            native[sdk] = native[sdk + "-rust"] = self.release["sources"][sdk]
        self.release["sources"].update(native)
        self.selection = self.integration / "spaces-selected-inputs.json"
        self.selection.write_text("{}")
        self.receipt = {
            "scope": "apple-native-uniffi", "qualification": "reviewed-source",
            "build": {"apple_artifact_scope": "apple-all-targets", "cargo_profile": "release",
                      "explicit_features": ["labyrinth"]},
            "source": {"repositories": {name: {"commit": sha} for name, sha in native.items()}},
            "selected_inputs": {"sha256": verifier.sha256(self.selection)},
            "interface": {"generated_swift": {"sha256": digest}},
        }

        self.ref = "refs/tags/v1.5.53"
        self.revision = self.expected["packages"]["CatbirdMLSCore"]["revision"]
        self.advertised = f"{self.revision}\t{self.ref}"
        self.manifest_path = root / "ios-dependencies.json"

    def write_records(self):
        (self.core / "Scripts/ffi-release-inputs.json").write_text(json.dumps(self.release))
        payload = json.dumps(self.receipt, sort_keys=True, separators=(",", ":")).encode()
        identity = {"algorithm": "sha256", "canonical_sha256": hashlib.sha256(payload).hexdigest()}
        (self.integration / "spaces-apple-artifact-manifest.json").write_text(
            json.dumps({**self.receipt, "identity": identity})
        )
        self.manifest_path.write_text(json.dumps(self.expected))

    def verify(self):
        self.write_records()
        # No live GitHub requests in unit tests. The verifier itself has no bypass.
        with mock.patch.object(verifier, "ROOT", self.core.parent / "Catbird"), \
             mock.patch.object(verifier, "command", return_value=self.advertised) as remote, \
             contextlib.redirect_stdout(io.StringIO()):
            verifier.public_native_artifact(self.expected, self.dump)
            remote.assert_called_once_with("git", "ls-remote", "--refs",
                                           "https://github.com/joshlacal/CatbirdMLSCore.git", self.ref)

    def run_provenance_cli(self):
        self.write_records()
        output = io.StringIO()
        with mock.patch.object(verifier, "ROOT", self.core.parent / "Catbird"), \
             mock.patch.object(verifier, "MANIFEST", self.manifest_path), \
             mock.patch.object(verifier, "command", return_value=self.advertised) as remote, \
             mock.patch.object(sys, "argv", ["verifier", "provenance"]), \
             contextlib.redirect_stdout(output):
            verifier.main()
            remote.assert_called_once_with("git", "ls-remote", "--refs",
                                           "https://github.com/joshlacal/CatbirdMLSCore.git", self.ref)
        return output.getvalue()

    def test_qualified_release(self):
        self.verify()

    def test_missing_moved_or_annotated_tag_is_rejected(self):
        for advertised in ("", "b" * 40 + "\t" + self.ref, self.advertised + "^{}"):
            self.advertised = advertised
            with self.subTest(advertised=advertised), self.assertRaisesRegex(ValueError, "Release tag"):
                self.verify()

    def test_local_or_different_swiftpm_target_is_rejected(self):
        for substitute in ({"path": "Sources/CatbirdMLSFFIDevice.xcframework"}, {"checksum": "f" * 64}):
            with mock.patch.dict(self.binary, substitute), self.assertRaisesRegex(ValueError, "public native artifact"):
                self.verify()

    def test_release_inputs_and_wrapper_must_agree(self):
        for name in ("Petrel", "PetrelCatbird"):
            with mock.patch.dict(self.release["sources"], {name: "b" * 40}), self.assertRaisesRegex(ValueError, name):
                self.verify()
        for replacement in ({"release_tag": "v1.5.48"}, {"archive_sha256": "c" * 64}):
            with mock.patch.dict(self.release, replacement), self.assertRaisesRegex(ValueError, "archive checksum"):
                self.verify()

    def test_native_sources_and_features_must_agree_across_receipts(self):
        with mock.patch.dict(self.release["sources"], labyrinth="a" * 40), self.assertRaisesRegex(ValueError, "labyrinth"):
            self.verify()
        with mock.patch.dict(self.release, features=["labyrinth", "extra"]), self.assertRaisesRegex(ValueError, "features"):
            self.verify()

    def test_swift_and_rust_sdk_pins_must_agree(self):
        for sdk in ("Petrel", "PetrelCatbird"):
            rust = sdk + "-rust"
            with self.subTest(sdk=sdk):
                with mock.patch.dict(self.release["sources"], {rust: "9" * 40}), \
                     mock.patch.dict(self.receipt["source"]["repositories"][rust], commit="9" * 40), \
                     self.assertRaisesRegex(ValueError, f"Native and Swift {sdk}"):
                    self.verify()
                with mock.patch.dict(self.receipt["source"]["repositories"][rust], commit="9" * 40), \
                     self.assertRaisesRegex(ValueError, rust):
                    self.verify()

    def test_partial_or_incompatible_native_build_is_rejected(self):
        for replacement in ({"apple_artifact_scope": "ios-arm64-device-only"}, {"explicit_features": []}):
            with mock.patch.dict(self.receipt["build"], replacement), self.assertRaises(ValueError):
                self.verify()

    def test_provenance_cli_stage_runs_without_swift_and_rejects_mutations(self):
        output = self.run_provenance_cli()
        self.assertIn("Verified CatbirdMLSFFI v1.5.53", output)
        with mock.patch.dict(self.release["sources"], {"Petrel-rust": "9" * 40}), \
             mock.patch.dict(self.receipt["source"]["repositories"]["Petrel-rust"], commit="9" * 40), \
             self.assertRaisesRegex(ValueError, "Native and Swift Petrel"):
            self.run_provenance_cli()
        with mock.patch.dict(self.release, archive_sha256="c" * 64), \
             self.assertRaisesRegex(ValueError, "archive checksum"):
            self.run_provenance_cli()

    def test_dependency_guardrails_workflow_verifies_provenance_on_linux(self):
        workflow = (verifier.ROOT / ".github/workflows/dependency-guardrails.yml").read_text()
        self.assertIn("runs-on: ubuntu-24.04", workflow)
        self.assertIn("repository: joshlacal/CatbirdMLSCore", workflow)
        self.assertIn("ref: ${{ steps.dependencies.outputs.catbirdmlscore_revision }}", workflow)
        self.assertIn("python3 scripts/verify_ios_ci_dependencies.py provenance", workflow)

    def test_binding_or_source_selection_drift_is_rejected(self):
        self.binding.write_text("changed")
        with self.assertRaisesRegex(ValueError, "Swift bindings"):
            self.verify()
        self.selection.write_text("changed")
        with self.assertRaisesRegex(ValueError, "source selection"):
            self.verify()


class SourcePackagesCacheTests(unittest.TestCase):
    """An exact cache hit skips package resolution, so its key must cover every input."""

    def test_key_covers_every_input_of_the_resolved_graph(self):
        action = (verifier.ROOT / ".github/actions/setup-xcode-workspace/action.yml").read_text()
        keys = [line for line in action.splitlines() if line.strip().startswith("key: spm-")]
        self.assertEqual(len(keys), 1)
        for path in (
            "Catbird.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved",
            ".github/ci/ios-dependencies.json",
            "Packages/*/Package.swift",
        ):
            self.assertIn(f"'{path}'", keys[0])
            self.assertIn(f"format('{{0}}/{path}', inputs.working_directory)", keys[0])

    def test_key_pattern_matches_every_in_repo_package(self):
        matched = {path.parent for path in verifier.ROOT.glob("Packages/*/Package.swift")}
        self.assertEqual(matched, {verifier.ROOT / rel for rel in verifier.LOCAL_PACKAGES.values()})


class CloudCheckoutTests(unittest.TestCase):
    def test_hook_rejects_environment_overrides_before_checkout(self):
        script = verifier.ROOT / "ci_scripts/ci_post_clone.sh"
        for override in ({"CATBIRD_MLS_FFI_PATH": ""}, {"CATBIRD_MLS_FFI_PATH": "/stale"},
                         {"CATBIRD_MLS_LOCAL_INTEGRATION": "0"}, {"PETREL_LOCAL_INTEGRATION": "0"},
                         {"XCODE_XCCONFIG_FILE": ""}, {"XCODE_XCCONFIG_FILE": "/stale/Other.xcconfig"}):
            environment = {"PATH": os.environ["PATH"], "CI_PRIMARY_REPOSITORY_PATH": str(verifier.ROOT),
                           "HOME": os.devnull, **override}
            result = subprocess.run(["bash", str(script)], env=environment, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("Xcode Cloud must use", result.stderr)

    def test_hook_reports_whether_release_linker_settings_apply(self):
        xcconfig = verifier.ROOT / "ReleaseDeadStrip.xcconfig"
        for override, expected in (({}, "warning: XCODE_XCCONFIG_FILE is not set"),
                                   ({"XCODE_XCCONFIG_FILE": str(xcconfig)},
                                    f"Release linker settings: {xcconfig}")):
            with self.subTest(override=override), tempfile.TemporaryDirectory() as td:
                # A python3 that fails stops the hook right after its environment
                # checks, before it writes macro trust or fetches the siblings.
                stub = Path(td) / "python3"
                stub.write_text("#!/bin/sh\nexit 1\n")
                stub.chmod(0o755)
                environment = {"PATH": f"{td}:{os.environ['PATH']}", "HOME": td,
                               "CI_PRIMARY_REPOSITORY_PATH": str(verifier.ROOT), **override}
                result = subprocess.run(["bash", str(verifier.ROOT / "ci_scripts/ci_post_clone.sh")],
                                        env=environment, capture_output=True, text=True)
                self.assertIn(expected, result.stdout + result.stderr)
                self.assertIn("dependency manifest failed validation", result.stderr)
                self.assertNotIn("Xcode Cloud must use", result.stderr)

    def test_hook_invokes_shared_verifier_after_checkout(self):
        source = (verifier.ROOT / "ci_scripts/ci_post_clone.sh").read_text()
        self.assertGreater(source.index('python3 "$VERIFIER" checkouts --reports'),
                           source.index('checkout_sibling "$name"'))

    def test_configured_origin_ignores_xcode_cloud_insteadof_proxy_rewrite(self):
        with tempfile.TemporaryDirectory() as td:
            subprocess.run(["git", "init", "--quiet", td], check=True)
            subprocess.run(
                ["git", "-C", td, "remote", "add", "origin", "https://github.com/joshlacal/Petrel.git"],
                check=True,
            )
            env = {
                "GIT_CONFIG_COUNT": "1",
                "GIT_CONFIG_KEY_0": "url.http://github.com/.insteadOf",
                "GIT_CONFIG_VALUE_0": "https://github.com/",
            }
            with mock.patch.dict(os.environ, env):
                rewritten = verifier.command("git", "-C", td, "remote", "get-url", "origin")
                self.assertEqual(rewritten, "http://github.com/joshlacal/Petrel.git")
                self.assertEqual(verifier.configured_origin(td), "https://github.com/joshlacal/Petrel.git")
