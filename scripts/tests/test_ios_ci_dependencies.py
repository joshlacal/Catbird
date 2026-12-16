"""Offline checks for the independent app and published SDK pins."""

import contextlib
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
        self.expected = verifier.manifest()
        self.petrel = self.expected["packages"]["Petrel"]
        self.petrel.update(revision="a" * 40, publishedRevision="b" * 40)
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
        self.assertNotIn(self.petrel["publishedRevision"], output.getvalue())
        self.assertEqual(self.verify(), self.dumps)

    def test_published_pin_must_be_immutable(self):
        self.petrel["publishedRevision"] = "main"
        self.manifest_path.write_text(json.dumps(self.expected))
        with mock.patch.object(verifier, "MANIFEST", self.manifest_path), \
             self.assertRaisesRegex(ValueError, "published Petrel revision"):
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

    def test_app_revision_cannot_replace_either_published_pin(self):
        for path in (self.overlay / "Package.resolved", self.core / "Package.swift"):
            with self.subTest(wrapper=path.parent.name):
                source = path.read_text()
                path.write_text(source.replace(self.petrel["publishedRevision"], self.petrel["revision"]))
                try:
                    with self.assertRaisesRegex(ValueError, "pin disagrees"):
                        self.verify()
                finally:
                    path.write_text(source)
