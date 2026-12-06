import Foundation
import DodoCore

/// Lokale Dateien in derselben Form (`FileItem`) wie Remote-Dateien, damit beide Fensterhälften dieselbe Tabelle nutzen.
public enum LocalFileSystem {
    public static func list(_ directory: URL, showHidden: Bool) throws -> [FileItem] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys,
                                                               options: showHidden ? [] : [.skipsHiddenFiles])
        return urls.map { item(at: $0) }
    }

    public static func item(at url: URL) -> FileItem {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
        // lstat statt `attributesOfItem`: Letzteres liest auch erweiterte Attribute. Bei geschützten Ordnern
        // (Schreibtisch, Dokumente, Downloads) löst das die Datenschutz-Abfrage von macOS aus und blockiert,
        // bis sie beantwortet ist – schon beim bloßen Auflisten des Benutzerordners.
        var info = stat()
        let mode: UInt16? = lstat(url.path, &info) == 0 ? UInt16(info.st_mode) & 0o7777 : nil
        return FileItem(name: url.lastPathComponent, path: url.path,
                        isDirectory: values?.isDirectory ?? false,
                        isSymlink: values?.isSymbolicLink ?? false,
                        size: Int64(values?.fileSize ?? 0),
                        modified: values?.contentModificationDate,
                        permissions: mode)
    }

    /// Ein Name in `directory`, unter dem noch nichts liegt: `name`, sonst „name 2“, „name 3“ … (vor der Endung).
    /// Für Archive: `zip` würde ein vorhandenes Archiv ergänzen, `ditto` in einen vorhandenen Ordner hinein entpacken
    /// und dort gleichnamige Dateien ersetzen.
    public static func freeName(_ name: String, in directory: URL) -> String {
        let ext = (name as NSString).pathExtension, base = (name as NSString).deletingPathExtension
        var candidate = name, index = 2
        var info = stat()
        while lstat(directory.appendingPathComponent(candidate).path, &info) == 0 {
            candidate = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
            index += 1
        }
        return candidate
    }

    /// Alle regulären Dateien unterhalb von `root` mit Pfad relativ zu `root`, dazu alle Unterverzeichnisse.
    public static func walk(_ root: URL, showHidden: Bool = true) -> (files: [(relativePath: String, item: FileItem)], directories: [String]) {
        var files: [(String, FileItem)] = []
        var directories: [String] = []
        let rootPath = root.standardizedFileURL.path
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                              options: showHidden ? [] : [.skipsHiddenFiles]) else { return ([], []) }
        for case let url as URL in enumerator {
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(rootPath + "/") else { continue }
            let relative = String(path.dropFirst(rootPath.count + 1))
            let entry = item(at: url)
            if entry.isDirectory && !entry.isSymlink { directories.append(relative) } else { files.append((relative, entry)) }
        }
        return (files, directories)
    }
}
