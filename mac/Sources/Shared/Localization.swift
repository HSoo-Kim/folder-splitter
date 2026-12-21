import Foundation

/// UI language matching Windows Folder Splitter (`ko`, `en`, `zh-CN`, `ja`) plus `.system`.
enum AppLanguage: String, Codable, CaseIterable, Sendable {
    case system
    case korean = "ko"
    case english = "en"
    case chineseSimplified = "zh-Hans"
    case japanese = "ja"

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let raw = (try? c.decode(String.self))?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "system"
        switch raw {
        case "ko", "ko-kr": self = .korean
        case "en", "en-us", "en-gb": self = .english
        case "zh-hans", "zh-cn", "zh": self = .chineseSimplified
        case "ja", "ja-jp": self = .japanese
        case "system": self = .system
        default: self = .system
        }
    }

    /// Parses CLI / external values including Windows `"zh-CN"` as well as `"zh-Hans"`.
    static func parse(_ raw: String) -> AppLanguage? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "system": return .system
        case "ko", "ko-kr": return .korean
        case "en", "en-us": return .english
        case "zh-hans", "zh-cn", "zh": return .chineseSimplified
        case "ja", "ja-jp": return .japanese
        default: return nil
        }
    }

    /// Native display name shown in the language selector (matching Windows ComboBox).
    var nativeName: String {
        switch self {
        case .system: return tr("System", "시스템 설정 사용", "跟随系统", "システム設定に従う")
        case .korean: return "한국어"
        case .english: return "English"
        case .chineseSimplified: return "简体中文"
        case .japanese: return "日本語"
        }
    }

    var appleLanguageCode: String? {
        switch self {
        case .system: return nil
        case .korean: return "ko"
        case .english: return "en"
        case .chineseSimplified: return "zh-Hans"
        case .japanese: return "ja"
        }
    }
}

enum Loc {
    /// Set once at launch (and when the user changes the setting) from `AppSettings.language`.
    nonisolated(unsafe) static var language: AppLanguage = .system

    /// Concrete active language after resolving `.system` against `Locale.preferredLanguages`.
    static var resolvedLanguage: AppLanguage {
        switch language {
        case .korean, .english, .chineseSimplified, .japanese:
            return language
        case .system:
            guard let preferred = Locale.preferredLanguages.first?.lowercased() else { return .english }
            if preferred.hasPrefix("ko") { return .korean }
            if preferred.hasPrefix("zh") { return .chineseSimplified }
            if preferred.hasPrefix("ja") { return .japanese }
            return .english
        }
    }

    static var isKorean: Bool { resolvedLanguage == .korean }

    static var locale: Locale {
        switch resolvedLanguage {
        case .korean: return Locale(identifier: "ko_KR")
        case .chineseSimplified: return Locale(identifier: "zh_CN")
        case .japanese: return Locale(identifier: "ja_JP")
        case .english, .system: return Locale(identifier: "en_US")
        }
    }
}

/// 4-language inline localization matching Windows Folder Splitter (`en`, `ko`, `zh-CN`, `ja`).
@inline(__always)
func tr(_ english: String, _ korean: String, _ chinese: String, _ japanese: String) -> String {
    switch Loc.resolvedLanguage {
    case .korean: return korean
    case .chineseSimplified: return chinese
    case .japanese: return japanese
    case .english, .system: return english
    }
}

/// 2-language call sites remain supported and auto-resolve `zh-Hans` / `ja` through `UiStrings`
/// whenever the English key is mapped, falling back cleanly to English otherwise.
@inline(__always)
func tr(_ english: String, _ korean: String) -> String {
    switch Loc.resolvedLanguage {
    case .korean: return korean
    case .english, .system: return english
    case .chineseSimplified:
        return UiStrings.lookup(english)?.chinese ?? english
    case .japanese:
        return UiStrings.lookup(english)?.japanese ?? english
    }
}

/// Looks up a Windows `UiText.cs` key in the active language and formats `{0}`, `{1}`, `{0:N0}` tokens.
func uiText(_ key: String, _ args: String...) -> String {
    UiStrings.format(key, args)
}
