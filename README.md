# ftp-dodo

Nativer Dateiübertragungs-Client für macOS (SwiftUI + AppKit): links lokale Dateien, rechts der Server, darunter die
Transfer-Warteschlange. Jede Übertragung wird nach dem Senden kontrolliert, bevor sie als erledigt gilt.

*English: ftp-dodo is a native file transfer client for macOS (SFTP, FTP, FTPS, WebDAV, S3) with a transfer queue,
checksum verification, synchronization with preview, a command-line tool and an optional MCP interface for AI apps.
It is free and open source under the MIT license.*

Website, Download (von Apple beglaubigte App), Hilfe und Datenschutz: <https://fu-sion.info/ftp-dodo/>
(English: <https://fu-sion.info/ftp-dodo/en/>)

## Funktionen

- Protokolle: SFTP (eingebaut und über das System-SSH), FTP, FTPS, WebDAV/Nextcloud, S3/Backblaze B2
- Warteschlange mit Prioritäten, Pause und Fortsetzen; Prüfsummen-Kontrolle nach der Übertragung
- Synchronisation mit Vorschau und Konfliktbehandlung
- Kommandozeile `dodo` für Skripte (nutzt dieselben Bookmarks und denselben Schlüsselbund wie die App)
- MCP-Schnittstelle für KI-Programme (`dodo mcp`): ausgeschaltet, je Bookmark freizugeben, ohne Löschen
- Passwörter liegen nur im macOS-Schlüsselbund; keine Registrierung, keine Werbung, keine Nutzungsstatistik

## Voraussetzungen

- macOS 14 oder neuer, Xcode 16 oder neuer; die App wird nur für Apple Silicon (arm64) gebaut
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`) – nur nötig, wenn `project.yml` geändert wird

## Bauen

```bash
xcodegen generate            # erzeugt ftp-dodo.xcodeproj aus project.yml (liegt bereits im Repository)
open ftp-dodo.xcodeproj      # in Xcode: Schema „ftp-dodo“, ⌘R
```

Oder ohne Xcode-Oberfläche:

```bash
xcodebuild -project ftp-dodo.xcodeproj -scheme ftp-dodo -configuration Debug -derivedDataPath .build/xcode build
open .build/xcode/Build/Products/Debug/ftp-dodo.app
```

Die Bausteine (Swift Package `DodoKit`) liegen in `Sources/`: `DodoCore` (Modelle, Datenbank, Schlüsselbund),
`DodoConnect` (Protokolle), `DodoTransfer` (Warteschlange), `DodoSync`, `DodoMCP` und `dodo` (Kommandozeile); die App
selbst in `App/Sources/`.

## Tests

```bash
swift test
```

Die Unit-Tests brauchen kein Netzwerk. Die Integrationstests gegen lokale Testserver (nur `127.0.0.1`, Wegwerf-Ordner
unter `.build/`) starten mit `Scripts/local-sftp-server.sh start` (SFTP) und `Scripts/test-servers.sh start` (FTP, FTPS,
WebDAV, S3); ihre Umgebungsvariablen stehen in den Tests unter `Tests/DodoIntegrationTests/`. Danach beide mit `stop`
beenden. Das Testkonto `dodo` / `dodo-test` gehört nur zu diesen lokalen Servern.

## Lizenz

Der eigene Code von ftp-dodo steht unter der **MIT-Lizenz** (siehe [LICENSE](LICENSE), © 2026 Stephan van Radecke).
Nutzung, Änderung und Weitergabe sind nach dieser Lizenz erlaubt.

## Software Dritter

ftp-dodo enthält freie Software (MIT, Apache 2.0, BSD): Citadel, SwiftNIO SSH, GRDB, Sparkle, BigInt, SwiftNIO,
Swift Crypto, Swift ASN.1, Swift Log, Swift Atomics, Swift Collections. Übersicht mit Versionen und Urhebern:
[THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md); die Lizenztexte im Wortlaut liegen in `App/Resources/Lizenz-*.txt`.
Citadel und SwiftNIO SSH liegen als Kopien mit Korrektur in `Vendor/` (siehe die `LIESMICH.md` dort).
