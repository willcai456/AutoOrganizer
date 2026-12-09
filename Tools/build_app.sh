#!/bin/sh
# Build AutoOrganizer.app (release) into ./build. Works with the Command Line Tools; full Xcode is not required.
# Usage: Tools/build_app.sh [--install]   (--install copies it to /Applications)
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product AutoOrganizer
APP=build/AutoOrganizer.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/AutoOrganizer" "$APP/Contents/MacOS/AutoOrganizer"
cp Packaging/Info.plist "$APP/Contents/Info.plist"
[ -f Packaging/AppIcon.icns ] || swift Tools/make_icon.swift Packaging/AppIcon.icns
cp Packaging/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Ad-hoc signature. macOS ties the Accessibility grant to this signature, so after each rebuild
# re-enable AutoOrganizer under System Settings → Privacy & Security → Accessibility.
codesign --force --sign - --identifier com.homeserver.autoorganizer "$APP"
echo "Built $APP"
if [ "${1:-}" = "--install" ]; then
  rm -rf /Applications/AutoOrganizer.app
  cp -R "$APP" /Applications/
  echo "Installed /Applications/AutoOrganizer.app"
fi
