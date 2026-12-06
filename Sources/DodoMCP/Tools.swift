import Foundation
import DodoCore

/// Die angebotenen Befehle mit Beschreibung und Argumenten.
public enum McpTool: String, CaseIterable, Sendable {
    case listBookmarks = "list_bookmarks"
    case listDirectory = "list_directory"
    case stat
    case search
    case readFile = "read_file"
    case compare
    case verify
    case download
    case upload
    case writeFile = "write_file"
    case createDirectory = "create_directory"
    case rename
    case syncApply = "sync_apply"

    /// Befehle, die auf dem Server etwas ändern und die Freigabe „Lesen und schreiben“ brauchen.
    public var needsWrite: Bool {
        switch self {
        case .upload, .writeFile, .createDirectory, .rename, .syncApply: true
        default: false
        }
    }

    private struct Parameter {
        let name: String
        let type: String
        let text: String
        var required = true
    }

    private var parameters: [Parameter] {
        let bookmark = Parameter(name: "bookmark", type: "string",
                                 text: L("Name oder id eines Bookmarks aus list_bookmarks.", "Name or id of a bookmark from list_bookmarks."))
        func remote(_ name: String, required: Bool = true) -> Parameter {
            Parameter(name: name, type: "string",
                      text: L("Pfad auf dem Server, relativ zum freigegebenen Ordner (oder vollständig, innerhalb davon).",
                              "Server path, relative to the shared folder (or absolute, inside it)."), required: required)
        }
        func local(_ name: String) -> Parameter {
            Parameter(name: name, type: "string",
                      text: L("Vollständiger lokaler Pfad innerhalb eines freigegebenen lokalen Ordners.",
                              "Full local path inside a shared local folder."))
        }
        let overwrite = Parameter(name: "overwrite", type: "boolean",
                                  text: L("Vorhandene Dateien ersetzen. Standard: false.", "Replace existing files. Default: false."),
                                  required: false)
        switch self {
        case .listBookmarks:
            return []
        case .listDirectory:
            return [bookmark, remote("path", required: false),
                    Parameter(name: "offset", type: "integer", text: L("Erster Eintrag (für weitere Seiten).", "First entry (for further pages)."), required: false),
                    Parameter(name: "limit", type: "integer", text: L("Einträge je Seite, höchstens 500.", "Entries per page, at most 500."), required: false)]
        case .stat:
            return [bookmark, remote("path")]
        case .search:
            return [bookmark,
                    Parameter(name: "pattern", type: "string", text: L("Teil des Namens oder Muster mit * und ?.", "Part of the name or a pattern with * and ?.")),
                    remote("path", required: false),
                    Parameter(name: "max_results", type: "integer", text: L("Höchstens 200.", "At most 200."), required: false)]
        case .readFile:
            return [bookmark, remote("path"),
                    Parameter(name: "max_bytes", type: "integer", text: L("Standard 200000, höchstens 1000000.", "Default 200000, at most 1000000."), required: false)]
        case .compare:
            return [bookmark, local("local_directory"), remote("remote_directory", required: false),
                    Parameter(name: "direction", type: "string", text: "upload | download | both")]
        case .verify:
            return [bookmark, local("local_path"), remote("remote_path")]
        case .download:
            return [bookmark,
                    Parameter(name: "remote_paths", type: "array", text: L("Dateien oder Ordner auf dem Server.", "Files or folders on the server.")),
                    local("local_directory"), overwrite]
        case .upload:
            return [bookmark,
                    Parameter(name: "local_paths", type: "array", text: L("Lokale Dateien oder Ordner (vollständige Pfade).", "Local files or folders (full paths).")),
                    remote("remote_directory", required: false), overwrite]
        case .writeFile:
            return [bookmark, remote("path"),
                    Parameter(name: "content", type: "string", text: L("Neuer Inhalt (UTF-8).", "New content (UTF-8).")),
                    Parameter(name: "expected_sha256", type: "string",
                              text: L("Pflicht, wenn die Datei schon vorhanden ist: sha256 aus read_file.",
                                      "Required if the file exists: sha256 from read_file."), required: false)]
        case .createDirectory:
            return [bookmark, remote("path")]
        case .rename:
            return [bookmark, remote("from"), remote("to")]
        case .syncApply:
            return [Parameter(name: "plan_id", type: "string", text: L("plan_id aus compare.", "plan_id from compare."))]
        }
    }

