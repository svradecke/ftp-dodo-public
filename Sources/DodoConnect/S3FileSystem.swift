import Foundation
import CryptoKit
import DodoCore

/// Amazon S3 und S3-kompatible Speicher (Backblaze B2, MinIO, Wasabi …) über die REST-Schnittstelle mit
/// AWS-Signatur Version 4.
///
/// Pfadmodell: `/` listet die Buckets, `/bucket/ordner/datei` ist ein Objekt. „Ordner“ sind in S3 nur Namensteile
/// (Präfixe); ein leerer Ordner wird als leeres Objekt mit abschließendem `/` angelegt, wie es auch die AWS-Konsole tut.
public final class S3FileSystem: RemoteFileSystem, @unchecked Sendable {
    private let host: String
    private let baseURL: URL
    private let region: String
    private let accessKey: String
    private let secretKey: String
    private let http: HTTPTransfer

    public let isEncrypted: Bool
    public var preservesModificationDates: Bool { false }

    public init(endpoint host: String, port: Int, useTLS: Bool, region: String, accessKey: String, secretKey: String,
                allowInvalidCertificate: Bool = false) throws {
        var components = URLComponents()
        components.scheme = useTLS ? "https" : "http"
        components.host = host
        if port != (useTLS ? 443 : 80) { components.port = port }
        guard let url = components.url else { throw DodoError.generic(L("Ungültige Adresse „\(host)“.", "Invalid address “\(host)”.")) }
        self.host = host
        baseURL = url
        isEncrypted = useTLS
        self.region = region.isEmpty ? "us-east-1" : region
        self.accessKey = accessKey
        self.secretKey = secretKey
        http = HTTPTransfer(allowInvalidCertificate: allowInvalidCertificate)
    }

    public func connect() async throws { _ = try await list("/") }
    public func disconnect() async { http.invalidate() }

    // MARK: Pfade und Signatur

    /// Zerlegt `/bucket/a/b` in Bucket und Objektschlüssel.
    static func split(_ path: String) -> (bucket: String, key: String) {
        let parts = RemotePath.normalize(path).split(separator: "/", maxSplits: 1).map(String.init)
        return (parts.first ?? "", parts.count > 1 ? parts[1] : "")
    }

    /// Kodierung nach den Regeln der AWS-Signatur: alles außer A–Z a–z 0–9 - _ . ~ wird prozentkodiert.
    static func encode(_ value: String, keepSlash: Bool = false) -> String {
        var allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")
        if keepSlash { allowed.insert("/") }
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private func request(_ method: String, bucket: String, key: String = "", query: [(String, String)] = [],
                         headers: [String: String] = [:], payloadHash: String = "UNSIGNED-PAYLOAD", now: Date = Date()) -> URLRequest {
        var path = "/"
        if !bucket.isEmpty { path += Self.encode(bucket) }
        if !key.isEmpty { path += "/" + Self.encode(key, keepSlash: true) }
        let canonicalQuery = query.map { (Self.encode($0.0), Self.encode($0.1)) }.sorted { $0.0 < $1.0 }
            .map { "\($0.0)=\($0.1)" }.joined(separator: "&")
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        components.percentEncodedPath = path
        components.percentEncodedQuery = canonicalQuery.isEmpty ? nil : canonicalQuery
        var request = URLRequest(url: components.url!)
        request.httpMethod = method

        var hostHeader = host
        if let port = baseURL.port { hostHeader += ":\(port)" }
        var all = headers
        all["host"] = hostHeader
        all["x-amz-content-sha256"] = payloadHash
        all["x-amz-date"] = Self.timestamp(now)
        let authorization = Self.authorization(method: method, path: path, query: canonicalQuery, headers: all, payloadHash: payloadHash,
                                               region: region, accessKey: accessKey, secretKey: secretKey, now: now)
        for (name, value) in all where name != "host" { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        return request
    }

    static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter.string(from: date)
    }

    /// AWS Signature Version 4. Statisch und ohne Netzwerk, damit sie gegen die Referenzwerte von AWS testbar ist.
    static func authorization(method: String, path: String, query: String, headers: [String: String], payloadHash: String,
                              region: String, accessKey: String, secretKey: String, now: Date, service: String = "s3") -> String {
        let amzDate = timestamp(now)
        let day = String(amzDate.prefix(8))
        let sorted = headers.map { ($0.key.lowercased(), $0.value.trimmingCharacters(in: .whitespaces)) }.sorted { $0.0 < $1.0 }
        let canonicalHeaders = sorted.map { "\($0.0):\($0.1)\n" }.joined()
        let signedHeaders = sorted.map(\.0).joined(separator: ";")
        let canonicalRequest = [method, path, query, canonicalHeaders, signedHeaders, payloadHash].joined(separator: "\n")
        let scope = "\(day)/\(region)/\(service)/aws4_request"
        let stringToSign = ["AWS4-HMAC-SHA256", amzDate, scope, sha256Hex(Data(canonicalRequest.utf8))].joined(separator: "\n")
        func hmac(_ key: Data, _ message: String) -> Data {
            Data(HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: SymmetricKey(data: key)))
        }
        var key = hmac(Data("AWS4\(secretKey)".utf8), day)
        for part in [region, service, "aws4_request"] { key = hmac(key, part) }
        let signature = hmac(key, stringToSign).map { String(format: "%02x", $0) }.joined()
        return "AWS4-HMAC-SHA256 Credential=\(accessKey)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(signature)"
    }

