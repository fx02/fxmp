// Texts from ui/locales/<lang>.json (copied into the bundle by the build), with
// the web UI's rules (ui/lib.mjs makeT): flat keys, `{name}` placeholders,
// numbers grouped with a no-break space, plural texts as objects per category.

import Foundation

final class L10n {
    static let languages = ["en", "hr"]

    let lang: String
    private let dict: [String: Any]
    private let fallback: [String: Any]

    init(lang: String, dict: [String: Any], fallback: [String: Any]) {
        self.lang = lang
        self.dict = dict
        self.fallback = fallback
    }

    /// Loads `<lang>.json` and `en.json` from `folder` (missing files: no texts).
    convenience init(lang: String, folder: URL) {
        func load(_ code: String) -> [String: Any] {
            let url = folder.appendingPathComponent("\(code).json")
            guard let data = try? Data(contentsOf: url),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return [:] }
            return object
        }
        let english = load("en")
        self.init(lang: lang, dict: lang == "en" ? english : load(lang), fallback: english)
    }

    func t(_ key: String, _ params: [String: Any] = [:]) -> String {
        var value = dict[key]
        var valueLang = lang
        if value == nil {
            value = fallback[key]
            valueLang = "en"
        }
        var text: String
        switch value {
        case let s as String:
            text = s
        case let forms as [String: String]:
            let n = (params["n"] as? Int) ?? 0
            text = forms[L10n.pluralCategory(valueLang, n)] ?? forms["other"] ?? key
        default:
            return key
        }
        for (name, param) in params {
            let shown: String
            switch param {
            case let n as Int: shown = L10n.formatCount(n)
            case let n as Int64: shown = L10n.formatCount(Int(n))
            default: shown = "\(param)"
            }
            text = text.replacingOccurrences(of: "{\(name)}", with: shown)
        }
        return text
    }

    /// The language's own name ("English", "Hrvatski").
    func languageName() -> String { t("language.name") }

    static func pluralCategory(_ lang: String, _ n: Int) -> String {
        if lang == "hr" {
            let d = n % 10, dd = n % 100
            if d == 1 && dd != 11 { return "one" }
            if d >= 2 && d <= 4 && (dd < 12 || dd > 14) { return "few" }
            return "other"
        }
        return n == 1 ? "one" : "other"
    }

    /// 12340 -> "12 340" (no-break space between thousands).
    static func formatCount(_ n: Int) -> String {
        let digits = String(abs(n))
        var out = ""
        for (i, ch) in digits.enumerated() {
            if i > 0 && (digits.count - i) % 3 == 0 { out.append("\u{00A0}") }
            out.append(ch)
        }
        return n < 0 ? "-" + out : out
    }
}
