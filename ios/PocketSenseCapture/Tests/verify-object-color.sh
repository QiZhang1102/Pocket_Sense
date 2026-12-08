#!/bin/sh
set -eu
base=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc -O -swift-version 5 -module-cache-path "$work/modules" \
  "$base/App/CameraModels.swift" "$base/App/ObjectColorReading.swift" \
  "$base/App/ObjectColorEstimator.swift" "$base/Tests/ObjectColorChecks.swift" -o "$work/read-color"
"$work/read-color"