    static func sha256Hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private static let emptyHash = sha256Hex(Data())

    private func send(_ request: URLRequest, path: String) async throws -> (HTTPURLResponse, Data) {
        do {
            let (response, body) = try await http.send(request)
            try HTTPTransfer.check(response, body: body, path: path)
            return (response, body)
        } catch { throw HTTPTransfer.mapError(error, host: host) }
    }

    // MARK: RemoteFileSystem

    public func homeDirectory() async throws -> String { "/" }

    public func list(_ path: String) async throws -> [FileItem] {
        let (bucket, key) = Self.split(path)
        if bucket.isEmpty {
            let (_, body) = try await send(request("GET", bucket: "", payloadHash: Self.emptyHash), path: "/")
            return S3Listing.parseBuckets(body)
        }
        let prefix = key.isEmpty ? "" : key + "/"
        var items: [FileItem] = []
        var token: String?
        repeat {
            var query = [("list-type", "2"), ("delimiter", "/"), ("prefix", prefix)]
            if let token { query.append(("continuation-token", token)) }
            let (_, body) = try await send(request("GET", bucket: bucket, query: query, payloadHash: Self.emptyHash), path: path)
            let page = S3Listing.parseObjects(body, bucket: bucket, prefix: prefix)
            items += page.items
            token = page.nextToken
        } while token != nil
        return items
    }

    public func stat(_ path: String) async throws -> FileItem {
        let normalized = RemotePath.normalize(path)
        let (bucket, key) = Self.split(normalized)
        if bucket.isEmpty { return FileItem(name: "/", path: "/", isDirectory: true) }
        if key.isEmpty {
            _ = try await send(request("HEAD", bucket: bucket, payloadHash: Self.emptyHash), path: path)
            return FileItem(name: bucket, path: normalized, isDirectory: true)
        }
        do {
            let (response, _) = try await send(request("HEAD", bucket: bucket, key: key, payloadHash: Self.emptyHash), path: path)
            let size = Int64(response.value(forHTTPHeaderField: "Content-Length") ?? "") ?? 0
            let modified = response.value(forHTTPHeaderField: "Last-Modified").flatMap { S3Listing.httpDate.date(from: $0) }
            return FileItem(name: RemotePath.lastComponent(normalized), path: normalized, isDirectory: false, size: size, modified: modified)
        } catch DodoError.notFound {
            // Kein Objekt dieses Namens: Gibt es Objekte darunter, ist es ein „Ordner“.
            let query = [("list-type", "2"), ("prefix", key + "/"), ("max-keys", "1")]
            let (_, body) = try await send(request("GET", bucket: bucket, query: query, payloadHash: Self.emptyHash), path: path)
            guard !S3Listing.parseObjects(body, bucket: bucket, prefix: "", includeMarker: true).items.isEmpty else {
                throw DodoError.notFound(path)
            }
            return FileItem(name: RemotePath.lastComponent(normalized), path: normalized, isDirectory: true)
        }
    }

