import AVFAudio
import Foundation

setvbuf(stdout, nil, _IONBF, 0)

let usage = """
meetscribe records a meeting on this Mac, then writes a transcript and a summary. Everything runs on device.

  meetscribe selftest              10 second check of permissions, capture, and transcription
  meetscribe record                record until Ctrl-C, then transcribe and summarize
  meetscribe process <path>        redo transcript and summary for a session folder or an audio file

Options:
  --name <name>      your name in the notes (default: your macOS first name)
  --locale <id>      meeting language, such as en-US, hi-IN, gu-IN, or mul-IN (default: en-US)
  --out <folder>     where session folders go (default: ~/Meetings)
  --no-mic           record system audio only
"""

var arguments = Array(CommandLine.arguments.dropFirst())

func option(_ flag: String) -> String? {
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
    let value = arguments[index + 1]
    arguments.removeSubrange(index...index + 1)
    return value
}

func flag(_ name: String) -> Bool {
    guard let index = arguments.firstIndex(of: name) else { return false }
    arguments.remove(at: index)
    return true
}

func status(_ text: String) {
    print("\r\u{1B}[2K\(text)", terminator: "")
}

func meter(_ peak: Float) -> String {
    let decibels = 20 * log10(max(peak, 0.000_01))
    let filled = max(0, min(8, Int((decibels + 48) / 6)))
    return String(repeating: "█", count: filled) + String(repeating: "░", count: 8 - filled)
}

func waitForInterrupt() async {
    signal(SIGINT, SIG_IGN)
    signal(SIGHUP, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    let sources = [SIGINT, SIGHUP, SIGTERM].map {
        DispatchSource.makeSignalSource(signal: $0, queue: .global())
    }
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let resumed = NSLock()
        var done = false
        for source in sources {
            source.setEventHandler {
                resumed.lock()
                defer { resumed.unlock() }
                if !done {
                    done = true
                    continuation.resume()
                }
            }
            source.resume()
        }
    }
    sources.forEach { $0.cancel() }
    signal(SIGINT, SIG_DFL)
}

func report(_ event: RecorderEvent) {
    switch event {
    case .microphoneOff(let reason), .restarting(let reason):
        print("\n\(reason)")
    case .ended(let reason):
        print("\ncapture ended: \(reason). Audio so far is saved. Press Ctrl-C to finish.")
    }
}

func writeNotes(_ folder: URL, tracks: [(URL, Source)]? = nil, settings: Settings) async throws -> URL {
    let result = try await process(folder: folder, tracks: tracks ?? sessionTracks(in: folder), settings: settings) {
        status($0.detail)
    }
    status("")
    if let reason = result.missingSummary { print(reason) }
    print("notes: \(result.notes.path)")
    return result.notes
}

func record(_ settings: Settings) async throws {
    let folder = try newSessionFolder(in: settings.root)
    let recorder = try Recorder(directory: folder, captureMic: settings.captureMic, onEvent: report)
    do {
        try await recorder.start()
    } catch {
        try? FileManager.default.removeItem(at: folder)
        throw error
    }
    let activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "Recording a meeting")
    print("recording to \(folder.path)")
    print("press Ctrl-C when the meeting ends\n")

    let ticker = DispatchSource.makeTimerSource(queue: .global())
    ticker.schedule(deadline: .now(), repeating: 0.5)
    ticker.setEventHandler {
        let others = recorder.others.takeLevel()
        var line = "● \(stamp(recorder.elapsed))   others \(meter(others.peak))"
        if let me = recorder.me?.takeLevel() {
            line += "   \(settings.name) \(meter(me.peak))"
        }
        if !others.heard, recorder.elapsed > 20 {
            line += "   no call audio heard yet"
        }
        status(line)
    }
    ticker.resume()

    await waitForInterrupt()
    ticker.cancel()
    status("")
    await recorder.stop()
    ProcessInfo.processInfo.endActivity(activity)
    print("recorded \(stamp(recorder.others.seconds)). Audio is saved, so if anything below fails, run: meetscribe process \(folder.path)")

    let notes = try await writeNotes(folder, settings: settings)
    Process.launchedProcess(launchPath: "/usr/bin/open", arguments: ["-t", notes.path])
}

func reprocess(_ path: String, settings: Settings) async throws {
    let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
        throw Failure("nothing at \(url.path)")
    }
    if isDirectory.boolValue {
        _ = try await writeNotes(url, settings: settings)
    } else {
        let folder = try newSessionFolder(in: settings.root)
        _ = try await writeNotes(folder, tracks: [(url, .others)], settings: settings)
    }
}

func selftest(_ settings: Settings) async throws {
    let phrase = "The quarterly budget review moves to Thursday at three."
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("meetscribe-selftest-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    let spoken = folder.appendingPathComponent("phrase.aiff")
    let say = Process.launchedProcess(launchPath: "/usr/bin/say", arguments: ["-o", spoken.path, phrase])
    say.waitUntilExit()

    let recorder = try Recorder(directory: folder, captureMic: settings.captureMic, onEvent: report)
    try await recorder.start()
    print("capture started. You should hear a short test sentence.")
    try await Task.sleep(for: .seconds(1.5))
    let player = Process.launchedProcess(launchPath: "/usr/bin/afplay", arguments: ["-v", "0.5", spoken.path])
    player.waitUntilExit()
    try await Task.sleep(for: .seconds(1.5))
    let micLevel = recorder.me?.takeLevel()
    await recorder.stop()

    let heard = try await transcribe(recorder.others.url, source: .others, locale: settings.locale) { _ in }
        .map(\.text).joined(separator: " ")
    let wanted = Set(phrase.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
    let got = Set(heard.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
    let matched = wanted.intersection(got).count

    print("system audio: recorded \(String(format: "%.1f", recorder.others.seconds)) s, heard \"\(heard)\"")
    print(matched * 2 >= wanted.count ? "PASS  system audio capture and transcription" : "FAIL  system audio: expected \"\(phrase)\"")
    if let recorderMe = recorder.me, let micLevel {
        print(recorderMe.seconds > 1
            ? "PASS  microphone delivered \(String(format: "%.1f", recorderMe.seconds)) s of audio" + (micLevel.heard ? "" : " (silent, check the input device)")
            : "FAIL  microphone delivered no audio. Allow microphone access for this terminal app in System Settings > Privacy & Security > Microphone")
    }
}

func run() async throws {
    let command = arguments.isEmpty ? "help" : arguments.removeFirst()
    let settings = Settings(
        name: option("--name") ?? Settings.defaultName,
        locale: Locale(identifier: option("--locale") ?? "en-US"),
        root: URL(fileURLWithPath: ((option("--out") ?? Settings.defaultRoot) as NSString).expandingTildeInPath),
        captureMic: !flag("--no-mic")
    )
    switch command {
    case "record":
        try await record(settings)
    case "process":
        guard let path = arguments.first else { throw Failure("usage: meetscribe process <session folder or audio file>") }
        try await reprocess(path, settings: settings)
    case "selftest":
        try await selftest(settings)
    default:
        print(usage)
    }
}

if Bundle.main.bundlePath.hasSuffix(".app"), arguments.isEmpty {
    MainActor.assumeIsolated { runApp() }
} else {
    Task {
        do {
            try await run()
            exit(0)
        } catch {
            status("")
            FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
    dispatchMain()
}
