import Foundation
import Testing
@testable import TandemCore

struct SpeechEndpointTimingTests {
    private func feed(
        _ endpoint: inout SpeechEndpoint,
        frames: Int,
        rms: Float
    ) -> [SpeechEndpoint.Event] {
        var events = [SpeechEndpoint.Event]()
        for _ in 1...frames {
            let event = endpoint.append(rms: rms, duration: 0.02)
            if event != .none { events.append(event) }
        }
        return events
    }

    @Test func defaultWindowPreparesThenCommitsAround400Milliseconds() {
        var end = SpeechEndpoint()
        end.receivedTranscript("Open Calendar")
        #expect(feed(&end, frames: 10, rms: 0.08).isEmpty)
        let events = feed(&end, frames: 25, rms: 0)
        #expect(events == [.prepareFinal, .commit])
        #expect(SpeechEndpoint.Configuration.default.silenceWindow == 0.40)
    }

    @Test func prepareFiresPartwayThroughTheSilenceWindow() {
        var end = SpeechEndpoint()
        end.receivedTranscript("Open Calendar")
        _ = feed(&end, frames: 5, rms: 0.08)
        #expect(feed(&end, frames: 7, rms: 0).isEmpty)
        #expect(feed(&end, frames: 1, rms: 0) == [.prepareFinal])
        #expect(feed(&end, frames: 11, rms: 0).isEmpty)
        #expect(feed(&end, frames: 1, rms: 0) == [.commit])
    }

    @Test func speechResumeAfterPrepareDiscardsThePendingFinal() {
        var end = SpeechEndpoint()
        end.receivedTranscript("Open Calendar")
        _ = feed(&end, frames: 5, rms: 0.08)
        #expect(feed(&end, frames: 8, rms: 0) == [.prepareFinal])
        #expect(feed(&end, frames: 2, rms: 0.08) == [.speechResumed])
        #expect(feed(&end, frames: 8, rms: 0) == [.prepareFinal])
        #expect(feed(&end, frames: 12, rms: 0) == [.commit])
    }

    @Test func trailingConjunctionExtendsTheWindowToTheLegacyFallback() {
        var end = SpeechEndpoint()
        end.receivedTranscript("Open Calendar and")
        _ = feed(&end, frames: 5, rms: 0.08)
        let events = feed(&end, frames: 34, rms: 0)
        #expect(events.contains(.prepareFinal))
        #expect(!events.contains(.commit))
        #expect(feed(&end, frames: 2, rms: 0).contains(.commit))
        #expect(SpeechEndpoint.Configuration.default.unfinishedSilenceWindow == 0.70)
        #expect(SpeechEndpoint.Configuration.legacy.silenceWindow == 0.70)
    }

    @Test func midClausePartialDoesNotCommitAtTheShortWindow() {
        var end = SpeechEndpoint()
        end.receivedTranscript("Can you open")
        _ = feed(&end, frames: 4, rms: 0.08)
        #expect(!feed(&end, frames: 20, rms: 0).contains(.commit))
        end.receivedTranscript("Can you open Calendar")
        #expect(feed(&end, frames: 1, rms: 0) == [.commit])
    }

    @Test func threeHundredMillisecondPauseDoesNotEndTheTurn() {
        var end = SpeechEndpoint()
        end.receivedTranscript("Open Calendar")
        _ = feed(&end, frames: 8, rms: 0.08)
        #expect(!feed(&end, frames: 15, rms: 0).contains(.commit))
        #expect(feed(&end, frames: 3, rms: 0.08) == [.speechResumed])
        end.receivedTranscript("Open Calendar and then open Mail")
        _ = feed(&end, frames: 6, rms: 0.08)
        #expect(feed(&end, frames: 20, rms: 0).contains(.commit))
    }

    @Test func fiveHundredMillisecondPauseAfterAFinishedClauseEndsTheTurn() {
        var end = SpeechEndpoint()
        end.receivedTranscript("Open Calendar")
        _ = feed(&end, frames: 8, rms: 0.08)
        #expect(feed(&end, frames: 25, rms: 0).contains(.commit))
    }

