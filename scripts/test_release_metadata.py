import hashlib
import json
import os
import pathlib
import plistlib
import tempfile
import struct
import zlib
import unittest
import zipfile

from release_metadata import BUNDLE, main


class ReleaseMetadataTests(unittest.TestCase):
    def setUp(self):
        self.previous = pathlib.Path.cwd()
        self.temp = tempfile.TemporaryDirectory()
        os.chdir(self.temp.name)
        # Valid, solid-colour RGB PNG fixture, independent of the macOS renderer.
        def chunk(kind, payload):
            return struct.pack(">I", len(payload)) + kind + payload + struct.pack(">I", zlib.crc32(kind + payload))
        header = struct.pack(">IIBBBBB", 1024, 1024, 8, 2, 0, 0, 0)
        scanlines = (b"\0" + b"\xc8\xbc\xe6" * 1024) * 1024
        pathlib.Path("AppIcon.png").write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(scanlines)) + chunk(b"IEND", b""))

    def tearDown(self):
        os.chdir(self.previous)
        self.temp.cleanup()

    def make_ipa(self, bundle=BUNDLE, version="1.0.42", build="42"):
        with zipfile.ZipFile("Sidenotes.ipa", "w") as archive:
            archive.writestr("Payload/Sidenotes.app/Info.plist", plistlib.dumps({
                "CFBundleIdentifier": bundle,
                "CFBundleShortVersionString": version,
                "CFBundleVersion": build,
                "CFBundleExecutable": "Sidenotes",
                "MinimumOSVersion": "17.0",
            }))
            archive.writestr("Payload/Sidenotes.app/Sidenotes", b"fixture")

    def test_metadata_matches_ipa(self):
        self.make_ipa()
        main("1.0.42", "42")
        manifest = json.loads(pathlib.Path("update.json").read_text())
        self.assertEqual(manifest["version"], "1.0.42")
        self.assertEqual(manifest["bundleIdentifier"], BUNDLE)
        self.assertEqual(manifest["minOSVersion"], "17.0")
        self.assertEqual(manifest["downloadURL"], "https://github.com/the-real-masked-developer/slidenotes/releases/download/v1.0.42/Sidenotes.ipa")
        self.assertEqual(manifest["releaseURL"], "https://github.com/the-real-masked-developer/slidenotes/releases/tag/v1.0.42")
        self.assertEqual(manifest["build"], "42")
        self.assertEqual(manifest["sha256"], hashlib.sha256(pathlib.Path("Sidenotes.ipa").read_bytes()).hexdigest())
        self.assertEqual(manifest["size"], pathlib.Path("Sidenotes.ipa").stat().st_size)
        self.assertFalse(pathlib.Path("source.json").exists())
        checksums = dict(line.split("  ", 1)[::-1] for line in pathlib.Path("SHA256SUMS").read_text().splitlines())
        self.assertEqual(set(checksums), {"Sidenotes.ipa", "update.json", "AppIcon.png"})
        for filename, digest in checksums.items():
            self.assertEqual(digest, hashlib.sha256(pathlib.Path(filename).read_bytes()).hexdigest())

    def test_refuses_wrong_bundle(self):
        self.make_ipa(bundle="com.example.other")
        with self.assertRaises(ValueError):
            main("1.0.42", "42")
        self.assertFalse(pathlib.Path("update.json").exists())

    def test_refuses_wrong_version(self):
        self.make_ipa(version="1.0")
        with self.assertRaises(ValueError):
            main("1.0.42", "42")

    def test_refuses_invalid_icon(self):
        self.make_ipa()
        pathlib.Path("AppIcon.png").write_bytes(b"not a PNG")
        with self.assertRaises(ValueError):
            main("1.0.42", "42")

    def test_refuses_wrong_build(self):
        self.make_ipa(build="41")
        with self.assertRaises(ValueError):
            main("1.0.42", "42")

    def test_refuses_corrupt_archive(self):
        pathlib.Path("Sidenotes.ipa").write_bytes(b"invalid")
        with self.assertRaises(zipfile.BadZipFile):
            main("1.0.42", "42")


if __name__ == "__main__":
    unittest.main()
