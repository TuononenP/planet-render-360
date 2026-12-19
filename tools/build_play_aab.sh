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
# On a fresh checkout (no gitignored android/ scaffold yet) the build
# template is installed from the export templates first, and the Play
# scaffold settings (R8/symbols, proguard keeps, worker cap; see README)
# are (re)applied — they live only in that scaffold.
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

# A fresh checkout has no android/ scaffold (it is gitignored), and the
# Gradle export refuses to run without it. Install the template from
# the official export templates, then (re)apply the Play scaffold
# settings from README ("Building releases"): R8 minification with
# native debug symbols and the gradle worker cap live only in that
# scaffold. The install run exports to a .apk path, which this AAB
# preset rejects right after installing — so no Gradle build runs
# against the still-unpatched template.
SCAFFOLD_TMP="$(mktemp -d)"
cat > "$SCAFFOLD_TMP/r8.txt" <<'EOF'
            // R8 + full native symbols so the .aab carries BUNDLE-METADATA
            // (mapping + native-debug-symbols) that Play Console picks up
            // automatically; without them Play shows the deobfuscation /
            // debug-symbols warnings on every version code.
            minifyEnabled true
            shrinkResources false
            proguardFiles getDefaultProguardFile('proguard-android-optimize.txt'), 'proguard-rules.pro'
            ndk {
                debugSymbolLevel 'FULL'
            }
EOF
cat > "$SCAFFOLD_TMP/proguard-rules.pro" <<'EOF'
# Baseline keep rules for Godot Gradle builds, mirroring upstream Godot
# PR #123234. The engine reaches Java/Kotlin classes through JNI and
# reflection, so its packages must survive R8 unobfuscated; everything
# else (AndroidX, deps) is still shrunk/obfuscated and lands in the
# mapping file AGP embeds in the .aab for Play Console deobfuscation.
-keep class org.godotengine.** { *; }
-keep class com.godot.** { *; }
-keep class * extends org.godotengine.plugin.GodotPlugin { *; }
-keep class * extends android.app.Activity { *; }
-keep class * extends android.app.Application { *; }
-keep class * extends android.app.Service { *; }
-keepclasseswithmembernames class * {
    native <methods>;
}
-keepattributes Signature
-keepattributes InnerClasses
-keepattributes EnclosingMethod
-dontwarn org.godotengine.**
-dontwarn com.godot.**
EOF

if [ ! -f android/build/build.gradle ]; then
	"$GODOT" --headless --path . --install-android-build-template --export-release "Android" ../build/android/PlanetRender360.apk || true
	[ -f android/build/build.gradle ] || { echo "Android build template install failed (see Godot output above)" >&2; exit 1; }
fi

if ! grep -q "minifyEnabled true" android/build/build.gradle; then
	R8_FILE="$SCAFFOLD_TMP/r8.txt" perl -0777 -pi -e 'BEGIN { open(my $fh, "<", $ENV{R8_FILE}) or die $!; local $/; $main::b = <$fh>; close $fh; } s#^( *release \{\n)( *// Signing and zip-aligning are skipped for prebuilt builds, but\n *// performed for Godot gradle builds\.\n *zipAlignEnabled shouldZipAlign\(\)\n *if \(shouldSign\(\)\) \{\n *signingConfig signingConfigs\.release)#$1$main::b$2#m' android/build/build.gradle
	grep -q "minifyEnabled true" android/build/build.gradle || { echo "Could not apply the R8 settings to android/build/build.gradle (template layout changed? see README, Building releases)" >&2; exit 1; }
fi
if [ ! -f android/build/proguard-rules.pro ]; then
	cp "$SCAFFOLD_TMP/proguard-rules.pro" android/build/proguard-rules.pro
elif ! grep -q "keep class org.godotengine" android/build/proguard-rules.pro; then
	cat "$SCAFFOLD_TMP/proguard-rules.pro" >> android/build/proguard-rules.pro
fi
if ! grep -q "^org.gradle.workers.max=" android/build/gradle.properties; then
	printf '\n# Cap task workers: unbounded parallelism starved watchdogd and\n# kernel-panicked this machine three times (2026-12-18 x2, 2026-12-19).\norg.gradle.workers.max=6\n' >> android/build/gradle.properties
fi
rm -rf "$SCAFFOLD_TMP"

rm -f "$OUT"
"$GODOT" --headless --path . --export-release "Android" "$OUT"
restore_preset
trap - EXIT INT TERM
[ -f "$OUT" ] || { echo "Export failed: $OUT not written" >&2; exit 1; }
echo "Built: $(cd ../build/android && pwd)/PlanetRender360.aab"
