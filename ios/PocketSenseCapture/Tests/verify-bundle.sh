#!/bin/sh
set -eu
base=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 -module-cache-path "$work/modules" \
  "$base/App/CaptureArchive.swift" "$base/App/CaptureBundle.swift" "$base/App/CaptureHistory.swift" \
  "$base/App/ObjectColorReading.swift" "$base/App/CameraModels.swift" "$base/App/CameraPair+Bundle.swift" \
  "$base/Tests/BundleSmoke.swift" -o "$work/bundle-smoke"
"$work/bundle-smoke" "$work"
python3 "$base/Tests/check_exports.py" "$work"
