#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p dist .build
stage=$(mktemp -d "$PWD/.build/package.XXXXXX")
app="$stage/LumaCull.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/Info.plist "$app/Contents/"
cp -R Resources/{LumaCull.icns,Looks.json,AI} "$app/Contents/Resources/"
cp -R mobile/web "$app/Contents/Resources/web"
if [ -f README.md ]; then cp README.md "$app/Contents/Resources/"; fi
plutil -lint "$app/Contents/Info.plist"
sources=()
while IFS= read -r -d '' file; do sources+=("$file"); done < <(find Sources/LumaCull -name '*.swift' -print0)
sdk="${SDKROOT:-$(xcrun --show-sdk-path)}"
archs="${ARCHS:-arm64 x86_64}"
parts=()
for arch in $archs; do
    echo "Compiling LumaCull for $arch"
    targetSDK="$sdk"
    if [ "$arch" = x86_64 ] && [ -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk ]; then
        targetSDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
    fi
    binary="$stage/$arch"
    xcrun swiftc -module-name LumaCull -swift-version 5 -parse-as-library -sdk "$targetSDK" \
        -O -whole-module-optimization -num-threads 5 -target "$arch-apple-macosx15.0" \
        -Xlinker -dead_strip "${sources[@]}" -o "$binary"
    parts+=("$binary")
done
lipo -create "${parts[@]}" -output "$app/Contents/MacOS/LumaCull"
strip -x "$app/Contents/MacOS/LumaCull"
codesign --force --sign "${MAC_SIGN_IDENTITY:--}" --timestamp=none "$app"
codesign --verify --deep --strict --verbose=2 "$app"
lipo -info "$app/Contents/MacOS/LumaCull"
ditto -c -k --keepParent "$app" "$stage/LumaCull-macOS.zip"
if [ -d dist/LumaCull.app ]; then mv dist/LumaCull.app "$stage/previous.app"; fi
mv "$app" dist/
mv "$stage/LumaCull-macOS.zip" dist/
echo "Packaged dist/LumaCull.app and dist/LumaCull-macOS.zip"
