#!/bin/sh
# Export a Mac App Store-signed .pkg to ../build/macos/ and (unless
# MAS_UPLOAD=0) upload it to App Store Connect. The .dmg path in
# tools/build_macos.sh is direct distribution; the App Store needs a
# sandboxed app signed with an Apple Distribution identity, a Mac
# App Store provisioning profile embedded in the bundle, and a .pkg
# signed with a 3rd Party Mac Developer Installer identity.
# Godot's own provisioning-profile handling breaks signing, so the
# profile is embedded and the app re-signed here, then productbuild
# wraps the signed .pkg.
#   MAS_IDENTITY / MAS_INSTALLER_IDENTITY  keychain identity names
#       (derived from the keychain when unset)
#   MAS_PROFILE    .provisionprofile path (otherwise fetched or
#       created via tools/mas_profile.py, needs ASC_KEY_ID,
#       ASC_ISSUER_ID, ASC_KEY_PATH)
#   VERSION, BUILD_NUMBER   override the preset's short_version / version
#   MAS_UPLOAD=0   build and verify the .pkg only, no altool upload
set -e
cd "$(dirname "$0")/.."

. tools/version_stamp.sh
stamp_version

OUT=../build/macos/PlanetRender360.pkg
mkdir -p ../build/macos

if [ -z "$MAS_IDENTITY" ]; then
	MAS_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Distribution:[^"]*\)".*/\1/p' | head -1)"
fi
[ -n "$MAS_IDENTITY" ] || { echo "::error::No Apple Distribution identity in the keychain; set MAS_IDENTITY or create one in Xcode."; exit 1; }
if [ -z "$MAS_INSTALLER_IDENTITY" ]; then
	MAS_INSTALLER_IDENTITY="$(security find-identity -v 2>/dev/null | sed -n 's/.*"\(3rd Party Mac Developer Installer:[^"]*\)".*/\1/p' | head -1)"
fi
[ -n "$MAS_INSTALLER_IDENTITY" ] || { echo "::error::No 3rd Party Mac Developer Installer identity in the keychain; set MAS_INSTALLER_IDENTITY."; exit 1; }
export MAS_IDENTITY MAS_INSTALLER_IDENTITY
echo "App identity: $MAS_IDENTITY"
echo "Installer identity: $MAS_INSTALLER_IDENTITY"

if [ -z "$MAS_PROFILE" ]; then
	: "${ASC_KEY_ID:?Set ASC_KEY_ID (with ASC_ISSUER_ID/ASC_KEY_PATH) to fetch a profile, or MAS_PROFILE to a .provisionprofile}"
	MAS_PROFILE="$(python3 tools/mas_profile.py "$PWD/../build/macos/PlanetRender360.provisionprofile")"
fi
# Godot's export consumes the custom entitlements file it is given,
# so hand it a sacrificial copy and keep a second one for the
# re-sign below.
ENTITLEMENTS="$(mktemp)"
cp tools/macos_appstore.entitlements "$ENTITLEMENTS"
# Copy the application and team identifiers from the provisioning profile
# into the signed entitlements; App Store Connect rejects TestFlight
# builds (ITMS-90886) when the profile has an application identifier that
# is missing from the app bundle's signature.
PROFILE_PLIST="$(mktemp)"
security cms -D -i "$MAS_PROFILE" -o "$PROFILE_PLIST"
MAS_APP_ID="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.application-identifier' "$PROFILE_PLIST" 2>/dev/null || true)"
MAS_TEAM_ID="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.developer.team-identifier' "$PROFILE_PLIST" 2>/dev/null || true)"
rm -f "$PROFILE_PLIST"
[ -n "$MAS_APP_ID" ] || { echo "::error::Provisioning profile $MAS_PROFILE is missing Entitlements:com.apple.application-identifier"; rm -f "$ENTITLEMENTS"; exit 1; }
/usr/libexec/PlistBuddy -c "Set :com.apple.application-identifier $MAS_APP_ID" "$ENTITLEMENTS" 2>/dev/null \
	|| /usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $MAS_APP_ID" "$ENTITLEMENTS"
if [ -n "$MAS_TEAM_ID" ]; then
	/usr/libexec/PlistBuddy -c "Set :com.apple.developer.team-identifier $MAS_TEAM_ID" "$ENTITLEMENTS" 2>/dev/null \
		|| /usr/libexec/PlistBuddy -c "Add :com.apple.developer.team-identifier string $MAS_TEAM_ID" "$ENTITLEMENTS"
fi
export ENTITLEMENTS
GODOT_ENTITLEMENTS="$(mktemp)"
cp "$ENTITLEMENTS" "$GODOT_ENTITLEMENTS"
export GODOT_ENTITLEMENTS

PRESET_BACKUP="$(mktemp)"
cp export_presets.cfg "$PRESET_BACKUP"
restore_preset() { cp "$PRESET_BACKUP" export_presets.cfg; rm -f "$PRESET_BACKUP"; restore_version; }
cleanup_on_exit() { restore_preset; rm -f "$ENTITLEMENTS" "$GODOT_ENTITLEMENTS"; }
trap cleanup_on_exit EXIT INT TERM
# Only the macOS preset (preset.0) has these keys, so a plain sed is safe.
if [ -n "$VERSION" ]; then
	sed -i '' "/^\[preset.0.options\]/,/^\[preset.1\]/s/^application\/short_version=.*/application\/short_version=\"$VERSION\"/" export_presets.cfg
fi
if [ -n "$BUILD_NUMBER" ]; then
	sed -i '' "/^\[preset.0.options\]/,/^\[preset.1\]/s/^application\/version=.*/application\/version=\"$BUILD_NUMBER\"/" export_presets.cfg
fi
perl -pi -e 's/^display\/high_res=true$/$&\ncodesign\/codesign=3\ncodesign\/identity="$ENV{MAS_IDENTITY}"\ncodesign\/entitlements\/custom_file="$ENV{GODOT_ENTITLEMENTS}"/' export_presets.cfg

rm -rf ../build/macos/PlanetRender360.app
godot --headless --path . --export-release "macOS" ../build/macos/PlanetRender360.app
restore_preset
trap - EXIT INT TERM

APP="$(find ../build/macos -maxdepth 1 -name '*.app' | head -1)"
[ -n "$APP" ] || { echo "::error::No .app exported to ../build/macos"; exit 1; }
# Godot's macOS export writes LSMinimumSystemVersionByArchitecture without
# LSMinimumSystemVersion; App Store Connect rejects the .pkg (90983, 90264)
# unless LSMinimumSystemVersion is present and matches productbuild's
# Distribution <os-version min="..."/>.
MIN_MACOS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersionByArchitecture:arm64' "$APP/Contents/Info.plist" 2>/dev/null || echo 13.0)"
MIN_MACOS="$(echo "$MIN_MACOS" | sed 's/\.00$/.0/')"
/usr/libexec/PlistBuddy -c "Set :LSMinimumSystemVersion $MIN_MACOS" "$APP/Contents/Info.plist" 2>/dev/null \
	|| /usr/libexec/PlistBuddy -c "Add :LSMinimumSystemVersion string $MIN_MACOS" "$APP/Contents/Info.plist"
cp "$MAS_PROFILE" "$APP/Contents/embedded.provisionprofile"
codesign --force --sign "$MAS_IDENTITY" --entitlements "$ENTITLEMENTS" "$APP"
rm -f "$ENTITLEMENTS" "$GODOT_ENTITLEMENTS"
codesign --verify --strict "$APP"
codesign -dvv "$APP" 2>&1 | grep -E "TeamIdentifier|Signature=|Identifier="
codesign -d --entitlements :- "$APP" 2>/dev/null

rm -f "$OUT"
productbuild --component "$APP" /Applications --sign "$MAS_INSTALLER_IDENTITY" "$OUT"
[ -f "$OUT" ] || { echo "productbuild failed: $OUT not written" >&2; exit 1; }
pkgutil --check-signature "$OUT"

MODE=upload
[ "$MAS_UPLOAD" = "0" ] && MODE=build
if [ "$MODE" = "build" ]; then
	echo "Built: $(cd ../build/macos && pwd)/PlanetRender360.pkg (upload skipped)"
	exit 0
fi

: "${ASC_KEY_ID:?Set ASC_KEY_ID to upload the .pkg}"
: "${ASC_ISSUER_ID:?Set ASC_ISSUER_ID to upload the .pkg}"
: "${ASC_KEY_PATH:?Set ASC_KEY_PATH to upload the .pkg}"
SHORT_VERSION="${VERSION:-$(sed -n '/^\[preset.0.options\]/,/^\[preset.1\]/s/^application\/short_version="\(.*\)"$/\1/p' export_presets.cfg | head -1)}"
python3 tools/mas_profile.py --ensure-version "$SHORT_VERSION" >/dev/null
AUTH="--api-key $ASC_KEY_ID --api-issuer $ASC_ISSUER_ID --p8-file-path $ASC_KEY_PATH"
xcrun altool --validate-app "$OUT" $AUTH
xcrun altool --upload-package "$OUT" $AUTH --wait
echo "Uploaded: $(cd ../build/macos && pwd)/PlanetRender360.pkg"
