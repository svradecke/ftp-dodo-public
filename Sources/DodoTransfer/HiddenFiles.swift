import Foundation
import DodoCore

/// Versteckte Einträge innerhalb übertragener Ordner.
public struct HiddenFinding: Sendable, Equatable {
    /// Die Namen, an denen es liegt (je der oberste versteckte Teil eines Pfads), sortiert und ohne Dubletten.
    public let names: [String]
    /// Wie viele Dateien davon betroffen sind.
    public let files: Int
}

/// Eine Übertragung, aufgeteilt danach, ob versteckte Einträge mitkommen sollen.
///
/// Maßgeblich ist der Teil des Pfads **unterhalb** der Auswahl: Was der Nutzer selbst angewählt hat, wird immer
/// übertragen, auch wenn sein Name mit einem Punkt beginnt. `.DS_Store` aus dem Inneren eines Ordners fällt immer weg.
public struct HiddenSelection: Sendable {
    private let all: (records: [TransferRecord], directories: [String])
    private let visible: (records: [TransferRecord], directories: [String])
    /// `nil`, wenn nichts Verstecktes dabei ist.
    public let finding: HiddenFinding?

    /// - Parameters:
    ///   - recordPath: der Pfad eines Auftrags, an dem Verstecktes erkannt wird.
    ///   - recordRoots: die ausgewählten Einträge in derselben Schreibweise wie `recordPath`.
    ///   - directoryRoots: die ausgewählten Einträge in derselben Schreibweise wie `directories`.
    public init(records: [TransferRecord], directories: [String], recordPath: (TransferRecord) -> String,
                recordRoots: [String], directoryRoots: [String]) {
        func below(_ path: String, _ roots: [String]) -> [String] {
            // Der längste passende Anfang zählt, falls Auswahlen ineinander liegen.
            let relative = roots.compactMap { RemotePath.relativeListed(path, to: $0) }.min { $0.utf8.count < $1.utf8.count }
            return (relative ?? "").split(separator: "/").map(String.init)
        }
        var kept: [TransferRecord] = [], shown: [TransferRecord] = []
        var names = Set<String>()
        for record in records {
            let parts = below(recordPath(record), recordRoots)
            if parts.last == ".DS_Store" { continue }
            kept.append(record)
            if let hidden = parts.first(where: { $0.hasPrefix(".") }) { names.insert(hidden) } else { shown.append(record) }
        }
        var shownDirectories: [String] = []
        for directory in directories {
            if let hidden = below(directory, directoryRoots).first(where: { $0.hasPrefix(".") }) {
                names.insert(hidden)
            } else {
                shownDirectories.append(directory)
            }
        }
        all = (kept, directories)
        visible = (shown, shownDirectories)
        finding = names.isEmpty ? nil
            : HiddenFinding(names: names.sorted { $0.localizedStandardCompare($1) == .orderedAscending },
                            files: kept.count - shown.count)
    }

    /// Die Aufträge und Ordner mit oder ohne das Versteckte.
    public func result(includeHidden: Bool) -> (records: [TransferRecord], directories: [String]) {
        includeHidden ? all : visible
    }
}

public extension HiddenSelection {
    /// Für ein Hochladen: erkannt wird an den Zielpfaden unterhalb der ausgewählten Einträge.
    static func uploads(_ plan: (records: [TransferRecord], directories: [String]), localURLs: [URL],
                        remoteDirectory: String) -> HiddenSelection {
        let roots = localURLs.map { RemotePath.join(remoteDirectory, $0.lastPathComponent) }
        return HiddenSelection(records: plan.records, directories: plan.directories, recordPath: \.remotePath,
                               recordRoots: roots, directoryRoots: roots)
    }

    /// Für ein Herunterladen: Dateien an den Pfaden auf dem Server, Ordner an den lokalen Zielpfaden.
    static func downloads(_ plan: (records: [TransferRecord], directories: [String]), items: [FileItem],
                          localDirectory: URL) -> HiddenSelection {
        HiddenSelection(records: plan.records, directories: plan.directories, recordPath: \.remotePath,
                        recordRoots: items.map(\.path),
                        directoryRoots: items.map { localDirectory.appendingPathComponent($0.name).path })
    }
}