    private var summary: String {
        switch self {
        case .listBookmarks: L("Zeigt die für die KI freigegebenen Server.", "Lists the servers shared with the AI.")
        case .listDirectory: L("Listet einen Ordner auf dem Server auf.", "Lists a folder on the server.")
        case .stat: L("Größe, Datum und Rechte eines Eintrags.", "Size, date and permissions of an entry.")
        case .search: L("Sucht Namen in einem Ordner samt Unterordnern.", "Searches names in a folder and its subfolders.")
        case .readFile: L("Liest eine kleine Textdatei vom Server und liefert ihre sha256.", "Reads a small text file from the server and returns its sha256.")
        case .compare: L("Vergleicht einen lokalen Ordner mit einem Server-Ordner und liefert eine Vorschau mit plan_id. Ändert nichts, löscht nie.",
                         "Compares a local folder with a server folder and returns a preview with a plan_id. Changes nothing, never deletes.")
        case .verify: L("Prüft per Prüfsumme, ob eine lokale und eine entfernte Datei gleich sind.", "Checks by checksum whether a local and a server file are identical.")
        case .download: L("Lädt Dateien oder Ordner in einen freigegebenen lokalen Ordner. Ersetzt nur mit overwrite.",
                          "Downloads files or folders into a shared local folder. Replaces only with overwrite.")
        case .upload: L("Lädt Dateien oder Ordner auf den Server, mit Kontrolle nach der Übertragung. Ersetzt nur mit overwrite.",
                        "Uploads files or folders to the server, verified after transfer. Replaces only with overwrite.")
        case .writeFile: L("Schreibt eine Textdatei auf dem Server. Vorhandene Dateien nur, wenn sie seit read_file unverändert sind.",
                           "Writes a text file on the server. Existing files only if unchanged since read_file.")
        case .createDirectory: L("Legt einen Ordner an.", "Creates a folder.")
        case .rename: L("Benennt um oder verschiebt. Ersetzt nie etwas.", "Renames or moves. Never replaces anything.")
        case .syncApply: L("Führt genau die Vorschau aus compare aus (ohne Konflikte, ohne Löschen). Dabei werden ältere Dateien der Zielseite ersetzt.",
                           "Applies exactly the preview from compare (no conflicts, no deletions). Older files on the target side are replaced.")
        }
    }

    /// Prüft Namen und Typen, bevor ein Befehl läuft – unbekannte oder falsch getippte Argumente werden nicht
    /// stillschweigend übergangen.
    func checkArguments(_ arguments: [String: JSONValue]) throws {
        let known = Dictionary(uniqueKeysWithValues: parameters.map { ($0.name, $0) })
        for (name, value) in arguments {
            guard let parameter = known[name] else {
                throw McpError(L("Unbekanntes Argument „\(name)“.", "Unknown argument “\(name)”."))
            }
            let fits = switch parameter.type {
            case "string": value.stringValue != nil
            case "boolean": value.boolValue != nil
            case "integer": value.intValue != nil
            default: value.arrayValue != nil
            }
            guard fits else {
                throw McpError(L("Argument „\(name)“ hat den falschen Typ (erwartet: \(parameter.type)).",
                                 "Argument “\(name)” has the wrong type (expected: \(parameter.type))."))
            }
        }
        for parameter in parameters where parameter.required && arguments[parameter.name] == nil {
            throw McpError(L("Argument „\(parameter.name)“ fehlt.", "Argument “\(parameter.name)” is missing."))
        }
    }

    /// Der Eintrag für `tools/list`.
    public var definition: JSONValue {
        var properties: [String: JSONValue] = [:]
        for parameter in parameters {
            var property: [String: JSONValue] = ["type": .string(parameter.type), "description": .string(parameter.text)]
            if parameter.type == "array" { property["items"] = ["type": "string"] }
            properties[parameter.name] = .object(property)
        }
        // Hinweise für den Client; der eigentliche Schutz liegt in der Freigabe und den Prüfungen hier.
        let readOnly = !needsWrite && self != .download
        let destructive = [.upload, .writeFile, .rename, .syncApply, .download].contains(self)
        return [
            "name": .string(rawValue),
            "description": .string(summary),
            "inputSchema": [
                "type": "object",
                "properties": .object(properties),
                "required": .array(parameters.filter(\.required).map { .string($0.name) }),
                "additionalProperties": false,
            ],
            "annotations": [
                "readOnlyHint": .bool(readOnly),
                "destructiveHint": .bool(destructive),
                "openWorldHint": .bool(self != .listBookmarks),
            ],
        ]
    }
}
