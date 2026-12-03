"""Validate the IPA and generate native update metadata."""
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
BUNDLE = "com.monnom.sidenotes"
BASE = f"https://github.com/{REPO}/releases"


def write_json(path, value):
    pathlib.Path(path).write_text(
        json.dumps(value, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )


def main(version, build):
    if not re.fullmatch(r"\d+\.\d+\.\d+", version) or not build.isdigit():
        raise ValueError("Invalid version/build")
    ipa = pathlib.Path("Sidenotes.ipa")
    with zipfile.ZipFile(ipa) as archive:
        if archive.testzip() is not None:
            raise ValueError("Corrupt IPA")
        info = plistlib.loads(archive.read("Payload/Sidenotes.app/Info.plist"))
        executable = "Payload/Sidenotes.app/" + info["CFBundleExecutable"]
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
        raise ValueError("Invalid 1024px release icon")
    with ipa.open("rb") as stream:
        checksum = hashlib.file_digest(stream, "sha256").hexdigest()
    date = datetime.datetime.now(datetime.timezone.utc).date().isoformat()
    url = f"{BASE}/download/v{version}/Sidenotes.ipa"
    description = os.environ.get("RELEASE_DESCRIPTION", "").strip() or f"Sidenotes {version} — voir les notes de version sur GitHub."
    entry = {
        "version": version,
        "date": date,
        "localizedDescription": description,
        "downloadURL": url,
        "size": ipa.stat().st_size,
        "minOSVersion": info["MinimumOSVersion"],
        "sha256": checksum,
    }
    write_json("update.json", {
        **entry,
        "build": build,
        "bundleIdentifier": BUNDLE,
        "releaseURL": f"{BASE}/tag/v{version}",
    })
    files = ("Sidenotes.ipa", "update.json", "AppIcon.png")
    with open("SHA256SUMS", "w", encoding="utf-8") as output:
        for name in files:
            with open(name, "rb") as stream:
                digest = hashlib.file_digest(stream, "sha256").hexdigest()
            output.write(f"{digest}  {name}\n")


if __name__ == "__main__":
    main(*sys.argv[1:])
