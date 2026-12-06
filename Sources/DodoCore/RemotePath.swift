import Foundation

/// POSIX-Pfadlogik für Remote-Pfade. Bewusst nicht `URL`/`NSString`,
/// weil diese lokale Konventionen (Tilde, Symlinks, Unicode-Normalisierung) einmischen.
///
/// Getrennt und verglichen wird nach Unicode-Skalaren, nicht nach Zeichen: Swift fasst einen Schrägstrich mit
/// manchen Nachbarn (etwa U+0301 oder U+0600) zu einem Zeichen zusammen, Server und Dateisystem tun das nicht.
public enum RemotePath {
    private static func components(_ path: String) -> [String] {
        path.unicodeScalars.split(separator: "/", omittingEmptySubsequences: true).map { String(String.UnicodeScalarView($0)) }
    }

    private static func isAbsolute(_ path: String) -> Bool { path.unicodeScalars.first == "/" }

    private static func same(_ a: String, _ b: String) -> Bool { a.unicodeScalars.elementsEqual(b.unicodeScalars) }

    /// Entfernt doppelte Schrägstriche, "." und löst ".." auf. Ergebnis ist absolut, wenn die Eingabe absolut war.
    public static func normalize(_ path: String) -> String {
        let absolute = isAbsolute(path)
        var parts: [String] = []
        for part in components(path) {
            switch part {
            case ".": continue
            case "..":
                if let last = parts.last, last != ".." { parts.removeLast() }
                else if !absolute { parts.append("..") }
            default: parts.append(part)
            }
        }
        let joined = parts.joined(separator: "/")
        if absolute { return "/" + joined }
        return joined.isEmpty ? "." : joined
    }

    public static func join(_ base: String, _ component: String) -> String {
        if isAbsolute(component) { return normalize(component) }
        if base.isEmpty { return normalize(component) }
        return normalize(base + "/" + component)
    }

    public static func parent(_ path: String) -> String {
        let n = normalize(path)
        if n == "/" { return "/" }
        let scalars = n.unicodeScalars
        guard let idx = scalars.lastIndex(of: "/") else { return "." }
        return idx == scalars.startIndex ? "/" : String(String.UnicodeScalarView(scalars[..<idx]))
    }

    public static func lastComponent(_ path: String) -> String {
        let n = normalize(path)
        if n == "/" { return "/" }
        return components(n).last ?? n
    }

    public static func isRoot(_ path: String) -> Bool { normalize(path) == "/" }

    /// Pfad von `path` relativ zu `base`, oder `nil`, wenn `path` nicht unterhalb von `base` liegt.
    public static func relative(_ path: String, to base: String) -> String? {
        let p = normalize(path), b = normalize(base)
        if same(p, b) { return "" }
        let prefix = same(b, "/") ? "/" : b + "/"
        guard p.unicodeScalars.starts(with: prefix.unicodeScalars) else { return nil }
        return String(String.UnicodeScalarView(p.unicodeScalars.dropFirst(prefix.unicodeScalars.count)))
    }

    /// Wie `relative`, für Pfade, die der Server selbst geliefert hat: Manche (WebDAV) schreiben Umlaute im Ordner
    /// anders, als er eingegeben wurde. Solche Einträge dürfen beim Abgleich und Herunterladen nicht verschwinden.
    public static func relativeListed(_ path: String, to base: String) -> String? {
        if let exact = relative(path, to: base) { return exact }
        let p = normalize(path), b = normalize(base)
        if p == b { return "" }
        guard p.hasPrefix(b + "/") else { return nil }
        return String(p.dropFirst(b.count + 1))
    }

    /// Alle Zwischenpfade von der Wurzel bis `path` (für die Brotkrumen-Navigation).
    public static func ancestors(_ path: String) -> [String] {
        var result: [String] = []
        var current = normalize(path)
        while true {
            result.append(current)
            if current == "/" || current == "." { break }
            current = parent(current)
        }
        return result.reversed()
    }

    public static func fileExtension(_ path: String) -> String {
        let name = lastComponent(path)
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return String(name[name.index(after: dot)...]).lowercased()
    }
}

/// Wildcard-Abgleich für Suche und Filter: `*`, `?` und `[abc]`, ohne Beachtung der Groß-/Kleinschreibung.
public enum Glob {
    public static func matches(_ name: String, pattern: String) -> Bool {
        let trimmed = pattern.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return true }
        // Ohne Wildcard: Teilstring-Suche – das erwartet man beim Tippen im Suchfeld.
        if !trimmed.contains(where: { "*?[".contains($0) }) {
            return name.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        return fnmatch(trimmed.lowercased(), name.lowercased(), 0) == 0
    }

    public static func matchesAny(_ name: String, patterns: [String]) -> Bool {
        patterns.contains { fnmatch($0.lowercased(), name.lowercased(), 0) == 0 }
    }
}