    /// Ein Objekt erscheint erst, wenn der PUT vollständig angekommen ist.
    public var uploadsAtomically: Bool { true }

    public func serverChecksum(_ path: String) async throws -> FileChecksum? {
        let (bucket, key) = Self.split(RemotePath.normalize(path))
        guard !key.isEmpty else { return nil }
        let (response, _) = try await send(request("HEAD", bucket: bucket, key: key, payloadHash: Self.emptyHash), path: path)
        return FileChecksum.fromS3(etag: response.value(forHTTPHeaderField: "ETag"),
                                   encryption: response.value(forHTTPHeaderField: "x-amz-server-side-encryption"),
                                   customerAlgorithm: response.value(forHTTPHeaderField: "x-amz-server-side-encryption-customer-algorithm"))
    }

    public func createDirectory(_ path: String) async throws {
        let (bucket, key) = Self.split(path)
        if key.isEmpty {
            // Regionsangabe im Rumpf, damit AWS den Bucket in der gewählten Region anlegt.
            let body = region == "us-east-1" ? Data() : Data("""
                <CreateBucketConfiguration xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><LocationConstraint>\(region)</LocationConstraint></CreateBucketConfiguration>
                """.utf8)
            var create = request("PUT", bucket: bucket, payloadHash: Self.sha256Hex(body))
            create.httpBody = body
            _ = try await send(create, path: path)
            return
        }
        var marker = request("PUT", bucket: bucket, key: key + "/", payloadHash: Self.emptyHash)
        marker.httpBody = Data()
        _ = try await send(marker, path: path)
    }

    public func removeFile(_ path: String) async throws {
        let (bucket, key) = Self.split(path)
        _ = try await send(request("DELETE", bucket: bucket, key: key, payloadHash: Self.emptyHash), path: path)
    }

    public func removeDirectory(_ path: String) async throws {
        let (bucket, key) = Self.split(path)
        // Nur der Ordner-Platzhalter (bzw. der leere Bucket); der Inhalt wird vorher einzeln gelöscht.
        _ = try await send(request("DELETE", bucket: bucket, key: key.isEmpty ? "" : key + "/", payloadHash: Self.emptyHash), path: path)
    }

    /// S3 kennt kein Umbenennen: kopieren, dann das Original löschen. Für Ordner müsste jedes Objekt einzeln
    /// kopiert werden – das ist bewusst nicht automatisiert.
    public func rename(from: String, to: String) async throws {
        guard try await !stat(from).isDirectory else {
            throw DodoError.unsupported(L("Das Umbenennen oder Verschieben von Ordnern in S3", "Renaming or moving folders in S3"))
        }
        let source = Self.split(from), target = Self.split(to)
        let copy = request("PUT", bucket: target.bucket, key: target.key,
                           headers: ["x-amz-copy-source": "/" + Self.encode(source.bucket) + "/" + Self.encode(source.key, keepSlash: true)],
                           payloadHash: Self.emptyHash)
        _ = try await send(copy, path: from)
        try await removeFile(from)
    }

    public func setPermissions(_ path: String, mode: UInt16) async throws {
        throw DodoError.unsupported(L("Unix-Berechtigungen in S3", "Unix permissions in S3"))
    }

    public func setModificationDate(_ path: String, date: Date) async throws {
        throw DodoError.unsupported(L("Das Setzen des Änderungsdatums in S3", "Setting the modification date in S3"))
    }

