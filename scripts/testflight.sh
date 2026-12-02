#!/bin/zsh
# Archives the app and uploads it to TestFlight with the Apple account signed in to Xcode.
# Usage: scripts/testflight.sh [--no-upload]
#
# Builds are internal-only: App Store Connect refuses them for external testers and the
# App Store. Depth Pro 2 is licensed for research, so the only tester is the owner.
set -euo pipefail
cd "$(dirname "$0")/.."

TEAM=$(sed -n 's/^DEVELOPMENT_TEAM *= *//p' Local.xcconfig)
BUILD="${BUILD_NUMBER:-$(date +%Y%m%d%H%M)}"
OUT=build/testflight
DESTINATION=upload
[[ "${1:-}" == "--no-upload" ]] && DESTINATION=export

mkdir -p "$OUT"
xcodegen generate -q
xcodebuild archive -project WideOpen.xcodeproj -scheme WideOpen -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$OUT/WideOpen.xcarchive" \
  -derivedDataPath "$OUT/dd" -allowProvisioningUpdates CURRENT_PROJECT_VERSION="$BUILD" -quiet

cat > "$OUT/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key><string>app-store-connect</string>
    <key>destination</key><string>$DESTINATION</string>
    <key>teamID</key><string>$TEAM</string>
    <key>signingStyle</key><string>automatic</string>
    <key>manageAppVersionAndBuildNumber</key><false/>
    <key>testFlightInternalTestingOnly</key><true/>
</dict>
</plist>
PLIST
xcodebuild -exportArchive -archivePath "$OUT/WideOpen.xcarchive" -exportOptionsPlist "$OUT/ExportOptions.plist" \
  -exportPath "$OUT/export" -allowProvisioningUpdates
echo "Build $BUILD: $DESTINATION finished."
