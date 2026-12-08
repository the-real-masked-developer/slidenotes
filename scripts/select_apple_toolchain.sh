#!/usr/bin/env bash
set -euo pipefail
# Dernière stable Apple vérifiée au 08/12 ; 27.1 est la stable documentée
# sur le runner xcode-27. Ne jamais sélectionner une beta ou RC par glob.
for version in 27.2 27.1; do
  path="/Applications/Xcode_${version}.app/Contents/Developer"
  if [[ -d "$path" ]]; then
    sudo xcode-select -s "$path"
    xcodebuild -version
    xcrun swift --version
    exit 0
  fi
done
echo "Xcode 27.2/27.1 stable indisponible sur ce runner" >&2
exit 1
