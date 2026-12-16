import Foundation

enum Source {
    case me
    case others
}

struct Utterance {
    let source: Source
    let start: Double
    var end: Double
    var text: String
}

struct Settings {
    var name: String
    var locale: Locale
    var root: URL
    var captureMic: Bool

    static let defaultRoot = "~/Meetings"
    static var defaultName: String { NSFullUserName().split(separator: " ").first.map(String.init) ?? "Me" }
}

struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func stamp(_ seconds: Double) -> String {
    let total = Int(seconds)
    return total >= 3600
        ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
        : String(format: "%02d:%02d", total / 60, total % 60)
}

/// Joins consecutive results from one speaker side into a paragraph, so the transcript reads as turns.
func paragraphs(_ utterances: [Utterance]) -> [Utterance] {
    var merged: [Utterance] = []
    for next in utterances.sorted(by: { $0.start < $1.start }) {
        if let last = merged.last, last.source == next.source,
           next.start - last.end < 2, last.text.count < 400 {
            merged[merged.count - 1].text += " " + next.text
            merged[merged.count - 1].end = max(last.end, next.end)
        } else {
            merged.append(next)
        }
    }
    return merged
}
