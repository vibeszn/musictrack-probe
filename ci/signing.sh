#!/bin/bash
# Puts the certificate and profile where xcodebuild finds them, and hides your name and team ID from the public log.
set -euo pipefail

BUNDLE_ID=com.vibeszn.musictrackprobe
DIR="$RUNNER_TEMP/signing"
KEYCHAIN="$RUNNER_TEMP/signing.keychain-db"
umask 077
mkdir -p "$DIR"

for name in DIST_P12_BASE64 DIST_P12_PASSWORD PROFILE_BASE64; do
  if [ -z "${!name:-}" ]; then echo "::error::The secret $name is missing from the testflight environment."; exit 1; fi
done

# Hides a value, and the form with escaped spaces that build tools print.
mask() {
  [ -n "$1" ] || return 0
  echo "::add-mask::$1"
  local escaped="${1// /\\ }"
  if [ "$escaped" != "$1" ]; then echo "::add-mask::$escaped"; fi
}

# The profile first: it has the team's name, so that is hidden before any tool can print it.
printf '%s' "$PROFILE_BASE64" | tr -d '[:space:]' | base64 --decode > "$DIR/probe.mobileprovision"
security cms -D -i "$DIR/probe.mobileprovision" > "$DIR/profile.plist" 2>/dev/null \
  || { echo "::error::PROFILE_BASE64 isn't a readable provisioning profile."; exit 1; }
read_profile() { /usr/libexec/PlistBuddy -c "Print :$1" "$DIR/profile.plist"; }
TEAM_NAME=$(read_profile TeamName)
TEAM_ID=$(read_profile TeamIdentifier:0)
PROFILE_NAME=$(read_profile Name)
APP_ID=$(read_profile Entitlements:application-identifier)
mask "$TEAM_NAME"
mask "$TEAM_ID"

if [ "$APP_ID" != "$TEAM_ID.$BUNDLE_ID" ]; then
  echo "::error::The profile is for $APP_ID, not $BUNDLE_ID."; exit 1
fi
if read_profile ProvisionedDevices >/dev/null 2>&1; then
  echo "::error::This is an ad hoc or development profile. Make an App Store Connect one."; exit 1
fi
echo "Profile \"$PROFILE_NAME\" expires $(read_profile ExpirationDate)"

for folder in "$HOME/Library/MobileDevice/Provisioning Profiles" \
              "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"; do
  mkdir -p "$folder"
  cp "$DIR/probe.mobileprovision" "$folder/probe.mobileprovision"
done

printf '%s' "$DIST_P12_BASE64" | tr -d '[:space:]' | base64 --decode > "$DIR/dist.p12"
KEYCHAIN_PASSWORD=$(openssl rand -hex 24)
echo "::add-mask::$KEYCHAIN_PASSWORD"
security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
security set-keychain-settings -lut 3600 "$KEYCHAIN"
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
security import "$DIR/dist.p12" -P "$DIST_P12_PASSWORD" -f pkcs12 -k "$KEYCHAIN" \
  -T /usr/bin/codesign -T /usr/bin/security
security set-key-partition-list -S apple-tool:,apple: -s -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null
security list-keychains -d user -s "$KEYCHAIN" "$HOME/Library/Keychains/login.keychain-db"

# Only a count and yes/no are printed: the certificate's name is your name.
IDENTITIES=$(security find-identity -v -p codesigning "$KEYCHAIN")
CERT_NAME=$(sed -n 's/.*"\(.*\)".*/\1/p' <<< "$IDENTITIES" | head -1)
if [ -z "$CERT_NAME" ]; then
  echo "::error::No valid signing certificate with its private key was found in DIST_P12_BASE64."; exit 1
fi
mask "$CERT_NAME"
PERSON=$(sed -E 's/^[^:]*: //; s/ \([A-Z0-9]+\)$//' <<< "$CERT_NAME")
mask "$PERSON"
case "$CERT_NAME" in
  "Apple Distribution:"*) echo "Apple Distribution certificate installed" ;;
  *) echo "::error::The certificate isn't an Apple Distribution one."; exit 1 ;;
esac

# The profile must contain this exact certificate, or signing fails later with a vaguer message.
CERT_SHA=$(sed -n 's/^ *1) \([0-9A-F]*\) .*/\1/p' <<< "$IDENTITIES")
/usr/libexec/PlistBuddy -x -c "Print :DeveloperCertificates:0" "$DIR/profile.plist" \
  | sed -n '/<data>/,/<\/data>/p' | sed 's/<[^>]*>//g' | tr -d '[:space:]' | base64 --decode > "$DIR/profile-cert.cer"
PROFILE_SHA=$(shasum -a 1 "$DIR/profile-cert.cer" | cut -d' ' -f1 | tr '[:lower:]' '[:upper:]')
if [ "$CERT_SHA" != "$PROFILE_SHA" ]; then
  echo "::error::The profile was made for a different certificate. Edit it on Apple's site to use the new one."; exit 1
fi
echo "The profile matches the certificate"

{ echo "TEAM_ID=$TEAM_ID"; echo "PROFILE_NAME=$PROFILE_NAME"; echo "KEYCHAIN=$KEYCHAIN"; } >> "$GITHUB_ENV"
