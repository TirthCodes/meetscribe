import AppKit
import SwiftUI

/// Turns the Markdown that `renderNotes` writes into styled text. It covers that subset only, not Markdown in general.
func styledNotes(_ markdown: String) -> NSAttributedString {
    let output = NSMutableAttributedString()
    for line in markdown.split(separator: "\n", omittingEmptySubsequences: true).map(String.init) {
        // The window title already says which meeting this is.
        if line.hasPrefix("# ") { continue }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.paragraphSpacing = 10
        var size: CGFloat = 14
        var weight = NSFont.Weight.regular
        var color = NSColor.labelColor
        var text = line
        if line.hasPrefix("### ") {
            text = String(line.dropFirst(4))
            weight = .semibold
            color = .secondaryLabelColor
            paragraph.paragraphSpacingBefore = 6
            paragraph.paragraphSpacing = 4
        } else if line.hasPrefix("## ") {
            text = String(line.dropFirst(3))
            size = 18
            weight = .semibold
            paragraph.paragraphSpacingBefore = output.length == 0 ? 0 : 18
            paragraph.paragraphSpacing = 6
        } else if line.hasPrefix("- ") {
            text = "•\t" + line.dropFirst(2)
            paragraph.headIndent = 16
            paragraph.tabStops = [NSTextTab(textAlignment: .left, location: 16)]
            paragraph.paragraphSpacing = 5
        } else if line.hasPrefix("_"), line.hasSuffix("_"), line.count > 2 {
            text = String(line.dropFirst().dropLast())
            color = .secondaryLabelColor
        }
        for (index, run) in text.components(separatedBy: "**").enumerated() where !run.isEmpty {
            output.append(NSAttributedString(string: run, attributes: [
                .font: NSFont.systemFont(ofSize: size, weight: index % 2 == 1 ? .semibold : weight),
                .foregroundColor: color,
                .paragraphStyle: paragraph,
            ]))
        }
        output.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: paragraph]))
    }
    return output
}

@MainActor
final class NotesReader: NSObject, NSWindowDelegate {
    private var windows: [URL: NSWindow] = [:]

    func open(_ notes: URL) {
        let markdown: String
        do {
            markdown = try String(contentsOf: notes, encoding: .utf8)
        } catch {
            NSWorkspace.shared.activateFileViewerSelecting([notes.deletingLastPathComponent()])
            return
        }
        let window = windows[notes] ?? makeWindow(for: notes)
        window.contentViewController = {
            let controller = NSHostingController(rootView: NotesView(markdown: markdown, file: notes))
            controller.sceneBridgingOptions = [.toolbars]
            controller.sizingOptions = [.minSize]
            return controller
        }()
        if windows[notes] == nil {
            window.setContentSize(NSSize(width: 680, height: 760))
            window.center()
            windows[notes] = window
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        // The app is in the background when the notes are requested, so ask for the front explicitly.
        window.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        windows = windows.filter { $0.value !== notification.object as? NSWindow }
    }

    private func makeWindow(for notes: URL) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.title = sessionDate(notes.deletingLastPathComponent()).map(meetingTitle) ?? "Meeting notes"
        return window
    }
}

private struct NotesView: View {
    let markdown: String
    let file: URL
    @State private var isCopied = false

    var body: some View {
        NotesText(text: styledNotes(markdown))
            .frame(minWidth: 420, maxWidth: .infinity, minHeight: 300, maxHeight: .infinity)
            .toolbar {
                ToolbarItemGroup {
                    Button(isCopied ? "Copied" : "Copy notes", systemImage: isCopied ? "checkmark" : "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        isCopied = NSPasteboard.general.setString(markdown, forType: .string)
                    }
                    Button("Show in Finder", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([file])
                    }
                }
            }
    }
}

/// AppKit text view, because SwiftUI text cannot be selected across paragraphs or searched.
private struct NotesText: NSViewRepresentable {
    let text: NSAttributedString

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let view = scroll.documentView as! NSTextView
        view.isEditable = false
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        view.textContainerInset = NSSize(width: 36, height: 28)
        view.textStorage?.setAttributedString(text)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {}
}

/// The app shows no menu bar of its own, but macOS routes Cmd-C, Cmd-F, and Cmd-W through these items.
@MainActor
func makeShortcutMenu() -> NSMenu {
    let main = NSMenu()
    func add(_ title: String, _ items: [NSMenuItem]) {
        let item = NSMenuItem()
        item.submenu = NSMenu(title: title)
        items.forEach { item.submenu?.addItem($0) }
        main.addItem(item)
    }
    let find = NSMenuItem(title: "Find", action: #selector(NSResponder.performTextFinderAction(_:)), keyEquivalent: "f")
    find.tag = NSTextFinder.Action.showFindInterface.rawValue
    add("Meetscribe", [])
    add("File", [NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")])
    add("Edit", [
        NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"),
        NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"),
        find,
    ])
    return main
}
