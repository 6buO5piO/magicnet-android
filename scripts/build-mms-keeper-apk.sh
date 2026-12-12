#!/usr/bin/env bash
# MagicNet MMS keeper APK: a minimal companion app that holds the cellular
# MMS PDN alive with a permanent ConnectivityManager request, so MagicNet's
# android_network_tcp: "mms" binding can reach that network. Dependency-free
# build on the installed, version-pinned Android SDK (same pattern as the
# network probe APK).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
prepare=0
if [[ "${1:-}" == --prepare-sdk ]]; then
    prepare=1
    shift
fi
[[ "$#" == 1 ]] || { echo 'Usage: build-mms-keeper-apk.sh [--prepare-sdk] output.apk' >&2; exit 64; }
SDK="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-/usr/local/lib/android/sdk}}"
if [[ "$prepare" == 1 ]]; then
    manager="$SDK/cmdline-tools/latest/bin/sdkmanager"
    [[ -x "$manager" ]] || { echo 'Android command-line tools are missing from the configured SDK' >&2; exit 1; }
    timeout --kill-after=5s 180s "$manager" --sdk_root="$SDK" 'platforms;android-35' 'build-tools;35.0.0'
fi
TOOLS="$SDK/build-tools/35.0.0"
ANDROID_JAR="$SDK/platforms/android-35/android.jar"
OUT="${1:?Usage: build-mms-keeper-apk.sh output.apk}"
for tool in aapt2 d8 zipalign apksigner; do
    test -x "$TOOLS/$tool" || { echo "missing Android build tool: $tool" >&2; exit 1; }
done
test -f "$ANDROID_JAR"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/classes" "$WORK/dex" "$(dirname "$OUT")"
# Manifest-only APK: no resources, no app compatibility library needed.
"$TOOLS/aapt2" link -I "$ANDROID_JAR" --manifest "$ROOT"/tests/android-mms-keeper/AndroidManifest.xml \
    --min-sdk-version 26 --target-sdk-version 35 \
    -o "$WORK/base.apk"
javac -encoding UTF-8 -source 8 -target 8 -classpath "$ANDROID_JAR" \
    -d "$WORK/classes" "$ROOT"/tests/android-mms-keeper/src/best/lmm/magicnet/keeper/*.java
"$TOOLS/d8" --release --min-api 26 --lib "$ANDROID_JAR" --output "$WORK/dex" \
    "$WORK"/classes/best/lmm/magicnet/keeper/*.class
(cd "$WORK/dex" && zip -q "$WORK/base.apk" classes.dex)
"$TOOLS/zipalign" -f 4 "$WORK/base.apk" "$WORK/aligned.apk"
# Disposable test-only identity; never the module's production signing key.
keytool -genkeypair -keystore "$WORK/keeper.p12" -storetype PKCS12 -alias keeper \
    -storepass keeper-only -keypass keeper-only -keyalg RSA -keysize 2048 -validity 2 \
    -dname 'CN=MagicNet MMS Keeper' >/dev/null 2>&1
"$TOOLS/apksigner" sign --ks "$WORK/keeper.p12" --ks-key-alias keeper \
    --ks-pass pass:keeper-only --out "$OUT" "$WORK/aligned.apk"
"$TOOLS/apksigner" verify "$OUT"
echo 'Built MagicNet MMS keeper APK'

# Assemble the companion Magisk module: the keeper ships as a system priv-app
# overlay, so flashing the module installs it silently (no pm install, no
# WebUI onboarding). Its BOOT_COMPLETED receiver starts it at boot, and the
# module service starts it again explicitly: an app in the stopped state never
# receives the boot broadcast.
MODULE_ZIP="${MODULE_ZIP:-${OUT%.apk}-module.zip}"
mkdir -p "$WORK/module/system/priv-app/MagicNetKeeper"
cp "$OUT" "$WORK/module/system/priv-app/MagicNetKeeper/MagicNetKeeper.apk"
cp "$ROOT/tests/android-mms-keeper/service.sh" "$WORK/module/service.sh"
chmod 755 "$WORK/module/service.sh"
cat > "$WORK/module/module.prop" <<'PROP'
id=MagicNetKeeper
name=MagicNet MMS Keeper
version=v1.1
versionCode=2
author=MagicNet
description=Holds the cellular MMS PDN alive (NET_CAPABILITY_MMS request) so MagicNet's android_network_tcp: "mms" binding can reach that network. Installs the keeper as a system priv-app overlay; the service is started at every boot.
PROP
(cd "$WORK/module" && zip -q -r "$MODULE_ZIP" .)
echo "Built companion Magisk module: $MODULE_ZIP"
