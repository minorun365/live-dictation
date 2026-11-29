import Foundation

final class SessionLogger {
    let directoryURL: URL
    /// Used when both sides share one recognizer, as in English mode.
    let audioURL: URL
    /// Used when the two sides are recognized separately, so each keeps its own file.
    let microphoneAudioURL: URL
    let systemAudioURL: URL

    private let transcriptURL: URL
    private let phrasesURL: URL
    private let eventsURL: URL
    private let titleURL: URL
    private let titleVersionURL: URL
    private let modeURL: URL
    private let mode: TranscriptionMode
    private var eventsHandle: FileHandle?
    private var phrasesHandle: FileHandle?
    private var lastTranscriptWrite: Date?
    /// True while results have arrived that `transcript.md` does not show yet.
    private(set) var isTranscriptBehind = false
    private let startedAt = Date()
    private let encoder = JSONEncoder()

    init(
        now: Date = Date(),
        rootURL: URL? = nil,
        mode: TranscriptionMode = .englishTranslation
    ) throws {
        self.mode = mode
        encoder.dateEncodingStrategy = .iso8601

        let root = try rootURL ?? Self.sessionsRootURL()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"

        directoryURL = root.appendingPathComponent(formatter.string(from: now), isDirectory: true)
        audioURL = directoryURL.appendingPathComponent("audio.m4a")
        microphoneAudioURL = directoryURL.appendingPathComponent("audio-self.m4a")
        systemAudioURL = directoryURL.appendingPathComponent("audio-others.m4a")
        transcriptURL = directoryURL.appendingPathComponent("transcript.md")
        phrasesURL = directoryURL.appendingPathComponent("transcript.jsonl")
        eventsURL = directoryURL.appendingPathComponent("events.jsonl")
        titleURL = directoryURL.appendingPathComponent("title.txt")
        titleVersionURL = directoryURL.appendingPathComponent("title-version.txt")
        modeURL = directoryURL.appendingPathComponent("mode.txt")

        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: eventsURL.path, contents: nil)
        eventsHandle = try FileHandle(forWritingTo: eventsURL)
        FileManager.default.createFile(atPath: phrasesURL.path, contents: nil)
        phrasesHandle = try FileHandle(forWritingTo: phrasesURL)
        try mode.rawValue.write(to: modeURL, atomically: true, encoding: .utf8)
        try String(Self.formatVersion).write(
            to: directoryURL.appendingPathComponent("format-version.txt"),
            atomically: true,
            encoding: .utf8
        )
        updateTitle("音声セッション")
        writeTranscript(TranscriptSnapshot(english: "", japanese: "", summary: ""))
        lastTranscriptWrite = startedAt
    }

    static func sessionsRootURL() throws -> URL {
        let applicationSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return applicationSupport
            .appendingPathComponent("LiveTranslator", isDirectory: true)
            .appendingPathComponent("Sessions", isDirectory: true)
    }

    /// The layout of a session folder, written to `format-version.txt` and described
    /// in docs/session-format.md. Raise it when a tool reading the folder would have
    /// to change. Folders from before version 2 have no such file.
    static let formatVersion = 2

    /// How often `transcript.md` is rewritten while results keep arriving.
    static let transcriptInterval: TimeInterval = 10

    /// Rewrites `transcript.md`, at most once per `transcriptInterval` unless forced.
    ///
    /// The file holds the whole meeting, so writing it on every recognition result
    /// costs more the longer the meeting runs. Finalized phrases are kept safe by
    /// `appendPhrase` instead, and this readable copy follows a few seconds behind.
    /// The snapshot is only built when a write is due.
    /// Returns whether the file was written.
    @discardableResult
    func updateTranscript(
        force: Bool = false,
        now: Date = Date(),
        _ snapshot: () -> TranscriptSnapshot
    ) -> Bool {
        if !force,
           let lastTranscriptWrite,
           now.timeIntervalSince(lastTranscriptWrite) < Self.transcriptInterval {
            isTranscriptBehind = true
            return false
        }
        lastTranscriptWrite = now
        isTranscriptBehind = false
        writeTranscript(snapshot())
        return true
    }

    /// Appends one finalized phrase to `transcript.jsonl`, one JSON object per line.
    ///
    /// `source` is set on a translated phrase and holds the text it was translated
    /// from. `startSeconds` is where the phrase starts inside the recording.
    func appendPhrase(
        language: String,
        text: String,
        speaker: Speaker? = nil,
        startSeconds: Double? = nil,
        source: String? = nil
    ) {
        let phrase = TranscriptPhrase(
            at: Date(),
            language: language,
            speaker: speaker?.rawValue,
            start: startSeconds,
            text: text,
            source: source
        )
        guard let data = try? encoder.encode(phrase) else { return }
        phrasesHandle?.write(data)
        phrasesHandle?.write(Data([0x0A]))
    }

    func appendPhrase(_ phrase: MeetingTranscript.Phrase) {
        appendPhrase(
            language: phrase.language,
            text: phrase.text,
            speaker: phrase.speaker,
            startSeconds: phrase.startSeconds,
            source: phrase.source
        )
    }

    private func writeTranscript(_ snapshot: TranscriptSnapshot) {
        let english = snapshot.english
        let japanese = snapshot.japanese
        let summary = snapshot.summary
        let markdown = """
        # 文字起こしちゃん

        - Started: \(startedAt.ISO8601Format())
        - Updated: \(Date().ISO8601Format())
        - Mode: \(mode.rawValue)
        - Processing: On-device Apple Speech, Translation (English mode), and Foundation Models

        ## English

        \(english)

        ## 日本語

        \(japanese)

        ## 直近5分の要約

        \(summary)
        """

        do {
            try markdown.write(to: transcriptURL, atomically: true, encoding: .utf8)
        } catch {
            // Recording must continue even if a single log write fails.
        }
    }

    func appendRecognition(speaker: Speaker? = nil, text: String, isFinal: Bool) {
        var payload = ["text": text, "final": String(isFinal)]
        if let speaker {
            payload["speaker"] = speaker.rawValue
        }
        appendEvent(type: "recognition", payload: payload)
    }

    func appendTranslation(source: String, target: String) {
        appendEvent(
            type: "translation",
            payload: ["source": source, "target": target]
        )
    }

    func appendSummary(_ summary: String) {
        appendEvent(type: "summary", payload: ["text": summary])
    }

    func updateTitle(_ title: String, version: Int? = nil) {
        do {
            try title.write(to: titleURL, atomically: true, encoding: .utf8)
            if let version {
                try String(version).write(
                    to: titleVersionURL,
                    atomically: true,
                    encoding: .utf8
                )
            }
        } catch {
            // Recording must continue even if a single metadata write fails.
        }
    }

    func appendEvent(type: String, payload: [String: String]) {
        let event = LogEvent(timestamp: Date(), type: type, payload: payload)
        guard let data = try? encoder.encode(event) else { return }
        eventsHandle?.write(data)
        eventsHandle?.write(Data([0x0A]))
    }

    func close() {
        try? eventsHandle?.synchronize()
        try? eventsHandle?.close()
        eventsHandle = nil
        try? phrasesHandle?.synchronize()
        try? phrasesHandle?.close()
        phrasesHandle = nil
    }

    deinit {
        close()
    }
}

/// What `transcript.md` shows at one moment.
struct TranscriptSnapshot {
    let english: String
    let japanese: String
    let summary: String
}

private struct TranscriptPhrase: Encodable {
    let at: Date
    let language: String
    let speaker: String?
    let start: Double?
    let text: String
    let source: String?
}

private struct LogEvent: Codable {
    let timestamp: Date
    let type: String
    let payload: [String: String]
}
