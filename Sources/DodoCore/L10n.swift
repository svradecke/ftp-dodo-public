import Foundation

/// Minimale Zweisprachigkeit (Deutsch/Englisch) ohne String-Kataloge:
/// Jeder Text steht direkt an der Verwendungsstelle in beiden Sprachen.
public enum L10n {
    public enum Language: String, Sendable { case german = "de", english = "en" }

    /// Für Tests und die Spracheinstellung überschreibbar; `nil` = Systemsprache.
    nonisolated(unsafe) public static var override: Language?

    public static var current: Language {
        if let override { return override }
        let preferred = Locale.preferredLanguages.first ?? "en"
        return preferred.hasPrefix("de") ? .german : .english
    }
}

/// Liefert den deutschen oder englischen Text passend zur aktuellen Sprache.
public func L(_ de: String, _ en: String) -> String {
    L10n.current == .german ? de : en
}
