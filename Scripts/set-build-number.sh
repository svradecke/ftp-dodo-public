#!/bin/sh
# Zählt die Build-Nummer (CFBundleVersion) bei jedem Build um eins hoch und trägt sie in die gebaute App ein.
# Der Zähler steht in .build-number im Projektordner. Die Datei ist nicht im Repository (jeder Build würde sonst
# eine Änderung erzeugen) und liegt außerhalb von .build/, damit ein Aufräumen sie nicht zurücksetzt.
# Fehlt sie, beginnt der Zähler bei der Zahl der Git-Commits; darunter fällt er nie.
# Wird von Xcode als letzte Build-Phase aufgerufen (siehe project.yml).
set -e
cd "${SRCROOT:-$(dirname "$0")/..}"
COUNTER=".build-number"
COMMITS=$(git rev-list --count HEAD 2>/dev/null || echo 0)
LAST=$(cat "$COUNTER" 2>/dev/null || echo 0)
case "$LAST" in ''|*[!0-9]*) LAST=0 ;; esac
if [ "$LAST" -lt "$COMMITS" ]; then LAST=$COMMITS; fi
BUILD=$((LAST + 1))
if [ -n "$TARGET_BUILD_DIR" ] && [ -n "$INFOPLIST_PATH" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" "$TARGET_BUILD_DIR/$INFOPLIST_PATH"
    echo "$BUILD" > "$COUNTER"
    # Hat sich sonst nichts geändert, signiert Xcode nicht neu – die geänderte Info.plist würde die Signatur
    # ungültig machen. Deshalb hier mit derselben Identität neu signieren (Berechtigungen und Optionen bleiben).
    APP="$TARGET_BUILD_DIR/$WRAPPER_NAME"
    if [ "$CODE_SIGNING_ALLOWED" != "NO" ] && codesign -dv "$APP" >/dev/null 2>&1; then
        codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" --preserve-metadata=entitlements,flags "$APP"
    fi
fi
echo "Build-Nummer: $BUILD"
