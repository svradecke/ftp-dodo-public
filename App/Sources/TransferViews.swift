import SwiftUI
import DodoCore
import DodoTransfer

/// Gesamtübersicht: Fortschritt aller aktiven Transfers, Geschwindigkeit, Restzeit.
struct QueueSummary: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        let active = app.transfers.filter { $0.record.state.isActive }
        let total = active.map(\.record.totalBytes).reduce(0, +)
        let done = active.map(\.record.transferredBytes).reduce(0, +)
        let speed = active.map(\.bytesPerSecond).reduce(0, +)
        HStack(spacing: 10) {
            if !active.isEmpty {
                ProgressView(value: total > 0 ? Double(done) / Double(total) : 0).frame(width: 110)
                    .accessibilityLabel(L("Gesamtfortschritt", "Overall progress"))
                Text(L("\(active.count) aktiv · \(Format.speed(speed)) · noch \(Format.duration(speed > 1 ? Double(total - done) / speed : nil))",
                       "\(active.count) active · \(Format.speed(speed)) · \(Format.duration(speed > 1 ? Double(total - done) / speed : nil)) left"))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Button(L("Alle pausieren", "Pause all")) { Task { await app.engine.pauseAll() } }
            }
            if app.transfers.contains(where: { $0.record.state == .paused || $0.record.state == .failed }) {
                Button(L("Alle fortsetzen", "Resume all")) { Task { await app.engine.resumeAll() } }
            }
            if app.transfers.contains(where: { $0.record.state.isFinished }) {
                Button(L("Erledigte entfernen", "Clear finished")) { Task { await app.engine.clearFinished() } }
            }
        }
    }
}

struct TransferQueueView: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        if app.transfers.isEmpty {
            ContentUnavailableView(L("Keine Übertragungen", "No transfers"), systemImage: "tray",
                                   description: Text(L("Ziehe Dateien zwischen den beiden Seiten, um sie zu übertragen.",
                                                       "Drag files between the two sides to transfer them.")))
        } else {
            List(app.transfers.reversed()) { TransferRow(snapshot: $0) }
                .listStyle(.inset)
        }
    }
}

struct TransferRow: View {
    let snapshot: TransferSnapshot
    @EnvironmentObject var app: AppState

    private var record: TransferRecord { snapshot.record }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: record.direction == .upload ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                .foregroundStyle(color)
                .accessibilityLabel(record.direction == .upload ? L("Upload", "Upload") : L("Download", "Download"))
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(record.fileName).lineLimit(1)
                    if record.priority != .normal {
                        Text(record.priority.displayName).font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                    }
                    Spacer()
                    Text(detail).font(.caption).foregroundStyle(record.state == .failed ? .red : .secondary).monospacedDigit().lineLimit(1)
                }
                if record.state == .running || record.state == .paused || record.state == .pending {
                    ProgressView(value: record.fraction)
                        .accessibilityValue("\(Int(record.fraction * 100)) %")
                }
                if let error = record.errorMessage, record.state == .failed {
                    Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
                } else {
                    Text(record.direction == .upload ? "→ \(record.remotePath)" : "→ \(record.localPath)")
                        .font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head)
                }
            }
            controls
        }
        .padding(.vertical, 2)
        .contextMenu {
            Menu(L("Priorität", "Priority")) {
                ForEach(TransferPriority.allCases.reversed(), id: \.self) { priority in
                    Button(priority.displayName) { Task { await app.engine.setPriority(priority, for: record.id) } }
                }
            }
            if record.direction == .download, record.state == .completed {
                Button(L("Im Finder zeigen", "Show in Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record.localPath)])
                }
            }
            Button(L("Aus Liste entfernen", "Remove from list")) { Task { await app.engine.remove(record.id) } }
        }
    }

    private var color: Color {
        switch record.state {
        case .completed: .green
        case .failed: .red
        case .paused, .cancelled: .secondary
        default: .accentColor
        }
    }

    private var detail: String {
        switch record.state {
        case .running:
            "\(Format.bytes(record.transferredBytes)) / \(Format.bytes(record.totalBytes)) · \(Format.speed(snapshot.bytesPerSecond)) · \(Format.duration(snapshot.remainingSeconds))"
        case .paused:
            "\(record.state.displayName) · \(Format.bytes(record.transferredBytes)) / \(Format.bytes(record.totalBytes))"
        case .completed:
            "\(record.state.displayName) · \(Format.bytes(record.totalBytes))"
        default: record.state.displayName
        }
    }

    @ViewBuilder private var controls: some View {
        HStack(spacing: 4) {
            switch record.state {
            case .running, .pending:
                iconButton("pause.fill", L("Pausieren", "Pause")) { await app.engine.pause(record.id) }
                iconButton("xmark", L("Abbrechen", "Cancel")) { await app.engine.cancel(record.id) }
            case .paused:
                iconButton("play.fill", L("Fortsetzen", "Resume")) { await app.engine.resume(record.id) }
                iconButton("xmark", L("Abbrechen", "Cancel")) { await app.engine.cancel(record.id) }
            case .failed:
                iconButton("arrow.clockwise", L("Erneut versuchen (setzt fort)", "Retry (resumes)")) { await app.engine.resume(record.id) }
                iconButton("xmark", L("Abbrechen", "Cancel")) { await app.engine.cancel(record.id) }
            case .completed, .cancelled:
                iconButton("minus.circle", L("Aus Liste entfernen", "Remove from list")) { await app.engine.remove(record.id) }
            }
        }
        .buttonStyle(.borderless)
    }

    private func iconButton(_ symbol: String, _ label: String, _ action: @escaping () async -> Void) -> some View {
        Button { Task { await action() } } label: { Image(systemName: symbol) }
            .help(label)
            .accessibilityLabel("\(label): \(record.fileName)")
    }
}

