import Foundation
import Observation

/// One meeting waiting for its notes, with the settings that were in effect when it ended.
struct Job {
    let folder: URL
    let settings: Settings
}

struct Problem {
    enum Remedy {
        case openRecordingSettings
        case startAgain
        case retryNotes(Job)
        case retryDownload(MeetingLanguage)
    }

    let title: String
    let detail: String
    let remedy: Remedy
}

/// Recording and note writing run independently, so a second meeting can start while the first is still being written up.
@MainActor @Observable
final class AppModel {
    enum Phase { case idle, starting, recording, stopping }

    typealias MakeCapture = (URL, Settings, @escaping (RecorderEvent) -> Void) throws -> any CaptureSession
    typealias WriteNotes = (URL, Settings, @escaping @Sendable (Stage) -> Void) async throws -> NotesResult

    typealias InstallModel = (Locale) async throws -> Void

    private(set) var phase = Phase.idle
    private(set) var elapsed = 0.0
    private(set) var levels = Levels()
    private(set) var microphoneOff = false
    private(set) var stage: Stage?
    private(set) var queue: [Job] = []
    private(set) var downloading: MeetingLanguage?
    private(set) var ready: NotesResult?
    private(set) var problem: Problem?
    var isProblemShown = false
    var settings: Settings

    private let makeCapture: MakeCapture
    private let writeNotes: WriteNotes
    private let installModel: InstallModel
    private var capture: (any CaptureSession)?
    private var folder: URL?
    private var ticker: Task<Void, Never>?
    private var writer: Task<Void, Never>?
    private var activity: NSObjectProtocol?

    init(
        settings: Settings,
        makeCapture: @escaping MakeCapture = { try Recorder(directory: $0, captureMic: $1.captureMic, onEvent: $2) },
        writeNotes: @escaping WriteNotes = {
            try await process(folder: $0, tracks: sessionTracks(in: $0), settings: $1, progress: $2)
        },
        installModel: @escaping InstallModel = installSpeechModel
    ) {
        self.settings = settings
        self.makeCapture = makeCapture
        self.writeNotes = writeNotes
        self.installModel = installModel
    }

    var currentFolderName: String? { folder?.lastPathComponent }
    var language: MeetingLanguage { MeetingLanguage(locale: settings.locale) }
    var isCallSilent: Bool { phase == .recording && elapsed > 20 && !levels.heardOthers }

    func start() async {
        guard phase == .idle else { return }
        phase = .starting
        dismissProblem()
        ready = nil
        elapsed = 0
        levels = Levels()
        microphoneOff = false
        var created: URL?
        do {
            let folder = try newSessionFolder(in: settings.root)
            created = folder
            let capture = try makeCapture(folder, settings) { [weak self] event in
                Task { @MainActor in await self?.handle(event, from: folder) }
            }
            try await capture.start()
            self.capture = capture
            self.folder = folder
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled], reason: "Recording a meeting"
            )
            phase = .recording
            startTicker(capture)
        } catch {
            if let created { try? FileManager.default.removeItem(at: created) }
            phase = .idle
            if error is ScreenPermissionDenied {
                show(Problem(
                    title: "Allow Meetscribe to record call audio",
                    detail: "Turn on Meetscribe under Screen & System Audio Recording. macOS will ask to reopen it. Then click record again.",
                    remedy: .openRecordingSettings
                ))
            } else {
                show(Problem(title: "Recording did not start", detail: error.localizedDescription, remedy: .startAgain))
            }
        }
    }

    func stop() async {
        guard phase == .recording, let capture, let folder else { return }
        phase = .stopping
        ticker?.cancel()
        await capture.stop()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        self.capture = nil
        self.folder = nil
        phase = .idle
        enqueue(folder)
    }

    /// Applies to the meeting being recorded too, since transcription starts after it ends.
    func choose(_ language: MeetingLanguage) async {
        settings.locale = language.locale
        if case .retryDownload = problem?.remedy { dismissProblem() }
        downloading = language
        do {
            try await installModel(language.locale)
        } catch {
            if self.language == language {
                show(Problem(
                    title: "\(language.name) is not ready",
                    detail: "The speech model did not download: \(error.localizedDescription)",
                    remedy: .retryDownload(language)
                ))
            }
        }
        if downloading == language { downloading = nil }
    }

    func enqueue(_ folder: URL) {
        enqueue(Job(folder: folder, settings: settings))
    }

    func enqueue(_ job: Job) {
        guard !isWriting(job.folder) else { return }
        dismissProblem()
        queue.append(job)
        guard writer == nil else { return }
        writer = Task {
            while let next = queue.first {
                await write(next)
                queue.removeFirst()
            }
            stage = nil
            writer = nil
        }
    }

    /// Compares names, because the same folder can arrive as differently spelled URLs.
    func isWriting(_ folder: URL) -> Bool {
        queue.contains { $0.folder.lastPathComponent == folder.lastPathComponent }
    }

    func dismissProblem() {
        problem = nil
        isProblemShown = false
    }

    func takeReady() -> URL? {
        defer { ready = nil }
        return ready?.notes
    }

    private func write(_ job: Job) async {
        do {
            ready = try await writeNotes(job.folder, job.settings) { stage in
                Task { @MainActor in
                    if self.queue.first?.folder == job.folder { self.stage = stage }
                }
            }
        } catch {
            show(Problem(
                title: "Notes were not written",
                detail: "\(error.localizedDescription) The audio is saved.",
                remedy: .retryNotes(job)
            ))
        }
    }

    private func handle(_ event: RecorderEvent, from source: URL) async {
        switch event {
        case .microphoneOff:
            microphoneOff = true
        case .restarting:
            break
        case .ended(let reason):
            guard source == folder, phase == .recording else { return }
            let length = stamp(elapsed)
            await stop()
            show(Problem(
                title: "Recording ended at \(length)",
                detail: "Reason: \(reason). Everything up to that point is saved.",
                remedy: .startAgain
            ))
        }
    }

    private func show(_ problem: Problem) {
        self.problem = problem
        isProblemShown = true
    }

    private func startTicker(_ capture: any CaptureSession) {
        ticker = Task {
            while !Task.isCancelled {
                elapsed = capture.elapsed
                levels = capture.takeLevels()
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }
}
