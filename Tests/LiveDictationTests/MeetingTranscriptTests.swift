import Foundation
import Testing
@testable import LiveDictation

struct MeetingTranscriptTests {
    private typealias Phrase = MeetingTranscript.Phrase

    @Test func japaneseModeOrdersPhrasesByAudioTimeAndLabelsSpeakers() {
        var transcript = MeetingTranscript(mode: .japanese)

        // A partial result is shown but neither saved nor counted as confirmed.
        let partial = transcript.recognized(speaker: .others, text: "よろしく", startSeconds: nil, isFinal: false)
        #expect(partial == MeetingTranscript.Update())
        #expect(transcript.japanese == "相手：よろしく")
        #expect(transcript.finalizedJapanese.isEmpty)

        // The two recognizers report independently, so the later phrase can arrive first.
        let later = transcript.recognized(speaker: .others, text: "よろしくお願いします。", startSeconds: 5, isFinal: true)
        let earlier = transcript.recognized(speaker: nil, text: " 始めます。 ", startSeconds: 1, isFinal: true)
        #expect(later.phrases == [Phrase(language: "ja", text: "よろしくお願いします。", speaker: .others, startSeconds: 5)])
        #expect(earlier.phrases == [Phrase(language: "ja", text: "始めます。", speaker: .me, startSeconds: 1)])
        #expect(later.translation == nil)
        #expect(transcript.finalizedJapanese == "自分：始めます。\n相手：よろしくお願いします。")
        #expect(transcript.japanese == transcript.finalizedJapanese)
        #expect(transcript.english.isEmpty)
        #expect(transcript.recentSummaryWindow.text() == "相手：よろしくお願いします。 自分：始めます。")
        #expect(transcript.loggedSpeaker(nil) == .me)
    }

    @Test func inPersonModeLeavesTheSpeakerOff() {
        var transcript = MeetingTranscript(mode: .inPerson)
        let update = transcript.recognized(speaker: .me, text: "会議室の声です。", startSeconds: 2, isFinal: true)
        #expect(update.phrases == [Phrase(language: "ja", text: "会議室の声です。", startSeconds: 2)])
        #expect(transcript.finalizedJapanese == "会議室の声です。")
        #expect(transcript.loggedSpeaker(.me) == nil)
    }

    @Test func whitespaceOnlyResultIsNotSaved() {
        var transcript = MeetingTranscript(mode: .japanese)
        let update = transcript.recognized(speaker: .me, text: "  \n", startSeconds: 1, isFinal: true)
        #expect(update.phrases.isEmpty)
        #expect(transcript.finalizedJapanese.isEmpty)
    }

    @Test func stoppingKeepsWhatWasStillBeingRecognized() {
        var japanese = MeetingTranscript(mode: .japanese)
        _ = japanese.recognized(speaker: .me, text: "途中まで", startSeconds: nil, isFinal: false)
        _ = japanese.recognized(speaker: .others, text: "相手も途中", startSeconds: nil, isFinal: false)
        let stopped = japanese.commitPending()
        #expect(stopped.phrases == [
            Phrase(language: "ja", text: "途中まで", speaker: .me),
            Phrase(language: "ja", text: "相手も途中", speaker: .others),
        ])
        #expect(japanese.finalizedJapanese == "自分：途中まで\n相手：相手も途中")
        #expect(japanese.commitPending() == MeetingTranscript.Update())

        var english = MeetingTranscript(mode: .englishTranslation)
        _ = english.recognized(speaker: nil, text: "Still talking", startSeconds: nil, isFinal: false)
        let last = english.commitPending()
        #expect(last.phrases == [Phrase(language: "en", text: "Still talking")])
        #expect(last.translation?.isFinal == true)
        #expect(last.translation?.sourceText == "Still talking")
        #expect(english.finalizedEnglish == "Still talking")
        #expect(english.commitPending() == MeetingTranscript.Update())
    }

    @Test func englishModeAsksForTranslationsAndDropsStaleOnes() throws {
        var transcript = MeetingTranscript(mode: .englishTranslation)

        let first = transcript.recognized(speaker: nil, text: "Hello", startSeconds: nil, isFinal: false)
        let firstRequest = try #require(first.translation)
        #expect(first.phrases.isEmpty)
        #expect(!firstRequest.isFinal)
        #expect(transcript.isCurrentVolatile(firstRequest))
        transcript.translatedVolatile("こんに")
        #expect(transcript.english == "Hello")
        #expect(transcript.japanese == "こんに")

        // The recognizer moved on: the earlier translation must not be shown any more.
        let second = transcript.recognized(speaker: nil, text: "Hello everyone", startSeconds: nil, isFinal: false)
        let secondRequest = try #require(second.translation)
        #expect(!transcript.isCurrentVolatile(firstRequest))
        #expect(transcript.isCurrentVolatile(secondRequest))
        #expect(transcript.japanese.isEmpty)

        let final = transcript.recognized(speaker: nil, text: "Hello everyone.", startSeconds: nil, isFinal: true)
        #expect(final.phrases == [Phrase(language: "en", text: "Hello everyone.")])
        #expect(final.translation?.isFinal == true)
        #expect(!transcript.isCurrentVolatile(secondRequest))
        #expect(transcript.finalizedEnglish == "Hello everyone.")
        #expect(transcript.loggedSpeaker(.me) == nil)

        let saved = transcript.translatedFinal(source: "Hello everyone.", target: "皆さんこんにちは。")
        #expect(saved == Phrase(language: "ja", text: "皆さんこんにちは。", source: "Hello everyone."))

        _ = transcript.recognized(speaker: nil, text: "Let's begin.", startSeconds: nil, isFinal: true)
        _ = transcript.translatedFinal(source: "Let's begin.", target: "始めましょう。")
        _ = transcript.recognized(speaker: nil, text: "Next", startSeconds: nil, isFinal: false)
        transcript.translatedVolatile("次")
        #expect(transcript.english == "Hello everyone. Let's begin. Next")
        #expect(transcript.finalizedEnglish == "Hello everyone. Let's begin.")
        #expect(transcript.finalizedJapanese == "皆さんこんにちは。始めましょう。")
        #expect(transcript.japanese == "皆さんこんにちは。始めましょう。次")
        #expect(transcript.recentSummaryWindow.text() == "皆さんこんにちは。 始めましょう。")
    }
}
