import Foundation
import FoundationModels

@Generable
struct ActionItem {
    @Guide(description: "Name of the person responsible, or Unassigned if the transcript does not say")
    var owner: String
    var task: String
    @Guide(description: "Deadline as stated in the meeting, or an empty string if none was stated")
    var due: String
}

@Generable
struct SectionNotes {
    @Guide(description: "Two to four sentences on what was discussed in this part")
    var summary: String
    @Guide(description: "Decisions the group agreed in this part, with the exact numbers, dates, and names stated. Empty if none.")
    var decisions: [String]
    @Guide(description: "Tasks someone committed to or was asked to do in this part. Empty if none.")
    var actionItems: [ActionItem]
    @Guide(description: "Questions raised in this part and left unanswered. Empty if none.")
    var openQuestions: [String]
}

struct Section {
    let start: Double
    let end: Double
    let notes: SectionNotes?
    let failure: String?
}

struct Summary {
    let overview: String
    let sections: [Section]
}

struct Summarizer {
    let name: String
    let progress: @Sendable (String) -> Void

    private let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
    private let outputReserve = 1_000
    private let largestChunk = 2_400

    private var instructions: String {
        """
        You write meeting notes from a transcript of a work call. \
        Lines starting with "\(name):" were spoken by \(name), who is taking these notes. \
        Lines starting with "Others:" were spoken by the other participants. Several people share that label, \
        so name one of them only when the transcript states the name. \
        Use only facts stated in the transcript. Keep every number, date, and name exactly as stated. \
        A decision is something the group agreed. An action item is a task a person took on or was given.
        """
    }

    func summarize(_ turns: [Utterance]) async throws -> Summary {
        guard case .available = model.availability else {
            throw Failure("the on-device model is not available: \(model.availability)")
        }
        let overhead = try await model.tokenCount(for: Instructions(instructions))
            + model.tokenCount(for: SectionNotes.generationSchema)
        let budget = min(largestChunk, model.contextSize - overhead - outputReserve)

        var chunks: [[Utterance]] = [[]]
        var used = 0
        for turn in turns {
            let cost = try await model.tokenCount(for: line(turn))
            if used + cost > budget, !chunks[chunks.count - 1].isEmpty {
                chunks.append([])
                used = 0
            }
            chunks[chunks.count - 1].append(turn)
            used += cost
        }
        chunks.removeAll(where: \.isEmpty)

        var sections: [Section] = []
        for (index, chunk) in chunks.enumerated() {
            progress("summarizing part \(index + 1) of \(chunks.count)")
            sections += await notes(for: chunk)
        }
        return Summary(overview: await overview(of: sections), sections: sections)
    }

    private func line(_ turn: Utterance) -> String {
        "\(turn.source == .me ? name : "Others"): \(turn.text)"
    }

    /// A chunk that overflows the context window is split in half and retried, so one long part never loses the whole summary.
    private func notes(for chunk: [Utterance]) async -> [Section] {
        guard let first = chunk.first, let last = chunk.last else { return [] }
        let session = LanguageModelSession(model: model, instructions: instructions)
        let prompt = "This is one part of the meeting transcript:\n\n" + chunk.map(line).joined(separator: "\n")
        do {
            let response = try await session.respond(
                to: prompt,
                generating: SectionNotes.self,
                options: GenerationOptions(samplingMode: .greedy)
            )
            return [Section(start: first.start, end: last.end, notes: response.content, failure: nil)]
        } catch LanguageModelSession.GenerationError.exceededContextWindowSize where chunk.count > 1 {
            let middle = chunk.count / 2
            return await notes(for: Array(chunk[..<middle])) + notes(for: Array(chunk[middle...]))
        } catch {
            return [Section(start: first.start, end: last.end, notes: nil, failure: error.localizedDescription)]
        }
    }

    private func overview(of sections: [Section]) async -> String {
        let summaries = sections.compactMap(\.notes?.summary)
        guard summaries.count > 1 else { return summaries.first ?? "" }
        progress("writing the overview")
        let session = LanguageModelSession(model: model, instructions: instructions)
        let prompt = """
        These are summaries of consecutive parts of one meeting, in order. \
        Write an overview of the whole meeting in three to five sentences. Use only what they state.

        \(summaries.enumerated().map { "Part \($0.offset + 1): \($0.element)" }.joined(separator: "\n\n"))
        """
        do {
            return try await session.respond(to: prompt, options: GenerationOptions(samplingMode: .greedy)).content
        } catch {
            return summaries.joined(separator: " ")
        }
    }
}
