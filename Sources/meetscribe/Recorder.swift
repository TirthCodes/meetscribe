import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit
import os

enum RecorderEvent {
    case microphoneOff(String)
    case restarting(String)
    /// Capture is over and will not restart. Everything recorded so far is on disk.
    case ended(String)
}

struct Levels {
    var others: Float = 0
    var me: Float?
    var heardOthers = false
}

protocol CaptureSession: AnyObject {
    var elapsed: Double { get }
    func start() async throws
    func stop() async
    func takeLevels() -> Levels
}

struct ScreenPermissionDenied: LocalizedError {
    var errorDescription: String? {
        """
        macOS has not allowed this app to record system audio.
        Open System Settings > Privacy & Security > Screen & System Audio Recording,
        turn on the app you are running this from, then quit and reopen that app.
        """
    }
}

/// Captures system audio ("others") and the microphone ("me") into two aligned files.
final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate, CaptureSession {
    let others: TrackWriter
    let me: TrackWriter?

    private let startUptime = ProcessInfo.processInfo.systemUptime
    private let othersQueue = DispatchQueue(label: "meetscribe.others")
    private let micQueue = DispatchQueue(label: "meetscribe.mic")
    private let videoQueue = DispatchQueue(label: "meetscribe.video")
    private let state = OSAllocatedUnfairLock(initialState: (stream: SCStream?.none, stopping: false, restarts: 0, micUnavailable: false))

    private let onEvent: (RecorderEvent) -> Void

    init(directory: URL, captureMic: Bool, onEvent: @escaping (RecorderEvent) -> Void) throws {
        self.onEvent = onEvent
        others = try TrackWriter(url: directory.appendingPathComponent("others.caf"))
        me = captureMic ? try TrackWriter(url: directory.appendingPathComponent("me.caf")) : nil
    }

    var elapsed: Double { ProcessInfo.processInfo.systemUptime - startUptime }

    func takeLevels() -> Levels {
        let call = others.takeLevel()
        return Levels(others: call.peak, me: me?.takeLevel().peak, heardOthers: call.heard)
    }

    func start() async throws {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            throw ScreenPermissionDenied()
        }
        var withMic = me != nil && !state.withLock { $0.micUnavailable }
        if withMic, await !AVCaptureDevice.requestAccess(for: .audio) {
            onEvent(.microphoneOff("microphone access is off for this app, so only call audio is recorded"))
            state.withLock { $0.micUnavailable = true }
            withMic = false
        }
        do {
            try await startStream(withMic: withMic)
        } catch where withMic {
            onEvent(.microphoneOff("capture with the microphone failed (\(error.localizedDescription)), recording call audio only"))
            try await startStream(withMic: false)
        }
    }

    private func startStream(withMic: Bool) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else { throw Failure("no display found to attach audio capture to") }

        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 1
        config.captureMicrophone = withMic
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        let stream = SCStream(
            filter: SCContentFilter(display: display, excludingWindows: []),
            configuration: config,
            delegate: self
        )
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: othersQueue)
        if withMic {
            try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: micQueue)
        }
        try await stream.startCapture()
        let stopped = state.withLock { state in
            if !state.stopping { state.stream = stream }
            return state.stopping
        }
        if stopped { try? await stream.stopCapture() }
    }

    func stop() async {
        let stream = state.withLock { state in
            state.stopping = true
            return state.stream
        }
        try? await stream?.stopCapture()
        othersQueue.sync { others.close() }
        micQueue.sync { me?.close() }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        let track: TrackWriter?
        switch type {
        case .audio: track = others
        case .microphone: track = me
        default: track = nil
        }
        guard let track, sampleBuffer.isValid, let buffer = sampleBuffer.pcmBuffer() else { return }
        let pts = sampleBuffer.presentationTimeStamp
        track.append(buffer, pts: pts.isValid ? pts.seconds : nil, elapsed: elapsed)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let stopping = state.withLock { $0.stopping }
        if stopping { return }
        if (error as? SCStreamError)?.code == .userStopped {
            onEvent(.ended("stopped from the macOS recording menu"))
            return
        }
        let attempt = state.withLock { state in
            state.restarts += 1
            return state.restarts
        }
        guard attempt <= 5 else {
            onEvent(.ended(error.localizedDescription))
            return
        }
        onEvent(.restarting("capture stopped (\(error.localizedDescription)), restarting, attempt \(attempt) of 5"))
        Task {
            try? await Task.sleep(for: .seconds(1))
            if state.withLock({ $0.stopping }) { return }
            do {
                try await start()
            } catch {
                onEvent(.ended(error.localizedDescription))
            }
        }
    }
}

extension CMSampleBuffer {
    func pcmBuffer() -> AVAudioPCMBuffer? {
        guard var description = formatDescription?.audioStreamBasicDescription,
              let format = AVAudioFormat(streamDescription: &description),
              numSamples > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(numSamples))
        else { return nil }
        buffer.frameLength = AVAudioFrameCount(numSamples)
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            self, at: 0, frameCount: Int32(numSamples), into: buffer.mutableAudioBufferList
        )
        return status == noErr ? buffer : nil
    }
}
