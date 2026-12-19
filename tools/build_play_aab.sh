#!/bin/sh
# Export the Godot Android app as a signed release .aab for Google Play
# in ../build/android/. Unlike build_android.sh (sideload .apk), this
# keeps the committed preset's Gradle/AAB mode, which Play requires.
# Signing:
#   ANDROID_KEYSTORE_PATH   upload keystore (default:
#                           ~/.local/share/planet-render-360/upload.keystore)
#   ANDROID_KEYSTORE_PASSWORD  keystore password (default: read from
#                           ~/.local/share/planet-render-360/keystore-password.txt)
#   ANDROID_KEY_ALIAS       key alias (default: upload)
#   VERSION, BUILD_NUMBER   override the preset's version/name / version/code
# Secrets are injected into the export preset for the export only, then
# the committed (blank) preset is restored. Never commit a keystore or
# its password; back both up somewhere safe — losing them means asking
# Google to reset the upload key.
set -e
cd "$(dirname "$0")/.."

OUT=../build/android/PlanetRender360.aab
KEYSTORE_PATH="${ANDROID_KEYSTORE_PATH:-$HOME/.local/share/planet-render-360/upload.keystore}"
if [ -z "$ANDROID_KEYSTORE_PASSWORD" ]; then
	ANDROID_KEYSTORE_PASSWORD="$(cat "$HOME/.local/share/planet-render-360/keystore-password.txt")"
fi
export ANDROID_KEYSTORE_PATH="$KEYSTORE_PATH"
export ANDROID_KEYSTORE_PASSWORD
export ANDROID_KEYSTORE_USER="${ANDROID_KEYSTORE_USER:-${ANDROID_KEY_ALIAS:-upload}}"
[ -f "$KEYSTORE_PATH" ] || { echo "Keystore not found: $KEYSTORE_PATH" >&2; exit 1; }

. tools/version_stamp.sh
stamp_version

PRESET_BACKUP="$(mktemp)"
cp export_presets.cfg "$PRESET_BACKUP"
restore_preset() { cp "$PRESET_BACKUP" export_presets.cfg; rm -f "$PRESET_BACKUP"; restore_version; }
trap restore_preset EXIT INT TERM

# Only the Android preset (preset.1) has these keys. perl edits work the
# same under BSD and GNU userlands, unlike `sed -i`.
if [ -n "$VERSION" ]; then
	VERSION="$VERSION" perl -pi -e 'BEGIN { $in = 0 } $in = 1 if /^\[preset\.1\.options\]/; $in = 0 if /^\[preset\.2\]/; $_ = "version/name=\"$ENV{VERSION}\"\n" if $in && /^version\/name=/' export_presets.cfg
fi
if [ -n "$BUILD_NUMBER" ]; then
	BUILD_NUMBER="$BUILD_NUMBER" perl -pi -e 'BEGIN { $in = 0 } $in = 1 if /^\[preset\.1\.options\]/; $in = 0 if /^\[preset\.2\]/; $_ = "version/code=$ENV{BUILD_NUMBER}\n" if $in && /^version\/code=/' export_presets.cfg
fi
perl -pi -e 's/^\[preset\.1\.options\]$/$&\nkeystore\/release="$ENV{ANDROID_KEYSTORE_PATH}"\nkeystore\/release_user="$ENV{ANDROID_KEYSTORE_USER}"\nkeystore\/release_password="$ENV{ANDROID_KEYSTORE_PASSWORD}"/' export_presets.cfg

# Godot launches go through the no-activate wrapper when present, so a
# local run never steals focus; CI without it falls back to plain godot.
if [ -x tools/godot_bg.sh ]; then GODOT=tools/godot_bg.sh; else GODOT="${GODOT:-godot}"; fi

mkdir -p ../build/android
rm -f "$OUT"
"$GODOT" --headless --path . --export-release "Android" "$OUT"
restore_preset
trap - EXIT INT TERM
[ -f "$OUT" ] || { echo "Export failed: $OUT not written" >&2; exit 1; }
echo "Built: $(cd ../build/android && pwd)/PlanetRender360.aab"
