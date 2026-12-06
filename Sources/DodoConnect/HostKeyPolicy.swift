import Foundation
import CryptoKit
import NIOCore
import NIOPosix
import NIOSSH
import DodoCore

/// Was der Nutzer bei einem unbekannten oder geänderten Server-Schlüssel zu sehen bekommt.
public struct HostKeyChallenge: Sendable, Identifiable {
    public let id = UUID()
    public let host: String
    public let port: Int
    public let keyType: String
    public let fingerprint: String
    public let verdict: HostKeyVerdict
}

/// Fragt den Nutzer; `true` = vertrauen und speichern.
public typealias HostKeyPrompt = @Sendable (HostKeyChallenge) async -> Bool

/// Host-Key-Prüfung nach dem Muster von OpenSSH:
/// bekannter Schlüssel → durchlassen, unbekannter oder geänderter → Nutzer fragen, nie stillschweigend akzeptieren.
public struct HostKeyPolicy: Sendable {
    public let store: KnownHostsStore
    public let prompt: HostKeyPrompt

    public init(store: KnownHostsStore, prompt: @escaping HostKeyPrompt) {
        self.store = store
        self.prompt = prompt
    }

    /// Wirft `hostKeyRejected` bzw. `hostKeyChanged`, wenn die Verbindung nicht aufgebaut werden darf.
    public func check(host: String, port: Int, keyType: String, fingerprint: String) async throws {
        let verdict = try store.verdict(host: host, port: port, fingerprint: fingerprint)
        if verdict == .trusted { return }
        let challenge = HostKeyChallenge(host: host, port: port, keyType: keyType, fingerprint: fingerprint, verdict: verdict)
        guard await prompt(challenge) else {
            if case .changed = verdict { throw DodoError.hostKeyChanged(host) }
            throw DodoError.hostKeyRejected
        }
        try store.trust(KnownHost(host: host, port: port, keyType: keyType, fingerprint: fingerprint))
    }

    /// SHA256-Fingerabdruck wie `ssh-keygen -lf`: "SHA256:" + Base64 ohne Füllzeichen.
    public static func fingerprint(openSSHPublicKey: String) -> (keyType: String, fingerprint: String)? {
        let parts = openSSHPublicKey.split(separator: " ")
        guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else { return nil }
        let digest = Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
        return (String(parts[0]), "SHA256:" + digest)
    }
}

/// Prüft während des SSH-Handshakes den Schlüssel gegen die bekannten Hosts.
///
/// Hier wird **nie** auf den Nutzer gewartet: Citadel begrenzt die Anmeldung fest auf 10 Sekunden, ein offener
/// Dialog würde dieses Limit reißen. Ein nicht vertrauter Schlüssel beendet den Versuch sofort und wird als
/// `pending` gemerkt; gefragt wird außerhalb des Handshakes (siehe `SFTPFileSystem.connect`).
final class HostKeyDelegate: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    struct Presented: Sendable { let keyType: String; let fingerprint: String }

    private let host: String
    private let port: Int
    private let store: KnownHostsStore
    private let lock = NSLock()
    private var _pending: Presented?

    /// Der vom Server gezeigte Schlüssel, falls er nicht vertrauenswürdig ist.
    var pending: Presented? { lock.withLock { _pending } }

    init(host: String, port: Int, store: KnownHostsStore) {
        self.host = host; self.port = port; self.store = store
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        guard let info = HostKeyPolicy.fingerprint(openSSHPublicKey: String(openSSHPublicKey: hostKey)) else {
            validationCompletePromise.fail(DodoError.hostKeyRejected)
            return
        }
        if (try? store.verdict(host: host, port: port, fingerprint: info.fingerprint)) == .trusted {
            validationCompletePromise.succeed(())
        } else {
            lock.withLock { _pending = Presented(keyType: info.keyType, fingerprint: info.fingerprint) }
            validationCompletePromise.fail(DodoError.hostKeyRejected)
        }
    }
}

/// Holt nur den Schlüssel eines noch unbekannten Servers ab und trennt sofort wieder – ohne Anmeldung.
/// Eigene, kurze Verbindung direkt über NIOSSH, damit sie garantiert geschlossen wird.
enum HostKeyProbe {
    private final class Capture: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
        let promise: EventLoopPromise<HostKeyDelegate.Presented>
        init(promise: EventLoopPromise<HostKeyDelegate.Presented>) { self.promise = promise }

        func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
            if let info = HostKeyPolicy.fingerprint(openSSHPublicKey: String(openSSHPublicKey: hostKey)) {
                promise.succeed(.init(keyType: info.keyType, fingerprint: info.fingerprint))
            } else {
                promise.fail(DodoError.hostKeyRejected)
            }
            // Der Schlüssel ist abgeholt; die Anmeldung findet in dieser Verbindung bewusst nicht statt.
            validationCompletePromise.fail(DodoError.hostKeyRejected)
        }
    }

    private final class NoAuthentication: NIOSSHClientUserAuthenticationDelegate {
        func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                    nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
            nextChallengePromise.succeed(nil)
        }
    }

    /// Meldet Verbindungsende oder Fehler, bevor ein Schlüssel ankam.
    private final class Watcher: ChannelInboundHandler {
        typealias InboundIn = Any
        let promise: EventLoopPromise<HostKeyDelegate.Presented>
        init(promise: EventLoopPromise<HostKeyDelegate.Presented>) { self.promise = promise }

        func channelInactive(context: ChannelHandlerContext) {
            promise.fail(DodoError.connectionLost)
            context.fireChannelInactive()
        }

        func errorCaught(context: ChannelHandlerContext, error: Error) {
            promise.fail(error)
            context.close(promise: nil)
        }
    }

    static func fetch(host: String, port: Int) async throws -> HostKeyDelegate.Presented {
        let group = MultiThreadedEventLoopGroup.singleton
        let promise = group.any().makePromise(of: HostKeyDelegate.Presented.self)
        let capture = Capture(promise: promise)
        let channel: Channel
        do {
            channel = try await ClientBootstrap(group: group)
                .connectTimeout(.seconds(15))
                .channelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        let configuration = SSHClientConfiguration(userAuthDelegate: NoAuthentication(), serverAuthDelegate: capture)
                        try channel.pipeline.syncOperations.addHandlers([
                            NIOSSHHandler(role: .client(configuration), allocator: channel.allocator, inboundChildChannelInitializer: nil),
                            Watcher(promise: promise),
                        ])
                    }
                }
                .connect(host: host, port: port).get()
        } catch {
            promise.fail(error)
            throw DodoError.hostUnreachable(host)
        }
        let timeout = channel.eventLoop.scheduleTask(in: .seconds(15)) { promise.fail(DodoError.hostUnreachable(host)) }
        defer {
            timeout.cancel()
            channel.close(promise: nil)
        }
        return try await promise.futureResult.get()
    }
}
