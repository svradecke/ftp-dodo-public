#!/bin/sh
# Kopiert die Lizenztexte der enthaltenen freien Software aus den Paket-Checkouts nach App/Resources/.
# Die Lizenzen verlangen, dass ihr Text der App beiliegt; die App zeigt die Dateien unter Hilfe ▸ Lizenzen.
# Aufruf im Projektordner, nach jedem Versionswechsel eines Pakets (Package.resolved) und nach einem Build,
# der die Pakete geladen hat:
#   Scripts/copy-licenses.sh
# Je Paket entsteht eine Datei Lizenz-<Paket>.txt: die Datei LICENSE, bei Apache-2.0-Paketen gefolgt von NOTICE.
# Kommt ein Paket hinzu oder fällt eines weg: Liste unten, LicensesView (App/Sources/HelpView.swift) und die
# Website anpassen. Swift System steht in Package.resolved, wird auf dem Mac aber nicht ins Programm gebunden.
set -e
cd "$(dirname "$0")/.."
SRC=".build/xcode/SourcePackages/checkouts"
OUT="App/Resources"
[ -d "$SRC" ] || { echo "$SRC fehlt – zuerst einmal mit xcodebuild bauen." >&2; exit 1; }

# Paket-Ordner : Name der Zieldatei : Lizenzdatei im Paket
for entry in \
    "BigInt:BigInt:LICENSE.md" \
    "Citadel:Citadel:LICENSE" \
    "GRDB.swift:GRDB:LICENSE" \
    "Sparkle:Sparkle:LICENSE" \
    "swift-asn1:swift-asn1:LICENSE.txt" \
    "swift-atomics:swift-atomics:LICENSE.txt" \
    "swift-collections:swift-collections:LICENSE.txt" \
    "swift-crypto:swift-crypto:LICENSE.txt" \
    "swift-log:swift-log:LICENSE.txt" \
    "swift-nio:swift-nio:LICENSE.txt" \
    "swift-nio-ssh:swift-nio-ssh:LICENSE.txt"
do
    dir=${entry%%:*}; rest=${entry#*:}; name=${rest%%:*}; file=${rest#*:}
    # Citadel und swift-nio-ssh liegen als Kopien mit Korrektur im Projekt (Vendor/), alle anderen im Checkout.
    base="$SRC/$dir"; [ "$dir" = "Citadel" ] && base="Vendor/Citadel"; [ "$dir" = "swift-nio-ssh" ] && base="Vendor/swift-nio-ssh"
    [ -f "$base/$file" ] || { echo "$base/$file fehlt." >&2; exit 1; }
    target="$OUT/Lizenz-$name.txt"
    cat "$base/$file" > "$target"
    if [ -f "$SRC/$dir/NOTICE.txt" ]; then
        printf '\n\n=============================== NOTICE ===============================\n\n' >> "$target"
        cat "$SRC/$dir/NOTICE.txt" >> "$target"
    fi
done

# Citadel enthält bcrypt und Blowfish aus OpenBSD; deren Hinweise stehen nur in den Quelldateien.
{
    printf '\n\n============ Enthaltener Code / included code: bcrypt, Blowfish (OpenBSD) ============\n'
    for f in bcrypt.c bcrypt-kdf.c blf.c; do
        src="Vendor/Citadel/Sources/CCitadelBcrypt/$f"
        [ -f "$src" ] || { echo "$src fehlt." >&2; exit 1; }
        printf '\n%s:\n\n' "$f"
        # alle Kommentarblöcke, die einen Urheberhinweis tragen
        /usr/bin/awk '
            /\/\*/ { block = ""; inside = 1 }
            inside { block = block $0 "\n" }
            /\*\// { if (inside && block ~ /Copyright/) printf "%s", block; inside = 0 }
        ' "$src"
    done
} >> "$OUT/Lizenz-Citadel.txt"

ls -1 "$OUT"/Lizenz-*.txt
