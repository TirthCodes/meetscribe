import AVFAudio
import CoreMedia
import Foundation
import Speech

func transcribe(
    _ url: URL,
    source: Source,
    locale: Locale,
    progress: @escaping @Sendable (Double) -> Void
) async throws -> [Utterance] {
    let file = try AVAudioFile(forReading: url)
    guard file.length > 0 else { return [] }
    guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
        throw Failure("on-device transcription does not support locale \(locale.identifier)")
    }
    let transcriber = SpeechTranscriber(
        locale: supported,
        transcriptionOptions: [],
        reportingOptions: [],
        attributeOptions: []
    )
    if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
        print("downloading the \(supported.identifier) speech model")
        try await request.downloadAndInstall()
    }
    let analyzer = SpeechAnalyzer(modules: [transcriber])
    let collector = Task {
        var utterances: [Utterance] = []
        for try await result in transcriber.results where result.isFinal {
            let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
            let end = result.range.end.seconds
            progress(end)
            if !text.isEmpty {
                utterances.append(Utterance(source: source, start: result.range.start.seconds, end: end, text: text))
            }
        }
        return utterances
    }
    if let last = try await analyzer.analyzeSequence(from: file) {
        try await analyzer.finalizeAndFinish(through: last)
    } else {
        await analyzer.cancelAndFinishNow()
    }
    return try await collector.value
}
