import AppKit
import ServiceManagement
import SwiftUI

@MainActor
func runApp() {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let defaults = UserDefaults.standard
    private lazy var model = AppModel(settings: Settings(
        name: Settings.defaultName,
        locale: Locale(identifier: defaults.string(forKey: "locale") ?? "en-US"),
        root: URL(fileURLWithPath: (Settings.defaultRoot as NSString).expandingTildeInPath),
        captureMic: defaults.object(forKey: "captureMic") as? Bool ?? true
    ))
    private let reader = NotesReader()
    private var panel: NotchPanel?
    private var terminationSignal: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeShortcutMenu()
        placePanel()
        NotificationCenter.default.addObserver(
            self, selector: #selector(placePanel), name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApp.terminate(nil) }
        source.resume()
        terminationSignal = source
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.phase == .recording else { return .terminateNow }
        Task {
            await model.stop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    @objc private func placePanel() {
        panel?.close()
        guard let anchor = NotchAnchor.current else { return }
        let panel = NotchPanel(anchor: anchor)
        panel.contentView = FirstClickHostingView(rootView: NotchView(
            model: model,
            barHeight: anchor.height,
            actions: NotchActions(
                openNotes: { [reader] in reader.open($0) },
                showMenu: { [weak self] in self?.showMenu() },
                resolve: { [weak self] in self?.resolve($0) }
            ),
            onWidthChange: { [weak panel] in panel?.setWidth($0) }
        ))
        panel.orderFrontRegardless()
        self.panel = panel
    }

    private func resolve(_ remedy: Problem.Remedy) {
        model.dismissProblem()
        switch remedy {
        case .openRecordingSettings:
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        case .startAgain:
            Task { await model.start() }
        case .retryNotes(let job):
            model.enqueue(job)
        case .retryDownload(let language):
            Task { await model.choose(language) }
        }
    }

    private func showMenu() {
        guard let view = panel?.contentView else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false

        let isRecording = model.phase == .recording
        menu.addItem(ClosureMenuItem(isRecording ? "Stop Recording" : "Start Recording") { [model] in
            Task { isRecording ? await model.stop() : await model.start() }
        })
        menu.addItem(.separator())

        let meetings = recentMeetings(in: model.settings.root, limit: 6).filter { !isCurrent($0) }.prefix(5)
        if !meetings.isEmpty {
            menu.addItem(.sectionHeader(title: "Recent Meetings"))
            for meeting in meetings {
                let title = meetingTitle(meeting.date)
                if model.isWriting(meeting.folder) {
                    let item = NSMenuItem(title: "\(title) (writing notes)", action: nil, keyEquivalent: "")
                    item.isEnabled = false
                    menu.addItem(item)
                } else if meeting.isFinished {
                    menu.addItem(ClosureMenuItem(title) { [reader] in reader.open(meeting.notes) })
                } else {
                    menu.addItem(ClosureMenuItem("\(title) (finish notes)") { [model] in model.enqueue(meeting.folder) })
                }
            }
        }
        menu.addItem(ClosureMenuItem("Open Meetings Folder") { [model] in
            try? FileManager.default.createDirectory(at: model.settings.root, withIntermediateDirectories: true)
            NSWorkspace.shared.open(model.settings.root)
        })
        menu.addItem(.separator())

        let microphone = ClosureMenuItem("Record My Microphone", isOn: model.settings.captureMic) { [model, defaults] in
            model.settings.captureMic.toggle()
            defaults.set(model.settings.captureMic, forKey: "captureMic")
        }
        microphone.isEnabled = model.phase == .idle
        menu.addItem(microphone)

        let languages = NSMenuItem(title: "Meeting Language", action: nil, keyEquivalent: "")
        languages.submenu = NSMenu()
        for language in MeetingLanguage.allCases {
            languages.submenu?.addItem(ClosureMenuItem(language.menuTitle, isOn: model.language == language) { [model, defaults] in
                defaults.set(language.rawValue, forKey: "locale")
                Task { await model.choose(language) }
            })
        }
        menu.addItem(languages)

        let login = SMAppService.mainApp
        menu.addItem(ClosureMenuItem("Open at Login", isOn: login.status == .enabled) {
            do {
                login.status == .enabled ? try login.unregister() : try login.register()
            } catch {
                SMAppService.openSystemSettingsLoginItems()
            }
        })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Quit Meetscribe") { NSApp.terminate(nil) })

        let bottom = view.isFlipped ? view.bounds.maxY + 4 : view.bounds.minY - 4
        menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.minX, y: bottom), in: view)
    }

    private func isCurrent(_ meeting: Meeting) -> Bool {
        model.currentFolderName == meeting.folder.lastPathComponent
    }
}

private final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, isOn: Bool = false, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        state = isOn ? .on : .off
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func run() { handler() }
}

/// Where the capsule sits: just right of the notch, or the middle of the menu bar on a screen without one.
struct NotchAnchor {
    let edge: NSPoint
    let height: CGFloat
    let isCentered: Bool

    @MainActor static var current: NotchAnchor? {
        for screen in NSScreen.screens {
            if let right = screen.auxiliaryTopRightArea, screen.safeAreaInsets.top > 0 {
                return NotchAnchor(
                    edge: NSPoint(x: right.minX + 6, y: screen.frame.maxY), height: screen.safeAreaInsets.top, isCentered: false
                )
            }
        }
        guard let screen = NSScreen.screens.first else { return nil }
        return NotchAnchor(
            edge: NSPoint(x: screen.frame.midX, y: screen.frame.maxY),
            height: max(24, screen.frame.maxY - screen.visibleFrame.maxY),
            isCentered: true
        )
    }

    func frame(width: CGFloat) -> NSRect {
        let x = isCentered ? edge.x - width / 2 : edge.x
        return NSRect(x: x, y: edge.y - height, width: width, height: height)
    }
}

final class NotchPanel: NSPanel {
    private let anchor: NotchAnchor

    init(anchor: NotchAnchor) {
        self.anchor = anchor
        super.init(
            contentRect: anchor.frame(width: 80),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        allowsToolTipsWhenApplicationIsInactive = true
    }

    override var canBecomeKey: Bool { true }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func setWidth(_ width: CGFloat) {
        let target = anchor.frame(width: width.rounded(.up))
        guard target != frame else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            setFrame(target, display: true)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
            animator().setFrame(target, display: true)
        }
    }
}

/// Lets the first click on the capsule act, even though another app is in front.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    required init(rootView: Content) {
        super.init(rootView: rootView)
        sizingOptions = []
        safeAreaRegions = []
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
