import Foundation

enum AppLanguage: String {
    case chinese = "zh"
    case english = "en"
}

enum L10n {
    static let defaultsKey = "SN.language"
    static var current: AppLanguage {
        AppLanguage(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .chinese
    }
}

/// 行内双语：L("中文", "English")。语言切换后视图重绘即可生效。
func L(_ zh: String, _ en: String) -> String {
    L10n.current == .chinese ? zh : en
}
