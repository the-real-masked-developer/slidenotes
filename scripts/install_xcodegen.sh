#!/usr/bin/env bash
set -euo pipefail
version=2.49.0
sha=ae5598b33a19ad1e23e775d6648f97375c3529c970905f489358a21055b65e53
archive="$RUNNER_TEMP/xcodegen.zip"
curl --fail --location --retry 3 "https://github.com/yonaskolb/XcodeGen/releases/download/$version/xcodegen.zip" -o "$archive"
printf '%s  %s\n' "$sha" "$archive" | shasum -a 256 -c -
unzip -qo "$archive" -d "$RUNNER_TEMP"
"$RUNNER_TEMP/xcodegen/bin/xcodegen" --version
