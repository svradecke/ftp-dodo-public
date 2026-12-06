import Foundation
import DodoCore

/// WebDAV (auch Nextcloud und ownCloud) über URLSession.
public final class WebDAVFileSystem: RemoteFileSystem, @unchecked Sendable {
    private let host: String
    private let baseURL: URL
    /// `nil` bei anonymem Zugriff (kein Benutzername).
    private let authorization: String?
    private let http: HTTPTransfer
    private let home: String

    public let isEncrypted: Bool
    /// Nur Nextcloud/ownCloud übernehmen das Änderungsdatum beim Hochladen (Kopfzeile `X-OC-Mtime`).
    public let preservesModificationDates: Bool

    /// - Parameter homePath: Startordner, z. B. `/remote.php/dav/files/<benutzer>` bei Nextcloud.
    public init(host: String, port: Int, useTLS: Bool, username: String, password: String, homePath: String = "/",
                supportsMtimeHeader: Bool = false, allowInvalidCertificate: Bool = false) throws {
        var components = URLComponents()
        components.scheme = useTLS ? "https" : "http"
        components.host = host
        if port != (useTLS ? 443 : 80) { components.port = port }
        guard let url = components.url else { throw DodoError.generic(L("Ungültige Adresse „\(host)“.", "Invalid address “\(host)”.")) }
        self.host = host
        baseURL = url
        isEncrypted = useTLS
        preservesModificationDates = supportsMtimeHeader
        home = RemotePath.normalize(homePath.isEmpty ? "/" : homePath)
        authorization = username.isEmpty ? nil : "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
        http = HTTPTransfer(allowInvalidCertificate: allowInvalidCertificate)
    }

    public func connect() async throws { _ = try await stat(home) }
    public func disconnect() async { http.invalidate() }

    private func request(_ method: String, _ path: String, directory: Bool = false) -> URLRequest {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: ";?#%+")
        var encoded = "/" + RemotePath.normalize(path).split(separator: "/")
            .map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0) }.joined(separator: "/")
        if directory && !encoded.hasSuffix("/") { encoded += "/" }
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        components.percentEncodedPath = encoded
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
        return request
    }

    private func send(_ request: URLRequest, path: String) async throws -> (HTTPURLResponse, Data) {
        do {
            let (response, body) = try await http.send(request)
            try HTTPTransfer.check(response, body: body, path: path)
            return (response, body)
        } catch { throw HTTPTransfer.mapError(error, host: host) }
    }

    private func propfind(_ path: String, depth: Int) async throws -> [FileItem] {
        var request = request("PROPFIND", path, directory: depth == 1)
        request.setValue(String(depth), forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("""
            <?xml version="1.0" encoding="utf-8"?>
            <d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getcontentlength/><d:getlastmodified/></d:prop></d:propfind>
            """.utf8)
        let (_, body) = try await send(request, path: path)
        return WebDAVListing.parse(body)
    }

    public func homeDirectory() async throws -> String { home }

    public func list(_ path: String) async throws -> [FileItem] {
        let directory = RemotePath.normalize(path)
        // Die Antwort enthält den Ordner selbst als ersten Eintrag – der gehört nicht in die Liste.
        return try await propfind(directory, depth: 1).filter { $0.path != directory }
    }

    public func stat(_ path: String) async throws -> FileItem {
        guard let item = try await propfind(path, depth: 0).first else { throw DodoError.notFound(path) }
        return item
    }

    public func createDirectory(_ path: String) async throws { _ = try await send(request("MKCOL", path, directory: true), path: path) }
    public func removeFile(_ path: String) async throws { _ = try await send(request("DELETE", path), path: path) }
    public func removeDirectory(_ path: String) async throws { _ = try await send(request("DELETE", path, directory: true), path: path) }

    public func rename(from: String, to: String) async throws {
        let isDirectory = (try? await stat(from))?.isDirectory ?? false
        var request = request("MOVE", from, directory: isDirectory)
        request.setValue(self.request("GET", to, directory: isDirectory).url!.absoluteString, forHTTPHeaderField: "Destination")
        request.setValue("F", forHTTPHeaderField: "Overwrite")
        _ = try await send(request, path: from)
    }

    public func setPermissions(_ path: String, mode: UInt16) async throws {
        throw DodoError.unsupported(L("Berechtigungen über WebDAV", "Permissions over WebDAV"))
    }

    public func setModificationDate(_ path: String, date: Date) async throws {
        throw DodoError.unsupported(L("Das Setzen des Änderungsdatums über WebDAV", "Setting the modification date over WebDAV"))
    }

    public func download(remotePath: String, to localURL: URL, resumeFrom offset: Int64, progress: @escaping ProgressHandler) async throws {
        do {
            let response = try await http.download(request("GET", remotePath), to: localURL, offset: offset, progress: progress)
            try HTTPTransfer.check(response, path: remotePath)
        } catch { throw HTTPTransfer.mapError(error, host: host) }
    }

    /// WebDAV kennt kein Teil-Hochladen: Ein unterbrochener Upload beginnt von vorn.
    public func upload(localURL: URL, to remotePath: String, resumeFrom offset: Int64, progress: @escaping ProgressHandler) async throws {
        var request = request("PUT", remotePath)
        if let modified = (try? FileManager.default.attributesOfItem(atPath: localURL.path))?[.modificationDate] as? Date {
            request.setValue(String(Int(modified.timeIntervalSince1970)), forHTTPHeaderField: "X-OC-Mtime")
        }
        do {
            let (response, body) = try await http.upload(request, from: localURL, progress: progress)
            try HTTPTransfer.check(response, body: body, path: remotePath)
        } catch { throw HTTPTransfer.mapError(error, host: host) }
    }
}

/// Liest die Antwort auf PROPFIND (`multistatus`). Reine Funktion, ohne Server testbar.
public enum WebDAVListing {
    public static func parse(_ data: Data) -> [FileItem] {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate
        parser.parse()
        return delegate.items
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var items: [FileItem] = []
        private var text = ""
        private var href = ""
        private var size: Int64 = 0
        private var modified: Date?
        private var isCollection = false
        private static let dateFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            return formatter
        }()

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            text = ""
            if elementName == "response" { href = ""; size = 0; modified = nil; isCollection = false }
            if elementName == "collection" { isCollection = true }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch elementName {
            case "href": if href.isEmpty { href = value }
            case "getcontentlength": size = Int64(value) ?? 0
            case "getlastmodified": modified = Self.dateFormatter.date(from: value)
            case "response":
                // href ist ein (meist prozentkodierter) Pfad, manchmal eine vollständige URL.
                var path = href
                if let url = URL(string: href), url.scheme != nil { path = url.path } else { path = href.removingPercentEncoding ?? href }
                path = RemotePath.normalize(path)
                items.append(FileItem(name: RemotePath.lastComponent(path), path: path, isDirectory: isCollection,
                                      size: isCollection ? 0 : size, modified: modified))
            default: break
            }
        }
    }
}
