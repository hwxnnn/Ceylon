#!/bin/zsh
# Builds a Developer ID–signed, notarized, stapled Ceylon disk image and zip in dist/.
# The install script and the app's own updates download the zip.
#
# One-time setup (stores an app-specific password in the login keychain):
#   xcrun notarytool store-credentials ceylon-notary --apple-id <apple-id> --team-id 867PL24QLQ
#
# Options (environment variables):
#   NOTARY_PROFILE=name    keychain profile for notarytool (default: ceylon-notary)
#   SKIP_NOTARIZATION=1    sign and verify only, for local checks
set -euo pipefail
cd "${0:A:h}/.."

profile="${NOTARY_PROFILE:-ceylon-notary}"
identity="Developer ID Application"
dist="$PWD/dist"
work="$dist/work"
rm -rf "$work"
mkdir -p "$work"

fail() { print -u2 "release: $1"; exit 1; }

if command -v xcodegen >/dev/null; then xcodegen generate --quiet; fi

print "Archiving…"
xcodebuild -quiet -project Ceylon.xcodeproj -scheme Ceylon -configuration Release \
  -destination 'generic/platform=macOS' -archivePath "$work/Ceylon.xcarchive" archive
print "Exporting with Developer ID…"
xcodebuild -quiet -exportArchive -archivePath "$work/Ceylon.xcarchive" \
  -exportPath "$work/export" -exportOptionsPlist Tools/ExportOptions.plist

app="$work/export/Ceylon.app"
helper="$app/Contents/Library/HelperTools/CeylonHelper"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")
build=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$app/Contents/Info.plist")

print "Verifying signatures…"
codesign --verify --deep --strict "$app" || fail "the app signature is invalid"
for item in "$app" "$helper"; do
  details=$(codesign -dvv "$item" 2>&1)
  entitlements=$(codesign -d --entitlements - "$item" 2>/dev/null || true)
  [[ $details == *"Authority=Developer ID Application"* ]] || fail "$item isn't signed with Developer ID"
  [[ $details == *"(runtime)"* ]] || fail "$item doesn't use the hardened runtime"
  [[ $details == *"Timestamp="* ]] || fail "$item has no secure timestamp"
  [[ $entitlements != *"get-task-allow"* ]] || fail "$item allows debugging"
done
[[ $(codesign -dv "$helper" 2>&1) == *"Identifier=com.hwxnnn.ceylon.helper"* ]] || fail "the helper has the wrong identifier"

if [[ -z "${SKIP_NOTARIZATION:-}" ]]; then
  print "Notarizing the app…"
  ditto -c -k --keepParent "$app" "$work/Ceylon.zip"
  xcrun notarytool submit "$work/Ceylon.zip" --keychain-profile "$profile" --wait
  xcrun stapler staple "$app"
fi

print "Creating the zip…"
zip="$dist/Ceylon-$version.zip"
rm -f "$zip"
ditto -c -k --keepParent "$app" "$zip"

print "Creating the disk image…"
dmg="$dist/Ceylon-$version.dmg"
mkdir "$work/dmg"
ditto "$app" "$work/dmg/Ceylon.app"
ln -s /Applications "$work/dmg/Applications"
rm -f "$dmg"
hdiutil create -quiet -volname "Ceylon" -srcfolder "$work/dmg" -format UDZO "$dmg"
codesign --sign "$identity" --timestamp "$dmg"

if [[ -z "${SKIP_NOTARIZATION:-}" ]]; then
  print "Notarizing the disk image…"
  xcrun notarytool submit "$dmg" --keychain-profile "$profile" --wait
  xcrun stapler staple "$dmg"
  spctl --assess --type open --context context:primary-signature -vv "$dmg"
  spctl --assess --type execute -vv "$app"
else
  print "Skipped notarization; this disk image will be blocked by Gatekeeper on other Macs."
fi

print "Built $dmg and $zip ($version, build $build)."
