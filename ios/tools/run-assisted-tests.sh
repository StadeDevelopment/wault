#!/bin/bash
set -euo pipefail
derived="${1:?usage: run-assisted-tests.sh DERIVED_DATA}"
project="$(cd "$(dirname "$0")/.." && pwd)/Wault.xcodeproj"
runtime="$(xcrun simctl list runtimes | grep -o 'com.apple.CoreSimulator.SimRuntime.iOS[^ ]*' | tail -1)"
work="$(mktemp -d)"
simulator="$(xcrun simctl create "Wault assisted" com.apple.CoreSimulator.SimDeviceType.iPhone-17 "$runtime")"
helper=""
cleanup() {
  [ -z "$helper" ] || kill "$helper" 2>/dev/null || true
  xcrun simctl shutdown "$simulator" 2>/dev/null || true
  xcrun simctl delete "$simulator" || true
  rm -rf "$work"
}
trap cleanup EXIT
notify() { xcrun simctl spawn "$simulator" notifyutil "$@"; }
xcodebuild -quiet -project "$project" -scheme Wault -derivedDataPath "$derived" \
  -destination "id=$simulator" build-for-testing
xcrun simctl boot "$simulator"
xcrun simctl bootstatus "$simulator" > /dev/null
notify -s com.apple.BiometricKit.enrollmentChanged 1
notify -p com.apple.BiometricKit.enrollmentChanged
xcrun simctl launch "$simulator" com.apple.DocumentsApp > /dev/null
sleep 10
groups="$HOME/Library/Developer/CoreSimulator/Devices/$simulator/data/Containers/Shared/AppGroup"
storage=""
for metadata in "$groups"/*/.com.apple.mobile_container_manager.metadata.plist; do
  if [ "$(plutil -extract MCMMetadataIdentifier raw "$metadata")" = group.com.apple.FileProvider.LocalStorage ]; then
    storage="$(dirname "$metadata")/File Provider Storage"
  fi
done
[ -n "$storage" ]
mkdir -p "$storage"
cat > "$storage/wault-sample.csv" <<'CSV'
folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp
,,login,Sample site,,,0,https://example.com,alice,synthetic,
CSV
mkdir "$work/host"
(
  while true; do
    for request in match nomatch; do
      if [ -e "$work/host/$request" ]; then
        notify -p "com.apple.BiometricKit_Sim.pearl.$request"
        rm "$work/host/$request"
      fi
    done
    sleep 0.3
  done
) &
helper=$!
cp -R "$derived/Build/Products" "$work/Products"
cd "$work/Products"
result=0
for test in testFaceUnlocksTheVault testPasswordsFromAFile; do
  xcrun simctl uninstall "$simulator" dev.stade.wault.ios.dev || true
  TEST_RUNNER_WAULT_HOST="$work/host" xcodebuild test-without-building \
    -xctestrun "$(find . -maxdepth 1 -name '*.xctestrun' | head -1)" -destination "id=$simulator" \
    -collect-test-diagnostics never -resultBundlePath "${RESULTS:-$work}/$test.xcresult" \
    -only-testing:"WaultUITests/HostAssistedTests/$test" || result=1
done
exit "$result"
