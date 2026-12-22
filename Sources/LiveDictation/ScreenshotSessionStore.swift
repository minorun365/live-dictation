import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

actor ScreenshotSessionStore {
    /// How a store decides that the screen changed. A frame is written only when it
    /// differs from the last written one, or after `keepAliveMilliseconds` without one.
    struct Policy: Sendable {
        /// Side of the grayscale thumbnail the change test compares.
        let thumbnailSide: Int
        /// A frame is kept anyway after this long without one.
        let keepAliveMilliseconds: Int64
        /// The full-screen stream counts pixels that changed by more than this
        /// (0–255), so one new chat line is caught but a blinking caret is not.
        let pixelDelta: Int
        /// Mean difference (when `pixelDelta` is 0) or share of changed pixels at
        /// which a frame counts as changed.
        let threshold: Double
        let timelineIntro: String

        /// The meeting-window stream: looked at every second. Slides and shared
        /// screens change as a whole, so the mean difference of a small thumbnail
        /// is enough.
        static let meetingWindow = Policy(
            thumbnailSide: 32,
            keepAliveMilliseconds: 30_000,
            pixelDelta: 0,
            threshold: 0.005,
            timelineIntro: "録音中の会議ウィンドウを1秒ごとに確認し、画面が変化したときだけ（変化が無くても30秒に1枚）保存しています。`index.jsonl` で撮影時刻を確認できます。"
        )

        /// The full-screen stream: looked at every 3 seconds.
        static let fullScreen = Policy(
            thumbnailSide: 128,
            keepAliveMilliseconds: 60_000,
            pixelDelta: 24,
            threshold: 0.0005,
            timelineIntro: "録音中のディスプレイ全体を、画面が変化したときだけ（最短3秒おき、変化が無くても60秒に1枚）保存しています。`index.jsonl` で撮影時刻を確認できます。"
        )
    }

    private struct ScreenshotRecord: Codable {
        let capturedAt: Date
        let elapsedMilliseconds: Int64
        let file: String
    }

    private let directoryURL: URL
    private let indexHandle: FileHandle
    private let startedAt: Date
    private let encoder: JSONEncoder
    private let policy: Policy

    private var sequence = 0
    private var savedRecords: [ScreenshotRecord] = []
    private var lastSavedThumbnail: [UInt8]?
    private var lastSavedElapsedMilliseconds: Int64?
    private var isFinished = false

    init(
        sessionDirectoryURL: URL,
        folder: String = "screenshots",
        policy: Policy = .meetingWindow,
        startedAt: Date = Date()
    ) throws {
        self.startedAt = startedAt
        self.policy = policy
        directoryURL = sessionDirectoryURL.appendingPathComponent(
            folder,
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )

        let indexURL = directoryURL.appendingPathComponent("index.jsonl")
        FileManager.default.createFile(atPath: indexURL.path, contents: nil)
        indexHandle = try FileHandle(forWritingTo: indexURL)

        encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
    }

    /// Returns whether the frame was written.
    @discardableResult
    func save(_ image: CGImage, capturedAt: Date = Date()) throws -> Bool {
        guard !isFinished else { return false }

        let elapsedMilliseconds = max(
            0,
            Int64(capturedAt.timeIntervalSince(startedAt) * 1_000)
        )
        let thumbnail = Self.grayscaleThumbnail(of: image, side: policy.thumbnailSide)
        guard hasChanged(thumbnail: thumbnail, elapsedMilliseconds: elapsedMilliseconds) else {
            return false
        }

        sequence += 1
        let filename = String(
            format: "%06d_%010lldms.jpg",
            sequence,
            elapsedMilliseconds
        )
        let imageURL = directoryURL.appendingPathComponent(filename)

        try Self.writeJPEG(image, to: imageURL)

        let record = ScreenshotRecord(
            capturedAt: capturedAt,
            elapsedMilliseconds: elapsedMilliseconds,
            file: filename
        )
        try append(record, to: indexHandle)
        savedRecords.append(record)
        lastSavedThumbnail = thumbnail
        lastSavedElapsedMilliseconds = elapsedMilliseconds
        return true
    }

    func finish() throws {
        guard !isFinished else { return }
        isFinished = true
        defer { try? indexHandle.close() }

        try writeTimeline()
        try indexHandle.synchronize()
    }

    private func hasChanged(
        thumbnail: [UInt8],
        elapsedMilliseconds: Int64
    ) -> Bool {
        guard let previous = lastSavedThumbnail,
              let previousElapsed = lastSavedElapsedMilliseconds else {
            return true
        }

        if elapsedMilliseconds - previousElapsed >= policy.keepAliveMilliseconds {
            return true
        }

        guard previous.count == thumbnail.count, !thumbnail.isEmpty else {
            return true
        }

        if policy.pixelDelta > 0 {
            let changed = zip(previous, thumbnail).reduce(0) { result, pair in
                abs(Int(pair.0) - Int(pair.1)) > policy.pixelDelta ? result + 1 : result
            }
            return Double(changed) / Double(thumbnail.count) >= policy.threshold
        }

        let totalDifference = zip(previous, thumbnail).reduce(0) { result, pair in
            result + abs(Int(pair.0) - Int(pair.1))
        }
        let normalizedDifference = Double(totalDifference)
            / Double(thumbnail.count * 255)
        return normalizedDifference >= policy.threshold
    }

    private func append(_ record: ScreenshotRecord, to handle: FileHandle) throws {
        let data = try encoder.encode(record)
        try handle.write(contentsOf: data)
        try handle.write(contentsOf: Data([0x0A]))
    }

    private func writeTimeline() throws {
        var markdown = "# 画面記録\n\n\(policy.timelineIntro)\n"

        for record in savedRecords {
            let elapsed = Self.elapsedLabel(milliseconds: record.elapsedMilliseconds)
            markdown += "\n## \(elapsed)\n\n![\(elapsed)](\(record.file))\n"
        }

        try markdown.write(
            to: directoryURL.appendingPathComponent("timeline.md"),
            atomically: true,
            encoding: .utf8
        )
    }

    private static func elapsedLabel(milliseconds: Int64) -> String {
        let totalSeconds = milliseconds / 1_000
        let hours = totalSeconds / 3_600
        let minutes = (totalSeconds % 3_600) / 60
        let seconds = totalSeconds % 60
        return String(format: "%02lld:%02lld:%02lld", hours, minutes, seconds)
    }

    private static func writeJPEG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw ScreenshotStoreError.cannotCreateImageDestination
        }

        let options = [
            kCGImageDestinationLossyCompressionQuality: 0.8
        ] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else {
            throw ScreenshotStoreError.cannotWriteImage
        }
    }

    private static func grayscaleThumbnail(of image: CGImage, side: Int) -> [UInt8] {
        let width = side
        let height = side
        var pixels = [UInt8](repeating: 0, count: width * height)
        let colorSpace = CGColorSpaceCreateDeviceGray()

        let rendered = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else {
                return false
            }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }

        return rendered ? pixels : []
    }
}

private enum ScreenshotStoreError: Error {
    case cannotCreateImageDestination
    case cannotWriteImage
}
