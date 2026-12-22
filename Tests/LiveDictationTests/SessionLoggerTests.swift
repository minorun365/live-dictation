import CoreGraphics
import Foundation
import Testing
@testable import LiveDictation

private final class FakeRecordingSession {
    let name: String
    var isClosed = false
    init(name: String) { self.name = name }
}

struct SessionLoggerTests {
    @Test func selfTest() async throws {
        try await Self.main()
    }

    static func main() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let logger = try SessionLogger(
            now: Date(timeIntervalSince1970: 0),
            rootURL: root,
            mode: .japanese
        )
        // The first write after the empty one made at start is held back, so a burst
        // of recognition results does not rewrite the whole file each time.
        let startedWriting = Date()
        var snapshotsBuilt = 0
        let snapshot = {
            snapshotsBuilt += 1
            return TranscriptSnapshot(
                english: "Hello",
                japanese: "こんにちは",
                summary: "直近の挨拶について話しています。"
            )
        }
        var written = 0
        for _ in 0..<1_000 where logger.updateTranscript(now: startedWriting, snapshot) {
            written += 1
        }
        guard written == 0, snapshotsBuilt == 0, logger.isTranscriptBehind else {
            throw SelfTestError.invalidTranscriptThrottle
        }
        let later = startedWriting.addingTimeInterval(SessionLogger.transcriptInterval + 1)
        guard logger.updateTranscript(now: later, snapshot),
              !logger.updateTranscript(now: later.addingTimeInterval(1), snapshot),
              logger.updateTranscript(force: true, now: later.addingTimeInterval(2), snapshot),
              snapshotsBuilt == 2,
              !logger.isTranscriptBehind else {
            throw SelfTestError.invalidTranscriptThrottle
        }
        logger.appendRecognition(speaker: .others, text: "こんにちは", isFinal: true)
        logger.appendPhrase(language: "ja", text: "こんにちは", speaker: .others, startSeconds: 1.5)
        logger.appendPhrase(language: "en", text: "Hello")
        logger.appendPhrase(language: "ja", text: "こんにちは", source: "Hello")
        logger.appendTranslation(source: "Hello", target: "こんにちは")
        logger.appendSummary("直近の挨拶について話しています。")
        logger.updateTitle(
            "ローカル翻訳の説明",
            version: SessionHistoryStore.currentTitleVersion
        )
        logger.close()

        let screenshotStartedAt = Date(timeIntervalSince1970: 100)
        let screenshotStore = try ScreenshotSessionStore(
            sessionDirectoryURL: logger.directoryURL,
            startedAt: screenshotStartedAt
        )
        let darkImage = try makeSolidImage(gray: 0)
        let lightImage = try makeSolidImage(gray: 255)
        try await screenshotStore.save(darkImage, capturedAt: screenshotStartedAt)
        try await screenshotStore.save(
            darkImage,
            capturedAt: screenshotStartedAt.addingTimeInterval(1)
        )
        try await screenshotStore.save(
            lightImage,
            capturedAt: screenshotStartedAt.addingTimeInterval(2)
        )
        try await screenshotStore.save(
            darkImage,
            capturedAt: screenshotStartedAt.addingTimeInterval(3)
        )
        try await screenshotStore.finish()

        let screenshotsURL = logger.directoryURL.appendingPathComponent("screenshots")
        let screenshotIndex = try String(
            contentsOf: screenshotsURL.appendingPathComponent("index.jsonl"),
            encoding: .utf8
        )
        let timeline = try String(
            contentsOf: screenshotsURL.appendingPathComponent("timeline.md"),
            encoding: .utf8
        )
        let savedImages = try FileManager.default.contentsOfDirectory(atPath: screenshotsURL.path)
            .filter { $0.hasSuffix(".jpg") }
        // Four frames were offered; the second one showed the same screen and is skipped.
        guard screenshotIndex.split(separator: "\n").count == 3,
              savedImages.count == 3,
              timeline.contains("00:00:00"),
              timeline.contains("000002_0000002000ms.jpg"),
              timeline.contains("000003_0000003000ms.jpg") else {
            throw SelfTestError.invalidScreenshotLog
        }

