import Foundation

enum Stage {
    case transcribing(who: String, seconds: Double)
    case summarizing(String)

    var detail: String {
        switch self {
        case .transcribing(let who, let seconds): "transcribing \(who), \(stamp(seconds))"
        case .summarizing(let text): text
        }
    }
}

struct NotesResult {
    let notes: URL
    /// Why the notes have no summary, or nil when they have one.
    let missingSummary: String?
}

private let pendingSummary = "Summary in progress."

func newSessionFolder(in root: URL, at date: Date = Date()) throws -> URL {
    let name = folderNameFormatter().string(from: date)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    var folder = root.appendingPathComponent(name)
    var suffix = 2
    while FileManager.default.fileExists(atPath: folder.path) {
        folder = root.appendingPathComponent("\(name)-\(suffix)")
        suffix += 1
    }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    return folder
}

func sessionTracks(in folder: URL) -> [(URL, Source)] {
    [(folder.appendingPathComponent("others.caf"), .others), (folder.appendingPathComponent("me.caf"), .me)]
}

/// Transcribes the tracks, writes notes.md with the transcript, then adds the summary.
func process(
    folder: URL,
    tracks: [(URL, Source)],
    settings: Settings,
    progress: @escaping @Sendable (Stage) -> Void
) async throws -> NotesResult {
    let notesURL = folder.appendingPathComponent("notes.md")
    var utterances: [Utterance] = []
    for (url, source) in tracks where FileManager.default.fileExists(atPath: url.path) {
        let who = source == .me ? settings.name : "others"
        utterances += try await transcribe(url, source: source, locale: settings.locale) {
            progress(.transcribing(who: who, seconds: $0))
        }
    }
    let turns = paragraphs(utterances)

    func write(_ summary: Summary?, status: String = "") throws {
        try renderNotes(
            title: "Meeting notes, \(folder.lastPathComponent)",
            turns: turns, name: settings.name, summary: summary, summaryStatus: status
        ).write(to: notesURL, atomically: true, encoding: .utf8)
    }

    guard !turns.isEmpty else {
        try write(nil, status: "No speech was found in the recording.")
        return NotesResult(notes: notesURL, missingSummary: nil)
    }
    var caution = ""
    switch SummarySupport(locale: settings.locale) {
    case .full:
        break
    case .caution(let text):
        caution = text
    case .unavailable(let reason):
        try write(nil, status: reason)
        return NotesResult(notes: notesURL, missingSummary: reason)
    }
    try write(nil, status: pendingSummary)
    do {
        let summary = try await Summarizer(name: settings.name, progress: { progress(.summarizing($0)) }).summarize(turns)
        try write(summary, status: caution)
        return NotesResult(notes: notesURL, missingSummary: nil)
    } catch {
        try write(nil, status: "Summary failed: \(error.localizedDescription)")
        return NotesResult(notes: notesURL, missingSummary: error.localizedDescription)
    }
}

struct Meeting {
    let folder: URL
    let date: Date
    let isFinished: Bool

    var notes: URL { folder.appendingPathComponent("notes.md") }
}

/// Session folders are named after their start time, with a suffix when two start in the same minute.
func sessionDate(_ folder: URL) -> Date? {
    folderNameFormatter().date(from: String(folder.lastPathComponent.prefix(15)))
}

func meetingTitle(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    formatter.doesRelativeDateFormatting = true
    return formatter.string(from: date)
}

private func folderNameFormatter() -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd_HHmm"
    return formatter
}

func recentMeetings(in root: URL, limit: Int) -> [Meeting] {
    let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
    return folders
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }
        .compactMap { folder in sessionDate(folder).map { (folder, $0) } }
        .prefix(limit)
        .map { folder, date in
            let notes = try? String(contentsOf: folder.appendingPathComponent("notes.md"), encoding: .utf8)
            return Meeting(folder: folder, date: date, isFinished: notes.map { !$0.prefix(400).contains("_\(pendingSummary)_") } ?? false)
        }
}
