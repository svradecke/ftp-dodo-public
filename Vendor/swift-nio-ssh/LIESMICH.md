# SwiftNIO SSH (Kopie mit Sicherheitskorrektur)

Kopie von swift-nio-ssh 0.3.7 (Fork, auf dem Citadel aufbaut; Apache License 2.0, `LICENSE.txt`). Der Urheberhinweis
in den Quelldateien („Apple Inc. and the SwiftNIO project authors“) bleibt unverändert erhalten. Änderungen gegenüber
dem Original (Apache 2.0, Abschnitt 4b):

- `Sources/NIOSSH/Keys And Signatures/NIOSSHSignature.swift`: Korrektur aus swift-nio-ssh 0.14.1 übernommen
  (GHSA-998x-vgvp-xwpc, Commit 31cdc3c). Die Stelle ist mit `ftp-dodo:` markiert.
- `Package.swift`: nur der Test zur übernommenen Korrektur wird gebaut (mit `ftp-dodo:` markiert).

Eine eigene Datei `NOTICE` liegt der Kopie nicht bei; das Original enthält in dieser Fassung keine.
