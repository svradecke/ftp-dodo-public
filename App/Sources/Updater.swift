import SwiftUI
import Sparkle
import DodoCore

/// Eingebauter Updater (Sparkle) für den Direktvertrieb: fragt die Versionsliste ab, lädt eine neuere Fassung,
/// prüft ihre Signatur und ersetzt die App. Fehlen Adresse oder Schlüssel in der Info.plist, bleibt er aus –
/// dann gibt es weder Menüpunkt noch Einstellung, und die App nimmt von sich aus keinen Kontakt auf.
@MainActor
final class UpdaterModel: ObservableObject {
    static let shared = UpdaterModel()

    private let controller: SPUStandardUpdaterController?
    @Published private(set) var canCheck = false

    var isAvailable: Bool { controller != nil }

    /// Trägt die App eine Adresse der Versionsliste und den öffentlichen Schlüssel? Nur dann gibt es den Updater.
    nonisolated static var isConfigured: Bool {
        func info(_ key: String) -> String { (Bundle.main.object(forInfoDictionaryKey: key) as? String) ?? "" }
        return !info("SUFeedURL").isEmpty && !info("SUPublicEDKey").isEmpty
    }

    /// „Automatisch nach Updates suchen“. Sparkle merkt sich die Wahl selbst und fragt beim zweiten Start einmal nach.
    var automaticChecks: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set {
            objectWillChange.send()
            controller?.updater.automaticallyChecksForUpdates = newValue
        }
    }

    var lastCheck: Date? { controller?.updater.lastUpdateCheckDate }

    private init() {
        guard Self.isConfigured else {
            controller = nil
            return
        }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
        self.controller = controller
        controller.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
    }

    private var started = false

    /// Startet den Updater – erst, wenn das Hauptfenster da ist. Beim zweiten Start fragt Sparkle, ob regelmäßig
    /// gesucht werden soll; käme diese Nachfrage vor dem Hauptfenster, öffnete SwiftUI das Hauptfenster nicht mehr.
    func start() {
        guard let controller, !started else { return }
        started = true
        controller.startUpdater()
    }

    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }
}

/// Menüpunkt „Nach Updates suchen …“ im Programm-Menü.
struct UpdateMenuButton: View {
    @ObservedObject private var updater = UpdaterModel.shared

    var body: some View {
        if updater.isAvailable {
            Button(L("Nach Updates suchen …", "Check for Updates…")) { updater.checkForUpdates() }
                .disabled(!updater.canCheck)
        }
    }
}

/// Abschnitt „Aktualisierung“ in den Einstellungen.
struct UpdateSettingsSection: View {
    @ObservedObject private var updater = UpdaterModel.shared

    var body: some View {
        if updater.isAvailable {
            Section(L("Aktualisierung", "Updates")) {
                Toggle(L("Automatisch nach Updates suchen", "Check for updates automatically"),
                       isOn: Binding(get: { updater.automaticChecks }, set: { updater.automaticChecks = $0 }))
                HStack {
                    Button(L("Jetzt suchen", "Check Now")) { updater.checkForUpdates() }
                        .disabled(!updater.canCheck)
                    if let last = updater.lastCheck {
                        Text(L("Zuletzt geprüft: \(shortDateFormatter.string(from: last))",
                               "Last checked: \(shortDateFormatter.string(from: last))"))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                Text(L("Dabei ruft ftp-dodo nur die Versionsliste des Herstellers ab. Es werden keine Angaben über dich oder deinen Mac gesendet. Jedes Update wird vor der Installation auf seine Signatur geprüft.",
                       "ftp-dodo only fetches the developer’s version list. No information about you or your Mac is sent. Every update’s signature is verified before it is installed."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
