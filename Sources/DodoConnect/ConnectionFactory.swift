import Foundation
import DodoCore

/// Baut aus einem Bookmark die passende Verbindung. Das Geheimnis kommt aus dem `SecretStore` (Schlüsselbund).
public enum ConnectionFactory {
    public static func connect(bookmark: Bookmark, secrets: SecretStore, hostKeyPolicy: HostKeyPolicy,
                               strictSSHHostKeys: Bool = false,
                               sshPrompt: @escaping SSHPromptHandler = { _ in nil }) async throws -> RemoteFileSystem {
        guard bookmark.kind.isImplemented else { throw DodoError.unsupported(bookmark.kind.displayName) }
        let host = bookmark.host.trimmingCharacters(in: .whitespaces)
        let secret = try secrets.secret(for: bookmark.keychainAccount) ?? ""
        let useTLS = !bookmark.plainHTTP

        switch bookmark.kind {
        case .sftp:
            if bookmark.authMethod == .systemSSH {
                return try await SystemSSHFileSystem.connect(host: host, port: bookmark.port, username: bookmark.username,
                                                             identityFile: bookmark.privateKeyPath,
                                                             strictHostKeys: strictSSHHostKeys, prompt: sshPrompt)
            }
            let credentials = SFTPCredentials(username: bookmark.username, secret: secret,
                                              privateKeyPath: bookmark.authMethod == .privateKey ? bookmark.privateKeyPath : nil)
            return try await SFTPFileSystem.connect(host: host, port: bookmark.port, credentials: credentials, hostKeyPolicy: hostKeyPolicy)

        case .ftp, .ftps:
            let fs = FTPFileSystem(host: host, port: bookmark.port, username: bookmark.username, password: secret,
                                   useTLS: bookmark.kind == .ftps, allowInvalidCertificate: bookmark.allowInvalidCertificate)
            try await fs.connect()
            return fs

        case .webdav, .nextcloud:
            // Nextcloud legt die Dateien eines Benutzers unter einem festen WebDAV-Pfad ab.
            let home = bookmark.kind == .nextcloud ? "/remote.php/dav/files/\(bookmark.username)" : "/"
            let fs = try WebDAVFileSystem(host: host, port: bookmark.port, useTLS: useTLS, username: bookmark.username,
                                          password: secret, homePath: home, supportsMtimeHeader: bookmark.kind == .nextcloud,
                                          allowInvalidCertificate: bookmark.allowInvalidCertificate)
            try await fs.connect()
            return fs

        case .s3, .b2:
            let fs = try S3FileSystem(endpoint: host, port: bookmark.port, useTLS: useTLS, region: region(for: bookmark),
                                      accessKey: bookmark.username, secretKey: secret,
                                      allowInvalidCertificate: bookmark.allowInvalidCertificate)
            try await fs.connect()
            return fs

        case .googleDrive, .oneDrive, .dropbox:
            throw DodoError.unsupported(bookmark.kind.displayName)
        }
    }

    /// Region für die S3-Signatur. Bei Backblaze und AWS steckt sie im Hostnamen (`s3.<region>.…`).
    static func region(for bookmark: Bookmark) -> String {
        if !bookmark.region.isEmpty { return bookmark.region }
        let labels = bookmark.host.lowercased().split(separator: ".")
        if labels.count >= 3, labels[0] == "s3", labels[1] != "amazonaws" { return String(labels[1]) }
        return "us-east-1"
    }
}
