#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${DEVICE:?Set DEVICE to the paired UDID}" "${TEAM:?Set TEAM to your development team}"
bundle=${BUNDLE:-org.oxiworker.mobile}
xcodebuild -scheme OxiWorker -project OxiWorker.xcodeproj -destination "id=$DEVICE" -derivedDataPath .build/Signed -configuration Debug -allowProvisioningUpdates -allowProvisioningDeviceRegistration DEVELOPMENT_TEAM="$TEAM" build
xcrun devicectl device install app --device "$DEVICE" .build/Signed/Build/Products/Debug-iphoneos/OxiWorker.app
report=DeviceCheck.txt
flags=(--verify-worker)
if [[ ${1:-} == --large ]]; then
  export PATH="$PWD/.build/tools/bin:$PATH"
  python3 Tests/device.py
  xcrun devicectl device copy to --device "$DEVICE" --domain-type appDataContainer --domain-identifier "$bundle" --source .build/LargeCheck.json --destination tmp/LargeCheck.json
  flags+=(--large-check)
  report=LargeCheck.txt
fi
xcrun devicectl device process launch --device "$DEVICE" --terminate-existing "$bundle" "${flags[@]}"
sleep 3
for i in {1..60}; do
  rm -f ".build/$report"
  xcrun devicectl device copy from --device "$DEVICE" --domain-type appDataContainer --domain-identifier "$bundle" --source "Documents/$report" --destination ".build/$report" --quiet || true
  if [[ -f ".build/$report" ]] && grep -Eq '^(PASS|FAIL)' ".build/$report"; then break; fi
  sleep 2
done
cat ".build/$report"
grep -q ^PASS ".build/$report"
