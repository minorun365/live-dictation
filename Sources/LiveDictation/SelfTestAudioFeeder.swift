import AVFoundation
import Speech

/// Feeds a recorded audio file to a recognizer in place of the live capture, at the
/// pace it was recorded. Used only by the self-test entry point, so a whole meeting can
/// be run through recognition, translation and saving without playing any sound — the
/// app is used in silent rooms, and tests must not use the speakers.
enum SelfTestAudioFeeder {
    /// Reads `url`, converts it to `analyzerFormat`, and yields it in 100 ms buffers.
    /// Also writes what it feeds to `audioURL`, so the session folder holds the audio
    /// the transcript came from, as a live recording would.
    static func feed(
        url: URL,
        to continuation: AsyncStream<AnalyzerInput>.Continuation,
        analyzerFormat: AVAudioFormat,
        recordingTo audioURL: URL
    ) async throws {
        let file = try AVAudioFile(forReading: url)
        let sourceFormat = file.processingFormat
        guard let converter = AVAudioConverter(from: sourceFormat, to: analyzerFormat) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let recording = try AVAudioFile(
            forWriting: audioURL,
            settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: analyzerFormat.sampleRate,
                AVNumberOfChannelsKey: analyzerFormat.channelCount
            ],
            commonFormat: analyzerFormat.commonFormat,
            interleaved: analyzerFormat.isInterleaved
        )

        let chunkFrames = AVAudioFrameCount(sourceFormat.sampleRate / 10)
        let clock = ContinuousClock()
        let started = clock.now
        var fedSeconds = 0.0
        while file.framePosition < file.length {
            try Task.checkCancellation()
            guard let input = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: chunkFrames) else { break }
            try file.read(into: input, frameCount: chunkFrames)
            guard input.frameLength > 0 else { break }

            let capacity = AVAudioFrameCount(
                (Double(input.frameLength) * analyzerFormat.sampleRate / sourceFormat.sampleRate).rounded(.up)
            ) + 1
            guard let output = AVAudioPCMBuffer(pcmFormat: analyzerFormat, frameCapacity: capacity) else { break }
            var supplied = false
            var conversionError: NSError?
            converter.convert(to: output, error: &conversionError) { _, status in
                if supplied {
                    status.pointee = .noDataNow
                    return nil
                }
                supplied = true
                status.pointee = .haveData
                return input
            }
            if let conversionError { throw conversionError }
            if output.frameLength > 0 {
                continuation.yield(AnalyzerInput(buffer: output))
                try recording.write(from: output)
            }

            fedSeconds += Double(input.frameLength) / sourceFormat.sampleRate
            try await clock.sleep(until: started.advanced(by: .seconds(fedSeconds)))
        }
    }
}
