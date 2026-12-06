import SwiftUI
import AppKit
import DodoCore
import DodoTransfer

extension Color {
    /// Farbe aus "#RRGGBB".
    init(hex: String) {
        let value = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x3B82F6
        self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
}

/// Kleine native Dialoge (NSAlert). Bewusst AppKit: modal, tastaturbedienbar und VoiceOver-tauglich ohne eigenen Code.
@MainActor
enum Prompt {
    static func text(title: String, message: String = "", defaultValue: String = "", secure: Bool = false,
                     confirm: String = L("OK", "OK")) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: L("Abbrechen", "Cancel"))
        let field: NSTextField = secure ? NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
                                        : NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = defaultValue
        field.setAccessibilityLabel(title)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        if secure {
            // Passworteingabe nie in Screenshots/Freigaben. Erst das Layout erzwingen: NSAlert richtet sein Fenster
            // sonst erst beim Anzeigen ein und setzt die Einstellung dabei zurück.
            alert.layout()
            alert.window.sharingType = .none
        }
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    static func confirm(title: String, message: String, confirm: String, destructive: Bool = false) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = destructive ? .warning : .informational
        let button = alert.addButton(withTitle: confirm)
        button.hasDestructiveAction = destructive
        alert.addButton(withTitle: L("Abbrechen", "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Rückfrage zu versteckten Einträgen in Ordnern. Vorgabe (↩) ist das Auslassen: So landet nichts
    /// unbemerkt auf dem Server. `nil` = abgebrochen.
    static func hiddenFiles(_ finding: HiddenFinding, direction: TransferDirection, canRemember: Bool)
        -> (include: Bool, remember: Bool)? {
        let alert = NSAlert()
        alert.messageText = direction == .upload
            ? L("Versteckte Dateien mit hochladen?", "Upload hidden files too?")
            : L("Versteckte Dateien mit herunterladen?", "Download hidden files too?")
        var names = finding.names.prefix(8).joined(separator: "\n")
        if finding.names.count > 8 { names += "\n" + L("… und \(finding.names.count - 8) weitere", "… and \(finding.names.count - 8) more") }
        alert.informativeText = L("Die ausgewählten Ordner enthalten versteckte Einträge (\(finding.files) Datei(en)):\n\n\(names)",
                                  "The selected folders contain hidden items (\(finding.files) file(s)):\n\n\(names)")
        alert.addButton(withTitle: L("Auslassen", "Leave Out"))
        alert.addButton(withTitle: L("Mitkopieren", "Copy Them"))
        alert.addButton(withTitle: L("Abbrechen", "Cancel")).keyEquivalent = "\u{1b}"
        if canRemember {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = L("Für dieses Bookmark merken", "Remember for this bookmark")
        }
        let response = alert.runModal()
        guard response != .alertThirdButtonReturn else { return nil }
        return (response == .alertSecondButtonReturn, alert.suppressionButton?.state == .on)
    }

    static func info(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: L("OK", "OK"))
        alert.runModal()
    }

    static func chooseFolder(title: String, start: URL? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = start
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// Gibt Zugriff auf das NSWindow einer SwiftUI-Ansicht (für `sharingType`, Tabbing usw.).
struct WindowAccessor: NSViewRepresentable {
    let configure: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { if let window = view.window { configure(window) } }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { if let window = view.window { configure(window) } }
    }
}

extension View {
    /// Blendet das Fenster in Screenshots und Bildschirmfreigaben aus, wenn `hidden` gesetzt ist.
    func screenCaptureProtected(_ hidden: Bool) -> some View {
        background(WindowAccessor { $0.sharingType = hidden ? .none : .readOnly })
    }
}

/// Merkt sich Größe und Position eines Fensters und stellt sie beim nächsten Öffnen wieder her.
/// Eigene Ablage statt `setFrameAutosaveName`: Der Name darf dort nur von einem Fenster zugleich benutzt werden,
/// ftp-dodo hat aber mehrere gleichartige Fenster.
struct WindowFrameMemory: NSViewRepresentable {
    let name: String

    func makeNSView(context: Context) -> NSView { TrackingView(name: name) }
    func updateNSView(_ view: NSView, context: Context) {}

    final class TrackingView: NSView {
        private let key: String
        private var observers: [NSObjectProtocol] = []
        private var tracking = false

        init(name: String) {
            key = "windowFrame.\(name)"
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) wird nicht verwendet") }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            tracking = false
            guard let window else { return }
            restore(window)
            // SwiftUI setzt die Standardgröße teils erst nach dem Einhängen – deshalb danach noch einmal,
            // und erst dann mit dem Mitschreiben beginnen.
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window else { return }
                self.restore(window)
                self.tracking = true
            }
            let center = NotificationCenter.default
            for notification in [NSWindow.didEndLiveResizeNotification, NSWindow.didMoveNotification,
                                 NSWindow.didResizeNotification, NSWindow.willCloseNotification] {
                observers.append(center.addObserver(forName: notification, object: window, queue: .main) { [weak self] note in
                    guard let window = note.object as? NSWindow else { return }
                    MainActor.assumeIsolated { self?.save(window) }
                })
            }
        }

        private func save(_ window: NSWindow) {
            guard tracking, !window.styleMask.contains(.fullScreen), !window.isMiniaturized, window.isVisible else { return }
            UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: key)
        }

