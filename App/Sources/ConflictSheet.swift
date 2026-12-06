import SwiftUI
import DodoCore
import DodoTransfer

/// Offene Rückfrage „Datei ist am Ziel schon vorhanden“. Die wartende Übertragung läuft erst weiter,
/// wenn `answer` aufgerufen wurde – genau einmal, auch wenn das Blatt anders geschlossen wird.
@MainActor
final class ConflictPrompt: Identifiable {
    let id = UUID()
    let conflicts: [TransferConflict]
    let direction: TransferDirection
    /// Wie viele Dateien insgesamt übertragen werden sollen (für die Überschrift).
    let total: Int
    private var continuation: CheckedContinuation<[UUID: ConflictChoice]?, Never>?

    init(conflicts: [TransferConflict], direction: TransferDirection, total: Int,
         continuation: CheckedContinuation<[UUID: ConflictChoice]?, Never>) {
        self.conflicts = conflicts; self.direction = direction; self.total = total
        self.continuation = continuation
    }

    /// `nil` = abgebrochen, es wird nichts übertragen.
    func answer(_ choices: [UUID: ConflictChoice]?) {
        continuation?.resume(returning: choices)
        continuation = nil
    }
}

struct ConflictSheet: View {
    let prompt: ConflictPrompt
    @Environment(\.dismiss) private var dismiss
    @State private var choices: [UUID: ConflictChoice] = [:]

    private var targetSide: String { prompt.direction == .upload ? L("Server", "Server") : L("Mac", "Mac") }
    private var sourceSide: String { prompt.direction == .upload ? L("Mac", "Mac") : L("Server", "Server") }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.bold())
            Text(L("Wähle, was mit diesen Dateien geschehen soll. Ersetzt wird eine Datei erst, wenn die neue vollständig übertragen und geprüft ist.",
                   "Choose what should happen to these files. A file is replaced only once the new one has been transferred completely and verified."))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Text(L("Für alle:", "For all:"))
                Button(L("Ersetzen", "Replace")) { setAll { _ in .replace } }
                Button(L("Überspringen", "Skip")) { setAll { _ in .skip } }
                Button(L("Beide behalten", "Keep both")) { setAll { _ in .keepBoth } }
                Button(L("Nur neuere ersetzen", "Replace newer only")) { setAll { $0.sourceIsNewer ? .replace : .skip } }
                    .help(L("Ersetzt nur, wo die Quelle neuer ist als die vorhandene Datei; alles andere wird übersprungen.",
                            "Replaces only where the source is newer than the existing file; everything else is skipped."))
            }
            .controlSize(.small)

            List(prompt.conflicts) { conflict in
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(conflict.targetPath)
                            .font(.body.monospaced()).lineLimit(1).truncationMode(.head)
                            .help(conflict.targetPath)
                        Text("\(sourceSide): \(describe(conflict.sourceSize, conflict.sourceModified))\(conflict.sourceIsNewer ? " · " + L("neuer", "newer") : "")")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("\(targetSide): \(describe(conflict.targetSize, conflict.targetModified))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Picker(L("Aktion für \(conflict.record.fileName)", "Action for \(conflict.record.fileName)"),
                           selection: Binding(get: { choices[conflict.id] ?? .skip }, set: { choices[conflict.id] = $0 })) {
                        ForEach(ConflictChoice.allCases) { Text($0.displayName).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 150)
                }
                .padding(.vertical, 2)
            }
            .frame(minHeight: 160, idealHeight: 260)

            HStack {
                Text(summary).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(L("Abbrechen", "Cancel"), role: .cancel) { prompt.answer(nil); dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L("Übertragen", "Transfer")) { prompt.answer(choices); dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 640, idealWidth: 720, minHeight: 420)
        .onAppear {
            // Vorbelegung: nichts überschreiben, was der Nutzer nicht ausdrücklich bestätigt hat.
            for conflict in prompt.conflicts where choices[conflict.id] == nil { choices[conflict.id] = .skip }
        }
        .onDisappear { prompt.answer(nil) }
    }

    private var title: String {
        let count = prompt.conflicts.count
        if prompt.total == 1 {
            return L("Diese Datei ist auf dem \(targetSide) schon vorhanden", "This file already exists on the \(targetSide)")
        }
        return L("\(count) von \(prompt.total) Dateien sind auf dem \(targetSide) schon vorhanden",
                 "\(count) of \(prompt.total) files already exist on the \(targetSide)")
    }

    private var summary: String {
        let values = prompt.conflicts.map { choices[$0.id] ?? .skip }
        let replace = values.filter { $0 == .replace }.count
        let skip = values.filter { $0 == .skip }.count
        let both = values.filter { $0 == .keepBoth }.count
        return L("\(replace) ersetzen · \(skip) überspringen · \(both) beide behalten",
                 "\(replace) replace · \(skip) skip · \(both) keep both")
    }

    private func setAll(_ choice: (TransferConflict) -> ConflictChoice) {
        for conflict in prompt.conflicts { choices[conflict.id] = choice(conflict) }
    }

    private func describe(_ size: Int64, _ date: Date?) -> String {
        let when = date.map { shortDateFormatter.string(from: $0) } ?? L("Datum unbekannt", "date unknown")
        return "\(Format.bytes(size)), \(when)"
    }
}
