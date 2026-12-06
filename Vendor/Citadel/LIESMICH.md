# Citadel (Kopie mit Korrektur)

Unveränderte Kopie von [Citadel](https://github.com/orlandos-nl/Citadel) 0.12.1 (MIT-Lizenz, `LICENSE`), bis auf eine
Stelle:

- `Sources/Citadel/SFTP/Client/SFTPClient.swift`, `listDirectory(atPath:)`: Das Ordner-Handle wird nach dem Lesen
  geschlossen (`SSH_FXP_CLOSE`). Das Original lässt es offen; jede Auflistung verbrauchte so ein Handle auf dem
  Server, und nach einigen hundert Auflistungen lehnte der Server jede weitere Anfrage der Sitzung ab („Failure“) –
  auch Uploads (aufgefallen am 19.11.2026). Die Stelle ist mit `ftp-dodo:` markiert.

Zweite Abweichung: `Package.swift` bindet swift-nio-ssh als korrigierte Kopie aus `../swift-nio-ssh` ein
(Sicherheitskorrektur, siehe dortige `LIESMICH.md`).

Nicht übernommen: Beispielprogramm, Tests und Docker-Datei des Pakets.

Wenn Citadel den Fehler selbst behebt: in `Package.swift` des Projekts wieder auf das Paket aus dem Netz umstellen,
diesen Ordner löschen und in `Scripts/copy-licenses.sh` den Pfad zurückstellen. Der Test
`SFTPIntegrationTests.testManyListingsDoNotExhaustTheSession` zeigt, ob die Korrektur noch nötig ist (Testserver mit
kleiner Handle-Grenze starten, siehe `README.md`).