        let phrasesURL = logger.directoryURL.appendingPathComponent("transcript.jsonl")
        let phrases = try String(contentsOf: phrasesURL, encoding: .utf8)
            .split(separator: "\n")
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        guard phrases.count == 3,
              phrases[0]["language"] as? String == "ja",
              phrases[0]["speaker"] as? String == "others",
              phrases[0]["start"] as? Double == 1.5,
              phrases[0]["text"] as? String == "こんにちは",
              phrases[0]["at"] is String,
              phrases[1]["language"] as? String == "en",
              phrases[1]["speaker"] == nil,
              phrases[2]["source"] as? String == "Hello" else {
            throw SelfTestError.invalidPhraseLog
        }

        let transcriptURL = logger.directoryURL.appendingPathComponent("transcript.md")
        let eventsURL = logger.directoryURL.appendingPathComponent("events.jsonl")
        let formatVersion = try String(
            contentsOf: logger.directoryURL.appendingPathComponent("format-version.txt"),
            encoding: .utf8
        )
        guard formatVersion == String(SessionLogger.formatVersion),
              FileManager.default.fileExists(atPath: transcriptURL.path),
              FileManager.default.fileExists(atPath: eventsURL.path) else {
            throw SelfTestError.missingLogFiles
        }

        let transcript = try String(contentsOf: transcriptURL, encoding: .utf8)
        guard transcript.contains("Hello"),
              transcript.contains("こんにちは"),
              transcript.contains("# 文字起こしちゃん"),
              transcript.contains("直近の挨拶について話しています。") else {
            throw SelfTestError.invalidTranscript
        }

        let events = try String(contentsOf: eventsURL, encoding: .utf8)
        guard events.contains("translation"),
              events.contains("summary"),
              events.contains("直近の挨拶について話しています。") else {
            throw SelfTestError.invalidEvents
        }

        let now = Date(timeIntervalSince1970: 1_000)
        var recentWindow = RecentTranscriptWindow(duration: 300)
        recentWindow.append("古い内容", at: now.addingTimeInterval(-301))
        recentWindow.append("直近の内容", at: now.addingTimeInterval(-30))
        guard recentWindow.text(at: now) == "直近の内容" else {
            throw SelfTestError.invalidRecentWindow
        }

        let formattedSummary = SummaryTextFormatter.format(
            overview: "全体の概要です。",
            keyPoints: ["最初の要点", "2つ目の要点"]
        )
        guard formattedSummary == "全体の概要です。\n\n• 最初の要点\n• 2つ目の要点" else {
            throw SelfTestError.invalidSummaryFormat
        }

        let parsedSummary = SummaryTextFormatter.format(
            rawResponse: "<overview> 講義の概要です。 </overview>\n<point> 論点A </point>\n<point>論点B</point>"
        )
        guard parsedSummary == "講義の概要です。\n\n• 論点A\n• 論点B" else {
            throw SelfTestError.invalidSummaryFormat
        }

        guard MeetingTitleFormatter.format(topic: "履歴タイトル") == "履歴タイトルの検討",
              MeetingTitleFormatter.format(topic: "認証権限の見直し") == "認証権限の見直し",
              MeetingTitleFormatter.format(topic: "会議") == nil,
              MeetingTitleFormatter.format(topic: "会議の要約") == nil,
              MeetingTitleFormatter.format(topic: "会議要約作成方針") == nil else {
            throw SelfTestError.invalidMeetingTitleFormat
        }

        let olderLogger = try SessionLogger(
            now: Date(timeIntervalSince1970: -60),
            rootURL: root
        )
        olderLogger.updateTranscript(force: true) {
            TranscriptSnapshot(
                english: "Older",
                japanese: "古いセッションです。",
                summary: "古い内容を説明しました。"
            )
        }
        olderLogger.updateTitle("古い内容の説明")
        olderLogger.close()

