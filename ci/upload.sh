#!/bin/bash
# Uploads the exported app with the Developer-role App Store Connect key.
set -euo pipefail

for name in ASC_KEY_P8 ASC_KEY_ID ASC_ISSUER_ID; do
  if [ -z "${!name:-}" ]; then echo "::error::The secret $name is missing from the testflight environment."; exit 1; fi
done
KEY_ID=$(tr -d '[:space:]' <<< "$ASC_KEY_ID")
ISSUER_ID=$(tr -d '[:space:]' <<< "$ASC_ISSUER_ID")
umask 077
export API_PRIVATE_KEYS_DIR="$RUNNER_TEMP/keys"
mkdir -p "$API_PRIVATE_KEYS_DIR"
printf '%s\n' "$ASC_KEY_P8" | tr -d '\r' > "$API_PRIVATE_KEYS_DIR/AuthKey_$KEY_ID.p8"

IPA=$(ls build/export/*.ipa)
# altool has sometimes reported errors and still exited 0, so its output is checked too.
xcrun altool --upload-app -f "$IPA" -t ios --apiKey "$KEY_ID" --apiIssuer "$ISSUER_ID" 2>&1 | tee build/upload.log
if grep -qiE 'UPLOAD FAILED|\*\*\* Error|ERROR ITMS' build/upload.log; then
  echo "::error::App Store Connect refused the upload. The reason is above."; exit 1
fi
