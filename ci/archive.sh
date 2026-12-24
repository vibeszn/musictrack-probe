#!/bin/bash
# Archives and exports a signed app for TestFlight internal testing. The signed app is never kept as an artifact.
set -euo pipefail

xcodebuild archive -project MusicTrackProbe.xcodeproj -scheme MusicTrackProbe \
  -destination 'generic/platform=iOS' -archivePath build/probe.xcarchive \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Apple Distribution" \
  DEVELOPMENT_TEAM="$TEAM_ID" PROVISIONING_PROFILE_SPECIFIER="$PROFILE_NAME" \
  OTHER_CODE_SIGN_FLAGS="--keychain $KEYCHAIN"

cat > build/export.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key><string>app-store-connect</string>
	<key>destination</key><string>export</string>
	<key>signingStyle</key><string>manual</string>
	<key>signingCertificate</key><string>Apple Distribution</string>
	<key>teamID</key><string>$TEAM_ID</string>
	<key>provisioningProfiles</key>
	<dict><key>com.vibeszn.musictrackprobe</key><string>$PROFILE_NAME</string></dict>
	<key>testFlightInternalTestingOnly</key><true/>
	<key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
PLIST
plutil -lint build/export.plist
xcodebuild -exportArchive -archivePath build/probe.xcarchive -exportOptionsPlist build/export.plist \
  -exportPath build/export
ls -l build/export/*.ipa
echo "Build number $BUILD_NUMBER"
