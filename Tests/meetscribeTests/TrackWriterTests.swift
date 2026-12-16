import AVFAudio
import Foundation
import Testing
@testable import meetscribe

private let rate = Int(TrackWriter.sampleRate)

private func tone(seconds: Double) -> AVAudioPCMBuffer {
    let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    let frames = AVAudioFrameCount(seconds * 48_000)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
    buffer.frameLength = frames
    for channel in 0..<2 {
        for frame in 0..<Int(frames) {
            buffer.floatChannelData![channel][frame] = 0.5 * sin(Float(frame) * 2 * .pi * 440 / 48_000)
        }
    }
    return buffer
}

private func record(_ body: (TrackWriter) -> Void) throws -> [Float] {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).caf")
    defer { try? FileManager.default.removeItem(at: url) }
    let writer = try TrackWriter(url: url)
    body(writer)
    writer.close()
    let file = try AVAudioFile(forReading: url)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: buffer)
    return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
}

private func loudest(_ samples: [Float], from start: Double, to end: Double) -> Float {
    samples[Int(start * Double(rate))..<Int(end * Double(rate))].map(abs).max() ?? 0
}

@Test func audioThatStartsLateIsPrecededBySilence() throws {
    let samples = try record { $0.append(tone(seconds: 1), pts: 100, elapsed: 2) }
    #expect(abs(samples.count - 3 * rate) < rate / 10)
    #expect(loudest(samples, from: 0, to: 1.95) == 0)
    #expect(loudest(samples, from: 2.1, to: 2.9) > 0.3)
}

@Test func pauseInTheStreamBecomesSilenceOfTheSameLength() throws {
    let samples = try record {
        $0.append(tone(seconds: 1), pts: 100, elapsed: 0)
        $0.append(tone(seconds: 1), pts: 104, elapsed: 4)
    }
    #expect(abs(samples.count - 5 * rate) < 400)
    #expect(loudest(samples, from: 1.1, to: 3.9) == 0)
    #expect(loudest(samples, from: 4.1, to: 4.9) > 0.3)
}

@Test func contiguousBuffersAreNotPadded() throws {
    let samples = try record { writer in
        for index in 0..<20 {
            writer.append(tone(seconds: 0.1), pts: 100 + Double(index) * 0.1, elapsed: Double(index) * 0.1)
        }
    }
    #expect(abs(samples.count - 2 * rate) < 400)
    #expect(loudest(samples, from: 0.1, to: 1.9) > 0.3)
}

@Test func levelMeterReportsSoundOnce() throws {
    _ = try record { writer in
        #expect(writer.takeLevel().heard == false)
        writer.append(tone(seconds: 0.5), pts: 0, elapsed: 0)
        let level = writer.takeLevel()
        #expect(level.heard)
        #expect(level.peak > 0.3)
        #expect(writer.takeLevel().peak == 0)
    }
}

@Test func consecutiveResultsFromOneSideMergeIntoATurn() {
    let turns = paragraphs([
        Utterance(source: .others, start: 0, end: 2, text: "Hello."),
        Utterance(source: .me, start: 5, end: 6, text: "Hi."),
        Utterance(source: .others, start: 2.5, end: 4, text: "Can you hear me?"),
        Utterance(source: .others, start: 20, end: 21, text: "Later."),
    ])
    #expect(turns.map(\.text) == ["Hello. Can you hear me?", "Hi.", "Later."])
}

@Test func audioArrivingAfterCloseIsIgnored() throws {
    let samples = try record { writer in
        writer.append(tone(seconds: 1), pts: 0, elapsed: 0)
        writer.close()
        writer.append(tone(seconds: 1), pts: 1, elapsed: 1)
    }
    #expect(abs(samples.count - rate) < rate / 10)
}
