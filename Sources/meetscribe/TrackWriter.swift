import AVFAudio
import os

/// Writes one audio source to a 16 kHz mono file whose timeline starts at the session start.
/// Gaps in the incoming stream become silence, so timestamps in both tracks line up.
final class TrackWriter {
    static let sampleRate = 16_000.0
    // A jump larger than this is a clock discontinuity, not a pause in the audio.
    private static let longestGap = AVAudioFramePosition(sampleRate * 4 * 3600)

    let url: URL
    private let file: AVAudioFile
    private let target: AVAudioFormat
    private var converter: AVAudioConverter?
    private var framesWritten: AVAudioFramePosition = 0
    private var closed = false
    private var origin: (pts: Double?, frame: AVAudioFramePosition)?
    private let meter = OSAllocatedUnfairLock(initialState: (peak: Float(0), heard: false))

    init(url: URL) throws {
        self.url = url
        file = try AVAudioFile(
            forWriting: url,
            settings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: Self.sampleRate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
            ],
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        target = file.processingFormat
    }

    var seconds: Double { Double(framesWritten) / Self.sampleRate }

    /// Loudest sample since the last call, and whether this track has ever carried sound.
    func takeLevel() -> (peak: Float, heard: Bool) {
        meter.withLock { state in
            let snapshot = state
            state.peak = 0
            return snapshot
        }
    }

    func append(_ buffer: AVAudioPCMBuffer, pts: Double?, elapsed: Double) {
        guard !closed else { return }
        do {
            if origin == nil {
                try writeSilence(frames: AVAudioFramePosition(max(0, elapsed) * Self.sampleRate) - framesWritten)
                origin = (pts, framesWritten)
            } else if let pts, let origin, let originPTS = origin.pts {
                let expected = origin.frame + AVAudioFramePosition((pts - originPTS) * Self.sampleRate)
                let gap = expected - framesWritten
                if gap > AVAudioFramePosition(Self.sampleRate / 4), gap < Self.longestGap {
                    try writeSilence(frames: gap)
                }
            }
            guard let converted = try convert(buffer), converted.frameLength > 0 else { return }
            try file.write(from: converted)
            framesWritten += AVAudioFramePosition(converted.frameLength)
            measure(converted)
        } catch {
            FileHandle.standardError.write(Data("\nwrite failed for \(url.lastPathComponent): \(error.localizedDescription)\n".utf8))
        }
    }

    func close() {
        closed = true
        file.close()
    }

    private func convert(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer? {
        if buffer.format == target { return buffer }
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: target)
        }
        guard let converter else { throw Failure("cannot convert audio format \(buffer.format)") }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * Self.sampleRate / buffer.format.sampleRate) + 256
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var supplied = false
        var failure: NSError?
        converter.convert(to: output, error: &failure) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        if let failure { throw failure }
        return output
    }

    private func writeSilence(frames: AVAudioFramePosition) throws {
        var remaining = frames
        while remaining > 0 {
            let count = AVAudioFrameCount(min(remaining, AVAudioFramePosition(Self.sampleRate)))
            guard let silence = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: count) else { return }
            silence.frameLength = count
            try file.write(from: silence)
            framesWritten += AVAudioFramePosition(count)
            remaining -= AVAudioFramePosition(count)
        }
    }

    private func measure(_ buffer: AVAudioPCMBuffer) {
        guard let samples = buffer.floatChannelData?[0] else { return }
        var peak: Float = 0
        for index in 0..<Int(buffer.frameLength) {
            peak = max(peak, abs(samples[index]))
        }
        let loudest = peak
        meter.withLock { state in
            state.peak = max(state.peak, loudest)
            if loudest > 0.003 { state.heard = true }
        }
    }
}
