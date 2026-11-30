import hashlib
import json
import os
import pathlib
import plistlib
import tempfile
import unittest
import zipfile

from release_metadata import BUNDLE, main


class ReleaseMetadataTests(unittest.TestCase):
    def setUp(self):
        self.previous = pathlib.Path.cwd()
        self.temp = tempfile.TemporaryDirectory()
        os.chdir(self.temp.name)

    def tearDown(self):
        os.chdir(self.previous)
        self.temp.cleanup()

    def make_ipa(self, bundle=BUNDLE, version="1.0.42", build="42"):
        with zipfile.ZipFile("SlideScan.ipa", "w") as archive:
            archive.writestr("Payload/SlideScan.app/Info.plist", plistlib.dumps({
                "CFBundleIdentifier": bundle,
                "CFBundleShortVersionString": version,
                "CFBundleVersion": build,
                "CFBundleExecutable": "SlideScan",
                "MinimumOSVersion": "17.0",
            }))
            archive.writestr("Payload/SlideScan.app/SlideScan", b"fixture")

    def test_metadata_matches_ipa(self):
        self.make_ipa()
        main("1.0.42", "42")
        source = json.loads(pathlib.Path("source.json").read_text())
        manifest = json.loads(pathlib.Path("update.json").read_text())
        entry = source["apps"][0]["versions"][0]
        self.assertEqual(entry["version"], "1.0.42")
        self.assertEqual(entry["downloadURL"], manifest["downloadURL"])
        self.assertEqual(manifest["build"], "42")
        self.assertEqual(manifest["sha256"], hashlib.sha256(pathlib.Path("SlideScan.ipa").read_bytes()).hexdigest())
        self.assertEqual(entry["size"], pathlib.Path("SlideScan.ipa").stat().st_size)
        self.assertNotIn("marketplaceID", source["apps"][0])

    def test_refuses_wrong_bundle(self):
        self.make_ipa(bundle="com.example.other")
        with self.assertRaises(ValueError):
            main("1.0.42", "42")
        self.assertFalse(pathlib.Path("source.json").exists())

    def test_refuses_wrong_build(self):
        self.make_ipa(build="41")
        with self.assertRaises(ValueError):
            main("1.0.42", "42")

    def test_refuses_corrupt_archive(self):
        pathlib.Path("SlideScan.ipa").write_bytes(b"invalid")
        with self.assertRaises(zipfile.BadZipFile):
            main("1.0.42", "42")


if __name__ == "__main__":
    unittest.main()
