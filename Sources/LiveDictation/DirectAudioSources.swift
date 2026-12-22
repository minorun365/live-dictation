@preconcurrency import AVFoundation
import AudioToolbox
import CoreAudio

/// Receives what the Mac plays — the other side of a call — straight from Core Audio,
/// through a process tap on every process except this one.
///
/// Screen capture used to deliver this sound, which tied it to the main display: the
/// display sleeping, the screen locking, or the output device changing all cut it. A tap
/// in a private aggregate device with no output sub-device depends on none of those, and
/// keeps delivering through a screen lock (measured on 2026-11-30 with
/// scripts/process-tap-probe.swift).
///
/// Without the "system audio recording" permission, creating and starting the tap waits
/// about 90 seconds for the permission prompt and then delivers nothing, and tearing it
/// down can wait as long again. So every Core Audio call runs on `controlQueue`, never
/// on the caller, and `start(queue:firstBufferTimeout:handler:)` gives up when no sound
/// arrives in time, leaving the caller free to fall back to screen capture.
final class ProcessTapAudioSource: @unchecked Sendable {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let controlQueue = DispatchQueue(label: "com.minorun365.LiveDictation.tap-control")
    private let lock = NSLock()
    /// Bumped by every start and stop; buffers from an older start are dropped.
    private var generation = 0
    private var firstBufferArrived = false

    enum SourceError: LocalizedError {
        case coreAudio(String, OSStatus)
        case unsupportedFormat
        /// Nothing arrived in time. `started` says whether Core Audio had even finished
        /// starting — false when it was still waiting on the permission prompt.
        case noSound(Bool)

        var errorDescription: String? {
            switch self {
            case .noSound(let started):
                started ? "再生音が届きません" : "再生音の取り込みが始まりません（録音の許可待ちの可能性）"
            case .coreAudio(let step, let status):
                "再生音の取り込み（\(step)）に失敗しました（OSStatus \(status)）"
            case .unsupportedFormat:
                "再生音の形式を読み取れません"
            }
        }
    }

    /// Starts delivering buffers on `queue` and returns once the first one arrived.
    /// Throws when the tap cannot be made, or when nothing arrives within
    /// `firstBufferTimeout`; the tap is then torn down in the background.
    /// The buffers are only valid during the call.
    func start(
        queue: DispatchQueue,
        firstBufferTimeout: Duration,
        handler: @escaping @Sendable (AVAudioPCMBuffer) -> Void
    ) async throws {
        let current = lock.withLock { () -> Int in
            generation += 1
            firstBufferArrived = false
            return generation
        }
        let gatedHandler: @Sendable (AVAudioPCMBuffer) -> Void = { [weak self] buffer in
            guard let self else { return }
            let isCurrent = self.lock.withLock { () -> Bool in
                guard self.generation == current else { return false }
                self.firstBufferArrived = true
                return true
            }
            if isCurrent { handler(buffer) }
        }
        let startError = LockedBox<(any Error)?>(nil)
        let startFinished = LockedBox(false)
        controlQueue.async { [weak self] in
            guard let self else { return }
            do {
                try self.startNow(queue: queue, handler: gatedHandler)
            } catch {
                startError.value = error
            }
            startFinished.value = true
        }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: firstBufferTimeout)
        while clock.now < deadline {
            if let error = startError.value { throw error }
            if lock.withLock({ firstBufferArrived && generation == current }) { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
        stop()
        throw SourceError.noSound(startFinished.value)
    }

    /// Tears the tap down in the background; later buffers are dropped at once.
    func stop() {
        lock.withLock { generation += 1 }
        controlQueue.async { [weak self] in
            self?.stopNow()
        }
    }

    private func startNow(queue: DispatchQueue, handler: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        stopNow()
        let description = CATapDescription(
            stereoGlobalTapButExcludeProcesses: Self.currentProcessObject().map { [$0] } ?? []
        )
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try Self.check(AudioHardwareCreateProcessTap(description, &tapID), "タップの作成")

        do {
            let tapUID = try Self.stringProperty(tapID, kAudioTapPropertyUID)
            var streamDescription = try Self.property(
                tapID,
                kAudioTapPropertyFormat,
                AudioStreamBasicDescription()
            )
            guard let format = AVAudioFormat(streamDescription: &streamDescription) else {
                throw SourceError.unsupportedFormat
            }

            let aggregate: [String: Any] = [
                kAudioAggregateDeviceNameKey: "LiveDictation System Audio",
                kAudioAggregateDeviceUIDKey: "com.minorun365.LiveDictation.tap.\(UUID().uuidString)",
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [
                    [kAudioSubTapUIDKey: tapUID, kAudioSubTapDriftCompensationKey: true]
                ],
            ]
            try Self.check(
                AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID),
                "集約デバイスの作成"
            )
            try Self.check(
                AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { _, input, _, _, _ in
                    guard let buffer = AVAudioPCMBuffer(
                        pcmFormat: format,
                        bufferListNoCopy: input,
                        deallocator: nil
                    ) else { return }
                    handler(buffer)
                },
                "受け取り口の登録"
            )
            try Self.check(AudioDeviceStart(aggregateID, procID), "開始")
        } catch {
            stopNow()
            throw error
        }
    }

    private func stopNow() {
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
        }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    deinit {
        stopNow()
    }

    /// This app's own Core Audio process, left out of the tap so nothing it plays (its
    /// engine output is muted, but still runs) can loop back into the recording.
    private static func currentProcessObject() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid = ProcessInfo.processInfo.processIdentifier
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            UInt32(MemoryLayout<pid_t>.size),
            &pid,
            &size,
            &object
        )
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    private static func check(_ status: OSStatus, _ step: String) throws {
        guard status == noErr else { throw SourceError.coreAudio(step, status) }
    }

    private static func property<T: BitwiseCopyable>(
        _ object: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        _ initial: T
    ) throws -> T {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        try check(AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value), "形式の取得")
        return value
    }

    private static func stringProperty(
        _ object: AudioObjectID,
        _ selector: AudioObjectPropertySelector
    ) throws -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        try check(AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value), "識別子の取得")
        return value?.takeRetainedValue() as String? ?? ""
    }
}

/// Receives the default microphone through a capture session, which, unlike screen
/// capture, does not stop when the display sleeps or the screen locks.
final class MicrophoneCaptureSource: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private var session: AVCaptureSession?
    private var handler: (@Sendable (CMSampleBuffer) -> Void)?

    enum SourceError: LocalizedError {
        case noMicrophone
        case cannotAdd

        var errorDescription: String? {
            switch self {
            case .noMicrophone: "使えるマイクが見つかりません"
            case .cannotAdd: "マイクを録音の入力にできません"
            }
        }
    }

    /// Starts delivering sample buffers on `queue` from the current default microphone.
    func start(queue: DispatchQueue, handler: @escaping @Sendable (CMSampleBuffer) -> Void) throws {
        stop()
        guard let device = AVCaptureDevice.default(for: .audio) else { throw SourceError.noMicrophone }
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureAudioDataOutput()
        let session = AVCaptureSession()
        session.beginConfiguration()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            throw SourceError.cannotAdd
        }
        session.addInput(input)
        session.addOutput(output)
        output.setSampleBufferDelegate(self, queue: queue)
        session.commitConfiguration()
        self.handler = handler
        self.session = session
        session.startRunning()
    }

    func stop() {
        session?.stopRunning()
        session = nil
        handler = nil
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        handler?(sampleBuffer)
    }
}

/// A value shared between a Core Audio queue and the task waiting on it.
final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) {
        stored = value
    }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
