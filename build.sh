#!/bin/zsh
# Builds "Soundmap Stat Tools.app" next to this script.
#
#   ./build.sh             build
#   ./build.sh --install   build, then copy into /Applications (quits a running copy first)
#   ./build.sh --release   build without the widget (works on any Mac) and put a disk image and a zip in dist/ for a GitHub release
#
# Signing: if an "Apple Development" or "Developer ID" certificate is in your keychain, the app is signed with it
# and the desktop widget is included (the widget needs a real certificate). Your team ID is read from the
# certificate; set TEAM_ID=XXXXXXXXXX to override. Without a certificate the app is signed ad hoc, without the widget.
#
# Release builds are signed with the self-signed "Soundmap Stat Tools Release" certificate when it's in your
# keychain (make it once with tools/make_release_cert.sh). Its signature stays the same from one release to the
# next, so people keep their Screen Recording and Accessibility permissions when they update. Without it: ad hoc.
set -e
cd "$(dirname "$0")"
APP="Soundmap Stat Tools.app"
VERSION="1.1.1"
BUILD="$(date +%Y%m%d.%H%M)"
WEXT="$APP/Contents/PlugIns/QuestWidget.appex"
RELEASE=0; [[ "$1" == "--release" ]] && RELEASE=1

IDENTITY=""
if [[ $RELEASE == 0 ]]; then
  IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID/ {print $2; exit}')
fi
if [[ -n "$IDENTITY" && -z "$TEAM_ID" ]]; then
  TEAM_ID=$(security find-certificate -c "$IDENTITY" -p | openssl x509 -noout -subject -nameopt multiline \
            | awk -F' = ' '/organizationalUnitName/ {print $2; exit}')
fi
APP_GROUP=""
[[ -n "$IDENTITY" && -n "$TEAM_ID" ]] && APP_GROUP="$TEAM_ID.soundmaptools"

RELEASE_CERT="Soundmap Stat Tools Release"
RELEASE_ID=""
if [[ $RELEASE == 1 ]]; then
  RELEASE_ID=$(security find-identity -p codesigning 2>/dev/null | grep -F "\"$RELEASE_CERT\"" | awk '{print $2; exit}')
fi

rm -rf "$APP" build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build

# Icon
swift make_icon.swift build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

# Pictures of shiny chips the shiny check compares new chips with
if [[ -d ShinyReferences ]]; then cp -R ShinyReferences "$APP/Contents/Resources/ShinyReferences"; fi

# Languages: English (the text in the code) and Spanish (Resources/es.lproj)
for l in Resources/*.lproj; do [[ -d "$l" ]] && cp -R "$l" "$APP/Contents/Resources/"; done

# Info.plist for the app and the widget (SMTAppGroup tells both where the shared stats file lives)
plist() {   # name, display name, bundle id, executable, package type, extra keys
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>$1</string>
  <key>CFBundleDisplayName</key><string>$2</string>
  <key>CFBundleIdentifier</key><string>$3</string>
  <key>CFBundleExecutable</key><string>$4</string>
  <key>CFBundlePackageType</key><string>$5</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>SMTAppGroup</key><string>$APP_GROUP</string>
$6
</dict></plist>
EOF
}

# App
# polish.swift (UI touches) is optional: compiled only when it's there.
# The app's code lives in Sources/ (one file per part). polish.swift (UI touches) is optional.
SOURCES=(Sources/*.swift); [[ -f polish.swift ]] && SOURCES+=(polish.swift)
swiftc -O -swift-version 5 "${SOURCES[@]}" -o "$APP/Contents/MacOS/SoundMapTools" \
  -framework SwiftUI -framework ScreenCaptureKit -framework Vision -framework WidgetKit
plist "Soundmap Stat Tools" "Soundmap Stat Tools" "local.soundmaptools" "SoundMapTools" "APPL" \
  '  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>es</string></array>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>To read the song playing in Music or Spotify for the now-playing background (only if you switch it on in Settings).</string>' > "$APP/Contents/Info.plist"

if [[ -n "$APP_GROUP" ]]; then
  # Widget extension (needs a real certificate for its app group)
  mkdir -p "$WEXT/Contents/MacOS"
  swiftc -O -swift-version 5 -parse-as-library -application-extension widget.swift -o "$WEXT/Contents/MacOS/QuestWidget" \
    -framework SwiftUI -framework WidgetKit
  plist "QuestWidget" "Soundmap Quests" "local.soundmaptools.widget" "QuestWidget" 'XPC!' \
    '  <key>NSExtension</key><dict>
    <key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string>
  </dict>' > "$WEXT/Contents/Info.plist"
  sed "s/APP_GROUP_PLACEHOLDER/$APP_GROUP/" widget.entitlements > build/widget.entitlements
  sed "s/APP_GROUP_PLACEHOLDER/$APP_GROUP/" app.entitlements > build/app.entitlements
  codesign --force --sign "$IDENTITY" --entitlements build/widget.entitlements "$WEXT"
  codesign --force --sign "$IDENTITY" --entitlements build/app.entitlements "$APP"
  echo "Built $PWD/$APP $VERSION ($BUILD) — signed by $IDENTITY, widget included"
elif [[ -n "$RELEASE_ID" ]]; then
  codesign --force --sign "$RELEASE_ID" "$APP"
  echo "Built $PWD/$APP $VERSION ($BUILD) — signed with \"$RELEASE_CERT\", no widget"
else
  codesign --force --sign - "$APP"
  echo "Built $PWD/$APP $VERSION ($BUILD) — signed ad hoc, no widget"
  [[ $RELEASE == 1 ]] && echo "Note: run tools/make_release_cert.sh once so updates keep their permissions."
fi

# Self-check: re-read the saved game screenshots with this build and compare with the last accepted results,
# so a change that breaks screen reading shows up here rather than in a live run. Never stops the build.
if [[ $RELEASE != 1 ]]; then
  rc=0; out=$("$APP/Contents/MacOS/SoundMapTools" --selfcheck 2>&1) || rc=$?
  echo "$out" | tail -12
  [[ $rc == 3 ]] && echo "⚠︎ Self-check: some screens read differently with this build (above). If that's intended, accept them in Settings → Advanced → Self-check."
fi

if [[ "$1" == "--install" ]]; then
  pkill -x SoundMapTools 2>/dev/null || true
  rm -rf "/Applications/$APP" "/Applications/SoundMap Tools.app"     # (also the copy from before the rename)
  ditto "$APP" "/Applications/$APP"
  echo "Installed /Applications/$APP"
fi

if [[ $RELEASE == 1 ]]; then
  mkdir -p dist
  ZIP="dist/Soundmap-Stat-Tools-$VERSION.zip"
  rm -f "$ZIP"
  ditto -c -k --keepParent "$APP" "$ZIP"
  echo "Release zip: $PWD/$ZIP ($(du -h "$ZIP" | cut -f1))"
  # Disk image with the drag-to-Applications window
  tools/make_dmg.sh "$APP" "dist/Soundmap-Stat-Tools-$VERSION.dmg"
  echo "Attach both to the GitHub release."
fi
