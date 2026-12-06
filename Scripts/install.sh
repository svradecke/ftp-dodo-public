#!/bin/sh
# Baut die Release-Version und legt sie nach /Applications/ftp-dodo.app.
# Aufruf im Projektordner:  Scripts/install.sh
# Eine schon gebaute App installieren (z. B. die beglaubigte aus Scripts/release.sh), ohne neu zu bauen:
#   Scripts/install.sh .build/dist/ftp-dodo.app
#
# Wichtig ist der Schluss: Wird die App an derselben Stelle nur ersetzt, zeigt macOS weiter das zwischengespeicherte
# (leere) Symbol. Erst ein neues Änderungsdatum und die erneute Anmeldung bei den Launch Services holen das echte Icon.
set -e
cd "$(dirname "$0")/.."
TARGET="/Applications/ftp-dodo.app"
BUILT=".build/xcode/Build/Products/Release/ftp-dodo.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

if [ -n "$1" ]; then
    BUILT="$1"
    [ -d "$BUILT" ] || { echo "$BUILT fehlt." >&2; exit 1; }
else
    xcodebuild -project ftp-dodo.xcodeproj -scheme ftp-dodo -configuration Release -derivedDataPath .build/xcode build \
        | grep -E "error:|warning: unre|BUILD |^Build-Nummer" || true
    [ -d "$BUILT" ] || { echo "Build fehlgeschlagen: $BUILT fehlt." >&2; exit 1; }
fi
codesign --verify --deep --strict "$BUILT"

if pgrep -x ftp-dodo >/dev/null; then
    echo "ftp-dodo läuft noch – bitte beenden und das Skript erneut starten." >&2
    exit 1
fi

rm -rf "$TARGET"
ditto "$BUILT" "$TARGET"
touch "$TARGET"
"$LSREGISTER" -f "$TARGET"

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$TARGET/Contents/Info.plist")
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$TARGET/Contents/Info.plist")
codesign --verify --deep --strict "$TARGET"
echo "Installiert: $TARGET – Version $VERSION (Build $BUILD), $(lipo -archs "$TARGET/Contents/MacOS/ftp-dodo")"
