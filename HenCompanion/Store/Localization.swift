import Foundation

/// Язык интерфейса. `system` следует за языком устройства.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system, ru, en

    static let storageKey = "app_language"
    var id: String { rawValue }

    static var selected: AppLanguage {
        AppLanguage(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? .system
    }

    /// Русский для русскоязычной системы, английский для всех остальных.
    static var isRussian: Bool {
        switch selected {
        case .ru: return true
        case .en: return false
        case .system: return Locale.preferredLanguages.first?.hasPrefix("ru") ?? false
        }
    }

    static var locale: Locale { Locale(identifier: isRussian ? "ru_RU" : "en_US") }

    var title: String {
        switch self {
        case .system: return L("Системный", "System")
        case .ru: return "Русский"
        case .en: return "English"
        }
    }
}

/// Возвращает строку на выбранном языке.
func L(_ ru: String, _ en: String) -> String {
    AppLanguage.isRussian ? ru : en
}
