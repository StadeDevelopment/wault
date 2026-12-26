#!/bin/bash
set -euo pipefail
simulator="${1:?usage: run-simulator-tests.sh SIMULATOR_ID DERIVED_DATA [xcodebuild arguments]}"
derived="${2:?usage: run-simulator-tests.sh SIMULATOR_ID DERIVED_DATA [xcodebuild arguments]}"
shift 2
project="$(cd "$(dirname "$0")/.." && pwd)/Wault.xcodeproj"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
xcodebuild -quiet -project "$project" -scheme Wault -derivedDataPath "$derived" \
  -destination "id=$simulator" build-for-testing
cp -R "$derived/Build/Products" "$work/Products"
description="$(find "$work/Products" -maxdepth 1 -name '*.xctestrun' | head -1)"
cd "$work"
xcodebuild test-without-building -xctestrun "$description" -destination "id=$simulator" \
  -collect-test-diagnostics never "$@"
