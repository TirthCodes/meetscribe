import AppKit
import Testing
@testable import meetscribe

@Test func readerShowsNotesWithoutMarkdownSyntax() {
    let notes = SectionNotes(
        summary: "We moved the launch.",
        decisions: ["Launch on January 26"],
        actionItems: [ActionItem(owner: "Daniel", task: "Fix the bug", due: "Friday")],
        openQuestions: []
    )
    let summary = Summary(overview: "We moved the launch.", sections: [Section(start: 0, end: 9, notes: notes, failure: nil)])
    let markdown = renderNotes(
        title: "Meeting notes, x",
        turns: [Utterance(source: .me, start: 4, end: 9, text: "Agreed.")],
        name: "Samantha", summary: summary, summaryStatus: ""
    )
    let text = styledNotes(markdown)
    #expect(!text.string.contains("#"))
    #expect(!text.string.contains("**"))
    #expect(text.string.contains("•\tDaniel: Fix the bug (due Friday)"))
    #expect(text.string.contains("[00:04] Samantha: Agreed."))

    let owner = (text.string as NSString).range(of: "Daniel")
    let font = text.attribute(.font, at: owner.location, effectiveRange: nil) as? NSFont
    #expect(font?.fontDescriptor.symbolicTraits.contains(.bold) == true)
}
