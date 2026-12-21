import AVFoundation
import Foundation

@MainActor
package protocol SpeechSynthesizing: AnyObject {
    func enqueue(_ sentence: String)
    /// Stop the current utterance and discard every queued utterance.
    func interrupt()
}

@MainActor
private final class AppleSpeechSynthesizer: SpeechSynthesizing {
    // Keep the audio subsystem untouched until the first audible reply.
    private var synthesizer: AVSpeechSynthesizer?

    func enqueue(_ sentence: String) {
        if synthesizer == nil { synthesizer = AVSpeechSynthesizer() }
        synthesizer?.speak(AVSpeechUtterance(string: sentence))
    }

    func interrupt() {
        synthesizer?.stopSpeaking(at: .immediate)
    }
}

@MainActor
package final class SpokenReplies {
    private let synthesizer: any SpeechSynthesizing
    private(set) var preparation: Task<Void, Never>?

    package convenience init() {
        self.init(synthesizer: AppleSpeechSynthesizer())
    }

    package init(synthesizer: any SpeechSynthesizing) {
        self.synthesizer = synthesizer
    }

    package func speak(_ reply: String) {
        interrupt()
        preparation = Task { [weak self] in
            for sentence in await Self.sentences(in: reply) {
                // An interruption during parsing or between submissions must win.
                guard !Task.isCancelled, let self else { return }
                self.synthesizer.enqueue(sentence)
                await Task.yield()
            }
        }
    }

    package func interrupt() {
        preparation?.cancel()
        preparation = nil
        synthesizer.interrupt()
    }

    /// Parse off the main actor. Keep inline labels together but pause between
    /// paragraphs, headings and list items even when they lack punctuation.
    nonisolated static func sentences(in reply: String) async -> [String] {
        guard let markdown = try? AttributedString(markdown: reply) else { return [] }
        var sentences = [String]()
        for (intent, range) in markdown.runs[\.presentationIntent] {
            if Task.isCancelled { return [] }
            if case .codeBlock = intent?.components.first?.kind { continue }
            let text = String(markdown[range].characters)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { part, _, _, _ in
                guard let part, part.contains(where: { $0.isLetter || $0.isNumber }) else { return }
                sentences.append(part.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        return sentences
    }
}
