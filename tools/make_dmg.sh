#!/bin/zsh
# Makes the installer disk image: the app and an Applications shortcut side by side on the
# Soundmap Stat Tools background, so people drag the app into Applications.
#
#   tools/make_dmg.sh "Soundmap Stat Tools.app" dist/Soundmap-Stat-Tools-1.0.0.dmg
#
# Uses Finder (through AppleScript) to lay out the window, so macOS may ask once to let your
# terminal control Finder. Needs Pillow for the background (pip3 install pillow).
set -e
APP="$1"; OUT="$2"
VOL="Soundmap Stat Tools"
NAME="$(basename "$APP")"
HERE="$(cd "$(dirname "$0")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Background, at normal and Retina sizes in one file
python3 "$HERE/dmg_background.py" "$TMP" >/dev/null
tiffutil -cathidpicheck "$TMP/bg.png" "$TMP/bg@2x.png" -out "$TMP/bg.tiff" 2>/dev/null

# What goes on the disk
mkdir -p "$TMP/stage/.background"
ditto "$APP" "$TMP/stage/$NAME"
ln -s /Applications "$TMP/stage/Applications"
cp "$TMP/bg.tiff" "$TMP/stage/.background/bg.tiff"

# A writable image to lay out, then a compressed read-only copy of it
[[ -d "/Volumes/$VOL" ]] && hdiutil detach "/Volumes/$VOL" -quiet -force
hdiutil create -quiet -srcfolder "$TMP/stage" -volname "$VOL" -fs HFS+ -format UDRW -ov "$TMP/rw.dmg"
DEV=$(hdiutil attach -readwrite -noverify -noautoopen "$TMP/rw.dmg" | awk '/Apple_HFS/ {print $1}')

osascript <<EOF
tell application "Finder"
  tell disk "$VOL"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 860, 552}
    set opts to the icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 112
    set text size of opts to 13
    set background picture of opts to file ".background:bg.tiff"
    set position of item "$NAME" of container window to {165, 190}
    set position of item "Applications" of container window to {495, 190}
    close
    open
    update without registering applications
    delay 1
    close
  end tell
end tell
EOF

# Show the app icon on the mounted disk. Copied in after Finder's layout pass: copied in earlier, it went missing.
# SetFile comes with the Xcode command line tools.
ICNS="$APP/Contents/Resources/AppIcon.icns"
if [[ -f "$ICNS" ]] && command -v SetFile >/dev/null; then
  cp "$ICNS" "/Volumes/$VOL/.VolumeIcon.icns"
  SetFile -a C "/Volumes/$VOL"
fi

chmod -Rf go-w "/Volumes/$VOL" 2>/dev/null || true
sync
hdiutil detach "$DEV" -quiet
mkdir -p "$(dirname "$OUT")"
hdiutil convert "$TMP/rw.dmg" -quiet -format UDZO -imagekey zlib-level=9 -ov -o "$OUT"
echo "Disk image: $OUT ($(du -h "$OUT" | cut -f1))"
