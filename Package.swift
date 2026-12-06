// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "DodoKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DodoCore", targets: ["DodoCore"]),
        .library(name: "DodoConnect", targets: ["DodoConnect"]),
        .library(name: "DodoTransfer", targets: ["DodoTransfer"]),
        .library(name: "DodoSync", targets: ["DodoSync"]),
        .library(name: "DodoMCP", targets: ["DodoMCP"]),
        .executable(name: "dodo", targets: ["dodo"]),
    ],
    dependencies: [
        // Kopie von Citadel 0.12.1 mit einer Korrektur (Ordner-Handles schließen), siehe Vendor/Citadel/LIESMICH.md.
        .package(path: "Vendor/Citadel"),
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.12.0"),
        // Citadel baut auf diesem NIOSSH-Fork auf; wir brauchen ihn direkt für die Host-Key-Prüfung.
        // Kopie von 0.3.7 mit einer Sicherheitskorrektur, siehe Vendor/swift-nio-ssh/LIESMICH.md.
        .package(path: "Vendor/swift-nio-ssh"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.80.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.5.0"),
    ],
    targets: [
        // Modelle, Pfadlogik, Persistenz, Schlüsselbund, Known Hosts – keine Netzwerk- oder UI-Abhängigkeit.
        .target(name: "DodoCore", dependencies: [.product(name: "GRDB", package: "GRDB.swift")]),
        // Verbindungslogik: Protokoll-Abstraktion + SFTP-Implementierung.
        .target(name: "DodoConnect", dependencies: [
            "DodoCore",
            .product(name: "Citadel", package: "Citadel"),
            .product(name: "NIOSSH", package: "swift-nio-ssh"),
            .product(name: "NIOCore", package: "swift-nio"),
            .product(name: "NIOPosix", package: "swift-nio"),
            .product(name: "Logging", package: "swift-log"),
        ]),
        // Transfer-Engine: Warteschlange, Prioritäten, Resume.
        .target(name: "DodoTransfer", dependencies: ["DodoCore", "DodoConnect"]),
        // Synchronisation: Vergleich, Plan, Konfliktlösung.
        .target(name: "DodoSync", dependencies: ["DodoCore", "DodoConnect", "DodoTransfer"]),
        // MCP-Schnittstelle: Befehle für KI-Programme, mit Freigabe je Bookmark.
        .target(name: "DodoMCP", dependencies: ["DodoCore", "DodoConnect", "DodoTransfer", "DodoSync"]),
        // Kommandozeile für Skripte: nutzt dieselben Bookmarks und denselben Schlüsselbund wie die App.
        .executableTarget(name: "dodo", dependencies: ["DodoCore", "DodoConnect", "DodoTransfer", "DodoSync", "DodoMCP"]),
        .testTarget(name: "DodoCoreTests", dependencies: ["DodoCore", "DodoConnect"]),
        .testTarget(name: "DodoTransferTests", dependencies: ["DodoTransfer"]),
        .testTarget(name: "DodoSyncTests", dependencies: ["DodoSync"]),
        .testTarget(name: "DodoMCPTests", dependencies: ["DodoMCP"]),
        .testTarget(name: "DodoIntegrationTests", dependencies: ["DodoConnect", "DodoTransfer", "DodoSync", "DodoMCP"]),
    ],
    swiftLanguageVersions: [.v5]
)
