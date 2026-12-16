import Foundation
import FoundationModels

/// The languages offered in the app. The command line accepts any locale the speech models support.
enum MeetingLanguage: String, CaseIterable {
    case english = "en-US"
    case hindi = "hi-IN"
    case gujarati = "gu-IN"
    case indianMix = "mul-IN"

    /// Any English locale maps to the one English entry, because the regional models transcribe almost identically.
    init(locale: Locale) {
        self = Self.allCases.first { $0.locale.language.languageCode == locale.language.languageCode } ?? .english
    }

    var locale: Locale { Locale(identifier: rawValue) }

    var name: String {
        switch self {
        case .english: "English"
        case .hindi: "Hindi"
        case .gujarati: "Gujarati"
        case .indianMix: "Multiple Languages (India)"
        }
    }

    var menuTitle: String {
        if case .unavailable = SummarySupport(locale: locale) { "\(name), transcript only" } else { name }
    }
}

/// Whether the on-device model can be trusted to summarize a language.
/// On Hindi and Gujarati test meetings it invented dates and amounts, which is worse than no summary.
enum SummarySupport: Equatable {
    case full
    case caution(String)
    case unavailable(String)

    init(locale: Locale) {
        let code = locale.language.languageCode?.identifier ?? ""
        if code == "mul" {
            self = .caution("Task owners, numbers, and dates can be wrong in a mixed-language summary. Check them against the transcript.")
        } else if SystemLanguageModel.default.supportsLocale(locale) {
            self = .full
        } else {
            let name = Locale(identifier: "en").localizedString(forLanguageCode: code) ?? "this language"
            self = .unavailable("No summary, because the on-device model gets dates and amounts wrong in \(name). The full transcript is below.")
        }
    }
}
