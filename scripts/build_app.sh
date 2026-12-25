#!/bin/sh
# Builds dist/Magnétoscope SECAM.app (Intel and Apple Silicon) and a zip of it. Needs Xcode.
set -e
cd "$(dirname "$0")/.."
swift build -c release --arch arm64 --arch x86_64
app="dist/Magnétoscope SECAM.app"
rm -rf dist
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/SecamRecorder" "$app/Contents/MacOS/"
cp Resources/Info.plist "$app/Contents/"
cp -R Resources/AppIcon.icns Resources/Television "$app/Contents/Resources/"
codesign --force --sign - "$app"
ditto -c -k --keepParent "$app" dist/MagnetoscopeSECAM.zip
