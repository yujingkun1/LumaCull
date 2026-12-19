#!/bin/bash
# Sign verified CI artifacts locally. The signing identity never enters the checkout.
set -euo pipefail
umask 077
: "${APKSIGNER_JAR:?Set APKSIGNER_JAR to the Android SDK build-tools lib/apksigner.jar}"
sourceAPK="${1:?Pass the unsigned APK}"
targetAPK="${2:?Pass a new output path}"
store="${LUMACULL_SIGNING_HOME:-$HOME/Library/Application Support/LumaCullDeveloper/Android}"
[ -f "$sourceAPK" ] && [ ! -e "$targetAPK" ] || { echo "Check input or choose a new output path"; exit 1; }
mkdir -p "$store"
if [ ! -e "$store/app.p12" ] && [ ! -e "$store/keypass" ]; then
    ( set -o noclobber; openssl rand -hex 32 >"$store/keypass" )
    keytool -genkeypair -alias lumacull -keyalg RSA -keysize 3072 -validity 10000 \
        -storetype PKCS12 -keystore "$store/app.p12" -storepass:file "$store/keypass" \
        -dname "CN=LumaCull Android,O=LumaCull"
fi
java -jar "$APKSIGNER_JAR" sign --ks "$store/app.p12" --ks-key-alias lumacull \
    --ks-pass "file:$store/keypass" --v4-signing-enabled false --out "$targetAPK" "$sourceAPK"
java -jar "$APKSIGNER_JAR" verify --verbose "$targetAPK"
