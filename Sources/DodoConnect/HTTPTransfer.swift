import Foundation
import DodoCore

/// Gemeinsame HTTP-Schicht für WebDAV und S3: kleine Anfragen, Downloads direkt in eine Datei (mit Range zum
/// Fortsetzen) und Uploads aus einer Datei – jeweils mit Fortschritt.
final class HTTPTransfer: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private struct Job {
        var file: FileHandle?
        var received: Int64 = 0
        var base: Int64 = 0
        var progress: ProgressHandler?
        var response: HTTPURLResponse?
        var body = Data()
        var completion: CheckedContinuation<(HTTPURLResponse, Data), Error>?
        /// Antwortet der Server auf eine Range-Anfrage mit 200 statt 206, beginnt die Datei von vorn.
        var expectsPartial = false
        var fileURL: URL?
    }

    private var session: URLSession!
    private let lock = NSLock()
    private var jobs: [Int: Job] = [:]
    private let allowInvalidCertificate: Bool

    init(allowInvalidCertificate: Bool = false) {
        self.allowInvalidCertificate = allowInvalidCertificate
        super.init()
        let configuration = URLSessionConfiguration.ephemeral // keine Cookies, kein Cache auf der Platte
        // Nie aus dem Zwischenspeicher antworten: Nach einem Upload muss die nächste Anfrage den neuen Stand sehen.
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.httpMaximumConnectionsPerHost = 6
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    func invalidate() { session.invalidateAndCancel() }

    /// Anfrage mit kleiner Antwort im Speicher.
    func send(_ request: URLRequest) async throws -> (HTTPURLResponse, Data) {
        try await run(request, job: Job())
    }

    /// Lädt die Antwort in `fileURL`. `offset > 0` setzt per `Range` fort.
    func download(_ request: URLRequest, to fileURL: URL, offset: Int64, progress: @escaping ProgressHandler) async throws -> HTTPURLResponse {
        var request = request
        let fm = FileManager.default
        if offset == 0 || !fm.fileExists(atPath: fileURL.path) { fm.createFile(atPath: fileURL.path, contents: nil) }
        let handle = try FileHandle(forWritingTo: fileURL)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(offset))
        try handle.seek(toOffset: UInt64(offset))
        if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        var job = Job()
        job.file = handle
        job.base = offset
        job.progress = progress
        job.expectsPartial = offset > 0
        job.fileURL = fileURL
        return try await run(request, job: job).0
    }

    /// Lädt `fileURL` als Anfragekörper hoch.
    func upload(_ request: URLRequest, from fileURL: URL, progress: @escaping ProgressHandler) async throws -> (HTTPURLResponse, Data) {
        var job = Job()
        job.progress = progress
        return try await run(request, job: job, uploadFile: fileURL)
    }

    private func run(_ request: URLRequest, job: Job, uploadFile: URL? = nil) async throws -> (HTTPURLResponse, Data) {
        let task = uploadFile.map { session.uploadTask(with: request, fromFile: $0) } ?? session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                var job = job
                job.completion = continuation
                lock.withLock { jobs[task.taskIdentifier] = job }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    // MARK: URLSession-Rückrufe

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.withLock {
            guard var job = jobs[dataTask.taskIdentifier] else { return }
            job.response = response as? HTTPURLResponse
            if job.expectsPartial, job.response?.statusCode == 200, let file = job.file {
                try? file.truncate(atOffset: 0)
                try? file.seek(toOffset: 0)
                job.base = 0
            }
            jobs[dataTask.taskIdentifier] = job
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        var report: (ProgressHandler, Int64)?
        lock.withLock {
            guard var job = jobs[dataTask.taskIdentifier] else { return }
            let success = (200..<300).contains(job.response?.statusCode ?? 0)
            if let file = job.file, success {
                try? file.write(contentsOf: data)
                job.received += Int64(data.count)
                if let progress = job.progress { report = (progress, job.base + job.received) }
            } else if job.body.count < 1_000_000 {
                job.body.append(data) // Fehlertexte und kleine Antworten
            }
            jobs[dataTask.taskIdentifier] = job
        }
        if let (progress, bytes) = report { Task { await progress(bytes) } }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
                    totalBytesExpectedToSend: Int64) {
        let progress = lock.withLock { jobs[task.taskIdentifier]?.progress }
        if let progress, lock.withLock({ jobs[task.taskIdentifier]?.file }) == nil { Task { await progress(totalBytesSent) } }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let job = lock.withLock({ jobs.removeValue(forKey: task.taskIdentifier) }) else { return }
        if let error {
            let cancelled = (error as? URLError)?.code == .cancelled
            job.completion?.resume(throwing: cancelled ? CancellationError() : error)
        } else if let response = job.response {
            job.completion?.resume(returning: (response, job.body))
        } else {
            job.completion?.resume(throwing: DodoError.connectionLost)
        }
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if allowInvalidCertificate, challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    /// Übersetzt Netzwerk- und HTTP-Fehler in verständliche Meldungen.
    static func mapError(_ error: Error, host: String) -> Error {
        if error is DodoError || error is CancellationError { return error }
        guard let urlError = error as? URLError else { return error }
        switch urlError.code {
        case .cannotFindHost, .cannotConnectToHost, .timedOut, .notConnectedToInternet, .dnsLookupFailed:
            return DodoError.hostUnreachable(host)
        case .networkConnectionLost: return DodoError.connectionLost
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
            return DodoError.generic(L("Die verschlüsselte Verbindung (TLS) zu „\(host)“ konnte nicht aufgebaut werden: \(urlError.localizedDescription)",
                                       "The encrypted (TLS) connection to “\(host)” could not be established: \(urlError.localizedDescription)"))
        case .appTransportSecurityRequiresSecureConnection:
            return DodoError.generic(L("Unverschlüsselte Verbindungen (http) sind nicht erlaubt.", "Unencrypted (http) connections are not allowed."))
        default: return DodoError.generic(urlError.localizedDescription)
        }
    }

    static func check(_ response: HTTPURLResponse, body: Data = Data(), path: String) throws {
        switch response.statusCode {
        case 200..<300: return
        case 401: throw DodoError.authenticationFailed
        case 403: throw DodoError.permissionDenied(path)
        case 404, 410: throw DodoError.notFound(path)
        case 405, 412: throw DodoError.alreadyExists(path)
        case 409: throw DodoError.notFound(RemotePath.parent(path))
        case 507: throw DodoError.generic(L("Auf dem Server ist kein Speicherplatz mehr frei.", "The server is out of storage space."))
        default:
            let text = String(decoding: body.prefix(300), as: UTF8.self)
            let message = text.range(of: "<Message>(.*?)</Message>", options: .regularExpression).map {
                String(text[$0]).replacingOccurrences(of: "<Message>", with: "").replacingOccurrences(of: "</Message>", with: "")
            }
            throw DodoError.generic(L("Der Server hat die Aktion für „\(path)“ abgelehnt (HTTP \(response.statusCode)\(message.map { ": " + $0 } ?? "")).",
                                      "The server refused the action for “\(path)” (HTTP \(response.statusCode)\(message.map { ": " + $0 } ?? "")).")) 
        }
    }
}