struct LogView: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        ScrollViewReader { proxy in
            List(app.logEntries) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(timeFormatter.string(from: entry.date)).foregroundStyle(.secondary).monospacedDigit()
                    Image(systemName: symbol(entry.level)).foregroundStyle(color(entry.level))
                        .accessibilityLabel(entry.level.rawValue)
                    Text(entry.message).textSelection(.enabled)
                }
                .font(.callout)
                .id(entry.id)
            }
            .listStyle(.inset)
            .onChange(of: app.logEntries.count) { _, _ in
                if let last = app.logEntries.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    private func symbol(_ level: LogEntry.Level) -> String {
        switch level {
        case .info: "info.circle"
        case .success: "checkmark.circle"
        case .warning: "exclamationmark.triangle"
        case .error: "xmark.octagon"
        }
    }

    private func color(_ level: LogEntry.Level) -> Color {
        switch level {
        case .info: .secondary
        case .success: .green
        case .warning: .orange
        case .error: .red
        }
    }
}

/// Fokus-Modus: zeigt nur die gerade laufende Übertragung, groß und ruhig.
struct FocusModeView: View {
    @ObservedObject var session: SessionModel
    @EnvironmentObject var app: AppState

    var body: some View {
        let running = app.transfers.filter { $0.record.state == .running }
        let waiting = app.transfers.filter { $0.record.state == .pending }.count
        VStack(spacing: 18) {
            if let current = running.first {
                Image(systemName: current.record.direction == .upload ? "arrow.up.circle" : "arrow.down.circle")
                    .font(.system(size: 54, weight: .light)).foregroundStyle(.tint)
                Text(current.record.fileName).font(.title2).lineLimit(1)
                ProgressView(value: current.record.fraction).frame(maxWidth: 420)
                Text("\(Format.bytes(current.record.transferredBytes)) / \(Format.bytes(current.record.totalBytes)) · \(Format.speed(current.bytesPerSecond)) · \(Format.duration(current.remainingSeconds))")
                    .foregroundStyle(.secondary).monospacedDigit()
                if running.count > 1 || waiting > 0 {
                    Text(L("\(running.count - 1) weitere aktiv, \(waiting) warten", "\(running.count - 1) more active, \(waiting) waiting"))
                        .font(.callout).foregroundStyle(.tertiary)
                }
                HStack {
                    Button(L("Pausieren", "Pause")) { Task { await app.engine.pause(current.id) } }
                    Button(L("Abbrechen", "Cancel")) { Task { await app.engine.cancel(current.id) } }
                }
            } else {
                Image(systemName: "checkmark.circle").font(.system(size: 54, weight: .light)).foregroundStyle(.green)
                Text(L("Keine aktive Übertragung", "No active transfer")).font(.title2)
            }
            Button(L("Fokus-Modus beenden", "Leave focus mode")) { session.focusMode = false }
                .keyboardShortcut(.cancelAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }
}
