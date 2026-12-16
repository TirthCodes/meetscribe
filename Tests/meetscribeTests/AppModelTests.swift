import Foundation
import Testing
@testable import meetscribe

private final class FakeCapture: CaptureSession {
    var elapsed = 65.0
    var startError: Error?
    private(set) var isStopped = false
    func start() async throws { if let startError { throw startError } }
    func stop() async { isStopped = true }
    func takeLevels() -> Levels { Levels(others: 0.2, me: 0.1, heardOthers: true) }
}

@MainActor
private final class Harness {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let capture = FakeCapture()
    var emit: ((RecorderEvent) -> Void)?
    var written: [String] = []
    var isWritingBlocked = false
    var writeError: Error?
    var installError: Error?
    var writtenLocales: [String] = []

    lazy var model = AppModel(
        settings: Settings(name: "Me", locale: Locale(identifier: "en-US"), root: root, captureMic: true),
        makeCapture: { [unowned self] _, _, onEvent in
            MainActor.assumeIsolated { self.emit = onEvent }
            return self.capture
        },
        writeNotes: { [unowned self] folder, settings, _ in
            self.writtenLocales.append(settings.locale.identifier)
            return try await self.write(folder)
        },
        installModel: { [unowned self] _ in if let installError = self.installError { throw installError } }
    )

    private func write(_ folder: URL) async throws -> NotesResult {
        while isWritingBlocked { try await Task.sleep(for: .milliseconds(5)) }
        if let writeError { throw writeError }
        written.append(folder.lastPathComponent)
        return NotesResult(notes: folder.appendingPathComponent("notes.md"), missingSummary: nil)
    }

    var folders: [String] { (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] }

    func wait(_ condition: () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
    }
}

@MainActor struct AppModelTests {
    @Test func stoppingWritesNotesAndOffersThemOnce() async {
        let harness = Harness()
        await harness.model.start()
        #expect(harness.model.phase == .recording)
        await harness.model.stop()
        #expect(harness.capture.isStopped)
        await harness.wait { harness.model.ready != nil }
        #expect(harness.model.takeReady()?.lastPathComponent == "notes.md")
        #expect(harness.model.takeReady() == nil)
    }

    @Test func secondMeetingCanStartWhileFirstIsWrittenAndKeepsItsOwnFolder() async {
        let harness = Harness()
        harness.isWritingBlocked = true
        await harness.model.start()
        await harness.model.stop()
        await harness.model.start()
        #expect(harness.model.phase == .recording)
        await harness.model.stop()
        #expect(harness.model.queue.count == 2)
        harness.isWritingBlocked = false
        await harness.wait { harness.written.count == 2 }
        #expect(Set(harness.written).count == 2)
    }

    @Test func missingPermissionExplainsItselfAndLeavesNoFolder() async {
        let harness = Harness()
        harness.capture.startError = ScreenPermissionDenied()
        await harness.model.start()
        #expect(harness.model.phase == .idle)
        #expect(harness.folders.isEmpty)
        guard case .openRecordingSettings = harness.model.problem?.remedy else {
            Issue.record("expected the settings remedy")
            return
        }
    }

    @Test func captureEndingOnItsOwnKeepsTheRecordingAndSaysSo() async {
        let harness = Harness()
        await harness.model.start()
        harness.emit?(.ended("display disconnected"))
        await harness.wait { harness.written.count == 1 }
        #expect(harness.model.phase == .idle)
        #expect(harness.model.problem?.detail.contains("display disconnected") == true)
    }

    @Test func failedNotesCanBeRetried() async {
        let harness = Harness()
        harness.writeError = Failure("speech model missing")
        await harness.model.start()
        await harness.model.stop()
        await harness.wait { harness.model.problem != nil && harness.model.queue.isEmpty }
        guard case .retryNotes(let job) = harness.model.problem?.remedy else {
            Issue.record("expected the retry remedy")
            return
        }
        harness.writeError = nil
        await harness.wait { harness.model.stage == nil }
        harness.model.enqueue(job)
        await harness.wait { harness.model.ready != nil }
        #expect(harness.model.problem == nil)
    }

    @Test func meetingKeepsTheLanguageItEndedWith() async {
        let harness = Harness()
        harness.isWritingBlocked = true
        await harness.model.start()
        await harness.model.stop()
        await harness.model.start()
        await harness.model.choose(.hindi)
        await harness.model.stop()
        await harness.model.choose(.english)
        harness.isWritingBlocked = false
        await harness.wait { harness.written.count == 2 }
        #expect(harness.writtenLocales == ["en-US", "hi-IN"])
    }

    @Test func failedDownloadOffersRetryAndClearsOnSuccess() async {
        let harness = Harness()
        harness.installError = Failure("offline")
        await harness.model.choose(.gujarati)
        #expect(harness.model.downloading == nil)
        guard case .retryDownload(.gujarati) = harness.model.problem?.remedy else {
            Issue.record("expected the download remedy")
            return
        }
        harness.installError = nil
        await harness.model.choose(.gujarati)
        #expect(harness.model.problem == nil)
    }
}

@Test func languagesTheSummaryModelGetsWrongAreTranscriptOnly() {
    #expect(SummarySupport(locale: MeetingLanguage.english.locale) == .full)
    for language in [MeetingLanguage.hindi, .gujarati] {
        guard case .unavailable = SummarySupport(locale: language.locale) else {
            Issue.record("\(language) should have no summary")
            continue
        }
    }
    guard case .caution = SummarySupport(locale: MeetingLanguage.indianMix.locale) else {
        Issue.record("mixed speech should carry a caution")
        return
    }
}

@Test func savedIndianEnglishSettingBecomesEnglish() {
    #expect(MeetingLanguage(locale: Locale(identifier: "en-IN")) == .english)
    #expect(MeetingLanguage(locale: Locale(identifier: "mul-IN")) == .indianMix)
}

@Test func interruptedMeetingsAreListedAsUnfinished() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let date = Date(timeIntervalSince1970: 1_790_000_000)
    let done = try newSessionFolder(in: root, at: date)
    let interrupted = try newSessionFolder(in: root, at: date)
    _ = try newSessionFolder(in: root, at: date.addingTimeInterval(3600))
    for (folder, status) in [(done, "Summary failed: x"), (interrupted, "Summary in progress.")] {
        try renderNotes(title: "t", turns: [], name: "Me", summary: nil, summaryStatus: status)
            .write(to: folder.appendingPathComponent("notes.md"), atomically: true, encoding: .utf8)
    }
    #expect(recentMeetings(in: root, limit: 5).map(\.isFinished) == [false, false, true])
}
