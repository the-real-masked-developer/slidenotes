"""Validate the IPA and generate matching SideStore and native update metadata."""
import datetime
import hashlib
import json
import pathlib
import os
import plistlib
import re
import sys
import struct
import zipfile

REPO = "the-real-masked-developer/slidenotes"
BUNDLE = "com.monnom.slidescan"
BASE = f"https://github.com/{REPO}/releases"
SOURCE = f"{BASE}/latest/download/source.json"


def write_json(path, value):
    pathlib.Path(path).write_text(
        json.dumps(value, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )


def main(version, build):
    if not re.fullmatch(r"\d+\.\d+\.\d+", version) or not build.isdigit():
        raise ValueError("Invalid version/build")
    ipa = pathlib.Path("SlideScan.ipa")
    with zipfile.ZipFile(ipa) as archive:
        if archive.testzip() is not None:
            raise ValueError("Corrupt IPA")
        info = plistlib.loads(archive.read("Payload/SlideScan.app/Info.plist"))
        executable = "Payload/SlideScan.app/" + info["CFBundleExecutable"]
        if not archive.getinfo(executable).file_size:
            raise ValueError("Empty executable")
    for key, expected in {
        "CFBundleIdentifier": BUNDLE,
        "CFBundleShortVersionString": version,
        "CFBundleVersion": build,
    }.items():
        if info.get(key) != expected:
            raise ValueError(f"{key}: {info.get(key)!r} != {expected!r}")
    icon = pathlib.Path("AppIcon.png")
    with icon.open("rb") as stream:
        header = stream.read(33)
    if len(header) != 33 or header[:8] != b"\x89PNG\r\n\x1a\n" or header[12:16] != b"IHDR" or struct.unpack(">II", header[16:24]) != (1024, 1024):
        raise ValueError("Invalid 1024px catalogue icon")
    with ipa.open("rb") as stream:
        checksum = hashlib.file_digest(stream, "sha256").hexdigest()
    date = datetime.datetime.now(datetime.timezone.utc).date().isoformat()
    url = f"{BASE}/download/v{version}/SlideScan.ipa"
    description = os.environ.get("RELEASE_DESCRIPTION", "").strip() or f"SlideNotes {version} — voir les notes de version sur GitHub."
    entry = {
        "version": version,
        "date": date,
        "localizedDescription": description,
        "downloadURL": url,
        "size": ipa.stat().st_size,
        "minOSVersion": info["MinimumOSVersion"],
        "sha256": checksum,
    }
    write_json("source.json", {
        "name": "SlideNotes",
        "identifier": "com.monnom.slidescan.source",
        "sourceURL": SOURCE,
        "apps": [{
            "name": "SlideNotes",
            "bundleIdentifier": BUNDLE,
            "developerName": "SlideNotes",
            "subtitle": "Tes cours, tes diapos et tes révisions",
            "localizedDescription": "Photographie les diapositives, annote tes cahiers et révise avec les flashcards.",
            "iconURL": f"{BASE}/download/v{version}/AppIcon.png",
            "tintColor": "#C8BCE6",
            "versions": [entry],
            "version": version,
            "versionDate": date,
            "versionDescription": description,
            "downloadURL": url,
            "size": entry["size"],
        }],
        "news": [],
    })
    write_json("update.json", {
        **entry,
        "build": build,
        "bundleIdentifier": BUNDLE,
        "releaseURL": f"{BASE}/tag/v{version}",
    })
    files = ("SlideScan.ipa", "source.json", "update.json", "AppIcon.png")
    with open("SHA256SUMS", "w", encoding="utf-8") as output:
        for name in files:
            with open(name, "rb") as stream:
                digest = hashlib.file_digest(stream, "sha256").hexdigest()
            output.write(f"{digest}  {name}\n")


if __name__ == "__main__":
    main(*sys.argv[1:])
