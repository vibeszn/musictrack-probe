#!/bin/bash
# Selects the pinned Xcode, then downloads the pinned XcodeGen (checksum checked) and makes the project.
set -euo pipefail

XCODE=/Applications/Xcode_27.2.app
XCODEGEN_VERSION=2.49.1
XCODEGEN_SHA256=85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b

if [ ! -d "$XCODE" ]; then
  echo "::error::$XCODE isn't on this runner. Installed:"; ls -d /Applications/Xcode*; exit 1
fi
sudo xcode-select -s "$XCODE"
xcodebuild -version
echo "iOS SDK $(xcrun --sdk iphoneos --show-sdk-version)"

curl -fsSL --retry 3 -o "$RUNNER_TEMP/xcodegen.zip" \
  "https://github.com/yonaskolb/XcodeGen/releases/download/$XCODEGEN_VERSION/xcodegen.zip"
echo "$XCODEGEN_SHA256  $RUNNER_TEMP/xcodegen.zip" | shasum -a 256 -c -
unzip -q "$RUNNER_TEMP/xcodegen.zip" -d "$RUNNER_TEMP"
"$RUNNER_TEMP/xcodegen/bin/xcodegen" generate --spec project.yml
