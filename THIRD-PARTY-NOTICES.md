# Software Dritter / Third-party software

Der eigene Code von ftp-dodo steht unter der MIT-Lizenz (`LICENSE`). ftp-dodo enthält und benutzt die folgende freie
Software; für sie gelten deren eigene Lizenzen, die im Wortlaut in `App/Resources/Lizenz-<Paket>.txt` liegen (in der App:
Hilfe ▸ Lizenzen). Stand der Versionen: `Package.resolved`.

ftp-dodo's own code is licensed under the MIT License (`LICENSE`). It includes and uses the free software below; each
package keeps its own license, reproduced in full in `App/Resources/Lizenz-<package>.txt` (in the app: Help ▸ Licenses).

| Paket / Package | Lizenz / License | Urheber / Copyright | Wo / Where |
|---|---|---|---|
| [Citadel](https://github.com/orlandos-nl/Citadel) 0.12.1 (mit bcrypt/Blowfish aus OpenBSD) | MIT (bcrypt/Blowfish: BSD-Hinweise in den Quelldateien) | Orlandos | Kopie mit einer Korrektur: `Vendor/Citadel` (siehe `LIESMICH.md`) |
| [SwiftNIO SSH](https://github.com/apple/swift-nio-ssh) 0.3.7 (Fork von Citadel) | Apache 2.0 | Apple Inc. and the SwiftNIO project authors | Kopie mit Sicherheitskorrektur: `Vendor/swift-nio-ssh` (siehe `LIESMICH.md`) |
| [GRDB](https://github.com/groue/GRDB.swift) 7.12.0 | MIT | Gwendal Roué | Swift Package |
| [Sparkle](https://github.com/sparkle-project/Sparkle) 2.10.1 | MIT (mit Hinweisen zu enthaltenem Code anderer Urheber) | Andy Matuschak u. a. | Swift Package |
| [BigInt](https://github.com/attaswift/BigInt) 5.7.0 | MIT | Károly Lőrentey | Swift Package |
| [SwiftNIO](https://github.com/apple/swift-nio) 2.105.0 | Apache 2.0 + NOTICE | Apple Inc. and the SwiftNIO project authors | Swift Package |
| [Swift Crypto](https://github.com/apple/swift-crypto) 3.15.1 (mit BoringSSL) | Apache 2.0 + NOTICE | Apple Inc. and the SwiftNIO project authors | Swift Package |
| [Swift ASN.1](https://github.com/apple/swift-asn1) 1.7.4 | Apache 2.0 + NOTICE | Apple Inc. and the SwiftNIO project authors | Swift Package |
| [Swift Log](https://github.com/apple/swift-log) 1.17.2 | Apache 2.0 + NOTICE | Apple Inc. and the SwiftNIO project authors | Swift Package |
| [Swift Atomics](https://github.com/apple/swift-atomics) 1.3.1 | Apache 2.0 | Apple Inc. and the Swift project authors | Swift Package |
| [Swift Collections](https://github.com/apple/swift-collections) 1.7.6 | Apache 2.0 | Apple Inc. and the Swift project authors | Swift Package |
| [Swift System](https://github.com/apple/swift-system) 1.9.0 | Apache 2.0 | Apple Inc. | steht in `Package.resolved`, wird auf dem Mac nicht ins Programm gebunden / not linked on macOS |

Eingebundene Kopien (`Vendor/`) behalten ihre Lizenzdatei und ihre Urheberhinweise; Änderungen sind in der jeweiligen
`LIESMICH.md` und in den Quelldateien (Markierung `ftp-dodo:`) vermerkt. Die Lizenzdateien werden mit
`Scripts/copy-licenses.sh` aus den Paketen kopiert.