        private func restore(_ window: NSWindow) {
            guard let stored = UserDefaults.standard.string(forKey: key) else { return }
            var frame = NSRectFromString(stored)
            guard frame.width >= 200, frame.height >= 150 else { return }
            // Nur wiederherstellen, wenn das Fenster auf einem angeschlossenen Bildschirm gut erreichbar wäre.
            guard let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersection(frame).width >= 120
                && $0.visibleFrame.intersection(frame).height >= 120 }) else { return }
            frame.size.width = min(frame.width, screen.visibleFrame.width)
            frame.size.height = min(frame.height, screen.visibleFrame.height)
            // Ein weiteres Fenster derselben Art leicht versetzen, damit es das vorhandene nicht genau verdeckt.
            let others = NSApp.windows.filter { $0 !== window && $0.isVisible && $0.tabbedWindows?.contains(window) != true }
            while others.contains(where: { abs($0.frame.minX - frame.minX) < 2 && abs($0.frame.maxY - frame.maxY) < 2 }) {
                frame.origin.x += 26
                frame.origin.y -= 26
            }
            if window.frame != frame { window.setFrame(frame, display: true) }
        }
    }
}

extension View {
    /// Fenstergröße und -position unter `name` merken und beim nächsten Öffnen wiederherstellen.
    func rememberWindowFrame(_ name: String) -> some View {
        background(WindowFrameMemory(name: name))
    }
}

/// Merkt sich die Lage eines Teilers in `HSplitView`/`VSplitView` und stellt sie beim nächsten Öffnen wieder her.
/// Die Ansicht wird als Hintergrund in eines der Teilfenster gehängt und sucht sich von dort das umgebende NSSplitView.
struct SplitPositionMemory: NSViewRepresentable {
    enum Mode {
        /// Anteil des ersten Teilfensters an der Gesamtbreite (für links/rechts).
        case leadingFraction
        /// Feste Höhe bzw. Breite des letzten Teilfensters in Punkt (für die Leiste unten).
        case trailingLength
    }

    let name: String
    let mode: Mode

    func makeNSView(context: Context) -> NSView { TrackingView(name: name, mode: mode) }
    func updateNSView(_ view: NSView, context: Context) {}

    final class TrackingView: NSView {
        private let key: String
        private let mode: Mode
        private var observer: NSObjectProtocol?
        private var tracking = false

        init(name: String, mode: Mode) {
            key = "splitPosition.\(name)"
            self.mode = mode
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) wird nicht verwendet") }

        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

        private var splitView: NSSplitView? {
            var view = superview
            while let current = view {
                if let split = current as? NSSplitView { return split }
                view = current.superview
            }
            return nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            tracking = false
            guard window != nil else { return }
            // Erst nach dem ersten Layout hat das NSSplitView seine Größe; danach noch einmal, weil SwiftUI die
            // Idealgrößen der Teilfenster nachträglich anwendet. Mitgeschrieben wird erst danach.
            DispatchQueue.main.async { [weak self] in self?.restore() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, let split = self.splitView else { return }
                self.restore()
                self.tracking = true
                self.observer = NotificationCenter.default.addObserver(
                    forName: NSSplitView.didResizeSubviewsNotification, object: split, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.save() }
                }
            }
        }

        private func total(_ split: NSSplitView) -> CGFloat {
            (split.isVertical ? split.bounds.width : split.bounds.height) - split.dividerThickness
        }

        private func length(_ view: NSView, in split: NSSplitView) -> CGFloat {
            split.isVertical ? view.frame.width : view.frame.height
        }

        private func save() {
            guard tracking, let split = splitView, split.arrangedSubviews.count == 2, total(split) > 100,
                  let first = split.arrangedSubviews.first, let last = split.arrangedSubviews.last else { return }
            switch mode {
            case .leadingFraction: UserDefaults.standard.set(Double(length(first, in: split) / total(split)), forKey: key)
            case .trailingLength: UserDefaults.standard.set(Double(length(last, in: split)), forKey: key)
            }
        }

        private func restore() {
            guard let split = splitView, split.arrangedSubviews.count == 2, total(split) > 100,
                  let stored = UserDefaults.standard.object(forKey: key) as? Double, stored > 0 else { return }
            let position: CGFloat
            switch mode {
            case .leadingFraction: position = total(split) * min(max(CGFloat(stored), 0.05), 0.95)
            case .trailingLength: position = total(split) - CGFloat(stored)
            }
            guard position > 0, let first = split.arrangedSubviews.first, abs(length(first, in: split) - position) > 1 else { return }
            split.setPosition(position, ofDividerAt: 0)
        }
    }
}

extension View {
    /// Lage des Teilers im umgebenden Split-View unter `name` merken.
    func rememberSplitPosition(_ name: String, _ mode: SplitPositionMemory.Mode) -> some View {
        background(SplitPositionMemory(name: name, mode: mode))
    }
}

let shortDateFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    formatter.doesRelativeDateFormatting = true
    return formatter
}()

let timeFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateStyle = .none
    formatter.timeStyle = .medium
    return formatter
}()
