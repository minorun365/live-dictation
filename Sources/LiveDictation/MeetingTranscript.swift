import Foundation

/// The text of one recording as it builds up: what is confirmed, and what the
/// recognizer is still working on.
///
/// Holds no files, timers or UI. Each change returns what the caller has to do about
/// it — phrases to save, text to translate — so the rules can be checked on their own.
struct MeetingTranscript {
    /// One confirmed phrase, as it is appended to `transcript.jsonl`.
    struct Phrase: Equatable {
        let language: String
        let text: String
        var speaker: Speaker?
        var startSeconds: Double?
        /// On a translated phrase, the text it was translated from.
        var source: String?
    }

    /// English text that should be translated. `revision` tells a translation of a
    /// partial result whether the recognizer has moved on since it was requested.
    struct TranslationRequest: Equatable {
        let revision: UUID
        let sourceText: String
        let isFinal: Bool
    }

    /// What a change to the transcript asks of the caller.
    struct Update: Equatable {
        var phrases: [Phrase] = []
        var translation: TranslationRequest?
    }

    let mode: TranscriptionMode
    /// Confirmed English. Empty in the Japanese modes.
    private(set) var finalizedEnglish = ""
    /// Confirmed Japanese: the conversation itself in the Japanese modes, the
    /// translations in the English modes.
    private(set) var finalizedJapanese = ""
    /// What the summary reads: the last few minutes of confirmed Japanese.
    var recentSummaryWindow = RecentTranscriptWindow()

    private var speakerTranscript: SpeakerTranscript
    private var volatileEnglish = ""
    private var volatileJapanese = ""
    private var volatileRevision = UUID()

    init(mode: TranscriptionMode) {
        self.mode = mode
        var transcript = SpeakerTranscript()
        transcript.labelsSpeakers = mode.separatesSpeakers
        speakerTranscript = transcript
    }

    /// Confirmed English plus the phrase still being recognized.
    var english: String {
        Self.joinEnglish(finalizedEnglish, volatileEnglish)
    }

    /// Confirmed Japanese plus whatever is still being recognized or translated.
    var japanese: String {
        if mode.usesSpeakerTranscript {
            return speakerTranscript.displayText
        }
        return finalizedJapanese + volatileJapanese
    }

    /// The speaker to record with a result. Without an observable speaker the label
    /// is left off everywhere it would otherwise appear.
    func loggedSpeaker(_ speaker: Speaker?) -> Speaker? {
        mode.separatesSpeakers ? speaker ?? .me : nil
    }

    /// Takes one result from the recognizer.
    mutating func recognized(
        speaker: Speaker?,
        text: String,
        startSeconds: Double?,
        isFinal: Bool,
        at now: Date = Date()
    ) -> Update {
        if mode.usesSpeakerTranscript {
            let speaker = speaker ?? .me
            guard isFinal else {
                speakerTranscript.setVolatile(speaker: speaker, text: text)
                return Update()
            }
            return Update(
                phrases: commitJapanese(
                    speaker: speaker,
                    text: text,
                    startSeconds: startSeconds,
                    at: now
                )
            )
        }

        if isFinal {
            volatileEnglish = ""
            volatileJapanese = ""
            return commitEnglish(text)
        }
        volatileEnglish = text
        volatileJapanese = ""
        volatileRevision = UUID()
        return Update(
            translation: TranslationRequest(
                revision: volatileRevision,
                sourceText: text,
                isFinal: false
            )
        )
    }

    /// Phrases still being recognized when recording stops are kept rather than dropped.
    mutating func commitPending(at now: Date = Date()) -> Update {
        if mode.usesSpeakerTranscript {
            var update = Update()
            for speaker in Speaker.allCases {
                let pending = speakerTranscript.takeVolatile(for: speaker)
                update.phrases += commitJapanese(
                    speaker: speaker,
                    text: pending,
                    startSeconds: nil,
                    at: now
                )
            }
            return update
        }

        guard !volatileEnglish.isEmpty else { return Update() }
        let pending = volatileEnglish
        volatileEnglish = ""
        volatileJapanese = ""
        return commitEnglish(pending)
    }

    /// Whether a partial result is still the one on screen. A translation that comes
    /// back after the recognizer moved on must not be shown.
    func isCurrentVolatile(_ request: TranslationRequest) -> Bool {
        request.revision == volatileRevision && request.sourceText == volatileEnglish
    }

    /// Shows the translation of the phrase still being recognized.
    mutating func translatedVolatile(_ target: String) {
        volatileJapanese = target
    }

    /// Adds the translation of a confirmed phrase and returns it for saving.
    mutating func translatedFinal(
        source: String,
        target: String,
        at now: Date = Date()
    ) -> Phrase {
        finalizedJapanese += target
        recentSummaryWindow.append(target, at: now)
        return Phrase(language: "ja", text: target, source: source)
    }

    private mutating func commitEnglish(_ text: String) -> Update {
        finalizedEnglish = Self.joinEnglish(finalizedEnglish, text)
        return Update(
            phrases: [Phrase(language: "en", text: text)],
            translation: TranslationRequest(
                revision: volatileRevision,
                sourceText: text,
                isFinal: true
            )
        )
    }

    private mutating func commitJapanese(
        speaker: Speaker,
        text: String,
        startSeconds: Double?,
        at now: Date
    ) -> [Phrase] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let labelled = mode.separatesSpeakers
        speakerTranscript.commit(speaker: speaker, text: trimmed, startSeconds: startSeconds)
        recentSummaryWindow.append(labelled ? "\(speaker.label)：\(trimmed)" : trimmed, at: now)
        // Only a commit changes the confirmed text, so it is not rebuilt for every
        // partial result.
        finalizedJapanese = speakerTranscript.finalizedText
        return [
            Phrase(
                language: "ja",
                text: trimmed,
                speaker: labelled ? speaker : nil,
                startSeconds: startSeconds
            )
        ]
    }

    private static func joinEnglish(_ first: String, _ second: String) -> String {
        if first.isEmpty { return second }
        if second.isEmpty { return first }
        return first + " " + second
    }
}
