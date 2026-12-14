import Foundation
import os

enum CoreL10n {
    private static let lock = OSAllocatedUnfairLock(initialState: initialLanguage())

    private static func initialLanguage() -> String {
        if let saved = UserDefaults(suiteName: CoreConfig.bundleIdentifier)?.string(forKey: "language"),
           saved == "en" || saved == "ja" {
            return saved
        }
        return Locale.preferredLanguages.first?.lowercased().hasPrefix("ja") == true ? "ja" : "en"
    }

    static var language: String {
        lock.withLock { $0 }
    }

    static var isEnglish: Bool {
        language == "en"
    }

    static func setLanguage(_ value: String) {
        let normalized = value == "en" ? "en" : "ja"
        lock.withLock { $0 = normalized }
        UserDefaults(suiteName: CoreConfig.bundleIdentifier)?.set(normalized, forKey: "language")
    }

    static func text(ja: String, en: String) -> String {
        isEnglish ? en : ja
    }
}
