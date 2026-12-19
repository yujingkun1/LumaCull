#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
xcodegen generate
mkdir -p build/Payload
xcodebuild -quiet -project LumaCullMobile.xcodeproj -scheme LumaCullMobile -configuration Release -destination 'generic/platform=iOS' -derivedDataPath build/device CODE_SIGNING_ALLOWED=NO build
app="build/device/Build/Products/Release-iphoneos/LumaCullMobile.app"
test -s "$app/web/app.js"
ditto "$app" build/Payload/LumaCullMobile.app
ditto -c -k --keepParent build/Payload build/LumaCull-unsigned.ipa
mkdir -p build/native/ios
ditto LumaCullMobile.xcodeproj build/native/ios/LumaCullMobile.xcodeproj
ditto App build/native/ios/App
ditto ../web build/native/web
cp project.yml build.sh build/native/ios/
cp README.md build/native/
cp build/LumaCull-unsigned.ipa build/native/
ditto -c -k --keepParent build/native build/LumaCull-iOS.zip