    public func download(remotePath: String, to localURL: URL, resumeFrom offset: Int64, progress: @escaping ProgressHandler) async throws {
        let (bucket, key) = Self.split(remotePath)
        do {
            let response = try await http.download(request("GET", bucket: bucket, key: key, payloadHash: Self.emptyHash),
                                                   to: localURL, offset: offset, progress: progress)
            try HTTPTransfer.check(response, path: remotePath)
        } catch { throw HTTPTransfer.mapError(error, host: host) }
    }

    /// Ein PUT pro Datei (bis 5 GB). Ein unterbrochener Upload beginnt von vorn.
    public func upload(localURL: URL, to remotePath: String, resumeFrom offset: Int64, progress: @escaping ProgressHandler) async throws {
        let (bucket, key) = Self.split(remotePath)
        guard !key.isEmpty else {
            throw DodoError.generic(L("Dateien müssen in einem Bucket liegen, nicht auf der obersten Ebene.",
                                      "Files must be placed inside a bucket, not at the top level."))
        }
        do {
            let (response, body) = try await http.upload(request("PUT", bucket: bucket, key: key), from: localURL, progress: progress)
            try HTTPTransfer.check(response, body: body, path: remotePath)
        } catch { throw HTTPTransfer.mapError(error, host: host) }
    }
}

/// Liest die XML-Antworten von S3. Reine Funktionen, ohne Server testbar.
public enum S3Listing {
    static let httpDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter
    }()

    public static func parseBuckets(_ data: Data) -> [FileItem] {
        let delegate = Delegate(bucket: "", prefix: "", includeMarker: false)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.buckets.map { FileItem(name: $0, path: "/" + $0, isDirectory: true) }
    }

    public static func parseObjects(_ data: Data, bucket: String, prefix: String, includeMarker: Bool = false)
        -> (items: [FileItem], nextToken: String?) {
        let delegate = Delegate(bucket: bucket, prefix: prefix, includeMarker: includeMarker)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return (delegate.items, delegate.nextToken)
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        let bucket: String, prefix: String, includeMarker: Bool
        var items: [FileItem] = []
        var buckets: [String] = []
        var nextToken: String?
        private var stack: [String] = []
        private var text = ""
        private var key = "", size: Int64 = 0, modified: Date?
        private let iso = ISO8601DateFormatter()
        private let isoFraction: ISO8601DateFormatter = {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter
        }()

        init(bucket: String, prefix: String, includeMarker: Bool) {
            self.bucket = bucket; self.prefix = prefix; self.includeMarker = includeMarker
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            stack.append(elementName)
            text = ""
            if elementName == "Contents" { key = ""; size = 0; modified = nil }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            stack.removeLast()
            let parent = stack.last ?? ""
            switch (parent, elementName) {
            case ("Bucket", "Name"): buckets.append(text)
            case ("Contents", "Key"): key = text
            case ("Contents", "Size"): size = Int64(text) ?? 0
            case ("Contents", "LastModified"): modified = isoFraction.date(from: text) ?? iso.date(from: text)
            case (_, "Contents"):
                // Der Platzhalter des Ordners selbst (Schlüssel = Präfix) ist kein Eintrag.
                if key == prefix || key.hasSuffix("/") {
                    if includeMarker { items.append(FileItem(name: key, path: "/" + bucket + "/" + key, isDirectory: true)) }
                } else {
                    let name = String(key.dropFirst(prefix.count))
                    items.append(FileItem(name: name, path: "/" + bucket + "/" + key, isDirectory: false, size: size, modified: modified))
                }
            case ("CommonPrefixes", "Prefix"):
                let name = String(text.dropFirst(prefix.count).dropLast())
                if !name.isEmpty { items.append(FileItem(name: name, path: "/" + bucket + "/" + String(text.dropLast()), isDirectory: true)) }
            case (_, "NextContinuationToken"): nextToken = text.isEmpty ? nil : text
            default: break
            }
        }
    }
}
