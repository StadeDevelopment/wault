#!/bin/bash
set -euo pipefail
derived="${1:?usage: run-two-simulators.sh DERIVED_DATA}"
project="$(cd "$(dirname "$0")/.." && pwd)/Wault.xcodeproj"
runtime="$(xcrun simctl list runtimes | grep -o 'com.apple.CoreSimulator.SimRuntime.iOS[^ ]*' | tail -1)"
work="$(mktemp -d)"
created=()
cleanup() {
  for simulator in "${created[@]}"; do
    xcrun simctl shutdown "$simulator" 2>/dev/null || true
    xcrun simctl delete "$simulator" || true
  done
  rm -rf "$work"
}
trap cleanup EXIT
for name in host joiner; do
  created+=("$(xcrun simctl create "Wault $name" com.apple.CoreSimulator.SimDeviceType.iPhone-17 "$runtime")")
done
xcodebuild -quiet -project "$project" -scheme Wault -derivedDataPath "$derived" \
  -destination "id=${created[0]}" build-for-testing
mkdir "$work/exchange"
for simulator in "${created[@]}"; do
  xcrun simctl boot "$simulator"
  xcrun simctl bootstatus "$simulator" > /dev/null
done
run() {
  cp -R "$derived/Build/Products" "$work/$1"
  cd "$work/$1"
  TEST_RUNNER_WAULT_ROLE="$1" TEST_RUNNER_WAULT_EXCHANGE="$work/exchange" \
    xcodebuild test-without-building -xctestrun "$(find . -maxdepth 1 -name '*.xctestrun' | head -1)" \
    -destination "id=$2" -collect-test-diagnostics never -only-testing:WaultUITests/TwoDeviceTests
}
run host "${created[0]}" &
host=$!
run joiner "${created[1]}" &
joiner=$!
result=0
wait "$host" || result=1
wait "$joiner" || result=1
exit "$result"
