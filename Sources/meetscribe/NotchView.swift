import SwiftUI

struct NotchActions {
    var openNotes: (URL) -> Void
    var showMenu: () -> Void
    var resolve: (Problem.Remedy) -> Void
}

struct NotchView: View {
    @Bindable var model: AppModel
    let barHeight: CGFloat
    let actions: NotchActions
    var onWidthChange: (CGFloat) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 0) {
            RecordButton(phase: model.phase) {
                Task { model.phase == .recording ? await model.stop() : await model.start() }
            }
            status
            if model.problem != nil { problemButton }
            BarButton(label: "Meetscribe menu", action: actions.showMenu) {
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 3)
        .frame(height: 24)
        .fixedSize()
        .onGeometryChange(for: CGFloat.self, of: \.size.width, action: onWidthChange)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipShape(.capsule)
        // Smoke keeps white text readable over a bright wallpaper. It is a separate layer because
        // macOS drops a glass tint while the app is inactive, which this one almost always is.
        .background(.black.opacity(0.4), in: .capsule)
        .glassEffect(.regular, in: .capsule)
        .environment(\.colorScheme, .dark)
        .frame(height: barHeight)
    }

    @ViewBuilder private var status: some View {
        if model.phase == .recording {
            Text(stamp(model.elapsed))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .padding(.trailing, 8)
                .accessibilityLabel("Recording, \(stamp(model.elapsed))")
            LevelGlyph(
                symbol: model.isCallSilent ? "speaker.slash.fill" : "speaker.wave.2.fill",
                level: model.levels.others,
                isWarning: model.isCallSilent,
                label: model.isCallSilent ? "No call audio heard yet" : "Call audio"
            )
            if model.microphoneOff {
                LevelGlyph(symbol: "mic.slash.fill", level: 0, isWarning: true, label: "Microphone is not being recorded")
            } else if let me = model.levels.me {
                LevelGlyph(symbol: "mic.fill", level: me, isWarning: false, label: "Your microphone")
            }
        } else if model.phase == .idle, !model.queue.isEmpty {
            activity(stageLabel, detail: model.stage?.detail ?? "Writing notes")
        } else if model.phase == .idle, let language = model.downloading {
            activity("Downloading", detail: "Downloading the speech model for \(language.name). You can record meanwhile.")
        } else if model.phase == .idle, let ready = model.ready {
            BarButton(label: ready.missingSummary == nil ? "Open notes" : "Open transcript, there is no summary") {
                if let notes = model.takeReady() { actions.openNotes(notes) }
            } content: {
                Text(ready.missingSummary == nil ? "Open notes" : "Open transcript")
                    .font(.system(size: 12, weight: .medium))
            }
        }
    }

    private func activity(_ label: String, detail: String) -> some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text(label).font(.system(size: 12))
        }
        .padding(.horizontal, 4)
        .help(detail)
    }

    private var stageLabel: String {
        switch model.stage {
        case .summarizing: "Summarizing"
        default: "Transcribing"
        }
    }

    private var problemButton: some View {
        BarButton(label: model.problem?.title ?? "") {
            model.isProblemShown = true
        } content: {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
                .drawingGroup()
        }
        .popover(isPresented: $model.isProblemShown, arrowEdge: .bottom) {
            if let problem = model.problem {
                ProblemView(problem: problem, resolve: actions.resolve, dismiss: model.dismissProblem)
            }
        }
    }
}

struct ProblemView: View {
    let problem: Problem
    let resolve: (Problem.Remedy) -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(problem.title).font(.headline)
            Text(problem.detail)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Dismiss", action: dismiss)
                Button(remedyLabel) { resolve(problem.remedy) }
                    .buttonStyle(.borderedProminent)
            }
            .padding(.top, 8)
        }
        .padding(16)
        .frame(width: 300)
    }

    private var remedyLabel: String {
        switch problem.remedy {
        case .openRecordingSettings: "Open Settings"
        case .startAgain: "Start again"
        case .retryNotes, .retryDownload: "Try again"
        }
    }
}

private struct RecordButton: View {
    let phase: AppModel.Phase
    let action: () -> Void

    private var isRecording: Bool { phase == .recording }
    private var isBusy: Bool { phase == .starting || phase == .stopping }

    var body: some View {
        BarButton(label: isRecording ? "Stop recording" : "Start recording", action: action) {
            if isBusy {
                ProgressView().controlSize(.mini)
            } else {
                ZStack {
                    if isRecording {
                        Circle().fill(.red)
                        RoundedRectangle(cornerRadius: 1.5).fill(.white).frame(width: 6, height: 6)
                    } else {
                        Circle().strokeBorder(.white, lineWidth: 1.5)
                        Circle().fill(.white).frame(width: 7, height: 7)
                    }
                }
                .frame(width: 15, height: 15)
                // Flattened so the glass does not bleach the red.
                .drawingGroup()
            }
        }
        .disabled(isBusy)
    }
}

private struct BarButton<Content: View>: View {
    let label: String
    let action: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        Button(action: action) {
            content
                .padding(.horizontal, 6)
                .frame(minWidth: 26, maxHeight: .infinity)
                .contentShape(.rect)
        }
        .buttonStyle(BarButtonStyle())
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct BarButtonStyle: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.primary.opacity(configuration.isPressed ? 0.22 : isHovered ? 0.12 : 0), in: .capsule)
            .padding(.vertical, 3)
            .contentShape(.rect)
            .onHover { isHovered = $0 }
    }
}

/// An icon that fills from the bottom with the level of its audio source.
private struct LevelGlyph: View {
    let symbol: String
    let level: Float
    let isWarning: Bool
    let label: String

    /// Maps -48 dB to 0 dB onto 0 to 1.
    private var fill: CGFloat {
        CGFloat(max(0, min(1, (20 * log10(max(level, 0.000_01)) + 48) / 48)))
    }

    var body: some View {
        glyph
            .foregroundStyle(.primary.opacity(isWarning ? 0 : 0.35))
            .overlay {
                if isWarning {
                    glyph.foregroundStyle(.orange).drawingGroup()
                } else {
                    glyph.mask(alignment: .bottom) { Rectangle().frame(height: 14 * fill) }
                }
            }
            .animation(.linear(duration: 0.15), value: fill)
            .padding(.trailing, 5)
            .help(label)
            .accessibilityElement()
            .accessibilityLabel(label)
    }

    private var glyph: some View {
        Image(systemName: symbol).font(.system(size: 12)).frame(width: 18, height: 14)
    }
}
