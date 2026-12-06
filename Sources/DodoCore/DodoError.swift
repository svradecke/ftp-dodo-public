import Foundation

/// Fehler, die dem Nutzer gezeigt werden. Jeder Fall hat eine klare Meldung und, wo sinnvoll, einen Lösungshinweis –
/// technische Details der Bibliotheken landen nur im Protokoll.
public enum DodoError: LocalizedError, Equatable, Sendable {
    case authenticationFailed
    case hostUnreachable(String)
    case hostKeyRejected
    case hostKeyChanged(String)
    case permissionDenied(String)
    case notFound(String)
    case connectionLost
    case notConnected
    case unsupported(String)
    case keyFileUnreadable(String)
    case keyFormatUnsupported
    case keyPassphraseWrong
    case rsaKeyRejected
    case alreadyExists(String)
    case localFile(String)
    case cancelled
    /// Nach der Übertragung stimmen Größe oder Prüfsumme nicht mit der Quelle überein.
    case verificationFailed(String)
    /// Die Quelldatei wurde während der Übertragung geändert.
    case sourceChanged(String)
    case generic(String)

    public var errorDescription: String? {
        switch self {
        case .authenticationFailed:
            L("Anmeldung fehlgeschlagen. Benutzername, Passwort oder Schlüssel wurden vom Server abgelehnt.",
              "Sign-in failed. The server rejected the user name, password or key.")
        case .hostUnreachable(let host):
            L("Der Server „\(host)“ ist nicht erreichbar.", "The server “\(host)” cannot be reached.")
        case .hostKeyRejected:
            L("Die Verbindung wurde abgebrochen, weil dem Server-Schlüssel nicht vertraut wurde.",
              "The connection was cancelled because the server key was not trusted.")
        case .hostKeyChanged(let host):
            L("Der Schlüssel des Servers „\(host)“ hat sich geändert. Die Verbindung wurde aus Sicherheitsgründen abgebrochen.",
              "The key of server “\(host)” has changed. The connection was cancelled for security reasons.")
        case .permissionDenied(let path):
            L("Keine Berechtigung für „\(path)“.", "Permission denied for “\(path)”.")
        case .notFound(let path):
            L("„\(path)“ wurde nicht gefunden.", "“\(path)” was not found.")
        case .connectionLost:
            L("Die Verbindung zum Server wurde unterbrochen.", "The connection to the server was lost.")
        case .notConnected:
            L("Es besteht keine Verbindung zu diesem Server.", "There is no connection to this server.")
        case .unsupported(let what):
            L("\(what) wird noch nicht unterstützt.", "\(what) is not supported yet.")
        case .keyFileUnreadable(let path):
            L("Die Schlüsseldatei „\(path)“ kann nicht gelesen werden.", "The key file “\(path)” cannot be read.")
        case .keyFormatUnsupported:
            L("Dieses Schlüsselformat wird nicht unterstützt. Unterstützt werden Ed25519-Schlüssel im OpenSSH-Format (RSA nur bei älteren Servern).",
              "This key format is not supported. Ed25519 keys in OpenSSH format are supported (RSA only with older servers).")
        case .keyPassphraseWrong:
            L("Der Schlüssel konnte nicht entsperrt werden. Bitte die Passphrase prüfen.",
              "The key could not be unlocked. Please check the passphrase.")
        case .rsaKeyRejected:
            L("Der Server hat den RSA-Schlüssel abgelehnt. ftp-dodo signiert RSA-Schlüssel derzeit nur mit dem älteren Verfahren „ssh-rsa“ (SHA-1), das aktuelle Server nicht mehr annehmen.",
              "The server rejected the RSA key. ftp-dodo currently signs RSA keys only with the older “ssh-rsa” (SHA-1) scheme, which current servers no longer accept.")
        case .alreadyExists(let path):
            L("„\(path)“ existiert bereits.", "“\(path)” already exists.")
        case .localFile(let message):
            L("Lokaler Dateifehler: \(message)", "Local file error: \(message)")
        case .verificationFailed(let path):
            L("„\(path)“ ist nach der Übertragung nicht identisch mit der Quelle. Die fehlerhafte Kopie wurde verworfen.",
              "“\(path)” is not identical to the source after the transfer. The faulty copy was discarded.")
        case .sourceChanged(let path):
            L("„\(path)“ wurde während der Übertragung geändert. Die unvollständige Kopie wurde verworfen.",
              "“\(path)” was modified during the transfer. The incomplete copy was discarded.")
        case .cancelled:
            L("Der Vorgang wurde abgebrochen.", "The operation was cancelled.")
        case .generic(let message):
            message
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .hostUnreachable:
            L("Prüfe Adresse, Port und deine Netzwerkverbindung.", "Check the address, port and your network connection.")
        case .hostKeyChanged:
            L("Wenn der Server neu aufgesetzt wurde, entferne den alten Schlüssel in den Einstellungen unter „Sicherheit“ und verbinde dich erneut. Andernfalls könnte jemand die Verbindung abfangen.",
              "If the server was reinstalled, remove the old key in Settings under “Security” and reconnect. Otherwise someone may be intercepting the connection.")
        case .connectionLost:
            L("Unterbrochene Übertragungen lassen sich in der Warteschlange fortsetzen.",
              "Interrupted transfers can be resumed from the queue.")
        case .authenticationFailed:
            L("Prüfe die Zugangsdaten im Bookmark.", "Check the credentials in the bookmark.")
        case .verificationFailed, .sourceChanged:
            L("„Erneut versuchen“ überträgt die Datei von vorn.", "“Retry” transfers the file from the start.")
        case .rsaKeyRejected:
            L("Verwende einen Ed25519-Schlüssel (ssh-keygen -t ed25519) oder die Anmeldung per Passwort.",
              "Use an Ed25519 key (ssh-keygen -t ed25519) or password sign-in.")
        default: nil
        }
    }

    /// Meldung plus Lösungshinweis in einem Text – für Protokoll und Warteschlange.
    public var fullMessage: String {
        [errorDescription, recoverySuggestion].compactMap { $0 }.joined(separator: " ")
    }
}

public extension Error {
    /// Nutzerfreundliche Meldung für beliebige Fehler.
    var userMessage: String {
        if let dodo = self as? DodoError { return dodo.fullMessage }
        return (self as? LocalizedError)?.errorDescription ?? localizedDescription
    }
}
