import Foundation
import CryptoKit
import DodoCore

/// Prüfsumme einer Datei als Hex-Text.
public struct FileChecksum: Equatable, Sendable {
    public enum Algorithm: String, Sendable {
        case sha256, md5
        public var displayName: String { self == .sha256 ? "SHA-256" : "MD5" }
    }

    public var algorithm: Algorithm
    public var hex: String
    /// Ob die Prüfsumme durch erneutes Lesen der entfernten Datei entstand (statt vom Server berechnet).
    public var readBack: Bool

    public init(algorithm: Algorithm, hex: String, readBack: Bool = false) {
        self.algorithm = algorithm; self.hex = hex.lowercased(); self.readBack = readBack
    }

    /// Berechnet die Prüfsumme einer lokalen Datei blockweise, ohne sie ganz in den Speicher zu laden.
    public static func hash(of url: URL, algorithm: Algorithm) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var sha = SHA256(), md5 = Insecure.MD5()
        while true {
            try Task.checkCancellation()
            guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
            if algorithm == .sha256 { sha.update(data: chunk) } else { md5.update(data: chunk) }
        }
        let bytes: [UInt8] = algorithm == .sha256 ? Array(sha.finalize()) : Array(md5.finalize())
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Liest die Prüfsumme aus der Ausgabe von `sha256sum`/`shasum` ("<hex>  <name>").
    public static func parseSHA256Output(_ text: String) -> FileChecksum? {
        for line in text.split(whereSeparator: \.isNewline) {
            var token = line.split(separator: " ").first.map(String.init) ?? ""
            if token.hasPrefix("\\") { token.removeFirst() } // GNU kennzeichnet so Namen mit Sonderzeichen
            if token.count == 64, token.allSatisfy(\.isHexDigit) { return FileChecksum(algorithm: .sha256, hex: token) }
        }
        return nil
    }

    /// Befehl, der auf dem Server die SHA-256-Summe berechnet (Linux: sha256sum, macOS/BSD: shasum).
    public static func sha256Command(for path: String) -> String {
        let quoted = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return "sha256sum -- \(quoted) 2>/dev/null || shasum -a 256 -- \(quoted) 2>/dev/null"
    }

    /// S3 liefert als ETag die MD5-Summe – außer bei mehrteiligen Uploads ("…-3") und bei
    /// Verschlüsselung mit KMS oder eigenem Schlüssel.
    public static func fromS3(etag: String?, encryption: String?, customerAlgorithm: String?) -> FileChecksum? {
        guard let etag, customerAlgorithm == nil, encryption == nil || encryption == "AES256" else { return nil }
        let value = etag.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        guard value.count == 32, value.allSatisfy(\.isHexDigit) else { return nil }
        return FileChecksum(algorithm: .md5, hex: value)
    }
}