    @Test func fiveHundredMillisecondPauseAfterAndStaysOpen() {
        var end = SpeechEndpoint()
        end.receivedTranscript("Open Calendar and")
        _ = feed(&end, frames: 8, rms: 0.08)
        #expect(!feed(&end, frames: 25, rms: 0).contains(.commit))
        #expect(feed(&end, frames: 3, rms: 0.08) == [.speechResumed])
    }

    @Test func legacyWindowStillWaitsAbout700Milliseconds() {
        var end = SpeechEndpoint(configuration: .legacy)
        end.receivedTranscript("Open Calendar")
        _ = feed(&end, frames: 5, rms: 0.08)
        #expect(!feed(&end, frames: 34, rms: 0).contains(.commit))
        #expect(feed(&end, frames: 1, rms: 0).contains(.commit))
    }

    @Test func settingsMillisecondsSelectTheWindowAndKeep700AsFallback() throws {
        #expect(Settings().speechSilenceMilliseconds == 400)
        #expect(SpeechEndpoint.Configuration.milliseconds(700).silenceWindow == 0.70)
        #expect(SpeechEndpoint.Configuration.milliseconds(400).silenceWindow == 0.40)
        let legacy = Data("""
        {"baseURL":"http://localhost:8000","model":"old","instructions":"brief",
         "maxSteps":5,"timeoutSeconds":60,"vision":true,"stream":false}
        """.utf8)
        let settings = try JSONDecoder().decode(Settings.self, from: legacy)
        #expect(settings.speechSilenceMilliseconds == 400)
        var fallback = settings
        fallback.speechSilenceMilliseconds = 700
        let encoded = try JSONEncoder().encode(fallback)
        #expect(try JSONDecoder().decode(Settings.self, from: encoded).speechSilenceMilliseconds == 700)
    }
}

struct SpeechPhraseTests {
    @Test(arguments: [
        "Open Calendar and",
        "Open Calendar and then",
        "Please open the",
        "I want to",
        "Open Calendar,",
        "Remind me to"
    ])
    func unfinishedPartialsStayOpen(_ text: String) {
        #expect(SpeechPhrase.looksUnfinished(text))
    }

    @Test(arguments: [
        "Open Calendar",
        "Can you please open my calculator?",
        "Open that",
        "Thank you",
        "Open Calendar and then open Mail"
    ])
    func finishedPartialsMayEnd(_ text: String) {
        #expect(!SpeechPhrase.looksUnfinished(text))
    }
}

struct SpeechTurnGateTests {
    @Test func earlyFinalIsHeldUntilTheWindowCloses() {
        var gate = SpeechTurnGate()
        gate.receivedPartial("Open Calendar")
        #expect(gate.handle(.prepareFinal) == .prepareFinal)
        gate.receivedFinal("Open Calendar")
        #expect(gate.committedTranscript == nil)
        #expect(gate.handle(.commit) == .commit("Open Calendar"))
        #expect(gate.committedTranscript == "Open Calendar")
    }

    @Test func resumedSpeechDiscardsAPreparedFinal() {
        var gate = SpeechTurnGate()
        gate.receivedPartial("Open Calendar")
        #expect(gate.handle(.prepareFinal) == .prepareFinal)
        gate.receivedFinal("Open Calendar")
        #expect(gate.handle(.speechResumed) == .discardPrepared)
        #expect(gate.preparedFinal == nil)
        #expect(gate.heldFinal == nil)
        gate.receivedPartial("Open Calendar and then open Mail")
        #expect(gate.handle(.prepareFinal) == .prepareFinal)
        #expect(gate.handle(.commit) == .commit("Open Calendar and then open Mail"))
    }

    @Test func commitUsesThePreparedPartialWhenTheFinalHasNotArrived() {
        var gate = SpeechTurnGate()
        gate.receivedPartial("Open Mail")
        _ = gate.handle(.prepareFinal)
        #expect(gate.handle(.commit) == .commit("Open Mail"))
    }
}
