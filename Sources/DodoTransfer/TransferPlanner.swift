import Foundation
import DodoCore
import DodoConnect

/// Zerlegt eine Auswahl (Dateien und Ordner) in einzelne Datei-Transfers.
public enum TransferPlanner {
    /// Upload-Aufträge für lokale Dateien/Ordner nach `remoteDirectory`.
    /// `directories` sind Remote-Ordner, die auch ohne Dateien angelegt werden müssen (leere Ordner).
    public static func uploads(localURLs: [URL], remoteDirectory: String, bookmarkID: UUID)
        -> (records: [TransferRecord], directories: [String]) {
        var records: [TransferRecord] = []
        var directories: [String] = []
        for url in localURLs {
            let item = LocalFileSystem.item(at: url)
            let target = RemotePath.join(remoteDirectory, item.name)
            if item.isDirectory && !item.isSymlink {
                directories.append(target)
                let tree = LocalFileSystem.walk(url)
                directories += tree.directories.map { RemotePath.join(target, $0) }
                records += tree.files.map {
                    TransferRecord(bookmarkID: bookmarkID, direction: .upload, localPath: $0.item.path,
                                   remotePath: RemotePath.join(target, $0.relativePath), totalBytes: $0.item.size)
                }
            } else {
                records.append(TransferRecord(bookmarkID: bookmarkID, direction: .upload, localPath: url.path,
                                              remotePath: target, totalBytes: item.size))
            }
        }
        return (records, directories)
    }

    /// Download-Aufträge für Remote-Einträge nach `localDirectory`. Legt die lokale Ordnerstruktur sofort an.
    public static func downloads(items: [FileItem], fs: RemoteFileSystem, localDirectory: URL, bookmarkID: UUID) async throws -> [TransferRecord] {
        let plan = try await downloadPlan(items: items, fs: fs, localDirectory: localDirectory, bookmarkID: bookmarkID)
        try createLocalDirectories(plan.directories)
        return plan.records
    }

    public static func createLocalDirectories(_ directories: [String]) throws {
        for directory in directories {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        }
    }

    /// Wie `downloads`, legt aber noch nichts an: `directories` sind die lokalen Ordner, die gebraucht werden.
    public static func downloadPlan(items: [FileItem], fs: RemoteFileSystem, localDirectory: URL, bookmarkID: UUID) async throws
        -> (records: [TransferRecord], directories: [String]) {
        var records: [TransferRecord] = []
        var directories: [String] = []
        for item in items {
            let target = localDirectory.appendingPathComponent(item.name)
            if item.isDirectory {
                directories.append(target.path)
                for child in try await fs.walk(item.path) {
                    guard let relative = RemotePath.relativeListed(child.path, to: item.path) else { continue }
                    let childURL = target.appendingPathComponent(relative)
                    if child.isDirectory && !child.isSymlink {
                        directories.append(childURL.path)
                    } else {
                        records.append(TransferRecord(bookmarkID: bookmarkID, direction: .download, localPath: childURL.path,
                                                      remotePath: child.path, totalBytes: child.size))
                    }
                }
            } else {
                records.append(TransferRecord(bookmarkID: bookmarkID, direction: .download, localPath: target.path,
                                              remotePath: item.path, totalBytes: item.size))
            }
        }
        return (records, directories)
    }
}
