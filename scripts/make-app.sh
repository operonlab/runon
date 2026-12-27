#!/bin/bash
# Build and sign Runon.app, and with a version pack it as a disk image.
#
#   scripts/make-app.sh             ->  dist/Runon.app
#   scripts/make-app.sh <version>   ->  dist/Runon.app, dist/Runon-<version>.dmg and its .sha256
#
# macOS ties the Microphone and Accessibility grants to the bundle id and the signing certificate, not to
# one build. Every release is signed with the same certificate, so a user grants once and updates keep it.
# To build your own copy, set RUNON_SIGN_IDENTITY to a certificate of yours, or to "-" for an ad-hoc
# signature (macOS then asks again after every build).
set -u
fail() { echo "make-app: $*" >&2; exit 1; }

source "$(dirname "$0")/env.sh" || fail "cannot read env.sh"
VER=${1:-0.0.0}
IDENTITY=${RUNON_SIGN_IDENTITY:-Runon Release}
BUNDLE_ID=com.operonlab.runon
APP=dist/Runon.app
case "$VER" in [0-9]*.[0-9]*.[0-9]*) ;; *) fail "version must look like 0.1.0" ;; esac

swift build -c release -j 4 --disable-sandbox --cache-path .build/cache --product Runon || fail "build failed"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" || fail "cannot create $APP"
cp .build/release/Runon "$APP/Contents/MacOS/Runon" || fail "no executable"
# The symbol table names the folders of the machine it was built on.
strip -S -x "$APP/Contents/MacOS/Runon" || fail "strip failed"
cp assets/icon/AppIcon.icns assets/icon/menu-36.png LICENSE "$APP/Contents/Resources/" || fail "no icon or license"
scripts/localize.sh "$APP/Contents/Resources" || fail "cannot compile the translations"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hant</string><string>ja</string><string>ko</string></array>
<key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
<key>CFBundleExecutable</key><string>Runon</string>
<key>CFBundleName</key><string>Runon</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VER</string>
<key>CFBundleVersion</key><string>$VER</string>
<key>LSMinimumSystemVersion</key><string>27.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
<key>LSUIElement</key><true/>
<key>NSMicrophoneUsageDescription</key><string>Runon listens after you press its shortcut and turns what you say into text on this Mac.</string>
<key>NSSpeechRecognitionUsageDescription</key><string>Runon uses Apple speech recognition on this Mac to turn what you say into text.</string>
</dict></plist>
PLIST
codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID" "$APP" || fail "signing with \"$IDENTITY\" failed"
codesign --verify --strict "$APP" || fail "the signature does not verify"
if [ "$IDENTITY" != - ]; then
  # A requirement that pins one build instead of the certificate would not carry grants over.
  req=$(codesign -d -r- "$APP" 2>&1)
  case "$req" in
    *"identifier \"$BUNDLE_ID\""*"certificate "*) ;;
    *) fail "unexpected designated requirement: $req" ;;
  esac
fi
echo "built $APP"
[ $# -ge 1 ] || exit 0

DMG=dist/Runon-$VER.dmg
STAGE=$(mktemp -d .build/dmg.XXXXXX) || fail "no staging folder"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Runon.app" && ln -s /Applications "$STAGE/Applications" || fail "cannot fill the disk image"
rm -f "$DMG"
hdiutil create -quiet -volname "Runon $VER" -srcfolder "$STAGE" -fs APFS -format ULMO "$DMG" || fail "hdiutil failed"
codesign --sign "$IDENTITY" "$DMG" || fail "cannot sign $DMG"
hdiutil verify -quiet "$DMG" || fail "$DMG does not verify"
shasum -a 256 "$DMG" | awk '{print $1}' > "$DMG.sha256"
echo "built $DMG  sha256 $(cat "$DMG.sha256")"