        let history = try SessionHistoryStore.loadItems(rootURL: root)
        guard history.count == 2,
              history[0].title == "ローカル翻訳の説明",
              history[0].mode == .japanese,
              !history[0].needsTitleUpgrade,
              history[1].title == "古い内容の説明",
              history[1].needsTitleUpgrade else {
            throw SelfTestError.invalidSessionHistory
        }

        let savedTranscript = try SessionHistoryStore.loadTranscript(for: history[0])
        guard savedTranscript.english == "Hello",
              savedTranscript.japanese == "こんにちは",
              savedTranscript.summary == "直近の挨拶について話しています。",
              savedTranscript.mode == .japanese else {
            throw SelfTestError.invalidSavedSession
        }

        let titleSource = try SessionHistoryStore.loadTitleSource(for: history[0])
        guard titleSource.japanese == "こんにちは",
              titleSource.timelineSummaries == ["直近の挨拶について話しています。"] else {
            throw SelfTestError.invalidTitleSource
        }

        try SessionHistoryStore.saveGeneratedTitle("更新後の会議タイトル", for: history[1])
        let updatedHistory = try SessionHistoryStore.loadItems(rootURL: root)
        guard updatedHistory[1].title == "更新後の会議タイトル",
              !updatedHistory[1].needsTitleUpgrade else {
            throw SelfTestError.invalidTitleUpgrade
        }

        let sessionRegistry = SessionRegistry<String, FakeRecordingSession>()
        let firstSession = FakeRecordingSession(name: "first")
        let secondSession = FakeRecordingSession(name: "second")

        sessionRegistry.activate(firstSession, id: firstSession.name)
        guard let finishingFirst = sessionRegistry.beginFinishingActive(),
              finishingFirst.id == firstSession.name,
              finishingFirst.session === firstSession else {
            throw SelfTestError.invalidSessionIsolation
        }

        // This is the production race in miniature: while the first meeting is still
        // finalizing, the next meeting becomes active. Completing the old work must
        // close only the first session and leave the second one untouched.
        sessionRegistry.activate(secondSession, id: secondSession.name)
        finishingFirst.session.isClosed = true
        sessionRegistry.finish(id: finishingFirst.id)

        guard sessionRegistry.activeID == secondSession.name,
              sessionRegistry.activeSession === secondSession,
              sessionRegistry.session(for: firstSession.name) == nil,
              sessionRegistry.session(for: secondSession.name) === secondSession,
              firstSession.isClosed,
              !secondSession.isClosed else {
            throw SelfTestError.invalidSessionIsolation
        }

        // A room recording that a meeting app joins moves to the matching web-meeting
        // mode; recordings already made for web meetings stay as they are.
        guard TranscriptionMode.inPerson.webMeetingCounterpart == .japanese,
              TranscriptionMode.inPersonEnglish.webMeetingCounterpart == .englishTranslation,
              TranscriptionMode.japanese.webMeetingCounterpart == nil,
              TranscriptionMode.englishTranslation.webMeetingCounterpart == nil else {
            throw SelfTestError.invalidWebMeetingCounterpart
        }

        print("SessionLogger self-test passed")
    }

    private static func makeSolidImage(gray: UInt8) throws -> CGImage {
        let width = 64
        let height = 64
        var pixels = [UInt8](repeating: gray, count: width * height)
        let image = pixels.withUnsafeMutableBytes { buffer -> CGImage? in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else {
                return nil
            }
            return context.makeImage()
        }
        guard let image else { throw SelfTestError.invalidScreenshotLog }
        return image
    }
}

private enum SelfTestError: Error {
    case invalidWebMeetingCounterpart
    case missingLogFiles
    case invalidTranscript
    case invalidTranscriptThrottle
    case invalidPhraseLog
    case invalidEvents
    case invalidRecentWindow
    case invalidSummaryFormat
    case invalidMeetingTitleFormat
    case invalidSessionHistory
    case invalidSavedSession
    case invalidTitleSource
    case invalidTitleUpgrade
    case invalidScreenshotLog
    case invalidSessionIsolation
}
