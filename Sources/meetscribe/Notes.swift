import Foundation

/// Renders the notes file. `summary` is nil while the summary is pending or when there is none.
/// `summaryStatus` says why, or carries a caution about the summary.
func renderNotes(title: String, turns: [Utterance], name: String, summary: Summary?, summaryStatus: String) -> String {
    var out = "# \(title)\n\n"
    if !summaryStatus.isEmpty {
        out += "_\(summaryStatus)_\n\n"
    }
    if let summary {
        let sections = summary.sections
        let mark: (Section) -> String = { sections.count > 1 ? " [\(stamp($0.start))]" : "" }
        out += "## Overview\n\n\(summary.overview)\n\n"
        out += "## Action items\n\n" + list(unique(sections.flatMap { section in
            (section.notes?.actionItems ?? []).map { item in
                "**\(item.owner)**: \(item.task)" + (item.due.isEmpty ? "" : " (due \(item.due))") + mark(section)
            }
        }))
        out += "## Decisions\n\n" + list(unique(sections.flatMap { section in
            (section.notes?.decisions ?? []).map { $0 + mark(section) }
        }))
        out += "## Open questions\n\n" + list(unique(sections.flatMap { section in
            (section.notes?.openQuestions ?? []).map { $0 + mark(section) }
        }))
        if sections.count > 1 {
            out += "## By part\n\n"
            for section in sections {
                out += "### \(stamp(section.start)) to \(stamp(section.end))\n\n"
                out += (section.notes?.summary ?? "No summary for this part (\(section.failure ?? "unknown error")).") + "\n\n"
            }
        }
    }
    out += "## Transcript\n\n"
    for turn in turns {
        out += "**[\(stamp(turn.start))] \(turn.source == .me ? name : "Others"):** \(turn.text)\n\n"
    }
    return out
}

private func list(_ items: [String]) -> String {
    items.isEmpty ? "None recorded.\n\n" : items.map { "- \($0)" }.joined(separator: "\n") + "\n\n"
}

private func unique(_ items: [String]) -> [String] {
    var seen = Set<String>()
    return items.filter { seen.insert($0.lowercased()).inserted }
}
